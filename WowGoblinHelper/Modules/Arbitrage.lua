local _, ns = ...
local WGH = ns.WGH

local Arbitrage = WGH:RegisterModule("Arbitrage", {})

local lastDeals = {}
local cachedResellDeals = nil
local cachedResellUnverified = nil
local cachedResellVersion = -1
local cachedResellIsNeutral = nil
local cachedResellBartering = nil

local cachedNeutralDeals = nil
local cachedNeutralUnverified = nil
local cachedNeutralVersion = -1
local cachedNeutralContext = nil

local MAX_SESSION_SCAN_AGE_SEC = 14400  -- 4 hours session window for Faction AH scan data
local MAX_FALLBACK_AGE_SEC = 7200       -- 2 hours fallback freshness window
local MAX_NEUTRAL_DEAL_AGE_SEC = 43200  -- 12 hours freshness window for Neutral AH scans (Booty Bay / Tanaris / Everlook)
local FACTION_MIN_FRESH_SEC = 48 * 3600
local MIN_RESELL_UNIT_COPPER = 15       -- >= 15c/unit (+3s per 20-stack) after AH cut & deposit
local MIN_RESELL_ROI = 0.15             -- >= 15% return over NPC purchase price
local MIN_NEUTRAL_UNIT_COPPER = 200     -- >= 2s minimum unit profit on cross-AH transport

local function SortDeals(list)
    table.sort(list, function(a, b)
        if a.estProfit ~= b.estProfit then
            return a.estProfit > b.estProfit
        end
        return (a.roi or 0) > (b.roi or 0)
    end)
end

local function SortUnverified(list)
    table.sort(list, function(a, b)
        local ta = a.priorityTier or 1
        local tb = b.priorityTier or 1
        if ta ~= tb then
            return ta > tb
        end
        return (a.estProfit or 0) > (b.estProfit or 0)
    end)
end

-- Fast commodity & metadata lookup (requests async client item data on cache miss without blocking)
local function InspectItemFast(itemID)
    local classID, subClassID = WGH.Compat.GetItemClassIDInstant(itemID)
    local name, _, quality, ilvl, _, _, _, maxStack, _, _, vendorPrice, cID, scID =
        WGH.Compat.GetItemInfoCached(itemID)
    if quality == nil and maxStack == nil and vendorPrice == nil then
        WGH.Compat.RequestLoadItemData(itemID)
    end
    classID = cID or classID
    subClassID = scID or subClassID
    local isComm = WGH.Compat.IsItemCommodity(classID, maxStack, subClassID)
    if isComm == nil and maxStack ~= nil then
        isComm = (maxStack > 1)
    end
    return isComm, name, quality, ilvl, vendorPrice, classID
end

local function BuildVerifyItemKey(itemID, meta, classID, ilvl)
    local src = meta and (meta.baseKey or meta.browseKey) or nil
    if src and src.itemID then
        if (classID == 2 or classID == 4) and (not src.itemLevel or src.itemLevel <= 0) then
            if ilvl and ilvl > 0 then
                return {
                    itemID = itemID,
                    itemLevel = ilvl,
                    itemSuffix = src.itemSuffix or 0,
                    battlePetSpeciesID = src.battlePetSpeciesID or 0,
                }
            end
            return nil
        end
        return src
    end
    if classID == 2 or classID == 4 then
        if ilvl and ilvl > 0 then
            return { itemID = itemID, itemLevel = ilvl, itemSuffix = 0, battlePetSpeciesID = 0 }
        end
        return nil
    end
    return { itemID = itemID, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 }
end

local function IsEntryBaseVerified(entry, isComm)
    if isComm == true then
        return true
    end
    if not entry then
        return false
    end
    if entry.baseVerified == true then
        return true
    end
    return not entry.unverified
end

function Arbitrage:CountHistoryDays(entry, maxAgeDays, refTimestamp)
    if not entry or not entry.daily then
        return 0
    end
    local minDayKey = nil
    if maxAgeDays then
        minDayKey = WGH.Utils.GetDayKey(refTimestamp or time()) - maxAgeDays + 1
    end
    local n = 0
    for dk in pairs(entry.daily) do
        if not minDayKey or dk >= minDayKey then
            n = n + 1
        end
    end
    return n
end

function Arbitrage:InvalidateCache()
    cachedResellVersion = -1
    cachedNeutralVersion = -1
end

function Arbitrage.MatchesCategoryFilter(classID, itemID, categoryFilter)
    if not categoryFilter or categoryFilter == "ALL" then
        return true
    end
    local cID = classID
    if cID == nil and itemID and WGH.Compat then
        cID = WGH.Compat.GetItemClassIDInstant and WGH.Compat.GetItemClassIDInstant(itemID) or nil
        if cID == nil and WGH.Compat.GetItemInfoCached then
            local _, _, _, _, _, _, _, _, _, _, _, cachedCID = WGH.Compat.GetItemInfoCached(itemID)
            cID = cachedCID
        end
    end
    if categoryFilter == "TRADE_GOODS" then
        return cID == 7
    elseif categoryFilter == "MATS_CONSUMES" then
        return cID == 7 or cID == 0
    elseif categoryFilter == "RECIPES" then
        return cID == 9
    end
    return true
end

--------------------------------------------------------------------------------
-- PURE CONCRETE DEAL EVALUATORS (NPC -> AH & Neutral -> Faction)
--------------------------------------------------------------------------------
-- 1. NPC -> AH: Unlimited NPC supplies, training books, manuals & vendor recipes
-- Compares Bartering-adjusted `npcBuyPrice` against live `ahMinBuyout` (1c undercut, AH cut, Forever 1c-min deposit)
function Arbitrage:EvaluateVendorResell(itemID, npcBuyPrice, ahMinBuyout, vendorSellback, isNeutral, totalQty)
    if not itemID or not npcBuyPrice or npcBuyPrice <= 0 or not ahMinBuyout or ahMinBuyout <= npcBuyPrice then
        return nil
    end
    totalQty = (totalQty and totalQty > 0) and totalQty or 1

    -- Ignore obvious 1-item gold-transfer / troll listings (e.g. 1x Empty Vial listed for 50g)
    if totalQty <= 2 and ahMinBuyout > math.max(npcBuyPrice * 30, 100000) then
        return nil
    end

    local sellPrice = math.max(1, ahMinBuyout - 1)
    local netKeep = isNeutral and 0.85 or 0.95
    local estVendorSell = (vendorSellback and vendorSellback > 0) and vendorSellback or math.max(1, math.floor(npcBuyPrice * 0.25))
    local unitDeposit = WGH.Compat.EstimateDeposit(estVendorSell, 1, 1)
    local ahNet = WGH.Utils.Round(sellPrice * netKeep) - unitDeposit
    local profit = ahNet - npcBuyPrice
    local roi = profit / math.max(1, npcBuyPrice)

    if profit < MIN_RESELL_UNIT_COPPER or roi < MIN_RESELL_ROI then
        return nil
    end

    return {
        itemID = itemID,
        dealType = "VENDOR_RESELL",
        unitPrice = npcBuyPrice,
        refValue = sellPrice,
        estProfit = profit,
        totalProfit = profit * totalQty,
        roi = roi,
        quantity = totalQty,
    }
end

-- 2. Neutral -> Faction: Strictly one-way Buy Neutral AH -> Sell Faction AH (5% cut)
-- Works immediately on Day 1 whenever both AHs have verified live buyouts; sold-out Faction fallback requires >=2d history
function Arbitrage:EvaluateNeutralToFaction(itemID, neutralBuyPrice, factionLiveBuyout, factionMarket, quantity, factionHistoryDays)
    if not itemID or not neutralBuyPrice or neutralBuyPrice <= 0 then
        return nil
    end
    quantity = (quantity and quantity > 0) and quantity or 1
    factionHistoryDays = factionHistoryDays or 0

    local factionRef = nil
    if factionLiveBuyout and factionLiveBuyout > 0 then
        if factionMarket and factionMarket > 0 and factionHistoryDays >= 2 then
            -- Cap extreme single-day Faction spikes while allowing normal market movement
            factionRef = math.min(factionLiveBuyout, WGH.Utils.Round(factionMarket * 1.5))
        else
            factionRef = factionLiveBuyout
        end
    elseif factionMarket and factionMarket > 0 and factionHistoryDays >= 2 then
        factionRef = factionMarket
    end

    if not factionRef or factionRef <= 0 then
        return nil
    end

    local factionNet = WGH.Utils.Round(factionRef * 0.95)
    local profit = factionNet - neutralBuyPrice
    if profit < MIN_NEUTRAL_UNIT_COPPER then
        return nil
    end

    return {
        itemID = itemID,
        dealType = "NEUTRAL",
        unitPrice = neutralBuyPrice,
        refValue = factionRef,
        estProfit = profit,
        totalProfit = profit * quantity,
        roi = profit / math.max(1, neutralBuyPrice),
        quantity = quantity,
    }
end

--------------------------------------------------------------------------------
-- O(K) DIRECT CATALOG & NEUTRAL SCANNERS (< 0.2ms — Zero 27k-Item Loops!)
--------------------------------------------------------------------------------
function Arbitrage:ScanVendorResellDeals(forceRefresh)
    local pricing = WGH:GetModule("Pricing")
    local crafting = WGH:GetModule("Crafting")
    if not pricing or not crafting or not crafting.GetAllVendorSupplies then
        return {}
    end
    local isNeutralContext = pricing:IsAtNeutralAH()
    local activeDB = pricing:GetActivePriceDB()
    if not activeDB or not activeDB.prices then
        return {}
    end

    local barteringRank = (WGH.Compat and WGH.Compat.GetBarteringRank and WGH.Compat.GetBarteringRank()) or 0
    local ver = pricing.dataVersion or 0

    if forceRefresh
        or not cachedResellDeals
        or cachedResellVersion ~= ver
        or cachedResellIsNeutral ~= isNeutralContext
        or cachedResellBartering ~= barteringRank then

        local deals = {}
        local unverified = {}
        local prices = activeDB.prices
        local now = time()
        local lastScan = math.max(activeDB.lastFullScan or 0, activeDB.lastQuickScan or 0)
        local freshnessCutoff
        if lastScan > 0 and (now - lastScan) <= MAX_SESSION_SCAN_AGE_SEC then
            freshnessCutoff = math.min(lastScan - 300, now - MAX_FALLBACK_AGE_SEC)
        else
            freshnessCutoff = now - MAX_FALLBACK_AGE_SEC
        end

        local supplies = crafting:GetAllVendorSupplies()

        -- Direct O(K) lookup over the unlimited NPC supply/book/recipe/pet catalog!
        for itemID in pairs(supplies) do
            local npcBuyPrice = crafting:GetVendorReagentPrice(itemID)
            local entry = npcBuyPrice and prices[itemID] or nil
            if entry and (entry.lastSeen or 0) >= freshnessCutoff then
                local ahPrice = entry.basePrice or entry.minBuyout
                if ahPrice and ahPrice > 0 then
                    local isComm, name, _, ilvl, vp, classID = InspectItemFast(itemID)
                    if isComm == true and entry.unverified then
                        entry.unverified = nil
                    end

                    if IsEntryBaseVerified(entry, isComm) then
                        if ahPrice > npcBuyPrice then
                            local deal = self:EvaluateVendorResell(
                                itemID, npcBuyPrice, ahPrice, vp, isNeutralContext, entry.quantity or 1
                            )
                            if deal then
                                deal.name = name
                                deal.classID = classID
                                deals[#deals + 1] = deal
                            end
                        end
                    else
                        -- Non-commodity (recipe, book, manual, pet, tool) whose buyout is NOT yet verified:
                        -- Queue even when `ahPrice <= npcBuyPrice` because `GetBrowseResults().minPrice` is `min(bid, buyout)`,
                        -- so a single low starting bid (e.g. 25s bid / 4g buyout) would otherwise hide profitable buyouts!
                        local deal = (ahPrice > npcBuyPrice) and self:EvaluateVendorResell(
                            itemID, npcBuyPrice, ahPrice, vp, isNeutralContext, entry.quantity or 1
                        ) or nil
                        if deal or isComm ~= true then
                            local meta = pricing:GetSessionMeta(itemID, activeDB, true)
                            local unvAt = meta and meta.unverifiableScanAt or nil
                            local verifyKey = BuildVerifyItemKey(itemID, meta, classID, ilvl)
                            if verifyKey and unvAt ~= (entry.lastSeen or -1) then
                                unverified[#unverified + 1] = {
                                    priceEntry = entry,
                                    sessionMeta = meta,
                                    itemID = itemID,
                                    classID = classID,
                                    itemKey = verifyKey,
                                    estProfit = deal and deal.estProfit or npcBuyPrice,
                                    unitPrice = npcBuyPrice,
                                    priorityTier = deal and 3 or 1,
                                }
                            end
                        end
                    end
                end
            end
        end

        SortDeals(deals)
        SortUnverified(unverified)

        cachedResellDeals = deals
        cachedResellUnverified = unverified
        cachedResellVersion = ver
        cachedResellIsNeutral = isNeutralContext
        cachedResellBartering = barteringRank
    end

    return cachedResellDeals
end

function Arbitrage:ScanNeutralToFactionDeals(forceRefresh)
    local neutralDB = WGH.Database:GetNeutralDB()
    local realmDB = WGH.Database:GetRealmDB()
    local pricing = WGH:GetModule("Pricing")
    if not neutralDB or not neutralDB.prices or not realmDB or not realmDB.prices then
        return {}
    end

    local isAtNeutral = pricing and pricing:IsAtNeutralAH() or false
    local ver = pricing and pricing.dataVersion or 0

    if forceRefresh or not cachedNeutralDeals or cachedNeutralVersion ~= ver or cachedNeutralContext ~= isAtNeutral then
        local deals = {}
        local unverified = {}
        local now = time()

        local lastNeutralScan = math.max(neutralDB.lastFullScan or 0, neutralDB.lastQuickScan or 0)
        local neutralCutoff
        if lastNeutralScan > 0 and (now - lastNeutralScan) <= MAX_NEUTRAL_DEAL_AGE_SEC then
            neutralCutoff = math.min(lastNeutralScan - 300, now - MAX_FALLBACK_AGE_SEC)
        else
            neutralCutoff = now - MAX_NEUTRAL_DEAL_AGE_SEC
        end

        local nPrices = neutralDB.prices
        local fPrices = realmDB.prices

        for itemID, nEntry in pairs(nPrices) do
            if type(nEntry) == "table" and (nEntry.lastSeen or 0) >= neutralCutoff then
                -- Focus Neutral -> Faction strictly on clean base items (commodities, mats, recipes, bags, pets, non-suffixed BoEs),
                -- skipping random-enchant suffix-only greens ("of the Boar") that have no reliable cross-AH match!
                local nMeta = pricing and pricing:GetSessionMeta(itemID, neutralDB, false) or nil
                local nSuffixes = nMeta and nMeta.suffixes or nil
                local hasOnlyRandomSuffixes = (nEntry.basePrice == nil)
                    and (type(nSuffixes) == "table" and next(nSuffixes) ~= nil)
                local nPrice = (not hasOnlyRandomSuffixes) and (nEntry.basePrice or nEntry.minBuyout) or nil

                if nPrice and nPrice > 0 then
                    local isComm, name, quality, ilvl, _, classID = InspectItemFast(itemID)
                    if isComm == true and nEntry.unverified then
                        nEntry.unverified = nil
                    end

                    if quality ~= 0 then
                        local fEntry = fPrices[itemID]
                        local fHistDays = fEntry and self:CountHistoryDays(fEntry, 14, now) or 0
                        local factionMkt = (fEntry and fEntry.marketValue and fEntry.marketValue > 0) and fEntry.marketValue or nil

                        local factionLiveBuyout = nil
                        local needFactionVerify = false
                        if fEntry and (fEntry.lastSeen or 0) >= (now - FACTION_MIN_FRESH_SEC) then
                            local fBasePrice = fEntry.basePrice or fEntry.minBuyout
                            if fBasePrice and fBasePrice > 0 then
                                if isComm == true and fEntry.unverified then
                                    fEntry.unverified = nil
                                end
                                if IsEntryBaseVerified(fEntry, isComm) then
                                    factionLiveBuyout = fBasePrice
                                else
                                    needFactionVerify = true
                                end
                            end
                        end

                        if needFactionVerify and not isAtNeutral then
                            local fMeta = pricing and pricing:GetSessionMeta(itemID, realmDB, true) or nil
                            local fUnvAt = fMeta and fMeta.unverifiableScanAt or nil
                            if fUnvAt ~= (fEntry.lastSeen or -1) then
                                local estRef = factionMkt or (fEntry.basePrice or fEntry.minBuyout) or 0
                                local estGain = WGH.Utils.Round(estRef * 0.95) - nPrice
                                local lowBidMasked = (isComm ~= true) and ((fEntry.basePrice or fEntry.minBuyout or 0) <= nPrice)
                                if estGain >= MIN_NEUTRAL_UNIT_COPPER or lowBidMasked then
                                    local fVerifyKey = BuildVerifyItemKey(itemID, fMeta, classID, ilvl)
                                    if fVerifyKey then
                                        unverified[#unverified + 1] = {
                                            priceEntry = fEntry,
                                            sessionMeta = fMeta,
                                            itemID = itemID,
                                            classID = classID,
                                            itemKey = fVerifyKey,
                                            estProfit = (estGain >= MIN_NEUTRAL_UNIT_COPPER) and estGain or nPrice,
                                            unitPrice = nPrice,
                                            priorityTier = (estGain >= MIN_NEUTRAL_UNIT_COPPER) and 2 or 1,
                                        }
                                    end
                                end
                            end
                        end

                        local deal = self:EvaluateNeutralToFaction(
                            itemID, nPrice, factionLiveBuyout, factionMkt, nEntry.quantity or 1, fHistDays
                        )
                        if deal then
                            deal.name = name
                            deal.classID = classID
                            if IsEntryBaseVerified(nEntry, isComm) then
                                deals[#deals + 1] = deal
                            elseif isAtNeutral then
                                nMeta = pricing and pricing:GetSessionMeta(itemID, neutralDB, true) or nil
                                local nUnvAt = nMeta and nMeta.unverifiableScanAt or nil
                                local nVerifyKey = BuildVerifyItemKey(itemID, nMeta, classID, ilvl)
                                if nVerifyKey and nUnvAt ~= (nEntry.lastSeen or -1) then
                                    unverified[#unverified + 1] = {
                                        priceEntry = nEntry,
                                        sessionMeta = nMeta,
                                        itemID = itemID,
                                        classID = classID,
                                        itemKey = nVerifyKey,
                                        estProfit = deal.estProfit,
                                        unitPrice = nPrice,
                                        priorityTier = 2,
                                    }
                                end
                            else
                                deal.unverifiedNeutral = true
                                deals[#deals + 1] = deal
                            end
                        end
                    end
                end
            end
        end

        SortDeals(deals)
        SortUnverified(unverified)

        cachedNeutralDeals = deals
        cachedNeutralUnverified = unverified
        cachedNeutralVersion = ver
        cachedNeutralContext = isAtNeutral
    end

    return cachedNeutralDeals
end

function Arbitrage:ScanRecordedDeals(filterType, forceRefresh)
    filterType = filterType or "ALL"
    if filterType == "VENDOR_RESELL" then
        lastDeals = self:ScanVendorResellDeals(forceRefresh)
        return lastDeals
    elseif filterType == "NEUTRAL" then
        lastDeals = self:ScanNeutralToFactionDeals(forceRefresh)
        return lastDeals
    end

    local resellDeals = self:ScanVendorResellDeals(forceRefresh)
    local neutralDeals = self:ScanNeutralToFactionDeals(forceRefresh)
    if #neutralDeals == 0 then
        lastDeals = resellDeals
        return lastDeals
    elseif #resellDeals == 0 then
        lastDeals = neutralDeals
        return lastDeals
    end

    local merged = {}
    for i = 1, #resellDeals do
        merged[#merged + 1] = resellDeals[i]
    end
    for i = 1, #neutralDeals do
        merged[#merged + 1] = neutralDeals[i]
    end
    SortDeals(merged)
    lastDeals = merged
    return lastDeals
end

function Arbitrage:GetLastDeals()
    return lastDeals
end

local function IsBetterCandidate(cand, bestCand)
    if not bestCand then
        return true
    end
    local candTier = cand.priorityTier or 1
    local bestTier = bestCand.priorityTier or 1
    if candTier ~= bestTier then
        return candTier > bestTier
    end
    return (cand.estProfit or 0) > (bestCand.estProfit or 0)
end

-- Pull-based selector: picks the highest-priority unverified non-commodity recipe/book/BoE (typically 0..12 items -> <1s total!)
function Arbitrage:GetNextUnverifiedCandidate(filterType, categoryFilter)
    filterType = filterType or "ALL"
    self:ScanRecordedDeals(filterType, false)

    local pools = {}
    if filterType == "VENDOR_RESELL" then
        pools[1] = cachedResellUnverified or {}
    elseif filterType == "NEUTRAL" then
        pools[1] = cachedNeutralUnverified or {}
    else
        pools[1] = cachedResellUnverified or {}
        pools[2] = cachedNeutralUnverified or {}
    end

    local bestCand = nil
    local remaining = 0
    local seenEntry = {}

    for _, pool in ipairs(pools) do
        for _, cand in ipairs(pool) do
            if Arbitrage.MatchesCategoryFilter(cand.classID, cand.itemID, categoryFilter) then
                local e = cand.priceEntry
                local m = cand.sessionMeta
                local unvAt = m and m.unverifiableScanAt or nil
                if e and e.unverified and e.baseVerified ~= true and unvAt ~= (e.lastSeen or -1) then
                    if not seenEntry[e] then
                        seenEntry[e] = true
                        remaining = remaining + 1
                    end
                    if IsBetterCandidate(cand, bestCand) then
                        bestCand = cand
                    end
                end
            end
        end
    end

    return bestCand, remaining
end
