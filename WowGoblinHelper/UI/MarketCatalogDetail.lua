local _, ns = ...
local WGH = ns.WGH
local MarketCatalogView = WGH:GetModule("MarketCatalogView")

local SPARK_PAD_X = 7
local SPARK_PAD_Y = 7
local SPARK_PLOT_W = 292
local SPARK_PLOT_H = 52

local QUALITY_HEX = {
    [0] = "9d9d9d",
    [1] = "ffffff",
    [2] = "1eff00",
    [3] = "0070dd",
    [4] = "a335ee",
    [5] = "ff8000",
    [6] = "e6cc80",
}

local detailCard = nil
local detailIconBtn = nil
local detailIconTex = nil
local detailTitleText = nil
local detailLine1Text = nil
local detailLine2Text = nil
local detailLine3Text = nil

local sparkHeaderLeft = nil
local sparkHeaderRight = nil
local sparkPlot = nil
local sparkEmptyText = nil
local sparkLines = {}
local sparkGlowLines = {}
local sparkDots = {}
local sparkHoverLine = nil
local sparkHoverDot = nil

local activeSparkPoints = nil
local activeSparkCoordsX = {}
local activeSparkCoordsY = {}
local activeSparkSummaryRight = ""
local activeSelectedRow = nil

--------------------------------------------------------------------------------
-- DETAIL CARD FORMATTERS & MINI-SPARKLINE RENDERER
--------------------------------------------------------------------------------
local function FormatOwnedSummary(detail)
    if not detail or (detail.ownedTotal or 0) <= 0 then
        return "|cff7777770|r"
    end
    local parts = {}
    if (detail.ownedBags or 0) > 0 then parts[#parts + 1] = detail.ownedBags .. " bags" end
    if (detail.ownedBank or 0) > 0 then parts[#parts + 1] = detail.ownedBank .. " bank" end
    if (detail.ownedAH or 0) > 0 then parts[#parts + 1] = detail.ownedAH .. " AH" end
    if #parts > 0 then
        return string.format("|cffffffff%d|r |cffaaaaaa(%s)|r", detail.ownedTotal, table.concat(parts, ", "))
    end
    return "|cffffffff" .. tostring(detail.ownedTotal) .. "|r"
end

local function FormatTrendDelta(detail)
    if not detail or not detail.points or #detail.points == 0 then
        return ""
    end
    if #detail.points == 1 or detail.changePct == nil then
        return "|cffaaaaaa1d snapshot|r"
    end
    local pct = WGH.Utils.Round(detail.changePct)
    if pct > 0 then
        return string.format("|cff44ff44+%d%%|r", pct)
    elseif pct < 0 then
        return string.format("|cffff6666%d%%|r", pct)
    end
    return "|cffcccccc0% (flat)|r"
end

local function AcquireSparkSegment(pool, parent, layer, thickness)
    local idx = #pool + 1
    local ln = parent:CreateLine(nil, layer)
    ln:SetThickness(thickness)
    pool[idx] = ln
    return ln
end

local function AcquireSparkDot(idx, parent)
    local d = sparkDots[idx]
    if not d then
        d = parent:CreateTexture(nil, "OVERLAY")
        d:SetSize(4, 4)
        sparkDots[idx] = d
    end
    return d
end

local function HideSparkPrimitives()
    for i = 1, #sparkLines do sparkLines[i]:Hide() end
    for i = 1, #sparkGlowLines do sparkGlowLines[i]:Hide() end
    for i = 1, #sparkDots do sparkDots[i]:Hide() end
    if sparkHoverLine then sparkHoverLine:Hide() end
    if sparkHoverDot then sparkHoverDot:Hide() end
end

local function RenderMiniSparkline(detail)
    if not sparkPlot then
        return
    end
    HideSparkPrimitives()
    WGH.Utils.Wipe(activeSparkCoordsX)
    WGH.Utils.Wipe(activeSparkCoordsY)

    local pts = detail and detail.points or nil
    activeSparkPoints = pts

    if not detail or not pts or #pts == 0 then
        sparkHeaderLeft:SetText("|cffffd100Daily Price Trend|r")
        activeSparkSummaryRight = ""
        sparkHeaderRight:SetText("")
        sparkEmptyText:SetText("|cff777777Select an item to view price history.|r")
        sparkEmptyText:Show()
        return
    end

    local n = #pts
    sparkHeaderLeft:SetText(string.format("|cffffd100Price Trend|r |cffaaaaaa(%s, %dd)|r", detail.trendSourceLabel or "AH", n))
    activeSparkSummaryRight = FormatTrendDelta(detail)
    sparkHeaderRight:SetText(activeSparkSummaryRight)

    local usableW = SPARK_PLOT_W - (SPARK_PAD_X * 2)
    local usableH = SPARK_PLOT_H - (SPARK_PAD_Y * 2)

    if n == 1 then
        sparkEmptyText:SetText("|cff8888881 day recorded — future daily scans build trend|r")
        sparkEmptyText:Show()
        local cx = SPARK_PAD_X + (usableW * 0.5)
        local cy = SPARK_PAD_Y + (usableH * 0.5)
        activeSparkCoordsX[1] = cx
        activeSparkCoordsY[1] = cy

        local baseLine = sparkLines[1] or AcquireSparkSegment(sparkLines, sparkPlot, "ARTWORK", 1.2)
        baseLine:SetColorTexture(0.95, 0.78, 0.25, 0.35)
        baseLine:SetStartPoint("BOTTOMLEFT", SPARK_PAD_X, cy)
        baseLine:SetEndPoint("BOTTOMLEFT", SPARK_PAD_X + usableW, cy)
        baseLine:Show()

        local dot = AcquireSparkDot(1, sparkPlot)
        dot:ClearAllPoints()
        dot:SetPoint("CENTER", sparkPlot, "BOTTOMLEFT", cx, cy)
        dot:SetColorTexture(1.0, 0.85, 0.30, 1.0)
        dot:Show()
        return
    end

    sparkEmptyText:Hide()
    local minK = pts[1].dayKey
    local maxK = pts[n].dayKey
    local spanK = math.max(1, maxK - minK)

    local lowP = detail.lowPrice or pts[1].price
    local highP = detail.highPrice or lowP
    local spanP = highP - lowP
    local padP = (spanP > 0) and (spanP * 0.10) or math.max(1, lowP * 0.05)
    local minV = lowP - padP
    local fullSpanV = math.max(1, (highP + padP) - minV)

    for i = 1, n do
        local rx = (pts[i].dayKey - minK) / spanK
        local ry = (pts[i].price - minV) / fullSpanV
        activeSparkCoordsX[i] = SPARK_PAD_X + (rx * usableW)
        activeSparkCoordsY[i] = SPARK_PAD_Y + (ry * usableH)
    end

    local lr, lg, lb = 0.96, 0.79, 0.26
    if pts[n].price > pts[1].price then
        lr, lg, lb = 0.35, 0.92, 0.48
    elseif pts[n].price < pts[1].price then
        lr, lg, lb = 0.96, 0.74, 0.26
    end

    for i = 1, n - 1 do
        local x1, y1 = activeSparkCoordsX[i], activeSparkCoordsY[i]
        local x2, y2 = activeSparkCoordsX[i + 1], activeSparkCoordsY[i + 1]

        local glow = sparkGlowLines[i] or AcquireSparkSegment(sparkGlowLines, sparkPlot, "BORDER", 4.0)
        glow:SetColorTexture(lr, lg, lb, 0.18)
        glow:SetStartPoint("BOTTOMLEFT", x1, y1)
        glow:SetEndPoint("BOTTOMLEFT", x2, y2)
        glow:Show()

        local seg = sparkLines[i] or AcquireSparkSegment(sparkLines, sparkPlot, "ARTWORK", 1.7)
        seg:SetColorTexture(lr, lg, lb, 0.95)
        seg:SetStartPoint("BOTTOMLEFT", x1, y1)
        seg:SetEndPoint("BOTTOMLEFT", x2, y2)
        seg:Show()
    end

    for i = 1, n do
        local dot = AcquireSparkDot(i, sparkPlot)
        dot:ClearAllPoints()
        dot:SetPoint("CENTER", sparkPlot, "BOTTOMLEFT", activeSparkCoordsX[i], activeSparkCoordsY[i])
        local p = pts[i].price
        if p == lowP and lowP ~= highP then
            dot:SetColorTexture(0.30, 1.0, 0.45, 1.0)
        elseif p == highP and lowP ~= highP then
            dot:SetColorTexture(1.0, 0.84, 0.25, 1.0)
        else
            dot:SetColorTexture(0.92, 0.86, 0.68, 0.85)
        end
        dot:Show()
    end
end

function MarketCatalogView:RepaintSelectedHeader()
    if activeSelectedRow and detailTitleText and detailIconTex then
        local hex = QUALITY_HEX[activeSelectedRow.quality or 1] or "ffffff"
        detailIconTex:SetTexture(activeSelectedRow.icon or "Interface\\Icons\\INV_Misc_QuestionMark")
        detailTitleText:SetText(string.format("|cff%s[%s]|r  |cff777777#%d|r", hex, tostring(activeSelectedRow.name or "?"), activeSelectedRow.itemID))
    end
end

function MarketCatalogView:UpdateSelectedDetail(rowEntry)
    activeSelectedRow = rowEntry
    if not detailCard then
        return
    end
    if not rowEntry then
        detailIconTex:SetTexture("Interface\\Icons\\INV_Misc_QuestionMark")
        detailTitleText:SetText("|cff888888No matching cached items|r")
        detailLine1Text:SetText("|cff777777Run a Full AH Scan or Quick Scan at the Auction House to populate prices.|r")
        detailLine2Text:SetText("")
        detailLine3Text:SetText("")
        RenderMiniSparkline(nil)
        return
    end

    local sourceFilter = (self.GetActiveSourceFilter and self:GetActiveSourceFilter()) or "ALL"
    local mc = WGH:GetModule("MarketCatalog")
    local detail = mc and mc:BuildItemTrendDetail(rowEntry.itemID, sourceFilter) or nil
    local hex = QUALITY_HEX[rowEntry.quality or 1] or "ffffff"

    detailIconTex:SetTexture(rowEntry.icon or "Interface\\Icons\\INV_Misc_QuestionMark")
    detailTitleText:SetText(string.format("|cff%s[%s]|r  |cff777777#%d|r", hex, tostring(rowEntry.name or "?"), rowEntry.itemID))

    local avg7Str = (detail and detail.avg7d) and WGH.Utils.FormatMoney(detail.avg7d) or "|cff777777N/A|r"
    local rangeStr = "|cff777777N/A|r"
    if detail and detail.lowPrice and detail.highPrice then
        if detail.lowPrice == detail.highPrice then
            rangeStr = WGH.Utils.FormatMoney(detail.lowPrice)
        else
            rangeStr = WGH.Utils.FormatMoney(detail.lowPrice) .. " |cff888888–|r " .. WGH.Utils.FormatMoney(detail.highPrice)
        end
    end
    detailLine1Text:SetText(string.format("|cffaaaaaa7d Avg:|r %s   |cff555555•|r   |cffaaaaaaLow–High:|r %s", avg7Str, rangeStr))

    local facStr = rowEntry.factionBuyout
        and string.format("%s |cffaaaaaa(%d)|r", WGH.Utils.FormatMoney(rowEntry.factionBuyout), rowEntry.factionQty or 0)
        or "|cff777777—|r"
    local neutStr = rowEntry.neutralBuyout
        and string.format("%s |cffaaaaaa(%d)|r", WGH.Utils.FormatMoney(rowEntry.neutralBuyout), rowEntry.neutralQty or 0)
        or "|cff777777—|r"
    detailLine2Text:SetText(string.format("|cffaaaaaaFaction:|r %s   |cff555555•|r   |cffaaaaaaNeutral:|r %s", facStr, neutStr))

    local craftStr = "|cff777777—|r"
    if rowEntry.craftHasBoP then
        craftStr = ((rowEntry.craftCost or 0) > 0) and (WGH.Utils.FormatMoney(rowEntry.craftCost) .. " |cffffaa44(+BoP)|r") or "|cffffaa44BoP Only|r"
    elseif rowEntry.craftCost and rowEntry.craftCost > 0 then
        craftStr = WGH.Utils.FormatMoney(rowEntry.craftCost)
    end
    local npcStr = rowEntry.vendorBuyout and WGH.Utils.FormatMoney(rowEntry.vendorBuyout) or "|cff777777—|r"
    local ownedStr = FormatOwnedSummary(detail)
    detailLine3Text:SetText(string.format(
        "|cffaaaaaaCraft:|r %s   |cff555555•|r   |cffaaaaaaNPC:|r %s   |cff555555•|r   |cffaaaaaaOwned:|r %s",
        craftStr,
        npcStr,
        ownedStr
    ))

    RenderMiniSparkline(detail)
end

function MarketCatalogView:BuildDetailCard(parentPanel, anchorList)
    local cardTemplate = BackdropTemplateMixin and "BackdropTemplate" or nil
    detailCard = CreateFrame("Frame", nil, parentPanel, cardTemplate)
    detailCard:SetPoint("TOPLEFT", anchorList, "BOTTOMLEFT", 0, -6)
    detailCard:SetSize(736, 104)
    if detailCard.SetBackdrop then
        detailCard:SetBackdrop({
            bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            tile = true,
            tileSize = 16,
            edgeSize = 12,
            insets = { left = 3, right = 3, top = 3, bottom = 3 },
        })
        detailCard:SetBackdropColor(0.05, 0.04, 0.03, 0.94)
        detailCard:SetBackdropBorderColor(0.50, 0.40, 0.22, 0.90)
    end

    detailIconBtn = CreateFrame("Button", nil, detailCard)
    detailIconBtn:SetSize(24, 24)
    detailIconBtn:SetPoint("TOPLEFT", 10, -9)
    detailIconTex = detailIconBtn:CreateTexture(nil, "ARTWORK")
    detailIconTex:SetAllPoints()
    detailIconTex:SetTexCoord(0.07, 0.93, 0.07, 0.93)

    detailIconBtn:SetScript("OnEnter", function(btn)
        if not activeSelectedRow or not GameTooltip then
            return
        end
        GameTooltip:SetOwner(btn, "ANCHOR_RIGHT")
        local ok = false
        if activeSelectedRow.itemLink then
            ok = pcall(GameTooltip.SetHyperlink, GameTooltip, activeSelectedRow.itemLink)
        end
        if not ok and activeSelectedRow.itemID then
            ok = pcall(GameTooltip.SetItemByID, GameTooltip, activeSelectedRow.itemID)
        end
        if ok then GameTooltip:Show() else GameTooltip:Hide() end
    end)
    detailIconBtn:SetScript("OnLeave", function()
        if GameTooltip then GameTooltip:Hide() end
    end)
    detailIconBtn:SetScript("OnClick", function()
        if activeSelectedRow and WGH.Utils and WGH.Utils.TryInsertItemLink then
            WGH.Utils.TryInsertItemLink(activeSelectedRow.itemLink, activeSelectedRow.itemID)
        end
    end)

    detailTitleText = detailCard:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    detailTitleText:SetPoint("LEFT", detailIconBtn, "RIGHT", 8, 0)
    detailTitleText:SetWidth(382)
    detailTitleText:SetJustifyH("LEFT")
    detailTitleText:SetWordWrap(false)

    detailLine1Text = detailCard:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    detailLine1Text:SetPoint("TOPLEFT", detailCard, "TOPLEFT", 10, -39)
    detailLine1Text:SetWidth(412)
    detailLine1Text:SetJustifyH("LEFT")
    detailLine1Text:SetWordWrap(false)

    detailLine2Text = detailCard:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    detailLine2Text:SetPoint("TOPLEFT", detailCard, "TOPLEFT", 10, -58)
    detailLine2Text:SetWidth(412)
    detailLine2Text:SetJustifyH("LEFT")
    detailLine2Text:SetWordWrap(false)

    detailLine3Text = detailCard:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    detailLine3Text:SetPoint("TOPLEFT", detailCard, "TOPLEFT", 10, -77)
    detailLine3Text:SetWidth(412)
    detailLine3Text:SetJustifyH("LEFT")
    detailLine3Text:SetWordWrap(false)

    local vDiv = detailCard:CreateTexture(nil, "ARTWORK")
    vDiv:SetPoint("TOPLEFT", detailCard, "TOPLEFT", 426, -8)
    vDiv:SetPoint("BOTTOMLEFT", detailCard, "BOTTOMLEFT", 426, 8)
    vDiv:SetWidth(1)
    vDiv:SetColorTexture(0.42, 0.34, 0.18, 0.65)

    sparkHeaderLeft = detailCard:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    sparkHeaderLeft:SetPoint("TOPLEFT", detailCard, "TOPLEFT", 436, -9)
    sparkHeaderLeft:SetJustifyH("LEFT")

    sparkHeaderRight = detailCard:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    sparkHeaderRight:SetPoint("TOPRIGHT", detailCard, "TOPRIGHT", -10, -9)
    sparkHeaderRight:SetJustifyH("RIGHT")

    sparkPlot = CreateFrame("Frame", nil, detailCard)
    sparkPlot:SetPoint("TOPLEFT", detailCard, "TOPLEFT", 436, -26)
    sparkPlot:SetSize(SPARK_PLOT_W, SPARK_PLOT_H)
    sparkPlot:EnableMouse(true)

    local spBg = sparkPlot:CreateTexture(nil, "BACKGROUND")
    spBg:SetAllPoints()
    spBg:SetColorTexture(0.03, 0.025, 0.02, 0.90)

    local midY = SPARK_PLOT_H * 0.5
    for _, gy in ipairs({ SPARK_PAD_Y, midY, SPARK_PLOT_H - SPARK_PAD_Y }) do
        local gl = sparkPlot:CreateLine(nil, "BACKGROUND")
        gl:SetThickness(1)
        gl:SetColorTexture(0.35, 0.28, 0.16, 0.30)
        gl:SetStartPoint("BOTTOMLEFT", SPARK_PAD_X, gy)
        gl:SetEndPoint("BOTTOMLEFT", SPARK_PLOT_W - SPARK_PAD_X, gy)
    end

    sparkEmptyText = sparkPlot:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    sparkEmptyText:SetPoint("CENTER", sparkPlot, "CENTER", 0, 0)
    sparkEmptyText:SetWidth(SPARK_PLOT_W - 14)
    sparkEmptyText:SetJustifyH("CENTER")
    sparkEmptyText:Hide()

    sparkHoverLine = sparkPlot:CreateLine(nil, "OVERLAY")
    sparkHoverLine:SetThickness(1)
    sparkHoverLine:SetColorTexture(1.0, 0.90, 0.45, 0.60)
    sparkHoverLine:Hide()

    sparkHoverDot = sparkPlot:CreateTexture(nil, "OVERLAY")
    sparkHoverDot:SetSize(6, 6)
    sparkHoverDot:SetColorTexture(1.0, 0.96, 0.60, 1.0)
    sparkHoverDot:Hide()

    local function ScrubSparkline()
        local pts = activeSparkPoints
        if not pts or #pts == 0 or not GetCursorPosition then
            return
        end
        local scale = sparkPlot:GetEffectiveScale()
        local left = sparkPlot:GetLeft()
        if not left or not scale or scale <= 0 then
            return
        end
        local cx = (GetCursorPosition() / scale) - left
        local bestIdx = 1
        local bestDist = math.huge
        for i = 1, #pts do
            local px = activeSparkCoordsX[i]
            if px then
                local d = math.abs(cx - px)
                if d < bestDist then
                    bestDist = d
                    bestIdx = i
                end
            end
        end

        local hx = activeSparkCoordsX[bestIdx]
        local hy = activeSparkCoordsY[bestIdx]
        local pt = pts[bestIdx]
        if hx and hy and pt then
            sparkHoverLine:SetStartPoint("BOTTOMLEFT", hx, 2)
            sparkHoverLine:SetEndPoint("BOTTOMLEFT", hx, SPARK_PLOT_H - 2)
            sparkHoverLine:Show()
            sparkHoverDot:ClearAllPoints()
            sparkHoverDot:SetPoint("CENTER", sparkPlot, "BOTTOMLEFT", hx, hy)
            sparkHoverDot:Show()
            local dayLabel = date and date("%b %d", pt.ts) or ("Day " .. tostring(pt.dayKey))
            sparkHeaderRight:SetText(string.format("|cfffff2a6%s:|r %s", dayLabel, WGH.Utils.FormatMoney(pt.price)))
        end
    end

    sparkPlot:SetScript("OnEnter", function(f)
        f:SetScript("OnUpdate", ScrubSparkline)
        ScrubSparkline()
    end)
    sparkPlot:SetScript("OnLeave", function(f)
        f:SetScript("OnUpdate", nil)
        if sparkHoverLine then sparkHoverLine:Hide() end
        if sparkHoverDot then sparkHoverDot:Hide() end
        if sparkHeaderRight then
            sparkHeaderRight:SetText(activeSparkSummaryRight or "")
        end
    end)
end
