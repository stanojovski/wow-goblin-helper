local _, ns = ...

ns.RegisterSuite("v3.0 Schema v20 Compaction, Alt Warehouse & 3-Tier Net Worth", function(ctx)
    local targetWGH = ctx.WGH
    local assertEq  = ctx.assertEq
    local nowTs     = ctx.nowTs
    local todayKey  = targetWGH.Utils.GetDayKey(nowTs)

    local wh   = targetWGH:GetModule("Warehouse")
    local fh   = targetWGH:GetModule("FarmingHistory")
    local hub  = targetWGH:GetModule("GoblinHub")
    local Inv  = ctx.Inv
    local Ledger = ctx.Ledger
    local Dash = ctx.Dash

    assertEq(type(wh),  "table", "Warehouse module is registered")
    assertEq(type(fh),  "table", "FarmingHistory module is registered")
    assertEq(type(hub), "table", "GoblinHub module is registered")

    -- 1. Schema v20 Database:CompactPriceTables prunes >30d daily keys, >24h scratch fields & dead orphan entries
    local testPrices = {
        [13468] = {
            lastSeen = nowTs - 1800,
            minBuyout = 450000,
            marketValue = 420000,
            basePrice = 450000,
            baseVerified = true,
            daily = {
                [todayKey - 45] = 390000, -- expired (>30d)
                [todayKey - 31] = 400000, -- expired (>30d)
                [todayKey - 5]  = 415000, -- active
                [todayKey]      = 450000, -- active
            },
        },
        [12360] = {
            lastSeen = nowTs - (3 * 86400), -- >24h old: transient basePrice/baseVerified/dailyUnverified must scrub!
            minBuyout = 280000,
            marketValue = 270000,
            basePrice = 280000,
            baseVerified = true,
            dailyUnverified = todayKey - 3,
            daily = { [todayKey - 3] = 280000 },
        },
        [99991] = {
            lastSeen = nowTs - (40 * 86400), -- unseen > 30d: entire item entry expires
            minBuyout = 1000,
            marketValue = 1000,
        },
        [99992] = {
            lastSeen = nowTs - 500, -- empty ghost entry with 0 buyout, 0 market, 0 valid daily points
            daily = {},
        },
    }

    local removedItems, prunedDays = targetWGH.Database:CompactPriceTables(testPrices, todayKey, 30, nowTs)
    assertEq(removedItems, 2, "CompactPriceTables removes >30d expired item and empty ghost item")
    assertEq(prunedDays, 2, "CompactPriceTables prunes 2 stale (>30d) daily history points from active item")
    assertEq(testPrices[13468].daily[todayKey - 45], nil, "45-day-old daily entry is pruned")
    assertEq(testPrices[13468].daily[todayKey - 5], 415000, "Recent 5-day-old daily entry is preserved")
    assertEq(testPrices[13468].basePrice, 450000, "Fresh (<24h) basePrice is preserved for active session")
    assertEq(testPrices[12360].basePrice, nil, "Stale (>24h) transient basePrice is scrubbed from SavedVariables")
    assertEq(testPrices[12360].baseVerified, nil, "Stale (>24h) transient baseVerified is scrubbed")
    assertEq(testPrices[12360].dailyUnverified, nil, "Stale (>24h) dailyUnverified is scrubbed")
    assertEq(testPrices[99991], nil, "Unseen >30d item is deleted")
    assertEq(testPrices[99992], nil, "Empty ghost item is deleted")

    -- 2. Granular Inventory Containers (Bags + ReagentBag + Bank + AH + Mail/IncomingMail) & Soulbound Isolation
    Inv:RegisterCharacterIdentity(targetWGH.realmDB, "GUID-Main", "Roxors Boxors", "Roxors")
    Inv:RegisterCharacterIdentity(targetWGH.realmDB, "GUID-Bank", "Roxors Banker", "Roxors")

    targetWGH.realmDB.inventory = {
        ["GUID-Main"] = {
            bags = { [13468] = 3, [19019] = 1 },
            reagentBag = { [13468] = 7 },
            boundBags = { [19019] = 1 }, -- Soulbound gear!
            bank = { [13468] = 5 },
            boundBank = {},
            mail = {},
            incomingMail = {},
            auctions = {},
            lastSeen = nowTs,
        },
        ["GUID-Bank"] = {
            bags = { [13468] = 2 },
            reagentBag = {},
            boundBags = {},
            bank = { [13468] = 20 },
            boundBank = {},
            mail = { [13468] = 4 },
            incomingMail = {},
            auctions = { [13468] = 10 },
            lastSeen = nowTs,
        },
    }

    -- Mailing 6x Black Lotus from Main to Banker stages optimistic incomingMail immediately
    Inv:StageAltItemMail("GUID-Bank", { [13468] = 6 })
    local totAll, totBags, totBank, totAH, byChar, totMail = Inv:AggregateItem(targetWGH.realmDB.inventory, 13468, true)
    assertEq(totBags, 12, "AggregateItem combines normal bags (3+2) + reagentBag (7) = 12")
    assertEq(totBank, 25, "AggregateItem sums bank (5+20) = 25")
    assertEq(totAH, 10, "AggregateItem sums active AH (10)")
    assertEq(totMail, 10, "AggregateItem sums live inbox mail (4) + optimistic incoming alt mail (6) = 10")
    assertEq(totAll, 57, "AggregateItem total combines bags + reagent + bank + AH + mail = 57")
    assertEq(#byChar, 2, "Breakdown lists both characters holding item")
    assertEq(Inv:GetRealmCraftableCount(13468), 37, "Craftable count includes normal bags + reagentBag + bank (12 + 25 = 37, excludes AH/mail)")

    -- 3. Manipulation-Proof Warehouse Valuation (Anti-Spike Cap & Soulbound Exclusion)
    local origGetItemInfoCached = targetWGH.Compat.GetItemInfoCached
    local origGetClassInstant   = targetWGH.Compat.GetItemClassIDInstant
    local origGetInstantMeta    = targetWGH.Compat.GetItemInstantMeta

    local mockMeta = {
        -- [itemID] = { name, quality, iLvl, vendorPrice, classID, subClassID }
        [13468] = { "Black Lotus",      2, 60, 1000,  7, 9 }, -- Trade Good commodity
        [19019] = { "Soulbound Blade",  4, 65, 50000, 2, 7 }, -- Soulbound weapon (5g vendor, even if AH shows 900g!)
        [14047] = { "Troll BoE Cloak",  2, 52, 8000,  4, 1 }, -- Unbound Armor with troll 5,000g single reset vs 10g 14d market!
    }
    targetWGH.Compat.GetItemInfoCached = function(id)
        local m = mockMeta[id]
        if not m then return origGetItemInfoCached(id) end
        return m[1], "|Hitem:" .. id .. "|h[" .. m[1] .. "]|h", m[2], m[3], 1, "Type", "Sub", (m[5] == 7 and 20 or 1), "", 134400, m[4], m[5], m[6]
    end
    targetWGH.Compat.GetItemClassIDInstant = function(id)
        local m = mockMeta[id]
        if m then return m[5], m[6] end
        return origGetClassInstant(id)
    end
    targetWGH.Compat.GetItemInstantMeta = function(id)
        local m = mockMeta[id]
        if m then return 134400, m[5], m[6] end
        return origGetInstantMeta(id)
    end

    targetWGH.realmDB.prices[13468] = {
        lastSeen = time(),
        minBuyout = 400000,   -- 40g each
        marketValue = 380000, -- 38g 14d market
        quantity = 15,
    }
    targetWGH.realmDB.prices[19019] = {
        lastSeen = time(),
        minBuyout = 9000000,  -- 900g on AH, MUST NOT apply to Soulbound item!
        marketValue = 9000000,
        quantity = 1,
    }
    targetWGH.realmDB.prices[14047] = {
        lastSeen = time(),
        minBuyout = 50000000, -- 5,000g troll price!
        marketValue = 100000, -- 10g real 14d market value
        quantity = 1,
    }
    wh:InvalidateCache()

    local valLotus = wh:EvaluateItemUnitWorth(13468, false)
    local valBound = wh:EvaluateItemUnitWorth(19019, true)
    local valTroll = wh:EvaluateItemUnitWorth(14047, false)
    assertEq(valLotus, 400000, "Healthy commodity uses live 40g minBuyout")
    assertEq(valBound, 50000, "Soulbound weapon values strictly at 5g vendor price (ignores 900g AH price)")
    assertEq(valTroll, 125000, "Troll 5,000g gear listing is anti-spike capped to 1.25x of 10g 14d market (12.5g)")

    -- Stored stock value excludes active AH listings (10 on AH excluded; 47 stored Lotus * 40g + 1 bound weapon * 5g = 1885g)
    local mainStock = wh:EstimateStoredStockValue("GUID-Main", targetWGH.realmDB)
    local bankStock = wh:EstimateStoredStockValue("GUID-Bank", targetWGH.realmDB)
    assertEq(mainStock, (15 * 400000) + 50000, "Main stored stock = 15 Lotus (bags+reagent+bank) * 40g + 5g bound blade = 605g")
    assertEq(bankStock, (32 * 400000), "Banker stored stock = 32 Lotus (2 bags + 20 bank + 10 mail, excluding 10 AH!) * 40g = 1280g")

    local whRows, whTotal = wh:QueryItems({ location = "MAIL" }, targetWGH.realmDB)
    assertEq(#whRows, 1, "Warehouse MAIL location filter isolates mailed Black Lotus")
    assertEq(whRows[1].totalQty, 10, "Warehouse MAIL filter shows 10x Black Lotus across mail + incomingMail")
    assertEq(whTotal, 4000000, "Warehouse MAIL total worth = 10 * 40g = 400g")

    local searchAltRows = wh:QueryItems({ search = "banker" }, targetWGH.realmDB)
    assertEq(#searchAltRows, 1, "Warehouse text search matches owner character name ('Roxors Banker')")

    targetWGH.Compat.GetItemInfoCached    = origGetItemInfoCached
    targetWGH.Compat.GetItemClassIDInstant = origGetClassInstant
    targetWGH.Compat.GetItemInstantMeta    = origGetInstantMeta

    -- 4. 3-Tier Net Worth Series (`gold`, `total`, `assets`) & Graph Curve Extraction
    local nw3 = {}
    -- Before buying mats: 500g liquid, 0 AH, 0 stock -> gold=500g, total=500g, assets=500g
    Ledger:RecordNetWorthPoint(nw3, "GUID-Main", 5000000, 5000000, nowTs - 3600, true, 5000000)
    -- After spending 300g coin on 300g of Black Lotus (>=15m later inserts pre-jump anchor at [2] and new snapshot at [3]):
    Ledger:RecordNetWorthPoint(nw3, "GUID-Main", 2000000, 2000000, nowTs, true, 5000000)
    local latestPt = nw3["GUID-Main"][#nw3["GUID-Main"]]
    assertEq(latestPt.gold, 2000000, "Tier 1 records 200g liquid coin")
    assertEq(latestPt.assets, 5000000, "Tier 3 preserves 500g Full Empire net worth when converting coin to mats")
    assertEq(Dash.ExtractPointValue(latestPt, "ASSETS"), 5000000, "Graph ASSETS mode extracts 500g Full Empire value")
    assertEq(Dash.ExtractPointValue(latestPt, false), 2000000, "Graph LIQUID (false) mode remains backwards-compatible (200g)")
    local _, initialGraphMode = Dash:GetGraphViewState()
    assertEq(initialGraphMode, "LIQUID", "Overview Net Worth graph defaults to Liquid Gold")

    local realmSeries = Ledger:GetRealmNetWorthSeries(1, nw3, nowTs, {})
    assertEq(realmSeries[#realmSeries].assets, 5000000, "GetRealmNetWorthSeries aggregates Tier 3 assets across realm")

    -- 5. Automatic Farming Log Archiving (>= 120s required; < 120s ignored; per-row Delete supported)
    local shortSess = { state = "STOPPED", accumulatedSec = 95, itemCopper = 150000, rawCopper = 5000, zone = "Elwynn Forest", feed = {} }
    assertEq(fh:ArchiveSessionIfEligible(shortSess, "GUID-Main", nowTs, targetWGH.realmDB), nil, "Runs < 2 minutes (95s) are NOT auto-archived")

    local validSess = {
        state = "STOPPED",
        accumulatedSec = 1800, -- 30 minutes
        itemCopper = 300000,   -- 30g items
        rawCopper = 50000,     -- 5g raw coin
        lootClicks = 42,
        zone = "Felwood",
        bestDrop = { itemID = 13468, name = "Black Lotus", quality = 2, qty = 1, totalCopper = 250000 },
        feed = { { itemID = 13468, name = "Black Lotus", quality = 2, qty = 1, totalCopper = 250000 } },
    }
    local savedRun = fh:ArchiveSessionIfEligible(validSess, "GUID-Main", nowTs, targetWGH.realmDB)
    assertEq(type(savedRun), "table", "30-minute Felwood run (>= 2m) auto-archives cleanly")
    assertEq(savedRun.gphCopper, 700000, "35g in 30m records exact 70g/hr rate")
    assertEq(fh:ArchiveSessionIfEligible(validSess, "GUID-Main", nowTs + 5, targetWGH.realmDB), nil, "Idempotent archivedId guard prevents duplicate archive on Reset after Stop")

    local queriedRuns, sumFarmed = fh:QueryRuns("felwood", targetWGH.realmDB)
    assertEq(#queriedRuns, 1, "QueryRuns filters archived sessions by zone")
    assertEq(sumFarmed, 350000, "QueryRuns sums total farmed copper across matching runs")
    assertEq(fh:DeleteRunById(savedRun.id, targetWGH.realmDB), true, "DeleteRunById removes archived session cleanly")
    assertEq(#(fh:QueryRuns("", targetWGH.realmDB)), 0, "Deleted session no longer appears in history")
end)
