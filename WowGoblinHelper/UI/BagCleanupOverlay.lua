local _, ns = ...
local WGH = ns.WGH

-- Zero-Taint Universal Full-Bags Slot Border Renderer:
--   * Zero hooksecurefunc or HookScript on Blizzard / Forever bag frames or ItemButtons
--   * Zero parenting or SetPoint anchoring to bag frames/buttons (100% UIParent numeric screen coordinates)
--   * Zero mouse capture (EnableMouse(false) click-through) so combat potions/items work natively without taint
--   * Strictly inspects known bag container frames (ContainerFrameCombinedBags, ContainerFrame1..20,
--     ContainerFrameContainer, and explicit third-party bag globals) — never walks UIParent dungeon/unit frames
local BagCleanupOverlay = WGH:RegisterModule("BagCleanupOverlay", {})

local CLOSED_CHECK_INTERVAL = 0.20
local OPEN_SYNC_INTERVAL = 0.033

local watcherFrame = nil
local overlayPool = {}
local visibleButtonsScratch = {}
local elapsedAcc = 0
local wasBagsShown = false

local KNOWN_BAG_ADDON_GLOBALS = {
    "ElvUI_ContainerFrame",
    "Baganator_SingleViewBackpackViewFrame",
    "Baganator_CategoryViewBackpackViewFrame",
    "BagnonInventory1",
    "ArkINV_Frame1",
    "BetterBagsBagBackpack",
}

local EXCLUDED_CHILD_PREFIXES = {
    "Action", "MultiBar", "OverrideAction", "PetAction", "StanceBar", "PossessBar",
    "MainMenuBar", "StatusTracking", "BagsBar", "MicroButton", "MicroMenu",
    "BuffFrame", "DebuffFrame", "TempEnchant", "PlayerFrame", "TargetFrame", "FocusFrame",
    "PartyFrame", "CompactRaid", "CompactParty", "Boss", "Arena",
    "Minimap", "ChatFrame", "GeneralDock", "FloatingChat", "QuickJoin",
    "GameTooltip", "ShoppingTooltip", "ItemRef", "EmbeddedItem",
    "DropDownList", "StaticPopup", "UIDropDown", "SettingsPanel",
    "WowGoblinHelper",
}

-- Secret-value firewall helpers: ALWAYS check `IsSecret(val)` FIRST before any `==`, `~=`, `<`, `>`, or `#`!
local function IsSecret(val)
    local fn = WGH.Compat and WGH.Compat.IsSecretValue
    if fn then
        return fn(val)
    end
    return (issecretvalue and issecretvalue(val)) and true or false
end

local function IsSafeNumber(val)
    if IsSecret(val) then
        return false
    end
    return type(val) == "number" and val == val
end

local function IsSafeString(val)
    if IsSecret(val) then
        return false
    end
    return type(val) == "string"
end

local function IsSafeBoolTrue(val)
    if IsSecret(val) then
        return false
    end
    return val and true or false
end

local function IsSafePositiveInt(val, maxVal)
    return IsSafeNumber(val) and val >= 1 and val <= (maxVal or 60) and math.floor(val) == val
end

local function IsSafeBagInt(val)
    return IsSafeNumber(val) and val >= 0 and val <= 12 and math.floor(val) == val
end

local function FirstSafeBagInt(a, b, c, d, e)
    if IsSafeBagInt(a) then return a end
    if IsSafeBagInt(b) then return b end
    if IsSafeBagInt(c) then return c end
    if IsSafeBagInt(d) then return d end
    if IsSafeBagInt(e) then return e end
    return nil
end

local function FirstSafeSlotInt(a, b, c, d)
    if IsSafePositiveInt(a, 60) then return a end
    if IsSafePositiveInt(b, 60) then return b end
    if IsSafePositiveInt(c, 60) then return c end
    if IsSafePositiveInt(d, 60) then return d end
    return nil
end

local function IsExcludedChildName(name)
    if not IsSafeString(name) or name == "" then
        return false
    end
    for i = 1, #EXCLUDED_CHILD_PREFIXES do
        local p = EXCLUDED_CHILD_PREFIXES[i]
        if name:sub(1, #p) == p then
            return true
        end
    end
    return false
end

-- Pure, Lua-0-truthy-safe extractor for `(bagID, slot, hasExplicitBagAPI)` from any WoW ItemButton.
-- Never lets a pooled button's default `GetID() == 0` short-circuit `slotIndex` / `GetSlotIndex()`!
function BagCleanupOverlay.ExtractButtonBagAndSlot(btn, rootFrame, fallbackBagID)
    if type(btn) ~= "table" or (btn.IsForbidden and btn:IsForbidden()) then
        return nil, nil, false
    end

    local bagID = nil
    local slot = nil
    local explicitAPI = false

    -- 1. Combined getter `GetSlotAndBagID()` (Blizzard ContainerFrameItemButtonMixin)
    if type(btn.GetSlotAndBagID) == "function" then
        explicitAPI = true
        local ok, s, b = pcall(btn.GetSlotAndBagID, btn)
        if ok then
            if IsSafePositiveInt(s, 60) then slot = s end
            if IsSafeBagInt(b) then bagID = b end
        end
    end

    -- 2. Dedicated `GetBagID()` / `GetSlotIndex()` methods
    if type(btn.GetBagID) == "function" then
        explicitAPI = true
        if bagID == nil then
            local ok, b = pcall(btn.GetBagID, btn)
            if ok and IsSafeBagInt(b) then
                bagID = b
            end
        end
    end
    if type(btn.GetSlotIndex) == "function" then
        explicitAPI = true
        if slot == nil then
            local ok, s = pcall(btn.GetSlotIndex, btn)
            if ok and IsSafePositiveInt(s, 60) then
                slot = s
            end
        end
    end

    -- 3. Explicit Lua fields (`bagID` / `bag` / `bagIndex` / `containerID`, `slotIndex` / `slotID` / `slot`)
    if bagID == nil then
        local rawBag = FirstSafeBagInt(btn.bagID, btn.bag, btn.bagIndex, btn.containerID, btn.bag_id)
        if rawBag ~= nil then
            bagID = rawBag
            explicitAPI = true
        end
    end
    if slot == nil then
        local rawSlot = FirstSafeSlotInt(btn.slotIndex, btn.slotID, btn.slot, btn.slot_id)
        if rawSlot ~= nil then
            slot = rawSlot
            explicitAPI = true
        end
    end

    -- 3b. Nested `itemLocation` or `data` table on custom server/addon bag buttons
    if bagID == nil or slot == nil then
        local locTbl = btn.itemLocation
        if not (issecretvalue and issecretvalue(locTbl)) and type(locTbl) == "table" then
            if type(locTbl.GetBagAndSlot) == "function" then
                local okBS, b, s = pcall(locTbl.GetBagAndSlot, locTbl)
                if okBS and IsSafeBagInt(b) and IsSafePositiveInt(s, 60) then
                    bagID = bagID or b
                    slot = slot or s
                    explicitAPI = true
                end
            elseif IsSafeBagInt(locTbl.bagID) and IsSafePositiveInt(locTbl.slotIndex, 60) then
                bagID = bagID or locTbl.bagID
                slot = slot or locTbl.slotIndex
                explicitAPI = true
            end
        end
        local dataTbl = (bagID == nil or slot == nil) and btn.data or nil
        if not (issecretvalue and issecretvalue(dataTbl)) and type(dataTbl) == "table" then
            local db = FirstSafeBagInt(dataTbl.bagID, dataTbl.bag)
            local ds = FirstSafeSlotInt(dataTbl.slotIndex, dataTbl.slotID, dataTbl.slot)
            if db ~= nil and ds ~= nil then
                bagID = bagID or db
                slot = slot or ds
                explicitAPI = true
            end
        end
    end

    -- 4. ItemLocation getter (`GetItemLocation()`)
    if (bagID == nil or slot == nil) and type(btn.GetItemLocation) == "function" then
        local okLoc, loc = pcall(btn.GetItemLocation, btn)
        if okLoc and type(loc) == "table" and type(loc.GetBagAndSlot) == "function" then
            local okBS, b, s = pcall(loc.GetBagAndSlot, loc)
            if okBS and IsSafeBagInt(b) and IsSafePositiveInt(s, 60) then
                bagID = bagID or b
                slot = slot or s
                explicitAPI = true
            end
        end
    end

    -- 5. SecureActionButton item attributes (`bag` / `slot`)
    if (bagID == nil or slot == nil) and type(btn.GetAttribute) == "function" then
        local okB, attrBag = pcall(btn.GetAttribute, btn, "bag")
        local okS, attrSlot = pcall(btn.GetAttribute, btn, "slot")
        if okB and IsSafeBagInt(attrBag) then
            bagID = bagID or attrBag
            explicitAPI = true
        end
        if okS and IsSafePositiveInt(attrSlot, 60) then
            slot = slot or attrSlot
        end
    end

    -- 6. Classic C++ `btn:GetID()` (ONLY when strictly >= 1 so pooled `ID == 0` never short-circuits!)
    if slot == nil and type(btn.GetID) == "function" then
        local okID, id = pcall(btn.GetID, btn)
        if okID and IsSafePositiveInt(id, 60) then
            slot = id
        end
    end

    -- 7. Parent dummy-bag holder `GetID()` or explicit container `fallbackBagID`
    if bagID == nil then
        if IsSafeBagInt(fallbackBagID) then
            bagID = fallbackBagID
        elseif type(btn.GetParent) == "function" then
            local okP, parent = pcall(btn.GetParent, btn)
            if okP and not (issecretvalue and issecretvalue(parent)) and type(parent) == "table"
                and parent ~= UIParent and parent ~= rootFrame then
                local pBag = FirstSafeBagInt(parent.bagID, parent.bag, parent.containerID)
                if pBag ~= nil then
                    bagID = pBag
                    explicitAPI = true
                elseif type(parent.GetID) == "function" then
                    local okPID, pid = pcall(parent.GetID, parent)
                    if okPID and IsSafeBagInt(pid) then
                        bagID = pid
                    end
                end
            end
        end
    end

    if not explicitAPI then
        if type(btn.UpdateQuestItem) == "function" or type(btn.UpdateNewItem) == "function" or type(btn.IsCombinedBagContainer) == "function" then
            explicitAPI = true
        end
    end

    if IsSafeBagInt(bagID) and IsSafePositiveInt(slot, 60) then
        return bagID, slot, explicitAPI
    end
    return nil, nil, false
end

local function CreateSlotBorderOverlay(index)
    local f = CreateFrame("Frame", nil, UIParent)
    f:SetSize(36, 36)
    f:SetFrameStrata("DIALOG")
    f:SetFrameLevel(2)
    f:EnableMouse(false)
    f:Hide()

    local glow = f:CreateTexture(nil, "BACKGROUND")
    glow:SetPoint("TOPLEFT", f, "TOPLEFT", -1, 1)
    glow:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", 1, -1)
    f.glow = glow

    local edgeTop = f:CreateTexture(nil, "BORDER")
    local edgeBottom = f:CreateTexture(nil, "BORDER")
    local edgeLeft = f:CreateTexture(nil, "BORDER")
    local edgeRight = f:CreateTexture(nil, "BORDER")
    f.edges = { edgeTop, edgeBottom, edgeLeft, edgeRight }

    local badgeBg = f:CreateTexture(nil, "ARTWORK")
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
        local thick = isPrimary and 2.5 or 2.0
        local r, g, b, a = 1.00, 0.72, 0.14, 0.94
        if isPrimary then
            r, g, b, a = 1.00, 0.24, 0.12, 1.00
            self.glow:SetColorTexture(1.00, 0.22, 0.08, 0.20)
            self.badgeBg:SetColorTexture(0.16, 0.03, 0.02, 0.95)
            self.badgeText:SetText("|cffff5533#1|r")
            self.badgeBg:SetWidth(18)
        else
            self.glow:SetColorTexture(1.00, 0.72, 0.14, 0.10)
            self.badgeBg:SetColorTexture(0.09, 0.06, 0.02, 0.92)
            self.badgeText:SetText("|cffffd144#" .. tostring(rank) .. "|r")
            self.badgeBg:SetWidth(rank >= 10 and 23 or 18)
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

local function IsButtonSlotSized(btn)
    if not (btn.GetWidth and btn.GetHeight) then
        return true
    end
    local w = btn:GetWidth()
    local h = btn:GetHeight()
    if not (IsSafeNumber(w) and IsSafeNumber(h)) then
        return false
    end
    return w >= 18 and w <= 72 and h >= 18 and h <= 72
end

local function RecordCandidateButton(outMap, btn, rootFrame, fallbackBagID, requireExplicitOrIconMatch)
    if (issecretvalue and issecretvalue(btn)) or type(btn) ~= "table" or (btn.IsForbidden and IsSafeBoolTrue(btn:IsForbidden())) then
        return false
    end
    if not (btn.IsVisible and IsSafeBoolTrue(btn:IsVisible())) then
        return false
    end
    if btn.GetObjectType then
        local okT, objType = pcall(btn.GetObjectType, btn)
        if not okT or not IsSafeString(objType) then
            return false
        end
        if objType ~= "Button" and objType ~= "ItemButton" and objType ~= "CheckButton" then
            return false
        end
    end
    if not IsButtonSlotSized(btn) then
        return false
    end

    local bagID, slot, explicitAPI = BagCleanupOverlay.ExtractButtonBagAndSlot(btn, rootFrame, fallbackBagID)
    if bagID == nil or slot == nil then
        return false
    end

    local maxSlots = WGH.Compat.GetContainerNumSlots(bagID)
    if not maxSlots or maxSlots <= 0 or slot > maxSlots then
        return false
    end

    if requireExplicitOrIconMatch and not explicitAPI then
        local iconRegion = btn.icon or btn.Icon
        local btnTex = (type(iconRegion) == "table" and iconRegion.GetTexture and iconRegion:GetTexture()) or nil
        local _, _, _, _, _, expectedIcon = WGH.Compat.GetContainerItemMinimal(bagID, slot)
        local texSafe = IsSafeNumber(btnTex) or IsSafeString(btnTex)
        local expSafe = IsSafeNumber(expectedIcon) or IsSafeString(expectedIcon)
        if not (texSafe and expSafe and btnTex == expectedIcon) then
            return false
        end
    end

    outMap[(bagID * 100) + slot] = btn
    return true
end

-- Walks `.Items`, `.itemButtonPool`, and C++ child frames (up to depth 7) of a known bag window read-only
local function HarvestButtonsFromBagRoot(outMap, rootFrame, fallbackBagID, requireVerify)
    if (issecretvalue and issecretvalue(rootFrame)) or type(rootFrame) ~= "table"
        or (rootFrame.IsForbidden and IsSafeBoolTrue(rootFrame:IsForbidden())) then
        return 0
    end
    if not (rootFrame.IsShown and IsSafeBoolTrue(rootFrame:IsShown())) then
        return 0
    end

    local found = 0

    local itemsTbl = rootFrame.Items or rootFrame.ItemButtons
    if not (issecretvalue and issecretvalue(itemsTbl)) and type(itemsTbl) == "table" then
        for _, btn in pairs(itemsTbl) do
            if RecordCandidateButton(outMap, btn, rootFrame, fallbackBagID, requireVerify) then
                found = found + 1
            end
        end
    end

    local pool = rootFrame.itemButtonPool
    if not (issecretvalue and issecretvalue(pool)) and type(pool) == "table" and type(pool.EnumerateActive) == "function" then
        local okPool, iter, state, init = pcall(pool.EnumerateActive, pool)
        if okPool and type(iter) == "function" then
            for btn in iter, state, init do
                if RecordCandidateButton(outMap, btn, rootFrame, fallbackBagID, requireVerify) then
                    found = found + 1
                end
            end
        end
    end

    local function walkChildren(node, depth, inheritedBagID)
        if depth > 7 or (issecretvalue and issecretvalue(node)) or type(node) ~= "table"
            or (node.IsForbidden and IsSafeBoolTrue(node:IsForbidden())) then
            return
        end
        if node ~= rootFrame and not (node.IsShown and IsSafeBoolTrue(node:IsShown())) then
            return
        end
        if node ~= rootFrame then
            RecordCandidateButton(outMap, node, rootFrame, inheritedBagID, requireVerify)
        end
        if not node.GetChildren then
            return
        end
        local nKids = node.GetNumChildren and node:GetNumChildren() or 0
        if not IsSafeNumber(nKids) or nKids <= 0 or nKids > 300 then
            return
        end
        local kids = { node:GetChildren() }
        for i = 1, #kids do
            local child = kids[i]
            if not (issecretvalue and issecretvalue(child)) and type(child) == "table"
                and not (child.IsForbidden and IsSafeBoolTrue(child:IsForbidden())) then
                local childName = child.GetName and child:GetName() or nil
                if not IsExcludedChildName(childName) then
                    walkChildren(child, depth + 1, inheritedBagID)
                end
            end
        end
    end

    walkChildren(rootFrame, 0, fallbackBagID)
    for _ in pairs(outMap) do
        found = found + 1
    end
    return found
end

local function IsRootFrameShown(frame)
    return not (issecretvalue and issecretvalue(frame))
        and type(frame) == "table"
        and not (frame.IsForbidden and IsSafeBoolTrue(frame:IsForbidden()))
        and (frame.IsShown and IsSafeBoolTrue(frame:IsShown()))
end

function BagCleanupOverlay.IsAnyBagFrameShown()
    if IsRootFrameShown(_G.ContainerFrameCombinedBags) then
        return true
    end
    local maxFrames = tonumber(_G.NUM_CONTAINER_FRAMES) or 20
    for i = 1, maxFrames do
        if IsRootFrameShown(_G["ContainerFrame" .. i]) then
            return true
        end
    end
    local cfc = _G.ContainerFrameContainer
    if type(cfc) == "table" and type(cfc.ContainerFrames) == "table" then
        for _, cf in pairs(cfc.ContainerFrames) do
            if IsRootFrameShown(cf) then
                return true
            end
        end
    end
    for i = 1, #KNOWN_BAG_ADDON_GLOBALS do
        if IsRootFrameShown(_G[KNOWN_BAG_ADDON_GLOBALS[i]]) then
            return true
        end
    end
    return false
end

function BagCleanupOverlay.CollectVisibleBagSlotButtons(outMap, explicitRoots)
    WGH.Utils.Wipe(outMap)

    if type(explicitRoots) == "table" then
        for i = 1, #explicitRoots do
            local r = explicitRoots[i]
            if IsRootFrameShown(r) then
                HarvestButtonsFromBagRoot(outMap, r, nil, false)
            end
        end
        return outMap
    end

    local cb = _G.ContainerFrameCombinedBags
    if IsRootFrameShown(cb) then
        HarvestButtonsFromBagRoot(outMap, cb, nil, false)
    end

    local maxFrames = tonumber(_G.NUM_CONTAINER_FRAMES) or 20
    for i = 1, maxFrames do
        local cf = _G["ContainerFrame" .. i]
        if IsRootFrameShown(cf) then
            local cfBagID = nil
            if type(cf.GetBagID) == "function" then
                local okB, b = pcall(cf.GetBagID, cf)
                if okB and IsSafeBagInt(b) then cfBagID = b end
            end
            if cfBagID == nil and type(cf.GetID) == "function" then
                local okID, id = pcall(cf.GetID, cf)
                if okID and IsSafeBagInt(id) then cfBagID = id end
            end
            HarvestButtonsFromBagRoot(outMap, cf, cfBagID, false)
        end
    end

    local cfc = _G.ContainerFrameContainer
    if type(cfc) == "table" and type(cfc.ContainerFrames) == "table" then
        for _, cf in pairs(cfc.ContainerFrames) do
            if IsRootFrameShown(cf) then
                local cfBagID = (type(cf.GetBagID) == "function" and select(2, pcall(cf.GetBagID, cf))) or nil
                if not IsSafeBagInt(cfBagID) then cfBagID = nil end
                HarvestButtonsFromBagRoot(outMap, cf, cfBagID, false)
            end
        end
    end

    for i = 1, #KNOWN_BAG_ADDON_GLOBALS do
        local addonRoot = _G[KNOWN_BAG_ADDON_GLOBALS[i]]
        if IsRootFrameShown(addonRoot) then
            HarvestButtonsFromBagRoot(outMap, addonRoot, nil, true)
        end
    end

    return outMap
end

local function ReadButtonScreenRect(btn)
    if btn.GetRect then
        local l, b, w, h = btn:GetRect()
        if IsSafeNumber(l) and IsSafeNumber(b) and IsSafeNumber(w) and IsSafeNumber(h) and w > 4 and h > 4 then
            return l, b, w, h
        end
    end
    if btn.GetLeft and btn.GetBottom and btn.GetWidth and btn.GetHeight then
        local l, b, w, h = btn:GetLeft(), btn:GetBottom(), btn:GetWidth(), btn:GetHeight()
        if IsSafeNumber(l) and IsSafeNumber(b) and IsSafeNumber(w) and IsSafeNumber(h) and w > 4 and h > 4 then
            return l, b, w, h
        end
    end
    return nil
end

local function ReadHubOccluderRect(uScale)
    local hubWin = _G.WowGoblinHelperHubWindow
    if not IsRootFrameShown(hubWin) then
        return nil
    end
    local hl, hb, hw, hh = ReadButtonScreenRect(hubWin)
    local hScale = (hubWin.GetEffectiveScale and hubWin:GetEffectiveScale()) or 1
    if not (hl and IsSafeNumber(hScale) and hScale > 0 and uScale > 0) then
        return nil
    end
    local r = hScale / uScale
    return hl * r, hb * r, (hl + hw) * r, (hb + hh) * r
end

function BagCleanupOverlay.ResolveOverlayStrata(btnStrata)
    -- In Modern 16001 / Forever, ContainerFrameCombinedBags & ContainerFrame1..13 use `toplevel="true"`
    -- and float in MEDIUM/HIGH strata (or return secret frameLevel/strata values). Rendering click-through
    -- overlays in DIALOG strata (level 2) guarantees visibility above all bag backdrops & icons while
    -- staying strictly below GameTooltip (TOOLTIP), dropdowns (FULLSCREEN_DIALOG), and raised dialogs.
    if IsSafeString(btnStrata) and (btnStrata == "DIALOG" or btnStrata == "FULLSCREEN") then
        return "FULLSCREEN", 2
    end
    return "DIALOG", 2
end

local function SyncOverlayToSlotButton(overlay, btn, rank, uScale, occL, occB, occR, occT)
    if not btn then
        return false
    end
    local bLeft, bBottom, bWidth, bHeight = ReadButtonScreenRect(btn)
    local bScale = (btn.GetEffectiveScale and btn:GetEffectiveScale()) or 1
    if not (bLeft and IsSafeNumber(bScale) and bScale > 0 and uScale > 0) then
        return false
    end

    local ratio = bScale / uScale
    local x = bLeft * ratio
    local y = bBottom * ratio
    local w = bWidth * ratio
    local h = bHeight * ratio

    if occL then
        local cx = x + (w * 0.5)
        local cy = y + (h * 0.5)
        if cx >= occL and cx <= occR and cy >= occB and cy <= occT then
            return false
        end
    end

    local rawStrata = btn.GetFrameStrata and btn:GetFrameStrata() or nil
    local targetStrata, targetLevel = BagCleanupOverlay.ResolveOverlayStrata(rawStrata)

    if overlay:GetFrameStrata() ~= targetStrata then
        overlay:SetFrameStrata(targetStrata)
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
    if not (bc and bc:IsCleanupActive()) then
        HideAllOverlays()
        if watcherFrame and watcherFrame:IsShown() then
            watcherFrame:Hide()
        end
        return
    end

    if not BagCleanupOverlay.IsAnyBagFrameShown()
        or IsRootFrameShown(_G.GameMenuFrame)
        or IsRootFrameShown(_G.SettingsPanel) then
        HideAllOverlays()
        return
    end

    local candidates = bc:GetActiveCandidates()
    if not candidates or #candidates == 0 then
        HideAllOverlays()
        return
    end

    local btnMap = BagCleanupOverlay.CollectVisibleBagSlotButtons(visibleButtonsScratch)
    local uScale = (UIParent.GetEffectiveScale and UIParent:GetEffectiveScale()) or 1
    if not IsSafeNumber(uScale) or uScale <= 0 then
        uScale = 1
    end
    local occL, occB, occR, occT = ReadHubOccluderRect(uScale)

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
            if not SyncOverlayToSlotButton(overlay, btn, cand.rank or i, uScale, occL, occB, occR, occT) then
                overlay:Hide()
            end
        end
    end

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
        local bagsShown = BagCleanupOverlay.IsAnyBagFrameShown()
        if not bagsShown then
            if wasBagsShown then
                wasBagsShown = false
                elapsedAcc = 0
                HideAllOverlays()
                local bc = WGH:GetModule("BagCleanup")
                if bc and bc.OnBagsVisibilityChanged then
                    bc:OnBagsVisibilityChanged(false)
                end
            end
            elapsedAcc = elapsedAcc + (elapsed or 0)
            if elapsedAcc < CLOSED_CHECK_INTERVAL then
                return
            end
            elapsedAcc = 0
            self:RefreshPositions()
            return
        end
        if not wasBagsShown then
            wasBagsShown = true
            elapsedAcc = 0
            local bc = WGH:GetModule("BagCleanup")
            if bc and bc.OnBagsVisibilityChanged then
                bc:OnBagsVisibilityChanged(true)
            end
            self:RefreshPositions()
            return
        end
        elapsedAcc = elapsedAcc + (elapsed or 0)
        if elapsedAcc < OPEN_SYNC_INTERVAL then
            return
        end
        elapsedAcc = 0
        self:RefreshPositions()
    end)
    return watcherFrame
end

function BagCleanupOverlay:OnBagFullStateChanged(isActive)
    if not WGH:IsModuleEnabled("BagCleanupOverlay") or not isActive then
        wasBagsShown = false
        HideAllOverlays()
        if watcherFrame and watcherFrame:IsShown() then
            watcherFrame:Hide()
        end
        return
    end
    local wf = EnsureWatcherFrame(self)
    if wf then
        local bagsShown = BagCleanupOverlay.IsAnyBagFrameShown()
        wasBagsShown = bagsShown
        if bagsShown then
            local bc = WGH:GetModule("BagCleanup")
            if bc and bc.OnBagsVisibilityChanged then
                bc:OnBagsVisibilityChanged(true)
            end
        end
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
        bc:SetOverlayCallback(function(isActive)
            self:OnBagFullStateChanged(isActive)
        end)
        self:OnBagFullStateChanged(bc:IsCleanupActive())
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
