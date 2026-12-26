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
    assertEq(rPin, "USER_PROTECTED", "Custom protected blocklist itemID is excluded")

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

    -- 4. BagCleanupOverlay Universal Button Extractor (handles pooled GetID()==0, slotIndex, GetSlotAndBagID & Secure attributes)
    local pooledBtn = {
        GetID = function() return 0 end, -- Pooled ItemButton with default C++ ID = 0 (must NOT short-circuit slotIndex!)
        bagID = 0,
        slotIndex = 14,
    }
    local pBag, pSlot, pExplicit = bco.ExtractButtonBagAndSlot(pooledBtn, nil, nil)
    assertEq(pBag, 0, "Pooled ItemButton resolves bagID = 0 (Backpack)")
    assertEq(pSlot, 14, "Pooled ItemButton with GetID()==0 falls through to slotIndex = 14 (no Lua 0-truthy trap)")
    assertEq(pExplicit, true, "Pooled ItemButton with explicit bagID/slotIndex flags explicitAPI = true")

    local modernMixinBtn = {
        GetSlotAndBagID = function() return 7, 3 end,
        GetID = function() return 0 end,
    }
    local mBag, mSlot, mExp = bco.ExtractButtonBagAndSlot(modernMixinBtn, nil, nil)
    assertEq(mBag, 3, "Modern GetSlotAndBagID resolves bagID = 3")
    assertEq(mSlot, 7, "Modern GetSlotAndBagID resolves slot = 7")
    assertEq(mExp, true, "Modern GetSlotAndBagID flags explicitAPI = true")

    local secureAttrBtn = {
        GetID = function() return 0 end,
        GetAttribute = function(_, attr)
            if attr == "bag" then return 2 end
            if attr == "slot" then return 9 end
            return nil
        end,
    }
    local sBag, sSlot, sExp = bco.ExtractButtonBagAndSlot(secureAttrBtn, nil, nil)
    assertEq(sBag, 2, "Secure attribute button resolves bag = 2")
    assertEq(sSlot, 9, "Secure attribute button resolves slot = 9")
    assertEq(sExp, true, "Secure attribute button flags explicitAPI = true")

    -- 5. 16001 `<secret number>` / `<secret string>` Firewall Regression (Blackrock Depths dungeon crash repro)
    -- Mimics WoW 16001's secret value trap where `val == val`, `val < x`, `val <= x`, or `#val` throws immediately!
    local secretMt = {
        __eq  = function() _G.error("ATTEMPT_TO_COMPARE_SECRET_VALUE") end,
        __lt  = function() _G.error("ATTEMPT_TO_COMPARE_SECRET_VALUE") end,
        __le  = function() _G.error("ATTEMPT_TO_COMPARE_SECRET_VALUE") end,
        __len = function() _G.error("ATTEMPT_TO_LEN_SECRET_VALUE") end,
    }
    local secretNum = _G.setmetatable({ __isMockSecret = true }, secretMt)
    -- Never write to `_G.issecretvalue` or `_G.ContainerFrameCombinedBags` (mutating Blizzard `_G` keys taints them!).
    -- Stub our own `WGH.Compat.IsSecretValue` wrapper and pass an explicit mock root array instead.
    local origCompatIsSecret = targetWGH.Compat.IsSecretValue
    local mockIsSecretFn = function(v)
        return type(v) == "table" and _G.rawget(v, "__isMockSecret") == true
    end
    targetWGH.Compat.IsSecretValue = mockIsSecretFn

    local okExtract, secBag, secSlot = pcall(function()
        local secretBtn = {
            bagID = secretNum,
            slotIndex = secretNum,
            GetID = function() return secretNum end,
            GetSlotAndBagID = function() return secretNum, secretNum end,
        }
        return bco.ExtractButtonBagAndSlot(secretBtn, nil, secretNum)
    end)

    local origNumSlots = targetWGH.Compat.GetContainerNumSlots
    local okCollect, collectedCount = pcall(function()
        targetWGH.Compat.GetContainerNumSlots = function(b) return b == 0 and 16 or 0 end
        local validBtn = {
            IsForbidden = function() return false end,
            IsShown     = function() return true end,
            IsVisible   = function() return true end,
            GetObjectType = function() return "ItemButton" end,
            GetWidth    = function() return 37 end,
            GetHeight   = function() return 37 end,
            GetID       = function() return 0 end,
            bagID       = 0,
            slotIndex   = 1,
        }
        local poisonedChild = {
            IsForbidden = function() return false end,
            IsShown     = function() return true end,
            IsVisible   = function() return true end,
            GetObjectType = function() return "Button" end,
            GetWidth    = function() return secretNum end,
            GetHeight   = function() return secretNum end,
            GetName     = function() return secretNum end,
            GetNumChildren = function() return secretNum end,
            GetChildren = function() end,
        }
        local mockCombinedRoot = {
            IsForbidden = function() return false end,
            IsShown     = function() return true end,
            GetNumChildren = function() return 2 end,
            GetChildren = function() return poisonedChild, validBtn end,
        }
        local map = bco.CollectVisibleBagSlotButtons({}, { mockCombinedRoot })
        local cnt = 0
        for _ in pairs(map) do cnt = cnt + 1 end
        return cnt
    end)
    targetWGH.Compat.GetContainerNumSlots = origNumSlots

    local okDrop, dropped = pcall(function()
        return targetWGH.Events.ShouldDropSecretEvent("CHAT_MSG_LOOT", secretNum, nil, nil, mockIsSecretFn)
    end)
    local okMoney, parsedCoin = pcall(function()
        return targetWGH:GetModule("Farming").ParseSelfMoneyMessage(secretNum)
    end)
    local okSync, parsedSync = pcall(function()
        return targetWGH:GetModule("PriceSync").DecodePacket(secretNum)
    end)

    targetWGH.Compat.IsSecretValue = origCompatIsSecret

    assertEq(okExtract, true, "ExtractButtonBagAndSlot never compares `<secret number>` fields before issecretvalue")
    assertEq(secBag, nil, "Secret button bagID rejected cleanly as nil")
    assertEq(secSlot, nil, "Secret button slot rejected cleanly as nil")
    assertEq(okCollect, true, "CollectVisibleBagSlotButtons survives `<secret number>` GetWidth/GetHeight/GetNumChildren without error")
    assertEq(collectedCount, 1, "CollectVisibleBagSlotButtons still harvests valid bag slot buttons alongside secret frames")
    assertEq(okDrop and dropped, true, "Events.ShouldDropSecretEvent drops secret event arg without `~= nil` pre-comparison")
    assertEq(okMoney and parsedCoin, 0, "Farming.ParseSelfMoneyMessage drops secret text before `== \"\"`")
    assertEq(okSync and parsedSync, nil, "PriceSync.DecodePacket drops secret payload before `== \"\"` or `#payload`")

    -- 6. Overlay Strata Promotion above `toplevel` Combined Backpack (`DIALOG` level 2, strictly below `TOOLTIP`)
    local stMed, lvMed = bco.ResolveOverlayStrata("MEDIUM")
    local stHigh, lvHigh = bco.ResolveOverlayStrata("HIGH")
    assertEq(stMed, "DIALOG", "MEDIUM bag slot promotes overlay to DIALOG strata above raised toplevel backpack")
    assertEq(lvMed, 2, "Overlay uses low DIALOG frameLevel (2) so popups and TOOLTIP stay on top")
    assertEq(stHigh, "DIALOG", "HIGH bag slot promotes overlay to DIALOG strata")
    assertEq(lvHigh, 2, "HIGH bag slot keeps low DIALOG frameLevel (2)")

    -- 7. Bag-Open Cleanup Session Latch (stays active as multiple slots are freed until bags close)
    -- Step A: Loot fills final slot while bags are closed -> full=true, latched=false, active=true
    local f1, l1, a1 = bc.ComputeNextCleanupState(false, true, false, true)
    assertEq(f1, true, "Closed bags hitting 0 free slots marks full = true")
    assertEq(l1, false, "Closed bags are not yet latched until opened")
    assertEq(a1, true, "Cleanup session is armed while full")

    -- Step B: User opens bags while full -> full=true, latched=true, active=true
    local f2, l2, a2 = bc.ComputeNextCleanupState(l1, f1, true, true)
    assertEq(f2, true, "Opening bags at 0 free slots keeps full = true")
    assertEq(l2, true, "Opening bags at 0 free slots latches cleanup session = true")
    assertEq(a2, true, "Cleanup session active on open")

    -- Step C: User deletes #1 and #2 while bags stay open (free slots > 0 -> nowFull=false) -> stays latched!
    local f3, l3, a3 = bc.ComputeNextCleanupState(l2, false, true, true)
    assertEq(f3, false, "Deleting an item flips raw full flag to false")
    assertEq(l3, true, "Cleanup session STAYS latched while bags remain open so user can delete multiple items")
    assertEq(a3, true, "Cleanup borders remain active and re-rank remaining cheap items")

    -- Step D: User closes bags after freeing slots -> unlatches & deactivates!
    local f4, l4, a4 = bc.ComputeNextCleanupState(l3, false, false, true)
    assertEq(f4, false, "Closing bags keeps full = false")
    assertEq(l4, false, "Closing bags releases cleanup session latch")
    assertEq(a4, false, "Cleanup borders turn completely off once bags close")

    -- Step E: User re-opens bags right after (with free space available) -> stays off!
    local _, l5, a5 = bc.ComputeNextCleanupState(l4, false, true, true)
    assertEq(l5, false, "Re-opening bags with free slots does NOT re-latch")
    assertEq(a5, false, "No borders shown when opening non-full bags")

    -- Step F: Full bags while closed, user drinks a potion from action bar without opening bags -> clears cleanly
    local _, l6, a6 = bc.ComputeNextCleanupState(false, false, false, true)
    assertEq(l6, false, "Freeing a slot while bags stayed closed keeps latch = false")
    assertEq(a6, false, "Freeing a slot while bags stayed closed disarms cleanup cleanly")

    -- 8. Options Protected Blocklist Input Resolver (Shift-Click links, numeric IDs, item names) & Add/List/Remove API
    assertEq(targetWGH.slashHandlers and targetWGH.slashHandlers["protect"], nil, "Legacy /wgh protect slash command is removed")

    local dLinkID, dLinkName = bc.ParseDirectItemQuery("|cffffffff|Hitem:1645::::::::60:::::|h[Morning Glory Dew]|h|r")
    assertEq(dLinkID, 1645, "ParseDirectItemQuery extracts itemID from Shift-Clicked item hyperlink")
    assertEq(dLinkName, nil, "Direct hyperlink returns nil name query")

    local dNumID = bc.ParseDirectItemQuery("#13446")
    assertEq(dNumID, 13446, "ParseDirectItemQuery extracts numeric #ItemID")

    local dNoID, dCleanName = bc.ParseDirectItemQuery("  [Morning Glory Dew]  ")
    assertEq(dNoID, nil, "Bracketed item name without hyperlink is treated as name query")
    assertEq(dCleanName, "Morning Glory Dew", "ParseDirectItemQuery trims whitespace and outer brackets")

    local origInv = targetWGH.realmDB.inventory
    targetWGH.realmDB.inventory = {
        ["TestChar"] = {
            bags = {
                [1645]  = 15,
                [14047] = 20,
                [14046] = 1,
            },
        },
    }
    local mockNames = {
        [1645]  = "Morning Glory Dew",
        [14047] = "Runecloth",
        [14046] = "Runecloth Bag",
    }
    local resExact = bc:ResolveItemInput("morning glory dew", function(id) return mockNames[id] end)
    local resPrefix = bc:ResolveItemInput("runecl", function(id) return mockNames[id] end)
    local resMissing, resErr = bc:ResolveItemInput("Totally Nonexistent Forever Item XYZ", function(id) return mockNames[id] end)
    targetWGH.realmDB.inventory = origInv

    assertEq(resExact, 1645, "ResolveItemInput matches case-insensitive item name from cache")
    assertEq(resPrefix, 14047, "ResolveItemInput prefers shortest prefix match ('Runecloth' over 'Runecloth Bag')")
    assertEq(resMissing, nil, "ResolveItemInput returns nil for unknown item name")
    assertEq(resErr, "NOT_FOUND", "ResolveItemInput reports NOT_FOUND error code")

    -- Isolate `WGH.db.protectedItems` during Add/List/Remove mutations so player's live saved list is untouched!
    local origProtectedMap = targetWGH.db.protectedItems
    targetWGH.db.protectedItems = {}
    local origCachedInfo = targetWGH.Compat.GetItemInfoCached
    targetWGH.Compat.GetItemInfoCached = function(id)
        if id == 1645 then return "Morning Glory Dew", nil, 1, 55, 45, nil, nil, 20, "", 132799, 100 end
        if id == 8766 then return "Morning Glory", nil, 1, 55, 45, nil, nil, 20, "", 132800, 100 end
        return origCachedInfo(id)
    end

    local okBuiltin, stBuiltin = bc:AddProtectedItem(6948) -- Hearthstone
    assertEq(okBuiltin, false, "Built-in utility item (Hearthstone) is not duplicated into custom blocklist")
    assertEq(stBuiltin, "BUILTIN_PROTECTED", "AddProtectedItem reports BUILTIN_PROTECTED")

    local okAdd1, stAdd1 = bc:AddProtectedItem(1645)
    local okDup1, stDup1 = bc:AddProtectedItem(1645)
    local okAdd2 = bc:AddProtectedItem(8766)
    assertEq(okAdd1 and stAdd1, "ADDED", "AddProtectedItem adds Morning Glory Dew (1645)")
    assertEq(okDup1, false, "Duplicate AddProtectedItem returns false")
    assertEq(stDup1, "ALREADY_PROTECTED", "Duplicate AddProtectedItem reports ALREADY_PROTECTED")
    assertEq(okAdd2, true, "AddProtectedItem adds second item (8766)")

    local pList, pCount = bc:GetCustomProtectedItemsList()
    assertEq(pCount, 2, "GetCustomProtectedItemsList returns exact count (2)")
    assertEq(pList[1].itemID, 8766, "GetCustomProtectedItemsList sorts alphabetically ('Morning Glory' before 'Morning Glory Dew')")
    assertEq(pList[2].itemID, 1645, "Second entry is 'Morning Glory Dew'")

    assertEq(bc:RemoveProtectedItem(8766), true, "RemoveProtectedItem removes protected item")
    local _, pCountAfter = bc:GetCustomProtectedItemsList()
    assertEq(pCountAfter, 1, "Protected count decrements to 1 after removal")

    -- 9. Live Bag-Picker & Autocomplete Search (`GetProtectPickerItems`) when Options closes the bag UI
    -- Bag contains: Hearthstone (6948, built-in protected), Morning Glory Dew (1645, custom protected above!),
    -- Crystal Vial (8925, 15c), Moonberry Juice (1645-sibling 8766, 65s), and Arcanite Bar (12360, 30g).
    local origPickerPrices = targetWGH.realmDB.prices
    targetWGH.realmDB.prices = {
        [13446] = { minBuyout = 18000 }, -- Major Healing Potion (in AH DB, NOT in bags)
    }
    local mockBagCounts = {
        [6948]  = 1,  -- Hearthstone (built-in protected -> excluded)
        [1645]  = 15, -- Morning Glory Dew (already custom protected -> excluded)
        [8925]  = 3,  -- Crystal Vial (125c -> cheapest unprotected bag item!)
        [8766]  = 13, -- Moonberry Juice (550c -> 2nd cheapest unprotected bag item!)
        [12360] = 2,  -- Arcanite Bar (300000c -> expensive unprotected bag item, still shown!)
    }
    local function mockMeta(id)
        if id == 8925  then return "Crystal Vial", 1, 132380, 125 end
        if id == 8766  then return "Moonberry Juice", 1, 132799, 550 end
        if id == 12360 then return "Arcanite Bar", 2, 134459, 300000 end
        if id == 13446 then return "Major Healing Potion", 1, 134834, 18000 end
        if id == 1645  then return "Morning Glory Dew", 1, 132800, 350 end
        return nil, 1, nil, 0
    end

    local emptyQueryList = bc:GetProtectPickerItems("", mockBagCounts, mockMeta)
    assertEq(#emptyQueryList, 3, "Empty query lists ALL 3 unprotected items in bags (excluding Hearthstone & already-protected 1645)")
    assertEq(emptyQueryList[1].itemID, 8925, "Cheapest bag item (Crystal Vial) appears 1st")
    assertEq(emptyQueryList[2].itemID, 8766, "2nd cheapest bag item (Moonberry Juice) appears 2nd")
    assertEq(emptyQueryList[3].itemID, 12360, "Higher-value bag item (Arcanite Bar) is also included in bag picker")

    local searchBagHit = bc:GetProtectPickerItems("moon", mockBagCounts, mockMeta)
    assertEq(#searchBagHit, 1, "Typing 'moon' filters bag items down to Moonberry Juice")
    assertEq(searchBagHit[1].itemID, 8766, "Search returns Moonberry Juice (8766)")

    -- Ensure 15,000-item `realmDB.prices` table is NEVER scanned or preloaded by GetProtectPickerItems (no client freeze!)
    local watchCalls = 0
    local origWatch = bc.WatchUncachedItemID
    bc.WatchUncachedItemID = function() watchCalls = watchCalls + 1 end
    targetWGH.realmDB.prices = {
        [13446] = { minBuyout = 18000 },
        [99123] = { minBuyout = 500 },
    }
    local searchNoStorm = bc:GetProtectPickerItems("st", mockBagCounts, mockMeta)
    bc.WatchUncachedItemID = origWatch
    assertEq(#searchNoStorm, 1, "Typing 'st' matches 'Crystal Vial' in bags and ignores `realmDB.prices` AH items")
    assertEq(searchNoStorm[1].itemID, 8925, "Substring 'st' in 'Crystal Vial' resolves strictly from player's bags")
    assertEq(watchCalls, 0, "Zero WatchUncachedItemID server requests triggered by AH price cache items")

    targetWGH.realmDB.prices = origPickerPrices
    targetWGH.Compat.GetItemInfoCached = origCachedInfo
    targetWGH.db.protectedItems = origProtectedMap
end)
