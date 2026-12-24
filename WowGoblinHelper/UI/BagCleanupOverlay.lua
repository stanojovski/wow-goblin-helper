local _, ns = ...
local WGH = ns.WGH

-- Zero-Taint Full-Bags Slot Border Renderer:
--   * Zero hooksecurefunc or HookScript on ContainerFrameCombinedBags, ContainerFrame1..13, or ItemButtons
--   * Zero parenting or SetPoint anchoring to Blizzard bag frames/buttons (100% UIParent numeric screen coordinates)
--   * Zero mouse capture (EnableMouse(false) click-through) so combat potions/items work natively without taint
--   * Zero idle CPU (watcher frame stays Hidden whenever normal bags have >= 1 free slot)
local BagCleanupOverlay = WGH:RegisterModule("BagCleanupOverlay", {})

local CLOSED_CHECK_INTERVAL = 0.20
local OPEN_SYNC_INTERVAL = 0.033

local watcherFrame = nil
local overlayPool = {}
local visibleButtonsScratch = {}
local elapsedAcc = 0

local function IsSafeNumber(val)
    return type(val) == "number" and not (issecretvalue and issecretvalue(val))
end

local function CreateSlotBorderOverlay(index)
    local f = CreateFrame("Frame", nil, UIParent)
    f:SetSize(36, 36)
    f:EnableMouse(false)
    f:Hide()

    -- Soft inner tint glow around edges (leaves center icon crisp & bottom-right stack count unobstructed)
    local glow = f:CreateTexture(nil, "BACKGROUND")
    glow:SetPoint("TOPLEFT", f, "TOPLEFT", -1, 1)
    glow:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", 1, -1)
    f.glow = glow

    local edgeTop = f:CreateTexture(nil, "OVERLAY")
    local edgeBottom = f:CreateTexture(nil, "OVERLAY")
    local edgeLeft = f:CreateTexture(nil, "OVERLAY")
    local edgeRight = f:CreateTexture(nil, "OVERLAY")
    f.edges = { edgeTop, edgeBottom, edgeLeft, edgeRight }

    -- Compact top-left rank pill (#1 .. #10) so bottom-right stack numbers stay 100% uncovered
    local badgeBg = f:CreateTexture(nil, "OVERLAY", nil, 1)
    badgeBg:SetPoint("TOPLEFT", f, "TOPLEFT", 1, -1)
    badgeBg:SetSize(18, 12)
    f.badgeBg = badgeBg

    local badgeText = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    badgeText:SetPoint("CENTER", badgeBg, "CENTER", 0, 0)
    badgeText:SetJustifyH("CENTER")
    f.badgeText = badgeText

    function f:ApplyRankStyle(rank)
        if self.appliedRank == rank then
            return
        end
        self.appliedRank = rank
        local isPrimary = (rank == 1)
        local thick = isPrimary and 2 or 1.5
        local r, g, b, a = 0.96, 0.68, 0.16, 0.88
        if isPrimary then
            r, g, b, a = 1.00, 0.26, 0.14, 0.98
            self.glow:SetColorTexture(1.00, 0.24, 0.10, 0.16)
            self.badgeBg:SetColorTexture(0.14, 0.03, 0.02, 0.94)
            self.badgeText:SetText("|cffff5533#1|r")
            self.badgeBg:SetWidth(17)
        else
            self.glow:SetColorTexture(0.96, 0.68, 0.16, 0.08)
            self.badgeBg:SetColorTexture(0.08, 0.06, 0.02, 0.90)
            self.badgeText:SetText("|cffffcc44#" .. tostring(rank) .. "|r")
            self.badgeBg:SetWidth(rank >= 10 and 22 or 17)
        end

        edgeTop:ClearAllPoints()
        edgeTop:SetPoint("TOPLEFT", self, "TOPLEFT", 0, 0)
        edgeTop:SetPoint("TOPRIGHT", self, "TOPRIGHT", 0, 0)
        edgeTop:SetHeight(thick)
        edgeTop:SetColorTexture(r, g, b, a)

        edgeBottom:ClearAllPoints()
        edgeBottom:SetPoint("BOTTOMLEFT", self, "BOTTOMLEFT", 0, 0)
        edgeBottom:SetPoint("BOTTOMRIGHT", self, "BOTTOMRIGHT", 0, 0)
        edgeBottom:SetHeight(thick)
        edgeBottom:SetColorTexture(r, g, b, a)

        edgeLeft:ClearAllPoints()
        edgeLeft:SetPoint("TOPLEFT", self, "TOPLEFT", 0, -thick)
        edgeLeft:SetPoint("BOTTOMLEFT", self, "BOTTOMLEFT", 0, thick)
        edgeLeft:SetWidth(thick)
        edgeLeft:SetColorTexture(r, g, b, a)

        edgeRight:ClearAllPoints()
        edgeRight:SetPoint("TOPRIGHT", self, "TOPRIGHT", 0, -thick)
        edgeRight:SetPoint("BOTTOMRIGHT", self, "BOTTOMRIGHT", 0, thick)
        edgeRight:SetWidth(thick)
        edgeRight:SetColorTexture(r, g, b, a)
    end

    f:ApplyRankStyle(index or 2)
    return f
end

local function HideAllOverlays()
    for i = 1, #overlayPool do
        local f = overlayPool[i]
        if f and f:IsShown() then
            f:Hide()
        end
    end
end

-- Fast read-only check whether any default Blizzard bag window is currently open on screen
function BagCleanupOverlay.IsAnyBagFrameShown()
    local cb = _G.ContainerFrameCombinedBags
    if cb and cb.IsShown and cb:IsShown() and not (cb.IsForbidden and cb:IsForbidden()) then
        return true
    end
    local maxFrames = tonumber(_G.NUM_CONTAINER_FRAMES) or 13
    for i = 1, maxFrames do
        local cf = _G["ContainerFrame" .. i]
        if cf and cf.IsShown and cf:IsShown() and not (cf.IsForbidden and cf:IsForbidden()) then
            return true
        end
    end
    return false
end

local function RecordButtonIfVisible(outMap, btn, fallbackBagID)
    if not btn or (btn.IsForbidden and btn:IsForbidden()) then
        return
    end
    if not (btn.IsVisible and btn:IsVisible()) then
        return
    end
    local bagID = (btn.GetBagID and btn:GetBagID()) or btn.bagID or fallbackBagID
    local slot = (btn.GetID and btn:GetID()) or btn.slotIndex
    if IsSafeNumber(bagID) and IsSafeNumber(slot) and bagID >= 0 and slot > 0 then
        outMap[(bagID * 100) + slot] = btn
    end
end

-- Read-only snapshot of currently visible (bagID, slot) buttons; wiped immediately after positioning
local function CollectVisibleBagSlotButtons(outMap)
    WGH.Utils.Wipe(outMap)

    local cb = _G.ContainerFrameCombinedBags
    if cb and cb.IsShown and cb:IsShown() and not (cb.IsForbidden and cb:IsForbidden()) then
        if type(cb.Items) == "table" then
            for _, btn in pairs(cb.Items) do
                RecordButtonIfVisible(outMap, btn, nil)
            end
        end
    end

    local maxFrames = tonumber(_G.NUM_CONTAINER_FRAMES) or 13
    for i = 1, maxFrames do
        local cf = _G["ContainerFrame" .. i]
        if cf and cf.IsShown and cf:IsShown() and not (cf.IsForbidden and cf:IsForbidden()) then
            local cfBagID = (cf.GetBagID and cf:GetBagID()) or (cf.GetID and cf:GetID()) or nil
            if not IsSafeNumber(cfBagID) then
                cfBagID = nil
            end
            if type(cf.Items) == "table" then
                for _, btn in pairs(cf.Items) do
                    RecordButtonIfVisible(outMap, btn, cfBagID)
                end
            elseif cfBagID ~= nil then
                local numSlots = (IsSafeNumber(cf.size) and cf.size) or WGH.Compat.GetContainerNumSlots(cfBagID)
                for j = 1, math.min(numSlots or 36, 40) do
                    RecordButtonIfVisible(outMap, _G["ContainerFrame" .. i .. "Item" .. j], cfBagID)
                end
            end
        end
    end
    return outMap
end

local function SyncOverlayToSlotButton(overlay, btn, rank, uScale)
    if not (btn and btn.GetRect) then
        return false
    end
    local bLeft, bBottom, bWidth, bHeight = btn:GetRect()
    local bScale = (btn.GetEffectiveScale and btn:GetEffectiveScale()) or 1
    if not (IsSafeNumber(bLeft) and IsSafeNumber(bBottom) and IsSafeNumber(bWidth) and IsSafeNumber(bHeight) and IsSafeNumber(bScale)) then
        return false
    end
    if bWidth <= 4 or bHeight <= 4 or uScale <= 0 then
        return false
    end

    local ratio = bScale / uScale
    local x = bLeft * ratio
    local y = bBottom * ratio
    local w = bWidth * ratio
    local h = bHeight * ratio

    local bStrata = (btn.GetFrameStrata and btn:GetFrameStrata()) or "MEDIUM"
    local bLevel = (btn.GetFrameLevel and btn:GetFrameLevel()) or 10
    if not IsSafeNumber(bLevel) then
        bLevel = 10
    end
    local targetLevel = math.min(9500, bLevel + 8)

    if overlay:GetFrameStrata() ~= bStrata then
        overlay:SetFrameStrata(bStrata)
    end
    if overlay:GetFrameLevel() ~= targetLevel then
        overlay:SetFrameLevel(targetLevel)
    end

    overlay:ApplyRankStyle(rank)

    if not overlay.lastX
        or math.abs(x - overlay.lastX) >= 0.25
        or math.abs(y - overlay.lastY) >= 0.25
        or math.abs(w - overlay.lastW) >= 0.25
        or math.abs(h - overlay.lastH) >= 0.25 then
        overlay.lastX, overlay.lastY, overlay.lastW, overlay.lastH = x, y, w, h
        overlay:SetSize(w, h)
        overlay:ClearAllPoints()
        overlay:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", x, y)
    end

    if not overlay:IsShown() then
        overlay:Show()
    end
    return true
end

function BagCleanupOverlay:RefreshPositions()
    if not UIParent or not WGH:IsModuleEnabled("BagCleanupOverlay") then
        HideAllOverlays()
        return
    end
    local bc = WGH:GetModule("BagCleanup")
    if not (bc and bc:IsGeneralBagsFull()) then
        HideAllOverlays()
        if watcherFrame and watcherFrame:IsShown() then
            watcherFrame:Hide()
        end
        return
    end

    if not BagCleanupOverlay.IsAnyBagFrameShown() then
        HideAllOverlays()
        return
    end

    local candidates = bc:GetActiveCandidates()
    if not candidates or #candidates == 0 then
        HideAllOverlays()
        return
    end

    local btnMap = CollectVisibleBagSlotButtons(visibleButtonsScratch)
    local uScale = (UIParent.GetEffectiveScale and UIParent:GetEffectiveScale()) or 1
    if not IsSafeNumber(uScale) or uScale <= 0 then
        uScale = 1
    end

    local usedCount = 0
    for i = 1, #candidates do
        local cand = candidates[i]
        local btn = btnMap[(cand.bagID * 100) + cand.slot]
        if btn then
            usedCount = usedCount + 1
            local overlay = overlayPool[usedCount]
            if not overlay then
                overlay = CreateSlotBorderOverlay(cand.rank or i)
                overlayPool[usedCount] = overlay
            end
            if not SyncOverlayToSlotButton(overlay, btn, cand.rank or i, uScale) then
                overlay:Hide()
            end
        end
    end

    -- Wipe button map immediately so zero Blizzard button references linger across frames
    WGH.Utils.Wipe(btnMap)

    for i = usedCount + 1, #overlayPool do
        if overlayPool[i]:IsShown() then
            overlayPool[i]:Hide()
        end
    end
end

local function EnsureWatcherFrame(self)
    if watcherFrame or not CreateFrame then
        return watcherFrame
    end
    watcherFrame = CreateFrame("Frame", nil, UIParent)
    watcherFrame:Hide()
    watcherFrame:SetScript("OnUpdate", function(_, elapsed)
        elapsedAcc = elapsedAcc + (elapsed or 0)
        local threshold = BagCleanupOverlay.IsAnyBagFrameShown() and OPEN_SYNC_INTERVAL or CLOSED_CHECK_INTERVAL
        if elapsedAcc < threshold then
            return
        end
        elapsedAcc = 0
        self:RefreshPositions()
    end)
    return watcherFrame
end

function BagCleanupOverlay:OnBagFullStateChanged(isFull)
    if not WGH:IsModuleEnabled("BagCleanupOverlay") or not isFull then
        HideAllOverlays()
        if watcherFrame and watcherFrame:IsShown() then
            watcherFrame:Hide()
        end
        return
    end
    local wf = EnsureWatcherFrame(self)
    if wf then
        elapsedAcc = OPEN_SYNC_INTERVAL
        if not wf:IsShown() then
            wf:Show()
        end
        self:RefreshPositions()
    end
end

function BagCleanupOverlay:OnEnable()
    local bc = WGH:GetModule("BagCleanup")
    if bc and bc.SetOverlayCallback then
        bc:SetOverlayCallback(function(isFull)
            self:OnBagFullStateChanged(isFull)
        end)
        self:OnBagFullStateChanged(bc:IsGeneralBagsFull())
    end
end

function BagCleanupOverlay:OnDisable()
    HideAllOverlays()
    if watcherFrame and watcherFrame:IsShown() then
        watcherFrame:Hide()
    end
    local bc = WGH:GetModule("BagCleanup")
    if bc and bc.SetOverlayCallback then
        bc:SetOverlayCallback(nil)
    end
end
