local _, ns = ...
local WGH = ns.WGH

local Inventory = WGH:RegisterModule("Inventory", {})

local bankOpen = false
local prevBagsScratch = {}

function Inventory:OnEnable()
    local E = WGH.Events
    E:Register("PLAYER_ENTERING_WORLD", self, self.ScanBags)
    E:Register("BAG_UPDATE_DELAYED", self, self.ScanBags)
    E:Register("BANKFRAME_OPENED", self, self.OnBankOpened)
    E:Register("AUCTION_HOUSE_SHOW", self, self.OnAHShow)
    if AuctionHouseFrame and AuctionHouseFrame.IsShown and AuctionHouseFrame:IsShown() then
        self:OnAHShow()
    end
end

function Inventory:OnDisable()
    WGH.Events:UnregisterAll(self)
end

function Inventory:NormalizeAltName(rawName)
    if type(rawName) ~= "string" then
        return ""
    end
    local cleaned = string.lower(rawName:match("^%s*(.-)%s*$") or "")
    if cleaned == "" then
        return ""
    end
    local noRealm = cleaned:match("^([^%-]+)")
    return (noRealm and noRealm:match("^%s*(.-)%s*$")) or cleaned
end

function Inventory:RegisterCharacterIdentity(realmDB, charKey, fullName, firstName)
    if not realmDB or not charKey then
        return nil
    end
    local fullClean = self:NormalizeAltName(fullName)
    local firstClean = self:NormalizeAltName(firstName)
    if fullClean == "" then
        fullClean = firstClean
    end
    if fullClean == "" or fullClean == "unknown" then
        return nil
    end
    if firstClean == "" or firstClean == "unknown" then
        firstClean = fullClean
    end

    realmDB.characters = realmDB.characters or {}
    realmDB.characters[charKey] = {
        fullName = fullName,
        firstName = firstName,
        fullLower = fullClean,
        firstLower = firstClean,
        lastSeen = time(),
    }
    return fullClean
end

function Inventory:RegisterCurrentCharAliases(realmDB, charKey)
    if not realmDB or not charKey then
        return nil
    end
    local fullName, firstName = WGH.Compat.GetCharacterNames()
    return self:RegisterCharacterIdentity(realmDB, charKey, fullName, firstName)
end

function Inventory:ResolveAltCharKey(recipient)
    local target = self:NormalizeAltName(recipient)
    if target == "" then
        return nil
    end
    local realmDB = WGH.Database:GetRealmDB()
    if not realmDB then
        return nil
    end

    -- 1. Canonical surname-aware character registry: exact fullName match first ("roxors boxors" vs "roxors banker")
    local chars = realmDB.characters
    if type(chars) == "table" then
        for charKey, info in pairs(chars) do
            if type(info) == "table" and info.fullLower == target then
                return charKey
            end
        end
        -- 2. First-name fallback ONLY when strictly unambiguous across all registered characters
        local uniqueMatch = nil
        local matchCount = 0
        for charKey, info in pairs(chars) do
            if type(info) == "table" and info.firstLower == target then
                uniqueMatch = charKey
                matchCount = matchCount + 1
            end
        end
        if matchCount == 1 then
            return uniqueMatch
        elseif matchCount > 1 then
            return nil
        end
    end
    return nil
end

function Inventory:IsKnownAltRecipient(recipient)
    return self:ResolveAltCharKey(recipient) ~= nil
end

function Inventory:GetCharRecord(charKey)
    local realmDB = WGH.Database:GetRealmDB()
    if not realmDB then
        return nil
    end
    realmDB.inventory = realmDB.inventory or {}
    local isSelf = (charKey == nil)
    charKey = charKey or WGH.Compat.GetCharacterKey()
    local rec = realmDB.inventory[charKey]
    if not rec then
        rec = { bags = {}, bank = {}, auctions = {}, lastSeen = time() }
        realmDB.inventory[charKey] = rec
    end
    rec.lastSeen = time()
    if isSelf then
        self:RegisterCurrentCharAliases(realmDB, charKey)
    end
    return rec
end

function Inventory:ScanBags()
    local rec = self:GetCharRecord()
    if not rec then
        return
    end
    local prevTotals = WGH.Utils.Wipe(prevBagsScratch)
    if rec.bags then
        for id, qty in pairs(rec.bags) do
            prevTotals[id] = qty
        end
    end

    local bags = WGH.Utils.Wipe(rec.bags)
    rec.bags = bags
    for _, bagID in ipairs(WGH.Compat.GetPlayerBagIDs()) do
        local numSlots = WGH.Compat.GetContainerNumSlots(bagID)
        for slot = 1, numSlots do
            local itemID, count = WGH.Compat.GetContainerItemMinimal(bagID, slot)
            if itemID and count and count > 0 then
                bags[itemID] = (bags[itemID] or 0) + count
            end
        end
    end

    -- Moving items in/out of Bank Bags (6..12) fires BAG_UPDATE_DELAYED rather than PLAYERBANKSLOTS_CHANGED
    if bankOpen then
        self:ScanBank()
    end

    local cq = WGH:GetModule("CraftingQueue")
    if cq and cq.OnBagInventoryUpdated then
        cq:OnBagInventoryUpdated(prevTotals, bags)
    end
end

function Inventory:OnBankOpened()
    local E = WGH.Events
    E:Register("BANKFRAME_CLOSED", self, self.OnBankClosed)
    E:Register("PLAYERBANKSLOTS_CHANGED", self, self.OnBankChanged)
    E:Register("PLAYERREAGENTBANKSLOTS_CHANGED", self, self.OnBankChanged)
    bankOpen = true
    self:ScanBank()
end

function Inventory:OnBankClosed()
    local E = WGH.Events
    E:Unregister("BANKFRAME_CLOSED", self)
    E:Unregister("PLAYERBANKSLOTS_CHANGED", self)
    E:Unregister("PLAYERREAGENTBANKSLOTS_CHANGED", self)
    bankOpen = false
end

function Inventory:OnAHShow()
    local E = WGH.Events
    E:Register("AUCTION_HOUSE_CLOSED", self, self.OnAHClosed)
    E:Register("OWNED_AUCTIONS_UPDATED", self, self.ScanOwnedAuctions)
end

function Inventory:OnAHClosed()
    local E = WGH.Events
    E:Unregister("AUCTION_HOUSE_CLOSED", self)
    E:Unregister("OWNED_AUCTIONS_UPDATED", self)
end

function Inventory:OnBankChanged()
    if bankOpen then
        self:ScanBank()
    end
end

function Inventory:ScanBank()
    local rec = self:GetCharRecord()
    if not rec then
        return
    end
    local bank = WGH.Utils.Wipe(rec.bank)
    rec.bank = bank
    for _, bagID in ipairs(WGH.Compat.GetBankContainerIDs()) do
        local numSlots = WGH.Compat.GetContainerNumSlots(bagID)
        for slot = 1, numSlots do
            local itemID, count = WGH.Compat.GetContainerItemMinimal(bagID, slot)
            if itemID and count and count > 0 then
                bank[itemID] = (bank[itemID] or 0) + count
            end
        end
    end
    local cq = WGH:GetModule("CraftingQueue")
    if cq and cq.NotifyShoppingChanged then
        cq:NotifyShoppingChanged()
    end
end

function Inventory:ScanOwnedAuctions()
    if not (C_AuctionHouse and C_AuctionHouse.GetNumOwnedAuctions) then
        return
    end
    local rec = self:GetCharRecord()
    if not rec then
        return
    end
    local auctions = WGH.Utils.Wipe(rec.auctions)
    rec.auctions = auctions
    local n = C_AuctionHouse.GetNumOwnedAuctions() or 0
    for i = 1, n do
        local info = C_AuctionHouse.GetOwnedAuctionInfo(i)
        if info and info.status == 0 and info.itemKey and info.itemKey.itemID then
            local id = info.itemKey.itemID
            local qty = (info.quantity and info.quantity > 0) and info.quantity or 1
            auctions[id] = (auctions[id] or 0) + qty
        end
    end
end

function Inventory:AdjustOwnedAuctionCount(itemID, deltaQty)
    if not itemID or not deltaQty or deltaQty == 0 then
        return
    end
    local rec = self:GetCharRecord()
    if not rec or not rec.auctions then
        return
    end
    local nextVal = (rec.auctions[itemID] or 0) + deltaQty
    rec.auctions[itemID] = (nextVal > 0) and nextVal or nil
end

-- Pure aggregation across a given inventory map (also unit-testable)
function Inventory:AggregateItem(invMap, itemID, includeBreakdown)
    if not invMap or not itemID then
        return 0, 0, 0, 0, includeBreakdown and {} or nil
    end
    local totalBags, totalBank, totalAH = 0, 0, 0
    local byChar = includeBreakdown and {} or nil
    for charKey, rec in pairs(invMap) do
        local b = (rec.bags and rec.bags[itemID]) or 0
        local k = (rec.bank and rec.bank[itemID]) or 0
        local a = (rec.auctions and rec.auctions[itemID]) or 0
        local sum = b + k + a
        if sum > 0 then
            totalBags = totalBags + b
            totalBank = totalBank + k
            totalAH = totalAH + a
            if byChar then
                byChar[#byChar + 1] = { charKey = charKey, bags = b, bank = k, ah = a, total = sum }
            end
        end
    end
    if byChar and #byChar > 1 then
        table.sort(byChar, function(x, y) return x.total > y.total end)
    end
    return (totalBags + totalBank + totalAH), totalBags, totalBank, totalAH, byChar
end

function Inventory:GetRealmTotalCount(itemID)
    local realmDB = WGH.Database:GetRealmDB()
    if not realmDB then
        return 0
    end
    local total = self:AggregateItem(realmDB.inventory, itemID)
    return total
end

-- Craftable inventory across all alts on this realm/faction (bags + bank ONLY — strictly excludes active AH listings!)
function Inventory:GetRealmCraftableCount(itemID)
    local realmDB = WGH.Database:GetRealmDB()
    if not realmDB or not realmDB.inventory then
        return 0
    end
    local _, totalBags, totalBank = self:AggregateItem(realmDB.inventory, itemID)
    return totalBags + totalBank
end

-- Craftable inventory on the current character only (bags + bank, excluding active AH listings)
function Inventory:GetCharCraftableCount(itemID)
    if not itemID then
        return 0
    end
    local realmDB = WGH.Database:GetRealmDB()
    local charKey = WGH.Compat.GetCharacterKey()
    local rec = realmDB and realmDB.inventory and realmDB.inventory[charKey]
    if rec then
        return ((rec.bags and rec.bags[itemID]) or 0) + ((rec.bank and rec.bank[itemID]) or 0)
    end
    return WGH.Compat.GetItemCount(itemID, true)
end

function Inventory:GetTotalCountForTooltip(itemID)
    local settings = WGH.Database:GetSettings()
    if settings and settings.tooltips and settings.tooltips.showAltInventory == false then
        return nil
    end
    local realmDB = WGH.Database:GetRealmDB()
    if not realmDB then
        return nil
    end
    local total, bags, bank, ah = self:AggregateItem(realmDB.inventory, itemID)
    if total == 0 then
        return nil
    end
    local detail = nil
    if bags > 0 then
        detail = bags .. " bags"
    end
    if bank > 0 then
        detail = detail and (detail .. ", " .. bank .. " bank") or (bank .. " bank")
    end
    if ah > 0 then
        detail = detail and (detail .. ", " .. ah .. " AH") or (ah .. " AH")
    end
    return string.format("|cffffffff%d|r |cffaaaaaa(%s)|r", total, detail or "")
end
