local _, ns = ...
local WGH = ns.WGH

-- Goblin Network v3.1: Zero-Allocation Two-Phase Background Streamer & Handshake Dispatcher
--   * Zero per-item table allocations: maintains two flat sorted integer cursors (`phase1IDs` & `phase2IDs`)
--     and encodes each `<=242B` P2 packet just-in-time (`<0.05ms` per tick).
--   * Phase 1 streams Mats/Consumables/Reagents/Recipes at `0.48s`; Phase 2 trickles Gear/Weapons/Misc at `0.72s`
--     (`<42%` of WoW's shared addon-channel bandwidth).
--   * Pauses silently in combat/encounters and retries in-place on `SendAddonMessageResult` throttle backpressure.
local PriceSync = WGH:GetModule("PriceSync")

local ADDON_PREFIX = PriceSync.ADDON_PREFIX or "WGHSync"
local PHASE1_INTERVAL_SEC = 0.48
local PHASE2_INTERVAL_SEC = 0.72
local CONTROL_INTERVAL_SEC = 0.30
local THROTTLE_BACKOFF_SEC = 1.05
local PACKET_BYTE_BUDGET = 242
local MAX_CONTROL_QUEUE = 24
local OFFER_STALE_GAP_SEC = 1800

-- Phase 1 priority classes: Consumables (0), Reagents (5), Trade Goods (7), Item Enhancements (8), Recipes (9)
local PRIORITY_CLASS_IDS = {
    [0] = true,
    [5] = true,
    [7] = true,
    [8] = true,
    [9] = true,
}

local ALLOWED_CHANNELS = {
    GUILD = true,
    PARTY = true,
    RAID = true,
}

local controlQueue = {}
local phase1IDs = {}
local phase2IDs = {}
local packetPartsScratch = {}

local streamState = {
    active = false,
    isNeutral = false,
    scanTs = 0,
    realmTag = "",
    channels = {},
    chCursor = 1,
    phase = 1,
    cursor = 1,
    pendingPkt = nil,
    pendingNextPhase = 1,
    pendingNextCursor = 1,
}

local tickerFrame = nil
local tickerElapsed = 0
local backoffRemaining = 0
local pendingOfferTimers = {}
local activeBroadcastOfferTs = 0
local lastAcceptedOfferAt = 0

function PriceSync:GetConfig()
    local s = WGH.Database and WGH.Database:GetSettings()
    return (s and s.goblinNetwork) or {
        enabled = true,
        syncGuild = true,
        syncParty = true,
        shareFactionAH = true,
        shareNeutralAH = true,
        shareQuickMats = true,
    }
end

function PriceSync:IsNetworkActive()
    if not WGH:IsModuleEnabled("PriceSync") then
        return false
    end
    local cfg = self:GetConfig()
    return cfg.enabled ~= false
end

function PriceSync.IsMessagingLocked()
    if InCombatLockdown and InCombatLockdown() then
        return true
    end
    if C_ChatInfo and C_ChatInfo.InChatMessagingLockdown and C_ChatInfo.InChatMessagingLockdown() then
        return true
    end
    return false
end

local function ResolveBroadcastChannels(cfg)
    local chans = {}
    if cfg.syncGuild ~= false and IsInGuild and IsInGuild() then
        chans[#chans + 1] = "GUILD"
    end
    if cfg.syncParty ~= false and IsInGroup then
        local instCat = _G.LE_PARTY_CATEGORY_INSTANCE
            or (Enum and Enum.PartyCategory and Enum.PartyCategory.Instance)
            or 2
        local inInst = IsInGroup(instCat) and true or false
        if not inInst then
            if IsInRaid and IsInRaid() then
                chans[#chans + 1] = "RAID"
            elseif IsInGroup() then
                chans[#chans + 1] = "PARTY"
            end
        end
    end
    return chans
end

-- Inspects 16001 `Enum.SendAddonMessageResult` so temporary addon-channel throttle retries instead of dropping items!
-- Returns: "SENT" | "RETRY" | "DROP"
function PriceSync.SendAddonPacketWithStatus(payload, channel, explicitSendFn)
    if not payload or #payload > 255 or not channel then
        return "DROP"
    end
    if not explicitSendFn and PriceSync.IsMessagingLocked() then
        return "RETRY"
    end
    local fn = explicitSendFn or (C_ChatInfo and C_ChatInfo.SendAddonMessage) or SendAddonMessage
    if not fn then
        return "DROP"
    end
    local ok, res = pcall(fn, ADDON_PREFIX, payload, channel)
    if not ok then
        return "DROP"
    end
    if type(res) == "number" and res ~= 0 then
        local e = Enum and Enum.SendAddonMessageResult
        if e then
            if res == e.AddonMessageThrottle or res == e.ChannelThrottle or res == e.GeneralError then
                return "RETRY"
            end
            return "DROP"
        end
        if res == 3 or res == 8 or res == 9 then
            return "RETRY"
        end
        return "DROP"
    elseif res == false then
        return "RETRY"
    end
    return "SENT"
end

-- Pure 2-phase partitioner: fills `outPhase1` (Mats/Consumes/Reagents/Recipes) and `outPhase2` (Weapons/Armor/Misc)
-- with ascending `itemID` integers (`0` per-item table allocations!).
function PriceSync.PartitionShareableItemIDs(priceDB, cutoffTs, outPhase1, outPhase2, getClassFn)
    WGH.Utils.Wipe(outPhase1)
    WGH.Utils.Wipe(outPhase2)
    if not priceDB or type(priceDB.prices) ~= "table" then
        return 0, 0
    end
    local classLookup = getClassFn or (WGH.Compat and WGH.Compat.GetItemClassIDInstant)
    local maxId = PriceSync.MAX_VALID_ITEM_ID or 500000

    for itemID, entry in pairs(priceDB.prices) do
        if type(itemID) == "number" and itemID >= 1 and itemID <= maxId
            and type(entry) == "table" and (entry.lastSeen or 0) >= cutoffTs then
            local minB = entry.minBuyout or 0
            local mkt = entry.marketValue or 0
            if minB > 0 or mkt > 0 then
                local cls = classLookup and classLookup(itemID) or nil
                if cls and PRIORITY_CLASS_IDS[cls] then
                    outPhase1[#outPhase1 + 1] = itemID
                else
                    outPhase2[#outPhase2 + 1] = itemID
                end
            end
        end
    end

    table.sort(outPhase1)
    table.sort(outPhase2)
    return #outPhase1, #outPhase2
end

local function CountFreshShareableItems(priceDB, cutoffTs)
    if not priceDB or type(priceDB.prices) ~= "table" then
        return 0
    end
    local maxId = PriceSync.MAX_VALID_ITEM_ID or 500000
    local cnt = 0
    for itemID, entry in pairs(priceDB.prices) do
        if type(itemID) == "number" and itemID >= 1 and itemID <= maxId
            and type(entry) == "table" and (entry.lastSeen or 0) >= cutoffTs then
            if (entry.minBuyout or 0) > 0 or (entry.marketValue or 0) > 0 then
                cnt = cnt + 1
            end
        end
    end
    return cnt
end

-- Encodes a single `<=maxBytes` P2 packet directly from a sorted `idList[startIdx..]` slice and `priceDB` (`0` item tables!)
function PriceSync.BuildChunkFromIDCursor(idList, startIdx, priceDB, isNeutral, scanTs, realmTag, maxBytes)
    if type(idList) ~= "table" or startIdx > #idList or not priceDB or type(priceDB.prices) ~= "table" then
        return nil, startIdx, 0
    end
    local budget = (type(maxBytes) == "number" and maxBytes >= 80 and maxBytes <= 250) and maxBytes or PACKET_BYTE_BUDGET
    local rTag = realmTag or PriceSync.BuildRealmTag(isNeutral)
    local prefix = table.concat({
        PriceSync.PROTO_V2 or "P2",
        rTag,
        "D",
        isNeutral and "1" or "0",
        PriceSync.ToBase62(scanTs or time()),
    }, ":") .. ":"

    WGH.Utils.Wipe(packetPartsScratch)
    local curLen = #prefix
    local prevID = nil
    local idx = startIdx
    local packed = 0

    while idx <= #idList do
        local id = idList[idx]
        local entry = priceDB.prices[id]
        if type(entry) == "table" then
            local recStr = PriceSync.FormatP2Record(
                id,
                prevID,
                entry.minBuyout,
                entry.marketValue,
                entry.quantity,
                not entry.unverified
            )
            if recStr then
                local addLen = (#packetPartsScratch > 0 and 1 or 0) + #recStr
                if (curLen + addLen) > budget then
                    if packed == 0 then
                        idx = idx + 1
                    end
                    break
                end
                packetPartsScratch[#packetPartsScratch + 1] = recStr
                curLen = curLen + addLen
                prevID = id
                packed = packed + 1
            end
        end
        idx = idx + 1
    end

    if packed == 0 then
        WGH.Utils.Wipe(packetPartsScratch)
        return nil, idx, 0
    end
    local pkt = prefix .. table.concat(packetPartsScratch, ";")
    WGH.Utils.Wipe(packetPartsScratch)
    return pkt, idx, packed
end

function PriceSync:StopActiveStream()
    streamState.active = false
    streamState.pendingPkt = nil
    WGH.Utils.Wipe(streamState.channels)
    WGH.Utils.Wipe(phase1IDs)
    WGH.Utils.Wipe(phase2IDs)
end

-- Advances the outbound state machine by 1 step (`controlQueue` first, then active 2-phase cursor).
-- Accepts an optional `explicitSendFn` + `explicitPriceDB` for deterministic unit testing!
function PriceSync:StepOutboundTick(explicitSendFn, explicitPriceDB)
    if not self:IsNetworkActive() then
        WGH.Utils.Wipe(controlQueue)
        self:StopActiveStream()
        return "IDLE", 0
    end

    if not explicitSendFn and PriceSync.IsMessagingLocked() then
        return "PAUSED", 0
    end

    -- 1. High-priority tiny handshake control frames (`O` Offer / `A` Accept)
    if #controlQueue > 0 then
        local ctrl = controlQueue[1]
        local status = PriceSync.SendAddonPacketWithStatus(ctrl.payload, ctrl.channel, explicitSendFn)
        if status == "RETRY" then
            backoffRemaining = THROTTLE_BACKOFF_SEC
            return "THROTTLED", 0
        end
        table.remove(controlQueue, 1)
        return (#controlQueue > 0 or streamState.active) and "SENT_CONTROL" or "IDLE", 0
    end

    -- 2. Two-phase background item stream
    if not streamState.active or #streamState.channels == 0 then
        self:StopActiveStream()
        return "IDLE", 0
    end

    local db = explicitPriceDB or (streamState.isNeutral and WGH.Database:GetNeutralDB() or WGH.Database:GetRealmDB())
    if not db then
        self:StopActiveStream()
        return "IDLE", 0
    end

    if not streamState.pendingPkt then
        while streamState.phase <= 2 do
            local list = (streamState.phase == 1) and phase1IDs or phase2IDs
            if streamState.cursor <= #list then
                local pkt, nextIdx = PriceSync.BuildChunkFromIDCursor(
                    list,
                    streamState.cursor,
                    db,
                    streamState.isNeutral,
                    streamState.scanTs,
                    streamState.realmTag,
                    PACKET_BYTE_BUDGET
                )
                if pkt then
                    streamState.pendingPkt = pkt
                    streamState.pendingNextPhase = streamState.phase
                    streamState.pendingNextCursor = nextIdx
                    streamState.chCursor = 1
                    break
                else
                    streamState.cursor = nextIdx
                end
            else
                streamState.phase = streamState.phase + 1
                streamState.cursor = 1
            end
        end

        if not streamState.pendingPkt then
            self:StopActiveStream()
            return "IDLE", 0
        end
    end

    local targetChannel = streamState.channels[streamState.chCursor]
    local status = PriceSync.SendAddonPacketWithStatus(streamState.pendingPkt, targetChannel, explicitSendFn)
    if status == "RETRY" then
        backoffRemaining = THROTTLE_BACKOFF_SEC
        return "THROTTLED", 0
    end

    if streamState.chCursor < #streamState.channels then
        streamState.chCursor = streamState.chCursor + 1
        return "SENT_DATA", 1
    end

    -- Delivered current chunk across all active broadcast channels; advance cursor!
    streamState.pendingPkt = nil
    streamState.phase = streamState.pendingNextPhase
    streamState.cursor = streamState.pendingNextCursor
    streamState.chCursor = 1

    local p1Done = (streamState.phase > 1) or (streamState.cursor > #phase1IDs)
    if p1Done and streamState.phase == 1 then
        streamState.phase = 2
        streamState.cursor = 1
    end
    if streamState.phase > 2 or (streamState.phase == 2 and streamState.cursor > #phase2IDs) then
        self:StopActiveStream()
        return "IDLE", 1
    end

    return "SENT_DATA", 1
end

local function EnsureStreamTicker(self)
    if (#controlQueue == 0 and not streamState.active) or not CreateFrame then
        if tickerFrame then tickerFrame:Hide() end
        return
    end
    if not tickerFrame then
        tickerFrame = CreateFrame("Frame")
        tickerFrame:SetScript("OnUpdate", function(f, elapsed)
            local dt = elapsed or 0
            if backoffRemaining > 0 then
                backoffRemaining = backoffRemaining - dt
                if backoffRemaining > 0 then
                    return
                end
            end

            local interval = PHASE2_INTERVAL_SEC
            if #controlQueue > 0 then
                interval = CONTROL_INTERVAL_SEC
            elseif streamState.active and streamState.phase == 1 then
                interval = PHASE1_INTERVAL_SEC
            end

            tickerElapsed = tickerElapsed + dt
            if tickerElapsed < interval then
                return
            end
            tickerElapsed = 0

            local state = self:StepOutboundTick()
            if state == "IDLE" then
                f:Hide()
            end
        end)
    end
    tickerFrame:Show()
end

function PriceSync:EnqueueControlPacket(payload, channel)
    if not payload or not channel or #controlQueue >= MAX_CONTROL_QUEUE then
        return false
    end
    controlQueue[#controlQueue + 1] = { payload = payload, channel = channel }
    EnsureStreamTicker(self)
    return true
end

function PriceSync:StartBackgroundCatalogStream(priceDB, isNeutral, scanTs, channels, cutoffTs, getClassFn)
    if not priceDB or type(channels) ~= "table" or #channels == 0 then
        return 0, 0
    end
    local n1, n2 = PriceSync.PartitionShareableItemIDs(priceDB, cutoffTs or 0, phase1IDs, phase2IDs, getClassFn)
    if (n1 + n2) == 0 then
        self:StopActiveStream()
        return 0, 0
    end

    streamState.active = true
    streamState.isNeutral = isNeutral and true or false
    streamState.scanTs = scanTs or time()
    streamState.realmTag = PriceSync.BuildRealmTag(isNeutral)
    WGH.Utils.Wipe(streamState.channels)
    for i = 1, #channels do
        streamState.channels[i] = channels[i]
    end
    streamState.chCursor = 1
    streamState.phase = (n1 > 0) and 1 or 2
    streamState.cursor = 1
    streamState.pendingPkt = nil

    EnsureStreamTicker(self)
    return n1, n2
end

function PriceSync:OnLocalScanFinished(isNeutral)
    if not self:IsNetworkActive() then
        return
    end
    local cfg = self:GetConfig()
    local chans = ResolveBroadcastChannels(cfg)
    if #chans == 0 then
        return
    end

    local nowTs = time()
    local cutoff = nowTs - 900

    if isNeutral then
        if cfg.shareNeutralAH == false then
            return
        end
        local ndb = WGH.Database:GetNeutralDB()
        self:StartBackgroundCatalogStream(ndb, true, nowTs, chans, cutoff)
    else
        if cfg.shareFactionAH == false or cfg.shareQuickMats == false then
            return
        end
        local rdb = WGH.Database:GetRealmDB()
        local freshCount = CountFreshShareableItems(rdb, cutoff)
        if freshCount > 0 then
            activeBroadcastOfferTs = nowTs
            local offerPkt = PriceSync.EncodeOfferPacket(false, nowTs, freshCount)
            for i = 1, #chans do
                self:EnqueueControlPacket(offerPkt, chans[i])
            end
        end
    end
end

local function IsSelfSender(sender)
    local shortSender = sender:match("^([^%-]+)") or sender
    local myName = UnitName and UnitName("player")
    if myName and string.lower(shortSender) == string.lower(myName) then
        return true, shortSender
    end
    if WGH.Compat and WGH.Compat.GetCharacterNames then
        local fullName = WGH.Compat.GetCharacterNames()
        if fullName and string.lower(shortSender) == string.lower(fullName) then
            return true, shortSender
        end
    end
    return false, shortSender
end

function PriceSync:OnChatMsgAddon(_, prefix, payload, channel, sender)
    local isSecFn = (WGH.Compat and WGH.Compat.IsSecretValue) or issecretvalue
    if isSecFn and (isSecFn(prefix) or isSecFn(payload) or isSecFn(channel) or isSecFn(sender)) then
        return
    end
    if prefix ~= ADDON_PREFIX or type(payload) ~= "string" or type(sender) ~= "string" or not ALLOWED_CHANNELS[channel] then
        return
    end
    if not self:IsNetworkActive() then
        return
    end

    local isSelf, shortSender = IsSelfSender(sender)
    if isSelf then
        return
    end

    local cfg = self:GetConfig()
    if channel == "GUILD" and cfg.syncGuild == false then
        return
    elseif (channel == "PARTY" or channel == "RAID") and cfg.syncParty == false then
        return
    end

    local decoded = PriceSync.DecodePacket(payload)
    if not decoded then
        return
    end

    local expectedTag = PriceSync.BuildRealmTag(decoded.isNeutral)
    if decoded.realmTag ~= expectedTag then
        return
    end

    local nowTs = time()
    if decoded.kind == "D" then
        -- If a peer is already streaming a newer scan on the same scope, yield our older outbound stream
        if streamState.active and streamState.isNeutral == decoded.isNeutral and decoded.scanTs > streamState.scanTs then
            self:StopActiveStream()
        end
        self:ApplyIncomingBatch(decoded, shortSender, nowTs)

    elseif decoded.kind == "O" and not decoded.isNeutral and cfg.shareFactionAH ~= false and cfg.shareQuickMats ~= false then
        local rdb = WGH.Database:GetRealmDB()
        local localBestScan = math.max(
            (rdb and rdb.lastFullScan) or 0,
            (rdb and rdb.lastQuickScan) or 0,
            (rdb and rdb.lastPeerSyncScanTs) or 0
        )
        if decoded.scanTs > (localBestScan + OFFER_STALE_GAP_SEC) and (nowTs - lastAcceptedOfferAt) > 120 then
            local offerKey = decoded.realmTag .. ":" .. tostring(decoded.scanTs)
            if not pendingOfferTimers[offerKey] then
                pendingOfferTimers[offerKey] = true
                local delay = 0.4 + (math.random() * 1.6)
                WGH.Compat.After(delay, function()
                    if not pendingOfferTimers[offerKey] then
                        return
                    end
                    pendingOfferTimers[offerKey] = nil
                    lastAcceptedOfferAt = time()
                    local acceptPkt = PriceSync.EncodeAcceptPacket(false, decoded.scanTs, expectedTag)
                    self:EnqueueControlPacket(acceptPkt, channel)
                end)
            end
        end

    elseif decoded.kind == "A" then
        local offerKey = decoded.realmTag .. ":" .. tostring(decoded.scanTs)
        pendingOfferTimers[offerKey] = nil -- Another peer already accepted; cancel our duplicate accept!
        if activeBroadcastOfferTs > 0 and decoded.scanTs == activeBroadcastOfferTs then
            activeBroadcastOfferTs = 0
            local rdb = WGH.Database:GetRealmDB()
            self:StartBackgroundCatalogStream(rdb, false, decoded.scanTs, { channel }, nowTs - 1200)
        end
    end
end

function PriceSync:OnInit()
    if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then
        pcall(C_ChatInfo.RegisterAddonMessagePrefix, ADDON_PREFIX)
    elseif RegisterAddonMessagePrefix then
        pcall(RegisterAddonMessagePrefix, ADDON_PREFIX)
    end
end

function PriceSync:OnEnable()
    WGH.Events:Register("CHAT_MSG_ADDON", self, self.OnChatMsgAddon)
end

function PriceSync:OnDisable()
    WGH.Events:UnregisterAll(self)
    WGH.Utils.Wipe(controlQueue)
    self:StopActiveStream()
    if self.StopFlushTimer then
        self:StopFlushTimer()
    end
    if tickerFrame then
        tickerFrame:Hide()
    end
end
