local _, ns = ...
local WGH = ns.WGH
local AH = WGH:GetModule("AuctionHouse")

--------------------------------------------------------------------------------
-- TAB 1: SHOPPING / DEALS (NPC -> AH & Neutral -> Faction)
--------------------------------------------------------------------------------
local dealList = nil
local dealFilter = "ALL"
local searchBox = nil
local typeDropdown = nil
local categoryDropdown = nil
local dealHintText = nil
local dealMonotonicRem = nil
local manualPromptFrame = nil
local dealsLoadedThisVisit = false

local DEAL_FILTER_OPTIONS = {
    { value = "ALL",           label = "All Deals" },
    { value = "VENDOR_RESELL", label = "NPC -> AH" },
    { value = "NEUTRAL",       label = "Neutral -> Faction" },
}

local DEAL_CATEGORY_OPTIONS = {
    { value = "ALL",           label = "All Categories" },
    { value = "TRADE_GOODS",   label = "Trade Goods Only" },
    { value = "MATS_CONSUMES", label = "Mats & Consumables" },
    { value = "RECIPES",       label = "Recipes & Books" },
}

local VALID_CATEGORY_FILTERS = {
    ALL = true,
    TRADE_GOODS = true,
    MATS_CONSUMES = true,
    RECIPES = true,
}

local function GetSavedCategoryFilter()
    local s = WGH.Database and WGH.Database:GetSettings()
    local val = s and s.deals and s.deals.categoryFilter
    if val and VALID_CATEGORY_FILTERS[val] then
        return val
    end
    return "ALL"
end

local function SetSavedCategoryFilter(val)
    if not VALID_CATEGORY_FILTERS[val] then
        val = "ALL"
    end
    local s = WGH.Database and WGH.Database:GetSettings()
    if s then
        s.deals = s.deals or {}
        s.deals.categoryFilter = val
    end
end

function AH:GetCurrentDealFilter()
    return dealFilter
end

function AH:GetCurrentDealCategoryFilter()
    return GetSavedCategoryFilter()
end

local function IsManualDealsMode()
    local s = WGH.Database and WGH.Database:GetSettings()
    return (s and s.deals and s.deals.manualLoad == true) or false
end

function AH:IsDealsAwaitingManualTrigger()
    return IsManualDealsMode() and not dealsLoadedThisVisit
end

function AH:ResetDealsVisitState()
    dealsLoadedThisVisit = false
    dealMonotonicRem = nil
    if manualPromptFrame and not IsManualDealsMode() then
        manualPromptFrame:Hide()
    end
end

function AH:TriggerManualDealsLoad()
    dealsLoadedThisVisit = true
    dealMonotonicRem = nil
    if manualPromptFrame then
        manualPromptFrame:Hide()
    end
    self:RefreshDeals(true, false)
end

function AH:OnDealsManualModeChanged()
    dealsLoadedThisVisit = not IsManualDealsMode()
    dealMonotonicRem = nil
    if self:IsContentShown() and self:GetActiveTab() == "DEALS" then
        self:RefreshDeals(false, false)
    elseif manualPromptFrame and not self:IsDealsAwaitingManualTrigger() then
        manualPromptFrame:Hide()
    end
end

local function ApplyDealsUIFilters(rawDeals)
    local query = searchBox and (searchBox:GetText() or "") or ""
    query = string.lower(query:match("^%s*(.-)%s*$") or "")
    local catFilter = GetSavedCategoryFilter()

    if query == "" and catFilter == "ALL" then
        return rawDeals
    end

    local arb = WGH:GetModule("Arbitrage")
    local filtered = {}
    for _, d in ipairs(rawDeals) do
        local passCat = (catFilter == "ALL") or (not arb) or arb.MatchesCategoryFilter(d.classID, d.itemID, catFilter)
        if passCat then
            if query == "" then
                filtered[#filtered + 1] = d
            else
                local name = d.name or (d.itemID and WGH.Compat.GetItemInfoCached(d.itemID)) or ("item " .. tostring(d.itemID or ""))
                if string.find(string.lower(name), query, 1, true) then
                    filtered[#filtered + 1] = d
                end
            end
        end
    end
    return filtered
end

function AH:BuildDealsView()
    local contentFrame = self:GetContentFrame()
    if not contentFrame then
        return
    end

    local view = CreateFrame("Frame", nil, contentFrame)
    view:SetPoint("TOPLEFT", 10, -36)
    view:SetPoint("BOTTOMRIGHT", -10, 8)
    self.views.DEALS = view
    dealFilter = "ALL"

    searchBox = WGH.Widgets.CreateSearchBox(
        view,
        210,
        "Filter deals or search AH...",
        function()
            self:RefreshDeals(false, true)
        end,
        function(txt)
            if txt ~= "" then
                self:RunAHSearchByItem(nil, txt)
            end
        end
    )
    searchBox:SetPoint("TOPLEFT", 4, -2)

    local searchBtn = WGH.Widgets.CreateButton(view, "Search AH", 84, 22, function()
        local txt = searchBox:GetText() or ""
        if txt ~= "" then
            self:RunAHSearchByItem(nil, txt)
        end
    end)
    searchBtn:SetPoint("LEFT", searchBox, "RIGHT", 6, 0)

    categoryDropdown = WGH.Widgets.CreateDropdown(
        view,
        164,
        DEAL_CATEGORY_OPTIONS,
        GetSavedCategoryFilter,
        function(val)
            SetSavedCategoryFilter(val)
            dealMonotonicRem = nil
            if self.IsLiveQueueActiveFor and self:IsLiveQueueActiveFor("DEALS") and self.StopLiveQueue then
                self:StopLiveQueue()
            end
            self:RefreshDeals(false, false)
        end
    )
    categoryDropdown:SetPoint("TOPRIGHT", 0, -2)

    typeDropdown = WGH.Widgets.CreateDropdown(
        view,
        152,
        DEAL_FILTER_OPTIONS,
        function() return dealFilter end,
        function(val)
            dealFilter = val
            dealMonotonicRem = nil
            self:RefreshDeals(false, false)
        end
    )
    typeDropdown:SetPoint("RIGHT", categoryDropdown, "LEFT", -8, 0)

    local cols = {
        {
            title = "Item",
            width = 204,
            defaultAsc = true,
            sortKey = function(d)
                return d.name or (d.itemID and WGH.Compat.GetItemInfoCached(d.itemID)) or ""
            end,
            getter = function(d)
                return WGH.Utils.ResolveItemDisplay(d)
            end,
        },
        {
            title = "Type",
            width = 96,
            defaultAsc = true,
            sortKey = "dealType",
            getter = function(d)
                if d.dealType == "VENDOR_RESELL" then
                    return "|cff66ccffNPC->AH|r"
                elseif d.dealType == "NEUTRAL" then
                    if d.unverifiedNeutral then
                        return "|cff33d6b5N->Fac|r |cffffcc00[Unv]|r"
                    end
                    return "|cff33d6b5Neutral->Fac|r"
                end
                return tostring(d.dealType or "")
            end,
        },
        {
            title = "Qty",
            width = 42,
            align = "RIGHT",
            sortKey = "quantity",
            getter = function(d) return tostring(d.quantity or 1) end,
        },
        {
            title = "Buy Unit",
            width = 108,
            align = "RIGHT",
            defaultAsc = true,
            sortKey = "unitPrice",
            getter = function(d) return WGH.Utils.FormatMoney(d.unitPrice) end,
        },
        {
            title = "Ref Value",
            width = 108,
            align = "RIGHT",
            sortKey = "refValue",
            getter = function(d) return WGH.Utils.FormatMoney(d.refValue) end,
        },
        {
            title = "ROI",
            width = 52,
            align = "RIGHT",
            sortKey = "roi",
            getter = function(d)
                if not d.roi then return "|cff888888-|r" end
                local pct = math.min(999, WGH.Utils.Round(d.roi * 100))
                local col = pct >= 40 and "|cff44ff44" or "|cff88ff88"
                return string.format("%s+%d%%|r", col, pct)
            end,
        },
        {
            title = "Est Profit",
            width = 116,
            align = "RIGHT",
            defaultSort = true,
            sortKey = "estProfit",
            getter = function(d) return WGH.Utils.FormatProfitLoss(d.estProfit) end,
        },
    }

    dealList = WGH.Widgets.CreateScrollList(view, 764, 326, 22, cols, function(deal)
        local baseName, link = WGH.Compat.GetItemInfo(deal.itemID)
        local dispItem = deal.itemLink or link or deal.name or baseName or ("Item " .. deal.itemID)
        if deal.dealType == "VENDOR_RESELL" then
            local crafting = WGH:GetModule("Crafting")
            local src = (crafting and crafting.GetVendorSupplySource and crafting:GetVendorSupplySource(deal.itemID)) or "NPC Supplier"
            local bartRank = (WGH.Compat.GetBarteringRank and WGH.Compat.GetBarteringRank()) or 0
            local bartTag = bartRank > 0 and string.format(" (Bartering -%d%%)", bartRank * 5) or ""
            WGH:Print(string.format(
                "|cff66ccffNPC -> AH:|r Buy %s from |cffffd100%s|r for %s%s -> Post @ %s (Est net: %s each).",
                dispItem,
                src,
                WGH.Utils.FormatMoney(deal.unitPrice),
                bartTag,
                WGH.Utils.FormatMoney(deal.refValue),
                WGH.Utils.FormatProfitLoss(deal.estProfit)
            ))
        elseif deal.dealType == "NEUTRAL" then
            WGH:Print(string.format(
                "|cff33d6b5Neutral -> Faction:|r Buy %s on Neutral AH @ %s -> Sell on Faction AH @ %s (Est net after 5%% cut: %s each).",
                dispItem,
                WGH.Utils.FormatMoney(deal.unitPrice),
                WGH.Utils.FormatMoney(deal.refValue),
                WGH.Utils.FormatProfitLoss(deal.estProfit)
            ))
        end
        self:RunAHSearchByItem(deal.itemID, baseName or deal.name)
    end)
    dealList:SetPoint("TOPLEFT", 0, -28)

    manualPromptFrame = CreateFrame("Frame", nil, view)
    manualPromptFrame:SetPoint("TOPLEFT", 0, -52)
    manualPromptFrame:SetPoint("BOTTOMRIGHT", 0, 32)
    manualPromptFrame:SetFrameLevel(dealList:GetFrameLevel() + 15)
    manualPromptFrame:EnableMouse(true)

    local manualTitle = manualPromptFrame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    manualTitle:SetPoint("CENTER", 0, 24)
    manualTitle:SetText("|cffffd100Manual Shopping / Deals Mode|r")

    local manualSub = manualPromptFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    manualSub:SetPoint("CENTER", 0, 4)
    manualSub:SetText("|cffbbbbbbSelect your deal & category filters above, then click below to scan and filter deals.|r")

    local manualBtn = WGH.Widgets.CreateButton(manualPromptFrame, "Scan & Filter Deals", 176, 28, function()
        self:TriggerManualDealsLoad()
    end)
    manualBtn:SetPoint("CENTER", 0, -24)
    manualPromptFrame:Hide()

    dealHintText = view:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    dealHintText:SetPoint("BOTTOMLEFT", 4, 6)
    dealHintText:SetText("|cffaaaaaaClick any deal row to inspect on the AH (Shift-Click to link). Click column headers to sort.|r")

    local refreshDealsBtn = WGH.Widgets.CreateButton(view, "Refresh Deals", 115, 24, function()
        self:TriggerManualDealsLoad()
    end)
    refreshDealsBtn:SetPoint("BOTTOMRIGHT", 0, 2)
end

function AH:OnDealsCandidateResolved()
    local arb = WGH:GetModule("Arbitrage")
    if not arb or not dealList then
        return
    end
    local rawDeals = arb:ScanRecordedDeals(dealFilter, false)
    local deals = ApplyDealsUIFilters(rawDeals)
    dealList:SetData(deals, true)
end

function AH:OnDealsPullStep(_, remainingCount)
    if dealMonotonicRem == nil or remainingCount < dealMonotonicRem then
        dealMonotonicRem = remainingCount
    end
    local arb = WGH:GetModule("Arbitrage")
    local rawDeals = (arb and arb:GetLastDeals()) or {}
    local shownCount = #ApplyDealsUIFilters(rawDeals)
    if dealHintText then
        dealHintText:SetText(string.format(
            "|cffffd100Verifying recipe/item buyouts (%d left)...|r |cffaaaaaaShowing %d deals.|r",
            dealMonotonicRem or remainingCount,
            shownCount
        ))
    end
end

function AH:RefreshDeals(forceRefresh, preserveScroll)
    local arb = WGH:GetModule("Arbitrage")
    if not arb or not dealList then
        return
    end
    if forceRefresh then
        dealMonotonicRem = nil
    end
    if preserveScroll == nil then
        preserveScroll = (forceRefresh == true)
    end

    if typeDropdown and typeDropdown.RefreshText then
        typeDropdown:RefreshText()
    end
    if categoryDropdown and categoryDropdown.RefreshText then
        categoryDropdown:RefreshText()
    end

    if self:IsDealsAwaitingManualTrigger() then
        if self.IsLiveQueueActiveFor and self:IsLiveQueueActiveFor("DEALS") and self.StopLiveQueue then
            self:StopLiveQueue()
        end
        dealList:SetData({}, false)
        if manualPromptFrame then
            manualPromptFrame:Show()
        end
        if dealHintText then
            dealHintText:SetText("|cffaaaaaaManual Deals mode active — click 'Scan & Filter Deals' to load deals for this AH visit.|r")
        end
        return
    end
    if manualPromptFrame then
        manualPromptFrame:Hide()
    end

    local rawDeals = arb:ScanRecordedDeals(dealFilter, forceRefresh)
    local deals = ApplyDealsUIFilters(rawDeals)
    dealList:SetData(deals, preserveScroll)

    if not dealHintText then
        return
    end

    local now = time()
    local pricing = WGH:GetModule("Pricing")

    local nextCand, remainingVerify = nil, 0
    if arb.GetNextUnverifiedCandidate then
        nextCand, remainingVerify = arb:GetNextUnverifiedCandidate(dealFilter, GetSavedCategoryFilter())
    end
    if nextCand and self:GetActiveTab() == "DEALS" and pricing and not pricing:IsScanBusy() then
        if dealMonotonicRem == nil or remainingVerify < dealMonotonicRem then
            dealMonotonicRem = remainingVerify
        end
        self:EnsureDealsVerifierRunning()
        if self:IsLiveQueueActiveFor("DEALS") then
            dealHintText:SetText(string.format(
                "|cffffd100Verifying recipe/item buyouts (%d left)...|r |cffaaaaaaShowing %d deals.|r",
                dealMonotonicRem or remainingVerify,
                #deals
            ))
            return
        end
    else
        dealMonotonicRem = 0
    end

    if dealFilter == "NEUTRAL" then
        local neutralDB = WGH.Database:GetNeutralDB()
        local lastN = neutralDB and math.max(neutralDB.lastFullScan or 0, neutralDB.lastQuickScan or 0) or 0
        if lastN > 0 then
            local ageStr = WGH.Utils.FormatAge(now - lastN)
            dealHintText:SetText(string.format(
                "|cff33d6b5Showing %d Neutral -> Faction deals (Neutral scan: %s). Buy Neutral, sell Faction (5%% cut).|r",
                #deals,
                ageStr
            ))
        elseif #deals > 0 then
            dealHintText:SetText(string.format("|cff33d6b5Showing %d Neutral -> Faction deals.|r", #deals))
        else
            dealHintText:SetText("|cff33d6b5Scan at Booty Bay, Tanaris, or Everlook to find Neutral -> Faction deals (kept 12h).|r")
        end
        return
    end

    local activeDB = pricing and pricing:GetActivePriceDB() or WGH.Database:GetRealmDB()
    local lastScan = activeDB and math.max(activeDB.lastFullScan or 0, activeDB.lastQuickScan or 0) or 0
    local neutralDB = WGH.Database:GetNeutralDB()
    local lastN = neutralDB and math.max(neutralDB.lastFullScan or 0, neutralDB.lastQuickScan or 0) or 0

    if lastScan == 0 and lastN == 0 and #deals == 0 then
        dealHintText:SetText("|cffaaaaaaRun 'Full AH Scan' or 'Quick Scan (Mats)' to populate NPC -> AH and Neutral -> Faction deals.|r")
        return
    end

    local ahPrefix = (pricing and pricing:IsAtNeutralAH()) and "Neutral " or ""
    local scanSuffix = (lastScan > 0) and (", scan: " .. WGH.Utils.FormatAge(now - lastScan)) or ""
    local bartRank = (WGH.Compat.GetBarteringRank and WGH.Compat.GetBarteringRank()) or 0
    local bartNote = bartRank > 0 and string.format(", Bartering -%d%% active", bartRank * 5) or ""

    if dealFilter == "VENDOR_RESELL" then
        dealHintText:SetText(string.format(
            "|cff66ccffShowing %d %sNPC -> AH supply/recipe deals|r |cffaaaaaa(after AH cut + 2h deposit%s%s). Click row for vendor info.|r",
            #deals, ahPrefix, bartNote, scanSuffix
        ))
    else
        dealHintText:SetText(string.format(
            "|cffaaaaaaShowing %d %sdeals (NPC -> AH & Neutral -> Faction%s%s). Click row for details.|r",
            #deals, ahPrefix, bartNote, scanSuffix
        ))
    end
end
