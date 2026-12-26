local _, ns = ...
local WGH = ns.WGH

local BagCleanup = WGH:RegisterModule("BagCleanup", {})

local MAX_HIGHLIGHTS = 10
BagCleanup.MAX_HIGHLIGHTS = MAX_HIGHLIGHTS

-- Essential unbound/low-vendor tools, rods, lures, class spell reagents & Rogue poisons/powders
-- that must NEVER be suggested for destruction when making bag space.
local PROTECTED_UTILITY_ITEMS = {
    -- Hearthstone & Engineering Transporters
    [6948]  = true, -- Hearthstone
    [18984] = true, -- Dimensional Ripper - Everlook
    [18986] = true, -- Ultrasafe Transporter: Gadgetzan
    -- Gathering, Crafting & Class Tools
    [2901]  = true, -- Mining Pick
    [7005]  = true, -- Skinning Knife
    [5956]  = true, -- Blacksmith Hammer
    [6219]  = true, -- Arclight Spanner
    [10498] = true, -- Gyromatic Micro-Adjustor
    [9149]  = true, -- Philosopher's Stone
    [5060]  = true, -- Thieves' Tools
    [4471]  = true, -- Flint and Tinder
    [20815] = true, -- Jeweler's Kit
    [20824] = true, -- Simple Grinder
    [39505] = true, -- Virtuoso Inking Set
    -- Enchanting Rods
    [6218]  = true, -- Runed Copper Rod
    [6339]  = true, -- Runed Silver Rod
    [11130] = true, -- Runed Golden Rod
    [11145] = true, -- Runed Truesilver Rod
    [16207] = true, -- Runed Arcanite Rod
    [22461] = true, -- Runed Fel Iron Rod
    [22462] = true, -- Runed Adamantite Rod
    [22463] = true, -- Runed Eternium Rod
    -- Fishing Lures
    [6529]  = true, -- Shiny Bauble
    [6530]  = true, -- Nightcrawlers
    [6532]  = true, -- Bright Baubles
    [6533]  = true, -- Aquadynamic Fish Attractor
    [6811]  = true, -- Aquadynamic Fish Lens
    [7307]  = true, -- Flesh Eating Worm
    -- Class Spell Reagents (Mage / Druid / Priest / Shaman / Paladin / Warlock)
    [17031] = true, -- Rune of Teleportation
    [17032] = true, -- Rune of Portals
    [17020] = true, -- Arcane Powder
    [17056] = true, -- Light Feather
    [17021] = true, -- Wild Berries
    [17026] = true, -- Wild Thornroot
    [17034] = true, -- Maple Seed
    [17035] = true, -- Stranglethorn Seed
    [17036] = true, -- Ashwood Seed
    [17037] = true, -- Hornbeam Seed
    [17038] = true, -- Ironwood Seed
    [17028] = true, -- Holy Candle
    [17029] = true, -- Sacred Candle
    [17030] = true, -- Ankh
    [17057] = true, -- Shiny Fish Scales
    [17058] = true, -- Fish Oil
    [17033] = true, -- Symbol of Divinity
    [21177] = true, -- Symbol of Kings
    [5565]  = true, -- Infernal Stone
    [16583] = true, -- Demonic Figurine
    -- Rogue Powders, Tea & Poisons
    [5140]  = true, -- Flash Powder
    [5530]  = true, -- Blinding Powder
    [7676]  = true, -- Thistle Tea
    [6947]  = true, [6949]  = true, [6950]  = true, [8926]  = true, [8927]  = true, [8928]  = true, -- Instant Poison I-VI
    [2892]  = true, [2893]  = true, [8984]  = true, [8985]  = true, [20844] = true,                 -- Deadly Poison I-V
    [3775]  = true, [3776]  = true,                                                                 -- Crippling Poison I-II
    [5237]  = true, [6951]  = true, [9186]  = true,                                                 -- Mind-numbing Poison I-III
    [10918] = true, [10920] = true, [10921] = true, [10922] = true,                                 -- Wound Poison I-IV
}
BagCleanup.PROTECTED_UTILITY_ITEMS = PROTECTED_UTILITY_ITEMS

local isGeneralBagsFull = false
local isCleanupSessionLatched = false
local candidatesDirty = true
local lastPricingVersion = -1
local activeCandidates = {}
local slotRankMap = {}
local generalBagIDsScratch = {}
local equipSetMapScratch = {}
local queuedReagentsScratch = {}
local visitedQueueScratch = {}
local pendingLoadWatch = {}
local itemLoadListenerActive = false
local overlayNotifyFn = nil
local optionsRefreshFn = nil
local optionsRefreshPending = false

--------------------------------------------------------------------------------
-- PURE GENERAL-BAG FULLNESS & 7-LAYER CANDIDATE EVALUATION ENGINE
--------------------------------------------------------------------------------
function BagCleanup.IsEquippableEquipLoc(equipLoc)
    if type(equipLoc) ~= "string" or equipLoc == "" then
        return false
    end
    return equipLoc ~= "INVTYPE_NON_EQUIP"
        and equipLoc ~= "INVTYPE_NON_EQUIP_IGNORE"
        and equipLoc ~= "INVTYPE_BAG"
        and equipLoc ~= "INVTYPE_AMMO"
end

-- Checks ONLY normal general-purpose bags (bagFamily == 0, excluding ReagentBag & Herb/Soul/Enchanting/Ammo bags).
-- Populates `outGeneralBagIDs` if provided; returns: isFull (bool), freeGeneralSlots (number), totalGeneralSlots (number)
function BagCleanup.CheckGeneralBagsFull(bagIDs, getNumSlotsFn, getFreeAndFamilyFn, isReagentBagFn, outGeneralBagIDs)
    if outGeneralBagIDs then
        WGH.Utils.Wipe(outGeneralBagIDs)
    end
    if type(bagIDs) ~= "table" then
        return false, 0, 0
    end
    local totalSlots = 0
    local freeSlots = 0
    for _, bagID in ipairs(bagIDs) do
        local isReagent = isReagentBagFn and isReagentBagFn(bagID) or false
        if not isReagent then
            local numSlots = (getNumSlotsFn and getNumSlotsFn(bagID)) or 0
            if numSlots > 0 then
                local free, family = 0, 0
                if getFreeAndFamilyFn then
                    free, family = getFreeAndFamilyFn(bagID)
                end
                if (family or 0) == 0 then
                    totalSlots = totalSlots + numSlots
                    freeSlots = freeSlots + math.max(0, free or 0)
                    if outGeneralBagIDs then
                        outGeneralBagIDs[#outGeneralBagIDs + 1] = bagID
                    end
                end
            end
        end
    end
    local isFull = (totalSlots > 0) and (freeSlots == 0)
    return isFull, freeSlots, totalSlots
end

-- Pure cleanup-session latch transition:
--   * Activates only when normal bags hit 0 free slots (`nowFull == true`).
--   * Once bags are open at 0 free slots, latches `nextLatched = true` so deleting multiple items
--     keeps #1..#10 active and re-ranking until all bags are closed (`bagsCurrentlyShown == false`).
-- Returns: nextFull (bool), nextLatched (bool), isActive (bool)
function BagCleanup.ComputeNextCleanupState(prevLatched, nowFull, bagsCurrentlyShown, isEnabled)
    if not isEnabled then
        return false, false, false
    end
    local nextFull = (nowFull == true)
    local nextLatched = false
    if bagsCurrentlyShown then
        if nextFull or prevLatched then
            nextLatched = true
        end
    end
    local isActive = nextFull or nextLatched
    return nextFull, nextLatched, isActive
end

-- Evaluates a single general-bag slot through all 7 protection gates.
-- Returns: candidateEntry (table) or nil, rejectReason (string)
function BagCleanup.EvaluateSlotCandidate(slotInfo, ctx)
    if type(slotInfo) ~= "table" then
        return nil, "INVALID"
    end
    local itemID = slotInfo.itemID
    local stackCount = slotInfo.stackCount or 0
    if type(itemID) ~= "number" or itemID <= 0 or stackCount <= 0 then
        return nil, "EMPTY"
    end
    if slotInfo.isLocked then
        return nil, "LOCKED"
    end

    ctx = ctx or {}
    if ctx.protectedItems and ctx.protectedItems[itemID] then
        return nil, "USER_PROTECTED"
    end
    if PROTECTED_UTILITY_ITEMS[itemID] then
        return nil, "PROTECTED_TOOL"
    end
    if ctx.queuedReagents and ctx.queuedReagents[itemID] then
        return nil, "CRAFTING_QUEUE"
    end

    -- Layer 1: Metadata must be cached in client memory (fail-closed; never guess on uncached items!)
    if not slotInfo.cached or not slotInfo.name or slotInfo.name == "" then
        return nil, "UNCACHED"
    end

    local classID = slotInfo.classID
    local subClassID = slotInfo.subClassID
    local bindType = slotInfo.bindType
    local quality = slotInfo.quality
    local equipLoc = slotInfo.equipLoc

    -- Layer 2: Instant item-class exclusions (Bags, Fishing Poles, Ammo, Recipes, Quivers, Quest, Keys, Pets/Mounts)
    if classID == 1 then
        return nil, "BAG"
    elseif classID == 2 and subClassID == 20 then
        return nil, "FISHING_POLE"
    elseif classID == 6 then
        return nil, "AMMO"
    elseif classID == 9 then
        return nil, "RECIPE"
    elseif classID == 11 then
        return nil, "QUIVER"
    elseif classID == 12 or bindType == 4 then
        return nil, "QUEST"
    elseif classID == 13 then
        return nil, "KEY"
    elseif classID == 15 and (subClassID == 2 or subClassID == 5) then
        return nil, "MOUNT_OR_PET"
    elseif classID == 16 or classID == 17 then
        return nil, "SPECIAL_CLASS"
    end

    -- Layer 3: Saved Equipment Sets (Fishing, Tank, PvP, Fire Resist, Speed, etc.)
    if slotInfo.inEquipmentSet or (ctx.equipSetItems and ctx.equipSetItems[itemID]) then
        return nil, "EQUIPMENT_SET"
    end

    -- Layer 4: Quality ceiling — strictly exclude Rare (Blue), Epic (Purple), Legendary (Orange), Heirloom/Artifact
    if type(quality) ~= "number" or quality < 0 or quality >= 3 then
        return nil, "HIGH_QUALITY"
    end
    if quality == 2 and ctx.includeUncommon ~= true then
        return nil, "UNCOMMON_DISABLED"
    end

    -- Layer 5: Soulbound equippable gear (swap gear/trinkets/boots/poles) & Soulbound Use: gadgets/toys
    local effectiveBound = (slotInfo.isBound == true) or (bindType == 1)
    local isEquippable = (slotInfo.isEquippable == true) or BagCleanup.IsEquippableEquipLoc(equipLoc)
    if equipLoc == "INVTYPE_TABARD" or equipLoc == "INVTYPE_BODY" then
        return nil, "COSMETIC_SLOT"
    end
    if effectiveBound and isEquippable then
        return nil, "SOULBOUND_GEAR"
    end
    if effectiveBound and slotInfo.hasOnUseSpell then
        return nil, "SOULBOUND_GADGET"
    end

    -- Layer 6: Zero sale value exclusion (Mallet of Zul'Farrak, Hearthstone, Dungeon tokens, Conjured food/water)
    local vendorUnit = ((not slotInfo.hasNoValue) and type(slotInfo.sellPrice) == "number" and slotInfo.sellPrice > 0)
        and slotInfo.sellPrice
        or 0
    local unitWorth = vendorUnit

    if not effectiveBound then
        local ahPrice = ctx.getBestAHPrice and ctx.getBestAHPrice(itemID, slotInfo.itemLink) or nil
        local netAH = (type(ahPrice) == "number" and ahPrice > 0) and math.max(1, math.floor(ahPrice * 0.95)) or 0
        local netDE = 0
        if quality == 2 and ctx.hasEnchanting and ctx.getDEValue then
            local deVal = ctx.getDEValue(quality, classID, slotInfo.iLvl, equipLoc, subClassID, itemID)
            if type(deVal) == "number" and deVal > 0 then
                netDE = math.max(1, math.floor(deVal * 0.95))
            end
        end
        unitWorth = math.max(vendorUnit, netAH, netDE)
    end

    if unitWorth <= 0 then
        return nil, "NO_SALE_VALUE"
    end

    -- Layer 7: Total stack-worth upper barrier (never highlight valuable stacks > maxStackCopper!)
    local stackWorth = stackCount * unitWorth
    local maxCap = ctx.maxStackCopper
    if type(maxCap) == "number" and maxCap > 0 and stackWorth > maxCap then
        return nil, "ABOVE_VALUE_CAP"
    end

    return {
        bagID = slotInfo.bagID,
        slot = slotInfo.slot,
        itemID = itemID,
        itemLink = slotInfo.itemLink,
        name = slotInfo.name,
        quality = quality,
        stackCount = stackCount,
        unitWorth = unitWorth,
        stackWorth = stackWorth,
        isBound = effectiveBound,
    }, nil
end

function BagCleanup.SortAndSliceCandidates(list, maxCount)
    if type(list) ~= "table" or #list == 0 then
        return list or {}
    end
    table.sort(list, function(a, b)
        if a.stackWorth ~= b.stackWorth then
            return a.stackWorth < b.stackWorth
        end
        if a.quality ~= b.quality then
            return a.quality < b.quality
        end
        if a.stackCount ~= b.stackCount then
            return a.stackCount < b.stackCount
        end
        if a.bagID ~= b.bagID then
            return a.bagID < b.bagID
        end
        return (a.slot or 0) < (b.slot or 0)
    end)

    local cap = (type(maxCount) == "number" and maxCount > 0) and maxCount or MAX_HIGHLIGHTS
    for i = #list, cap + 1, -1 do
        list[i] = nil
    end
    for i = 1, #list do
        list[i].rank = i
    end
    return list
end

--------------------------------------------------------------------------------
-- SETTINGS, CUSTOM PROTECTED BLOCKLIST & LIFECYCLE
--------------------------------------------------------------------------------
local function GetSingleItemLoadEvent()
    if C_Item and C_Item.RequestLoadItemDataByID then
        return "ITEM_DATA_LOAD_RESULT"
    end
    return "GET_ITEM_INFO_RECEIVED"
end

function BagCleanup:WatchUncachedItemID(itemID)
    if type(itemID) ~= "number" or itemID <= 0 then
        return
    end
    if not pendingLoadWatch[itemID] then
        pendingLoadWatch[itemID] = true
        WGH.Compat.RequestLoadItemData(itemID)
    end
    if not itemLoadListenerActive and WGH:IsModuleEnabled("BagCleanup") then
        itemLoadListenerActive = true
        WGH.Events:Register(GetSingleItemLoadEvent(), self, self.OnWatchedItemLoaded)
    end
end

function BagCleanup:SetOptionsRefreshCallback(fn)
    optionsRefreshFn = fn
end

function BagCleanup:GetConfig()
    local s = WGH.Database and WGH.Database:GetSettings()
    return (s and s.bagCleanup) or nil
end

function BagCleanup:IsEnabled()
    if not WGH:IsModuleEnabled("BagCleanup") then
        return false
    end
    local cfg = self:GetConfig()
    return (not cfg) or (cfg.enabled ~= false)
end

function BagCleanup:GetMaxStackCopper()
    local cfg = self:GetConfig()
    if cfg and type(cfg.maxStackCopper) == "number" and cfg.maxStackCopper >= 0 then
        return math.floor(cfg.maxStackCopper)
    end
    return 10000
end

function BagCleanup:IsIncludeUncommon()
    local cfg = self:GetConfig()
    return (cfg and cfg.includeUncommon == true) or false
end

local function StopItemLoadListener(self)
    if itemLoadListenerActive then
        itemLoadListenerActive = false
        WGH.Events:Unregister(GetSingleItemLoadEvent(), self)
    end
    WGH.Utils.Wipe(pendingLoadWatch)
end

local function AreAnyBagsCurrentlyShown()
    local bco = WGH:GetModule("BagCleanupOverlay")
    return (bco and bco.IsAnyBagFrameShown and bco.IsAnyBagFrameShown()) or false
end

local function NotifyOverlay(self)
    if overlayNotifyFn then
        overlayNotifyFn(self:IsCleanupActive())
    end
end

function BagCleanup:SetOverlayCallback(fn)
    overlayNotifyFn = fn
end

function BagCleanup:OnEnable()
    local E = WGH.Events
    E:Register("PLAYER_ENTERING_WORLD", self, self.OnBagStateChanged)
    E:Register("BAG_UPDATE_DELAYED", self, self.OnBagStateChanged)
    E:Register("EQUIPMENT_SETS_CHANGED", self, self.OnEquipmentSetsChanged)
    self:OnBagStateChanged()
end

function BagCleanup:OnDisable()
    isGeneralBagsFull = false
    isCleanupSessionLatched = false
    candidatesDirty = true
    WGH.Utils.Wipe(activeCandidates)
    WGH.Utils.Wipe(slotRankMap)
    StopItemLoadListener(self)
    WGH.Events:UnregisterAll(self)
    NotifyOverlay(self)
end

function BagCleanup:IsGeneralBagsFull()
    return self:IsEnabled() and isGeneralBagsFull
end

function BagCleanup:IsSessionLatched()
    return self:IsEnabled() and isCleanupSessionLatched
end

function BagCleanup:IsCleanupActive()
    return self:IsEnabled() and (isGeneralBagsFull or isCleanupSessionLatched)
end

function BagCleanup:OnBagsVisibilityChanged(bagsShown)
    local nextFull, nextLatched, isActive = BagCleanup.ComputeNextCleanupState(
        isCleanupSessionLatched,
        isGeneralBagsFull,
        bagsShown == true,
        self:IsEnabled()
    )
    local changed = (nextLatched ~= isCleanupSessionLatched) or (nextFull ~= isGeneralBagsFull)
    isGeneralBagsFull = nextFull
    isCleanupSessionLatched = nextLatched
    if not isActive then
        candidatesDirty = true
        WGH.Utils.Wipe(activeCandidates)
        WGH.Utils.Wipe(slotRankMap)
        StopItemLoadListener(self)
        if changed then
            NotifyOverlay(self)
        end
    end
end

function BagCleanup:MarkCandidatesDirty()
    candidatesDirty = true
    if self:IsCleanupActive() then
        NotifyOverlay(self)
    end
end

function BagCleanup:OnSettingsChanged()
    candidatesDirty = true
    self:OnBagStateChanged()
end

function BagCleanup:OnEquipmentSetsChanged()
    if self:IsCleanupActive() then
        self:MarkCandidatesDirty()
    end
end

function BagCleanup:OnWatchedItemLoaded(_, itemID, success)
    if not itemID or not pendingLoadWatch[itemID] then
        return
    end
    pendingLoadWatch[itemID] = nil
    if next(pendingLoadWatch) == nil and itemLoadListenerActive then
        itemLoadListenerActive = false
        WGH.Events:Unregister(GetSingleItemLoadEvent(), self)
    end
    if success ~= false then
        if self:IsCleanupActive() then
            self:MarkCandidatesDirty()
        end
        if optionsRefreshFn and not optionsRefreshPending then
            optionsRefreshPending = true
            WGH.Compat.After(0.15, function()
                optionsRefreshPending = false
                if optionsRefreshFn then
                    optionsRefreshFn()
                end
            end)
        end
    end
end

-- Runs ONLY on PLAYER_ENTERING_WORLD, BAG_UPDATE_DELAYED, or settings toggle.
-- Zero free-slot checks ever run when opening/closing bags with no inventory change!
function BagCleanup:OnBagStateChanged()
    if not self:IsEnabled() then
        local wasActive = isGeneralBagsFull or isCleanupSessionLatched
        isGeneralBagsFull = false
        isCleanupSessionLatched = false
        candidatesDirty = true
        WGH.Utils.Wipe(activeCandidates)
        WGH.Utils.Wipe(slotRankMap)
        StopItemLoadListener(self)
        if wasActive then
            NotifyOverlay(self)
        end
        return
    end

    local nowFull = BagCleanup.CheckGeneralBagsFull(
        WGH.Compat.GetPlayerBagIDs(),
        WGH.Compat.GetContainerNumSlots,
        WGH.Compat.GetContainerFreeSlotsAndFamily,
        WGH.Compat.IsReagentBagID,
        generalBagIDsScratch
    )

    local nextFull, nextLatched, isActive = BagCleanup.ComputeNextCleanupState(
        isCleanupSessionLatched,
        nowFull,
        AreAnyBagsCurrentlyShown(),
        true
    )
    isGeneralBagsFull = nextFull
    isCleanupSessionLatched = nextLatched
    candidatesDirty = true
    if not isActive then
        WGH.Utils.Wipe(activeCandidates)
        WGH.Utils.Wipe(slotRankMap)
        StopItemLoadListener(self)
    end
    NotifyOverlay(self)
end

local function CollectQueuedReagents(outSet)
    WGH.Utils.Wipe(outSet)
    local realmDB = WGH.Database and WGH.Database:GetRealmDB()
    local queue = realmDB and realmDB.craftingQueue
    local recipesBySpell = realmDB and realmDB.recipesBySpell
    if type(queue) ~= "table" or next(queue) == nil or type(recipesBySpell) ~= "table" then
        return outSet
    end

    local crafting = WGH:GetModule("Crafting")
    local recipeMap = crafting and crafting.GetRecipeMap and crafting:GetRecipeMap() or nil

    local function markRecipeReagents(recipe, depth)
        if not recipe or type(recipe.reagents) ~= "table" or depth > 4 then
            return
        end
        for _, reg in ipairs(recipe.reagents) do
            local id = reg and reg.itemID
            if type(id) == "number" and id > 0 then
                outSet[id] = true
                if recipeMap and recipeMap[id] and not visitedQueueScratch[id] then
                    visitedQueueScratch[id] = true
                    markRecipeReagents(recipeMap[id], depth + 1)
                    visitedQueueScratch[id] = nil
                end
            end
        end
    end

    WGH.Utils.Wipe(visitedQueueScratch)
    for spellID, qty in pairs(queue) do
        if type(qty) == "number" and qty > 0 then
            local rec = recipesBySpell[spellID]
            if rec then
                if rec.outputItemID then
                    outSet[rec.outputItemID] = true
                end
                markRecipeReagents(rec, 1)
            end
        end
    end
    return outSet
end

-- Lazy evaluator: scans the ~80 general bag slots ONLY when cleanup mode is active AND open/queried,
-- then caches the result until `candidatesDirty` or `Pricing.dataVersion` changes!
function BagCleanup:GetActiveCandidates()
    if not self:IsCleanupActive() then
        return activeCandidates
    end
    local pricing = WGH:GetModule("Pricing")
    local curPriceVer = (pricing and pricing.dataVersion) or 0
    if not candidatesDirty and curPriceVer == lastPricingVersion then
        return activeCandidates
    end

    candidatesDirty = false
    lastPricingVersion = curPriceVer
    WGH.Utils.Wipe(activeCandidates)
    WGH.Utils.Wipe(slotRankMap)

    -- Refresh general bag ID list if empty
    if #generalBagIDsScratch == 0 then
        local stillFull = BagCleanup.CheckGeneralBagsFull(
            WGH.Compat.GetPlayerBagIDs(),
            WGH.Compat.GetContainerNumSlots,
            WGH.Compat.GetContainerFreeSlotsAndFamily,
            WGH.Compat.IsReagentBagID,
            generalBagIDsScratch
        )
        if not stillFull and not isCleanupSessionLatched then
            isGeneralBagsFull = false
            return activeCandidates
        end
    end

    local equipSetMap = WGH.Compat.BuildEquipmentSetItemMap(equipSetMapScratch)
    local queuedReagents = CollectQueuedReagents(queuedReagentsScratch)
    local hasEnchanting = (WGH.Compat.PlayerHasEnchanting and WGH.Compat.PlayerHasEnchanting()) or false
    local matLookup = pricing and (pricing.SafeMatPriceLookup or pricing.BestPriceLookup) or nil

    local ctx = {
        protectedItems = self:GetProtectedItemsMap(),
        queuedReagents = queuedReagents,
        equipSetItems = equipSetMap,
        includeUncommon = self:IsIncludeUncommon(),
        maxStackCopper = self:GetMaxStackCopper(),
        hasEnchanting = hasEnchanting,
        getBestAHPrice = function(id, link)
            return (pricing and pricing.GetBestPrice and pricing:GetBestPrice(id, link)) or nil
        end,
        getDEValue = function(q, cls, ilvl, eqLoc, subCls, id)
            if not (WGH.DisenchantTable and matLookup) then
                return nil
            end
            return WGH.DisenchantTable:CalculateExpectedValue(q, cls, ilvl, matLookup, eqLoc, subCls, id)
        end,
    }

    local slotScratch = {}
    local sawUncached = false

    for _, bagID in ipairs(generalBagIDsScratch) do
        local numSlots = WGH.Compat.GetContainerNumSlots(bagID)
        for slot = 1, numSlots do
            local itemID, stackCount, itemLink, isLocked, isBound, hasNoValue, slotQuality =
                WGH.Compat.GetContainerSlotDetails(bagID, slot)
            if itemID and stackCount and stackCount > 0 then
                local name, cachedLink, infoQuality, iLvl, _, _, _, _, equipLoc, _, sellPrice, classID, subClassID, bindType =
                    WGH.Compat.GetItemInfoCached(itemID)
                if not classID then
                    classID, subClassID = WGH.Compat.GetItemClassIDInstant(itemID)
                end

                slotScratch.bagID = bagID
                slotScratch.slot = slot
                slotScratch.itemID = itemID
                slotScratch.stackCount = stackCount
                slotScratch.itemLink = itemLink or cachedLink
                slotScratch.isLocked = isLocked
                slotScratch.isBound = isBound
                slotScratch.hasNoValue = hasNoValue
                slotScratch.cached = (name ~= nil)
                slotScratch.name = name
                slotScratch.quality = (type(infoQuality) == "number" and infoQuality) or slotQuality
                slotScratch.iLvl = iLvl
                slotScratch.equipLoc = equipLoc
                slotScratch.sellPrice = sellPrice
                slotScratch.classID = classID
                slotScratch.subClassID = subClassID
                slotScratch.bindType = bindType
                slotScratch.inEquipmentSet = name and WGH.Compat.IsContainerSlotInEquipmentSet(bagID, slot, itemID, equipSetMap) or false
                slotScratch.isEquippable = false
                slotScratch.hasOnUseSpell = (name and (isBound or bindType == 1)) and WGH.Compat.HasItemOnUseSpell(itemID) or false

                local cand, reason = BagCleanup.EvaluateSlotCandidate(slotScratch, ctx)
                if cand then
                    activeCandidates[#activeCandidates + 1] = cand
                elseif reason == "UNCACHED" then
                    sawUncached = true
                    if not pendingLoadWatch[itemID] then
                        pendingLoadWatch[itemID] = true
                        WGH.Compat.RequestLoadItemData(itemID)
                    end
                end
            end
        end
    end

    if sawUncached and not itemLoadListenerActive and WGH:IsModuleEnabled("BagCleanup") then
        itemLoadListenerActive = true
        WGH.Events:Register(GetSingleItemLoadEvent(), self, self.OnWatchedItemLoaded)
    end

    BagCleanup.SortAndSliceCandidates(activeCandidates, MAX_HIGHLIGHTS)
    for i = 1, #activeCandidates do
        local c = activeCandidates[i]
        slotRankMap[(c.bagID * 100) + c.slot] = c
    end
    return activeCandidates
end

function BagCleanup:GetCandidateBySlot(bagID, slot)
    if type(bagID) ~= "number" or type(slot) ~= "number" or not self:IsCleanupActive() then
        return nil
    end
    self:GetActiveCandidates()
    return slotRankMap[(bagID * 100) + slot]
end
