local _, ns = ...
local WGH = ns.WGH
local Ledger = WGH:GetModule("Ledger")

local MAX_NETWORTH_POINTS = 480
local NETWORTH_COMPACT_TRIGGER = 540
local IDLE_STEP_GAP_SEC = 900 -- insert pre-jump flat anchor when balance jumps after >= 15m idle

--------------------------------------------------------------------------------
-- NET WORTH SNAPSHOTS & MULTI-RESOLUTION SERIES COMPACTION
--------------------------------------------------------------------------------
function Ledger:EstimateActiveAHValue(charKey)
    local realmDB = WGH.Database:GetRealmDB()
    local pricing = WGH:GetModule("Pricing")
    if not realmDB or not realmDB.inventory or not pricing then
        return 0
    end
    local rec = realmDB.inventory[charKey]
    if not rec or not rec.auctions then
        return 0
    end
    local sum = 0
    for itemID, qty in pairs(rec.auctions) do
        local p = pricing:GetBestPrice(itemID)
        if p and p > 0 and qty > 0 then
            sum = sum + (p * qty)
        end
    end
    return WGH.Utils.Round(sum)
end

-- Multi-resolution in-place compaction:
--   * <= 48h old: full 5-min resolution
--   * 2d .. 30d old: 2-hour end-of-bucket snapshots
--   * > 30d old: 1-day end-of-day snapshots
-- Preserves multi-month 7d / 30d / All-Time graphs permanently in <= ~480 points with zero table.remove(1) shifts!
function Ledger:CompactNetWorthSeries(series, refNow)
    local n = series and #series or 0
    if n <= 2 then
        return
    end
    refNow = refNow or (series[n] and series[n].ts) or time()
    local cut48h = refNow - (2 * 86400)
    local cut30d = refNow - (30 * 86400)

    local writeIdx = 0
    local prevBucketKey = nil
    for i = 1, n do
        local pt = series[i]
        local ts = pt and pt.ts or 0
        if i == 1 or i == n or ts >= cut48h then
            prevBucketKey = nil
            writeIdx = writeIdx + 1
            series[writeIdx] = pt
        else
            local bucketKey = (ts < cut30d)
                and ("D" .. math.floor(ts / 86400))
                or ("H" .. math.floor(ts / 7200))
            if bucketKey == prevBucketKey and writeIdx > 1 then
                -- Overwrite with the newer point in the same bucket so carry-forward end-of-bucket balance is exact
                series[writeIdx] = pt
            else
                prevBucketKey = bucketKey
                writeIdx = writeIdx + 1
                series[writeIdx] = pt
            end
        end
    end
    for i = writeIdx + 1, n do
        series[i] = nil
    end

    -- Safety valve if a single 48h binge still produced > MAX_NETWORTH_POINTS points: thin oldest half into 15m buckets
    if #series > MAX_NETWORTH_POINTS then
        local curN = #series
        local halfIdx = math.floor(curN * 0.6)
        local w2 = 0
        local last15m = nil
        for i = 1, curN do
            local pt = series[i]
            if i == 1 or i > halfIdx then
                last15m = nil
                w2 = w2 + 1
                series[w2] = pt
            else
                local b15 = math.floor((pt.ts or 0) / 900)
                if b15 == last15m and w2 > 1 then
                    series[w2] = pt
                else
                    last15m = b15
                    w2 = w2 + 1
                    series[w2] = pt
                end
            end
        end
        for i = w2 + 1, curN do
            series[i] = nil
        end
        -- Hard cap fallback if all points share identical timestamps in synthetic stress tests
        if #series > MAX_NETWORTH_POINTS then
            local drop = #series - MAX_NETWORTH_POINTS
            local finalN = #series
            for i = 1, MAX_NETWORTH_POINTS do
                series[i] = series[i + drop]
            end
            for i = MAX_NETWORTH_POINTS + 1, finalN do
                series[i] = nil
            end
        end
    end
end

function Ledger:EstimateStoredStockValue(charKey)
    local wh = WGH:GetModule("Warehouse")
    if wh and wh.EstimateStoredStockValue then
        return wh:EstimateStoredStockValue(charKey)
    end
    return 0
end

function Ledger:RecordNetWorthPoint(netWorthMap, charKey, gold, total, timestamp, force, assets)
    if not netWorthMap or not charKey then
        return
    end
    timestamp = timestamp or time()
    gold = gold or 0
    total = total or gold
    assets = (type(assets) == "number" and assets >= total) and assets or total

    netWorthMap[charKey] = netWorthMap[charKey] or {}
    local series = netWorthMap[charKey]
    local last = series[#series]

    if last then
        local elapsed = timestamp - (last.ts or 0)
        local diffGold = math.abs(gold - (last.gold or 0))
        local diffTotal = math.abs(total - (last.total or 0))
        local lastAssets = last.assets or last.total or last.gold or 0
        local diffAssets = math.abs(assets - lastAssets)
        local maxDiff = math.max(diffGold, diffTotal, diffAssets)
        if not force and elapsed < 300 and maxDiff < 100 then
            return
        end
        -- Insert pre-jump carry-forward anchor after >= 15m idle so offline/idle stretches stay flat instead of diagonal ramps!
        if elapsed >= IDLE_STEP_GAP_SEC and maxDiff >= 100 and (timestamp - 1) > (last.ts or 0) then
            series[#series + 1] = {
                ts = timestamp - 1,
                gold = last.gold,
                total = last.total,
                assets = last.assets or last.total,
            }
        end
    end

    series[#series + 1] = { ts = timestamp, gold = gold, total = total, assets = assets }
    if #series > NETWORTH_COMPACT_TRIGGER then
        self:CompactNetWorthSeries(series, timestamp)
    end
end

function Ledger:RecordNetWorthSnapshot(force, explicitTs)
    if not GetMoney then
        return
    end
    local rootDB = self:GetRootLedgerDB()
    if not rootDB then
        return
    end
    local charKey = WGH.Compat.GetCharacterKey()
    local gold = GetMoney() or 0
    local ahVal = self:EstimateActiveAHValue(charKey)
    local stockVal = self:EstimateStoredStockValue(charKey)
    local total = gold + ahVal
    self:RecordNetWorthPoint(rootDB.netWorth, charKey, gold, total, explicitTs or time(), force, total + stockVal)
    local dash = WGH:GetModule("Dashboard")
    if dash and dash.NotifyDataChanged then
        dash:NotifyDataChanged()
    end
    local hub = WGH:GetModule("GoblinHub")
    if hub and hub.RefreshSummaryIfShown then
        hub:RefreshSummaryIfShown()
    end
end
