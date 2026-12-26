local _, ns = ...
local WGH = ns.WGH

local BagCleanup = WGH:GetModule("BagCleanup")

function BagCleanup:GetProtectedItemsMap()
    if WGH.db then
        WGH.db.protectedItems = type(WGH.db.protectedItems) == "table" and WGH.db.protectedItems or {}
        return WGH.db.protectedItems
    end
    return nil
end

function BagCleanup:IsItemProtected(itemID)
    if type(itemID) ~= "number" or itemID <= 0 then
        return false
    end
    if self.PROTECTED_UTILITY_ITEMS and self.PROTECTED_UTILITY_ITEMS[itemID] then
        return true
    end
    local map = self:GetProtectedItemsMap()
    return (map and map[itemID] == true) or false
end

function BagCleanup:SetItemProtected(itemID, protected)
    if type(itemID) ~= "number" or itemID <= 0 then
        return false
    end
    local map = self:GetProtectedItemsMap()
    if not map then
        return false
    end
    if protected then
        map[itemID] = true
    else
        map[itemID] = nil
    end
    self:MarkCandidatesDirty()
    return map[itemID] == true
end

-- Pure parser for Shift-Clicked item links, numeric IDs (`1645` / `#1645`), or item-name queries (`[Morning Glory Dew]` / `Morning Glory Dew`).
-- Returns: directItemID (number or nil), cleanNameQuery (string or nil)
function BagCleanup.ParseDirectItemQuery(rawText)
    if type(rawText) ~= "string" then
        return nil, nil
    end
    local trimmed = rawText:match("^%s*(.-)%s*$") or ""
    if trimmed == "" then
        return nil, nil
    end
    local linkID = WGH.Utils.GetItemIDFromLink(trimmed)
    if type(linkID) == "number" and linkID > 0 then
        return math.floor(linkID), nil
    end
    local numStr = trimmed:match("^#?(%d+)$")
    if numStr then
        local id = tonumber(numStr)
        if id and id > 0 then
            return math.floor(id), nil
        end
    end
    local unbracketed = trimmed:match("^%[(.+)%]$") or trimmed
    unbracketed = unbracketed:match("^%s*(.-)%s*$") or ""
    if unbracketed == "" then
        return nil, nil
    end
    return nil, unbracketed
end

function BagCleanup:ResolveItemInput(rawText, getCachedNameFn)
    local directID, nameQuery = BagCleanup.ParseDirectItemQuery(rawText)
    if directID then
        return directID, nil
    end
    if not nameQuery then
        return nil, "EMPTY"
    end

    -- 1. Native WoW client lookup for items currently in bags / session cache
    if not getCachedNameFn and WGH.Compat and WGH.Compat.GetItemInfo then
        local _, nativeLink = WGH.Compat.GetItemInfo(nameQuery)
        local nativeID = WGH.Utils.GetItemIDFromLink(nativeLink)
        if nativeID and nativeID > 0 then
            return nativeID, nil
        end
    end

    local qLower = string.lower(nameQuery)
    local qLen = #qLower
    local bestPrefixID, bestPrefixLen = nil, 999999
    local bestSubID, bestSubLen = nil, 999999
    local seenIDs = {}

    local function considerItemID(id)
        if type(id) ~= "number" or id <= 0 or seenIDs[id] then
            return nil
        end
        seenIDs[id] = true
        local name = nil
        if getCachedNameFn then
            name = getCachedNameFn(id)
        elseif WGH.Compat and WGH.Compat.GetItemInfoCached then
            name = WGH.Compat.GetItemInfoCached(id)
        end
        if type(name) ~= "string" or name == "" then
            return nil
        end
        local nLower = string.lower(name)
        if nLower == qLower then
            return id
        end
        local nLen = #nLower
        if nLen > qLen and nLower:sub(1, qLen) == qLower then
            if nLen < bestPrefixLen then
                bestPrefixID, bestPrefixLen = id, nLen
            end
        elseif qLen >= 3 and string.find(nLower, qLower, 1, true) then
            if nLen < bestSubLen then
                bestSubID, bestSubLen = id, nLen
            end
        end
        return nil
    end

    -- 2. Live player bags (highest likelihood when blocking an item currently in your backpack)
    if not getCachedNameFn and WGH.Compat and WGH.Compat.GetPlayerBagIDs then
        for _, bagID in ipairs(WGH.Compat.GetPlayerBagIDs()) do
            local numSlots = WGH.Compat.GetContainerNumSlots(bagID)
            for slot = 1, numSlots do
                local slotID = WGH.Compat.GetContainerSlotDetails(bagID, slot)
                if slotID then
                    local exact = considerItemID(slotID)
                    if exact then return exact, nil end
                end
            end
        end
    end

    -- 3. Saved Realm Alt Inventory & Vendor Supplies (small bounded sets, passive RAM cache only — never 15k AH price tables!)
    local rdb = WGH.Database and WGH.Database:GetRealmDB()
    if rdb and type(rdb.inventory) == "table" then
        for _, charInv in pairs(rdb.inventory) do
            for _, bucketKey in ipairs({ "bags", "reagentBag", "bank", "boundBags", "boundBank" }) do
                local bucket = type(charInv) == "table" and charInv[bucketKey] or nil
                if type(bucket) == "table" then
                    for id in pairs(bucket) do
                        local exact = considerItemID(id)
                        if exact then return exact, nil end
                    end
                end
            end
        end
    end

    if type(WGH.NPCVendorPrices) == "table" then
        for id in pairs(WGH.NPCVendorPrices) do
            local exact = considerItemID(id)
            if exact then return exact, nil end
        end
    end

    local winner = bestPrefixID or bestSubID
    if winner then
        return winner, nil
    end
    return nil, "NOT_FOUND"
end

-- Adds an itemID to the account-wide custom protected blocklist.
-- Returns: added (bool), status ("ADDED" | "ALREADY_PROTECTED" | "BUILTIN_PROTECTED" | "INVALID")
function BagCleanup:AddProtectedItem(itemID)
    if type(itemID) ~= "number" or itemID <= 0 or math.floor(itemID) ~= itemID then
        return false, "INVALID"
    end
    if self.PROTECTED_UTILITY_ITEMS and self.PROTECTED_UTILITY_ITEMS[itemID] then
        return false, "BUILTIN_PROTECTED"
    end
    local map = self:GetProtectedItemsMap()
    if not map then
        return false, "INVALID"
    end
    if map[itemID] == true then
        return false, "ALREADY_PROTECTED"
    end
    map[itemID] = true
    local cachedName = WGH.Compat and WGH.Compat.GetItemInfoCached and WGH.Compat.GetItemInfoCached(itemID) or nil
    if not cachedName and self.WatchUncachedItemID then
        self:WatchUncachedItemID(itemID)
    end
    self:MarkCandidatesDirty()
    return true, "ADDED"
end

function BagCleanup:RemoveProtectedItem(itemID)
    if type(itemID) ~= "number" or itemID <= 0 then
        return false
    end
    local map = self:GetProtectedItemsMap()
    if not (map and map[itemID]) then
        return false
    end
    map[itemID] = nil
    self:MarkCandidatesDirty()
    return true
end

function BagCleanup:GetCustomProtectedItemsList()
    local map = self:GetProtectedItemsMap()
    local list = {}
    if not map then
        return list, 0
    end
    for id, flag in pairs(map) do
        if flag == true and type(id) == "number" and id > 0 then
            local name, _, quality, _, _, _, _, _, _, cachedIcon = WGH.Compat.GetItemInfoCached(id)
            local instantIcon = (not cachedIcon) and WGH.Compat.GetItemInstantMeta and WGH.Compat.GetItemInstantMeta(id) or nil
            local icon = cachedIcon or instantIcon
            if not name and self.WatchUncachedItemID then
                self:WatchUncachedItemID(id)
            end
            local coloredName = name
                and WGH.Utils.ColorByQuality(name, type(quality) == "number" and quality or 1)
                or ("|cffccccccItem #" .. tostring(id) .. "|r")
            local iconTag = icon and ("|T" .. tostring(icon) .. ":14:14:0:0|t ") or ""
            list[#list + 1] = {
                value = id,
                itemID = id,
                name = name,
                sortKey = name and string.lower(name) or string.format("~%09d", id),
                label = iconTag .. coloredName,
            }
        end
    end
    table.sort(list, function(a, b)
        if a.sortKey ~= b.sortKey then
            return a.sortKey < b.sortKey
        end
        return a.itemID < b.itemID
    end)
    return list, #list
end

-- Builds the dropdown item list for the Options `Protect Item` searchable combobox:
--   * Strictly inspects items currently in the player's bags (<= ~80 unique items, <0.03ms, zero AH-DB load storm!).
--   * When `rawQuery` is empty: returns ALL unprotected items currently in the player's bags (cheapest unit worth first).
--   * When `rawQuery` has text: live-filters those carried bag items by name (or allows an explicit `#ItemID`).
function BagCleanup:GetProtectPickerItems(rawQuery, mockBagCounts, getCachedMetaFn)
    local directID, nameQuery = BagCleanup.ParseDirectItemQuery(rawQuery or "")
    local qLower = nameQuery and string.lower(nameQuery) or ""
    local qLen = #qLower
    local hasQuery = (directID ~= nil) or (qLen > 0)

    local bagCounts = {}
    if type(mockBagCounts) == "table" then
        for id, cnt in pairs(mockBagCounts) do
            if type(id) == "number" and id > 0 and type(cnt) == "number" and cnt > 0 then
                bagCounts[id] = cnt
            end
        end
    elseif WGH.Compat and WGH.Compat.GetPlayerBagIDs then
        for _, bagID in ipairs(WGH.Compat.GetPlayerBagIDs()) do
            local numSlots = WGH.Compat.GetContainerNumSlots(bagID)
            for slot = 1, numSlots do
                local itemID, stackCount = WGH.Compat.GetContainerSlotDetails(bagID, slot)
                if type(itemID) == "number" and itemID > 0 and type(stackCount) == "number" and stackCount > 0 then
                    bagCounts[itemID] = (bagCounts[itemID] or 0) + stackCount
                end
            end
        end
    end

    local pricing = WGH:GetModule("Pricing")
    local results = {}
    local seen = {}

    local function readMeta(id)
        if getCachedMetaFn then
            return getCachedMetaFn(id)
        end
        local name, _, quality, _, _, _, _, _, _, cachedIcon, sellPrice = WGH.Compat.GetItemInfoCached(id)
        local instantIcon = (not cachedIcon) and WGH.Compat.GetItemInstantMeta and WGH.Compat.GetItemInstantMeta(id) or nil
        local ahPrice = (pricing and pricing.GetBestPrice and pricing:GetBestPrice(id)) or nil
        local unitWorth = math.max(type(sellPrice) == "number" and sellPrice or 0, type(ahPrice) == "number" and ahPrice or 0)
        return name, quality, (cachedIcon or instantIcon), unitWorth
    end

    local function tryPushCandidate(id, inBags)
        if type(id) ~= "number" or id <= 0 or seen[id] or self:IsItemProtected(id) then
            return
        end
        seen[id] = true

        local name, quality, icon, unitWorth = readMeta(id)
        -- Only preload metadata for items actually carried in the player's bags (never bulk DB items!)
        if inBags and not name and not getCachedMetaFn and self.WatchUncachedItemID then
            self:WatchUncachedItemID(id)
        end

        local matchTier = 1
        if hasQuery then
            if directID and id == directID then
                matchTier = inBags and 1 or 4
            elseif type(name) == "string" and name ~= "" and qLen > 0 then
                local nLower = string.lower(name)
                if nLower == qLower then
                    matchTier = 1
                elseif #nLower > qLen and nLower:sub(1, qLen) == qLower then
                    matchTier = 2
                elseif string.find(nLower, qLower, 1, true) then
                    matchTier = 3
                else
                    return
                end
            else
                return
            end
        elseif not inBags then
            return
        end

        local coloredName = name
            and WGH.Utils.ColorByQuality(name, type(quality) == "number" and quality or 1)
            or ("|cffccccccItem #" .. tostring(id) .. "|r")
        local iconTag = icon and ("|T" .. tostring(icon) .. ":14:14:0:0|t ") or ""
        local bagCnt = bagCounts[id] or 0
        local suffix = ""
        if bagCnt > 0 then
            suffix = " |cff8f8a80(x" .. tostring(bagCnt) .. ")|r"
        end

        results[#results + 1] = {
            value = id,
            itemID = id,
            name = name or ("Item #" .. tostring(id)),
            displayLabel = iconTag .. coloredName,
            label = iconTag .. coloredName .. suffix,
            inBags = inBags and true or false,
            bagCount = bagCnt,
            unitWorth = type(unitWorth) == "number" and unitWorth or 0,
            matchTier = matchTier,
            nameLen = name and #name or 999,
            sortKey = name and string.lower(name) or string.format("~%09d", id),
        }
    end

    -- 1. All unprotected items currently in the player's bags
    for id in pairs(bagCounts) do
        tryPushCandidate(id, true)
    end

    -- 2. Explicit numeric `#ItemID` / `ItemID` entry if typed directly
    if directID then
        tryPushCandidate(directID, bagCounts[directID] ~= nil)
    end

    table.sort(results, function(a, b)
        if hasQuery then
            if a.matchTier ~= b.matchTier then
                return a.matchTier < b.matchTier
            end
            if a.nameLen ~= b.nameLen then
                return a.nameLen < b.nameLen
            end
        else
            if a.unitWorth ~= b.unitWorth then
                return a.unitWorth < b.unitWorth
            end
        end
        if a.sortKey ~= b.sortKey then
            return a.sortKey < b.sortKey
        end
        return a.itemID < b.itemID
    end)

    if #results == 0 then
        local emptyMsg = hasQuery and "No matching items in your bags" or "No unprotected items in your bags"
        results[1] = { value = 0, label = emptyMsg, disabled = true }
    end
    return results
end
