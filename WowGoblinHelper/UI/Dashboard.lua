local _, ns = ...
local WGH = ns.WGH

local Dashboard = WGH:RegisterModule("Dashboard", {})

local panel = nil
local selectedDays = 1
local graphUseTotal = false -- false = Liquid Gold, true = Gold + Active AH
local scopeAllChars = false -- false = This Character, true = All Characters (Realm/Faction)

local rangeDropdown = nil
local RANGE_OPTIONS = {
    { value = 1,  label = "24 Hours" },
    { value = 7,  label = "7 Days" },
    { value = 30, label = "30 Days" },
    { value = 0,  label = "All Time" },
}
local graphModeBtn = nil
local scopeBtn = nil
local windowTitle = nil
local summaryRow1, summaryRow2

local ledgerList = nil
local ledgerSearchBox = nil
local itemInfoPending = false
local liveRefreshPending = false

-- Cached item table slice so typing in the search filter never re-aggregates history on each keystroke
local cachedItemsRaw = nil
local cachedItemsScope = nil
local cachedItemsDays = nil

function Dashboard:OnInit()
    WGH:RegisterSlashHandler("ledger", function()
        self:TogglePanel()
    end, "Open the Ledger, Expenses & Net Worth window")
end

function Dashboard:OnEnable()
end

function Dashboard:OnDisable()
    WGH.Events:UnregisterAll(self)
    if panel then
        panel:Hide()
    end
end

function Dashboard:GetGraphViewState()
    return selectedDays, graphUseTotal, scopeAllChars
end

function Dashboard:InvalidateItemsCache()
    cachedItemsRaw = nil
end

function Dashboard:NotifyDataChanged()
    self:InvalidateItemsCache()
    if not (panel and panel:IsShown()) or liveRefreshPending then
        return
    end
    liveRefreshPending = true
    WGH.Compat.After(0.20, function()
        liveRefreshPending = false
        self:RefreshIfShown()
    end)
end

function Dashboard:OnItemInfoReceived(_, _, success)
    if not success or not (panel and panel:IsShown()) or itemInfoPending then
        return
    end
    itemInfoPending = true
    WGH.Compat.After(0.25, function()
        itemInfoPending = false
        self:InvalidateItemsCache()
        self:RefreshIfShown()
    end)
end

function Dashboard:RefreshIfShown()
    if panel and panel:IsShown() then
        self:Refresh()
    end
end

function Dashboard:TogglePanel()
    if not panel then
        self:BuildPanel()
    end
    if panel:IsShown() then
        panel:Hide()
    else
        self:ShowPanel()
    end
end

function Dashboard:ShowPanel()
    if not panel then
        self:BuildPanel()
    end
    self:InvalidateItemsCache()
    local ledger = WGH:GetModule("Ledger")
    if ledger then
        ledger:RecordNetWorthSnapshot(false)
        if ledger.WarmUnresolvedNames then
            ledger:WarmUnresolvedNames()
        end
    end
    panel:Show()
    self:Refresh()
end

function Dashboard:BuildPanel()
    panel = WGH.Widgets.CreatePanel("WowGoblinHelperLedgerWindow", UIParent, 760, 586)
    panel:SetPoint("CENTER")
    panel:SetFrameStrata("HIGH")
    panel:SetMovable(true)
    panel:RegisterForDrag("LeftButton")
    panel:SetScript("OnDragStart", panel.StartMoving)
    panel:SetScript("OnDragStop", panel.StopMovingOrSizing)
    panel:SetScript("OnShow", function()
        if WGH:IsModuleEnabled("Dashboard") then
            WGH.Events:Register("GET_ITEM_INFO_RECEIVED", self, self.OnItemInfoReceived)
            WGH.Events:Register("ITEM_DATA_LOAD_RESULT", self, self.OnItemInfoReceived)
        end
    end)
    panel:SetScript("OnHide", function()
        WGH.Events:Unregister("GET_ITEM_INFO_RECEIVED", self)
        WGH.Events:Unregister("ITEM_DATA_LOAD_RESULT", self)
    end)
    panel:Hide()

    windowTitle = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    windowTitle:SetPoint("TOPLEFT", 14, -12)
    windowTitle:SetText("|cffffd100WoW Goblin Helper|r |cffdddddd— Ledger, Expenses & Net Worth|r")

    local closeBtn = CreateFrame("Button", nil, panel, "UIPanelCloseButton")
    closeBtn:SetPoint("TOPRIGHT", -2, -2)
    closeBtn:SetScript("OnClick", function()
        panel:Hide()
    end)

    rangeDropdown = WGH.Widgets.CreateDropdown(
        panel,
        124,
        RANGE_OPTIONS,
        function() return selectedDays end,
        function(val)
            selectedDays = val
            self:InvalidateItemsCache()
            self:Refresh()
        end
    )
    rangeDropdown:SetSize(124, 24)
    rangeDropdown:SetPoint("TOPLEFT", 14, -39)

    graphModeBtn = WGH.Widgets.CreateButton(panel, "Graph: Liquid Gold", 145, 24, function()
        graphUseTotal = not graphUseTotal
        graphModeBtn:SetText(graphUseTotal and "Graph: Gold + AH" or "Graph: Liquid Gold")
        if self.RefreshGraph then
            self:RefreshGraph()
        end
    end)
    graphModeBtn:SetPoint("TOPRIGHT", -14, -39)

    scopeBtn = WGH.Widgets.CreateButton(panel, "Scope: This Char", 132, 24, function()
        scopeAllChars = not scopeAllChars
        scopeBtn:SetText(scopeAllChars and "Scope: All Chars" or "Scope: This Char")
        self:InvalidateItemsCache()
        self:Refresh()
    end)
    scopeBtn:SetPoint("RIGHT", graphModeBtn, "LEFT", -6, 0)

    -- Summary Box (2 clean rows: Income vs Expenses/Crafting)
    local sumBox = CreateFrame("Frame", nil, panel)
    sumBox:SetPoint("TOPLEFT", 14, -70)
    sumBox:SetPoint("TOPRIGHT", -14, -70)
    sumBox:SetHeight(48)

    local sbg = sumBox:CreateTexture(nil, "BACKGROUND")
    sbg:SetAllPoints()
    sbg:SetColorTexture(0.12, 0.09, 0.06, 0.85)

    local sborder = sumBox:CreateTexture(nil, "ARTWORK")
    sborder:SetPoint("BOTTOMLEFT", sumBox, "BOTTOMLEFT", 0, 0)
    sborder:SetPoint("BOTTOMRIGHT", sumBox, "BOTTOMRIGHT", 0, 0)
    sborder:SetHeight(1)
    sborder:SetColorTexture(0.45, 0.36, 0.20, 0.85)

    summaryRow1 = sumBox:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    summaryRow1:SetPoint("TOPLEFT", 10, -8)
    summaryRow1:SetWidth(712)
    summaryRow1:SetJustifyH("LEFT")

    summaryRow2 = sumBox:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    summaryRow2:SetPoint("TOPLEFT", 10, -27)
    summaryRow2:SetWidth(712)
    summaryRow2:SetJustifyH("LEFT")

    if self.BuildGraphSection then
        self:BuildGraphSection(panel)
    end

    ledgerSearchBox = WGH.Widgets.CreateSearchBox(panel, 210, "Filter ledger items...", function()
        self:RefreshItemsOnly()
    end)
    ledgerSearchBox:SetPoint("TOPLEFT", 18, -304)

    local filterHint = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    filterHint:SetPoint("LEFT", ledgerSearchBox, "RIGHT", 10, 0)
    filterHint:SetText("|cffaaaaaaClick headers to sort  •  Click row at AH to search  •  Shift-Click to link|r")

    local cols = {
        {
            title = "Item",
            width = 216,
            defaultAsc = true,
            sortKey = function(r)
                return r.name or (r.itemID and WGH.Compat.GetItemInfoCached(r.itemID)) or ""
            end,
            getter = function(r)
                return WGH.Utils.ResolveItemDisplay(r, true)
            end,
        },
        { title = "Sold", width = 48, align = "RIGHT", sortKey = "soldQty", getter = function(r) return tostring(r.soldQty or 0) end },
        { title = "Bought", width = 54, align = "RIGHT", sortKey = "boughtQty", getter = function(r) return tostring(r.boughtQty or 0) end },
        {
            title = "Exp/Canc",
            width = 66,
            align = "RIGHT",
            sortKey = function(r) return r.failedQty or r.failedEvents or 0 end,
            getter = function(r) return tostring(r.failedQty or r.failedEvents or 0) end,
        },
        {
            title = "Sale Rate",
            width = 70,
            align = "RIGHT",
            sortKey = "saleRate",
            getter = function(r)
                if not r.saleRate then return "|cff888888-|r" end
                local pct = WGH.Utils.Round(r.saleRate * 100)
                local col = pct >= 60 and "|cff44ff44" or (pct >= 30 and "|cffffcc00" or "|cffff5555")
                return string.format("%s%d%%|r", col, pct)
            end,
        },
        { title = "AH Revenue", width = 120, align = "RIGHT", defaultSort = true, sortKey = "soldGold", getter = function(r) return WGH.Utils.FormatMoney(r.soldGold) end },
        { title = "AH Bought", width = 120, align = "RIGHT", sortKey = "boughtGold", getter = function(r) return WGH.Utils.FormatMoney(r.boughtGold) end },
    }

    ledgerList = WGH.Widgets.CreateScrollList(panel, 732, 242, 22, cols, function(row)
        if AuctionHouseFrame and AuctionHouseFrame:IsShown() then
            local ah = WGH:GetModule("AuctionHouse")
            if ah and ah.RunAHSearchByItem then
                ah:RunAHSearchByItem(row.itemID, row.name)
            end
        end
    end)
    ledgerList:SetPoint("TOPLEFT", 14, -330)
end

function Dashboard:Refresh()
    if rangeDropdown and rangeDropdown.RefreshText then
        rangeDropdown:RefreshText()
    end
    if windowTitle then
        if scopeAllChars then
            windowTitle:SetText("|cffffd100WoW Goblin Helper|r |cffdddddd— Realm Ledger (All Characters)|r")
        else
            local displayName = WGH.Compat.GetCharacterDisplayName()
            windowTitle:SetText("|cffffd100WoW Goblin Helper|r |cffdddddd— Character Ledger (" .. tostring(displayName) .. ")|r")
        end
    end

    local ledger = WGH:GetModule("Ledger")
    if not ledger then
        return
    end

    local sum = scopeAllChars and ledger:GetRealmPeriodSummary(selectedDays) or ledger:GetPeriodSummary(selectedDays)
    if summaryRow1 then
        summaryRow1:SetText(string.format(
            "|cffffd100AH Sales:|r %s     |     |cffffd100Vendor Sales:|r %s     |     |cffffd100Net Cashflow:|r %s",
            WGH.Utils.FormatMoney(sum.sales),
            WGH.Utils.FormatMoney(sum.vendorSales),
            WGH.Utils.FormatProfitLoss(sum.net)
        ))
    end
    if summaryRow2 then
        summaryRow2:SetText(string.format(
            "|cffffd100AH Purchases:|r %s     |     |cffffd100Vendor Spend:|r %s     |     |cffffd100Crafting Spend:|r %s",
            WGH.Utils.FormatMoney(sum.ahBuys),
            WGH.Utils.FormatMoney(sum.vendorBuys),
            WGH.Utils.FormatMoney(sum.craftSpend)
        ))
    end

    if self.RefreshGraph then
        self:RefreshGraph()
    end
    self:RefreshItemsOnly()
end

function Dashboard:RefreshItemsOnly()
    if not ledgerList then
        return
    end
    local ledger = WGH:GetModule("Ledger")
    if not ledger then
        return
    end

    if not cachedItemsRaw or cachedItemsScope ~= scopeAllChars or cachedItemsDays ~= selectedDays then
        cachedItemsRaw = scopeAllChars
            and ledger:GetRealmTrackedItemsList(nil, selectedDays, nil, true)
            or ledger:GetTrackedItemsList(nil, selectedDays, nil, true)
        cachedItemsScope = scopeAllChars
        cachedItemsDays = selectedDays
    end

    local items = cachedItemsRaw
    local query = ledgerSearchBox and (ledgerSearchBox:GetText() or "") or ""
    query = string.lower(query:match("^%s*(.-)%s*$") or "")
    if query ~= "" then
        local filtered = {}
        for _, item in ipairs(items) do
            local n = item.name or (item.itemID and WGH.Compat.GetItemInfoCached(item.itemID)) or ""
            if string.find(string.lower(n), query, 1, true) then
                filtered[#filtered + 1] = item
            end
        end
        items = filtered
    end
    ledgerList:SetData(items, true)
end
