local _, ns = ...
local WGH = ns.WGH

local MinimapButton = WGH:RegisterModule("MinimapButton", {})

local LDB_NAME = "WowGoblinHelper"
local ICON_TEXTURE = WGH.MEDIA_MINIMAP_ICON or "Interface\\AddOns\\WowGoblinHelper\\Media\\MinimapIcon"

local button = nil
local isDragging = false
local ldbObject = nil
local ldbIcon = nil
local ldbRegistered = false

local function GetMinimapSettings()
    local s = WGH.Database and WGH.Database:GetSettings()
    if not s then
        return { show = true, hide = false, angle = 220, minimapPos = 220 }
    end
    s.minimap = s.minimap or {}
    local m = s.minimap
    if m.show == nil then
        m.show = (m.hide ~= true)
    end
    m.hide = (m.show == false)
    if type(m.minimapPos) ~= "number" then
        m.minimapPos = (type(m.angle) == "number" and m.angle) or 220
    end
    m.angle = m.minimapPos
    return m
end

function MinimapButton.HandleClick(mouseBtn)
    if mouseBtn == "RightButton" then
        local opts = WGH:GetModule("Options")
        if opts then
            opts:Open()
        end
    elseif mouseBtn == "MiddleButton" then
        local farmUI = WGH:GetModule("FarmingOverlay")
        if farmUI and farmUI.Toggle then
            farmUI:Toggle()
        end
    elseif mouseBtn == "LeftButton" and IsAltKeyDown and IsAltKeyDown() then
        local pop = WGH:GetModule("ShoppingPopout")
        if pop and pop.Toggle then
            pop:Toggle()
        end
    elseif mouseBtn == "LeftButton" and IsShiftKeyDown and IsShiftKeyDown() then
        local catView = WGH:GetModule("MarketCatalogView")
        if catView and catView.TogglePanel then
            catView:TogglePanel()
        end
    else
        local dash = WGH:GetModule("Dashboard")
        if dash then
            dash:TogglePanel()
        end
    end
end

function MinimapButton.PopulateTooltip(tooltip)
    if not tooltip or not tooltip.AddLine then
        return
    end
    tooltip:AddLine("|cffffd100WoW Goblin Helper|r |cff888888v" .. tostring(WGH.version) .. "|r")
    local ledger = WGH:GetModule("Ledger")
    local pricing = WGH:GetModule("Pricing")
    local cq = WGH:GetModule("CraftingQueue")
    if GetMoney and tooltip.AddDoubleLine then
        tooltip:AddDoubleLine("Current Gold:", WGH.Utils.FormatMoney(GetMoney()), 0.85, 0.85, 0.85, 1, 1, 1)
    end
    if ledger and tooltip.AddDoubleLine then
        local d1 = ledger:GetPeriodSummary(1)
        tooltip:AddDoubleLine("24h Net:", WGH.Utils.FormatProfitLoss(d1.net), 0.85, 0.85, 0.85, 1, 1, 1)
        if d1.craftSpend > 0 then
            tooltip:AddDoubleLine("24h Craft Spend:", WGH.Utils.FormatMoney(d1.craftSpend), 0.85, 0.85, 0.85, 1, 1, 1)
        end
    end
    if pricing and pricing.GetLastFullScanTime and tooltip.AddDoubleLine then
        local lastScan = pricing:GetLastFullScanTime()
        local scanText = (lastScan and lastScan > 0) and WGH.Utils.FormatAge(time() - lastScan) or "Never"
        tooltip:AddDoubleLine("Last Full Scan:", scanText, 0.85, 0.85, 0.85, 0.8, 0.8, 0.8)
    end
    if cq and cq.GetTotalQueuedCount and tooltip.AddDoubleLine then
        local queuedCrafts = cq:GetTotalQueuedCount()
        if queuedCrafts > 0 then
            tooltip:AddDoubleLine("Queued Crafts:", "|cffffd100" .. tostring(queuedCrafts) .. "|r", 0.85, 0.85, 0.85, 1, 1, 1)
        end
    end
    local farming = WGH:GetModule("Farming")
    if farming and farming.GetSnapshot and tooltip.AddDoubleLine then
        local snap = farming:GetSnapshot()
        if snap and snap.state and snap.state ~= "IDLE" then
            local stateColor = (snap.state == "RUNNING" and "|cff44ff44")
                or (snap.state == "PAUSED" and "|cffffcc00")
                or "|cffaaaaaa"
            tooltip:AddDoubleLine(
                string.format("Farming (%s%s|r):", stateColor, snap.state),
                string.format("%s/hr (%s)", WGH.Utils.FormatMoney(snap.gphCopper), WGH.Utils.FormatMoney(snap.totalCopper)),
                0.85, 0.85, 0.85, 1, 1, 1
            )
        end
    end
    tooltip:AddLine(" ")
    tooltip:AddLine("|cff44ff44Left-Click:|r Open Ledger & Net Worth", 0.8, 0.8, 0.8)
    tooltip:AddLine("|cff44ff44Shift-Left-Click:|r Open Market Catalog", 0.8, 0.8, 0.8)
    tooltip:AddLine("|cff44ff44Alt-Left-Click:|r Open Shopping List", 0.8, 0.8, 0.8)
    tooltip:AddLine("|cff44ff44Middle-Click:|r Toggle Gold/Hr Overlay", 0.8, 0.8, 0.8)
    tooltip:AddLine("|cff44ff44Right-Click:|r Open Options", 0.8, 0.8, 0.8)
    tooltip:AddLine("|cffaaaaaaDrag to move around minimap|r", 0.6, 0.6, 0.6)
end

local function TrySetupLibDBIcon()
    if ldbRegistered then
        return true
    end
    local stub = _G.LibStub
    if type(stub) ~= "table" and type(stub) ~= "function" then
        return false
    end
    local okLDB, ldb = pcall(stub, "LibDataBroker-1.1", true)
    local okIcon, iconLib = pcall(stub, "LibDBIcon-1.0", true)
    if not (okLDB and ldb and okIcon and iconLib) then
        return false
    end

    local m = GetMinimapSettings()
    if not ldbObject then
        ldbObject = ldb:GetDataObjectByName(LDB_NAME) or ldb:NewDataObject(LDB_NAME, {
            type = "launcher",
            label = "WoW Goblin Helper",
            text = "WoW Goblin Helper",
            icon = ICON_TEXTURE,
            iconCoords = { 0, 1, 0, 1 },
            OnClick = function(_, mouseBtn)
                MinimapButton.HandleClick(mouseBtn)
            end,
            OnTooltipShow = function(tooltip)
                MinimapButton.PopulateTooltip(tooltip)
            end,
        })
    end

    ldbIcon = iconLib
    if not ldbIcon:IsRegistered(LDB_NAME) then
        ldbIcon:Register(LDB_NAME, ldbObject, m)
    else
        ldbIcon:Refresh(LDB_NAME, m)
    end
    local ldbBtn = ldbIcon.GetMinimapButton and ldbIcon:GetMinimapButton(LDB_NAME) or nil
    if ldbBtn and ldbBtn.RegisterForClicks then
        ldbBtn:RegisterForClicks("anyUp")
    end
    ldbRegistered = true

    -- Hide standalone fallback if a late-loading addon provided LibDBIcon after fallback existed
    if button then
        button:Hide()
    end
    return true
end

local function UpdateStandalonePosition(angleDeg)
    if not button or not Minimap then
        return
    end
    local rad = math.rad(angleDeg or 220)
    local radius = (Minimap:GetWidth() / 2) + 6
    local x = math.cos(rad) * radius
    local y = math.sin(rad) * radius
    button:ClearAllPoints()
    button:SetPoint("CENTER", Minimap, "CENTER", x, y)
end

function MinimapButton:IsUsingLibDBIcon()
    return ldbRegistered
end

function MinimapButton:SyncVisibility()
    if not (CreateFrame and Minimap) then
        return
    end
    local m = GetMinimapSettings()

    if TrySetupLibDBIcon() then
        if m.hide then
            ldbIcon:Hide(LDB_NAME)
            local leaBag = _G.LeaPlusGlobalMinimapCombinedButtonFrame
            if leaBag and leaBag.IsShown and leaBag:IsShown() then
                leaBag:Hide()
            end
        else
            ldbIcon:Show(LDB_NAME)
        end
        return
    end

    if m.hide then
        if button then
            button:Hide()
        end
        return
    end

    if not button then
        self:BuildStandaloneButton()
    end
    UpdateStandalonePosition(m.minimapPos)
    button:Show()
end

function MinimapButton:OnEnable()
    if not (CreateFrame and Minimap) then
        return
    end
    if TrySetupLibDBIcon() then
        return
    end
    -- If an addon loading alphabetically after WowGoblinHelper provides LibDBIcon-1.0, check once more at PLAYER_LOGIN
    if not (IsLoggedIn and IsLoggedIn()) then
        WGH.Events:Register("PLAYER_LOGIN", self, self.OnPlayerLogin)
        return
    end
    self:SyncVisibility()
end

function MinimapButton:OnPlayerLogin()
    WGH.Events:Unregister("PLAYER_LOGIN", self)
    self:SyncVisibility()
end

function MinimapButton:OnDisable()
    WGH.Events:UnregisterAll(self)
    if ldbRegistered and ldbIcon then
        ldbIcon:Hide(LDB_NAME)
    end
    if button then
        button:Hide()
    end
end

function MinimapButton:SetShown(shown)
    local m = GetMinimapSettings()
    m.show = shown and true or false
    m.hide = not m.show
    if m.show then
        self:OnEnable()
        self:SyncVisibility()
    else
        self:SyncVisibility()
    end
end

function MinimapButton:BuildStandaloneButton()
    button = CreateFrame("Button", "WowGoblinHelperMinimapButton", Minimap)
    button:SetSize(31, 31)
    button:SetFrameStrata("MEDIUM")
    button:SetFrameLevel(8)
    button:RegisterForClicks("LeftButtonUp", "RightButtonUp", "MiddleButtonUp")
    button:RegisterForDrag("LeftButton")
    button:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

    local bg = button:CreateTexture(nil, "BACKGROUND")
    bg:SetSize(20, 20)
    bg:SetPoint("CENTER", 0, 0)
    bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")

    local icon = button:CreateTexture(nil, "ARTWORK")
    icon:SetSize(20, 20)
    icon:SetPoint("CENTER", 0, 0)
    icon:SetTexture(ICON_TEXTURE)
    icon:SetTexCoord(0, 1, 0, 1)
    button.icon = icon

    local border = button:CreateTexture(nil, "OVERLAY")
    border:SetSize(53, 53)
    border:SetPoint("TOPLEFT", 0, 0)
    border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")

    button:SetScript("OnClick", function(_, mouseBtn)
        MinimapButton.HandleClick(mouseBtn)
    end)

    button:SetScript("OnDragStart", function(self)
        isDragging = true
        self:SetScript("OnUpdate", function()
            local mx, my = Minimap:GetCenter()
            local cx, cy = GetCursorPosition()
            local scale = Minimap:GetEffectiveScale()
            cx, cy = cx / scale, cy / scale
            local angle = math.deg(math.atan2(cy - my, cx - mx)) % 360
            local m = GetMinimapSettings()
            m.angle = angle
            m.minimapPos = angle
            UpdateStandalonePosition(angle)
        end)
    end)

    button:SetScript("OnDragStop", function(self)
        isDragging = false
        self:SetScript("OnUpdate", nil)
    end)

    button:SetScript("OnEnter", function(self)
        if isDragging or not GameTooltip then
            return
        end
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        MinimapButton.PopulateTooltip(GameTooltip)
        GameTooltip:Show()
    end)

    button:SetScript("OnLeave", function()
        if GameTooltip then
            GameTooltip:Hide()
        end
    end)
end
