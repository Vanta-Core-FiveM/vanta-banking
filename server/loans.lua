-- Loans and credit score, and savings interest.
--
-- How much you can borrow, and at what interest, depends on your credit score (Config.Loans.Tiers). The
-- loan plus interest is repaid in Config.Loans.Installments payments, taken from checking every
-- Config.Loans.IntervalMinutes (online or not). A payment that can't be made adds a fee and costs score;
-- too many in a row and the loan defaults (it keeps collecting). Paying on time and paying off raise it.

local function fail(key) return { error = key } end

local function tierFor(score)
    for _, tier in ipairs(Config.Loans.Tiers) do
        if score >= tier.minScore then return tier end
    end
end

local function activeLoan(citizenid)
    return MySQL.single.await([[SELECT id, principal, owed, installment, rate, missed, status, UNIX_TIMESTAMP(next_due) * 1000 AS due
        FROM vbank_loans WHERE citizenid = ? AND status IN ('active', 'defaulted') ORDER BY id DESC LIMIT 1]], { citizenid })
end

function Ops.Loans(src)
    local Player = Core.Functions.GetPlayer(src)
    if not Player then return fail('error') end
    local cid = Player.PlayerData.citizenid
    local score = Bank.Score(cid)
    local tier = tierFor(score)
    return {
        score = score,
        min = Config.Credit.Min, max = Config.Credit.Max,
        offer = tier and { max = tier.max, rate = tier.rate, installments = Config.Loans.Installments, every = Config.Loans.IntervalMinutes } or nil,
        loan = activeLoan(cid),
    }
end

function Ops.TakeLoan(src, data, channel)
    if channel ~= 'branch' then return fail('branch_only') end
    local Player = Core.Functions.GetPlayer(src)
    if not Player or not Bank.AtBranch(src) then return fail('not_at_branch') end
    if not Bank.RateLimit(src, 'loan', 5) then return fail('slow') end
    local cid = Player.PlayerData.citizenid
    if activeLoan(cid) then return fail('has_loan') end
    local tier = tierFor(Bank.Score(cid))
    if not tier then return fail('no_credit') end
    local amount = Bank.Amount(data.amount, tier.max)
    if not amount then return fail('amount') end
    local owed = amount + math.floor(amount * tier.rate / 100)
    local installment = math.ceil(owed / Config.Loans.Installments)
    local id = MySQL.insert.await([[INSERT INTO vbank_loans (citizenid, principal, owed, installment, rate, next_due)
        VALUES (?, ?, ?, ?, ?, DATE_ADD(NOW(), INTERVAL ? MINUTE))]], { cid, amount, owed, installment, tier.rate, Config.Loans.IntervalMinutes })
    if not id then return fail('error') end
    Bank.Move(nil, { checking = cid }, amount, { kind = 'loan', reason = 'Loan', actor = cid })
    TriggerEvent('qb-log:server:CreateLog', 'banking', 'Loan', 'green', ('%s (%s) took a loan of $%d'):format(Bank.Name(Player), cid, amount))
    return { ok = true }
end

local function finishIfPaid(loanId, citizenid)
    local owed = MySQL.scalar.await('SELECT owed FROM vbank_loans WHERE id = ?', { loanId })
    if owed and owed <= 0 then
        MySQL.update.await("UPDATE vbank_loans SET status = 'paid', owed = 0 WHERE id = ?", { loanId })
        Bank.AdjustScore(citizenid, Config.Credit.LoanPaidOff)
        return true
    end
    return false
end

function Ops.RepayLoan(src, data, channel)
    local Player = Core.Functions.GetPlayer(src)
    if not Player then return fail('error') end
    if channel == 'branch' and not Bank.AtBranch(src) then return fail('not_at_branch') end
    if not Bank.RateLimit(src, 'repay', 1) then return fail('slow') end
    local cid = Player.PlayerData.citizenid
    local loan = activeLoan(cid)
    if not loan then return fail('no_loan') end
    local amount = Bank.Amount(data.amount, loan.owed)
    if not amount then return fail('amount') end
    -- take it off what's owed first (so two repayments at once can't both count against the same debt)
    local changed = MySQL.update.await('UPDATE vbank_loans SET owed = owed - ? WHERE id = ? AND owed >= ?', { amount, loan.id, amount })
    if not changed or changed < 1 then return fail('amount') end
    if not Bank.Move({ checking = cid }, nil, amount, { kind = 'repayment', reason = 'Loan repayment', actor = cid }) then
        MySQL.update.await('UPDATE vbank_loans SET owed = owed + ? WHERE id = ?', { amount, loan.id })
        return fail('funds')
    end
    finishIfPaid(loan.id, cid)
    return { ok = true }
end

-- Payments: collected every minute for loans that are due
local function collect()
    local due = MySQL.query.await("SELECT id, citizenid, owed, installment, missed, status FROM vbank_loans WHERE status IN ('active', 'defaulted') AND next_due <= NOW()") or {}
    for _, loan in ipairs(due) do
        local payment = math.min(loan.installment, loan.owed)
        if payment > 0 and Bank.Move({ checking = loan.citizenid }, nil, payment, { kind = 'repayment', reason = 'Loan payment' }) then
            MySQL.update.await('UPDATE vbank_loans SET owed = owed - ?, missed = 0, next_due = DATE_ADD(NOW(), INTERVAL ? MINUTE) WHERE id = ?',
                { payment, Config.Loans.IntervalMinutes, loan.id })
            if not finishIfPaid(loan.id, loan.citizenid) then Bank.AdjustScore(loan.citizenid, Config.Credit.OnTimePayment) end
        else
            local missed = loan.missed + 1
            local default = missed >= Config.Loans.MaxMissed and loan.status == 'active'
            MySQL.update.await([[UPDATE vbank_loans SET owed = owed + FLOOR(owed * ? / 100), missed = ?, status = ?,
                next_due = DATE_ADD(NOW(), INTERVAL ? MINUTE) WHERE id = ?]],
                { Config.Loans.MissedFeePercent, missed, default and 'defaulted' or loan.status, Config.Loans.IntervalMinutes, loan.id })
            Bank.AdjustScore(loan.citizenid, default and Config.Credit.Default or Config.Credit.MissedPayment)
            local Player = Core.Functions.GetPlayerByCitizenId(loan.citizenid)
            if Player then Bank.Notify(Player.PlayerData.source, Lang:t(default and 'info.loan_default' or 'info.loan_missed'), 'error') end
        end
    end
end

CreateThread(function()
    while true do
        Wait(60 * 1000)
        if Bank.Ready then collect() end
    end
end)
Bank.CollectLoans = collect

-- ── Savings interest ───────────────────────────────────────────────────────

local function payInterest()
    for id, row in pairs(Bank.Accounts) do
        if row.type == 'savings' and row.balance > 0 and row.frozen ~= 1 and row.frozen ~= true then
            local interest = math.floor(math.min(row.balance, Config.Savings.MaxInterestBalance) * Config.Savings.Rate / 100)
            if interest >= 1 then Bank.Move(nil, { id = id }, interest, { kind = 'interest', reason = 'Interest' }) end
        end
    end
end
Bank.PayInterest = payInterest

CreateThread(function()
    while true do
        Wait(Config.Savings.IntervalMinutes * 60 * 1000)
        if Bank.Ready then payInterest() end
    end
end)
