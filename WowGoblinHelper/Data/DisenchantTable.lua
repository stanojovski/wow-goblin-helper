local _, ns = ...
local WGH = ns.WGH

local DisenchantTable = {}
WGH.DisenchantTable = DisenchantTable

-- Standard Classic Enchanting Material Item IDs
local MATS = {
    STRANGE_DUST         = 10940,
    SOUL_DUST            = 11083,
    VISION_DUST          = 11137,
    DREAM_DUST           = 11176,
    ILLUSION_DUST        = 16204,

    LESSER_MAGIC         = 10938,
    GREATER_MAGIC        = 10939,
    LESSER_ASTRAL        = 10998,
    GREATER_ASTRAL       = 11082,
    LESSER_MYSTIC        = 11134,
    GREATER_MYSTIC       = 11135,
    LESSER_NETHER        = 11174,
    GREATER_NETHER       = 11175,
    LESSER_ETERNAL       = 16202,
    GREATER_ETERNAL      = 16203,

    SMALL_GLIMMERING     = 10978,
    LARGE_GLIMMERING     = 11084,
    SMALL_GLOWING        = 11138,
    LARGE_GLOWING        = 11139,
    SMALL_RADIANT        = 11177,
    LARGE_RADIANT        = 11178,
    SMALL_BRILLIANT      = 14343,
    LARGE_BRILLIANT      = 14344,
    NEXUS_CRYSTAL        = 20725,
}
DisenchantTable.MATS = MATS

local MAT_META = {
    [10940] = { name = "Strange Dust",            color = "ffffff" },
    [11083] = { name = "Soul Dust",               color = "ffffff" },
    [11137] = { name = "Vision Dust",             color = "ffffff" },
    [11176] = { name = "Dream Dust",              color = "ffffff" },
    [16204] = { name = "Illusion Dust",           color = "ffffff" },

    [10938] = { name = "Lesser Magic Essence",    color = "1eff00" },
    [10939] = { name = "Greater Magic Essence",   color = "1eff00" },
    [10998] = { name = "Lesser Astral Essence",   color = "1eff00" },
    [11082] = { name = "Greater Astral Essence",  color = "1eff00" },
    [11134] = { name = "Lesser Mystic Essence",   color = "1eff00" },
    [11135] = { name = "Greater Mystic Essence",  color = "1eff00" },
    [11174] = { name = "Lesser Nether Essence",   color = "1eff00" },
    [11175] = { name = "Greater Nether Essence",  color = "1eff00" },
    [16202] = { name = "Lesser Eternal Essence",  color = "1eff00" },
    [16203] = { name = "Greater Eternal Essence", color = "1eff00" },

    [10978] = { name = "Small Glimmering Shard",  color = "0070dd" },
    [11084] = { name = "Large Glimmering Shard",  color = "0070dd" },
    [11138] = { name = "Small Glowing Shard",     color = "0070dd" },
    [11139] = { name = "Large Glowing Shard",     color = "0070dd" },
    [11177] = { name = "Small Radiant Shard",     color = "0070dd" },
    [11178] = { name = "Large Radiant Shard",     color = "0070dd" },
    [14343] = { name = "Small Brilliant Shard",   color = "0070dd" },
    [14344] = { name = "Large Brilliant Shard",   color = "0070dd" },
    [20725] = { name = "Nexus Crystal",           color = "a335ee" },
}

local QTY_RANGE_BY_AVG = {
    [1.0] = "1x",
    [1.5] = "1-2x",
    [2.5] = "2-3x",
    [3.5] = "2-5x",
    [5.0] = "4-6x",
}

local function FormatChanceText(chance)
    local pct = (tonumber(chance) or 0) * 100
    local rounded = math.floor(pct * 10 + 0.5) / 10
    if rounded == math.floor(rounded) then
        return string.format("%d%%", rounded)
    end
    return string.format("%.1f%%", rounded)
end

-- Each entry: { minIlvl, maxIlvl, yields = { { itemID, avgQty, chance }, ... } }
local UNCOMMON_ARMOR = {
    { 1,  15, { { MATS.STRANGE_DUST, 1.5, 0.80 }, { MATS.LESSER_MAGIC, 1.5, 0.20 } } },
    { 16, 20, { { MATS.STRANGE_DUST, 2.5, 0.75 }, { MATS.GREATER_MAGIC, 1.5, 0.20 }, { MATS.SMALL_GLIMMERING, 1.0, 0.05 } } },
    { 21, 25, { { MATS.STRANGE_DUST, 5.0, 0.75 }, { MATS.LESSER_ASTRAL, 1.5, 0.20 }, { MATS.SMALL_GLIMMERING, 1.0, 0.05 } } },
    { 26, 30, { { MATS.SOUL_DUST, 1.5, 0.75 },    { MATS.GREATER_ASTRAL, 1.5, 0.20 }, { MATS.LARGE_GLIMMERING, 1.0, 0.05 } } },
    { 31, 35, { { MATS.SOUL_DUST, 3.5, 0.75 },    { MATS.LESSER_MYSTIC, 1.5, 0.20 }, { MATS.SMALL_GLOWING, 1.0, 0.05 } } },
    { 36, 40, { { MATS.VISION_DUST, 1.5, 0.75 },  { MATS.GREATER_MYSTIC, 1.5, 0.20 }, { MATS.LARGE_GLOWING, 1.0, 0.05 } } },
    { 41, 45, { { MATS.VISION_DUST, 3.5, 0.75 },  { MATS.LESSER_NETHER, 1.5, 0.20 }, { MATS.SMALL_RADIANT, 1.0, 0.05 } } },
    { 46, 50, { { MATS.DREAM_DUST, 1.5, 0.75 },   { MATS.GREATER_NETHER, 1.5, 0.20 }, { MATS.LARGE_RADIANT, 1.0, 0.05 } } },
    { 51, 55, { { MATS.DREAM_DUST, 3.5, 0.75 },   { MATS.LESSER_ETERNAL, 1.5, 0.20 }, { MATS.SMALL_BRILLIANT, 1.0, 0.05 } } },
    { 56, 60, { { MATS.ILLUSION_DUST, 1.5, 0.75 },{ MATS.GREATER_ETERNAL, 1.5, 0.20 }, { MATS.LARGE_BRILLIANT, 1.0, 0.05 } } },
    { 61, 120,{ { MATS.ILLUSION_DUST, 3.5, 0.75 },{ MATS.GREATER_ETERNAL, 2.5, 0.20 }, { MATS.LARGE_BRILLIANT, 1.0, 0.05 } } },
}

local UNCOMMON_WEAPON = {
    { 1,  15, { { MATS.LESSER_MAGIC, 1.5, 0.75 },  { MATS.STRANGE_DUST, 1.5, 0.25 } } },
    { 16, 20, { { MATS.GREATER_MAGIC, 1.5, 0.75 }, { MATS.STRANGE_DUST, 2.5, 0.20 }, { MATS.SMALL_GLIMMERING, 1.0, 0.05 } } },
    { 21, 25, { { MATS.LESSER_ASTRAL, 1.5, 0.75 }, { MATS.STRANGE_DUST, 5.0, 0.20 }, { MATS.SMALL_GLIMMERING, 1.0, 0.05 } } },
    { 26, 30, { { MATS.GREATER_ASTRAL, 1.5, 0.75 },{ MATS.SOUL_DUST, 1.5, 0.20 },    { MATS.LARGE_GLIMMERING, 1.0, 0.05 } } },
    { 31, 35, { { MATS.LESSER_MYSTIC, 1.5, 0.75 }, { MATS.SOUL_DUST, 3.5, 0.20 },    { MATS.SMALL_GLOWING, 1.0, 0.05 } } },
    { 36, 40, { { MATS.GREATER_MYSTIC, 1.5, 0.75 },{ MATS.VISION_DUST, 1.5, 0.20 },  { MATS.LARGE_GLOWING, 1.0, 0.05 } } },
    { 41, 45, { { MATS.LESSER_NETHER, 1.5, 0.75 }, { MATS.VISION_DUST, 3.5, 0.20 },  { MATS.SMALL_RADIANT, 1.0, 0.05 } } },
    { 46, 50, { { MATS.GREATER_NETHER, 1.5, 0.75 },{ MATS.DREAM_DUST, 1.5, 0.20 },   { MATS.LARGE_RADIANT, 1.0, 0.05 } } },
    { 51, 55, { { MATS.LESSER_ETERNAL, 1.5, 0.75 },{ MATS.DREAM_DUST, 3.5, 0.20 },   { MATS.SMALL_BRILLIANT, 1.0, 0.05 } } },
    { 56, 60, { { MATS.GREATER_ETERNAL, 1.5, 0.75 },{ MATS.ILLUSION_DUST, 1.5, 0.20 }, { MATS.LARGE_BRILLIANT, 1.0, 0.05 } } },
    { 61, 120,{ { MATS.GREATER_ETERNAL, 2.5, 0.75 },{ MATS.ILLUSION_DUST, 3.5, 0.20 }, { MATS.LARGE_BRILLIANT, 1.0, 0.05 } } },
}

local RARE_GEAR = {
    { 1,  25, { { MATS.SMALL_GLIMMERING, 1.0, 1.00 } } },
    { 26, 30, { { MATS.LARGE_GLIMMERING, 1.0, 1.00 } } },
    { 31, 35, { { MATS.SMALL_GLOWING, 1.0, 1.00 } } },
    { 36, 40, { { MATS.LARGE_GLOWING, 1.0, 1.00 } } },
    { 41, 45, { { MATS.SMALL_RADIANT, 1.0, 1.00 } } },
    { 46, 50, { { MATS.LARGE_RADIANT, 1.0, 1.00 } } },
    { 51, 55, { { MATS.SMALL_BRILLIANT, 1.0, 1.00 } } },
    { 56, 120,{ { MATS.LARGE_BRILLIANT, 1.0, 0.995 }, { MATS.NEXUS_CRYSTAL, 1.0, 0.005 } } },
}

local EPIC_GEAR = {
    { 35, 55, { { MATS.SMALL_BRILLIANT, 2.5, 1.00 } } },
    { 56, 120,{ { MATS.NEXUS_CRYSTAL, 1.0, 0.85 }, { MATS.LARGE_BRILLIANT, 1.5, 0.15 } } },
}

local NON_DISENCHANTABLE_EQUIP_LOCS = {
    ["INVTYPE_BODY"] = true,      -- Shirts
    ["INVTYPE_TABARD"] = true,    -- Tabards
    ["INVTYPE_THROWN"] = true,    -- Thrown weapons
    ["INVTYPE_AMMO"] = true,
    ["INVTYPE_BAG"] = true,
    ["INVTYPE_QUIVER"] = true,
    ["INVTYPE_RELIC"] = true,     -- Idols / Librams / Totems (cannot be DE'd in Classic)
    ["INVTYPE_NON_EQUIP"] = true,
}

-- Specific Classic items flagged "Cannot be disenchanted" by Blizzard (Enchanter wands & Twilight Cultist robes)
local NON_DISENCHANTABLE_ITEMS = {
    [11287] = true, -- Lesser Magic Wand
    [11288] = true, -- Greater Magic Wand
    [11289] = true, -- Lesser Mystic Wand
    [11290] = true, -- Greater Mystic Wand
    [20406] = true, -- Twilight Cultist Mantle
    [20407] = true, -- Twilight Cultist Robe
    [20408] = true, -- Twilight Cultist Cowl
}

function DisenchantTable:IsDisenchantable(quality, classID, equipLoc, subclassID, itemID)
    if itemID and NON_DISENCHANTABLE_ITEMS[itemID] then
        return false
    end
    if not quality or quality < 2 or quality > 4 then
        return false
    end
    if classID ~= 2 and classID ~= 4 then
        return false
    end
    if equipLoc and equipLoc ~= "" and NON_DISENCHANTABLE_EQUIP_LOCS[equipLoc] then
        return false
    end
    -- Fishing Poles (Weapon subclass 20) cannot be disenchanted
    if classID == 2 and subclassID == 20 then
        return false
    end
    return true
end

local function FindYields(tbl, ilvl)
    for _, row in ipairs(tbl) do
        if ilvl >= row[1] and ilvl <= row[2] then
            return row[3]
        end
    end
    return nil
end

-- classID: 2 = Weapon, 4 = Armor
function DisenchantTable:GetYields(quality, classID, ilvl, equipLoc, subclassID, itemID)
    if not ilvl or not self:IsDisenchantable(quality, classID, equipLoc, subclassID, itemID) then
        return nil
    end

    if quality == 2 then
        return FindYields(classID == 2 and UNCOMMON_WEAPON or UNCOMMON_ARMOR, ilvl)
    elseif quality == 3 then
        return FindYields(RARE_GEAR, ilvl)
    elseif quality == 4 then
        return FindYields(EPIC_GEAR, ilvl)
    end
    return nil
end

function DisenchantTable:CalculateExpectedValue(quality, classID, ilvl, priceLookupFn, equipLoc, subclassID, itemID)
    local yields = self:GetYields(quality, classID, ilvl, equipLoc, subclassID, itemID)
    if not yields then
        return nil
    end
    local total = 0
    local pricedChance = 0
    for _, entry in ipairs(yields) do
        local matID, avgQty, chance = entry[1], entry[2], entry[3]
        local matPrice = priceLookupFn and priceLookupFn(matID) or nil
        if matPrice and matPrice > 0 then
            total = total + (matPrice * avgQty * chance)
            pricedChance = pricedChance + chance
        end
    end
    -- Require at least 50% of the item's drop probability table to have AH price data
    if pricedChance < 0.50 then
        return nil
    end
    if pricedChance < 0.999 then
        total = total / pricedChance
    end
    return WGH.Utils.Round(total)
end

function DisenchantTable:GetBreakdown(quality, classID, ilvl, priceLookupFn, equipLoc, subclassID, itemID)
    local yields = self:GetYields(quality, classID, ilvl, equipLoc, subclassID, itemID)
    if not yields then
        return nil
    end
    local rows = {}
    for _, entry in ipairs(yields) do
        local matID, avgQty, chance = entry[1], entry[2], entry[3]
        local meta = MAT_META[matID]
        local cachedName = (WGH.Compat and WGH.Compat.GetItemInfoCached and WGH.Compat.GetItemInfoCached(matID)) or nil
        local matName = (cachedName and cachedName ~= "" and cachedName) or (meta and meta.name) or ("Item " .. tostring(matID))
        local hex = (meta and meta.color) or "ffffff"
        local qtyText = QTY_RANGE_BY_AVG[avgQty] or string.format("~%.1fx", avgQty)
        local unitPrice = priceLookupFn and priceLookupFn(matID) or nil
        local rollAvgWorth = (unitPrice and unitPrice > 0) and WGH.Utils.Round(unitPrice * avgQty) or nil
        rows[#rows + 1] = {
            itemID = matID,
            name = matName,
            coloredName = "|cff" .. hex .. matName .. "|r",
            avgQty = avgQty,
            qtyText = qtyText,
            isRange = (qtyText ~= "1x"),
            chance = chance,
            chanceText = FormatChanceText(chance),
            unitPrice = unitPrice,
            rollAvgWorth = rollAvgWorth,
        }
    end
    return rows
end
