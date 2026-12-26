local _, ns = ...
local WGH = ns.WGH
local Pricing = WGH:GetModule("Pricing")

local state = Pricing._state
local UpdateItemKey = Pricing.UpdateItemKey

--------------------------------------------------------------------------------
-- BROWSE SCAN ENGINE, PRICE-QUANTILE CDF PROGRESS & SEARCH CAPTURE
--------------------------------------------------------------------------------
local scanStartTime = 0
local isQuickScan = false
local browsePagesScanned = 0
local browseProcessedCount = 0
local browseUniqueItems = 0
local browseTotalUnits = 0
local browseExpectedPages = 60
local browseExpectedDuration = 44
local browseFirstPageSize = 0
local browseIsPriceSorted = true
local browseCurrentPrice = 0
local browseLastPageCDF = 0
local browseActiveQuantiles = nil
local browseActiveSampleSize = 0
local browseStartGetTime = 0
local lastBrowsePageGetTime = 0
local browseLastShownPct = 0
local waitingForThrottleReady = false
local pendingInitialBrowseQuery = nil
local sendingInternalBrowse = false
local browseQueryHooked = false
local fullScanCleanQuery = false

local singlePriceScratch = { 0 }
local browseScanMinByItem = {}
local browseScanMinBySuffix = {}
local browsePriorVerified = {}
local VERIFY_CACHE_TTL = 2700 -- 45 min differential scan reuse window for unchanged non-commodity items

function Pricing:AbortBrowseScan()
    state.browseScanActive = false
    isQuickScan = false
    scanStartTime = 0
    fullScanCleanQuery = false
    waitingForThrottleReady = false
    pendingInitialBrowseQuery = nil
    state.scanToken = state.scanToken + 1
end

local function SendInternalBrowseQuery(query)
    if not (C_AuctionHouse and C_AuctionHouse.SendBrowseQuery and query) then
        return
    end
    sendingInternalBrowse = true
    local ok, err = pcall(C_AuctionHouse.SendBrowseQuery, query)
    sendingInternalBrowse = false
    if not ok then
        error(err)
    end
end

function Pricing:OnExternalBrowseQuery()
    if not state.browseScanActive then
        return false
    end
    self:AbortBrowseScan()
    self:NotifyProgress(false)
    return true
end

function Pricing:EnsureBrowseQueryHook()
    if browseQueryHooked or not hooksecurefunc or not (C_AuctionHouse and type(C_AuctionHouse.SendBrowseQuery) == "function") then
        return
    end
    browseQueryHooked = true
    hooksecurefunc(C_AuctionHouse, "SendBrowseQuery", function()
        if not sendingInternalBrowse then
            self:OnExternalBrowseQuery()
        end
    end)
end

function Pricing.ShouldEvictAfterFullScan(cleanQuery, scanStartTs, uniqueSeen, prevSampleSize, isNeutral)
    if not cleanQuery or not scanStartTs or scanStartTs <= 0 or not uniqueSeen or uniqueSeen <= 0 then
        return false
    end
    if not isNeutral and (prevSampleSize or 0) >= 500 then
        local minHealthyUnique = math.max(50, math.floor(prevSampleSize * 0.15))
        if uniqueSeen < minHealthyUnique then
            return false
        end
    end
    return true
end

local function DispatchNextBrowseStep()
    if pendingInitialBrowseQuery then
        SendInternalBrowseQuery(pendingInitialBrowseQuery)
    elseif C_AuctionHouse and C_AuctionHouse.RequestMoreBrowseResults then
        C_AuctionHouse.RequestMoreBrowseResults()
    end
end

function Pricing:OnThrottleDropped()
    if state.browseScanActive and state.ahOpen then
        waitingForThrottleReady = true
    end
end

function Pricing:OnThrottleSystemReady()
    if waitingForThrottleReady and state.browseScanActive and state.ahOpen then
        waitingForThrottleReady = false
        lastBrowsePageGetTime = (GetTime and GetTime()) or time()
        DispatchNextBrowseStep()
    end
end

--------------------------------------------------------------------------------
-- BROWSE RESULTS CAPTURE (O(N) Incremental Slice — Zero Reprocessing)
--------------------------------------------------------------------------------
function Pricing:ResetBrowseSeen()
    WGH.Utils.Wipe(browseScanMinByItem)
    WGH.Utils.Wipe(browseScanMinBySuffix)
    WGH.Utils.Wipe(browsePriorVerified)
    browseUniqueItems = 0
    browseTotalUnits = 0
end

function Pricing.CanReusePriorVerified(prev, newMinPrice, newTotalQty, now)
    if not prev or not prev.verifiedAt or (now - prev.verifiedAt) > VERIFY_CACHE_TTL then
        return false
    end
    if not newMinPrice or newMinPrice <= 0 or not newTotalQty or newTotalQty <= 0 then
        return false
    end
    if prev.buyout == nil or prev.buyout <= 0 then
        return (newMinPrice >= (prev.minPrice or 0)) and (newTotalQty <= (prev.totalQty or 0))
    end
    return (newMinPrice == prev.minPrice) and (newTotalQty == prev.totalQty)
end

function Pricing:ReconcileDifferentialScanCache(activeDB, now)
    if not activeDB or not activeDB.prices then
        return 0
    end
    now = now or time()
    local reused = 0
    for itemID, prev in pairs(browsePriorVerified) do
        local entry = activeDB.prices[itemID]
        local meta = self:GetSessionMeta(itemID, activeDB, false)
        if entry and entry.unverified and not (meta and meta.suffixes and next(meta.suffixes) ~= nil) then
            local curBrowseMin = (meta and meta.lastBrowseMin) or entry.minBuyout
            local curBrowseQty = (meta and meta.lastBrowseQty) or entry.quantity
            if Pricing.CanReusePriorVerified(prev, curBrowseMin, curBrowseQty, now) then
                if prev.buyout and prev.buyout > 0 then
                    entry.minBuyout = prev.buyout
                    entry.basePrice = prev.buyout
                    entry.baseVerified = true
                    entry.unverified = nil
                    entry.verifiedAt = prev.verifiedAt
                    if meta then
                        meta.unverifiableScanAt = nil
                    end
                    if prev.buyoutQty and prev.buyoutQty > 0 then
                        entry.quantity = prev.buyoutQty
                    end
                else
                    entry.minBuyout = nil
                    entry.basePrice = nil
                    entry.baseVerified = nil
                    entry.unverified = nil
                    entry.verifiedAt = prev.verifiedAt
                    if meta then
                        meta.unverifiableScanAt = nil
                    end
                    entry.quantity = 0
                end
                reused = reused + 1
            end
        end
    end
    return reused
end

function Pricing:ProcessBrowseSlice(list, startIdx, endIdx, now)
    local activeDB = self:GetActivePriceDB()
    local recorded = 0
    for i = startIdx, endIdx do
        local res = list[i]
        if res and res.itemKey and res.itemKey.itemID and res.minPrice and res.minPrice > 0 then
            local id = res.itemKey.itemID
            local rawSuffix = res.itemKey.itemSuffix
            local suffixID = (rawSuffix and rawSuffix ~= 0) and math.abs(rawSuffix) or nil
            local qty = res.totalQuantity or 1

            local prevScanMin = browseScanMinByItem[id]
            if not prevScanMin then
                browseUniqueItems = browseUniqueItems + 1
                local existing = activeDB and activeDB.prices and activeDB.prices[id]
                local exMeta = existing and self:GetSessionMeta(id, activeDB, false) or nil
                if existing and state.browseScanActive then
                    if not suffixID and not existing.unverified and existing.verifiedAt and (now - existing.verifiedAt) <= VERIFY_CACHE_TTL
                        and not (exMeta and exMeta.suffixes and next(exMeta.suffixes) ~= nil)
                        and WGH.Compat.IsItemCommodityCached(id) ~= true then
                        browsePriorVerified[id] = {
                            minPrice = (exMeta and exMeta.lastBrowseMin) or existing.minBuyout or 0,
                            buyout = existing.minBuyout,
                            buyoutQty = existing.quantity or 0,
                            totalQty = (exMeta and exMeta.lastBrowseQty) or existing.quantity or 0,
                            verifiedAt = existing.verifiedAt,
                        }
                    end
                    existing.basePrice = nil
                    existing.baseVerified = nil
                    if exMeta then
                        exMeta.suffixes = nil
                        exMeta.suffixVerified = nil
                        exMeta.lastBrowseQty = nil
                    end
                end
            end
            browseTotalUnits = browseTotalUnits + qty

            -- 1. Preserve the lowest price across all rows of this itemID in the current browse query
            if not prevScanMin or res.minPrice < prevScanMin then
                browseScanMinByItem[id] = res.minPrice
                singlePriceScratch[1] = res.minPrice
                self:RecordItemSnapshot(id, singlePriceScratch, qty, now, activeDB, true, "BROWSE_UNVERIFIED", suffixID, res.itemKey)
                local entry = activeDB and activeDB.prices and activeDB.prices[id]
                if entry then
                    local meta = self:GetSessionMeta(id, activeDB, true)
                    meta.lastBrowseMin = res.minPrice
                    meta.lastBrowseQty = entry.quantity
                end
            elseif activeDB and activeDB.prices and activeDB.prices[id] then
                local entry = activeDB.prices[id]
                local meta = self:GetSessionMeta(id, activeDB, true)
                entry.quantity = (entry.quantity or 0) + qty
                meta.lastBrowseQty = entry.quantity
                if not suffixID and (not entry.basePrice or res.minPrice < entry.basePrice) then
                    entry.basePrice = res.minPrice
                    entry.baseVerified = (WGH.Compat.IsItemCommodityCached(id) == true)
                    meta.baseKey = UpdateItemKey(meta.baseKey, res.itemKey, id)
                end
            end

            -- 2. Track each individual random suffix's own minimum price AND exact ItemKey in session memory
            if suffixID and activeDB and activeDB.prices and activeDB.prices[id] then
                local sufKey = (id * 100000) + suffixID
                local prevSufMin = browseScanMinBySuffix[sufKey]
                if not prevSufMin or res.minPrice < prevSufMin then
                    browseScanMinBySuffix[sufKey] = res.minPrice
                    local entry = activeDB.prices[id]
                    local meta = self:GetSessionMeta(id, activeDB, true)
                    meta.suffixes = meta.suffixes or {}
                    if state.browseScanActive or not (meta.suffixVerified and meta.suffixVerified[suffixID] and entry.verifiedAt and (now - entry.verifiedAt) < 300) then
                        meta.suffixes[suffixID] = res.minPrice
                    end
                    meta.suffixKeys = meta.suffixKeys or {}
                    meta.suffixKeys[suffixID] = UpdateItemKey(meta.suffixKeys[suffixID], res.itemKey, id)
                end
            end

            recorded = recorded + 1
        end
    end
    if recorded > 0 then
        self.dataVersion = self.dataVersion + 1
    end
    return recorded
end

function Pricing:ComputeBrowsePercent()
    local nowExact = (GetTime and GetTime()) or time()
    local inFlightSec = math.max(0, nowExact - lastBrowsePageGetTime)
    local pct
    if browseIsPriceSorted then
        local defaultRows = state.isNeutralAH and (isQuickScan and 600 or 1200) or (isQuickScan and 4000 or 26000)
        local estRows = (browseActiveSampleSize and browseActiveSampleSize >= 50) and browseActiveSampleSize or defaultRows
        pct = Pricing.CalculatePriceScanPercent(browsePagesScanned, browseLastPageCDF, inFlightSec, estRows)
    else
        pct = Pricing.CalculateScanPercent(browsePagesScanned, inFlightSec, browseExpectedPages, browseExpectedDuration)
    end
    if pct < browseLastShownPct then
        pct = browseLastShownPct
    else
        browseLastShownPct = pct
    end
    return pct
end

function Pricing:AdvanceBrowseScan()
    if not state.browseScanActive then
        return
    end
    browsePagesScanned = browsePagesScanned + 1
    local mode = isQuickScan and "QUICK" or "FULL"

    local hasFull = C_AuctionHouse.HasFullBrowseResults and C_AuctionHouse.HasFullBrowseResults()
    if hasFull or not state.ahOpen or not C_AuctionHouse.RequestMoreBrowseResults then
        local wasQuick = isQuickScan
        local wasCleanFull = (not wasQuick) and fullScanCleanQuery
        local finishScanStart = scanStartTime
        state.browseScanActive = false
        isQuickScan = false
        scanStartTime = 0
        fullScanCleanQuery = false
        waitingForThrottleReady = false
        pendingInitialBrowseQuery = nil
        local finishTime = time()
        local nowExact = (GetTime and GetTime()) or finishTime
        local exactDur = math.max(0.4, nowExact - (browseStartGetTime > 0 and browseStartGetTime or nowExact))
        local savedDur = math.floor(exactDur * 10 + 0.5) / 10
        local activeDB = self:GetActivePriceDB()
        if activeDB and hasFull then
            self:ReconcileDifferentialScanCache(activeDB, finishTime)
            local allBrowse = C_AuctionHouse.GetBrowseResults and C_AuctionHouse.GetBrowseResults() or nil
            local freshQuantiles, freshSampleSize = Pricing.SampleQuantilesFromBrowseResults(allBrowse, browseIsPriceSorted)
            if wasQuick then
                activeDB.lastQuickScan = finishTime
                if browsePagesScanned > 0 then
                    activeDB.lastQuickScanPages = browsePagesScanned
                    activeDB.lastQuickScanDuration = savedDur
                end
                if freshQuantiles then
                    activeDB.lastQuickScanQuantiles = freshQuantiles
                    activeDB.lastQuickScanSampleSize = freshSampleSize
                elseif freshSampleSize and freshSampleSize > 0 then
                    activeDB.lastQuickScanSampleSize = freshSampleSize
                end
            elseif Pricing.ShouldEvictAfterFullScan(wasCleanFull, finishScanStart, browseUniqueItems, activeDB.lastFullScanSampleSize, state.isNeutralAH) then
                activeDB.lastFullScan = finishTime
                self:EvictUnseenMinBuyouts(activeDB, finishScanStart)
                self.dataVersion = self.dataVersion + 1
                if browsePagesScanned > 0 then
                    activeDB.lastFullScanPages = browsePagesScanned
                    activeDB.lastFullScanDuration = savedDur
                end
                if freshQuantiles then
                    activeDB.lastFullScanQuantiles = freshQuantiles
                    activeDB.lastFullScanSampleSize = freshSampleSize
                elseif freshSampleSize and freshSampleSize > 0 then
                    activeDB.lastFullScanSampleSize = freshSampleSize
                end
            end
        end
        local label = wasQuick
            and (state.isNeutralAH and "Neutral Quick Scan (Mats)" or "Quick Scan (Mats)")
            or (state.isNeutralAH and "Neutral AH full scan" or "Full scan")
        local durLabel = (exactDur < 10)
            and string.format("%.1fs", exactDur)
            or string.format("%ds", math.max(1, WGH.Utils.Round(exactDur)))
        self:NotifyProgress(true, mode, "Scanning (100%)")
        WGH.Compat.After(0.35, function()
            if not state.browseScanActive then
                self:NotifyProgress(false, mode)
            end
        end)
        WGH:Print(string.format(
            "%s complete: %d total units across %d unique items (%d pages, %s).",
            label,
            browseTotalUnits,
            browseUniqueItems,
            browsePagesScanned,
            durLabel
        ))
        if hasFull then
            local priceSync = WGH:GetModule("PriceSync")
            if priceSync and priceSync.OnLocalScanFinished then
                priceSync:OnLocalScanFinished(state.isNeutralAH, mode)
            end
        end
        return
    end

    local estPct = self:ComputeBrowsePercent()
    self:NotifyProgress(true, mode, string.format("Scanning (%d%%)...", estPct))

    local myToken = state.scanToken
    if WGH.Compat.IsAHThrottleReady() then
        waitingForThrottleReady = false
        WGH.Compat.After(0, function()
            if state.browseScanActive and myToken == state.scanToken and state.ahOpen then
                if WGH.Compat.IsAHThrottleReady() then
                    C_AuctionHouse.RequestMoreBrowseResults()
                else
                    waitingForThrottleReady = true
                end
            end
        end)
    else
        waitingForThrottleReady = true
        WGH.Compat.After(0.4, function()
            if waitingForThrottleReady and state.browseScanActive and myToken == state.scanToken and state.ahOpen and WGH.Compat.IsAHThrottleReady() then
                waitingForThrottleReady = false
                C_AuctionHouse.RequestMoreBrowseResults()
            end
        end)
    end
end

function Pricing:OnBrowseResultsUpdated()
    if not (C_AuctionHouse and C_AuctionHouse.GetBrowseResults) then
        return
    end
    local results = C_AuctionHouse.GetBrowseResults()
    if not results then
        return
    end
    self:ResetBrowseSeen()
    local count = #results
    self:ProcessBrowseSlice(results, 1, count, time())
    browseProcessedCount = count
    if state.browseScanActive then
        browseFirstPageSize = count
        if count > 0 and count < 500 then
            browseExpectedPages = math.min(browseExpectedPages, 2)
        end
        local nonDecreasing, pairsChecked, prevP = 0, 0, nil
        for i = 1, count do
            local p = results[i] and results[i].minPrice
            if p and p > 0 then
                if prevP ~= nil then
                    pairsChecked = pairsChecked + 1
                    if p >= prevP then
                        nonDecreasing = nonDecreasing + 1
                    end
                end
                prevP = p
            end
        end
        browseIsPriceSorted = (pairsChecked < 3) or ((nonDecreasing / pairsChecked) >= 0.90)
        local lastP = Pricing.ExtractSliceLastPrice(results, 1, count)
        if browseIsPriceSorted and lastP and lastP > 0 then
            browseCurrentPrice = lastP
            browseLastPageCDF = Pricing.EvaluateBlendedScanCDF(lastP, browseActiveQuantiles, browseActiveSampleSize, isQuickScan)
        end
        pendingInitialBrowseQuery = nil
        lastBrowsePageGetTime = (GetTime and GetTime()) or time()
        self:AdvanceBrowseScan()
    end
end

function Pricing:OnBrowseResultsAdded(_, addedResults)
    local now = time()
    local sliceCount = 0
    local sliceLastPrice = nil
    if type(addedResults) == "table" and #addedResults > 0 then
        sliceCount = #addedResults
        self:ProcessBrowseSlice(addedResults, 1, sliceCount, now)
        sliceLastPrice = Pricing.ExtractSliceLastPrice(addedResults, 1, sliceCount)
        browseProcessedCount = browseProcessedCount + sliceCount
    elseif C_AuctionHouse and C_AuctionHouse.GetBrowseResults then
        local results = C_AuctionHouse.GetBrowseResults()
        if results and #results > browseProcessedCount then
            local prevCount = browseProcessedCount
            sliceCount = #results - prevCount
            self:ProcessBrowseSlice(results, prevCount + 1, #results, now)
            sliceLastPrice = Pricing.ExtractSliceLastPrice(results, prevCount + 1, #results)
            browseProcessedCount = #results
        end
    end

    if state.browseScanActive then
        if browseFirstPageSize >= 500 and sliceCount > 0 and sliceCount < browseFirstPageSize then
            browseExpectedPages = math.min(browseExpectedPages, browsePagesScanned + 2)
        end
        if browseIsPriceSorted and sliceLastPrice and sliceLastPrice > 0 then
            if browseCurrentPrice > 0 and sliceLastPrice < (browseCurrentPrice * 0.85) then
                browseIsPriceSorted = false
            else
                if sliceLastPrice > browseCurrentPrice then
                    browseCurrentPrice = sliceLastPrice
                end
                browseLastPageCDF = Pricing.EvaluateBlendedScanCDF(browseCurrentPrice, browseActiveQuantiles, browseActiveSampleSize, isQuickScan)
            end
        end
        lastBrowsePageGetTime = (GetTime and GetTime()) or time()
        self:AdvanceBrowseScan()
    end
end

--------------------------------------------------------------------------------
-- FULL & QUICK SCAN ORCHESTRATION
--------------------------------------------------------------------------------
local function StartBrowseWatchdog(self, myToken)
    local function checkStall()
        if not state.browseScanActive or myToken ~= state.scanToken or not state.ahOpen then
            return
        end
        local nowExact = (GetTime and GetTime()) or time()
        local idleSec = nowExact - lastBrowsePageGetTime
        if idleSec >= 12 then
            self:AbortBrowseScan()
            self:NotifyProgress(false)
            WGH:Print("|cffffcc00AH scan timed out waiting for server response — please click Scan again.|r")
            return
        elseif idleSec >= 1.4 then
            if WGH.Compat.IsAHThrottleReady() then
                waitingForThrottleReady = false
                lastBrowsePageGetTime = nowExact
                DispatchNextBrowseStep()
            else
                waitingForThrottleReady = true
            end
        end
        WGH.Compat.After(1.0, checkStall)
    end
    WGH.Compat.After(1.0, checkStall)
end

local function StartBrowseProgressTicker(self, myToken)
    if not (C_Timer and C_Timer.After) then
        return
    end
    local function tickProgress()
        if not state.browseScanActive or myToken ~= state.scanToken or not state.ahOpen then
            return
        end
        local prevPct = browseLastShownPct
        local estPct = self:ComputeBrowsePercent()
        if estPct > prevPct then
            local mode = isQuickScan and "QUICK" or "FULL"
            self:NotifyProgress(true, mode, string.format("Scanning (%d%%)...", estPct))
        end
        C_Timer.After(0.15, tickProgress)
    end
    C_Timer.After(0.15, tickProgress)
end

function Pricing:StartBrowseScan(quickMode)
    if not state.ahOpen then
        return false
    end
    if not (C_AuctionHouse and C_AuctionHouse.SendBrowseQuery) then
        WGH:Print("Browse scan API is unavailable.")
        return false
    end
    state.isNeutralAH = WGH.Compat.IsAtNeutralAH()
    self:EnsureBrowseQueryHook()
    state.scanToken = state.scanToken + 1
    local myToken = state.scanToken
    if scanStartTime == 0 then
        scanStartTime = time()
    end
    isQuickScan = (quickMode == true)
    fullScanCleanQuery = not isQuickScan
    state.browseScanActive = true
    waitingForThrottleReady = false
    browsePagesScanned = 0
    browseProcessedCount = 0
    browseFirstPageSize = 0
    browseIsPriceSorted = true
    browseCurrentPrice = 0
    browseLastPageCDF = 0
    browseStartGetTime = (GetTime and GetTime()) or time()
    lastBrowsePageGetTime = browseStartGetTime
    browseLastShownPct = 0
    self:ResetBrowseSeen()

    local activeDB = self:GetActivePriceDB()
    local defaultFullPages = state.isNeutralAH and 4 or 60
    local defaultFullDur = state.isNeutralAH and 2.4 or 44.0
    local defaultQuickPages = state.isNeutralAH and 2 or 10
    local defaultQuickDur = state.isNeutralAH and 1.2 or 6.0

    if isQuickScan then
        browseExpectedPages = (activeDB and activeDB.lastQuickScanPages) or defaultQuickPages
        browseExpectedDuration = (activeDB and activeDB.lastQuickScanDuration) or defaultQuickDur
        browseActiveQuantiles = activeDB and activeDB.lastQuickScanQuantiles or nil
        browseActiveSampleSize = (activeDB and activeDB.lastQuickScanSampleSize) or 0
    else
        browseExpectedPages = (activeDB and activeDB.lastFullScanPages) or defaultFullPages
        browseExpectedDuration = (activeDB and activeDB.lastFullScanDuration) or defaultFullDur
        browseActiveQuantiles = activeDB and activeDB.lastFullScanQuantiles or nil
        browseActiveSampleSize = (activeDB and activeDB.lastFullScanSampleSize) or 0
    end

    if not browseActiveQuantiles and activeDB then
        local bootQ, bootN = Pricing.BuildQuantilesFromPrices(activeDB, isQuickScan)
        if bootQ then
            browseActiveQuantiles = bootQ
            browseActiveSampleSize = bootN
        elseif bootN and bootN > 0 and browseActiveSampleSize == 0 then
            browseActiveSampleSize = bootN
        end
    end

    local priceSort = (Enum and Enum.AuctionHouseSortOrder and Enum.AuctionHouseSortOrder.Price) or 0
    local query = {
        searchString = "",
        sorts = {
            { sortOrder = priceSort, reverseSort = false },
        },
        filters = {},
    }
    if isQuickScan then
        local tgClass = (Enum and Enum.ItemClass and Enum.ItemClass.Tradegoods) or 7
        local consClass = (Enum and Enum.ItemClass and Enum.ItemClass.Consumable) or 0
        query.itemClassFilters = {
            { classID = tgClass },
            { classID = consClass },
        }
    end
    pendingInitialBrowseQuery = query

    local mode = isQuickScan and "QUICK" or "FULL"
    self:NotifyProgress(true, mode, "Scanning (0%)...")

    if WGH.Compat.IsAHThrottleReady() then
        SendInternalBrowseQuery(query)
    else
        waitingForThrottleReady = true
    end

    StartBrowseProgressTicker(self, myToken)
    StartBrowseWatchdog(self, myToken)
    return true
end

function Pricing:StartQuickScan()
    if not state.ahOpen then
        WGH:Print("Open the Auction House first to run a scan.")
        return false
    end
    if state.browseScanActive then
        WGH:Print("A scan is already in progress.")
        return false
    end
    state.isNeutralAH = WGH.Compat.IsAtNeutralAH()
    scanStartTime = time()
    WGH:Print(state.isNeutralAH and "Starting Neutral Quick Scan (Mats & Consumables)..." or "Starting Quick Scan (Mats & Consumables)...")
    return self:StartBrowseScan(true)
end

function Pricing:StartFullScan()
    if not state.ahOpen then
        WGH:Print("Open the Auction House first to run a full scan.")
        return false
    end
    if state.browseScanActive then
        WGH:Print("A scan is already in progress.")
        return false
    end
    state.isNeutralAH = WGH.Compat.IsAtNeutralAH()
    scanStartTime = time()
    WGH:Print(state.isNeutralAH and "Starting full Neutral Auction House scan..." or "Starting full Auction House scan...")
    return self:StartBrowseScan(false)
end
