-- Debit cards and ATMs.
--
-- A card is ordered at a branch with a 4-digit PIN. The PIN is kept here, salted and hashed; the card
-- item only carries the card's id, so nothing on the player's machine knows it. At an ATM you pick a card
-- from your inventory and type the PIN; the server checks it (too many wrong tries freeze the card) and
-- opens a short session for that card's account. Whoever holds the card can use it with the PIN: a stolen
-- card is only useful if the thief knows the PIN, and the owner can freeze it from the bank or phone.

local sessions = {} -- [src] = { card = id, ref = end, holder = citizenid, expires = ms }
local SESSION_MS = 3 * 60 * 1000

local function fail(key) return { error = key } end

local function newSalt()
    local chars = 'abcdefghijklmnopqrstuvwxyz0123456789'
    local out = {}
    for i = 1, 12 do
        local n = math.random(#chars)
        out[i] = chars:sub(n, n)
    end
    return table.concat(out)
end

local function pinHash(salt, pin)
    return ('%08x'):format(GetHashKey(salt .. ':' .. pin) & 0xffffffff)
end

local function validPin(pin)
    pin = tostring(pin or '')
    return pin:match('^%d%d%d%d$') and pin or nil
end

local function newCardNumber()
    for _ = 1, 50 do
        local parts = {}
        for i = 1, 4 do parts[i] = tostring(math.random(1000, 9999)) end
        local number = table.concat(parts, ' ')
        if not MySQL.scalar.await('SELECT 1 FROM vbank_cards WHERE number = ?', { number }) then return number end
    end
end

--- The end a card pays from: the owner's checking, or the account it's linked to.
local function cardRef(card)
    if card.account == 'checking' then return { checking = card.citizenid } end
    local row = Bank.ByNumber(card.account)
    return row and { id = row.id } or nil
end

-- ── At the branch / on the phone ───────────────────────────────────────────

function Ops.OrderCard(src, data, channel)
    if channel ~= 'branch' then return fail('branch_only') end
    local Player = Core.Functions.GetPlayer(src)
    if not Player or not Bank.AtBranch(src) then return fail('not_at_branch') end
    local pin = validPin(data.pin)
    if not pin then return fail('pin_format') end
    local cid = Player.PlayerData.citizenid
    if (MySQL.scalar.await('SELECT COUNT(*) FROM vbank_cards WHERE citizenid = ?', { cid }) or 0) >= Config.Cards.MaxCards then return fail('too_many') end

    local account = 'checking'
    local label = 'Checking'
    if data.account ~= 'checking' then
        local row = Bank.Get(tonumber(data.account))
        if not row or row.owner ~= cid or (row.type ~= 'savings' and row.type ~= 'shared') then return fail('access') end
        account, label = row.number, row.label
    end
    if Config.Cards.Fee > 0 and not Bank.Move({ checking = cid }, nil, Config.Cards.Fee, { kind = 'fee', reason = 'Card fee', actor = cid }) then
        return fail('funds')
    end
    local number = newCardNumber()
    local salt = newSalt()
    local id = MySQL.insert.await('INSERT INTO vbank_cards (number, citizenid, account, pin_salt, pin_hash) VALUES (?, ?, ?, ?, ?)',
        { number, cid, account, salt, pinHash(salt, pin) })
    if not id then return fail('error') end
    local info = { cardId = id, last4 = number:sub(-4), holder = Bank.Name(Player), account = label }
    Bank.Inventory():AddItem(src, Config.Cards.Item, 1, false, info, 'vanta-banking:order-card')
    TriggerClientEvent(Core.Config.Integrations.Inventory .. ':client:ItemBox', src, Core.Shared.Items[Config.Cards.Item], 'add')
    return { ok = true }
end

function Ops.Cards(src, _, channel)
    local Player = Core.Functions.GetPlayer(src)
    if not Player then return fail('error') end
    local rows = MySQL.query.await('SELECT id, number, account, frozen FROM vbank_cards WHERE citizenid = ? ORDER BY id', { Player.PlayerData.citizenid }) or {}
    local list = {}
    for _, r in ipairs(rows) do
        local label = 'Checking'
        if r.account ~= 'checking' then
            local row = Bank.ByNumber(r.account)
            label = row and row.label or r.account
        end
        list[#list + 1] = { id = r.id, last4 = r.number:sub(-4), account = label, frozen = r.frozen == 1 or r.frozen == true }
    end
    return { cards = list }
end

function Ops.FreezeCard(src, data, channel)
    local Player = Core.Functions.GetPlayer(src)
    if not Player then return fail('error') end
    if channel == 'branch' and not Bank.AtBranch(src) then return fail('not_at_branch') end
    local frozen = data.frozen and 1 or 0
    local changed = MySQL.update.await('UPDATE vbank_cards SET frozen = ?, failed = 0 WHERE id = ? AND citizenid = ?',
        { frozen, tonumber(data.card) or -1, Player.PlayerData.citizenid })
    if not changed or changed < 1 then return fail('access') end
    return { ok = true }
end

function Ops.ChangePin(src, data, channel)
    if channel ~= 'branch' then return fail('branch_only') end
    local Player = Core.Functions.GetPlayer(src)
    if not Player or not Bank.AtBranch(src) then return fail('not_at_branch') end
    local pin = validPin(data.pin)
    if not pin then return fail('pin_format') end
    local salt = newSalt()
    local changed = MySQL.update.await('UPDATE vbank_cards SET pin_salt = ?, pin_hash = ?, failed = 0 WHERE id = ? AND citizenid = ?',
        { salt, pinHash(salt, pin), tonumber(data.card) or -1, Player.PlayerData.citizenid })
    if not changed or changed < 1 then return fail('access') end
    return { ok = true }
end

-- ── ATM ────────────────────────────────────────────────────────────────────

local function session(src)
    local s = sessions[src]
    if not s then return nil end
    if Bank.Now() > s.expires then sessions[src] = nil return nil end
    s.expires = Bank.Now() + SESSION_MS
    return s
end

--- The cards in your inventory (to pick one at the ATM).
Core.Functions.CreateCallback('vanta-banking:server:AtmCards', function(source, cb)
    local items = Bank.Inventory():GetItemsByName(source, Config.Cards.Item) or {}
    local list = {}
    for _, item in ipairs(items) do
        local info = item.info or {}
        if info.cardId then list[#list + 1] = { slot = item.slot, last4 = info.last4, holder = info.holder, account = info.account } end
    end
    cb(list)
end)

local function atmSummary(s)
    local balance = Bank.Balance(s.ref)
    return {
        balance = balance,
        daily = Bank.DailyGet(s.holder, 'atm'),
        limit = Config.ATM.DailyLimit,
        fee = Config.ATM.Fee,
        quick = Config.ATM.QuickAmounts,
        history = Bank.Statements(Bank.Ref(s.ref), 5),
    }
end

Core.Functions.CreateCallback('vanta-banking:server:AtmLogin', function(source, cb, slot, pin)
    if not Bank.RateLimit(source, 'atmLogin', 1) then return cb(fail('slow')) end
    local item = Bank.Inventory():GetItemBySlot(source, tonumber(slot) or -1)
    if not item or item.name ~= Config.Cards.Item or not (item.info and item.info.cardId) then return cb(fail('no_card')) end
    local card = MySQL.single.await('SELECT id, citizenid, account, pin_salt, pin_hash, frozen, failed FROM vbank_cards WHERE id = ?', { item.info.cardId })
    if not card then return cb(fail('no_card')) end
    if card.frozen == 1 or card.frozen == true then return cb(fail('card_frozen')) end
    pin = validPin(pin)
    if not pin or pinHash(card.pin_salt, pin) ~= card.pin_hash then
        local failed = (card.failed or 0) + 1
        local freeze = failed >= Config.Cards.MaxPinTries
        MySQL.update.await('UPDATE vbank_cards SET failed = ?, frozen = ? WHERE id = ?', { freeze and 0 or failed, freeze and 1 or 0, card.id })
        return cb(fail(freeze and 'card_frozen_now' or 'wrong_pin'))
    end
    MySQL.update.await('UPDATE vbank_cards SET failed = 0 WHERE id = ?', { card.id })
    local ref = cardRef(card)
    if not ref then return cb(fail('no_account')) end
    sessions[source] = { card = card.id, ref = ref, holder = card.citizenid, expires = Bank.Now() + SESSION_MS }
    cb(atmSummary(sessions[source]))
end)

Core.Functions.CreateCallback('vanta-banking:server:AtmWithdraw', function(source, cb, amount)
    local s = session(source)
    if not s then return cb(fail('session')) end
    if not Bank.RateLimit(source, 'atm', 1) then return cb(fail('slow')) end
    amount = Bank.Amount(amount, Config.ATM.DailyLimit)
    if not amount then return cb(fail('amount')) end
    if Bank.DailyGet(s.holder, 'atm') + amount > Config.ATM.DailyLimit then return cb(fail('atm_limit')) end
    if Bank.Balance(s.ref) < amount + Config.ATM.Fee then return cb(fail('funds')) end
    local Player = Core.Functions.GetPlayer(source)
    local who, name = Player.PlayerData.citizenid, Bank.Name(Player)
    if not Bank.Move(s.ref, { cash = source }, amount, { kind = 'withdraw', reason = 'ATM withdrawal', actor = who, actorName = name }) then return cb(fail('funds')) end
    if Config.ATM.Fee > 0 then Bank.Move(s.ref, nil, Config.ATM.Fee, { kind = 'fee', reason = 'ATM fee', actor = who, allowNegative = true }) end
    Bank.DailyAdd(s.holder, 'atm', amount)
    cb(atmSummary(s))
end)

Core.Functions.CreateCallback('vanta-banking:server:AtmDeposit', function(source, cb, amount)
    local s = session(source)
    if not s then return cb(fail('session')) end
    if not Bank.RateLimit(source, 'atm', 1) then return cb(fail('slow')) end
    amount = Bank.Amount(amount)
    if not amount then return cb(fail('amount')) end
    local Player = Core.Functions.GetPlayer(source)
    if not Bank.Move({ cash = source }, s.ref, amount, { kind = 'deposit', reason = 'ATM deposit', actor = Player.PlayerData.citizenid, actorName = Bank.Name(Player) }) then
        return cb(fail('cash'))
    end
    cb(atmSummary(s))
end)

RegisterNetEvent('vanta-banking:server:AtmLogout', function()
    sessions[source] = nil
end)

AddEventHandler('playerDropped', function()
    sessions[source] = nil
end)

-- Using a card from the inventory opens the ATM you're standing at
Core.Functions.CreateUseableItem(Config.Cards.Item, function(source)
    TriggerClientEvent('vanta-banking:client:UseCard', source)
end)
