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
                                    local rName = Compat.GetItemInfoCached(rID)
                                    if not rName then
                                        Compat.RequestLoadItemData(rID)
                                    end
                                    reagents[#reagents + 1] = {
                                        itemID = rID,
                                        name = rName or ("Item " .. rID),
                                        count = slot.quantityRequired or 1,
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

local cachedHasEnchanting = nil
local cachedHasCooking = nil

function Compat.InvalidateProfessionCache()
    cachedHasEnchanting = nil
    cachedHasCooking = nil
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
            if aName and (not issecretvalue or not issecretvalue(aName)) and aName == targetName then
                local apps = aura.applications
                if type(apps) == "number" and (not issecretvalue or not issecretvalue(apps)) and apps > 1 then
                    return math.max(1, math.min(maxRank, math.floor(apps)))
                end
                local pts = aura.points
                local pct = (type(pts) == "table" and type(pts[1]) == "number") and math.abs(pts[1]) or nil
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
