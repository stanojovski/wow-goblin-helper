local _, ns = ...
local WGH = ns.WGH

local Pricing = WGH:RegisterModule("Pricing", {})

local state = {
    ahOpen = false,
    isNeutralAH = false,
    browseScanActive = false,
    scanToken = 0,
    sessionMetaByDB = setmetatable({}, { __mode = "k" }), -- Session-only transient ItemKeys & suffix maps (never written to SavedVariables!)
}
Pricing._state = state

local progressCallback = nil
local samplesScratch = {}

Pricing.dataVersion = 0
Pricing.BestPriceLookup = function(itemID)
    return Pricing:GetBestPrice(itemID)
end
Pricing.SafeMatPriceLookup = function(itemID)
    return Pricing:GetSafeCommodityPrice(itemID)
end

-- In-place ItemKey updater: mutates `dstKey` when present, avoiding ~8,000+ table allocations per Full AH Scan!
local function UpdateItemKey(dstKey, srcKey, fallbackItemID)
    if not srcKey then
        return nil
    end
    local id = srcKey.itemID or fallbackItemID
    local ilvl = srcKey.itemLevel or 0
    local suf = srcKey.itemSuffix or 0
    local pet = srcKey.battlePetSpeciesID or 0
    if dstKey then
        dstKey.itemID = id
        dstKey.itemLevel = ilvl
        dstKey.itemSuffix = suf
        dstKey.battlePetSpeciesID = pet
        return dstKey
    end
    return {
        itemID = id,
        itemLevel = ilvl,
        itemSuffix = suf,
        battlePetSpeciesID = pet,
    }
end
Pricing.UpdateItemKey = UpdateItemKey

function Pricing:GetSessionMeta(itemID, targetDB, create)
    local db = targetDB or self:GetActivePriceDB()
    if not db or not itemID then
        return nil
    end
    local map = state.sessionMetaByDB[db]
    if not map then
        if not create then
            return nil
        end
        map = {}
        state.sessionMetaByDB[db] = map
    end
    local meta = map[itemID]
    if not meta and create then
        meta = {}
        map[itemID] = meta
    end
    return meta
end

-- Reconciles minBuyout & unverified state across base + random-suffix listings ("of the Boar" vs "of Spirit").
-- Promotes any cheaper unverified suffix to meta.browseKey in-memory so Stage-2 verifies it next!
local function ReconcileSuffixMin(entry, meta, timestamp, priorVerifiedMin)
    local bestVerified = priorVerifiedMin
    if entry.baseVerified and entry.basePrice and entry.basePrice > 0 then
        if not bestVerified or entry.basePrice < bestVerified then
            bestVerified = entry.basePrice
        end
    end
    local suffixes = meta and meta.suffixes
    local suffixVerified = meta and meta.suffixVerified
    if suffixes and suffixVerified then
        for sID, sp in pairs(suffixes) do
            if sp and sp > 0 and suffixVerified[sID] then
                if not bestVerified or sp < bestVerified then
                    bestVerified = sp
                end
            end
        end
    end

    local bestUnverified = nil
    local bestUnverifiedKey = nil
    if entry.basePrice and entry.basePrice > 0 and not entry.baseVerified and meta and meta.baseKey then
        bestUnverified = entry.basePrice
        bestUnverifiedKey = meta.baseKey
    end
    if suffixes then
        local suffixKeys = meta and meta.suffixKeys
        for sID, sp in pairs(suffixes) do
            local isVer = suffixVerified and suffixVerified[sID]
            local sKey = suffixKeys and suffixKeys[sID]
            if sp and sp > 0 and (not isVer) and sKey then
                if not bestUnverified or sp < bestUnverified then
                    bestUnverified = sp
                    bestUnverifiedKey = sKey
                end
            end
        end
    end

    if bestUnverified and (not bestVerified or bestUnverified < bestVerified) then
        entry.minBuyout = bestUnverified
        if meta and bestUnverifiedKey then
            meta.browseKey = UpdateItemKey(meta.browseKey, bestUnverifiedKey, bestUnverifiedKey.itemID)
        end
        entry.unverified = true
        entry.verifiedAt = nil
    elseif bestVerified then
        entry.minBuyout = bestVerified
        entry.unverified = nil
        entry.verifiedAt = timestamp
    else
        entry.minBuyout = nil
        entry.unverified = nil
        entry.verifiedAt = timestamp
        entry.quantity = 0
    end
end

function Pricing:OnInit()
    WGH:RegisterSlashHandler("stats", function()
        local now = time()
        local count, lastScan = self:GetStats()
        local ago = (lastScan and lastScan > 0) and WGH.Utils.FormatAge(now - lastScan) or "never"
        local syncSummary = "none yet"
        local priceSync = WGH:GetModule("PriceSync")
        if priceSync and priceSync.GetLastSyncInfo then
            local fAt, fBy, fCnt = priceSync:GetLastSyncInfo(false)
            local nAt, nBy, nCnt = priceSync:GetLastSyncInfo(true)
            local parts = {}
            if fAt and fAt > 0 then
                parts[#parts + 1] = string.format(
                    "Faction %s (%s, %d items)",
                    WGH.Utils.FormatAge(now - fAt),
                    tostring(fBy or "peer"),
                    fCnt or 0
                )
            end
            if nAt and nAt > 0 then
                parts[#parts + 1] = string.format(
                    "Neutral %s (%s, %d items)",
                    WGH.Utils.FormatAge(now - nAt),
                    tostring(nBy or "peer"),
                    nCnt or 0
                )
            end
            if #parts > 0 then
                syncSummary = table.concat(parts, ", ")
            end
        end
        local rawKey = tostring(WGH.realmKey or "")
        local rPart, fPart = rawKey:match("^(.-)%-(.+)$")
        local displayRealm
        if fPart then
            local cleanRealm = (rPart and rPart ~= "" and rPart ~= "UnknownRealm") and rPart or "Forever"
            displayRealm = cleanRealm .. " - " .. fPart
        else
            displayRealm = (rawKey ~= "") and rawKey or "Forever"
        end
        WGH:Print(string.format(
            "Realm [%s]: %d items tracked | Last full scan: %s | Friend sync: %s.",
            displayRealm,
            count,
            ago,
            syncSummary
        ))
    end, "Show Pricing database & Goblin Network sync statistics")
end

local function RegisterPricingSessionEvents(self)
    local E = WGH.Events
    E:Register("AUCTION_HOUSE_CLOSED", self, self.OnAHClosed)
    E:Register("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", self, self.OnBrowseResultsUpdated)
    E:Register("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", self, self.OnBrowseResultsAdded)
    E:Register("COMMODITY_SEARCH_RESULTS_UPDATED", self, self.OnCommodityResults)
    E:Register("ITEM_SEARCH_RESULTS_UPDATED", self, self.OnItemSearchResults)
    E:Register("AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED", self, self.OnThrottleDropped)
    E:Register("AUCTION_HOUSE_THROTTLED_SYSTEM_READY", self, self.OnThrottleSystemReady)
end

local function UnregisterPricingSessionEvents(self)
    local E = WGH.Events
    E:Unregister("AUCTION_HOUSE_CLOSED", self)
    E:Unregister("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", self)
    E:Unregister("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", self)
    E:Unregister("COMMODITY_SEARCH_RESULTS_UPDATED", self)
    E:Unregister("ITEM_SEARCH_RESULTS_UPDATED", self)
    E:Unregister("AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED", self)
    E:Unregister("AUCTION_HOUSE_THROTTLED_SYSTEM_READY", self)
end

function Pricing:OnEnable()
    WGH.Events:Register("AUCTION_HOUSE_SHOW", self, self.OnAHShow)
    if AuctionHouseFrame and AuctionHouseFrame.IsShown and AuctionHouseFrame:IsShown() then
        self:OnAHShow()
    end
end

function Pricing:OnDisable()
    WGH.Events:UnregisterAll(self)
end

function Pricing:OnAHShow()
    RegisterPricingSessionEvents(self)
    state.ahOpen = true
    state.isNeutralAH = WGH.Compat.IsAtNeutralAH()
end

function Pricing:SetProgressCallback(fn)
    progressCallback = fn
end

function Pricing:NotifyProgress(isScanning, mode, text)
    if progressCallback then
        pcall(progressCallback, isScanning, mode, text)
    end
    if not isScanning then
        local catView = WGH:GetModule("MarketCatalogView")
        if catView and catView.RefreshIfShown then
            catView:RefreshIfShown()
        end
    end
end

function Pricing:OnAHClosed()
    UnregisterPricingSessionEvents(self)
    state.ahOpen = false
    state.isNeutralAH = false
    if self.AbortBrowseScan then
        self:AbortBrowseScan()
    end
    self:NotifyProgress(false)
end

function Pricing:IsScanBusy()
    return state.browseScanActive
end

function Pricing:IsAtNeutralAH()
    return state.isNeutralAH
end

function Pricing:GetActivePriceDB()
    if state.isNeutralAH then
        return WGH.Database:GetNeutralDB()
    end
    return WGH.Database:GetRealmDB()
end

--------------------------------------------------------------------------------
-- CORE SNAPSHOT RECORDING (Buyout-Only + Suffix-Aware + Anti-Bid-Poisoning)
--------------------------------------------------------------------------------
-- sourceKind: "VERIFIED" (default: true buyout from Item/Commodity search or confirmed Commodity)
--             | "BROWSE_UNVERIFIED" (from Browse Scan on a non-commodity where minPrice might be a starting bid)
function Pricing:RecordItemSnapshot(itemID, unitPrices, totalQty, timestamp, targetDB, deferVersionBump, sourceKind, suffixID, browseKey)
    local nPrices = unitPrices and #unitPrices or 0
    if not itemID or nPrices == 0 then
        return
    end
    local priceDB = targetDB or self:GetActivePriceDB()
    if not priceDB or not priceDB.prices then
        return
    end

    sourceKind = sourceKind or "VERIFIED"
    if sourceKind == "BROWSE_UNVERIFIED" and WGH.Compat.IsItemCommodityCached(itemID) == true then
        sourceKind = "VERIFIED" -- Stackable commodities cannot have bids on Blizzard's AH
    end
    local isVerified = (sourceKind == "VERIFIED")
    suffixID = (suffixID and suffixID ~= 0) and math.abs(suffixID) or nil

    timestamp = timestamp or time()
    local dayKey = WGH.Utils.GetDayKey(timestamp)

    local minPrice = unitPrices[1]
    local medianPrice
    if nPrices == 1 then
        medianPrice = minPrice -- Fast path: zero table allocation / zero sort for 1-element browse results!
    else
        for i = 2, nPrices do
            if unitPrices[i] < minPrice then
                minPrice = unitPrices[i]
            end
        end
        medianPrice = WGH.Utils.Median(unitPrices)
    end

    local entry = priceDB.prices[itemID]
    -- Protect freshly verified buyouts (<300s old) from being reverted to unverified starting bids by an ad-hoc Browse search!
    if not isVerified and not state.browseScanActive and entry and not entry.unverified and entry.verifiedAt and (timestamp - entry.verifiedAt) < 300 then
        return
    end
    local needMarketRecompute = false
    local isNewDay = false
    local priorVerifiedMin = (entry and not entry.unverified and entry.minBuyout) or nil

    if not entry then
        entry = {
            lastSeen = timestamp,
            minBuyout = minPrice,
            marketValue = medianPrice,
            quantity = totalQty or nPrices,
            daily = {},
            dow = {},
        }
        priceDB.prices[itemID] = entry
        needMarketRecompute = true
    else
        entry.lastSeen = timestamp
        entry.quantity = totalQty or nPrices
        entry.daily = entry.daily or {}
        entry.dow = entry.dow or {}
    end

    local needMeta = (suffixID ~= nil) or (browseKey ~= nil) or (not isVerified)
    local meta = self:GetSessionMeta(itemID, priceDB, needMeta)

    if suffixID then
        meta.suffixes = meta.suffixes or {}
        meta.suffixes[suffixID] = minPrice
        if browseKey then
            meta.suffixKeys = meta.suffixKeys or {}
            meta.suffixKeys[suffixID] = UpdateItemKey(meta.suffixKeys[suffixID], browseKey, itemID)
        end
        if isVerified then
            meta.suffixVerified = meta.suffixVerified or {}
            meta.suffixVerified[suffixID] = true
            ReconcileSuffixMin(entry, meta, timestamp, priorVerifiedMin)
        else
            entry.minBuyout = minPrice
            entry.unverified = true
            entry.verifiedAt = nil
            if browseKey then
                meta.browseKey = UpdateItemKey(meta.browseKey, browseKey, itemID)
            end
        end
    else
        if isVerified then
            if meta then
                meta.unverifiableScanAt = nil
            end
            entry.basePrice = minPrice
            entry.baseVerified = true
            if meta and meta.suffixes and next(meta.suffixes) ~= nil then
                ReconcileSuffixMin(entry, meta, timestamp, nil)
            else
                entry.minBuyout = minPrice
                entry.unverified = nil
                entry.verifiedAt = timestamp
            end
        else
            entry.minBuyout = minPrice
            entry.unverified = true
            entry.verifiedAt = nil
            entry.basePrice = minPrice
            entry.baseVerified = false
            if browseKey and meta then
                meta.browseKey = UpdateItemKey(meta.browseKey, browseKey, itemID)
                meta.baseKey = UpdateItemKey(meta.baseKey, browseKey, itemID)
            end
        end
    end

    -- Protect 14-day Market Value from unverified low starting bids (e.g. 30g bid on a 130g Arcanite Rod)
    local skipDailyForBidRisk = (not isVerified)
        and (entry.marketValue ~= nil and entry.marketValue > 0)
        and (minPrice < (entry.marketValue * 0.50))

    if not skipDailyForBidRisk then
        local prevMin = entry.daily[dayKey]
        if prevMin == nil then
            isNewDay = true
            needMarketRecompute = true
            entry.daily[dayKey] = minPrice
            entry.dailyUnverified = (not isVerified) and dayKey or nil

            local dow = WGH.Utils.GetDayOfWeek(timestamp)
            local d = entry.dow[dow]
            if not d then
                entry.dow[dow] = { sum = minPrice, count = 1 }
            else
                d.sum = d.sum + minPrice
                d.count = d.count + 1
            end
        elseif isVerified and entry.dailyUnverified == dayKey then
            -- Authoritative buyout replaces an earlier unverified browse price on the same day (even if higher!)
            entry.daily[dayKey] = minPrice
            entry.dailyUnverified = nil
            needMarketRecompute = true
        elseif minPrice < prevMin then
            entry.daily[dayKey] = minPrice
            if isVerified then
                entry.dailyUnverified = nil
            end
            needMarketRecompute = true
        end
    end

    if isNewDay then
        local retention = (WGH.db and WGH.db.settings and WGH.db.settings.historyRetentionDays) or 30
        local cutoffDay = dayKey - retention
        for dk in pairs(entry.daily) do
            if dk < cutoffDay then
                entry.daily[dk] = nil
            end
        end
    end

    if needMarketRecompute or not entry.marketValue then
        entry.marketValue = self:ComputeMarketValueFromEntry(entry, 14, dayKey) or (not skipDailyForBidRisk and medianPrice) or entry.marketValue
    end

    if not deferVersionBump then
        self.dataVersion = self.dataVersion + 1
    end
end

-- Clears minBuyout when an item has 0 listings OR only bid-only listings (buyoutAmount == 0), while keeping 14d market history
function Pricing:ClearItemMinBuyout(itemID, suffixID, targetDB)
    if not itemID then
        return
    end
    local priceDB = targetDB or self:GetActivePriceDB()
    local entry = priceDB and priceDB.prices and priceDB.prices[itemID]
    if not entry then
        return
    end

    local now = time()
    local todayKey = WGH.Utils.GetDayKey(now)
    suffixID = (suffixID and suffixID ~= 0) and math.abs(suffixID) or nil

    local meta = self:GetSessionMeta(itemID, priceDB, false)

    if suffixID then
        if meta then
            if meta.suffixes then meta.suffixes[suffixID] = nil end
            if meta.suffixKeys then meta.suffixKeys[suffixID] = nil end
            if meta.suffixVerified then meta.suffixVerified[suffixID] = nil end
        end
        local priorVerifiedMin = (not entry.unverified and entry.minBuyout) or nil
        ReconcileSuffixMin(entry, meta, now, priorVerifiedMin)
    else
        entry.basePrice = nil
        entry.baseVerified = nil
        if meta then
            meta.baseKey = nil
        end
        if meta and meta.suffixes and next(meta.suffixes) ~= nil then
            ReconcileSuffixMin(entry, meta, now, nil)
        else
            entry.minBuyout = nil
            entry.unverified = nil
            entry.verifiedAt = now
            entry.quantity = 0
            if meta then
                meta.suffixes = nil
                meta.suffixKeys = nil
                meta.suffixVerified = nil
                meta.unverifiableScanAt = nil
            end
        end
    end

    if entry.minBuyout == nil and entry.dailyUnverified == todayKey and entry.daily then
        entry.daily[todayKey] = nil
        entry.dailyUnverified = nil
        entry.marketValue = self:ComputeMarketValueFromEntry(entry, 14, todayKey)
    end

    self.dataVersion = self.dataVersion + 1
end

-- Clears ghost minBuyout on items that had 0 active listings during a completed Full AH Scan (preserving 14d Market history)
function Pricing:EvictUnseenMinBuyouts(priceDB, scanCutoffTs)
    if not priceDB or not scanCutoffTs or scanCutoffTs <= 0 then
        return
    end
    local metaMap = state.sessionMetaByDB[priceDB]
    if priceDB.prices then
        for itemID, entry in pairs(priceDB.prices) do
            if (entry.lastSeen or 0) < scanCutoffTs and entry.minBuyout ~= nil then
                entry.minBuyout = nil
                entry.basePrice = nil
                entry.baseVerified = nil
                entry.unverified = nil
                entry.quantity = 0
                if metaMap then
                    metaMap[itemID] = nil
                end
            end
        end
    end
end

function Pricing:ComputeMarketValueFromEntry(entry, days, currentDayKey)
    if not entry or not entry.daily then
        return nil
    end
    days = days or 14
    currentDayKey = currentDayKey or WGH.Utils.GetDayKey()
    local minDay = currentDayKey - days + 1

    local count = 0
    for dk, val in pairs(entry.daily) do
        if dk >= minDay and type(val) == "number" and val > 0 then
            count = count + 1
            samplesScratch[count] = val
        end
    end
    for i = count + 1, #samplesScratch do
        samplesScratch[i] = nil
    end

    if count == 0 then
        return entry.marketValue or entry.minBuyout
    end
    return WGH.Utils.TrimmedMean(samplesScratch, 0.15)
end

--------------------------------------------------------------------------------
-- PUBLIC QUERY API (Shared Faction & Neutral DB Readers)
--------------------------------------------------------------------------------
local function ReadMinBuyoutFromDB(self, db, itemID, itemLinkOrSuffix)
    local entry = db and db.prices and db.prices[itemID] or nil
    if not entry then
        return nil
    end
    local suffixID = itemLinkOrSuffix and WGH.Utils.GetItemSuffixFromLink(itemLinkOrSuffix) or nil
    if suffixID then
        local meta = self:GetSessionMeta(itemID, db, false)
        local suffixes = meta and meta.suffixes
        if suffixes and suffixes[suffixID] ~= nil then
            return suffixes[suffixID]
        end
    end
    return entry.minBuyout
end

local function ReadMarketValueFromDB(self, db, itemID, days)
    local entry = db and db.prices and db.prices[itemID] or nil
    if not entry then
        return nil
    end
    if not days or days == 14 then
        return entry.marketValue or entry.minBuyout
    end
    return self:ComputeMarketValueFromEntry(entry, days)
end

function Pricing:GetItemData(itemID)
    local realmDB = WGH.Database:GetRealmDB()
    return (realmDB and itemID) and realmDB.prices[itemID] or nil
end

function Pricing:GetNeutralMinBuyout(itemID, itemLinkOrSuffix)
    return ReadMinBuyoutFromDB(self, WGH.Database:GetNeutralDB(), itemID, itemLinkOrSuffix)
end

function Pricing:GetNeutralMarketValue(itemID, days)
    return ReadMarketValueFromDB(self, WGH.Database:GetNeutralDB(), itemID, days)
end

function Pricing:GetMinBuyout(itemID, itemLinkOrSuffix)
    return ReadMinBuyoutFromDB(self, WGH.Database:GetRealmDB(), itemID, itemLinkOrSuffix)
end

function Pricing:GetMarketValue(itemID, days)
    return ReadMarketValueFromDB(self, WGH.Database:GetRealmDB(), itemID, days)
end

function Pricing:GetActiveMinBuyout(itemID, itemLinkOrSuffix)
    local db = state.isNeutralAH and WGH.Database:GetNeutralDB() or WGH.Database:GetRealmDB()
    return ReadMinBuyoutFromDB(self, db, itemID, itemLinkOrSuffix)
end

-- Strict buyout-only query for Posting & Canceling: returns (verifiedMinBuyout, isPendingVerify)
-- Never returns an unverified non-commodity browse price (which could be a 1s starting bid!)
function Pricing:GetVerifiedActiveMinBuyout(itemID, itemLinkOrSuffix)
    local targetDB = state.isNeutralAH and WGH.Database:GetNeutralDB() or WGH.Database:GetRealmDB()
    local entry = targetDB and targetDB.prices and targetDB.prices[itemID] or nil
    if not entry then
        return nil, false
    end
    local isComm = WGH.Compat.IsItemCommodityCached(itemID)
    local suffixID = itemLinkOrSuffix and WGH.Utils.GetItemSuffixFromLink(itemLinkOrSuffix) or nil
    if suffixID then
        local meta = self:GetSessionMeta(itemID, targetDB, false)
        local suffixes = meta and meta.suffixes
        local suffixVerified = meta and meta.suffixVerified
        if suffixes and suffixes[suffixID] ~= nil then
            if isComm == true or (suffixVerified and suffixVerified[suffixID]) or (not entry.unverified) then
                return suffixes[suffixID], false
            end
            return nil, true
        end
    end
    if isComm ~= true and entry.unverified then
        return nil, true
    end
    return entry.minBuyout, false
end

function Pricing:GetBestPrice(itemID, itemLinkOrSuffix)
    local minB = self:GetMinBuyout(itemID, itemLinkOrSuffix)
    if minB and minB > 0 then
        return minB, "WGH-Min"
    end
    local mkt = self:GetMarketValue(itemID, 14)
    if mkt and mkt > 0 then
        return mkt, "WGH-14d"
    end
    local extMod = WGH:GetModule("ExternalPrices")
    if extMod then
        local extPrice, src = extMod:GetPrice(itemID)
        if extPrice and extPrice > 0 then
            return extPrice, src
        end
    end
    return nil, nil
end

-- Manipulation-safe commodity lookup for Disenchant mat valuation:
-- Uses live Faction AH minBuyout directly, only capping >2.5x spikes when supply is tiny (<=3) to stop 1-item resets!
function Pricing:GetSafeCommodityPrice(itemID)
    local entry = self:GetItemData(itemID)
    if entry then
        if (entry.lastSeen or 0) < (time() - (7 * 86400)) then
            return nil
        end
        local minB = (entry.minBuyout and entry.minBuyout > 0) and entry.minBuyout or nil
        local mkt = (entry.marketValue and entry.marketValue > 0) and entry.marketValue or nil
        if minB then
            if mkt and (entry.quantity or 0) <= 3 and minB > (mkt * 2.5) then
                return WGH.Utils.Round(mkt * 2.5)
            end
            return minB
        end
        if mkt then
            return mkt
        end
    end
    local extMod = WGH:GetModule("ExternalPrices")
    if extMod then
        local extPrice = extMod:GetPrice(itemID)
        if extPrice and extPrice > 0 then
            return extPrice
        end
    end
    return nil
end

function Pricing:GetDayOfWeekFactor(itemID, dow)
    local entry = self:GetItemData(itemID)
    if not entry or not entry.dow then
        return nil
    end
    dow = dow or WGH.Utils.GetDayOfWeek()
    local target = entry.dow[dow]
    if not target or target.count == 0 then
        return nil
    end
    local totalSum, totalCount = 0, 0
    for _, d in pairs(entry.dow) do
        totalSum = totalSum + (d.sum or 0)
        totalCount = totalCount + (d.count or 0)
    end
    if totalCount < 3 or totalSum == 0 then
        return nil
    end
    local overallAvg = totalSum / totalCount
    local dowAvg = target.sum / target.count
    return dowAvg / overallAvg
end

function Pricing:GetLastFullScanTime()
    local realmDB = WGH.Database:GetRealmDB()
    return (realmDB and realmDB.lastFullScan) or 0
end

function Pricing:GetStats()
    local realmDB = WGH.Database:GetRealmDB()
    if not realmDB then
        return 0, 0
    end
    return WGH.Utils.TableCount(realmDB.prices), realmDB.lastFullScan or 0
end
