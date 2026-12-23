local _, ns = ...
local WGH = ns.WGH
local AH = WGH:GetModule("AuctionHouse")

--------------------------------------------------------------------------------
-- TAB 3: CANCELING (Undercut Detection & Live Cancel Tracking)
--------------------------------------------------------------------------------
local cancelList = nil
local cancelStatus = nil
local cancelNextBtn = nil
local ownedAuctions = {}
local cancelVerifiedAt = {}
local cancelingByID = {}      -- auctionID -> timestamp (in-flight CancelAuction request)
local pendingCancelFIFO = {}  -- ordered in-flight auctionIDs for FIFO matching & error recovery
local canceledSessionIDs = {} -- auctionID -> true (confirmed canceled; prevents stale GetOwnedAuctionInfo ghosts)
local activeStillPresent = {}
local lastDirectCancelEventAt = 0
local CANCEL_INFLIGHT_TIMEOUT = 5.0

local function NowExact()
    return (GetTime and GetTime()) or time()
end

local function RemoveFromFIFO(auctionID)
    for i = #pendingCancelFIFO, 1, -1 do
        if pendingCancelFIFO[i] == auctionID then
            table.remove(pendingCancelFIFO, i)
        end
    end
end

local function PruneExpiredInFlightCancels()
    if next(cancelingByID) == nil then
        return false
    end
    local now = NowExact()
    local expiredAny = false
    for id, ts in pairs(cancelingByID) do
        if (now - ts) > CANCEL_INFLIGHT_TIMEOUT then
            cancelingByID[id] = nil
            RemoveFromFIFO(id)
            expiredAny = true
        end
    end
    if expiredAny then
        for _, a in ipairs(ownedAuctions) do
            if a.canceling and not cancelingByID[a.auctionID] then
                a.canceling = false
            end
        end
    end
    return expiredAny
end

function AH:ResetCancelTracking()
    WGH.Utils.Wipe(cancelingByID)
    WGH.Utils.Wipe(pendingCancelFIFO)
    WGH.Utils.Wipe(canceledSessionIDs)
    lastDirectCancelEventAt = 0
end

function AH:GetOwnedAuctionsSnapshot()
    return ownedAuctions
end

function AH:SetOwnedAuctionsForTest(mockList)
    WGH.Utils.Wipe(ownedAuctions)
    self:ResetCancelTracking()
    if mockList then
        for i = 1, #mockList do
            ownedAuctions[i] = mockList[i]
        end
    end
    self:ReevaluateOwnedAuctions()
end

function AH:BuildCancelingView()
    local contentFrame = self:GetContentFrame()
    if not contentFrame then
        return
    end

    local view = CreateFrame("Frame", nil, contentFrame)
    view:SetPoint("TOPLEFT", 10, -36)
    view:SetPoint("BOTTOMRIGHT", -10, 8)
    self.views.CANCEL = view

    local cols = {
        {
            title = "Item",
            width = 305,
            defaultAsc = true,
            sortKey = function(a) return a.name or "" end,
            getter = WGH.Utils.ResolveItemDisplay,
        },
        { title = "Qty", width = 48, align = "RIGHT", sortKey = "quantity", getter = function(a) return tostring(a.quantity) end },
        { title = "Your Unit", width = 125, align = "RIGHT", sortKey = "unitPrice", getter = function(a) return WGH.Utils.FormatMoney(a.unitPrice) end },
        { title = "AH Min", width = 125, align = "RIGHT", sortKey = "ahMin", getter = function(a) return WGH.Utils.FormatMoney(a.ahMin) end },
        {
            title = "Status",
            width = 115,
            align = "RIGHT",
            defaultSort = true,
            defaultAsc = false,
            sortKey = function(a)
                local tier = a.canceling and 2 or (a.undercut and 4 or (a.verifying and 3 or (a.ahMin and 1 or 0)))
                return (tier * 1000000000) + math.min(999999999, math.floor((a.unitPrice or 0) / 10))
            end,
            getter = function(a)
                if a.canceling then return "|cffaaaaaaCanceling...|r"
                elseif a.undercut then return "|cffff5555Undercut!|r"
                elseif a.verifying then return "|cffffcc00Checking...|r"
                elseif a.ahMin then return "|cff44ff44Lowest|r"
                else return "|cff888888Unknown|r"
                end
            end,
        },
    }

    cancelList = WGH.Widgets.CreateScrollList(view, 764, 336, 22, cols, function()
        self:UpdateCancelActionButton()
    end)
    cancelList:SetPoint("TOPLEFT", 0, 0)

    cancelStatus = view:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    cancelStatus:SetPoint("BOTTOMLEFT", 4, 32)
    cancelStatus:SetText("Opening this tab automatically scans live AH prices for your posted items.")

    local refreshBtn = WGH.Widgets.CreateButton(view, "Refresh & Scan", 130, 24, function()
        self:QueryOwnedAuctions()
    end)
    refreshBtn:SetPoint("BOTTOMLEFT", 0, 2)

    cancelNextBtn = WGH.Widgets.CreateButton(view, "Cancel Next Undercut", 172, 24, function()
        self:CancelNextUndercut()
    end)
    cancelNextBtn:SetPoint("BOTTOMRIGHT", 0, 2)
end

function AH:UpdateCancelActionButton(undercutCount)
    if not cancelNextBtn then
        return
    end
    if undercutCount == nil then
        undercutCount = 0
        for _, a in ipairs(ownedAuctions) do
            if a.undercut and not a.canceling and not canceledSessionIDs[a.auctionID] then
                undercutCount = undercutCount + 1
            end
        end
    end
    local sel = cancelList and cancelList:GetSelected()
    if sel and not sel.canceling and not canceledSessionIDs[sel.auctionID] and not sel.undercut then
        cancelNextBtn:SetText("Cancel Selected")
        cancelNextBtn:SetEnabled(true)
    elseif undercutCount > 0 then
        cancelNextBtn:SetText(string.format("Cancel Next Undercut (%d)", undercutCount))
        cancelNextBtn:SetEnabled(true)
    else
        cancelNextBtn:SetText("Cancel Next Undercut")
        cancelNextBtn:SetEnabled(false)
    end
end

function AH:RefreshCancelList()
    for _, a in ipairs(ownedAuctions) do
        if a.itemID and (not a.name or not a.itemLink) then
            local name, link = WGH.Compat.GetItemInfoCached(a.itemID)
            a.name = a.name or name
            a.itemLink = a.itemLink or link
        end
    end
    if cancelList then
        cancelList:Refresh()
    end
end

function AH:OnCancelQueueStep(idx, total)
    self:ReevaluateOwnedAuctions(string.format("|cffffd100Scanning live prices (%d/%d)...|r", idx, total))
end

function AH:QueryOwnedAuctions()
    if not (AuctionHouseFrame and AuctionHouseFrame:IsShown()) then
        return
    end
    WGH.Utils.Wipe(cancelVerifiedAt)
    self:StopLiveQueue()
    if C_AuctionHouse and C_AuctionHouse.QueryOwnedAuctions then
        C_AuctionHouse.QueryOwnedAuctions({})
    end
end

function AH:ReevaluateOwnedAuctions(statusPrefix)
    PruneExpiredInFlightCancels()
    local pricing = WGH:GetModule("Pricing")
    local undercutCount = 0
    local activeCount = 0
    for _, a in ipairs(ownedAuctions) do
        a.canceling = (a.auctionID ~= nil and cancelingByID[a.auctionID] ~= nil)
        local suffix = a.itemKey and a.itemKey.itemSuffix or nil
        local ahMin, isUnverified = nil, false
        if pricing then
            if pricing.GetVerifiedActiveMinBuyout then
                ahMin, isUnverified = pricing:GetVerifiedActiveMinBuyout(a.itemID, suffix)
            else
                ahMin = pricing:GetActiveMinBuyout(a.itemID, suffix)
            end
        end
        a.ahMin = ahMin
        a.verifying = isUnverified
        a.undercut = (ahMin ~= nil and ahMin > 0 and ahMin < a.unitPrice)
        if not a.canceling then
            activeCount = activeCount + 1
            if a.undercut then
                undercutCount = undercutCount + 1
            end
        end
    end

    if cancelList then
        cancelList:SetData(ownedAuctions, true)
    end
    self:UpdateCancelActionButton(undercutCount)

    if cancelStatus then
        local base = string.format("Active auctions: %d  |  Undercut: |cffff5555%d|r", activeCount, undercutCount)
        if statusPrefix and statusPrefix ~= "" then
            cancelStatus:SetText(statusPrefix .. "  |  " .. base)
        else
            cancelStatus:SetText(base)
        end
    end
end

function AH:StartLiveCancelScan()
    if self:GetActiveTab() ~= "CANCEL" or not (AuctionHouseFrame and AuctionHouseFrame:IsShown()) then
        return
    end
    local items = {}
    local seen = {}
    local now = time()
    for _, a in ipairs(ownedAuctions) do
        local suffix = a.itemKey and a.itemKey.itemSuffix or 0
        local dedup = tostring(a.itemID) .. ":" .. tostring(suffix)
        if a.itemID and a.itemKey and not a.canceling and not seen[dedup] then
            seen[dedup] = true
            if a.verifying or (now - (cancelVerifiedAt[dedup] or 0)) > 120 then
                cancelVerifiedAt[dedup] = now
                items[#items + 1] = { itemID = a.itemID, itemKey = a.itemKey }
            end
        end
    end
    if #items > 0 then
        self:StartLiveQueue("CANCEL", items)
    end
end

function AH:OnOwnedAuctionsUpdated()
    if self:IsContentShown() and self.SyncOverlayChrome then
        self:SyncOverlayChrome(self:GetActiveTab())
    end
    if not (C_AuctionHouse and C_AuctionHouse.GetNumOwnedAuctions) then
        return
    end
    PruneExpiredInFlightCancels()
    WGH.Utils.Wipe(ownedAuctions)
    WGH.Utils.Wipe(activeStillPresent)

    local n = C_AuctionHouse.GetNumOwnedAuctions() or 0
    for i = 1, n do
        local info = C_AuctionHouse.GetOwnedAuctionInfo(i)
        if info and info.status == 0 and info.itemKey and info.itemKey.itemID then
            local aid = info.auctionID
            if aid then
                activeStillPresent[aid] = true
            end
            if not (aid and canceledSessionIDs[aid]) then
                local itemID = info.itemKey.itemID
                local qty = (info.quantity and info.quantity > 0) and info.quantity or 1
                local unitPrice = info.buyoutAmount or info.bidAmount or 0
                local name, link = WGH.Compat.GetItemInfoCached(itemID)
                ownedAuctions[#ownedAuctions + 1] = {
                    auctionID = aid,
                    itemID = itemID,
                    itemKey = info.itemKey,
                    name = name,
                    itemLink = link,
                    quantity = qty,
                    unitPrice = unitPrice,
                    ahMin = nil,
                    verifying = false,
                    undercut = false,
                    canceling = (aid ~= nil and cancelingByID[aid] ~= nil),
                }
            end
        end
    end

    -- Once C++ no longer lists a canceled auction as status == 0, drop it from the ghost filter
    for aid in pairs(canceledSessionIDs) do
        if not activeStillPresent[aid] then
            canceledSessionIDs[aid] = nil
        end
    end
    WGH.Utils.Wipe(activeStillPresent)

    self:ReevaluateOwnedAuctions()

    if self:GetActiveTab() == "CANCEL" and #ownedAuctions > 0 and not self:IsLiveQueueActiveFor("CANCEL") then
        self:StartLiveCancelScan()
    end
end

function AH:MarkAuctionCanceling(auctionID)
    if type(auctionID) ~= "number" or auctionID <= 0 or canceledSessionIDs[auctionID] then
        return
    end
    local newlyMarked = false
    if not cancelingByID[auctionID] then
        cancelingByID[auctionID] = NowExact()
        pendingCancelFIFO[#pendingCancelFIFO + 1] = auctionID
        newlyMarked = true
    end
    local matched = false
    for _, a in ipairs(ownedAuctions) do
        if a.auctionID == auctionID then
            if not a.canceling then
                a.canceling = true
                newlyMarked = true
            end
            matched = true
            if cancelList and cancelList:GetSelected() == a then
                cancelList:SelectByIndex(nil)
            end
        end
    end
    if matched and newlyMarked then
        self:ReevaluateOwnedAuctions("|cffffcc00Canceling auction...|r")
    end
end

local function CompleteCanceledAuction(self, resolvedID)
    if not resolvedID then
        return false
    end
    canceledSessionIDs[resolvedID] = true
    cancelingByID[resolvedID] = nil
    RemoveFromFIFO(resolvedID)

    local removedItemID, removedQty = nil, 0
    for i = #ownedAuctions, 1, -1 do
        local a = ownedAuctions[i]
        if a.auctionID == resolvedID then
            if cancelList and cancelList:GetSelected() == a then
                cancelList:SelectByIndex(nil)
            end
            removedItemID = a.itemID
            removedQty = removedQty + (a.quantity or 1)
            table.remove(ownedAuctions, i)
        end
    end

    if removedItemID and removedQty > 0 then
        local inv = WGH:GetModule("Inventory")
        if inv and inv.AdjustOwnedAuctionCount then
            inv:AdjustOwnedAuctionCount(removedItemID, -removedQty)
        end
    end

    self:ReevaluateOwnedAuctions("|cff44ff44Auction canceled|r")
    return removedItemID ~= nil
end

function AH:OnAuctionCanceled(_, auctionID)
    local resolvedID = nil
    if type(auctionID) == "number" and auctionID > 0 then
        if cancelingByID[auctionID] or canceledSessionIDs[auctionID] then
            resolvedID = auctionID
        else
            for _, a in ipairs(ownedAuctions) do
                if a.auctionID == auctionID then
                    resolvedID = auctionID
                    break
                end
            end
        end
    end
    if not resolvedID and #pendingCancelFIFO > 0 then
        resolvedID = pendingCancelFIFO[1]
    end
    if resolvedID and not canceledSessionIDs[resolvedID] then
        lastDirectCancelEventAt = NowExact()
        CompleteCanceledAuction(self, resolvedID)
    end
end

function AH:OnAuctionCanceledSystemMsg(immediateForTest)
    local function tryFallbackConsume()
        if (not immediateForTest) and (NowExact() - lastDirectCancelEventAt) <= 0.25 then
            return
        end
        if #pendingCancelFIFO > 0 then
            local resolvedID = pendingCancelFIFO[1]
            if resolvedID and not canceledSessionIDs[resolvedID] then
                CompleteCanceledAuction(self, resolvedID)
            end
        end
    end
    if immediateForTest then
        tryFallbackConsume()
    else
        WGH.Compat.After(0.10, tryFallbackConsume)
    end
end

function AH:OnCancelFailed()
    if #pendingCancelFIFO == 0 then
        return
    end
    local failedID = table.remove(pendingCancelFIFO)
    if failedID then
        cancelingByID[failedID] = nil
        for _, a in ipairs(ownedAuctions) do
            if a.auctionID == failedID then
                a.canceling = false
            end
        end
        self:ReevaluateOwnedAuctions("|cffff5555Cancel failed — try again|r")
    end
end

function AH:CancelNextUndercut(cancelFnOverride)
    local cancelFn = (type(cancelFnOverride) == "function" and cancelFnOverride)
        or (C_AuctionHouse and C_AuctionHouse.CancelAuction)
    if not cancelFn then
        return nil
    end
    PruneExpiredInFlightCancels()

    local target = nil
    local sel = cancelList and cancelList:GetSelected()
    if sel and not sel.canceling and not canceledSessionIDs[sel.auctionID] then
        target = sel
    else
        for _, a in ipairs(ownedAuctions) do
            if a.undercut and not a.canceling and not canceledSessionIDs[a.auctionID] then
                target = a
                break
            end
        end
    end

    if not target or not target.auctionID then
        local hasPending = (#pendingCancelFIFO > 0)
        if hasPending then
            WGH:Print("Waiting for pending cancellation to complete...")
        else
            WGH:Print("No undercut auctions to cancel.")
        end
        return nil
    end

    if not cancelFnOverride and not WGH.Compat.IsAHThrottleReady() then
        if cancelStatus then
            cancelStatus:SetText("|cffffcc00Auction House busy — click Cancel again in a moment...|r")
        end
        return nil
    end

    local targetID = target.auctionID
    local _, cachedLink = WGH.Compat.GetItemInfoCached(target.itemID)
    local label = target.itemLink or cachedLink or target.name or ("Item " .. target.itemID)

    self:MarkAuctionCanceling(targetID)
    cancelFn(targetID)
    WGH:Print("Canceled auction for " .. label .. ".")
    return targetID
end
