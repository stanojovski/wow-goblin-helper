local _, ns = ...
local WGH = ns.WGH

local Farming = WGH:RegisterModule("Farming", {})

local MAX_FEED_ITEMS = 10
local OFFLINE_AUTOPAUSE_SEC = 7200 -- auto-pause if character was logged out > 2h while RUNNING
local MIN_GPH_DIVISOR_SEC = 10     -- stabilize first 10s so second-1 drops don't flash millions/hr
local MAX_TRADABLE_SLOTS = 6       -- slots 1..6 only (slot 7 is "Will Not Be Traded" enchant/lockbox!)

local uiCallback = nil
local overlayVisible = false
local pendingUncached = {}         -- array of { charKey, itemID, itemLink, qty, ts, silentSound }
local pendingSoundCopper = 0
local soundTimerArmed = false

-- Staged live TradeFrame state (preserved across TRADE_CLOSED so ERR_TRADE_COMPLETE commits reliably)
local stagedTrade = {
    active = false,
    closedAt = 0,
    playerMoney = 0,
    targetMoney = 0,
    playerItems = {},
    targetItems = {},
}

--------------------------------------------------------------------------------
-- LOCALIZED GLOBAL FORMAT PATTERN COMPILERS (SELF-ONLY LOOT & PERSONAL COIN)
--------------------------------------------------------------------------------
local compiledLootPatterns = nil
local compiledMoneyPatterns = nil

local function CompileGlobalAnchored(fmt, fallbackFmt)
    local src = (type(fmt) == "string" and fmt ~= "") and fmt or fallbackFmt
    if not src then
        return nil
    end
    -- Strip optional trailing period and normalize optional space before stack suffix ("x%d" vs " x%d")
    src = src:gsub("%.%s*$", "")
    local pat = src:gsub("([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1")
    pat = pat:gsub("%%%%%d*%$?s%s*x%%%%%d*%$?d", "(.+)%%s*x(%%d+)")
    pat = pat:gsub("%%%%%d*%$?s", "(.+)")
    pat = pat:gsub("%%%%%d*%$?d", "(%%d+)")
    return "^" .. pat .. "%.?$"
end

local function CompileSubAmount(fmt, fallbackWord)
    if type(fmt) == "string" and fmt ~= "" then
        local pat = fmt:gsub("([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1")
        pat = pat:gsub("%%%%%d*%$?d", "(%%d+)")
        return pat
    end
    return "(%d+)%s+" .. fallbackWord
end

local function EnsureLootPatterns()
    if compiledLootPatterns then
        return compiledLootPatterns
    end
    compiledLootPatterns = {
        lootMulti   = CompileGlobalAnchored(LOOT_ITEM_SELF_MULTIPLE, "You receive loot: %sx%d."),
        lootSingle  = CompileGlobalAnchored(LOOT_ITEM_SELF, "You receive loot: %s."),
        pushMulti   = CompileGlobalAnchored(LOOT_ITEM_PUSHED_SELF_MULTIPLE, "You receive item: %sx%d."),
        pushSingle  = CompileGlobalAnchored(LOOT_ITEM_PUSHED_SELF, "You receive item: %s."),
    }
    return compiledLootPatterns
end

local function EnsureMoneyPatterns()
    if compiledMoneyPatterns then
        return compiledMoneyPatterns
    end
    compiledMoneyPatterns = {
        solo   = CompileGlobalAnchored(YOU_LOOT_MONEY, "You loot %s"),
        split  = CompileGlobalAnchored(LOOT_MONEY_SPLIT, "Your share of the loot is %s."),
        gold   = CompileSubAmount(GOLD_AMOUNT, "Gold"),
        silver = CompileSubAmount(SILVER_AMOUNT, "Silver"),
        copper = CompileSubAmount(COPPER_AMOUNT, "Copper"),
    }
    return compiledMoneyPatterns
end

local function IsTownTransferWindowOpen()
    if MailFrame and MailFrame.IsShown and MailFrame:IsShown() then return true end
    if MerchantFrame and MerchantFrame.IsShown and MerchantFrame:IsShown() then return true end
    if BankFrame and BankFrame.IsShown and BankFrame:IsShown() then return true end
    if AuctionHouseFrame and AuctionHouseFrame.IsShown and AuctionHouseFrame:IsShown() then return true end
    if TradeFrame and TradeFrame.IsShown and TradeFrame:IsShown() then return true end
    if GuildBankFrame and GuildBankFrame.IsShown and GuildBankFrame:IsShown() then return true end
    return false
end

-- Strict two-layer self-only loot parser:
--   1. Rejects any message whose `senderGUID` (when present) differs from `myGUID` (drops all party/raid member events).
--   2. Matches ONLY anchored `LOOT_ITEM_SELF[_MULTIPLE]` (or `LOOT_ITEM_PUSHED_SELF[_MULTIPLE]` when allowPushed is true),
--      rejecting party `LOOT_ITEM` ("%s receives loot:"), `LOOT_ROLL_*` ("You won:", "Need", "Greed"), and `LOOT_ITEM_CREATED_SELF`.
-- Returns: itemID, itemLink, qty, isPushed
function Farming.ParseSelfLootMessage(text, senderGUID, myGUID, allowPushed)
    local isSecFn = (WGH.Compat and WGH.Compat.IsSecretValue) or issecretvalue
    if (isSecFn and isSecFn(text)) or type(text) ~= "string" or text == "" then
        return nil
    end
    if not (isSecFn and isSecFn(senderGUID)) and type(senderGUID) == "string"
        and not (isSecFn and isSecFn(myGUID)) and type(myGUID) == "string"
        and senderGUID:find("^Player%-") and myGUID:find("^Player%-")
        and senderGUID ~= myGUID then
        return nil
    end

    local pats = EnsureLootPatterns()
    local payload, qtyStr, isPushed = nil, nil, false

    if pats.lootMulti then
        payload, qtyStr = text:match(pats.lootMulti)
    end
    if not payload and pats.lootSingle then
        payload = text:match(pats.lootSingle)
    end
    if not payload and allowPushed then
        if pats.pushMulti then
            payload, qtyStr = text:match(pats.pushMulti)
            if payload then isPushed = true end
        end
        if not payload and pats.pushSingle then
            payload = text:match(pats.pushSingle)
            if payload then isPushed = true end
        end
    end

    if not payload or payload == "" then
        return nil
    end

    -- Payload must start directly with an item hyperlink (supports classic |cffHEX, modern 16001 |cnIQ1: named colors, and bare |Hitem:)
    local trimmed = payload:match("^%s*(.-)%s*$")
    if not trimmed:find("^|c[^|]+|Hitem:%d+") and not trimmed:find("^|Hitem:%d+") then
        return nil
    end
    local link = trimmed:match("(|c[^|]+|Hitem:[^|]+|h%[[^%]]+%]|h|r)") or trimmed:match("(|Hitem:[^|]+|h%[[^%]]+%]|h)")
    if not link then
        return nil
    end
    local itemID = WGH.Utils.GetItemIDFromLink(link)
    if not itemID then
        return nil
    end
    local qty = (qtyStr and tonumber(qtyStr)) or 1
    if qty < 1 then qty = 1 end
    return itemID, link, qty, isPushed
end

-- Parses personal coin looted (solo or personal party/raid split), stripping any parenthetical guild-bank bonus text first
function Farming.ParseSelfMoneyMessage(text)
    local isSec = (WGH.Compat and WGH.Compat.IsSecretValue and WGH.Compat.IsSecretValue(text))
        or (issecretvalue and issecretvalue(text))
    if isSec or type(text) ~= "string" or text == "" then
        return 0
    end
    local clean = text:gsub("%b()", ""):match("^%s*(.-)%s*$") or ""
    if clean == "" then
        return 0
    end
    local pats = EnsureMoneyPatterns()
    local moneyPart = (pats.solo and clean:match(pats.solo))
        or (pats.split and clean:match(pats.split))
        or nil
    if not moneyPart then
        return 0
    end

    local g = tonumber(moneyPart:match(pats.gold)) or tonumber(moneyPart:match("(%d+)%s*|T[^|]*GoldIcon[^|]*|t")) or 0
    local s = tonumber(moneyPart:match(pats.silver)) or tonumber(moneyPart:match("(%d+)%s*|T[^|]*SilverIcon[^|]*|t")) or 0
    local c = tonumber(moneyPart:match(pats.copper)) or tonumber(moneyPart:match("(%d+)%s*|T[^|]*CopperIcon[^|]*|t")) or 0
    return (g * 10000) + (s * 100) + c
end

--------------------------------------------------------------------------------
-- SESSION STORAGE & LIFECYCLE (IDLE / RUNNING / PAUSED / STOPPED)
--------------------------------------------------------------------------------
local function NewEmptySession()
    return {
        state = "IDLE",
        accumulatedSec = 0,
        startedAt = nil,
        lastActivityAt = nil,
        itemCopper = 0,
        rawCopper = 0,
        lootClicks = 0,
        bestDrop = nil,
        feed = {},
    }
end

function Farming:GetSession(charKey)
    local realmDB = WGH.Database:GetRealmDB()
    if not realmDB then
        return NewEmptySession()
    end
    realmDB.farmingSessions = realmDB.farmingSessions or {}
    charKey = charKey or WGH.Compat.GetCharacterKey() or "default"
    local sess = realmDB.farmingSessions[charKey]
    if type(sess) ~= "table" then
        sess = NewEmptySession()
        realmDB.farmingSessions[charKey] = sess
    else
        sess.state = sess.state or "IDLE"
        sess.accumulatedSec = sess.accumulatedSec or 0
        sess.itemCopper = sess.itemCopper or 0
        sess.rawCopper = sess.rawCopper or 0
        sess.lootClicks = sess.lootClicks or 0
        sess.feed = sess.feed or {}
    end
    return sess
end

function Farming:SetUICallback(fn)
    uiCallback = fn
end

function Farming:SetOverlayVisible(visible)
    overlayVisible = visible and true or false
end

local function NotifyUI()
    if uiCallback then
        uiCallback()
    end
    local hub = WGH:GetModule("GoblinHub")
    if hub and hub.RefreshFarmingTabIfShown then
        hub:RefreshFarmingTabIfShown()
    end
end

function Farming:IsSoundEnabled()
    local s = WGH.Database:GetSettings()
    return not (s and s.farming and s.farming.soundEnabled == false)
end

function Farming:SetSoundEnabled(enabled)
    local s = WGH.Database:GetSettings()
    if s then
        s.farming = s.farming or {}
        s.farming.soundEnabled = enabled and true or false
    end
    NotifyUI()
end

local SOUND_TIER_1G_COPPER  = 10000  -- 1g .. < 3g: Gold Coin Jingle (120)
local SOUND_TIER_3G_COPPER  = 30000  -- 3g .. < 10g: 200% Bonus Jackpot Chime (72548)
local SOUND_TIER_10G_COPPER = 100000 -- 10g+: Legendary Loot Toast (63971)

function Farming:GetSoundKitForCopper(copper)
    local val = tonumber(copper) or 0
    if val < SOUND_TIER_1G_COPPER then
        return nil, nil
    end
    if val < SOUND_TIER_3G_COPPER then
        return (SOUNDKIT and SOUNDKIT.LOOT_WINDOW_COIN_SOUND) or 120, nil
    elseif val < SOUND_TIER_10G_COPPER then
        local bluePrimary = (SOUNDKIT and SOUNDKIT.UI_MISSION_200_PERCENT) or 72548
        local blueFallback = (SOUNDKIT and SOUNDKIT.AUCTION_WINDOW_OPEN) or 5274
        return bluePrimary, blueFallback
    end
    local primary = (SOUNDKIT and SOUNDKIT.UI_LEGENDARY_LOOT_TOAST) or 63971
    local fallback = (SOUNDKIT and SOUNDKIT.LEVELUP) or 888
    return primary, fallback
end

function Farming:GetPendingSoundCopper()
    return pendingSoundCopper
end

-- Accumulates combined copper value across all items looted in a single click burst (0.15s coalescing window)
function Farming:QueueValueSound(addedCopper)
    local val = tonumber(addedCopper) or 0
    if val <= 0 then
        return
    end
    local sess = self:GetSession()
    if sess.state ~= "RUNNING" or not overlayVisible or not self:IsSoundEnabled() then
        return
    end
    pendingSoundCopper = pendingSoundCopper + val
    if soundTimerArmed or not PlaySound then
        return
    end
    soundTimerArmed = true
    WGH.Compat.After(0.15, function()
        soundTimerArmed = false
        local clickCopper = pendingSoundCopper
        pendingSoundCopper = 0
        if clickCopper >= SOUND_TIER_1G_COPPER and PlaySound and overlayVisible and self:IsSoundEnabled() and self:GetSession().state == "RUNNING" then
            local primary, fallback = self:GetSoundKitForCopper(clickCopper)
            if primary then
                local ok, willPlay = pcall(PlaySound, primary, "Master")
                if (not ok or willPlay == false) and fallback then
                    pcall(PlaySound, fallback, "Master")
                end
            end
        end
    end)
end

function Farming:GetElapsedSeconds(nowTs, sess)
    sess = sess or self:GetSession()
    nowTs = nowTs or time()
    local acc = sess.accumulatedSec or 0
    if sess.state == "RUNNING" and sess.startedAt then
        acc = acc + math.max(0, nowTs - sess.startedAt)
    end
    return acc
end

function Farming:GetSnapshot(nowTs)
    nowTs = nowTs or time()
    local sess = self:GetSession()
    local elapsed = self:GetElapsedSeconds(nowTs, sess)
    local totalCopper = (sess.itemCopper or 0) + (sess.rawCopper or 0)
    local gphCopper = 0
    if elapsed > 0 and totalCopper > 0 then
        local divisor = math.max(MIN_GPH_DIVISOR_SEC, elapsed)
        gphCopper = WGH.Utils.Round(totalCopper * (3600 / divisor))
    end
    return {
        state = sess.state,
        elapsedSec = elapsed,
        totalCopper = totalCopper,
        itemCopper = sess.itemCopper or 0,
        rawCopper = sess.rawCopper or 0,
        gphCopper = gphCopper,
        lootClicks = sess.lootClicks or 0,
        bestDrop = sess.bestDrop,
        feed = sess.feed,
    }
end

function Farming:StartSession(nowTs)
    nowTs = nowTs or time()
    local sess = self:GetSession()
    local fh = WGH:GetModule("FarmingHistory")
    if fh and fh.ArchiveSessionIfEligible and sess.state ~= "IDLE" then
        fh:ArchiveSessionIfEligible(sess, nil, nowTs)
    end
    sess.state = "RUNNING"
    sess.accumulatedSec = 0
    sess.startedAt = nowTs
    sess.lastActivityAt = nowTs
    sess.zone = (GetZoneText and GetZoneText()) or nil
    sess.archivedId = nil
    sess.itemCopper = 0
    sess.rawCopper = 0
    sess.lootClicks = 0
    sess.bestDrop = nil
    WGH.Utils.Wipe(sess.feed)
    WGH.Utils.Wipe(pendingUncached)
    pendingSoundCopper = 0
    self:SyncRuntimeEvents()
    NotifyUI()
end

function Farming:PauseSession(nowTs)
    nowTs = nowTs or time()
    local sess = self:GetSession()
    if sess.state ~= "RUNNING" then
        return
    end
    if sess.startedAt then
        sess.accumulatedSec = (sess.accumulatedSec or 0) + math.max(0, nowTs - sess.startedAt)
    end
    sess.startedAt = nil
    sess.lastActivityAt = nowTs
    sess.state = "PAUSED"
    pendingSoundCopper = 0
    self:SyncRuntimeEvents()
    NotifyUI()
end

function Farming:ResumeSession(nowTs)
    nowTs = nowTs or time()
    local sess = self:GetSession()
    if sess.state ~= "PAUSED" then
        return
    end
    sess.state = "RUNNING"
    sess.startedAt = nowTs
    sess.lastActivityAt = nowTs
    self:SyncRuntimeEvents()
    NotifyUI()
end

function Farming:StopSession(nowTs)
    nowTs = nowTs or time()
    local sess = self:GetSession()
    if sess.state == "IDLE" then
        return
    end
    if sess.state == "RUNNING" and sess.startedAt then
        sess.accumulatedSec = (sess.accumulatedSec or 0) + math.max(0, nowTs - sess.startedAt)
    end
    sess.startedAt = nil
    sess.lastActivityAt = nowTs
    WGH.Utils.Wipe(pendingUncached)
    pendingSoundCopper = 0
    -- If nothing was recorded at all, return straight to IDLE; otherwise freeze final summary in STOPPED
    local hasData = (sess.accumulatedSec > 0) or ((sess.itemCopper or 0) > 0) or ((sess.rawCopper or 0) > 0) or (#sess.feed > 0)
    sess.state = hasData and "STOPPED" or "IDLE"
    local fh = WGH:GetModule("FarmingHistory")
    if fh and fh.ArchiveSessionIfEligible then
        fh:ArchiveSessionIfEligible(sess, nil, nowTs)
    end
    self:SyncRuntimeEvents()
    NotifyUI()
end

function Farming:ResetSession(nowTs)
    nowTs = nowTs or time()
    local sess = self:GetSession()
    local fh = WGH:GetModule("FarmingHistory")
    if fh and fh.ArchiveSessionIfEligible and sess.state ~= "IDLE" then
        fh:ArchiveSessionIfEligible(sess, nil, nowTs)
    end
    sess.state = "IDLE"
    sess.accumulatedSec = 0
    sess.startedAt = nil
    sess.lastActivityAt = nil
    sess.zone = nil
    sess.archivedId = nil
    sess.itemCopper = 0
    sess.rawCopper = 0
    sess.lootClicks = 0
    sess.bestDrop = nil
    WGH.Utils.Wipe(sess.feed)
    WGH.Utils.Wipe(pendingUncached)
    pendingSoundCopper = 0
    self:SyncRuntimeEvents()
    NotifyUI()
end

--------------------------------------------------------------------------------
-- FIFO FEED PUSH, BEST-DROP TRACKING & BIDIRECTIONAL TRADE RECONCILIATION
--------------------------------------------------------------------------------
local function RecomputeBestDropFromFeed(sess)
    local best = nil
    for _, row in ipairs(sess.feed) do
        if (row.totalCopper or 0) > (best and best.totalCopper or 0) then
            best = {
                itemID = row.itemID,
                itemLink = row.itemLink,
                name = row.name,
                quality = row.quality,
                qty = row.qty,
                totalCopper = row.totalCopper,
            }
        end
    end
    sess.bestDrop = best
end

local function PushFeedEntry(sess, entry)
    table.insert(sess.feed, 1, entry)
    while #sess.feed > MAX_FEED_ITEMS do
        sess.feed[#sess.feed] = nil
    end
    if not sess.bestDrop or entry.totalCopper > (sess.bestDrop.totalCopper or 0) then
        sess.bestDrop = {
            itemID = entry.itemID,
            itemLink = entry.itemLink,
            name = entry.name,
            quality = entry.quality,
            qty = entry.qty,
            totalCopper = entry.totalCopper,
        }
    end
end

function Farming:RecordLootedItem(itemID, itemLink, qty, nowTs, silentSound)
    local sess = self:GetSession()
    if sess.state ~= "RUNNING" or not itemID then
        return false
    end
    qty = (qty and qty > 0) and qty or 1
    nowTs = nowTs or time()
    sess.lastActivityAt = nowTs
    if GetZoneText then
        local z = GetZoneText()
        if type(z) == "string" and z ~= "" then
            sess.zone = z
        end
    end

    local tooltips = WGH:GetModule("Tooltips")
    if not tooltips or not tooltips.EvaluateItemWorth then
        return false
    end

    local unitWorth, action, _, details = tooltips:EvaluateItemWorth(itemID, itemLink)
    if details and details.uncached then
        pendingUncached[#pendingUncached + 1] = {
            charKey = WGH.Compat.GetCharacterKey() or "default",
            itemID = itemID,
            itemLink = itemLink,
            qty = qty,
            ts = nowTs,
            silentSound = (silentSound == true),
        }
        self:SyncRuntimeEvents()
        WGH.Compat.RequestLoadItemData(itemID)
        return false
    end

    if not unitWorth or unitWorth <= 0 or not action then
        return false
    end

    local totalCopper = WGH.Utils.Round(unitWorth * qty)
    local quality = (details and details.quality) or 1
    sess.itemCopper = (sess.itemCopper or 0) + totalCopper
    sess.lootClicks = (sess.lootClicks or 0) + 1

    PushFeedEntry(sess, {
        itemID = itemID,
        itemLink = (details and details.link) or itemLink,
        name = (details and details.name) or ("Item " .. tostring(itemID)),
        icon = details and details.icon or nil,
        quality = quality,
        qty = qty,
        unitCopper = unitWorth,
        totalCopper = totalCopper,
        action = action,
        ts = nowTs,
    })

    if not silentSound then
        self:QueueValueSound(totalCopper)
    end
    NotifyUI()
    return true
end

function Farming:DeductTradedAwayItem(itemID, itemLink, qty, nowTs)
    local sess = self:GetSession()
    if sess.state ~= "RUNNING" or not itemID or not qty or qty <= 0 then
        return 0
    end
    nowTs = nowTs or time()
    sess.lastActivityAt = nowTs

    local rem = qty
    local copperDeducted = 0
    local targetSuffix = WGH.Utils.GetItemSuffixFromLink(itemLink)

    -- Pass 1: Match exact itemID + suffix in the 10-item FIFO feed; Pass 2: fallback to itemID match
    for pass = 1, 2 do
        local idx = 1
        while idx <= #sess.feed and rem > 0 do
            local row = sess.feed[idx]
            local rowSuffix = WGH.Utils.GetItemSuffixFromLink(row.itemLink)
            local matches = (row.itemID == itemID) and ((pass == 2) or (rowSuffix == targetSuffix))
            if matches then
                local unitC = row.unitCopper or WGH.Utils.Round((row.totalCopper or 0) / math.max(1, row.qty or 1))
                if row.qty <= rem then
                    copperDeducted = copperDeducted + (row.totalCopper or 0)
                    rem = rem - row.qty
                    table.remove(sess.feed, idx)
                else
                    local takeCopper = WGH.Utils.Round(unitC * rem)
                    row.qty = row.qty - rem
                    row.totalCopper = math.max(0, (row.totalCopper or 0) - takeCopper)
                    copperDeducted = copperDeducted + takeCopper
                    rem = 0
                    idx = idx + 1
                end
            else
                idx = idx + 1
            end
        end
    end

    -- If part or all of the traded-away stack had already scrolled past the 10 visible rows, evaluate & deduct
    if rem > 0 then
        local tooltips = WGH:GetModule("Tooltips")
        local unitWorth = (tooltips and tooltips.EvaluateItemWorth) and tooltips:EvaluateItemWorth(itemID, itemLink) or 0
        if unitWorth and unitWorth > 0 then
            copperDeducted = copperDeducted + WGH.Utils.Round(unitWorth * rem)
        end
    end

    if copperDeducted > 0 then
        sess.itemCopper = math.max(0, (sess.itemCopper or 0) - copperDeducted)
    end
    if sess.bestDrop and sess.bestDrop.itemID == itemID then
        RecomputeBestDropFromFeed(sess)
    end
    NotifyUI()
    return copperDeducted
end

function Farming:RecordRawMoney(copperDelta, nowTs)
    local sess = self:GetSession()
    if sess.state ~= "RUNNING" or not copperDelta or copperDelta == 0 then
        return
    end
    nowTs = nowTs or time()
    sess.lastActivityAt = nowTs
    sess.rawCopper = math.max(0, (sess.rawCopper or 0) + copperDelta)
    NotifyUI()
end

-- Applies a confirmed completed TradeFrame exchange (tradable slots 1..6 only) while session is RUNNING
function Farming:ApplyCompletedTrade(playerItems, targetItems, playerMoney, targetMoney, nowTs)
    local sess = self:GetSession()
    if sess.state ~= "RUNNING" then
        return false
    end
    nowTs = nowTs or time()

    if type(playerItems) == "table" then
        for slot = 1, MAX_TRADABLE_SLOTS do
            local it = playerItems[slot]
            if it and it.itemID and (it.qty or 0) > 0 then
                self:DeductTradedAwayItem(it.itemID, it.itemLink, it.qty, nowTs)
            end
        end
    end

    if type(targetItems) == "table" then
        for slot = 1, MAX_TRADABLE_SLOTS do
            local it = targetItems[slot]
            if it and it.itemID and (it.qty or 0) > 0 then
                self:RecordLootedItem(it.itemID, it.itemLink, it.qty, nowTs, true)
            end
        end
    end

    local netMoney = (tonumber(targetMoney) or 0) - (tonumber(playerMoney) or 0)
    if netMoney ~= 0 then
        self:RecordRawMoney(netMoney, nowTs)
    end
    return true
end

--------------------------------------------------------------------------------
-- LIVE WOW EVENT HANDLERS
--------------------------------------------------------------------------------
local function WipeStagedTrade()
    stagedTrade.active = false
    stagedTrade.closedAt = 0
    stagedTrade.playerMoney = 0
    stagedTrade.targetMoney = 0
    WGH.Utils.Wipe(stagedTrade.playerItems)
    WGH.Utils.Wipe(stagedTrade.targetItems)
end

local function SnapshotLiveTradeWindow()
    if not (TradeFrame and TradeFrame.IsShown and TradeFrame:IsShown()) then
        return
    end
    stagedTrade.active = true
    if GetPlayerTradeMoney then
        stagedTrade.playerMoney = tonumber(GetPlayerTradeMoney()) or 0
    end
    if GetTargetTradeMoney then
        stagedTrade.targetMoney = tonumber(GetTargetTradeMoney()) or 0
    end
    for slot = 1, MAX_TRADABLE_SLOTS do
        if GetTradePlayerItemInfo then
            local name, _, qty = GetTradePlayerItemInfo(slot)
            local link = GetTradePlayerItemLink and GetTradePlayerItemLink(slot) or nil
            local id = WGH.Utils.GetItemIDFromLink(link)
            if name and name ~= "" and id then
                stagedTrade.playerItems[slot] = { itemID = id, itemLink = link, qty = (qty and qty > 0) and qty or 1 }
            else
                stagedTrade.playerItems[slot] = nil
            end
        end
        if GetTradeTargetItemInfo then
            local name, _, qty = GetTradeTargetItemInfo(slot)
            local link = GetTradeTargetItemLink and GetTradeTargetItemLink(slot) or nil
            local id = WGH.Utils.GetItemIDFromLink(link)
            if name and name ~= "" and id then
                stagedTrade.targetItems[slot] = { itemID = id, itemLink = link, qty = (qty and qty > 0) and qty or 1 }
            else
                stagedTrade.targetItems[slot] = nil
            end
        end
    end
end

function Farming:SyncRuntimeEvents()
    local E = WGH.Events
    if not WGH:IsModuleEnabled("Farming") then
        E:UnregisterAll(self)
        WipeStagedTrade()
        return
    end

    E:Register("PLAYER_ENTERING_WORLD", self, self.OnPlayerEnter)

    local isRunning = (self:GetSession().state == "RUNNING")
    if isRunning then
        E:Register("CHAT_MSG_LOOT", self, self.OnChatMsgLoot)
        E:Register("CHAT_MSG_MONEY", self, self.OnChatMsgMoney)
        E:Register("TRADE_SHOW", self, self.OnTradeShow)
        E:Register("TRADE_PLAYER_ITEM_CHANGED", self, self.OnTradeUpdated)
        E:Register("TRADE_TARGET_ITEM_CHANGED", self, self.OnTradeUpdated)
        E:Register("TRADE_MONEY_CHANGED", self, self.OnTradeUpdated)
        E:Register("TRADE_ACCEPT_UPDATE", self, self.OnTradeUpdated)
        E:Register("TRADE_REQUEST_CANCEL", self, self.OnTradeCancelled)
        E:Register("TRADE_CLOSED", self, self.OnTradeClosed)
        E:Register("UI_INFO_MESSAGE", self, self.OnUIInfoMessage)
    else
        E:Unregister("CHAT_MSG_LOOT", self)
        E:Unregister("CHAT_MSG_MONEY", self)
        E:Unregister("TRADE_SHOW", self)
        E:Unregister("TRADE_PLAYER_ITEM_CHANGED", self)
        E:Unregister("TRADE_TARGET_ITEM_CHANGED", self)
        E:Unregister("TRADE_MONEY_CHANGED", self)
        E:Unregister("TRADE_ACCEPT_UPDATE", self)
        E:Unregister("TRADE_REQUEST_CANCEL", self)
        E:Unregister("TRADE_CLOSED", self)
        E:Unregister("UI_INFO_MESSAGE", self)
        WipeStagedTrade()
    end

    if #pendingUncached > 0 then
        E:Register("GET_ITEM_INFO_RECEIVED", self, self.OnItemInfoReceived)
        E:Register("ITEM_DATA_LOAD_RESULT", self, self.OnItemInfoReceived)
    else
        E:Unregister("GET_ITEM_INFO_RECEIVED", self)
        E:Unregister("ITEM_DATA_LOAD_RESULT", self)
    end
end

function Farming:OnEnable()
    self:SyncRuntimeEvents()
end

function Farming:OnDisable()
    WGH.Events:UnregisterAll(self)
    WipeStagedTrade()
end

function Farming:OnPlayerEnter()
    local sess = self:GetSession()
    if sess.state == "RUNNING" then
        local now = time()
        local lastAct = sess.lastActivityAt or sess.startedAt or now
        if (now - lastAct) > OFFLINE_AUTOPAUSE_SEC then
            if sess.startedAt and lastAct >= sess.startedAt then
                sess.accumulatedSec = (sess.accumulatedSec or 0) + math.max(0, lastAct - sess.startedAt)
            end
            sess.startedAt = nil
            sess.state = "PAUSED"
        end
    end
    self:SyncRuntimeEvents()
    NotifyUI()
end

function Farming:OnChatMsgLoot(_, text, _, _, _, _, _, _, _, _, _, _, senderGUID)
    local sess = self:GetSession()
    if sess.state ~= "RUNNING" then
        return
    end
    local myGUID = UnitGUID and UnitGUID("player") or nil
    local allowPushed = not IsTownTransferWindowOpen()
    local itemID, itemLink, qty = Farming.ParseSelfLootMessage(text, senderGUID, myGUID, allowPushed)
    if itemID then
        self:RecordLootedItem(itemID, itemLink, qty, time())
    end
end

function Farming:OnChatMsgMoney(_, text)
    local sess = self:GetSession()
    if sess.state ~= "RUNNING" then
        return
    end
    local copper = Farming.ParseSelfMoneyMessage(text)
    if copper and copper > 0 then
        self:RecordRawMoney(copper, time())
    end
end

function Farming:OnItemInfoReceived(_, loadedID, success)
    if not success or not loadedID or #pendingUncached == 0 then
        return
    end
    local tooltips = WGH:GetModule("Tooltips")
    if not tooltips or not tooltips.EvaluateItemWorth then
        return
    end
    local curCharKey = WGH.Compat.GetCharacterKey() or "default"
    local idx = 1
    local anyResolved = false
    while idx <= #pendingUncached do
        local p = pendingUncached[idx]
        if p.itemID == loadedID then
            table.remove(pendingUncached, idx)
            if p.charKey == curCharKey then
                local sess = self:GetSession(curCharKey)
                if sess.state == "RUNNING" or sess.state == "PAUSED" or sess.state == "STOPPED" then
                    local unitWorth, action, _, details = tooltips:EvaluateItemWorth(p.itemID, p.itemLink)
                    if unitWorth and unitWorth > 0 and action and not (details and details.uncached) then
                        local totalCopper = WGH.Utils.Round(unitWorth * p.qty)
                        sess.itemCopper = (sess.itemCopper or 0) + totalCopper
                        sess.lootClicks = (sess.lootClicks or 0) + 1
                        PushFeedEntry(sess, {
                            itemID = p.itemID,
                            itemLink = (details and details.link) or p.itemLink,
                            name = (details and details.name) or ("Item " .. tostring(p.itemID)),
                            icon = details and details.icon or nil,
                            quality = (details and details.quality) or 1,
                            qty = p.qty,
                            unitCopper = unitWorth,
                            totalCopper = totalCopper,
                            action = action,
                            ts = p.ts,
                        })
                        if sess.state == "RUNNING" and not p.silentSound then
                            self:QueueValueSound(totalCopper)
                        end
                        anyResolved = true
                    end
                end
            end
        else
            idx = idx + 1
        end
    end
    if #pendingUncached == 0 then
        self:SyncRuntimeEvents()
    end
    if anyResolved then
        NotifyUI()
    end
end

function Farming:OnTradeShow()
    WipeStagedTrade()
    SnapshotLiveTradeWindow()
end

function Farming:OnTradeUpdated()
    SnapshotLiveTradeWindow()
end

function Farming:OnTradeCancelled()
    WipeStagedTrade()
end

function Farming:OnTradeClosed()
    if stagedTrade.active then
        stagedTrade.closedAt = (GetTime and GetTime()) or time()
    end
end

function Farming:OnUIInfoMessage(_, _, msg)
    if (issecretvalue and issecretvalue(msg)) or type(msg) ~= "string" then
        return
    end
    local completeMsg = (type(ERR_TRADE_COMPLETE) == "string" and ERR_TRADE_COMPLETE ~= "") and ERR_TRADE_COMPLETE or "Trade complete."
    local cancelledMsg = (type(ERR_TRADE_CANCELLED) == "string" and ERR_TRADE_CANCELLED ~= "") and ERR_TRADE_CANCELLED or "Trade cancelled."
    if msg == cancelledMsg then
        WipeStagedTrade()
        return
    end
    if msg == completeMsg and stagedTrade.active then
        local nowExact = (GetTime and GetTime()) or time()
        if stagedTrade.closedAt == 0 or (nowExact - stagedTrade.closedAt) <= 2.5 then
            self:ApplyCompletedTrade(
                stagedTrade.playerItems,
                stagedTrade.targetItems,
                stagedTrade.playerMoney,
                stagedTrade.targetMoney,
                time()
            )
        end
        WipeStagedTrade()
    end
end
