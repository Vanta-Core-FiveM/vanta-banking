-- Security and behaviour tests for vanta-banking's server code, run with stock Lua 5.4 against fake
-- natives, a fake Vanta Core, a fake inventory and a small in-memory stand-in for the database.
-- Usage (from the repo root): lua tools/test_server.lua
local failures, passes = 0, 0
local realPrint = print
local function check(name, cond, detail)
    if cond then passes = passes + 1 else
        failures = failures + 1
        realPrint('FAIL ' .. name .. (detail ~= nil and (': ' .. tostring(detail)) or ''))
    end
end
print = function() end

local function loadFile(path)
    local f = assert(io.open(path, 'rb'))
    local src = f:read('a'):gsub('`([^`\n]*)`', "joaat('%1')"):gsub('([%w_%.%[%]\'"]+)%s*([%+%-%*/])=%s*', '%1 = %1 %2 ')
    f:close()
    assert(load(src, '@' .. path, 't'))()
end

-- ── natives ──
local V = {}
V.__sub = function(a, b) return vector3(a.x - b.x, a.y - b.y, a.z - b.z) end
V.__len = function(v) return math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z) end
function vector3(x, y, z) return setmetatable({ x = x, y = y, z = z }, V) end
function joaat(s) return #s end
function GetHashKey(s) local h = 0 for i = 1, #s do h = (h * 31 + s:byte(i)) % 4294967296 end return h end
local now = 0
function GetGameTimer() return now end
function CreateThread() end
function Wait() end
function SetTimeout() end
function GetConvar(_, d) return d end
function GetCurrentResourceName() return 'vanta-banking' end
function GetResourceState() return 'missing' end
local positions = {}
function GetPlayerPed(src) return positions[src] and src or 0 end
function GetEntityCoords(ped) return positions[ped] end
local sent = {}
function TriggerClientEvent(name, target, ...) sent[#sent + 1] = { name = name, target = target, args = { ... } } end
local handlers = {}
function AddEventHandler(name, fn) handlers[name] = handlers[name] or {} table.insert(handlers[name], fn) end
function TriggerEvent(name, ...) for _, fn in ipairs(handlers[name] or {}) do fn(...) end end
local net = {}
function RegisterNetEvent(name, fn) net[name] = fn end
json = { encode = function() return '{}' end }

-- ── a tiny database ──
local db = { accounts = {}, members = {}, ledger = {}, cards = {}, daily = {}, invoices = {}, loans = {}, credit = {}, players = {} }
local seq = { accounts = 0, cards = 0, invoices = 0, loans = 0, ledger = 0 }
local clock = 1000000 -- seconds, for due dates
local function nextId(t) seq[t] = seq[t] + 1 return seq[t] end
local function norm(sql) return (sql:gsub('%s+', ' ')) end
local function copy(t) local c = {} for k, v in pairs(t) do c[k] = v end return c end

local Q = {}
local function query(sql, p)
    sql = norm(sql)
    p = p or {}
    if sql:find('^SELECT id, number, type, owner, label, balance, frozen FROM vbank_accounts') then
        local out = {} for _, r in pairs(db.accounts) do out[#out + 1] = copy(r) end return out
    elseif sql:find('FROM vbank_members$') or sql:find('^SELECT account_id, citizenid') then
        return {}
    elseif sql:find('FROM vbank_ledger WHERE account = %?') then
        local out = {}
        for i = #db.ledger, 1, -1 do
            local r = db.ledger[i]
            if r.account == p[1] then out[#out + 1] = copy(r) end
            if #out >= p[2] then break end
        end
        return out
    elseif sql:find('^SELECT id, number, account, frozen FROM vbank_cards WHERE citizenid') then
        local out = {} for _, c in pairs(db.cards) do if c.citizenid == p[1] then out[#out + 1] = copy(c) end end
        table.sort(out, function(a, b) return a.id < b.id end) return out
    elseif sql:find('FROM vbank_invoices WHERE recipient = %?') then
        local out = {} for _, i in pairs(db.invoices) do if i.recipient == p[1] then out[#out + 1] = copy(i) end end return out
    elseif sql:find('FROM vbank_invoices WHERE sender = %?') then
        local out = {} for _, i in pairs(db.invoices) do if i.sender == p[1] and i.status == 'unpaid' then out[#out + 1] = copy(i) end end return out
    elseif sql:find("FROM vbank_invoices WHERE status = 'unpaid' AND late = 0 AND due_at < NOW") then
        local out = {} for _, i in pairs(db.invoices) do if i.status == 'unpaid' and i.late == 0 and i.due_at < clock then out[#out + 1] = copy(i) end end return out
    elseif sql:find("FROM vbank_loans WHERE status IN %('active', 'defaulted'%) AND next_due <= NOW") then
        local out = {} for _, l in pairs(db.loans) do if (l.status == 'active' or l.status == 'defaulted') and l.next_due <= clock then out[#out + 1] = copy(l) end end return out
    end
    error('unhandled query: ' .. sql)
end

local function single(sql, p)
    sql = norm(sql)
    if sql:find('FROM players WHERE') then
        for cid, pl in pairs(db.players) do if pl.account == p[1] or pl.phone == p[2] then return { citizenid = cid } end end
        return nil
    elseif sql:find('FROM vbank_cards WHERE id = %?') then
        return db.cards[p[1]] and copy(db.cards[p[1]])
    elseif sql:find('FROM vbank_invoices WHERE id = %?') then
        local i = db.invoices[p[1]] return i and copy(i)
    elseif sql:find('FROM vbank_loans WHERE citizenid = %?') then
        local best
        for _, l in pairs(db.loans) do if l.citizenid == p[1] and (l.status == 'active' or l.status == 'defaulted') and (not best or l.id > best.id) then best = l end end
        return best and copy(best)
    end
    error('unhandled single: ' .. sql)
end

local function scalar(sql, p)
    sql = norm(sql)
    if sql:find('^SELECT 1 FROM vbank_accounts WHERE number') then
        for _, r in pairs(db.accounts) do if r.number == p[1] then return 1 end end return nil
    elseif sql:find('^SELECT balance FROM vbank_accounts WHERE id') then
        return db.accounts[p[1]] and db.accounts[p[1]].balance
    elseif sql:find('^SELECT amount FROM vbank_daily') then
        return db.daily[p[1] .. '|' .. p[2]]
    elseif sql:find('^SELECT score FROM vbank_credit') then
        return db.credit[p[1]]
    elseif sql:find('^SELECT COUNT%(%*%) FROM vbank_cards') then
        local n = 0 for _, c in pairs(db.cards) do if c.citizenid == p[1] then n = n + 1 end end return n
    elseif sql:find('^SELECT 1 FROM vbank_cards WHERE number') then
        for _, c in pairs(db.cards) do if c.number == p[1] then return 1 end end return nil
    elseif sql:find('^SELECT 1 FROM vbank_cards WHERE account') then
        for _, c in pairs(db.cards) do if c.account == p[1] then return 1 end end return nil
    elseif sql:find('^SELECT owed FROM vbank_loans WHERE id') then
        return db.loans[p[1]] and db.loans[p[1]].owed
    end
    error('unhandled scalar: ' .. sql)
end

local function insert(sql, p)
    sql = norm(sql)
    if sql:find('^INSERT INTO vbank_accounts') then
        local id = nextId('accounts')
        db.accounts[id] = { id = id, number = p[1], type = p[2], owner = p[3], label = p[4], balance = p[5], frozen = 0 }
        return id
    elseif sql:find('^INSERT INTO vbank_ledger') then
        db.ledger[#db.ledger + 1] = { account = p[1], actor = p[2], actor_name = p[3], amount = p[4], balance = p[5], kind = p[6], reason = p[7], counterparty = p[8] }
        return #db.ledger
    elseif sql:find('^INSERT INTO vbank_cards') then
        local id = nextId('cards')
        db.cards[id] = { id = id, number = p[1], citizenid = p[2], account = p[3], pin_salt = p[4], pin_hash = p[5], frozen = 0, failed = 0 }
        return id
    elseif sql:find('^INSERT INTO vbank_invoices') then
        local id = nextId('invoices')
        db.invoices[id] = { id = id, kind = p[1], sender_type = p[2], sender = p[3], sender_name = p[4], recipient = p[5], amount = p[6], reason = p[7], status = 'unpaid', late = 0, due_at = clock + p[8] * 3600 }
        return id
    elseif sql:find('^INSERT INTO vbank_loans') then
        local id = nextId('loans')
        db.loans[id] = { id = id, citizenid = p[1], principal = p[2], owed = p[3], installment = p[4], rate = p[5], missed = 0, status = 'active', next_due = clock + p[6] * 60 }
        return id
    end
    error('unhandled insert: ' .. sql)
end

local function update(sql, p)
    sql = norm(sql)
    if sql:find('SET balance = balance %+ %? WHERE id') then
        local r = db.accounts[p[2]] if not r then return 0 end r.balance = r.balance + p[1] return 1
    elseif sql:find('SET balance = balance %- %? WHERE id = %? AND balance >= %? AND frozen = 0') then
        local r = db.accounts[p[2]]
        if not r or r.balance < p[3] or r.frozen == 1 then return 0 end
        r.balance = r.balance - p[1] return 1
    elseif sql:find('^UPDATE vbank_accounts SET label') then
        db.accounts[p[2]].label = p[1] return 1
    elseif sql:find('^UPDATE vbank_cards SET frozen = %?, failed = 0 WHERE id = %? AND citizenid') then
        local c = db.cards[p[2]] if not c or c.citizenid ~= p[3] then return 0 end c.frozen = p[1] c.failed = 0 return 1
    elseif sql:find('^UPDATE vbank_cards SET pin_salt') then
        local c = db.cards[p[3]] if not c or c.citizenid ~= p[4] then return 0 end c.pin_salt, c.pin_hash, c.failed = p[1], p[2], 0 return 1
    elseif sql:find('^UPDATE vbank_cards SET failed = %?, frozen = %?') then
        local c = db.cards[p[3]] c.failed, c.frozen = p[1], p[2] return 1
    elseif sql:find('^UPDATE vbank_cards SET failed = 0') then
        db.cards[p[1]].failed = 0 return 1
    elseif sql:find("SET status = 'paying' WHERE id = %? AND status = 'unpaid'") then
        local i = db.invoices[p[1]] if not i or i.status ~= 'unpaid' then return 0 end i.status = 'paying' return 1
    elseif sql:find("SET status = 'unpaid' WHERE id") then
        db.invoices[p[1]].status = 'unpaid' return 1
    elseif sql:find("SET status = 'paid'") and sql:find('vbank_invoices') then
        db.invoices[p[1]].status = 'paid' return 1
    elseif sql:find("SET status = 'cancelled'") then
        local i = db.invoices[p[1]] if i.status ~= 'unpaid' then return 0 end i.status = 'cancelled' return 1
    elseif sql:find('SET amount = amount %+ FLOOR') then
        local i = db.invoices[p[2]] if i.late == 1 then return 0 end i.amount = i.amount + math.floor(i.amount * p[1] / 100) i.late = 1 return 1
    elseif sql:find('SET owed = owed %- %? WHERE id = %? AND owed >= %?') then
        local l = db.loans[p[2]] if l.owed < p[3] then return 0 end l.owed = l.owed - p[1] return 1
    elseif sql:find('SET owed = owed %+ %? WHERE id') then
        db.loans[p[2]].owed = db.loans[p[2]].owed + p[1] return 1
    elseif sql:find("SET status = 'paid', owed = 0") then
        db.loans[p[1]].status = 'paid' db.loans[p[1]].owed = 0 return 1
    elseif sql:find('SET owed = owed %- %?, missed = 0') then
        local l = db.loans[p[3]] l.owed = l.owed - p[1] l.missed = 0 l.next_due = clock + p[2] * 60 return 1
    elseif sql:find('SET owed = owed %+ FLOOR') then
        local l = db.loans[p[5]] l.owed = l.owed + math.floor(l.owed * p[1] / 100) l.missed = p[2] l.status = p[3] l.next_due = clock + p[4] * 60 return 1
    end
    error('unhandled update: ' .. sql)
end

local function prepare(sql, p)
    sql = norm(sql)
    if sql:find('^INSERT INTO vbank_daily') then
        local key = p[1] .. '|' .. p[2] db.daily[key] = (db.daily[key] or 0) + p[3]
    elseif sql:find('^INSERT INTO vbank_credit') then
        db.credit[p[1]] = p[2]
    elseif sql:find('^INSERT INTO vbank_members') then
        db.members[p[1] .. '|' .. p[2]] = { role = p[4], limit = p[5] }
    elseif sql:find('^DELETE FROM vbank_members WHERE account_id = %? AND citizenid') then
        db.members[p[1] .. '|' .. p[2]] = nil
    elseif sql:find('^DELETE FROM vbank_members WHERE account_id') then
    elseif sql:find('^DELETE FROM vbank_accounts') then
        if db.accounts[p[1]] and db.accounts[p[1]].balance == 0 then db.accounts[p[1]] = nil end
    else
        error('unhandled prepare: ' .. sql)
    end
    return 1
end

MySQL = {
    query = { await = query }, single = { await = single }, scalar = { await = scalar },
    insert = setmetatable({ await = insert }, { __call = function(_, s, p) return insert(s, p) end }),
    update = { await = update }, prepare = { await = prepare },
}

-- ── fake inventory and core ──
local items = {}
local inv = {}
function inv:AddItem(src, name, n, slot, info) local list = items[src] list[#list + 1] = { name = name, slot = #list + 1, info = info } return true end
function inv:GetItemBySlot(src, slot) return items[src][slot] end
function inv:GetItemsByName(src, name) local out = {} for _, it in ipairs(items[src]) do if it.name == name then out[#out + 1] = it end end return out end

local players, byCid, callbacks, commands, useable = {}, {}, {}, {}, {}
local Core = {
    Config = { Integrations = { Inventory = 'vanta-inventory' } },
    Shared = { Items = setmetatable({}, { __index = function(_, k) return { name = k } end }), Jobs = { police = { label = 'Law Enforcement' }, ambulance = { label = 'EMS' }, unemployed = {} }, Gangs = {} },
    Functions = {}, Commands = {},
}
function Core.Functions.GetPlayer(src) return players[src] end
function Core.Functions.GetPlayerByCitizenId(cid) return byCid[cid] end
function Core.Functions.GetOfflinePlayerByCitizenId() return nil end
function Core.Functions.GetPlayerByPhone(n) for _, p in pairs(players) do if p.PlayerData.charinfo.phone == n then return p end end end
function Core.Functions.GetPlayerByAccount(n) for _, p in pairs(players) do if p.PlayerData.charinfo.account == n then return p end end end
function Core.Functions.CreateCallback(name, fn) callbacks[name] = fn end
function Core.Functions.CreateUseableItem(name, fn) useable[name] = fn end
function Core.Commands.Add(name, _, _, _, fn) commands[name] = fn end
exports = setmetatable({}, {
    __call = function(_, name, fn) _G['export_' .. name] = fn end,
    __index = function(_, name)
        if name == 'vanta-core' then return { GetCoreObject = function() return Core end, ExecuteSqlFile = function() return true end } end
        if name == 'vanta-inventory' then return inv end
    end,
})

local function newPlayer(src, cid, opts)
    opts = opts or {}
    local p = { PlayerData = { source = src, citizenid = cid, charinfo = { firstname = 'F' .. src, lastname = 'L', phone = '555' .. src, account = 'US0' .. src },
        money = { cash = opts.cash or 1000, bank = opts.bank or 5000 }, job = opts.job or { name = 'unemployed' }, gang = { name = 'none' } }, Functions = {} }
    function p.Functions.AddMoney(kind, n) p.PlayerData.money[kind] = p.PlayerData.money[kind] + n return true end
    function p.Functions.RemoveMoney(kind, n) p.PlayerData.money[kind] = p.PlayerData.money[kind] - n return true end
    function p.Functions.Save() end
    players[src], byCid[cid] = p, p
    items[src] = {}
    positions[src] = opts.pos or vector3(0, 0, 0)
    db.players[cid] = { account = p.PlayerData.charinfo.account, phone = p.PlayerData.charinfo.phone }
    return p
end

local function cb(src, name, ...)
    local result
    callbacks[name](src, function(r) result = r end, ...)
    return result
end
local function branch(src, action, data) return cb(src, 'vanta-banking:server:Branch', action, data or {}) end

if io.open('../vanta-core/shared/locale.lua') then loadFile('../vanta-core/shared/locale.lua') else
    Locale = { new = function() return { t = function(_, k) return k end } end }
end
loadFile('locales/en.lua')
loadFile('config.lua')
for _, f in ipairs({ 'server/main.lua', 'server/accounts.lua', 'server/cards.lua', 'server/invoices.lua', 'server/loans.lua', 'server/ui.lua', 'server/compat.lua' }) do loadFile(f) end
-- run the startup thread's work by hand
Bank.Ready = true
Bank.Society('police', 'job')
Bank.Society('ambulance', 'job')

local BRANCH = Config.Branches[1].coords
local AT_BANK = vector3(BRANCH.x, BRANCH.y, BRANCH.z)
local FAR = vector3(3000, 3000, 30)

local A = newPlayer(1, 'A', { pos = AT_BANK })
local B = newPlayer(2, 'B', { pos = AT_BANK })

-- ── branch only ──
positions[1] = FAR
check('the bank only opens at a branch', cb(1, 'vanta-banking:server:Overview').error == 'not_at_branch')
check('deposits need a branch', branch(1, 'Deposit', { account = 'checking', amount = 100 }).error == 'not_at_branch')
positions[1] = AT_BANK
check('the bank opens at a branch', cb(1, 'vanta-banking:server:Overview').name == 'F1 L')

-- ── cash in and out ──
check('deposit', branch(1, 'Deposit', { account = 'checking', amount = 400 }).ok and A.PlayerData.money.cash == 600 and A.PlayerData.money.bank == 5400)
check('deposit more cash than you have', branch(1, 'Deposit', { account = 'checking', amount = 99999 }).error == 'cash')
check('negative amounts refused', branch(1, 'Withdraw', { account = 'checking', amount = -500 }).error == 'amount')
check('fractional amounts refused', branch(1, 'Withdraw', { account = 'checking', amount = 0.4 }).error == 'amount')
check('withdraw', branch(1, 'Withdraw', { account = 'checking', amount = 400 }).ok and A.PlayerData.money.cash == 1000)
check('withdraw more than the balance', branch(1, 'Withdraw', { account = 'checking', amount = 999999 }).error == 'funds' and A.PlayerData.money.bank == 5000)

-- ── accounts and access ──
local opened = branch(1, 'OpenAccount', { kind = 'shared', label = 'Crew', amount = 1000 })
check('open a shared account with an opening deposit', opened.ok and Bank.Get(opened.account).balance == 1000 and A.PlayerData.money.bank == 4000)
local shared = opened.account
check('someone else can\'t withdraw from it (the old resource only checked job and gang accounts)', branch(2, 'Withdraw', { account = shared, amount = 100 }).error == 'access')
check('someone else can\'t transfer out of it', branch(2, 'Transfer', { from = shared, to = 'US02', amount = 100 }).error == 'access')
check('someone else can\'t rename it', branch(2, 'Rename', { account = shared, label = 'Mine now' }).error == 'access')
check('someone else can\'t add themselves', branch(2, 'SetMember', { account = shared, player = 2, role = 'manage' }).error == 'access')
check('the owner adds a member with a daily limit', branch(1, 'SetMember', { account = shared, player = 2, role = 'withdraw', limit = 300 }).ok)
check('the member can withdraw within the limit', branch(2, 'Withdraw', { account = shared, amount = 200 }).ok)
check('the member\'s daily limit is enforced', branch(2, 'Withdraw', { account = shared, amount = 200 }).error == 'member_limit')
check('members can\'t remove others or manage', branch(2, 'RemoveMember', { account = shared, citizenid = 'B' }).error == 'access')

-- ── job accounts (the old resource let any boss of any job withdraw from any job account) ──
local police = Bank.OwnedBy('job', 'police')[1]
local emsBoss = newPlayer(3, 'C', { pos = AT_BANK, job = { name = 'ambulance', isboss = true, onduty = true } })
Bank.Move(nil, { id = police.id }, 50000, { reason = 'seed' })
check('a boss of another job can\'t touch the police account', branch(3, 'Withdraw', { account = police.id, amount = 100 }).error == 'access')
local chief = newPlayer(4, 'D', { pos = AT_BANK, job = { name = 'police', isboss = true, onduty = true } })
check('the police boss can', branch(4, 'Withdraw', { account = police.id, amount = 100 }).ok)
check('business accounts are named after the job', police.label == 'Law Enforcement')

-- ── transfers ──
check('transfer by account number', branch(1, 'Transfer', { from = 'checking', to = 'US02', amount = 250, reason = 'Rent' }).ok and B.PlayerData.money.bank == 5250)
now = now + 5000
check('transfer by phone number', branch(1, 'Transfer', { from = 'checking', to = '5552', amount = 50 }).ok and B.PlayerData.money.bank == 5300)
now = now + 5000
check('transfer to a missing account', branch(1, 'Transfer', { from = 'checking', to = 'NOPE', amount = 50 }).error == 'no_account')
now = now + 5000
check('transfer to the same account', branch(1, 'Transfer', { from = 'checking', toOwn = 'checking', amount = 50 }).error == 'same_account')
now = now + 5000
check('transfer more than you have', branch(1, 'Transfer', { from = 'checking', to = 'US02', amount = 999999 }).error == 'funds' and B.PlayerData.money.bank == 5300)
local before = #db.ledger
now = now + 5000
branch(1, 'Transfer', { from = 'checking', toOwn = shared, amount = 10 })
check('transfers write both sides to the ledger', #db.ledger == before + 2)

-- ── double spending ──
local acct = Bank.Create('savings', 'A', 'Test', 100)
db.accounts[acct.id].balance = 100
check('the same money can\'t be taken twice', Bank.Move({ id = acct.id }, nil, 80) == true and Bank.Move({ id = acct.id }, nil, 80) == false)

-- ── closing keeps the money ──
local bankBefore = A.PlayerData.money.bank
local leftover = Bank.Get(shared).balance
check('closing an account moves what\'s left to checking (the old one deleted it)', branch(1, 'Close', { account = shared }).ok and A.PlayerData.money.bank == bankBefore + leftover and Bank.Get(shared) == nil)

-- ── cards and ATMs ──
check('a card needs a 4 digit PIN', branch(1, 'OrderCard', { account = 'checking', pin = '12' }).error == 'pin_format')
bankBefore = A.PlayerData.money.bank
check('ordering a card charges the fee', branch(1, 'OrderCard', { account = 'checking', pin = '4321' }).ok and A.PlayerData.money.bank == bankBefore - Config.Cards.Fee)
local card = items[1][1]
check('the card item only carries an id (no PIN)', card and card.info.cardId and card.info.cardPin == nil and card.info.pin == nil)
check('the PIN is not stored in plain text', db.cards[card.info.cardId].pin_hash ~= '4321')
local slot = card.slot
check('a wrong PIN is refused', cb(1, 'vanta-banking:server:AtmLogin', slot, '0000').error == 'wrong_pin')
now = now + 2000
check('no ATM use without logging in', cb(1, 'vanta-banking:server:AtmWithdraw', 100).error == 'session')
local session = cb(1, 'vanta-banking:server:AtmLogin', slot, '4321')
check('the right PIN opens the account', session.balance == A.PlayerData.money.bank)
now = now + 2000
bankBefore = A.PlayerData.money.bank
local cashBefore = A.PlayerData.money.cash
cb(1, 'vanta-banking:server:AtmWithdraw', 100)
check('ATM withdrawal with fee', A.PlayerData.money.cash == cashBefore + 100 and A.PlayerData.money.bank == bankBefore - 100 - Config.ATM.Fee)
now = now + 2000
check('the ATM daily limit is enforced', cb(1, 'vanta-banking:server:AtmWithdraw', Config.ATM.DailyLimit).error == 'atm_limit' or cb(1, 'vanta-banking:server:AtmWithdraw', Config.ATM.DailyLimit).error == 'amount')

-- a stolen card: the thief needs the PIN, and three wrong guesses freeze it
items[2][9] = { name = 'bank_card', slot = 9, info = card.info }
for _ = 1, Config.Cards.MaxPinTries do
    now = now + 2000
    cb(2, 'vanta-banking:server:AtmLogin', 9, '1111')
end
now = now + 2000
check('three wrong PINs freeze the card', db.cards[card.info.cardId].frozen == 1 and cb(2, 'vanta-banking:server:AtmLogin', 9, '4321').error == 'card_frozen')
check('only the owner can unfreeze it', branch(2, 'FreezeCard', { card = card.info.cardId, frozen = false }).error == 'access')
check('the owner unfreezes it', branch(1, 'FreezeCard', { card = card.info.cardId, frozen = false }).ok and db.cards[card.info.cardId].frozen == 0)
now = now + 2000
check('a thief who knows the PIN can use the card', cb(2, 'vanta-banking:server:AtmLogin', 9, '4321').balance ~= nil)

-- ── invoices and fines ──
local medic = newPlayer(5, 'E', { pos = vector3(1, 0, 0), job = { name = 'ambulance', onduty = true, label = 'EMS' } })
positions[1] = vector3(0, 0, 0)
commands['invoice'](5, { '1', '300', 'Treatment' })
local invoice = db.invoices[1]
check('EMS can bill the player next to them', invoice and invoice.amount == 300 and invoice.recipient == 'A' and invoice.sender == 'ambulance')
commands['fine'](5, { '1', '300', 'Nope' })
check('EMS can\'t fine people', db.invoices[2] == nil)
positions[1] = FAR
now = now + 10000
commands['invoice'](5, { '1', '300', 'Far' })
check('you can\'t bill someone across the map', db.invoices[2] == nil)
commands['fine'](4, { '1', '200' })
check('police can\'t fine from across the map either', db.invoices[2] == nil)
positions[1] = AT_BANK
check('someone else can\'t pay your bill for you', branch(2, 'PayInvoice', { invoice = 1 }).error == 'no_invoice')
local emsAccount = Bank.OwnedBy('job', 'ambulance')[1]
local emsBefore = emsAccount.balance
local paidEvents = {}
AddEventHandler('vanta-banking:server:InvoicePaid', function(id) paidEvents[#paidEvents + 1] = id end)
check('paying a bill', branch(1, 'PayInvoice', { invoice = 1 }).ok and db.invoices[1].status == 'paid' and emsAccount.balance == emsBefore + 300)
check('paying a bill fires InvoicePaid with its id', #paidEvents == 1 and paidEvents[1] == 1)
now = now + 5000
check('a bill can\'t be paid twice', branch(1, 'PayInvoice', { invoice = 1 }).error == 'no_invoice')
check('a refused payment fires no InvoicePaid', #paidEvents == 1)
Bank.CreateInvoice({ kind = 'fine', senderType = 'job', sender = 'police', senderName = 'Police', recipient = 'B', amount = 500, reason = 'Speeding' })
clock = clock + 25 * 3600
local overdue = MySQL.query.await("SELECT id, recipient FROM vbank_invoices WHERE status = 'unpaid' AND late = 0 AND due_at < NOW()")
for _, i in ipairs(overdue) do MySQL.update.await('UPDATE vbank_invoices SET amount = amount + FLOOR(amount * ? / 100), late = 1 WHERE id = ? AND late = 0', { Config.Invoices.LateFeePercent, i.id }) end
check('late fee added once', db.invoices[2].amount == 550)

-- ── loans ──
local score = Bank.Score('A')
check('credit score is in range', score >= Config.Credit.Min and score <= Config.Credit.Max)
check('loans only at a branch', (function() positions[1] = FAR local r = branch(1, 'TakeLoan', { amount = 1000 }) positions[1] = AT_BANK return r.error end)() == 'not_at_branch')
check('can\'t borrow more than your score allows', branch(1, 'TakeLoan', { amount = 999999 }).error == 'amount')
bankBefore = A.PlayerData.money.bank
now = now + 10000
check('take a loan', branch(1, 'TakeLoan', { amount = 10000 }).ok and A.PlayerData.money.bank == bankBefore + 10000)
now = now + 10000
check('only one loan at a time', branch(1, 'TakeLoan', { amount = 1000 }).error == 'has_loan')
local loan = db.loans[1]
check('owed includes interest', loan.owed > 10000)
clock = clock + Config.Loans.IntervalMinutes * 60
local owedBefore = loan.owed
Bank.CollectLoans()
check('a payment is collected when due', loan.owed == owedBefore - loan.installment and Bank.Score('A') > score)
A.PlayerData.money.bank = 0
clock = clock + Config.Loans.IntervalMinutes * 60
owedBefore = loan.owed
Bank.CollectLoans()
check('a missed payment adds a fee and costs score', loan.owed > owedBefore and loan.missed == 1)
A.PlayerData.money.bank = 999999
now = now + 10000
check('repay more than owed is refused', branch(1, 'RepayLoan', { amount = loan.owed + 1 }).error == 'amount')
now = now + 10000
check('repay in full', branch(1, 'RepayLoan', { amount = loan.owed }).ok and db.loans[1].status == 'paid')

-- ── savings interest ──
local savings = Bank.Create('savings', 'B', 'Savings', 0)
db.accounts[savings.id].balance, savings.balance = 10000, 10000
Bank.PayInterest()
check('savings earn interest', Bank.Get(savings.id).balance == 10000 + math.floor(10000 * Config.Savings.Rate / 100))

-- ── qb-banking exports ──
local policeBefore = police.balance
check('AddMoney to a job account', _G.export_AddMoney('police', 500, 'test') and police.balance == policeBefore + 500)
check('RemoveMoney can\'t overdraw', _G.export_RemoveMoney('police', 99999999) == false)
check('GetAccountBalance', _G.export_GetAccountBalance('police') == police.balance)

-- ── phone ──
check('phone can transfer', _G.export_Phone(1, 'Transfer', { from = 'checking', to = 'US02', amount = 5 }).ok)
check('phone can\'t withdraw cash', _G.export_Phone(1, 'Withdraw', { account = 'checking', amount = 5 }).error == 'error')
check('phone can\'t take loans', _G.export_Phone(1, 'TakeLoan', { amount = 5 }).error == 'error')

-- ── /givecash ──
positions[1], positions[2] = vector3(0, 0, 0), vector3(1, 0, 0)
cashBefore = A.PlayerData.money.cash
now = now + 5000
commands['givecash'](1, { '2', '100' })
check('/givecash to someone next to you', A.PlayerData.money.cash == cashBefore - 100)
positions[2] = FAR
now = now + 5000
commands['givecash'](1, { '2', '100' })
check('/givecash to someone far away is refused', A.PlayerData.money.cash == cashBefore - 100)

realPrint(('%d passed, %d failed'):format(passes, failures))
os.exit(failures == 0 and 0 or 1)
