-- vanta-banking client: bank and ATM prompts (or vanta-target options), blips, and passing the page's
-- requests to the server. The server checks everything (where you are, which account, how much).

local Core = exports['vanta-core']:GetCoreObject()
RegisterNetEvent('Vanta:Client:UpdateObject', function() Core = exports['vanta-core']:GetCoreObject() end)

local isOpen = false
local ATM_MODELS = {}
for _, model in ipairs(Config.ATMModels) do ATM_MODELS[#ATM_MODELS + 1] = joaat(model) end

local function notify(text, kind) Core.Functions.Notify(text, kind) end

--- Server answers come back with an error key; the page gets a readable message.
local function translate(result)
    if type(result) == 'table' and result.error then
        result.message = Lang:t('error.' .. result.error)
    end
    return result
end

local function open(screen, data)
    if isOpen then return end
    isOpen = true
    SetNuiFocus(true, true)
    SendNUIMessage({ action = 'open', screen = screen, data = data })
end

local function close()
    if not isOpen then return end
    isOpen = false
    SetNuiFocus(false, false)
    SendNUIMessage({ action = 'close' })
    TriggerServerEvent('vanta-banking:server:AtmLogout')
end

-- ── Opening ────────────────────────────────────────────────────────────────

local function openBank()
    local overview = Core.Functions.TriggerCallback('vanta-banking:server:Overview')
    if not overview or overview.error then
        return notify(Lang:t('error.' .. ((overview and overview.error) or 'error')), 'error')
    end
    open('bank', overview)
end

local function nearAtm()
    local pos = GetEntityCoords(PlayerPedId())
    for _, model in ipairs(ATM_MODELS) do
        local atm = GetClosestObjectOfType(pos.x, pos.y, pos.z, 1.6, model, false, false, false)
        if atm ~= 0 then return atm end
    end
end

local function openAtm()
    if not nearAtm() then return notify(Lang:t('error.no_atm'), 'error') end
    local cards = Core.Functions.TriggerCallback('vanta-banking:server:AtmCards')
    if not cards or #cards == 0 then return notify(Lang:t('error.no_card'), 'error') end
    open('atm', { cards = cards })
end

RegisterNetEvent('vanta-banking:client:UseCard', function() CreateThread(openAtm) end)

-- ── Page → server ──────────────────────────────────────────────────────────

RegisterNUICallback('close', function(_, cb)
    close()
    cb('ok')
end)

RegisterNUICallback('overview', function(_, cb)
    cb(translate(Core.Functions.TriggerCallback('vanta-banking:server:Overview')))
end)

RegisterNUICallback('action', function(data, cb)
    if type(data) ~= 'table' or type(data.action) ~= 'string' then return cb({ error = 'error', message = Lang:t('error.error') }) end
    cb(translate(Core.Functions.TriggerCallback('vanta-banking:server:Branch', data.action, data.data or {})))
end)

RegisterNUICallback('atmLogin', function(data, cb)
    cb(translate(Core.Functions.TriggerCallback('vanta-banking:server:AtmLogin', data.slot, data.pin)))
end)
RegisterNUICallback('atmWithdraw', function(data, cb)
    cb(translate(Core.Functions.TriggerCallback('vanta-banking:server:AtmWithdraw', data.amount)))
end)
RegisterNUICallback('atmDeposit', function(data, cb)
    cb(translate(Core.Functions.TriggerCallback('vanta-banking:server:AtmDeposit', data.amount)))
end)

RegisterNUICallback('vantaAccent', function(_, cb)
    cb({ accent = exports['vanta-core']:GetUIAccent() })
end)

-- ── Blips, branches and ATMs ───────────────────────────────────────────────

CreateThread(function()
    for i, branch in ipairs(Config.Branches) do
        local blip = AddBlipForCoord(branch.coords.x, branch.coords.y, branch.coords.z)
        SetBlipSprite(blip, Config.Blip.sprite)
        SetBlipDisplay(blip, 4)
        SetBlipScale(blip, Config.Blip.scale)
        SetBlipColour(blip, Config.Blip.color)
        SetBlipAsShortRange(blip, true)
        BeginTextCommandSetBlipName('STRING')
        AddTextComponentSubstringPlayerName(branch.label or Config.Blip.name)
        EndTextCommandSetBlipName(blip)

        if Config.UseTarget then while GetResourceState('vanta-target') ~= 'started' do Wait(100) end end -- target points need it running
        if Config.UseTarget then
            exports['vanta-target']:AddBoxZone('vanta_bank_' .. i, branch.coords, 2.5, 2.5, { name = 'vanta_bank_' .. i, minZ = branch.coords.z - 1.5, maxZ = branch.coords.z + 1.5 }, {
                options = { { icon = 'fas fa-building-columns', label = Lang:t('info.bank'), action = function() CreateThread(openBank) end } },
                distance = 2.0,
            })
        end
    end

    if Config.UseTarget then
        exports['vanta-target']:AddTargetModel(Config.ATMModels, {
            options = { { icon = 'fas fa-credit-card', label = Lang:t('info.atm'), action = function() CreateThread(openAtm) end } },
            distance = 1.5,
        })
    end
end)

-- Without target: [E] prompts near a branch counter or an ATM
if not Config.UseTarget then
    local atBranch = false
    for _, branch in ipairs(Config.Branches) do
        Zones.AddBox(branch.coords, 3.0, 3.0, { minZ = branch.coords.z - 1.5, maxZ = branch.coords.z + 1.5 }, function() atBranch = true end, function() atBranch = false end)
    end

    CreateThread(function()
        local shown = nil
        while true do
            local wait = 500
            local prompt = nil
            if not isOpen then
                if atBranch then
                    prompt = 'bank'
                elseif nearAtm() then
                    prompt = 'atm'
                end
            end
            if prompt ~= shown then
                shown = prompt
                if prompt then
                    exports['vanta-core']:DrawText(Lang:t(prompt == 'bank' and 'info.open_bank' or 'info.open_atm'), 'left')
                else
                    exports['vanta-core']:HideText()
                end
            end
            if prompt then
                wait = 0
                if IsControlJustPressed(0, 38) then
                    exports['vanta-core']:HideText()
                    shown = nil
                    CreateThread(prompt == 'bank' and openBank or openAtm)
                end
            end
            Wait(wait)
        end
    end)
end

AddEventHandler('onResourceStop', function(resource)
    if resource == GetCurrentResourceName() and isOpen then SetNuiFocus(false, false) end
end)
