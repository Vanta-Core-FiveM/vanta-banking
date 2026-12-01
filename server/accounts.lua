-- Banking operations: deposit, withdraw, transfer, open/rename/close accounts and manage members.
-- Each one says where it can be done: 'branch' (standing at a bank), 'phone' (vanta-phone, which checks the
-- device itself) or both. ATMs are in cards.lua.

Ops = {}

local function fail(key) return { error = key } end

local function ctx(src, channel, allowed)
    local Player = Core.Functions.GetPlayer(src)
    if not Player then return nil, fail('error') end
    if not allowed[channel] then return nil, fail('branch_only') end
    if channel == 'branch' and not Bank.AtBranch(src) then return nil, fail('not_at_branch') end
    return Player
end

local function actorOf(Player) return Player.PlayerData.citizenid, Bank.Name(Player) end

--- Daily limit check for members taking money out of a shared or business account.
local function memberLimitOk(Player, id, amount)
    local row = Bank.Get(id)
    if row.owner == Player.PlayerData.citizenid then return true end
    if Bank.Role(Player, id) == 'manage' then return true end
    local member = Bank.Members[id] and Bank.Members[id][Player.PlayerData.citizenid]
    local limit = member and tonumber(member.daily_limit) or 0
    if limit <= 0 then return true end
    return Bank.DailyGet(Player.PlayerData.citizenid, 'member:' .. id) + amount <= limit
end

-- ── Cash in and out (branch) ───────────────────────────────────────────────

function Ops.Deposit(src, data, channel)
    local Player, err = ctx(src, channel, { branch = true })
    if not Player then return err end
    local amount = Bank.Amount(data.amount)
    if not amount then return fail('amount') end
    local to = Bank.Resolve(Player, data.account, 'deposit')
    if not to then return fail('access') end
    local cid, name = actorOf(Player)
    if not Bank.Move({ cash = src }, to, amount, { kind = 'deposit', reason = 'Cash deposit', actor = cid, actorName = name }) then return fail('cash') end
    return { ok = true }
end

function Ops.Withdraw(src, data, channel)
    local Player, err = ctx(src, channel, { branch = true })
    if not Player then return err end
    local amount = Bank.Amount(data.amount)
    if not amount then return fail('amount') end
    local from = Bank.Resolve(Player, data.account, 'withdraw')
    if not from then return fail('access') end
    if from.id and not memberLimitOk(Player, from.id, amount) then return fail('member_limit') end
    local cid, name = actorOf(Player)
    if not Bank.Move(from, { cash = src }, amount, { kind = 'withdraw', reason = 'Cash withdrawal', actor = cid, actorName = name }) then return fail('funds') end
    if from.id then Bank.DailyAdd(cid, 'member:' .. from.id, amount) end
    return { ok = true }
end

-- ── Transfers (branch and phone) ───────────────────────────────────────────

--- Finds the checking account (citizenid) behind an account number or phone number.
local function findCharacter(target)
    target = tostring(target or ''):gsub('%s', '')
    if target == '' then return nil end
    local byAccount = Core.Functions.GetPlayerByAccount and Core.Functions.GetPlayerByAccount(target)
    if byAccount then return byAccount.PlayerData.citizenid end
    local byPhone = Core.Functions.GetPlayerByPhone(target)
    if byPhone then return byPhone.PlayerData.citizenid end
    local row = MySQL.single.await([[
        SELECT citizenid FROM players
        WHERE JSON_UNQUOTE(JSON_EXTRACT(charinfo, '$.account')) = ? OR JSON_UNQUOTE(JSON_EXTRACT(charinfo, '$.phone')) = ?
        LIMIT 1
    ]], { target, target })
    return row and row.citizenid
end

function Ops.Transfer(src, data, channel)
    local Player, err = ctx(src, channel, { branch = true, phone = true })
    if not Player then return err end
    if not Bank.RateLimit(src, 'transfer', 1) then return fail('slow') end
    local amount = Bank.Amount(data.amount)
    if not amount then return fail('amount') end
    local from = Bank.Resolve(Player, data.from, 'withdraw')
    if not from then return fail('access') end

    local to
    if data.toOwn ~= nil then
        to = Bank.Resolve(Player, data.toOwn, 'deposit') -- one of your own (or a business you can pay into)
    else
        local target = tostring(data.to or ''):upper():gsub('%s', '')
        local account = Bank.ByNumber(target)
        if account then
            to = { id = account.id }
        else
            local cid = findCharacter(target)
            if cid then to = { checking = cid } end
        end
    end
    if not to then return fail('no_account') end
    if Bank.Ref(from) == Bank.Ref(to) then return fail('same_account') end
    if from.id and not memberLimitOk(Player, from.id, amount) then return fail('member_limit') end

    local reason = Bank.Text(data.reason, 80) or 'Transfer'
    local cid, name = actorOf(Player)
    if not Bank.Move(from, to, amount, { kind = 'transfer', reason = reason, actor = cid, actorName = name }) then return fail('funds') end
    if from.id then Bank.DailyAdd(cid, 'member:' .. from.id, amount) end
    if to.checking and to.checking ~= cid then
        local recipient = Core.Functions.GetPlayerByCitizenId(to.checking)
        if recipient then Bank.Notify(recipient.PlayerData.source, Lang:t('info.received', { amount = amount, name = name }), 'success') end
    end
    TriggerEvent('qb-log:server:CreateLog', 'banking', 'Transfer', 'green',
        ('%s (%s) sent $%d from %s to %s: %s'):format(name, cid, amount, Bank.Ref(from), Bank.Ref(to), reason))
    return { ok = true }
end

-- ── Opening, renaming and closing accounts (branch) ───────────────────────

function Ops.OpenAccount(src, data, channel)
    local Player, err = ctx(src, channel, { branch = true })
    if not Player then return err end
    local kind = data.kind == 'savings' and 'savings' or (data.kind == 'shared' and 'shared' or nil)
    if not kind then return fail('error') end
    local cid = Player.PlayerData.citizenid
    local owned = Bank.OwnedBy(kind, cid)
    if #owned >= (kind == 'savings' and Config.Accounts.MaxSavings or Config.Accounts.MaxShared) then return fail('too_many') end
    local label = Bank.Text(data.label, 30) or (kind == 'savings' and 'Savings' or 'Shared account')
    local initial = data.amount and tonumber(data.amount) and tonumber(data.amount) > 0 and Bank.Amount(data.amount) or 0
    if data.amount and tonumber(data.amount) and tonumber(data.amount) > 0 and not initial then return fail('amount') end
    if initial > 0 and (Player.PlayerData.money.bank or 0) < initial then return fail('funds') end
    local row = Bank.Create(kind, cid, label, 0)
    if not row then return fail('error') end
    if initial > 0 then
        Bank.Move({ checking = cid }, { id = row.id }, initial, { kind = 'transfer', reason = 'Opening deposit', actor = cid, actorName = Bank.Name(Player) })
    end
    return { ok = true, account = row.id }
end

function Ops.Rename(src, data, channel)
    local Player, err = ctx(src, channel, { branch = true, phone = true })
    if not Player then return err end
    local id = tonumber(data.account)
    local row = Bank.Get(id)
    if not row or row.type == 'job' or row.type == 'gang' or row.owner ~= Player.PlayerData.citizenid then return fail('access') end
    local label = Bank.Text(data.label, 30)
    if not label then return fail('error') end
    MySQL.update.await('UPDATE vbank_accounts SET label = ? WHERE id = ?', { label, id })
    row.label = label
    return { ok = true }
end

--- Closing moves what's left to checking (the old resource deleted the account with the money in it).
function Ops.Close(src, data, channel)
    local Player, err = ctx(src, channel, { branch = true })
    if not Player then return err end
    local id = tonumber(data.account)
    local row = Bank.Get(id)
    local cid = Player.PlayerData.citizenid
    if not row or row.type == 'job' or row.type == 'gang' or row.owner ~= cid then return fail('access') end
    if MySQL.scalar.await('SELECT 1 FROM vbank_cards WHERE account = ? LIMIT 1', { row.number }) then return fail('has_cards') end
    if row.balance > 0 and not Bank.Move({ id = id }, { checking = cid }, row.balance, { kind = 'transfer', reason = 'Account closed', actor = cid }) then
        return fail('error')
    end
    MySQL.prepare.await('DELETE FROM vbank_members WHERE account_id = ?', { id })
    MySQL.prepare.await('DELETE FROM vbank_accounts WHERE id = ? AND balance = 0', { id })
    Bank.Unindex(id)
    return { ok = true }
end

-- ── Members (shared and business accounts) ─────────────────────────────────

function Ops.SetMember(src, data, channel)
    local Player, err = ctx(src, channel, { branch = true, phone = true })
    if not Player then return err end
    local id = tonumber(data.account)
    local row = Bank.Get(id)
    if not row or row.type == 'savings' or Bank.Role(Player, id) ~= 'manage' then return fail('access') end
    local role = Bank.ROLE_RANK[data.role] and data.role or nil
    if not role then return fail('error') end
    local limit = tonumber(data.limit) and math.max(0, math.floor(tonumber(data.limit))) or 0

    -- who: a player id next to you, or a citizen id / phone number
    local target
    local byId = tonumber(data.player) and Core.Functions.GetPlayer(tonumber(data.player))
    if byId then
        target = byId
    elseif data.player then
        target = Core.Functions.GetPlayerByPhone(tostring(data.player)) or Core.Functions.GetPlayerByCitizenId(tostring(data.player))
    end
    if not target then return fail('no_player') end
    local tcid = target.PlayerData.citizenid
    if tcid == row.owner then return fail('error') end
    Bank.Members[id] = Bank.Members[id] or {}
    local count = 0
    for _ in pairs(Bank.Members[id]) do count += 1 end
    if not Bank.Members[id][tcid] and count >= Config.Accounts.MaxMembers then return fail('too_many') end

    local name = Bank.Name(target)
    MySQL.prepare.await([[INSERT INTO vbank_members (account_id, citizenid, name, role, daily_limit) VALUES (?, ?, ?, ?, ?)
        ON DUPLICATE KEY UPDATE role = VALUES(role), daily_limit = VALUES(daily_limit), name = VALUES(name)]], { id, tcid, name, role, limit })
    Bank.Members[id][tcid] = { role = role, name = name, daily_limit = limit }
    Bank.Log(row.number, 0, row.balance, 'other', ('%s set to %s'):format(name, role), Player.PlayerData.citizenid, Bank.Name(Player))
    return { ok = true }
end

function Ops.RemoveMember(src, data, channel)
    local Player, err = ctx(src, channel, { branch = true, phone = true })
    if not Player then return err end
    local id = tonumber(data.account)
    if not Bank.Get(id) or Bank.Role(Player, id) ~= 'manage' then return fail('access') end
    local tcid = tostring(data.citizenid or '')
    if not (Bank.Members[id] and Bank.Members[id][tcid]) then return fail('no_player') end
    MySQL.prepare.await('DELETE FROM vbank_members WHERE account_id = ? AND citizenid = ?', { id, tcid })
    Bank.Members[id][tcid] = nil
    return { ok = true }
end

-- ── Statements ─────────────────────────────────────────────────────────────

function Ops.Statements(src, data, channel)
    local Player, err = ctx(src, channel, { branch = true, phone = true })
    if not Player then return err end
    local ref = Bank.Resolve(Player, data.account, 'view')
    if not ref then return fail('access') end
    local members
    if ref.id and Bank.Role(Player, ref.id) == 'manage' then
        members = {}
        for cid, m in pairs(Bank.Members[ref.id] or {}) do
            members[#members + 1] = { citizenid = cid, name = m.name, role = m.role, limit = m.daily_limit }
        end
    end
    return { statements = Bank.Statements(Bank.Ref(ref), 60), members = members }
end
