local _, ns = ...
local WGH = ns.WGH

local Compat = WGH.Compat

--------------------------------------------------------------------------------
-- PROFESSIONS, ENCHANTING & BANK CONTAINERS
--------------------------------------------------------------------------------
function Compat.GetTradeSkillParentFrame()
    if ProfessionsFrame and ProfessionsFrame:IsShown() then
        return ProfessionsFrame
    end
    if TradeSkillFrame and TradeSkillFrame:IsShown() then
        return TradeSkillFrame
    end
    return nil
end

-- Returns true when the open TradeSkill window belongs to another player's link, guild roster, or NPC viewer
function Compat.IsTradeSkillForeign()
    if C_TradeSkillUI then
        if C_TradeSkillUI.IsTradeSkillLinked and C_TradeSkillUI.IsTradeSkillLinked() then
            return true
        end
        if C_TradeSkillUI.IsTradeSkillGuild and C_TradeSkillUI.IsTradeSkillGuild() then
            return true
        end
        if C_TradeSkillUI.IsTradeSkillGuildMember and C_TradeSkillUI.IsTradeSkillGuildMember() then
            return true
        end
        if C_TradeSkillUI.IsNPCCrafting and C_TradeSkillUI.IsNPCCrafting() then
            return true
        end
    end
    if IsTradeSkillLinked and IsTradeSkillLinked() then
        return true
    end
    return false
end

function Compat.GetCurrentProfessionInfo()
    if C_TradeSkillUI and C_TradeSkillUI.GetChildProfessionInfo then
        local info = C_TradeSkillUI.GetChildProfessionInfo()
        if info and info.professionName and info.professionName ~= "" then
            return info.professionName, info.skillLevel or 0, info.maxSkillLevel or 0
        end
    end
    if C_TradeSkillUI and C_TradeSkillUI.GetBaseProfessionInfo then
        local info = C_TradeSkillUI.GetBaseProfessionInfo()
        if info and info.professionName and info.professionName ~= "" then
            return info.professionName, info.skillLevel or 0, info.maxSkillLevel or 0
        end
    end
    if GetTradeSkillLine then
        local name, rank, maxRank = GetTradeSkillLine()
        if name and name ~= "UNKNOWN" then
            return name, rank or 0, maxRank or 0
        end
    end
    return nil, 0, 0
end

local DIFF_MAP_ENUM = {
    [0] = "optimal", -- Optimal / Orange
    [1] = "medium",  -- Medium / Yellow
    [2] = "easy",    -- Easy / Green
    [3] = "trivial", -- Trivial / Grey
}

-- Returns normalized array of recipes for the currently open profession (including Enchanting spell recipes with no outputItemID)
function Compat.GetAllRecipes()
    local recipes = {}
    local profName = Compat.GetCurrentProfessionInfo()
    local baseInfo = (C_TradeSkillUI and C_TradeSkillUI.GetBaseProfessionInfo) and C_TradeSkillUI.GetBaseProfessionInfo() or nil
    local baseProfID = baseInfo and baseInfo.professionID or nil
    local isCookingProf = (baseProfID == 185) or Compat.IsCookingProfessionName(profName) or Compat.IsCookingProfessionName(baseInfo and baseInfo.professionName)

    -- Path 1: Modern C_TradeSkillUI (DF / Retail / Forever)
    if C_TradeSkillUI and C_TradeSkillUI.GetAllRecipeIDs and C_TradeSkillUI.GetRecipeSchematic then
        local ids = C_TradeSkillUI.GetAllRecipeIDs()
        if ids and #ids > 0 then
            for _, recipeID in ipairs(ids) do
                local info = C_TradeSkillUI.GetRecipeInfo and C_TradeSkillUI.GetRecipeInfo(recipeID)
                if info and info.learned then
                    local schem = C_TradeSkillUI.GetRecipeSchematic(recipeID, false)
                    if schem then
                        local reagents = {}
                        if schem.reagentSlotSchematics then
                            for _, slot in ipairs(schem.reagentSlotSchematics) do
                                if slot.required ~= false and slot.reagents and slot.reagents[1] and slot.reagents[1].itemID then
                                    local rID = slot.reagents[1].itemID
                                    local rName, _, _, _, _, _, _, _, _, _, _, _, _, rBind = Compat.GetItemInfoCached(rID)
                                    local rIsBoP = nil
                                    if rName then
                                        rIsBoP = (rBind == 1 or rBind == 4)
                                    else
                                        Compat.RequestLoadItemData(rID)
                                    end
                                    reagents[#reagents + 1] = {
                                        itemID = rID,
                                        name = rName or ("Item " .. rID),
                                        count = slot.quantityRequired or 1,
                                        isBoP = rIsBoP,
                                    }
                                end
                            end
                        end
                        if #reagents > 0 then
                            local outputItemID = (schem.outputItemID and schem.outputItemID > 0) and schem.outputItemID or nil
                            local outMin = schem.quantityMin or 1
                            local outMax = schem.quantityMax or outMin
                            local outCount = (outMin + outMax) / 2
                            local diff = DIFF_MAP_ENUM[info.relativeDifficulty] or info.difficulty or "trivial"
                            local link = nil
                            if outputItemID and C_TradeSkillUI.GetRecipeItemLink then
                                link = C_TradeSkillUI.GetRecipeItemLink(recipeID)
                            elseif C_TradeSkillUI.GetRecipeLink then
                                link = C_TradeSkillUI.GetRecipeLink(recipeID)
                            end

                            recipes[#recipes + 1] = {
                                recipeID = recipeID,
                                name = info.name or schem.name or ("Recipe " .. recipeID),
                                profession = profName,
                                isCooking = isCookingProf or nil,
                                difficulty = diff,
                                outputItemID = outputItemID,
                                outputLink = link,
                                outputCount = outCount > 0 and outCount or 1,
                                reagents = reagents,
                            }
                        end
                    end
                end
            end
            return recipes
        end
    end

    -- Path 2: Classic GetNumTradeSkills / GetTradeSkillInfo fallback
    if GetNumTradeSkills and GetTradeSkillInfo then
        local num = GetNumTradeSkills() or 0
        for i = 1, num do
            local name, skillType = GetTradeSkillInfo(i)
            if name and skillType ~= "header" and skillType ~= "subheader" then
                local reagents = {}
                local numReagents = GetTradeSkillNumReagents and GetTradeSkillNumReagents(i) or 0
                for j = 1, numReagents do
                    local rName, _, rCount = GetTradeSkillReagentInfo(i, j)
                    local rLink = GetTradeSkillReagentItemLink and GetTradeSkillReagentItemLink(i, j) or nil
                    local rID = WGH.Utils.GetItemIDFromLink(rLink)
                    if rID and rCount and rCount > 0 then
                        reagents[#reagents + 1] = {
                            itemID = rID,
                            name = rName or ("Item " .. rID),
                            count = rCount,
                        }
                    end
                end
                if #reagents > 0 then
                    local itemLink = GetTradeSkillItemLink and GetTradeSkillItemLink(i) or nil
                    local outputItemID = WGH.Utils.GetItemIDFromLink(itemLink)
                    local minMade, maxMade = 1, 1
                    if outputItemID and GetTradeSkillNumMade then
                        minMade, maxMade = GetTradeSkillNumMade(i)
                        minMade = (minMade and minMade > 0) and minMade or 1
                        maxMade = (maxMade and maxMade > 0) and maxMade or minMade
                    end
                    local recipeLink = GetTradeSkillRecipeLink and GetTradeSkillRecipeLink(i) or nil
                    local spellID = recipeLink and tonumber(recipeLink:match("enchant:(%d+)")) or nil

                    recipes[#recipes + 1] = {
                        recipeID = spellID or (outputItemID and (1000000 + outputItemID)) or (2000000 + i),
                        index = i,
                        name = name,
                        profession = profName,
                        difficulty = skillType or "trivial",
                        outputItemID = outputItemID,
                        outputLink = itemLink or recipeLink,
                        outputCount = (minMade + maxMade) / 2,
                        reagents = reagents,
                    }
                end
            end
        end
    end

    return recipes
end

function Compat.SelectRecipeInFrame(recipeID)
    if not recipeID then
        return
    end
    if ProfessionsFrame and ProfessionsFrame:IsShown() and C_TradeSkillUI and C_TradeSkillUI.OpenRecipe then
        pcall(C_TradeSkillUI.OpenRecipe, recipeID)
    end
end

-- Checks if the recipe can be crafted right now in the currently open profession window
-- Returns: canCraft (bool), reason ("no_window" | "wrong_profession" | "missing_reagents" | nil)
function Compat.CanCraftRecipeNow(recipe)
    if not recipe then
        return false, "no_window"
    end
    local parent = Compat.GetTradeSkillParentFrame()
    if not parent then
        return false, "no_window"
    end
    if recipe.profession then
        local openProf = Compat.GetCurrentProfessionInfo()
        if openProf and openProf ~= "" and openProf ~= recipe.profession then
            return false, "wrong_profession"
        end
    end
    if C_TradeSkillUI and C_TradeSkillUI.GetRecipeInfo and recipe.recipeID and not recipe.index then
        local info = C_TradeSkillUI.GetRecipeInfo(recipe.recipeID)
        if not info or not info.learned then
            return false, "wrong_profession"
        end
        if (info.numAvailable or 0) < 1 and not info.craftable then
            return false, "missing_reagents"
        end
        -- Check actual reagent counts in bags so we never fire a failed craft
        if recipe.reagents then
            for _, reg in ipairs(recipe.reagents) do
                if Compat.GetItemCount(reg.itemID, false) < (reg.count or 1) then
                    return false, "missing_reagents"
                end
            end
        end
    elseif recipe.reagents then
        for _, reg in ipairs(recipe.reagents) do
            if Compat.GetItemCount(reg.itemID, false) < (reg.count or 1) then
                return false, "missing_reagents"
            end
        end
    end
    return true, nil
end

function Compat.CraftRecipe(recipe, count)
    count = count or 1
    if not recipe then
        return false
    end
    if C_TradeSkillUI and C_TradeSkillUI.CraftRecipe and recipe.recipeID and not recipe.index then
        C_TradeSkillUI.CraftRecipe(recipe.recipeID, count)
        return true
    elseif DoTradeSkill and recipe.index then
        DoTradeSkill(recipe.index, count)
        return true
    end
    return false
end

function Compat.IsSpellKnown(spellID)
    if not spellID then
        return false
    end
    if C_SpellBook and C_SpellBook.IsSpellInSpellBook then
        local ok, known = pcall(C_SpellBook.IsSpellInSpellBook, spellID)
        if ok and known then
            return true
        end
    end
    if C_SpellBook and C_SpellBook.IsSpellKnown then
        local ok, known = pcall(C_SpellBook.IsSpellKnown, spellID)
        if ok and known then
            return true
        end
    end
    if IsPlayerSpell and IsPlayerSpell(spellID) then
        return true
    end
    if IsSpellKnown and IsSpellKnown(spellID) then
        return true
    end
    return false
end

local cachedHasEnchanting = nil
local cachedHasCooking = nil
local cachedPlayerProfs = nil
local cachedProfSignature = nil

local SKILL_LINE_TO_PROF = {
    [129] = "first aid",
    [164] = "blacksmithing",
    [165] = "leatherworking",
    [171] = "alchemy",
    [182] = "herbalism",
    [185] = "cooking",
    [186] = "mining",
    [197] = "tailoring",
    [202] = "engineering",
    [333] = "enchanting",
    [356] = "fishing",
    [393] = "skinning",
    [755] = "jewelcrafting",
    [773] = "inscription",
}

function Compat.InvalidateProfessionCache()
    cachedHasEnchanting = nil
    cachedHasCooking = nil
    cachedPlayerProfs = nil
    cachedProfSignature = nil
end

function Compat.NormalizeProfessionKey(profName)
    if type(profName) ~= "string" then
        return nil
    end
    local norm = string.lower(profName:match("^%s*(.-)%s*$") or "")
    if norm == "" then
        return nil
    end
    if norm == "smelting" then
        return "mining"
    end
    if Compat.IsCookingProfessionName(profName) then
        return "cooking"
    end
    return norm
end

function Compat.GetPlayerProfessionsMap()
    if cachedPlayerProfs ~= nil then
        return cachedPlayerProfs
    end
    local map = {}
    local function addKey(k)
        if k and k ~= "" then
            map[k] = true
        end
    end

    if GetProfessions and GetProfessionInfo then
        local p1, p2, p3, p4, p5 = GetProfessions()
        local slots = { p1, p2, p3, p4, p5 }
        for i = 1, 5 do
            local idx = slots[i]
            if idx then
                local name, _, _, _, _, _, skillLine = GetProfessionInfo(idx)
                if skillLine and SKILL_LINE_TO_PROF[skillLine] then
                    addKey(SKILL_LINE_TO_PROF[skillLine])
                end
                addKey(Compat.NormalizeProfessionKey(name))
            end
        end
    end

    if GetNumSkillLines and GetSkillLineInfo then
        local num = GetNumSkillLines() or 0
        for i = 1, num do
            local name, isHeader = GetSkillLineInfo(i)
            if not isHeader and name then
                addKey(Compat.NormalizeProfessionKey(name))
            end
        end
    end

    if Compat.IsSpellKnown(13262) then addKey("enchanting") end
    if Compat.IsSpellKnown(2656) then addKey("mining") end
    if Compat.IsSpellKnown(818) or Compat.IsSpellKnown(2550) then addKey("cooking") end
    if Compat.IsSpellKnown(3273) or Compat.IsSpellKnown(3274) or Compat.IsSpellKnown(7924) or Compat.IsSpellKnown(10846) then
        addKey("first aid")
    end

    if not Compat.IsTradeSkillForeign() then
        local openProf = Compat.GetCurrentProfessionInfo()
        addKey(Compat.NormalizeProfessionKey(openProf))
    end

    cachedPlayerProfs = map
    return map
end

function Compat.GetPlayerProfessionsSignature()
    if cachedProfSignature ~= nil then
        return cachedProfSignature
    end
    local map = Compat.GetPlayerProfessionsMap()
    local keys = {}
    for k in pairs(map) do
        keys[#keys + 1] = k
    end
    table.sort(keys)
    cachedProfSignature = table.concat(keys, "|")
    return cachedProfSignature
end

function Compat.PlayerHasProfession(profName)
    local key = Compat.NormalizeProfessionKey(profName)
    if not key then
        return false
    end
    local map = Compat.GetPlayerProfessionsMap()
    return map[key] == true
end

function Compat.IsCookingProfessionName(profName)
    if type(profName) ~= "string" or profName == "" then
        return false
    end
    if PROFESSIONS_COOKING and string.find(profName, PROFESSIONS_COOKING, 1, true) then
        return true
    end
    return string.find(string.lower(profName), "cooking", 1, true) ~= nil
end

function Compat.PlayerHasEnchanting()
    if cachedHasEnchanting ~= nil then
        return cachedHasEnchanting
    end
    -- Disenchant spell (13262) is learned automatically with Enchanting
    if Compat.IsSpellKnown(13262) then
        cachedHasEnchanting = true
        return true
    end
    if GetProfessions and GetProfessionInfo then
        local p1, p2 = GetProfessions()
        if p1 then
            local name, _, _, _, _, _, skillLine = GetProfessionInfo(p1)
            if skillLine == 333 or name == "Enchanting" then
                cachedHasEnchanting = true
                return true
            end
        end
        if p2 then
            local name, _, _, _, _, _, skillLine = GetProfessionInfo(p2)
            if skillLine == 333 or name == "Enchanting" then
                cachedHasEnchanting = true
                return true
            end
        end
    end
    cachedHasEnchanting = false
    return false
end

function Compat.PlayerHasCooking()
    if cachedHasCooking ~= nil then
        return cachedHasCooking
    end
    -- Basic Campfire (818) & Classic Cooking apprentice/journeyman/expert/artisan spells
    if Compat.IsSpellKnown(818) or Compat.IsSpellKnown(2550) or Compat.IsSpellKnown(3102) or Compat.IsSpellKnown(3413) or Compat.IsSpellKnown(18260) then
        cachedHasCooking = true
        return true
    end
    if GetProfessions and GetProfessionInfo then
        local p1, p2, p3, p4, p5 = GetProfessions()
        local slots = { p5, p1, p2, p3, p4 }
        for i = 1, 5 do
            local idx = slots[i]
            if idx then
                local name, _, _, _, _, _, skillLine = GetProfessionInfo(idx)
                if skillLine == 185 or Compat.IsCookingProfessionName(name) then
                    cachedHasCooking = true
                    return true
                end
            end
        end
    end
    if GetNumSkillLines and GetSkillLineInfo then
        local num = GetNumSkillLines() or 0
        for i = 1, num do
            local name, isHeader = GetSkillLineInfo(i)
            if not isHeader and Compat.IsCookingProfessionName(name) then
                cachedHasCooking = true
                return true
            end
        end
    end
    local openProf = Compat.GetCurrentProfessionInfo()
    if Compat.IsCookingProfessionName(openProf) then
        cachedHasCooking = true
        return true
    end
    cachedHasCooking = false
    return false
end
