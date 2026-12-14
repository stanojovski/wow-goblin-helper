local _, ns = ...
local WGH = ns.WGH

-- Taint-Free Standalone Vendor Sniper & Smart Queued Reagent Buyer (Parented strictly to UIParent!)
-- 1) 1-Click "Buy Queued Reagents" ONLY when the vendor (including Bartering + Rep discounts) is cheaper than the AH (or 0 on AH).
-- 2) High-signal "Vendor Sniper": alerts on limited-stock (`numAvailable > 0`) profitable flips, unlisted limited-supply recipes
--    (0 on AH monopoly alerts), and >= 1g/unit unlimited jackpots — eliminating low-value unlimited vendor spam.
local Merchant = WGH:RegisterModule("Merchant", {})

local MAX_SCAN_AGE_SEC = 14400            -- 4 hours AH freshness window (matches Arbitrage)
local MIN_LIMITED_SNIPE_PROFIT = 1000     -- >= 10s net profit/unit on limited-stock items
local MIN_LIMITED_SNIPE_ROI = 0.25        -- >= 25% ROI on limited-stock items
local MIN_UNLIMITED_JACKPOT_PROFIT = 10000 -- >= 1g net profit/unit on unlimited-stock items
local MIN_UNLIMITED_JACKPOT_ROI = 0.50    -- >= 50% ROI on unlimited-stock jackpots

local PANEL_WIDTH = 450

local panel = nil
local titleText = nil
local queueSummaryText = nil
local buyQueueBtn = nil
local snipesHeaderText = nil
local snipesList = nil
local footerText = nil

local merchantOpen = false
local userDragged = false
local itemRefreshPending = false
local activeQueuedPlan = {}
local activeQueuedCopper = 0
local activeSkippedAHCount = 0
local activeVendorSnipes = {}

--------------------------------------------------------------------------------
-- BARTERING-AWARE PRICE RESOLVER & PURE BUILDERS (Unit-Testable)
--------------------------------------------------------------------------------
-- Resolves the effective bundle price for a merchant slot, honoring WoW: Forever's Bartering Legacy Perk (0 / -5% / -10%)
-- without ever double-discounting when C_MerchantFrame already returned a Bartering/Reputation-discounted slot price.
function Merchant:ResolveVendorBundlePrice(merchantItem)
    local rawPrice = math.max(0, (merchantItem and merchantItem.price) or 0)
    if rawPrice <= 0 then
        return 0
    end
    local bundleQty = math.max(1, (merchantItem and merchantItem.bundleQty) or 1)
    local mult = (WGH.Compat and WGH.Compat.GetBarteringMultiplier and WGH.Compat.GetBarteringMultiplier()) or 1.00
    if mult >= 0.999 then
        return rawPrice
    end
    local crafting = WGH:GetModule("Crafting")
    local baseCatalogUnit = (crafting and crafting.GetVendorReagentPrice and merchantItem and merchantItem.itemID)
        and crafting:GetVendorReagentPrice(merchantItem.itemID, true) or nil
    if baseCatalogUnit then
        local rawCatalogBundle = baseCatalogUnit * bundleQty
        -- If live slot price is already below raw catalog price, the game client already applied Bartering/Rep
        if rawPrice < rawCatalogBundle then
            return rawPrice
        end
        return math.max(1, math.floor((rawPrice * mult) + 0.0001))
    end
    return rawPrice
end

local function DefaultAHUnitPriceLookup(itemID)
    local pricing = WGH:GetModule("Pricing")
    if pricing and pricing.BestPriceLookup then
        return pricing.BestPriceLookup(itemID)
    end
    return nil
end

local function DefaultVerifiedAHLookup(itemID)
    local realmDB = WGH.Database and WGH.Database:GetRealmDB()
    local entry = realmDB and realmDB.prices and realmDB.prices[itemID] or nil
    if not entry then
        return nil, nil
    end
    local now = time()
    if (entry.lastSeen or 0) < (now - MAX_SCAN_AGE_SEC) then
        return nil, nil
    end
    local isComm = WGH.Compat.IsItemCommodityCached(itemID)
    if isComm ~= true and entry.unverified and entry.baseVerified ~= true then
        return nil, nil
    end
    local ahPrice = entry.basePrice or entry.minBuyout
    if not ahPrice or ahPrice <= 0 then
        return nil, nil
    end
    return ahPrice, entry.quantity or 1
end

-- Matches open merchant slots against CraftingQueue shopping list items.
-- Strictly offers to buy a queued reagent ONLY when this vendor (after Bartering + Rep) is cheaper than the AH (or 0 on AH).
-- Returns: plan, totalCopper, skippedCheaperOnAHCount
function Merchant:BuildQueuedPurchasePlan(merchantItems, shoppingList, getAHUnitPriceFn)
    local plan = {}
    local totalCopper = 0
    local skippedCheaperOnAH = 0
    if type(merchantItems) ~= "table" or type(shoppingList) ~= "table" then
        return plan, totalCopper, skippedCheaperOnAH
    end
    getAHUnitPriceFn = getAHUnitPriceFn or DefaultAHUnitPriceLookup

    local bestSlotByItem = {}
    for _, m in ipairs(merchantItems) do
        if m and m.itemID and not m.hasExtendedCost and (m.numAvailable == -1 or (m.numAvailable and m.numAvailable > 0)) then
            local mEffPrice = self:ResolveVendorBundlePrice(m)
            local mUnit = mEffPrice / math.max(1, m.bundleQty or 1)
            local prev = bestSlotByItem[m.itemID]
            if not prev then
                bestSlotByItem[m.itemID] = m
            else
                local pUnit = self:ResolveVendorBundlePrice(prev) / math.max(1, prev.bundleQty or 1)
                if (m.numAvailable == -1 and prev.numAvailable ~= -1) or (mUnit < pUnit) then
                    bestSlotByItem[m.itemID] = m
                end
            end
        end
    end

    for _, req in ipairs(shoppingList) do
        local missing = req and req.missing or 0
        local m = (missing > 0 and req.itemID) and bestSlotByItem[req.itemID] or nil
        if m then
            local bundleQty = math.max(1, m.bundleQty or 1)
            local bundlePrice = self:ResolveVendorBundlePrice(m)
            local npcUnit = math.max(1, math.ceil(bundlePrice / bundleQty))

            local ahUnit = getAHUnitPriceFn(req.itemID)
            if (not ahUnit or ahUnit <= 0) and req.source == "AH" and req.unitPrice and req.unitPrice > 0 then
                ahUnit = req.unitPrice
            end

            -- Only buy from the vendor when no AH listing exists OR the vendor's discounted unit price is strictly cheaper than AH!
            local isVendorCheaper = (not ahUnit) or (ahUnit <= 0) or (npcUnit < ahUnit)
            if not isVendorCheaper then
                skippedCheaperOnAH = skippedCheaperOnAH + 1
            else
                local desiredBatches = math.ceil(missing / bundleQty)
                local batches = desiredBatches
                if m.numAvailable and m.numAvailable >= 0 then
                    batches = math.min(desiredBatches, m.numAvailable)
                end
                if batches > 0 then
                    local buyUnits = batches * bundleQty
                    local rowCost = batches * bundlePrice
                    totalCopper = totalCopper + rowCost
                    plan[#plan + 1] = {
                        itemID = req.itemID,
                        name = m.name or req.name or ("Item " .. req.itemID),
                        itemLink = m.itemLink or req.itemLink,
                        merchantIndex = m.index,
                        missing = missing,
                        bundleQty = bundleQty,
                        bundlePrice = bundlePrice,
                        npcUnit = npcUnit,
                        ahUnit = ahUnit,
                        batches = batches,
                        buyUnits = buyUnits,
                        totalCost = rowCost,
                        maxStack = m.maxStack,
                    }
                end
            end
        end
    end

    return plan, totalCopper, skippedCheaperOnAH
end

-- High-signal Vendor Sniper:
--   1. Limited-stock (`numAvailable > 0`) non-BoP gold items netting >= 10s/unit & >= 25% ROI on the AH.
--   2. Limited-stock (`numAvailable > 0`) non-BoP Recipes/Patterns/Formulas/Schematics (`classID == 9`) with 0 currently on AH (monopoly alert!).
--   3. Unlimited-stock (`numAvailable == -1`) non-BoP gold jackpots netting >= 1g/unit & >= 50% ROI on the AH.
function Merchant:BuildVendorSnipes(merchantItems, getVerifiedAHFn, isNeutralAH, itemMetaFn)
    local snipes = {}
    local arb = WGH:GetModule("Arbitrage")
    if not arb or type(merchantItems) ~= "table" then
        return snipes
    end
    getVerifiedAHFn = getVerifiedAHFn or DefaultVerifiedAHLookup

    local seenItemIDs = {}
    for _, m in ipairs(merchantItems) do
        local avail = m and m.numAvailable
        local isLimited = (type(avail) == "number" and avail > 0)
        local isUnlimited = (avail == -1)

        if m and m.itemID
            and not seenItemIDs[m.itemID]
            and (isLimited or isUnlimited)
            and not m.hasExtendedCost
            and (m.price or 0) > 0 then

            local name, link, vendorSell, bindType, classID
            if itemMetaFn then
                name, link, vendorSell, bindType, classID = itemMetaFn(m.itemID)
            else
                local cName, cLink, _, _, _, _, _, _, _, _, cSell, cClassID, _, cBind = WGH.Compat.GetItemInfo(m.itemID)
                name, link, vendorSell, bindType, classID = cName, cLink, cSell, cBind, cClassID
                if classID == nil and WGH.Compat.GetItemClassIDInstant then
                    classID = WGH.Compat.GetItemClassIDInstant(m.itemID)
                end
                if not cName then
                    WGH.Compat.RequestLoadItemData(m.itemID)
                end
            end

            -- Exclude Bind-on-Pickup (1) and Quest (4) items
            if bindType ~= 1 and bindType ~= 4 then
                local bundleQty = math.max(1, m.bundleQty or 1)
                local bundlePrice = self:ResolveVendorBundlePrice(m)
                local unitBuyPrice = math.max(1, math.ceil(bundlePrice / bundleQty))
                local unitSellback = (vendorSell and vendorSell > 0) and vendorSell or nil
                local ahBuyout, ahQty = getVerifiedAHFn(m.itemID)

                if ahBuyout and ahBuyout > 0 then
                    local deal = arb:EvaluateVendorResell(m.itemID, unitBuyPrice, ahBuyout, unitSellback, isNeutralAH == true, ahQty)
                    if deal then
                        local passLimited = isLimited and deal.estProfit >= MIN_LIMITED_SNIPE_PROFIT and (deal.roi or 0) >= MIN_LIMITED_SNIPE_ROI
                        local passJackpot = isUnlimited and deal.estProfit >= MIN_UNLIMITED_JACKPOT_PROFIT and (deal.roi or 0) >= MIN_UNLIMITED_JACKPOT_ROI
                        if passLimited or passJackpot then
                            seenItemIDs[m.itemID] = true
                            deal.merchantIndex = m.index
                            deal.bundleQty = bundleQty
                            deal.bundlePrice = bundlePrice
                            deal.maxStack = m.maxStack
                            deal.stockAvail = isLimited and avail or -1
                            deal.snipeKind = isLimited and "LIMITED" or "JACKPOT"
                            deal.sortProfit = isLimited and (deal.estProfit * math.min(avail, 5)) or deal.estProfit
                            deal.name = m.name or name or ("Item " .. m.itemID)
                            deal.itemLink = m.itemLink or link
                            snipes[#snipes + 1] = deal
                        end
                    end
                elseif isLimited and classID == 9 and bindType ~= nil then
                    -- Tradable non-BoP limited-supply recipe/formula/pattern/schematic with 0 copies listed on the AH!
                    seenItemIDs[m.itemID] = true
                    snipes[#snipes + 1] = {
                        itemID = m.itemID,
                        merchantIndex = m.index,
                        bundleQty = bundleQty,
                        bundlePrice = bundlePrice,
                        unitPrice = unitBuyPrice,
                        maxStack = m.maxStack,
                        stockAvail = avail,
                        snipeKind = "MONOPOLY_RECIPE",
                        refValue = nil,
                        estProfit = nil,
                        roi = 0,
                        sortProfit = 5000,
                        name = m.name or name or ("Item " .. m.itemID),
                        itemLink = m.itemLink or link,
                    }
                end
            end
        end
    end

    table.sort(snipes, function(a, b)
        local pa = a.sortProfit or a.estProfit or 0
        local pb = b.sortProfit or b.estProfit or 0
        if pa ~= pb then
            return pa > pb
        end
        return (a.roi or 0) > (b.roi or 0)
    end)

    return snipes
end

--------------------------------------------------------------------------------
-- LIFECYCLE & EVENTS
--------------------------------------------------------------------------------
function Merchant:IsHelperEnabled()
    local s = WGH.Database and WGH.Database:GetSettings()
    if s and s.merchant and s.merchant.showHelper == false then
        return false
    end
    return true
end

function Merchant:OnEnable()
    WGH.Events:Register("MERCHANT_SHOW", self, self.OnMerchantShow)
    if MerchantFrame and MerchantFrame.IsShown and MerchantFrame:IsShown() then
        self:OnMerchantShow()
    end
end

function Merchant:OnDisable()
    WGH.Events:UnregisterAll(self)
    merchantOpen = false
    if panel then
        panel:Hide()
    end
end

function Merchant:OnMerchantShow()
    local E = WGH.Events
    E:Register("MERCHANT_UPDATE", self, self.OnMerchantUpdate)
    E:Register("MERCHANT_CLOSED", self, self.OnMerchantClosed)
    E:Register("BAG_UPDATE_DELAYED", self, self.OnBagUpdateDelayed)
    E:Register("GET_ITEM_INFO_RECEIVED", self, self.OnItemInfoReceived)
    E:Register("ITEM_DATA_LOAD_RESULT", self, self.OnItemInfoReceived)
    merchantOpen = true
    self:Refresh()
end

function Merchant:OnMerchantUpdate()
    if merchantOpen then
        self:Refresh()
    end
end

function Merchant:OnMerchantClosed()
    local E = WGH.Events
    E:Unregister("MERCHANT_UPDATE", self)
    E:Unregister("MERCHANT_CLOSED", self)
    E:Unregister("BAG_UPDATE_DELAYED", self)
    E:Unregister("GET_ITEM_INFO_RECEIVED", self)
    E:Unregister("ITEM_DATA_LOAD_RESULT", self)
    merchantOpen = false
    if panel then
        panel:Hide()
    end
end

function Merchant:OnBagUpdateDelayed()
    if merchantOpen then
        self:Refresh()
    end
end

function Merchant:OnItemInfoReceived(_, _, success)
    if not success or not merchantOpen or itemRefreshPending then
        return
    end
    itemRefreshPending = true
    WGH.Compat.After(0.25, function()
        itemRefreshPending = false
        if merchantOpen then
            self:Refresh()
        end
    end)
end

function Merchant:RefreshIfShown()
    if merchantOpen then
        self:Refresh()
    end
end

function Merchant:SetHelperShown(shown)
    local s = WGH.Database and WGH.Database:GetSettings()
    if s then
        s.merchant = s.merchant or {}
        s.merchant.showHelper = shown and true or false
    end
    if not shown and panel then
        panel:Hide()
    elseif shown and merchantOpen then
        self:Refresh()
    end
end

--------------------------------------------------------------------------------
-- STANDALONE ZERO-TAINT ADAPTIVE UI PANEL
--------------------------------------------------------------------------------
function Merchant:CollectLiveMerchantItems()
    local items = {}
    local n = WGH.Compat.GetMerchantNumItems()
    for i = 1, n do
        local info = WGH.Compat.GetMerchantItemMinimal(i)
        if info then
            items[#items + 1] = info
        end
    end
    return items
end

function Merchant:PositionDefault()
    if not panel then
        return
    end
    panel:ClearAllPoints()
    if MerchantFrame and MerchantFrame:IsShown() then
        panel:SetPoint("TOPLEFT", MerchantFrame, "TOPRIGHT", 6, 0)
    else
        panel:SetPoint("CENTER", UIParent, "CENTER", 300, 40)
    end
end

function Merchant:ExecuteBuyQueuedReagents()
    if not merchantOpen or #activeQueuedPlan == 0 then
        return
    end
    local myMoney = (GetMoney and GetMoney()) or 0
    if myMoney < activeQueuedCopper then
        WGH:Print("|cffff5555Not enough gold!|r Need " .. WGH.Utils.FormatMoney(activeQueuedCopper) .. " (have " .. WGH.Utils.FormatMoney(myMoney) .. ").")
        return
    end

    local boughtTypes = 0
    local totalUnits = 0
    for _, row in ipairs(activeQueuedPlan) do
        local units = WGH.Compat.BuyMerchantQuantity(row.merchantIndex, row.missing, row.bundleQty, row.maxStack)
        if units > 0 then
            boughtTypes = boughtTypes + 1
            totalUnits = totalUnits + units
        end
    end

    if boughtTypes > 0 then
        WGH:Print(string.format("Purchased %d units across %d queued reagent(s) (%s).",
            totalUnits, boughtTypes, WGH.Utils.FormatMoney(activeQueuedCopper)))
    end
end

function Merchant:OnSnipeRowClicked(deal)
    if not deal or not merchantOpen then
        return
    end
    if WGH.Utils and WGH.Utils.TryInsertItemLink and WGH.Utils.TryInsertItemLink(deal.itemLink, deal.itemID) then
        return
    end
    local myMoney = (GetMoney and GetMoney()) or 0
    local bundleCost = deal.bundlePrice or deal.unitPrice or 0
    local bundleQty = math.max(1, deal.bundleQty or 1)
    local buyAllLimited = (IsAltKeyDown and IsAltKeyDown()) and deal.stockAvail and deal.stockAvail > 1

    if buyAllLimited then
        local totalCost = bundleCost * deal.stockAvail
        if myMoney < totalCost then
            WGH:Print("|cffff5555Not enough gold|r to buy all " .. tostring(deal.stockAvail) .. "x " .. (deal.itemLink or deal.name) .. ".")
            return
        end
        local units = WGH.Compat.BuyMerchantQuantity(deal.merchantIndex, deal.stockAvail * bundleQty, bundleQty, deal.maxStack)
        if units > 0 then
            WGH:Print("Sniped " .. tostring(units) .. "x " .. (deal.itemLink or deal.name) .. " for " .. WGH.Utils.FormatMoney(totalCost) .. ".")
        end
        return
    end

    if myMoney < bundleCost then
        WGH:Print("|cffff5555Not enough gold|r to buy " .. (deal.itemLink or deal.name) .. ".")
        return
    end
    if BuyMerchantItem and deal.merchantIndex then
        BuyMerchantItem(deal.merchantIndex)
        local qtyLabel = (bundleQty > 1) and (bundleQty .. "x ") or "1x "
        local profitNote = deal.estProfit
            and (" (Est AH profit: |cff44ff44+" .. WGH.Utils.FormatMoney(deal.estProfit) .. "|r/ea)")
            or " (0 listed on AH — monopoly recipe!)"
        WGH:Print("Sniped " .. qtyLabel .. (deal.itemLink or deal.name) .. " for " .. WGH.Utils.FormatMoney(bundleCost) .. profitNote .. ".")
    end
end

function Merchant:BuildPanel()
    panel = WGH.Widgets.CreatePanel("WowGoblinHelperMerchantPanel", UIParent, PANEL_WIDTH, 306)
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
    panel:Hide()
    WGH.Utils.RegisterSpecialFrame("WowGoblinHelperMerchantPanel")

    titleText = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    titleText:SetPoint("TOPLEFT", 14, -12)
    titleText:SetText("|cffffd100WGH Vendor Sniper|r")

    local closeBtn = CreateFrame("Button", nil, panel, "UIPanelCloseButton")
    closeBtn:SetPoint("TOPRIGHT", -2, -2)
    closeBtn:SetScript("OnClick", function()
        panel:Hide()
    end)

    queueSummaryText = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    queueSummaryText:SetPoint("TOPLEFT", 14, -34)
    queueSummaryText:SetWidth(PANEL_WIDTH - 28)
    queueSummaryText:SetJustifyH("LEFT")

    buyQueueBtn = WGH.Widgets.CreateButton(panel, "Buy Queued Reagents", PANEL_WIDTH - 28, 24, function()
        self:ExecuteBuyQueuedReagents()
    end)
    buyQueueBtn:SetPoint("TOPLEFT", 14, -52)

    snipesHeaderText = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    snipesHeaderText:SetPoint("TOPLEFT", 14, -84)
    snipesHeaderText:SetText("|cffffd100Limited Stock & High-Profit Snipes|r |cffaaaaaa(Click buy 1, Alt-Click all)|r")

    local cols = {
        {
            title = "Item",
            width = 196,
            defaultAsc = true,
            sortKey = function(d) return d.name or "" end,
            getter = function(d)
                local disp = WGH.Utils.ResolveItemDisplay(d)
                if d.stockAvail and d.stockAvail > 0 then
                    return string.format("|cff44ff44[%d]|r %s", d.stockAvail, disp)
                elseif d.bundleQty and d.bundleQty > 1 then
                    return disp .. " |cffaaaaaa(x" .. d.bundleQty .. ")|r"
                end
                return disp
            end,
        },
        {
            title = "NPC",
            width = 66,
            align = "RIGHT",
            defaultAsc = true,
            sortKey = function(d) return d.unitPrice or 0 end,
            getter = function(d) return WGH.Utils.FormatMoney(d.unitPrice) end,
        },
        {
            title = "AH Ref",
            width = 74,
            align = "RIGHT",
            sortKey = function(d) return d.refValue or 0 end,
            getter = function(d)
                if d.snipeKind == "MONOPOLY_RECIPE" then
                    return "|cffffcc000 on AH|r"
                end
                return WGH.Utils.FormatMoney(d.refValue)
            end,
        },
        {
            title = "Est Profit",
            width = 78,
            align = "RIGHT",
            defaultSort = true,
            defaultAsc = false,
            sortKey = function(d) return d.sortProfit or d.estProfit or 0 end,
            getter = function(d)
                if d.snipeKind == "MONOPOLY_RECIPE" then
                    return "|cff33d6b5Monopoly|r"
                end
                return "|cff44ff44+" .. WGH.Utils.FormatMoney(d.estProfit) .. "|r"
            end,
        },
    }

    snipesList = WGH.Widgets.CreateScrollList(panel, PANEL_WIDTH - 24, 168, 22, cols, function(d)
        self:OnSnipeRowClicked(d)
    end)
    snipesList:SetPoint("TOPLEFT", 12, -100)

    footerText = panel:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    footerText:SetPoint("BOTTOMLEFT", 14, 10)
    footerText:SetWidth(PANEL_WIDTH - 28)
    footerText:SetJustifyH("LEFT")
end

function Merchant:Refresh()
    if not merchantOpen or not self:IsHelperEnabled() then
        if panel then
            panel:Hide()
        end
        return
    end

    local merchantItems = self:CollectLiveMerchantItems()
    local cq = WGH:GetModule("CraftingQueue")
    local shopping = (cq and cq.GetShoppingList) and cq:GetShoppingList() or {}

    activeQueuedPlan, activeQueuedCopper, activeSkippedAHCount = self:BuildQueuedPurchasePlan(merchantItems, shopping)
    activeVendorSnipes = self:BuildVendorSnipes(merchantItems)

    local hasQueue = (#activeQueuedPlan > 0)
    local hasSnipes = (#activeVendorSnipes > 0)

    -- Stay 100% hidden at ordinary repair / innkeeper NPCs unless queued mats (cheaper than AH) or a real snipe exists!
    if not hasQueue and not hasSnipes then
        if panel then
            panel:Hide()
        end
        return
    end

    if not panel then
        self:BuildPanel()
    end
    if not userDragged then
        self:PositionDefault()
    end

    local barterRank = (WGH.Compat and WGH.Compat.GetBarteringRank and WGH.Compat.GetBarteringRank()) or 0
    if barterRank > 0 then
        titleText:SetText(string.format("|cffffd100WGH Vendor Sniper|r |cff88ff88(Bartering -%d%%)|r", barterRank * 5))
    else
        titleText:SetText("|cffffd100WGH Vendor Sniper|r")
    end

    if hasQueue then
        local totalUnits = 0
        for _, r in ipairs(activeQueuedPlan) do
            totalUnits = totalUnits + r.buyUnits
        end
        local skipTag = (activeSkippedAHCount > 0)
            and string.format(" |cff888888(%d skipped: cheaper on AH)|r", activeSkippedAHCount)
            or ""
        queueSummaryText:SetText(string.format("|cff44ff44%d queued mat(s)|r cheaper here than AH (%d units):%s",
            #activeQueuedPlan, totalUnits, skipTag))
        buyQueueBtn:SetText("Buy Queued Mats (" .. WGH.Utils.FormatMoney(activeQueuedCopper) .. ")")
        buyQueueBtn:SetEnabled(true)
        queueSummaryText:Show()
        buyQueueBtn:Show()
    else
        queueSummaryText:Hide()
        buyQueueBtn:Hide()
    end

    if hasSnipes then
        local topY = hasQueue and -84 or -34
        local listY = hasQueue and -100 or -50
        panel:SetHeight(hasQueue and 306 or 252)
        snipesHeaderText:ClearAllPoints()
        snipesHeaderText:SetPoint("TOPLEFT", 14, topY)
        snipesList:ClearAllPoints()
        snipesList:SetPoint("TOPLEFT", 12, listY)
        snipesList:SetData(activeVendorSnipes)
        snipesHeaderText:Show()
        snipesList:Show()

        local skipNote = (not hasQueue and activeSkippedAHCount > 0)
            and string.format(" (%d queued mat skipped: cheaper on AH)", activeSkippedAHCount)
            or ""
        footerText:SetText(string.format("Found %d vendor snipe(s). [N] = limited stock remaining.%s", #activeVendorSnipes, skipNote))
        footerText:Show()
    else
        -- Compact 1-click queue-only bar (zero wasted empty table height!)
        panel:SetHeight(90)
        snipesHeaderText:Hide()
        snipesList:Hide()
        footerText:Hide()
    end

    panel:Show()
end
