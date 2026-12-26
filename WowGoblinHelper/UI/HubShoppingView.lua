local _, ns = ...
local WGH = ns.WGH

-- Goblin Hub Tab 4: Crafting Queue & Reagent Shopping Breakdown (v3.0.0)
-- Full wide-screen queue manager showing queued recipes + aggregated missing reagents + exact alt locations,
-- alongside a 1-click button to pop out the compact AH side-dock (`ShoppingPopout.lua`) when buying at the AH.
local HubShoppingView = WGH:RegisterModule("HubShoppingView", {})

local container = nil
local stockScopeBtn = nil
local popoutBtn = nil
local clearBtn = nil
local totalCostText = nil
local queueHeaderText = nil
local reagentsHeaderText = nil
local queueList = nil
local reagentsList = nil
local itemLoadPending = false

local function BuildAltHolderSummary(itemID)
    local rdb = WGH.Database and WGH.Database:GetRealmDB()
    local inv = WGH:GetModule("Inventory")
    local wh = WGH:GetModule("Warehouse")
    if not (rdb and rdb.inventory and inv and inv.AggregateItem and wh) then
        return "|cff777777—|r", nil
    end
    local _, _, _, _, byChar = inv:AggregateItem(rdb.inventory, itemID, true)
    if not byChar or #byChar == 0 then
        return "|cff777777None owned|r", nil
    end

    local parts = {}
    for i = 1, math.min(2, #byChar) do
        local c = byChar[i]
        local craftable = (c.bags or 0) + (c.reagentBag or 0) + (c.bank or 0)
        if craftable > 0 then
            local colored = wh:GetCharacterDisplayName(c.charKey, rdb)
            local tag = ((c.bank or 0) > 0 and (c.bags or 0) + (c.reagentBag or 0) == 0) and " bank" or ""
            parts[#parts + 1] = string.format("%s |cffaaaaaa(%d%s)|r", colored, craftable, tag)
        end
    end
    if #parts == 0 then
        return "|cff888888On AH / Mail only|r", byChar
    end
    if #byChar > 2 then
        parts[#parts + 1] = string.format("|cff888888+%d|r", #byChar - 2)
    end
    return table.concat(parts, ", "), byChar
end

function HubShoppingView:OnItemInfoReceived(_, _, success)
    if success == false or not (container and container:IsVisible()) or itemLoadPending then
        return
    end
    itemLoadPending = true
    WGH.Compat.After(0.25, function()
        itemLoadPending = false
        self:RefreshIfShown()
    end)
end

function HubShoppingView:RefreshIfShown()
    if container and container:IsVisible() then
        self:Refresh()
    end
end

function HubShoppingView:OnTabActivated()
    self:Refresh()
end

function HubShoppingView:Refresh()
    if not (container and queueList and reagentsList) then
        return
    end
    local cq = WGH:GetModule("CraftingQueue")
    local crafting = WGH:GetModule("Crafting")
    if not cq then
        return
    end

    local allAlts = cq:GetStockAllAlts()
    if stockScopeBtn then
        stockScopeBtn:SetText(allAlts and "Stock: All Alts (Bags + Bank)" or "Stock: This Character")
    end

    local queued = cq:GetList() or {}
    local queueRows = {}
    for _, q in ipairs(queued) do
        local rec = q.recipe
        local outID = (rec and rec.outputItemID) or q.outputItemID
        local unitCost, hasBoP = nil, false
        if outID and crafting and crafting.GetCraftCostForItem then
            unitCost, hasBoP = crafting:GetCraftCostForItem(outID)
        end
        queueRows[#queueRows + 1] = {
            recipeID = q.recipeID,
            itemID = outID,
            name = (rec and rec.name) or q.name or ("Recipe #" .. tostring(q.recipeID)),
            qty = q.qty or 1,
            unitCost = unitCost,
            hasBoP = hasBoP,
            recipe = rec,
        }
    end

    local shopRows = cq:GetShoppingList() or {}
    local totalMissingCopper = 0
    for _, s in ipairs(shopRows) do
        if (s.totalCost or 0) > 0 then
            totalMissingCopper = totalMissingCopper + s.totalCost
        end
        local summary, holders = BuildAltHolderSummary(s.itemID)
        s.holderSummary = summary
        s.holders = holders
    end

    if queueHeaderText then
        queueHeaderText:SetText(string.format("|cffffd100Queued Crafts (%d)|r  |cff9a9488— Queue recipes from any Profession window|r", #queueRows))
    end
    if reagentsHeaderText then
        reagentsHeaderText:SetText(string.format("|cffffd100Missing Reagents to Acquire (%d)|r  |cff9a9488— Click row at AH to search|r", #shopRows))
    end
    if totalCostText then
        totalCostText:SetText("|cffffd100Est. Buy Cost:|r " .. WGH.Utils.FormatMoney(totalMissingCopper))
    end

    queueList:SetData(queueRows, true)
    reagentsList:SetData(shopRows, true)
end

function HubShoppingView:BuildIntoContainer(parentContainer)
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

    stockScopeBtn = WGH.Widgets.CreateButton(container, "Stock: All Alts (Bags + Bank)", 188, 22, function()
        local cq = WGH:GetModule("CraftingQueue")
        if cq then
            cq:SetStockAllAlts(not cq:GetStockAllAlts())
            self:Refresh()
        end
    end)
    stockScopeBtn:SetPoint("TOPLEFT", 14, -8)

    popoutBtn = WGH.Widgets.CreateButton(container, "Popout Mini AH List", 142, 22, function()
        local pop = WGH:GetModule("ShoppingPopout")
        if pop and pop.Toggle then
            pop:Toggle()
        end
    end)
    popoutBtn:SetPoint("LEFT", stockScopeBtn, "RIGHT", 8, 0)

    clearBtn = WGH.Widgets.CreateButton(container, "Clear Queue", 98, 22, function()
        local cq = WGH:GetModule("CraftingQueue")
        if cq then
            cq:Clear()
            self:Refresh()
        end
    end)
    clearBtn:SetPoint("LEFT", popoutBtn, "RIGHT", 8, 0)

    totalCostText = container:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    totalCostText:SetPoint("TOPRIGHT", container, "TOPRIGHT", -14, -13)
    totalCostText:SetJustifyH("RIGHT")

    -- Section 1: Queued Recipes
    queueHeaderText = container:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    queueHeaderText:SetPoint("TOPLEFT", 14, -38)

    local queueCols = {
        {
            title = "Queued Recipe / Output",
            width = 352,
            align = "LEFT",
            defaultAsc = true,
            sortKey = "name",
            getter = function(r)
                return WGH.Utils.ResolveItemDisplay(r)
            end,
        },
        {
            title = "Queued",
            width = 70,
            align = "RIGHT",
            sortKey = "qty",
            getter = function(r) return "|cffffd100x" .. tostring(r.qty or 1) .. "|r" end,
        },
        {
            title = "Unit Craft Cost",
            width = 132,
            align = "RIGHT",
            sortKey = "unitCost",
            getter = function(r)
                if not r.unitCost then
                    return r.hasBoP and "|cffffaa44BoP Only|r" or "|cff777777N/A|r"
                end
                local tag = r.hasBoP and " |cffffaa44(+BoP)|r" or ""
                return WGH.Utils.FormatMoney(r.unitCost) .. tag
            end,
        },
        {
            title = "Est. Batch Cost",
            width = 110,
            align = "RIGHT",
            getter = function(r)
                if not r.unitCost then return "|cff777777—|r" end
                return WGH.Utils.FormatMoney((r.unitCost or 0) * (r.qty or 1))
            end,
        },
        {
            title = "Action",
            width = 42,
            align = "CENTER",
            getter = function() return "|cffff6666[Remove]|r" end,
            onClick = function(r, mouseBtn)
                local cq = WGH:GetModule("CraftingQueue")
                if cq and r.recipeID then
                    local dropQty = (mouseBtn == "RightButton") and 1 or (r.qty or 999)
                    cq:Remove(r.recipeID, dropQty)
                    self:Refresh()
                end
            end,
        },
    }

    queueList = WGH.Widgets.CreateScrollList(
        container,
        732,
        156,
        21,
        queueCols,
        nil,
        function(r) return r and r.recipeID end
    )
    queueList:SetPoint("TOPLEFT", 14, -56)

    -- Section 2: Missing Reagents & Alt Stock Locations
    reagentsHeaderText = container:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    reagentsHeaderText:SetPoint("TOPLEFT", 14, -222)

    local reagentCols = {
        {
            title = "Reagent",
            width = 216,
            align = "LEFT",
            defaultAsc = true,
            sortKey = "name",
            getter = function(s)
                local display = WGH.Utils.ResolveItemDisplay(s)
                if s.source == "VENDOR" then
                    return "|cff44ff44[NPC]|r " .. display
                elseif s.source == "BOP" then
                    return "|cffffaa44[BoP]|r " .. display
                end
                return display
            end,
        },
        { title = "Need", width = 44, align = "RIGHT", sortKey = "needed", getter = function(s) return tostring(s.needed or 0) end },
        { title = "Have", width = 44, align = "RIGHT", sortKey = "owned", getter = function(s) return tostring(s.owned or 0) end },
        {
            title = "Buy",
            width = 46,
            align = "RIGHT",
            sortKey = "missing",
            getter = function(s) return "|cffffcc00" .. tostring(s.missing or 0) .. "|r" end,
        },
        {
            title = "Already Owned On Alts",
            width = 228,
            align = "LEFT",
            noTruncate = true,
            getter = function(s) return s.holderSummary or "|cff777777—|r" end,
        },
        {
            title = "Est. Cost",
            width = 122,
            align = "RIGHT",
            defaultSort = true,
            defaultAsc = false,
            sortKey = "totalCost",
            getter = function(s)
                if s.source == "BOP" then
                    return "|cffffaa44Farm BoP|r"
                end
                return (s.totalCost and s.totalCost > 0) and WGH.Utils.FormatMoney(s.totalCost) or "|cff777777N/A|r"
            end,
        },
    }

    reagentsList = WGH.Widgets.CreateScrollList(
        container,
        732,
        310,
        21,
        reagentCols,
        function(s)
            if AuctionHouseFrame and AuctionHouseFrame:IsShown() then
                local ah = WGH:GetModule("AuctionHouse")
                if ah and ah.RunAHSearchByItem then
                    ah:RunAHSearchByItem(s.itemID, s.name)
                end
            end
        end,
        function(s) return s and s.itemID end
    )
    reagentsList:SetPoint("TOPLEFT", 14, -240)
end
