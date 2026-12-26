local _, ns = ...
local WGH = ns.WGH
local Dashboard = WGH:GetModule("Dashboard")

local ICON_GOLD   = "|TInterface\\MoneyFrame\\UI-GoldIcon:12:12:2:0|t"
local ICON_SILVER = "|TInterface\\MoneyFrame\\UI-SilverIcon:12:12:2:0|t"
local VIRTUAL_IDLE_GAP_SEC = 1800 -- >= 30m idle gap renders flat before jumping instead of diagonal ramp

-- Reused scratch arrays for zero-allocation curve building
local sRawX, sRawY = {}, {}
local sCtrlX, sCtrlY = {}, {}
local sDx, sDy, sSlopes, sM = {}, {}, {}, {}

--------------------------------------------------------------------------------
-- PURE FORMATTERS, AXIS TICK GENERATOR & MONOTONE CURVE ENGINE
--------------------------------------------------------------------------------
function Dashboard.FormatAxisMoney(copper, spanV)
    if copper == nil then
        return ""
    end
    copper = WGH.Utils.Round(copper)
    spanV = spanV or 0
    if copper >= 10000000 and spanV >= 200000 then
        return string.format("%d%s", WGH.Utils.Round(copper / 10000), ICON_GOLD)
    elseif copper >= 100000 and spanV >= 5000 then
        local totalSilver = WGH.Utils.Round(copper / 100)
        local g = math.floor(totalSilver / 100)
        local s = totalSilver % 100
        return string.format("%d%s %d%s", g, ICON_GOLD, s, ICON_SILVER)
    end
    return WGH.Utils.FormatMoney(copper)
end

local function SnapToLocalClockBoundary(ts, stepHours, stepDays)
    if date and time then
        local okD, d = pcall(date, "*t", ts)
        if okD and type(d) == "table" then
            d.sec = 0
            d.min = 0
            if stepDays and stepDays >= 1 then
                d.hour = 0
                d.day = d.day + 1
            else
                local sh = stepHours or 4
                d.hour = (math.floor(d.hour / sh) + 1) * sh
            end
            local okT, snapped = pcall(time, d)
            if okT and type(snapped) == "number" and snapped > ts then
                return snapped
            end
        end
    end
    local stepSec = (stepDays and stepDays >= 1) and (stepDays * 86400) or ((stepHours or 4) * 3600)
    return (math.floor(ts / stepSec) + 1) * stepSec
end

local function FormatXTickLabel(ts, spanT, isEndpoint, isPureTimeAxis)
    if not date then
        return tostring(ts)
    end
    if isPureTimeAxis then
        return date("%H:%M", ts)
    end
    if spanT <= (2 * 86400) then
        if isEndpoint then
            return date("%m/%d %H:%M", ts)
        end
        local okD, d = pcall(date, "*t", ts)
        if okD and type(d) == "table" and d.hour == 0 and d.min == 0 then
            return date("%m/%d", ts)
        end
        return date("%H:%M", ts)
    elseif spanT <= (240 * 86400) then
        return date("%m/%d", ts)
    end
    return date("%Y-%m", ts)
end

-- Returns an ordered list of `{ x, ts, label, align, isInterior }` X-axis markers guaranteed not to overlap
function Dashboard.ComputeXAxisTicks(minT, maxT, days, plotLeft, plotWidth)
    local spanT = math.max(1, maxT - minT)
    local isPureTimeAxis = (days == 1) or (spanT <= 90000)
    local minSpacingPx = isPureTimeAxis and 48 or 62
    local candidates = {}

    if spanT <= (2 * 86400) then
        local stepHours = (spanT <= 21600 and 1) or (spanT <= 108000 and 4) or 6
        local stepSec = stepHours * 3600
        local cur = SnapToLocalClockBoundary(minT, stepHours, nil)
        local guard = 0
        while cur < maxT and guard < 32 do
            candidates[#candidates + 1] = cur
            cur = cur + stepSec
            guard = guard + 1
        end
    elseif (days == 7) or spanT <= (10 * 86400) then
        local cur = SnapToLocalClockBoundary(minT, nil, 1)
        local guard = 0
        while cur < maxT and guard < 20 do
            candidates[#candidates + 1] = cur
            cur = cur + 86400
            guard = guard + 1
        end
    elseif (days == 30) or spanT <= (45 * 86400) then
        local stepSec = 5 * 86400
        local cur = SnapToLocalClockBoundary(minT, nil, 1)
        -- Align so the final step lands cleanly near maxT
        local remDays = math.floor((maxT - cur) / 86400) % 5
        cur = cur + (remDays * 86400)
        local guard = 0
        while cur < maxT and guard < 20 do
            candidates[#candidates + 1] = cur
            cur = cur + stepSec
            guard = guard + 1
        end
    else
        local intervals = 6
        for k = 1, intervals - 1 do
            candidates[#candidates + 1] = math.floor(minT + (spanT * (k / intervals)))
        end
    end

    local ticks = {}
    ticks[1] = {
        x = plotLeft,
        ts = minT,
        label = FormatXTickLabel(minT, spanT, true, isPureTimeAxis),
        align = "LEFT",
        isInterior = false,
    }

    local rightX = plotLeft + plotWidth
    local minDistFromRight = isPureTimeAxis and 48 or ((spanT <= (2 * 86400)) and (minSpacingPx + 28) or (minSpacingPx + 10))
    for _, ts in ipairs(candidates) do
        local px = plotLeft + ((ts - minT) / spanT) * plotWidth
        local prev = ticks[#ticks]
        local minDistFromLeft = isPureTimeAxis and 48 or ((prev.align == "LEFT") and (minSpacingPx + 14) or minSpacingPx)
        if (px - prev.x) >= minDistFromLeft and (rightX - px) >= minDistFromRight then
            ticks[#ticks + 1] = {
                x = px,
                ts = ts,
                label = FormatXTickLabel(ts, spanT, false, isPureTimeAxis),
                align = "CENTER",
                isInterior = true,
            }
        end
    end

    ticks[#ticks + 1] = {
        x = rightX,
        ts = maxT,
        label = FormatXTickLabel(maxT, spanT, true, isPureTimeAxis),
        align = "RIGHT",
        isInterior = false,
    }
    return ticks
end

function Dashboard.ExtractPointValue(pt, mode)
    if not pt then
        return 0
    end
    if mode == "ASSETS" then
        return pt.assets or pt.total or pt.gold or 0
    elseif mode == true or mode == "TOTAL" then
        return pt.total or pt.gold or 0
    end
    return pt.gold or 0
end

-- Merges sub-pixel bursts while keeping idle-gap step corners crisp, coalescing flat horizontal runs into 1 segment
function Dashboard.BuildSmoothCurvePixels(series, useTotal, minT, spanT, minV, spanV, plotLeft, plotBottom, plotWidth, plotHeight, outX, outY)
    outX = WGH.Utils.Wipe(outX or {})
    outY = WGH.Utils.Wipe(outY or {})
    WGH.Utils.Wipe(sRawX)
    WGH.Utils.Wipe(sRawY)

    local prevTs, prevVal = nil, nil
    for _, pt in ipairs(series) do
        local v = Dashboard.ExtractPointValue(pt, useTotal)
        local ts = pt.ts or minT
        -- Insert virtual flat carry-forward anchor before any jump following a >= 30m idle/offline stretch
        if prevTs and (ts - prevTs) >= VIRTUAL_IDLE_GAP_SEC and math.abs(v - prevVal) >= 100 then
            local anchorTs = math.max(prevTs + 1, ts - 60)
            local axFrac = math.max(0, math.min(1, (anchorTs - minT) / spanT))
            local ayFrac = (prevVal - minV) / spanV
            sRawX[#sRawX + 1] = plotLeft + axFrac * plotWidth
            sRawY[#sRawY + 1] = plotBottom + ayFrac * plotHeight
        end
        local xFrac = (#series == 1) and 0.5 or math.max(0, math.min(1, (ts - minT) / spanT))
        local yFrac = (v - minV) / spanV
        sRawX[#sRawX + 1] = plotLeft + xFrac * plotWidth
        sRawY[#sRawY + 1] = plotBottom + yFrac * plotHeight
        prevTs, prevVal = ts, v
    end

    local rawCount = #sRawX
    if rawCount <= 1 then
        if rawCount == 1 then
            outX[1], outY[1] = sRawX[1], sRawY[1]
        end
        return outX, outY
    end

    -- 1. Consolidate points closer than 12px horizontally unless there is a sharp vertical step (>= 8px)
    WGH.Utils.Wipe(sCtrlX)
    WGH.Utils.Wipe(sCtrlY)
    sCtrlX[1] = sRawX[1]
    sCtrlY[1] = sRawY[1]
    local bucketSumX, bucketSumY, bucketCount = 0, 0, 0
    local MIN_BUCKET_PX = 12

    for i = 2, rawCount - 1 do
        local x, y = sRawX[i], sRawY[i]
        local refY = (bucketCount > 0) and (bucketSumY / bucketCount) or sCtrlY[#sCtrlY]
        local sharpJump = math.abs(y - refY) >= 8
        if bucketCount == 0 then
            if (not sharpJump) and (x - sCtrlX[#sCtrlX]) < MIN_BUCKET_PX then
                bucketSumX, bucketSumY, bucketCount = x, y, 1
            else
                if x <= sCtrlX[#sCtrlX] then x = sCtrlX[#sCtrlX] + 0.5 end
                sCtrlX[#sCtrlX + 1] = x
                sCtrlY[#sCtrlY + 1] = y
            end
        else
            local avgX = bucketSumX / bucketCount
            if (not sharpJump) and (x - avgX) < MIN_BUCKET_PX then
                bucketSumX = bucketSumX + x
                bucketSumY = bucketSumY + y
                bucketCount = bucketCount + 1
            else
                if avgX <= sCtrlX[#sCtrlX] then avgX = sCtrlX[#sCtrlX] + 0.5 end
                sCtrlX[#sCtrlX + 1] = avgX
                sCtrlY[#sCtrlY + 1] = bucketSumY / bucketCount
                if sharpJump then
                    if x <= sCtrlX[#sCtrlX] then x = sCtrlX[#sCtrlX] + 0.5 end
                    sCtrlX[#sCtrlX + 1] = x
                    sCtrlY[#sCtrlY + 1] = y
                    bucketCount = 0
                else
                    bucketSumX, bucketSumY, bucketCount = x, y, 1
                end
            end
        end
    end
    if bucketCount > 0 then
        local avgX = bucketSumX / bucketCount
        if (sRawX[rawCount] - avgX) >= 5 and avgX > sCtrlX[#sCtrlX] then
            sCtrlX[#sCtrlX + 1] = avgX
            sCtrlY[#sCtrlY + 1] = bucketSumY / bucketCount
        end
    end
    if sRawX[rawCount] <= sCtrlX[#sCtrlX] then
        sCtrlX[#sCtrlX] = sRawX[rawCount]
        sCtrlY[#sCtrlY] = sRawY[rawCount]
    else
        sCtrlX[#sCtrlX + 1] = sRawX[rawCount]
        sCtrlY[#sCtrlY + 1] = sRawY[rawCount]
    end

    local n = #sCtrlX
    if n == 2 then
        outX[1], outY[1] = sCtrlX[1], sCtrlY[1]
        outX[2], outY[2] = sCtrlX[2], sCtrlY[2]
        return outX, outY
    end

    -- 2. Fritsch-Carlson monotone tangents (zero overshoot past local min/max)
    WGH.Utils.Wipe(sDx)
    WGH.Utils.Wipe(sDy)
    WGH.Utils.Wipe(sSlopes)
    WGH.Utils.Wipe(sM)

    for i = 1, n - 1 do
        sDx[i] = math.max(0.001, sCtrlX[i + 1] - sCtrlX[i])
        sDy[i] = sCtrlY[i + 1] - sCtrlY[i]
        sSlopes[i] = sDy[i] / sDx[i]
    end

    sM[1] = sSlopes[1]
    sM[n] = sSlopes[n - 1]
    for i = 2, n - 1 do
        if sSlopes[i - 1] * sSlopes[i] <= 0 then
            sM[i] = 0
        else
            sM[i] = (sSlopes[i - 1] + sSlopes[i]) * 0.5
        end
    end
    for i = 1, n - 1 do
        if sSlopes[i] == 0 then
            sM[i] = 0
            sM[i + 1] = 0
        else
            local a = sM[i] / sSlopes[i]
            local b = sM[i + 1] / sSlopes[i]
            local sq = a * a + b * b
            if sq > 9 then
                local tau = 3 / math.sqrt(sq)
                sM[i] = tau * a * sSlopes[i]
                sM[i + 1] = tau * b * sSlopes[i]
            end
        end
    end

    -- 3. Sample Hermite segments (~5px steps on curves, 1 single segment on flat horizontal stretches!)
    outX[1] = sCtrlX[1]
    outY[1] = sCtrlY[1]
    local minPy = plotBottom
    local maxPy = plotBottom + plotHeight

    for i = 1, n - 1 do
        local h = sDx[i]
        local x0, y0 = sCtrlX[i], sCtrlY[i]
        local y1 = sCtrlY[i + 1]
        local m0, m1 = sM[i], sM[i + 1]
        if math.abs(y1 - y0) < 0.25 and math.abs(m0) < 0.01 and math.abs(m1) < 0.01 then
            outX[#outX + 1] = x0 + h
            outY[#outY + 1] = y1
        else
            local steps = math.max(2, math.min(18, math.ceil(h / 5)))
            for s = 1, steps do
                local t = s / steps
                local t2 = t * t
                local t3 = t2 * t
                local h00 = 2 * t3 - 3 * t2 + 1
                local h10 = t3 - 2 * t2 + t
                local h01 = -2 * t3 + 3 * t2
                local h11 = t3 - t2
                local px = x0 + t * h
                local py = h00 * y0 + h10 * h * m0 + h01 * y1 + h11 * h * m1
                if py < minPy then py = minPy elseif py > maxPy then py = maxPy end
                outX[#outX + 1] = px
                outY[#outY + 1] = py
            end
        end
    end

    return outX, outY
end

-- Binary-searches the drawn curve & underlying snapshot series at horizontal pixel `hoverX`
function Dashboard.SampleHoverAtPixelX(hoverX, series, curveX, curveY, useTotal, minT, spanT, minV, spanV, plotLeft, plotBottom, plotWidth, plotHeight)
    if not series or #series == 0 or not curveX or #curveX == 0 then
        return nil
    end

    local relX = math.max(0, math.min(plotWidth, hoverX - plotLeft))
    local hoverTs = minT + (relX / plotWidth) * spanT

    -- 1. Interpolate Y along the visible curve via binary search
    local curveYAtX = curveY[1]
    local cn = #curveX
    if cn == 1 or hoverX <= curveX[1] then
        hoverX = curveX[1]
        curveYAtX = curveY[1]
    elseif hoverX >= curveX[cn] then
        hoverX = curveX[cn]
        curveYAtX = curveY[cn]
    else
        local lo, hi = 1, cn
        while (hi - lo) > 1 do
            local mid = math.floor((lo + hi) * 0.5)
            if curveX[mid] <= hoverX then
                lo = mid
            else
                hi = mid
            end
        end
        local segW = math.max(0.001, curveX[hi] - curveX[lo])
        local frac = math.max(0, math.min(1, (hoverX - curveX[lo]) / segW))
        curveYAtX = curveY[lo] + frac * (curveY[hi] - curveY[lo])
    end

    -- 2. Find carry-forward snapshot & snap to nearest real transaction snapshot if within 5px
    local loS, hiS = 1, #series
    while loS < hiS do
        local mid = math.ceil((loS + hiS) * 0.5)
        if (series[mid].ts or 0) <= hoverTs then
            loS = mid
        else
            hiS = mid - 1
        end
    end
    local carryPt = series[loS] or series[1]

    local snapPt = nil
    local bestPxDist = 5.5
    for idx = math.max(1, loS - 1), math.min(#series, loS + 2) do
        local pt = series[idx]
        local px = (#series == 1) and (plotLeft + plotWidth * 0.5)
            or (plotLeft + math.max(0, math.min(1, ((pt.ts or minT) - minT) / spanT)) * plotWidth)
        local dist = math.abs(px - hoverX)
        if dist <= bestPxDist then
            bestPxDist = dist
            snapPt = pt
        end
    end

    local refPt = snapPt or carryPt
    local ptGold = refPt and (refPt.gold or 0) or 0
    local ptTotal = refPt and (refPt.total or ptGold) or ptGold
    local ptAssets = refPt and (refPt.assets or ptTotal) or ptTotal
    local ptPrimary = Dashboard.ExtractPointValue(refPt, useTotal)
    local ptExpectedY = plotBottom + ((ptPrimary - minV) / spanV) * plotHeight

    local dispGold, dispTotal, dispAssets, dispTs
    if snapPt then
        dispTs = snapPt.ts or hoverTs
        dispGold = ptGold
        dispTotal = ptTotal
        dispAssets = ptAssets
        hoverX = (#series == 1) and (plotLeft + plotWidth * 0.5)
            or (plotLeft + math.max(0, math.min(1, (dispTs - minT) / spanT)) * plotWidth)
        curveYAtX = ptExpectedY
    elseif math.abs(curveYAtX - ptExpectedY) <= 1.75 then
        -- Flat carry-forward stretch: preserve exact down-to-the-copper snapshot value!
        dispTs = hoverTs
        dispGold = ptGold
        dispTotal = ptTotal
        dispAssets = ptAssets
    else
        -- Smooth ramp between close points: match displayed value to exact curve height
        dispTs = hoverTs
        local interpVal = WGH.Utils.Round(minV + ((curveYAtX - plotBottom) / plotHeight) * spanV)
        local ahDiff = math.max(0, ptTotal - ptGold)
        local stockDiff = math.max(0, ptAssets - ptTotal)
        if useTotal == "ASSETS" then
            dispAssets = interpVal
            dispTotal = math.max(0, interpVal - stockDiff)
            dispGold = math.max(0, dispTotal - ahDiff)
        elseif useTotal == true or useTotal == "TOTAL" then
            dispTotal = interpVal
            dispGold = math.max(0, interpVal - ahDiff)
            dispAssets = dispTotal + stockDiff
        else
            dispGold = interpVal
            dispTotal = interpVal + ahDiff
            dispAssets = dispTotal + stockDiff
        end
    end

    local outPrimary = dispGold
    if useTotal == "ASSETS" then
        outPrimary = dispAssets
    elseif useTotal == true or useTotal == "TOTAL" then
        outPrimary = dispTotal
    end

    return {
        x = hoverX,
        y = curveYAtX,
        ts = dispTs,
        gold = dispGold,
        total = dispTotal,
        assets = dispAssets,
        primary = outPrimary,
    }
end
