local _, ns = ...

ns.RegisterSuite("Crafting, Inventory & Merchant", function(ctx)
    local targetWGH = ctx.WGH
    local assertEq  = ctx.assertEq
    local U         = ctx.U
    local Pricing   = ctx.Pricing
    local Crafting  = ctx.Crafting
    local CQ        = ctx.CQ
    local Planner   = ctx.Planner
    local Inv       = ctx.Inv
    local Merch     = ctx.Merch

    -- 8. Crafting exact profit & recursive Sub-craft vs Buy
    local mockPrices = {
        [1001] = 100,  -- Raw Linen Cloth: 1s
        [1002] = 500,  -- Bolt of Linen Cloth on AH: 5s (crafting takes 2x 1001 = 2s)
        [1003] = 2000, -- Linen Bag on AH: 20s
    }
    local mockPriceFn = function(id) return mockPrices[id] end
    local mockRecipeMap = {
        [1002] = {
            recipeID = 5001, name = "Bolt of Linen Cloth", outputItemID = 1002, outputCount = 1,
            reagents = { { itemID = 1001, name = "Linen Cloth", count = 2 } },
        },
        [1003] = {
            recipeID = 5002, name = "Linen Bag", outputItemID = 1003, outputCount = 1,
            reagents = { { itemID = 1002, name = "Bolt of Linen Cloth", count = 3 } },
        },
    }
    local evBag = Crafting:EvaluateRecipe(mockRecipeMap[1003], mockPriceFn, mockRecipeMap)
    assertEq(evBag.craftCost, 600, "Crafting uses cheaper sub-craft cost (600c vs 1500c)")
    assertEq(evBag.ahNet, 1900, "Crafting applies 5% AH cut to output")
    assertEq(evBag.netProfit, 1300, "Crafting computes exact net profit")
    assertEq(#evBag.subCrafts, 1, "Crafting records sub-craft savings recommendation")

    -- 8b. NPC Vendor Reagent cap (with Bartering temporarily forced to 0 for deterministic 500c base checks)
    local savedSettings = targetWGH.db and targetWGH.db.settings
    local origMode = savedSettings and savedSettings.legacyBarteringMode or nil
    if savedSettings then savedSettings.legacyBarteringMode = 0 end

    local vialCostScalped, vialMethodScalped = Crafting:ResolveReagentCost(8925, function() return 5000 end, {})
    assertEq(vialCostScalped, 500, "Vendor reagent caps scalped AH Crystal Vial at 5s NPC price")
    assertEq(vialMethodScalped, "VENDOR", "Vendor reagent sets method='VENDOR' when cheaper than AH")
    local vialCostNoAH, vialMethodNoAH = Crafting:ResolveReagentCost(8925, function() return nil end, {})
    assertEq(vialCostNoAH, 500, "Vendor reagent resolves NPC price even when 0 are listed on AH")
    assertEq(vialMethodNoAH, "VENDOR", "Vendor reagent sets method='VENDOR' when missing from AH")

    -- 8c. Enchanting spell recipe (outputItemID == nil) evaluates craftCost cleanly
    local enchSpell = {
        recipeID = 7428, name = "Enchant Bracer - Minor Deflect", difficulty = "medium",
        outputItemID = nil, reagents = { { itemID = 1001, name = "Strange Dust", count = 2 } },
    }
    local evEnch = Crafting:EvaluateRecipe(enchSpell, mockPriceFn, {})
    assertEq(evEnch and evEnch.craftCost, 200, "Enchanting spell recipe (no outputItemID) computes exact craftCost")
    assertEq(evEnch and evEnch.ahNet, nil, "Enchanting spell recipe leaves ahNet nil")

    -- 9. CraftingQueue shopping list subtracts owned mats, expands sub-crafts & tags vendor reagents
    local queueEntries = {
        { recipeID = 5002, name = "Linen Bag", qty = 2, reagents = { { itemID = 1002, name = "Bolt", count = 3 } } },
    }
    local shopList, shopTotal = CQ:BuildShoppingList(queueEntries, function(id) return id == 1002 and 2 or 0 end, mockPriceFn)
    assertEq(#shopList, 1, "ShoppingList contains 1 missing reagent")
    assertEq(shopList[1].missing, 4, "ShoppingList subtracts owned count")
    assertEq(shopTotal, 2000, "ShoppingList computes total missing cost")

    local subShopList, subShopTotal = CQ:BuildShoppingList(queueEntries, function(id) return id == 1002 and 2 or 0 end, mockPriceFn, mockRecipeMap)
    assertEq(subShopList[1] and subShopList[1].itemID, 1001, "ShoppingList expands cheaper sub-crafts into raw mats")
    assertEq(subShopList[1] and subShopList[1].missing, 8, "ShoppingList computes exact raw mat count after deducting owned intermediates")
    assertEq(subShopTotal, 800, "ShoppingList uses cheaper raw mat sub-craft total")

    local vialQueue = {
        { recipeID = 9001, name = "Wildvine Potion", qty = 3, reagents = { { itemID = 8925, name = "Crystal Vial", count = 1 } } },
    }
    local vialShop, vialTotal = CQ:BuildShoppingList(vialQueue, function() return 0 end, function() return 5000 end, {})
    assertEq(vialShop[1] and vialShop[1].source, "VENDOR", "ShoppingList tags NPC vendor reagents with source='VENDOR'")
    assertEq(vialTotal, 1500, "ShoppingList prices Crystal Vials at 5s NPC price instead of 50s scalped AH price")

    if savedSettings then savedSettings.legacyBarteringMode = origMode end

    local expectedVialNPC = Crafting:GetVendorReagentPrice(8925)
    local vialDumpedShop, vialDumpedTotal = CQ:BuildShoppingList(vialQueue, function() return 0 end, function() return 455 end, {})
    assertEq(vialDumpedShop[1] and vialDumpedShop[1].source, "VENDOR", "ShoppingList keeps [Vendor] tag on Crystal Vial even when AH has 4s55c listing")
    assertEq(vialDumpedTotal, expectedVialNPC * 3, "ShoppingList uses actual NPC vendor price for Crystal Vial instead of 4s55c AH dump")
    local vialDumpedCost, vialDumpedMethod = Crafting:ResolveReagentCost(8925, function() return 455 end, {})
    assertEq(vialDumpedCost, expectedVialNPC, "ResolveReagentCost uses actual NPC vendor price for Crystal Vial")
    assertEq(vialDumpedMethod, "VENDOR", "ResolveReagentCost keeps method='VENDOR' on Crystal Vial")

    -- 10. SkillUpPlanner ranks cheapest cost per +1 skill point
    local skillRecipes = {
        { recipeID = 6001, name = "Expensive Orange", difficulty = "optimal", outputItemID = 1003, outputCount = 1, reagents = { { itemID = 1001, count = 10 } } },
        { recipeID = 6002, name = "Cheap Orange",     difficulty = "optimal", outputItemID = 1002, outputCount = 1, reagents = { { itemID = 1001, count = 2 } } },
        { recipeID = 6003, name = "Grey Trivial",     difficulty = "trivial", outputItemID = 1002, outputCount = 1, reagents = { { itemID = 1001, count = 1 } } },
    }
    local plan = Planner:BuildPlan(skillRecipes, mockPriceFn, {}, false)
    assertEq(#plan, 2, "SkillUpPlanner ignores grey/trivial recipes")
    assertEq(plan[1].recipe.name, "Cheap Orange", "SkillUpPlanner ranks cheapest cost-per-point first")
    assertEq(plan[1].costPerPoint, 200, "SkillUpPlanner computes exact cost per point")

    local enchPlan = Planner:BuildPlan({ enchSpell }, mockPriceFn, {}, true)
    assertEq(enchPlan[1] and enchPlan[1].netPerCraft, -200, "SkillUpPlanner includes Enchanting spells with exact netPerCraft")
    assertEq(enchPlan[1] and enchPlan[1].costPerPoint, 364, "SkillUpPlanner divides Yellow (55%) Enchanting spell cost by 0.55")

    assertEq(Planner:GetCapState(0, 0), "ACTIVE", "Unopened profession (0/0) reports ACTIVE capState")
    assertEq(Planner:GetCapState(245, 300), "ACTIVE", "Mid-leveling profession (245/300) reports ACTIVE capState")
    assertEq(Planner:GetCapState(75, 75), "TIER_CAPPED", "Apprentice cap (75/75) reports TIER_CAPPED")
    assertEq(Planner:GetCapState(150, 150), "TIER_CAPPED", "Journeyman cap (150/150) reports TIER_CAPPED")
    assertEq(Planner:GetCapState(225, 225), "TIER_CAPPED", "Expert cap (225/225) reports TIER_CAPPED")
    assertEq(Planner:GetCapState(240, 240), "TIER_CAPPED", "Racial bonus Expert cap (240/240) reports TIER_CAPPED")
    assertEq(Planner:GetCapState(300, 300), "MAXED", "Artisan cap (300/300) reports MAXED")
    assertEq(Planner:GetCapState(315, 315), "MAXED", "Racial bonus Artisan cap (315/315) reports MAXED")

    do
        local Compat = targetWGH.Compat
        local origProfInfo = Compat.GetCurrentProfessionInfo
        local origGetActive = Crafting.GetActiveRecipes
        local stubSkill, stubMax = 300, 300
        Compat.GetCurrentProfessionInfo = function()
            return "Alchemy", stubSkill, stubMax
        end
        Crafting.GetActiveRecipes = function()
            return skillRecipes
        end
        targetWGH.realmDB.prices = {
            [1001] = { minBuyout = 100, marketValue = 100, quantity = 20, lastSeen = time() },
            [1002] = { minBuyout = 500, marketValue = 500, quantity = 10, lastSeen = time() },
            [1003] = { minBuyout = 2000, marketValue = 2000, quantity = 5, lastSeen = time() },
        }

        local okCap, capErr = pcall(function()
            local maxedPlan, maxedState = Planner:GetPlanForActiveProfession(true)
            assertEq(maxedState, "MAXED", "GetPlanForActiveProfession detects MAXED at 300/300")
            assertEq(#maxedPlan, 0, "GetPlanForActiveProfession returns empty plan when maxed at 300/300")

            stubSkill, stubMax = 150, 150
            local tierPlan, tierState = Planner:GetPlanForActiveProfession(false)
            assertEq(tierState, "TIER_CAPPED", "GetPlanForActiveProfession detects TIER_CAPPED at 150/150")
            assertEq(#tierPlan, 2, "GetPlanForActiveProfession still returns upcoming recipes for pre-shopping at 150/150")
        end)

        Compat.GetCurrentProfessionInfo = origProfInfo
        Crafting.GetActiveRecipes = origGetActive
        assertEq(okCap, true, "SkillUpPlanner cap-state active profession block ran cleanly: " .. tostring(capErr))
    end

    -- 11. Cross-Alt Inventory aggregation & Craftable-only count (excludes AH!)
    local mockInv = {
        ["Main-Realm"] = { bags = { [3827] = 5 }, bank = { [3827] = 10 }, auctions = {} },
        ["BankAlt-Realm"] = { bags = { [3827] = 2 }, bank = {}, auctions = { [3827] = 3 } },
    }
    local tot, totBags, totBank, totAH = Inv:AggregateItem(mockInv, 3827)
    assertEq(tot, 20, "Inventory aggregates total across alts")
    assertEq(totBags, 7, "Inventory aggregates bags across alts")
    assertEq(totBank, 10, "Inventory aggregates bank across alts")
    assertEq(totAH, 3, "Inventory aggregates AH across alts")

    targetWGH.realmDB.inventory = {
        ["Crafter-GUID"] = { bags = { [8831] = 2 }, bank = { [8831] = 5 }, auctions = {} },
        ["Banker-GUID"]  = { bags = { [8831] = 0 }, bank = {}, auctions = { [8831] = 40 } },
    }
    assertEq(Inv:GetRealmTotalCount(8831), 47, "Total count includes active AH listings for tooltips")
    assertEq(Inv:GetRealmCraftableCount(8831), 7, "Craftable count strictly excludes active AH listings (2 bags + 5 bank)")

    -- Pending AH purchase + mailbox loot reconciliation
    CQ:SetStockAllAlts(true)
    CQ:Add({ recipeID = 99100, name = "Test Elixir", reagents = { { itemID = 8831, name = "Purple Lotus", count = 15 } } }, 1)
    local preShop = CQ:GetShoppingList()
    assertEq(preShop[1] and preShop[1].missing, 8, "Before AH buy: Need 15 - 7 craftable = Buy 8 (ignores 40 on AH)")

    CQ:RecordPendingPurchase(8831, 8)
    assertEq(#CQ:GetShoppingList(), 0, "Shopping list immediately marks reagent complete upon AH purchase")

    targetWGH.realmDB.inventory["Crafter-GUID"].bags[8831] = 10
    CQ:OnBagInventoryUpdated({ [8831] = 2 }, { [8831] = 10 })
    assertEq(CQ:GetPendingBoughtTable()[8831], nil, "Looting mail reconciles pendingShoppingBought cleanly to 0")
    assertEq(#CQ:GetShoppingList(), 0, "No double-counting or regression after looting mail into bags")

    -- Bartering (0/5/10%) & 195-item Unlimited NPC Supply Catalog
    if savedSettings then
        savedSettings.legacyBarteringMode = 0
        assertEq(Crafting:GetVendorReagentPrice(18256), 6000, "Bartering 0/2 keeps Imbued Vial at 60s")
        assertEq(Crafting:GetVendorReagentPrice(16083), 10000, "Expert Fishing - The Bass and You (16083) included in unlimited NPC catalog at 1g")
        assertEq(Crafting:GetVendorReagentPrice(16072), 10000, "Expert Cookbook (16072) included in unlimited NPC catalog at 1g")
        assertEq(Crafting:GetVendorReagentPrice(16084), 10000, "Expert First Aid - Under Wraps (16084) included in unlimited NPC catalog at 1g")
        savedSettings.legacyBarteringMode = 1
        assertEq(Crafting:GetVendorReagentPrice(18256), 5700, "Bartering 1/2 (-5%) reduces Imbued Vial to 57s")
        savedSettings.legacyBarteringMode = 2
        assertEq(Crafting:GetVendorReagentPrice(18256), 5400, "Bartering 2/2 (-10%) reduces Imbued Vial to 54s")
        savedSettings.legacyBarteringMode = origMode
    end

    -- Master Chef (0..5: +10%..+50% extra Cooking yield, gated on Cooking being learned)
    if savedSettings then
        local Compat = targetWGH.Compat
        local origChefMode = savedSettings.legacyMasterChefMode
        local origHasCooking = Compat.PlayerHasCooking
        local hasCookingStub = true
        Compat.PlayerHasCooking = function()
            return hasCookingStub
        end

        local cookPriceFn = function(id)
            if id == 13755 then return 10000 end -- Raw Winter Squid: 1g
            if id == 13928 then return 12000 end -- Grilled Squid: 1g 20s
            return nil
        end
        local squidRecipe = {
            recipeID = 18240,
            name = "Grilled Squid",
            profession = "Classic Cooking",
            outputItemID = 13928,
            outputCount = 1,
            reagents = { { itemID = 13755, name = "Winter Squid", count = 1 } },
        }
        local alchRecipe = {
            recipeID = 17556,
            name = "Major Healing Potion",
            profession = "Alchemy",
            outputItemID = 13928,
            outputCount = 1,
            reagents = { { itemID = 13755, name = "Herb", count = 1 } },
        }

        local okChef, chefErr = pcall(function()
            savedSettings.legacyMasterChefMode = 0
            local evChef0 = Crafting:EvaluateRecipe(squidRecipe, cookPriceFn, {})
            assertEq(evChef0.expectedOutput, 1, "Master Chef 0/5 keeps Cooking expected output at 1.0")
            assertEq(evChef0.craftCostPerUnit, 10000, "Master Chef 0/5 keeps unit craft cost at 1g")
            assertEq(evChef0.netProfit, 1400, "Master Chef 0/5 computes +14s net profit (1g14s net - 1g cost)")

            savedSettings.legacyMasterChefMode = 5
            local evChef5 = Crafting:EvaluateRecipe(squidRecipe, cookPriceFn, {})
            assertEq(evChef5.expectedOutput, 1.5, "Master Chef 5/5 (+50%) raises Cooking expected output to 1.5x")
            assertEq(evChef5.bonusYieldPct, 50, "Master Chef 5/5 reports +50% bonusYieldPct")
            assertEq(evChef5.craftCostPerUnit, 6667, "Master Chef 5/5 lowers effective unit craft cost from 1g to 66s67c")
            assertEq(evChef5.ahValue, 18000, "Master Chef 5/5 scales expected AH value to 1g80s per craft")
            assertEq(evChef5.ahNet, 17100, "Master Chef 5/5 scales expected AH net (after 5% cut) to 1g71s")
            assertEq(evChef5.netProfit, 7100, "Master Chef 5/5 boosts Grilled Squid profit from +14s to +71s per craft")

            local evAlch5 = Crafting:EvaluateRecipe(alchRecipe, cookPriceFn, {})
            assertEq(evAlch5.expectedOutput, 1, "Master Chef 5/5 never affects non-Cooking professions (Alchemy)")
            assertEq(evAlch5.bonusYieldPct, 0, "Non-Cooking recipe keeps 0% bonusYieldPct")

            hasCookingStub = false
            assertEq(Compat.GetEffectiveMasterChefRank(), 0, "Master Chef effective rank is 0 when Cooking is NOT learned")
            local evNoCook = Crafting:EvaluateRecipe(squidRecipe, cookPriceFn, {})
            assertEq(evNoCook.expectedOutput, 1, "Cooking recipe ignores Master Chef when Cooking is not learned on character")
            assertEq(evNoCook.netProfit, 1400, "Profit reverts to 1.0x when Cooking is not learned")
        end)

        Compat.PlayerHasCooking = origHasCooking
        savedSettings.legacyMasterChefMode = origChefMode
        assertEq(okChef, true, "Master Chef Cooking evaluation block ran cleanly: " .. tostring(chefErr))
    end
    assertEq(Crafting:GetVendorReagentPrice(6365), nil, "Limited-supply Strong Fishing Pole (6365) excluded from unlimited NPC catalog")
    assertEq(U.TableCount(Crafting:GetAllVendorSupplies()), 195, "Unlimited NPC catalog contains all 195 verified supplies, pets, foods & recipes")
    assertEq(Crafting:GetVendorReagentPrice(11023, true), 10000, "Ancona Chicken (11023) included in unlimited NPC catalog at 1g")
    assertEq(Crafting:GetVendorReagentPrice(5140, true), 25, "Flash Powder (5140) included in unlimited NPC catalog at 25c")
    assertEq(Crafting:GetVendorReagentPrice(8952, true), 800, "Roasted Quail (8952) included in unlimited NPC catalog at 8s")
    assertEq(Crafting:GetVendorReagentPrice(4595, true), 300, "Junglevine Wine (4595) included in unlimited NPC catalog at 3s")

    -- In-memory outputItemID map rebuild from recipesBySpell & O(1) scan timestamp
    targetWGH.realmDB.lastFullScan = 1796150000
    targetWGH.realmDB.recipesBySpell = {
        [11460] = { recipeID = 11460, name = "Elixir of Detect Undead", outputItemID = 9154, outputCount = 1 },
    }
    Crafting:InvalidateRecipeMap()
    assertEq(Pricing:GetLastFullScanTime(), 1796150000, "Pricing:GetLastFullScanTime returns O(1) lastFullScan timestamp")
    local builtMap = Crafting:GetRecipeMap()
    assertEq(builtMap[9154] and builtMap[9154].recipeID, 11460, "Crafting:GetRecipeMap rebuilds outputItemID map in memory from recipesBySpell")
    targetWGH.realmDB.recipesBySpell[11461] = { recipeID = 11461, name = "Arcane Elixir", outputItemID = 9155, outputCount = 1 }
    Crafting:InvalidateRecipeMap()
    assertEq(Crafting:GetRecipeMap()[9155] and Crafting:GetRecipeMap()[9155].name, "Arcane Elixir", "Crafting:InvalidateRecipeMap refreshes in-memory output index")

    -- Vendor Sniper & Bartering-Aware Queued Reagent Buyer (strictly cheaper than AH)
    local mockMerchantStock = {
        { index = 1, itemID = 8925,  name = "Crystal Vial",            price = 2500, bundleQty = 5, numAvailable = -1, hasExtendedCost = false, maxStack = 20 },
        { index = 2, itemID = 3372,  name = "Leaded Vial",             price = 180,  bundleQty = 5, numAvailable = -1, hasExtendedCost = false, maxStack = 20 },
        { index = 3, itemID = 8952,  name = "Roasted Quail",           price = 800,  bundleQty = 1, numAvailable = -1, hasExtendedCost = false, maxStack = 20 },
        { index = 4, itemID = 5642,  name = "Recipe: Free Action Potion", price = 1800, bundleQty = 1, numAvailable = 1, hasExtendedCost = false, maxStack = 1 },
        { index = 5, itemID = 16221, name = "Formula: Enchant Chest - Major Health", price = 1600, bundleQty = 1, numAvailable = 1, hasExtendedCost = false, maxStack = 1 },
        { index = 6, itemID = 12239, name = "Recipe: Dragonbreath Chili", price = 7000, bundleQty = 1, numAvailable = -1, hasExtendedCost = false, maxStack = 1 },
        { index = 7, itemID = 159,   name = "Refreshing Spring Water", price = 25,   bundleQty = 5, numAvailable = -1, hasExtendedCost = false, maxStack = 20 },
        { index = 8, itemID = 19000, name = "Token Reward",            price = 500,  bundleQty = 1, numAvailable = 1,  hasExtendedCost = true,  maxStack = 1 },
        { index = 9, itemID = 19001, name = "Soulbound Relic",         price = 500,  bundleQty = 1, numAvailable = 1,  hasExtendedCost = false, maxStack = 1 },
    }

    local mockShoppingNeed = {
        { itemID = 8925,  name = "Crystal Vial",  missing = 7,  source = "VENDOR", unitPrice = 450 },
        { itemID = 3372,  name = "Leaded Vial",   missing = 15, source = "VENDOR", unitPrice = 36 },
        { itemID = 8952,  name = "Roasted Quail", missing = 10, source = "VENDOR", unitPrice = 720 },
        { itemID = 19000, name = "Token Reward",  missing = 1,  source = "AH",     unitPrice = 5000 },
    }

    do
        local prevBarter = savedSettings and savedSettings.legacyBarteringMode or nil
        if savedSettings then
            savedSettings.legacyBarteringMode = 2 -- Force Bartering 2/2 (-10%): Crystal Vial 500c -> 450c, Quail 800c -> 720c
        end

        local okMerch, merchErr = pcall(function()
            -- AH prices: Crystal Vial @ 480c (vendor 450c with Bartering 2/2 is CHEAPER -> buy!),
            -- Leaded Vial @ nil (0 on AH, slot already pre-discounted 200c -> 180c so no double-discount -> buy!),
            -- Roasted Quail @ 200c (AH is CHEAPER than 720c vendor -> SKIP!).
            local qPlan, qCopper, qSkipped = Merch:BuildQueuedPurchasePlan(mockMerchantStock, mockShoppingNeed, function(id)
                if id == 8925 then return 480 end
                if id == 8952 then return 200 end
                return nil
            end)
            assertEq(#qPlan, 2, "Queued plan buys Crystal Vial (450c Bartering < 480c AH) + Leaded Vial (0 on AH) and skips Quail + Token")
            assertEq(qSkipped, 1, "Queued plan records 1 skipped reagent (Roasted Quail cheaper on AH at 2s vs 7s20c vendor)")
            assertEq(qPlan[1].batches, 2, "Crystal Vial (sold in x5) computes ceil(7 / 5) = 2 batches")
            assertEq(qPlan[1].buyUnits, 10, "Crystal Vial 2 batches yields 10 units")
            assertEq(qPlan[1].npcUnit, 450, "Crystal Vial unit price applies Bartering 2/2 (-10%) discount to 4s50c")
            assertEq(qPlan[2].npcUnit, 36, "Pre-discounted Leaded Vial slot (1s80c / 5 = 36c) is not double-discounted by Bartering")
            assertEq(qCopper, 4500 + 540, "Queued plan sums exact Bartering-discounted bundle cost (45s + 5s40c)")

            -- Now without Bartering (0/2: Crystal Vial = 500c), if AH has Crystal Vial at 480c, vendor is MORE expensive -> skip!
            if savedSettings then
                savedSettings.legacyBarteringMode = 0
            end
            local qPlanNoBart, _, qSkipNoBart = Merch:BuildQueuedPurchasePlan(mockMerchantStock, mockShoppingNeed, function(id)
                if id == 8925 then return 480 end
                if id == 8952 then return 200 end
                return nil
            end)
            assertEq(#qPlanNoBart, 1, "Without Bartering (5s00c vendor vs 4s80c AH), Crystal Vial is also skipped in favor of AH")
            assertEq(qSkipNoBart, 2, "Both Crystal Vial and Roasted Quail skipped when AH beats undiscounted vendor")
        end)

        if savedSettings then
            savedSettings.legacyBarteringMode = prevBarter
        end
        assertEq(okMerch, true, "Bartering-aware queued vendor purchase tests ran cleanly: " .. tostring(merchErr))
    end

    local snipes = Merch:BuildVendorSnipes(
        mockMerchantStock,
        function(id)
            if id == 5642 then return 50000, 3 end   -- Limited Free Action Potion recipe: 18s NPC -> 5g AH (+4g56s profit -> SNIPE!)
            if id == 16221 then return nil, nil end  -- Limited Enchant Chest formula: 0 listed on AH -> MONOPOLY_RECIPE!
            if id == 12239 then return 99998, 4 end  -- Unlimited Dragonbreath Chili: 70s NPC -> ~10g AH (+8g79s >= 1g -> JACKPOT!)
            if id == 159 then return 237, 50 end     -- Unlimited Spring Water: 5c NPC -> 2s37c AH (+2s20c < 1g -> REJECTED spam!)
            if id == 19000 then return 50000, 5 end  -- Extended-cost token -> REJECTED!
            if id == 19001 then return 50000, 5 end  -- BoP item -> REJECTED!
            return nil, nil
        end,
        false,
        function(id)
            if id == 19001 then return "Soulbound Relic", nil, 100, 1, 4 end
            if id == 5642 or id == 16221 or id == 12239 then return "Recipe", nil, 400, 0, 9 end
            return "Vendor Item", nil, 10, 0, 0
        end
    )
    assertEq(#snipes, 3, "Vendor Sniper catches limited flip + unlisted limited recipe + >=1g jackpot, and drops <1g unlimited filler/BoP/tokens")
    assertEq(snipes[1] and snipes[1].itemID, 12239, "Highest profit jackpot (+8g79s Dragonbreath Chili) ranks #1")
    assertEq(snipes[1] and snipes[1].snipeKind, "JACKPOT", "Unlimited >=1g flip tagged as JACKPOT")
    assertEq(snipes[2] and snipes[2].itemID, 5642, "Limited-stock Free Action Potion recipe ranks #2")
    assertEq(snipes[2] and snipes[2].snipeKind, "LIMITED", "Limited-stock priced flip tagged as LIMITED")
    assertEq(snipes[2] and snipes[2].stockAvail, 1, "Limited-stock snipe preserves exact remaining stock count")
    assertEq(snipes[3] and snipes[3].itemID, 16221, "Unlisted limited-stock non-BoP recipe surfaces as monopoly alert")
    assertEq(snipes[3] and snipes[3].snipeKind, "MONOPOLY_RECIPE", "0-on-AH limited recipe tagged as MONOPOLY_RECIPE")
end)
