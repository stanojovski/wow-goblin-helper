local _, ns = ...
local WGH = ns.WGH

-- Standalone Zero-Taint Market Catalog Window (/wgh items, or Shift-Left-Click Minimap)
-- Browse & search cached Faction / Neutral AH items without needing them in bags, inspect full WGH tooltips,
-- compare Best Source (NPC vs Craft vs Faction vs Neutral), and scrub a daily price trend mini-sparkline.
local MarketCatalogView = WGH:RegisterModule("MarketCatalogView", {})

local PANEL_WIDTH = 760
local PANEL_HEIGHT = 552

local SPARK_PAD_X = 7
local SPARK_PAD_Y = 7
local SPARK_PLOT_W = 292
local SPARK_PLOT_H = 52

local SOURCE_OPTIONS = {
    { value = "ALL",     label = "All Cached" },
    { value = "FACTION", label = "Faction AH" },
    { value = "NEUTRAL", label = "Neutral AH" },
}

local CATEGORY_OPTIONS = {
    { value = "ALL",         label = "All Categories" },
    { value = "TRADE_GOODS", label = "Trade Goods" },
    { value = "CONSUMABLES", label = "Consumables" },
    { value = "RECIPES",     label = "Recipes" },
    { value = "GEAR",        label = "Weapons & Armor" },
    { value = "MISC",        label = "Miscellaneous" },
}

local SOURCE_BADGES = {
    VENDOR  = "|cff66ccffNPC|r ",
    CRAFT   = "|cff55ff55Craft|r ",
    FACTION = "|cffffe082Faction|r ",
    NEUTRAL = "|cffffaa44Neutral|r ",
}

local QUALITY_HEX = {
    [0] = "9d9d9d",
    [1] = "ffffff",
    [2] = "1eff00",
    [3] = "0070dd",
    [4] = "a335ee",
    [5] = "ff8000",
    [6] = "e6cc80",
}

local panel = nil
local searchBox = nil
local sourceDropdown = nil
local categoryDropdown = nil
local countBadgeText = nil
local catalogList = nil
local footerText = nil

local activeSourceFilter = "ALL"
local activeCategoryFilter = "ALL"
local itemRefreshPending = false
local linkHookInstalled = false

-- Detail card & mini-sparkline widgets
local detailCard = nil
local detailIconBtn = nil
local detailIconTex = nil
local detailTitleText = nil
local detailLine1Text = nil
local detailLine2Text = nil
local detailLine3Text = nil

local sparkHeaderLeft = nil
local sparkHeaderRight = nil
local sparkPlot = nil
local sparkEmptyText = nil
local sparkLines = {}
local sparkGlowLines = {}
local sparkDots = {}
local sparkHoverLine = nil
local sparkHoverDot = nil

local activeSparkPoints = nil
local activeSparkCoordsX = {}
local activeSparkCoordsY = {}
local activeSparkSummaryRight = ""
local activeSelectedRow = nil

--------------------------------------------------------------------------------
-- LIFECYCLE & SLASH COMMANDS
--------------------------------------------------------------------------------
function MarketCatalogView:OnInit()
    WGH:RegisterSlashHandler("items", function()
        self:TogglePanel()
    end, "Open the Market Catalog (search cached AH item prices & trends)")
end

function MarketCatalogView:OnEnable()
end

function MarketCatalogView:OnDisable()
    WGH.Events:UnregisterAll(self)
    local mc = WGH:GetModule("MarketCatalog")
    if mc and mc.SetHydrationActive then
        mc:SetHydrationActive(false)
    end
    if panel then
        panel:Hide()
    end
end

function MarketCatalogView:TogglePanel()
    if not panel then
        self:BuildPanel()
    end
    if panel:IsShown() then
        panel:Hide()
    else
        self:ShowPanel()
    end
end

function MarketCatalogView:ShowPanel()
    if not panel then
        self:BuildPanel()
    end
    panel:Show()
    self:Refresh(false)
end

function MarketCatalogView:RefreshIfShown()
    if panel and panel:IsShown() then
        self:Refresh(true)
    end
end

local function GetItemLoadEventName()
    if C_Item and type(C_Item.RequestLoadItemDataByID) == "function" then
        return "ITEM_DATA_LOAD_RESULT"
    end
    return "GET_ITEM_INFO_RECEIVED"
end

local function PrioritizeVisibleCatalogRows(mc)
    if not catalogList or not mc or not mc.PrioritizeHydrationRange then
        return
    end
    local sIdx, eIdx, list = catalogList:GetVisibleRange()
    mc:PrioritizeHydrationRange(sIdx, eIdx, list)
end

local function UpdateFooterStatus(mc)
    if not footerText then
        return
    end
    local baseHint = "|cff999999Hover: Full tooltip  •  Click: Price trend  •  Shift-Click: Link (or search open AH)|r"
    if mc and mc.GetHydrationProgress then
        local active, done, total = mc:GetHydrationProgress()
        if active and total > 0 then
            footerText:SetText(string.format("%s  |cffffd100•  Loading names (%d / %d)...|r", baseHint, done, total))
            return
        end
    end
    footerText:SetText(baseHint)
end

-- Fast-path repaint during background name hydration: repaints ONLY the 15 visible rows (<0.05ms, 0 allocations)
-- unless the user is actively filtering by text or sorting alphabetically by Item Name.
function MarketCatalogView:RepaintHydratedVisible()
    if not (panel and panel:IsShown() and catalogList) then
        return
    end
    local query = (searchBox and searchBox:GetText()) or ""
    local sortKey = catalogList.GetActiveSortKey and catalogList:GetActiveSortKey() or nil
    if query ~= "" or sortKey == "lowerName" then
        self:Refresh(true)
        return
    end

    local mc = WGH:GetModule("MarketCatalog")
    PrioritizeVisibleCatalogRows(mc)
    catalogList:Refresh()

    if activeSelectedRow and detailTitleText and detailIconTex then
        local hex = QUALITY_HEX[activeSelectedRow.quality or 1] or "ffffff"
        detailIconTex:SetTexture(activeSelectedRow.icon or "Interface\\Icons\\INV_Misc_QuestionMark")
        detailTitleText:SetText(string.format("|cff%s[%s]|r  |cff777777#%d|r", hex, tostring(activeSelectedRow.name or "?"), activeSelectedRow.itemID))
    end
    UpdateFooterStatus(mc)
end

function MarketCatalogView:OnItemInfoReceived(_, itemID, success)
    if success == false or not (panel and panel:IsShown()) then
        return
    end
    local mc = WGH:GetModule("MarketCatalog")
    local changed = (mc and type(itemID) == "number") and mc:OnItemMetadataLoaded(itemID) or false
    if not changed or itemRefreshPending then
        return
    end
    itemRefreshPending = true
    WGH.Compat.After(0.25, function()
        itemRefreshPending = false
        self:RepaintHydratedVisible()
    end)
end

--------------------------------------------------------------------------------
-- FORMATTERS & SPARKLINE RENDERER
--------------------------------------------------------------------------------
local function FormatBestSourceCell(entry)
    local kind = entry and entry.bestSourceKind
    local price = entry and entry.bestSourcePrice
    if not kind or not price then
        return "|cff777777—|r"
    end
    return (SOURCE_BADGES[kind] or "") .. WGH.Utils.FormatMoney(price)
end

local function FormatMinBuyoutCell(entry)
    if not entry or not entry.minBuyout then
        return "|cff7777770 listed|r"
    end
    local money = WGH.Utils.FormatMoney(entry.minBuyout)
    if entry.minBuyoutIsNeutral and activeSourceFilter == "ALL" then
        return "|cffffaa44(N)|r " .. money
    end
    return money
end

local function FormatOwnedSummary(detail)
    if not detail or (detail.ownedTotal or 0) <= 0 then
        return "|cff7777770|r"
    end
    local parts = {}
    if (detail.ownedBags or 0) > 0 then parts[#parts + 1] = detail.ownedBags .. " bags" end
    if (detail.ownedBank or 0) > 0 then parts[#parts + 1] = detail.ownedBank .. " bank" end
    if (detail.ownedAH or 0) > 0 then parts[#parts + 1] = detail.ownedAH .. " AH" end
    if #parts > 0 then
        return string.format("|cffffffff%d|r |cffaaaaaa(%s)|r", detail.ownedTotal, table.concat(parts, ", "))
    end
    return "|cffffffff" .. tostring(detail.ownedTotal) .. "|r"
end

local function FormatTrendDelta(detail)
    if not detail or not detail.points or #detail.points == 0 then
        return ""
    end
    if #detail.points == 1 or detail.changePct == nil then
        return "|cffaaaaaa1d snapshot|r"
    end
    local pct = WGH.Utils.Round(detail.changePct)
    if pct > 0 then
        return string.format("|cff44ff44+%d%%|r", pct)
    elseif pct < 0 then
        return string.format("|cffff6666%d%%|r", pct)
    end
    return "|cffcccccc0% (flat)|r"
end

local function AcquireSparkSegment(pool, parent, layer, thickness)
    local idx = #pool + 1
    local ln = parent:CreateLine(nil, layer)
    ln:SetThickness(thickness)
    pool[idx] = ln
    return ln
end

local function AcquireSparkDot(idx, parent)
    local d = sparkDots[idx]
    if not d then
        d = parent:CreateTexture(nil, "OVERLAY")
        d:SetSize(4, 4)
        sparkDots[idx] = d
    end
    return d
end

local function HideSparkPrimitives()
    for i = 1, #sparkLines do sparkLines[i]:Hide() end
    for i = 1, #sparkGlowLines do sparkGlowLines[i]:Hide() end
    for i = 1, #sparkDots do sparkDots[i]:Hide() end
    if sparkHoverLine then sparkHoverLine:Hide() end
    if sparkHoverDot then sparkHoverDot:Hide() end
end

local function RenderMiniSparkline(detail)
    if not sparkPlot then
        return
    end
    HideSparkPrimitives()
    WGH.Utils.Wipe(activeSparkCoordsX)
    WGH.Utils.Wipe(activeSparkCoordsY)

    local pts = detail and detail.points or nil
    activeSparkPoints = pts

    if not detail or not pts or #pts == 0 then
        sparkHeaderLeft:SetText("|cffffd100Daily Price Trend|r")
        activeSparkSummaryRight = ""
        sparkHeaderRight:SetText("")
        sparkEmptyText:SetText("|cff777777Select an item to view price history.|r")
        sparkEmptyText:Show()
        return
    end

    local n = #pts
    sparkHeaderLeft:SetText(string.format("|cffffd100Price Trend|r |cffaaaaaa(%s, %dd)|r", detail.trendSourceLabel or "AH", n))
    activeSparkSummaryRight = FormatTrendDelta(detail)
    sparkHeaderRight:SetText(activeSparkSummaryRight)

    local usableW = SPARK_PLOT_W - (SPARK_PAD_X * 2)
    local usableH = SPARK_PLOT_H - (SPARK_PAD_Y * 2)

    if n == 1 then
        sparkEmptyText:SetText("|cff8888881 day recorded — future daily scans build trend|r")
        sparkEmptyText:Show()
        local cx = SPARK_PAD_X + (usableW * 0.5)
        local cy = SPARK_PAD_Y + (usableH * 0.5)
        activeSparkCoordsX[1] = cx
        activeSparkCoordsY[1] = cy

        local baseLine = sparkLines[1] or AcquireSparkSegment(sparkLines, sparkPlot, "ARTWORK", 1.2)
        baseLine:SetColorTexture(0.95, 0.78, 0.25, 0.35)
        baseLine:SetStartPoint("BOTTOMLEFT", SPARK_PAD_X, cy)
        baseLine:SetEndPoint("BOTTOMLEFT", SPARK_PAD_X + usableW, cy)
        baseLine:Show()

        local dot = AcquireSparkDot(1, sparkPlot)
        dot:ClearAllPoints()
        dot:SetPoint("CENTER", sparkPlot, "BOTTOMLEFT", cx, cy)
        dot:SetColorTexture(1.0, 0.85, 0.30, 1.0)
        dot:Show()
        return
    end

    sparkEmptyText:Hide()
    local minK = pts[1].dayKey
    local maxK = pts[n].dayKey
    local spanK = math.max(1, maxK - minK)

    local lowP = detail.lowPrice or pts[1].price
    local highP = detail.highPrice or lowP
    local spanP = highP - lowP
    local padP = (spanP > 0) and (spanP * 0.10) or math.max(1, lowP * 0.05)
    local minV = lowP - padP
    local fullSpanV = math.max(1, (highP + padP) - minV)

    for i = 1, n do
        local rx = (pts[i].dayKey - minK) / spanK
        local ry = (pts[i].price - minV) / fullSpanV
        activeSparkCoordsX[i] = SPARK_PAD_X + (rx * usableW)
        activeSparkCoordsY[i] = SPARK_PAD_Y + (ry * usableH)
    end

    local isUp = (pts[n].price >= pts[1].price)
    local lr, lg, lb = 0.96, 0.79, 0.26
    if pts[n].price > pts[1].price then
        lr, lg, lb = 0.35, 0.92, 0.48
    elseif pts[n].price < pts[1].price then
        lr, lg, lb = 0.96, 0.74, 0.26
    end
    local _ = isUp

    for i = 1, n - 1 do
        local x1, y1 = activeSparkCoordsX[i], activeSparkCoordsY[i]
        local x2, y2 = activeSparkCoordsX[i + 1], activeSparkCoordsY[i + 1]

        local glow = sparkGlowLines[i] or AcquireSparkSegment(sparkGlowLines, sparkPlot, "BORDER", 4.0)
        glow:SetColorTexture(lr, lg, lb, 0.18)
        glow:SetStartPoint("BOTTOMLEFT", x1, y1)
        glow:SetEndPoint("BOTTOMLEFT", x2, y2)
        glow:Show()

        local seg = sparkLines[i] or AcquireSparkSegment(sparkLines, sparkPlot, "ARTWORK", 1.7)
        seg:SetColorTexture(lr, lg, lb, 0.95)
        seg:SetStartPoint("BOTTOMLEFT", x1, y1)
        seg:SetEndPoint("BOTTOMLEFT", x2, y2)
        seg:Show()
    end

    for i = 1, n do
        local dot = AcquireSparkDot(i, sparkPlot)
        dot:ClearAllPoints()
        dot:SetPoint("CENTER", sparkPlot, "BOTTOMLEFT", activeSparkCoordsX[i], activeSparkCoordsY[i])
        local p = pts[i].price
        if p == lowP and lowP ~= highP then
            dot:SetColorTexture(0.30, 1.0, 0.45, 1.0)
        elseif p == highP and lowP ~= highP then
            dot:SetColorTexture(1.0, 0.84, 0.25, 1.0)
        else
            dot:SetColorTexture(0.92, 0.86, 0.68, 0.85)
        end
        dot:Show()
    end
end

function MarketCatalogView:UpdateSelectedDetail(rowEntry)
    activeSelectedRow = rowEntry
    if not detailCard then
        return
    end
    if not rowEntry then
        detailIconTex:SetTexture("Interface\\Icons\\INV_Misc_QuestionMark")
        detailTitleText:SetText("|cff888888No matching cached items|r")
        detailLine1Text:SetText("|cff777777Run a Full AH Scan or Quick Scan at the Auction House to populate prices.|r")
        detailLine2Text:SetText("")
        detailLine3Text:SetText("")
        RenderMiniSparkline(nil)
        return
    end

    local mc = WGH:GetModule("MarketCatalog")
    local detail = mc and mc:BuildItemTrendDetail(rowEntry.itemID, activeSourceFilter) or nil
    local hex = QUALITY_HEX[rowEntry.quality or 1] or "ffffff"

    detailIconTex:SetTexture(rowEntry.icon or "Interface\\Icons\\INV_Misc_QuestionMark")
    detailTitleText:SetText(string.format("|cff%s[%s]|r  |cff777777#%d|r", hex, tostring(rowEntry.name or "?"), rowEntry.itemID))

    local avg7Str = (detail and detail.avg7d) and WGH.Utils.FormatMoney(detail.avg7d) or "|cff777777N/A|r"
    local rangeStr = "|cff777777N/A|r"
    if detail and detail.lowPrice and detail.highPrice then
        if detail.lowPrice == detail.highPrice then
            rangeStr = WGH.Utils.FormatMoney(detail.lowPrice)
        else
            rangeStr = WGH.Utils.FormatMoney(detail.lowPrice) .. " |cff888888–|r " .. WGH.Utils.FormatMoney(detail.highPrice)
        end
    end
    detailLine1Text:SetText(string.format("|cffaaaaaa7d Avg:|r %s   |cff555555•|r   |cffaaaaaaLow–High:|r %s", avg7Str, rangeStr))

    local facStr = rowEntry.factionBuyout
        and string.format("%s |cffaaaaaa(%d)|r", WGH.Utils.FormatMoney(rowEntry.factionBuyout), rowEntry.factionQty or 0)
        or "|cff777777—|r"
    local neutStr = rowEntry.neutralBuyout
        and string.format("%s |cffaaaaaa(%d)|r", WGH.Utils.FormatMoney(rowEntry.neutralBuyout), rowEntry.neutralQty or 0)
        or "|cff777777—|r"
    detailLine2Text:SetText(string.format("|cffaaaaaaFaction:|r %s   |cff555555•|r   |cffaaaaaaNeutral:|r %s", facStr, neutStr))

    local craftStr = rowEntry.craftCost and WGH.Utils.FormatMoney(rowEntry.craftCost) or "|cff777777—|r"
    local npcStr = rowEntry.vendorBuyout and WGH.Utils.FormatMoney(rowEntry.vendorBuyout) or "|cff777777—|r"
    local ownedStr = FormatOwnedSummary(detail)
    detailLine3Text:SetText(string.format(
        "|cffaaaaaaCraft:|r %s   |cff555555•|r   |cffaaaaaaNPC:|r %s   |cff555555•|r   |cffaaaaaaOwned:|r %s",
        craftStr,
        npcStr,
        ownedStr
    ))

    RenderMiniSparkline(detail)
end

--------------------------------------------------------------------------------
-- DATA REFRESH
--------------------------------------------------------------------------------
function MarketCatalogView:Refresh(preserveScroll)
    if not panel or not catalogList then
        return
    end
    local mc = WGH:GetModule("MarketCatalog")
    if not mc then
        return
    end

    if sourceDropdown and sourceDropdown.RefreshText then
        sourceDropdown:RefreshText()
    end
    if categoryDropdown and categoryDropdown.RefreshText then
        categoryDropdown:RefreshText()
    end

    local query = (searchBox and searchBox:GetText()) or ""
    local rows, totalSourceItems = mc:BuildCatalogRows({
        sourceFilter = activeSourceFilter,
        categoryFilter = activeCategoryFilter,
        query = query,
    })

    if countBadgeText then
        if #rows == totalSourceItems then
            countBadgeText:SetText(string.format("|cffbbbbbb%d cached items|r", totalSourceItems))
        else
            countBadgeText:SetText(string.format("|cffffd100%d|r |cff999999/ %d items|r", #rows, totalSourceItems))
        end
    end

    catalogList:SetData(rows, preserveScroll == true)
    PrioritizeVisibleCatalogRows(mc)
    local sel = catalogList:GetSelected()
    if not sel and #rows > 0 then
        catalogList:SelectByIndex(1)
        sel = catalogList:GetSelected()
    end
    self:UpdateSelectedDetail(sel)
    UpdateFooterStatus(mc)
end

--------------------------------------------------------------------------------
-- ZERO-TAINT SHIFT-CLICK HYPERLINK CAPTURE FOR SEARCH BOX
--------------------------------------------------------------------------------
local function InstallSearchLinkHook(viewSelf)
    if linkHookInstalled or not hooksecurefunc then
        return
    end
    linkHookInstalled = true

    local function OnLinkInserted(link)
        if not (searchBox and searchBox:IsVisible() and searchBox:HasFocus()) then
            return
        end
        if type(link) ~= "string" or (issecretvalue and issecretvalue(link)) then
            return
        end
        local name = link:match("%[([^%[%]]+)%]")
        if name and name ~= "" then
            searchBox:SetText(name)
            viewSelf:Refresh(false)
        end
    end

    if type(ChatEdit_InsertLink) == "function" then
        hooksecurefunc("ChatEdit_InsertLink", OnLinkInserted)
    end
    if ChatFrameUtil and type(ChatFrameUtil.InsertLink) == "function" then
        hooksecurefunc(ChatFrameUtil, "InsertLink", OnLinkInserted)
    end
end

--------------------------------------------------------------------------------
-- STANDALONE WINDOW CONSTRUCTION
--------------------------------------------------------------------------------
function MarketCatalogView:BuildPanel()
    panel = WGH.Widgets.CreatePanel("WowGoblinHelperMarketCatalogWindow", UIParent, PANEL_WIDTH, PANEL_HEIGHT)
    panel:SetPoint("CENTER", UIParent, "CENTER", 0, 24)
    panel:SetFrameStrata("HIGH")
    panel:SetMovable(true)
    panel:SetClampedToScreen(true)
    panel:RegisterForDrag("LeftButton")
    panel:SetScript("OnDragStart", panel.StartMoving)
    panel:SetScript("OnDragStop", panel.StopMovingOrSizing)
    panel:Hide()

    local mc = WGH:GetModule("MarketCatalog")
    local itemLoadEvent = GetItemLoadEventName()
    if mc and mc.SetHydrateProgressCallback then
        mc:SetHydrateProgressCallback(function(isActive)
            if panel and panel:IsShown() then
                UpdateFooterStatus(mc)
                if not isActive then
                    self:RepaintHydratedVisible()
                end
            end
        end)
    end

    panel:SetScript("OnShow", function()
        WGH.Events:Register(itemLoadEvent, self, self.OnItemInfoReceived)
        if mc and mc.SetHydrationActive then
            mc:SetHydrationActive(true)
        end
    end)

    panel:SetScript("OnHide", function()
        WGH.Events:Unregister(itemLoadEvent, self)
        if mc and mc.SetHydrationActive then
            mc:SetHydrationActive(false)
        end
    end)

    local title = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    title:SetPoint("TOPLEFT", 14, -11)
    title:SetText("|cffffd100WoW Goblin Helper|r |cffdddddd— Market Catalog|r")

    local closeBtn = CreateFrame("Button", nil, panel, "UIPanelCloseButton")
    closeBtn:SetPoint("TOPRIGHT", -2, -2)

    -- Top Filter Bar
    searchBox = WGH.Widgets.CreateSearchBox(
        panel,
        255,
        "Search item name or ID (Shift-Click)...",
        function()
            self:Refresh(false)
        end,
        function()
            self:Refresh(false)
        end
    )
    searchBox:SetPoint("TOPLEFT", 16, -38)
    InstallSearchLinkHook(self)

    sourceDropdown = WGH.Widgets.CreateDropdown(
        panel,
        136,
        SOURCE_OPTIONS,
        function() return activeSourceFilter end,
        function(val)
            activeSourceFilter = val or "ALL"
            self:Refresh(false)
        end
    )
    sourceDropdown:SetPoint("LEFT", searchBox, "RIGHT", 10, 0)

    categoryDropdown = WGH.Widgets.CreateDropdown(
        panel,
        158,
        CATEGORY_OPTIONS,
        function() return activeCategoryFilter end,
        function(val)
            activeCategoryFilter = val or "ALL"
            self:Refresh(false)
        end
    )
    categoryDropdown:SetPoint("LEFT", sourceDropdown, "RIGHT", 8, 0)

    countBadgeText = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    countBadgeText:SetPoint("RIGHT", panel, "TOPRIGHT", -16, -49)
    countBadgeText:SetJustifyH("RIGHT")

    -- 5-Column Sortable Table
    local columns = {
        {
            title = "Item",
            width = 256,
            align = "LEFT",
            sortKey = "lowerName",
            defaultAsc = true,
            getter = function(e)
                local catMod = WGH:GetModule("MarketCatalog")
                return catMod and catMod.GetRowDisplayItem(e) or (e and e.name) or "?"
            end,
        },
        {
            title = "Min Buyout",
            width = 114,
            align = "RIGHT",
            sortKey = "minBuyout",
            defaultAsc = true,
            getter = FormatMinBuyoutCell,
        },
        {
            title = "14d Market",
            width = 114,
            align = "RIGHT",
            sortKey = "market14",
            defaultAsc = true,
            getter = function(e)
                return e.market14 and WGH.Utils.FormatMoney(e.market14) or "|cff777777N/A|r"
            end,
        },
        {
            title = "Best Source",
            width = 142,
            align = "RIGHT",
            sortKey = "bestSourcePrice",
            defaultAsc = true,
            getter = FormatBestSourceCell,
        },
        {
            title = "Seen",
            width = 78,
            align = "RIGHT",
            sortKey = "lastSeen",
            defaultSort = true,
            defaultAsc = false,
            getter = function(e)
                if not e.lastSeen or e.lastSeen <= 0 then
                    return "|cff777777—|r"
                end
                local catMod = WGH:GetModule("MarketCatalog")
                return catMod.FormatCompactAge(time() - e.lastSeen)
            end,
        },
    }

    catalogList = WGH.Widgets.CreateScrollList(
        panel,
        736,
        340,
        21,
        columns,
        function(item)
            self:UpdateSelectedDetail(item)
            if IsShiftKeyDown and IsShiftKeyDown() and AuctionHouseFrame and AuctionHouseFrame:IsShown() then
                local ah = WGH:GetModule("AuctionHouse")
                if ah and ah.RunAHSearchByItem then
                    ah:RunAHSearchByItem(item.itemID, item.hydrated and item.name or nil)
                end
            end
        end,
        function(e) return e and e.itemID end
    )
    catalogList:SetPoint("TOPLEFT", 12, -68)
    if catalogList.SetOnScroll then
        catalogList:SetOnScroll(function(sIdx, eIdx, list)
            if mc and mc.PrioritizeHydrationRange then
                mc:PrioritizeHydrationRange(sIdx, eIdx, list)
            end
        end)
    end

    -- Bottom Detail & Daily Price Trend Mini-Sparkline Card
    local cardTemplate = BackdropTemplateMixin and "BackdropTemplate" or nil
    detailCard = CreateFrame("Frame", nil, panel, cardTemplate)
    detailCard:SetPoint("TOPLEFT", catalogList, "BOTTOMLEFT", 0, -6)
    detailCard:SetSize(736, 104)
    if detailCard.SetBackdrop then
        detailCard:SetBackdrop({
            bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            tile = true,
            tileSize = 16,
            edgeSize = 12,
            insets = { left = 3, right = 3, top = 3, bottom = 3 },
        })
        detailCard:SetBackdropColor(0.05, 0.04, 0.03, 0.94)
        detailCard:SetBackdropBorderColor(0.50, 0.40, 0.22, 0.90)
    end

    detailIconBtn = CreateFrame("Button", nil, detailCard)
    detailIconBtn:SetSize(24, 24)
    detailIconBtn:SetPoint("TOPLEFT", 10, -9)
    detailIconTex = detailIconBtn:CreateTexture(nil, "ARTWORK")
    detailIconTex:SetAllPoints()
    detailIconTex:SetTexCoord(0.07, 0.93, 0.07, 0.93)

    detailIconBtn:SetScript("OnEnter", function(btn)
        if not activeSelectedRow or not GameTooltip then
            return
        end
        GameTooltip:SetOwner(btn, "ANCHOR_RIGHT")
        local ok = false
        if activeSelectedRow.itemLink then
            ok = pcall(GameTooltip.SetHyperlink, GameTooltip, activeSelectedRow.itemLink)
        end
        if not ok and activeSelectedRow.itemID then
            ok = pcall(GameTooltip.SetItemByID, GameTooltip, activeSelectedRow.itemID)
        end
        if ok then GameTooltip:Show() else GameTooltip:Hide() end
    end)
    detailIconBtn:SetScript("OnLeave", function()
        if GameTooltip then GameTooltip:Hide() end
    end)
    detailIconBtn:SetScript("OnClick", function()
        if activeSelectedRow and WGH.Utils and WGH.Utils.TryInsertItemLink then
            WGH.Utils.TryInsertItemLink(activeSelectedRow.itemLink, activeSelectedRow.itemID)
        end
    end)

    detailTitleText = detailCard:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    detailTitleText:SetPoint("LEFT", detailIconBtn, "RIGHT", 8, 0)
    detailTitleText:SetWidth(382)
    detailTitleText:SetJustifyH("LEFT")
    detailTitleText:SetWordWrap(false)

    detailLine1Text = detailCard:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    detailLine1Text:SetPoint("TOPLEFT", detailCard, "TOPLEFT", 10, -39)
    detailLine1Text:SetWidth(412)
    detailLine1Text:SetJustifyH("LEFT")
    detailLine1Text:SetWordWrap(false)

    detailLine2Text = detailCard:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    detailLine2Text:SetPoint("TOPLEFT", detailCard, "TOPLEFT", 10, -58)
    detailLine2Text:SetWidth(412)
    detailLine2Text:SetJustifyH("LEFT")
    detailLine2Text:SetWordWrap(false)

    detailLine3Text = detailCard:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    detailLine3Text:SetPoint("TOPLEFT", detailCard, "TOPLEFT", 10, -77)
    detailLine3Text:SetWidth(412)
    detailLine3Text:SetJustifyH("LEFT")
    detailLine3Text:SetWordWrap(false)

    -- Vertical divider between metadata and mini-sparkline
    local vDiv = detailCard:CreateTexture(nil, "ARTWORK")
    vDiv:SetPoint("TOPLEFT", detailCard, "TOPLEFT", 426, -8)
    vDiv:SetPoint("BOTTOMLEFT", detailCard, "BOTTOMLEFT", 426, 8)
    vDiv:SetWidth(1)
    vDiv:SetColorTexture(0.42, 0.34, 0.18, 0.65)

    -- Right Mini-Sparkline Header & Plot Box
    sparkHeaderLeft = detailCard:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    sparkHeaderLeft:SetPoint("TOPLEFT", detailCard, "TOPLEFT", 436, -9)
    sparkHeaderLeft:SetJustifyH("LEFT")

    sparkHeaderRight = detailCard:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    sparkHeaderRight:SetPoint("TOPRIGHT", detailCard, "TOPRIGHT", -10, -9)
    sparkHeaderRight:SetJustifyH("RIGHT")

    sparkPlot = CreateFrame("Frame", nil, detailCard)
    sparkPlot:SetPoint("TOPLEFT", detailCard, "TOPLEFT", 436, -26)
    sparkPlot:SetSize(SPARK_PLOT_W, SPARK_PLOT_H)
    sparkPlot:EnableMouse(true)

    local spBg = sparkPlot:CreateTexture(nil, "BACKGROUND")
    spBg:SetAllPoints()
    spBg:SetColorTexture(0.03, 0.025, 0.02, 0.90)

    local midY = SPARK_PLOT_H * 0.5
    for _, gy in ipairs({ SPARK_PAD_Y, midY, SPARK_PLOT_H - SPARK_PAD_Y }) do
        local gl = sparkPlot:CreateLine(nil, "BACKGROUND")
        gl:SetThickness(1)
        gl:SetColorTexture(0.35, 0.28, 0.16, 0.30)
        gl:SetStartPoint("BOTTOMLEFT", SPARK_PAD_X, gy)
        gl:SetEndPoint("BOTTOMLEFT", SPARK_PLOT_W - SPARK_PAD_X, gy)
    end

    sparkEmptyText = sparkPlot:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    sparkEmptyText:SetPoint("CENTER", sparkPlot, "CENTER", 0, 0)
    sparkEmptyText:SetWidth(SPARK_PLOT_W - 14)
    sparkEmptyText:SetJustifyH("CENTER")
    sparkEmptyText:Hide()

    sparkHoverLine = sparkPlot:CreateLine(nil, "OVERLAY")
    sparkHoverLine:SetThickness(1)
    sparkHoverLine:SetColorTexture(1.0, 0.90, 0.45, 0.60)
    sparkHoverLine:Hide()

    sparkHoverDot = sparkPlot:CreateTexture(nil, "OVERLAY")
    sparkHoverDot:SetSize(6, 6)
    sparkHoverDot:SetColorTexture(1.0, 0.96, 0.60, 1.0)
    sparkHoverDot:Hide()

    local function ScrubSparkline()
        local pts = activeSparkPoints
        if not pts or #pts == 0 or not GetCursorPosition then
            return
        end
        local scale = sparkPlot:GetEffectiveScale()
        local left = sparkPlot:GetLeft()
        if not left or not scale or scale <= 0 then
            return
        end
        local cx = (GetCursorPosition() / scale) - left
        local bestIdx = 1
        local bestDist = math.huge
        for i = 1, #pts do
            local px = activeSparkCoordsX[i]
            if px then
                local d = math.abs(cx - px)
                if d < bestDist then
                    bestDist = d
                    bestIdx = i
                end
            end
        end

        local hx = activeSparkCoordsX[bestIdx]
        local hy = activeSparkCoordsY[bestIdx]
        local pt = pts[bestIdx]
        if hx and hy and pt then
            sparkHoverLine:SetStartPoint("BOTTOMLEFT", hx, 2)
            sparkHoverLine:SetEndPoint("BOTTOMLEFT", hx, SPARK_PLOT_H - 2)
            sparkHoverLine:Show()
            sparkHoverDot:ClearAllPoints()
            sparkHoverDot:SetPoint("CENTER", sparkPlot, "BOTTOMLEFT", hx, hy)
            sparkHoverDot:Show()
            local dayLabel = date and date("%b %d", pt.ts) or ("Day " .. tostring(pt.dayKey))
            sparkHeaderRight:SetText(string.format("|cfffff2a6%s:|r %s", dayLabel, WGH.Utils.FormatMoney(pt.price)))
        end
    end

    sparkPlot:SetScript("OnEnter", function(f)
        f:SetScript("OnUpdate", ScrubSparkline)
        ScrubSparkline()
    end)
    sparkPlot:SetScript("OnLeave", function(f)
        f:SetScript("OnUpdate", nil)
        if sparkHoverLine then sparkHoverLine:Hide() end
        if sparkHoverDot then sparkHoverDot:Hide() end
        if sparkHeaderRight then
            sparkHeaderRight:SetText(activeSparkSummaryRight or "")
        end
    end)

    -- Footer Status Line
    footerText = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    footerText:SetPoint("BOTTOMLEFT", panel, "BOTTOMLEFT", 14, 10)
    footerText:SetJustifyH("LEFT")
    UpdateFooterStatus(mc)
end
