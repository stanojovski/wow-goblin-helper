local _, ns = ...
local WGH = ns.WGH

-- Goblin Network v3.1: Seamless Full-AH Background Price Sync (Codec & Coalesced Receiver)
--   * P2 Compact Base-62 Delta Wire Protocol (`~25-32` items per `<=242B` packet, pipe-escape safe, zero `loadstring`).
--   * Backward-compatible `DecodePacket` supporting both `P2:` and `v3.0.0` `P1|` packets during guild rollout.
--   * Zero-hitch numeric receiver (`<0.05ms`/pkt, zero `GetItemInfo` queries, coalesced end-of-stream UI refresh).
local PriceSync = WGH:RegisterModule("PriceSync", {})

local ADDON_PREFIX = "WGHSync"
local PROTO_V1 = "P1"
local PROTO_V2 = "P2"
local MAX_VALID_ITEM_ID = 500000
local MAX_VALID_COPPER = 99999999999 -- < 10M gold sanity ceiling
local FLUSH_IDLE_GAP_SEC = 1.80      -- flush UI once stream has been quiet for 1.8s
local FLUSH_LIVE_HUB_MAX_SEC = 10.0  -- if Goblin Hub is open during a long stream, refresh at most once per 10s

local BASE36_CHARS = "0123456789abcdefghijklmnopqrstuvwxyz"
local BASE62_CHARS = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"

PriceSync.ADDON_PREFIX = ADDON_PREFIX
PriceSync.PROTO_V2 = PROTO_V2
PriceSync.MAX_VALID_ITEM_ID = MAX_VALID_ITEM_ID
PriceSync.MAX_VALID_COPPER = MAX_VALID_COPPER

local syncedSessionCount = 0
local lastSyncPeer = nil
local lastSyncAt = 0

local flushFrame = nil
local pendingUiFlush = false
local lastPacketAtExact = 0
local lastUiFlushAtExact = 0
local flushCheckAcc = 0

--------------------------------------------------------------------------------
-- PURE BASE-36 & BASE-62 CODECS + TRAILING-ZERO COPPER COMPRESSION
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

function PriceSync.ToBase62(num)
    if type(num) ~= "number" or num ~= num or num <= 0 then
        return "0"
    end
    local n = math.floor(num)
    if n <= 0 then
        return "0"
    end
    local digits = {}
    while n > 0 do
        local rem = n % 62
        digits[#digits + 1] = BASE62_CHARS:sub(rem + 1, rem + 1)
        n = math.floor(n / 62)
    end
    local left, right = 1, #digits
    while left < right do
        digits[left], digits[right] = digits[right], digits[left]
        left = left + 1
        right = right - 1
    end
    return table.concat(digits)
end

function PriceSync.FromBase62(str)
    if type(str) ~= "string" or str == "" or #str > 10 then
        return nil
    end
    local acc = 0
    for i = 1, #str do
        local b = string.byte(str, i)
        local digit = nil
        if b >= 48 and b <= 57 then
            digit = b - 48
        elseif b >= 97 and b <= 122 then
            digit = (b - 97) + 10
        elseif b >= 65 and b <= 90 then
            digit = (b - 65) + 36
        else
            return nil
        end
        acc = (acc * 62) + digit
    end
    return acc
end

-- Compresses whole-gold (`!`, x10000c) and whole-silver (`.`, x100c) AH prices into 2-3 printable bytes
function PriceSync.EncodePrice62(copper)
    if type(copper) ~= "number" or copper ~= copper or copper <= 0 then
        return "0"
    end
    local c = math.floor(copper)
    if c <= 0 then
        return "0"
    end
    if c >= 10000 and (c % 10000) == 0 then
        return PriceSync.ToBase62(c / 10000) .. "!"
    elseif c >= 100 and (c % 100) == 0 then
        return PriceSync.ToBase62(c / 100) .. "."
    end
    return PriceSync.ToBase62(c)
end

function PriceSync.DecodePrice62(token)
    if type(token) ~= "string" or token == "" then
        return nil
    end
    local len = #token
    local lastB = string.byte(token, len)
    local mult = 1
    local core = token
    if lastB == 33 then -- '!' = whole gold (x10000c)
        mult = 10000
        core = token:sub(1, len - 1)
    elseif lastB == 46 then -- '.' = whole silver (x100c)
        mult = 100
        core = token:sub(1, len - 1)
    end
    local base = PriceSync.FromBase62(core)
    if not base then
        return nil
    end
    local val = base * mult
    if val < 0 or val > MAX_VALID_COPPER then
        return nil
    end
    return val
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

-- Formats a single P2 item record (`<idOrDelta>,<min62>[,<mkt62>][+|-|*]`) with zero table allocation
function PriceSync.FormatP2Record(itemID, prevItemID, minBuyout, marketValue, quantity, isVerified)
    if type(itemID) ~= "number" or itemID < 1 or itemID > MAX_VALID_ITEM_ID then
        return nil
    end
    local minB = (type(minBuyout) == "number" and minBuyout > 0) and math.floor(minBuyout) or 0
    local mkt = (type(marketValue) == "number" and marketValue > 0) and math.floor(marketValue) or 0
    if minB <= 0 and mkt <= 0 then
        return nil
    end

    local idToken
    if prevItemID == nil then
        idToken = PriceSync.ToBase62(itemID)
    elseif itemID > prevItemID then
        idToken = PriceSync.ToBase62(itemID - prevItemID)
    else
        idToken = "@" .. PriceSync.ToBase62(itemID)
    end

    local minToken = minB > 0 and PriceSync.EncodePrice62(minB) or "0"
    local mktSuffix = ""
    if mkt > 0 and mkt ~= minB then
        mktSuffix = "," .. PriceSync.EncodePrice62(mkt)
    end

    local lowSupply = (type(quantity) == "number" and quantity > 0 and quantity <= 3)
    local flag = ""
    if isVerified and lowSupply then
        flag = "*"
    elseif isVerified then
        flag = "+"
    elseif lowSupply then
        flag = "-"
    end

    return idToken .. "," .. minToken .. mktSuffix .. flag
end

-- Encodes a batch of item records into a single `<=242B` P2 Data packet (`P2:<rTag>:D:<0|1>:<ts62>:<body>`).
-- Returns: packetString (or nil), encodedCount (number)
function PriceSync.EncodeDataPacket(records, isNeutral, scanTs, explicitRealmTag, maxBytes)
    if type(records) ~= "table" or #records == 0 then
        return nil, 0
    end
    local budget = (type(maxBytes) == "number" and maxBytes >= 80 and maxBytes <= 250) and maxBytes or 242
    local rTag = explicitRealmTag or PriceSync.BuildRealmTag(isNeutral)
    local nFlag = isNeutral and "1" or "0"
    local ts62 = PriceSync.ToBase62(scanTs or time())
    local prefix = table.concat({ PROTO_V2, rTag, "D", nFlag, ts62 }, ":") .. ":"

    local parts = {}
    local curLen = #prefix
    local prevID = nil
    local packedCount = 0

    for i = 1, #records do
        local r = records[i]
        if r then
            local recStr = PriceSync.FormatP2Record(
                r.itemID,
                prevID,
                r.minBuyout,
                r.marketValue,
                r.quantity,
                r.verified ~= false
            )
            if recStr then
                local addLen = (#parts > 0 and 1 or 0) + #recStr
                if (curLen + addLen) > budget then
                    if #parts == 0 then
                        return nil, 0
                    end
                    break
                end
                parts[#parts + 1] = recStr
                curLen = curLen + addLen
                prevID = math.floor(r.itemID)
                packedCount = packedCount + 1
            end
        end
    end

    if #parts == 0 then
        return nil, 0
    end
    return prefix .. table.concat(parts, ";"), packedCount
end

function PriceSync.EncodeOfferPacket(isNeutral, scanTs, itemCount, explicitRealmTag)
    local rTag = explicitRealmTag or PriceSync.BuildRealmTag(isNeutral)
    return table.concat({
        PROTO_V2,
        rTag,
        "O",
        isNeutral and "1" or "0",
        PriceSync.ToBase62(scanTs or time()),
        PriceSync.ToBase62(itemCount or 0),
    }, ":")
end

function PriceSync.EncodeAcceptPacket(isNeutral, scanTs, explicitRealmTag)
    local rTag = explicitRealmTag or PriceSync.BuildRealmTag(isNeutral)
    return table.concat({
        PROTO_V2,
        rTag,
        "A",
        isNeutral and "1" or "0",
        PriceSync.ToBase62(scanTs or time()),
    }, ":")
end

local function DecodeLegacyP1Packet(payload)
    local proto, rTag, kind, rest = payload:match("^([^|]+)|([^|]+)|([DOA])|(.+)$")
    if proto ~= PROTO_V1 or not rTag or rTag == "" then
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
        return { kind = "D", realmTag = rTag, isNeutral = (nFlag == "1"), scanTs = scanTs, records = records }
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

local function DecodeP2Packet(payload)
    local proto, rTag, kind, rest = payload:match("^([^:]+):([^:]+):([DOA]):(.+)$")
    if proto ~= PROTO_V2 or not rTag or rTag == "" then
        return nil
    end

    if kind == "D" then
        local nFlag, ts62, body = rest:match("^([01]):([0-9a-zA-Z]+):(.+)$")
        local scanTs = PriceSync.FromBase62(ts62)
        if not nFlag or not scanTs or scanTs <= 0 or not body or body == "" then
            return nil
        end
        local records = {}
        local prevID = nil
        for recStr in body:gmatch("([^;]+)") do
            local core = recStr
            local lastB = string.byte(core, #core)
            local verified = false
            local qty = 10
            if lastB == 43 then -- '+'
                verified = true
                core = core:sub(1, #core - 1)
            elseif lastB == 45 then -- '-'
                qty = 2
                core = core:sub(1, #core - 1)
            elseif lastB == 42 then -- '*'
                verified = true
                qty = 2
                core = core:sub(1, #core - 1)
            end

            local c1 = string.find(core, ",", 1, true)
            if c1 and c1 > 1 then
                local idPart = core:sub(1, c1 - 1)
                local rem = core:sub(c1 + 1)
                local c2 = string.find(rem, ",", 1, true)
                local minPart, mktPart
                if c2 then
                    minPart = rem:sub(1, c2 - 1)
                    mktPart = rem:sub(c2 + 1)
                else
                    minPart = rem
                    mktPart = nil
                end

                local id = nil
                if prevID == nil then
                    id = PriceSync.FromBase62(idPart)
                elseif string.byte(idPart, 1) == 64 then -- '@' absolute fallback
                    id = PriceSync.FromBase62(idPart:sub(2))
                else
                    local delta = PriceSync.FromBase62(idPart)
                    if delta and delta > 0 then
                        id = prevID + delta
                    end
                end

                local minB = PriceSync.DecodePrice62(minPart)
                local mkt = mktPart and PriceSync.DecodePrice62(mktPart) or minB

                if id and id >= 1 and id <= MAX_VALID_ITEM_ID
                    and minB and minB >= 0 and minB <= MAX_VALID_COPPER
                    and mkt and mkt >= 0 and mkt <= MAX_VALID_COPPER
                    and (minB > 0 or mkt > 0) then
                    prevID = id
                    records[#records + 1] = {
                        itemID = id,
                        minBuyout = minB > 0 and minB or nil,
                        marketValue = mkt > 0 and mkt or nil,
                        quantity = qty,
                        verified = verified,
                    }
                end
            end
        end
        if #records == 0 then
            return nil
        end
        return { kind = "D", realmTag = rTag, isNeutral = (nFlag == "1"), scanTs = scanTs, records = records }

    elseif kind == "O" then
        local nFlag, ts62, cnt62 = rest:match("^([01]):([0-9a-zA-Z]+):([0-9a-zA-Z]+)$")
        local scanTs = PriceSync.FromBase62(ts62)
        local count = PriceSync.FromBase62(cnt62)
        if not nFlag or not scanTs or not count or count <= 0 then
            return nil
        end
        return { kind = "O", realmTag = rTag, isNeutral = (nFlag == "1"), scanTs = scanTs, count = count }

    elseif kind == "A" then
        local nFlag, ts62 = rest:match("^([01]):([0-9a-zA-Z]+)$")
        local scanTs = PriceSync.FromBase62(ts62)
        if not nFlag or not scanTs then
            return nil
        end
        return { kind = "A", realmTag = rTag, isNeutral = (nFlag == "1"), scanTs = scanTs }
    end

    return nil
end

-- Strictly parses and bounds-validates a wire packet (`P2:` or `v3.0.0` `P1|`) without `loadstring`
function PriceSync.DecodePacket(payload)
    local isSec = (WGH.Compat and WGH.Compat.IsSecretValue and WGH.Compat.IsSecretValue(payload))
        or (issecretvalue and issecretvalue(payload))
    if isSec or type(payload) ~= "string" or payload == "" or #payload > 255 then
        return nil
    end
    if payload:sub(1, 3) == "P2:" then
        return DecodeP2Packet(payload)
    elseif payload:sub(1, 3) == "P1|" then
        return DecodeLegacyP1Packet(payload)
    end
    return nil
end

--------------------------------------------------------------------------------
-- COALESCED ZERO-HITCH RECEIVER & CONFLICT RESOLUTION
--------------------------------------------------------------------------------
function PriceSync:FlushPendingUI()
    if not pendingUiFlush then
        return false
    end
    pendingUiFlush = false
    lastUiFlushAtExact = (GetTime and GetTime()) or 0
    if flushFrame then
        flushFrame:Hide()
    end

    local pricing = WGH:GetModule("Pricing")
    if pricing then
        pricing.dataVersion = (pricing.dataVersion or 0) + 1
    end
    local crafting = WGH:GetModule("Crafting")
    if crafting and crafting.InvalidateCostCache then
        crafting:InvalidateCostCache()
    end
    local arb = WGH:GetModule("Arbitrage")
    if arb and arb.InvalidateCache then
        arb:InvalidateCache()
    end
    local catView = WGH:GetModule("MarketCatalogView")
    if catView and catView.RefreshIfShown then
        catView:RefreshIfShown()
    end
    local hub = WGH:GetModule("GoblinHub")
    if hub and hub.RefreshSummaryIfShown then
        hub:RefreshSummaryIfShown()
    end
    return true
end

function PriceSync:StopFlushTimer()
    pendingUiFlush = false
    if flushFrame then
        flushFrame:Hide()
    end
end

local function SchedulePostSyncFlush(self)
    local nowExact = (GetTime and GetTime()) or 0
    lastPacketAtExact = nowExact
    if not pendingUiFlush then
        pendingUiFlush = true
        if lastUiFlushAtExact <= 0 then
            lastUiFlushAtExact = nowExact
        end
    end
    if not CreateFrame then
        return
    end
    if not flushFrame then
        flushFrame = CreateFrame("Frame")
        flushFrame:SetScript("OnUpdate", function(f, elapsed)
            flushCheckAcc = flushCheckAcc + (elapsed or 0)
            if flushCheckAcc < 0.45 then
                return
            end
            flushCheckAcc = 0
            if not pendingUiFlush then
                f:Hide()
                return
            end
            local cur = (GetTime and GetTime()) or 0
            local idleGap = cur - lastPacketAtExact
            if idleGap >= FLUSH_IDLE_GAP_SEC then
                self:FlushPendingUI()
                return
            end
            local hub = WGH:GetModule("GoblinHub")
            if hub and hub.IsShown and hub:IsShown() and (cur - lastUiFlushAtExact) >= FLUSH_LIVE_HUB_MAX_SEC then
                self:FlushPendingUI()
            end
        end)
    end
    flushFrame:Show()
end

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

    local isExplicitMockDB = (targetPriceDB ~= nil)
    local db = targetPriceDB or (decoded.isNeutral and WGH.Database:GetNeutralDB() or WGH.Database:GetRealmDB())
    if not db or type(db.prices) ~= "table" then
        return 0
    end

    local dayKey = WGH.Utils.GetDayKey(scanTs)
    local todayKey = WGH.Utils.GetDayKey(nowTs)
    local applied = 0

    for i = 1, #decoded.records do
        local rec = decoded.records[i]
        local itemID = rec.itemID
        local cur = db.prices[itemID]
        local localTs = (cur and cur.lastSeen) or 0

        if scanTs > (localTs + 60) then
            local protectRecentVerified = cur
                and (not cur.unverified)
                and (not rec.verified)
                and ((nowTs - localTs) < 1800)

            if not protectRecentVerified then
                if not cur then
                    cur = { daily = {}, dow = {} }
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
        if db.lastPeerSyncSourceTs == scanTs and db.lastPeerSyncBy == senderShort then
            db.lastPeerSyncCount = (db.lastPeerSyncCount or 0) + applied
        else
            db.lastPeerSyncCount = applied
            db.lastPeerSyncSourceTs = scanTs
        end
        db.lastPeerSyncAt = nowTs
        db.lastPeerSyncScanTs = math.max(db.lastPeerSyncScanTs or 0, scanTs)
        db.lastPeerSyncBy = senderShort

        syncedSessionCount = syncedSessionCount + applied
        lastSyncPeer = senderShort
        lastSyncAt = nowTs

        if not isExplicitMockDB then
            SchedulePostSyncFlush(self)
        end
    end

    return applied
end

function PriceSync:GetSessionSyncSummary()
    return syncedSessionCount, lastSyncPeer, lastSyncAt
end

function PriceSync:GetLastSyncInfo(isNeutral, explicitDB)
    local db = explicitDB or (isNeutral and WGH.Database:GetNeutralDB() or WGH.Database:GetRealmDB())
    if not db or not db.lastPeerSyncAt or db.lastPeerSyncAt <= 0 then
        return nil, nil, 0
    end
    return db.lastPeerSyncAt, db.lastPeerSyncBy, db.lastPeerSyncCount or 0
end
