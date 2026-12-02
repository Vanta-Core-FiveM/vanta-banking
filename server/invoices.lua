-- Invoices and fines. Businesses bill people (/invoice), police fine them (/fine); bills are paid from
-- the bank or the phone and the money goes to the business's account (fines to Config.Invoices.FineAccount).
-- Unpaid bills get a one-time late fee after Config.Invoices.DueHours and cost credit score.

local function fail(key) return { error = key } end

local function notifyCharacter(citizenid, text, kind)
    local Player = Core.Functions.GetPlayerByCitizenId(citizenid)
    if Player then Bank.Notify(Player.PlayerData.source, text, kind) end
end

--- Creates an invoice or fine. Returns its id.
--- opts: kind ('invoice'|'fine'), senderType ('job'|'player'), sender, senderName, recipient (citizenid), amount, reason
function Bank.CreateInvoice(opts)
    local amount = Bank.Amount(opts.amount, Config.Invoices.MaxAmount)
    local reason = Bank.Text(opts.reason, 120) or (opts.kind == 'fine' and 'Fine' or 'Invoice')
    if not amount or not opts.recipient then return nil end
    local id = MySQL.insert.await([[INSERT INTO vbank_invoices (kind, sender_type, sender, sender_name, recipient, amount, reason, due_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, DATE_ADD(NOW(), INTERVAL ? HOUR))]],
        { opts.kind or 'invoice', opts.senderType or 'job', opts.sender, (opts.senderName or opts.sender):sub(1, 60), opts.recipient, amount, reason, Config.Invoices.DueHours })
    if not id then return nil end
    local key = opts.kind == 'fine' and 'info.fined' or 'info.invoiced'
    notifyCharacter(opts.recipient, Lang:t(key, { amount = amount, name = opts.senderName or opts.sender, reason = reason }), 'primary')
    local Recipient = Core.Functions.GetPlayerByCitizenId(opts.recipient)
    if Recipient and GetResourceState('vanta-phone') == 'started' then
        exports['vanta-phone']:SendText(opts.senderName or 'Bank', Recipient.PlayerData.charinfo.phone,
            Lang:t(key, { amount = amount, name = opts.senderName or opts.sender, reason = reason }) .. ' ' .. Lang:t('info.pay_hint'))
    end
    return id
end
exports('CreateInvoice', function(opts) return Bank.CreateInvoice(opts or {}) end)

-- ── Commands: /invoice and /fine to the player next to you ─────────────────

local function billCommand(kind)
    return function(source, args)
        local src = source
        local Player = Core.Functions.GetPlayer(src)
        if not Player then return end
        local job = Player.PlayerData.job or {}
        local allowed = kind == 'fine' and Config.Invoices.FineJobs or Config.Invoices.Jobs
        if not allowed[job.name] or not job.onduty then return Bank.Notify(src, Lang:t('error.cant_bill'), 'error') end
        if not Bank.RateLimit(src, 'bill', 5) then return Bank.Notify(src, Lang:t('error.slow'), 'error') end
        local target = Core.Functions.GetPlayer(tonumber(args[1]) or -1)
        if not target or target.PlayerData.source == src then return Bank.Notify(src, Lang:t('error.no_player'), 'error') end
        local here, there = Bank.Coords(src), Bank.Coords(target.PlayerData.source)
        if not here or not there or #(here - there) > Config.Invoices.Distance then return Bank.Notify(src, Lang:t('error.too_far'), 'error') end
        local amount = Bank.Amount(args[2], Config.Invoices.MaxAmount)
        if not amount then return Bank.Notify(src, Lang:t('error.amount'), 'error') end
        local reason = table.concat(args, ' ', 3)
        local id = Bank.CreateInvoice({
            kind = kind, senderType = 'job',
            sender = kind == 'fine' and Config.Invoices.FineAccount or job.name,
            senderName = job.label or job.name,
            recipient = target.PlayerData.citizenid, amount = amount, reason = reason ~= '' and reason or nil,
        })
        if id then Bank.Notify(src, Lang:t('success.billed', { amount = amount }), 'success') end
    end
end

Core.Commands.Add('invoice', Lang:t('commands.invoice'), {
    { name = 'id', help = Lang:t('commands.player_id') }, { name = 'amount', help = Lang:t('commands.amount') }, { name = 'reason', help = Lang:t('commands.reason') },
}, true, billCommand('invoice'))

Core.Commands.Add('fine', Lang:t('commands.fine'), {
    { name = 'id', help = Lang:t('commands.player_id') }, { name = 'amount', help = Lang:t('commands.amount') }, { name = 'reason', help = Lang:t('commands.reason') },
}, true, billCommand('fine'))

-- ── Seeing and paying bills ────────────────────────────────────────────────

local SELECT = [[SELECT id, kind, sender_type, sender, sender_name, recipient, amount, reason, status, late,
    UNIX_TIMESTAMP(due_at) * 1000 AS due, UNIX_TIMESTAMP(created_at) * 1000 AS at FROM vbank_invoices ]]

function Ops.Invoices(src)
    local Player = Core.Functions.GetPlayer(src)
    if not Player then return fail('error') end
    local cid = Player.PlayerData.citizenid
    local mine = MySQL.query.await(SELECT .. [[WHERE recipient = ? ORDER BY (status = 'unpaid') DESC, id DESC LIMIT 40]], { cid }) or {}
    -- bills your business sent that are still open (for whoever manages its account)
    local sent = {}
    local job = Player.PlayerData.job or {}
    local society = job.name and Bank.OwnedBy('job', job.name)[1]
    if society and Bank.Role(Player, society.id) == 'manage' then
        sent = MySQL.query.await(SELECT .. [[WHERE sender = ? AND sender_type = 'job' AND status = 'unpaid' ORDER BY id DESC LIMIT 40]], { job.name }) or {}
    end
    for _, list in ipairs({ mine, sent }) do
        for _, inv in ipairs(list) do inv.late = inv.late == 1 or inv.late == true end
    end
    return { invoices = mine, sent = sent }
end

function Ops.PayInvoice(src, data, channel)
    local Player = Core.Functions.GetPlayer(src)
    if not Player then return fail('error') end
    if channel == 'branch' and not Bank.AtBranch(src) then return fail('not_at_branch') end
    if not Bank.RateLimit(src, 'payInvoice', 1) then return fail('slow') end
    local cid = Player.PlayerData.citizenid
    local inv = MySQL.single.await(SELECT .. 'WHERE id = ?', { tonumber(data.invoice) or -1 })
    if not inv or inv.recipient ~= cid or inv.status ~= 'unpaid' then return fail('no_invoice') end
    local from = Bank.Resolve(Player, data.from or 'checking', 'withdraw')
    if not from then return fail('access') end

    local to
    if inv.sender_type == 'job' then
        to = { id = Bank.Society(inv.sender, 'job').id }
    else
        to = { checking = inv.sender }
    end
    -- claim it first, so paying twice at once can't happen
    local claimed = MySQL.update.await("UPDATE vbank_invoices SET status = 'paying' WHERE id = ? AND status = 'unpaid'", { inv.id })
    if not claimed or claimed < 1 then return fail('no_invoice') end
    local label = (inv.kind == 'fine' and 'Fine: ' or 'Invoice: ') .. inv.reason
    if not Bank.Move(from, to, inv.amount, { kind = inv.kind, reason = label, actor = cid, actorName = Bank.Name(Player) }) then
        MySQL.update.await("UPDATE vbank_invoices SET status = 'unpaid' WHERE id = ?", { inv.id })
        return fail('funds')
    end
    MySQL.update.await("UPDATE vbank_invoices SET status = 'paid', paid_at = NOW() WHERE id = ?", { inv.id })
    local late = inv.late == 1 or inv.late == true
    Bank.AdjustScore(cid, late and 0 or Config.Credit.InvoicePaidOnTime)
    if inv.sender_type == 'player' then notifyCharacter(inv.sender, Lang:t('info.invoice_paid', { amount = inv.amount, name = Bank.Name(Player) }), 'success') end
    -- server-only event (TriggerEvent, not networked): e.g. vanta-mechanicjob pays commission on it
    TriggerEvent('vanta-banking:server:InvoicePaid', inv.id)
    return { ok = true }
end

function Ops.CancelInvoice(src, data)
    local Player = Core.Functions.GetPlayer(src)
    if not Player then return fail('error') end
    local inv = MySQL.single.await(SELECT .. 'WHERE id = ?', { tonumber(data.invoice) or -1 })
    if not inv or inv.status ~= 'unpaid' then return fail('no_invoice') end
    local job = Player.PlayerData.job or {}
    local society = inv.sender_type == 'job' and Bank.OwnedBy('job', inv.sender)[1]
    local allowed = (inv.sender_type == 'player' and inv.sender == Player.PlayerData.citizenid)
        or (society and job.name == inv.sender and Bank.Role(Player, society.id) == 'manage')
    if not allowed then return fail('access') end
    MySQL.update.await("UPDATE vbank_invoices SET status = 'cancelled' WHERE id = ? AND status = 'unpaid'", { inv.id })
    return { ok = true }
end

-- ── Late fees ──────────────────────────────────────────────────────────────

CreateThread(function()
    while true do
        Wait(5 * 60 * 1000)
        if Bank.Ready then
            local overdue = MySQL.query.await("SELECT id, recipient FROM vbank_invoices WHERE status = 'unpaid' AND late = 0 AND due_at < NOW()") or {}
            for _, inv in ipairs(overdue) do
                local changed = MySQL.update.await('UPDATE vbank_invoices SET amount = amount + FLOOR(amount * ? / 100), late = 1 WHERE id = ? AND late = 0',
                    { Config.Invoices.LateFeePercent, inv.id })
                if changed and changed > 0 then
                    Bank.AdjustScore(inv.recipient, Config.Credit.InvoiceLate)
                    notifyCharacter(inv.recipient, Lang:t('info.invoice_late'), 'error')
                end
            end
        end
    end
end)
