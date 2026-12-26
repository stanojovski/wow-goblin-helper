local _, ns = ...

ns.RegisterSuite("Ledger, Graph & Native AH UI", function(ctx)
    local targetWGH = ctx.WGH
    local assertEq  = ctx.assertEq
    local U         = ctx.U
    local Pricing   = ctx.Pricing
    local Ledger    = ctx.Ledger
    local AHMod     = ctx.AHMod
    local Dash      = ctx.Dash
    local nowTs     = ctx.nowTs

    -- 12. Ledger sale rate, name-keyed sales, expenses & net worth snapshots
    local mockLedger = { items = {}, history = {}, netWorth = {} }
    Ledger:RecordEvent(mockLedger, "SALE", 3827, 5, 50000, nowTs - 3600, "Mana Potion")
    Ledger:RecordEvent(mockLedger, "SALE", 3827, 5, 50000, nowTs - 7200, "Mana Potion")
    Ledger:RecordEvent(mockLedger, "SALE", nil, 2, 15000, nowTs - 1800, "SyntheticUnresolvedItem_XYZ")
    Ledger:RecordEvent(mockLedger, "EXPIRED", 3827, 1, 0, nowTs - 10800, "Mana Potion")
    Ledger:RecordEvent(mockLedger, "BUY", 1001, 20, 20000, nowTs - 3600, "Linen Cloth")
    Ledger:RecordEvent(mockLedger, "VENDOR_BUY", nil, 1, 5000, nowTs - 1000, "Vendor Purchase")
    Ledger:RecordEvent(mockLedger, "CRAFT", 3827, 1, 8000, nowTs - 900, "Mana Potion")

    local rate, attempts = Ledger:CalculateSaleRate(mockLedger.items[3827])
    assertEq(attempts, 11, "Unit-weighted Sale Rate counts 10 sold + 1 expired = 11 units")
    assertEq(U.Round(rate * 100), 91, "Unit-weighted Sale Rate computes 10/11 = 91%")
    assertEq(mockLedger.items["name:SyntheticUnresolvedItem_XYZ"] and mockLedger.items["name:SyntheticUnresolvedItem_XYZ"].soldGold, 15000, "Ledger tracks sale revenue by itemName when itemID is nil")

    local sum1d = Ledger:GetPeriodSummary(1, nowTs, mockLedger)
    assertEq(sum1d.sales, 115000, "Ledger sums 24h AH sales")
    assertEq(sum1d.vendorBuys, 5000, "Ledger sums 24h vendor spend")
    assertEq(sum1d.craftSpend, 8000, "Ledger sums 24h crafting spend")
    assertEq(sum1d.net, 90000, "Ledger computes 24h net cashflow (115000 - 20000 - 5000)")

    Ledger:RecordNetWorthPoint(mockLedger.netWorth, "Goblin-Realm", 100000, 150000, nowTs - 600, true)
    Ledger:RecordNetWorthPoint(mockLedger.netWorth, "Goblin-Realm", 100000, 150000, nowTs - 500, false)
    Ledger:RecordNetWorthPoint(mockLedger.netWorth, "Goblin-Realm", 125000, 175000, nowTs - 400, false)
    assertEq(#mockLedger.netWorth["Goblin-Realm"], 2, "Ledger throttles duplicate net worth points and records changes")

    -- Sale revenue excludes refunded deposit, handles unread/commodity mails & identical-stack deduplication
    assertEq(Ledger:ComputeSaleNetCopper(10000, 10000, 300, 500, 9800, 1), 9500, "Ledger excludes refunded deposit from AH sale revenue")
    assertEq(Ledger:ComputeSaleNetCopper(140, 140, 150, 350, 6800, 50), 6650, "Ledger computes exact revenue for stacked commodity sales")

    local pName1, pQty1 = Ledger:ParseSoldSubject("Auction successful: Silk Cloth (50)")
    assertEq(pName1, "Silk Cloth", "ParseSoldSubject extracts item name from stacked subject")
    assertEq(pQty1, 50, "ParseSoldSubject extracts stack quantity from subject")
    local pName2, pQty2 = Ledger:ParseSoldSubject("Auction successful: Green Hills of Stranglethorn - Page 26")
    assertEq(pName2, "Green Hills of Stranglethorn - Page 26", "ParseSoldSubject preserves item names with numbers")
    assertEq(pQty2, 1, "ParseSoldSubject defaults to quantity 1 when no stack suffix")

    local occFirstOpen = {}
    local k1 = Ledger:BuildMailDedupKey("seller", "Silk Cloth", 20, 3800, 29.5, 1700500000, occFirstOpen)
    local k2 = Ledger:BuildMailDedupKey("seller", "Silk Cloth", 20, 3800, 29.5, 1700500000, occFirstOpen)
    assertEq(k1 ~= k2, true, "Ledger assigns distinct keys to multiple identical stacks in the same inbox")

    local occReopen = {}
    local k1Later = Ledger:BuildMailDedupKey("seller", "Silk Cloth", 20, 3800, 29.5 - (600 / 86400), 1700500600, occReopen)
    assertEq(k1Later, k1, "Ledger dedup key stays invariant when reopening mailbox later without looting")

    -- All-Characters (Realm) Ledger & Net Worth aggregation
    local charB = { items = {}, history = {} }
    Ledger:RecordEvent(charB, "SALE", 3827, 3, 30000, nowTs - 1200, "Mana Potion")
    Ledger:RecordEvent(charB, "VENDOR_SELL", nil, 1, 10000, nowTs - 600, "Vendor Sale")
    local charsMap = { ["Player-1-A"] = mockLedger, ["Player-1-B"] = charB }
    local realmSum = Ledger:GetRealmPeriodSummary(1, nowTs, charsMap)
    assertEq(realmSum.sales, 145000, "Realm Ledger sums AH sales across all characters")
    assertEq(realmSum.vendorSales, 10000, "Realm Ledger sums vendor sales across all characters")
    local realmItems = Ledger:GetRealmTrackedItemsList(charsMap)
    assertEq(realmItems[1] and realmItems[1].soldGold, 130000, "Realm Ledger aggregates per-item revenue across characters")

    -- O(1) Recipe spell lookup via recipesBySpell
    targetWGH.realmDB.recipesBySpell = {
        [88001] = { recipeID = 88001, name = "Elixir A", outputItemID = 7001 },
    }
    Ledger:InvalidateRecipeLookup()
    assertEq(Ledger:FindRecipeBySpellID(88001) and Ledger:FindRecipeBySpellID(88001).name, "Elixir A", "Ledger O(1) lookup finds known recipe spell")
    assertEq(Ledger:FindRecipeBySpellID(999999), nil, "Ledger O(1) lookup returns nil on combat spell miss")
    targetWGH.realmDB.recipesBySpell[88002] = { recipeID = 88002, name = "Elixir B", outputItemID = 7002 }
    Ledger:InvalidateRecipeLookup()
    assertEq(Ledger:FindRecipeBySpellID(88002) and Ledger:FindRecipeBySpellID(88002).name, "Elixir B", "Ledger lookup picks up newly learned recipes")

    -- Buyer & Expired mail subjects, liveBuyCredits dedup & Realm Net Worth
    local wName, wQty = Ledger:ParseWonSubject("Auction won: Purple Lotus (20)")
    assertEq(wName, "Purple Lotus", "ParseWonSubject parses stacked buyer mail item name")
    assertEq(wQty, 20, "ParseWonSubject parses stacked buyer mail quantity")
    assertEq(Ledger:ComputeBuyerPaidCopper(5000, 5000, 20, true), 100000, "ComputeBuyerPaidCopper multiplies unit buyout * stack count for commodities")
    assertEq(Ledger:ComputeBuyerPaidCopper(50000, 50000, 1, false), 50000, "ComputeBuyerPaidCopper keeps single-item buyout intact")
    assertEq(Ledger:ComputeBuyerPaidCopper(1, 1, 4, true), 0, "ComputeBuyerPaidCopper rejects WoW: Forever 1c dummy buyer invoice placeholder")

    local expName1, expQty1 = Ledger:ParseExpiredSubject("Auction expired: Thorium Ore (20)")
    assertEq(expName1, "Thorium Ore", "ParseExpiredSubject strips stack suffix from expired auction mail")
    assertEq(expQty1, 20, "ParseExpiredSubject extracts stack count from expired auction mail")
    assertEq(Ledger:ParseExpiredSubject("Hey your guild sub Expired yesterday"), nil, "ParseExpiredSubject ignores ordinary player mail containing 'Expired'")

    local dedupCharDB = { items = {}, history = {}, liveBuyCredits = { [8831] = 20, ["name:Purple Lotus"] = 20 } }
    assertEq(Ledger:ConsumeLiveBuyCredit(dedupCharDB, 8831, "Purple Lotus", 20), true, "ConsumeLiveBuyCredit suppresses duplicate mailbox BUY after live AH capture")
    assertEq(Ledger:ConsumeLiveBuyCredit(dedupCharDB, 8831, "Purple Lotus", 20), false, "ConsumeLiveBuyCredit allows subsequent uncredited mailbox BUY")

    Ledger:RecordEvent(dedupCharDB, "SALE", 4306, 20, 4000, nowTs, "Silk Cloth")
    Ledger:RecordEvent(dedupCharDB, "CANCELED", 4306, 20, 0, nowTs, "Silk Cloth")
    local silkRate, silkAttempts = Ledger:CalculateSaleRate(dedupCharDB.items[4306])
    assertEq(silkAttempts, 40, "Unit-weighted Sale Rate counts 20 sold + 20 canceled = 40 total units")
    assertEq(U.Round(silkRate * 100), 50, "Unit-weighted Sale Rate computes 20 / 40 = 50%")

    local nwMap = {
        ["Main"] = { { ts = nowTs - (5 * 86400), gold = 1000000, total = 1000000 }, { ts = nowTs - 60, gold = 1200000, total = 1200000 } },
        ["NewAlt"] = { { ts = nowTs - 60, gold = 500000, total = 500000 } },
    }
    local nwSeries = Ledger:GetRealmNetWorthSeries(7, nwMap, nowTs)
    assertEq(nwSeries[1] and nwSeries[1].gold, 1000000, "Realm Net Worth excludes new alt prior to its first snapshot")
    assertEq(nwSeries[2] and nwSeries[2].gold, 1700000, "Realm Net Worth includes new alt from its first snapshot onward")

    -- Time-windowed Ledger item queries & amortized batch compaction
    local winCharDB = { items = {}, history = {} }
    Ledger:RecordEvent(winCharDB, "SALE", 13468, 2, 80000, nowTs - (10 * 86400), "Black Lotus")
    Ledger:RecordEvent(winCharDB, "SALE", 13468, 1, 45000, nowTs - 3600, "Black Lotus")
    local items24h = Ledger:GetTrackedItemsList(winCharDB, 1, nowTs)
    local itemsAll = Ledger:GetTrackedItemsList(winCharDB, 0, nowTs)
    assertEq(items24h[1] and items24h[1].soldQty, 1, "24h Ledger item table shows only last 24h sales (1x)")
    assertEq(items24h[1] and items24h[1].soldGold, 45000, "24h Ledger item table sums only last 24h revenue")
    assertEq(itemsAll[1] and itemsAll[1].soldQty, 3, "All-Time Ledger item table shows cumulative sales (3x)")

    local batchCharDB = { items = {}, history = {} }
    for idx = 1, 901 do
        Ledger:RecordEvent(batchCharDB, "VENDOR_BUY", nil, 1, idx, nowTs + idx, "BatchItem")
    end
    assertEq(#batchCharDB.history, 800, "Ledger batch-compacts history to MAX_HISTORY (800) once threshold (901) is crossed")
    assertEq(batchCharDB.history[1] and batchCharDB.history[1].copper, 102, "Ledger batch compaction drops oldest 101 entries cleanly")
    assertEq(batchCharDB.history[800] and batchCharDB.history[800].copper, 901, "Ledger batch compaction preserves newest entry at tail")

    -- Bulk commodity Sale Rate, Craft Coalescing, Archived 30d Rollups, Multi-Resolution Net Worth & Graph X-Ticks/Hover
    local elixirDB = { items = {}, history = {} }
    Ledger:RecordEvent(elixirDB, "SALE", 8951, 23, 28012, nowTs - 600, "Elixir of Greater Defense")
    for cIdx = 1, 4 do
        Ledger:RecordEvent(elixirDB, "CANCELED", 8951, 1, 0, nowTs - (100 * cIdx), "Elixir of Greater Defense")
    end
    local elixirRate, elixirUnits = Ledger:CalculateSaleRate(elixirDB.items[8951])
    assertEq(elixirUnits, 27, "Bulk commodity Sale Rate tracks 23 sold + 4 canceled = 27 units")
    assertEq(U.Round(elixirRate * 100), 85, "Bulk commodity Sale Rate computes 85% (not 20% mail-count distortion)")

    local craftCoalDB = { items = {}, history = {} }
    for pIdx = 1, 50 do
        Ledger:RecordEvent(craftCoalDB, "CRAFT", 13446, 1, 2500, nowTs + (pIdx * 3), "Major Healing Potion")
    end
    assertEq(#craftCoalDB.history, 1, "Consecutive crafts within 5m coalesce into 1 history entry")
    assertEq(craftCoalDB.history[1].qty, 50, "Coalesced CRAFT entry sums total quantity (50)")
    assertEq(craftCoalDB.history[1].copper, 125000, "Coalesced CRAFT entry sums total craft spend (12g50s)")

    local rollDB = { items = {}, history = {}, archivedDays = {} }
    Ledger:RecordEvent(rollDB, "SALE", 13468, 1, 500000, nowTs - (10 * 86400), "Black Lotus")
    for vIdx = 1, 905 do
        Ledger:RecordEvent(rollDB, "VENDOR_SELL", nil, 1, 100, nowTs - 1000 + vIdx, "Vendor Junk")
    end
    local sum30dRoll = Ledger:GetPeriodSummary(30, nowTs, rollDB)
    assertEq(sum30dRoll.sales, 500000, "Archived day rollup preserves 10-day-old 50g AH sale after 905 newer events")
    assertEq(sum30dRoll.vendorSales, 90500, "Archived day rollup + live history sum exact total vendor sales (905 * 1s)")

    local stepNW = {}
    Ledger:RecordNetWorthPoint(stepNW, "StepChar", 3450000, 3450000, nowTs - 50000, true)
    Ledger:RecordNetWorthPoint(stepNW, "StepChar", 5460000, 5460000, nowTs, false)
    assertEq(#stepNW["StepChar"], 3, "RecordNetWorthPoint inserts pre-jump flat anchor after >= 15m idle gap")
    assertEq(stepNW["StepChar"][2].gold, 3450000, "Pre-jump anchor holds prior 345g balance right up to jump timestamp")

    local multiNW = { ["LongChar"] = {} }
    for h = 600, 1, -1 do
        Ledger:RecordNetWorthPoint(multiNW, "LongChar", 100000 + (600 - h) * 500, 100000 + (600 - h) * 500, nowTs - (h * 3600), true)
    end
    assertEq(#multiNW["LongChar"] <= 480, true, "Multi-resolution compaction keeps 25-day series <= 480 points")
    assertEq(multiNW["LongChar"][1].ts <= (nowTs - (24 * 86400)), true, "Multi-resolution compaction preserves full 25-day earliest history")

    local ticks24h = Dash.ComputeXAxisTicks(nowTs - 86400, nowTs, 1, 100, 618)
    local ticks7d  = Dash.ComputeXAxisTicks(nowTs - (7 * 86400), nowTs, 7, 100, 618)
    assertEq(#ticks24h >= 5, true, "24h graph generates >= 5 non-overlapping X-axis time markers")
    assertEq(ticks24h[1] and string.find(ticks24h[1].label, "/") == nil, true, "24h graph left endpoint omits redundant MM/DD date")
    assertEq(ticks24h[#ticks24h] and string.find(ticks24h[#ticks24h].label, "/") == nil, true, "24h graph right endpoint omits redundant MM/DD date")
    assertEq(#ticks7d >= 6,  true, "7d graph generates >= 6 daily X-axis time markers")

    -- Alt-to-alt gold transfer bridge (eliminates -50g/+50g V-dips in All-Chars Net Worth both before & after looting!)
    local altNWMap = {
        ["BankAlt"] = {
            { ts = nowTs - 7200, gold = 2000000, total = 2000000 }, -- 200g
            { ts = nowTs - 3600, gold = 1499970, total = 1499970 }, -- Mailed 50g (-50g - 30c postage)
        },
        ["MainChar"] = {
            { ts = nowTs - 7200, gold = 3610000, total = 3610000 }, -- 361g
        },
    }
    -- 1) Unlooted (still sitting in MainChar's mailbox): All-Chars stays flat at 560g 99s 70c!
    local unlootedTransfers = {
        { srcKey = "BankAlt", destKey = "MainChar", copper = 500000, sendTs = nowTs - 3600, recvTs = nil },
    }
    local nwUnlooted = Ledger:GetRealmNetWorthSeries(1, altNWMap, nowTs, unlootedTransfers)
    assertEq(nwUnlooted[#nwUnlooted] and nwUnlooted[#nwUnlooted].gold, 5609970, "Unlooted 50g alt mail keeps All-Chars Net Worth flat (only -30c postage)")

    -- 2) Looted 3 minutes later on MainChar: historical [sendTs, recvTs) gap stays flat AND post-loot never double-counts!
    altNWMap["MainChar"][2] = { ts = nowTs - 3420, gold = 4110000, total = 4110000 } -- Looted +50g -> 411g
    local lootedTransfers = {
        { srcKey = "BankAlt", destKey = "MainChar", copper = 500000, sendTs = nowTs - 3600, recvTs = nowTs - 3420 },
    }
    local nwLooted = Ledger:GetRealmNetWorthSeries(1, altNWMap, nowTs, lootedTransfers)
    local minSeenGold = math.huge
    for _, pt in ipairs(nwLooted) do
        if pt.gold < minSeenGold then minSeenGold = pt.gold end
    end
    assertEq(minSeenGold, 5609970, "Looted 50g alt mail eliminates historical -50g V-dip across [sendTs, recvTs)")
    assertEq(nwLooted[#nwLooted] and nwLooted[#nwLooted].gold, 5609970, "Looted 50g alt mail never double-counts after recvTs")

    -- WoW: Forever surname & title normalization + unambiguous character registry ("Roxors Banker" vs "Roxors Boxors")
    local Compat = targetWGH.Compat
    local Inv = ctx.Inv
    local fn1, sn1 = Compat.NormalizeCharacterNames("Roxors", "Roxors Banker", nil, nil)
    local fn2, sn2 = Compat.NormalizeCharacterNames("Roxors", "Master Sergeant Roxors Boxors", "Master Sergeant", nil)
    local fn3      = Compat.NormalizeCharacterNames("Roxors", "Roxors Boxors, Champion of the Naaru", nil, nil)
    local fn4      = Compat.NormalizeCharacterNames("Roxors", "Roxors Boxors the Patient", nil, " the Patient")
    assertEq(fn1, "Roxors Banker", "NormalizeCharacterNames preserves Forever surname ('Roxors Banker')")
    assertEq(sn1, "Roxors", "NormalizeCharacterNames preserves Forever first name ('Roxors')")
    assertEq(fn2, "Roxors Boxors", "NormalizeCharacterNames strips Classic PvP rank prefix before Forever surname")
    assertEq(sn2, "Roxors", "NormalizeCharacterNames keeps first name alongside PvP rank strip")
    assertEq(fn3, "Roxors Boxors", "NormalizeCharacterNames strips comma suffix title cleanly")
    assertEq(fn4, "Roxors Boxors", "NormalizeCharacterNames strips space suffix title cleanly")

    Inv:RegisterCharacterIdentity(targetWGH.realmDB, "GUID-Main", "Roxors Boxors", "Roxors")
    Inv:RegisterCharacterIdentity(targetWGH.realmDB, "GUID-Bank", "Roxors Banker", "Roxors")
    Inv:RegisterCharacterIdentity(targetWGH.realmDB, "GUID-Solo", "Mulechar", "Mulechar")
    assertEq(Inv:ResolveAltCharKey("Roxors Boxors"), "GUID-Main", "ResolveAltCharKey resolves 'Roxors Boxors' to Main GUID")
    assertEq(Inv:ResolveAltCharKey("roxors banker"), "GUID-Bank", "ResolveAltCharKey resolves 'roxors banker' to Bank Alt GUID without collision")
    assertEq(Inv:ResolveAltCharKey("Roxors"), nil, "ResolveAltCharKey refuses ambiguous bare shared first name 'Roxors'")
    assertEq(Inv:ResolveAltCharKey("Mulechar"), "GUID-Solo", "ResolveAltCharKey allows unambiguous single-name alt")

    -- State-and-delta mail engine: wallet-delta send (even with hintCopper=0), stranger protection, new-alt auto-bind & self-healing
    local myLiveKey = Compat.GetCharacterKey()
    Inv:RegisterCharacterIdentity(targetWGH.realmDB, myLiveKey, "Roxors Banker", "Roxors")

    -- A) Outgoing 55g mail to Roxors Boxors with hintCopper=0 (simulating SetSendMailMoney bypassed; wallet drops -55g00s30c)
    Ledger:StageOutgoingMail("Roxors Boxors", 0, 0, false, 100.0)
    local sendMatched = Ledger:ReconcileAltMailMoneyDelta(-550030, nowTs - 120, 100.2)
    local transfers = targetWGH.realmDB.ledger.altTransfers
    local trKnown = transfers[#transfers]
    assertEq(sendMatched, true, "Wallet-delta outgoing capture commits 55g transfer without needing SetSendMailMoney")
    assertEq(trKnown and trKnown.destKey, "GUID-Main", "Outgoing 55g transfer binds immediately to Roxors Boxors GUID")
    assertEq(trKnown and trKnown.copper, 550000, "Wallet-delta subtracts 30c postage to extract exact 55g (550000c)")

    -- B) Outgoing 20g mail to a stranger ("RandomGuy") stays unbound (destKey == nil) and NEVER inflates Realm Net Worth!
    Ledger:StageOutgoingMail("RandomGuy", 0, 0, false, 110.0)
    Ledger:ReconcileAltMailMoneyDelta(-200030, nowTs - 110, 110.1)
    local trStranger = transfers[#transfers]
    assertEq(trStranger and trStranger.destKey, nil, "Mail to unknown recipient leaves destKey nil")
    targetWGH.realmDB.ledger.netWorth[myLiveKey] = {
        { ts = nowTs - 200, gold = 1000000, total = 1000000 },
        { ts = nowTs - 120, gold = 449970,  total = 449970 },
        { ts = nowTs - 110, gold = 249940,  total = 249940 },
    }
    targetWGH.realmDB.ledger.netWorth["GUID-Main"] = {
        { ts = nowTs - 200, gold = 5000000, total = 5000000 },
    }
    local nwWithStranger = Ledger:GetRealmNetWorthSeries(1, targetWGH.realmDB.ledger.netWorth, nowTs, transfers)
    -- 249940 (Banker) + 5000000 (Main) + 550000 (Roxors Boxors in-transit) + 0 (RandomGuy ignored!) = 5799940
    assertEq(nwWithStranger[#nwWithStranger] and nwWithStranger[#nwWithStranger].gold, 5799940, "Unbound stranger mail is strictly excluded from All-Chars Net Worth")

    -- C) If "RandomGuy" turns out to be a brand-new alt on your account and logs in, BindPendingTransfersForChar activates it!
    local boundCount = Ledger:BindPendingTransfersForChar("GUID-NewAlt", "randomguy")
    assertEq(boundCount, 1, "Logging into newly created alt binds pending mail transfer retroactively")
    assertEq(trStranger.destKey, "GUID-NewAlt", "Pending transfer destKey upgrades to new alt's GUID")

    -- D) Self-healing inbox invariant closes disappeared seenInInbox transfer against receiver's Net Worth jump
    trKnown.seenInInbox = true
    targetWGH.realmDB.ledger.netWorth["GUID-Main"][2] = { ts = nowTs - 60, gold = 5550000, total = 5550000 }
    local healedCount = Ledger:SelfHealDisappearedInboxTransfers("GUID-Main", {}, nowTs, 200.0)
    assertEq(healedCount, 1, "SelfHealDisappearedInboxTransfers closes transfer once mail is gone from receiver's inbox")
    assertEq(trKnown.recvTs, nowTs - 60, "Self-healing stamps recvTs to receiver's exact +55g snapshot timestamp")

    local cx, cy = {}, {}
    local flatThenJumpSeries = {
        { ts = nowTs - 86400, gold = 3450000, total = 3450000 },
        { ts = nowTs - 14400, gold = 5460000, total = 5460000 },
        { ts = nowTs,         gold = 5460000, total = 5460000 },
    }
    Dash.BuildSmoothCurvePixels(flatThenJumpSeries, false, nowTs - 86400, 86400, 3450000, 2010000, 100, 24, 618, 116, cx, cy)
    assertEq(#cx < 30, true, "Flat horizontal stretches coalesce into single segments (< 30 points instead of ~150)")

    local midHover = Dash.SampleHoverAtPixelX(250, flatThenJumpSeries, cx, cy, false, nowTs - 86400, 86400, 3450000, 2010000, 100, 24, 618, 116)
    local endHover = Dash.SampleHoverAtPixelX(718, flatThenJumpSeries, cx, cy, false, nowTs - 86400, 86400, 3450000, 2010000, 100, 24, 618, 116)
    assertEq(midHover and midHover.gold, 3450000, "Hovering overnight idle stretch reports flat 345g (not interpolated ramp)")
    assertEq(endHover and endHover.gold, 5460000, "Hovering right endpoint reports exact 546g current balance")

    -- Native Sell-Frame zero-taint readiness gate & Canceling live removal
    assertEq(type(AHMod and AHMod.SyncSellFrameEvents), "function", "AuctionHouse exposes SyncSellFrameEvents")
    assertEq(type(AHMod and AHMod.WarmBagItemsForAH), "function", "AuctionHouse exposes WarmBagItemsForAH")
    local okWarm, warmErr = pcall(AHMod.WarmBagItemsForAH, AHMod, true)
    assertEq(okWarm, true, "WarmBagItemsForAH executes cleanly across live bags (" .. tostring(warmErr or "ok") .. ")")

    local realLoc = nil
    for _, b in ipairs(targetWGH.Compat.GetPlayerBagIDs()) do
        local nSlots = targetWGH.Compat.GetContainerNumSlots(b)
        for s = 1, nSlots do
            local id, cnt = targetWGH.Compat.GetContainerItemMinimal(b, s)
            if id and (cnt or 0) > 0 then
                if ItemLocation and ItemLocation.CreateFromBagAndSlot then
                    realLoc = ItemLocation:CreateFromBagAndSlot(b, s)
                else
                    realLoc = { bagID = b, slotIndex = s }
                end
                break
            end
        end
        if realLoc then break end
    end

    local mockEvents = {}
    local postBtnEnabled = false
    local depositVal = nil
    local currentLoc = nil
    local mockSellFrame = {
        IsShown = function() return true end,
        GetItem = function() return currentLoc end,
        GetDeposit = function() return depositVal end,
        GetDuration = function() return 1 end,
        GetQuantity = function() return 1 end,
        CanPostItem = function(self)
            local item = self:GetItem()
            if item == nil then return false end
            return 100000 >= self:GetDeposit()
        end,
        RegisterEvent = function(_, ev) mockEvents[ev] = true end,
        UnregisterEvent = function(_, ev) mockEvents[ev] = nil end,
        PostButton = {
            IsEnabled = function() return postBtnEnabled end,
            Enable = function() postBtnEnabled = true end,
            Disable = function() postBtnEnabled = false end,
        },
    }

    AHMod.SyncSellFrameEvents(mockSellFrame)
    assertEq(mockEvents["AUCTION_HOUSE_THROTTLED_SYSTEM_READY"], true, "Empty SellFrame keeps THROTTLED_SYSTEM_READY armed")
    assertEq(postBtnEnabled, false, "Empty SellFrame keeps PostButton disabled")

    if realLoc then
        currentLoc = realLoc
        depositVal = nil
        AHMod.SyncSellFrameEvents(mockSellFrame)
        assertEq(mockEvents["AUCTION_HOUSE_THROTTLED_SYSTEM_READY"], nil, "Nil deposit unregisters THROTTLED_SYSTEM_READY before line 477 can crash")
        assertEq(postBtnEnabled, false, "Nil deposit keeps PostButton disabled while metadata loads")

        local hasKeyInfo = C_AuctionHouse and C_AuctionHouse.GetItemKeyFromItem and C_AuctionHouse.GetItemKeyInfo
        local keyReady = true
        if hasKeyInfo then
            local okK, ik = pcall(C_AuctionHouse.GetItemKeyFromItem, realLoc)
            if okK and ik then
                local okI, info = pcall(C_AuctionHouse.GetItemKeyInfo, ik)
                keyReady = okI and (info ~= nil)
            end
        end
        depositVal = 20
        AHMod.SyncSellFrameEvents(mockSellFrame)
        if keyReady then
            assertEq(mockEvents["AUCTION_HOUSE_THROTTLED_SYSTEM_READY"], true, "Resolved deposit re-registers THROTTLED_SYSTEM_READY")
            assertEq(postBtnEnabled, true, "Resolved deposit enables PostButton automatically once CanPostItem succeeds")
        end
    end

    local savedPrint = targetWGH.Print
    targetWGH.Print = function() end
    local cancelActiveDB = Pricing:GetActivePriceDB()
    cancelActiveDB.prices = {
        [7080]  = { minBuyout = 72240, marketValue = 80000, quantity = 5, lastSeen = nowTs },
        [12432] = { minBuyout = 2288,  marketValue = 2500,  quantity = 3, lastSeen = nowTs },
        [12435] = { minBuyout = 20000, marketValue = 20000, quantity = 1, lastSeen = nowTs },
    }

    local prevOwned = {}
    for i, entry in ipairs(AHMod:GetOwnedAuctionsSnapshot()) do
        prevOwned[i] = entry
    end

    AHMod:SetOwnedAuctionsForTest({
        { auctionID = 9001, itemID = 7080,  name = "Essence of Water", quantity = 1, unitPrice = 86999 },
        { auctionID = 9002, itemID = 12432, name = "Ice Thistle E'ko", quantity = 1, unitPrice = 2290 },
        { auctionID = 9003, itemID = 12435, name = "Frostmaul E'ko",   quantity = 1, unitPrice = 20000 },
    })

    local canceledIDs = {}
    local function mockCancelCall(aid)
        canceledIDs[#canceledIDs + 1] = aid
    end

    local c1 = AHMod:CancelNextUndercut(mockCancelCall)
    local c2 = AHMod:CancelNextUndercut(mockCancelCall)
    local c3 = AHMod:CancelNextUndercut(mockCancelCall)
    assertEq(c1, 9001, "First CancelNextUndercut targets Essence of Water (9001)")
    assertEq(c2, 9002, "Second CancelNextUndercut skips in-flight 9001 and targets next undercut (9002)")
    assertEq(c3, nil,  "Third CancelNextUndercut does not cancel Lowest auction (9003) or re-cancel 9001/9002")
    assertEq(#canceledIDs, 2, "Only 2 CancelAuction calls dispatched for 2 undercuts")

    AHMod:OnAuctionCanceled("AUCTION_CANCELED", 9001)
    assertEq(#AHMod:GetOwnedAuctionsSnapshot(), 2, "AUCTION_CANCELED immediately removes canceled auction from ownedAuctions")

    AHMod:OnCancelFailed()
    assertEq(AHMod:CancelNextUndercut(mockCancelCall), 9002, "OnCancelFailed restores failed cancel so CancelNextUndercut can retry 9002")

    AHMod:OnAuctionCanceledSystemMsg(true)
    local snapAfter = AHMod:GetOwnedAuctionsSnapshot()
    assertEq(#snapAfter, 1, "ERR_AUCTION_REMOVED fallback removes FIFO pending auction when AUCTION_CANCELED omits ID")
    assertEq(snapAfter[1] and snapAfter[1].auctionID, 9003, "Only non-undercut Lowest auction (9003) remains in Canceling list")

    AHMod:SetOwnedAuctionsForTest(prevOwned)
    targetWGH.Print = savedPrint

    -- 15. Secret-Value Firewall, Session-Scoped Event Lifecycle, Player Unit Events & Dev Error Ring Buffer
    local Events = targetWGH.Events
    local CQ = ctx.CQ
    local secretTok = {}
    local function mockIsSecret(v)
        return v == secretTok
    end

    assertEq(Events.ShouldDropSecretEvent("CHAT_MSG_SYSTEM", secretTok, nil, nil, mockIsSecret), true, "Firewall drops secret CHAT_MSG_SYSTEM msg")
    assertEq(Events.ShouldDropSecretEvent("CHAT_MSG_SYSTEM", "Auction canceled.", nil, nil, mockIsSecret), false, "Firewall allows normal CHAT_MSG_SYSTEM msg")
    assertEq(Events.ShouldDropSecretEvent("CHAT_MSG_LOOT", secretTok, nil, nil, mockIsSecret), true, "Firewall drops secret CHAT_MSG_LOOT text")
    assertEq(Events.ShouldDropSecretEvent("CHAT_MSG_LOOT", "You receive loot: [Icecap]", nil, nil, mockIsSecret), false, "Firewall allows normal CHAT_MSG_LOOT text")
    assertEq(Events.ShouldDropSecretEvent("CHAT_MSG_RAID_BOSS_EMOTE", secretTok, nil, nil, mockIsSecret), true, "Firewall wildcard rule covers all CHAT_MSG_* events")
    assertEq(Events.ShouldDropSecretEvent("UI_INFO_MESSAGE", 51, secretTok, nil, mockIsSecret), true, "Firewall drops secret UI_INFO_MESSAGE arg2")
    assertEq(Events.ShouldDropSecretEvent("UI_INFO_MESSAGE", 51, "Trade complete.", nil, mockIsSecret), false, "Firewall allows normal UI_INFO_MESSAGE arg2")
    assertEq(Events.ShouldDropSecretEvent("UNIT_SPELLCAST_SUCCEEDED", "player", "cast-1", secretTok, mockIsSecret), true, "Firewall drops secret UNIT_SPELLCAST_SUCCEEDED spellID")
    assertEq(Events.ShouldDropSecretEvent("UNIT_SPELLCAST_SUCCEEDED", "player", "cast-1", 17556, mockIsSecret), false, "Firewall allows normal UNIT_SPELLCAST_SUCCEEDED spellID")
    assertEq(Events.ShouldDropSecretEvent("UNIT_SPELLCAST_SUCCEEDED", "player", "Cast-3-24811", 9858, "CastBar-CA77BF34992FC1F1"), false, "Firewall ignores non-function 4th event arg (CastBar ID) instead of treating it as checkFn")
    assertEq(Events.ShouldDropSecretEvent("CHAT_MSG_LOOT", "You receive loot: [Icecap]", "", "", "General"), false, "Firewall ignores 4th+ CHAT_MSG string args safely")
    assertEq(Events.ShouldDropSecretEvent("GET_ITEM_INFO_RECEIVED", secretTok, true, nil, mockIsSecret), true, "Firewall drops secret GET_ITEM_INFO_RECEIVED itemID")
    assertEq(Events.ShouldDropSecretEvent("ITEM_DATA_LOAD_RESULT", 13446, secretTok, nil, mockIsSecret), true, "Firewall drops secret ITEM_DATA_LOAD_RESULT success flag")

    assertEq(Events:IsPlayerUnitEventRegistered("UNIT_SPELLCAST_SUCCEEDED", Ledger), true, "Ledger uses C++-filtered player unit event for UNIT_SPELLCAST_SUCCEEDED")
    assertEq(Events:IsRegistered("UNIT_SPELLCAST_SUCCEEDED", Ledger), false, "Ledger is NOT subscribed to global 80-player UNIT_SPELLCAST_SUCCEEDED")
    assertEq(Events:IsPlayerUnitEventRegistered("UNIT_SPELLCAST_SUCCEEDED", CQ), true, "CraftingQueue uses C++-filtered player unit event for UNIT_SPELLCAST_SUCCEEDED")
    assertEq(Events:IsRegistered("UNIT_SPELLCAST_SUCCEEDED", CQ), false, "CraftingQueue is NOT subscribed to global 80-player UNIT_SPELLCAST_SUCCEEDED")

    local ahFrame = _G.AuctionHouseFrame
    local ahOpenNow = (ahFrame and ahFrame.IsShown and ahFrame:IsShown()) and true or false
    if not ahOpenNow then
        assertEq(Events:IsRegistered("AUCTION_HOUSE_SHOW", AHMod), true, "Idle AuctionHouse module listens for AUCTION_HOUSE_SHOW")
        assertEq(Events:IsRegistered("CHAT_MSG_SYSTEM", AHMod), false, "Idle AuctionHouse module is unsubscribed from CHAT_MSG_SYSTEM in BGs/raids")
        assertEq(Events:IsRegistered("UI_ERROR_MESSAGE", AHMod), false, "Idle AuctionHouse module is unsubscribed from UI_ERROR_MESSAGE in BGs/raids")
        assertEq(Events:IsRegistered("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", Pricing), false, "Idle Pricing module is unsubscribed from AH browse events")

        Pricing:OnAHShow()
        assertEq(Events:IsRegistered("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", Pricing), true, "Pricing registers AH session events on AUCTION_HOUSE_SHOW")
        Pricing:OnAHClosed()
        assertEq(Events:IsRegistered("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", Pricing), false, "Pricing unregisters AH session events on AUCTION_HOUSE_CLOSED")
        assertEq(Events:IsRegistered("AUCTION_HOUSE_SHOW", Pricing), true, "Pricing retains AUCTION_HOUSE_SHOW trigger after closing AH")
    end

    assertEq(Events:GetErrorSink() ~= nil, true, "Dev error sink is active when WowGoblinHelper_Tests is loaded")
    local mockErrLog = {}
    ns.RecordDevError(mockErrLog, "CHAT_MSG_SYSTEM", "secret error", "AuctionHouse", nowTs, "Alterac Valley")
    ns.RecordDevError(mockErrLog, "CHAT_MSG_SYSTEM", "secret error", "AuctionHouse", nowTs + 5, "Alterac Valley")
    assertEq(#mockErrLog, 1, "Duplicate consecutive dev errors coalesce into a single ring-buffer entry")
    assertEq(mockErrLog[1].count, 2, "Coalesced dev error increments hit count to 2")
    assertEq(mockErrLog[1].zone, "Alterac Valley", "Dev error entry captures zone context")
    for idx = 1, 30 do
        ns.RecordDevError(mockErrLog, "TEST_EV", "err-" .. tostring(idx), "TestMod", nowTs + idx, "Orgrimmar")
    end
    assertEq(#mockErrLog, 25, "Dev error ring buffer enforces strict 25-entry cap")
    assertEq(mockErrLog[1].err, "err-6", "Dev error ring buffer evicts oldest entries FIFO")

    local taintMsg, taintAddon = ns.FormatTaintDiagnostic("WowGoblinHelper", "UseContainerItem()", true, "ContainerFrame.lua:1420: in function `OnClick'\nTail")
    assertEq(taintAddon, "WowGoblinHelper", "FormatTaintDiagnostic extracts blamed addon name")
    assertEq(string.find(taintMsg, "action=UseContainerItem() (combat=true)", 1, true) ~= nil, true, "FormatTaintDiagnostic captures blocked function and combat state")
    assertEq(string.find(taintMsg, "ContainerFrame.lua:1420", 1, true) ~= nil, true, "FormatTaintDiagnostic includes top stack frame line")
    local mockTaintLog = {}
    ns.RecordDevError(mockTaintLog, "ADDON_ACTION_FORBIDDEN", taintMsg, "Taint:" .. taintAddon, nowTs, "Stratholme")
    assertEq(mockTaintLog[1] and mockTaintLog[1].module, "Taint:WowGoblinHelper", "Blocked protected actions record into dev error log with Taint:<Addon> tag")

    -- 16. MinimapButton LibDataBroker / LibDBIcon-1.0 Bridge & Tooltip Renderer
    local MiniBtn = targetWGH:GetModule("MinimapButton")
    local tipLines = {}
    local mockTip = {
        AddLine = function(_, text)
            tipLines[#tipLines + 1] = tostring(text or "")
        end,
        AddDoubleLine = function(_, left, right)
            tipLines[#tipLines + 1] = tostring(left or "") .. " " .. tostring(right or "")
        end,
    }
    MiniBtn.PopulateTooltip(mockTip)
    assertEq(#tipLines >= 6, true, "MinimapButton.PopulateTooltip populates rich summary & all 3 click hints")
    assertEq(string.find(tipLines[1], "WoW Goblin Helper", 1, true) ~= nil, true, "MinimapButton tooltip header renders addon title")
    local joinedTip = table.concat(tipLines, "\n")
    assertEq(string.find(joinedTip, "Left-Click:", 1, true) ~= nil and string.find(joinedTip, "Goblin Hub", 1, true) ~= nil, true, "MinimapButton tooltip lists Left-Click for Goblin Hub")
    assertEq(string.find(joinedTip, "Shift-Left-Click:", 1, true) ~= nil and string.find(joinedTip, "Gold/Hr", 1, true) ~= nil, true, "MinimapButton tooltip lists Shift-Left-Click for Gold/Hr Overlay")
    assertEq(string.find(joinedTip, "Alt-Left-Click:", 1, true) == nil and string.find(joinedTip, "Middle-Click:", 1, true) == nil, true, "MinimapButton tooltip omits retired Alt-Left-Click and Middle-Click bindings")
    if _G.LibStub and _G.LibStub("LibDBIcon-1.0", true) and _G.LibStub("LibDataBroker-1.1", true) then
        assertEq(MiniBtn:IsUsingLibDBIcon(), true, "MinimapButton registers natively with LibDBIcon-1.0 when present")
    end
    assertEq(type(AHMod.OnNativePostItem), "function", "AuctionHouse defines OnNativePostItem handler to dismiss WGH overlay on bag right-click")
    assertEq(type(AHMod.OnNativeDisplayModeChanged), "function", "AuctionHouse defines OnNativeDisplayModeChanged handler for native AH display mode switches")

    -- Zero-taint AH overlay dynamic layering & selected-tab detection (Sell -> Deals & Auctions -> Deals bleed-through guard)
    do
        local function makeMockFrame(strata, level, children)
            local st = strata or "MEDIUM"
            local lv = level or 1
            local kids = children or {}
            return {
                GetFrameStrata = function() return st end,
                SetFrameStrata = function(_, s) st = s end,
                GetFrameLevel  = function() return lv end,
                SetFrameLevel  = function(_, l) lv = l end,
                GetChildren    = function() return unpack(kids) end,
            }
        end

        -- Simulate Blizzard Sell/Auctions panes with elevated frameLevel=500 children (ItemDisplay, PostButton, BuyoutMode, AuctionsTab)
        local itemDisplay = makeMockFrame("MEDIUM", 500)
        local postButton = makeMockFrame("MEDIUM", 500)
        local buyoutCheck = makeMockFrame("MEDIUM", 500)
        local sellPane = makeMockFrame("MEDIUM", 5, { itemDisplay, postButton, buyoutCheck })
        local auctionsSubTab = makeMockFrame("MEDIUM", 500)
        local cancelBtn = makeMockFrame("MEDIUM", 500)
        local auctionsPane = makeMockFrame("MEDIUM", 5, { auctionsSubTab, cancelBtn })

        local nineSlice = makeMockFrame("MEDIUM", 500)
        local portrait = makeMockFrame("MEDIUM", 400)
        local closeBtn = makeMockFrame("MEDIUM", 510)
        local mockTitleFS = {}
        local titleCont = makeMockFrame("MEDIUM", 510)
        titleCont.TitleText = mockTitleFS
        local tabBuy = { LeftActive = { IsShown = function() return false end }, IsEnabled = function() return true end }
        local tabSell = { LeftActive = { IsShown = function() return true end }, IsEnabled = function() return false end }
        local tabAuc = { isSelected = false, IsEnabled = function() return true end }

        local mockAH = makeMockFrame("MEDIUM", 1, { sellPane, auctionsPane, nineSlice, portrait, closeBtn, titleCont })
        mockAH.NineSlice = nineSlice
        mockAH.PortraitContainer = portrait
        mockAH.CloseButton = closeBtn
        mockAH.TitleContainer = titleCont

        local sStrata, sLevel, iStrata, iLevel, titleStrata, titleLvl =
            AHMod.ComputeOverlayLayering(mockAH, { tabBuy, tabSell, tabAuc })
        assertEq(sStrata, "MEDIUM", "Shell keeps MEDIUM strata")
        assertEq(sLevel < 400, true, "Background shell stays strictly below PortraitContainer (400) & NineSlice (500) so round portrait never clips")
        assertEq(iStrata, "MEDIUM", "Interactive views keep MEDIUM strata so HIGH-strata popouts stay on top")
        assertEq(iLevel > 500, true, "Interactive views (y <= -60) sit strictly above 500-level Sell/Auctions buttons for mouse blocking")
        assertEq(titleStrata, "MEDIUM", "Transparent title overlay matches TitleContainer strata")
        assertEq(titleLvl > 510, true, "Transparent title overlay renders crisp text above TitleContainer")
        assertEq(AHMod.ResolveBlizzTitleRegion(mockAH), mockTitleFS, "ResolveBlizzTitleRegion locates native TitleText FontString for SetAlpha silencing")

        -- Verify relative frame-level offsets (+12 scrollbar, +15 manual prompt) survive base frameLevel shifts
        local mockScroll = makeMockFrame("MEDIUM", 14)
        local mockPrompt = makeMockFrame("MEDIUM", 17)
        local mockList = makeMockFrame("MEDIUM", 2, { mockScroll, mockPrompt })
        local mockRoot = makeMockFrame("MEDIUM", 1, { mockList })
        AHMod.ApplyFrameTreeLayer(mockRoot, "MEDIUM", 520)
        assertEq(mockRoot:GetFrameLevel(), 520, "Root overlay shifts to target 520 base level")
        assertEq(mockList:GetFrameLevel(), 521, "List child shifts cleanly with root (+1)")
        assertEq(mockScroll:GetFrameLevel(), 533, "Fixed-offset scrollbar preserves exact +13 relative level above root")
        assertEq(mockPrompt:GetFrameLevel(), 536, "Fixed-offset manual Deals prompt preserves exact +16 relative level above root")

        -- Verify read-only Blizzard active bottom tab detection
        assertEq(AHMod.IsBlizzTabVisuallySelected(tabBuy, mockAH), false, "Unselected Buy tab stays untouched native button")
        assertEq(AHMod.IsBlizzTabVisuallySelected(tabSell, mockAH), true, "Selected Sell tab (LeftActive shown) is detected read-only for proxy cover")
        assertEq(AHMod.IsBlizzTabVisuallySelected(tabAuc, mockAH), false, "Unselected Auctions tab stays untouched native button")
    end

    -- Manual Shopping / Deals mode (opt-in centered 'Scan & Filter Deals' trigger per AH visit)
    do
        local s = targetWGH.Database:GetSettings()
        s.deals = s.deals or {}
        local prevManual = s.deals.manualLoad
        local okManual, manualErr = pcall(function()
            s.deals.manualLoad = false
            AHMod:ResetDealsVisitState()
            assertEq(AHMod:IsDealsAwaitingManualTrigger(), false, "Default automatic Deals mode does not block auto-loading")

            s.deals.manualLoad = true
            AHMod:ResetDealsVisitState()
            assertEq(AHMod:IsDealsAwaitingManualTrigger(), true, "Manual Deals mode awaits centered button click on fresh AH visit")

            AHMod:TriggerManualDealsLoad()
            assertEq(AHMod:IsDealsAwaitingManualTrigger(), false, "Clicking 'Scan & Filter Deals' unlocks normal filtering for the rest of the AH visit")

            AHMod:ResetDealsVisitState()
            assertEq(AHMod:IsDealsAwaitingManualTrigger(), true, "Closing/reopening the AH resets Manual Deals mode back to centered button")
        end)
        s.deals.manualLoad = prevManual
        AHMod:ResetDealsVisitState()
        assertEq(okManual, true, "Manual Shopping / Deals visit state tests ran cleanly: " .. tostring(manualErr))
    end

    -- 17. Peer Version Sync, CHAT_MSG_ADDON Secret Firewall & Login Update Notifier
    assertEq(Events.ShouldDropSecretEvent("CHAT_MSG_ADDON", secretTok, "V:2.7.0", "GUILD", mockIsSecret), true, "Firewall drops secret CHAT_MSG_ADDON prefix (arg1)")
    assertEq(Events.ShouldDropSecretEvent("CHAT_MSG_ADDON", "WGHVer", secretTok, "GUILD", mockIsSecret), true, "Firewall drops secret CHAT_MSG_ADDON payload (arg2)")
    assertEq(Events.ShouldDropSecretEvent("CHAT_MSG_ADDON", "WGHVer", "V:2.7.0", secretTok, mockIsSecret), true, "Firewall drops secret CHAT_MSG_ADDON channel (arg3)")
    assertEq(Events.ShouldDropSecretEvent("CHAT_MSG_ADDON", "WGHVer", "V:2.7.0", "GUILD", mockIsSecret), false, "Firewall allows clean CHAT_MSG_ADDON payload")

    local VC = targetWGH:GetModule("VersionCheck")
    assertEq(VC.CompareVersions("2.7.0", "2.6.0"), 1, "CompareVersions detects 2.7.0 > 2.6.0")
    assertEq(VC.CompareVersions("2.6.10", "2.6.2"), 1, "CompareVersions compares numeric semver segments (2.6.10 > 2.6.2)")
    assertEq(VC.CompareVersions("v2.6.0", "2.6.0"), 0, "CompareVersions treats v2.6.0 and 2.6.0 as equal")
    assertEq(VC.CompareVersions("999.0.0", "2.6.0"), nil, "CompareVersions rejects out-of-bounds spoofed major versions")
    assertEq(VC.CompareVersions("malformed", "2.6.0"), nil, "CompareVersions rejects non-semver strings")

    local origVer = targetWGH.version
    local origKnown = targetWGH.db and targetWGH.db.latestKnownVersion or nil
    local origPrintVC = targetWGH.Print
    local vcNotices = {}
    targetWGH.Print = function(_, msg)
        vcNotices[#vcNotices + 1] = tostring(msg or "")
    end

    local okVC, vcErr = pcall(function()
        targetWGH.version = "2.6.0"
        targetWGH.db.latestKnownVersion = nil
        VC:ResetSessionNoticeForTest()

        -- Incoming newer version from guildmate persists latestKnownVersion & prints 1-time notice
        local resNewer = VC:ProcessIncomingPayload("V:2.7.1", "GUILD")
        assertEq(resNewer, "OUTDATED", "Receiving newer V:2.7.1 marks client OUTDATED")
        assertEq(targetWGH.db.latestKnownVersion, "2.7.1", "Newer peer version persists in db.latestKnownVersion for future logins")
        assertEq(#vcNotices, 1, "Update notice prints immediately on discovering v2.7.1")
        assertEq(string.find(vcNotices[1], "2.7.1", 1, true) ~= nil, true, "Update notice names new version v2.7.1")

        -- Duplicate broadcast in same session does NOT spam chat
        VC:ProcessIncomingPayload("V:2.7.1", "PARTY")
        assertEq(#vcNotices, 1, "Repeated v2.7.1 broadcasts do not spam chat twice in the same session")

        -- Next login (fresh session) immediately prints login update reminder from persisted db.latestKnownVersion
        VC:ResetSessionNoticeForTest()
        assertEq(VC:PrintUpdateNoticeIfOutdated(), true, "Next login prints update reminder directly from persisted latestKnownVersion")
        assertEq(#vcNotices, 2, "Fresh login session prints 1 login reminder")

        -- Once user runs Update-WGH.bat and updates to 2.7.1, ReconcileSavedVersion clears outdated flag
        targetWGH.version = "2.7.1"
        VC:ResetSessionNoticeForTest()
        assertEq(VC:PrintUpdateNoticeIfOutdated(), false, "Updated client no longer prints outdated notice")
        assertEq(targetWGH.db.latestKnownVersion, nil, "ReconcileSavedVersion clears latestKnownVersion once client catches up")

        -- When an older friend (2.6.0) logs in, our 2.7.1 client replies once with V:2.7.1 on that channel
        local repliedCh, repliedVer = nil, nil
        local resAhead = VC:ProcessIncomingPayload("V:2.6.0", "GUILD", function(ch, ver)
            repliedCh, repliedVer = ch, ver
        end)
        assertEq(resAhead, "AHEAD", "Receiving older V:2.6.0 identifies local client as AHEAD")
        assertEq(repliedCh, "GUILD", "Ahead client replies on GUILD channel so newly logged-in friend gets notified")
        assertEq(repliedVer, "2.7.1", "Ahead client replies with its exact clean version 2.7.1")
    end)

    targetWGH.version = origVer
    if targetWGH.db then
        targetWGH.db.latestKnownVersion = origKnown
    end
    targetWGH.Print = origPrintVC
    VC:ResetSessionNoticeForTest()
    assertEq(okVC, true, "VersionCheck test suite executed cleanly: " .. tostring(vcErr))

    -- 18. Client 16001 ReagentBag (Slot 5 / Herb Bag) vs BankBag_1..7 (Slots 6..12) Disjoint Container Resolution
    local modernP, modernB = Compat.BuildContainerIDLists({
        Backpack = 0, Bag_1 = 1, Bag_2 = 2, Bag_3 = 3, Bag_4 = 4, ReagentBag = 5,
        Bank = -1, Reagentbank = -3,
        BankBag_1 = 6, BankBag_2 = 7, BankBag_3 = 8, BankBag_4 = 9, BankBag_5 = 10, BankBag_6 = 11, BankBag_7 = 12,
    })
    assertEq(#modernP, 6, "Modern 16001 player bags include all 6 carried slots (0..4 + ReagentBag/HerbBag slot 5)")
    assertEq(modernP[6], 5, "Slot 5 (ReagentBag / Cenarion Herb Bag) is classified as a carried player bag")
    local modernBankHas5 = false
    local modernBankHas12 = false
    for _, bid in ipairs(modernB) do
        if bid == 5 then modernBankHas5 = true end
        if bid == 12 then modernBankHas12 = true end
    end
    assertEq(modernBankHas5, false, "Slot 5 carried bag is strictly excluded from bank containers (fixes '109 bank' & '4 bank' bug)")
    assertEq(modernBankHas12, true, "7th bank bag (BankBag_7 = 12) is included in modern 16001 bank containers")

    local classicP, classicB = Compat.BuildContainerIDLists(nil)
    assertEq(#classicP, 5, "Legacy Classic fallback keeps 5 player bags (0..4)")
    assertEq(#classicB, 8, "Legacy Classic fallback keeps 8 bank containers (-1 + 5..11)")
end)
