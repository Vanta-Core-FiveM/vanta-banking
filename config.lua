Config = {}

Config.UseTarget = GetConvar('UseTarget', 'true') ~= 'false' and GetResourceState('vanta-target') ~= 'missing' -- vanta-target at branches and ATMs (on by default; `setr UseTarget false` for [E] prompts)

-- ── Branches (everything) and ATMs (cash in and out with a card) ───────────
Config.Branches = {
    { label = 'Fleeca Bank', coords = vector3(149.05, -1041.3, 29.37) },
    { label = 'Fleeca Bank', coords = vector3(313.32, -280.03, 54.17) },
    { label = 'Fleeca Bank', coords = vector3(-351.94, -50.72, 49.04) },
    { label = 'Fleeca Bank', coords = vector3(-1212.68, -331.83, 37.78) },
    { label = 'Fleeca Bank', coords = vector3(-2961.67, 482.31, 15.7) },
    { label = 'Fleeca Bank', coords = vector3(1175.64, 2707.71, 38.09) },
    { label = 'Pacific Standard', coords = vector3(247.65, 223.87, 106.29) },
    { label = 'Blaine County Savings', coords = vector3(-111.98, 6470.56, 31.63) },
}
Config.BranchDistance = 6.0 -- how close you must be to a branch (checked on the server)
Config.Blip = { name = 'Bank', sprite = 108, color = 2, scale = 0.55 }

Config.ATMModels = { 'prop_atm_01', 'prop_atm_02', 'prop_atm_03', 'prop_fleeca_atm' }
Config.ATM = {
    DailyLimit = 5000,     -- most a card can take out of ATMs per day (per account holder)
    Fee = 2,               -- per ATM withdrawal
    QuickAmounts = { 50, 100, 200, 500, 1000 },
}

-- ── Accounts ───────────────────────────────────────────────────────────────
Config.Accounts = {
    MaxShared = 2,         -- shared accounts a character can own
    MaxSavings = 1,
    MaxMembers = 10,       -- people per shared or business account
    NumberPrefix = 'VB',   -- account numbers look like VB12345678
}

-- ── Cards ──────────────────────────────────────────────────────────────────
Config.Cards = {
    Item = 'bank_card',
    Fee = 50,              -- ordering a card (from checking)
    MaxCards = 3,          -- cards per character
    MaxPinTries = 3,       -- wrong PINs in a row before the card is frozen
}

-- ── Savings ────────────────────────────────────────────────────────────────
Config.Savings = {
    Rate = 0.25,           -- percent added each interval
    IntervalMinutes = 60,
    MaxInterestBalance = 250000, -- interest is paid on at most this much
}

-- ── Invoices and fines ─────────────────────────────────────────────────────
Config.Invoices = {
    -- jobs that can bill people (/invoice [id] [amount] [reason]); money goes to the job's account
    Jobs = { ambulance = true, mechanic = true, taxi = true, tow = true, lawyer = true },
    -- jobs that can fine people (/fine [id] [amount] [reason]); fines go to this job's account
    FineJobs = { police = true },
    FineAccount = 'police',
    MaxAmount = 100000,
    DueHours = 24,         -- real hours before a late fee is added
    LateFeePercent = 10,
    Distance = 5.0,        -- how close you must be to bill someone
}

-- ── Loans and credit score ─────────────────────────────────────────────────
Config.Loans = {
    -- by credit score: the most you can borrow and the total interest
    Tiers = {
        { minScore = 750, max = 150000, rate = 8 },
        { minScore = 650, max = 75000, rate = 12 },
        { minScore = 550, max = 25000, rate = 18 },
        { minScore = 450, max = 5000, rate = 25 },
    },
    Installments = 10,      -- the loan is repaid in this many payments
    IntervalMinutes = 60,   -- one payment is taken from checking this often
    MissedFeePercent = 5,   -- added to what's owed when a payment fails
    MaxMissed = 3,          -- missed payments in a row before the loan defaults
}

Config.Credit = {
    Start = 600, Min = 300, Max = 850,
    OnTimePayment = 4, LoanPaidOff = 25, MissedPayment = -20, Default = -100,
    InvoicePaidOnTime = 2, InvoiceLate = -10,
}

-- Cash handed to someone next to you
Config.GiveCashDistance = 3.0
