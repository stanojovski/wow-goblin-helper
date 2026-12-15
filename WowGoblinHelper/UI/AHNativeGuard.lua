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
