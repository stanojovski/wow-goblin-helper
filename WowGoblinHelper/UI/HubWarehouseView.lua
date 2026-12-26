local _, ns = ...
local WGH = ns.WGH

-- Goblin Hub Tab 3: Searchable Account-Wide Alt Warehouse (v3.0.0)
-- Displays every item owned across all characters' Bags, Reagent Bags, Banks, Active Auctions, and Mailboxes,
-- ranked by manipulation-proof AH / Vendor valuation with full per-character hover location breakdowns.
local HubWarehouseView = WGH:RegisterModule("HubWarehouseView", {})

local LOCATION_OPTIONS = {
    { value = "ALL",  label = "All Locations" },
    { value = "BAGS", label = "Bags & Reagent" },
    { value = "BANK", label = "Bank Only" },
    { value = "AH",   label = "Active AH" },
    { value = "MAIL", label = "Mailbox" },
}

local CATEGORY_OPTIONS = {
    { value = "ALL",         label = "All Categories" },
    { value = "TRADE_GOODS", label = "Trade Goods" },
    { value = "CONSUMABLES", label = "Consumables" },
    { value = "GEAR",        label = "Weapons & Armor" },
    { value = "RECIPES",     label = "Recipes" },
    { value = "MISC",        label = "Miscellaneous" },
}

local container = nil
local searchBox = nil
local charDropdown = nil
local locDropdown = nil
local catDropdown = nil
local totalValueText = nil
local warehouseList = nil
local footerText = nil

local selectedCharKey = "ALL"
local selectedLocation = "ALL"
local selectedCategory = "ALL"
local itemLoadPending = false

local function BuildCharacterOptions()
    local opts = {
        { value = "ALL", label = "All Characters" },
    }
    local wh = WGH:GetModule("Warehouse")
    if wh and wh.GetKnownCharactersList then
        for _, ch in ipairs(wh:GetKnownCharactersList()) do
            opts[#opts + 1] = {
                value = ch.charKey,
                label = ch.coloredName,
            }
        end
    end
    return opts
end

local function FormatItemColumn(row)
    local iconStr = row.icon and string.format("|T%s:15:15:0:0:64:64:5:59:5:59|t ", tostring(row.icon)) or ""
    local colored = WGH.Utils.ColorByQuality(row.name or ("Item #" .. tostring(row.itemID)), row.quality)
    if row.isAllBound then
        return iconStr .. colored .. " |cff888888[Bound]|r"
    elseif (row.boundQty or 0) > 0 then
        return iconStr .. colored .. string.format(" |cff888888[%d bound]|r", row.boundQty)
    end
    return iconStr .. colored
end

function HubWarehouseView:OnItemInfoReceived(_, _, success)
    if success == false or not (container and container:IsVisible()) or itemLoadPending then
        return
    end
    itemLoadPending = true
    WGH.Compat.After(0.25, function()
        itemLoadPending = false
        local wh = WGH:GetModule("Warehouse")
        if wh and wh.InvalidateCache then
            wh:InvalidateCache()
        end
        self:RefreshIfShown()
    end)
end

function HubWarehouseView:RefreshIfShown()
    if container and container:IsVisible() then
        self:Refresh(true)
    end
end

function HubWarehouseView:OnTabActivated()
    self:Refresh(false)
end

function HubWarehouseView:Refresh(preserveScroll)
    if not (container and warehouseList) then
        return
    end
    local wh = WGH:GetModule("Warehouse")
    if not wh then
        return
    end

    if charDropdown and charDropdown.RefreshText then charDropdown:RefreshText() end
    if locDropdown and locDropdown.RefreshText then locDropdown:RefreshText() end
    if catDropdown and catDropdown.RefreshText then catDropdown:RefreshText() end

    local rows, sumCopper, uncachedIDs = wh:QueryItems({
        search = (searchBox and searchBox:GetText()) or "",
        charKey = selectedCharKey,
        location = selectedLocation,
        category = selectedCategory,
    })

    if #uncachedIDs > 0 then
        for i = 1, math.min(35, #uncachedIDs) do
            WGH.Compat.RequestLoadItemData(uncachedIDs[i])
        end
    end

    if totalValueText then
        totalValueText:SetText(string.format(
            "|cffb8b0a0%d items|r   |cff554832•|r   |cffffd100Est. Worth:|r %s",
            #rows,
            WGH.Utils.FormatMoney(sumCopper)
        ))
    end

    warehouseList:SetData(rows, preserveScroll == true)
end

function HubWarehouseView:BuildIntoContainer(parentContainer)
    if container then
        return
    end
    container = parentContainer

    container:HookScript("OnShow", function()
        WGH.Events:Register("GET_ITEM_INFO_RECEIVED", self, self.OnItemInfoReceived)
        WGH.Events:Register("ITEM_DATA_LOAD_RESULT", self, self.OnItemInfoReceived)
    end)
    container:HookScript("OnHide", function()
        WGH.Events:Unregister("GET_ITEM_INFO_RECEIVED", self)
        WGH.Events:Unregister("ITEM_DATA_LOAD_RESULT", self)
    end)

    searchBox = WGH.Widgets.CreateSearchBox(
        container,
        190,
        "Search item or alt...",
        function() self:Refresh(false) end,
        function() self:Refresh(false) end
    )
    searchBox:SetPoint("TOPLEFT", 14, -8)

    charDropdown = WGH.Widgets.CreateDropdown(
        container,
        142,
        BuildCharacterOptions,
        function() return selectedCharKey end,
        function(val)
            selectedCharKey = val or "ALL"
            self:Refresh(false)
        end
    )
    charDropdown:SetPoint("LEFT", searchBox, "RIGHT", 6, 0)

    locDropdown = WGH.Widgets.CreateDropdown(
        container,
        122,
        LOCATION_OPTIONS,
        function() return selectedLocation end,
        function(val)
            selectedLocation = val or "ALL"
            self:Refresh(false)
        end
    )
    locDropdown:SetPoint("LEFT", charDropdown, "RIGHT", 6, 0)

    catDropdown = WGH.Widgets.CreateDropdown(
        container,
        130,
        CATEGORY_OPTIONS,
        function() return selectedCategory end,
        function(val)
            selectedCategory = val or "ALL"
            self:Refresh(false)
        end
    )
    catDropdown:SetPoint("LEFT", locDropdown, "RIGHT", 6, 0)

    -- Summary strip directly below filter controls
    local infoStrip = CreateFrame("Frame", nil, container)
    infoStrip:SetPoint("TOPLEFT", 14, -36)
    infoStrip:SetPoint("TOPRIGHT", -14, -36)
    infoStrip:SetHeight(24)

    local ibg = infoStrip:CreateTexture(nil, "BACKGROUND")
    ibg:SetAllPoints()
    ibg:SetColorTexture(0.11, 0.08, 0.05, 0.80)

    footerText = infoStrip:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    footerText:SetPoint("LEFT", infoStrip, "LEFT", 8, 0)
    footerText:SetText("|cff9a9488Hover item for exact alt/bank/mail breakdown  •  Click at AH to search  •  Shift-Click to link|r")

    totalValueText = infoStrip:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    totalValueText:SetPoint("RIGHT", infoStrip, "RIGHT", -8, 0)
    totalValueText:SetJustifyH("RIGHT")

    local columns = {
        {
            title = "Item",
            width = 236,
            align = "LEFT",
            defaultAsc = true,
            sortKey = "name",
            getter = FormatItemColumn,
        },
        {
            title = "Qty",
            width = 52,
            align = "RIGHT",
            sortKey = "totalQty",
            getter = function(r) return tostring(r.totalQty or 0) end,
        },
        {
            title = "Owners & Locations",
            width = 212,
            align = "LEFT",
            noTruncate = true,
            sortKey = function(r) return r.owners and r.owners[1] and r.owners[1].plainName or "" end,
            getter = function(r) return r.ownerSummary or "" end,
        },
        {
            title = "Unit Worth",
            width = 100,
            align = "RIGHT",
            sortKey = "unitWorth",
            getter = function(r)
                if (r.unitWorth or 0) <= 0 then
                    return "|cff777777—|r"
                end
                return WGH.Utils.FormatMoney(r.unitWorth)
            end,
        },
        {
            title = "Total Worth",
            width = 106,
            align = "RIGHT",
            defaultSort = true,
            defaultAsc = false,
            sortKey = "totalWorth",
            getter = function(r)
                if (r.totalWorth or 0) <= 0 then
                    return "|cff777777—|r"
                end
                return WGH.Utils.FormatMoney(r.totalWorth)
            end,
        },
    }

    warehouseList = WGH.Widgets.CreateScrollList(
        container,
        732,
        486,
        22,
        columns,
        function(row)
            if AuctionHouseFrame and AuctionHouseFrame:IsShown() then
                local ah = WGH:GetModule("AuctionHouse")
                if ah and ah.RunAHSearchByItem then
                    ah:RunAHSearchByItem(row.itemID, row.name)
                end
            end
        end,
        function(r) return r and r.itemID end
    )
    warehouseList:SetPoint("TOPLEFT", 14, -64)

    if warehouseList.SetOnRowHover then
        warehouseList:SetOnRowHover(function(row, _, tooltip)
            if not row or not row.owners or #row.owners == 0 then
                return false
            end
            tooltip:AddLine(" ")
            tooltip:AddLine("|cffffd100Alt Warehouse Breakdown:|r")
            for _, o in ipairs(row.owners) do
                local locParts = {}
                if (o.bags or 0) > 0 then locParts[#locParts + 1] = o.bags .. " bags" end
                if (o.bank or 0) > 0 then locParts[#locParts + 1] = o.bank .. " bank" end
                if (o.ah or 0) > 0 then locParts[#locParts + 1] = o.ah .. " AH" end
                if (o.mail or 0) > 0 then locParts[#locParts + 1] = o.mail .. " mail" end
                tooltip:AddDoubleLine(
                    o.coloredName,
                    string.format("|cffffffff%d|r |cffaaaaaa(%s)|r", o.qty, table.concat(locParts, ", ")),
                    1, 1, 1, 1, 1, 1
                )
            end
            return true
        end)
    end
end
