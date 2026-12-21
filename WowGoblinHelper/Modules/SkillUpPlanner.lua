local _, ns = ...
local WGH = ns.WGH

local SkillUpPlanner = WGH:RegisterModule("SkillUpPlanner", {})

local MAX_FOREVER_PROFESSION_CAP = 300

local SKILLUP_CHANCE = {
    optimal = 1.00, -- Orange
    medium  = 0.55, -- Yellow
    easy    = 0.25, -- Green
}

local DIFF_LABEL = {
    optimal = "|cffff8040Orange 100%|r",
    medium  = "|cffffff00Yellow 55%|r",
    easy    = "|cff40bf40Green 25%|r",
}

function SkillUpPlanner:GetDifficultyLabel(difficulty)
    return DIFF_LABEL[difficulty] or "|cff888888Grey|r"
end

-- Returns "MAXED" (e.g. 300/300 or racial 315/315), "TIER_CAPPED" (e.g. 75/75, 150/150, 225/225), or "ACTIVE"
function SkillUpPlanner:GetCapState(skill, maxSkill)
    skill = tonumber(skill) or 0
    maxSkill = tonumber(maxSkill) or 0
    if maxSkill <= 0 or skill < maxSkill then
        return "ACTIVE"
    end
    if maxSkill >= MAX_FOREVER_PROFESSION_CAP then
        return "MAXED"
    end
    return "TIER_CAPPED"
end

-- Pure skill-up cost ranking
-- useNetAfterResale: if true, subtracts max(AH net resale, NPC vendor sell value)
function SkillUpPlanner:BuildPlan(recipes, priceFn, recipeMap, useNetAfterResale)
    local crafting = WGH:GetModule("Crafting")
    if not crafting or not recipes then
        return {}
    end

    local results = {}
    for _, recipe in ipairs(recipes) do
        local chance = SKILLUP_CHANCE[recipe.difficulty]
        if chance then
            local eval = crafting:EvaluateRecipe(recipe, priceFn, recipeMap)
            if eval and eval.craftCost ~= nil and (eval.craftCost > 0 or eval.hasBoPReagents) then
                local resale = 0
                local resaleSource = nil
                if useNetAfterResale then
                    local ahNet = (eval.ahNet and eval.ahNet > 0) and eval.ahNet or 0
                    local vendVal = (eval.vendorValue and eval.vendorValue > 0) and eval.vendorValue or 0
                    if ahNet >= vendVal and ahNet > 0 then
                        resale = ahNet
                        resaleSource = "AH"
                    elseif vendVal > 0 then
                        resale = vendVal
                        resaleSource = "VENDOR"
                    end
                end
                local effectiveCost = eval.craftCost - resale
                local costPerPoint = WGH.Utils.Round(effectiveCost / chance)
                results[#results + 1] = {
                    recipe = recipe,
                    difficulty = recipe.difficulty,
                    chance = chance,
                    craftCost = eval.craftCost,
                    hasBoPReagents = eval.hasBoPReagents,
                    excludedBoP = eval.excludedBoP,
                    ahNet = eval.ahNet,
                    vendorValue = eval.vendorValue,
                    resaleSource = resaleSource,
                    effectiveCost = effectiveCost,
                    netPerCraft = -effectiveCost,
                    costPerPoint = costPerPoint,
                    netPerPoint = -costPerPoint,
                }
            end
        end
    end

    table.sort(results, function(a, b)
        if a.costPerPoint ~= b.costPerPoint then
            return a.costPerPoint < b.costPerPoint
        end
        return a.chance > b.chance
    end)

    return results
end

function SkillUpPlanner:GetPlanForActiveProfession(useNetAfterResale)
    local crafting = WGH:GetModule("Crafting")
    local pricing = WGH:GetModule("Pricing")
    local _, skill, maxSkill = WGH.Compat.GetCurrentProfessionInfo()
    local capState = self:GetCapState(skill, maxSkill)
    if not crafting or not pricing or capState == "MAXED" then
        return {}, capState, skill, maxSkill
    end
    local recipes = crafting:GetActiveRecipes()
    local recipeMap = crafting:GetRecipeMap()
    return self:BuildPlan(recipes, crafting.BestPriceLookup, recipeMap, useNetAfterResale), capState, skill, maxSkill
end
