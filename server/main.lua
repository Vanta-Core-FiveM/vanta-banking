-- vanta-banking server core: accounts, moving money, the ledger, who can use what, daily limits and
-- credit scores. The other server files (accounts, cards, invoices, loans, savings, ui, compat) build on
-- the Bank table defined here.
--
-- A character's checking account is their vanta-core `bank` money, so everything that pays or charges
-- the bank keeps working. Other accounts live in vbank_accounts. Taking money out of an account is a
-- single "UPDATE ... WHERE balance >= amount", so two requests at once can't spend the same money twice.

Core = exports['vanta-core']:GetCoreObject()
AddEventHandler('Vanta:Server:UpdateObject', function() Core = exports['vanta-core']:GetCoreObject() end)

Bank = {}
Bank.Ready = false

local Accounts = {}   -- [id] = row
local ByNumber = {}   -- [number] = id
local ByOwner = {}    -- [type .. ':' .. owner] = { id, ... }
local Members = {}    -- [id] = { [citizenid] = { role, name, daily_limit } }
Bank.Accounts, Bank.Members = Accounts, Members

local ROLE_RANK = { view = 1, deposit = 2, withdraw = 3, manage = 4 }
Bank.ROLE_RANK = ROLE_RANK

-- ── Small helpers ──────────────────────────────────────────────────────────

function Bank.Notify(src, text, kind) TriggerClientEvent('Vanta:Notify', src, text, kind) end
function Bank.Now() return GetGameTimer() end

--- A whole, positive amount (or nil).
function Bank.Amount(value, max)
    local n = tonumber(value)
    if not n or n ~= n or n == math.huge then return nil end
    n = math.floor(n)
    if n < 1 or n > (max or 1000000000) then return nil end
    return n
end

function Bank.Text(value, maxLength)
    if type(value) ~= 'string' and type(value) ~= 'number' then return nil end
    local text = tostring(value):gsub('[%c]', ''):gsub('^%s+', ''):gsub('%s+$', '')
    if text == '' then return nil end
    return text:sub(1, maxLength)
end

local lastAction = {}
function Bank.RateLimit(src, kind, seconds)
    local t = lastAction[src] or {}
    if t[kind] and Bank.Now() - t[kind] < seconds * 1000 then return false end
    t[kind] = Bank.Now()
    lastAction[src] = t
    return true
end

function Bank.Name(Player)
    local c = Player.PlayerData.charinfo or {}
    return ((c.firstname or '') .. ' ' .. (c.lastname or '')):gsub('^%s+', ''):gsub('%s+$', '')
end

function Bank.Coords(src)
    local ped = GetPlayerPed(src)
    return ped ~= 0 and GetEntityCoords(ped) or nil
end

function Bank.AtBranch(src)
    local here = Bank.Coords(src)
    if not here then return false end
    for _, branch in ipairs(Config.Branches) do
        if #(here - branch.coords) <= Config.BranchDistance then return true end
    end
    return false
end

function Bank.Inventory() return exports[Core.Config.Integrations.Inventory] end

-- ── Accounts cache ─────────────────────────────────────────────────────────

local function index(row)
    Accounts[row.id] = row
    ByNumber[row.number] = row.id
    local key = row.type .. ':' .. row.owner
    ByOwner[key] = ByOwner[key] or {}
    for _, id in ipairs(ByOwner[key]) do if id == row.id then return end end
    table.insert(ByOwner[key], row.id)
end

local function unindex(id)
    local row = Accounts[id]
    if not row then return end
    Accounts[id] = nil
    ByNumber[row.number] = nil
    local list = ByOwner[row.type .. ':' .. row.owner] or {}
    for i = #list, 1, -1 do if list[i] == id then table.remove(list, i) end end
    Members[id] = nil
end
Bank.Unindex = unindex

function Bank.Get(id) return Accounts[tonumber(id) or -1] end
function Bank.ByNumber(number) return ByNumber[tostring(number or ''):upper()] and Accounts[ByNumber[tostring(number):upper()]] end
function Bank.OwnedBy(kind, owner)
    local list = {}
    for _, id in ipairs(ByOwner[kind .. ':' .. owner] or {}) do list[#list + 1] = Accounts[id] end
    return list
end

--- The job or gang account (created if missing).
function Bank.Society(name, kind)
    kind = kind or 'job'
    local existing = Bank.OwnedBy(kind, name)[1]
    if existing then return existing end
    local shared = kind == 'gang' and (Core.Shared.Gangs or {})[name] or (Core.Shared.Jobs or {})[name]
    return Bank.Create(kind, name, (shared and shared.label or name):sub(1, 40))
end

local function newNumber()
    for _ = 1, 50 do
        local number = Config.Accounts.NumberPrefix .. tostring(math.random(10000000, 99999999))
        if not ByNumber[number] and not MySQL.scalar.await('SELECT 1 FROM vbank_accounts WHERE number = ?', { number }) then
            return number
        end
    end
    error('vanta-banking: could not find a free account number')
end

function Bank.Create(kind, owner, label, balance)
    local number = newNumber()
    local id = MySQL.insert.await('INSERT INTO vbank_accounts (number, type, owner, label, balance) VALUES (?, ?, ?, ?, ?)',
        { number, kind, owner, label, balance or 0 })
    if not id then return nil end
    local row = { id = id, number = number, type = kind, owner = owner, label = label, balance = balance or 0, frozen = 0 }
    index(row)
    return row
end

CreateThread(function()
    local ok, err = exports['vanta-core']:ExecuteSqlFile(GetCurrentResourceName(), 'schema.sql')
    if not ok then print(('^1vanta-banking: database setup failed: %s^0'):format(tostring(err))) return end
    for _, row in ipairs(MySQL.query.await('SELECT id, number, type, owner, label, balance, frozen FROM vbank_accounts') or {}) do
        index(row)
    end
    for _, m in ipairs(MySQL.query.await('SELECT account_id, citizenid, name, role, daily_limit FROM vbank_members') or {}) do
        Members[m.account_id] = Members[m.account_id] or {}
        Members[m.account_id][m.citizenid] = { role = m.role, name = m.name, daily_limit = m.daily_limit }
    end
    for job in pairs(Core.Shared.Jobs or {}) do
        if job ~= 'unemployed' then Bank.Society(job, 'job') end
    end
    for gang in pairs(Core.Shared.Gangs or {}) do
        if gang ~= 'none' then Bank.Society(gang, 'gang') end
    end
    Bank.Ready = true
end)

-- ── Ledger ─────────────────────────────────────────────────────────────────

function Bank.Ref(ref)
    if ref.checking then return 'checking:' .. ref.checking end
    return Accounts[ref.id] and Accounts[ref.id].number or ('#' .. tostring(ref.id))
end

function Bank.Log(account, amount, balance, kind, reason, actor, actorName, counterparty)
    MySQL.insert('INSERT INTO vbank_ledger (account, actor, actor_name, amount, balance, kind, reason, counterparty) VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
        { account, actor, actorName and actorName:sub(1, 60), amount, balance, kind, (reason or ''):sub(1, 120), counterparty })
end

function Bank.Statements(account, limit)
    return MySQL.query.await([[
        SELECT amount, balance, kind, reason, counterparty, actor_name, UNIX_TIMESTAMP(created_at) * 1000 AS at
        FROM vbank_ledger WHERE account = ? ORDER BY id DESC LIMIT ?
    ]], { account, limit or 50 }) or {}
end

-- ── Checking (vanta-core bank money) ───────────────────────────────────────

local ownChange = {} -- [citizenid] = true while we move money, so the hook below doesn't log it twice

--- The character's Player object, online or loaded from the database (offline ones must be saved).
local function holder(citizenid)
    local online = Core.Functions.GetPlayerByCitizenId(citizenid)
    if online then return online, true end
    local offline = Core.Functions.GetOfflinePlayerByCitizenId(citizenid)
    return offline, false
end
Bank.Holder = holder

function Bank.CheckingBalance(citizenid)
    local Player = holder(citizenid)
    return Player and (Player.PlayerData.money.bank or 0) or nil
end

local function changeChecking(citizenid, amount, kind, reason, actor, actorName, counterparty, allowNegative)
    local Player, online = holder(citizenid)
    if not Player then return false end
    ownChange[citizenid] = true
    local ok
    if amount > 0 then
        ok = Player.Functions.AddMoney('bank', amount, reason)
    else
        if not allowNegative and (Player.PlayerData.money.bank or 0) < -amount then
            ownChange[citizenid] = nil
            return false
        end
        ok = Player.Functions.RemoveMoney('bank', -amount, reason)
    end
    ownChange[citizenid] = nil
    if ok == false then return false end
    if not online then Player.Functions.Save() end
    Bank.Log('checking:' .. citizenid, amount, Player.PlayerData.money.bank or 0, kind, reason, actor, actorName, counterparty)
    return true
end

-- Changes made to bank money by other resources (shops, paychecks...) also go in the ledger
AddEventHandler('Vanta:Server:OnMoneyChange', function(src, moneyType, amount, action, reason)
    if moneyType ~= 'bank' or action == 'set' then return end
    local Player = Core.Functions.GetPlayer(src)
    if not Player or ownChange[Player.PlayerData.citizenid] then return end
    local signed = action == 'remove' and -amount or amount
    local kind = reason == 'paycheck' and 'paycheck' or 'other'
    local label = type(reason) == 'string' and reason ~= '' and reason ~= 'unknown' and (reason:gsub('[-_]', ' '):gsub('^%l', string.upper)) or (signed > 0 and 'Deposit' or 'Payment')
    Bank.Log('checking:' .. Player.PlayerData.citizenid, signed, Player.PlayerData.money.bank or 0, kind, label)
end)

-- ── Other accounts ─────────────────────────────────────────────────────────

local function changeAccount(id, amount, kind, reason, actor, actorName, counterparty)
    local row = Accounts[id]
    if not row then return false end
    local affected
    if amount >= 0 then
        affected = MySQL.update.await('UPDATE vbank_accounts SET balance = balance + ? WHERE id = ?', { amount, id })
    else
        -- the balance check and the withdrawal are one statement: no double spending
        affected = MySQL.update.await('UPDATE vbank_accounts SET balance = balance - ? WHERE id = ? AND balance >= ? AND frozen = 0', { -amount, id, -amount })
    end
    if not affected or affected < 1 then return false end
    row.balance = MySQL.scalar.await('SELECT balance FROM vbank_accounts WHERE id = ?', { id }) or (row.balance + amount)
    Bank.Log(row.number, amount, row.balance, kind, reason, actor, actorName, counterparty)
    return true
end

-- ── Moving money ───────────────────────────────────────────────────────────
-- An end is { checking = citizenid }, { id = account id } or { cash = source }.

function Bank.Balance(ref)
    if ref.checking then return Bank.CheckingBalance(ref.checking) or 0 end
    if ref.cash then
        local Player = Core.Functions.GetPlayer(ref.cash)
        return Player and Player.PlayerData.money.cash or 0
    end
    return Accounts[ref.id] and Accounts[ref.id].balance or 0
end

local function apply(ref, amount, kind, reason, actor, actorName, counterparty, allowNegative)
    if ref.checking then return changeChecking(ref.checking, amount, kind, reason, actor, actorName, counterparty, allowNegative) end
    if ref.id then return changeAccount(ref.id, amount, kind, reason, actor, actorName, counterparty) end
    if ref.cash then
        local Player = Core.Functions.GetPlayer(ref.cash)
        if not Player then return false end
        if amount > 0 then return Player.Functions.AddMoney('cash', amount, reason) ~= false end
        if (Player.PlayerData.money.cash or 0) < -amount then return false end
        return Player.Functions.RemoveMoney('cash', -amount, reason) ~= false
    end
    return false
end

--- Moves `amount` from one end to the other. Returns true, or false (and nothing moved).
--- opts: kind, reason, actor (citizenid), actorName, allowNegative (the `from` checking may go negative)
function Bank.Move(from, to, amount, opts)
    opts = opts or {}
    local kind, reason = opts.kind or 'transfer', opts.reason or 'Transfer'
    if from and not apply(from, -amount, kind, reason, opts.actor, opts.actorName, to and Bank.Ref(to), opts.allowNegative) then
        return false
    end
    if to and not apply(to, amount, kind, reason, opts.actor, opts.actorName, from and Bank.Ref(from)) then
        if from then apply(from, amount, 'refund', 'Refund: ' .. reason, opts.actor, opts.actorName) end -- put it back
        return false
    end
    return true
end

-- ── Who can use an account ─────────────────────────────────────────────────

--- The best role this player has on the account: 'manage', 'withdraw', 'deposit', 'view', or nil.
function Bank.Role(Player, id)
    local row = Accounts[id]
    if not row or not Player then return nil end
    local cid = Player.PlayerData.citizenid
    if (row.type == 'savings' or row.type == 'shared') and row.owner == cid then return 'manage' end
    if row.type == 'job' then
        local job = Player.PlayerData.job or {}
        if job.name == row.owner and job.isboss then return 'manage' end
    elseif row.type == 'gang' then
        local gang = Player.PlayerData.gang or {}
        if gang.name == row.owner and gang.isboss then return 'manage' end
    end
    local member = Members[id] and Members[id][cid]
    if member then
        -- business members only while they still have that job or gang
        if row.type == 'job' and (Player.PlayerData.job or {}).name ~= row.owner then return nil end
        if row.type == 'gang' and (Player.PlayerData.gang or {}).name ~= row.owner then return nil end
        return member.role
    end
    return nil
end

function Bank.Can(Player, id, need)
    local role = Bank.Role(Player, id)
    return role ~= nil and ROLE_RANK[role] >= ROLE_RANK[need]
end

--- Every account this player can see: their checking first.
function Bank.AccountsFor(Player)
    local cid = Player.PlayerData.citizenid
    local list = { {
        ref = 'checking', number = Player.PlayerData.charinfo.account, type = 'checking', label = 'Checking',
        balance = Player.PlayerData.money.bank or 0, role = 'manage',
    } }
    for id, row in pairs(Accounts) do
        local role = Bank.Role(Player, id)
        if role then
            list[#list + 1] = { ref = id, number = row.number, type = row.type, label = row.label, balance = row.balance, role = role, frozen = row.frozen == 1 or row.frozen == true, owned = row.owner == cid }
        end
    end
    table.sort(list, function(a, b)
        if a.type == 'checking' then return true end
        if b.type == 'checking' then return false end
        return a.label < b.label
    end)
    return list
end

--- Turns what the page sends ('checking' or an account id) into an end the player may use for `need`.
function Bank.Resolve(Player, ref, need)
    if ref == 'checking' then return { checking = Player.PlayerData.citizenid } end
    local id = tonumber(ref)
    if id and Bank.Can(Player, id, need) then return { id = id } end
    return nil
end

-- ── Daily totals ───────────────────────────────────────────────────────────

function Bank.DailyGet(citizenid, kind)
    return MySQL.scalar.await('SELECT amount FROM vbank_daily WHERE day = CURDATE() AND citizenid = ? AND kind = ?', { citizenid, kind }) or 0
end

function Bank.DailyAdd(citizenid, kind, amount)
    MySQL.prepare.await('INSERT INTO vbank_daily (day, citizenid, kind, amount) VALUES (CURDATE(), ?, ?, ?) ON DUPLICATE KEY UPDATE amount = amount + VALUES(amount)',
        { citizenid, kind, amount })
end

-- ── Credit score ───────────────────────────────────────────────────────────

function Bank.Score(citizenid)
    return MySQL.scalar.await('SELECT score FROM vbank_credit WHERE citizenid = ?', { citizenid }) or Config.Credit.Start
end

function Bank.AdjustScore(citizenid, delta)
    local score = math.max(Config.Credit.Min, math.min(Config.Credit.Max, Bank.Score(citizenid) + delta))
    MySQL.prepare.await('INSERT INTO vbank_credit (citizenid, score) VALUES (?, ?) ON DUPLICATE KEY UPDATE score = VALUES(score)', { citizenid, score })
    return score
end

AddEventHandler('playerDropped', function()
    lastAction[source] = nil
end)
