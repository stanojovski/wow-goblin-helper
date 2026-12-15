local _, ns = ...
local WGH = ns.WGH

-- Compact Minimap-Toggled Gold/Hr Farming HUD & 10-Item Per-Click FIFO Feed
local FarmingOverlay = WGH:RegisterModule("FarmingOverlay", {})

local OVERLAY_WIDTH = 348
local OVERLAY_HEIGHT = 380
local MAX_VISIBLE_ROWS = 10
local ROW_HEIGHT = 19
local TICK_INTERVAL_SEC = 0.5

local HERO_GOLD   = "|TInterface\\MoneyFrame\\UI-GoldIcon:15:15:2:0|t"
local HERO_SILVER = "|TInterface\\MoneyFrame\\UI-SilverIcon:15:15:2:0|t"
local HERO_COPPER = "|TInterface\\MoneyFrame\\UI-CopperIcon:15:15:2:0|t"

local QUALITY_HEX = {
    [0] = "9d9d9d",
    [1] = "ffffff",
    [2] = "1eff00",
    [3] = "0070dd",
    [4] = "a335ee",
    [5] = "ff8000",
}

local ACTION_BADGES = {
    AUCTION    = "|cff55dd55AH|r ",
    VENDOR     = "|cffbbbbbbV|r ",
    DISENCHANT = "|cffc070ffDE|r ",
}

local STATE_BADGES = {
    RUNNING = "|cff44ff44[LIVE]|r",
    PAUSED  = "|cffffcc00[PAUSED]|r",
    STOPPED = "|cffaaaaaa[STOPPED]|r",
    IDLE    = "|cff777777[IDLE]|r",
}

local panel = nil
local statusText = nil
local primaryBtn = nil
local stopBtn = nil
local soundBtn = nil
local timerText = nil
local gphValueText = nil
local totalValueText = nil
local breakdownText = nil
local bestDropText = nil
local emptyFeedText = nil
local feedRows = {}
local tickAccum = 0
local itemRefreshPending = false

local function FormatClock(seconds)
    seconds = math.max(0, math.floor(tonumber(seconds) or 0))
    local hrs = math.floor(seconds / 3600)
    local mins = math.floor((seconds % 3600) / 60)
    local secs = seconds % 60
    return string.format("%02d:%02d:%02d", hrs, mins, secs)
end

local function FormatHeroMoney(copper)
    copper = math.max(0, WGH.Utils.Round(tonumber(copper) or 0))
    local g = math.floor(copper / 10000)
    local s = math.floor((copper % 10000) / 100)
    local c = copper % 100
    if g > 0 then
        return string.format("|cfffff6cc%d|r%s |cffffffff%d|r%s |cffffffff%d|r%s", g, HERO_GOLD, s, HERO_SILVER, c, HERO_COPPER)
    elseif s > 0 then
        return string.format("|cffffffff%d|r%s |cffffffff%d|r%s", s, HERO_SILVER, c, HERO_COPPER)
    end
    return string.format("|cffffffff%d|r%s", c, HERO_COPPER)
end

local function FormatEntryDisplay(entry)
    if not entry then
        return "?"
    end
    local display = WGH.Utils.ResolveItemDisplay(entry, false)
    if entry.itemLink and not entry.itemLink:find("|h%[%]|h") then
        return entry.itemLink
    end
    local hex = QUALITY_HEX[entry.quality or 1] or "ffffff"
    local rawName = (entry.name and entry.name ~= "") and entry.name or display
    if rawName:find("^|c") then
        return rawName
    end
    return string.format("|cff%s[%s]|r", hex, rawName)
end

function FarmingOverlay:OnEnable()
    local farming = WGH:GetModule("Farming")
    if farming and farming.SetUICallback then
        farming:SetUICallback(function()
            self:RefreshIfShown()
        end)
    end
end

function FarmingOverlay:OnDisable()
    WGH.Events:UnregisterAll(self)
    local farming = WGH:GetModule("Farming")
    if farming and farming.SetUICallback then
        farming:SetUICallback(nil)
    end
    if farming and farming.SetOverlayVisible then
        farming:SetOverlayVisible(false)
    end
    if panel then
        panel:SetScript("OnUpdate", nil)
        panel:Hide()
    end
end

function FarmingOverlay:OnItemInfoReceived(_, _, success)
    if not success or not (panel and panel:IsShown()) or itemRefreshPending then
        return
    end
    itemRefreshPending = true
    WGH.Compat.After(0.25, function()
        itemRefreshPending = false
        self:RefreshIfShown()
    end)
end

function FarmingOverlay:RestorePosition()
    if not panel then
        return
    end
    panel:ClearAllPoints()
    local s = WGH.Database:GetSettings()
    local cfg = s and s.farming
    if cfg and type(cfg.point) == "string" and type(cfg.x) == "number" and type(cfg.y) == "number" then
        panel:SetPoint(cfg.point, UIParent, cfg.relPoint or cfg.point, cfg.x, cfg.y)
    else
        panel:SetPoint("TOPRIGHT", UIParent, "TOPRIGHT", -240, -140)
    end
end

function FarmingOverlay:SavePosition()
    if not panel then
        return
    end
    local point, _, relPoint, x, y = panel:GetPoint(1)
    local s = WGH.Database:GetSettings()
    if s and point and x and y then
        s.farming = s.farming or {}
        s.farming.point = point
        s.farming.relPoint = relPoint or point
        s.farming.x = WGH.Utils.Round(x)
        s.farming.y = WGH.Utils.Round(y)
    end
end

function FarmingOverlay:IsShown()
    return (panel and panel:IsShown()) and true or false
end

function FarmingOverlay:ShowOverlay()
    if not CreateFrame then
        return
    end
    if not panel then
        self:BuildPanel()
    end
    panel:Show()
    self:Refresh()
end

function FarmingOverlay:HideOverlay()
    if panel then
        panel:Hide()
    end
end

function FarmingOverlay:Toggle()
    if self:IsShown() then
        self:HideOverlay()
    else
        self:ShowOverlay()
    end
end

function FarmingOverlay:RefreshIfShown()
    if panel and panel:IsShown() then
        self:Refresh()
    end
end

function FarmingOverlay:UpdateTickerState(state)
    if not panel then
        return
    end
    if panel:IsShown() and state == "RUNNING" then
        if not panel:GetScript("OnUpdate") then
            tickAccum = 0
            panel:SetScript("OnUpdate", function(_, elapsed)
                tickAccum = tickAccum + (elapsed or 0)
                if tickAccum >= TICK_INTERVAL_SEC then
                    tickAccum = 0
                    self:RefreshLiveHeaderOnly()
                end
            end)
        end
    else
        panel:SetScript("OnUpdate", nil)
    end
end

function FarmingOverlay:RefreshLiveHeaderOnly()
    if not (panel and panel:IsShown()) then
        return
    end
    local farming = WGH:GetModule("Farming")
    if not farming then
        return
    end
    local snap = farming:GetSnapshot()
    timerText:SetText(FormatClock(snap.elapsedSec))
    gphValueText:SetText(WGH.Utils.FormatMoney(snap.gphCopper))
    if snap.state ~= "RUNNING" then
        self:UpdateTickerState(snap.state)
    end
end

function FarmingOverlay:BuildPanel()
    -- Pass nil name so pressing ESC during combat/farming never accidentally closes the HUD
    panel = WGH.Widgets.CreatePanel(nil, UIParent, OVERLAY_WIDTH, OVERLAY_HEIGHT)
    panel:SetFrameStrata("MEDIUM")
    panel:SetFrameLevel(20)
    panel:SetClampedToScreen(true)
    panel:SetMovable(true)
    panel:RegisterForDrag("LeftButton")
    panel:SetScript("OnDragStart", function(f)
        f:StartMoving()
    end)
    panel:SetScript("OnDragStop", function(f)
        f:StopMovingOrSizing()
        self:SavePosition()
    end)
    panel:SetScript("OnShow", function()
        if WGH:IsModuleEnabled("FarmingOverlay") then
            WGH.Events:Register("GET_ITEM_INFO_RECEIVED", self, self.OnItemInfoReceived)
            WGH.Events:Register("ITEM_DATA_LOAD_RESULT", self, self.OnItemInfoReceived)
        end
        local farming = WGH:GetModule("Farming")
        if farming and farming.SetOverlayVisible then
            farming:SetOverlayVisible(true)
        end
    end)
    panel:SetScript("OnHide", function(f)
        f:SetScript("OnUpdate", nil)
        WGH.Events:Unregister("GET_ITEM_INFO_RECEIVED", self)
        WGH.Events:Unregister("ITEM_DATA_LOAD_RESULT", self)
        local farming = WGH:GetModule("Farming")
        if farming and farming.SetOverlayVisible then
            farming:SetOverlayVisible(false)
        end
    end)
    self:RestorePosition()
    panel:Hide()

    -- Title Bar
    local titleText = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    titleText:SetPoint("TOPLEFT", 14, -11)
    titleText:SetText("|cffffd100WGH Gold / Hr|r")

    statusText = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    statusText:SetPoint("LEFT", titleText, "RIGHT", 8, 0)
    statusText:SetText(STATE_BADGES.IDLE)

    local closeBtn = CreateFrame("Button", nil, panel, "UIPanelCloseButton")
    closeBtn:SetPoint("TOPRIGHT", -2, -2)
    closeBtn:SetScript("OnClick", function()
        panel:Hide()
    end)

    -- Controls & Elapsed Clock Row
    primaryBtn = WGH.Widgets.CreateButton(panel, "Start", 74, 22, function()
        local farming = WGH:GetModule("Farming")
        if not farming then
            return
        end
        local state = farming:GetSession().state
        if state == "RUNNING" then
            farming:PauseSession()
        elseif state == "PAUSED" then
            farming:ResumeSession()
        else
            farming:StartSession()
        end
    end)
    primaryBtn:SetPoint("TOPLEFT", 12, -36)

    stopBtn = WGH.Widgets.CreateButton(panel, "Stop", 58, 22, function()
        local farming = WGH:GetModule("Farming")
        if farming then
            farming:StopSession()
        end
    end)
    stopBtn:SetPoint("LEFT", primaryBtn, "RIGHT", 5, 0)

    soundBtn = WGH.Widgets.CreateButton(panel, "Sound: ON", 84, 22, function()
        local farming = WGH:GetModule("Farming")
        if farming then
            farming:SetSoundEnabled(not farming:IsSoundEnabled())
        end
    end)
    soundBtn:SetPoint("LEFT", stopBtn, "RIGHT", 5, 0)
    soundBtn:SetScript("OnEnter", function(btn)
        if not GameTooltip then
            return
        end
        GameTooltip:SetOwner(btn, "ANCHOR_RIGHT")
        GameTooltip:AddLine("|cffffd100Loot Value Chimes|r")
        GameTooltip:AddLine("Plays a chime based on the combined worth of items looted in a click while open and RUNNING:", 0.85, 0.85, 0.85, true)
        GameTooltip:AddLine("  |cff999999< 1g:|r Silent", 0.8, 0.8, 0.8)
        GameTooltip:AddLine("  |cff1eff001g – 3g:|r Coin Jingle", 0.8, 0.8, 0.8)
        GameTooltip:AddLine("  |cff0099ff3g – 10g:|r Bonus Jackpot Chime", 0.8, 0.8, 0.8)
        GameTooltip:AddLine("  |cffa335ee10g+:|r Legendary Loot Toast", 0.8, 0.8, 0.8)
        GameTooltip:AddLine("Raw coin loots & player trades are always silent.", 0.65, 0.65, 0.65, true)
        GameTooltip:Show()
    end)
    soundBtn:SetScript("OnLeave", function()
        if GameTooltip then
            GameTooltip:Hide()
        end
    end)

    timerText = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightMedium")
    timerText:SetPoint("TOPRIGHT", -14, -40)
    timerText:SetJustifyH("RIGHT")
    timerText:SetText("00:00:00")

    -- Stats Box (y = -64 .. -150)
    local statsBg = panel:CreateTexture(nil, "BACKGROUND")
    statsBg:SetPoint("TOPLEFT", 12, -64)
    statsBg:SetPoint("TOPRIGHT", -12, -64)
    statsBg:SetHeight(86)
    statsBg:SetColorTexture(0.03, 0.02, 0.02, 0.68)

    local statsTopLine = panel:CreateTexture(nil, "ARTWORK")
    statsTopLine:SetPoint("TOPLEFT", statsBg, "TOPLEFT", 0, 0)
    statsTopLine:SetPoint("TOPRIGHT", statsBg, "TOPRIGHT", 0, 0)
    statsTopLine:SetHeight(1)
    statsTopLine:SetColorTexture(0.45, 0.36, 0.18, 0.7)

    local statsBotLine = panel:CreateTexture(nil, "ARTWORK")
    statsBotLine:SetPoint("BOTTOMLEFT", statsBg, "BOTTOMLEFT", 0, 0)
    statsBotLine:SetPoint("BOTTOMRIGHT", statsBg, "BOTTOMRIGHT", 0, 0)
    statsBotLine:SetHeight(1)
    statsBotLine:SetColorTexture(0.45, 0.36, 0.18, 0.7)

    local totalLabel = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    totalLabel:SetPoint("TOPLEFT", 18, -71)
    totalLabel:SetText("|cffffd100Session Total:|r")

    totalValueText = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightLarge")
    totalValueText:SetPoint("TOPRIGHT", -18, -69)
    totalValueText:SetJustifyH("RIGHT")
    totalValueText:SetText(FormatHeroMoney(0))

    local gphLabel = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    gphLabel:SetPoint("TOPLEFT", 18, -95)
    gphLabel:SetText("|cffccccccGold / Hr:|r")

    gphValueText = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    gphValueText:SetPoint("TOPRIGHT", -18, -95)
    gphValueText:SetJustifyH("RIGHT")
    gphValueText:SetText(WGH.Utils.FormatMoney(0))

    breakdownText = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    breakdownText:SetPoint("TOPLEFT", 18, -114)
    breakdownText:SetPoint("TOPRIGHT", -18, -114)
    breakdownText:SetJustifyH("LEFT")
    breakdownText:SetWordWrap(false)

    bestDropText = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    bestDropText:SetPoint("TOPLEFT", 18, -131)
    bestDropText:SetPoint("TOPRIGHT", -18, -131)
    bestDropText:SetJustifyH("LEFT")
    bestDropText:SetWordWrap(false)

    -- 10-Item FIFO Feed Header & Rows
    local feedHeaderLeft = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    feedHeaderLeft:SetPoint("TOPLEFT", 14, -156)
    feedHeaderLeft:SetText("|cffffd100Recent Loot (Last 10 Clicks)|r")

    local feedHeaderRight = panel:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    feedHeaderRight:SetPoint("TOPRIGHT", -14, -156)
    feedHeaderRight:SetText("Click Worth")

    local feedDiv = panel:CreateTexture(nil, "ARTWORK")
    feedDiv:SetPoint("TOPLEFT", 12, -171)
    feedDiv:SetPoint("TOPRIGHT", -12, -171)
    feedDiv:SetHeight(1)
    feedDiv:SetColorTexture(0.40, 0.32, 0.16, 0.65)

    emptyFeedText = panel:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    emptyFeedText:SetPoint("TOPLEFT", 20, -252)
    emptyFeedText:SetPoint("TOPRIGHT", -20, -252)
    emptyFeedText:SetJustifyH("CENTER")
    emptyFeedText:SetText("Click Start to track Gold/Hr & personal loot clicks.")

    for i = 1, MAX_VISIBLE_ROWS do
        local row = CreateFrame("Button", nil, panel)
        row:SetPoint("TOPLEFT", 12, -173 - ((i - 1) * ROW_HEIGHT))
        row:SetPoint("TOPRIGHT", -12, -173 - ((i - 1) * ROW_HEIGHT))
        row:SetHeight(ROW_HEIGHT)

        if i % 2 == 0 then
            local bg = row:CreateTexture(nil, "BACKGROUND")
            bg:SetAllPoints()
            bg:SetColorTexture(0.16, 0.12, 0.07, 0.25)
        end

        local hl = row:CreateTexture(nil, "HIGHLIGHT")
        hl:SetAllPoints()
        hl:SetColorTexture(1, 0.82, 0, 0.13)

        local icon = row:CreateTexture(nil, "ARTWORK")
        icon:SetSize(15, 15)
        icon:SetPoint("LEFT", 4, 0)
        icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        row.icon = icon

        local worthText = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        worthText:SetPoint("RIGHT", -4, 0)
        worthText:SetJustifyH("RIGHT")
        worthText:SetWordWrap(false)
        row.worthText = worthText

        local itemText = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        itemText:SetPoint("LEFT", icon, "RIGHT", 5, 0)
        itemText:SetPoint("RIGHT", worthText, "LEFT", -6, 0)
        itemText:SetJustifyH("LEFT")
        itemText:SetWordWrap(false)
        row.itemText = itemText

        row:SetScript("OnEnter", function(r)
            local entry = r.entry
            if not entry or not GameTooltip then
                return
            end
            GameTooltip:SetOwner(r, "ANCHOR_RIGHT")
            if type(entry.itemLink) == "string" and (entry.itemLink:find("^|c") or entry.itemLink:find("^|Hitem:")) then
                GameTooltip:SetHyperlink(entry.itemLink)
            elseif entry.itemID and GameTooltip.SetItemByID then
                GameTooltip:SetItemByID(entry.itemID)
            end
            GameTooltip:Show()
        end)
        row:SetScript("OnLeave", function()
            if GameTooltip then
                GameTooltip:Hide()
            end
        end)
        row:SetScript("OnClick", function(r)
            if r.entry then
                WGH.Utils.TryInsertItemLink(r.entry.itemLink, r.entry.itemID)
            end
        end)

        row:Hide()
        feedRows[i] = row
    end
end

function FarmingOverlay:Refresh()
    if not panel then
        return
    end
    local farming = WGH:GetModule("Farming")
    if not farming then
        return
    end
    local snap = farming:GetSnapshot()
    local state = snap.state or "IDLE"

    statusText:SetText(STATE_BADGES[state] or STATE_BADGES.IDLE)

    if state == "RUNNING" then
        primaryBtn:SetText("Pause")
        stopBtn:SetEnabled(true)
    elseif state == "PAUSED" then
        primaryBtn:SetText("Resume")
        stopBtn:SetEnabled(true)
    else
        primaryBtn:SetText("Start")
        stopBtn:SetEnabled(false)
    end

    if farming:IsSoundEnabled() then
        soundBtn:SetText("Sound: |cff44ff44ON|r")
    else
        soundBtn:SetText("Sound: |cff888888OFF|r")
    end

    timerText:SetText(FormatClock(snap.elapsedSec))
    gphValueText:SetText(WGH.Utils.FormatMoney(snap.gphCopper))
    totalValueText:SetText(FormatHeroMoney(snap.totalCopper))

    breakdownText:SetText(string.format(
        "|cffaaaaaaItems:|r %s   |cffaaaaaaCoin:|r %s   |cffaaaaaaLoots:|r |cffffffff%d|r",
        WGH.Utils.FormatMoney(snap.itemCopper),
        WGH.Utils.FormatMoney(snap.rawCopper),
        snap.lootClicks or 0
    ))

    if snap.bestDrop and (snap.bestDrop.totalCopper or 0) > 0 then
        local bestQty = (snap.bestDrop.qty and snap.bestDrop.qty > 1) and (" |cffffd100x" .. tostring(snap.bestDrop.qty) .. "|r") or ""
        bestDropText:SetText(string.format(
            "|cffaaaaaaBest:|r %s%s (%s)",
            FormatEntryDisplay(snap.bestDrop),
            bestQty,
            WGH.Utils.FormatMoney(snap.bestDrop.totalCopper)
        ))
    else
        bestDropText:SetText("|cffaaaaaaBest:|r |cff777777None yet|r")
    end

    local feed = snap.feed or {}
    if #feed == 0 then
        if state == "RUNNING" or state == "PAUSED" then
            emptyFeedText:SetText("Waiting for personal loot or completed trades...")
        elseif state == "STOPPED" then
            emptyFeedText:SetText("No sellable items looted in this session.")
        else
            emptyFeedText:SetText("Click Start to track Gold/Hr & personal loot clicks.")
        end
        emptyFeedText:Show()
    else
        emptyFeedText:Hide()
    end

    for i = 1, MAX_VISIBLE_ROWS do
        local row = feedRows[i]
        local entry = feed[i]
        if entry then
            row.entry = entry
            local iconTex = entry.icon
            if not iconTex and entry.itemID and WGH.Compat then
                local _, _, _, _, _, _, _, _, _, cachedTex = WGH.Compat.GetItemInfoCached(entry.itemID)
                iconTex = cachedTex
            end
            row.icon:SetTexture(iconTex or "Interface\\Icons\\INV_Misc_QuestionMark")

            local qtySuffix = (entry.qty and entry.qty > 1)
                and (" |cffffd100x" .. tostring(entry.qty) .. "|r")
                or " |cff888888x1|r"
            row.itemText:SetText(FormatEntryDisplay(entry) .. qtySuffix)

            local badge = ACTION_BADGES[entry.action] or ""
            row.worthText:SetText(badge .. WGH.Utils.FormatMoney(entry.totalCopper))
            row:Show()
        else
            row.entry = nil
            row:Hide()
        end
    end

    self:UpdateTickerState(state)
end
