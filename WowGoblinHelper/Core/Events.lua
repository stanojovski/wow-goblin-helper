local ADDON_NAME, ns = ...
local WGH = ns.WGH

local Events = {}
WGH.Events = Events

local listeners = {}
local unitListeners = {}
local errorSink = nil

local frame = CreateFrame and CreateFrame("Frame", "WowGoblinHelperEventFrame") or nil
local playerUnitFrame = CreateFrame and CreateFrame("Frame", "WowGoblinHelperPlayerUnitEventFrame") or nil

-- Dispatcher-level secret-value firewall rules (client 16001 / Midnight SecretInChatMessagingLockdown):
--   1   = drop if arg1 is secret
--   2   = drop if arg2 is secret
--   12  = drop if arg1 or arg2 is secret
--   13  = drop if arg1 or arg3 is secret
--   123 = drop if arg1, arg2, or arg3 is secret
local SECRET_ARG_RULES = {
    CHAT_MSG_ADDON           = 123,
    CHAT_MSG_SYSTEM          = 1,
    CHAT_MSG_LOOT            = 1, -- arg1 = text (arg12 senderGUID is optional & checked separately)
    CHAT_MSG_MONEY           = 1,
    UI_INFO_MESSAGE          = 2, -- arg2 = msg
    MODIFIER_STATE_CHANGED   = 1,
    ADDON_LOADED             = 1,
    AUCTION_CANCELED         = 1,
    COMMODITY_PRICE_UPDATED  = 12,
    GET_ITEM_INFO_RECEIVED   = 12,
    ITEM_DATA_LOAD_RESULT    = 12,
    UNIT_SPELLCAST_SUCCEEDED = 13,
}

function Events.ShouldDropSecretEvent(event, a1, a2, a3, checkFn)
    local isSecret = (type(checkFn) == "function" and checkFn) or issecretvalue
    if type(isSecret) ~= "function" then
        return false
    end
    local rule = SECRET_ARG_RULES[event]
    if not rule and type(event) == "string" and event:find("^CHAT_MSG_") then
        rule = 1
    end
    if not rule then
        return false
    end
    if rule == 1 then
        return a1 ~= nil and isSecret(a1) or false
    elseif rule == 2 then
        return a2 ~= nil and isSecret(a2) or false
    elseif rule == 12 then
        return (a1 ~= nil and isSecret(a1)) or (a2 ~= nil and isSecret(a2)) or false
    elseif rule == 13 then
        return (a1 ~= nil and isSecret(a1)) or (a3 ~= nil and isSecret(a3)) or false
    elseif rule == 123 then
        return (a1 ~= nil and isSecret(a1)) or (a2 ~= nil and isSecret(a2)) or (a3 ~= nil and isSecret(a3)) or false
    end
    return false
end

local dispatchScratchOwners = {}
local dispatchDepth = 0

local function DispatchTable(map, event, ...)
    local handlers = map[event]
    if not handlers then
        return
    end
    local a1, a2, a3 = ...
    if Events.ShouldDropSecretEvent(event, a1, a2, a3) then
        return
    end

    dispatchDepth = dispatchDepth + 1
    local scratch = dispatchScratchOwners[dispatchDepth]
    if not scratch then
        scratch = {}
        dispatchScratchOwners[dispatchDepth] = scratch
    end
    local n = 0
    for owner in pairs(handlers) do
        n = n + 1
        scratch[n] = owner
    end

    for i = 1, n do
        local owner = scratch[i]
        scratch[i] = nil
        local fn = handlers[owner]
        if fn then
            local ok, err = pcall(fn, owner, event, ...)
            if not ok then
                local errStr = tostring(err)
                WGH:Print("|cffff5555Event error (" .. tostring(event) .. "):|r " .. errStr)
                if errorSink then
                    pcall(errorSink, event, errStr, type(owner) == "table" and owner.name or nil)
                end
            end
        end
    end
    dispatchDepth = dispatchDepth - 1
end

local function OnNormalEvent(_, event, ...)
    if event == "ADDON_LOADED" then
        local loadedAddon = ...
        if not (issecretvalue and issecretvalue(loadedAddon)) and loadedAddon == ADDON_NAME then
            WGH:InitializeAll()
        end
    end
    DispatchTable(listeners, event, ...)
end

local function OnPlayerUnitEvent(_, event, unit, ...)
    if not (issecretvalue and issecretvalue(unit)) and unit ~= nil and unit ~= "player" then
        return
    end
    DispatchTable(unitListeners, event, unit, ...)
end

if frame then
    frame:SetScript("OnEvent", OnNormalEvent)
    frame:RegisterEvent("ADDON_LOADED")
end

if playerUnitFrame then
    playerUnitFrame:SetScript("OnEvent", OnPlayerUnitEvent)
end

function Events:SetErrorSink(fn)
    errorSink = fn
end

function Events:GetErrorSink()
    return errorSink
end

function Events:IsRegistered(event, owner)
    local h = listeners[event]
    if not h then
        return false
    end
    if owner ~= nil then
        return h[owner] ~= nil
    end
    return next(h) ~= nil
end

function Events:IsPlayerUnitEventRegistered(event, owner)
    local h = unitListeners[event]
    if not h then
        return false
    end
    if owner ~= nil then
        return h[owner] ~= nil
    end
    return next(h) ~= nil
end

function Events:Register(event, owner, fn)
    if not listeners[event] then
        listeners[event] = {}
        if frame then
            pcall(frame.RegisterEvent, frame, event)
        end
    end
    listeners[event][owner] = fn
end

function Events:Unregister(event, owner)
    local h = listeners[event]
    if not h then
        return
    end
    h[owner] = nil
    if next(h) == nil then
        listeners[event] = nil
        if frame and event ~= "ADDON_LOADED" then
            pcall(frame.UnregisterEvent, frame, event)
        end
    end
end

-- Registers an event filtered in C++ strictly to unit == "player" (zero wakeups from 79 other raid/BG players!)
function Events:RegisterPlayerUnitEvent(event, owner, fn)
    if not unitListeners[event] then
        unitListeners[event] = {}
        if playerUnitFrame then
            if playerUnitFrame.RegisterUnitEvent then
                pcall(playerUnitFrame.RegisterUnitEvent, playerUnitFrame, event, "player")
            else
                pcall(playerUnitFrame.RegisterEvent, playerUnitFrame, event)
            end
        end
    end
    unitListeners[event][owner] = fn
end

function Events:UnregisterPlayerUnitEvent(event, owner)
    local h = unitListeners[event]
    if not h then
        return
    end
    h[owner] = nil
    if next(h) == nil then
        unitListeners[event] = nil
        if playerUnitFrame then
            pcall(playerUnitFrame.UnregisterEvent, playerUnitFrame, event)
        end
    end
end

function Events:UnregisterAll(owner)
    for event, handlers in pairs(listeners) do
        if handlers[owner] then
            self:Unregister(event, owner)
        end
    end
    for event, handlers in pairs(unitListeners) do
        if handlers[owner] then
            self:UnregisterPlayerUnitEvent(event, owner)
        end
    end
end
