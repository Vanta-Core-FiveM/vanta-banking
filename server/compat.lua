-- qb-banking's exports, for resources written for it (society money, paychecks, bills). Account names
-- are job or gang names, as before. Also /givecash.

local function society(name)
    if type(name) ~= 'string' then return nil end
    return Bank.OwnedBy('job', name)[1] or Bank.OwnedBy('gang', name)[1]
end

local function addMoney(accountName, amount, reason)
    local row = society(accountName)
    amount = Bank.Amount(amount)
    if not row or not amount then return false end
    return Bank.Move(nil, { id = row.id }, amount, { kind = 'deposit', reason = reason or 'External deposit' })
end

local function removeMoney(accountName, amount, reason)
    local row = society(accountName)
    amount = Bank.Amount(amount)
    if not row or not amount then return false end
    return Bank.Move({ id = row.id }, nil, amount, { kind = 'withdraw', reason = reason or 'External withdrawal' })
end

local function getAccount(accountName)
    local row = society(accountName)
    if not row then return nil end
    return { account_name = row.owner, account_balance = row.balance, account_type = row.type, number = row.number }
end

exports('AddMoney', addMoney)
exports('AddGangMoney', addMoney)
exports('RemoveMoney', removeMoney)
exports('RemoveGangMoney', removeMoney)
exports('GetAccount', getAccount)
exports('GetGangAccount', getAccount)
exports('GetAccountBalance', function(accountName)
    local row = society(accountName)
    return row and row.balance or 0
end)
exports('CreateJobAccount', function(name, balance)
    local row = Bank.Society(name, 'job')
    if row and (tonumber(balance) or 0) > 0 then addMoney(name, balance, 'Opening balance') end
    return row ~= nil
end)
exports('CreateGangAccount', function(name, balance)
    local row = Bank.Society(name, 'gang')
    if row and (tonumber(balance) or 0) > 0 then addMoney(name, balance, 'Opening balance') end
    return row ~= nil
end)
-- Statements are written automatically now; kept so callers don't error
exports('CreateBankStatement', function() return true end)

-- Server code can move money between any two ends directly
exports('Move', function(from, to, amount, opts) return Bank.Move(from, to, Bank.Amount(amount) or 0, opts) end)

-- ── /givecash ──────────────────────────────────────────────────────────────

Core.Commands.Add('givecash', Lang:t('commands.givecash'), { { name = 'id', help = Lang:t('commands.player_id') }, { name = 'amount', help = Lang:t('commands.amount') } }, true, function(source, args)
    local src = source
    local Player = Core.Functions.GetPlayer(src)
    local target = Core.Functions.GetPlayer(tonumber(args[1]) or -1)
    if not Player or not target or target.PlayerData.source == src then return Bank.Notify(src, Lang:t('error.no_player'), 'error') end
    local here, there = Bank.Coords(src), Bank.Coords(target.PlayerData.source)
    if not here or not there or #(here - there) > Config.GiveCashDistance then return Bank.Notify(src, Lang:t('error.too_far'), 'error') end
    local amount = Bank.Amount(args[2])
    if not amount then return Bank.Notify(src, Lang:t('error.amount'), 'error') end
    if not Bank.RateLimit(src, 'givecash', 1) then return end
    if not Bank.Move({ cash = src }, { cash = target.PlayerData.source }, amount, { reason = 'Cash handed over' }) then
        return Bank.Notify(src, Lang:t('error.cash'), 'error')
    end
    Bank.Notify(src, Lang:t('success.gave', { amount = amount }), 'success')
    Bank.Notify(target.PlayerData.source, Lang:t('success.got', { amount = amount }), 'success')
end)
