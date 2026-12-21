local _, ns = ...
local WGH = ns.WGH
local Pricing = WGH:GetModule("Pricing")

local searchPricesScratch = {}
local quantileScratch = {}

--------------------------------------------------------------------------------
-- PRICE-QUANTILE CDF SCAN PROGRESS ENGINE (Immune to Morning/Night Page Swings)
--------------------------------------------------------------------------------
function Pricing.BuildQuantilesFromPrices(activeDB, quickMode)
    if not activeDB or type(activeDB.prices) ~= "table" then
        return nil, 0
    end
    local prices = WGH.Utils.Wipe(quantileScratch)
    local n = 0
    for itemID, entry in pairs(activeDB.prices) do
        local p = type(entry) == "table" and entry.minBuyout or nil
        if p and p > 0 then
            if quickMode then
                local cls = WGH.Compat.GetItemClassIDInstant(itemID)
                if cls == 0 or cls == 7 then
                    n = n + 1
                    prices[n] = p
                end
            else
                n = n + 1
                prices[n] = p
            end
        end
    end
    if n < 50 then
        return nil, n
    end
    table.sort(prices)
    local q = {}
    for k = 1, 99 do
        local idx = math.max(1, math.min(n, math.floor((k / 100) * n + 0.5)))
        q[k] = prices[idx]
    end
    return q, n
end

function Pricing.SampleQuantilesFromBrowseResults(allResults, isSorted)
    if type(allResults) ~= "table" or #allResults < 50 then
        return nil, (type(allResults) == "table" and #allResults or 0)
    end
    local prices = WGH.Utils.Wipe(quantileScratch)
    local n = 0
    for i = 1, #allResults do
        local p = allResults[i] and allResults[i].minPrice
        if p and p > 0 then
            n = n + 1
            prices[n] = p
        end
    end
    if n < 50 then
        return nil, n
    end
    local needSort = not isSorted
    if not needSort then
        for i = 2, n do
            if prices[i] < prices[i - 1] then
                needSort = true
                break
            end
        end
    end
    if needSort then
        table.sort(prices)
    end
    local q = {}
    for k = 1, 99 do
        local idx = math.max(1, math.min(n, math.floor((k / 100) * n + 0.5)))
        q[k] = prices[idx]
    end
    return q, n
end

function Pricing.ExtractSliceLastPrice(list, startIdx, endIdx)
    for i = endIdx, startIdx, -1 do
        local p = list[i] and list[i].minPrice
        if p and p > 0 then
            return p
        end
    end
    return nil
end

function Pricing.EvaluateDefaultLogPriceCDF(priceCopper, quickMode)
    if not priceCopper or priceCopper <= 0 then
        return 0
    end
    local median = quickMode and 1800 or 4200
    local cdf = 1.0 / (1.0 + ((median / priceCopper) ^ 1.05))
    return cdf * 0.985
end

function Pricing.EvaluatePriceQuantileCDF(priceCopper, quantiles)
    if not priceCopper or priceCopper <= 0 or type(quantiles) ~= "table" or #quantiles < 99 then
        return 0
    end
    if priceCopper < quantiles[1] then
        local q1 = quantiles[1]
        if q1 <= 1 then
            return 0.01
        end
        local q0 = math.max(1, q1 * 0.25)
        if priceCopper <= q0 then
            return 0.005
        end
        local t = (math.log(priceCopper) - math.log(q0)) / (math.log(q1) - math.log(q0))
        return (0.005 + 0.005 * t) * 0.985
    end
    if priceCopper >= quantiles[99] then
        local ratio = priceCopper / math.max(1, quantiles[99])
        local tail = 1 - math.exp(-math.log(math.max(1, ratio)) * 0.8)
        return 0.975 + 0.015 * tail
    end

    local loSearch, hiSearch = 2, 99
    while loSearch < hiSearch do
        local mid = math.floor((loSearch + hiSearch) / 2)
        if quantiles[mid] > priceCopper then
            hiSearch = mid
        else
            loSearch = mid + 1
        end
    end
    local hi = loSearch
    local lo = hi - 1
    local frac = 0
    if priceCopper > quantiles[lo] then
        frac = (math.log(priceCopper) - math.log(quantiles[lo])) / (math.log(quantiles[hi]) - math.log(quantiles[lo]))
    end
    return ((lo + frac) / 100) * 0.985
end

function Pricing.EvaluateBlendedScanCDF(priceCopper, quantiles, sampleSize, quickMode)
    local priorCDF = Pricing.EvaluateDefaultLogPriceCDF(priceCopper, quickMode)
    if type(quantiles) ~= "table" or #quantiles < 99 then
        return priorCDF
    end
    local empCDF = Pricing.EvaluatePriceQuantileCDF(priceCopper, quantiles)
    local fullWeightThreshold = quickMode and 1500 or 4000
    local empWeight = math.max(0, math.min(1.0, (sampleSize or 0) / fullWeightThreshold))
    return (empWeight * empCDF) + ((1.0 - empWeight) * priorCDF)
end

function Pricing.CalculatePriceScanPercent(pagesScanned, lastPageCDF, inFlightSec, estTotalRows)
    pagesScanned = math.max(0, pagesScanned or 0)
    inFlightSec = math.max(0, inFlightSec or 0)
    local glideRatio = math.min(0.80, (inFlightSec / 0.60) * 0.80)

    local raw
    if pagesScanned == 0 or not lastPageCDF or lastPageCDF <= 0 then
        local estRows = (estTotalRows and estTotalRows > 0) and estTotalRows or 2000
        local firstPageStep = math.min(0.22, 500 / math.max(500, estRows))
        raw = firstPageStep * glideRatio
    else
        local avgStep = lastPageCDF / pagesScanned
        local maxHeadroom = (0.99 - lastPageCDF) * 0.75
        local nextStep = math.min(avgStep * glideRatio, math.max(0, maxHeadroom))
        raw = lastPageCDF + nextStep
    end

    return math.max(1, math.min(99, WGH.Utils.Round(raw * 100)))
end

function Pricing.CalculateScanPercent(pagesScanned, inFlightSec, expectedPages, expectedDuration)
    pagesScanned = math.max(0, pagesScanned or 0)
    inFlightSec = math.max(0, inFlightSec or 0)
    expectedPages = math.max(1, expectedPages or 1)
    expectedDuration = math.max(0.4, expectedDuration or (expectedPages * 0.6))

    local secPerPage = math.max(0.30, math.min(1.50, expectedDuration / expectedPages))
    local inFlightFrac = math.min(0.85, (inFlightSec / secPerPage) * 0.85)
    local virtualPages = pagesScanned + inFlightFrac

    local headroom = math.max(0.65, virtualPages * 0.04)
    local denom = math.max(expectedPages + 0.25, virtualPages + headroom)
    local raw = virtualPages / denom
    return math.max(1, math.min(99, WGH.Utils.Round(raw * 100)))
end

--------------------------------------------------------------------------------
-- PASSIVE & STAGE-2 SINGLE-ITEM SEARCH CAPTURE (100% BUYOUT-ONLY — BIDS IGNORED)
--------------------------------------------------------------------------------
function Pricing:HandleCommoditySearch(itemID, ahAPI)
    local api = (type(ahAPI) == "table" and ahAPI) or C_AuctionHouse
    if not itemID or not (api and api.GetNumCommoditySearchResults) then
        return
    end
    local now = time()
    local count = api.GetNumCommoditySearchResults(itemID) or 0
    local hasFull = (not api.HasFullCommoditySearchResults) or (api.HasFullCommoditySearchResults(itemID) == true)
    if count == 0 then
        if hasFull then
            self:ClearItemMinBuyout(itemID, nil)
        end
        return
    end
    local prices = WGH.Utils.Wipe(searchPricesScratch)
    local totalQty = 0
    local limit = math.min(count, 50)
    for i = 1, limit do
        local info = api.GetCommoditySearchResultInfo(itemID, i)
        if info and info.unitPrice and info.unitPrice > 0 then
            prices[#prices + 1] = info.unitPrice
            totalQty = totalQty + (info.quantity or 1)
        end
    end
    if #prices > 0 then
        self:RecordItemSnapshot(itemID, prices, totalQty, now, nil, false, "VERIFIED")
    elseif hasFull then
        self:ClearItemMinBuyout(itemID, nil)
    end
end

function Pricing:OnCommodityResults(_, itemID)
    self:HandleCommoditySearch(itemID)
end

function Pricing:HandleItemSearch(itemKey, ahAPI)
    local api = (type(ahAPI) == "table" and ahAPI) or C_AuctionHouse
    if not itemKey or not itemKey.itemID or not (api and api.GetNumItemSearchResults) then
        return
    end
    local now = time()
    local suffixID = (itemKey.itemSuffix and itemKey.itemSuffix ~= 0) and math.abs(itemKey.itemSuffix) or nil
    local count = api.GetNumItemSearchResults(itemKey) or 0
    local hasFull = (not api.HasFullItemSearchResults) or (api.HasFullItemSearchResults(itemKey) == true)
    if count == 0 then
        if hasFull then
            self:ClearItemMinBuyout(itemKey.itemID, suffixID)
        end
        return
    end
    local prices = WGH.Utils.Wipe(searchPricesScratch)
    local totalQty = 0
    local limit = math.min(count, 50)
    for i = 1, limit do
        local info = api.GetItemSearchResultInfo(itemKey, i)
        -- Strictly ignore bidAmount; buyoutAmount is already the single-item buyout price
        if info and info.buyoutAmount and info.buyoutAmount > 0 then
            local qty = (info.quantity and info.quantity > 0) and info.quantity or 1
            prices[#prices + 1] = info.buyoutAmount
            totalQty = totalQty + qty
        end
    end
    if #prices > 0 then
        self:RecordItemSnapshot(itemKey.itemID, prices, totalQty, now, nil, false, "VERIFIED", suffixID, itemKey)
    elseif hasFull or count >= 50 then
        self:ClearItemMinBuyout(itemKey.itemID, suffixID)
    end
end

function Pricing:OnItemSearchResults(_, itemKey)
    self:HandleItemSearch(itemKey)
end
