local _, ns = ...

ns.RegisterSuite("Full-Bags Lowest-Value Slot Highlighter (Bag Cleanup)", function(ctx)
    local targetWGH = ctx.WGH
    local assertEq  = ctx.assertEq
    local bc = targetWGH:GetModule("BagCleanup")
    local bco = targetWGH:GetModule("BagCleanupOverlay")
    assertEq(type(bc), "table", "BagCleanup module is registered")
    assertEq(type(bco), "table", "BagCleanupOverlay module is registered")

    -- 1. General-bag fullness detection: strictly excludes ReagentBag (slot 5) & Specialty Profession Bags (bagFamily ~= 0)
    local slotSizes = { [0] = 16, [1] = 16, [2] = 16, [3] = 16, [4] = 28, [5] = 32 }
    local freeAndFamilyFull = {
        [0] = { 0, 0 },   -- Backpack (0 free, normal)
        [1] = { 0, 0 },   -- Bag 1 (0 free, normal)
        [2] = { 0, 0 },   -- Bag 2 (0 free, normal)
        [3] = { 0, 0 },   -- Bag 3 (0 free, normal)
        [4] = { 14, 32 }, -- Cenarion Herb Bag (14 free herb slots, bagFamily = 32!)
        [5] = { 25, 0 },  -- ReagentBag (25 free reagent slots, slot 5!)
    }
    local generalOut = {}
    local isFull, freeGen, totalGen = bc.CheckGeneralBagsFull(
        { 0, 1, 2, 3, 4, 5 },
        function(b) return slotSizes[b] or 0 end,
        function(b)
            local pair = freeAndFamilyFull[b]
            return pair and pair[1] or 0, pair and pair[2] or 0
        end,
        function(b) return b == 5 end,
        generalOut
    )
    assertEq(isFull, true, "Normal bags report FULL (0 free) even when Cenarion Herb Bag & ReagentBag still have free slots")
    assertEq(freeGen, 0, "Free general slots equals 0")
    assertEq(totalGen, 64, "Total general slots counts only bagFamily==0 normal bags (4 x 16 = 64)")
    assertEq(#generalOut, 4, "Candidate scan list excludes Cenarion Herb Bag (4) and ReagentBag (5)")

    -- Freeing 1 normal slot immediately flips isFull to false
    freeAndFamilyFull[2] = { 1, 0 }
    local isFullAfter, freeAfter = bc.CheckGeneralBagsFull(
        { 0, 1, 2, 3, 4, 5 },
        function(b) return slotSizes[b] or 0 end,
        function(b)
            local pair = freeAndFamilyFull[b]
            return pair and pair[1] or 0, pair and pair[2] or 0
        end,
        function(b) return b == 5 end,
        generalOut
    )
    assertEq(isFullAfter, false, "Having 1 free normal slot reports NOT full")
    assertEq(freeAfter, 1, "Free general slots equals 1")

    -- 2. Zero-False-Positive 7-Layer Item Protection Filter
    local baseCtx = {
        protectedItems = { [99001] = true },
        queuedReagents = { [13468] = true }, -- e.g. Black Lotus queued
        equipSetItems  = { [19970] = true }, -- Arcanite Fishing Pole in 'Fishing' set
        includeUncommon = false,
        maxStackCopper = 10000, -- 1g default barrier
        hasEnchanting = true,
        getBestAHPrice = function(id)
            if id == 2589 then return 180 end   -- Linen Cloth 1s 80c AH
            if id == 7068 then return 35000 end -- Elemental Fire 3g 50s AH
            return nil
        end,
        getDEValue = function()
            return 8500 -- 85s DE value
        end,
    }

    -- Case A: Mallet of Zul'Farrak (Green, Soulbound, Unique, 0c / hasNoValue) -> rejected even if Uncommon enabled!
    local malletSlot = {
        bagID = 0, slot = 1, itemID = 9240, stackCount = 1, cached = true,
        name = "Mallet of Zul'Farrak", quality = 2, isBound = true, hasNoValue = true,
        sellPrice = 0, classID = 15, subClassID = 0, bindType = 1, equipLoc = "",
    }
    local cMallet1, rMallet1 = bc.EvaluateSlotCandidate(malletSlot, baseCtx)
    assertEq(cMallet1, nil, "Mallet of Zul'Farrak is excluded by default")
    assertEq(rMallet1, "UNCOMMON_DISABLED", "Mallet of Zul'Farrak blocked at Uncommon gate when Greens disabled")

    local greenEnabledCtx = {
        includeUncommon = true,
        maxStackCopper = 10000,
    }
    local cMallet2, rMallet2 = bc.EvaluateSlotCandidate(malletSlot, greenEnabledCtx)
    assertEq(cMallet2, nil, "Mallet of Zul'Farrak is STILL excluded even when Uncommon drops are enabled")
    assertEq(rMallet2, "NO_SALE_VALUE", "Mallet of Zul'Farrak blocked by 0c NO_SALE_VALUE gate")

    -- Case B: Arcanite Fishing Pole (Stranglethorn Derby winner: Blue, Fishing Pole 2:20, Equipment Set, Soulbound Equippable)
    local poleSlot = {
        bagID = 0, slot = 2, itemID = 19970, stackCount = 1, cached = true,
        name = "Arcanite Fishing Pole", quality = 3, isBound = true, hasNoValue = false,
        sellPrice = 2175, classID = 2, subClassID = 20, bindType = 1, equipLoc = "INVTYPE_2HWEAPON",
        inEquipmentSet = true,
    }
    local cPole1, rPole1 = bc.EvaluateSlotCandidate(poleSlot, baseCtx)
    assertEq(cPole1, nil, "Arcanite Fishing Pole is strictly excluded")
    assertEq(rPole1, "FISHING_POLE", "Fishing Pole subclass (2:20) rejects all fishing poles immediately")

    -- Even a non-pole item in an Equipment Set, or Blue item, or Soulbound Green Trinket WITHOUT Equipment Set is rejected!
    local swapTrinketNoSet = {
        bagID = 0, slot = 3, itemID = 11122, stackCount = 1, cached = true,
        name = "Carrot on a Stick", quality = 2, isBound = true, hasNoValue = false,
        sellPrice = 3200, classID = 4, subClassID = 0, bindType = 1, equipLoc = "INVTYPE_TRINKET",
        inEquipmentSet = false,
    }
    local cSwap, rSwap = bc.EvaluateSlotCandidate(swapTrinketNoSet, greenEnabledCtx)
    assertEq(cSwap, nil, "Soulbound swap trinket (Carrot on a Stick) is excluded even without an Equipment Set")
    assertEq(rSwap, "SOULBOUND_GEAR", "All Soulbound equippable gear is protected")

    -- Soulbound On-Use Quest Gadget (e.g. Dartol's Rod of Transformation)
    local gadgetSlot = {
        bagID = 0, slot = 4, itemID = 5462, stackCount = 1, cached = true,
        name = "Dartol's Rod of Transformation", quality = 1, isBound = true, hasNoValue = false,
        sellPrice = 100, classID = 15, subClassID = 0, bindType = 1, equipLoc = "",
        hasOnUseSpell = true,
    }
    local cGadget, rGadget = bc.EvaluateSlotCandidate(gadgetSlot, baseCtx)
    assertEq(cGadget, nil, "Soulbound On-Use gadget/toy is excluded")
    assertEq(rGadget, "SOULBOUND_GADGET", "Soulbound On-Use gadget blocked by SOULBOUND_GADGET gate")

    -- Profession Tools, Enchanting Rods, Class Reagents, Hunter Arrows, Uncached items & User-Protected items
    local pickSlot = {
        bagID = 0, slot = 5, itemID = 2901, stackCount = 1, cached = true,
        name = "Mining Pick", quality = 1, isBound = false, sellPrice = 16, classID = 2, subClassID = 0, equipLoc = "INVTYPE_WEAPONMAINHAND",
    }
    local _, rPick = bc.EvaluateSlotCandidate(pickSlot, baseCtx)
    assertEq(rPick, "PROTECTED_TOOL", "Mining Pick (16c) is protected")

    local rodSlot = {
        bagID = 0, slot = 6, itemID = 16207, stackCount = 1, cached = true,
        name = "Runed Arcanite Rod", quality = 1, isBound = true, sellPrice = 4, classID = 15, subClassID = 0, equipLoc = "",
    }
    local _, rRod = bc.EvaluateSlotCandidate(rodSlot, baseCtx)
    assertEq(rRod, "PROTECTED_TOOL", "Runed Arcanite Rod is protected")

    local arrowSlot = {
        bagID = 1, slot = 1, itemID = 11285, stackCount = 200, cached = true,
        name = "Jagged Arrow", quality = 1, isBound = false, sellPrice = 1, classID = 6, subClassID = 2, equipLoc = "INVTYPE_AMMO",
    }
    local _, rArrow = bc.EvaluateSlotCandidate(arrowSlot, baseCtx)
    assertEq(rArrow, "AMMO", "Hunter arrows/bullets (classID 6) are protected")

    local runeSlot = {
        bagID = 1, slot = 2, itemID = 17031, stackCount = 10, cached = true,
        name = "Rune of Teleportation", quality = 1, isBound = false, sellPrice = 250, classID = 5, subClassID = 0, equipLoc = "",
    }
    local _, rRune = bc.EvaluateSlotCandidate(runeSlot, baseCtx)
    assertEq(rRune, "PROTECTED_TOOL", "Mage Rune of Teleportation is protected")

    local uncachedSlot = {
        bagID = 1, slot = 3, itemID = 88123, stackCount = 1, cached = false,
        name = nil, quality = 1, isBound = false, sellPrice = nil,
    }
    local _, rUncached = bc.EvaluateSlotCandidate(uncachedSlot, baseCtx)
    assertEq(rUncached, "UNCACHED", "Uncached item metadata fails closed (never assumed cheap)")

    local userPinSlot = {
        bagID = 1, slot = 4, itemID = 99001, stackCount = 1, cached = true,
        name = "Custom Forever Keepsake", quality = 1, isBound = false, sellPrice = 25, classID = 15, subClassID = 0, equipLoc = "",
    }
    local _, rPin = bc.EvaluateSlotCandidate(userPinSlot, baseCtx)
    assertEq(rPin, "USER_PROTECTED", "/wgh protect custom pinned itemID is excluded")

    -- Valuable White Mat above 1g upper barrier (e.g. 1x Elemental Fire worth 3g 50s on AH, 4s vendor)
    local elemFireSlot = {
        bagID = 1, slot = 5, itemID = 7068, stackCount = 1, cached = true,
        name = "Elemental Fire", quality = 1, isBound = false, sellPrice = 400, classID = 7, subClassID = 10, equipLoc = "",
    }
    local cElem, rElem = bc.EvaluateSlotCandidate(elemFireSlot, baseCtx)
    assertEq(cElem, nil, "Elemental Fire (4s vendor, 3g 50s AH) uses AH net worth and exceeds 1g safety cap")
    assertEq(rElem, "ABOVE_VALUE_CAP", "Valuable AH crafting mat rejected by modifiable upper gold barrier")

    -- 3. Stack-Worth Ranking (#1..#10) & Grey-Before-White Tie-Breaking
    local greyFang = bc.EvaluateSlotCandidate({
        bagID = 0, slot = 10, itemID = 7073, stackCount = 1, cached = true,
        name = "Broken Fang", quality = 0, isBound = false, sellPrice = 600, classID = 15, subClassID = 0, equipLoc = "",
    }, baseCtx)
    local whiteClothStack = bc.EvaluateSlotCandidate({
        bagID = 0, slot = 11, itemID = 2589, stackCount = 20, cached = true,
        name = "Linen Cloth", quality = 1, isBound = false, sellPrice = 13, classID = 7, subClassID = 5, equipLoc = "",
    }, baseCtx)
    local whiteEqual6s = bc.EvaluateSlotCandidate({
        bagID = 0, slot = 9, itemID = 117, stackCount = 6, cached = true,
        name = "Tough Jerky", quality = 1, isBound = false, sellPrice = 100, classID = 0, subClassID = 5, equipLoc = "",
    }, baseCtx)

    assertEq(greyFang ~= nil and greyFang.stackWorth, 600, "1x Broken Fang total slot worth is 6s (600c)")
    -- Linen Cloth: 1s 80c AH * 0.95 = 171c net AH > 13c vendor -> 20 * 171c = 3420c (34s 20c)
    assertEq(whiteClothStack ~= nil and whiteClothStack.stackWorth, 3420, "20x Linen Cloth uses net AH stack worth (34s 20c)")
    assertEq(whiteEqual6s ~= nil and whiteEqual6s.stackWorth, 600, "6x Tough Jerky total slot worth is 6s (600c)")

    local ranked = bc.SortAndSliceCandidates({ whiteClothStack, whiteEqual6s, greyFang }, 10)
    assertEq(#ranked, 3, "Only the 3 eligible cheap slots are highlighted (no padding with expensive items)")
    assertEq(ranked[1].name, "Broken Fang", "Grey item (6s) ranks #1 ahead of equal-value White item (6s) & 20x Cloth stack (34s)")
    assertEq(ranked[1].rank, 1, "Top candidate stamped rank = 1")
    assertEq(ranked[2].name, "Tough Jerky", "Equal-value White item (6s) ranks #2")
    assertEq(ranked[3].name, "Linen Cloth", "Higher stack-worth 20x Cloth (34s 20c) ranks #3")

    -- Verify > 10 candidates slices cleanly to MAX_HIGHLIGHTS (10)
    local many = {}
    for i = 1, 15 do
        many[i] = {
            bagID = 2,
            slot = i,
            itemID = 1000 + i,
            name = "Junk " .. i,
            quality = 0,
            stackCount = 1,
            unitWorth = (16 - i) * 50,
            stackWorth = (16 - i) * 50,
        }
    end
    bc.SortAndSliceCandidates(many, 10)
    assertEq(#many, 10, "SortAndSliceCandidates caps highlights to 10 slots")
    assertEq(many[1].stackWorth, 50, "Rank #1 has lowest stackWorth (50c)")
    assertEq(many[10].stackWorth, 500, "Rank #10 has 10th-lowest stackWorth (5s)")
end)
