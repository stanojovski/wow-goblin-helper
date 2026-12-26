local _, ns = ...
local WGH = ns.WGH
local Ledger = WGH:GetModule("Ledger")

local nameToIDCache = nil
local nameWarmupActive = false

--------------------------------------------------------------------------------
-- ITEM NAME <-> ITEM ID RESOLUTION (UPGRADES PLAIN MAIL NAMES TO COLORED LINKS)
--------------------------------------------------------------------------------
function Ledger:OnItemInfoReceived(_, itemID, success)
    if not success or not itemID or not nameToIDCache then
        return
    end
    local name = WGH.Compat.GetItemInfoCached(itemID)
    if name and name ~= "" then
        nameToIDCache[name] = itemID
    end
end

function Ledger:EnsureNameCache()
    if nameToIDCache then
        return nameToIDCache
    end
    nameToIDCache = {}
    local realmDB = WGH.Database:GetRealmDB()
    local neutralDB = WGH.Database:GetNeutralDB()

    if realmDB then
        if realmDB.recipesBySpell then
            for _, r in pairs(realmDB.recipesBySpell) do
                if r.outputItemID and r.name and r.name ~= "" then
                    nameToIDCache[r.name] = r.outputItemID
                end
            end
        end
        if realmDB.prices then
            for itemID in pairs(realmDB.prices) do
                local n = WGH.Compat.GetItemInfoCached(itemID)
                if n and n ~= "" then
                    nameToIDCache[n] = itemID
                end
            end
        end
    end
    if neutralDB and neutralDB.prices then
        local realmPrices = realmDB and realmDB.prices or nil
        for itemID in pairs(neutralDB.prices) do
            if not (realmPrices and realmPrices[itemID]) then
                local n = WGH.Compat.GetItemInfoCached(itemID)
                if n and n ~= "" then
                    nameToIDCache[n] = itemID
                end
            end
        end
    end
    return nameToIDCache
end

function Ledger:ResolveItemIDByName(itemName, charDB)
    if not itemName or itemName == "" then
        return nil
    end
    local _, link = WGH.Compat.GetItemInfo(itemName)
    if link then
        local id = WGH.Utils.GetItemIDFromLink(link)
        if id then
            local cache = self:EnsureNameCache()
            cache[itemName] = id
            return id
        end
    end

    local cache = self:EnsureNameCache()
    if cache[itemName] then
        return cache[itemName]
    end

    charDB = charDB or self:GetCharLedgerDB()
    if charDB and charDB.items then
        for k, rec in pairs(charDB.items) do
            if type(k) == "number" then
                local n = rec.name or WGH.Compat.GetItemInfoCached(k)
                if n == itemName then
                    cache[itemName] = k
                    return k
                end
            end
        end
    end
    return nil
end

function Ledger:WarmUnresolvedNames()
    if nameWarmupActive then
        return
    end
    local root = self:GetRootLedgerDB()
    local realmDB = WGH.Database:GetRealmDB()
    if not root or not root.chars or not realmDB or not realmDB.prices then
        return
    end

    local needAny = false
    for _, cdb in pairs(root.chars) do
        if cdb and cdb.items then
            for k in pairs(cdb.items) do
                if type(k) == "string" then
                    needAny = true
                    break
                end
            end
        end
        if needAny then break end
    end
    if not needAny then
        return
    end

    local uncachedIDs = {}
    for itemID in pairs(realmDB.prices) do
        if not WGH.Compat.IsItemCached(itemID) then
            uncachedIDs[#uncachedIDs + 1] = itemID
            if #uncachedIDs >= 1500 then
                break
            end
        end
    end
    if #uncachedIDs == 0 then
        return
    end

    self:EnsureNameCache()
    if WGH:IsModuleEnabled("Ledger") then
        WGH.Events:Register("GET_ITEM_INFO_RECEIVED", self, self.OnItemInfoReceived)
        WGH.Events:Register("ITEM_DATA_LOAD_RESULT", self, self.OnItemInfoReceived)
    end
    nameWarmupActive = true
    local idx = 0
    local function stopWarmupListeners()
        nameWarmupActive = false
        WGH.Events:Unregister("GET_ITEM_INFO_RECEIVED", self)
        WGH.Events:Unregister("ITEM_DATA_LOAD_RESULT", self)
    end
    local function step()
        if InCombatLockdown and InCombatLockdown() then
            stopWarmupListeners()
            return
        end
        local stop = math.min(idx + 35, #uncachedIDs)
        for i = idx + 1, stop do
            WGH.Compat.RequestLoadItemData(uncachedIDs[i])
        end
        idx = stop
        if idx < #uncachedIDs then
            WGH.Compat.After(0.08, step)
        else
            WGH.Compat.After(0.40, function()
                stopWarmupListeners()
                local dash = WGH:GetModule("Dashboard")
                if dash and dash.RefreshIfShown then
                    dash:RefreshIfShown()
                end
            end)
        end
    end
    WGH.Compat.After(0.05, step)
end

function Ledger:MergeDuplicateNameEntries(charDB)
    if not charDB or not charDB.items then
        return
    end
    local hasStringKey = false
    for k in pairs(charDB.items) do
        if type(k) == "string" then
            hasStringKey = true
            break
        end
    end
    if not hasStringKey then
        return
    end

    local cache = self:EnsureNameCache()
    for k, rec in pairs(charDB.items) do
        if type(k) == "number" then
            local n = rec.name or WGH.Compat.GetItemInfoCached(k)
            if n and n ~= "" then
                rec.name = n
                cache[n] = k
            end
        end
    end

    for k, rec in pairs(charDB.items) do
        if type(k) == "string" then
            local rawName = rec.name or k:match("^name:(.+)$")
            local targetID = rawName and (cache[rawName] or self:ResolveItemIDByName(rawName, charDB))
            if targetID then
                local dst = charDB.items[targetID]
                if not dst then
                    dst = {
                        itemID = targetID,
                        name = rawName,
                        soldEvents = 0, soldQty = 0, soldGold = 0,
                        boughtQty = 0, boughtGold = 0,
                        expiredEvents = 0, expiredQty = 0,
                        canceledEvents = 0, canceledQty = 0,
                    }
                    charDB.items[targetID] = dst
                end
                local prevDstExpQty = dst.expiredQty or dst.expiredEvents or 0
                local prevDstCancQty = dst.canceledQty or dst.canceledEvents or 0
                dst.soldEvents = (dst.soldEvents or 0) + (rec.soldEvents or 0)
                dst.soldQty = (dst.soldQty or 0) + (rec.soldQty or 0)
                dst.soldGold = (dst.soldGold or 0) + (rec.soldGold or 0)
                dst.boughtQty = (dst.boughtQty or 0) + (rec.boughtQty or 0)
                dst.boughtGold = (dst.boughtGold or 0) + (rec.boughtGold or 0)
                dst.expiredEvents = (dst.expiredEvents or 0) + (rec.expiredEvents or 0)
                dst.expiredQty = prevDstExpQty + (rec.expiredQty or rec.expiredEvents or 0)
                dst.canceledEvents = (dst.canceledEvents or 0) + (rec.canceledEvents or 0)
                dst.canceledQty = prevDstCancQty + (rec.canceledQty or rec.canceledEvents or 0)
                charDB.items[k] = nil
            end
        end
    end
end

--------------------------------------------------------------------------------
-- LEDGER ANALYTICS, SALE RATES & REALM NET-WORTH QUERIES
--------------------------------------------------------------------------------
function Ledger:GetNetWorthSeries(days, charKey, nowTs)
    local rootDB = self:GetRootLedgerDB()
    if not rootDB or not rootDB.netWorth then
        return {}
    end
    charKey = charKey or WGH.Compat.GetCharacterKey()
    local series = rootDB.netWorth[charKey] or {}
    if #series == 0 then
        return {}
    end
    nowTs = nowTs or time()

    if days == 0 then
        local outAll = {}
        for i = 1, #series do
            outAll[i] = series[i]
        end
        local tail = outAll[#outAll]
        if tail and tail.ts and tail.ts < nowTs then
            outAll[#outAll + 1] = { ts = nowTs, gold = tail.gold, total = tail.total }
        end
        return outAll
    end

    local cutoff = nowTs - ((days or 1) * 86400)
    local out = {}
    local carryPt = nil
    for _, pt in ipairs(series) do
        if pt.ts then
            if pt.ts <= cutoff then
                carryPt = pt
            else
                out[#out + 1] = pt
            end
        end
    end

    -- Anchor left edge at `cutoff` with carry-forward balance if the character already had history entering this window
    if carryPt then
        table.insert(out, 1, { ts = cutoff, gold = carryPt.gold, total = carryPt.total })
    elseif #out == 0 then
        local last = series[#series]
        out[1] = { ts = nowTs, gold = last.gold, total = last.total }
    end

    local tail = out[#out]
    if tail and tail.ts and tail.ts < nowTs then
        out[#out + 1] = { ts = nowTs, gold = tail.gold, total = tail.total }
    end
    return out
end

function Ledger:CalculateSaleRate(rec)
    if not rec then
        return nil, 0, 0
    end
    local soldUnits = rec.soldQty or rec.soldEvents or 0
    local failedUnits = (rec.expiredQty or rec.expiredEvents or 0) + (rec.canceledQty or rec.canceledEvents or 0)
    local totalUnits = soldUnits + failedUnits
    if totalUnits == 0 then
        return nil, 0, 0
    end
    return soldUnits / totalUnits, totalUnits, soldUnits
end

function Ledger:GetSaleRateSummary(itemID)
    local settings = WGH.Database:GetSettings()
    if settings and settings.tooltips and settings.tooltips.showPersonalSaleRate == false then
        return nil
    end
    local charDB = self:GetCharLedgerDB()
    if not charDB or not itemID then
        return nil
    end
    local rec = charDB.items[itemID]
    if not rec then
        local name = WGH.Compat.GetItemInfoCached(itemID)
        if name then
            rec = charDB.items["name:" .. name]
        end
    end
    local rate, totalUnits, soldUnits = self:CalculateSaleRate(rec)
    if not rate then
        return nil
    end
    local pct = WGH.Utils.Round(rate * 100)
    local col = pct >= 60 and "|cff44ff44" or (pct >= 30 and "|cffffcc00" or "|cffff5555")
    return string.format("%s%d%%|r |cffaaaaaa(%d/%d)|r", col, pct, soldUnits, totalUnits)
end

function Ledger:GetPeriodSummary(days, nowTs, charDB)
    charDB = charDB or self:GetCharLedgerDB()
    if not charDB or not charDB.history then
        return { sales = 0, ahBuys = 0, vendorSales = 0, vendorBuys = 0, craftSpend = 0, net = 0 }
    end
    nowTs = nowTs or time()
    local cutoff = (days and days > 0) and (nowTs - (days * 86400)) or 0
    local sales, ahBuys, vendorSales, vendorBuys, craftSpend = 0, 0, 0, 0, 0

    -- Include rolled-up archived day buckets for any window extending earlier than hist[1]
    if charDB.archivedDays then
        local minDayBucket = (cutoff > 0) and math.floor(cutoff / 86400) or 0
        for dayBucket, b in pairs(charDB.archivedDays) do
            if dayBucket >= minDayBucket then
                sales = sales + (b.sales or 0)
                ahBuys = ahBuys + (b.ahBuys or 0)
                vendorSales = vendorSales + (b.vendorSales or 0)
                vendorBuys = vendorBuys + (b.vendorBuys or 0)
                craftSpend = craftSpend + (b.craftSpend or 0)
            end
        end
    end

    for _, ev in ipairs(charDB.history) do
        if ev.ts and ev.ts >= cutoff then
            local c = ev.copper or 0
            if ev.type == "SALE" then
                sales = sales + c
            elseif ev.type == "BUY" then
                ahBuys = ahBuys + c
            elseif ev.type == "VENDOR_SELL" then
                vendorSales = vendorSales + c
            elseif ev.type == "VENDOR_BUY" then
                vendorBuys = vendorBuys + c
            elseif ev.type == "CRAFT" then
                craftSpend = craftSpend + c
            end
        end
    end
    return {
        sales = sales,
        ahBuys = ahBuys,
        vendorSales = vendorSales,
        vendorBuys = vendorBuys,
        craftSpend = craftSpend,
        net = (sales + vendorSales) - (ahBuys + vendorBuys),
    }
end

local function AccumulateHistoryIntoItemsMap(charDB, cutoff, dstItems)
    if not charDB or not charDB.history then
        return
    end
    for _, ev in ipairs(charDB.history) do
        if ev.ts and ev.ts >= cutoff then
            local t = ev.type
            if t == "SALE" or t == "BUY" or t == "EXPIRED" or t == "CANCELED" then
                local itemID = ev.itemID
                local itemName = ev.name
                if not itemID and itemName and itemName ~= "" and Ledger.ResolveItemIDByName then
                    itemID = Ledger:ResolveItemIDByName(itemName, charDB)
                end
                local key = itemID or (itemName and itemName ~= "" and ("name:" .. itemName)) or nil
                if key then
                    local rec = dstItems[key]
                    if not rec then
                        local fallbackName = itemName
                        if not fallbackName and itemID and charDB.items and charDB.items[itemID] then
                            fallbackName = charDB.items[itemID].name
                        end
                        rec = {
                            itemID = type(key) == "number" and key or nil,
                            name = fallbackName,
                            soldEvents = 0, soldQty = 0, soldGold = 0,
                            boughtQty = 0, boughtGold = 0,
                            expiredEvents = 0, expiredQty = 0,
                            canceledEvents = 0, canceledQty = 0,
                        }
                        dstItems[key] = rec
                    elseif not rec.name and itemName and itemName ~= "" then
                        rec.name = itemName
                    end

                    local qty = ev.qty or 1
                    local cop = ev.copper or 0
                    if t == "SALE" then
                        rec.soldEvents = rec.soldEvents + 1
                        rec.soldQty = rec.soldQty + qty
                        rec.soldGold = rec.soldGold + cop
                    elseif t == "BUY" then
                        rec.boughtQty = rec.boughtQty + qty
                        rec.boughtGold = rec.boughtGold + cop
                    elseif t == "EXPIRED" then
                        rec.expiredEvents = rec.expiredEvents + 1
                        rec.expiredQty = rec.expiredQty + qty
                    elseif t == "CANCELED" then
                        rec.canceledEvents = rec.canceledEvents + 1
                        rec.canceledQty = rec.canceledQty + qty
                    end
                end
            end
        end
    end
end

local function FormatItemsMapToList(itemsMap, skipSort)
    local list = {}
    for key, rec in pairs(itemsMap) do
        local rate, attempts = Ledger:CalculateSaleRate(rec)
        local itemID = rec.itemID or (type(key) == "number" and key or nil)
        local name = rec.name
        if not name and type(key) == "string" then
            name = key:match("^name:(.+)$")
        end
        local expQty = rec.expiredQty or rec.expiredEvents or 0
        local cancQty = rec.canceledQty or rec.canceledEvents or 0
        list[#list + 1] = {
            itemID = itemID,
            name = name,
            soldQty = rec.soldQty or 0,
            soldEvents = rec.soldEvents or 0,
            soldGold = rec.soldGold or 0,
            boughtQty = rec.boughtQty or 0,
            boughtGold = rec.boughtGold or 0,
            failedEvents = (rec.expiredEvents or 0) + (rec.canceledEvents or 0),
            failedQty = expQty + cancQty,
            saleRate = rate,
            attempts = attempts,
        }
    end
    if not skipSort then
        table.sort(list, function(a, b)
            if a.soldGold ~= b.soldGold then
                return a.soldGold > b.soldGold
            end
            if a.boughtGold ~= b.boughtGold then
                return a.boughtGold > b.boughtGold
            end
            return a.soldQty > b.soldQty
        end)
    end
    return list
end

-- days: nil or 0 = All Time (uses cumulative charDB.items); >0 = windowed from charDB.history
function Ledger:GetTrackedItemsList(charDB, days, nowTs, skipSort)
    charDB = charDB or self:GetCharLedgerDB()
    if not charDB then
        return {}
    end
    self:MergeDuplicateNameEntries(charDB)
    if days and days > 0 then
        local cutoff = (nowTs or time()) - (days * 86400)
        local windowed = {}
        AccumulateHistoryIntoItemsMap(charDB, cutoff, windowed)
        return FormatItemsMapToList(windowed, skipSort)
    end
    if not charDB.items then
        return {}
    end
    return FormatItemsMapToList(charDB.items, skipSort)
end

function Ledger:GetRealmPeriodSummary(days, nowTs, charsMap)
    if not charsMap then
        local root = self:GetRootLedgerDB()
        charsMap = root and root.chars
    end
    local total = { sales = 0, ahBuys = 0, vendorSales = 0, vendorBuys = 0, craftSpend = 0, net = 0 }
    if not charsMap then
        return total
    end
    for _, charDB in pairs(charsMap) do
        local sub = self:GetPeriodSummary(days, nowTs, charDB)
        total.sales = total.sales + sub.sales
        total.ahBuys = total.ahBuys + sub.ahBuys
        total.vendorSales = total.vendorSales + sub.vendorSales
        total.vendorBuys = total.vendorBuys + sub.vendorBuys
        total.craftSpend = total.craftSpend + sub.craftSpend
    end
    total.net = (total.sales + total.vendorSales) - (total.ahBuys + total.vendorBuys)
    return total
end

function Ledger:GetRealmTrackedItemsList(charsMap, days, nowTs, skipSort)
    if not charsMap then
        local root = self:GetRootLedgerDB()
        charsMap = root and root.chars
    end
    if not charsMap then
        return {}
    end

    if days and days > 0 then
        local cutoff = (nowTs or time()) - (days * 86400)
        local windowed = {}
        for _, charDB in pairs(charsMap) do
            self:MergeDuplicateNameEntries(charDB)
            AccumulateHistoryIntoItemsMap(charDB, cutoff, windowed)
        end
        return FormatItemsMapToList(windowed, skipSort)
    end

    local combined = {}
    for _, charDB in pairs(charsMap) do
        self:MergeDuplicateNameEntries(charDB)
        if charDB.items then
            for key, rec in pairs(charDB.items) do
                local dst = combined[key]
                if not dst then
                    dst = {
                        itemID = rec.itemID or (type(key) == "number" and key or nil),
                        name = rec.name,
                        soldEvents = 0, soldQty = 0, soldGold = 0,
                        boughtQty = 0, boughtGold = 0,
                        expiredEvents = 0, expiredQty = 0,
                        canceledEvents = 0, canceledQty = 0,
                    }
                    combined[key] = dst
                elseif not dst.name and rec.name then
                    dst.name = rec.name
                end
                dst.soldEvents = dst.soldEvents + (rec.soldEvents or 0)
                dst.soldQty = dst.soldQty + (rec.soldQty or 0)
                dst.soldGold = dst.soldGold + (rec.soldGold or 0)
                dst.boughtQty = dst.boughtQty + (rec.boughtQty or 0)
                dst.boughtGold = dst.boughtGold + (rec.boughtGold or 0)
                dst.expiredEvents = dst.expiredEvents + (rec.expiredEvents or 0)
                dst.expiredQty = dst.expiredQty + (rec.expiredQty or rec.expiredEvents or 0)
                dst.canceledEvents = dst.canceledEvents + (rec.canceledEvents or 0)
                dst.canceledQty = dst.canceledQty + (rec.canceledQty or rec.canceledEvents or 0)
            end
        end
    end

    return FormatItemsMapToList(combined, skipSort)
end

-- Builds a unified Net Worth series summing all characters on the realm/faction, plus any in-transit alt-mail gold.
-- Only includes a character's balance at timestamp `t` once `t >= s[1].ts` so logging into a new alt today
-- never retroactively inflates historical balances from days ago!
function Ledger:GetRealmNetWorthSeries(days, netWorthMap, nowTs, altTransfers)
    if not netWorthMap then
        local root = self:GetRootLedgerDB()
        netWorthMap = root and root.netWorth
        if altTransfers == nil then
            altTransfers = root and root.altTransfers
        end
    end
    if not netWorthMap then
        return {}
    end

    local refNow = nowTs or time()
    local cutoff = (days and days > 0) and (refNow - (days * 86400)) or 0
    local timestamps = {}
    local seenTs = {}
    local charSeries = {}
    local anyExistedAtCutoff = false

    local function addTimestamp(ts)
        if ts and ts >= cutoff and ts <= refNow and not seenTs[ts] then
            seenTs[ts] = true
            timestamps[#timestamps + 1] = ts
        end
    end

    for _, series in pairs(netWorthMap) do
        if type(series) == "table" and #series > 0 then
            charSeries[#charSeries + 1] = series
            if cutoff > 0 and series[1].ts and series[1].ts <= cutoff then
                anyExistedAtCutoff = true
            end
            for _, pt in ipairs(series) do
                if pt.ts and pt.ts >= cutoff and not seenTs[pt.ts] then
                    seenTs[pt.ts] = true
                    timestamps[#timestamps + 1] = pt.ts
                end
            end
        end
    end

    if #charSeries == 0 then
        return {}
    end

    -- Collect valid in-transit alt-to-alt gold intervals [sendTs, endTs) for confirmed characters (destKey ~= nil)
    local activeTransfers = {}
    if type(altTransfers) == "table" then
        for _, tr in ipairs(altTransfers) do
            local sendTs = tr and tr.sendTs
            local copper = tr and tr.copper
            local srcSeries = tr and tr.srcKey and netWorthMap[tr.srcKey] or nil
            if sendTs and copper and copper > 0 and tr.destKey ~= nil and type(srcSeries) == "table" and #srcSeries > 0 and sendTs >= (srcSeries[1].ts or 0) then
                local endTs = tr.recvTs or (sendTs + (31 * 86400))
                if endTs > sendTs and (cutoff == 0 or endTs > cutoff) and sendTs <= refNow then
                    activeTransfers[#activeTransfers + 1] = {
                        sendTs = sendTs,
                        endTs = endTs,
                        copper = copper,
                    }
                    addTimestamp(sendTs)
                    addTimestamp(endTs)
                end
            end
        end
    end

    if cutoff > 0 and anyExistedAtCutoff and not seenTs[cutoff] then
        seenTs[cutoff] = true
        timestamps[#timestamps + 1] = cutoff
    end

    if #timestamps == 0 then
        local latestTs = 0
        for _, s in ipairs(charSeries) do
            local t = s[#s] and s[#s].ts or 0
            if t > latestTs then latestTs = t end
        end
        if latestTs > 0 then
            timestamps[1] = math.max(cutoff, latestTs)
        end
    end

    table.sort(timestamps)
    if #timestamps > 0 and timestamps[#timestamps] < refNow and not seenTs[refNow] then
        timestamps[#timestamps + 1] = refNow
    end

    local ptrs = {}
    for idx = 1, #charSeries do
        ptrs[idx] = 1
    end

    local combined = {}
    for _, t in ipairs(timestamps) do
        local sumGold, sumTotal, sumAssets = 0, 0, 0
        for cIdx, s in ipairs(charSeries) do
            local p = ptrs[cIdx]
            while p < #s and s[p + 1].ts <= t do
                p = p + 1
            end
            ptrs[cIdx] = p
            local chosen = s[p]
            if chosen and (chosen.ts or 0) <= t then
                local cGold = chosen.gold or 0
                local cTotal = chosen.total or cGold
                local cAssets = chosen.assets or cTotal
                sumGold = sumGold + cGold
                sumTotal = sumTotal + cTotal
                sumAssets = sumAssets + cAssets
            end
        end
        for _, tr in ipairs(activeTransfers) do
            if t >= tr.sendTs and t < tr.endTs then
                sumGold = sumGold + tr.copper
                sumTotal = sumTotal + tr.copper
                sumAssets = sumAssets + tr.copper
            end
        end
        combined[#combined + 1] = { ts = t, gold = sumGold, total = sumTotal, assets = sumAssets }
    end

    return combined
end
