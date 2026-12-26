local _, ns = ...
local WGH = ns.WGH

-- Goblin Network: Guild & Party Peer-to-Peer Price Sync (v3.0.0, Enabled by Default / Opt-Out)
-- Automatically synchronizes Neutral AH scans and Quick-Scan Trade Goods across online friends:
--   * 100% `issecretvalue`-guarded and combat-paused (`0.00ms` idle CPU when queue is empty).
--   * Base-36 compact wire protocol (`<= 235` bytes/msg, token-bucket throttled at `<= 2` msgs/sec).
--   * Strict numeric bounds validation with zero `loadstring` / zero arbitrary execution.
local PriceSync = WGH:RegisterModule("PriceSync", {})

local ADDON_PREFIX = "WGHSync"
local PROTO_VER = "P1"
local SEND_INTERVAL_SEC = 0.52       -- <= 2 messages/sec (gentle on WoW's shared addon channel bucket)
local ITEMS_PER_PACKET = 10          -- ~190 bytes per packet (well below 255-byte addon limit)
local MAX_QUEUE_LEN = 120
local MAX_VALID_ITEM_ID = 500000
local MAX_VALID_COPPER = 99999999999 -- < 10M gold sanity ceiling
local OFFER_STALE_GAP_SEC = 1800     -- accept peer Quick-Mats offer when local scan is >= 30m older

local BASE36_CHARS = "0123456789abcdefghijklmnopqrstuvwxyz"

local outQueue = {}
local tickerFrame = nil
local tickerElapsed = 0
local pendingOfferTimers = {}
local activeBroadcastOfferTs = 0
local lastAcceptedOfferAt = 0
local syncedSessionCount = 0
local lastSyncPeer = nil
local lastSyncAt = 0

--------------------------------------------------------------------------------
-- PURE BASE-36 CODEC & DETERMINISTIC REALM/FACTION TAG
--------------------------------------------------------------------------------
function PriceSync.ToBase36(num)
    if type(num) ~= "number" or num ~= num or num <= 0 then
        return "0"
    end
    local n = math.floor(num)
    if n <= 0 then
        return "0"
    end
    local digits = {}
    while n > 0 do
        local rem = n % 36
        digits[#digits + 1] = BASE36_CHARS:sub(rem + 1, rem + 1)
        n = math.floor(n / 36)
    end
    local left, right = 1, #digits
    while left < right do
        digits[left], digits[right] = digits[right], digits[left]
        left = left + 1
        right = right - 1
    end
    return table.concat(digits)
end

function PriceSync.FromBase36(str)
    if type(str) ~= "string" or str == "" or #str > 11 then
        return nil
    end
    local acc = 0
    local lower = string.lower(str)
    for i = 1, #lower do
        local b = string.byte(lower, i)
        local digit = nil
        if b >= 48 and b <= 57 then
            digit = b - 48
        elseif b >= 97 and b <= 122 then
            digit = (b - 97) + 10
        else
            return nil
        end
        acc = (acc * 36) + digit
    end
    return acc
end

function PriceSync.BuildRealmTag(isNeutral, explicitRealm, explicitFaction)
    local realm = explicitRealm or (WGH.Compat and WGH.Compat.GetRealmOnlyKey and WGH.Compat.GetRealmOnlyKey()) or "Realm"
    local scope = "N"
    if not isNeutral then
        scope = explicitFaction or (UnitFactionGroup and UnitFactionGroup("player")) or "Faction"
    end
    local norm = string.lower((tostring(realm):gsub("%s+", "")) .. ":" .. tostring(scope))
    local h = 2166136261
    for i = 1, #norm do
        h = ((h * 16777619) + string.byte(norm, i)) % 2147483647
    end
    return PriceSync.ToBase36(h)
end

-- Encodes up to `ITEMS_PER_PACKET` price tuples `{ itemID, minBuyout, marketValue, quantity, verified }` into one `<=235B` frame
function PriceSync.EncodeDataPacket(records, isNeutral, scanTs, explicitRealmTag)
    if type(records) ~= "table" or #records == 0 then
        return nil
    end
    local rTag = explicitRealmTag or PriceSync.BuildRealmTag(isNeutral)
    local nFlag = isNeutral and "1" or "0"
    local ts36 = PriceSync.ToBase36(scanTs or time())
    local parts = {}

    for i = 1, math.min(#records, ITEMS_PER_PACKET) do
        local r = records[i]
        local id = r and r.itemID
        local minB = (r and type(r.minBuyout) == "number" and r.minBuyout > 0) and math.floor(r.minBuyout) or 0
        local mkt = (r and type(r.marketValue) == "number" and r.marketValue > 0) and math.floor(r.marketValue) or 0
        local qty = (r and type(r.quantity) == "number" and r.quantity > 0) and math.floor(r.quantity) or 0
        local ver = (r and r.verified == false) and "0" or "1"
        if type(id) == "number" and id >= 1 and id <= MAX_VALID_ITEM_ID and (minB > 0 or mkt > 0) then
            local chunk = table.concat({
                PriceSync.ToBase36(id),
                PriceSync.ToBase36(minB),
                PriceSync.ToBase36(mkt),
                PriceSync.ToBase36(qty),
                ver,
            }, ",")
            parts[#parts + 1] = chunk
        end
    end

    if #parts == 0 then
        return nil
    end
    local pkt = table.concat({ PROTO_VER, rTag, "D", nFlag, ts36, table.concat(parts, ";") }, "|")
    if #pkt > 250 then
        return nil
    end
    return pkt
end

-- Strictly parses and bounds-validates a wire packet without `loadstring`
function PriceSync.DecodePacket(payload)
    local isSec = (WGH.Compat and WGH.Compat.IsSecretValue and WGH.Compat.IsSecretValue(payload))
        or (issecretvalue and issecretvalue(payload))
    if isSec or type(payload) ~= "string" or payload == "" or #payload > 255 then
        return nil
    end

    local proto, rTag, kind, rest = payload:match("^([^|]+)|([^|]+)|([DOA])|(.+)$")
    if proto ~= PROTO_VER or not rTag or rTag == "" then
        return nil
    end

    if kind == "D" then
        local nFlag, ts36, body = rest:match("^([01])|([0-9a-z]+)|(.+)$")
        local scanTs = PriceSync.FromBase36(ts36)
        if not nFlag or not scanTs or scanTs <= 0 then
            return nil
        end
        local records = {}
        for recStr in body:gmatch("([^;]+)") do
            local idS, minS, mktS, qtyS, verS = recStr:match("^([0-9a-z]+),([0-9a-z]+),([0-9a-z]+),([0-9a-z]+),([01])$")
            if idS then
                local id = PriceSync.FromBase36(idS)
                local minB = PriceSync.FromBase36(minS)
                local mkt = PriceSync.FromBase36(mktS)
                local qty = PriceSync.FromBase36(qtyS)
                if id and id >= 1 and id <= MAX_VALID_ITEM_ID
                    and minB and minB >= 0 and minB <= MAX_VALID_COPPER
                    and mkt and mkt >= 0 and mkt <= MAX_VALID_COPPER
                    and (minB > 0 or mkt > 0) then
                    records[#records + 1] = {
                        itemID = id,
                        minBuyout = minB > 0 and minB or nil,
                        marketValue = mkt > 0 and mkt or nil,
                        quantity = qty or 0,
                        verified = (verS == "1"),
                    }
                end
            end
        end
        if #records == 0 then
            return nil
        end
        return {
            kind = "D",
            realmTag = rTag,
            isNeutral = (nFlag == "1"),
            scanTs = scanTs,
            records = records,
        }
    elseif kind == "O" then
        local nFlag, ts36, cnt36 = rest:match("^([01])|([0-9a-z]+)|([0-9a-z]+)$")
        local scanTs = PriceSync.FromBase36(ts36)
        local count = PriceSync.FromBase36(cnt36)
        if not nFlag or not scanTs or not count or count <= 0 then
            return nil
        end
        return { kind = "O", realmTag = rTag, isNeutral = (nFlag == "1"), scanTs = scanTs, count = count }
    elseif kind == "A" then
        local nFlag, ts36 = rest:match("^([01])|([0-9a-z]+)$")
        local scanTs = PriceSync.FromBase36(ts36)
        if not nFlag or not scanTs then
            return nil
        end
        return { kind = "A", realmTag = rTag, isNeutral = (nFlag == "1"), scanTs = scanTs }
    end

    return nil
end

--------------------------------------------------------------------------------
-- SETTINGS, OUTBOUND TOKEN-BUCKET QUEUE & CHANNEL ROUTING
--------------------------------------------------------------------------------
function PriceSync:GetConfig()
    local s = WGH.Database and WGH.Database:GetSettings()
    return (s and s.goblinNetwork) or {
        enabled = true,
        syncGuild = true,
        syncParty = true,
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

local function IsMessagingLocked()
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

local function SendRawAddonPacket(payload, channel, target)
    if not payload or #payload > 255 or IsMessagingLocked() then
        return false
    end
    if C_ChatInfo and C_ChatInfo.SendAddonMessage then
        pcall(C_ChatInfo.SendAddonMessage, ADDON_PREFIX, payload, channel, target)
        return true
    elseif SendAddonMessage then
        pcall(SendAddonMessage, ADDON_PREFIX, payload, channel, target)
        return true
    end
    return false
end

local function EnsureQueueTicker(self)
    if #outQueue == 0 or not CreateFrame then
        if tickerFrame then tickerFrame:Hide() end
        return
    end
    if not tickerFrame then
        tickerFrame = CreateFrame("Frame")
        tickerFrame:SetScript("OnUpdate", function(f, elapsed)
            tickerElapsed = tickerElapsed + (elapsed or 0)
            if tickerElapsed < SEND_INTERVAL_SEC then
                return
            end
            tickerElapsed = 0
            if not self:IsNetworkActive() then
                WGH.Utils.Wipe(outQueue)
                f:Hide()
                return
            end
            if IsMessagingLocked() then
                return -- Pause silently until combat / encounter messaging lockdown ends
            end
            local nextMsg = table.remove(outQueue, 1)
            if nextMsg then
                SendRawAddonPacket(nextMsg.payload, nextMsg.channel, nextMsg.target)
            end
            if #outQueue == 0 then
                f:Hide()
            end
        end)
    end
    tickerFrame:Show()
end

function PriceSync:EnqueuePacket(payload, channel, target)
    if not payload or #outQueue >= MAX_QUEUE_LEN then
        return false
    end
    outQueue[#outQueue + 1] = {
        payload = payload,
        channel = channel,
        target = target,
    }
    EnsureQueueTicker(self)
    return true
end

--------------------------------------------------------------------------------
-- FRESHNESS CONFLICT RESOLUTION & APPLICATION
--------------------------------------------------------------------------------
function PriceSync:ApplyIncomingBatch(decoded, senderShort, nowTs, targetPriceDB)
    if type(decoded) ~= "table" or decoded.kind ~= "D" or type(decoded.records) ~= "table" then
        return 0
    end
    nowTs = nowTs or time()
    local scanTs = decoded.scanTs or 0
    local minAllowedTs = nowTs - (30 * 86400)
    if scanTs > (nowTs + 300) or scanTs < minAllowedTs then
        return 0
    end

    local db = targetPriceDB or (decoded.isNeutral and WGH.Database:GetNeutralDB() or WGH.Database:GetRealmDB())
    if not db or type(db.prices) ~= "table" then
        return 0
    end

    local dayKey = WGH.Utils.GetDayKey(scanTs)
    local todayKey = WGH.Utils.GetDayKey(nowTs)
    local applied = 0

    for _, rec in ipairs(decoded.records) do
        local itemID = rec.itemID
        local cur = db.prices[itemID]
        local localTs = (cur and cur.lastSeen) or 0

        -- Only apply when incoming snapshot is >= 60s newer than local cache
        if scanTs > (localTs + 60) then
            local protectRecentVerified = cur
                and (not cur.unverified)
                and (not rec.verified)
                and ((nowTs - localTs) < 1800)

            if not protectRecentVerified then
                if not cur then
                    cur = {
                        daily = {},
                        dow = {},
                    }
                    db.prices[itemID] = cur
                else
                    cur.daily = cur.daily or {}
                    cur.dow = cur.dow or {}
                end

                cur.lastSeen = scanTs
                if rec.minBuyout and rec.minBuyout > 0 then
                    cur.minBuyout = rec.minBuyout
                end
                if rec.marketValue and rec.marketValue > 0 then
                    cur.marketValue = rec.marketValue
                elseif not cur.marketValue and rec.minBuyout then
                    cur.marketValue = rec.minBuyout
                end
                cur.quantity = rec.quantity or cur.quantity or 0
                cur.unverified = (not rec.verified) and true or nil
                if rec.verified then
                    cur.verifiedAt = scanTs
                end
                cur.syncBy = senderShort
                cur.syncAt = nowTs

                local bestSample = rec.minBuyout or rec.marketValue
                if bestSample and bestSample > 0 and (dayKey == todayKey or cur.daily[dayKey] == nil) then
                    local prevDaily = cur.daily[dayKey]
                    if prevDaily == nil or bestSample < prevDaily then
                        cur.daily[dayKey] = bestSample
                    end
                end

                applied = applied + 1
            end
        end
    end

    if applied > 0 then
        syncedSessionCount = syncedSessionCount + applied
        lastSyncPeer = senderShort
        lastSyncAt = nowTs
        local pricing = WGH:GetModule("Pricing")
        if pricing then
            pricing.dataVersion = (pricing.dataVersion or 0) + 1
        end
        local catView = WGH:GetModule("MarketCatalogView")
        if catView and catView.RefreshIfShown then
            catView:RefreshIfShown()
        end
        local hub = WGH:GetModule("GoblinHub")
        if hub and hub.RefreshSummaryIfShown then
            hub:RefreshSummaryIfShown()
        end
    end

    return applied
end

--------------------------------------------------------------------------------
-- OUTBOUND FLOWS: NEUTRAL AH AUTO-SHARE & QUICK-MATS OFFER/ACCEPT
--------------------------------------------------------------------------------
local function CollectShareableRecords(priceDB, onlyTradeGoods, maxItems, cutoffTs)
    if not priceDB or type(priceDB.prices) ~= "table" then
        return {}
    end
    local candidates = {}
    for itemID, entry in pairs(priceDB.prices) do
        if type(itemID) == "number" and type(entry) == "table" and (entry.lastSeen or 0) >= cutoffTs then
            local minB = entry.minBuyout or 0
            local mkt = entry.marketValue or 0
            if minB > 0 or mkt > 0 then
                local include = true
                if onlyTradeGoods then
                    local classID = WGH.Compat.GetItemClassIDInstant(itemID)
                    include = (classID == 7 or classID == 0 or classID == 5 or classID == 8)
                end
                if include then
                    candidates[#candidates + 1] = {
                        itemID = itemID,
                        minBuyout = minB > 0 and minB or nil,
                        marketValue = mkt > 0 and mkt or nil,
                        quantity = entry.quantity or 0,
                        verified = (not entry.unverified),
                        lastSeen = entry.lastSeen or 0,
                    }
                end
            end
        end
    end
    table.sort(candidates, function(a, b)
        if (a.quantity or 0) ~= (b.quantity or 0) then
            return (a.quantity or 0) > (b.quantity or 0)
        end
        return a.itemID < b.itemID
    end)
    if maxItems and #candidates > maxItems then
        for i = maxItems + 1, #candidates do
            candidates[i] = nil
        end
    end
    return candidates
end

function PriceSync:StreamRecordsToChannel(records, isNeutral, scanTs, channel, target)
    if not records or #records == 0 then
        return 0
    end
    local rTag = PriceSync.BuildRealmTag(isNeutral)
    local chunk = {}
    local packets = 0
    for i = 1, #records do
        chunk[#chunk + 1] = records[i]
        if #chunk == ITEMS_PER_PACKET or i == #records then
            local pkt = PriceSync.EncodeDataPacket(chunk, isNeutral, scanTs, rTag)
            if pkt then
                self:EnqueuePacket(pkt, channel, target)
                packets = packets + 1
            end
            WGH.Utils.Wipe(chunk)
        end
    end
    return packets
end

function PriceSync:OnLocalScanFinished(isNeutral, scanKind)
    if not self:IsNetworkActive() then
        return
    end
    local cfg = self:GetConfig()
    local chans = ResolveBroadcastChannels(cfg)
    if #chans == 0 then
        return
    end

    local nowTs = time()
    if isNeutral then
        if cfg.shareNeutralAH == false then
            return
        end
        local ndb = WGH.Database:GetNeutralDB()
        local recs = CollectShareableRecords(ndb, false, 350, nowTs - 600)
        if #recs > 0 then
            for _, ch in ipairs(chans) do
                self:StreamRecordsToChannel(recs, true, nowTs, ch, nil)
            end
        end
    else
        if cfg.shareQuickMats == false then
            return
        end
        local rdb = WGH.Database:GetRealmDB()
        local recs = CollectShareableRecords(rdb, true, 320, nowTs - 600)
        if #recs > 0 then
            activeBroadcastOfferTs = nowTs
            local rTag = PriceSync.BuildRealmTag(false)
            local offerPkt = table.concat({
                PROTO_VER, rTag, "O", "0",
                PriceSync.ToBase36(nowTs),
                PriceSync.ToBase36(#recs),
            }, "|")
            for _, ch in ipairs(chans) do
                self:EnqueuePacket(offerPkt, ch, nil)
            end
        end
    end
end

function PriceSync:GetSessionSyncSummary()
    return syncedSessionCount, lastSyncPeer, lastSyncAt
end

--------------------------------------------------------------------------------
-- INBOUND DISPATCHER
--------------------------------------------------------------------------------
local ALLOWED_CHANNELS = {
    GUILD = true,
    PARTY = true,
    RAID = true,
}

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
    if issecretvalue and (issecretvalue(prefix) or issecretvalue(payload) or issecretvalue(channel) or issecretvalue(sender)) then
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
        self:ApplyIncomingBatch(decoded, shortSender, nowTs)

    elseif decoded.kind == "O" and not decoded.isNeutral and cfg.shareQuickMats ~= false then
        local rdb = WGH.Database:GetRealmDB()
        local localBestScan = math.max((rdb and rdb.lastFullScan) or 0, (rdb and rdb.lastQuickScan) or 0)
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
                    local acceptPkt = table.concat({
                        PROTO_VER, expectedTag, "A", "0", PriceSync.ToBase36(decoded.scanTs),
                    }, "|")
                    self:EnqueuePacket(acceptPkt, channel, nil)
                end)
            end
        end

    elseif decoded.kind == "A" then
        local offerKey = decoded.realmTag .. ":" .. tostring(decoded.scanTs)
        pendingOfferTimers[offerKey] = nil -- Another peer already accepted; cancel our duplicate accept!
        if activeBroadcastOfferTs > 0 and decoded.scanTs == activeBroadcastOfferTs then
            activeBroadcastOfferTs = 0
            local rdb = WGH.Database:GetRealmDB()
            local recs = CollectShareableRecords(rdb, true, 320, nowTs - 900)
            if #recs > 0 then
                self:StreamRecordsToChannel(recs, false, decoded.scanTs, channel, nil)
            end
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
    WGH.Utils.Wipe(outQueue)
    if tickerFrame then
        tickerFrame:Hide()
    end
end
