local _, ns = ...
local WGH = ns.WGH

local Tooltips = WGH:RegisterModule("Tooltips", {})

local hooked = false
local linesLeft = {}
local linesRight = {}
local gameTooltipLeftLines = nil
local activeShiftTooltip = nil -- Module-local state for taint-free Shift stack/DE updates (never written onto GameTooltip or owner!)
local deCard = nil
local deCardTitle = nil
local deCardRows = {}

local function HideDECard()
    if deCard then
        deCard:Hide()
    end
end

local function EnsureDECard()
    if deCard or not CreateFrame then
        return deCard
    end
    local template = BackdropTemplateMixin and "BackdropTemplate" or nil
    deCard = CreateFrame("Frame", nil, UIParent, template)
    deCard:SetFrameStrata("TOOLTIP")
    deCard:SetFrameLevel(120)
    deCard:EnableMouse(false)
    if deCard.SetBackdrop then
        deCard:SetBackdrop({
            bgFile = "Interface\\Buttons\\WHITE8x8",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            edgeSize = 12,
            insets = { left = 3, right = 3, top = 3, bottom = 3 },
        })
        deCard:SetBackdropColor(0.05, 0.04, 0.07, 0.97)
        deCard:SetBackdropBorderColor(0.68, 0.32, 0.92, 0.95)
    end

    deCardTitle = deCard:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    deCardTitle:SetPoint("TOPLEFT", 10, -8)
    deCardTitle:SetJustifyH("LEFT")

    for i = 1, 4 do
        local yOff = -26 - (i - 1) * 16
        local lfs = deCard:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        lfs:SetPoint("TOPLEFT", 12, yOff)
        lfs:SetJustifyH("LEFT")
        local rfs = deCard:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        rfs:SetPoint("TOPRIGHT", -10, yOff)
        rfs:SetJustifyH("RIGHT")
        deCardRows[i] = { left = lfs, right = rfs }
    end
    deCard:Hide()
    return deCard
end

local function ShowDECard(breakdown, deVal)
    if not breakdown or #breakdown == 0 or not GameTooltip or not GameTooltip:IsShown() then
        HideDECard()
        return
    end
    local card = EnsureDECard()
    if not card then
        return
    end

    deCardTitle:SetText("|cffa335eeDisenchant Roll Odds|r  |cffaaaaaa(Avg: " .. WGH.Utils.FormatMoney(deVal or 0) .. ")|r")

    local count = math.min(#breakdown, 4)
    local maxContentW = (deCardTitle:GetStringWidth() or 220) + 24
    for i = 1, 4 do
        local slot = deCardRows[i]
        local row = (i <= count) and breakdown[i] or nil
        if row then
            slot.left:SetText(string.format("|cffffd100%s|r  |cffcccccc%s|r %s", row.chanceText, row.qtyText, row.coloredName))
            if row.rollAvgWorth and row.rollAvgWorth > 0 then
                local prefix = row.isRange and "|cffaaaaaa~|r" or ""
                slot.right:SetText(prefix .. WGH.Utils.FormatMoney(row.rollAvgWorth))
            else
                slot.right:SetText("|cff777777No AH price|r")
            end
            slot.left:Show()
            slot.right:Show()
            local rowW = (slot.left:GetStringWidth() or 140) + (slot.right:GetStringWidth() or 70) + 32
            if rowW > maxContentW then
                maxContentW = rowW
            end
        else
            slot.left:Hide()
            slot.right:Hide()
        end
    end

    local gtWidth = GameTooltip:GetWidth()
    if (issecretvalue and issecretvalue(gtWidth)) or type(gtWidth) ~= "number" then
        gtWidth = 280
    end
    local cardH = 32 + (count * 16)
    card:SetSize(math.max(280, gtWidth, math.ceil(maxContentW)), cardH)
    card:ClearAllPoints()
    local gtBottom = GameTooltip:GetBottom()
    if not (issecretvalue and issecretvalue(gtBottom)) and type(gtBottom) == "number" and gtBottom < (cardH + 14) then
        card:SetPoint("BOTTOMLEFT", GameTooltip, "TOPLEFT", 0, 2)
    else
        card:SetPoint("TOPLEFT", GameTooltip, "BOTTOMLEFT", 0, -2)
    end
    card:Show()
end

local function SetActiveShiftTooltip(self, st)
    activeShiftTooltip = st
    if not st then
        HideDECard()
    end
    if st and WGH:IsModuleEnabled("Tooltips") then
        WGH.Events:Register("MODIFIER_STATE_CHANGED", self, self.OnModifierChanged)
    else
        WGH.Events:Unregister("MODIFIER_STATE_CHANGED", self)
    end
end

function Tooltips:OnEnable()
    WGH.Events:Register("SKILL_LINES_CHANGED", self, self.OnProfessionChanged)
    WGH.Events:Register("SPELLS_CHANGED", self, self.OnProfessionChanged)
    if hooked then
        return
    end
    hooked = true
    if GameTooltip and GameTooltip.HookScript then
        GameTooltip:HookScript("OnHide", function()
            SetActiveShiftTooltip(self, nil)
        end)
    end
    WGH.Compat.RegisterItemTooltipCallback(function(tooltip, itemID, itemLink, itemGUID)
        if not WGH:IsModuleEnabled("Tooltips") then
            return
        end
        self:OnItemTooltip(tooltip, itemID, itemLink, itemGUID)
    end)
end

function Tooltips:OnProfessionChanged()
    WGH.Compat.InvalidateProfessionCache()
end

function Tooltips:OnDisable()
    activeShiftTooltip = nil
    HideDECard()
    WGH.Events:UnregisterAll(self)
end

local function GetHoveredStackCount(tooltip, itemID, maxStack, itemGUID)
    if not maxStack or maxStack <= 1 then
        return 1
    end
    if (ShoppingTooltip1 and tooltip == ShoppingTooltip1) or (ShoppingTooltip2 and tooltip == ShoppingTooltip2) then
        return 1
    end

    -- 0. Pure C GUID -> ItemLocation path (100% avoids touching tooltip:GetOwner() or ContainerFrameItemButton!)
    if itemGUID and C_Item and C_Item.GetItemLocation and C_Item.GetStackCount then
        local okLoc, loc = pcall(C_Item.GetItemLocation, itemGUID)
        if okLoc and loc then
            local okCnt, cnt = pcall(C_Item.GetStackCount, loc)
            if okCnt and type(cnt) == "number" and not (issecretvalue and issecretvalue(cnt)) and cnt > 0 then
                return math.max(1, math.min(cnt, maxStack))
            end
        end
    end

    if InCombatLockdown and InCombatLockdown() then
        return 1
    end
    if not tooltip or not tooltip.GetOwner then
        return 1
    end
    local owner = tooltip:GetOwner()
    if not owner or (owner.IsForbidden and owner:IsForbidden()) then
        return 1
    end

    -- 1. Modern container button (owner:GetBagID() + owner:GetID())
    if owner.GetBagID and owner.GetID then
        local bagID = owner:GetBagID()
        local slot = owner:GetID()
        if not (issecretvalue and (issecretvalue(bagID) or issecretvalue(slot)))
            and type(bagID) == "number" and type(slot) == "number" and slot > 0 then
            local slotItemID, count = WGH.Compat.GetContainerItemMinimal(bagID, slot)
            if slotItemID == itemID then
                return math.max(1, math.min(count or 1, maxStack))
            end
        end
    end

    -- 2. Classic container button (parent:GetID() + owner:GetID())
    local parent = owner.GetParent and owner:GetParent()
    if parent and not (parent.IsForbidden and parent:IsForbidden()) and parent.GetID and owner.GetID then
        local bagID = parent:GetID()
        local slot = owner:GetID()
        if not (issecretvalue and (issecretvalue(bagID) or issecretvalue(slot)))
            and type(bagID) == "number" and type(slot) == "number" and slot > 0 then
            local slotItemID, count = WGH.Compat.GetContainerItemMinimal(bagID, slot)
            if slotItemID == itemID then
                return math.max(1, math.min(count or 1, maxStack))
            end
        end
    end

    -- 3. Generic button count FontString / property (only if visible, avoiding stale pooled owner.count in Combined Backpack!)
    if owner.Count and owner.Count.GetText then
        if not owner.Count.IsShown or owner.Count:IsShown() then
            local text = owner.Count:GetText()
            if not issecretvalue or not issecretvalue(text) then
                local num = tonumber(text)
                if num and num > 1 then
                    return math.min(num, maxStack)
                end
            end
        end
        return 1
    end
    local rawOwnerCount = owner.count
    if not (issecretvalue and issecretvalue(rawOwnerCount)) and type(rawOwnerCount) == "number" and rawOwnerCount > 1 then
        return math.min(rawOwnerCount, maxStack)
    end

    return 1
end

local function IsTooltipSoulbound(tooltip, bindType)
    if bindType == 1 then
        return true
    end
    if not tooltip or not tooltip.NumLines then
        return false
    end
    local soulboundText = ITEM_SOULBOUND or "Soulbound"
    local numLines = math.min(tooltip:NumLines() or 0, 8)
    if GameTooltip and tooltip == GameTooltip then
        if not gameTooltipLeftLines then
            gameTooltipLeftLines = {}
            for idx = 2, 8 do
                gameTooltipLeftLines[idx] = _G["GameTooltipTextLeft" .. idx]
            end
        end
        for i = 2, numLines do
            local left = gameTooltipLeftLines[i]
            if left and left.GetText then
                local text = left:GetText()
                if (not issecretvalue or not issecretvalue(text)) and text == soulboundText then
                    return true
                end
            end
        end
        return false
    end
    if not tooltip.GetName then
        return false
    end
    local name = tooltip:GetName()
    if not name then
        return false
    end
    for i = 2, numLines do
        local left = _G[name .. "TextLeft" .. i]
        if left and left.GetText then
            local text = left:GetText()
            if (not issecretvalue or not issecretvalue(text)) and text == soulboundText then
                return true
            end
        end
    end
    return false
end

-- Pure helper for sell recommendation (Vendor vs Auction vs Disenchant)
-- Accounts for the 5% Auction House cut, skips Auction for Soulbound/BoP items,
-- and only recommends Disenchant on Soulbound items if the character has Enchanting trained.
function Tooltips:GetSellAdvice(vendorPrice, ahPrice, deVal, quality, bindType, isSoulbound, hasEnchanting)
    vendorPrice = (vendorPrice and vendorPrice > 0) and vendorPrice or 0
    local bound = (bindType == 1) or (isSoulbound == true)
    local isPoor = (quality == 0)

    -- Grey/poor items are always vendor trash
    if isPoor and vendorPrice > 0 then
        return "|cffaaaaaaVendor|r", "VENDOR"
    end

    local ahNet = (not bound and ahPrice and ahPrice > 0) and WGH.Utils.Round(ahPrice * 0.95) or nil
    local canDE = (not bound) or (hasEnchanting == true)
    local deNet = (canDE and deVal and deVal > 0) and WGH.Utils.Round(deVal * 0.95) or nil

    -- If we have neither AH nor DE data, don't guess (except Soulbound/BoP with vendor price)
    if not ahNet and not deNet then
        if bound and vendorPrice > 0 then
            return "|cffaaaaaaVendor|r |cff888888(Soulbound)|r", "VENDOR"
        end
        return nil, nil
    end

    local bestAction = "VENDOR"
    local bestVal = vendorPrice

    if ahNet and ahNet > bestVal then
        bestAction = "AUCTION"
        bestVal = ahNet
    end
    if deNet and deNet > bestVal then
        bestAction = "DISENCHANT"
        bestVal = deNet
    end

    if bestAction == "AUCTION" then
        local gain = bestVal - vendorPrice
        if vendorPrice > 0 then
            return "|cff00ff00Auction|r |cff88ff88(+" .. WGH.Utils.FormatMoney(gain) .. " vs vendor)|r", "AUCTION"
        end
        return "|cff00ff00Auction|r", "AUCTION"
    elseif bestAction == "DISENCHANT" then
        local secondBest = math.max(vendorPrice, ahNet or 0)
        local gain = bestVal - secondBest
        if secondBest > 0 then
            return "|cffa335eeDisenchant|r |cffd899ff(+" .. WGH.Utils.FormatMoney(gain) .. ")|r", "DISENCHANT"
        end
        return "|cffa335eeDisenchant|r", "DISENCHANT"
    else
        if ahNet and ahNet > 0 then
            local saved = vendorPrice - ahNet
            return "|cffffcc00Vendor|r |cffaaaaaa(AH loses " .. WGH.Utils.FormatMoney(saved) .. " after 5% cut)|r", "VENDOR"
        end
        if bound then
            return "|cffffcc00Vendor|r |cff888888(Soulbound)|r", "VENDOR"
        end
        return "|cffffcc00Vendor|r", "VENDOR"
    end
end

-- Single-source item valuation shared between Tooltips and the Gold/Hr Farming Tracker.
-- Decides VENDOR vs AUCTION vs DISENCHANT using the exact 5%-cut GetSellAdvice threshold,
-- and returns Gross AH price when AUCTION wins, vendorPrice when VENDOR wins (including gray junk), or deVal when DISENCHANT wins.
function Tooltips:EvaluateItemWorth(itemID, itemLink, isBoundOverride)
    if not itemID then
        return 0, nil, nil, nil
    end
    local name, resolvedLink, quality, ilvl, _, _, _, maxStack, equipLoc, icon, vendorPrice, classID, subclassID, bindType =
        WGH.Compat.GetItemInfo(itemLink or itemID)
    if name == nil then
        return nil, nil, nil, { uncached = true, itemID = itemID, itemLink = itemLink }
    end

    vendorPrice = (vendorPrice and vendorPrice > 0) and vendorPrice or 0
    local isBound = (isBoundOverride == true) or (bindType == 1)
    local pricing = WGH:GetModule("Pricing")
    local queryLink = itemLink or resolvedLink

    local minBuyout = pricing and pricing:GetMinBuyout(itemID, queryLink) or nil
    local marketVal = pricing and pricing:GetMarketValue(itemID, 14) or nil
    local extPrice, extSrc = nil, nil
    if not minBuyout and not marketVal then
        local extMod = WGH:GetModule("ExternalPrices")
        if extMod then
            extPrice, extSrc = extMod:GetPrice(itemID)
        end
    end
    local refAH = minBuyout or marketVal or extPrice

    local deVal = nil
    if pricing and quality and classID and ilvl then
        local matLookup = pricing.SafeMatPriceLookup or pricing.BestPriceLookup
        deVal = WGH.DisenchantTable:CalculateExpectedValue(quality, classID, ilvl, matLookup, equipLoc, subclassID, itemID)
    end

    local hasEnchanting = WGH.Compat.PlayerHasEnchanting()
    local adviceText, action = self:GetSellAdvice(vendorPrice, refAH, deVal, quality, bindType, isBound, hasEnchanting)

    local unitWorth = 0
    local effectiveAction = action
    if effectiveAction == "AUCTION" then
        unitWorth = refAH or 0
    elseif effectiveAction == "DISENCHANT" then
        unitWorth = deVal or 0
    elseif effectiveAction == "VENDOR" then
        unitWorth = vendorPrice
    elseif vendorPrice > 0 then
        effectiveAction = "VENDOR"
        unitWorth = vendorPrice
    end

    if unitWorth <= 0 then
        effectiveAction = nil
        unitWorth = 0
    end

    return unitWorth, effectiveAction, adviceText, {
        name = name,
        link = resolvedLink or itemLink,
        quality = quality or 1,
        ilvl = ilvl,
        maxStack = maxStack,
        equipLoc = equipLoc,
        icon = icon,
        vendorPrice = vendorPrice,
        classID = classID,
        subclassID = subclassID,
        bindType = bindType,
        isBound = isBound,
        minBuyout = minBuyout,
        marketVal = marketVal,
        extPrice = extPrice,
        extSrc = extSrc,
        refAH = refAH,
        deVal = deVal,
    }
end

-- Hides the Expected DE line on Soulbound/BoP items when the current character does not have Enchanting,
-- while keeping it visible on BoEs (which can be mailed to an Enchanter alt or bought/sold for DE).
function Tooltips:ShouldShowDisenchantLine(cfg, deVal, bindType, isSoulbound, hasEnchanting)
    if not cfg or not cfg.showDisenchantValue or not deVal or deVal <= 0 then
        return false
    end
    local isBound = (isSoulbound == true) or (bindType == 1)
    if isBound and not hasEnchanting then
        return false
    end
    return true
end

local function ResolveBagCleanupCandidateFromGUID(itemGUID)
    local bc = WGH:GetModule("BagCleanup")
    if not (bc and itemGUID and bc.IsCleanupActive and bc:IsCleanupActive()) then
        return nil
    end
    if not (C_Item and C_Item.GetItemLocation) then
        return nil
    end
    local okLoc, loc = pcall(C_Item.GetItemLocation, itemGUID)
    if not okLoc or not loc then
        return nil
    end
    local b, s = loc.bagID, loc.slotIndex
    if (b == nil or s == nil) and type(loc.GetBagAndSlot) == "function" then
        local okBS, gb, gs = pcall(loc.GetBagAndSlot, loc)
        if okBS then
            b, s = gb, gs
        end
    end
    if type(b) == "number" and type(s) == "number"
        and not (issecretvalue and (issecretvalue(b) or issecretvalue(s))) then
        return bc:GetCandidateBySlot(b, s)
    end
    return nil
end

local function PopulateTooltipLines(self, itemID, itemLink, stackCount, shiftHeld, cfg, pricing, isSoulbound, quality, ilvl, equipLoc, vendorPrice, classID, subclassID, bindType, isGameTooltip, cleanupCandidate)
    local showStack = (cfg.showStackPrices ~= false) and shiftHeld and stackCount > 1
    local mult = showStack and stackCount or 1

    local lineCount = 0
    local function addLine(left, right)
        lineCount = lineCount + 1
        linesLeft[lineCount] = left
        linesRight[lineCount] = right
    end

    local _, _, _, eval = self:EvaluateItemWorth(itemID, itemLink, isSoulbound)
    local minBuyout = eval and eval.minBuyout or nil
    local marketVal = eval and eval.marketVal or nil
    local extPrice  = eval and eval.extPrice or nil
    local extSrc    = eval and eval.extSrc or nil
    local deVal     = eval and eval.deVal or nil
    local refAH     = eval and eval.refAH or nil

    if cfg.showMinBuyout and minBuyout then
        local suffix = ""
        if marketVal and marketVal > 0 then
            suffix = " (" .. WGH.Utils.FormatPercent(minBuyout / marketVal) .. ")"
        end
        addLine("|cffffd100AH Min Buyout|r", WGH.Utils.FormatMoney(minBuyout * mult) .. suffix)
    end

    if cfg.showMarketValue then
        if marketVal then
            addLine("|cffffd100AH 14d Market|r", WGH.Utils.FormatMoney(marketVal * mult))
        elseif extPrice then
            addLine("|cffffd100AH Market (" .. tostring(extSrc) .. ")|r", WGH.Utils.FormatMoney(extPrice * mult))
        end
    end

    if cfg.showDayOfWeekHint then
        local factor = pricing:GetDayOfWeekFactor(itemID)
        if factor then
            local diffPct = WGH.Utils.Round((factor - 1) * 100)
            local sign = diffPct >= 0 and "+" or ""
            local color = diffPct >= 5 and "|cff44ff44" or (diffPct <= -5 and "|cffff6666" or "|cffffffff")
            addLine("|cffffd100Today vs Avg|r", string.format("%s%s%d%%|r", color, sign, diffPct))
        end
    end

    -- Neutral AH (Booty Bay / Tanaris / Everlook) — informative only, visually distinct in teal
    if cfg.showNeutralAH ~= false and pricing.GetNeutralMinBuyout then
        local nMin = pricing:GetNeutralMinBuyout(itemID, itemLink)
        local nMkt = pricing:GetNeutralMarketValue(itemID, 14)
        if nMin and nMin > 0 then
            local nNet = WGH.Utils.Round(nMin * 0.85 * mult) -- 15% Neutral AH cut
            addLine(
                "|cff33d6b5Neutral AH Min|r",
                WGH.Utils.FormatMoney(nMin * mult) .. " |cff888888(net " .. WGH.Utils.FormatMoney(nNet) .. ")|r"
            )
        end
        if nMkt and nMkt > 0 and nMkt ~= nMin then
            addLine("|cff33d6b5Neutral AH 14d|r", WGH.Utils.FormatMoney(nMkt * mult))
        end
    end

    local hasEnchanting = WGH.Compat.PlayerHasEnchanting()
    local canShowDE = self:ShouldShowDisenchantLine(cfg, deVal, bindType, isSoulbound, hasEnchanting)
    if canShowDE then
        addLine("|cffa335eeExpected DE (Avg)|r", WGH.Utils.FormatMoney(deVal * mult))
    end

    if cfg.showVendorPrice and vendorPrice and vendorPrice > 0 then
        addLine("|cffc0c0c0Vendor Sell|r", WGH.Utils.FormatMoney(vendorPrice * mult))
    end

    if cfg.showSellAdvice then
        local adviceText = self:GetSellAdvice(
            vendorPrice and (vendorPrice * mult) or nil,
            refAH and (refAH * mult) or nil,
            deVal and (deVal * mult) or nil,
            quality,
            bindType,
            isSoulbound,
            hasEnchanting
        )
        if adviceText then
            addLine("|cffffffffRecommendation|r", adviceText)
        end
    end

    -- Crafting, cross-alt inventory, and personal sale rate lines
    local crafting = WGH:GetModule("Crafting")
    if crafting and crafting.GetCraftCostForItem then
        local craftCost, craftHasBoP, bopTypes, bopCount, bopName = crafting:GetCraftCostForItem(itemID)
        if craftCost ~= nil and (craftCost > 0 or craftHasBoP) then
            local costText
            if craftHasBoP then
                local bopTag = (bopTypes == 1 and bopName)
                    and string.format(" (+%dx %s BoP)", (bopCount or 1) * mult, bopName)
                    or " (+BoP)"
                if craftCost > 0 then
                    costText = WGH.Utils.FormatMoney(craftCost * mult) .. "|cffffaa44" .. bopTag .. "|r"
                else
                    costText = "|cffffaa44BoP Only" .. bopTag .. "|r"
                end
            else
                costText = WGH.Utils.FormatMoney(craftCost * mult)
            end
            addLine("|cffffa94dCraft Cost|r", costText)
        end
    end

    local inventory = WGH:GetModule("Inventory")
    if inventory and inventory.GetTotalCountForTooltip then
        local invSummary = inventory:GetTotalCountForTooltip(itemID)
        if invSummary then
            addLine("|cff7ec8ffOwned (Realm)|r", invSummary)
        end
    end

    local ledger = WGH:GetModule("Ledger")
    if ledger and ledger.GetSaleRateSummary then
        local srText = ledger:GetSaleRateSummary(itemID)
        if srText then
            addLine("|cff88e0a8My Sale Rate|r", srText)
        end
    end

    if cleanupCandidate and cleanupCandidate.rank then
        local rankTag = (cleanupCandidate.rank == 1)
            and "|cffff5533#1 Cheapest Slot|r"
            or ("|cffffcc44#" .. tostring(cleanupCandidate.rank) .. " Cleanup Slot|r")
        addLine(
            "|cffff7744Bag Cleanup|r",
            string.format("%s |cffaaaaaa(%s stack)|r", rankTag, WGH.Utils.FormatMoney(cleanupCandidate.stackWorth or 0))
        )
    end

    if lineCount == 0 then
        return 0, nil
    end

    local headerText = "|cffffd100WoW Goblin Helper|r"
    if showStack then
        headerText = headerText .. " |cffffff00(Stack x" .. stackCount .. ")|r"
    elseif (cfg.showStackPrices ~= false) and stackCount > 1 then
        headerText = headerText .. " |cff888888(Hold Shift for x" .. stackCount .. ")|r"
    elseif canShowDE and isGameTooltip then
        if shiftHeld then
            headerText = headerText .. " |cffd899ff(DE Odds)|r"
        else
            headerText = headerText .. " |cff888888(Hold Shift for DE odds)|r"
        end
    end

    return lineCount, headerText, canShowDE, deVal
end

-- Taint-free Shift stack-price updater: updates ONLY our own FontString text in-place
-- (NEVER calls owner:OnEnter(), GameTooltip:SetBagItem(), or GameTooltip:Show(), preventing ContainerFrameItemButton taint!)
function Tooltips:OnModifierChanged(_, key)
    if issecretvalue and issecretvalue(key) then
        return
    end
    if key ~= "LSHIFT" and key ~= "RSHIFT" then
        return
    end
    if InCombatLockdown and InCombatLockdown() then
        HideDECard()
        return
    end
    local st = activeShiftTooltip
    if not st or not GameTooltip or (GameTooltip.IsForbidden and GameTooltip:IsForbidden()) or not GameTooltip:IsShown() then
        SetActiveShiftTooltip(self, nil)
        return
    end
    local headerFs = _G["GameTooltipTextLeft" .. st.headerIdx]
    if not headerFs or not headerFs.GetText then
        SetActiveShiftTooltip(self, nil)
        return
    end
    local curHeader = headerFs:GetText()
    if (issecretvalue and issecretvalue(curHeader))
        or type(curHeader) ~= "string"
        or not string.find(curHeader, "|cffffd100WoW Goblin Helper|r", 1, true) then
        SetActiveShiftTooltip(self, nil)
        return
    end

    local settings = WGH.Database:GetSettings()
    local cfg = settings and settings.tooltips
    local pricing = WGH:GetModule("Pricing")
    if not cfg or not pricing then
        return
    end

    local shiftHeld = IsShiftKeyDown and IsShiftKeyDown() or false
    local newCount, newHeader = PopulateTooltipLines(
        self, st.itemID, st.itemLink, st.stackCount, shiftHeld, cfg, pricing, st.isSoulbound,
        st.quality, st.ilvl, st.equipLoc, st.vendorPrice, st.classID, st.subclassID, st.bindType, true, st.cleanupCandidate
    )
    if newCount ~= st.lineCount or not newHeader then
        return
    end

    headerFs:SetText(newHeader)
    for i = 1, newCount do
        local rowIdx = st.firstRowIdx + i - 1
        local rightFs = _G["GameTooltipTextRight" .. rowIdx]
        if rightFs and rightFs.SetText then
            rightFs:SetText(linesRight[i])
        end
    end
    if st.deBreakdown then
        if shiftHeld then
            ShowDECard(st.deBreakdown, st.deVal)
        else
            HideDECard()
        end
    end
end

function Tooltips:OnItemTooltip(tooltip, itemID, itemLink, itemGUID)
    if not tooltip or not itemID or (tooltip.IsForbidden and tooltip:IsForbidden()) then
        return
    end
    if GameTooltip and tooltip == GameTooltip then
        SetActiveShiftTooltip(self, nil)
    end
    local settings = WGH.Database:GetSettings()
    if not settings or not settings.tooltips then
        return
    end
    local cfg = settings.tooltips
    local pricing = WGH:GetModule("Pricing")
    if not pricing then
        return
    end

    local _, _, quality, ilvl, _, _, _, maxStack, equipLoc, _, vendorPrice, classID, subclassID, bindType =
        WGH.Compat.GetItemInfo(itemLink or itemID)

    local isGameTooltip = (GameTooltip and tooltip == GameTooltip) and true or false
    local isStackable = (maxStack and maxStack > 1)
        and classID ~= 1 and classID ~= 2 and classID ~= 4 and classID ~= 9 and classID ~= 11
    local stackCount = isStackable and GetHoveredStackCount(tooltip, itemID, maxStack, itemGUID) or 1
    local shiftHeld = IsShiftKeyDown and IsShiftKeyDown() or false
    local isSoulbound = (cfg.showSellAdvice or cfg.showDisenchantValue) and IsTooltipSoulbound(tooltip, bindType) or false
    local cleanupCandidate = isGameTooltip and ResolveBagCleanupCandidateFromGUID(itemGUID) or nil

    local lineCount, headerText, canShowDE, deVal = PopulateTooltipLines(
        self, itemID, itemLink, stackCount, shiftHeld, cfg, pricing, isSoulbound,
        quality, ilvl, equipLoc, vendorPrice, classID, subclassID, bindType, isGameTooltip, cleanupCandidate
    )
    if lineCount == 0 or not headerText then
        return
    end

    local preLines = tooltip.NumLines and (tooltip:NumLines() or 0) or 0
    tooltip:AddLine(" ")
    tooltip:AddLine(headerText)
    for i = 1, lineCount do
        tooltip:AddDoubleLine("  " .. linesLeft[i], linesRight[i], 0.85, 0.85, 0.85, 1, 1, 1)
    end

    if isGameTooltip and preLines > 0 then
        local wantStackShift = (cfg.showStackPrices ~= false) and stackCount > 1
        local deBreakdown = nil
        if canShowDE and quality and classID and ilvl then
            local matLookup = pricing.SafeMatPriceLookup or pricing.BestPriceLookup
            deBreakdown = WGH.DisenchantTable:GetBreakdown(quality, classID, ilvl, matLookup, equipLoc, subclassID, itemID)
        end
        if wantStackShift or (deBreakdown and #deBreakdown > 0) then
            SetActiveShiftTooltip(self, {
                itemID = itemID,
                itemLink = itemLink,
                stackCount = stackCount,
                isSoulbound = isSoulbound,
                quality = quality,
                ilvl = ilvl,
                equipLoc = equipLoc,
                vendorPrice = vendorPrice,
                classID = classID,
                subclassID = subclassID,
                bindType = bindType,
                headerIdx = preLines + 2,
                firstRowIdx = preLines + 3,
                lineCount = lineCount,
                deBreakdown = deBreakdown,
                deVal = deVal,
                cleanupCandidate = cleanupCandidate,
            })
            if deBreakdown and shiftHeld then
                ShowDECard(deBreakdown, deVal)
            end
        end
    end
end
