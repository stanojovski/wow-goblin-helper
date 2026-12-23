local _, ns = ...
local WGH = ns.WGH

local AH = WGH:GetModule("AuctionHouse")

--------------------------------------------------------------------------------
-- BLIZZARD NATIVE SELL-FRAME CACHE WARMUP & ZERO-TAINT EVENT GATE
--------------------------------------------------------------------------------
local guardedSellFrames = {}
local ahActionHooksInstalled = false
local setPostItemHooked = false
local pendingEmptyingBag = nil
local pendingEmptyingSlot = nil
local warmupScratchSeen = {}
local lastBagWarmupAt = 0
local reusableWarmupLoc = (ItemLocation and ItemLocation.CreateEmpty) and ItemLocation:CreateEmpty() or nil
local readinessPollPending = false
local readinessPollTicks = 0
local MAX_READINESS_POLL_TICKS = 25

local function ClearPendingEmptyingSlot()
    pendingEmptyingBag = nil
    pendingEmptyingSlot = nil
end

local function AcquireReusableBagLoc(bag, slot)
    if not ItemLocation then
        return nil
    end
    if reusableWarmupLoc and reusableWarmupLoc.SetBagAndSlot then
        reusableWarmupLoc:SetBagAndSlot(bag, slot)
        return reusableWarmupLoc
    end
    if ItemLocation.CreateFromBagAndSlot then
        return ItemLocation:CreateFromBagAndSlot(bag, slot)
    end
    return nil
end

local function GetLocationBagAndSlot(loc)
    if not loc then
        return nil, nil
    end
    if type(loc.GetBagAndSlot) == "function" then
        local ok, b, s = pcall(loc.GetBagAndSlot, loc)
        if ok and b ~= nil and s ~= nil then
            return b, s
        end
    end
    return loc.bagID, loc.slotIndex
end

local function IsPendingEmptyingLocation(loc)
    if pendingEmptyingBag == nil or pendingEmptyingSlot == nil or not loc then
        return false
    end
    local b, s = GetLocationBagAndSlot(loc)
    return b == pendingEmptyingBag and s == pendingEmptyingSlot
end

local function GetValidBagSlotItem(loc)
    if not loc then
        return nil, 0
    end
    if C_Item and C_Item.DoesItemExist then
        local okExist, exists = pcall(C_Item.DoesItemExist, loc)
        if okExist and not exists then
            return nil, 0
        end
    end
    local b, s = GetLocationBagAndSlot(loc)
    if b ~= nil and s ~= nil then
        local itemID, stackCount = WGH.Compat.GetContainerItemMinimal(b, s)
        if not itemID or (stackCount or 0) <= 0 then
            return nil, 0
        end
        return itemID, stackCount
    end
    if C_Item and C_Item.GetItemID then
        local ok, itemID = pcall(C_Item.GetItemID, loc)
        if ok and itemID and itemID > 0 then
            return itemID, 1
        end
    end
    return nil, 0
end

local function ScheduleSellReadinessPoll()
    if readinessPollPending or readinessPollTicks >= MAX_READINESS_POLL_TICKS then
        return
    end
    readinessPollPending = true
    WGH.Compat.After(0.08, function()
        readinessPollPending = false
        if not (AuctionHouseFrame and AuctionHouseFrame:IsShown()) then
            readinessPollTicks = 0
            return
        end
        readinessPollTicks = readinessPollTicks + 1
        AH:SyncAllSellFrameEvents()
    end)
end

-- Full 68-page Browse Scans stream ~7,200+ items through C_AuctionHouse, evicting the player's bag items
-- from WoW's C++ ItemKeyInfo / ItemSparse deposit LRU cache (causing Blizzard_AuctionHouseSellFrame.lua:477 & :189 nil errors).
-- Proactively re-warming unique unbound bag items keeps them hot in C++ cache without consuming AH throttle!
function AH:WarmBagItemsForAH(forceForTest)
    if not forceForTest and not (AuctionHouseFrame and AuctionHouseFrame:IsShown() and C_AuctionHouse) then
        return
    end
    local nowExact = (GetTime and GetTime()) or 0
    if not forceForTest and nowExact > 0 and (nowExact - lastBagWarmupAt) < 1.0 then
        return
    end
    lastBagWarmupAt = nowExact
    WGH.Utils.Wipe(warmupScratchSeen)

    local hasAH = C_AuctionHouse ~= nil
    local canWarmKey = hasAH and C_AuctionHouse.GetItemKeyFromItem and C_AuctionHouse.GetItemKeyInfo

    for _, bag in ipairs(WGH.Compat.GetPlayerBagIDs()) do
        local slots = WGH.Compat.GetContainerNumSlots(bag)
        for slot = 1, slots do
            local itemID, count, link, _, isBound = WGH.Compat.GetContainerItemMinimal(bag, slot)
            if itemID and (count or 0) > 0 and not isBound then
                local suffix = WGH.Utils.GetItemSuffixFromLink(link) or 0
                local dedupKey = (itemID * 100000) + math.abs(suffix)
                if not warmupScratchSeen[dedupKey] then
                    warmupScratchSeen[dedupKey] = true
                    if not WGH.Compat.IsItemCached(itemID) then
                        WGH.Compat.RequestLoadItemData(itemID)
                    end
                    local loc = AcquireReusableBagLoc(bag, slot)
                    if canWarmKey and loc then
                        local okKey, itemKey = pcall(C_AuctionHouse.GetItemKeyFromItem, loc)
                        if okKey and itemKey then
                            pcall(C_AuctionHouse.GetItemKeyInfo, itemKey)
                        end
                    end
                    if hasAH then
                        local isComm = WGH.Compat.IsItemCommodityCached(itemID)
                        if isComm == nil and loc and C_AuctionHouse.GetItemCommodityStatus then
                            local okStatus, status = pcall(C_AuctionHouse.GetItemCommodityStatus, loc)
                            if okStatus and Enum and Enum.ItemCommodityStatus then
                                isComm = (status == Enum.ItemCommodityStatus.Commodity)
                            end
                        end
                        if isComm == true and C_AuctionHouse.CalculateCommodityDeposit then
                            pcall(C_AuctionHouse.CalculateCommodityDeposit, itemID, 1, 1)
                        elseif isComm == false and loc and C_AuctionHouse.CalculateItemDeposit then
                            pcall(C_AuctionHouse.CalculateItemDeposit, loc, 1, 1)
                        end
                    end
                end
            end
        end
    end
end

-- Strict read-only verification that Blizzard's SellFrame can execute CanPostItem() (line 477) without any nil error.
-- Returns: isSafeToDispatchEvent (bool), canEnablePostButtonNow (bool), isSlotAlive (bool)
local function EvaluateSellFrameReadiness(sf)
    if not sf or not sf.IsShown or not sf:IsShown() then
        return false, false, false
    end
    local loc = sf.GetItem and sf:GetItem() or nil
    if not loc then
        -- SellFrame:CanPostItem() returns `false` at line 473 (before line 477) when itemLocation is nil
        return true, false, true
    end
    if IsPendingEmptyingLocation(loc) then
        return false, false, false
    end

    local itemID, stackCount = GetValidBagSlotItem(loc)
    if not itemID or stackCount <= 0 then
        return false, false, false
    end

    -- 1. Base item data cached in client memory
    if not WGH.Compat.IsItemCached(itemID) then
        WGH.Compat.RequestLoadItemData(itemID)
        return false, false, true
    end

    -- 2. C++ CAuctionHouse ItemKeyInfo cached (triggers async ITEM_KEY_ITEM_INFO_RECEIVED when nil)
    if C_AuctionHouse and C_AuctionHouse.GetItemKeyFromItem and C_AuctionHouse.GetItemKeyInfo then
        local okKey, itemKey = pcall(C_AuctionHouse.GetItemKeyFromItem, loc)
        if not okKey or not itemKey then
            return false, false, true
        end
        local okInfo, keyInfo = pcall(C_AuctionHouse.GetItemKeyInfo, itemKey)
        if not okInfo or keyInfo == nil then
            return false, false, true
        end
    end

    -- 3. Blizzard's deposit getter returns a real number (never nil)
    if type(sf.GetDeposit) == "function" then
        local okDep, dep = pcall(sf.GetDeposit, sf)
        if not okDep or type(dep) ~= "number" then
            WGH.Compat.RequestLoadItemData(itemID)
            return false, false, true
        end
    end

    -- 4. Read-only dry-run of Blizzard's untouched CanPostItem() (executes line 477 safely inside pcall)
    if type(sf.CanPostItem) == "function" then
        local okPost, canPost = pcall(sf.CanPostItem, sf)
        if not okPost then
            WGH.Compat.RequestLoadItemData(itemID)
            return false, false, true
        end
        return true, (canPost == true), true
    end

    return true, false, true
end

-- Pure C++ Frame:RegisterEvent / UnregisterEvent + Button:Enable/Disable gate
-- (Writes ZERO Lua keys to Blizzard tables and NEVER calls SetItem/SetDisplayMode — 100% taint-free!)
local function SyncSellFrameEvents(sf)
    if not sf or not sf.RegisterEvent or not sf.UnregisterEvent then
        return
    end
    if not sf.IsShown or not sf:IsShown() then
        sf:UnregisterEvent("AUCTION_HOUSE_THROTTLED_SYSTEM_READY")
        return
    end

    local isSafe, canPostNow, slotAlive = EvaluateSellFrameReadiness(sf)

    local searchEvent = (AuctionHouseFrame and sf == AuctionHouseFrame.CommoditiesSellFrame and "COMMODITY_SEARCH_RESULTS_UPDATED")
        or (AuctionHouseFrame and sf == AuctionHouseFrame.ItemSellFrame and "ITEM_SEARCH_RESULTS_UPDATED")
        or nil
    if searchEvent then
        if slotAlive then
            sf:RegisterEvent(searchEvent)
        else
            sf:UnregisterEvent(searchEvent)
        end
    end

    if isSafe then
        sf:RegisterEvent("AUCTION_HOUSE_THROTTLED_SYSTEM_READY")
        local pb = sf.PostButton
        if canPostNow then
            readinessPollTicks = 0
            if pb and pb.Enable and pb.IsEnabled and not pb:IsEnabled() then
                pb:Enable()
            end
        elseif slotAlive and sf.GetItem and sf:GetItem() ~= nil and pb and pb.IsEnabled and not pb:IsEnabled() then
            ScheduleSellReadinessPoll()
        end
    else
        sf:UnregisterEvent("AUCTION_HOUSE_THROTTLED_SYSTEM_READY")
        if not slotAlive then
            if sf.PostButton and sf.PostButton.Disable then
                sf.PostButton:Disable()
            end
        else
            ScheduleSellReadinessPoll()
        end
    end
end
AH.EvaluateSellFrameReadiness = EvaluateSellFrameReadiness
AH.SyncSellFrameEvents = SyncSellFrameEvents

function AH:SyncAllSellFrameEvents()
    if not AuctionHouseFrame then
        return
    end
    SyncSellFrameEvents(AuctionHouseFrame.CommoditiesSellFrame)
    SyncSellFrameEvents(AuctionHouseFrame.ItemSellFrame)
end

function AH:ResetGuardSession(resetWarmupCooldown)
    ClearPendingEmptyingSlot()
    if resetWarmupCooldown then
        lastBagWarmupAt = 0
    end
end

function AH:RecoverPendingEmptyingSlot()
    if pendingEmptyingBag ~= nil then
        ClearPendingEmptyingSlot()
        if AuctionHouseFrame and AuctionHouseFrame:IsShown() then
            self:SyncAllSellFrameEvents()
        end
    end
end

function AH:OnGuardBagUpdate()
    lastBagWarmupAt = 0
    if pendingEmptyingBag ~= nil and pendingEmptyingSlot ~= nil then
        local itemID, stackCount = WGH.Compat.GetContainerItemMinimal(pendingEmptyingBag, pendingEmptyingSlot)
        if not itemID or (stackCount or 0) <= 0 then
            ClearPendingEmptyingSlot()
        end
    end
    if AuctionHouseFrame and AuctionHouseFrame:IsShown() then
        self:SyncAllSellFrameEvents()
    end
end

local function OnSellItemSlotChanged(_, itemLocation)
    local hasItem = not (issecretvalue and issecretvalue(itemLocation)) and itemLocation ~= nil
    if hasItem and AH.OnNativePostItem then
        AH:OnNativePostItem()
    end
    ClearPendingEmptyingSlot()
    readinessPollTicks = 0
    AH:SyncAllSellFrameEvents()
end

local function OnPostAttempt(item, _, quantity)
    if not AuctionHouseFrame or not item then
        return
    end
    local bagID, slotIndex = GetLocationBagAndSlot(item)
    if bagID ~= nil and slotIndex ~= nil then
        local itemID, stackCount = WGH.Compat.GetContainerItemMinimal(bagID, slotIndex)
        local isPartialStack = itemID and stackCount and quantity and quantity < stackCount
        if not isPartialStack then
            pendingEmptyingBag = bagID
            pendingEmptyingSlot = slotIndex
        end
    end
    AH:SyncAllSellFrameEvents()
end

local function GuardSingleSellFrame(sf)
    if not sf or guardedSellFrames[sf] then
        return
    end
    guardedSellFrames[sf] = true
    -- Ensure WGH.Events always precedes SellFrame in C++'s AUCTION_HOUSE_THROTTLED_SYSTEM_READY listener list
    if sf.UnregisterEvent then
        sf:UnregisterEvent("AUCTION_HOUSE_THROTTLED_SYSTEM_READY")
    end
    if hooksecurefunc and type(sf.SetItem) == "function" then
        hooksecurefunc(sf, "SetItem", OnSellItemSlotChanged)
    end
    if sf.HookScript then
        sf:HookScript("OnShow", function(self)
            readinessPollTicks = 0
            SyncSellFrameEvents(self)
        end)
        sf:HookScript("OnHide", function(self)
            if self.UnregisterEvent then
                self:UnregisterEvent("AUCTION_HOUSE_THROTTLED_SYSTEM_READY")
            end
        end)
    end
end

function AH:GuardBlizzSellFrames()
    if not ahActionHooksInstalled and hooksecurefunc and C_AuctionHouse then
        ahActionHooksInstalled = true
        if C_AuctionHouse.PostCommodity then
            hooksecurefunc(C_AuctionHouse, "PostCommodity", OnPostAttempt)
        end
        if C_AuctionHouse.PostItem then
            hooksecurefunc(C_AuctionHouse, "PostItem", OnPostAttempt)
        end
        if C_AuctionHouse.CancelAuction then
            hooksecurefunc(C_AuctionHouse, "CancelAuction", function(auctionID)
                if AH.MarkAuctionCanceling then
                    AH:MarkAuctionCanceling(auctionID)
                end
            end)
        end
    end
    if not AuctionHouseFrame then
        return
    end
    if not setPostItemHooked and hooksecurefunc and type(AuctionHouseFrame.SetPostItem) == "function" then
        setPostItemHooked = true
        hooksecurefunc(AuctionHouseFrame, "SetPostItem", OnSellItemSlotChanged)
    end
    GuardSingleSellFrame(AuctionHouseFrame.CommoditiesSellFrame)
    GuardSingleSellFrame(AuctionHouseFrame.ItemSellFrame)
    self:SyncAllSellFrameEvents()
end

--------------------------------------------------------------------------------
-- READ-ONLY BLIZZARD AH HIERARCHY LAYER MEASUREMENT & TAB SELECTION INSPECTION
--------------------------------------------------------------------------------
local STRATA_TO_RANK = {
    WORLD             = 0,
    BACKGROUND        = 1,
    LOW               = 2,
    MEDIUM            = 3,
    HIGH              = 4,
    DIALOG            = 5,
    FULLSCREEN        = 6,
    FULLSCREEN_DIALOG = 7,
    TOOLTIP           = 8,
}

local RANK_TO_STRATA = {
    [0] = "WORLD",
    [1] = "BACKGROUND",
    [2] = "LOW",
    [3] = "MEDIUM",
    [4] = "HIGH",
    [5] = "DIALOG",
    [6] = "FULLSCREEN",
    [7] = "FULLSCREEN_DIALOG",
    [8] = "TOOLTIP",
}

local chromeIgnoreScratch = {}
local levelOffsetScratch = {}
local levelOrderScratch = {}

local function BuildChromeIgnoreSet(ahFrame, blizzTabs)
    local ignore = WGH.Utils.Wipe(chromeIgnoreScratch)
    if AH.PopulateOverlayIgnoreSet then
        AH:PopulateOverlayIgnoreSet(ignore)
    end
    if ahFrame then
        if ahFrame.NineSlice then ignore[ahFrame.NineSlice] = true end
        if ahFrame.PortraitContainer then ignore[ahFrame.PortraitContainer] = true end
        if ahFrame.TitleContainer then ignore[ahFrame.TitleContainer] = true end
        if ahFrame.CloseButton then ignore[ahFrame.CloseButton] = true end
        if ahFrame.MoneyFrameBorder then ignore[ahFrame.MoneyFrameBorder] = true end
        if ahFrame.MoneyFrameInset then ignore[ahFrame.MoneyFrameInset] = true end
        if ahFrame.Bg then ignore[ahFrame.Bg] = true end
        if ahFrame.TopTileStreaks then ignore[ahFrame.TopTileStreaks] = true end
    end
    if blizzTabs then
        for _, t in ipairs(blizzTabs) do
            ignore[t] = true
        end
    end
    return ignore
end

local function ScanDescendantMaxLayer(frame, ignoreSet, depth, bestRank, bestLevel)
    if not frame or depth > 10 or not frame.GetChildren then
        return bestRank, bestLevel
    end
    local count = select("#", frame:GetChildren())
    for i = 1, count do
        local child = select(i, frame:GetChildren())
        if child and not ignoreSet[child] then
            local sName = (child.GetFrameStrata and child:GetFrameStrata()) or nil
            local r = (sName and STRATA_TO_RANK[sName]) or bestRank
            -- Cap content strata scan at DIALOG (5) so tooltip-strata attachments never hijack window strata
            if r <= 5 then
                local lvl = (child.GetFrameLevel and child:GetFrameLevel()) or 0
                if r > bestRank then
                    bestRank = r
                    bestLevel = lvl
                elseif r == bestRank and lvl > bestLevel then
                    bestLevel = lvl
                end
            end
            bestRank, bestLevel = ScanDescendantMaxLayer(child, ignoreSet, depth + 1, bestRank, bestLevel)
        end
    end
    return bestRank, bestLevel
end

function AH.ResolveBlizzTitleRegion(ahFrame)
    if not ahFrame then
        return nil
    end
    if ahFrame.TitleContainer and ahFrame.TitleContainer.TitleText then
        return ahFrame.TitleContainer.TitleText
    end
    if type(ahFrame.GetTitleText) == "function" then
        local ok, fs = pcall(ahFrame.GetTitleText, ahFrame)
        if ok and fs then
            return fs
        end
    end
    return ahFrame.TitleText or _G.AuctionHouseFrameTitleText or nil
end

-- Pure read-only measurement of AuctionHouseFrame's hierarchy returning a 2-tier layout:
--   1. (shellStrata, shellLevel): background shell strictly BELOW PortraitContainer, NineSlice & CloseButton
--      so the round auctioneer portrait, top horizontal gold divider, and outer gold borders render 100% natively on top!
--   2. (interactiveStrata, interactiveLevel): interactive views (y <= -60, clear of portrait/borders) strictly ABOVE
--      500-level Sell/Auctions buttons so invisible alpha=0 widgets never intercept mouse clicks!
function AH.ComputeOverlayLayering(ahFrame, blizzTabs)
    if not ahFrame then
        return "MEDIUM", 20, "MEDIUM", 55, "MEDIUM", 60
    end
    local ahStrata = (ahFrame.GetFrameStrata and ahFrame:GetFrameStrata()) or "MEDIUM"
    local ahRank = STRATA_TO_RANK[ahStrata] or 3
    local baseLevel = (ahFrame.GetFrameLevel and ahFrame:GetFrameLevel()) or 1

    local ignoreSet = BuildChromeIgnoreSet(ahFrame, blizzTabs)
    local maxRank, maxLevel = ScanDescendantMaxLayer(ahFrame, ignoreSet, 1, ahRank, baseLevel)

    -- Tier 1: Background shell strictly below PortraitContainer, NineSlice, and CloseButton
    local minChromeLevel = nil
    for _, chrome in ipairs({ ahFrame.PortraitContainer, ahFrame.NineSlice, ahFrame.CloseButton }) do
        if chrome then
            local cStrata = (chrome.GetFrameStrata and chrome:GetFrameStrata()) or ahStrata
            local cRank = STRATA_TO_RANK[cStrata] or ahRank
            local cLevel = (chrome.GetFrameLevel and chrome:GetFrameLevel()) or 0
            if cRank == ahRank and cLevel > baseLevel then
                if not minChromeLevel or cLevel < minChromeLevel then
                    minChromeLevel = cLevel
                end
            end
        end
    end
    local shellLevel = baseLevel + 20
    if minChromeLevel then
        shellLevel = math.max(baseLevel + 1, math.min(shellLevel, minChromeLevel - 4))
    end

    -- Tier 2: Interactive views & transparent mouse shields strictly above elevated Sell/Auctions buttons
    local interactiveRank = math.max(ahRank, maxRank)
    local interactiveStrata = RANK_TO_STRATA[interactiveRank] or ahStrata
    local interactiveLevel = math.min(9500, math.max(shellLevel + 5, maxLevel + 2))

    -- Title text holder above TitleContainer / NineSlice (100% transparent — no background box)
    local titleRank = interactiveRank
    local titleLevel = interactiveLevel + 2
    for _, chrome in ipairs({ ahFrame.TitleContainer, ahFrame.NineSlice }) do
        if chrome then
            local cStrata = (chrome.GetFrameStrata and chrome:GetFrameStrata()) or ahStrata
            local cRank = STRATA_TO_RANK[cStrata] or ahRank
            local cLevel = (chrome.GetFrameLevel and chrome:GetFrameLevel()) or 0
            if cRank > titleRank then
                titleRank = cRank
                titleLevel = cLevel + 1
            elseif cRank == titleRank and (cLevel + 1) > titleLevel then
                titleLevel = cLevel + 1
            end
        end
    end
    local titleStrata = RANK_TO_STRATA[math.min(6, titleRank)] or interactiveStrata
    titleLevel = math.min(9800, titleLevel)

    return ahStrata, shellLevel, interactiveStrata, interactiveLevel, titleStrata, titleLevel
end

local function IsSkippedChild(child, skipA, skipB, skipMap)
    if child == skipA or child == skipB then
        return true
    end
    if type(skipMap) == "table" then
        for _, v in pairs(skipMap) do
            if child == v then
                return true
            end
        end
    end
    return false
end

local function CollectDescendantOffsets(frame, rootBaseLevel, depth, skipA, skipB, skipMap)
    if not frame or depth > 10 or not frame.GetChildren then
        return
    end
    local count = select("#", frame:GetChildren())
    for i = 1, count do
        local child = select(i, frame:GetChildren())
        if child and not IsSkippedChild(child, skipA, skipB, skipMap) then
            local cLvl = (child.GetFrameLevel and child:GetFrameLevel()) or (rootBaseLevel + depth)
            levelOrderScratch[#levelOrderScratch + 1] = child
            levelOffsetScratch[child] = math.max(1, cLvl - rootBaseLevel)
            CollectDescendantOffsets(child, rootBaseLevel, depth + 1, skipA, skipB, skipMap)
        end
    end
end

-- Shifts our own WGH contentFrame tree while preserving explicit relative offsets (scrollbars +12, manual prompt +15)
function AH.ApplyFrameTreeLayer(rootFrame, targetStrata, targetLevel, skipA, skipB, skipMap)
    if not rootFrame then
        return
    end
    local oldBase = (rootFrame.GetFrameLevel and rootFrame:GetFrameLevel()) or 1
    WGH.Utils.Wipe(levelOrderScratch)
    WGH.Utils.Wipe(levelOffsetScratch)
    CollectDescendantOffsets(rootFrame, oldBase, 1, skipA, skipB, skipMap)

    if rootFrame.SetFrameStrata and targetStrata then
        rootFrame:SetFrameStrata(targetStrata)
    end
    if rootFrame.SetFrameLevel and targetLevel then
        rootFrame:SetFrameLevel(targetLevel)
    end

    for i = 1, #levelOrderScratch do
        local child = levelOrderScratch[i]
        local desired = targetLevel + (levelOffsetScratch[child] or 1)
        if child.SetFrameStrata and targetStrata and child.GetFrameStrata and child:GetFrameStrata() ~= targetStrata then
            child:SetFrameStrata(targetStrata)
        end
        if child.SetFrameLevel and child.GetFrameLevel and child:GetFrameLevel() ~= desired then
            child:SetFrameLevel(desired)
        end
    end

    WGH.Utils.Wipe(levelOrderScratch)
    WGH.Utils.Wipe(levelOffsetScratch)
end

-- Read-only detection of which Blizzard bottom tab currently displays its active golden state
function AH.IsBlizzTabVisuallySelected(tab, ahFrame)
    if not tab then
        return false
    end
    if tab.LeftActive and tab.LeftActive.IsShown and tab.LeftActive:IsShown() then
        return true
    end
    if type(tab.SelectedTextures) == "table" and tab.SelectedTextures[1] and tab.SelectedTextures[1].IsShown and tab.SelectedTextures[1]:IsShown() then
        return true
    end
    if tab.SelectedTexture and tab.SelectedTexture.IsShown and tab.SelectedTexture:IsShown() then
        return true
    end
    if tab.isSelected == true then
        return true
    end
    if type(tab.IsSelected) == "function" then
        local ok, sel = pcall(tab.IsSelected, tab)
        if ok and sel == true then
            return true
        end
    end
    if ahFrame and type(ahFrame.selectedTab) == "number" and tab.GetID and tab:GetID() == ahFrame.selectedTab then
        return true
    end
    if tab.IsEnabled and not tab:IsEnabled() then
        return true
    end
    return false
end

function AH.ApplyNativeInactiveTabArt(proxy, tab)
    local srcL = tab and tab.Left
    local srcM = tab and tab.Middle
    local srcR = tab and tab.Right
    if not (srcL and srcM and srcR) then
        proxy:SetActive(false)
        return false
    end

    local lAtlas = srcL.GetAtlas and srcL:GetAtlas() or nil
    local mAtlas = srcM.GetAtlas and srcM:GetAtlas() or nil
    local rAtlas = srcR.GetAtlas and srcR:GetAtlas() or nil
    local lTex = (not lAtlas and srcL.GetTexture) and srcL:GetTexture() or nil
    local mTex = (not mAtlas and srcM.GetTexture) and srcM:GetTexture() or nil
    local rTex = (not rAtlas and srcR.GetTexture) and srcR:GetTexture() or nil
    if not ((lAtlas and mAtlas and rAtlas) or (lTex and mTex and rTex)) then
        proxy:SetActive(false)
        return false
    end

    if not proxy.artLeft then
        proxy.artLeft = proxy:CreateTexture(nil, "BACKGROUND")
        proxy.artRight = proxy:CreateTexture(nil, "BACKGROUND")
        proxy.artMid = proxy:CreateTexture(nil, "BACKGROUND")
    end
    if proxy.SetBackdrop then
        proxy:SetBackdrop(nil)
    end

    if lAtlas and proxy.artLeft.SetAtlas then
        proxy.artLeft:SetAtlas(lAtlas, true)
        proxy.artRight:SetAtlas(rAtlas, true)
        proxy.artMid:SetAtlas(mAtlas, true)
    else
        proxy.artLeft:SetTexture(lTex)
        proxy.artRight:SetTexture(rTex)
        proxy.artMid:SetTexture(mTex)
        if srcL.GetTexCoord then proxy.artLeft:SetTexCoord(srcL:GetTexCoord()) end
        if srcR.GetTexCoord then proxy.artRight:SetTexCoord(srcR:GetTexCoord()) end
        if srcM.GetTexCoord then proxy.artMid:SetTexCoord(srcM:GetTexCoord()) end
        local lw, lh = (srcL.GetWidth and srcL:GetWidth()) or 16, (srcL.GetHeight and srcL:GetHeight()) or 32
        local rw, rh = (srcR.GetWidth and srcR:GetWidth()) or 16, (srcR.GetHeight and srcR:GetHeight()) or 32
        local mh = (srcM.GetHeight and srcM:GetHeight()) or lh
        proxy.artLeft:SetSize(lw, lh)
        proxy.artRight:SetSize(rw, rh)
        proxy.artMid:SetHeight(mh)
    end

    local tLeft = tab.GetLeft and tab:GetLeft() or nil
    local tRight = tab.GetRight and tab:GetRight() or nil
    local tTop = tab.GetTop and tab:GetTop() or nil
    local lLeft = srcL.GetLeft and srcL:GetLeft() or nil
    local lTop = srcL.GetTop and srcL:GetTop() or nil
    local rRight = srcR.GetRight and srcR:GetRight() or nil
    local rTop = srcR.GetTop and srcR:GetTop() or nil

    local lx = (tLeft and lLeft) and (lLeft - tLeft) or 0
    local ly = (tTop and lTop) and (lTop - tTop) or 0
    local rx = (tRight and rRight) and (rRight - tRight) or 0
    local ry = (tTop and rTop) and (rTop - tTop) or ly

    proxy.artLeft:ClearAllPoints()
    proxy.artLeft:SetPoint("TOPLEFT", proxy, "TOPLEFT", lx, ly)
    proxy.artRight:ClearAllPoints()
    proxy.artRight:SetPoint("TOPRIGHT", proxy, "TOPRIGHT", rx, ry)
    proxy.artMid:ClearAllPoints()
    proxy.artMid:SetPoint("TOPLEFT", proxy.artLeft, "TOPRIGHT", 0, 0)
    proxy.artMid:SetPoint("TOPRIGHT", proxy.artRight, "TOPLEFT", 0, 0)

    if proxy.hl then
        proxy.hl:ClearAllPoints()
        proxy.hl:SetPoint("TOPLEFT", proxy, "TOPLEFT", 6, -4)
        proxy.hl:SetPoint("BOTTOMRIGHT", proxy, "BOTTOMRIGHT", -6, 4)
    end

    if proxy.label then
        proxy.label:ClearAllPoints()
        proxy.label:SetPoint("CENTER", proxy, "CENTER", 0, 2)
        proxy.label:SetTextColor(1.0, 0.82, 0.0)
    end
    return true
end
