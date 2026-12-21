local _, ns = ...
local WGH = ns.WGH
local Crafting = WGH:GetModule("Crafting")

local MAX_SUBCRAFT_DEPTH = Crafting.MAX_SUBCRAFT_DEPTH or 4
local BestPriceLookup = Crafting.BestPriceLookup

local craftCostCache = {}
local craftCostCacheVersion = -1
local uncachedReagentWatch = {}
local reagentWarmQueue = {}
local reagentWarmHead = 1
local reagentWarmTotal = 0
local reagentWarmTicker = false
local reagentListenerActive = false
local costRefreshPending = false
local fastVisitedScratch = {}

--------------------------------------------------------------------------------
-- THROTTLED BACKGROUND REAGENT METADATA WARMER (Zero Freeze / Zero Event Storm)
--------------------------------------------------------------------------------
local function GetSingleItemLoadEvent()
    if C_Item and C_Item.RequestLoadItemDataByID then
        return "ITEM_DATA_LOAD_RESULT"
    end
    return "GET_ITEM_INFO_RECEIVED"
end

local function StopReagentWarmListener(self)
    if reagentListenerActive then
        reagentListenerActive = false
        WGH.Events:Unregister(GetSingleItemLoadEvent(), self)
    end
end

function Crafting:ResetFastSolverState()
    reagentListenerActive = false
    reagentWarmTicker = false
    WGH.Utils.Wipe(uncachedReagentWatch)
    WGH.Utils.Wipe(reagentWarmQueue)
    reagentWarmHead = 1
    reagentWarmTotal = 0
end

local function ScheduleDebouncedCostRefresh(self)
    if costRefreshPending then
        return
    end
    costRefreshPending = true
    if WGH.Compat and WGH.Compat.After then
        WGH.Compat.After(0.35, function()
            costRefreshPending = false
            self:InvalidateCostCache()
            local catView = WGH:GetModule("MarketCatalogView")
            if catView and catView.RefreshIfShown then
                catView:RefreshIfShown()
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
            if reagentWarmHead > reagentWarmTotal and next(uncachedReagentWatch) == nil then
                StopReagentWarmListener(self)
            end
        end)
    else
        costRefreshPending = false
        self:InvalidateCostCache()
    end
end

local function StepReagentWarmup(self)
    if reagentWarmHead > reagentWarmTotal then
        reagentWarmTicker = false
        WGH.Utils.Wipe(reagentWarmQueue)
        reagentWarmHead = 1
        reagentWarmTotal = 0
        if next(uncachedReagentWatch) == nil and not costRefreshPending then
            StopReagentWarmListener(self)
        end
        return
    end
    local sent = 0
    while reagentWarmHead <= reagentWarmTotal and sent < 10 do
        local id = reagentWarmQueue[reagentWarmHead]
        reagentWarmHead = reagentWarmHead + 1
        if id and uncachedReagentWatch[id] then
            if WGH.Compat.IsItemCached and WGH.Compat.IsItemCached(id) then
                uncachedReagentWatch[id] = nil
                ScheduleDebouncedCostRefresh(self)
            else
                WGH.Compat.RequestLoadItemData(id)
                sent = sent + 1
            end
        end
    end
    if reagentWarmHead <= reagentWarmTotal and WGH.Compat and WGH.Compat.After then
        WGH.Compat.After(0.10, function()
            StepReagentWarmup(self)
        end)
    else
        reagentWarmTicker = false
        WGH.Utils.Wipe(reagentWarmQueue)
        reagentWarmHead = 1
        reagentWarmTotal = 0
    end
end

function Crafting:EnqueueReagentWarmup(itemID)
    if type(itemID) ~= "number" or itemID <= 0 or uncachedReagentWatch[itemID] then
        return
    end
    uncachedReagentWatch[itemID] = true
    reagentWarmTotal = reagentWarmTotal + 1
    reagentWarmQueue[reagentWarmTotal] = itemID

    if not reagentListenerActive and WGH:IsModuleEnabled("Crafting") then
        reagentListenerActive = true
        WGH.Events:Register(GetSingleItemLoadEvent(), self, self.OnItemDataLoaded)
    end
    if not reagentWarmTicker then
        reagentWarmTicker = true
        if WGH.Compat and WGH.Compat.After then
            WGH.Compat.After(0.06, function()
                StepReagentWarmup(self)
            end)
        else
            StepReagentWarmup(self)
        end
    end
end

function Crafting:OnItemDataLoaded(_, itemID, success)
    if not itemID or not uncachedReagentWatch[itemID] then
        return
    end
    uncachedReagentWatch[itemID] = nil
    if success ~= false then
        ScheduleDebouncedCostRefresh(self)
    elseif reagentWarmHead > reagentWarmTotal and next(uncachedReagentWatch) == nil then
        StopReagentWarmListener(self)
    end
end

--------------------------------------------------------------------------------
-- ZERO-ALLOCATION FAST UNIT CRAFT-COST SOLVER (MarketCatalog & Tooltips)
--------------------------------------------------------------------------------
local function ResolveFastReagentState(self, reg, priceFn, recipeMap, depth, visited)
    local itemID = reg.itemID
    local vendorBuy = self:GetVendorReagentPrice(itemID)
    local buyPrice = vendorBuy or (priceFn and priceFn(itemID)) or nil

    local subRecipe = (depth < MAX_SUBCRAFT_DEPTH and not visited[itemID] and recipeMap) and recipeMap[itemID] or nil
    if subRecipe and not self:CanPlayerSubCraft(subRecipe) then
        subRecipe = nil
    end
    local craftUnitCost = nil
    local subBoPTypes = 0
    local subBoPCount, subBoPName = nil, nil
    local subUncached = false

    if subRecipe and subRecipe.reagents and #subRecipe.reagents > 0 then
        visited[itemID] = true
        local total = 0
        local valid = true
        for _, subReg in ipairs(subRecipe.reagents) do
            local sQty = subReg.count or 1
            local rCost, rBoPTypes, rBoPCount, rBoPName, rUncached =
                ResolveFastReagentState(self, subReg, priceFn, recipeMap, depth + 1, visited)
            if rCost == nil then
                valid = false
                if rUncached then
                    subUncached = true
                end
                break
            end
            if rBoPTypes > 0 then
                if subBoPTypes == 0 and rBoPTypes == 1 then
                    subBoPCount = (rBoPCount or 1) * sQty
                    subBoPName = rBoPName
                end
                subBoPTypes = subBoPTypes + rBoPTypes
            end
            total = total + (rCost * sQty)
        end
        visited[itemID] = nil

        if valid and (total > 0 or subBoPTypes > 0) then
            local baseYield = (subRecipe.outputCount and subRecipe.outputCount > 0) and subRecipe.outputCount or 1
            local yield = baseYield * self:GetRecipeYieldMultiplier(subRecipe)
            craftUnitCost = WGH.Utils.Round(total / yield)
        end
    end

    if craftUnitCost ~= nil and buyPrice then
        if subBoPTypes == 0 and craftUnitCost < buyPrice then
            return craftUnitCost, 0, nil, nil, false
        end
        return buyPrice, 0, nil, nil, false
    elseif craftUnitCost ~= nil then
        return craftUnitCost, subBoPTypes, subBoPCount, subBoPName, false
    elseif buyPrice then
        return buyPrice, 0, nil, nil, false
    end

    -- Unpriced reagent: check persisted reg.isBoP flag first (0 API calls!), then client RAM cache, else gentle background queue
    local isBoP = reg.isBoP
    local rName = reg.name
    if isBoP == nil then
        local cName, _, _, _, _, _, _, _, _, _, _, _, _, cBind = WGH.Compat.GetItemInfoCached(itemID)
        if cName then
            isBoP = Crafting.IsBindOnPickupType(cBind)
            reg.isBoP = isBoP
            if not rName or rName:find("^Item %d+$") then
                rName = cName
                reg.name = cName
            end
        else
            self:EnqueueReagentWarmup(itemID)
            return nil, 0, nil, nil, true
        end
    end

    if isBoP then
        if (not rName or rName:find("^Item %d+$")) then
            local cName = WGH.Compat.GetItemInfoCached(itemID)
            if cName then
                rName = cName
                reg.name = cName
            end
        end
        return 0, 1, 1, rName or ("Item " .. tostring(itemID)), false
    end

    return nil, 0, nil, nil, subUncached
end

function Crafting:ComputeFastUnitCraftCost(recipe, priceFn, recipeMap)
    if not recipe or not recipe.reagents or #recipe.reagents == 0 then
        return nil, false, 0, nil, nil, false
    end
    WGH.Utils.Wipe(fastVisitedScratch)
    if recipe.outputItemID then
        fastVisitedScratch[recipe.outputItemID] = true
    end

    local totalCost = 0
    local bopTypes = 0
    local firstBoPCount, firstBoPName = nil, nil
    local anyUncached = false

    for _, reg in ipairs(recipe.reagents) do
        local qty = reg.count or 1
        local rCost, rBoPTypes, rBoPCount, rBoPName, rUncached =
            ResolveFastReagentState(self, reg, priceFn, recipeMap, 1, fastVisitedScratch)
        if rCost == nil then
            if rUncached then
                anyUncached = true
            end
            return nil, false, 0, nil, nil, anyUncached
        end
        totalCost = totalCost + (rCost * qty)
        if rBoPTypes > 0 then
            if bopTypes == 0 and rBoPTypes == 1 then
                firstBoPCount = (rBoPCount or 1) * qty
                firstBoPName = rBoPName
            end
            bopTypes = bopTypes + rBoPTypes
        end
    end

    if totalCost <= 0 and bopTypes == 0 then
        return nil, false, 0, nil, nil, false
    end

    local baseOut = (recipe.outputCount and recipe.outputCount > 0) and recipe.outputCount or 1
    local outCount = baseOut * self:GetRecipeYieldMultiplier(recipe)
    local unitCost = (totalCost > 0) and WGH.Utils.Round(totalCost / outCount) or 0
    return unitCost, (bopTypes > 0), bopTypes, firstBoPCount, firstBoPName, false
end

-- Hook called by Tooltips.lua & MarketCatalog.lua — O(1) cached per pricing + crafting version
-- Returns: craftCostPerUnit (or nil), hasBoPReagents (bool), bopTypes (number), firstBoPCount, firstBoPName
function Crafting:GetCraftCostForItem(itemID)
    if not itemID then
        return nil, false, 0, nil, nil
    end
    local pricing = WGH:GetModule("Pricing")
    if not pricing then
        return nil, false, 0, nil, nil
    end
    local ver = ((pricing.dataVersion or 0) * 10000) + (self.costVersion or 0)
    if craftCostCacheVersion ~= ver then
        WGH.Utils.Wipe(craftCostCache)
        craftCostCacheVersion = ver
    end

    local cached = craftCostCache[itemID]
    if cached ~= nil then
        if cached == false then
            return nil, false, 0, nil, nil
        elseif type(cached) == "number" then
            return cached, false, 0, nil, nil
        end
        return cached.cost, true, cached.bopTypes or 1, cached.bopCount, cached.bopName
    end

    local recipeMap = self:GetRecipeMap()
    local recipe = recipeMap[itemID]
    if not recipe then
        craftCostCache[itemID] = false
        return nil, false, 0, nil, nil
    end

    local unitCost, hasBoP, bopTypes, bopCount, bopName, anyUncached =
        self:ComputeFastUnitCraftCost(recipe, BestPriceLookup, recipeMap)
    if unitCost ~= nil then
        if hasBoP then
            craftCostCache[itemID] = {
                cost = unitCost,
                bopTypes = bopTypes,
                bopCount = bopCount,
                bopName = bopName,
            }
        else
            craftCostCache[itemID] = unitCost
        end
        return unitCost, hasBoP, bopTypes, bopCount, bopName
    end
    if not anyUncached then
        craftCostCache[itemID] = false
    end
    return nil, false, 0, nil, nil
end
