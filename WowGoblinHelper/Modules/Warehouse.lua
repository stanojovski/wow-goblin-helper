local _, ns = ...
local WGH = ns.WGH

-- Account-Wide Alt Warehouse & Manipulation-Proof Asset Valuation Engine (v3.0.0)
-- Indexes every item across all characters' Bags, Reagent Bags, Banks, Active Auctions, and Mailboxes,
-- separating Soulbound quantities (valued strictly at Vendor Sell price) from tradeable market stock.
local Warehouse = WGH:RegisterModule("Warehouse", {})

local CLASS_COLORS = {
    WARRIOR = "c79c6e",
    PALADIN = "f58cba",
    HUNTER  = "abd473",
    ROGUE   = "fff569",
    PRIEST  = "ffffff",
    SHAMAN  = "0070de",
    MAGE    = "69ccf0",
    WARLOCK = "9482c9",
    DRUID   = "ff7d0a",
}

local cachedRows = nil
local cachedPriceVer = -1
local cachedFilterKey = nil

function Warehouse:InvalidateCache()
    cachedRows = nil
    cachedFilterKey = nil
end

function Warehouse:GetCharacterDisplayName(charKey, realmDB)
    realmDB = realmDB or (WGH.Database and WGH.Database:GetRealmDB())
    local info = realmDB and realmDB.characters and realmDB.characters[charKey] or nil
    local rawName = (info and (info.fullName or info.firstName)) or nil
    if not rawName or rawName == "" then
        rawName = tostring(charKey or "Unknown"):match("^([^%-]+)") or tostring(charKey or "Unknown")
    end
    local classHex = info and info.classFile and CLASS_COLORS[info.classFile] or nil
    if classHex then
        return "|cff" .. classHex .. rawName .. "|r", rawName
    end
    return "|cffe6dcc8" .. rawName .. "|r", rawName
end

function Warehouse:GetKnownCharactersList(realmDB)
    realmDB = realmDB or (WGH.Database and WGH.Database:GetRealmDB())
    if not realmDB or not realmDB.inventory then
        return {}
    end
    local list = {}
    for charKey, rec in pairs(realmDB.inventory) do
        if type(rec) == "table" then
            local colored, plain = self:GetCharacterDisplayName(charKey, realmDB)
            list[#list + 1] = {
                charKey = charKey,
                coloredName = colored,
                plainName = plain,
                lastSeen = rec.lastSeen or 0,
            }
        end
    end
    table.sort(list, function(a, b)
        return string.lower(a.plainName) < string.lower(b.plainName)
    end)
    return list
end

function Warehouse.ClassifyCategory(classID)
    if classID == 7 or classID == 5 or classID == 8 then
        return "TRADE_GOODS"
    elseif classID == 0 then
        return "CONSUMABLES"
    elseif classID == 9 then
        return "RECIPES"
    elseif classID == 2 or classID == 4 then
        return "GEAR"
    end
    return "MISC"
end

-- Manipulation-proof per-unit asset valuation:
--   * Soulbound items -> strictly vendorPrice (0c if unsellable; never inflated by unreachable BoE/AH prices!)
--   * Commodities (Trade Goods, Consumables, Reagents) -> Pricing:GetSafeCommodityPrice (caps <=3-unit >2.5x resets) -> 14d Market -> Vendor
--   * Non-commodity Unbound (Gear, Recipes, Misc) -> 14d Market (or min(verifiedBuyout, 1.25 * 14d Market)) -> Disenchant EV -> Vendor
function Warehouse:EvaluateItemUnitWorth(itemID, isBound)
    if not itemID then
        return 0, "NONE"
    end
    local _, _, quality, iLvl, _, _, _, _, _, _, vendorPrice, classID, subClassID = WGH.Compat.GetItemInfoCached(itemID)
    vendorPrice = (type(vendorPrice) == "number" and vendorPrice > 0) and vendorPrice or 0

    if quality == 0 or isBound then
        return vendorPrice, (vendorPrice > 0 and "VENDOR" or "SOULBOUND")
    end

    if classID == nil then
        classID, subClassID = WGH.Compat.GetItemClassIDInstant(itemID)
    end

    local pricing = WGH:GetModule("Pricing")
    local isComm = WGH.Compat.IsItemCommodity(classID, nil, subClassID)

    if pricing then
        if isComm == true then
            local safeComm = pricing:GetSafeCommodityPrice(itemID)
            if safeComm and safeComm > 0 then
                return math.max(safeComm, vendorPrice), "AH_SAFE"
            end
            local mkt = pricing:GetMarketValue(itemID, 14)
            if mkt and mkt > 0 then
                return math.max(mkt, vendorPrice), "AH_14D"
            end
        else
            local entry = pricing:GetItemData(itemID)
            if entry then
                local mkt = (type(entry.marketValue) == "number" and entry.marketValue > 0) and entry.marketValue or nil
                local verMin = (not entry.unverified and type(entry.minBuyout) == "number" and entry.minBuyout > 0) and entry.minBuyout or nil
                if mkt and verMin then
                    local capped = math.min(verMin, WGH.Utils.Round(mkt * 1.25))
                    return math.max(capped, vendorPrice), "AH_CAPPED"
                elseif mkt then
                    return math.max(mkt, vendorPrice), "AH_14D"
                elseif verMin then
                    return math.max(verMin, vendorPrice), "AH_VERIFIED"
                end
            end
        end
    end

    if (classID == 2 or classID == 4) and quality and quality >= 2 and iLvl and iLvl > 0 and WGH.DisenchantTable then
        local priceLookup = pricing and pricing.SafeMatPriceLookup or nil
        if priceLookup then
            local deVal = WGH.DisenchantTable:CalculateExpectedValue(quality, iLvl, classID, priceLookup)
            if deVal and deVal > vendorPrice then
                return WGH.Utils.Round(deVal), "DE_EV"
            end
        end
    end

    return vendorPrice, (vendorPrice > 0 and "VENDOR" or "NONE")
end

-- Computes stored warehouse inventory asset value (Bags + ReagentBag + Bank + Mail/IncomingMail; EXCLUDES active AH to avoid double-counting!)
function Warehouse:EstimateStoredStockValue(charKey, realmDB)
    realmDB = realmDB or (WGH.Database and WGH.Database:GetRealmDB())
    if not realmDB or not realmDB.inventory or not charKey then
        return 0
    end
    local rec = realmDB.inventory[charKey]
    if not rec then
        return 0
    end

    local totalsByItem = {}
    local function accum(tbl)
        if type(tbl) ~= "table" then
            return
        end
        for id, qty in pairs(tbl) do
            if type(id) == "number" and type(qty) == "number" and qty > 0 then
                totalsByItem[id] = (totalsByItem[id] or 0) + qty
            end
        end
    end

    accum(rec.bags)
    accum(rec.reagentBag)
    accum(rec.bank)
    accum(rec.mail)
    accum(rec.incomingMail)

    local sumCopper = 0
    for itemID, totalQty in pairs(totalsByItem) do
        local boundQty = ((rec.boundBags and rec.boundBags[itemID]) or 0)
            + ((rec.boundBank and rec.boundBank[itemID]) or 0)
        if boundQty > totalQty then
            boundQty = totalQty
        end
        local unboundQty = totalQty - boundQty
        if unboundQty > 0 then
            local unitVal = self:EvaluateItemUnitWorth(itemID, false)
            if unitVal > 0 then
                sumCopper = sumCopper + (unitVal * unboundQty)
            end
        end
        if boundQty > 0 then
            local boundUnitVal = self:EvaluateItemUnitWorth(itemID, true)
            if boundUnitVal > 0 then
                sumCopper = sumCopper + (boundUnitVal * boundQty)
            end
        end
    end

    return WGH.Utils.Round(sumCopper)
end

function Warehouse:EstimateRealmStoredStockValue(realmDB)
    realmDB = realmDB or (WGH.Database and WGH.Database:GetRealmDB())
    if not realmDB or not realmDB.inventory then
        return 0
    end
    local sum = 0
    for charKey in pairs(realmDB.inventory) do
        sum = sum + self:EstimateStoredStockValue(charKey, realmDB)
    end
    return sum
end

local function ExtractCharLocationCount(rec, itemID, locFilter)
    local bags = ((rec.bags and rec.bags[itemID]) or 0) + ((rec.reagentBag and rec.reagentBag[itemID]) or 0)
    local bank = (rec.bank and rec.bank[itemID]) or 0
    local ah = (rec.auctions and rec.auctions[itemID]) or 0
    local mail = ((rec.mail and rec.mail[itemID]) or 0) + ((rec.incomingMail and rec.incomingMail[itemID]) or 0)

    local boundTotal = ((rec.boundBags and rec.boundBags[itemID]) or 0)
        + ((rec.boundBank and rec.boundBank[itemID]) or 0)

    if locFilter == "BAGS" then
        local boundB = math.min(bags, (rec.boundBags and rec.boundBags[itemID]) or 0)
        return bags, boundB, bags, 0, 0, 0
    elseif locFilter == "BANK" then
        local boundK = math.min(bank, (rec.boundBank and rec.boundBank[itemID]) or 0)
        return bank, boundK, 0, bank, 0, 0
    elseif locFilter == "AH" then
        return ah, 0, 0, 0, ah, 0
    elseif locFilter == "MAIL" then
        return mail, 0, 0, 0, 0, mail
    end

    local all = bags + bank + ah + mail
    return all, math.min(all, boundTotal), bags, bank, ah, mail
end

-- Queries the account-wide Alt Warehouse with instant search, character, location, and category filters.
-- filters = { search = "", charKey = "ALL", location = "ALL"|"BAGS"|"BANK"|"AH"|"MAIL", category = "ALL"|... }
-- Returns: rows (array), totalFilteredCopper (number), uncachedItemIDs (array)
function Warehouse:QueryItems(filters, realmDB)
    filters = filters or {}
    realmDB = realmDB or (WGH.Database and WGH.Database:GetRealmDB())
    if not realmDB or not realmDB.inventory then
        return {}, 0, {}
    end

    local charFilter = filters.charKey or "ALL"
    local locFilter = filters.location or "ALL"
    local catFilter = filters.category or "ALL"
    local searchClean = string.lower((filters.search or ""):match("^%s*(.-)%s*$") or "")

    local pricing = WGH:GetModule("Pricing")
    local priceVer = (pricing and pricing.dataVersion) or 0
    local cacheKey = table.concat({ tostring(charFilter), tostring(locFilter), tostring(catFilter), searchClean }, "|")
    if cachedRows and cachedFilterKey == cacheKey and cachedPriceVer == priceVer and realmDB == WGH.realmDB then
        local sum = 0
        for i = 1, #cachedRows do
            sum = sum + (cachedRows[i].totalWorth or 0)
        end
        return cachedRows, sum, {}
    end

    local seenItemIDs = {}
    for cKey, rec in pairs(realmDB.inventory) do
        if type(rec) == "table" and (charFilter == "ALL" or cKey == charFilter) then
            local function markKeys(tbl)
                if type(tbl) == "table" then
                    for id, q in pairs(tbl) do
                        if type(id) == "number" and type(q) == "number" and q > 0 then
                            seenItemIDs[id] = true
                        end
                    end
                end
            end
            if locFilter == "ALL" or locFilter == "BAGS" then
                markKeys(rec.bags)
                markKeys(rec.reagentBag)
            end
            if locFilter == "ALL" or locFilter == "BANK" then
                markKeys(rec.bank)
            end
            if locFilter == "ALL" or locFilter == "AH" then
                markKeys(rec.auctions)
            end
            if locFilter == "ALL" or locFilter == "MAIL" then
                markKeys(rec.mail)
                markKeys(rec.incomingMail)
            end
        end
    end

    local rows = {}
    local uncachedIDs = {}
    local totalCopper = 0
    local savedNames = WGH.db and WGH.db.itemNames or nil

    for itemID in pairs(seenItemIDs) do
        local name, link, quality, _, _, _, _, _, _, icon = WGH.Compat.GetItemInfoCached(itemID)
        local instantIcon, classID = WGH.Compat.GetItemInstantMeta(itemID)
        icon = icon or instantIcon
        if not name then
            name = (savedNames and savedNames[itemID]) or nil
            if #uncachedIDs < 120 then
                uncachedIDs[#uncachedIDs + 1] = itemID
            end
        end

        local itemCat = Warehouse.ClassifyCategory(classID)
        if catFilter == "ALL" or catFilter == itemCat then
            local totalQty = 0
            local boundQty = 0
            local owners = {}
            local ownerSearchBlob = ""

            for cKey, rec in pairs(realmDB.inventory) do
                if type(rec) == "table" and (charFilter == "ALL" or cKey == charFilter) then
                    local qty, bQty, cBags, cBank, cAH, cMail = ExtractCharLocationCount(rec, itemID, locFilter)
                    if qty > 0 then
                        totalQty = totalQty + qty
                        boundQty = boundQty + bQty
                        local coloredName, plainName = self:GetCharacterDisplayName(cKey, realmDB)
                        owners[#owners + 1] = {
                            charKey = cKey,
                            coloredName = coloredName,
                            plainName = plainName,
                            qty = qty,
                            bags = cBags,
                            bank = cBank,
                            ah = cAH,
                            mail = cMail,
                        }
                        if searchClean ~= "" then
                            ownerSearchBlob = ownerSearchBlob .. " " .. string.lower(plainName)
                        end
                    end
                end
            end

            if totalQty > 0 then
                local displayPlain = name or ("Item #" .. tostring(itemID))
                local matchesSearch = (searchClean == "")
                    or (string.find(string.lower(displayPlain), searchClean, 1, true) ~= nil)
                    or (string.find(ownerSearchBlob, searchClean, 1, true) ~= nil)
                    or (tostring(itemID) == searchClean)

                if matchesSearch then
                    table.sort(owners, function(a, b) return a.qty > b.qty end)

                    local unboundQty = math.max(0, totalQty - boundQty)
                    local unitUnbound, srcUnbound = self:EvaluateItemUnitWorth(itemID, false)
                    local unitBound = self:EvaluateItemUnitWorth(itemID, true)
                    local totalWorth = (unboundQty * unitUnbound) + (boundQty * unitBound)
                    local displayUnit = (unboundQty > 0 and unitUnbound) or unitBound

                    local summaryParts = {}
                    for idx = 1, math.min(2, #owners) do
                        local o = owners[idx]
                        summaryParts[#summaryParts + 1] = string.format("%s |cffaaaaaa(%d)|r", o.coloredName, o.qty)
                    end
                    if #owners > 2 then
                        summaryParts[#summaryParts + 1] = string.format("|cff888888+%d more|r", #owners - 2)
                    end

                    rows[#rows + 1] = {
                        itemID = itemID,
                        name = displayPlain,
                        itemLink = link,
                        quality = quality,
                        icon = icon,
                        category = itemCat,
                        totalQty = totalQty,
                        boundQty = boundQty,
                        isAllBound = (boundQty >= totalQty),
                        unitWorth = displayUnit,
                        totalWorth = totalWorth,
                        valueSource = (unboundQty > 0 and srcUnbound) or "SOULBOUND",
                        owners = owners,
                        ownerSummary = table.concat(summaryParts, ", "),
                    }
                    totalCopper = totalCopper + totalWorth
                end
            end
        end
    end

    table.sort(rows, function(a, b)
        if a.totalWorth ~= b.totalWorth then
            return a.totalWorth > b.totalWorth
        end
        if a.totalQty ~= b.totalQty then
            return a.totalQty > b.totalQty
        end
        return a.name < b.name
    end)

    if realmDB == WGH.realmDB and #uncachedIDs == 0 then
        cachedRows = rows
        cachedFilterKey = cacheKey
        cachedPriceVer = priceVer
    end

    return rows, totalCopper, uncachedIDs
end
