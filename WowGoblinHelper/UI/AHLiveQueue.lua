local _, ns = ...
local WGH = ns.WGH

local AH = WGH:GetModule("AuctionHouse")

--------------------------------------------------------------------------------
-- UNIFIED THROTTLE-SAFE LIVE BUYOUT VERIFICATION QUEUE (DEALS / CANCEL)
--------------------------------------------------------------------------------
local liveQueue = {}
local liveQueueMode = nil
local liveQueueIndex = 0
local liveQueueActive = false
local liveQueueWaitingThrottle = false
local liveQueueInFlight = false
local liveQueuePendingKey = nil
local liveQueueWaitingID = nil
local liveQueueWaitingEntry = nil
local liveQueueWaitingMeta = nil
local liveQueueQueryStamp = 0
local liveQueueToken = 0
local dealsVerifiedSessionCount = 0

local function DeferredSyncSellFrames()
    if AH.SyncAllSellFrameEvents then
        AH:SyncAllSellFrameEvents()
    end
end

function AH:IsLiveQueueActive()
    return liveQueueActive
end

function AH:IsLiveQueueActiveFor(mode)
    return liveQueueActive and liveQueueMode == mode
end

function AH:StopLiveQueue()
    liveQueueActive = false
    liveQueueMode = nil
    liveQueueWaitingThrottle = false
    liveQueueInFlight = false
    liveQueuePendingKey = nil
    liveQueueWaitingID = nil
    liveQueueWaitingEntry = nil
    liveQueueWaitingMeta = nil
    liveQueueQueryStamp = liveQueueQueryStamp + 1
    liveQueueToken = liveQueueToken + 1
    if #liveQueue > 0 then
        WGH.Utils.Wipe(liveQueue)
    end
end

local function DispatchCurrentLiveQuery(self, myToken)
    if not liveQueueActive or myToken ~= liveQueueToken or not liveQueuePendingKey then
        return
    end
    if not (AuctionHouseFrame and AuctionHouseFrame:IsShown() and self:IsContentShown()) then
        self:StopLiveQueue()
        return
    end
    local pricing = WGH:GetModule("Pricing")
    if pricing and pricing:IsScanBusy() then
        self:StopLiveQueue()
        return
    end

    if not WGH.Compat.IsAHThrottleReady() then
        liveQueueWaitingThrottle = true
        liveQueueInFlight = false
        -- Safety check in case THROTTLED_SYSTEM_READY fired right between state transitions
        WGH.Compat.After(0.35, function()
            if liveQueueActive and myToken == liveQueueToken and liveQueueWaitingThrottle and WGH.Compat.IsAHThrottleReady() then
                DispatchCurrentLiveQuery(self, myToken)
            end
        end)
        return
    end

    liveQueueWaitingThrottle = false
    liveQueueInFlight = true
    liveQueueQueryStamp = liveQueueQueryStamp + 1
    local myStamp = liveQueueQueryStamp

    C_AuctionHouse.SendSearchQuery(liveQueuePendingKey, {}, false)

    -- Dead-query safety guard (5.0s): ONLY triggers if neither a search result NOR a throttle-drop event fired!
    WGH.Compat.After(5.0, function()
        if liveQueueActive and myToken == liveQueueToken and liveQueueInFlight and liveQueueQueryStamp == myStamp then
            liveQueueInFlight = false
            local stuckEntry = liveQueueWaitingEntry
            local stuckMeta = liveQueueWaitingMeta
            liveQueuePendingKey = nil
            liveQueueWaitingID = nil
            liveQueueWaitingEntry = nil
            liveQueueWaitingMeta = nil
            if liveQueueMode == "DEALS" then
                if stuckMeta and stuckEntry and stuckEntry.unverified then
                    stuckMeta.unverifiableScanAt = stuckEntry.lastSeen or -1
                end
                self:StepDealsPullVerify(myToken)
            else
                self:StepLiveQueue(myToken)
            end
        end
    end)
end

function AH:OnAHThrottleDropped()
    if self.RecoverInFlightAHActions then
        self:RecoverInFlightAHActions()
    end
    if not liveQueueActive or not liveQueuePendingKey then
        return
    end
    local pricing = WGH:GetModule("Pricing")
    if pricing and pricing:IsScanBusy() then
        return
    end
    -- Blizzard's throttle dropped our SendSearchQuery: keep the exact same candidate armed for THROTTLED_SYSTEM_READY!
    liveQueueInFlight = false
    liveQueueWaitingThrottle = true
    liveQueueQueryStamp = liveQueueQueryStamp + 1
end

function AH:OnAHThrottleSystemReady()
    if AuctionHouseFrame and AuctionHouseFrame:IsShown() and self.SyncAllSellFrameEvents then
        self:SyncAllSellFrameEvents()
    end
    if not liveQueueActive or not liveQueueWaitingThrottle or not liveQueuePendingKey then
        return
    end
    local pricing = WGH:GetModule("Pricing")
    if pricing and pricing:IsScanBusy() then
        return
    end
    DispatchCurrentLiveQuery(self, liveQueueToken)
end

-- Fast burst verifier for non-commodity NPC -> AH books/recipes & Neutral -> Faction items (~0..12 items -> <1s total!)
function AH:EnsureDealsVerifierRunning()
    if liveQueueActive and liveQueueMode == "DEALS" then
        return
    end
    if not (AuctionHouseFrame and AuctionHouseFrame:IsShown() and self:IsContentShown() and self:GetActiveTab() == "DEALS") then
        return
    end
    if not (C_AuctionHouse and C_AuctionHouse.SendSearchQuery) then
        return
    end
    local pricing = WGH:GetModule("Pricing")
    if pricing and pricing:IsScanBusy() then
        return
    end
    self:StopLiveQueue()
    liveQueueMode = "DEALS"
    liveQueueActive = true
    dealsVerifiedSessionCount = 0
    local myToken = liveQueueToken
    self:StepDealsPullVerify(myToken)
end

function AH:StepDealsPullVerify(myToken)
    if not liveQueueActive or liveQueueMode ~= "DEALS" or myToken ~= liveQueueToken then
        return
    end
    if not (AuctionHouseFrame and AuctionHouseFrame:IsShown() and self:IsContentShown() and self:GetActiveTab() == "DEALS") then
        self:StopLiveQueue()
        return
    end
    local pricing = WGH:GetModule("Pricing")
    if pricing and pricing:IsScanBusy() then
        self:StopLiveQueue()
        return
    end

    local arb = WGH:GetModule("Arbitrage")
    local curFilter = (self.GetCurrentDealFilter and self:GetCurrentDealFilter()) or "ALL"
    local catFilter = (self.GetCurrentDealCategoryFilter and self:GetCurrentDealCategoryFilter()) or "ALL"
    local cand, remaining = nil, 0
    if arb and arb.GetNextUnverifiedCandidate then
        cand, remaining = arb:GetNextUnverifiedCandidate(curFilter, catFilter)
    end

    if not cand or not cand.itemKey then
        liveQueueActive = false
        liveQueueMode = nil
        liveQueueWaitingThrottle = false
        liveQueueInFlight = false
        liveQueuePendingKey = nil
        liveQueueWaitingID = nil
        liveQueueWaitingEntry = nil
        liveQueueWaitingMeta = nil
        if self:GetActiveTab() == "DEALS" and self.RefreshDeals then
            self:RefreshDeals(false, true)
        end
        return
    end

    dealsVerifiedSessionCount = dealsVerifiedSessionCount + 1
    liveQueuePendingKey = cand.itemKey
    liveQueueWaitingID = cand.itemID
    liveQueueWaitingEntry = cand.priceEntry
    liveQueueWaitingMeta = cand.sessionMeta

    if self.OnDealsPullStep then
        self:OnDealsPullStep(dealsVerifiedSessionCount, remaining)
    end

    DispatchCurrentLiveQuery(self, myToken)
end

function AH:StartLiveQueue(mode, entries)
    self:StopLiveQueue()
    if not entries or #entries == 0 then
        return
    end
    if not (AuctionHouseFrame and AuctionHouseFrame:IsShown() and self:IsContentShown()) then
        return
    end
    if not (C_AuctionHouse and C_AuctionHouse.SendSearchQuery) then
        return
    end
    local pricing = WGH:GetModule("Pricing")
    if pricing and pricing:IsScanBusy() then
        return
    end

    for i = 1, #entries do
        liveQueue[i] = entries[i]
    end
    liveQueueMode = mode
    liveQueueActive = true
    liveQueueIndex = 0
    local myToken = liveQueueToken
    self:StepLiveQueue(myToken)
end

function AH:StepLiveQueue(myToken)
    if not liveQueueActive or myToken ~= liveQueueToken then
        return
    end
    if not (AuctionHouseFrame and AuctionHouseFrame:IsShown() and self:IsContentShown()) then
        self:StopLiveQueue()
        return
    end
    local curTab = self:GetActiveTab()
    if liveQueueMode == "CANCEL" and curTab ~= "CANCEL" then
        self:StopLiveQueue()
        return
    end

    liveQueueIndex = liveQueueIndex + 1
    local entry = liveQueue[liveQueueIndex]
    if not entry then
        local finishedMode = liveQueueMode
        liveQueueActive = false
        liveQueueMode = nil
        liveQueueWaitingThrottle = false
        liveQueueInFlight = false
        liveQueuePendingKey = nil
        liveQueueWaitingID = nil
        if finishedMode == "CANCEL" and curTab == "CANCEL" and self.ReevaluateOwnedAuctions then
            self:ReevaluateOwnedAuctions("|cff44ff44Live prices up to date|r")
        end
        return
    end

    liveQueuePendingKey = entry.itemKey
    liveQueueWaitingID = entry.itemID
    liveQueueWaitingEntry = nil
    liveQueueWaitingMeta = nil

    if liveQueueMode == "CANCEL" and self.OnCancelQueueStep then
        self:OnCancelQueueStep(liveQueueIndex, #liveQueue)
    end

    DispatchCurrentLiveQuery(self, myToken)
end

function AH:OnLiveSearchResult(_, arg)
    if AuctionHouseFrame and AuctionHouseFrame:IsShown() then
        -- Defer 1 tick so Blizzard's own SellFrame OnEvent updates PriceInput/searchResultPrice first, then re-sync PostButton
        WGH.Compat.After(0, DeferredSyncSellFrames)
    end
    if not liveQueueActive or not liveQueueInFlight then
        return
    end
    local resultID = (type(arg) == "table") and arg.itemID or arg
    if resultID ~= liveQueueWaitingID then
        return
    end
    if C_AuctionHouse then
        if type(arg) == "table" then
            if C_AuctionHouse.GetNumItemSearchResults and (C_AuctionHouse.GetNumItemSearchResults(arg) or 0) == 0
                and C_AuctionHouse.HasFullItemSearchResults and not C_AuctionHouse.HasFullItemSearchResults(arg) then
                return
            end
        elseif type(arg) == "number" then
            if C_AuctionHouse.GetNumCommoditySearchResults and (C_AuctionHouse.GetNumCommoditySearchResults(arg) or 0) == 0
                and C_AuctionHouse.HasFullCommoditySearchResults and not C_AuctionHouse.HasFullCommoditySearchResults(arg) then
                return
            end
        end
    end
    local myToken = liveQueueToken
    local wasDeals = (liveQueueMode == "DEALS")
    local resolvedEntry = liveQueueWaitingEntry
    local resolvedMeta = liveQueueWaitingMeta

    liveQueueInFlight = false
    liveQueueWaitingThrottle = false
    liveQueuePendingKey = nil
    liveQueueWaitingID = nil
    liveQueueWaitingEntry = nil
    liveQueueWaitingMeta = nil
    liveQueueQueryStamp = liveQueueQueryStamp + 1

    if wasDeals and resolvedEntry then
        if resolvedMeta and resolvedEntry.unverified and resolvedEntry.baseVerified ~= true then
            resolvedMeta.unverifiableScanAt = resolvedEntry.lastSeen or -1
        end
        if self.OnDealsCandidateResolved then
            self:OnDealsCandidateResolved()
        end
    end

    -- Zero artificial sleep! Immediately step on the next frame (bursting at full speed while tokens remain)
    WGH.Compat.After(0, function()
        if not liveQueueActive or myToken ~= liveQueueToken then
            return
        end
        if wasDeals then
            self:StepDealsPullVerify(myToken)
        else
            self:StepLiveQueue(myToken)
        end
    end)
end
