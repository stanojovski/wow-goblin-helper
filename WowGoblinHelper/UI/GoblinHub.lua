local _, ns = ...
local WGH = ns.WGH

-- Unified Flagship Command Center ("Goblin Hub", v3.0.0)
-- Consolidates Overview & Ledger, Market Catalog, Alt Warehouse, Shopping & Queue, and Farming Log
-- under one dark-parchment & bronze-gold window wearing our custom Goblin & Gold Coins emblem.
local GoblinHub = WGH:RegisterModule("GoblinHub", {})

local HUB_WIDTH = 784
local HUB_HEIGHT = 674
local BODY_WIDTH = 760
local BODY_HEIGHT = 558

local LOGO_TEXTURE = WGH.MEDIA_LOGO or "Interface\\AddOns\\WowGoblinHelper\\Media\\Logo"

local TAB_DEFS = {
    { key = "OVERVIEW",  label = "Overview & Ledger", width = 132, moduleName = "Dashboard" },
    { key = "CATALOG",   label = "Market Catalog",    width = 116, moduleName = "MarketCatalogView" },
    { key = "WAREHOUSE", label = "Alt Warehouse",     width = 114, moduleName = "HubWarehouseView" },
    { key = "SHOPPING",  label = "Shopping & Queue",  width = 130, moduleName = "HubShoppingView" },
    { key = "FARMING",   label = "Farming Log",       width = 104, moduleName = "HubFarmingView" },
}

local panel = nil
local activeTabKey = nil
local tabButtons = {}
local tabContainers = {}
local builtTabs = {}
local summaryBtn = nil
local summaryText = nil

local function IsValidTabKey(tabKey)
    for _, def in ipairs(TAB_DEFS) do
        if def.key == tabKey then
            return true
        end
    end
    return false
end

local function GetSavedLastTab()
    local s = WGH.Database and WGH.Database:GetSettings()
    local last = s and s.hub and s.hub.lastTab
    if IsValidTabKey(last) then
        return last
    end
    return "OVERVIEW"
end

local function SaveLastTab(tabKey)
    local s = WGH.Database and WGH.Database:GetSettings()
    if s then
        s.hub = s.hub or {}
        s.hub.lastTab = tabKey
    end
end

function GoblinHub:ComputeEmpireNumbers()
    local liquidChar = (GetMoney and GetMoney()) or 0
    local liquidRealm = liquidChar
    local ahRealm = 0
    local stockRealm = 0

    local rdb = WGH.Database and WGH.Database:GetRealmDB()
    local ledger = WGH:GetModule("Ledger")
    local wh = WGH:GetModule("Warehouse")

    if rdb and rdb.ledger and type(rdb.ledger.netWorth) == "table" then
        local myKey = WGH.Compat.GetCharacterKey()
        local sumGold = 0
        local seenSelf = false
        for cKey, series in pairs(rdb.ledger.netWorth) do
            if cKey == myKey then
                seenSelf = true
                sumGold = sumGold + liquidChar
            elseif type(series) == "table" and #series > 0 then
                sumGold = sumGold + (series[#series].gold or 0)
            end
        end
        if not seenSelf then
            sumGold = sumGold + liquidChar
        end
        liquidRealm = sumGold
    end

    if rdb and type(rdb.inventory) == "table" and ledger and ledger.EstimateActiveAHValue then
        for cKey in pairs(rdb.inventory) do
            ahRealm = ahRealm + (ledger:EstimateActiveAHValue(cKey) or 0)
        end
    end

    if wh and wh.EstimateRealmStoredStockValue then
        stockRealm = wh:EstimateRealmStoredStockValue(rdb) or 0
    end

    return {
        liquidRealm = liquidRealm,
        ahRealm = ahRealm,
        stockRealm = stockRealm,
        empireTotal = liquidRealm + ahRealm + stockRealm,
    }
end

function GoblinHub:RefreshSummary()
    if not summaryText then
        return
    end
    local nums = self:ComputeEmpireNumbers()
    local parts = {
        "|cffb8b0a0Liquid:|r " .. WGH.Utils.FormatMoney(nums.liquidRealm),
        "|cffffd100Empire:|r " .. WGH.Utils.FormatMoney(nums.empireTotal),
    }
    summaryText:SetText(table.concat(parts, "   |cff554832•|r   "))
end

function GoblinHub:RefreshSummaryIfShown()
    if panel and panel:IsShown() then
        self:RefreshSummary()
    end
end

function GoblinHub:RefreshActiveTabIfShown()
    if not (panel and panel:IsShown() and activeTabKey) then
        return
    end
    self:RefreshSummary()
    for _, def in ipairs(TAB_DEFS) do
        if def.key == activeTabKey then
            local mod = WGH:GetModule(def.moduleName)
            if mod and mod.RefreshIfShown then
                mod:RefreshIfShown()
            elseif mod and mod.Refresh then
                mod:Refresh()
            end
            break
        end
    end
end

function GoblinHub:RefreshFarmingTabIfShown()
    if panel and panel:IsShown() and activeTabKey == "FARMING" then
        local mod = WGH:GetModule("HubFarmingView")
        if mod and mod.RefreshIfShown then
            mod:RefreshIfShown()
        end
    end
end

function GoblinHub:OnInit()
    WGH:RegisterSlashHandler("hub", function()
        self:Toggle()
    end, "Open the Goblin Hub (Ledger, Market Catalog, Alt Warehouse, Shopping & Farming)")
end

function GoblinHub:OnDisable()
    if panel then
        panel:Hide()
    end
end

function GoblinHub:IsShown()
    return panel ~= nil and panel:IsShown()
end

function GoblinHub:GetActiveTab()
    return activeTabKey
end

function GoblinHub:BuildPanel()
    if panel then
        return
    end

    panel = WGH.Widgets.CreatePanel("WowGoblinHelperHubWindow", UIParent, HUB_WIDTH, HUB_HEIGHT, true)
    panel:SetPoint("CENTER", UIParent, "CENTER", 0, 22)
    panel:SetFrameStrata("HIGH")
    panel:SetClampedToScreen(true)
    panel:SetMovable(true)
    panel:RegisterForDrag("LeftButton")
    panel:SetScript("OnDragStart", panel.StartMoving)
    panel:SetScript("OnDragStop", panel.StopMovingOrSizing)
    panel:Hide()

    -- Taller Centered Hero Banner (matching Options visual identity!)
    local headerBar = panel:CreateTexture(nil, "BACKGROUND", nil, 1)
    headerBar:SetPoint("TOPLEFT", panel, "TOPLEFT", 6, -6)
    headerBar:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -6, -6)
    headerBar:SetHeight(70)
    headerBar:SetColorTexture(0.16, 0.11, 0.06, 0.94)

    local headerSep = panel:CreateTexture(nil, "ARTWORK")
    headerSep:SetPoint("TOPLEFT", headerBar, "BOTTOMLEFT", 0, 0)
    headerSep:SetPoint("TOPRIGHT", headerBar, "BOTTOMRIGHT", 0, 0)
    headerSep:SetHeight(1)
    headerSep:SetColorTexture(0.45, 0.35, 0.18, 0.65)

    local closeBtn = CreateFrame("Button", nil, panel, "UIPanelCloseButton")
    closeBtn:SetPoint("TOPRIGHT", headerBar, "TOPRIGHT", -1, -1)
    closeBtn:SetScript("OnClick", function()
        panel:Hide()
    end)

    -- Centered Emblem + Title + Version Lockup
    local lockup = CreateFrame("Frame", nil, panel)
    lockup:SetPoint("TOP", headerBar, "TOP", 0, -7)
    lockup:SetSize(290, 38)

    local logo = lockup:CreateTexture(nil, "OVERLAY")
    logo:SetSize(38, 38)
    logo:SetPoint("LEFT", lockup, "LEFT", 0, 0)
    logo:SetTexture(LOGO_TEXTURE)

    local title = lockup:CreateFontString(nil, "OVERLAY", "GameFontNormalHuge")
    title:SetPoint("LEFT", logo, "RIGHT", 12, 1)
    if title.GetFont and title.SetFont then
        local fontPath, _, fontFlags = title:GetFont()
        if fontPath then
            title:SetFont(fontPath, 21, fontFlags or "")
        end
    end
    title:SetTextColor(0.96, 0.78, 0.32)
    title:SetText("WoW Goblin Helper")

    local verText = lockup:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    verText:SetPoint("BOTTOMLEFT", title, "BOTTOMRIGHT", 7, 2)
    verText:SetTextColor(0.64, 0.66, 0.70)
    verText:SetText("v" .. tostring(WGH.version))

    local function SyncHubLockupWidth()
        local tw = (title.GetUnboundedStringWidth and title:GetUnboundedStringWidth())
            or (title.GetStringWidth and title:GetStringWidth())
            or 205
        if tw < 110 then tw = 205 end
        local vw = (verText.GetUnboundedStringWidth and verText:GetUnboundedStringWidth())
            or (verText.GetStringWidth and verText:GetStringWidth())
            or 38
        lockup:SetWidth(38 + 12 + math.ceil(tw) + 7 + math.ceil(vw))
    end
    SyncHubLockupWidth()
    lockup:SetScript("OnShow", SyncHubLockupWidth)

    -- Centered Live Hoverable Empire Summary Strip underneath the Hero Lockup
    summaryBtn = CreateFrame("Button", nil, panel)
    summaryBtn:SetPoint("TOP", lockup, "BOTTOM", 0, -2)
    summaryBtn:SetSize(680, 18)

    summaryText = summaryBtn:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    summaryText:SetPoint("CENTER", summaryBtn, "CENTER", 0, 0)
    summaryText:SetJustifyH("CENTER")
    if summaryText.SetWordWrap then summaryText:SetWordWrap(false) end

    summaryBtn:SetScript("OnEnter", function(btn)
        if not GameTooltip then
            return
        end
        local nums = self:ComputeEmpireNumbers()
        GameTooltip:SetOwner(btn, "ANCHOR_BOTTOM")
        GameTooltip:AddLine("|cffffd100Realm Empire Wealth Breakdown|r")
        GameTooltip:AddDoubleLine("Liquid Gold (All Chars):", WGH.Utils.FormatMoney(nums.liquidRealm), 0.85, 0.85, 0.85, 1, 1, 1)
        GameTooltip:AddDoubleLine("Active AH Listings Est.:", WGH.Utils.FormatMoney(nums.ahRealm), 0.85, 0.85, 0.85, 1, 1, 1)
        GameTooltip:AddDoubleLine("Warehouse Stock Est.:", WGH.Utils.FormatMoney(nums.stockRealm), 0.85, 0.85, 0.85, 1, 1, 1)
        local priceSync = WGH:GetModule("PriceSync")
        if priceSync and priceSync.GetSessionSyncSummary then
            local sCount, sPeer = priceSync:GetSessionSyncSummary()
            if sCount and sCount > 0 then
                GameTooltip:AddLine(" ")
                GameTooltip:AddDoubleLine("Goblin Network Synced:", string.format("%d prices (last: %s)", sCount, tostring(sPeer or "peer")), 0.65, 0.85, 1.0, 0.9, 0.9, 0.9)
            end
        end
        GameTooltip:AddLine(" ")
        GameTooltip:AddDoubleLine("Total Empire Net Worth:", WGH.Utils.FormatMoney(nums.empireTotal), 1.0, 0.84, 0.25, 1, 1, 1)
        GameTooltip:Show()
    end)
    summaryBtn:SetScript("OnLeave", function()
        if GameTooltip then GameTooltip:Hide() end
    end)

    -- Recessed Browser-Tab Well & Left-Aligned Connected Browser Tabs
    local tabRailBg = panel:CreateTexture(nil, "BACKGROUND", nil, 1)
    tabRailBg:SetPoint("TOPLEFT", headerSep, "BOTTOMLEFT", 0, 0)
    tabRailBg:SetPoint("TOPRIGHT", headerSep, "BOTTOMRIGHT", 0, 0)
    tabRailBg:SetHeight(31)
    tabRailBg:SetColorTexture(0.05, 0.04, 0.03, 0.92)

    local tabSep = panel:CreateTexture(nil, "ARTWORK")
    tabSep:SetPoint("TOPLEFT", panel, "TOPLEFT", 6, -108)
    tabSep:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -6, -108)
    tabSep:SetHeight(1)
    tabSep:SetColorTexture(0.68, 0.54, 0.24, 0.90)

    local tabX = 12
    for _, def in ipairs(TAB_DEFS) do
        local key = def.key
        local btn = WGH.Widgets.CreateBrowserTabButton(panel, def.label, def.width, function()
            self:SelectTab(key)
        end)
        btn:SetPoint("BOTTOMLEFT", panel, "TOPLEFT", tabX, -108)
        tabButtons[key] = btn
        tabX = tabX + def.width + 2

        local container = CreateFrame("Frame", nil, panel)
        container:SetPoint("TOPLEFT", panel, "TOPLEFT", 12, -110)
        container:SetSize(BODY_WIDTH, BODY_HEIGHT)
        container:Hide()
        tabContainers[key] = container
    end
end

local function EnsureTabBuilt(tabKey)
    if builtTabs[tabKey] then
        return
    end
    for _, def in ipairs(TAB_DEFS) do
        if def.key == tabKey then
            local mod = WGH:GetModule(def.moduleName)
            local container = tabContainers[tabKey]
            if mod and container and mod.BuildIntoContainer then
                builtTabs[tabKey] = true
                mod:BuildIntoContainer(container)
            end
            break
        end
    end
end

function GoblinHub:SelectTab(tabKey)
    if not IsValidTabKey(tabKey) then
        tabKey = GetSavedLastTab()
    end
    self:BuildPanel()

    activeTabKey = tabKey
    SaveLastTab(tabKey)
    EnsureTabBuilt(tabKey)

    for key, btn in pairs(tabButtons) do
        btn:SetActive(key == tabKey)
    end
    for key, frame in pairs(tabContainers) do
        if key == tabKey then
            frame:Show()
        else
            frame:Hide()
        end
    end

    self:RefreshSummary()

    for _, def in ipairs(TAB_DEFS) do
        if def.key == tabKey then
            local mod = WGH:GetModule(def.moduleName)
            if mod and mod.OnTabActivated then
                mod:OnTabActivated()
            elseif mod and mod.Refresh then
                mod:Refresh()
            end
            break
        end
    end
end

function GoblinHub:OpenTab(tabKey)
    self:BuildPanel()
    panel:Show()
    if WGH.Widgets and WGH.Widgets.RaisePanel then
        WGH.Widgets.RaisePanel(panel)
    end
    self:SelectTab(tabKey or GetSavedLastTab())
end

function GoblinHub:ToggleTab(tabKey)
    self:BuildPanel()
    if panel:IsShown() and activeTabKey == tabKey then
        panel:Hide()
    else
        self:OpenTab(tabKey)
    end
end

function GoblinHub:Toggle()
    self:BuildPanel()
    if panel:IsShown() then
        panel:Hide()
    else
        self:OpenTab(GetSavedLastTab())
    end
end
