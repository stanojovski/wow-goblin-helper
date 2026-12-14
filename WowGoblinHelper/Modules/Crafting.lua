local _, ns = ...
local WGH = ns.WGH

local Crafting = WGH:RegisterModule("Crafting", {})

local MAX_SUBCRAFT_DEPTH = 4
local activeRecipes = {}
local craftCostCache = {}
local craftCostCacheVersion = -1
local recipeMapByDB = setmetatable({}, { __mode = "k" })

local VS = WGH.VendorSupplies or {}
local VENDOR_REAGENT_PRICES = VS.PRICES or {}
local VENDOR_SUPPLY_SOURCES = VS.SOURCES or {}
local ALLIANCE_ONLY_SUPPLIES = VS.ALLIANCE_ONLY or {}
local HORDE_ONLY_SUPPLIES = VS.HORDE_ONLY or {}

Crafting.VENDOR_REAGENT_PRICES = VENDOR_REAGENT_PRICES
Crafting.VENDOR_SUPPLY_SOURCES = VENDOR_SUPPLY_SOURCES

function Crafting:GetVendorReagentPrice(itemID, ignoreBartering)
    local base = itemID and VENDOR_REAGENT_PRICES[itemID] or nil
    if not base then
        return nil
    end
    local playerFaction = UnitFactionGroup and UnitFactionGroup("player") or nil
    if playerFaction == "Horde" and ALLIANCE_ONLY_SUPPLIES[itemID] then
        return nil
    elseif playerFaction == "Alliance" and HORDE_ONLY_SUPPLIES[itemID] then
        return nil
    end
    -- Cross-check against WoW's exact client item sellback price (4x sellPrice) when cached,
    -- protecting against any Forever Classic+ vendor price adjustments!
    if WGH.Compat and WGH.Compat.GetItemInfoCached then
        local _, _, _, _, _, _, _, _, _, _, vp = WGH.Compat.GetItemInfoCached(itemID)
        if vp and vp > 0 and (vp * 4) > base then
            base = vp * 4
        end
    end
    if ignoreBartering or not (WGH.Compat and WGH.Compat.GetBarteringMultiplier) then
        return base
    end
    local mult = WGH.Compat.GetBarteringMultiplier()
    if mult >= 0.999 then
        return base
    end
    return math.max(1, math.floor((base * mult) + 0.0001))
end

function Crafting:GetVendorSupplySource(itemID)
    if not itemID or not VENDOR_REAGENT_PRICES[itemID] then
        return nil
    end
    return VENDOR_SUPPLY_SOURCES[itemID] or "Cooking / Innkeeper"
end

function Crafting:GetAllVendorSupplies()
    return VENDOR_REAGENT_PRICES
end

function Crafting:InvalidateCostCache()
    craftCostCacheVersion = -1
end

function Crafting:InvalidateRecipeMap()
    for k in pairs(recipeMapByDB) do
        recipeMapByDB[k] = nil
    end
end

local function BestPriceLookup(id)
    local pricing = WGH:GetModule("Pricing")
    return (pricing and pricing.BestPriceLookup and pricing.BestPriceLookup(id)) or nil
end
Crafting.BestPriceLookup = BestPriceLookup

function Crafting:IsCookingRecipe(recipe)
    if type(recipe) ~= "table" then
        return false
    end
    if recipe.isCooking == true then
        return true
    end
    return (WGH.Compat and WGH.Compat.IsCookingProfessionName and WGH.Compat.IsCookingProfessionName(recipe.profession)) or false
end

function Crafting:GetRecipeYieldMultiplier(recipe)
    if self:IsCookingRecipe(recipe) and WGH.Compat and WGH.Compat.GetMasterChefMultiplier then
        return WGH.Compat.GetMasterChefMultiplier()
    end
    return 1.00
end

function Crafting:OnEnable()
    local E = WGH.Events
    E:Register("TRADE_SKILL_SHOW", self, self.OnTradeSkillUpdate)
    E:Register("TRADE_SKILL_LIST_UPDATE", self, self.OnTradeSkillUpdate)
    E:Register("TRADE_SKILL_DATA_SOURCE_CHANGED", self, self.OnTradeSkillUpdate)
    E:Register("PLAYER_ENTERING_WORLD", self, self.OnBarteringCheck)
    E:Register("TRAIT_CONFIG_UPDATED", self, self.OnBarteringCheck)
    E:Register("SPELLS_CHANGED", self, self.OnBarteringCheck)
    E:Register("SKILL_LINES_CHANGED", self, self.OnBarteringCheck)
end

function Crafting:OnBarteringCheck()
    if WGH.Compat and WGH.Compat.InvalidateProfessionCache then
        WGH.Compat.InvalidateProfessionCache()
    end
    local prevBart = WGH.Compat.GetDetectedBarteringRank and WGH.Compat.GetDetectedBarteringRank() or 0
    local nowBart = WGH.Compat.DetectBarteringRank and WGH.Compat.DetectBarteringRank() or 0
    local prevChef = WGH.Compat.GetDetectedMasterChefRank and WGH.Compat.GetDetectedMasterChefRank() or 0
    local nowChef = WGH.Compat.DetectMasterChefRank and WGH.Compat.DetectMasterChefRank() or 0

    if nowBart ~= prevBart or nowChef ~= prevChef then
        self:InvalidateCostCache()
        if nowBart ~= prevBart then
            local arb = WGH:GetModule("Arbitrage")
            if arb and arb.InvalidateCache then
                arb:InvalidateCache()
            end
        end
        local prof = WGH:GetModule("Professions")
        if prof then
            if prof.GetPanel and prof:GetPanel() and prof:GetPanel():IsShown() and prof.RefreshActiveTab then
                prof:RefreshActiveTab()
            end
            if prof.RefreshCurrentInlineRecipe then
                prof:RefreshCurrentInlineRecipe()
            end
        end
    end
end

function Crafting:OnDisable()
    WGH.Events:UnregisterAll(self)
end

function Crafting:OnTradeSkillUpdate()
    self:ScanCurrentProfession()
end

function Crafting:ScanCurrentProfession()
    local recipes = WGH.Compat.GetAllRecipes()
    if not recipes or #recipes == 0 then
        return activeRecipes
    end
    activeRecipes = recipes
    craftCostCacheVersion = -1

    local realmDB = WGH.Database:GetRealmDB()
    if realmDB then
        realmDB.recipesBySpell = realmDB.recipesBySpell or {}
        local outMap = self:GetRecipeMap()
        for _, r in ipairs(recipes) do
            if r.reagents and #r.reagents > 0 then
                local saved = {
                    recipeID = r.recipeID,
                    name = r.name,
                    profession = r.profession,
                    isCooking = r.isCooking or nil,
                    outputItemID = r.outputItemID,
                    outputCount = r.outputCount or 1,
                    reagents = r.reagents,
                }
                local sid = r.recipeID or (r.outputItemID and (1000000 + r.outputItemID)) or nil
                if sid then
                    realmDB.recipesBySpell[sid] = saved
                end
                if r.outputItemID then
                    outMap[r.outputItemID] = saved
                    if not WGH.Compat.IsItemCached(r.outputItemID) then
                        WGH.Compat.RequestLoadItemData(r.outputItemID)
                    end
                end
            end
        end
    end

    local ledger = WGH:GetModule("Ledger")
    if ledger and ledger.InvalidateRecipeLookup then
        ledger:InvalidateRecipeLookup()
    end

    return activeRecipes
end

function Crafting:GetActiveRecipes()
    return activeRecipes
end

-- In-memory outputItemID -> recipe index rebuilt from persisted `recipesBySpell` (<0.1ms, zero duplicate SavedVariables!)
function Crafting:GetRecipeMap()
    local realmDB = WGH.Database:GetRealmDB()
    if not realmDB then
        return {}
    end
    local cached = recipeMapByDB[realmDB]
    if not cached then
        cached = {}
        if type(realmDB.recipesBySpell) == "table" then
            for _, r in pairs(realmDB.recipesBySpell) do
                if type(r) == "table" and r.outputItemID then
                    cached[r.outputItemID] = r
                end
            end
        end
        recipeMapByDB[realmDB] = cached
    end
    return cached
end

-- Pure recursive cost resolver: compares NPC Vendor vs AH Buy vs Sub-Craft from raw mats
-- Returns: unitCost (or nil), method ("VENDOR"|"BUY"|"CRAFT"|nil), savingsPerUnit, subRecipe
function Crafting:ResolveReagentCost(itemID, priceFn, recipeMap, depth, visited)
    depth = depth or 0
    visited = visited or {}

    local vendorBuy = self:GetVendorReagentPrice(itemID)
    local buyPrice, buyMethod = nil, nil

    if vendorBuy then
        buyPrice = vendorBuy
        buyMethod = "VENDOR"
    else
        local ahPrice = priceFn and priceFn(itemID) or nil
        if ahPrice then
            buyPrice = ahPrice
            buyMethod = "BUY"
        end
    end

    local subRecipe = (depth < MAX_SUBCRAFT_DEPTH and not visited[itemID] and recipeMap) and recipeMap[itemID] or nil

    local craftUnitCost = nil
    if subRecipe and subRecipe.reagents and #subRecipe.reagents > 0 then
        visited[itemID] = true
        local total = 0
        local valid = true
        for _, reg in ipairs(subRecipe.reagents) do
            local rCost = self:ResolveReagentCost(reg.itemID, priceFn, recipeMap, depth + 1, visited)
            if not rCost then
                valid = false
                break
            end
            total = total + (rCost * (reg.count or 1))
        end
        visited[itemID] = nil

        if valid and total > 0 then
            local baseYield = (subRecipe.outputCount and subRecipe.outputCount > 0) and subRecipe.outputCount or 1
            local yield = baseYield * self:GetRecipeYieldMultiplier(subRecipe)
            craftUnitCost = WGH.Utils.Round(total / yield)
        end
    end

    if craftUnitCost and buyPrice then
        if craftUnitCost < buyPrice then
            return craftUnitCost, "CRAFT", (buyPrice - craftUnitCost), subRecipe
        else
            return buyPrice, buyMethod, 0, nil
        end
    elseif craftUnitCost then
        return craftUnitCost, "CRAFT", 0, subRecipe
    elseif buyPrice then
        return buyPrice, buyMethod, 0, nil
    end

    return nil, nil, 0, nil
end

-- Pure deterministic recipe profit evaluator (supports both item-producing recipes and Enchanting spell recipes)
function Crafting:EvaluateRecipe(recipe, priceFn, recipeMap)
    if not recipe or not recipe.reagents then
        return nil
    end
    recipeMap = recipeMap or self:GetRecipeMap()

    local totalCost = 0
    local missingPriceCount = 0
    local subCrafts = {}
    local breakdown = {}

    local visited = {}
    if recipe.outputItemID then
        visited[recipe.outputItemID] = true
    end

    for _, reg in ipairs(recipe.reagents) do
        local qty = reg.count or 1
        local unitCost, method, savings, subRecipe =
            self:ResolveReagentCost(reg.itemID, priceFn, recipeMap, 1, visited)
        if unitCost then
            totalCost = totalCost + (unitCost * qty)
        else
            missingPriceCount = missingPriceCount + 1
        end
        local cachedName = WGH.Compat.GetItemInfoCached(reg.itemID)
        if not cachedName then
            WGH.Compat.RequestLoadItemData(reg.itemID)
        end
        if method == "CRAFT" and savings and savings > 0 then
            local rName = cachedName or reg.name or (subRecipe and subRecipe.name) or ("Item " .. reg.itemID)
            subCrafts[#subCrafts + 1] = {
                itemID = reg.itemID,
                name = rName,
                qty = qty,
                totalSavings = savings * qty,
            }
        end
        local bName = cachedName or reg.name or ("Item " .. reg.itemID)
        breakdown[#breakdown + 1] = {
            itemID = reg.itemID,
            name = bName,
            count = qty,
            unitCost = unitCost,
            totalCost = unitCost and (unitCost * qty) or nil,
            method = method or "MISSING",
        }
    end

    local baseOutCount = (recipe.outputCount and recipe.outputCount > 0) and recipe.outputCount or 1
    local yieldMult = self:GetRecipeYieldMultiplier(recipe)
    local outCount = baseOutCount * yieldMult
    local bonusYieldPct = (yieldMult > 1.001) and WGH.Utils.Round((yieldMult - 1) * 100) or 0
    local outUnitPrice = recipe.outputItemID and priceFn and priceFn(recipe.outputItemID) or nil
    local ahValue = outUnitPrice and WGH.Utils.Round(outUnitPrice * outCount) or nil
    local ahNet = ahValue and WGH.Utils.Round(ahValue * 0.95) or nil -- 5% AH cut

    local vendorValue = nil
    if recipe.outputItemID then
        local _, _, _, _, _, _, _, _, _, _, unitVendorSell = WGH.Compat.GetItemInfoCached(recipe.outputItemID)
        if unitVendorSell and unitVendorSell > 0 then
            vendorValue = WGH.Utils.Round(unitVendorSell * outCount)
        end
    end

    local netProfit = nil
    local marginPct = nil
    if ahNet and missingPriceCount == 0 and totalCost > 0 then
        netProfit = ahNet - totalCost
        marginPct = netProfit / totalCost
    end

    return {
        recipe = recipe,
        craftCost = (missingPriceCount == 0) and totalCost or nil,
        craftCostPerUnit = (missingPriceCount == 0 and totalCost > 0) and WGH.Utils.Round(totalCost / outCount) or nil,
        expectedOutput = outCount,
        bonusYieldPct = bonusYieldPct,
        ahValue = ahValue,
        ahNet = ahNet,
        vendorValue = vendorValue,
        netProfit = netProfit,
        marginPct = marginPct,
        missingPriceCount = missingPriceCount,
        subCrafts = subCrafts,
        breakdown = breakdown,
    }
end

-- Hook called by Tooltips.lua — cached per pricing version
function Crafting:GetCraftCostForItem(itemID)
    if not itemID then
        return nil
    end
    local pricing = WGH:GetModule("Pricing")
    if not pricing then
        return nil
    end
    local ver = pricing.dataVersion or 0
    if craftCostCacheVersion ~= ver then
        WGH.Utils.Wipe(craftCostCache)
        craftCostCacheVersion = ver
    end

    local cached = craftCostCache[itemID]
    if cached ~= nil then
        return cached ~= false and cached or nil
    end

    local recipeMap = self:GetRecipeMap()
    local recipe = recipeMap[itemID]
    if not recipe then
        craftCostCache[itemID] = false
        return nil
    end
    local eval = self:EvaluateRecipe(recipe, BestPriceLookup, recipeMap)
    local cost = eval and eval.craftCostPerUnit or nil
    craftCostCache[itemID] = cost or false
    return cost
end

function Crafting:EvaluateActiveRecipes()
    local pricing = WGH:GetModule("Pricing")
    if not pricing then
        return {}
    end
    local recipeMap = self:GetRecipeMap()

    local evaluated = {}
    for _, recipe in ipairs(activeRecipes) do
        local ev = self:EvaluateRecipe(recipe, BestPriceLookup, recipeMap)
        if ev then
            evaluated[#evaluated + 1] = ev
        end
    end

    table.sort(evaluated, function(a, b)
        local pa = a.netProfit or -999999999
        local pb = b.netProfit or -999999999
        if pa ~= pb then
            return pa > pb
        end
        return (a.recipe.name or "") < (b.recipe.name or "")
    end)

    return evaluated
end
