local _, ns = ...
local WGH = ns.WGH

local Dashboard = WGH:GetModule("Dashboard")

local ICON_GOLD   = "|TInterface\\MoneyFrame\\UI-GoldIcon:12:12:2:0|t"
local ICON_SILVER = "|TInterface\\MoneyFrame\\UI-SilverIcon:12:12:2:0|t"

local PLOT_LEFT   = 100
local PLOT_BOTTOM = 24
local PLOT_WIDTH  = 618
local PLOT_HEIGHT = 116
local VIRTUAL_IDLE_GAP_SEC = 1800 -- >= 30m idle gap renders flat before jumping instead of diagonal ramp

local graphFrame, graphTitle, graphEmptyText
local graphYMax, graphYMid, graphYMin
local graphXTicks = {}
local graphVGridLines = {}
local graphLines = {}
local graphGlowLines = {}
local graphDots = {}
local plotHitBox = nil
local hoverVLine, hoverHLine, hoverRing, hoverDot

-- Reused scratch arrays for zero-allocation curve building & hover scrubbing
local sRawX, sRawY = {}, {}
local sCtrlX, sCtrlY = {}, {}
local sDx, sDy, sSlopes, sM = {}, {}, {}, {}
local activeCurveX, activeCurveY = {}, {}
local activeSeries = nil
local activeUseTotal = false
local activeMinT, activeMaxT = 0, 1
local activeMinV, activeSpanV = 0, 1
local activeStartVal = 0
local activeRangeTag = "24h"
local lastHoverRelX = -999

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

-- Merges sub-pixel bursts while keeping idle-gap step corners crisp, coalescing flat horizontal runs into 1 segment
function Dashboard.BuildSmoothCurvePixels(series, useTotal, minT, spanT, minV, spanV, plotLeft, plotBottom, plotWidth, plotHeight, outX, outY)
    outX = WGH.Utils.Wipe(outX or {})
    outY = WGH.Utils.Wipe(outY or {})
    WGH.Utils.Wipe(sRawX)
    WGH.Utils.Wipe(sRawY)

    local prevTs, prevVal = nil, nil
    for _, pt in ipairs(series) do
        local v = useTotal and (pt.total or pt.gold or 0) or (pt.gold or 0)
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
    local ptPrimary = useTotal and ptTotal or ptGold
    local ptExpectedY = plotBottom + ((ptPrimary - minV) / spanV) * plotHeight

    local dispGold, dispTotal, dispTs
    if snapPt then
        dispTs = snapPt.ts or hoverTs
        dispGold = ptGold
        dispTotal = ptTotal
        hoverX = (#series == 1) and (plotLeft + plotWidth * 0.5)
            or (plotLeft + math.max(0, math.min(1, (dispTs - minT) / spanT)) * plotWidth)
        curveYAtX = ptExpectedY
    elseif math.abs(curveYAtX - ptExpectedY) <= 1.75 then
        -- Flat carry-forward stretch: preserve exact down-to-the-copper snapshot value!
        dispTs = hoverTs
        dispGold = ptGold
        dispTotal = ptTotal
    else
        -- Smooth ramp between close points: match displayed value to exact curve height
        dispTs = hoverTs
        local interpVal = WGH.Utils.Round(minV + ((curveYAtX - plotBottom) / plotHeight) * spanV)
        local ahDiff = math.max(0, ptTotal - ptGold)
        if useTotal then
            dispTotal = interpVal
            dispGold = math.max(0, interpVal - ahDiff)
        else
            dispGold = interpVal
            dispTotal = interpVal + ahDiff
        end
    end

    return {
        x = hoverX,
        y = curveYAtX,
        ts = dispTs,
        gold = dispGold,
        total = dispTotal,
        primary = useTotal and dispTotal or dispGold,
    }
end

--------------------------------------------------------------------------------
-- INTERACTIVE GRAPH WIDGET & HOVER CROSSHAIR OVERLAY
--------------------------------------------------------------------------------
local function HideGraphHoverOverlay()
    lastHoverRelX = -999
    if hoverVLine then hoverVLine:Hide() end
    if hoverHLine then hoverHLine:Hide() end
    if hoverRing then hoverRing:Hide() end
    if hoverDot then hoverDot:Hide() end
    if GameTooltip and plotHitBox and GameTooltip:IsOwned(plotHitBox) then
        GameTooltip:Hide()
    end
end

local function OnPlotHoverUpdate()
    if not (graphFrame and plotHitBox and activeSeries and #activeSeries > 0 and #activeCurveX > 0) then
        HideGraphHoverOverlay()
        return
    end
    if not GetCursorPosition then
        return
    end
    local scale = graphFrame:GetEffectiveScale() or 1
    local cx = GetCursorPosition() / scale
    local gfLeft = graphFrame:GetLeft()
    if not gfLeft then
        return
    end

    local relX = math.max(0, math.min(PLOT_WIDTH, cx - (gfLeft + PLOT_LEFT)))
    if math.abs(relX - lastHoverRelX) < 0.4 then
        return
    end
    lastHoverRelX = relX

    local sample = Dashboard.SampleHoverAtPixelX(
        PLOT_LEFT + relX, activeSeries, activeCurveX, activeCurveY,
        activeUseTotal, activeMinT, activeMaxT - activeMinT, activeMinV, activeSpanV,
        PLOT_LEFT, PLOT_BOTTOM, PLOT_WIDTH, PLOT_HEIGHT
    )
    if not sample then
        HideGraphHoverOverlay()
        return
    end

    hoverVLine:ClearAllPoints()
    hoverVLine:SetPoint("BOTTOMLEFT", graphFrame, "BOTTOMLEFT", sample.x, PLOT_BOTTOM)
    hoverVLine:Show()

    local hWidth = math.max(1, sample.x - PLOT_LEFT)
    hoverHLine:ClearAllPoints()
    hoverHLine:SetPoint("BOTTOMLEFT", graphFrame, "BOTTOMLEFT", PLOT_LEFT, sample.y)
    hoverHLine:SetWidth(hWidth)
    hoverHLine:Show()

    hoverRing:ClearAllPoints()
    hoverRing:SetPoint("CENTER", graphFrame, "BOTTOMLEFT", sample.x, sample.y)
    hoverRing:Show()

    hoverDot:ClearAllPoints()
    hoverDot:SetPoint("CENTER", graphFrame, "BOTTOMLEFT", sample.x, sample.y)
    hoverDot:Show()

    if GameTooltip then
        GameTooltip:SetOwner(plotHitBox, "ANCHOR_NONE")
        GameTooltip:ClearAllPoints()
        if relX > (PLOT_WIDTH * 0.62) then
            GameTooltip:SetPoint("BOTTOMRIGHT", hoverDot, "TOPLEFT", -10, 8)
        else
            GameTooltip:SetPoint("BOTTOMLEFT", hoverDot, "TOPRIGHT", 10, 8)
        end

        local timeText = date and date("%b %d, %H:%M", sample.ts) or tostring(sample.ts)
        GameTooltip:AddLine(timeText, 1.0, 0.84, 0.25)

        local ahPart = math.max(0, sample.total - sample.gold)
        if activeUseTotal then
            GameTooltip:AddDoubleLine("Total (Gold + AH):", WGH.Utils.FormatMoney(sample.total), 0.82, 0.82, 0.82, 1, 1, 1)
            GameTooltip:AddDoubleLine("Liquid Gold:", WGH.Utils.FormatMoney(sample.gold), 0.72, 0.72, 0.72, 1, 1, 1)
            GameTooltip:AddDoubleLine("Active AH Est.:", WGH.Utils.FormatMoney(ahPart), 0.72, 0.72, 0.72, 1, 1, 1)
        else
            GameTooltip:AddDoubleLine("Liquid Gold:", WGH.Utils.FormatMoney(sample.gold), 0.82, 0.82, 0.82, 1, 1, 1)
            if ahPart > 0 then
                GameTooltip:AddDoubleLine("Active AH Est.:", WGH.Utils.FormatMoney(ahPart), 0.65, 0.65, 0.65, 0.9, 0.9, 0.9)
            end
        end

        local delta = sample.primary - activeStartVal
        local pctStr = ""
        if activeStartVal > 0 and delta ~= 0 then
            local pct = WGH.Utils.Round((delta / activeStartVal) * 100)
            pctStr = string.format(" |cffaaaaaa(%s%d%%)|r", delta > 0 and "+" or "", pct)
        end
        GameTooltip:AddDoubleLine(
            "Change (" .. activeRangeTag .. "):",
            WGH.Utils.FormatProfitLoss(delta) .. pctStr,
            0.75, 0.75, 0.75, 1, 1, 1
        )
        GameTooltip:Show()
    end
end

function Dashboard:BuildGraphSection(parentPanel)
    graphFrame = CreateFrame("Frame", nil, parentPanel)
    graphFrame:SetPoint("TOPLEFT", 14, -126)
    graphFrame:SetSize(732, 170)

    local bg = graphFrame:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(0.05, 0.04, 0.03, 0.92)

    local borderTop = graphFrame:CreateTexture(nil, "ARTWORK")
    borderTop:SetPoint("TOPLEFT", 0, 0)
    borderTop:SetPoint("TOPRIGHT", 0, 0)
    borderTop:SetHeight(1)
    borderTop:SetColorTexture(0.45, 0.36, 0.20, 0.85)

    local borderBot = graphFrame:CreateTexture(nil, "ARTWORK")
    borderBot:SetPoint("BOTTOMLEFT", 0, 0)
    borderBot:SetPoint("BOTTOMRIGHT", 0, 0)
    borderBot:SetHeight(1)
    borderBot:SetColorTexture(0.45, 0.36, 0.20, 0.85)

    graphTitle = graphFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    graphTitle:SetPoint("TOPLEFT", 10, -6)
    graphTitle:SetText("|cffffd100Character Net Worth|r")

    -- Subtle horizontal grid lines inside plot area
    for _, yFrac in ipairs({ 0, 0.5, 1 }) do
        local gy = PLOT_BOTTOM + yFrac * PLOT_HEIGHT
        local gl = graphFrame:CreateTexture(nil, "BORDER")
        gl:SetPoint("BOTTOMLEFT", graphFrame, "BOTTOMLEFT", PLOT_LEFT, gy)
        gl:SetSize(PLOT_WIDTH, 1)
        gl:SetColorTexture(0.35, 0.28, 0.16, 0.35)
    end

    graphYMax = graphFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    graphYMax:SetPoint("RIGHT", graphFrame, "BOTTOMLEFT", PLOT_LEFT - 6, PLOT_BOTTOM + PLOT_HEIGHT)
    graphYMax:SetJustifyH("RIGHT")

    graphYMid = graphFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    graphYMid:SetPoint("RIGHT", graphFrame, "BOTTOMLEFT", PLOT_LEFT - 6, PLOT_BOTTOM + (PLOT_HEIGHT * 0.5))
    graphYMid:SetJustifyH("RIGHT")

    graphYMin = graphFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    graphYMin:SetPoint("RIGHT", graphFrame, "BOTTOMLEFT", PLOT_LEFT - 6, PLOT_BOTTOM)
    graphYMin:SetJustifyH("RIGHT")

    graphEmptyText = graphFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    graphEmptyText:SetPoint("CENTER", graphFrame, "CENTER", 42, 0)
    graphEmptyText:SetText("|cffaaaaaaNet worth snapshots record automatically as your gold changes.|r")
    graphEmptyText:Hide()

    -- Hover crosshair, horizontal reference, and highlight dot (zero idle CPU; OnUpdate only runs while hovering)
    hoverVLine = graphFrame:CreateTexture(nil, "OVERLAY", nil, 4)
    hoverVLine:SetSize(1, PLOT_HEIGHT)
    hoverVLine:SetColorTexture(1.0, 0.86, 0.35, 0.55)
    hoverVLine:Hide()

    hoverHLine = graphFrame:CreateTexture(nil, "OVERLAY", nil, 4)
    hoverHLine:SetHeight(1)
    hoverHLine:SetColorTexture(1.0, 0.86, 0.35, 0.24)
    hoverHLine:Hide()

    hoverRing = graphFrame:CreateTexture(nil, "OVERLAY", nil, 5)
    hoverRing:SetSize(10, 10)
    hoverRing:SetColorTexture(0.95, 0.68, 0.12, 0.45)
    hoverRing:Hide()

    hoverDot = graphFrame:CreateTexture(nil, "OVERLAY", nil, 6)
    hoverDot:SetSize(5, 5)
    hoverDot:SetColorTexture(1.0, 0.97, 0.72, 1.0)
    hoverDot:Hide()

    plotHitBox = CreateFrame("Frame", nil, graphFrame)
    plotHitBox:SetPoint("BOTTOMLEFT", graphFrame, "BOTTOMLEFT", PLOT_LEFT, PLOT_BOTTOM)
    plotHitBox:SetSize(PLOT_WIDTH, PLOT_HEIGHT)
    plotHitBox:EnableMouse(true)
    plotHitBox:SetScript("OnEnter", function(self)
        lastHoverRelX = -999
        self:SetScript("OnUpdate", OnPlotHoverUpdate)
        OnPlotHoverUpdate()
    end)
    plotHitBox:SetScript("OnLeave", function(self)
        self:SetScript("OnUpdate", nil)
        HideGraphHoverOverlay()
    end)
    plotHitBox:SetScript("OnHide", function(self)
        self:SetScript("OnUpdate", nil)
        HideGraphHoverOverlay()
    end)
end

local function GetOrCreateXTick(idx)
    if graphXTicks[idx] then
        return graphXTicks[idx]
    end
    local fs = graphFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    fs:SetTextColor(0.65, 0.60, 0.50)
    graphXTicks[idx] = fs
    return fs
end

local function GetOrCreateVGridLine(idx)
    if graphVGridLines[idx] then
        return graphVGridLines[idx]
    end
    local vl = graphFrame:CreateTexture(nil, "BORDER")
    vl:SetSize(1, PLOT_HEIGHT + 3)
    vl:SetColorTexture(0.35, 0.28, 0.16, 0.20)
    graphVGridLines[idx] = vl
    return vl
end

local function GetOrCreateGlowLine(idx)
    if graphGlowLines[idx] then
        return graphGlowLines[idx]
    end
    if graphFrame and graphFrame.CreateLine then
        local line = graphFrame:CreateLine(nil, "ARTWORK")
        line:SetThickness(4.2)
        line:SetColorTexture(0.85, 0.62, 0.12, 0.22)
        graphGlowLines[idx] = line
        return line
    end
    return nil
end

local function GetOrCreateLine(idx)
    if graphLines[idx] then
        return graphLines[idx]
    end
    if graphFrame and graphFrame.CreateLine then
        local line = graphFrame:CreateLine(nil, "OVERLAY")
        line:SetThickness(2.0)
        line:SetColorTexture(0.98, 0.82, 0.26, 0.98)
        graphLines[idx] = line
        return line
    end
    return nil
end

local function GetOrCreateDot(idx)
    if graphDots[idx] then
        return graphDots[idx]
    end
    local dot = graphFrame:CreateTexture(nil, "OVERLAY", nil, 3)
    dot:SetSize(4, 4)
    dot:SetColorTexture(1.0, 0.94, 0.58, 1.0)
    graphDots[idx] = dot
    return dot
end

function Dashboard:RefreshGraph()
    if not graphFrame then
        return
    end
    local ledger = WGH:GetModule("Ledger")
    if not ledger then
        return
    end

    local selectedDays, graphUseTotal, scopeAllChars = self:GetGraphViewState()
    activeUseTotal = graphUseTotal

    HideGraphHoverOverlay()
    for _, l in ipairs(graphLines) do l:Hide() end
    for _, gl in ipairs(graphGlowLines) do gl:Hide() end
    for _, d in ipairs(graphDots) do d:Hide() end
    for _, xt in ipairs(graphXTicks) do xt:Hide() end
    for _, vl in ipairs(graphVGridLines) do vl:Hide() end

    local series, scopeLabel
    if scopeAllChars then
        series = ledger:GetRealmNetWorthSeries(selectedDays)
        scopeLabel = "All Characters"
    else
        local charKey = WGH.Compat.GetCharacterKey()
        series = ledger:GetNetWorthSeries(selectedDays, charKey)
        scopeLabel = WGH.Compat.GetCharacterDisplayName()
    end
    activeSeries = series

    local modeLabel = graphUseTotal and "Gold + Active AH" or "Liquid Gold"
    local firstPt = series[1]
    local lastPt = series[#series]
    local startVal = firstPt and (graphUseTotal and (firstPt.total or firstPt.gold or 0) or (firstPt.gold or 0)) or 0
    local latestVal = lastPt and (graphUseTotal and (lastPt.total or lastPt.gold or 0) or (lastPt.gold or 0)) or (GetMoney and GetMoney() or 0)
    local rangeTag = (selectedDays == 0 and "All") or (selectedDays == 1 and "24h") or (tostring(selectedDays) .. "d")
    activeStartVal = startVal
    activeRangeTag = rangeTag

    local deltaSuffix = ""
    if #series >= 2 then
        local periodDelta = latestVal - startVal
        if periodDelta ~= 0 then
            deltaSuffix = "   |cffaaaaaa(|r" .. WGH.Utils.FormatProfitLoss(periodDelta) .. "|cffaaaaaa)|r"
        end
    end

    graphTitle:SetText(string.format(
        "|cffffd100%s — %s (%s):|r %s%s",
        scopeLabel,
        modeLabel,
        rangeTag,
        WGH.Utils.FormatMoney(latestVal),
        deltaSuffix
    ))

    if #series == 0 then
        WGH.Utils.Wipe(activeCurveX)
        WGH.Utils.Wipe(activeCurveY)
        graphEmptyText:Show()
        graphYMax:SetText("")
        graphYMid:SetText("")
        graphYMin:SetText("")
        return
    end

    graphEmptyText:Hide()

    local now = time()
    local minV, maxV = math.huge, -math.huge
    local minT, maxT
    if selectedDays and selectedDays > 0 then
        minT = now - (selectedDays * 86400)
        maxT = math.max(now, series[#series].ts or now)
    else
        minT = series[1].ts or now
        maxT = math.max(now, series[#series].ts or now)
    end
    for _, pt in ipairs(series) do
        local v = graphUseTotal and (pt.total or pt.gold or 0) or (pt.gold or 0)
        if v < minV then minV = v end
        if v > maxV then maxV = v end
    end
    if minV == maxV then
        local pad = math.max(100, math.floor(minV * 0.05))
        minV = math.max(0, minV - pad)
        maxV = maxV + pad
    end
    local spanV = math.max(1, maxV - minV)
    local spanT = math.max(1, maxT - minT)

    activeMinT, activeMaxT = minT, maxT
    activeMinV, activeSpanV = minV, spanV

    graphYMax:SetText(Dashboard.FormatAxisMoney(maxV, spanV))
    graphYMid:SetText(Dashboard.FormatAxisMoney(WGH.Utils.Round((minV + maxV) * 0.5), spanV))
    graphYMin:SetText(Dashboard.FormatAxisMoney(minV, spanV))

    -- Render multi-tick X-axis time markers + subtle vertical reference gridlines
    local ticks = Dashboard.ComputeXAxisTicks(minT, maxT, selectedDays, PLOT_LEFT, PLOT_WIDTH)
    local vGridIdx = 0
    for idx, tk in ipairs(ticks) do
        local fs = GetOrCreateXTick(idx)
        fs:ClearAllPoints()
        if tk.align == "LEFT" then
            fs:SetPoint("BOTTOMLEFT", graphFrame, "BOTTOMLEFT", tk.x, 6)
            fs:SetJustifyH("LEFT")
        elseif tk.align == "RIGHT" then
            fs:SetPoint("BOTTOMRIGHT", graphFrame, "BOTTOMLEFT", tk.x, 6)
            fs:SetJustifyH("RIGHT")
        else
            fs:SetPoint("BOTTOM", graphFrame, "BOTTOMLEFT", tk.x, 6)
            fs:SetJustifyH("CENTER")
        end
        fs:SetText(tk.label)
        fs:Show()

        if tk.isInterior then
            vGridIdx = vGridIdx + 1
            local vl = GetOrCreateVGridLine(vGridIdx)
            vl:ClearAllPoints()
            vl:SetPoint("BOTTOMLEFT", graphFrame, "BOTTOMLEFT", tk.x, PLOT_BOTTOM - 3)
            vl:Show()
        end
    end

    Dashboard.BuildSmoothCurvePixels(
        series, graphUseTotal, minT, spanT, minV, spanV,
        PLOT_LEFT, PLOT_BOTTOM, PLOT_WIDTH, PLOT_HEIGHT,
        activeCurveX, activeCurveY
    )

    if #activeCurveX == 1 then
        local dot = GetOrCreateDot(1)
        dot:ClearAllPoints()
        dot:SetPoint("CENTER", graphFrame, "BOTTOMLEFT", activeCurveX[1], activeCurveY[1])
        dot:Show()
        return
    end

    for i = 1, #activeCurveX - 1 do
        local x1, y1 = activeCurveX[i], activeCurveY[i]
        local x2, y2 = activeCurveX[i + 1], activeCurveY[i + 1]
        local glow = GetOrCreateGlowLine(i)
        if glow then
            glow:SetStartPoint("BOTTOMLEFT", graphFrame, x1, y1)
            glow:SetEndPoint("BOTTOMLEFT", graphFrame, x2, y2)
            glow:Show()
        end
        local line = GetOrCreateLine(i)
        if line then
            line:SetStartPoint("BOTTOMLEFT", graphFrame, x1, y1)
            line:SetEndPoint("BOTTOMLEFT", graphFrame, x2, y2)
            line:Show()
        end
    end

    local startDot = GetOrCreateDot(1)
    startDot:ClearAllPoints()
    startDot:SetPoint("CENTER", graphFrame, "BOTTOMLEFT", activeCurveX[1], activeCurveY[1])
    startDot:Show()

    local endDot = GetOrCreateDot(2)
    endDot:ClearAllPoints()
    endDot:SetPoint("CENTER", graphFrame, "BOTTOMLEFT", activeCurveX[#activeCurveX], activeCurveY[#activeCurveY])
    endDot:Show()
end
