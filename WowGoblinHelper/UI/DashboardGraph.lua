local _, ns = ...
local WGH = ns.WGH

local Dashboard = WGH:GetModule("Dashboard")

local PLOT_LEFT   = 100
local PLOT_BOTTOM = 24
local PLOT_WIDTH  = 618
local PLOT_HEIGHT = 116

local graphFrame, graphTitle, graphEmptyText
local graphYMax, graphYMid, graphYMin
local graphXTicks = {}
local graphVGridLines = {}
local graphLines = {}
local graphGlowLines = {}
local graphDots = {}
local plotHitBox = nil
local hoverVLine, hoverHLine, hoverRing, hoverDot

local activeCurveX, activeCurveY = {}, {}
local activeSeries = nil
local activeUseTotal = false
local activeMinT, activeMaxT = 0, 1
local activeMinV, activeSpanV = 0, 1
local activeStartVal = 0
local activeRangeTag = "24h"
local lastHoverRelX = -999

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
        local stockPart = math.max(0, (sample.assets or sample.total) - sample.total)
        if activeUseTotal == "ASSETS" then
            GameTooltip:AddDoubleLine("Full Empire Worth:", WGH.Utils.FormatMoney(sample.assets or sample.total), 0.95, 0.85, 0.45, 1, 1, 1)
            GameTooltip:AddDoubleLine("Liquid Gold:", WGH.Utils.FormatMoney(sample.gold), 0.75, 0.75, 0.75, 1, 1, 1)
            GameTooltip:AddDoubleLine("Active AH Est.:", WGH.Utils.FormatMoney(ahPart), 0.75, 0.75, 0.75, 1, 1, 1)
            GameTooltip:AddDoubleLine("Warehouse Stock Est.:", WGH.Utils.FormatMoney(stockPart), 0.75, 0.75, 0.75, 1, 1, 1)
        elseif activeUseTotal == true or activeUseTotal == "TOTAL" then
            GameTooltip:AddDoubleLine("Total (Gold + AH):", WGH.Utils.FormatMoney(sample.total), 0.82, 0.82, 0.82, 1, 1, 1)
            GameTooltip:AddDoubleLine("Liquid Gold:", WGH.Utils.FormatMoney(sample.gold), 0.72, 0.72, 0.72, 1, 1, 1)
            GameTooltip:AddDoubleLine("Active AH Est.:", WGH.Utils.FormatMoney(ahPart), 0.72, 0.72, 0.72, 1, 1, 1)
            if stockPart > 0 then
                GameTooltip:AddDoubleLine("Warehouse Stock Est.:", WGH.Utils.FormatMoney(stockPart), 0.65, 0.65, 0.65, 0.9, 0.9, 0.9)
            end
        else
            GameTooltip:AddDoubleLine("Liquid Gold:", WGH.Utils.FormatMoney(sample.gold), 0.82, 0.82, 0.82, 1, 1, 1)
            if ahPart > 0 then
                GameTooltip:AddDoubleLine("Active AH Est.:", WGH.Utils.FormatMoney(ahPart), 0.65, 0.65, 0.65, 0.9, 0.9, 0.9)
            end
            if stockPart > 0 then
                GameTooltip:AddDoubleLine("Warehouse Stock Est.:", WGH.Utils.FormatMoney(stockPart), 0.65, 0.65, 0.65, 0.9, 0.9, 0.9)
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

function Dashboard:BuildGraphSection(parentPanel, topOffset)
    graphFrame = CreateFrame("Frame", nil, parentPanel)
    graphFrame:SetPoint("TOPLEFT", 14, topOffset or -126)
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

    local modeLabel = "Liquid Gold"
    if graphUseTotal == "ASSETS" then
        modeLabel = "Full Empire (Gold + AH + Stock)"
    elseif graphUseTotal == true or graphUseTotal == "TOTAL" then
        modeLabel = "Gold + Active AH"
    end
    local firstPt = series[1]
    local lastPt = series[#series]
    local startVal = firstPt and Dashboard.ExtractPointValue(firstPt, graphUseTotal) or 0
    local latestVal = lastPt and Dashboard.ExtractPointValue(lastPt, graphUseTotal) or (GetMoney and GetMoney() or 0)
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
        local v = Dashboard.ExtractPointValue(pt, graphUseTotal)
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
