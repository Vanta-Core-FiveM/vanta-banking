-- The entry points for the bank page and the phone. Each action is an Ops function (accounts.lua,
-- cards.lua, invoices.lua, loans.lua) and checks where it may be used ('branch' or 'phone') itself.

local BRANCH = {
    Deposit = true, Withdraw = true, Transfer = true, OpenAccount = true, Rename = true, Close = true,
    SetMember = true, RemoveMember = true, Statements = true,
    OrderCard = true, Cards = true, FreezeCard = true, ChangePin = true,
    Invoices = true, PayInvoice = true, CancelInvoice = true,
    Loans = true, TakeLoan = true, RepayLoan = true,
}

-- vanta-phone can do these (it checks the player has a phone before calling)
local PHONE = {
    Transfer = true, Rename = true, SetMember = true, RemoveMember = true, Statements = true,
    Cards = true, FreezeCard = true,
    Invoices = true, PayInvoice = true, CancelInvoice = true,
    Loans = true, RepayLoan = true,
}

local function overview(src)
    local Player = Core.Functions.GetPlayer(src)
    if not Player then return nil end
    local loans = Ops.Loans(src)
    local invoices = Ops.Invoices(src)
    local unpaid = 0
    for _, inv in ipairs(invoices.invoices or {}) do if inv.status == 'unpaid' then unpaid += 1 end end
    return {
        name = Bank.Name(Player),
        cash = Player.PlayerData.money.cash or 0,
        accounts = Bank.AccountsFor(Player),
        score = loans.score, scoreMin = loans.min, scoreMax = loans.max,
        unpaid = unpaid,
        loan = loans.loan,
        limits = { maxShared = Config.Accounts.MaxShared, maxSavings = Config.Accounts.MaxSavings, cardFee = Config.Cards.Fee, savingsRate = Config.Savings.Rate },
    }
end

Core.Functions.CreateCallback('vanta-banking:server:Overview', function(source, cb)
    if not Bank.Ready then return cb({ error = 'not_ready' }) end
    if not Bank.AtBranch(source) then return cb({ error = 'not_at_branch' }) end
    cb(overview(source))
end)

Core.Functions.CreateCallback('vanta-banking:server:Branch', function(source, cb, action, data)
    if not Bank.Ready then return cb({ error = 'not_ready' }) end
    if not BRANCH[action] then return cb({ error = 'error' }) end
    local ok, result = pcall(Ops[action], source, type(data) == 'table' and data or {}, 'branch')
    if not ok then
        print(('^1vanta-banking: %s failed: %s^0'):format(action, result))
        return cb({ error = 'error' })
    end
    cb(result)
end)

-- For vanta-phone (server side): exports['vanta-banking']:Phone(source, action, data)
exports('Phone', function(src, action, data)
    if not Bank.Ready then return { error = 'not_ready' } end
    if action == 'Overview' then return overview(src) end
    if not PHONE[action] then return { error = 'error' } end
    local ok, result = pcall(Ops[action], src, type(data) == 'table' and data or {}, 'phone')
    if not ok then
        print(('^1vanta-banking: phone %s failed: %s^0'):format(action, result))
        return { error = 'error' }
    end
    return result
end)

exports('GetStatements', function(src, limit)
    local Player = Core.Functions.GetPlayer(src)
    return Player and Bank.Statements('checking:' .. Player.PlayerData.citizenid, limit or 50) or {}
end)
