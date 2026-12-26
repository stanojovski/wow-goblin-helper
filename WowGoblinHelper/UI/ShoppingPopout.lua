local _, ns = ...
local WGH = ns.WGH

-- Standalone Cross-Character Shopping List Window (shared across Main Crafter & Banker Alt!)
local ShoppingPopout = WGH:RegisterModule("ShoppingPopout", {})

local panel = nil
local titleText = nil
local shopList = nil
local footerText = nil
local stockBtn = nil
local userDragged = false
local itemRefreshPending = false

function ShoppingPopout:OnEnable()
end

function ShoppingPopout:OnDisable()
    WGH.Events:UnregisterAll(self)
    if panel then
        panel:Hide()
    end
end

function ShoppingPopout:OnAHShow()
    if panel and panel:IsShown() and not userDragged then
        self:PositionDefault()
    end
end

function ShoppingPopout:OnItemInfoReceived(_, _, success)
    if not success or not (panel and panel:IsShown()) or itemRefreshPending then
        return
    end
    itemRefreshPending = true
    WGH.Compat.After(0.25, function()
        itemRefreshPending = false
        self:RefreshIfShown()
    end)
end

function ShoppingPopout:PositionDefault()
    if not panel then
        return
    end
    panel:ClearAllPoints()
    if AuctionHouseFrame and AuctionHouseFrame:IsShown() and AuctionHouseFrame.GetRect and UIParent then
        local left, bottom, width, height = AuctionHouseFrame:GetRect()
        if left and bottom and width and height then
            local ahScale = (AuctionHouseFrame.GetEffectiveScale and AuctionHouseFrame:GetEffectiveScale()) or 1
            local uiScale = (UIParent.GetEffectiveScale and UIParent:GetEffectiveScale()) or 1
            local factor = (uiScale > 0) and (ahScale / uiScale) or 1
            panel:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", (left + width) * factor + 8, (bottom + height) * factor)
            return
        end
    end
    panel:SetPoint("CENTER", UIParent, "CENTER", 320, 40)
end

function ShoppingPopout:Toggle()
    if not panel then
        self:BuildPanel()
    end
    if panel:IsShown() then
        panel:Hide()
    else
        if not userDragged then
            self:PositionDefault()
        end
        panel:Show()
        if WGH.Widgets and WGH.Widgets.RaisePanel then
            WGH.Widgets.RaisePanel(panel)
        end
        self:Refresh()
    end
end

function ShoppingPopout:RefreshIfShown()
    if panel and panel:IsShown() then
        self:Refresh()
    end
end

function ShoppingPopout:BuildPanel()
    panel = WGH.Widgets.CreatePanel("WowGoblinHelperShoppingPopout", UIParent, 500, 340)
    panel:SetFrameStrata("HIGH")
    panel:SetClampedToScreen(true)
    panel:SetMovable(true)
    panel:RegisterForDrag("LeftButton")
    panel:SetScript("OnDragStart", function(self)
        self:StartMoving()
    end)
    panel:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        userDragged = true
    end)
    panel:SetScript("OnShow", function()
        if WGH:IsModuleEnabled("ShoppingPopout") then
            local E = WGH.Events
            E:Register("AUCTION_HOUSE_SHOW", self, self.OnAHShow)
            E:Register("GET_ITEM_INFO_RECEIVED", self, self.OnItemInfoReceived)
            E:Register("ITEM_DATA_LOAD_RESULT", self, self.OnItemInfoReceived)
        end
    end)
    panel:SetScript("OnHide", function()
        local E = WGH.Events
        E:Unregister("AUCTION_HOUSE_SHOW", self)
        E:Unregister("GET_ITEM_INFO_RECEIVED", self)
        E:Unregister("ITEM_DATA_LOAD_RESULT", self)
    end)
    panel:Hide()

    titleText = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    titleText:SetPoint("TOPLEFT", 14, -12)
    titleText:SetText("|cffffd100WGH Shopping List|r")

    local closeBtn = CreateFrame("Button", nil, panel, "UIPanelCloseButton")
    closeBtn:SetPoint("TOPRIGHT", -2, -2)
    closeBtn:SetScript("OnClick", function()
        panel:Hide()
    end)

    local cols = {
        {
            title = "Reagent (click to search AH)",
            width = 200,
            getter = function(s)
                local display = WGH.Utils.ResolveItemDisplay(s)
                if s.source == "VENDOR" then
                    return "|cff44ff44[Vendor]|r " .. display
                elseif s.source == "BOP" then
                    return "|cffffaa44[BoP]|r " .. display
                end
                return display
            end,
        },
        { title = "Need", width = 42, align = "RIGHT", getter = function(s) return tostring(s.needed) end },
        { title = "Own", width = 42, align = "RIGHT", getter = function(s) return tostring(s.owned) end },
        { title = "Buy", width = 44, align = "RIGHT", getter = function(s) return "|cffffcc00" .. tostring(s.missing) .. "|r" end },
        {
            title = "Est Cost",
            width = 118,
            align = "RIGHT",
            getter = function(s)
                if s.source == "BOP" then
                    return "|cffffaa44Farm (BoP)|r"
                end
                return WGH.Utils.FormatMoney(s.totalCost)
            end,
        },
    }

    shopList = WGH.Widgets.CreateScrollList(panel, 476, 250, 22, cols, function(s)
        if s.source == "VENDOR" then
            local crafting = WGH:GetModule("Crafting")
            local src = (crafting and crafting.GetVendorSupplySource and crafting:GetVendorSupplySource(s.itemID)) or "NPC Supplier"
            WGH:Print("Buy " .. tostring(s.missing) .. "x " .. (s.itemLink or s.name) .. " from |cffffd100" .. src .. "|r (" .. WGH.Utils.FormatMoney(s.unitPrice) .. " each).")
            return
        elseif s.source == "BOP" then
            WGH:Print("Farm " .. tostring(s.missing) .. "x " .. (s.itemLink or s.name) .. " — |cffffaa44Bind on Pickup|r reagent (cannot be bought on the AH).")
            return
        end
        local ah = WGH:GetModule("AuctionHouse")
        if ah then
            local searchName = (s.name and not s.name:find("^Item %d+$")) and s.name or WGH.Compat.GetItemInfoCached(s.itemID)
            ah:RunAHSearchByItem(s.itemID, searchName)
        end
    end)
    shopList:SetPoint("TOPLEFT", 12, -36)

    footerText = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    footerText:SetPoint("BOTTOMLEFT", 14, 34)
    footerText:SetWidth(472)
    footerText:SetJustifyH("LEFT")

    stockBtn = WGH.Widgets.CreateButton(panel, "Stock: All Alts", 118, 22, function()
        local cq = WGH:GetModule("CraftingQueue")
        if cq then
            cq:SetStockAllAlts(not cq:GetStockAllAlts())
        end
    end)
    stockBtn:SetPoint("BOTTOMLEFT", 12, 8)

    local clearBtn = WGH.Widgets.CreateButton(panel, "Clear Queue", 98, 22, function()
        local cq = WGH:GetModule("CraftingQueue")
        if cq then
            cq:Clear()
        end
    end)
    clearBtn:SetPoint("BOTTOMRIGHT", -12, 8)
end

function ShoppingPopout:Refresh()
    local cq = WGH:GetModule("CraftingQueue")
    if not cq or not shopList then
        return
    end

    local totalCrafts, recipeTypes = cq:GetTotalQueuedCount()
    if titleText then
        if totalCrafts > 0 then
            titleText:SetText(string.format("|cffffd100WGH Shopping List|r |cffdddddd— %d craft(s) across %d recipe(s)|r", totalCrafts, recipeTypes))
        else
            titleText:SetText("|cffffd100WGH Shopping List|r |cffaaaaaa— Empty|r")
        end
    end

    if stockBtn then
        stockBtn:SetText(cq:GetStockAllAlts() and "Stock: All Alts" or "Stock: This Char")
    end

    local shopping, grandTotal = cq:GetShoppingList()
    shopList:SetData(shopping, true)

    if footerText then
        if totalCrafts == 0 then
            footerText:SetText("|cffaaaaaaQueue recipes in Professions -> Goblin Helper to populate your cross-alt list.|r")
        elseif #shopping == 0 then
            footerText:SetText("|cff44ff44All reagents acquired (bags, bank & mail)! Ready to craft.|r")
        else
            footerText:SetText("Est Remaining: " .. WGH.Utils.FormatMoney(grandTotal) .. "  |cff888888(Auto-updates on AH & Vendor buys)|r")
        end
    end
end
