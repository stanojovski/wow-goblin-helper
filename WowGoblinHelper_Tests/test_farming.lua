local _, ns = ...

ns.RegisterSuite("Gold/Hr Farming Tracker, Group Loot & Trade Reconciliation", function(ctx)
    local targetWGH = ctx.WGH
    local assertEq  = ctx.assertEq
    local Pricing   = ctx.Pricing
    local Tooltips  = ctx.Tooltips
    local Farming   = ctx.Farming
    local liveTs    = time()

    local LINK_FLOWER = "|cffffffff|Hitem:880001::::::::60:::::|h[Mountainspring Flower]|h|r"
    local LINK_JUNK   = "|cff9d9d9d|Hitem:880002::::::::60:::::|h[Cracked Fang]|h|r"
    local LINK_GREEN  = "|cff1eff00|Hitem:880003::::::::60:::::|h[Bracers of the Bear]|h|r"
    local LINK_BLUE   = "|cff0070dd|Hitem:880004::::::::60:::::|h[Shadowfang]|h|r"
    local LINK_BORDER = "|cffffffff|Hitem:880005::::::::60:::::|h[Heavy Hide]|h|r"
    local LINK_QUEST  = "|cffffffff|Hitem:880006::::::::60:::::|h[Goretusk Liver]|h|r"

    -- 1. Strict Self-Only Group/Raid/Dungeon Loot Chat Parsing
    local myGUID = "Player-1-000000AA"
    local partyGUID = "Player-1-000000BB"

    local id1, lnk1, qty1, push1 = Farming.ParseSelfLootMessage("You receive loot: " .. LINK_FLOWER .. ".", myGUID, myGUID, true)
    assertEq(id1, 880001, "Self single loot extracts itemID")
    assertEq(lnk1, LINK_FLOWER, "Self single loot preserves full itemLink")
    assertEq(qty1, 1, "Self single loot defaults to qty 1")
    assertEq(push1, false, "Direct corpse/roll loot is not marked pushed")

    local id2, _, qty2 = Farming.ParseSelfLootMessage("You receive loot: " .. LINK_FLOWER .. "x2.", myGUID, myGUID, true)
    assertEq(id2, 880001, "Self multi loot (with trailing period) extracts itemID")
    assertEq(qty2, 2, "Self multi loot (with trailing period) extracts exact per-click stack count x2")

    local id2Modern, _, qty2Modern = Farming.ParseSelfLootMessage("You receive loot: " .. LINK_FLOWER .. "x3", myGUID, myGUID, true)
    assertEq(id2Modern, 880001, "Self multi loot (modern 16001 no-period format) extracts itemID")
    assertEq(qty2Modern, 3, "Self multi loot (modern 16001 no-period format) extracts exact stack count x3")

    local id2Spaced, _, qty2Spaced = Farming.ParseSelfLootMessage("You receive loot: " .. LINK_FLOWER .. " x4.", myGUID, myGUID, true)
    assertEq(id2Spaced, 880001, "Self multi loot (spaced x4 format) extracts itemID")
    assertEq(qty2Spaced, 4, "Self multi loot (spaced x4 format) extracts exact stack count x4")

    -- Modern client 16001 |cnIQ<N>: named-color hyperlinks + GameObject herb/mining node GUIDs
    local LINK_ICECAP_16001 = "|cnIQ1:|Hitem:13467::::::::60:::::|h[Icecap]|h|r"
    local LINK_VINE_16001   = "|cnIQ2:|Hitem:880007::::::::60:::::|h[Stranglevine]|h|r"
    local herbNodeGUID      = "GameObject-0-1-530-176589-00001234"
    local idHerb1, lnkHerb1, qtyHerb1 = Farming.ParseSelfLootMessage("You receive loot: " .. LINK_ICECAP_16001 .. " x2", herbNodeGUID, myGUID, true)
    assertEq(idHerb1, 13467, "Modern 16001 |cnIQ1: herb gather extracts Icecap itemID even with GameObject GUID")
    assertEq(lnkHerb1, LINK_ICECAP_16001, "Modern 16001 |cnIQ1: herb gather preserves full named-color itemLink")
    assertEq(qtyHerb1, 2, "Modern 16001 |cnIQ1: herb gather extracts x2 quantity")
    local idHerb2, _, qtyHerb2 = Farming.ParseSelfLootMessage("You receive loot: " .. LINK_VINE_16001, herbNodeGUID, myGUID, true)
    assertEq(idHerb2, 880007, "Modern 16001 |cnIQ2: green herb gather extracts Stranglevine itemID")
    assertEq(qtyHerb2, 1, "Modern 16001 |cnIQ2: single herb gather defaults to qty 1")
    assertEq(Farming.ParseSelfLootMessage("TankGuy receives loot: " .. LINK_VINE_16001, partyGUID, myGUID, true), nil, "Party member |cnIQ2: loot is still rejected")

    local idWin, _, qtyWin = Farming.ParseSelfLootMessage("You receive loot: " .. LINK_BLUE .. ".", "", myGUID, false)
    assertEq(idWin, 880004, "Group loot Need/Greed win delivered directly to player is counted even with empty senderGUID")
    assertEq(qtyWin, 1, "Group loot Need/Greed win counts qty 1")

    local idPushOk, _, _, isPushOk = Farming.ParseSelfLootMessage("You receive item: " .. LINK_GREEN .. ".", myGUID, myGUID, true)
    assertEq(idPushOk, 880003, "Open-world pushed reward item is counted when town windows are closed")
    assertEq(isPushOk, true, "Pushed item sets isPushed flag")
    local idPushBlocked = Farming.ParseSelfLootMessage("You receive item: " .. LINK_GREEN .. ".", myGUID, myGUID, false)
    assertEq(idPushBlocked, nil, "Pushed item is suppressed when Mail/Merchant/Bank/AH/Trade window is open")

    -- Reject party/raid member loot, mismatched GUIDs, Need/Greed roll chatter, and crafting
    assertEq(Farming.ParseSelfLootMessage("TankGuy receives loot: " .. LINK_BLUE .. ".", partyGUID, myGUID, true), nil, "Party member loot line is rejected")
    assertEq(Farming.ParseSelfLootMessage("TankGuy receives loot: " .. LINK_BLUE .. "x3.", "", myGUID, true), nil, "Party member multi-loot line is rejected even without GUID")
    assertEq(Farming.ParseSelfLootMessage("You receive loot: " .. LINK_BLUE .. ".", partyGUID, myGUID, true), nil, "Mismatched senderGUID is strictly rejected")
    assertEq(Farming.ParseSelfLootMessage("You have selected Need for: " .. LINK_BLUE, myGUID, myGUID, true), nil, "Need selection chat line is ignored")
    assertEq(Farming.ParseSelfLootMessage("You won: " .. LINK_BLUE, myGUID, myGUID, true), nil, "Roll win announcement is ignored (waits for actual bag delivery)")
    assertEq(Farming.ParseSelfLootMessage("You create: " .. LINK_FLOWER .. ".", myGUID, myGUID, true), nil, "Profession crafting line is ignored")

    -- 2. Personal Coin & Party/Raid Split Money Parsing
    assertEq(Farming.ParseSelfMoneyMessage("You loot 1 Gold, 25 Silver, 40 Copper"), 12540, "Solo coin loot parses G/S/C")
    assertEq(Farming.ParseSelfMoneyMessage("Your share of the loot is 3 Silver, 15 Copper."), 315, "Party/raid split share parses personal coin")
    assertEq(Farming.ParseSelfMoneyMessage("Your share of the loot is 5 Silver, 20 Copper. (52 Copper deposited to guild bank)"), 520, "Guild bank bonus parenthetical is stripped before parsing coin")
    assertEq(Farming.ParseSelfMoneyMessage("TankGuy loots 10 Gold"), 0, "Non-personal money text returns 0")

    -- 3. Copper-Value Sound Tier Mapping (<1g Silent, 1-3g Green Coin, 3-10g Blue Jackpot, 10g+ Epic Toast)
    assertEq(Farming:GetSoundKitForCopper(0), nil, "0c plays no sound")
    assertEq(Farming:GetSoundKitForCopper(9999), nil, "99s 99c (< 1g) plays no sound")
    assertEq(Farming:GetSoundKitForCopper(10000), 120, "Exact 1g (10000c) plays Gold Coin Jingle (120)")
    assertEq(Farming:GetSoundKitForCopper(29999), 120, "2g 99s 99c (< 3g) plays Gold Coin Jingle (120)")
    assertEq(Farming:GetSoundKitForCopper(30000), 72548, "Exact 3g (30000c) plays 200% Bonus Jackpot Chime (72548)")
    assertEq(Farming:GetSoundKitForCopper(99999), 72548, "9g 99s 99c (< 10g) plays 200% Bonus Jackpot Chime (72548)")
    local sEpic, sEpicFallback = Farming:GetSoundKitForCopper(100000)
    assertEq(sEpic, 63971, "10g+ (100000c) plays Legendary Loot Toast (63971)")
    assertEq(sEpicFallback ~= nil, true, "10g+ sound kit defines a safe Classic fallback")

    -- Stub WGH.Compat.GetItemInfo & PlayerHasEnchanting cleanly for deterministic valuation tests
    local Compat = targetWGH.Compat
    local origGetItemInfo = Compat.GetItemInfo
    local origHasEnchanting = Compat.PlayerHasEnchanting

    local mockItems = {
        [880001] = { "Mountainspring Flower", LINK_FLOWER, 1, 20, 1, "Trade Goods", "Herb", 20, "", 134414, 200, 7, 9, 0 },
        [880002] = { "Cracked Fang",          LINK_JUNK,   0, 15, 1, "Miscellaneous", "Junk", 20, "", 134297, 420, 15, 0, 0 },
        [880003] = { "Bracers of the Bear",   LINK_GREEN,  2, 10, 5, "Armor", "Leather", 1, "INVTYPE_WRIST", 132606, 300, 4, 2, 2 },
        [880004] = { "Shadowfang",            LINK_BLUE,   3, 24, 19, "Weapon", "One-Handed Swords", 1, "INVTYPE_WEAPON", 135346, 5000, 2, 7, 2 },
        [880005] = { "Heavy Hide",            LINK_BORDER, 1, 30, 1, "Trade Goods", "Leather", 10, "", 134254, 1000, 7, 6, 0 },
        [880006] = { "Goretusk Liver",        LINK_QUEST,  1, 12, 1, "Quest", "Quest", 20, "", 134011, 0, 12, 0, 1 },
    }

    local hasEnchantingStub = true
    Compat.GetItemInfo = function(item)
        local id = targetWGH.Utils.GetItemIDFromLink(item)
        local row = id and mockItems[id]
        if row then
            return unpack(row)
        end
        return origGetItemInfo(item)
    end
    Compat.PlayerHasEnchanting = function()
        return hasEnchantingStub
    end

    local ok, err = pcall(function()
        -- Seed AH snapshots:
        --   880001 Mountainspring Flower: 15s (1500c) on AH vs 2s (200c) vendor -> AUCTION wins at 1500c gross
        --   880002 Cracked Fang (Gray): even if someone listed at 90s on AH, quality 0 -> VENDOR wins at 420c
        --   880003 Bracers of the Bear (iLvl 10 Green Armor): vendor 300c, AH 800c, DE = 1800c (Strange Dust 1000c, Lesser Magic 2000c) -> DISENCHANT wins at 1800c
        --   880004 Shadowfang: AH 500g (5000000c) -> AUCTION wins at 5000000c gross
        --   880005 Heavy Hide: vendor 10s (1000c), AH 10s 40c (1040c * 0.95 = 988c <= 1000c) -> VENDOR wins at 1000c
        local rdb = targetWGH.realmDB
        Pricing:RecordItemSnapshot(880001, { 1500 }, 25, liveTs, rdb, true, "VERIFIED")
        Pricing:RecordItemSnapshot(880002, { 9000 }, 1, liveTs, rdb, false, "VERIFIED")
        Pricing:RecordItemSnapshot(880003, { 800 }, 2, liveTs, rdb, false, "VERIFIED")
        Pricing:RecordItemSnapshot(880004, { 5000000 }, 1, liveTs, rdb, false, "VERIFIED")
        Pricing:RecordItemSnapshot(880005, { 1040 }, 12, liveTs, rdb, true, "VERIFIED")
        Pricing:RecordItemSnapshot(10940, { 1000 }, 80, liveTs, rdb, true, "VERIFIED") -- Strange Dust: 10s
        Pricing:RecordItemSnapshot(10938, { 2000 }, 40, liveTs, rdb, true, "VERIFIED") -- Lesser Magic Essence: 20s

        -- 4. Tooltips:EvaluateItemWorth Parity (Gross AH when AUCTION wins, 5%-cut threshold, Gray junk, DE)
        local wFlower, aFlower = Tooltips:EvaluateItemWorth(880001, LINK_FLOWER)
        assertEq(aFlower, "AUCTION", "Flower recommends AUCTION when net AH beats vendor")
        assertEq(wFlower, 1500, "Flower uses full gross AH price (15s) when AUCTION wins")

        local wJunk, aJunk = Tooltips:EvaluateItemWorth(880002, LINK_JUNK)
        assertEq(aJunk, "VENDOR", "Gray junk always recommends VENDOR regardless of AH listings")
        assertEq(wJunk, 420, "Gray junk uses exact vendor price")

        local wBorder, aBorder = Tooltips:EvaluateItemWorth(880005, LINK_BORDER)
        assertEq(aBorder, "VENDOR", "Item where 95% AH <= vendor recommends VENDOR (same 5%-cut threshold as tooltip)")
        assertEq(wBorder, 1000, "Vendor-recommended item uses vendor price")

        local wGreen, aGreen = Tooltips:EvaluateItemWorth(880003, LINK_GREEN)
        assertEq(aGreen, "DISENCHANT", "Enchanter character values low-AH green armor at DISENCHANT EV")
        assertEq(wGreen, 1800, "DISENCHANT recommendation uses expected disenchant value")

        local wQuest, aQuest = Tooltips:EvaluateItemWorth(880006, LINK_QUEST)
        assertEq(wQuest, 0, "Unsellable 0c quest item evaluates to 0 copper")
        assertEq(aQuest, nil, "Unsellable 0c quest item has nil sell action")

        -- 5. Per-Click Non-Merging 10-Item FIFO Feed + Play/Pause/Resume/Stop Lifecycle & Scoped Events
        local Events = targetWGH.Events
        local FarmUI = targetWGH:GetModule("FarmingOverlay")
        local wasOverlayShown = (FarmUI and FarmUI.IsShown and FarmUI:IsShown()) and true or false
        Farming:SetOverlayVisible(false)
        Farming:StartSession(liveTs)
        assertEq(Farming:GetSession().state, "RUNNING", "StartSession sets state to RUNNING")
        assertEq(Events:IsRegistered("CHAT_MSG_LOOT", Farming), true, "StartSession registers CHAT_MSG_LOOT")
        assertEq(Events:IsRegistered("UI_INFO_MESSAGE", Farming), true, "StartSession registers UI_INFO_MESSAGE")
        assertEq(Events:IsRegistered("TRADE_SHOW", Farming), true, "StartSession registers TRADE_SHOW")

        -- User example: Loot 2x Mountainspring Flower @ 15s -> row shows 30s; later loot 3x -> separate row shows 45s (never merged!)
        assertEq(Farming:RecordLootedItem(880001, LINK_FLOWER, 2, liveTs + 5), true, "Records first 2x flower loot click")
        assertEq(Farming:RecordLootedItem(880001, LINK_FLOWER, 3, liveTs + 12), true, "Records second 3x flower loot click")
        assertEq(Farming:RecordLootedItem(880002, LINK_JUNK, 1, liveTs + 18), true, "Records gray vendor junk click")
        assertEq(Farming:RecordLootedItem(880006, LINK_QUEST, 1, liveTs + 20), false, "Skips 0c unsellable quest item")

        local snap1 = Farming:GetSnapshot(liveTs + 20)
        assertEq(#snap1.feed, 3, "Three sellable clicks create 3 distinct FIFO entries (same item is NOT merged)")
        assertEq(snap1.feed[1].itemID, 880002, "Newest click (Cracked Fang) sits at FIFO index 1")
        assertEq(snap1.feed[1].totalCopper, 420, "Cracked Fang row shows 4s 20c")
        assertEq(snap1.feed[2].qty, 3, "Second flower click keeps its exact click qty x3")
        assertEq(snap1.feed[2].totalCopper, 4500, "Second flower click shows 45s (3 * 15s)")
        assertEq(snap1.feed[3].qty, 2, "First flower click keeps its exact click qty x2")
        assertEq(snap1.feed[3].totalCopper, 3000, "First flower click shows 30s (2 * 15s)")
        assertEq(snap1.itemCopper, 7920, "Session itemCopper sums 3000 + 4500 + 420 = 7920c")

        -- Pause freezes timer, unregisters combat/loot/trade listeners, and ignores loot during town/AFK break
        Farming:PauseSession(liveTs + 600) -- 10 minutes active
        assertEq(Farming:GetSession().state, "PAUSED", "PauseSession sets state to PAUSED")
        assertEq(Events:IsRegistered("CHAT_MSG_LOOT", Farming), false, "PauseSession unregisters CHAT_MSG_LOOT")
        assertEq(Events:IsRegistered("UI_INFO_MESSAGE", Farming), false, "PauseSession unregisters UI_INFO_MESSAGE")
        assertEq(Events:IsRegistered("PLAYER_ENTERING_WORLD", Farming), true, "PauseSession keeps PLAYER_ENTERING_WORLD registered")
        assertEq(Farming:RecordLootedItem(880001, LINK_FLOWER, 5, liveTs + 900), false, "Loot while PAUSED is ignored")
        Farming:RecordRawMoney(9999, liveTs + 900)
        assertEq(Farming:GetSnapshot(liveTs + 1500).elapsedSec, 600, "Elapsed timer stays frozen at 600s while PAUSED")

        -- Resume and farm 20 more minutes (total active = 1800s = 0.5 hr) + 500c raw coin
        Farming:ResumeSession(liveTs + 1500)
        assertEq(Farming:GetSession().state, "RUNNING", "ResumeSession restores RUNNING state")
        assertEq(Events:IsRegistered("CHAT_MSG_LOOT", Farming), true, "ResumeSession re-registers CHAT_MSG_LOOT")
        Farming:RecordRawMoney(500, liveTs + 1600)
        local snapHalfHr = Farming:GetSnapshot(liveTs + 2700)
        assertEq(snapHalfHr.elapsedSec, 1800, "Elapsed timer sums pre-pause 600s + post-resume 1200s = 1800s")
        assertEq(snapHalfHr.totalCopper, 8420, "Session total sums 7920c items + 500c coin = 8420c")
        assertEq(snapHalfHr.gphCopper, 16840, "Gold/Hr after 0.5h equals 2x session total (16840c/hr)")

        -- Push 8 more clicks (11 total sellable clicks) -> oldest click (2x flower = 3000c) drops off tail at cap 10
        for clickIdx = 1, 8 do
            Farming:RecordLootedItem(880005, LINK_BORDER, 1, liveTs + 2700 + clickIdx)
        end
        local snapCap = Farming:GetSnapshot(liveTs + 2720)
        assertEq(#snapCap.feed, 10, "FIFO feed caps strictly at 10 entries")
        assertEq(snapCap.lootClicks, 11, "Total loot click counter continues incrementing past 10")
        assertEq(snapCap.feed[10].qty, 3, "11th click evicts 1st click (x2), leaving 2nd click (x3) at FIFO tail index 10")

        -- Stop freezes final summary on screen and unregisters all session listeners
        Farming:StopSession(liveTs + 2720)
        assertEq(Farming:GetSession().state, "STOPPED", "StopSession sets state to STOPPED when session has data")
        assertEq(Events:IsRegistered("CHAT_MSG_LOOT", Farming), false, "StopSession unregisters CHAT_MSG_LOOT")
        assertEq(Events:IsRegistered("TRADE_SHOW", Farming), false, "StopSession unregisters TRADE_SHOW")
        assertEq(Farming:RecordLootedItem(880001, LINK_FLOWER, 1, liveTs + 3000), false, "Loot while STOPPED is ignored")
        assertEq(Farming:GetSnapshot(liveTs + 5000).elapsedSec, 1820, "STOPPED session freezes final elapsed time")

        -- 6. Bidirectional TradeFrame Reconciliation (Slots 1..6 Only; Slot 7 Enchant/Lockbox Ignored!)
        Farming:StartSession(liveTs + 6000)
        Farming:RecordLootedItem(880001, LINK_FLOWER, 3, liveTs + 6005) -- 4500c
        Farming:RecordLootedItem(880004, LINK_BLUE, 1, liveTs + 6010)   -- 5000000c (Best Drop)
        assertEq(Farming:GetSnapshot(liveTs + 6010).bestDrop.itemID, 880004, "Shadowfang is initial Best Drop")

        -- Trade A: Give away 2 of our 3 flowers (slot 1), receive 1 green bracer (slot 2) + 500c net coin;
        -- also place Shadowfang in slot 7 ("Will Not Be Traded") on both sides to prove slot 7 is ignored!
        local tradeApplied = Farming:ApplyCompletedTrade(
            {
                [1] = { itemID = 880001, itemLink = LINK_FLOWER, qty = 2 },
                [7] = { itemID = 880004, itemLink = LINK_BLUE,   qty = 1 },
            },
            {
                [2] = { itemID = 880003, itemLink = LINK_GREEN,  qty = 1 },
                [7] = { itemID = 880004, itemLink = LINK_BLUE,   qty = 1 },
            },
            100,
            600,
            liveTs + 6030
        )
        assertEq(tradeApplied, true, "ApplyCompletedTrade commits while RUNNING")
        local snapTradeA = Farming:GetSnapshot(liveTs + 6030)
        assertEq(#snapTradeA.feed, 3, "Partial stack trade keeps flower row in feed and prepends received green bracer")
        assertEq(snapTradeA.feed[1].itemID, 880003, "Traded-in green bracer pushed to top of FIFO feed")
        assertEq(snapTradeA.feed[1].totalCopper, 1800, "Traded-in green bracer valued at 1800c DE worth")
        assertEq(snapTradeA.feed[3].itemID, 880001, "Remaining flower stack stays in its FIFO slot")
        assertEq(snapTradeA.feed[3].qty, 1, "Flower row decremented in place from x3 to x1 after trading 2 away")
        assertEq(snapTradeA.feed[3].totalCopper, 1500, "Flower row worth updated in place from 45s to 15s")
        assertEq(snapTradeA.rawCopper, 500, "Net trade money (+600c - 100c = +500c) added to rawCopper")
        assertEq(snapTradeA.itemCopper, 5000000 + 1500 + 1800, "Slot 7 enchant/lockbox items were completely ignored")

        -- Trade B: Trade away Shadowfang (full stack) to a party mate after /roll -> removed from feed, deducted, Best Drop updated
        Farming:ApplyCompletedTrade(
            { [1] = { itemID = 880004, itemLink = LINK_BLUE, qty = 1 } },
            {},
            0,
            0,
            liveTs + 6045
        )
        local snapTradeB = Farming:GetSnapshot(liveTs + 6045)
        assertEq(#snapTradeB.feed, 2, "Trading away full stack removes Shadowfang row from FIFO feed")
        assertEq(snapTradeB.itemCopper, 3300, "Shadowfang worth (500g) is deducted cleanly from session itemCopper")
        assertEq(snapTradeB.bestDrop and snapTradeB.bestDrop.itemID, 880003, "Best Drop recomputes to 1800c green bracer after Shadowfang is traded away")

        -- 7. Combined-Click Value Sound Accumulation + Strictly Silent Trades & Raw Coin
        local origAfter = Compat.After
        local origSoundEnabled = Farming:IsSoundEnabled()
        Compat.After = function() end -- Hold 0.15s burst window open deterministically without playing audio
        Farming:SetSoundEnabled(true)
        Farming:SetOverlayVisible(true)
        Farming:StartSession(liveTs + 7000)

        -- Two sub-1g loot lines in the same auto-loot click (4x15s = 60s + 3x15s = 45s) combine to 1g 05s (10500c)!
        Farming:RecordLootedItem(880001, LINK_FLOWER, 4, liveTs + 7001)
        assertEq(Farming:GetPendingSoundCopper(), 6000, "First sub-1g item in click stages 60s (6000c)")
        Farming:RecordLootedItem(880001, LINK_FLOWER, 3, liveTs + 7001)
        assertEq(Farming:GetPendingSoundCopper(), 10500, "Second item in same click combines total click worth to 1g 05s (10500c)")
        assertEq(Farming:GetSoundKitForCopper(Farming:GetPendingSoundCopper()), 120, "Combined 1g 05s click crosses into 1g-3g Coin Jingle tier")

        -- Reset burst via StartSession and verify raw coin + 500g player trades stay 100% silent (0 pendingSoundCopper)
        Farming:StartSession(liveTs + 7010)
        Farming:RecordRawMoney(250000, liveTs + 7011) -- 25g raw coin
        assertEq(Farming:GetPendingSoundCopper(), 0, "25g raw coin loot stays strictly silent")
        Farming:ApplyCompletedTrade(
            {},
            { [1] = { itemID = 880004, itemLink = LINK_BLUE, qty = 1 } }, -- 500g Shadowfang traded in
            0,
            500000, -- +50g traded coin
            liveTs + 7012
        )
        assertEq(Farming:GetPendingSoundCopper(), 0, "500g traded item + 50g traded coin stay strictly silent")

        Farming:StopSession(liveTs + 7020)
        Farming:SetSoundEnabled(origSoundEnabled)
        Farming:SetOverlayVisible(wasOverlayShown)
        Compat.After = origAfter
    end)

    Compat.GetItemInfo = origGetItemInfo
    Compat.PlayerHasEnchanting = origHasEnchanting
    assertEq(ok, true, "Farming valuation & trade reconciliation block ran cleanly: " .. tostring(err))
end)
