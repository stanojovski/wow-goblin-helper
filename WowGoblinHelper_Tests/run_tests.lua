local _, ns = ...
local WGH = (ns and ns.WGH) or _G.WowGoblinHelper

ns.TestSuites = ns.TestSuites or {}

function ns.RegisterSuite(name, fn)
    ns.TestSuites[#ns.TestSuites + 1] = { name = name, fn = fn }
end

local MAX_DEV_ERRORS = 25

local function GetDevErrorLog()
    if type(_G.WowGoblinHelperTestsDB) ~= "table" then
        _G.WowGoblinHelperTestsDB = {}
    end
    if type(_G.WowGoblinHelperTestsDB.errorLog) ~= "table" then
        _G.WowGoblinHelperTestsDB.errorLog = {}
    end
    return _G.WowGoblinHelperTestsDB.errorLog
end

local function RecordDevError(logTbl, event, errStr, moduleName, nowTs, zoneName)
    if type(logTbl) ~= "table" then
        return
    end
    nowTs = nowTs or time()
    local zone = zoneName
    if zone == nil and _G.GetRealZoneText then
        local okZ, z = pcall(_G.GetRealZoneText)
        if okZ then
            zone = z
        end
    end
    if (_G.issecretvalue and _G.issecretvalue(zone)) or type(zone) ~= "string" then
        zone = ""
    end
    local evStr = tostring(event or "?")
    local modStr = tostring(moduleName or "?")
    local msgStr = tostring(errStr or "")

    local last = logTbl[#logTbl]
    if last and last.event == evStr and last.module == modStr and last.err == msgStr then
        last.count = (last.count or 1) + 1
        last.lastTs = nowTs
        if zone ~= "" then
            last.zone = zone
        end
        return
    end

    logTbl[#logTbl + 1] = {
        ts = nowTs,
        lastTs = nowTs,
        zone = zone,
        event = evStr,
        module = modStr,
        err = msgStr,
        count = 1,
    }
    while #logTbl > MAX_DEV_ERRORS do
        table.remove(logTbl, 1)
    end
end

ns.RecordDevError = RecordDevError

local function SanitizeDiagField(val, fallback)
    if (_G.issecretvalue and _G.issecretvalue(val)) or val == nil then
        return fallback
    end
    local s = tostring(val)
    return (s ~= "") and s or fallback
end

local function FormatTaintDiagnostic(taintedAddon, blockedAction, inCombat, stackStr)
    local addonStr = SanitizeDiagField(taintedAddon, "UnknownAddon")
    local actionStr = SanitizeDiagField(blockedAction, "UnknownAction")
    local combatStr = inCombat and "combat=true" or "combat=false"
    local msg = string.format("addon=%s action=%s (%s)", addonStr, actionStr, combatStr)
    local cleanStack = SanitizeDiagField(stackStr, "")
    if cleanStack ~= "" then
        local firstLine = cleanStack:match("^([^\r\n]+)")
        if firstLine and firstLine ~= "" then
            msg = msg .. " | " .. firstLine
        end
    end
    return msg, addonStr
end

ns.FormatTaintDiagnostic = FormatTaintDiagnostic

local function EnsureDevTaintLogEnabled()
    if _G.GetCVar and _G.SetCVar then
        local okGet, cur = pcall(_G.GetCVar, "taintLog")
        if okGet and (cur == nil or cur == "" or cur == "0") then
            pcall(_G.SetCVar, "taintLog", "1")
        end
    end
end

local function CreateSandboxRealmDB()
    return {
        craftingQueue = {},
        pendingShoppingBought = {},
        characters = {},
        farmingSessions = {},
        farmingHistory = {},
        inventory = {},
        prices = {},
        recipesBySpell = {},
        ledger = { chars = {}, netWorth = {}, altTransfers = {} },
        lastFullScan = 0,
        lastQuickScan = 0,
    }
end

local function RunSuite(targetWGH)
    local passed = 0
    local failed = 0

    local function assertEq(actual, expected, label)
        if actual == expected then
            passed = passed + 1
        else
            failed = failed + 1
            local msg = string.format("FAIL [%s]: expected %s, got %s", label, tostring(expected), tostring(actual))
            if targetWGH and targetWGH.Print then
                targetWGH:Print("|cffff5555" .. msg .. "|r")
            else
                print(msg)
            end
        end
    end

    local CQ       = targetWGH:GetModule("CraftingQueue")
    local Arb      = targetWGH:GetModule("Arbitrage")
    local Crafting = targetWGH:GetModule("Crafting")
    local FarmUI   = targetWGH:GetModule("FarmingOverlay")

    local savedRealmDB = targetWGH.realmDB
    local savedNeutralDB = targetWGH.neutralDB
    local savedStockAllAlts = CQ and CQ:GetStockAllAlts() or false

    local ctx = {
        WGH      = targetWGH,
        assertEq = assertEq,
        U        = targetWGH.Utils,
        Pricing  = targetWGH:GetModule("Pricing"),
        Tooltips = targetWGH:GetModule("Tooltips"),
        Arb      = Arb,
        Crafting = Crafting,
        CQ       = CQ,
        Planner  = targetWGH:GetModule("SkillUpPlanner"),
        Inv      = targetWGH:GetModule("Inventory"),
        Ledger   = targetWGH:GetModule("Ledger"),
        Merch    = targetWGH:GetModule("Merchant"),
        AHMod    = targetWGH:GetModule("AuctionHouse"),
        Dash     = targetWGH:GetModule("Dashboard"),
        Farming  = targetWGH:GetModule("Farming"),
        FarmUI   = FarmUI,
        baseTs   = 1700000000,
        nowTs    = 1700500000,
    }

    for _, suite in ipairs(ns.TestSuites) do
        targetWGH.realmDB = CreateSandboxRealmDB()
        targetWGH.neutralDB = { prices = {}, lastFullScan = 0, lastQuickScan = 0 }
        if Arb and Arb.InvalidateCache then
            Arb:InvalidateCache()
        end
        if Crafting and Crafting.InvalidateRecipeMap then
            Crafting:InvalidateRecipeMap()
        end
        local wh = targetWGH:GetModule("Warehouse")
        if wh and wh.InvalidateCache then
            wh:InvalidateCache()
        end

        local ok, err = pcall(suite.fn, ctx)
        if not ok then
            failed = failed + 1
            local errMsg = string.format("SUITE ERROR [%s]: %s", suite.name, tostring(err))
            if targetWGH and targetWGH.Print then
                targetWGH:Print("|cffff5555" .. errMsg .. "|r")
            else
                print(errMsg)
            end
        end
    end

    targetWGH.realmDB = savedRealmDB
    targetWGH.neutralDB = savedNeutralDB
    if CQ and CQ.SetStockAllAlts then
        CQ:SetStockAllAlts(savedStockAllAlts)
    end
    if ctx.Farming and ctx.Farming.SyncRuntimeEvents then
        ctx.Farming:SyncRuntimeEvents()
    end
    if Arb and Arb.InvalidateCache then
        Arb:InvalidateCache()
    end
    if Crafting and Crafting.InvalidateRecipeMap then
        Crafting:InvalidateRecipeMap()
    end
    if FarmUI and FarmUI.RefreshIfShown then
        FarmUI:RefreshIfShown()
    end

    local summary = string.format("Tests complete: %d passed, %d failed.", passed, failed)
    if targetWGH and targetWGH.Print then
        targetWGH:Print((failed == 0 and "|cff44ff44" or "|cffff5555") .. summary .. "|r")
    else
        print(summary)
    end
    return failed == 0
end

if WGH then
    if WGH.Events and WGH.Events.SetErrorSink then
        WGH.Events:SetErrorSink(function(event, errStr, moduleName)
            RecordDevError(GetDevErrorLog(), event, errStr, moduleName)
        end)
    end

    EnsureDevTaintLogEnabled()
    if _G.CreateFrame then
        local diagFrame = _G.CreateFrame("Frame", "WowGoblinHelperDevDiagFrame")
        diagFrame:RegisterEvent("PLAYER_LOGIN")
        diagFrame:RegisterEvent("ADDON_ACTION_BLOCKED")
        diagFrame:RegisterEvent("ADDON_ACTION_FORBIDDEN")
        diagFrame:SetScript("OnEvent", function(_, event, arg1, arg2)
            if event == "PLAYER_LOGIN" then
                EnsureDevTaintLogEnabled()
                return
            end
            local inCombat = (_G.InCombatLockdown and _G.InCombatLockdown()) and true or false
            local stackStr = nil
            if _G.debugstack then
                local okStack, st = pcall(_G.debugstack, 2, 2, 0)
                if okStack then
                    stackStr = st
                end
            end
            local msg, addonStr = FormatTaintDiagnostic(arg1, arg2, inCombat, stackStr)
            RecordDevError(GetDevErrorLog(), event, msg, "Taint:" .. addonStr)
        end)
    end

    WGH:RegisterSlashHandler("test", function()
        RunSuite(WGH)
    end, "Run built-in self-test suite")

    WGH:RegisterSlashHandler("errors", function(rest)
        local sub = type(rest) == "string" and string.lower(rest:match("^%s*(.-)%s*$") or "") or ""
        local log = GetDevErrorLog()
        if sub == "clear" then
            WGH.Utils.Wipe(log)
            WGH:Print("Cleared recorded dev errors.")
            return
        end
        if #log == 0 then
            WGH:Print("|cff44ff44No recorded WGH event errors.|r")
            return
        end
        WGH:Print(string.format("Recorded WGH dev errors (%d, '/wgh errors clear' to wipe):", #log))
        for i, e in ipairs(log) do
            local tsVal = e.lastTs or e.ts or 0
            local tsText = (_G.date and _G.date("%Y-%m-%d %H:%M:%S", tsVal)) or tostring(tsVal)
            local zoneTag = (e.zone and e.zone ~= "") and (" [" .. e.zone .. "]") or ""
            local cntTag = ((e.count or 1) > 1) and (" x" .. tostring(e.count)) or ""
            WGH:Print(string.format("#%d %s%s (%s / %s)%s: %s", i, tsText, zoneTag, tostring(e.event), tostring(e.module), cntTag, tostring(e.err)))
        end
    end, "Show or clear dev-only persistent error log (/wgh errors [clear])")
end
