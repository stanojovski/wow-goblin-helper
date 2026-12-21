local _, ns = ...
local WGH = ns.WGH

local Crafting = WGH:RegisterModule("Crafting", {})

local MAX_SUBCRAFT_DEPTH = 4
Crafting.MAX_SUBCRAFT_DEPTH = MAX_SUBCRAFT_DEPTH
local activeRecipes = {}
local lastKnownProfSig = nil
local recipeMapByDB = setmetatable({}, { __mode = "k" })

Crafting.costVersion = 0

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
    self.costVersion = (self.costVersion or 0) + 1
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
    local nowProfSig = WGH.Compat.GetPlayerProfessionsSignature and WGH.Compat.GetPlayerProfessionsSignature() or ""
    local profChanged = (lastKnownProfSig ~= nil and nowProfSig ~= lastKnownProfSig)
    lastKnownProfSig = nowProfSig

    if nowBart ~= prevBart or nowChef ~= prevChef or profChanged then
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
    if self.ResetFastSolverState then
        self:ResetFastSolverState()
    end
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
    self:InvalidateCostCache()

    local realmDB = WGH.Database:GetRealmDB()
    if realmDB then
        realmDB.recipesBySpell = realmDB.recipesBySpell or {}
        local isForeign = WGH.Compat.IsTradeSkillForeign and WGH.Compat.IsTradeSkillForeign() or false
        local charKey = (not isForeign and WGH.Compat.GetCharacterKey) and WGH.Compat.GetCharacterKey() or nil
        local openProfKey = (charKey and recipes[1] and recipes[1].profession and WGH.Compat.NormalizeProfessionKey)
            and WGH.Compat.NormalizeProfessionKey(recipes[1].profession) or nil
        if charKey and openProfKey then
            realmDB.ownScannedProfs = realmDB.ownScannedProfs or {}
            realmDB.ownScannedProfs[charKey] = realmDB.ownScannedProfs[charKey] or {}
            realmDB.ownScannedProfs[charKey][openProfKey] = true
            for _, existingRec in pairs(realmDB.recipesBySpell) do
                if type(existingRec) == "table" and existingRec.learnedChars and existingRec.learnedChars[charKey] then
                    local exKey = WGH.Compat.NormalizeProfessionKey(existingRec.profession)
                    if exKey == openProfKey then
                        existingRec.learnedChars[charKey] = nil
                    end
                end
            end
        end

        local outMap = self:GetRecipeMap()
        for _, r in ipairs(recipes) do
            if r.reagents and #r.reagents > 0 then
                local sid = r.recipeID or (r.outputItemID and (1000000 + r.outputItemID)) or nil
                local prevSaved = sid and realmDB.recipesBySpell[sid] or nil
                local learnedChars = (type(prevSaved) == "table" and type(prevSaved.learnedChars) == "table") and prevSaved.learnedChars or nil
                if charKey then
                    learnedChars = learnedChars or {}
                    learnedChars[charKey] = true
                end
                local saved = {
                    recipeID = r.recipeID,
                    name = r.name,
                    profession = r.profession,
                    isCooking = r.isCooking or nil,
                    outputItemID = r.outputItemID,
                    outputCount = r.outputCount or 1,
                    reagents = r.reagents,
                    learnedChars = learnedChars,
                }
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

function Crafting.GetCachedBindType(itemID)
    if not itemID or not (WGH.Compat and WGH.Compat.GetItemInfoCached) then
        return nil
    end
    local name, _, _, _, _, _, _, _, _, _, _, _, _, bindType = WGH.Compat.GetItemInfoCached(itemID)
    if not name then
        return nil
    end
    return bindType
end

function Crafting.IsBindOnPickupType(bindType)
    return bindType == 1 or bindType == 4
end

-- Returns true ONLY when the active character actually owns `subRecipe.profession` (and learned the recipe if scanned).
-- Top-level recipes in /wgh items continue using all scanned recipes, while sub-crafts strictly require personal capability!
function Crafting:CanPlayerSubCraft(subRecipe, charKey)
    if type(subRecipe) ~= "table" then
        return false
    end
    local prof = subRecipe.profession
    if not prof or prof == "" then
        return true
    end
    if not (WGH.Compat and WGH.Compat.PlayerHasProfession and WGH.Compat.PlayerHasProfession(prof)) then
        return false
    end
    charKey = charKey or (WGH.Compat and WGH.Compat.GetCharacterKey and WGH.Compat.GetCharacterKey()) or nil
    if charKey and WGH.Compat.NormalizeProfessionKey then
        local realmDB = WGH.Database and WGH.Database:GetRealmDB()
        local profKey = WGH.Compat.NormalizeProfessionKey(prof)
        local ownMap = realmDB and realmDB.ownScannedProfs and realmDB.ownScannedProfs[charKey] or nil
        if ownMap and profKey and ownMap[profKey] then
            return (type(subRecipe.learnedChars) == "table" and subRecipe.learnedChars[charKey] == true) or false
        end
    end
    return true
end

-- Pure recursive cost resolver: compares NPC Vendor vs AH Buy vs Sub-Craft from raw mats (and detects self-farmed BoP mats)
-- Returns: unitCost (or nil), method ("VENDOR"|"BUY"|"CRAFT"|"BOP"|nil), savingsPerUnit, subRecipe, hasBoP
function Crafting:ResolveReagentCost(itemID, priceFn, recipeMap, depth, visited, bindTypeFn)
    depth = depth or 0
    visited = visited or {}
    bindTypeFn = bindTypeFn or Crafting.GetCachedBindType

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
    if subRecipe and not self:CanPlayerSubCraft(subRecipe) then
        subRecipe = nil
    end

    local craftUnitCost = nil
    local subHasBoP = false
    if subRecipe and subRecipe.reagents and #subRecipe.reagents > 0 then
        visited[itemID] = true
        local total = 0
        local valid = true
        for _, reg in ipairs(subRecipe.reagents) do
            local rCost, _, _, _, rBoP = self:ResolveReagentCost(reg.itemID, priceFn, recipeMap, depth + 1, visited, bindTypeFn)
            if rCost == nil then
                valid = false
                break
            end
            if rBoP then
                subHasBoP = true
            end
            total = total + (rCost * (reg.count or 1))
        end
        visited[itemID] = nil

        if valid and (total > 0 or subHasBoP) then
            local baseYield = (subRecipe.outputCount and subRecipe.outputCount > 0) and subRecipe.outputCount or 1
            local yield = baseYield * self:GetRecipeYieldMultiplier(subRecipe)
            craftUnitCost = WGH.Utils.Round(total / yield)
        end
    end

    if craftUnitCost ~= nil and buyPrice then
        -- Never suggest burning a BoP sub-reagent when the intermediate reagent is directly buyable for gold!
        if not subHasBoP and craftUnitCost < buyPrice then
            return craftUnitCost, "CRAFT", (buyPrice - craftUnitCost), subRecipe, false
        else
            return buyPrice, buyMethod, 0, nil, false
        end
    elseif craftUnitCost ~= nil then
        return craftUnitCost, "CRAFT", 0, subRecipe, subHasBoP
    elseif buyPrice then
        return buyPrice, buyMethod, 0, nil, false
    end

    local bindType = bindTypeFn and bindTypeFn(itemID) or nil
    if Crafting.IsBindOnPickupType(bindType) then
        return 0, "BOP", 0, nil, true
    end

    return nil, nil, 0, nil, false
end

local function CollectBoPLeafReagents(self, subRecipe, craftsMult, priceFn, recipeMap, bindTypeFn, depth, visited, outBoPMap, outBoPOrder)
    if not subRecipe or not subRecipe.reagents or depth > MAX_SUBCRAFT_DEPTH then
        return
    end
    for _, reg in ipairs(subRecipe.reagents) do
        local qty = (reg.count or 1) * craftsMult
        local _, method, _, nestedSub, hasBoP = self:ResolveReagentCost(reg.itemID, priceFn, recipeMap, depth, visited, bindTypeFn)
        if method == "BOP" then
            local rec = outBoPMap[reg.itemID]
            if not rec then
                local cName, cLink = WGH.Compat.GetItemInfoCached(reg.itemID)
                rec = {
                    itemID = reg.itemID,
                    name = cName or reg.name or ("Item " .. reg.itemID),
                    itemLink = cLink,
                    count = 0,
                }
                outBoPMap[reg.itemID] = rec
                outBoPOrder[#outBoPOrder + 1] = rec
            end
            rec.count = rec.count + qty
        elseif method == "CRAFT" and hasBoP and nestedSub and not visited[reg.itemID] then
            local yield = (nestedSub.outputCount and nestedSub.outputCount > 0) and nestedSub.outputCount or 1
            visited[reg.itemID] = true
            CollectBoPLeafReagents(self, nestedSub, math.ceil(qty / yield), priceFn, recipeMap, bindTypeFn, depth + 1, visited, outBoPMap, outBoPOrder)
            visited[reg.itemID] = nil
        end
    end
end

-- Pure deterministic recipe profit evaluator (supports item crafts, Enchanting spells, and BoP-reagent recipes)
function Crafting:EvaluateRecipe(recipe, priceFn, recipeMap, bindTypeFn)
    if not recipe or not recipe.reagents then
        return nil
    end
    recipeMap = recipeMap or self:GetRecipeMap()
    bindTypeFn = bindTypeFn or Crafting.GetCachedBindType

    local totalCost = 0
    local missingPriceCount = 0
    local uncachedReagentCount = 0
    local subCrafts = {}
    local breakdown = {}
    local excludedBoP = {}
    local bopByID = {}

    local visited = {}
    if recipe.outputItemID then
        visited[recipe.outputItemID] = true
    end

    for _, reg in ipairs(recipe.reagents) do
        local qty = reg.count or 1
        local cachedName, cachedLink, _, _, _, _, _, _, _, _, _, _, _, cachedBind = WGH.Compat.GetItemInfoCached(reg.itemID)
        if cachedName then
            if reg.isBoP == nil then
                reg.isBoP = Crafting.IsBindOnPickupType(cachedBind)
            end
            if not reg.name or reg.name:find("^Item %d+$") then
                reg.name = cachedName
            end
        else
            self:EnqueueReagentWarmup(reg.itemID)
        end
        local bName = cachedName or reg.name or ("Item " .. reg.itemID)

        local unitCost, method, savings, subRecipe, regHasBoP =
            self:ResolveReagentCost(reg.itemID, priceFn, recipeMap, 1, visited, bindTypeFn)
        if method == "BOP" then
            local rec = bopByID[reg.itemID]
            if not rec then
                rec = { itemID = reg.itemID, name = bName, itemLink = cachedLink, count = 0 }
                bopByID[reg.itemID] = rec
                excludedBoP[#excludedBoP + 1] = rec
            end
            rec.count = rec.count + qty
        elseif unitCost ~= nil then
            totalCost = totalCost + (unitCost * qty)
            if method == "CRAFT" and regHasBoP and subRecipe then
                local yield = (subRecipe.outputCount and subRecipe.outputCount > 0) and subRecipe.outputCount or 1
                visited[reg.itemID] = true
                CollectBoPLeafReagents(self, subRecipe, math.ceil(qty / yield), priceFn, recipeMap, bindTypeFn, 2, visited, bopByID, excludedBoP)
                visited[reg.itemID] = nil
            end
        else
            missingPriceCount = missingPriceCount + 1
            if not cachedName and bindTypeFn == Crafting.GetCachedBindType then
                uncachedReagentCount = uncachedReagentCount + 1
            end
        end

        if method == "CRAFT" and savings and savings > 0 then
            subCrafts[#subCrafts + 1] = {
                itemID = reg.itemID,
                name = bName,
                qty = qty,
                totalSavings = savings * qty,
            }
        end
        breakdown[#breakdown + 1] = {
            itemID = reg.itemID,
            name = bName,
            itemLink = cachedLink,
            count = qty,
            unitCost = (method ~= "BOP") and unitCost or nil,
            totalCost = (method ~= "BOP" and unitCost ~= nil) and (unitCost * qty) or nil,
            isBoP = (method == "BOP") or (regHasBoP == true) or nil,
            method = method or "MISSING",
        }
    end

    local hasBoPReagents = (#excludedBoP > 0)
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

    local canPrice = (missingPriceCount == 0) and (totalCost > 0 or hasBoPReagents)
    local craftCost = canPrice and totalCost or nil
    local craftCostPerUnit = nil
    if canPrice then
        craftCostPerUnit = (totalCost > 0) and WGH.Utils.Round(totalCost / outCount) or 0
    end

    local netProfit = nil
    local marginPct = nil
    if ahNet and canPrice then
        netProfit = ahNet - totalCost
        if totalCost > 0 then
            marginPct = netProfit / totalCost
        end
    end

    return {
        recipe = recipe,
        craftCost = craftCost,
        craftCostPerUnit = craftCostPerUnit,
        hasBoPReagents = hasBoPReagents,
        excludedBoP = excludedBoP,
        expectedOutput = outCount,
        bonusYieldPct = bonusYieldPct,
        ahValue = ahValue,
        ahNet = ahNet,
        vendorValue = vendorValue,
        netProfit = netProfit,
        marginPct = marginPct,
        missingPriceCount = missingPriceCount,
        uncachedReagentCount = uncachedReagentCount,
        subCrafts = subCrafts,
        breakdown = breakdown,
    }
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
