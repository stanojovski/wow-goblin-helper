local _, ns = ...

ns.RegisterSuite("Pricing & Deals", function(ctx)
    local targetWGH = ctx.WGH
    local assertEq  = ctx.assertEq
    local U         = ctx.U
    local Pricing   = ctx.Pricing
    local Tooltips  = ctx.Tooltips
    local Arb       = ctx.Arb
    local baseTs    = ctx.baseTs
    local nowTs     = ctx.nowTs

    -- 1. Rounding & ItemID parsing
    assertEq(U.Round(10.6), 11, "Round up")
    assertEq(U.Round(10.4), 10, "Round down")
    assertEq(U.GetItemIDFromLink("|cff1eff00|Hitem:10940::::::::60:::::|h[Strange Dust]|h|r"), 10940, "Parse item link")
    assertEq(U.GetItemIDFromLink("16204"), 16204, "Parse numeric string")
    assertEq(U.GetItemIDFromLink(16204), 16204, "Parse number")
    assertEq(U.GetItemSuffixFromLink("|cff1eff00|Hitem:4709::::::759:12345:60:::::|h[Ruffian Belt of the Monkey]|h|r"), 759, "Parse suffixID from item link")
    assertEq(U.GetItemSuffixFromLink("|cff1eff00|Hitem:10940::::::::60:::::|h[Strange Dust]|h|r"), nil, "Non-suffixed link returns nil suffixID")

    -- 2. Median & TrimmedMean (outlier resistance)
    assertEq(U.Median({ 100, 200, 300 }), 200, "Median odd")
    assertEq(U.Median({ 100, 200, 300, 400 }), 250, "Median even")
    assertEq(U.TrimmedMean({ 1, 100, 100, 100, 100, 100, 999999 }, 0.15), 100, "TrimmedMean drops extreme outliers")

    -- 3. Disenchant expected value
    local deVal = targetWGH.DisenchantTable:CalculateExpectedValue(2, 4, 10, function(matID)
        if matID == 10940 then return 1000 end -- Strange Dust: 10s
        if matID == 10938 then return 2000 end -- Lesser Magic Essence: 20s
        return nil
    end)
    assertEq(deVal, 1800, "Disenchant expected value for iLvl 10 uncommon armor")

    -- 4. Pricing snapshot & rolling market value
    targetWGH.realmDB = { prices = {}, lastFullScan = 0 }
    for d = 0, 6 do
        local ts = baseTs + d * 86400
        local price = (d == 6) and 500000 or 10000 -- Day 6 is a huge outlier spike
        Pricing:RecordItemSnapshot(999001, { price, price + 500 }, 20, ts)
    end
    assertEq(Pricing:GetMinBuyout(999001), 500000, "Pricing records latest minBuyout")
    assertEq(Pricing:ComputeMarketValueFromEntry(Pricing:GetItemData(999001), 7, U.GetDayKey(baseTs + 6 * 86400)), 10000, "Pricing trimmed 7d market value resists single-day outlier")
    assertEq(Pricing:GetBestPrice(999001), 500000, "GetBestPrice prioritizes current AH Min Buyout for live crafting/selling")

    -- 4b. Neutral AH secondary database isolation
    local tempFactionDB = { prices = {}, lastFullScan = 0 }
    local tempNeutralDB = { prices = {}, lastFullScan = 0 }
    targetWGH.realmDB = tempFactionDB
    targetWGH.neutralDB = tempNeutralDB
    Pricing:RecordItemSnapshot(999002, { 25000 }, 5, baseTs, tempNeutralDB)
    assertEq(Pricing:GetMinBuyout(999002), nil, "Neutral AH scan does not pollute Faction AH database")
    assertEq(Pricing:GetNeutralMinBuyout(999002), 25000, "Neutral AH scan records in secondary Neutral database")

    -- 4c. Same-day fast-path & incremental ProcessBrowseSlice
    Pricing:RecordItemSnapshot(999003, { 12000 }, 10, baseTs, tempFactionDB)
    Pricing:RecordItemSnapshot(999003, { 18000 }, 10, baseTs + 60, tempFactionDB)
    assertEq(Pricing:GetMarketValue(999003, 14), 12000, "Same-day fast-path keeps lowest daily min for market value")
    Pricing:RecordItemSnapshot(999003, { 8000 }, 10, baseTs + 120, tempFactionDB)
    assertEq(Pricing:GetMarketValue(999003, 14), 8000, "Same-day lower min triggers market value recompute")

    local verBefore = Pricing.dataVersion
    Pricing:ResetBrowseSeen()
    local mockBrowse = {
        { itemKey = { itemID = 999004 }, minPrice = 1500, totalQuantity = 3 },
        { itemKey = { itemID = 999005 }, minPrice = 2500, totalQuantity = 7 },
        { itemKey = { itemID = 999006 }, minPrice = 3500, totalQuantity = 2 },
        { itemKey = { itemID = 999005, itemSuffix = 12 }, minPrice = 95000, totalQuantity = 1 },
    }
    local sliceRecorded = Pricing:ProcessBrowseSlice(mockBrowse, 2, 4, baseTs, tempFactionDB)
    assertEq(sliceRecorded, 3, "ProcessBrowseSlice only processes requested slice (O(N) incremental)")
    assertEq(Pricing:GetMinBuyout(999004), nil, "ProcessBrowseSlice skips already-processed page items")
    assertEq(Pricing:GetMinBuyout(999005), 2500, "ProcessBrowseSlice preserves cheapest random-suffix minBuyout across browse rows")
    assertEq(Pricing:GetMinBuyout(999005, "|Hitem:999005::::::12:0:60|h[Belt of the Monkey]|h"), 95000, "Suffix-specific lookup returns exact 'of the Monkey' price")
    assertEq(Pricing:GetItemData(999005).quantity, 8, "ProcessBrowseSlice sums quantity across random suffixes")
    assertEq(Pricing.dataVersion, verBefore + 1, "ProcessBrowseSlice bumps dataVersion once per batch")

    -- 4d. Anti-bid-poisoning, bid-only clearing & sold-out eviction
    for d = 0, 2 do
        Pricing:RecordItemSnapshot(999008, { 1300000 }, 1, baseTs + d * 86400, tempFactionDB, false, "VERIFIED")
    end
    local rodDay4 = baseTs + 3 * 86400
    Pricing:RecordItemSnapshot(999008, { 300000 }, 2, rodDay4, tempFactionDB, false, "BROWSE_UNVERIFIED")
    assertEq(Pricing:GetItemData(999008).unverified, true, "Browse non-commodity price is flagged unverified")
    assertEq(Pricing:GetMarketValue(999008, 14), 1300000, "Low starting bid in Browse Scan does NOT poison 14d Market Value")
    Pricing:RecordItemSnapshot(999008, { 1300000 }, 1, rodDay4 + 5, tempFactionDB, false, "VERIFIED")
    assertEq(Pricing:GetItemData(999008).unverified, nil, "Stage-2 search marks price verified")
    assertEq(Pricing:GetMinBuyout(999008), 1300000, "Stage-2 search overwrites fake 30g bid with real 130g buyout")

    Pricing:RecordItemSnapshot(999009, { 400000 }, 1, rodDay4, tempFactionDB, false, "BROWSE_UNVERIFIED")
    Pricing:RecordItemSnapshot(999009, { 900000 }, 1, rodDay4 + 5, tempFactionDB, false, "VERIFIED")
    assertEq(Pricing:GetMarketValue(999009, 14), 900000, "Verified buyout overwrites same-day unverified browse bid in daily history")

    Pricing:ClearItemMinBuyout(999008, nil, tempFactionDB)
    assertEq(Pricing:GetMinBuyout(999008), nil, "Bid-only / 0-buyout search clears minBuyout")
    assertEq(Pricing:GetMarketValue(999008, 14), 1300000, "Clearing minBuyout preserves historical 14d Market Value")

    Pricing:EvictUnseenMinBuyouts(tempFactionDB, rodDay4 + 1000)
    assertEq(Pricing:GetMinBuyout(999009), nil, "Full scan evicts ghost minBuyout on sold-out unseen items")
    assertEq(Pricing:GetMarketValue(999009, 14), 900000, "Sold-out eviction preserves historical 14d Market Value")

    -- 5. Sell Recommendation (Vendor vs Auction vs Disenchant)
    local _, act1 = Tooltips:GetSellAdvice(1000, 1020, nil, 1, 0)
    assertEq(act1, "VENDOR", "SellAdvice recommends Vendor when AH loses after 5% cut")
    local _, act2 = Tooltips:GetSellAdvice(1000, 2000, nil, 1, 0)
    assertEq(act2, "AUCTION", "SellAdvice recommends Auction when AH net beats Vendor")
    local _, act3 = Tooltips:GetSellAdvice(1000, 2000, 3500, 2, 2)
    assertEq(act3, "DISENCHANT", "SellAdvice recommends Disenchant when DE net beats AH and Vendor")
    local _, act4 = Tooltips:GetSellAdvice(1000, 5000, nil, 3, 1)
    assertEq(act4, "VENDOR", "SellAdvice skips Auction for BoP items")
    local _, act5 = Tooltips:GetSellAdvice(500, 9999, nil, 0, 0)
    assertEq(act5, "VENDOR", "SellAdvice always recommends Vendor for poor/grey items")
    local _, act6 = Tooltips:GetSellAdvice(1000, 2000, 5000, 3, 2, true, false)
    assertEq(act6, "VENDOR", "SellAdvice recommends Vendor for Soulbound item without Enchanting")
    local _, act7 = Tooltips:GetSellAdvice(1000, 2000, 5000, 3, 2, true, true)
    assertEq(act7, "DISENCHANT", "SellAdvice recommends Disenchant for Soulbound item with Enchanting")

    -- 6. Shopping / Deals Category Filter (All Categories / Trade Goods / Mats & Consumables / Recipes)
    assertEq(Arb.MatchesCategoryFilter(4, nil, "ALL"), true, "ALL category filter accepts Armor (classID=4)")
    assertEq(Arb.MatchesCategoryFilter(7, nil, "TRADE_GOODS"), true, "TRADE_GOODS filter accepts Trade Goods (classID=7)")
    assertEq(Arb.MatchesCategoryFilter(4, nil, "TRADE_GOODS"), false, "TRADE_GOODS filter rejects Armor outliers (classID=4)")
    assertEq(Arb.MatchesCategoryFilter(0, nil, "TRADE_GOODS"), false, "TRADE_GOODS filter rejects Consumables (classID=0)")
    assertEq(Arb.MatchesCategoryFilter(0, nil, "MATS_CONSUMES"), true, "MATS_CONSUMES filter accepts Consumables (classID=0)")
    assertEq(Arb.MatchesCategoryFilter(7, nil, "MATS_CONSUMES"), true, "MATS_CONSUMES filter accepts Trade Goods (classID=7)")
    assertEq(Arb.MatchesCategoryFilter(2, nil, "MATS_CONSUMES"), false, "MATS_CONSUMES filter rejects Weapons (classID=2)")
    assertEq(Arb.MatchesCategoryFilter(9, nil, "RECIPES"), true, "RECIPES filter accepts Recipes & Books (classID=9)")
    assertEq(Arb.MatchesCategoryFilter(7, nil, "RECIPES"), false, "RECIPES filter rejects Trade Goods (classID=7)")

    -- 7. Concrete Arbitrage (NPC->AH, Disenchant & Neutral->Fac)
    local dVialResell = Arb:EvaluateVendorResell(3371, 4, 100, 1, false, 40)
    assertEq(dVialResell and dVialResell.dealType, "VENDOR_RESELL", "NPC -> AH surfaces cheap Empty Vial flips without 10s/unit lockout")
    assertEq(dVialResell and dVialResell.estProfit, 89, "NPC -> AH uses Forever 1c deposit and 1c undercut math")
    local dBaubleResell = Arb:EvaluateVendorResell(6532, 250, 2000, 62, false, 15)
    assertEq(dBaubleResell and dBaubleResell.estProfit, 1646, "NPC -> AH computes exact Bright Baubles profit")
    local dResellTroll = Arb:EvaluateVendorResell(3371, 4, 500000, 1, false, 1)
    assertEq(dResellTroll, nil, "NPC -> AH rejects 1-item 50g Empty Vial gold-transfer outlier")

    local deHighIlvl = targetWGH.DisenchantTable:CalculateExpectedValue(3, 4, 70, function(matID)
        if matID == 14344 then return 40000 end
        if matID == 20725 then return 100000 end
        return nil
    end)
    assertEq(deHighIlvl and deHighIlvl > 0, true, "DisenchantTable supports iLvl 66+ Classic+ gear")

    assertEq(targetWGH.DisenchantTable:IsDisenchantable(2, 4, "INVTYPE_BODY", 0), false, "Shirts cannot be disenchanted")
    assertEq(targetWGH.DisenchantTable:IsDisenchantable(3, 4, "INVTYPE_TABARD", 0), false, "Tabards cannot be disenchanted")
    assertEq(targetWGH.DisenchantTable:IsDisenchantable(2, 2, "INVTYPE_THROWN", 16), false, "Thrown weapons cannot be disenchanted")
    assertEq(targetWGH.DisenchantTable:IsDisenchantable(3, 2, "INVTYPE_2HWEAPON", 20), false, "Fishing Poles cannot be disenchanted")
    assertEq(targetWGH.DisenchantTable:IsDisenchantable(2, 2, "INVTYPE_WEAPON", 7), true, "Uncommon 1H sword is disenchantable")
    local deForeverIlvl = targetWGH.DisenchantTable:CalculateExpectedValue(2, 2, 105, function(matID)
        if matID == 16203 then return 50000 end
        if matID == 16204 then return 10000 end
        return nil
    end, "INVTYPE_WEAPON", 7)
    assertEq(deForeverIlvl and deForeverIlvl > 0, true, "DisenchantTable supports iLvl 100+ Forever gear")
    assertEq(targetWGH.DisenchantTable:IsDisenchantable(2, 2, "INVTYPE_RANGEDRIGHT", 19, 11287), false, "Lesser Magic Wand (11287) excluded from Disenchant")

    -- Disenchant roll breakdown, partial-missing-price guard & Soulbound non-Enchanter tooltip gating
    local deSparseBad = targetWGH.DisenchantTable:CalculateExpectedValue(2, 4, 58, function(matID)
        if matID == 14344 then return 20000 end -- Only 5% shard priced; 95% dust+essence missing!
        return nil
    end, "INVTYPE_HEAD", 2)
    assertEq(deSparseBad, nil, "CalculateExpectedValue refuses to guess when <50% of drop table has AH price data")

    local bdGreen = targetWGH.DisenchantTable:GetBreakdown(2, 4, 58, function(matID)
        if matID == 16204 then return 7000 end  -- Illusion Dust: 70s
        if matID == 16203 then return 30000 end -- Greater Eternal Essence: 3g
        if matID == 14344 then return 21400 end -- Large Brilliant Shard: 2g 14s
        return nil
    end, "INVTYPE_HEAD", 2)
    assertEq(bdGreen and #bdGreen, 3, "iLvl 58 Uncommon Armor has 3 possible disenchant outcomes")
    assertEq(bdGreen[1].chanceText, "75%", "Outcome 1 reports 75% roll chance")
    assertEq(bdGreen[1].qtyText, "1-2x", "Outcome 1 formats 1.5 avgQty as 1-2x stack range")
    assertEq(bdGreen[1].rollAvgWorth, 10500, "Outcome 1 computes ~1g05s avg worth when 75% dust roll hits")
    assertEq(bdGreen[2].chanceText, "20%", "Outcome 2 reports 20% essence roll chance")
    assertEq(bdGreen[3].chanceText, "5%", "Outcome 3 reports 5% shard roll chance")
    assertEq(bdGreen[3].isRange, false, "Exact 1x shard roll is not flagged as an approximate range")

    local bdBlue = targetWGH.DisenchantTable:GetBreakdown(3, 4, 57, function(matID)
        if matID == 14344 then return 21400 end
        return nil
    end, "INVTYPE_HEAD", 2)
    assertEq(bdBlue and bdBlue[1].chanceText, "99.5%", "iLvl 57 Rare Armor (Wildheart Cowl) formats 99.5% Large Brilliant Shard chance")
    assertEq(bdBlue and bdBlue[2].chanceText, "0.5%", "iLvl 57 Rare Armor formats 0.5% Nexus Crystal chance")

    local mockTipCfg = { showDisenchantValue = true }
    assertEq(ctx.Tooltips:ShouldShowDisenchantLine(mockTipCfg, 21303, 1, true, false), false, "Hides DE line on Soulbound item when character does NOT have Enchanting")
    assertEq(ctx.Tooltips:ShouldShowDisenchantLine(mockTipCfg, 21303, 1, true, true), true, "Shows DE line on Soulbound item when character HAS Enchanting")
    assertEq(ctx.Tooltips:ShouldShowDisenchantLine(mockTipCfg, 14850, 2, false, false), true, "Shows DE line on BoE item even when character does NOT have Enchanting")

    assertEq(targetWGH.Compat.IsItemCommodity(7, nil), true, "Uncached Trade Goods (classID=7) treated as commodities")
    assertEq(targetWGH.Compat.IsItemCommodity(7, 1), false, "maxStack=1 Trade Goods (Arcanite Rod) treated as non-commodity")
    assertEq(targetWGH.Compat.IsItemCommodity(2, 1), false, "Weapons treated as non-commodity")
    assertEq(targetWGH.Compat.IsItemCommodity(15, nil, 2), false, "Companion pets (15:2) classify immediately as non-commodity")
    assertEq(U.FormatAge(30), "just now", "FormatAge <60s")
    assertEq(U.FormatAge(900), "15m ago", "FormatAge minutes")
    assertEq(U.FormatAge(9000), "2h 30m ago", "FormatAge hours + minutes")

    -- Multi-suffix green gear reconciliation
    local suffixTestDB = { prices = {}, lastFullScan = time() }
    targetWGH.realmDB = suffixTestDB
    Pricing:ResetBrowseSeen()
    Pricing:ProcessBrowseSlice({
        { itemKey = { itemID = 999040, itemLevel = 46, itemSuffix = -101 }, minPrice = 2000, totalQuantity = 1 },
        { itemKey = { itemID = 999040, itemLevel = 46, itemSuffix = -102 }, minPrice = 8500, totalQuantity = 1 },
    }, 1, 2, time(), suffixTestDB)
    assertEq(Pricing:GetMinBuyout(999040), 2000, "Initial browse scan records 20s candidate")
    assertEq(Pricing:GetItemData(999040).unverified, true, "Initial suffix gear is unverified")

    Pricing:RecordItemSnapshot(999040, { 35000 }, 1, time(), suffixTestDB, false, "VERIFIED", 101, { itemID = 999040, itemLevel = 46, itemSuffix = -101 })
    assertEq(Pricing:GetMinBuyout(999040), 8500, "High buyout on Boar promotes cheaper unverified Spirit suffix (85s)")
    assertEq(Pricing:GetItemData(999040).unverified, true, "Promoted Spirit suffix remains unverified until checked")
    assertEq(Pricing:GetItemData(999040).browseKey, nil, "SavedVariables price entry stays free of transient browseKey table")
    local suffixMeta = Pricing:GetSessionMeta(999040, suffixTestDB, false)
    assertEq(suffixMeta and suffixMeta.browseKey and suffixMeta.browseKey.itemSuffix, -102, "Session metadata browseKey targets Spirit (-102) for Stage-2 search")

    Pricing:RecordItemSnapshot(999040, { 8500 }, 1, time(), suffixTestDB, false, "VERIFIED", 102, { itemID = 999040, itemLevel = 46, itemSuffix = -102 })
    assertEq(Pricing:GetMinBuyout(999040), 8500, "Confirmed Spirit buyout settles at 85s")
    assertEq(Pricing:GetItemData(999040).unverified, nil, "Item marked verified once cheapest suffix is confirmed")

    Pricing:ResetBrowseSeen()
    Pricing:ProcessBrowseSlice({
        { itemKey = { itemID = 999041, itemLevel = 40, itemSuffix = -201 }, minPrice = 1000, totalQuantity = 1 },
        { itemKey = { itemID = 999041, itemLevel = 40, itemSuffix = -202 }, minPrice = 6000, totalQuantity = 1 },
    }, 1, 2, time(), suffixTestDB)
    Pricing:ClearItemMinBuyout(999041, 201, suffixTestDB)
    assertEq(Pricing:GetMinBuyout(999041), 6000, "0-buyout suffix promotes next suffix price")
    assertEq(Pricing:GetItemData(999041).unverified, true, "0-buyout suffix does NOT falsely mark next suffix verified")

    -- Neutral AH -> Faction AH cross-market arbitrage (strictly requires live Faction minBuyout + 1.5x anti-spike cap)
    local dN2FDay1 = Arb:EvaluateNeutralToFaction(999030, 10000, 20000, nil, 1, 0)
    assertEq(dN2FDay1 and dN2FDay1.dealType, "NEUTRAL", "Neutral->Faction works immediately on Day 1 with live Faction buyout")
    assertEq(dN2FDay1 and dN2FDay1.estProfit, 9000, "Neutral->Faction computes exact profit after 5% Faction cut")
    assertEq(Arb:EvaluateNeutralToFaction(999031, 10000, 500000, 6000, 1, 4), nil, "Neutral->Faction caps single-day Faction spike against 1.5x multi-day market value")
    local dSaltLive = Arb:EvaluateNeutralToFaction(15409, 200000, 230000, 332728, 144, 5)
    assertEq(dSaltLive and dSaltLive.refValue, 230000, "Neutral->Faction uses real 23g live minBuyout rather than higher 33g27s 14d Market")
    assertEq(Arb:EvaluateNeutralToFaction(999032, 25000, 10000, 10000, 1, 5), nil, "Neutral->Faction strictly ignores reverse direction (Neutral > Faction)")
    assertEq(Arb:EvaluateNeutralToFaction(999033, 5000, nil, 50000, 1, 1), nil, "Neutral->Faction rejects missing Faction minBuyout (< 2 days history)")
    assertEq(Arb:EvaluateNeutralToFaction(15409, 200000, nil, 332728, 144, 6), nil, "Neutral->Faction never invents phantom deal from 14d Market when minBuyout is nil")

    local nowN2F = time()
    local todayDK = U.GetDayKey(nowN2F)
    targetWGH.realmDB = {
        lastFullScan = nowN2F,
        prices = {
            [15409] = {
                minBuyout = 230000, marketValue = 332728, quantity = 40, lastSeen = nowN2F - 300,
                daily = { [todayDK - 2] = 350000, [todayDK - 1] = 320000, [todayDK] = 230000 },
            },
            [999050] = {
                minBuyout = 100, marketValue = 200000, unverified = true, lastSeen = nowN2F - 600,
                daily = { [todayDK - 3] = 200000, [todayDK - 2] = 200000, [todayDK - 1] = 200000 },
            },
            [999051] = {
                minBuyout = nil, marketValue = 100000, lastSeen = nowN2F - (4 * 86400),
                daily = { [todayDK - 6] = 100000, [todayDK - 5] = 100000, [todayDK - 4] = 100000 },
            },
        },
    }
    targetWGH.neutralDB = {
        lastFullScan = nowN2F - (6 * 3600),
        prices = {
            [15409] = { minBuyout = 217749, quantity = 135, lastSeen = nowN2F - (6 * 3600) },
            [999050] = { minBuyout = 50000, quantity = 1, lastSeen = nowN2F - (6 * 3600) },
            [999051] = { minBuyout = 30000, quantity = 2, lastSeen = nowN2F - (6 * 3600) },
            [999052] = { minBuyout = 500, lastSeen = nowN2F - 600 },
        },
    }
    Pricing:GetSessionMeta(999052, targetWGH.neutralDB, true).suffixes = { [759] = 500 }
    Arb:InvalidateCache()
    local n2fDeals = Arb:ScanNeutralToFactionDeals(true)
    assertEq(#n2fDeals, 1, "ScanNeutralToFactionDeals surfaces only confirmed live buyouts while excluding nil/unverified & suffix greens")
    assertEq(n2fDeals[1] and n2fDeals[1].itemID, 15409, "Confirmed Refined Deeprock Salt surfaces immediately with live 23g Faction refValue")
    assertEq(n2fDeals[1] and n2fDeals[1].estProfit, 751, "Refined Deeprock Salt computes exact +7s51c net profit after 5% cut")
    local n2fVerifyCand = Arb:GetNextUnverifiedCandidate("NEUTRAL")
    assertEq(n2fVerifyCand and n2fVerifyCand.itemID, 999050, "Unverified 1s Faction bid queues for Stage-2 buyout verification without showing fake 14d deal first")
    Pricing:RecordItemSnapshot(999050, { 200000 }, 1, nowN2F, targetWGH.realmDB, false, "VERIFIED")
    Arb:InvalidateCache()
    local n2fAfterVerify = Arb:ScanNeutralToFactionDeals(true)
    assertEq(#n2fAfterVerify, 2, "Once Faction non-commodity buyout is verified at 20g, Neutral->Fac deal surfaces cleanly")
    assertEq(n2fAfterVerify[1] and n2fAfterVerify[1].itemID, 999050, "Verified +14g non-commodity deal ranks above +7s51c salt deal")
    assertEq(n2fAfterVerify[1] and n2fAfterVerify[1].estProfit, 140000, "Verified Faction buyout computes exact +14g profit")

    -- Scan Hijack Protection & Incomplete Search-Clear Guards
    assertEq(Pricing.ShouldEvictAfterFullScan(true, nowN2F, 4200, 7900, false), true, "Healthy Faction Full Scan (4200/7900 unique items) is allowed to evict sold-out buyouts")
    assertEq(Pricing.ShouldEvictAfterFullScan(false, nowN2F, 7900, 7900, false), false, "External/hijacked browse query (cleanQuery=false) never evicts minBuyouts")
    assertEq(Pricing.ShouldEvictAfterFullScan(true, nowN2F, 12, 7900, false), false, "Truncated 1-page Faction response (12/7900 items) blocks catastrophic mass-eviction")
    assertEq(Pricing.ShouldEvictAfterFullScan(true, nowN2F, 18, 320, true), true, "Neutral AH Full Scan allows small active listing counts")
    assertEq(Pricing:OnExternalBrowseQuery(), false, "OnExternalBrowseQuery is a no-op when no scan is running")
    Pricing._state.browseScanActive = true
    assertEq(Pricing:OnExternalBrowseQuery(), true, "OnExternalBrowseQuery aborts active browse scan on mid-scan user search")
    assertEq(Pricing:IsScanBusy(), false, "Active browse scan is cleanly stopped after external browse query")

    Pricing:RecordItemSnapshot(15409, { 230000 }, 40, nowN2F, targetWGH.realmDB, false, "VERIFIED")
    Pricing:HandleCommoditySearch(15409, {
        GetNumCommoditySearchResults = function() return 0 end,
        HasFullCommoditySearchResults = function() return false end,
    })
    assertEq(Pricing:GetMinBuyout(15409), 230000, "In-flight 0-count commodity search event (hasFull=false) preserves 23g minBuyout")
    Pricing:HandleCommoditySearch(15409, {
        GetNumCommoditySearchResults = function() return 0 end,
        HasFullCommoditySearchResults = function() return true end,
    })
    assertEq(Pricing:GetMinBuyout(15409), nil, "Completed 0-count commodity search event (hasFull=true) clears genuinely sold-out minBuyout")

    local testItemKey = { itemID = 999060, itemLevel = 60, itemSuffix = 0, battlePetSpeciesID = 0 }
    Pricing:RecordItemSnapshot(999060, { 1097300 }, 2, nowN2F, targetWGH.realmDB, false, "VERIFIED", nil, testItemKey)
    Pricing:HandleItemSearch(testItemKey, {
        GetNumItemSearchResults = function() return 0 end,
        HasFullItemSearchResults = function() return false end,
    })
    assertEq(Pricing:GetMinBuyout(999060), 1097300, "In-flight 0-count item search event (hasFull=false) preserves 109g73s minBuyout")
    Pricing:HandleItemSearch(testItemKey, {
        GetNumItemSearchResults = function() return 0 end,
        HasFullItemSearchResults = function() return true end,
    })
    assertEq(Pricing:GetMinBuyout(999060), nil, "Completed 0-count item search event (hasFull=true) clears genuinely sold-out item minBuyout")

    -- Regression guard: Blizzard passes numeric addedAuctionID as arg2 of ITEM_SEARCH_RESULTS_UPDATED on cancel/buy/post
    local testCancelKey = { itemID = 19049, itemLevel = 60, itemSuffix = 0, battlePetSpeciesID = 0 }
    local okCancelEvent = pcall(Pricing.OnItemSearchResults, Pricing, "ITEM_SEARCH_RESULTS_UPDATED", testCancelKey, 987654)
    assertEq(okCancelEvent, true, "OnItemSearchResults ignores numeric addedAuctionID event payload without indexing error")

    -- Unverified Bid Protection, Fresh Buyout Preservation & Safe Commodity Pricing
    Pricing:RecordItemSnapshot(999301, { 300000 }, 1, nowTs - 10, nil, false, "BROWSE_UNVERIFIED")
    local verMin1, isPend1 = Pricing:GetVerifiedActiveMinBuyout(999301)
    assertEq(verMin1, nil, "GetVerifiedActiveMinBuyout hides unverified starting bid for Posting/Canceling")
    assertEq(isPend1, true, "GetVerifiedActiveMinBuyout flags unverified non-commodity as pending verification")

    Pricing:RecordItemSnapshot(999301, { 1300000 }, 1, nowTs, nil, false, "VERIFIED")
    local verMin2, isPend2 = Pricing:GetVerifiedActiveMinBuyout(999301)
    assertEq(verMin2, 1300000, "GetVerifiedActiveMinBuyout returns confirmed buyout once verified")
    assertEq(isPend2, false, "GetVerifiedActiveMinBuyout clears pending flag once verified")

    Pricing:RecordItemSnapshot(999301, { 300000 }, 1, nowTs + 10, nil, false, "BROWSE_UNVERIFIED")
    assertEq(Pricing:GetActiveMinBuyout(999301), 1300000, "Ad-hoc browse search does not revert freshly verified buyout to starting bid")

    targetWGH.realmDB.prices[16203] = { minBuyout = 500000, marketValue = 6000, quantity = 1, lastSeen = time() }
    assertEq(Pricing:GetSafeCommodityPrice(16203), 15000, "GetSafeCommodityPrice caps 1-item 50g scalped essence at 2.5x market value")
    targetWGH.realmDB.prices[16203] = { minBuyout = 9000, marketValue = 6000, quantity = 45, lastSeen = time() }
    assertEq(Pricing:GetSafeCommodityPrice(16203), 9000, "GetSafeCommodityPrice preserves real live buyout when supply is deep")

    -- Price-Quantile CDF progress math & Differential Price Cache
    local mockQuantiles = {}
    for k = 1, 99 do
        mockQuantiles[k] = k * 1000
    end
    local morningMidCDF = Pricing.EvaluateBlendedScanCDF(50000, mockQuantiles, 32500, false)
    local morningPenultCDF = Pricing.EvaluateBlendedScanCDF(99000, mockQuantiles, 32500, false)
    assertEq(Pricing.CalculatePriceScanPercent(26, morningMidCDF, 0, 32500), 49, "Price-CDF hits ~49% mid-scan even when total pages dropped from 65 to 53")
    assertEq(Pricing.CalculatePriceScanPercent(52, morningPenultCDF, 0, 32500), 98, "Price-CDF hits 98% on Page 52 of 53 instead of jumping from 80% to 100%")
    assertEq(Pricing.CalculatePriceScanPercent(52, morningPenultCDF, 0.5, 32500), 99, "Price-CDF glides to 99% while final Page 53 is in flight")

    local eveningP52CDF = Pricing.EvaluateBlendedScanCDF(76000, mockQuantiles, 26200, false)
    assertEq(Pricing.CalculatePriceScanPercent(52, eveningP52CDF, 0, 26200), 75, "Price-CDF stays at ~75% on Page 52 when prime-time AH expanded to 68 pages")

    local neutralP1CDF = Pricing.EvaluateBlendedScanCDF(5000, nil, 0, false)
    local neutralP2CDF = Pricing.EvaluateBlendedScanCDF(50000, nil, 0, false)
    assertEq(Pricing.CalculatePriceScanPercent(1, neutralP1CDF, 0, 1200) >= 50, true, "First-ever Neutral AH scan immediately gauges ~53% on Page 1 from item prices")
    assertEq(Pricing.CalculatePriceScanPercent(2, neutralP2CDF, 0, 1200) >= 88, true, "First-ever Neutral AH scan reaches ~91% on Page 2 before 100% completion")
    assertEq(Pricing.CalculatePriceScanPercent(0, 0, 5.0, 1200) <= 20, true, "AH throttle stall before Page 1 never hallucinates high % from wall-clock time")

    local prevBidOnly = { minPrice = 500, buyout = nil, totalQty = 3, verifiedAt = nowTs - 600 }
    assertEq(Pricing.CanReusePriorVerified(prevBidOnly, 500, 3, nowTs), true, "Differential cache reuses unchanged bid-only dud within 45m")
    assertEq(Pricing.CanReusePriorVerified(prevBidOnly, 500, 2, nowTs), true, "Differential cache reuses bid-only dud if 1 auction expired without price drop")
    assertEq(Pricing.CanReusePriorVerified(prevBidOnly, 500, 4, nowTs), false, "Differential cache re-verifies immediately when a new auction is added (qty+1)")
    assertEq(Pricing.CanReusePriorVerified(prevBidOnly, 400, 3, nowTs), false, "Differential cache re-verifies immediately when minPrice drops")
    assertEq(Pricing.CanReusePriorVerified(prevBidOnly, 500, 3, nowTs + 3000), false, "Differential cache expires cleanly after 45m TTL")

    local prevBuyout = { minPrice = 25000, buyout = 25000, totalQty = 5, verifiedAt = nowTs - 600 }
    assertEq(Pricing.CanReusePriorVerified(prevBuyout, 25000, 5, nowTs), true, "Differential cache preserves confirmed buyout when price & qty match")
    assertEq(Pricing.CanReusePriorVerified(prevBuyout, 25000, 4, nowTs), false, "Differential cache re-verifies buyout if 1 unit sold (qty-1)")

    -- O(K) Direct NPC->AH Scanner: instant commodities + priorityTier 3 -> priorityTier 1 low-bid blind spot recovery
    local activeTestDB = Pricing:GetActivePriceDB()
    activeTestDB.lastFullScan = time()
    activeTestDB.prices = {
        [6261] = { minBuyout = 2000, quantity = 25, lastSeen = time(), daily = {} },
        [16083] = {
            minBuyout = 30000, basePrice = 30000, baseVerified = false, unverified = true,
            quantity = 3, lastSeen = time(), daily = {},
        },
        [12239] = {
            minBuyout = 2000, basePrice = 2000, baseVerified = false, unverified = true,
            quantity = 8, lastSeen = time(), daily = {},
        },
    }
    Pricing:GetSessionMeta(16083, activeTestDB, true).browseKey = { itemID = 16083, itemLevel = 30, itemSuffix = 0, battlePetSpeciesID = 0 }
    Pricing:GetSessionMeta(12239, activeTestDB, true).browseKey = { itemID = 12239, itemLevel = 35, itemSuffix = 0, battlePetSpeciesID = 0 }

    Arb:InvalidateCache()
    local instantDeals = Arb:ScanRecordedDeals("VENDOR_RESELL", true)
    assertEq(#instantDeals, 1, "O(K) NPC->AH scanner surfaces stackable Orange Dye immediately without waiting on books")
    assertEq(instantDeals[1] and instantDeals[1].itemID, 6261, "Confirmed stackable supply appears immediately")
    local nextTgOnly, remTgOnly = Arb:GetNextUnverifiedCandidate("VENDOR_RESELL", "TRADE_GOODS")
    assertEq(nextTgOnly == nil and remTgOnly == 0, true, "TRADE_GOODS filter skips non-Trade-Goods recipe/book verification queries")
    local nextCand, remCount = Arb:GetNextUnverifiedCandidate("VENDOR_RESELL")
    assertEq(nextCand and nextCand.itemID, 16083, "High-confidence minPrice > npcBuyPrice book verifies first (priorityTier 3)")
    assertEq(remCount, 2, "Both high-confidence book AND low-bid-masked recipe queue for buyout check")

    Pricing:RecordItemSnapshot(16083, { 30000 }, 3, time(), activeTestDB, false, "VERIFIED")
    local nextCand2, remCount2 = Arb:GetNextUnverifiedCandidate("VENDOR_RESELL")
    assertEq(nextCand2 and nextCand2.itemID, 12239, "Low-bid-masked Dragonbreath Chili verifies next (priorityTier 1)")
    assertEq(remCount2, 1, "1 remaining candidate in queue")

    Pricing:RecordItemSnapshot(12239, { 60000 }, 8, time(), activeTestDB, false, "VERIFIED")
    local afterVerifyDeals = Arb:ScanRecordedDeals("VENDOR_RESELL", false)
    local nextAfter, remAfter = Arb:GetNextUnverifiedCandidate("VENDOR_RESELL")
    assertEq(#afterVerifyDeals, 3, "Both Expert Fishing and low-bid-masked Dragonbreath Chili surface as NPC->AH deals")
    assertEq(nextAfter == nil and remAfter == 0, true, "Verification queue cleanly hits 0 once all recipes are verified")

    local fishBookDeal = Arb:EvaluateVendorResell(16083, 10000, 30000, 2500, false, 3)
    assertEq(fishBookDeal ~= nil and fishBookDeal.estProfit > 18000, true, "Expert Fishing listed @ 3g evaluates as +1g83s NPC->AH flip")

    -- Market Catalog: Source Filters (ALL / FACTION / NEUTRAL), Category Filters, Search/Link Parsing, Best Source & Daily Sparkline
    local MC = targetWGH:GetModule("MarketCatalog")
    local catView = targetWGH:GetModule("MarketCatalogView")
    assertEq(type(MC), "table", "MarketCatalog module is registered")
    assertEq(type(catView and catView.BuildIntoContainer), "function", "MarketCatalogView embeds cleanly into GoblinHub")
    assertEq(type(targetWGH.slashHandlers["hub"]), "table", "/wgh hub unified slash command is registered")
    assertEq(targetWGH.slashHandlers["items"], nil, "/wgh items command is retired into /wgh hub")
    assertEq(targetWGH.slashHandlers["ledger"], nil, "/wgh ledger command is retired into /wgh hub")
    assertEq(targetWGH.slashHandlers["warehouse"], nil, "/wgh warehouse command is retired into /wgh hub")
    assertEq(targetWGH.slashHandlers["shop"], nil, "/wgh shop command is retired into /wgh hub")
    assertEq(targetWGH.slashHandlers["catalog"], nil, "/wgh catalog alias is not registered")
    assertEq(targetWGH.slashHandlers["price"], nil, "/wgh price command is removed")
    assertEq(targetWGH.slashHandlers["prof"], nil, "/wgh prof command is removed (Professions opens from profession window)")

    local normName, normID = MC.NormalizeSearchQuery("|cff1eff00|Hitem:13468::::::::60:::::|h[Black Lotus]|h|r")
    assertEq(normName, "black lotus", "NormalizeSearchQuery extracts clean lowercase item name from hyperlink")
    assertEq(normID, 13468, "NormalizeSearchQuery extracts itemID 13468 from hyperlink")
    assertEq(MC.FormatCompactAge(30), "just now", "FormatCompactAge formats <60s as just now")
    assertEq(MC.FormatCompactAge(1500), "25m ago", "FormatCompactAge formats minutes cleanly")
    assertEq(MC.FormatCompactAge(3 * 86400 + 600), "3d ago", "FormatCompactAge formats multi-day ages cleanly")

    local packedLotus = MC.PackItemName("Black Lotus", 2)
    local unpName1, unpQual1 = MC.UnpackItemName(packedLotus)
    assertEq(unpName1, "Black Lotus", "UnpackItemName round-trips item name cleanly")
    assertEq(unpQual1, 2, "UnpackItemName round-trips Uncommon quality (2)")
    local packedDigitName = MC.PackItemName("12 Pound Catfish", 1)
    local unpName2, unpQual2 = MC.UnpackItemName(packedDigitName)
    assertEq(unpName2, "12 Pound Catfish", "UnpackItemName preserves leading digits in item names (12 Pound Catfish)")
    assertEq(unpQual2, 1, "UnpackItemName separates quality prefix from leading-digit item names")

    local mockFacCatalog = {
        [13468] = {
            minBuyout = 444000, marketValue = 420000, quantity = 14, lastSeen = nowTs - 300,
            daily = { [todayDK - 3] = 400000, [todayDK - 2] = 430000, [todayDK] = 444000 },
        },
        [13457] = {
            minBuyout = 18000, marketValue = 19500, quantity = 32, lastSeen = nowTs - 900,
            daily = { [todayDK - 1] = 20000, [todayDK] = 18000 },
        },
        [4289] = {
            minBuyout = 85, marketValue = 90, quantity = 120, lastSeen = nowTs - 120,
            daily = { [todayDK] = 85 },
        },
    }
    local mockNeutCatalog = {
        [13468] = {
            minBuyout = 335000, marketValue = 350000, quantity = 5, lastSeen = nowTs - 1800,
            daily = { [todayDK - 2] = 360000, [todayDK] = 335000 },
        },
        [16221] = {
            minBuyout = 75000, marketValue = 80000, quantity = 1, lastSeen = nowTs - 3600,
            daily = { [todayDK] = 75000 },
        },
    }
    local function mockInstantMeta(id)
        if id == 13468 or id == 4289 then return "icon_tg", 7 end
        if id == 13457 then return "icon_pot", 0 end
        if id == 16221 then return "icon_rec", 9 end
        return "icon_misc", 15
    end
    local function mockItemInfo(id)
        if id == 13468 then return "Black Lotus", "|cff1eff00|Hitem:13468|h[Black Lotus]|h|r", 2, "icon_tg", 7 end
        if id == 13457 then return "Greater Fire Protection Potion", "|cffffffff|Hitem:13457|h[Greater Fire Protection Potion]|h|r", 1, "icon_pot", 0 end
        if id == 4289  then return "Salt", "|cffffffff|Hitem:4289|h[Salt]|h|r", 1, "icon_tg", 7 end
        if id == 16221 then return "Formula: Enchant Chest - Major Health", "|cffffffff|Hitem:16221|h[Formula: Enchant Chest - Major Health]|h|r", 1, "icon_rec", 9 end
        return nil
    end
    local function mockVendorFn(id)
        if id == 4289 then return 45 end -- Bartering-discounted Salt @ 45c
        return nil
    end
    local function mockCraftFn(id)
        if id == 13457 then return 12500 end -- Craftable GFPP @ 1g25s (cheaper than 1g80s AH!)
        return nil
    end

    local allRows, allTotal = MC:BuildCatalogRows({
        sourceFilter = "ALL",
        categoryFilter = "ALL",
        query = "",
        factionPrices = mockFacCatalog,
        neutralPrices = mockNeutCatalog,
        instantMetaFn = mockInstantMeta,
        itemInfoFn = mockItemInfo,
        vendorPriceFn = mockVendorFn,
        craftCostFn = mockCraftFn,
        now = nowTs,
    })
    assertEq(allTotal, 4, "ALL source unions 3 Faction + 1 Neutral-only item into 4 unique cached items (excluding unscanned vendor supplies)")
    assertEq(#allRows, 4, "ALL category returns all 4 cached items")

    local facRows = MC:BuildCatalogRows({
        sourceFilter = "FACTION",
        factionPrices = mockFacCatalog,
        neutralPrices = mockNeutCatalog,
        instantMetaFn = mockInstantMeta,
        itemInfoFn = mockItemInfo,
    })
    assertEq(#facRows, 3, "FACTION source filter returns strictly the 3 Faction AH items")

    local neutRows = MC:BuildCatalogRows({
        sourceFilter = "NEUTRAL",
        factionPrices = mockFacCatalog,
        neutralPrices = mockNeutCatalog,
        instantMetaFn = mockInstantMeta,
        itemInfoFn = mockItemInfo,
    })
    assertEq(#neutRows, 2, "NEUTRAL source filter returns strictly the 2 Neutral AH items")

    local tgRows = MC:BuildCatalogRows({
        sourceFilter = "ALL",
        categoryFilter = "TRADE_GOODS",
        factionPrices = mockFacCatalog,
        neutralPrices = mockNeutCatalog,
        instantMetaFn = mockInstantMeta,
        itemInfoFn = mockItemInfo,
    })
    assertEq(#tgRows, 2, "TRADE_GOODS category filter matches Black Lotus + Salt (classID 7)")

    local searchLotus = MC:BuildCatalogRows({
        sourceFilter = "ALL",
        query = "lotus",
        factionPrices = mockFacCatalog,
        neutralPrices = mockNeutCatalog,
        instantMetaFn = mockInstantMeta,
        itemInfoFn = mockItemInfo,
        vendorPriceFn = mockVendorFn,
        craftCostFn = mockCraftFn,
    })
    assertEq(#searchLotus, 1, "Partial name search 'lotus' finds Black Lotus")
    assertEq(searchLotus[1].displayItem, nil, "Off-screen catalog rows defer displayItem string formatting until visible")
    local formattedLotus = MC.GetRowDisplayItem(searchLotus[1])
    assertEq(string.find(formattedLotus, "Black Lotus", 1, true) ~= nil, true, "GetRowDisplayItem formats visible row on demand")
    assertEq(searchLotus[1].displayItem, formattedLotus, "GetRowDisplayItem caches formatted display string on row")
    assertEq(searchLotus[1].minBuyout, 444000, "ALL mode shows Faction minBuyout (44g40s) for Black Lotus")
    assertEq(searchLotus[1].bestSourceKind, "NEUTRAL", "Best Source spots cheaper Neutral AH Black Lotus (33g50s < 44g40s Faction)")
    assertEq(searchLotus[1].bestSourcePrice, 335000, "Best Source reports 33g50s Neutral buyout")

    local searchSalt = MC:BuildCatalogRows({
        sourceFilter = "ALL",
        query = "4289",
        factionPrices = mockFacCatalog,
        neutralPrices = mockNeutCatalog,
        instantMetaFn = mockInstantMeta,
        itemInfoFn = mockItemInfo,
        vendorPriceFn = mockVendorFn,
        craftCostFn = mockCraftFn,
    })
    assertEq(#searchSalt, 1, "Exact ItemID search '4289' finds Salt")
    assertEq(searchSalt[1].bestSourceKind, "VENDOR", "Best Source flags 45c NPC vendor over 85c AH Salt")
    assertEq(searchSalt[1].bestSourcePrice, 45, "Best Source uses Bartering-discounted 45c NPC price")

    local searchGfpp = MC:BuildCatalogRows({
        sourceFilter = "ALL",
        query = "fire protection",
        factionPrices = mockFacCatalog,
        neutralPrices = mockNeutCatalog,
        instantMetaFn = mockInstantMeta,
        itemInfoFn = mockItemInfo,
        vendorPriceFn = mockVendorFn,
        craftCostFn = mockCraftFn,
    })
    assertEq(searchGfpp[1] and searchGfpp[1].bestSourceKind, "CRAFT", "Best Source flags 1g25s Craft Cost over 1g80s AH potion")

    local bopBestKind, bopBestPrice = MC.ResolveBestSource(7000000, nil, nil, 3800000, true)
    assertEq(bopBestKind, "CRAFT_BOP", "Option A: Craft+BoP wins Best Source when buyable mats (380g) beat Faction AH (700g)")
    assertEq(bopBestPrice, 3800000, "Option A: Best Source reports 380g buyable mat price alongside Craft+BoP badge")
    local bopHigherKind = MC.ResolveBestSource(3000000, nil, nil, 3800000, true)
    assertEq(bopHigherKind, "FACTION", "Faction AH wins Best Source when cheaper (300g) than Craft+BoP buyable mats (380g)")

    local trendFac = MC:BuildItemTrendDetail(13468, "ALL", {
        factionPrices = mockFacCatalog,
        neutralPrices = mockNeutCatalog,
        now = nowTs,
        ownedFn = function() return 9, 4, 5, 0 end,
    })
    assertEq(#trendFac.points, 3, "BuildItemTrendDetail extracts 3 sorted chronological daily price points for Black Lotus")
    assertEq(trendFac.lowPrice, 400000, "Daily sparkline detail captures 40g low")
    assertEq(trendFac.highPrice, 444000, "Daily sparkline detail captures 44g40s high")
    assertEq(U.Round(trendFac.changePct), 11, "Daily sparkline computes +11% trend delta (40g -> 44g40s)")
    assertEq(trendFac.ownedTotal, 9, "Detail strip includes realm-wide alt inventory count")

    local trendNeut = MC:BuildItemTrendDetail(13468, "NEUTRAL", {
        factionPrices = mockFacCatalog,
        neutralPrices = mockNeutCatalog,
        now = nowTs,
    })
    assertEq(trendNeut.trendSourceLabel, "Neutral AH", "NEUTRAL source filter switches sparkline series to Neutral AH daily history")
    assertEq(#trendNeut.points, 2, "Neutral AH sparkline extracts 2 Neutral daily points")
end)
