local _, ns = ...
local WGH = ns.WGH
local Compat = WGH.Compat

--------------------------------------------------------------------------------
-- CONTAINER ID RESOLVERS (Modern Client 16001 + Classic Fallback)
--------------------------------------------------------------------------------
local cachedPlayerBagIDs = nil
local cachedBankContainerIDs = nil

-- Pure container-index resolver supporting both modern client 16001 (`ReagentBag = 5`, `BankBag_1..7 = 6..12`,
-- optional `CharacterBankTab_1..6` / `Reagentbank`) and legacy Classic (`0..4` bags, `-1` + `5..11` bank).
-- Strictly guarantees zero overlap between carried player bags and bank containers!
function Compat.BuildContainerIDLists(bagIndexEnum)
    local bi = type(bagIndexEnum) == "table" and bagIndexEnum or nil
    local playerIDs = {}
    local playerSeen = {}
    local function addPlayer(id)
        if type(id) == "number" and not playerSeen[id] then
            playerSeen[id] = true
            playerIDs[#playerIDs + 1] = id
        end
    end

    if bi then
        addPlayer(bi.Backpack ~= nil and bi.Backpack or 0)
        for i = 1, 4 do
            addPlayer(bi["Bag_" .. i] ~= nil and bi["Bag_" .. i] or i)
        end
        if type(bi.ReagentBag) == "number" then
            addPlayer(bi.ReagentBag)
        end
    else
        for id = 0, 4 do
            addPlayer(id)
        end
    end

    local bankIDs = {}
    local bankSeen = {}
    local function addBank(id)
        if type(id) == "number" and not playerSeen[id] and not bankSeen[id] then
            bankSeen[id] = true
            bankIDs[#bankIDs + 1] = id
        end
    end

    if bi then
        addBank(bi.Bank ~= nil and bi.Bank or -1)
        if type(bi.Reagentbank) == "number" then
            addBank(bi.Reagentbank)
        elseif type(bi.ReagentBank) == "number" then
            addBank(bi.ReagentBank)
        end
        local hasExplicitBankBags = false
        for i = 1, 7 do
            local bId = bi["BankBag_" .. i] or bi["Bankbag_" .. i]
            if type(bId) == "number" then
                hasExplicitBankBags = true
                addBank(bId)
            end
        end
        if not hasExplicitBankBags then
            local startBag = (type(bi.ReagentBag) == "number") and (bi.ReagentBag + 1) or 5
            for id = startBag, startBag + 6 do
                addBank(id)
            end
        end
        for i = 1, 6 do
            local tabId = bi["CharacterBankTab_" .. i]
            if type(tabId) == "number" then
                addBank(tabId)
            end
        end
    else
        addBank(-1)
        for id = 5, 11 do
            addBank(id)
        end
    end

    return playerIDs, bankIDs
end

function Compat.GetPlayerBagIDs()
    if not cachedPlayerBagIDs then
        cachedPlayerBagIDs, cachedBankContainerIDs = Compat.BuildContainerIDLists(Enum and Enum.BagIndex)
    end
    return cachedPlayerBagIDs
end

function Compat.GetBankContainerIDs()
    if not cachedBankContainerIDs then
        cachedPlayerBagIDs, cachedBankContainerIDs = Compat.BuildContainerIDLists(Enum and Enum.BagIndex)
    end
    return cachedBankContainerIDs
end

function Compat.IsReagentBagID(bagID, bagIndexEnum)
    if type(bagID) ~= "number" then
        return false
    end
    local bi = type(bagIndexEnum) == "table" and bagIndexEnum or (Enum and Enum.BagIndex) or nil
    return (bi and type(bi.ReagentBag) == "number" and bagID == bi.ReagentBag) or false
end

-- Returns: freeSlots (number), bagFamily (0 = general-purpose bag; non-zero = Herb/Soul/Enchanting/Ammo/Reagent specialty bag)
function Compat.GetContainerFreeSlotsAndFamily(bagID)
    if Compat.IsReagentBagID(bagID) then
        return 0, -1
    end
    if C_Container and C_Container.GetContainerNumFreeSlots then
        local free, family = C_Container.GetContainerNumFreeSlots(bagID)
        return free or 0, family or 0
    elseif GetContainerNumFreeSlots then
        local free, family = GetContainerNumFreeSlots(bagID)
        return free or 0, family or 0
    end
    return 0, 0
end

-- Returns: itemID, stackCount, itemLink, isLocked, isBound, hasNoValue, quality
function Compat.GetContainerSlotDetails(bagID, slot)
    if C_Container and C_Container.GetContainerItemInfo then
        local info = C_Container.GetContainerItemInfo(bagID, slot)
        if not info or not info.itemID then
            return nil
        end
        return info.itemID, info.stackCount or 1, info.hyperlink, info.isLocked == true, info.isBound == true, info.hasNoValue == true, info.quality
    elseif GetContainerItemInfo then
        local _, count, locked, quality, _, _, link, _, noValue, itemID = GetContainerItemInfo(bagID, slot)
        if not itemID then
            return nil
        end
        return itemID, count or 1, link, locked == true, false, noValue == true, quality
    end
    return nil
end

function Compat.BuildEquipmentSetItemMap(outMap)
    local map = WGH.Utils.Wipe(outMap or {})
    if C_EquipmentSet and C_EquipmentSet.GetEquipmentSetIDs and C_EquipmentSet.GetItemIDs then
        local okSets, setIDs = pcall(C_EquipmentSet.GetEquipmentSetIDs)
        if okSets and type(setIDs) == "table" then
            for _, setID in ipairs(setIDs) do
                local okItems, itemMap = pcall(C_EquipmentSet.GetItemIDs, setID)
                if okItems and type(itemMap) == "table" then
                    for _, id in pairs(itemMap) do
                        if type(id) == "number" and id > 0 then
                            map[id] = true
                        end
                    end
                end
            end
        end
    end
    return map
end

function Compat.IsContainerSlotInEquipmentSet(bagID, slot, itemID, equipSetMap)
    if itemID and equipSetMap and equipSetMap[itemID] then
        return true
    end
    if C_Container and C_Container.GetContainerItemEquipmentSetInfo then
        local ok, inSet = pcall(C_Container.GetContainerItemEquipmentSetInfo, bagID, slot)
        if ok and not (issecretvalue and issecretvalue(inSet)) and inSet == true then
            return true
        end
    end
    return false
end

function Compat.HasItemOnUseSpell(itemID)
    if not itemID then
        return false
    end
    local fn = (C_Item and C_Item.GetItemSpell) or GetItemSpell
    if not fn then
        return false
    end
    local ok, spellName, spellID = pcall(fn, itemID)
    if not ok then
        return false
    end
    if issecretvalue and (issecretvalue(spellName) or issecretvalue(spellID)) then
        return false
    end
    return spellName ~= nil or spellID ~= nil
end

--------------------------------------------------------------------------------
-- WOW: FOREVER LEGACY TREE PERKS — "BARTERING" (0/2) & "MASTER CHEF" (0/5)
--------------------------------------------------------------------------------
local function ScanTraitTreeForPerk(configID, treeID, targetName, maxRank)
    if not (C_Traits and C_Traits.GetTreeNodes and C_Traits.GetNodeInfo and configID and treeID) then
        return nil
    end
    local okNodes, nodeIDs = pcall(C_Traits.GetTreeNodes, treeID)
    if not okNodes or type(nodeIDs) ~= "table" then
        return nil
    end
    for _, nodeID in ipairs(nodeIDs) do
        local okNode, nodeInfo = pcall(C_Traits.GetNodeInfo, configID, nodeID)
        if okNode and nodeInfo then
            local entryList = nodeInfo.entryIDs
            local activeEntryID = nodeInfo.activeEntry and nodeInfo.activeEntry.entryID
            local checkID = activeEntryID or (entryList and entryList[1])
            if checkID and C_Traits.GetEntryInfo and C_Traits.GetDefinitionInfo then
                local okE, entryInfo = pcall(C_Traits.GetEntryInfo, configID, checkID)
                local defID = okE and entryInfo and entryInfo.definitionID
                if defID then
                    local okD, defInfo = pcall(C_Traits.GetDefinitionInfo, defID)
                    if okD and defInfo then
                        local name = defInfo.overrideName
                        if (not name or name == "") and defInfo.spellID then
                            if C_Spell and C_Spell.GetSpellName then
                                name = C_Spell.GetSpellName(defInfo.spellID)
                            elseif GetSpellInfo then
                                name = GetSpellInfo(defInfo.spellID)
                            end
                        end
                        if name == targetName then
                            local rank = tonumber(nodeInfo.activeRank or nodeInfo.ranksPurchased or 0) or 0
                            return math.max(0, math.min(maxRank, rank))
                        end
                    end
                end
            end
        end
    end
    return nil
end

local function DetectLegacyPerkRank(targetName, pctStep, maxRank)
    -- 1. Inspect C_Traits configurations (covers Trait-backed Legacy Trees & Profession Trees)
    if C_Traits and C_Traits.GetConfigInfo then
        local candidateConfigs = {}
        local seenCfg = {}
        local function addCfg(id)
            if type(id) == "number" and id > 0 and not seenCfg[id] then
                seenCfg[id] = true
                candidateConfigs[#candidateConfigs + 1] = id
            end
        end
        if C_ClassTalents and C_ClassTalents.GetActiveConfigID then
            local ok, activeID = pcall(C_ClassTalents.GetActiveConfigID)
            if ok then addCfg(activeID) end
        end
        if C_Traits.GetConfigsByType then
            for cfgType = 0, 10 do
                local ok, list = pcall(C_Traits.GetConfigsByType, cfgType)
                if ok and type(list) == "table" then
                    for _, id in ipairs(list) do addCfg(id) end
                end
            end
        end
        for _, cfgID in ipairs(candidateConfigs) do
            local okInfo, cfgInfo = pcall(C_Traits.GetConfigInfo, cfgID)
            if okInfo and cfgInfo and type(cfgInfo.treeIDs) == "table" then
                for _, treeID in ipairs(cfgInfo.treeIDs) do
                    local r = ScanTraitTreeForPerk(cfgID, treeID, targetName, maxRank)
                    if r ~= nil then
                        return r
                    end
                end
            end
        end
    end

    -- 2. Inspect player passive helpful auras if Forever applies Legacy Tree perks as passive auras
    if C_UnitAuras and C_UnitAuras.GetAuraDataByIndex then
        for idx = 1, 60 do
            local okA, aura = pcall(C_UnitAuras.GetAuraDataByIndex, "player", idx, "HELPFUL")
            if not okA or not aura then
                break
            end
            local aName = aura.name
            if not (issecretvalue and issecretvalue(aName)) and type(aName) == "string" and aName == targetName then
                local apps = aura.applications
                if not (issecretvalue and issecretvalue(apps)) and type(apps) == "number" and apps > 1 then
                    return math.max(1, math.min(maxRank, math.floor(apps)))
                end
                local pts = aura.points
                local p1 = (not (issecretvalue and issecretvalue(pts)) and type(pts) == "table") and pts[1] or nil
                local pct = (not (issecretvalue and issecretvalue(p1)) and type(p1) == "number") and math.abs(p1) or nil
                if pct and pctStep and pctStep > 0 and pct >= pctStep then
                    return math.max(1, math.min(maxRank, math.floor((pct / pctStep) + 0.5)))
                end
                return 1
            end
        end
    end

    return nil
end

-- Detects points actively spent in WoW: Forever's "Bartering" Legacy Tree perk (strictly 0 if 0/2 points spent!)
function Compat.DetectBarteringRank()
    local foundRank = DetectLegacyPerkRank("Bartering", 5, 2)
    if foundRank ~= nil and WGH.db then
        WGH.db.detectedBarteringRank = foundRank
    end
    return (WGH.db and WGH.db.detectedBarteringRank) or 0
end

function Compat.GetDetectedBarteringRank()
    return (WGH.db and WGH.db.detectedBarteringRank) or 0
end

function Compat.GetBarteringRank()
    local s = WGH.Database and WGH.Database:GetSettings()
    local mode = s and s.legacyBarteringMode
    if type(mode) == "number" then
        return math.max(0, math.min(2, math.floor(mode)))
    end
    return Compat.GetDetectedBarteringRank()
end

function Compat.GetBarteringMultiplier()
    local rank = Compat.GetBarteringRank()
    if rank == 2 then
        return 0.90
    elseif rank == 1 then
        return 0.95
    end
    return 1.00
end

-- Detects points actively spent in WoW: Forever's "Master Chef" Legacy Tree perk (Rank 0..5: +10%..+50% extra Cooking output)
function Compat.DetectMasterChefRank()
    local foundRank = DetectLegacyPerkRank("Master Chef", 10, 5)
    if foundRank ~= nil and WGH.db then
        WGH.db.detectedMasterChefByChar = WGH.db.detectedMasterChefByChar or {}
        local charKey = Compat.GetCharacterKey() or "default"
        WGH.db.detectedMasterChefByChar[charKey] = foundRank
        WGH.db.detectedMasterChefRank = foundRank
    end
    return Compat.GetDetectedMasterChefRank()
end

function Compat.GetDetectedMasterChefRank()
    if WGH.db then
        local byChar = WGH.db.detectedMasterChefByChar
        local charKey = Compat.GetCharacterKey() or "default"
        if type(byChar) == "table" and type(byChar[charKey]) == "number" then
            return math.max(0, math.min(5, math.floor(byChar[charKey])))
        end
        if type(WGH.db.detectedMasterChefRank) == "number" then
            return math.max(0, math.min(5, math.floor(WGH.db.detectedMasterChefRank)))
        end
    end
    return 0
end

function Compat.GetMasterChefRank()
    local s = WGH.Database and WGH.Database:GetSettings()
    local mode = s and s.legacyMasterChefMode
    if type(mode) == "number" then
        return math.max(0, math.min(5, math.floor(mode)))
    end
    return Compat.GetDetectedMasterChefRank()
end

-- Effective Master Chef rank for Cooking calculations: strictly 0 when Cooking is NOT learned on this character!
function Compat.GetEffectiveMasterChefRank()
    if not Compat.PlayerHasCooking() then
        return 0
    end
    return Compat.GetMasterChefRank()
end

function Compat.GetMasterChefMultiplier()
    local rank = Compat.GetEffectiveMasterChefRank()
    if rank <= 0 then
        return 1.00
    end
    return 1.00 + (rank * 0.10)
end

--------------------------------------------------------------------------------
-- MERCHANT / VENDOR API WRAPPERS (Modern C_MerchantFrame + Classic Fallback)
--------------------------------------------------------------------------------
function Compat.GetMerchantNumItems()
    if C_MerchantFrame and C_MerchantFrame.GetNumItems then
        return C_MerchantFrame.GetNumItems() or 0
    end
    if GetMerchantNumItems then
        return GetMerchantNumItems() or 0
    end
    return 0
end

function Compat.GetMerchantItemMinimal(index)
    if type(index) ~= "number" or index < 1 then
        return nil
    end

    local link = GetMerchantItemLink and GetMerchantItemLink(index) or nil
    local itemID = (GetMerchantItemID and GetMerchantItemID(index)) or WGH.Utils.GetItemIDFromLink(link)

    local name, price, bundleQty, numAvailable, hasExtendedCost
    if C_MerchantFrame and C_MerchantFrame.GetItemInfo then
        local info = C_MerchantFrame.GetItemInfo(index)
        if not info then
            return nil
        end
        name = info.name
        price = info.price or 0
        bundleQty = (info.stackCount and info.stackCount > 0) and info.stackCount or 1
        numAvailable = (info.numAvailable ~= nil) and info.numAvailable or -1
        hasExtendedCost = (info.hasExtendedCost == true)
    elseif GetMerchantItemInfo then
        local n, _, p, qty, avail, _, a7, a8 = GetMerchantItemInfo(index)
        if not n and not link then
            return nil
        end
        name = n
        price = p or 0
        bundleQty = (qty and qty > 0) and qty or 1
        numAvailable = (avail ~= nil) and avail or -1
        if a8 ~= nil then
            hasExtendedCost = (a8 == true or a8 == 1)
        else
            hasExtendedCost = (a7 == true or a7 == 1)
        end
    else
        return nil
    end

    if not hasExtendedCost and GetMerchantItemCostInfo then
        local altCostCount = GetMerchantItemCostInfo(index)
        if type(altCostCount) == "number" and altCostCount > 0 then
            hasExtendedCost = true
        end
    end

    if not itemID then
        return nil
    end

    local maxStack = (GetMerchantItemMaxStack and GetMerchantItemMaxStack(index)) or nil
    if not maxStack or maxStack <= 0 then
        local _, _, _, _, _, _, _, infoStack = Compat.GetItemInfo(itemID)
        maxStack = (infoStack and infoStack > 0) and infoStack or 20
    end

    return {
        index = index,
        itemID = itemID,
        name = name,
        itemLink = link,
        price = price,
        bundleQty = bundleQty,
        numAvailable = numAvailable,
        hasExtendedCost = hasExtendedCost,
        maxStack = maxStack,
    }
end

-- Buys at least `neededUnits` from merchant slot `index`.
-- Multi-unit vendor bundles (e.g. 5x Crystal Vial) call BuyMerchantItem(index) once per batch for universal client safety;
-- single-unit items (bundleQty == 1) chunk up to `maxStack` per BuyMerchantItem(index, chunk) call.
function Compat.BuyMerchantQuantity(index, neededUnits, bundleQty, maxStack)
    if not BuyMerchantItem or type(index) ~= "number" or not neededUnits or neededUnits <= 0 then
        return 0, 0
    end
    bundleQty = (bundleQty and bundleQty > 0) and bundleQty or 1
    local MAX_CALLS_PER_ITEM = 40

    if bundleQty > 1 then
        local batches = math.min(MAX_CALLS_PER_ITEM, math.ceil(neededUnits / bundleQty))
        for _ = 1, batches do
            BuyMerchantItem(index)
        end
        return batches * bundleQty, batches
    end

    local stackCap = (maxStack and maxStack > 0) and maxStack or 20
    local rem = neededUnits
    local purchased = 0
    local calls = 0
    while rem > 0 and calls < MAX_CALLS_PER_ITEM do
        local chunk = math.min(rem, stackCap)
        BuyMerchantItem(index, chunk)
        purchased = purchased + chunk
        rem = rem - chunk
        calls = calls + 1
    end
    return purchased, calls
end
