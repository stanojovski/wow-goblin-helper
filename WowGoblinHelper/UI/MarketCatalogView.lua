local _, ns = ...
local WGH = ns.WGH

-- Goblin Hub Tab 2: Market Catalog (v3.0.0)
-- Browse & search cached Faction / Neutral AH items without needing them in bags, inspect full WGH tooltips,
-- compare Best Source (NPC vs Craft vs Faction vs Neutral), query online friends, and scrub a daily price trend mini-sparkline.
local MarketCatalogView = WGH:RegisterModule("MarketCatalogView", {})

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
    VENDOR    = "|cff66ccffNPC|r ",
    CRAFT     = "|cff55ff55Craft|r ",
    CRAFT_BOP = "|cffffaa44Craft+BoP|r ",
    FACTION   = "|cffffe082Faction|r ",
    NEUTRAL   = "|cffffaa44Neutral|r ",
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

function MarketCatalogView:GetActiveSourceFilter()
    return activeSourceFilter
end

--------------------------------------------------------------------------------
-- LIFECYCLE
--------------------------------------------------------------------------------
function MarketCatalogView:OnEnable()
end

function MarketCatalogView:OnDisable()
    WGH.Events:UnregisterAll(self)
    local mc = WGH:GetModule("MarketCatalog")
    if mc and mc.SetHydrationActive then
        mc:SetHydrationActive(false)
    end
end

function MarketCatalogView:OnTabActivated()
    self:Refresh(false)
end

function MarketCatalogView:RefreshIfShown()
    if panel and panel:IsVisible() then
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
    if not (panel and panel:IsVisible() and catalogList) then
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

    if self.RepaintSelectedHeader then
        self:RepaintSelectedHeader()
    end
    UpdateFooterStatus(mc)
end

function MarketCatalogView:OnItemInfoReceived(_, itemID, success)
    if success == false or not (panel and panel:IsVisible()) then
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
        if (issecretvalue and issecretvalue(link)) or type(link) ~= "string" then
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
-- EMBEDDED HUB TAB & STANDALONE FALLBACK CONSTRUCTION
--------------------------------------------------------------------------------
local function BuildCatalogInterior(self, container, topY, listHeight)
    local mc = WGH:GetModule("MarketCatalog")
    local itemLoadEvent = GetItemLoadEventName()
    if mc and mc.SetHydrateProgressCallback then
        mc:SetHydrateProgressCallback(function(isActive)
            if panel and panel:IsVisible() then
                UpdateFooterStatus(mc)
                if not isActive then
                    self:RepaintHydratedVisible()
                end
            end
        end)
    end

    container:HookScript("OnShow", function()
        WGH.Events:Register(itemLoadEvent, self, self.OnItemInfoReceived)
        if mc and mc.SetHydrationActive then
            mc:SetHydrationActive(true)
        end
    end)

    container:HookScript("OnHide", function()
        WGH.Events:Unregister(itemLoadEvent, self)
        if mc and mc.SetHydrationActive then
            mc:SetHydrationActive(false)
        end
    end)

    searchBox = WGH.Widgets.CreateSearchBox(
        container,
        228,
        "Search item name or ID (Shift-Click)...",
        function()
            self:Refresh(false)
        end,
        function()
            self:Refresh(false)
        end
    )
    searchBox:SetPoint("TOPLEFT", 14, topY)
    InstallSearchLinkHook(self)

    sourceDropdown = WGH.Widgets.CreateDropdown(
        container,
        122,
        SOURCE_OPTIONS,
        function() return activeSourceFilter end,
        function(val)
            activeSourceFilter = val or "ALL"
            self:Refresh(false)
        end
    )
    sourceDropdown:SetPoint("LEFT", searchBox, "RIGHT", 8, 0)

    categoryDropdown = WGH.Widgets.CreateDropdown(
        container,
        142,
        CATEGORY_OPTIONS,
        function() return activeCategoryFilter end,
        function(val)
            activeCategoryFilter = val or "ALL"
            self:Refresh(false)
        end
    )
    categoryDropdown:SetPoint("LEFT", sourceDropdown, "RIGHT", 6, 0)

    countBadgeText = container:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    countBadgeText:SetPoint("RIGHT", container, "TOPRIGHT", -14, topY - 11)
    countBadgeText:SetJustifyH("RIGHT")

    local columns = {
        {
            title = "Item",
            width = 248,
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
            width = 150,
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
        container,
        736,
        listHeight or 340,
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
    catalogList:SetPoint("TOPLEFT", 12, topY - 30)
    if catalogList.SetOnScroll then
        catalogList:SetOnScroll(function(sIdx, eIdx, list)
            if mc and mc.PrioritizeHydrationRange then
                mc:PrioritizeHydrationRange(sIdx, eIdx, list)
            end
        end)
    end

    if self.BuildDetailCard then
        self:BuildDetailCard(container, catalogList)
    end

    footerText = container:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    footerText:SetPoint("BOTTOMLEFT", container, "BOTTOMLEFT", 14, 7)
    footerText:SetJustifyH("LEFT")
    UpdateFooterStatus(mc)
end

function MarketCatalogView:BuildIntoContainer(container)
    if panel then
        return
    end
    panel = container
    BuildCatalogInterior(self, container, -8, 386)
end
