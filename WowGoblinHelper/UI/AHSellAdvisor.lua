local _, ns = ...
local WGH = ns.WGH

-- Zero-Taint Native `Sell` Tab Profit & Break-Even Side-Card (v3.0.0)
-- Parented strictly to `UIParent` and positioned via read-only numeric `AuctionHouseFrame:GetRect()` screen coordinates.
-- Never parents to, anchors to, writes Lua keys onto, or invokes mutators on Blizzard's `ItemSellFrame` / `CommoditiesSellFrame`.
local AHSellAdvisor = WGH:RegisterModule("AHSellAdvisor", {})

local CARD_WIDTH = 258
local POLL_INTERVAL_SEC = 0.16

local cardFrame = nil
local watcherFrame = nil
local watcherElapsed = 0
local lastItemID = nil
local lastItemLink = nil
local lastStackCount = 0
local lastPriceVer = -1
local lastPositionSig = ""
local userDraggedCard = false
local dismissedItemID = nil

-- Pure unit-testable posting profit & loss-floor evaluator
function AHSellAdvisor.EvaluatePostingAdvice(itemID, itemLink, explicitLiveUnitBuyout, isNeutral)
    if not itemID then
        return nil
    end

    local pricing = WGH:GetModule("Pricing")
    local crafting = WGH:GetModule("Crafting")
    local inv = WGH:GetModule("Inventory")

    if isNeutral == nil then
        isNeutral = (pricing and pricing.IsAtNeutralAH and pricing:IsAtNeutralAH()) or false
    end

    local keepRate = isNeutral and 0.85 or 0.95
    local cutPct = isNeutral and 15 or 5

    local name, cachedLink, quality, iLvl, _, _, _, _, _, icon, vendorPrice, classID = WGH.Compat.GetItemInfoCached(itemID)
    local instantIcon, instantClass = WGH.Compat.GetItemInstantMeta(itemID)
    icon = icon or instantIcon
    classID = classID or instantClass
    vendorPrice = (type(vendorPrice) == "number" and vendorPrice > 0) and vendorPrice or 0

    local liveMin = explicitLiveUnitBuyout
    local pendingVerify = false
    if liveMin == nil and pricing then
        if pricing.GetVerifiedActiveMinBuyout then
            liveMin, pendingVerify = pricing:GetVerifiedActiveMinBuyout(itemID, itemLink or cachedLink)
        end
        if not liveMin and pricing.GetActiveMinBuyout then
            liveMin = pricing:GetActiveMinBuyout(itemID, itemLink or cachedLink)
        end
    end
    liveMin = (type(liveMin) == "number" and liveMin > 0) and liveMin or nil

    local netAfterCut = liveMin and math.max(1, math.floor((liveMin * keepRate) + 0.5)) or nil
    local market14d = nil
    if pricing then
        market14d = isNeutral and pricing:GetNeutralMarketValue(itemID, 14) or pricing:GetMarketValue(itemID, 14)
        market14d = (type(market14d) == "number" and market14d > 0) and market14d or nil
    end

    local vsMarketPct = nil
    if liveMin and market14d and market14d > 0 then
        vsMarketPct = WGH.Utils.Round(((liveMin - market14d) / market14d) * 100)
    end

    local craftCost, hasBoP, _, bopCount, bopName = nil, false, 0, nil, nil
    if crafting and crafting.GetCraftCostForItem then
        craftCost, hasBoP, _, bopCount, bopName = crafting:GetCraftCostForItem(itemID)
    end
    craftCost = (type(craftCost) == "number" and craftCost > 0) and craftCost or nil
    local craftBreakEven = craftCost and math.ceil(craftCost / keepRate) or nil
    local craftProfit = (netAfterCut and craftCost) and (netAfterCut - craftCost) or nil

    local deFloor = nil
    if (classID == 2 or classID == 4) and quality and quality >= 2 and iLvl and iLvl > 0 and WGH.DisenchantTable and pricing then
        local deVal = WGH.DisenchantTable:CalculateExpectedValue(quality, iLvl, classID, pricing.SafeMatPriceLookup)
        if deVal and deVal > 0 then
            deFloor = WGH.Utils.Round(deVal)
        end
    end

    local ownedTotal, ownedBags, ownedBank, ownedAH = 0, 0, 0, 0
    if inv and inv.AggregateItem and WGH.Database then
        local rdb = WGH.Database:GetRealmDB()
        if rdb and rdb.inventory then
            ownedTotal, ownedBags, ownedBank, ownedAH = inv:AggregateItem(rdb.inventory, itemID, false)
        end
    end

    local verdict = "NEUTRAL"
    local alertText = nil

    if netAfterCut and vendorPrice > 0 and netAfterCut <= vendorPrice then
        verdict = "BELOW_VENDOR"
        alertText = string.format("LOSS ALERT: After %d%% AH cut, current min pays LESS than vendoring!", cutPct)
    elseif netAfterCut and craftCost and netAfterCut < craftCost then
        verdict = "BELOW_CRAFT"
        alertText = string.format("BELOW CRAFT FLOOR: Net payout is %s under your craft cost!", WGH.Utils.FormatMoney(craftCost - netAfterCut))
    elseif netAfterCut and deFloor and netAfterCut < (deFloor * 0.90) then
        verdict = "BELOW_DE"
        alertText = "TIP: Expected Disenchant mats value exceeds current net AH payout."
    elseif craftProfit and craftProfit > 0 then
        verdict = "PROFIT"
        alertText = string.format("Profitable post: +%s net profit per unit over craft cost.", WGH.Utils.FormatMoney(craftProfit))
    elseif vsMarketPct and vsMarketPct >= 20 then
        verdict = "HIGH_MARKET"
        alertText = string.format("Strong seller's market: currently +%d%% above 14d average.", vsMarketPct)
    elseif vsMarketPct and vsMarketPct <= -25 then
        verdict = "LOW_MARKET"
        alertText = string.format("Dipped market: currently %d%% below 14d average.", vsMarketPct)
    end

    return {
        itemID = itemID,
        name = name or ("Item #" .. tostring(itemID)),
        itemLink = itemLink or cachedLink,
        quality = quality,
        icon = icon,
        isNeutral = isNeutral,
        cutPct = cutPct,
        liveMin = liveMin,
        pendingVerify = pendingVerify,
        netAfterCut = netAfterCut,
        market14d = market14d,
        vsMarketPct = vsMarketPct,
        craftCost = craftCost,
        craftHasBoP = hasBoP,
        craftBoPCount = bopCount,
        craftBoPName = bopName,
        craftBreakEven = craftBreakEven,
        craftProfit = craftProfit,
        vendorFloor = vendorPrice,
        deFloor = deFloor,
        ownedTotal = ownedTotal,
        ownedBags = ownedBags,
        ownedBank = ownedBank,
        ownedAH = ownedAH,
        verdict = verdict,
        alertText = alertText,
    }
end

local function IsAdvisorEnabled()
    if not WGH:IsModuleEnabled("AHSellAdvisor") then
        return false
    end
    local s = WGH.Database and WGH.Database:GetSettings()
    return not (s and s.sellAdvisor and s.sellAdvisor.enabled == false)
end

local function ReadActiveNativeSellSlot()
    if not (AuctionHouseFrame and AuctionHouseFrame.IsShown and AuctionHouseFrame:IsShown()) then
        return nil
    end
    local ahMod = WGH:GetModule("AuctionHouse")
    if ahMod and ahMod.IsContentShown and ahMod:IsContentShown() then
        return nil
    end

    local sf = nil
    local itemSF = AuctionHouseFrame.ItemSellFrame
    local commSF = AuctionHouseFrame.CommoditiesSellFrame
    if itemSF and itemSF.IsShown and itemSF:IsShown() then
        sf = itemSF
    elseif commSF and commSF.IsShown and commSF:IsShown() then
        sf = commSF
    end
    if not sf or type(sf.GetItem) ~= "function" then
        return nil
    end

    local okLoc, loc = pcall(sf.GetItem, sf)
    if not okLoc or not loc then
        return nil
    end
    if C_Item and C_Item.DoesItemExist then
        local okEx, exists = pcall(C_Item.DoesItemExist, loc)
        if okEx and not exists then
            return nil
        end
    end

    local bag, slot = nil, nil
    if type(loc.GetBagAndSlot) == "function" then
        local okBS, b, s = pcall(loc.GetBagAndSlot, loc)
        if okBS then
            bag, slot = b, s
        end
    end
    if bag ~= nil and slot ~= nil then
        local itemID, stackCount, link = WGH.Compat.GetContainerItemMinimal(bag, slot)
        if itemID and itemID > 0 then
            return itemID, link, stackCount or 1
        end
    end

    if C_Item and C_Item.GetItemID then
        local okID, id = pcall(C_Item.GetItemID, loc)
        if okID and type(id) == "number" and id > 0 then
            return id, nil, 1
        end
    end
    return nil
end

local function EnsureCardFrame()
    if cardFrame then
        return cardFrame
    end

    cardFrame = WGH.Widgets.CreatePanel(nil, UIParent, CARD_WIDTH, 224)
    cardFrame:SetFrameStrata("HIGH")
    cardFrame:SetClampedToScreen(true)
    cardFrame:SetMovable(true)
    cardFrame:RegisterForDrag("LeftButton")
    cardFrame:SetScript("OnDragStart", function(self)
        self:StartMoving()
    end)
    cardFrame:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        userDraggedCard = true
    end)
    cardFrame:Hide()

    local closeBtn = CreateFrame("Button", nil, cardFrame, "UIPanelCloseButton")
    closeBtn:SetSize(22, 22)
    closeBtn:SetPoint("TOPRIGHT", cardFrame, "TOPRIGHT", -3, -3)
    closeBtn:SetScript("OnClick", function()
        dismissedItemID = lastItemID
        cardFrame:Hide()
    end)

    local title = cardFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    title:SetPoint("TOPLEFT", 12, -11)
    title:SetText("|cffffd100WGH Sell Profit Guard|r")
    cardFrame.headerTitle = title

    local iconTex = cardFrame:CreateTexture(nil, "ARTWORK")
    iconTex:SetSize(22, 22)
    iconTex:SetPoint("TOPLEFT", 12, -34)
    cardFrame.iconTex = iconTex

    local itemText = cardFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    itemText:SetPoint("LEFT", iconTex, "RIGHT", 7, 0)
    itemText:SetPoint("RIGHT", cardFrame, "RIGHT", -12, 0)
    itemText:SetJustifyH("LEFT")
    if itemText.SetWordWrap then itemText:SetWordWrap(false) end
    cardFrame.itemText = itemText

    cardFrame.rows = {}
    local rowY = -64
    for i = 1, 6 do
        local leftFS = cardFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        leftFS:SetPoint("TOPLEFT", cardFrame, "TOPLEFT", 12, rowY)
        leftFS:SetJustifyH("LEFT")

        local rightFS = cardFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        rightFS:SetPoint("TOPRIGHT", cardFrame, "TOPRIGHT", -12, rowY)
        rightFS:SetJustifyH("RIGHT")

        cardFrame.rows[i] = { left = leftFS, right = rightFS }
        rowY = rowY - 19
    end

    local alertBg = cardFrame:CreateTexture(nil, "BACKGROUND", nil, 2)
    alertBg:SetPoint("BOTTOMLEFT", cardFrame, "BOTTOMLEFT", 10, 10)
    alertBg:SetPoint("BOTTOMRIGHT", cardFrame, "BOTTOMRIGHT", -10, 10)
    alertBg:SetHeight(36)
    cardFrame.alertBg = alertBg

    local alertFS = cardFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    alertFS:SetPoint("TOPLEFT", alertBg, "TOPLEFT", 6, -4)
    alertFS:SetPoint("BOTTOMRIGHT", alertBg, "BOTTOMRIGHT", -6, 4)
    alertFS:SetJustifyH("LEFT")
    alertFS:SetJustifyV("MIDDLE")
    cardFrame.alertFS = alertFS

    return cardFrame
end

-- Positions card using ONLY numeric `UIParent` coordinates (never anchors to `AuctionHouseFrame`!)
local function PositionCardOutsideAH()
    if userDraggedCard or not (cardFrame and AuctionHouseFrame and AuctionHouseFrame.GetRect and UIParent) then
        return
    end
    local left, bottom, width, height = AuctionHouseFrame:GetRect()
    if not left or not bottom or not width or not height then
        return
    end
    local ahScale = AuctionHouseFrame:GetEffectiveScale() or 1
    local uiScale = UIParent:GetEffectiveScale() or 1
    if uiScale <= 0 then uiScale = 1 end
    local factor = ahScale / uiScale

    local ahRight = (left + width) * factor
    local ahBottom = bottom * factor
    local x = ahRight + 8
    local topY = (bottom + height) * factor
    local cardH = cardFrame:GetHeight() or 224

    local shopFrame = _G.WowGoblinHelperShoppingPopout
    if shopFrame and shopFrame.IsShown and shopFrame:IsShown() and shopFrame.GetBottom and shopFrame.GetLeft then
        local sb = shopFrame:GetBottom()
        local sLeft = shopFrame:GetLeft()
        local sFactor = ((shopFrame:GetEffectiveScale() or 1) / uiScale)
        if sb and sLeft and math.abs((sLeft * sFactor) - x) < 120 then
            topY = (sb * sFactor) - 8
        end
    end

    -- If Goblin Hub is open right next to the AH where this card would sit, dock below AH when vertical room exists
    local hubWin = _G.WowGoblinHelperHubWindow
    if hubWin and hubWin.IsShown and hubWin:IsShown() and hubWin.GetRect then
        local hl, hb, hw, hh = hubWin:GetRect()
        local hFactor = ((hubWin.GetEffectiveScale and hubWin:GetEffectiveScale()) or 1) / uiScale
        if hl and hb and hw and hh then
            local hubL = hl * hFactor
            local hubR = (hl + hw) * hFactor
            local hubB = hb * hFactor
            local hubT = (hb + hh) * hFactor
            local overlapsHub = (x < hubR) and ((x + CARD_WIDTH) > hubL) and (topY > hubB) and ((topY - cardH) < hubT)
            if overlapsHub and ahBottom >= (cardH + 40) then
                x = math.max(8, ahRight - CARD_WIDTH)
                topY = ahBottom - 32
            end
        end
    end

    local sig = string.format("%d:%d", math.floor(x), math.floor(topY))
    if sig ~= lastPositionSig then
        lastPositionSig = sig
        cardFrame:ClearAllPoints()
        cardFrame:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", x, topY)
    end
end

local function RenderAdviceOnCard(adv, stackCount)
    local f = EnsureCardFrame()
    f.iconTex:SetTexture(adv.icon or "Interface\\Icons\\INV_Misc_QuestionMark")

    local disp = WGH.Utils.ColorByQuality(adv.name, adv.quality)
    if stackCount and stackCount > 1 then
        disp = disp .. string.format(" |cffaaaaaa(x%d)|r", stackCount)
    end
    f.itemText:SetText(disp)

    local lineEntries = {}
    local minText = adv.liveMin and WGH.Utils.FormatMoney(adv.liveMin)
        or (adv.pendingVerify and "|cffffcc00Checking...|r" or "|cff888888No active buyout|r")
    lineEntries[#lineEntries + 1] = { "|cffccccccLowest Buyout:|r", minText }

    local netText = adv.netAfterCut and WGH.Utils.FormatMoney(adv.netAfterCut) or "|cff888888N/A|r"
    lineEntries[#lineEntries + 1] = { string.format("|cffccccccNet (-%d%% Cut):|r", adv.cutPct), netText }

    if adv.market14d then
        local pctBadge = ""
        if adv.vsMarketPct then
            local col = (adv.vsMarketPct >= 0) and "|cff44ff44+" or "|cffff6666"
            pctBadge = string.format(" %s%d%%|r", col, adv.vsMarketPct)
        end
        lineEntries[#lineEntries + 1] = { "|cffcccccc14d Market:|r", WGH.Utils.FormatMoney(adv.market14d) .. pctBadge }
    end

    if adv.craftCost and adv.craftBreakEven then
        local bopTag = adv.craftHasBoP and " |cffffaa44(+BoP)|r" or ""
        lineEntries[#lineEntries + 1] = { "|cffccccccCraft Cost:|r", WGH.Utils.FormatMoney(adv.craftCost) .. bopTag }
        lineEntries[#lineEntries + 1] = { "|cffccccccBreak-Even Post:|r", "|cffffe082" .. WGH.Utils.FormatMoney(adv.craftBreakEven) .. "|r" }
    elseif adv.deFloor and adv.deFloor > adv.vendorFloor then
        lineEntries[#lineEntries + 1] = { "|cffccccccDisenchant EV:|r", WGH.Utils.FormatMoney(adv.deFloor) }
    elseif adv.vendorFloor > 0 then
        lineEntries[#lineEntries + 1] = { "|cffccccccVendor Sell:|r", WGH.Utils.FormatMoney(adv.vendorFloor) }
    end

    lineEntries[#lineEntries + 1] = {
        "|cffccccccRealm Stock:|r",
        string.format("|cffffffff%d|r |cff999999(%d bag/bank, %d AH)|r", adv.ownedTotal, adv.ownedBags + adv.ownedBank, adv.ownedAH),
    }

    local usedRows = math.min(#lineEntries, #f.rows)
    for i = 1, #f.rows do
        local r = f.rows[i]
        if i <= usedRows then
            r.left:SetText(lineEntries[i][1])
            r.right:SetText(lineEntries[i][2])
            r.left:Show()
            r.right:Show()
        else
            r.left:Hide()
            r.right:Hide()
        end
    end

    local bodyBottom = 68 + (usedRows * 19)
    if adv.alertText then
        if adv.verdict == "BELOW_VENDOR" or adv.verdict == "BELOW_CRAFT" then
            f.alertBg:SetColorTexture(0.42, 0.08, 0.08, 0.85)
            f.alertFS:SetText("|cffff7777" .. adv.alertText .. "|r")
        elseif adv.verdict == "PROFIT" or adv.verdict == "HIGH_MARKET" then
            f.alertBg:SetColorTexture(0.08, 0.30, 0.12, 0.80)
            f.alertFS:SetText("|cff66ff88" .. adv.alertText .. "|r")
        else
            f.alertBg:SetColorTexture(0.26, 0.19, 0.07, 0.80)
            f.alertFS:SetText("|cffffd977" .. adv.alertText .. "|r")
        end
        f.alertBg:Show()
        f.alertFS:Show()
        f:SetHeight(bodyBottom + 48)
    else
        f.alertBg:Hide()
        f.alertFS:Hide()
        f:SetHeight(bodyBottom + 10)
    end

    local wasShown = f:IsShown()
    PositionCardOutsideAH()
    f:Show()
    if not wasShown and WGH.Widgets and WGH.Widgets.RaisePanel then
        WGH.Widgets.RaisePanel(f)
    end
end

function AHSellAdvisor:RefreshNow(forceRepaint)
    if not IsAdvisorEnabled() then
        self:HideCard()
        return
    end
    local itemID, itemLink, stackCount = ReadActiveNativeSellSlot()
    if not itemID then
        dismissedItemID = nil
        self:HideCard()
        return
    end
    if dismissedItemID and itemID == dismissedItemID then
        return
    end
    if dismissedItemID and itemID ~= dismissedItemID then
        dismissedItemID = nil
    end

    local pricing = WGH:GetModule("Pricing")
    local priceVer = (pricing and pricing.dataVersion) or 0
    if not forceRepaint and cardFrame and cardFrame:IsShown()
        and itemID == lastItemID and itemLink == lastItemLink and stackCount == lastStackCount and priceVer == lastPriceVer then
        PositionCardOutsideAH()
        return
    end

    lastItemID = itemID
    lastItemLink = itemLink
    lastStackCount = stackCount
    lastPriceVer = priceVer

    if not WGH.Compat.IsItemCached(itemID) then
        WGH.Compat.RequestLoadItemData(itemID)
    end
    local adv = AHSellAdvisor.EvaluatePostingAdvice(itemID, itemLink, nil, nil)
    if adv then
        RenderAdviceOnCard(adv, stackCount)
    else
        self:HideCard()
    end
end

function AHSellAdvisor:HideCard()
    lastItemID = nil
    lastItemLink = nil
    lastStackCount = 0
    lastPositionSig = ""
    if cardFrame then
        cardFrame:Hide()
    end
end

function AHSellAdvisor:OnEnable()
    WGH.Events:Register("AUCTION_HOUSE_SHOW", self, self.OnAHShow)
    if AuctionHouseFrame and AuctionHouseFrame.IsShown and AuctionHouseFrame:IsShown() then
        self:OnAHShow()
    end
end

function AHSellAdvisor:OnDisable()
    WGH.Events:UnregisterAll(self)
    if watcherFrame then
        watcherFrame:Hide()
    end
    userDraggedCard = false
    dismissedItemID = nil
    self:HideCard()
end

function AHSellAdvisor:OnAHShow()
    local E = WGH.Events
    E:Register("AUCTION_HOUSE_CLOSED", self, self.OnAHClosed)
    E:Register("COMMODITY_SEARCH_RESULTS_UPDATED", self, self.OnSearchResultsUpdated)
    E:Register("ITEM_SEARCH_RESULTS_UPDATED", self, self.OnSearchResultsUpdated)
    E:Register("GET_ITEM_INFO_RECEIVED", self, self.OnItemInfoLoaded)
    E:Register("ITEM_DATA_LOAD_RESULT", self, self.OnItemInfoLoaded)

    if not watcherFrame and CreateFrame then
        watcherFrame = CreateFrame("Frame")
        watcherFrame:SetScript("OnUpdate", function(_, elapsed)
            watcherElapsed = watcherElapsed + (elapsed or 0)
            if watcherElapsed >= POLL_INTERVAL_SEC then
                watcherElapsed = 0
                self:RefreshNow(false)
            end
        end)
    end
    if watcherFrame then
        watcherElapsed = 0
        watcherFrame:Show()
    end
    self:RefreshNow(true)
end

function AHSellAdvisor:OnAHClosed()
    local E = WGH.Events
    E:Unregister("AUCTION_HOUSE_CLOSED", self)
    E:Unregister("COMMODITY_SEARCH_RESULTS_UPDATED", self)
    E:Unregister("ITEM_SEARCH_RESULTS_UPDATED", self)
    E:Unregister("GET_ITEM_INFO_RECEIVED", self)
    E:Unregister("ITEM_DATA_LOAD_RESULT", self)
    if watcherFrame then
        watcherFrame:Hide()
    end
    userDraggedCard = false
    dismissedItemID = nil
    self:HideCard()
end

function AHSellAdvisor:OnSearchResultsUpdated()
    self:RefreshNow(true)
end

function AHSellAdvisor:OnItemInfoLoaded(_, itemID, success)
    if success and lastItemID and itemID == lastItemID then
        self:RefreshNow(true)
    end
end
