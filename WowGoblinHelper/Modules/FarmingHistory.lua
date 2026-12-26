local _, ns = ...
local WGH = ns.WGH

-- Automatic Farming Session Archive (v3.0.0)
-- Automatically archives any completed/reset Gold/Hr run lasting >= 120 seconds with > 0c looted,
-- storing up to 100 historical runs per realm with zone, character, duration, GPH, and top looted items.
local FarmingHistory = WGH:RegisterModule("FarmingHistory", {})

local MIN_ARCHIVE_DURATION_SEC = 120
local MAX_ARCHIVED_RUNS = 100
local nextArchiveSeq = 1

local function GetHistoryTable(realmDB)
    realmDB = realmDB or (WGH.Database and WGH.Database:GetRealmDB())
    if not realmDB then
        return nil
    end
    realmDB.farmingHistory = type(realmDB.farmingHistory) == "table" and realmDB.farmingHistory or {}
    return realmDB.farmingHistory
end

function FarmingHistory.GetMinArchiveSeconds()
    return MIN_ARCHIVE_DURATION_SEC
end

-- Pure archiver: saves `sess` into `realmDB.farmingHistory` once per session (`sess.archivedId` prevents duplicates)
function FarmingHistory:ArchiveSessionIfEligible(sess, charKey, nowTs, realmDB)
    if type(sess) ~= "table" or sess.archivedId ~= nil then
        return nil
    end
    local hist = GetHistoryTable(realmDB)
    if not hist then
        return nil
    end

    nowTs = nowTs or time()
    local elapsed = sess.accumulatedSec or 0
    if sess.state == "RUNNING" and sess.startedAt then
        elapsed = elapsed + math.max(0, nowTs - sess.startedAt)
    end
    local itemCopper = sess.itemCopper or 0
    local rawCopper = sess.rawCopper or 0
    local totalCopper = itemCopper + rawCopper

    if elapsed < MIN_ARCHIVE_DURATION_SEC or totalCopper <= 0 then
        return nil
    end

    charKey = charKey or WGH.Compat.GetCharacterKey() or "Unknown"
    local wh = WGH:GetModule("Warehouse")
    local _, plainChar = nil, nil
    if wh and wh.GetCharacterDisplayName then
        _, plainChar = wh:GetCharacterDisplayName(charKey, realmDB)
    end
    if not plainChar or plainChar == "" then
        plainChar = tostring(charKey):match("^([^%-]+)") or tostring(charKey)
    end

    local zone = sess.zone
    if not zone or zone == "" then
        zone = (GetZoneText and GetZoneText()) or "Azeroth"
        if zone == "" then zone = "Azeroth" end
    end

    local gphCopper = WGH.Utils.Round(totalCopper * (3600 / math.max(10, elapsed)))

    -- Aggregate top 5 items from the session's feed / bestDrop for hover inspection
    local byItem = {}
    if type(sess.feed) == "table" then
        for _, f in ipairs(sess.feed) do
            local key = f.itemID or f.name
            if key then
                local cur = byItem[key]
                if not cur then
                    cur = {
                        itemID = f.itemID,
                        name = f.name or ("Item #" .. tostring(key)),
                        quality = f.quality or 1,
                        qty = 0,
                        totalCopper = 0,
                    }
                    byItem[key] = cur
                end
                cur.qty = cur.qty + (f.qty or 1)
                cur.totalCopper = cur.totalCopper + (f.totalCopper or 0)
            end
        end
    end
    if sess.bestDrop and (sess.bestDrop.itemID or sess.bestDrop.name) then
        local bKey = sess.bestDrop.itemID or sess.bestDrop.name
        if not byItem[bKey] then
            byItem[bKey] = {
                itemID = sess.bestDrop.itemID,
                name = sess.bestDrop.name or "Best Drop",
                quality = sess.bestDrop.quality or 1,
                qty = sess.bestDrop.qty or 1,
                totalCopper = sess.bestDrop.totalCopper or 0,
            }
        end
    end
    local topItems = {}
    for _, it in pairs(byItem) do
        topItems[#topItems + 1] = it
    end
    table.sort(topItems, function(a, b) return (a.totalCopper or 0) > (b.totalCopper or 0) end)
    while #topItems > 5 do
        topItems[#topItems] = nil
    end

    nextArchiveSeq = nextArchiveSeq + 1
    local recId = string.format("%d:%d", nowTs, nextArchiveSeq)
    local rec = {
        id = recId,
        endedAt = nowTs,
        charKey = charKey,
        charName = plainChar,
        zone = zone,
        durationSec = math.floor(elapsed),
        totalCopper = totalCopper,
        itemCopper = itemCopper,
        rawCopper = rawCopper,
        gphCopper = gphCopper,
        lootClicks = sess.lootClicks or 0,
        bestDropName = sess.bestDrop and sess.bestDrop.name or nil,
        bestDropCopper = sess.bestDrop and sess.bestDrop.totalCopper or nil,
        topItems = topItems,
    }

    table.insert(hist, 1, rec)
    while #hist > MAX_ARCHIVED_RUNS do
        hist[#hist] = nil
    end

    sess.archivedId = recId
    return rec
end

function FarmingHistory:DeleteRunById(runId, realmDB)
    local hist = GetHistoryTable(realmDB)
    if not hist or not runId then
        return false
    end
    for i = 1, #hist do
        if hist[i] and hist[i].id == runId then
            table.remove(hist, i)
            return true
        end
    end
    return false
end

function FarmingHistory:QueryRuns(searchText, realmDB)
    local hist = GetHistoryTable(realmDB)
    if not hist then
        return {}, 0, 0
    end
    local q = string.lower((searchText or ""):match("^%s*(.-)%s*$") or "")
    local out = {}
    local totalFarmed = 0
    local totalSec = 0

    for i = 1, #hist do
        local r = hist[i]
        if type(r) == "table" then
            local match = (q == "")
                or (r.zone and string.find(string.lower(r.zone), q, 1, true) ~= nil)
                or (r.charName and string.find(string.lower(r.charName), q, 1, true) ~= nil)
                or (r.bestDropName and string.find(string.lower(r.bestDropName), q, 1, true) ~= nil)
            if match then
                out[#out + 1] = r
                totalFarmed = totalFarmed + (r.totalCopper or 0)
                totalSec = totalSec + (r.durationSec or 0)
            end
        end
    end

    local weightedGph = (totalSec > 0 and totalFarmed > 0)
        and WGH.Utils.Round(totalFarmed * (3600 / totalSec))
        or 0
    return out, totalFarmed, weightedGph
end
