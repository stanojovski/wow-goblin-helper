local _, ns = ...
local WGH = ns.WGH

-- Goblin Hub Tab 5: Farming Log & Automatic (>=2m) Session History (v3.0.0)
-- Controls the live Gold/Hr tracker, toggles the compact floating HUD, and browses/deletes saved zone runs.
local HubFarmingView = WGH:RegisterModule("HubFarmingView", {})

local STATE_BADGES = {
    RUNNING = "|cff44ff44[LIVE]|r",
    PAUSED  = "|cffffcc00[PAUSED]|r",
    STOPPED = "|cffaaaaaa[STOPPED]|r",
    IDLE    = "|cff777777[IDLE]|r",
}

local container = nil
local liveStatusText = nil
local liveMetricsText = nil
local startPauseBtn = nil
local stopBtn = nil
local resetBtn = nil
local hudBtn = nil
local searchBox = nil
local summaryStatsText = nil
local runsList = nil
local liveTickAccum = 0

local function FormatClock(seconds)
    seconds = math.max(0, math.floor(tonumber(seconds) or 0))
    local hrs = math.floor(seconds / 3600)
    local mins = math.floor((seconds % 3600) / 60)
    local secs = seconds % 60
    if hrs > 0 then
        return string.format("%dh %02dm %02ds", hrs, mins, secs)
    end
    return string.format("%02dm %02ds", mins, secs)
end

function HubFarmingView:RefreshLiveBanner()
    if not (container and liveStatusText and liveMetricsText) then
        return
    end
    local farming = WGH:GetModule("Farming")
    if not farming then
        return
    end
    local snap = farming:GetSnapshot()
    local st = snap.state or "IDLE"
    local zone = (farming:GetSession().zone) or (GetZoneText and GetZoneText()) or "Azeroth"

    liveStatusText:SetText(string.format(
        "%s  |cffffd100Active Session|r  |cff9a9488(%s  •  %s)|r",
        STATE_BADGES[st] or STATE_BADGES.IDLE,
        tostring(zone),
        FormatClock(snap.elapsedSec)
    ))

    liveMetricsText:SetText(string.format(
        "|cffb8b0a0Session Total:|r %s     |cff554832•|r     |cffb8b0a0Gold / Hr:|r %s/hr     |cff554832•|r     |cff9a9488Auto-archives runs >= 2m on Stop/Reset|r",
        WGH.Utils.FormatMoney(snap.totalCopper or 0),
        WGH.Utils.FormatMoney(snap.gphCopper or 0)
    ))

    if startPauseBtn then
        if st == "RUNNING" then
            startPauseBtn:SetText("Pause")
        elseif st == "PAUSED" then
            startPauseBtn:SetText("Resume")
        else
            startPauseBtn:SetText("Start")
        end
    end
    if stopBtn then
        if st == "RUNNING" or st == "PAUSED" then
            stopBtn:Enable()
        else
            stopBtn:Disable()
        end
    end
    if resetBtn then
        if st ~= "IDLE" or (snap.totalCopper or 0) > 0 or (snap.elapsedSec or 0) > 0 then
            resetBtn:Enable()
        else
            resetBtn:Disable()
        end
    end
end

function HubFarmingView:RefreshHistory(preserveScroll)
    if not (container and runsList) then
        return
    end
    local fh = WGH:GetModule("FarmingHistory")
    if not fh then
        return
    end

    local query = (searchBox and searchBox:GetText()) or ""
    local runs, totalFarmed, avgGph = fh:QueryRuns(query)

    if summaryStatsText then
        summaryStatsText:SetText(string.format(
            "|cffb8b0a0Archived Runs:|r |cffffffff%d|r   |cff554832•|r   |cffffd100Total Farmed:|r %s   |cff554832•|r   |cffffd100Weighted Avg:|r %s/hr",
            #runs,
            WGH.Utils.FormatMoney(totalFarmed),
            WGH.Utils.FormatMoney(avgGph)
        ))
    end

    runsList:SetData(runs, preserveScroll == true)
end

function HubFarmingView:Refresh(preserveScroll)
    self:RefreshLiveBanner()
    self:RefreshHistory(preserveScroll)
end

function HubFarmingView:RefreshIfShown()
    if container and container:IsVisible() then
        self:Refresh(true)
    end
end

function HubFarmingView:OnTabActivated()
    self:Refresh(false)
end

function HubFarmingView:BuildIntoContainer(parentContainer)
    if container then
        return
    end
    container = parentContainer

    container:HookScript("OnShow", function(f)
        liveTickAccum = 0
        f:SetScript("OnUpdate", function(_, elapsed)
            liveTickAccum = liveTickAccum + (elapsed or 0)
            if liveTickAccum >= 1.0 then
                liveTickAccum = 0
                local farming = WGH:GetModule("Farming")
                if farming and farming:GetSession().state == "RUNNING" then
                    self:RefreshLiveBanner()
                end
            end
        end)
    end)
    container:HookScript("OnHide", function(f)
        f:SetScript("OnUpdate", nil)
    end)

    -- Top Live Session Control Card
    local template = BackdropTemplateMixin and "BackdropTemplate" or nil
    local liveCard = CreateFrame("Frame", nil, container, template)
    liveCard:SetPoint("TOPLEFT", 14, -8)
    liveCard:SetPoint("TOPRIGHT", -14, -8)
    liveCard:SetHeight(58)
    if liveCard.SetBackdrop then
        liveCard:SetBackdrop({
            bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            tile = true,
            tileSize = 16,
            edgeSize = 12,
            insets = { left = 3, right = 3, top = 3, bottom = 3 },
        })
        liveCard:SetBackdropColor(0.08, 0.06, 0.05, 0.85)
        liveCard:SetBackdropBorderColor(0.52, 0.41, 0.21, 0.80)
    end

    liveStatusText = liveCard:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    liveStatusText:SetPoint("TOPLEFT", 12, -10)

    liveMetricsText = liveCard:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    liveMetricsText:SetPoint("TOPLEFT", 12, -32)

    hudBtn = WGH.Widgets.CreateButton(liveCard, "Floating HUD", 104, 22, function()
        local ov = WGH:GetModule("FarmingOverlay")
        if ov and ov.Toggle then
            ov:Toggle()
        end
    end)
    hudBtn:SetPoint("TOPRIGHT", liveCard, "TOPRIGHT", -10, -10)

    resetBtn = WGH.Widgets.CreateButton(liveCard, "Reset", 64, 22, function()
        local farming = WGH:GetModule("Farming")
        if farming and farming.ResetSession then
            farming:ResetSession()
            self:Refresh(true)
        end
    end)
    resetBtn:SetPoint("RIGHT", hudBtn, "LEFT", -6, 0)

    stopBtn = WGH.Widgets.CreateButton(liveCard, "Stop", 60, 22, function()
        local farming = WGH:GetModule("Farming")
        if farming and farming.StopSession then
            farming:StopSession()
            self:Refresh(true)
        end
    end)
    stopBtn:SetPoint("RIGHT", resetBtn, "LEFT", -6, 0)

    startPauseBtn = WGH.Widgets.CreateButton(liveCard, "Start", 72, 22, function()
        local farming = WGH:GetModule("Farming")
        if not farming then
            return
        end
        local st = farming:GetSession().state
        if st == "RUNNING" then
            farming:PauseSession()
        elseif st == "PAUSED" then
            farming:ResumeSession()
        else
            farming:StartSession()
        end
        self:Refresh(true)
    end)
    startPauseBtn:SetPoint("RIGHT", stopBtn, "LEFT", -6, 0)

    -- Search & Lifetime Stats Row
    searchBox = WGH.Widgets.CreateSearchBox(
        container,
        215,
        "Filter by zone or character...",
        function() self:RefreshHistory(false) end,
        function() self:RefreshHistory(false) end
    )
    searchBox:SetPoint("TOPLEFT", 16, -74)

    summaryStatsText = container:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    summaryStatsText:SetPoint("RIGHT", container, "TOPRIGHT", -14, -85)
    summaryStatsText:SetJustifyH("RIGHT")

    local columns = {
        {
            title = "Date",
            width = 104,
            align = "LEFT",
            defaultSort = true,
            defaultAsc = false,
            sortKey = "endedAt",
            getter = function(r)
                return (date and r.endedAt and date("%m/%d %H:%M", r.endedAt)) or tostring(r.endedAt or "")
            end,
        },
        {
            title = "Zone",
            width = 178,
            align = "LEFT",
            sortKey = "zone",
            defaultAsc = true,
            getter = function(r) return "|cfff2efe9" .. tostring(r.zone or "Azeroth") .. "|r" end,
        },
        {
            title = "Character",
            width = 116,
            align = "LEFT",
            sortKey = "charName",
            defaultAsc = true,
            getter = function(r)
                local wh = WGH:GetModule("Warehouse")
                if wh and wh.GetCharacterDisplayName and r.charKey then
                    return (wh:GetCharacterDisplayName(r.charKey))
                end
                return tostring(r.charName or "")
            end,
        },
        {
            title = "Duration",
            width = 76,
            align = "RIGHT",
            sortKey = "durationSec",
            getter = function(r) return FormatClock(r.durationSec or 0) end,
        },
        {
            title = "Session Total",
            width = 104,
            align = "RIGHT",
            sortKey = "totalCopper",
            getter = function(r) return WGH.Utils.FormatMoney(r.totalCopper or 0) end,
        },
        {
            title = "Gold / Hr",
            width = 96,
            align = "RIGHT",
            sortKey = "gphCopper",
            getter = function(r) return WGH.Utils.FormatMoney(r.gphCopper or 0) end,
        },
        {
            title = "Del",
            width = 34,
            align = "CENTER",
            getter = function() return "|cffff6666[X]|r" end,
            onClick = function(r)
                local fh = WGH:GetModule("FarmingHistory")
                if fh and r and r.id then
                    fh:DeleteRunById(r.id)
                    self:RefreshHistory(true)
                end
            end,
        },
    }

    runsList = WGH.Widgets.CreateScrollList(
        container,
        732,
        446,
        22,
        columns,
        nil,
        function(r) return r and r.id end
    )
    runsList:SetPoint("TOPLEFT", 14, -104)

    if runsList.SetOnRowHover then
        runsList:SetOnRowHover(function(r, _, tooltip)
            if not r then
                return false
            end
            tooltip:ClearLines()
            tooltip:AddLine(string.format("|cffffd100%s|r — %s", tostring(r.zone or "Azeroth"), (date and r.endedAt and date("%b %d, %H:%M", r.endedAt)) or ""))
            tooltip:AddDoubleLine("Character:", tostring(r.charName or "Unknown"), 0.80, 0.80, 0.80, 1, 1, 1)
            tooltip:AddDoubleLine("Duration:", FormatClock(r.durationSec or 0), 0.80, 0.80, 0.80, 1, 1, 1)
            tooltip:AddDoubleLine("Items Value:", WGH.Utils.FormatMoney(r.itemCopper or 0), 0.80, 0.80, 0.80, 1, 1, 1)
            tooltip:AddDoubleLine("Raw Looted Coin:", WGH.Utils.FormatMoney(r.rawCopper or 0), 0.80, 0.80, 0.80, 1, 1, 1)
            tooltip:AddDoubleLine("Session Gold / Hr:", WGH.Utils.FormatMoney(r.gphCopper or 0) .. "/hr", 1.0, 0.84, 0.25, 1, 1, 1)
            if r.topItems and #r.topItems > 0 then
                tooltip:AddLine(" ")
                tooltip:AddLine("|cffffd100Top Recorded Drops:|r")
                for i = 1, #r.topItems do
                    local it = r.topItems[i]
                    tooltip:AddDoubleLine(
                        string.format("%s x%d", WGH.Utils.ColorByQuality(it.name or "Item", it.quality), it.qty or 1),
                        WGH.Utils.FormatMoney(it.totalCopper or 0),
                        1, 1, 1, 1, 1, 1
                    )
                end
            end
            return true
        end)
    end
end
