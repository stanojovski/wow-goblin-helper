local _, ns = ...
local WGH = ns.WGH

local CraftingQueue = WGH:RegisterModule("CraftingQueue", {})

local sendMailHooked = false
local stagedMailItems = {} -- [itemID] = totalCount currently attached to outgoing SendMail panel

function CraftingQueue:OnInit()
    WGH:RegisterSlashHandler("shop", function()
        local pop = WGH:GetModule("ShoppingPopout")
        if pop and pop.Toggle then
            pop:Toggle()
        end
    end, "Toggle the standalone Shopping List popout window")
end

function CraftingQueue:OnEnable()
    local E = WGH.Events
    E:RegisterPlayerUnitEvent("UNIT_SPELLCAST_SUCCEEDED", self, self.OnSpellCastSucceeded)
    E:Register("MAIL_SHOW", self, self.OnMailShow)
    if MailFrame and MailFrame.IsShown and MailFrame:IsShown() then
        self:OnMailShow()
    end

    -- Passive observation of outgoing mail to your own alts (NEVER automates or sends mail!)
    if not sendMailHooked and hooksecurefunc and SendMail then
        sendMailHooked = true
        hooksecurefunc("SendMail", function(recipient)
            if not WGH:IsModuleEnabled("CraftingQueue") then
                return
            end
            local inv = WGH:GetModule("Inventory")
            if inv and inv.IsKnownAltRecipient and inv:IsKnownAltRecipient(recipient) then
                for itemID, qty in pairs(stagedMailItems) do
                    if qty and qty > 0 then
                        self:RecordPendingPurchase(itemID, qty)
                    end
                end
            end
            WGH.Utils.Wipe(stagedMailItems)
        end)
    end
end

function CraftingQueue:OnDisable()
    WGH.Events:UnregisterAll(self)
    WGH.Utils.Wipe(stagedMailItems)
end

function CraftingQueue:OnMailShow()
    local E = WGH.Events
    E:Register("MAIL_SEND_INFO_UPDATE", self, self.OnMailSendInfoUpdate)
    E:Register("MAIL_CLOSED", self, self.OnMailClosed)
end

function CraftingQueue:OnMailSendInfoUpdate()
    WGH.Compat.ScanSendMailAttachments(stagedMailItems)
end

function CraftingQueue:OnMailClosed()
    local E = WGH.Events
    E:Unregister("MAIL_SEND_INFO_UPDATE", self)
    E:Unregister("MAIL_CLOSED", self)
    WGH.Utils.Wipe(stagedMailItems)
end

function CraftingQueue:OnSpellCastSucceeded(_, unit, _, spellID)
    if issecretvalue and (issecretvalue(unit) or issecretvalue(spellID)) then
        return
    end
    if unit ~= "player" or not spellID then
        return
    end
    local q = self:GetQueueTable()
    if q[spellID] then
        self:Remove(spellID, 1)
        self:NotifyShoppingChanged()
    end
end

function CraftingQueue:NotifyShoppingChanged()
    local prof = WGH:GetModule("Professions")
    if prof and prof.OnQueueUpdated then
        prof:OnQueueUpdated()
    end
    local pop = WGH:GetModule("ShoppingPopout")
    if pop and pop.RefreshIfShown then
        pop:RefreshIfShown()
    end
    local ah = WGH:GetModule("AuctionHouse")
    if ah and ah.UpdateShoppingBadge then
        ah:UpdateShoppingBadge()
    end
    local merch = WGH:GetModule("Merchant")
    if merch and merch.RefreshIfShown then
        merch:RefreshIfShown()
    end
    local bc = WGH:GetModule("BagCleanup")
    if bc and bc.MarkCandidatesDirty then
        bc:MarkCandidatesDirty()
    end
end

function CraftingQueue:GetQueueTable()
    local realmDB = WGH.Database:GetRealmDB()
    if not realmDB then
        return {}
    end
    realmDB.craftingQueue = realmDB.craftingQueue or {}
    return realmDB.craftingQueue
end

function CraftingQueue:GetPendingBoughtTable()
    local realmDB = WGH.Database:GetRealmDB()
    if not realmDB then
        return {}
    end
    realmDB.pendingShoppingBought = realmDB.pendingShoppingBought or {}
    return realmDB.pendingShoppingBought
end

-- Records items just bought on the AH (or mailed between your own alts) before they land in bags
function CraftingQueue:RecordPendingPurchase(itemID, qty)
    if not itemID or not qty or qty <= 0 then
        return
    end
    local pending = self:GetPendingBoughtTable()
    pending[itemID] = (pending[itemID] or 0) + qty
    self:NotifyShoppingChanged()
end

-- Reconciles pending mail/AH purchases when items actually enter bags (prevents double-counting once looted!)
function CraftingQueue:OnBagInventoryUpdated(prevBags, newBags)
    local pending = self:GetPendingBoughtTable()
    local pendingChanged = false
    if newBags then
        for itemID, newQty in pairs(newBags) do
            local prevQty = (prevBags and prevBags[itemID]) or 0
            local delta = newQty - prevQty
            if delta > 0 and pending[itemID] and pending[itemID] > 0 then
                local rem = pending[itemID] - delta
                pending[itemID] = (rem > 0) and rem or nil
                pendingChanged = true
            end
        end
    end
    if pendingChanged or next(self:GetQueueTable()) ~= nil then
        self:NotifyShoppingChanged()
    end
end

function CraftingQueue:GetStockAllAlts()
    local s = WGH.Database:GetSettings()
    if s and s.crafting and s.crafting.stockAllAlts ~= nil then
        return s.crafting.stockAllAlts
    end
    return true
end

function CraftingQueue:SetStockAllAlts(allAlts)
    local s = WGH.Database:GetSettings()
    if s then
        s.crafting = s.crafting or {}
        s.crafting.stockAllAlts = allAlts and true or false
    end
    self:NotifyShoppingChanged()
end

function CraftingQueue:GetTotalQueuedCount()
    local q = self:GetQueueTable()
    local totalQty, recipeTypes = 0, 0
    for _, entry in pairs(q) do
        recipeTypes = recipeTypes + 1
        totalQty = totalQty + (entry.qty or 1)
    end
    return totalQty, recipeTypes
end

function CraftingQueue:Add(recipe, qty)
    if not recipe or not recipe.recipeID then
        return false
    end
    qty = (qty and qty > 0) and qty or 1
    local q = self:GetQueueTable()
    local existing = q[recipe.recipeID]
    if existing then
        existing.qty = existing.qty + qty
        existing.profession = recipe.profession or existing.profession
        existing.recipe = recipe
    else
        q[recipe.recipeID] = {
            recipeID = recipe.recipeID,
            name = recipe.name,
            profession = recipe.profession,
            outputItemID = recipe.outputItemID,
            outputLink = recipe.outputLink,
            reagents = recipe.reagents,
            index = recipe.index,
            qty = qty,
            recipe = recipe,
        }
    end
    self:NotifyShoppingChanged()
    return true
end

function CraftingQueue:Remove(recipeID, qty)
    local q = self:GetQueueTable()
    local entry = q[recipeID]
    if not entry then
        return
    end
    if not qty or entry.qty <= qty then
        q[recipeID] = nil
    else
        entry.qty = entry.qty - qty
    end
    self:NotifyShoppingChanged()
end

function CraftingQueue:Clear()
    local realmDB = WGH.Database:GetRealmDB()
    if realmDB then
        realmDB.craftingQueue = {}
        realmDB.pendingShoppingBought = {}
    end
    self:NotifyShoppingChanged()
end

function CraftingQueue:GetList()
    local q = self:GetQueueTable()
    local list = {}
    for _, entry in pairs(q) do
        list[#list + 1] = entry
    end
    table.sort(list, function(a, b)
        return (a.name or "") < (b.name or "")
    end)
    return list
end

-- Pure shopping list builder: aggregates missing reagents across queued recipes,
-- expands cheaper sub-crafts into raw mats when recipeMap is provided, and prices NPC vendor reagents accurately!
function CraftingQueue:BuildShoppingList(queueEntries, ownedFn, priceFn, recipeMap, bindTypeFn)
    local crafting = WGH:GetModule("Crafting")
    bindTypeFn = bindTypeFn or (crafting and crafting.GetCachedBindType) or nil
    local topNeeded = {}

    for _, entry in ipairs(queueEntries or {}) do
        local crafts = entry.qty or 1
        local reagents = entry.reagents or (entry.recipe and entry.recipe.reagents) or {}
        for _, reg in ipairs(reagents) do
            if reg.itemID and reg.count and reg.count > 0 then
                local slot = topNeeded[reg.itemID]
                if not slot then
                    slot = {
                        itemID = reg.itemID,
                        name = reg.name or ("Item " .. reg.itemID),
                        needed = 0,
                    }
                    topNeeded[reg.itemID] = slot
                end
                slot.needed = slot.needed + (reg.count * crafts)
            end
        end
    end

    local ownedRemaining = {}
    local function consumeOwned(itemID, reqQty)
        if ownedRemaining[itemID] == nil then
            ownedRemaining[itemID] = ownedFn and (ownedFn(itemID) or 0) or 0
        end
        local avail = ownedRemaining[itemID]
        local used = math.min(avail, reqQty)
        ownedRemaining[itemID] = avail - used
        return reqQty - used, avail
    end

    local leafNeeded = {}
    local function accumulateReagent(itemID, name, reqQty, depth, visited)
        local missingAfterOwned, initialOwned = consumeOwned(itemID, reqQty)
        if missingAfterOwned <= 0 then
            return
        end
        if crafting and recipeMap and depth < 4 and not visited[itemID] then
            local _, method, _, subRecipe = crafting:ResolveReagentCost(itemID, priceFn, recipeMap, depth, visited, bindTypeFn)
            if method == "CRAFT" and subRecipe and subRecipe.reagents and #subRecipe.reagents > 0 then
                local outYield = (subRecipe.outputCount and subRecipe.outputCount > 0) and subRecipe.outputCount or 1
                local subCraftsNeeded = math.ceil(missingAfterOwned / outYield)
                visited[itemID] = true
                for _, subReg in ipairs(subRecipe.reagents) do
                    if subReg.itemID and subReg.count and subReg.count > 0 then
                        accumulateReagent(subReg.itemID, subReg.name or ("Item " .. subReg.itemID), subReg.count * subCraftsNeeded, depth + 1, visited)
                    end
                end
                visited[itemID] = nil
                return
            end
        end

        local leaf = leafNeeded[itemID]
        if not leaf then
            leaf = {
                itemID = itemID,
                name = name or ("Item " .. itemID),
                needed = reqQty,
                owned = initialOwned,
                missing = missingAfterOwned,
            }
            leafNeeded[itemID] = leaf
        else
            leaf.needed = leaf.needed + reqQty
            leaf.missing = leaf.missing + missingAfterOwned
        end
    end

    local visitedScratch = {}
    for itemID, slot in pairs(topNeeded) do
        accumulateReagent(itemID, slot.name, slot.needed, 1, visitedScratch)
    end

    local shopping = {}
    local grandTotal = 0

    for itemID, leaf in pairs(leafNeeded) do
        if leaf.missing > 0 then
            local vendorBuy = crafting and crafting:GetVendorReagentPrice(itemID) or nil
            local unitPrice, source = nil, "AH"
            if vendorBuy then
                unitPrice = vendorBuy
                source = "VENDOR"
            else
                local ahPrice = priceFn and priceFn(itemID) or nil
                if ahPrice then
                    unitPrice = ahPrice
                    source = "AH"
                else
                    local bt = bindTypeFn and bindTypeFn(itemID) or nil
                    if crafting and crafting.IsBindOnPickupType and crafting.IsBindOnPickupType(bt) then
                        source = "BOP"
                    end
                end
            end

            local totalCost = unitPrice and (unitPrice * leaf.missing) or nil
            if totalCost then
                grandTotal = grandTotal + totalCost
            end
            local cachedName, cachedLink = WGH.Compat.GetItemInfoCached(itemID)
            if not cachedName then
                WGH.Compat.RequestLoadItemData(itemID)
            end
            shopping[#shopping + 1] = {
                itemID = itemID,
                itemLink = cachedLink,
                name = cachedName or leaf.name,
                needed = leaf.needed,
                owned = leaf.owned,
                missing = leaf.missing,
                unitPrice = unitPrice,
                totalCost = totalCost,
                source = source,
            }
        end
    end

    table.sort(shopping, function(a, b)
        local ca = a.totalCost or 0
        local cb = b.totalCost or 0
        if ca ~= cb then
            return ca > cb
        end
        return a.missing > b.missing
    end)

    return shopping, grandTotal
end

-- Craftable inventory ONLY (bags + bank + pending mail/AH purchases — NEVER counts items listed for sale on the AH!)
local function DefaultOwnedLookup(itemID)
    local inventory = WGH:GetModule("Inventory")
    local baseOwned = 0
    if inventory then
        if CraftingQueue:GetStockAllAlts() and inventory.GetRealmCraftableCount then
            baseOwned = inventory:GetRealmCraftableCount(itemID)
        elseif inventory.GetCharCraftableCount then
            baseOwned = inventory:GetCharCraftableCount(itemID)
        end
    else
        baseOwned = WGH.Compat.GetItemCount(itemID, true)
    end
    local pending = CraftingQueue:GetPendingBoughtTable()[itemID] or 0
    return baseOwned + pending
end

function CraftingQueue:GetShoppingList()
    local crafting = WGH:GetModule("Crafting")
    local pricing = WGH:GetModule("Pricing")
    local recipeMap = crafting and crafting:GetRecipeMap() or nil
    local priceFn = pricing and pricing.BestPriceLookup or nil
    local entries = self:GetList()
    return self:BuildShoppingList(entries, DefaultOwnedLookup, priceFn, recipeMap)
end
