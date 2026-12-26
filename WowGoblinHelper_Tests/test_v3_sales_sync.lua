local _, ns = ...

ns.RegisterSuite("v3.0 Sell Profit Guard & Goblin Network Sync", function(ctx)
    local targetWGH = ctx.WGH
    local assertEq  = ctx.assertEq
    local nowTs     = ctx.nowTs

    local sellAdv   = targetWGH:GetModule("AHSellAdvisor")
    local priceSync = targetWGH:GetModule("PriceSync")

    assertEq(type(sellAdv),   "table", "AHSellAdvisor module is registered")
    assertEq(type(priceSync), "table", "PriceSync module is registered")
    assertEq(targetWGH:GetModule("PendingSales"), nil, "PendingSales module is removed")

    local origCompatSecret = targetWGH.Compat.IsSecretValue

    -- 1. Zero-Taint `Sell` Tab Profit Guard Evaluator (Vendor Loss Alert, Craft Floor Alert & Profitable Post)
    local origGetItemInfoCached = targetWGH.Compat.GetItemInfoCached
    targetWGH.Compat.GetItemInfoCached = function(id)
        if id == 70001 then
            -- Vendor pays 2g (20000c); if AH lowest is 2g 05s (20500c * 0.95 = 19475c < 20000c) -> BELOW_VENDOR!
            return "Heavy Rune Blade", "|Hitem:70001|h[Heavy Rune Blade]|h", 1, 55, 1, "Weapon", "Sword", 1, "", 134400, 20000, 2, 7
        elseif id == 70002 then
            return "Elixir of Mongoose", "|Hitem:70002|h[Elixir of Mongoose]|h", 1, 55, 1, "Consumable", "Elixir", 20, "", 134400, 2500, 0, 2
    elseif id == 8831 then
            return "Mountain Silversage", "|Hitem:8831|h[Mountain Silversage]|h", 1, 50, 1, "Trade Goods", "Herb", 20, "", 134400, 1000, 7, 9
        end
        return origGetItemInfoCached(id)
    end

    local advVendorLoss = sellAdv.EvaluatePostingAdvice(70001, nil, 20500, false)
    assertEq(advVendorLoss.verdict, "BELOW_VENDOR", "Detects when 5% AH cut drops net payout (1g94s75c) below 2g vendor sell floor")

    -- Seed a known Mongoose recipe costing 4g (40000c) to craft -> Break-even post floor = ceil(40000 / 0.95) = 42106c (~4g 21s 06c)
    targetWGH.realmDB.prices[8831] = { lastSeen = time(), minBuyout = 20000, marketValue = 20000, quantity = 30 }
    targetWGH.realmDB.recipesBySpell[17538] = {
        recipeID = 17538,
        name = "Elixir of the Mongoose",
        outputItemID = 70002,
        numMade = 1,
        reagents = { { itemID = 8831, name = "Mountain Silversage", count = 2 } },
    }
    ctx.Crafting:InvalidateRecipeMap()
    ctx.Crafting:InvalidateCostCache()

    local advBelowCraft = sellAdv.EvaluatePostingAdvice(70002, nil, 41000, false) -- 41000 * 0.95 = 38950 < 40000 craft cost!
    assertEq(advBelowCraft.craftCost, 40000, "Advisor resolves 4g craft cost")
    assertEq(advBelowCraft.craftBreakEven, 42106, "Advisor computes exact post break-even floor after 5% AH cut (4g 21s 06c)")
    assertEq(advBelowCraft.verdict, "BELOW_CRAFT", "Flags posting at 4g 10s as a net loss below 4g craft cost")

    local advProfit = sellAdv.EvaluatePostingAdvice(70002, nil, 55000, false) -- 55000 * 0.95 = 52250 -> +1g 22s 50c net profit!
    assertEq(advProfit.verdict, "PROFIT", "Flags posting at 5g 50s as profitable above craft cost")
    assertEq(advProfit.craftProfit, 12250, "Computes exact +1g 22s 50c net profit per unit")

    targetWGH.Compat.GetItemInfoCached = origGetItemInfoCached

    -- 3. Goblin Network P2P Price Sync: Base-36 Codec, Bounds Validation, `issecretvalue` Defense & Conflict Resolution
    assertEq(priceSync.FromBase36(priceSync.ToBase36(13468)), 13468, "Base-36 round-trips itemID 13468")
    assertEq(priceSync.FromBase36(priceSync.ToBase36(4589123)), 4589123, "Base-36 round-trips copper amounts accurately")

    local rTagF = priceSync.BuildRealmTag(false, "Forever", "Alliance")
    local rTagH = priceSync.BuildRealmTag(false, "Forever", "Horde")
    local rTagN1 = priceSync.BuildRealmTag(true, "Forever", "Alliance")
    local rTagN2 = priceSync.BuildRealmTag(true, "Forever", "Horde")
    assertEq(rTagF ~= rTagH, true, "Faction AH realm tags isolate Alliance vs Horde economies")
    assertEq(rTagN1 == rTagN2, true, "Neutral AH realm tags match across factions on the same realm")

    local encodedPkt = priceSync.EncodeDataPacket({
        { itemID = 13468, minBuyout = 450000, marketValue = 430000, quantity = 12, verified = true },
        { itemID = 12360, minBuyout = 295000, marketValue = 280000, quantity = 34, verified = false },
    }, true, nowTs, rTagN1)
    assertEq(type(encodedPkt) == "string" and #encodedPkt <= 240, true, "Encoded multi-item packet fits comfortably under 240-byte addon limit")

    local decoded = priceSync.DecodePacket(encodedPkt)
    assertEq(decoded and decoded.kind, "D", "DecodePacket parses Data ('D') packet")
    assertEq(decoded and decoded.isNeutral, true, "DecodePacket preserves Neutral AH flag")
    assertEq(decoded and #decoded.records, 2, "DecodePacket extracts both item records")
    assertEq(decoded.records[1].minBuyout, 450000, "DecodePacket recovers exact 45g minBuyout")
    assertEq(decoded.records[1].verified, true, "DecodePacket preserves verified=true")
    assertEq(decoded.records[2].verified, false, "DecodePacket preserves verified=false")

    -- Anti-poisoning & secret-value rejection
    assertEq(priceSync.DecodePacket("P1|" .. rTagN1 .. "|D|1|zzzzzz|9999999,1,1,1,1"), nil, "Rejects out-of-range itemID (>500000)")
    assertEq(priceSync.DecodePacket("MALFORMED_GARBAGE_PAYLOAD"), nil, "Rejects malformed packet cleanly")

    local secretPkt = encodedPkt
    targetWGH.Compat.IsSecretValue = function(v) return v == secretPkt end
    assertEq(priceSync.DecodePacket(secretPkt), nil, "DecodePacket drops secret-value addon payloads immediately")
    targetWGH.Compat.IsSecretValue = origCompatSecret

    -- Freshness Conflict Resolution: newer applies, older ignored, recent (<30m) local verified protected from remote unverified
    local syncDB = {
        prices = {
            [12360] = {
                lastSeen = nowTs - 300, -- 5m ago local VERIFIED buyout (31g)
                minBuyout = 310000,
                marketValue = 300000,
                verifiedAt = nowTs - 300,
                daily = {},
                dow = {},
            },
        },
    }
    -- Remote packet at `nowTs` has Lotus (uncached locally -> must apply!) and Arcanite Bar as UNVERIFIED (must NOT downgrade 5m-old local verified!)
    local applied1 = priceSync:ApplyIncomingBatch(decoded, "GuildBuddy", nowTs, syncDB)
    assertEq(applied1, 1, "Applies fresh Black Lotus while protecting 5m-old local verified Arcanite Bar from remote unverified")
    assertEq(syncDB.prices[13468] and syncDB.prices[13468].minBuyout, 450000, "Synced Black Lotus records 45g buyout")
    assertEq(syncDB.prices[13468] and syncDB.prices[13468].syncBy, "GuildBuddy", "Stamps syncBy peer attribution")
    assertEq(syncDB.prices[12360].minBuyout, 310000, "Local verified Arcanite Bar remains 31g (not overwritten by unverified 29.5g)")

    -- Older packet (scanTs < localLastSeen) is ignored
    local olderDecoded = priceSync.DecodePacket(priceSync.EncodeDataPacket({
        { itemID = 13468, minBuyout = 990000, marketValue = 990000, quantity = 1, verified = true },
    }, true, nowTs - 600, rTagN1))
    local appliedOld = priceSync:ApplyIncomingBatch(olderDecoded, "StalePeer", nowTs, syncDB)
    assertEq(appliedOld, 0, "Stale peer snapshot older than local cache is ignored")
    assertEq(syncDB.prices[13468].minBuyout, 450000, "Fresh 45g snapshot remains untouched by stale peer data")
end)
