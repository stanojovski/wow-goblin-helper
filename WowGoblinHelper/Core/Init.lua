local ADDON_NAME, ns = ...

local WGH = {}
ns.WGH = WGH
_G.WowGoblinHelper = WGH

WGH.name = ADDON_NAME
WGH.version = "2.10.0"
WGH.MEDIA_LOGO = "Interface\\AddOns\\WowGoblinHelper\\Media\\Logo"
WGH.MEDIA_MINIMAP_ICON = "Interface\\AddOns\\WowGoblinHelper\\Media\\MinimapIcon"
WGH.modules = {}
WGH.moduleOrder = {}
WGH.slashHandlers = {}

function WGH:Print(msg)
    if DEFAULT_CHAT_FRAME then
        DEFAULT_CHAT_FRAME:AddMessage("|cffffd100[WGH]|r " .. tostring(msg))
    else
        print("[WGH] " .. tostring(msg))
    end
end

function WGH:RegisterModule(name, moduleTable)
    moduleTable = moduleTable or {}
    moduleTable.name = name
    self.modules[name] = moduleTable
    table.insert(self.moduleOrder, name)
    return moduleTable
end

function WGH:GetModule(name)
    return self.modules[name]
end

function WGH:IsModuleEnabled(name)
    if not self.db or not self.db.settings or not self.db.settings.modules then
        return true
    end
    local val = self.db.settings.modules[name]
    if val == nil then
        return true
    end
    return val
end

function WGH:RegisterSlashHandler(cmd, handler, helpText)
    self.slashHandlers[string.lower(cmd)] = {
        fn = handler,
        help = helpText or "",
    }
end

function WGH:InitializeAll()
    if self.initialized then
        return
    end
    self.initialized = true

    if self.Database and self.Database.Init then
        self.Database:Init()
    end

    for _, name in ipairs(self.moduleOrder) do
        local mod = self.modules[name]
        if mod and mod.OnInit then
            local ok, err = pcall(mod.OnInit, mod)
            if not ok then
                self:Print("|cffff5555Error initializing " .. name .. ":|r " .. tostring(err))
            end
        end
    end

    for _, name in ipairs(self.moduleOrder) do
        local mod = self.modules[name]
        if mod and self:IsModuleEnabled(name) and mod.OnEnable then
            local ok, err = pcall(mod.OnEnable, mod)
            if not ok then
                self:Print("|cffff5555Error enabling " .. name .. ":|r " .. tostring(err))
            end
        end
    end
end

SLASH_WOWGOBLINHELPER1 = "/wgh"
SLASH_WOWGOBLINHELPER2 = "/goblin"
SlashCmdList["WOWGOBLINHELPER"] = function(input)
    input = (input or ""):match("^%s*(.-)%s*$")
    local cmd, rest = input:match("^(%S+)%s*(.-)$")
    cmd = cmd and string.lower(cmd) or ""

    if cmd == "" or cmd == "help" then
        WGH:Print("WoW Goblin Helper v" .. WGH.version .. " — Commands:")
        local keys = {}
        for key in pairs(WGH.slashHandlers) do
            keys[#keys + 1] = key
        end
        table.sort(keys)
        for _, key in ipairs(keys) do
            local info = WGH.slashHandlers[key]
            WGH:Print("  |cffffff00/wgh " .. key .. "|r - " .. info.help)
        end
        return
    end

    local entry = WGH.slashHandlers[cmd]
    if entry and entry.fn then
        entry.fn(rest)
    else
        WGH:Print("Unknown command '" .. cmd .. "'. Type |cffffff00/wgh help|r for options.")
    end
end
