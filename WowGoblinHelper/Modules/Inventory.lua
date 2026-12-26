local _, ns = ...
local WGH = ns.WGH

local Inventory = WGH:RegisterModule("Inventory", {})

local bankOpen = false
local mailHooksInstalled = false
local prevBagsScratch = {}
local combinedBagsScratch = {}
local stagedMailItemsScratch = {}
local pendingAltMailPacket = nil

function Inventory:OnEnable()
    local E = WGH.Events
    E:Register("PLAYER_ENTERING_WORLD", self, self.ScanBags)
    E:Register("BAG_UPDATE_DELAYED", self, self.ScanBags)
    E:Register("BANKFRAME_OPENED", self, self.OnBankOpened)
    E:Register("AUCTION_HOUSE_SHOW", self, self.OnAHShow)
    E:Register("MAIL_SHOW", self, self.OnMailShow)
    E:Register("MAIL_INBOX_UPDATE", self, self.ScanMailbox)
    E:Register("MAIL_SEND_SUCCESS", self, self.OnMailSendSuccess)
    E:Register("MAIL_FAILED", self, self.OnMailSendFailed)
    self:InstallSendMailHook()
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
    local prev = realmDB.characters[charKey]
    realmDB.characters[charKey] = {
        fullName = fullName,
        firstName = firstName,
        fullLower = fullClean,
        firstLower = firstClean,
        classFile = (prev and prev.classFile) or nil,
        lastSeen = time(),
    }
    return fullClean
end

function Inventory:RegisterCurrentCharAliases(realmDB, charKey)
    if not realmDB or not charKey then
        return nil
    end
    local fullName, firstName = WGH.Compat.GetCharacterNames()
    local res = self:RegisterCharacterIdentity(realmDB, charKey, fullName, firstName)
    if UnitClass and realmDB.characters and realmDB.characters[charKey] then
        local _, classFile = UnitClass("player")
        if type(classFile) == "string" and classFile ~= "" then
            realmDB.characters[charKey].classFile = classFile
        end
    end
    return res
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
        rec = {
            bags = {},
            reagentBag = {},
            boundBags = {},
            bank = {},
            boundBank = {},
            mail = {},
            incomingMail = {},
            auctions = {},
            lastSeen = time(),
        }
        realmDB.inventory[charKey] = rec
    else
        rec.bags = rec.bags or {}
        rec.reagentBag = rec.reagentBag or {}
        rec.boundBags = rec.boundBags or {}
        rec.bank = rec.bank or {}
        rec.boundBank = rec.boundBank or {}
        rec.mail = rec.mail or {}
        rec.incomingMail = rec.incomingMail or {}
        rec.auctions = rec.auctions or {}
    end
    rec.lastSeen = time()
    if isSelf then
        self:RegisterCurrentCharAliases(realmDB, charKey)
    end
    return rec
end

local function NotifyWarehouseChanged()
    local wh = WGH:GetModule("Warehouse")
    if wh and wh.InvalidateCache then
        wh:InvalidateCache()
    end
    local hub = WGH:GetModule("GoblinHub")
    if hub and hub.RefreshActiveTabIfShown then
        hub:RefreshActiveTabIfShown()
    end
end

function Inventory:ScanBags()
    local rec = self:GetCharRecord()
    if not rec then
        return
    end
    local prevTotals = WGH.Utils.Wipe(prevBagsScratch)
    if rec.bags then
        for id, qty in pairs(rec.bags) do
            prevTotals[id] = (prevTotals[id] or 0) + qty
        end
    end
    if rec.reagentBag then
        for id, qty in pairs(rec.reagentBag) do
            prevTotals[id] = (prevTotals[id] or 0) + qty
        end
    end

    local bags = WGH.Utils.Wipe(rec.bags)
    local reagentBag = WGH.Utils.Wipe(rec.reagentBag)
    local boundBags = WGH.Utils.Wipe(rec.boundBags)
    local combined = WGH.Utils.Wipe(combinedBagsScratch)
    rec.bags = bags
    rec.reagentBag = reagentBag
    rec.boundBags = boundBags

    for _, bagID in ipairs(WGH.Compat.GetPlayerBagIDs()) do
        local isReagent = WGH.Compat.IsReagentBagID and WGH.Compat.IsReagentBagID(bagID) or false
        local targetTbl = isReagent and reagentBag or bags
        local numSlots = WGH.Compat.GetContainerNumSlots(bagID)
        for slot = 1, numSlots do
            local itemID, count, _, _, isBound = WGH.Compat.GetContainerItemMinimal(bagID, slot)
            if itemID and count and count > 0 then
                targetTbl[itemID] = (targetTbl[itemID] or 0) + count
                combined[itemID] = (combined[itemID] or 0) + count
                if isBound then
                    boundBags[itemID] = (boundBags[itemID] or 0) + count
                end
            end
        end
    end

    -- Moving items in/out of Bank Bags (6..12) fires BAG_UPDATE_DELAYED rather than PLAYERBANKSLOTS_CHANGED
    if bankOpen then
        self:ScanBank()
    end

    local cq = WGH:GetModule("CraftingQueue")
    if cq and cq.OnBagInventoryUpdated then
        cq:OnBagInventoryUpdated(prevTotals, combined)
    end
    NotifyWarehouseChanged()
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
    local boundBank = WGH.Utils.Wipe(rec.boundBank)
    rec.bank = bank
    rec.boundBank = boundBank
    for _, bagID in ipairs(WGH.Compat.GetBankContainerIDs()) do
        local numSlots = WGH.Compat.GetContainerNumSlots(bagID)
        for slot = 1, numSlots do
            local itemID, count, _, _, isBound = WGH.Compat.GetContainerItemMinimal(bagID, slot)
            if itemID and count and count > 0 then
                bank[itemID] = (bank[itemID] or 0) + count
                if isBound then
                    boundBank[itemID] = (boundBank[itemID] or 0) + count
                end
            end
        end
    end
    local cq = WGH:GetModule("CraftingQueue")
    if cq and cq.NotifyShoppingChanged then
        cq:NotifyShoppingChanged()
    end
    NotifyWarehouseChanged()
end

function Inventory:OnMailShow()
    self:ScanMailbox()
end

function Inventory:ScanMailbox()
    if not (MailFrame and MailFrame.IsShown and MailFrame:IsShown() and GetInboxNumItems and GetInboxHeaderInfo) then
        return
    end
    local rec = self:GetCharRecord()
    if not rec then
        return
    end
    local mail = WGH.Utils.Wipe(rec.mail)
    rec.mail = mail
    -- Opening the mailbox replaces optimistic alt-sent incomingMail with authoritative live inbox attachments
    WGH.Utils.Wipe(rec.incomingMail)

    local maxAttach = ATTACHMENTS_MAX_RECEIVE or 16
    local numItems = GetInboxNumItems() or 0
    for i = 1, numItems do
        local _, _, _, _, _, codAmount, _, hasItem = GetInboxHeaderInfo(i)
        if hasItem and (not codAmount or codAmount == 0) then
            for a = 1, maxAttach do
                local _, itemID, count = WGH.Compat.GetInboxAttachmentInfo(i, a)
                if itemID and count and count > 0 then
                    mail[itemID] = (mail[itemID] or 0) + count
                end
            end
        end
    end
    NotifyWarehouseChanged()
end

function Inventory:InstallSendMailHook()
    if mailHooksInstalled or not hooksecurefunc or not SendMail then
        return
    end
    mailHooksInstalled = true
    hooksecurefunc("SendMail", function(recipient)
        if not WGH:IsModuleEnabled("Inventory") then
            return
        end
        local isCOD = (GetSendMailCOD and ((GetSendMailCOD() or 0) > 0))
            or (SendMailCODButton and SendMailCODButton.GetChecked and SendMailCODButton:GetChecked() == true)
            or false
        if isCOD then
            pendingAltMailPacket = nil
            return
        end
        local destKey = self:ResolveAltCharKey(recipient)
        local myKey = WGH.Compat.GetCharacterKey()
        if not destKey or destKey == myKey then
            pendingAltMailPacket = nil
            return
        end
        local countSlots = WGH.Compat.ScanSendMailAttachments(stagedMailItemsScratch)
        if countSlots <= 0 or next(stagedMailItemsScratch) == nil then
            pendingAltMailPacket = nil
            return
        end
        local itemsCopy = {}
        for id, qty in pairs(stagedMailItemsScratch) do
            itemsCopy[id] = qty
        end
        pendingAltMailPacket = { destKey = destKey, items = itemsCopy }
    end)
end

function Inventory:StageAltItemMail(destKey, itemsMap)
    if not destKey or type(itemsMap) ~= "table" or next(itemsMap) == nil then
        return false
    end
    local destRec = self:GetCharRecord(destKey)
    if not destRec then
        return false
    end
    destRec.incomingMail = destRec.incomingMail or {}
    for id, qty in pairs(itemsMap) do
        if type(id) == "number" and type(qty) == "number" and qty > 0 then
            destRec.incomingMail[id] = (destRec.incomingMail[id] or 0) + qty
        end
    end
    NotifyWarehouseChanged()
    return true
end

function Inventory:OnMailSendSuccess()
    if not pendingAltMailPacket then
        return
    end
    local pkt = pendingAltMailPacket
    pendingAltMailPacket = nil
    self:StageAltItemMail(pkt.destKey, pkt.items)
end

function Inventory:OnMailSendFailed()
    pendingAltMailPacket = nil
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
        return 0, 0, 0, 0, includeBreakdown and {} or nil, 0
    end
    local totalBags, totalBank, totalAH, totalMail = 0, 0, 0, 0
    local byChar = includeBreakdown and {} or nil
    for charKey, rec in pairs(invMap) do
        local normalB = (rec.bags and rec.bags[itemID]) or 0
        local reagB = (rec.reagentBag and rec.reagentBag[itemID]) or 0
        local b = normalB + reagB
        local k = (rec.bank and rec.bank[itemID]) or 0
        local a = (rec.auctions and rec.auctions[itemID]) or 0
        local m = ((rec.mail and rec.mail[itemID]) or 0) + ((rec.incomingMail and rec.incomingMail[itemID]) or 0)
        local sum = b + k + a + m
        if sum > 0 then
            totalBags = totalBags + b
            totalBank = totalBank + k
            totalAH = totalAH + a
            totalMail = totalMail + m
            if byChar then
                byChar[#byChar + 1] = {
                    charKey = charKey,
                    bags = normalB,
                    reagentBag = reagB,
                    bank = k,
                    ah = a,
                    mail = m,
                    total = sum,
                }
            end
        end
    end
    if byChar and #byChar > 1 then
        table.sort(byChar, function(x, y) return x.total > y.total end)
    end
    return (totalBags + totalBank + totalAH + totalMail), totalBags, totalBank, totalAH, byChar, totalMail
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

-- Craftable inventory on the current character only (bags + reagentBag + bank, excluding active AH listings)
function Inventory:GetCharCraftableCount(itemID)
    if not itemID then
        return 0
    end
    local realmDB = WGH.Database:GetRealmDB()
    local charKey = WGH.Compat.GetCharacterKey()
    local rec = realmDB and realmDB.inventory and realmDB.inventory[charKey]
    if rec then
        return ((rec.bags and rec.bags[itemID]) or 0)
            + ((rec.reagentBag and rec.reagentBag[itemID]) or 0)
            + ((rec.bank and rec.bank[itemID]) or 0)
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
    local total, bags, bank, ah, _, mail = self:AggregateItem(realmDB.inventory, itemID)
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
    if mail and mail > 0 then
        detail = detail and (detail .. ", " .. mail .. " mail") or (mail .. " mail")
    end
    return string.format("|cffffffff%d|r |cffaaaaaa(%s)|r", total, detail or "")
end
