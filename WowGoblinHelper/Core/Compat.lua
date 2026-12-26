local _, ns = ...
local WGH = ns.WGH

local Compat = {}
WGH.Compat = Compat

local rawIsSecretValue = issecretvalue

function Compat.IsSecretValue(val)
    return (rawIsSecretValue and rawIsSecretValue(val)) and true or false
end

function Compat.GetRealmFactionKey()
    local realm = (GetRealmName and GetRealmName()) or "UnknownRealm"
    local faction = (UnitFactionGroup and UnitFactionGroup("player")) or "Neutral"
    return realm .. "-" .. faction
end

function Compat.GetRealmOnlyKey()
    return (GetRealmName and GetRealmName()) or "UnknownRealm"
end

local NEUTRAL_AH_ZONES = {
    ["booty bay"] = true,
    ["the salty sailor tavern"] = true,
    ["gadgetzan"] = true,
    ["everlook"] = true,
    ["ratchet"] = true,
    ["mudsprocket"] = true,
    ["stranglethorn vale"] = true,
    ["the cape of stranglethorn"] = true,
    ["cape of stranglethorn"] = true,
    ["northern stranglethorn"] = true,
    ["tanaris"] = true,
    ["winterspring"] = true,
    ["the barrens"] = true,
    ["northern barrens"] = true,
    ["southern barrens"] = true,
    ["dustwallow marsh"] = true,
}

function Compat.IsAtNeutralAH()
    -- If an explicit Alliance or Horde NPC auctioneer is open, it is guaranteed to be a Faction AH
    if UnitExists and UnitExists("npc") and UnitFactionGroup then
        local npcFaction = UnitFactionGroup("npc")
        if npcFaction == "Alliance" or npcFaction == "Horde" then
            return false
        end
    end
    -- Native deposit rate check (5 on Faction AH vs 25 on Neutral AH when available)
    if GetAuctionHouseDepositRate then
        local ok, rate = pcall(GetAuctionHouseDepositRate)
        if ok and type(rate) == "number" and not (issecretvalue and issecretvalue(rate)) and rate > 0 then
            return rate > 10
        end
    end
    if GetSubZoneText then
        local sub = string.lower(GetSubZoneText() or "")
        if NEUTRAL_AH_ZONES[sub] then
            return true
        end
    end
    if GetZoneText then
        local zone = string.lower(GetZoneText() or "")
        if NEUTRAL_AH_ZONES[zone] then
            return true
        end
    end
    return false
end

function Compat.GetCharacterKey()
    -- UnitGUID("player") is globally unique per character (handles WoW: Forever characters with same first name + different surnames)
    if UnitGUID then
        local guid = UnitGUID("player")
        if guid and guid ~= "" then
            return guid
        end
    end
    local name = (UnitName and UnitName("player")) or "Unknown"
    local realm = (GetRealmName and GetRealmName()) or "UnknownRealm"
    return name .. "-" .. realm
end

function Compat.GetCharacterDisplayName()
    local fullName = Compat.GetCharacterNames()
    if not fullName or fullName == "" then
        fullName = "Unknown"
    end
    local realm = (GetRealmName and GetRealmName()) or ""
    if realm ~= "" then
        return fullName .. " (" .. realm .. ")"
    end
    return fullName
end

-- Pure normalizer extracting canonical mail fullName ("Roxors Banker" / "Roxors Boxors") and firstName ("Roxors"),
-- stripping Classic PvP rank prefixes ("Master Sergeant ") and active title prefixes/suffixes (", Champion").
function Compat.NormalizeCharacterNames(rawShortName, rawPVPName, pvpRankTitle, activeTitleStr)
    local firstName = (type(rawShortName) == "string" and rawShortName:match("^%s*(.-)%s*$")) or ""
    if firstName == "Unknown" then
        firstName = ""
    end
    local full = (type(rawPVPName) == "string" and rawPVPName:match("^%s*(.-)%s*$")) or ""
    if full == "" or full == "Unknown" then
        return firstName, firstName
    end

    -- 1. Strip active 16001/Retail title prefix or suffix when present (e.g. "Master Sergeant " or " the Patient")
    if type(activeTitleStr) == "string" and activeTitleStr ~= "" and not activeTitleStr:find("%%") then
        local cleanTitle = activeTitleStr:match("^%s*,?%s*(.-)%s*$") or ""
        if cleanTitle ~= "" and string.lower(cleanTitle) ~= string.lower(firstName) then
            local tLen = #cleanTitle
            if #full > (tLen + 1) and string.lower(full:sub(1, tLen + 1)) == (string.lower(cleanTitle) .. " ") then
                local candidate = full:sub(tLen + 2):match("^%s*(.-)%s*$")
                if firstName == "" or string.lower(candidate:sub(1, #firstName)) == string.lower(firstName) then
                    full = candidate
                end
            elseif #full > (tLen + 1) and string.lower(full:sub(-tLen - 1)) == (" " .. string.lower(cleanTitle)) then
                local candidate = full:sub(1, #full - tLen - 1):gsub(",%s*$", ""):match("^%s*(.-)%s*$")
                if candidate ~= "" then
                    full = candidate
                end
            end
        end
    end

    -- 2. Strip Classic PvP rank prefix (e.g. "Master Sergeant Roxors Boxors" -> "Roxors Boxors")
    if type(pvpRankTitle) == "string" and pvpRankTitle ~= "" then
        local cleanRank = pvpRankTitle:match("^%s*(.-)%s*$") or ""
        local rLen = #cleanRank
        if rLen > 0 and #full > (rLen + 1) and string.lower(full:sub(1, rLen + 1)) == (string.lower(cleanRank) .. " ") then
            full = full:sub(rLen + 2):match("^%s*(.-)%s*$")
        end
    end

    -- 3. Strip any comma suffix title (character names & Forever surnames never contain commas)
    full = full:gsub(",.*$", ""):match("^%s*(.-)%s*$")

    -- 4. If an unrecognized prefix title still precedes firstName, slice cleanly from the firstName boundary
    if firstName ~= "" and #full > #firstName then
        local lowerFull = string.lower(full)
        local lowerFirst = string.lower(firstName)
        if lowerFull:sub(1, #lowerFirst) ~= lowerFirst then
            local _, endIdx = lowerFull:find(" " .. lowerFirst, 1, true)
            if endIdx then
                local startPos = endIdx - #lowerFirst + 1
                local nextCh = lowerFull:sub(endIdx + 1, endIdx + 1)
                if nextCh == "" or nextCh == " " then
                    full = full:sub(startPos):match("^%s*(.-)%s*$")
                end
            end
        end
    end

    if full == "" then
        full = firstName
    end
    if firstName == "" then
        firstName = full
    end
    return full, firstName
end

function Compat.GetCharacterNames()
    local shortName = (UnitName and UnitName("player")) or ""
    local pvpName = (UnitPVPName and UnitPVPName("player")) or ""
    local pvpRankTitle = nil
    if UnitPVPRank and GetPVPRankInfo then
        local okR, rank = pcall(UnitPVPRank, "player")
        if okR and type(rank) == "number" and rank > 0 then
            local okI, rName = pcall(GetPVPRankInfo, rank)
            if okI and type(rName) == "string" then
                pvpRankTitle = rName
            end
        end
    end
    local activeTitleStr = nil
    if GetCurrentTitle and GetTitleName then
        local okC, titleId = pcall(GetCurrentTitle)
        if okC and type(titleId) == "number" and titleId > 0 then
            local okN, tStr = pcall(GetTitleName, titleId)
            if okN and type(tStr) == "string" then
                activeTitleStr = tStr
            end
        end
    end
    return Compat.NormalizeCharacterNames(shortName, pvpName, pvpRankTitle, activeTitleStr)
end

function Compat.GetItemInfo(item)
    if C_Item and C_Item.GetItemInfo then
        return C_Item.GetItemInfo(item)
    elseif GetItemInfo then
        return GetItemInfo(item)
    end
    return nil
end

function Compat.IsItemCached(itemID)
    if not itemID then
        return false
    end
    if C_Item and C_Item.IsItemDataCachedByID then
        return C_Item.IsItemDataCachedByID(itemID)
    end
    return true
end

-- Returns GetItemInfo ONLY if already in the client cache (never floods server item queries)
function Compat.GetItemInfoCached(itemID)
    if not Compat.IsItemCached(itemID) then
        return nil
    end
    return Compat.GetItemInfo(itemID)
end

-- Non-blocking async request to warm a single itemID into WoW's client item cache
function Compat.RequestLoadItemData(itemID)
    if not itemID then
        return
    end
    if C_Item and C_Item.RequestLoadItemDataByID then
        C_Item.RequestLoadItemDataByID(itemID)
    elseif GetItemInfo then
        GetItemInfo(itemID)
    end
end

-- Client-local DBC lookup (instant, never queries server or evicts item cache); returns classID, subClassID
function Compat.GetItemClassIDInstant(item)
    if not item then
        return nil, nil
    end
    if C_Item and C_Item.GetItemInfoInstant then
        local _, _, _, _, _, classID, subClassID = C_Item.GetItemInfoInstant(item)
        return classID, subClassID
    elseif GetItemInfoInstant then
        local _, _, _, _, _, classID, subClassID = GetItemInfoInstant(item)
        return classID, subClassID
    end
    return nil, nil
end

-- Client-local DBC lookup returning icon, classID, subClassID synchronously for 100% of items
function Compat.GetItemInstantMeta(item)
    if not item then
        return nil, nil, nil
    end
    if C_Item and C_Item.GetItemInfoInstant then
        local _, _, _, _, icon, classID, subClassID = C_Item.GetItemInfoInstant(item)
        return icon, classID, subClassID
    elseif GetItemInfoInstant then
        local _, _, _, _, icon, classID, subClassID = GetItemInfoInstant(item)
        return icon, classID, subClassID
    end
    return nil, nil, nil
end

-- Pure classification helper given classID, optional cached maxStack, and optional subClassID
function Compat.IsItemCommodity(classID, maxStack, subClassID)
    -- Weapons (2), Armor (4), Containers (1), Recipes/Books (9), Quivers (11), BattlePets (17), Companion Pets (15:2) & Mounts (15:5) are never commodities
    if classID == 1 or classID == 2 or classID == 4 or classID == 9 or classID == 11 or classID == 17 then
        return false
    end
    if classID == 15 and (subClassID == 2 or subClassID == 5) then
        return false
    end
    if maxStack ~= nil then
        return maxStack > 1
    end
    -- Consumables (0), Reagents (5), Projectiles (6), Trade Goods (7), and Item Enhancements (8) are stackable commodities unless maxStack == 1
    if classID == 0 or classID == 5 or classID == 6 or classID == 7 or classID == 8 then
        return true
    end
    return nil
end

-- Returns true if the item is a stackable AH commodity (which cannot have bids on Blizzard's modern AH),
-- false if it is a single non-commodity item (gear, weapon, bag, recipe, pet, rod, etc.), or nil if item info isn't cached yet.
function Compat.IsItemCommodityCached(itemID)
    if not itemID then
        return nil
    end
    local classID, subClassID = Compat.GetItemClassIDInstant(itemID)
    local _, _, _, _, _, _, _, maxStack = Compat.GetItemInfoCached(itemID)
    return Compat.IsItemCommodity(classID, maxStack, subClassID)
end

function Compat.IsAHThrottleReady()
    if C_AuctionHouse and C_AuctionHouse.IsThrottledMessageSystemReady then
        return C_AuctionHouse.IsThrottledMessageSystemReady()
    end
    return true
end

function Compat.GetDetailedItemLevelInfo(item)
    if C_Item and C_Item.GetDetailedItemLevelInfo then
        return C_Item.GetDetailedItemLevelInfo(item)
    elseif GetDetailedItemLevelInfo then
        return GetDetailedItemLevelInfo(item)
    end
    local _, _, _, iLvl = Compat.GetItemInfo(item)
    return iLvl
end

function Compat.RegisterItemTooltipCallback(callback)
    if TooltipDataProcessor and Enum and Enum.TooltipDataType and Enum.TooltipDataType.Item then
        TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tooltip, data)
            if not tooltip or (tooltip.IsForbidden and tooltip:IsForbidden()) then
                return
            end
            -- Strictly limit to top-level user item tooltips (never touch EmbeddedItemTooltip or internal scan frames!)
            local isAllowed = (GameTooltip and tooltip == GameTooltip)
                or (ItemRefTooltip and tooltip == ItemRefTooltip)
                or (ShoppingTooltip1 and tooltip == ShoppingTooltip1)
                or (ShoppingTooltip2 and tooltip == ShoppingTooltip2)
            if not isAllowed then
                return
            end

            local rawID = data and data.id
            if issecretvalue and issecretvalue(rawID) then
                return
            end
            local itemID = type(rawID) == "number" and rawID or nil

            local itemGUID = nil
            local rawGUID = data and data.guid
            if not (issecretvalue and issecretvalue(rawGUID)) and type(rawGUID) == "string" then
                itemGUID = rawGUID
            end

            local itemLink = nil
            local rawHyperlink = data and data.hyperlink
            if not (issecretvalue and issecretvalue(rawHyperlink)) and type(rawHyperlink) == "string" then
                if not itemID or WGH.Utils.GetItemIDFromLink(rawHyperlink) == itemID then
                    itemLink = rawHyperlink
                end
            end
            if not itemLink and itemGUID and C_Item and C_Item.GetItemLinkByGUID then
                local ok, gLink = pcall(C_Item.GetItemLinkByGUID, itemGUID)
                if ok and not (issecretvalue and issecretvalue(gLink)) and type(gLink) == "string" then
                    if not itemID or WGH.Utils.GetItemIDFromLink(gLink) == itemID then
                        itemLink = gLink
                    end
                end
            end
            -- Never invoke Lua GameTooltipDataMixin:GetItem() on GUID-backed bag/equipped items or during combat lockdown!
            if not itemLink and not itemGUID and not (InCombatLockdown and InCombatLockdown()) and tooltip.GetItem then
                local ok, _, link = pcall(tooltip.GetItem, tooltip)
                -- On Recipe tooltips (e.g. Plans: Lionheart Helm), tooltip:GetItem() returns the embedded crafted item's link
                -- instead of the recipe! Only use link if its itemID matches data.id.
                if ok and not (issecretvalue and issecretvalue(link)) and type(link) == "string" then
                    if not itemID or WGH.Utils.GetItemIDFromLink(link) == itemID then
                        itemLink = link
                    end
                end
            end
            if not itemID and itemLink then
                itemID = WGH.Utils.GetItemIDFromLink(itemLink)
            end
            if itemID then
                callback(tooltip, itemID, itemLink, itemGUID)
            end
        end)
        return true
    end

    -- Fallback for legacy tooltip hooks
    local function hookTooltip(tt)
        if tt and tt.HookScript then
            tt:HookScript("OnTooltipSetItem", function(self)
                if self.IsForbidden and self:IsForbidden() then
                    return
                end
                local _, itemLink = self:GetItem()
                local itemID = WGH.Utils.GetItemIDFromLink(itemLink)
                if itemID then
                    callback(self, itemID, itemLink, nil)
                end
            end)
        end
    end

    hookTooltip(GameTooltip)
    hookTooltip(ItemRefTooltip)
    return true
end

function Compat.OpenOptionsCategory(categoryID, panelFrame)
    if Settings and Settings.OpenToCategory and categoryID then
        Settings.OpenToCategory(categoryID)
    elseif InterfaceOptionsFrame_OpenToCategory and panelFrame then
        InterfaceOptionsFrame_OpenToCategory(panelFrame)
        InterfaceOptionsFrame_OpenToCategory(panelFrame)
    end
end

function Compat.After(delay, fn)
    if C_Timer and C_Timer.After then
        C_Timer.After(delay, fn)
    else
        fn()
    end
end

function Compat.GetContainerNumSlots(bagID)
    if C_Container and C_Container.GetContainerNumSlots then
        return C_Container.GetContainerNumSlots(bagID) or 0
    elseif GetContainerNumSlots then
        return GetContainerNumSlots(bagID) or 0
    end
    return 0
end

-- Returns: itemID, stackCount, itemLink, isLocked, isBound, iconFileID
function Compat.GetContainerItemMinimal(bagID, slot)
    if C_Container and C_Container.GetContainerItemInfo then
        local info = C_Container.GetContainerItemInfo(bagID, slot)
        if not info then
            return nil
        end
        return info.itemID, info.stackCount or 1, info.hyperlink, info.isLocked, info.isBound, info.iconFileID
    elseif GetContainerItemInfo then
        local icon, count, locked, _, _, _, link, _, _, itemID = GetContainerItemInfo(bagID, slot)
        if not itemID then
            return nil
        end
        return itemID, count or 1, link, locked, false, icon
    end
    return nil
end

-- Normalizes Modern/16001 (name, itemID, textureFileID, count, quality) and Legacy (name, texture, count, quality)
local function ParseMailAttachmentTuple(link, a1, a2, a3, a4)
    local linkID = WGH.Utils.GetItemIDFromLink(link)
    if not a1 then
        return nil, linkID, 0
    end
    if type(a4) == "number" and type(a2) == "number" and (linkID == nil or a2 == linkID) and a4 >= 0 and a4 <= 5000 then
        return a1, linkID or a2, a4
    end
    local count = (type(a3) == "number" and a3 >= 0 and a3 <= 5000) and a3 or 1
    return a1, linkID, count
end

function Compat.GetInboxAttachmentInfo(mailIdx, attachIdx)
    if not GetInboxItem then
        return nil, nil, 0
    end
    attachIdx = attachIdx or 1
    local link = GetInboxItemLink and GetInboxItemLink(mailIdx, attachIdx) or nil
    return ParseMailAttachmentTuple(link, GetInboxItem(mailIdx, attachIdx))
end

function Compat.GetSendMailAttachmentInfo(slot)
    if not GetSendMailItem then
        return nil, nil, 0
    end
    local link = GetSendMailItemLink and GetSendMailItemLink(slot) or nil
    return ParseMailAttachmentTuple(link, GetSendMailItem(slot))
end

-- Scans outgoing SendMail attachment slots (1..ATTACHMENTS_MAX_SEND), returning occupied slot count
-- and optionally populating `outItemsMap[itemID] = totalCount`.
function Compat.ScanSendMailAttachments(outItemsMap)
    if outItemsMap then
        WGH.Utils.Wipe(outItemsMap)
    end
    if not GetSendMailItem then
        return 0
    end
    local maxAttach = ATTACHMENTS_MAX_SEND or 12
    local occupiedSlots = 0
    for slot = 1, maxAttach do
        if outItemsMap then
            local name, itemID, count = Compat.GetSendMailAttachmentInfo(slot)
            if name and name ~= "" then
                occupiedSlots = occupiedSlots + 1
            end
            if itemID and count and count > 0 then
                outItemsMap[itemID] = (outItemsMap[itemID] or 0) + count
            end
        else
            local name = GetSendMailItem(slot)
            if name and name ~= "" then
                occupiedSlots = occupiedSlots + 1
            end
        end
    end
    return occupiedSlots
end

-- Estimate AH deposit in copper for Classic/Forever durations (1=2h, 2=8h, 3=24h)
function Compat.EstimateDeposit(vendorPrice, duration, stackCount)
    vendorPrice = vendorPrice or 0
    stackCount = stackCount or 1
    duration = duration or 1
    local mult = 0.05
    if duration == 2 then
        mult = 0.15
    elseif duration == 3 then
        mult = 0.30
    end
    local dep = math.floor(vendorPrice * stackCount * mult)
    if dep < 1 and vendorPrice > 0 then
        dep = 1 -- WoW: Forever (16001) modern AH minimum deposit is 1c, not Classic 1.12's 1s!
    end
    return dep
end

function Compat.GetItemCount(itemID, includeBank)
    if not itemID then
        return 0
    end
    if C_Item and C_Item.GetItemCount then
        return C_Item.GetItemCount(itemID, includeBank) or 0
    elseif GetItemCount then
        return GetItemCount(itemID, includeBank) or 0
    end
    return 0
end
