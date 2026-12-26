local _, ns = ...
local WGH = ns.WGH

local Database = {}
WGH.Database = Database

local SCHEMA_VERSION = 20

local DEFAULT_SETTINGS = {
    useExternalPrices = true,
    historyRetentionDays = 30,
    legacyBarteringMode = "AUTO",  -- "AUTO" (detects Forever Legacy Tree Bartering 0/1/2) or 0 | 1 | 2
    legacyMasterChefMode = "AUTO", -- "AUTO" (detects Forever Legacy Tree Master Chef 0..5) or 0..5
    modules = {
        Pricing = true,
        ExternalPrices = true,
        Tooltips = true,
        Arbitrage = true,
        AuctionHouse = true,
        Crafting = true,
        CraftingQueue = true,
        SkillUpPlanner = true,
        Professions = true,
        ShoppingPopout = true,
        Inventory = true,
        Warehouse = true,
        Ledger = true,
        PriceSync = true,
        FarmingHistory = true,
        Dashboard = true,
        GoblinHub = true,
        AHSellAdvisor = true,
        MinimapButton = true,
        Merchant = true,
        Farming = true,
        FarmingOverlay = true,
        VersionCheck = true,
        MarketCatalog = true,
        MarketCatalogView = true,
        BagCleanup = true,
        BagCleanupOverlay = true,
    },
    hub = {
        lastTab = "OVERVIEW",         -- "OVERVIEW" | "CATALOG" | "WAREHOUSE" | "SHOPPING" | "FARMING"
    },
    goblinNetwork = {
        enabled = true,               -- opt-out: Guild & Party price sync active by default
        syncGuild = true,
        syncParty = true,
        shareFactionAH = true,        -- stream all Faction Full & Quick AH scan items in background
        shareNeutralAH = true,        -- stream all Neutral AH scan items in background
        shareQuickMats = true,
    },
    sellAdvisor = {
        enabled = true,               -- opt-out: zero-taint Sell-tab profit & break-even card
    },
    bagCleanup = {
        enabled = true,               -- opt-out: highlight <= 10 lowest-value slots when normal bags hit 0 free slots
        maxStackCopper = 10000,       -- default 1g upper barrier per stack (0 = No Limit)
        includeUncommon = false,      -- exclude Green (Uncommon) items by default for maximum safety
    },
    farming = {
        soundEnabled = true,
        point = nil,
        relPoint = nil,
        x = nil,
        y = nil,
    },
    minimap = {
        show = true,
        hide = false,
        angle = 220,
        minimapPos = 220,
    },
    merchant = {
        showHelper = true,            -- show 1-click queued reagents & NPC -> AH flip card at vendors
    },
    deals = {
        categoryFilter = "ALL",       -- "ALL" | "TRADE_GOODS" | "MATS_CONSUMES" | "RECIPES"
        manualLoad = false,           -- when true, waits for centered 'Scan & Filter Deals' click once per AH visit
    },
    crafting = {
        stockAllAlts = true,          -- Shopping List defaults to All Alts (bags + bank, excluding active AH)
    },
    professions = {
        closeWithBlizzardFrame = true, -- close Goblin Helper Professions panel when Blizzard Professions closes
    },
    tooltips = {
        showMinBuyout = true,
        showMarketValue = true,
        showNeutralAH = true,
        showVendorPrice = true,
        showDisenchantValue = true,
        showSellAdvice = true,
        showAltInventory = true,
        showPersonalSaleRate = true,
        showDayOfWeekHint = false,
        showStackPrices = true,
    },
}

local function ApplyDefaults(target, defaults)
    for k, v in pairs(defaults) do
        if type(v) == "table" then
            if type(target[k]) ~= "table" then
                target[k] = {}
            end
            ApplyDefaults(target[k], v)
        elseif target[k] == nil then
            target[k] = v
        end
    end
end

function Database:Init()
    if type(WowGoblinHelperDB) ~= "table" then
        WowGoblinHelperDB = {}
    end

    local db = WowGoblinHelperDB
    local prevVersion = db.schemaVersion or 1
    db.settings = db.settings or {}
    ApplyDefaults(db.settings, DEFAULT_SETTINGS)

    db.realms = db.realms or {}
    local realmKey = WGH.Compat.GetRealmFactionKey()
    if type(db.realms[realmKey]) ~= "table" then
        db.realms[realmKey] = {
            prices = {},
            lastFullScan = 0,
            inventory = {},
            ledger = {},
            recipesBySpell = {},
            craftingQueue = {},
        }
    end
    local rdb = db.realms[realmKey]
    rdb.prices = rdb.prices or {}
    rdb.recipesBySpell = rdb.recipesBySpell or {}
    rdb.craftingQueue = rdb.craftingQueue or {}
    rdb.pendingShoppingBought = rdb.pendingShoppingBought or {}
    rdb.characters = rdb.characters or {}
    rdb.inventory = rdb.inventory or {}
    rdb.ledger = rdb.ledger or {}
    rdb.ledger.chars = rdb.ledger.chars or {}
    rdb.ledger.netWorth = rdb.ledger.netWorth or {}
    rdb.ledger.altTransfers = rdb.ledger.altTransfers or {}
    rdb.farmingHistory = type(rdb.farmingHistory) == "table" and rdb.farmingHistory or {}
    if db.settings.modules then
        db.settings.modules.PendingSales = nil
    end
    for _, realmData in pairs(db.realms) do
        if type(realmData) == "table" then
            realmData.pendingSales = nil
        end
    end

    -- Schema v14 migration: purge obsolete 27k-row `listings` tables & unused Replicate fields
    if prevVersion < 14 then
        db.settings.arbitrage = nil
        local function purgeLegacyListings(dataTbl)
            if type(dataTbl) == "table" then
                dataTbl.listings = nil
                dataTbl.lastReplicateScan = nil
                dataTbl.lastFullScanCount = nil
            end
        end
        for _, realmData in pairs(db.realms) do
            purgeLegacyListings(realmData)
        end
        if type(db.neutralRealms) == "table" then
            for _, nData in pairs(db.neutralRealms) do
                purgeLegacyListings(nData)
            end
        end
    end

    -- Schema v15 migration: deduplicate recipes into `recipesBySpell` & strip transient session keys from `prices`
    if prevVersion < 15 then
        local function scrubTransientPriceKeys(pricesTbl)
            if type(pricesTbl) ~= "table" then
                return
            end
            for _, entry in pairs(pricesTbl) do
                if type(entry) == "table" then
                    entry.browseKey = nil
                    entry.baseKey = nil
                    entry.suffixes = nil
                    entry.suffixKeys = nil
                    entry.suffixVerified = nil
                    entry.lastBrowseMin = nil
                    entry.lastBrowseQty = nil
                    entry.unverifiableScanAt = nil
                    entry.verifyFailedAt = nil
                end
            end
        end
        for _, realmData in pairs(db.realms) do
            if type(realmData) == "table" then
                scrubTransientPriceKeys(realmData.prices)
                if type(realmData.recipes) == "table" then
                    realmData.recipesBySpell = realmData.recipesBySpell or {}
                    for outID, r in pairs(realmData.recipes) do
                        if type(r) == "table" then
                            local sid = r.recipeID or (type(outID) == "number" and (1000000 + outID)) or nil
                            if sid and not realmData.recipesBySpell[sid] then
                                realmData.recipesBySpell[sid] = r
                            end
                        end
                    end
                    realmData.recipes = nil
                end
            end
        end
        if type(db.neutralRealms) == "table" then
            for _, nData in pairs(db.neutralRealms) do
                if type(nData) == "table" then
                    scrubTransientPriceKeys(nData.prices)
                end
            end
        end
    end

    -- Schema v16/v17 migration: idempotently backfill historical alt-to-alt mail gold bridges in `ledger.altTransfers`
    -- (heals pre-rewrite All-Chars Net Worth V-dips without touching per-character series!)
    if prevVersion < 17 then
        local function sumLedgerEvents(charDB, t1, t2, typeA, typeB)
            local hist = charDB and charDB.history
            if type(hist) ~= "table" then
                return 0
            end
            local s = 0
            for _, ev in ipairs(hist) do
                local ts = ev and ev.ts
                if ts and ts >= t1 and ts <= t2 and (ev.type == typeA or ev.type == typeB) then
                    s = s + (ev.copper or 0)
                end
            end
            return s
        end

        local function hasExistingTransferNear(transfers, srcKey, sendTs)
            for _, tr in ipairs(transfers) do
                if tr.srcKey == srcKey and tr.sendTs and math.abs(tr.sendTs - sendTs) <= 5 then
                    return true
                end
            end
            return false
        end

        local function backfillRealmAltTransfers(realmData)
            local ledger = type(realmData) == "table" and realmData.ledger or nil
            local nw = ledger and ledger.netWorth
            if type(nw) ~= "table" then
                return
            end
            ledger.altTransfers = ledger.altTransfers or {}
            local chars = ledger.chars or {}
            local usedRecvStep = {}

            for srcKey, srcSeries in pairs(nw) do
                if type(srcSeries) == "table" and #srcSeries >= 2 then
                    local srcCharDB = chars[srcKey]
                    for i = 2, #srcSeries do
                        local prevA = srcSeries[i - 1]
                        local curA = srcSeries[i]
                        local sendTs = curA and curA.ts
                        local rawDrop = (prevA and prevA.gold or 0) - (curA and curA.gold or 0)
                        if sendTs and rawDrop >= 10000 and not hasExistingTransferNear(ledger.altTransfers, srcKey, sendTs) then
                            local spentAtVendorOrAH = sumLedgerEvents(srcCharDB, sendTs - 20, sendTs + 20, "BUY", "VENDOR_BUY")
                            local unexplainedDrop = rawDrop - spentAtVendorOrAH
                            if unexplainedDrop >= 10000 then
                                local bestDstKey, bestRecvTs, bestCopper, bestStepId, bestTimeGap = nil, nil, nil, nil, math.huge
                                for dstKey, dstSeries in pairs(nw) do
                                    if dstKey ~= srcKey and type(dstSeries) == "table" and #dstSeries >= 2 then
                                        local dstCharDB = chars[dstKey]
                                        for j = 2, #dstSeries do
                                            local stepId = tostring(dstKey) .. ":" .. j
                                            local curB = dstSeries[j]
                                            local prevB = dstSeries[j - 1]
                                            local recvTs = curB and curB.ts
                                            if not usedRecvStep[stepId] and recvTs and recvTs > sendTs and (recvTs - sendTs) <= 43200 then
                                                local stepGain = (curB.gold or 0) - (prevB and prevB.gold or 0)
                                                if stepGain > 0 then
                                                    local diffDirect = unexplainedDrop - stepGain
                                                    local exactSaleMatch = sumLedgerEvents(dstCharDB, recvTs - 120, recvTs + 5, "SALE", "VENDOR_SELL")
                                                    local matchesDirect = (diffDirect >= 0 and diffDirect <= 1000) and (exactSaleMatch ~= stepGain)
                                                    local netAfterSales = stepGain - exactSaleMatch
                                                    local diffAfterSales = unexplainedDrop - netAfterSales
                                                    local matchesCombined = (exactSaleMatch > 0) and (netAfterSales >= 10000) and (diffAfterSales >= 0 and diffAfterSales <= 1000)

                                                    if matchesDirect or matchesCombined then
                                                        local gap = recvTs - sendTs
                                                        if gap < bestTimeGap then
                                                            bestTimeGap = gap
                                                            bestDstKey = dstKey
                                                            bestRecvTs = recvTs
                                                            bestCopper = matchesDirect and stepGain or netAfterSales
                                                            bestStepId = stepId
                                                        end
                                                    end
                                                end
                                            end
                                        end
                                    end
                                end
                                if bestDstKey and bestRecvTs and bestCopper and bestStepId then
                                    usedRecvStep[bestStepId] = true
                                    ledger.altTransfers[#ledger.altTransfers + 1] = {
                                        srcKey = srcKey,
                                        destKey = bestDstKey,
                                        copper = bestCopper,
                                        sendTs = sendTs,
                                        recvTs = bestRecvTs,
                                    }
                                end
                            end
                        end
                    end
                end
            end
        end

        for _, realmData in pairs(db.realms) do
            backfillRealmAltTransfers(realmData)
        end
    end

    -- Schema v18 migration: import any remaining unambiguous `charNames` entries into `characters` and retire `charNames`
    if prevVersion < 18 then
        for _, realmData in pairs(db.realms) do
            if type(realmData) == "table" and type(realmData.charNames) == "table" then
                realmData.characters = realmData.characters or {}
                local bestNameByKey = {}
                for rawAlias, cKey in pairs(realmData.charNames) do
                    if type(rawAlias) == "string" and type(cKey) == "string" and cKey ~= "" and not realmData.characters[cKey] then
                        local noRealm = rawAlias:match("^([^%-]+)") or rawAlias
                        noRealm = string.lower(noRealm:match("^%s*(.-)%s*$") or "")
                        if noRealm ~= "" and noRealm ~= "unknown" then
                            local prev = bestNameByKey[cKey]
                            if not prev or #noRealm > #prev then
                                bestNameByKey[cKey] = noRealm
                            end
                        end
                    end
                end
                for cKey, fullLower in pairs(bestNameByKey) do
                    local firstLower = fullLower:match("^(%S+)") or fullLower
                    realmData.characters[cKey] = {
                        fullName = fullLower,
                        firstName = firstLower,
                        fullLower = fullLower,
                        firstLower = firstLower,
                        lastSeen = 0,
                    }
                end
                realmData.charNames = nil
            end
        end
    end

    -- Schema v19 migration: purge retired WGH: Selling & Groups settings/tables
    if prevVersion < 19 then
        if type(db.settings) == "table" then
            db.settings.ah = nil
            if type(db.settings.modules) == "table" then
                db.settings.modules.Groups = nil
            end
        end
        for _, realmData in pairs(db.realms) do
            if type(realmData) == "table" then
                realmData.groups = nil
                realmData.itemOverrides = nil
            end
        end
    end

    if type(db.detectedBarteringRank) ~= "number" or db.detectedBarteringRank < 0 or db.detectedBarteringRank > 2 then
        db.detectedBarteringRank = 0
    end
    if type(db.detectedMasterChefRank) ~= "number" or db.detectedMasterChefRank < 0 or db.detectedMasterChefRank > 5 then
        db.detectedMasterChefRank = 0
    end
    db.detectedMasterChefByChar = type(db.detectedMasterChefByChar) == "table" and db.detectedMasterChefByChar or {}
    db.itemNames = type(db.itemNames) == "table" and db.itemNames or {}
    db.protectedItems = type(db.protectedItems) == "table" and db.protectedItems or {}
    if type(db.latestKnownVersion) ~= "string" then
        db.latestKnownVersion = nil
    end
    db.schemaVersion = SCHEMA_VERSION

    db.neutralRealms = db.neutralRealms or {}
    local realmOnlyKey = WGH.Compat.GetRealmOnlyKey()
    if type(db.neutralRealms[realmOnlyKey]) ~= "table" then
        db.neutralRealms[realmOnlyKey] = {
            prices = {},
            lastFullScan = 0,
            lastQuickScan = 0,
        }
    end
    local ndb = db.neutralRealms[realmOnlyKey]
    ndb.prices = ndb.prices or {}
    ndb.lastQuickScan = ndb.lastQuickScan or 0
    rdb.lastQuickScan = rdb.lastQuickScan or 0

    -- Once-per-calendar-day (or immediately on Schema v20 upgrade) deep price compaction & >30d daily history pruning
    local todayKey = WGH.Utils.GetDayKey()
    local forceSchema20Compact = (prevVersion < 20)
    if forceSchema20Compact or db.lastPruneDayKey ~= todayKey then
        db.lastPruneDayKey = todayKey
        local retentionDays = (db.settings and db.settings.historyRetentionDays) or 30
        local nowTs = time()
        for _, realmData in pairs(db.realms) do
            if type(realmData) == "table" then
                self:CompactPriceTables(realmData.prices, todayKey, retentionDays, nowTs)
            end
        end
        for _, nData in pairs(db.neutralRealms) do
            if type(nData) == "table" then
                self:CompactPriceTables(nData.prices, todayKey, retentionDays, nowTs)
            end
        end
    end

    WGH.db = db
    WGH.realmDB = rdb
    WGH.neutralDB = ndb
    WGH.realmKey = realmKey
end

-- Prunes expired items, trims daily[dayKey] points older than retentionDays, strips >24h transient verification scratch fields,
-- and purges empty orphan price records so SavedVariables remain fast across months of daily scans.
function Database:CompactPriceTables(pricesTbl, todayKey, retentionDays, nowTs)
    if type(pricesTbl) ~= "table" then
        return 0, 0
    end
    nowTs = nowTs or time()
    todayKey = todayKey or WGH.Utils.GetDayKey(nowTs)
    retentionDays = (type(retentionDays) == "number" and retentionDays > 0) and retentionDays or 30

    local cutoffTs = nowTs - (retentionDays * 86400)
    local cutoffDay = todayKey - retentionDays
    local scratchCutoffTs = nowTs - 86400
    local removedItems = 0
    local prunedDays = 0

    for itemID, entry in pairs(pricesTbl) do
        if type(entry) ~= "table" or ((entry.lastSeen or 0) > 0 and entry.lastSeen < cutoffTs) then
            pricesTbl[itemID] = nil
            removedItems = removedItems + 1
        else
            if (entry.lastSeen or 0) < scratchCutoffTs then
                entry.basePrice = nil
                entry.baseVerified = nil
                entry.dailyUnverified = nil
            end

            local hasDaily = false
            if type(entry.daily) == "table" then
                for dk, val in pairs(entry.daily) do
                    if type(dk) ~= "number" or dk < cutoffDay or type(val) ~= "number" or val <= 0 then
                        entry.daily[dk] = nil
                        prunedDays = prunedDays + 1
                    else
                        hasDaily = true
                    end
                end
            end

            local hasMin = (type(entry.minBuyout) == "number" and entry.minBuyout > 0)
            local hasMkt = (type(entry.marketValue) == "number" and entry.marketValue > 0)
            if not hasMin and not hasMkt and not hasDaily then
                pricesTbl[itemID] = nil
                removedItems = removedItems + 1
            end
        end
    end

    return removedItems, prunedDays
end

function Database:GetRealmDB()
    return WGH.realmDB
end

function Database:GetNeutralDB()
    return WGH.neutralDB
end

function Database:GetSettings()
    return WGH.db and WGH.db.settings
end
