local _, ns = ...
local WGH = ns.WGH

local Ledger = WGH:RegisterModule("Ledger", {})

local MAX_HISTORY = 800
local MAX_ARCHIVED_DAYS = 35
local MAX_NETWORTH_POINTS = 480
local NETWORTH_COMPACT_TRIGGER = 540
local CRAFT_COALESCE_WINDOW = 300 -- merge consecutive crafts of the same recipe within 5m into 1 history entry
local IDLE_STEP_GAP_SEC = 900     -- insert pre-jump flat anchor when balance jumps after >= 15m idle

local merchantOpen = false
local ahOpen = false
local lastKnownMoney = nil
local hooksInstalled = false

-- Live AH purchase & cancel correlation state
local ownedAuctionMap = {}       -- [auctionID] = { itemID, name, qty }
local pendingCancelByID = {}     -- [auctionID] = { itemID, name, qty, ts }
local lastPendingCancel = nil    -- fallback { itemID, name, qty, ts } if event omits auctionID
local lastSearchedItemKey = nil
local pendingCommodityBuy = nil  -- { itemID, qty, quotedTotal, quotedUnit, ts }
local pendingItemBid = nil       -- { auctionID, itemID, qty, amount, isBuyout, ts }
local recentAHPostTs = 0
local pendingPostDepositIgnore = false
local recentAHMoneyDrop = 0
local recentAHMoneyDropTs = 0
local recentRepairTs = 0

function Ledger:OnInit()
    WGH:RegisterSlashHandler("resetledger", function()
        local charDB = self:GetCharLedgerDB()
        local rootDB = self:GetRootLedgerDB()
        local charKey = WGH.Compat.GetCharacterKey()
        if charDB then
            charDB.items = {}
            charDB.history = {}
            charDB.archivedDays = {}
            charDB.seenMail = {}
            charDB.liveBuyCredits = {}
        end
        if rootDB and charKey then
            if rootDB.netWorth then
                rootDB.netWorth[charKey] = {}
            end
            if rootDB.altTransfers then
                local kept = {}
                for _, tr in ipairs(rootDB.altTransfers) do
                    if tr.srcKey ~= charKey and tr.destKey ~= charKey then
                        kept[#kept + 1] = tr
                    end
                end
                rootDB.altTransfers = kept
            end
        end
        self:RecordNetWorthSnapshot(true)
        WGH:Print("Ledger, expenses, and net worth history reset for this character.")
        local dash = WGH:GetModule("Dashboard")
        if dash and dash.Refresh then
            dash:Refresh()
        end
    end, "Clear saved Ledger & Net Worth data for the current character")
end

function Ledger:InstallHooks()
    if hooksInstalled or not hooksecurefunc then
        return
    end
    hooksInstalled = true

    if self.InstallMailHooks then
        self:InstallMailHooks()
    end
    if RepairAllItems then
        hooksecurefunc("RepairAllItems", function()
            recentRepairTs = (GetTime and GetTime()) or time()
        end)
    end

    -- Live C_AuctionHouse purchase, post, search & cancel hooks (passive observation only)
    if C_AuctionHouse then
        if C_AuctionHouse.SendSearchQuery then
            hooksecurefunc(C_AuctionHouse, "SendSearchQuery", function(itemKey)
                if type(itemKey) == "table" and itemKey.itemID then
                    lastSearchedItemKey = itemKey
                end
            end)
        end
        local function markAHPost()
            recentAHPostTs = (GetTime and GetTime()) or time()
            pendingPostDepositIgnore = true
        end
        if C_AuctionHouse.PostCommodity then
            hooksecurefunc(C_AuctionHouse, "PostCommodity", markAHPost)
        end
        if C_AuctionHouse.PostItem then
            hooksecurefunc(C_AuctionHouse, "PostItem", markAHPost)
        end
        if C_AuctionHouse.StartCommoditiesPurchase then
            hooksecurefunc(C_AuctionHouse, "StartCommoditiesPurchase", function(itemID, quantity)
                if type(itemID) == "number" and type(quantity) == "number" and quantity > 0 then
                    recentAHMoneyDrop = 0
                    recentAHMoneyDropTs = 0
                    pendingCommodityBuy = {
                        itemID = itemID,
                        qty = quantity,
                        quotedTotal = nil,
                        quotedUnit = nil,
                        ts = (GetTime and GetTime()) or time(),
                    }
                end
            end)
        end
        if C_AuctionHouse.ConfirmCommoditiesPurchase then
            hooksecurefunc(C_AuctionHouse, "ConfirmCommoditiesPurchase", function(itemID, quantity)
                if type(itemID) == "number" and type(quantity) == "number" and quantity > 0 then
                    local prevTotal = (pendingCommodityBuy and pendingCommodityBuy.itemID == itemID) and pendingCommodityBuy.quotedTotal or nil
                    local prevUnit = (pendingCommodityBuy and pendingCommodityBuy.itemID == itemID) and pendingCommodityBuy.quotedUnit or nil
                    recentAHMoneyDrop = 0
                    recentAHMoneyDropTs = 0
                    pendingCommodityBuy = {
                        itemID = itemID,
                        qty = quantity,
                        quotedTotal = prevTotal,
                        quotedUnit = prevUnit,
                        ts = (GetTime and GetTime()) or time(),
                    }
                end
            end)
        end
        if C_AuctionHouse.PlaceBid then
            hooksecurefunc(C_AuctionHouse, "PlaceBid", function(auctionID, bidAmount)
                if type(auctionID) == "number" and type(bidAmount) == "number" and bidAmount > 0 then
                    local itemID, qty, isBuyout = self:ResolveAuctionBidTarget(auctionID, bidAmount)
                    recentAHMoneyDrop = 0
                    recentAHMoneyDropTs = 0
                    pendingItemBid = {
                        auctionID = auctionID,
                        itemID = itemID,
                        qty = qty or 1,
                        amount = bidAmount,
                        isBuyout = isBuyout,
                        ts = (GetTime and GetTime()) or time(),
                    }
                end
            end)
        end
        if C_AuctionHouse.CancelAuction then
            hooksecurefunc(C_AuctionHouse, "CancelAuction", function(auctionID)
                local info = auctionID and ownedAuctionMap[auctionID]
                if info then
                    local rec = {
                        itemID = info.itemID,
                        name = info.name,
                        qty = info.qty or 1,
                        ts = (GetTime and GetTime()) or time(),
                    }
                    pendingCancelByID[auctionID] = rec
                    lastPendingCancel = rec
                end
            end)
        end
    end
end

local function RegisterLedgerAHEvents(self)
    local E = WGH.Events
    E:Register("AUCTION_HOUSE_CLOSED", self, self.OnAHClosed)
    E:Register("COMMODITY_PRICE_UPDATED", self, self.OnCommodityPriceUpdated)
    E:Register("COMMODITY_PURCHASE_SUCCEEDED", self, self.OnCommodityPurchaseSucceeded)
    E:Register("AUCTION_HOUSE_SHOW_NOTIFICATION", self, self.OnAHNotification)
    E:Register("AUCTION_CANCELED", self, self.OnAuctionCanceled)
    E:Register("OWNED_AUCTIONS_UPDATED", self, self.OnOwnedAuctionsUpdated)
end

local function UnregisterLedgerAHEvents(self)
    local E = WGH.Events
    E:Unregister("AUCTION_HOUSE_CLOSED", self)
    E:Unregister("COMMODITY_PRICE_UPDATED", self)
    E:Unregister("COMMODITY_PURCHASE_SUCCEEDED", self)
    E:Unregister("AUCTION_HOUSE_SHOW_NOTIFICATION", self)
    E:Unregister("AUCTION_CANCELED", self)
    E:Unregister("OWNED_AUCTIONS_UPDATED", self)
end

function Ledger:OnEnable()
    local E = WGH.Events
    E:Register("PLAYER_ENTERING_WORLD", self, self.OnPlayerEnter)
    E:Register("AUCTION_HOUSE_SHOW", self, self.OnAHShow)
    E:Register("MAIL_SHOW", self, self.OnMailShow)
    E:Register("MERCHANT_SHOW", self, self.OnMerchantShow)
    E:Register("PLAYER_MONEY", self, self.OnPlayerMoney)
    E:RegisterPlayerUnitEvent("UNIT_SPELLCAST_SUCCEEDED", self, self.OnSpellCastSucceeded)

    if AuctionHouseFrame and AuctionHouseFrame.IsShown and AuctionHouseFrame:IsShown() then
        self:OnAHShow()
    end
    if MailFrame and MailFrame.IsShown and MailFrame:IsShown() then
        self:OnMailShow()
    end
    if MerchantFrame and MerchantFrame.IsShown and MerchantFrame:IsShown() then
        self:OnMerchantShow()
    end

    self:InstallHooks()
end

function Ledger:OnDisable()
    WGH.Events:UnregisterAll(self)
end

function Ledger:GetRootLedgerDB()
    local realmDB = WGH.Database:GetRealmDB()
    if not realmDB then
        return nil
    end
    realmDB.ledger = realmDB.ledger or {}
    realmDB.ledger.chars = realmDB.ledger.chars or {}
    realmDB.ledger.netWorth = realmDB.ledger.netWorth or {}
    realmDB.ledger.altTransfers = realmDB.ledger.altTransfers or {}
    return realmDB.ledger
end

function Ledger:GetCharLedgerDB(charKey)
    local root = self:GetRootLedgerDB()
    if not root then
        return nil
    end
    charKey = charKey or WGH.Compat.GetCharacterKey()
    if not charKey then
        return nil
    end
    local cdb = root.chars[charKey]
    if not cdb then
        cdb = {
            items = {},
            history = {},
            archivedDays = {},
            seenMail = {},
            liveBuyCredits = {},
        }
        root.chars[charKey] = cdb
    else
        cdb.items = cdb.items or {}
        cdb.history = cdb.history or {}
        cdb.archivedDays = cdb.archivedDays or {}
        cdb.seenMail = cdb.seenMail or {}
        cdb.liveBuyCredits = cdb.liveBuyCredits or {}
    end
    return cdb
end

function Ledger:OnPlayerEnter()
    local inv = WGH:GetModule("Inventory")
    local realmDB = WGH.Database:GetRealmDB()
    local charKey = WGH.Compat.GetCharacterKey()
    local fullLower = nil
    if inv and inv.RegisterCurrentCharAliases and realmDB and charKey then
        fullLower = inv:RegisterCurrentCharAliases(realmDB, charKey)
    end
    if self.BindPendingTransfersForChar and charKey then
        self:BindPendingTransfersForChar(charKey, fullLower)
    end
    if GetMoney then
        lastKnownMoney = GetMoney()
    end
    self:RecordNetWorthSnapshot(true)
end

function Ledger:OnAHShow()
    RegisterLedgerAHEvents(self)
    ahOpen = true
    if GetMoney then
        lastKnownMoney = GetMoney()
    end
end

function Ledger:OnAHClosed()
    UnregisterLedgerAHEvents(self)
    ahOpen = false
    pendingCommodityBuy = nil
    pendingItemBid = nil
    pendingPostDepositIgnore = false
    WGH.Utils.Wipe(pendingCancelByID)
    lastPendingCancel = nil
end

function Ledger:OnCommodityPriceUpdated(_, unitPrice, totalPrice)
    if pendingCommodityBuy then
        if type(totalPrice) == "number" and totalPrice > 0 then
            pendingCommodityBuy.quotedTotal = totalPrice
        end
        if type(unitPrice) == "number" and unitPrice > 0 then
            pendingCommodityBuy.quotedUnit = unitPrice
        end
    end
end

function Ledger:ResolveAuctionBidTarget(auctionID, bidAmount)
    local key = nil
    if AuctionHouseFrame and AuctionHouseFrame.ItemBuyFrame then
        local ibf = AuctionHouseFrame.ItemBuyFrame
        key = (ibf.GetItemKey and ibf:GetItemKey()) or ibf.itemKey
    end
    key = key or lastSearchedItemKey
    if not key or not key.itemID then
        return nil, 1, false
    end
    if C_AuctionHouse and C_AuctionHouse.GetNumItemSearchResults and C_AuctionHouse.GetItemSearchResultInfo then
        local n = C_AuctionHouse.GetNumItemSearchResults(key) or 0
        for i = 1, math.min(n, 50) do
            local info = C_AuctionHouse.GetItemSearchResultInfo(key, i)
            if info and info.auctionID == auctionID then
                local isBuyout = (info.buyoutAmount and info.buyoutAmount > 0 and bidAmount >= info.buyoutAmount) or false
                -- PlaceBid on ItemBuyFrame always buys 1 single auction (info.quantity is the grouped row count!)
                return key.itemID, 1, isBuyout
            end
        end
    end
    return key.itemID, 1, true
end

function Ledger:ConsumeRecentAHMoneyDrop(maxAgeSec, minTs)
    local nowExact = (GetTime and GetTime()) or time()
    if recentAHMoneyDrop > 0 and (nowExact - recentAHMoneyDropTs) <= (maxAgeSec or 2.0) then
        if minTs and recentAHMoneyDropTs < (minTs - 0.05) then
            return nil
        end
        local amt = recentAHMoneyDrop
        recentAHMoneyDrop = 0
        recentAHMoneyDropTs = 0
        return amt
    end
    return nil
end

function Ledger:RecordLiveAHPurchase(itemID, qty, copperSpent)
    if not copperSpent or copperSpent <= 0 then
        return
    end
    qty = (qty and qty > 0) and qty or 1
    local charDB = self:GetCharLedgerDB()
    if not charDB then
        return
    end
    local itemName = itemID and (WGH.Compat.GetItemInfoCached(itemID) or WGH.Compat.GetItemInfo(itemID)) or nil
    self:RecordEvent(charDB, "BUY", itemID, qty, copperSpent, time(), itemName)

    -- Credit liveBuyCredits so looting the resulting "Auction won:" mail later never double-counts!
    charDB.liveBuyCredits = charDB.liveBuyCredits or {}
    if itemID then
        charDB.liveBuyCredits[itemID] = (charDB.liveBuyCredits[itemID] or 0) + qty
    end
    if itemName and itemName ~= "" then
        charDB.liveBuyCredits["name:" .. itemName] = (charDB.liveBuyCredits["name:" .. itemName] or 0) + qty
    end

    local cq = WGH:GetModule("CraftingQueue")
    if cq and cq.RecordPendingPurchase and itemID then
        cq:RecordPendingPurchase(itemID, qty)
    end

    local dash = WGH:GetModule("Dashboard")
    if dash and dash.RefreshIfShown then
        dash:RefreshIfShown()
    end
end

function Ledger:OnCommodityPurchaseSucceeded()
    local buy = pendingCommodityBuy
    pendingCommodityBuy = nil
    if not buy or not buy.itemID then
        return
    end
    -- Wait 1 short tick in case PLAYER_MONEY arrives on the next frame after COMMODITY_PURCHASE_SUCCEEDED
    WGH.Compat.After(0.06, function()
        local spent = self:ConsumeRecentAHMoneyDrop(2.5, buy.ts)
        if not spent or spent <= 0 then
            spent = buy.quotedTotal
        end
        if (not spent or spent <= 0) and buy.quotedUnit and buy.quotedUnit > 0 then
            spent = buy.quotedUnit * buy.qty
        end
        if (not spent or spent <= 0) then
            local pricing = WGH:GetModule("Pricing")
            local estUnit = pricing and pricing:GetActiveMinBuyout(buy.itemID) or nil
            if estUnit and estUnit > 0 then
                spent = estUnit * buy.qty
            end
        end
        if spent and spent > 0 then
            self:RecordLiveAHPurchase(buy.itemID, buy.qty, spent)
        end
    end)
end

function Ledger:OnAHNotification(_, notificationType)
    -- Enum.AuctionHouseNotification.AuctionWon == 2
    local wonEnum = (Enum and Enum.AuctionHouseNotification and Enum.AuctionHouseNotification.AuctionWon) or 2
    if notificationType ~= wonEnum or not pendingItemBid then
        return
    end
    local bid = pendingItemBid
    pendingItemBid = nil
    local nowExact = (GetTime and GetTime()) or time()
    if (nowExact - (bid.ts or 0)) > 15 then
        return
    end
    WGH.Compat.After(0.06, function()
        local spent = self:ConsumeRecentAHMoneyDrop(2.5, bid.ts) or bid.amount
        if spent and spent > 0 then
            self:RecordLiveAHPurchase(bid.itemID, bid.qty or 1, spent)
        end
    end)
end

function Ledger:OnMerchantShow()
    WGH.Events:Register("MERCHANT_CLOSED", self, self.OnMerchantClosed)
    merchantOpen = true
    if GetMoney then
        lastKnownMoney = GetMoney()
    end
end

function Ledger:OnMerchantClosed()
    WGH.Events:Unregister("MERCHANT_CLOSED", self)
    merchantOpen = false
end

function Ledger:OnPlayerMoney()
    if not GetMoney then
        return
    end
    local current = GetMoney()
    local snapTs = time()
    local forceSnapshot = false

    if lastKnownMoney ~= nil and current ~= lastKnownMoney then
        local delta = current - lastKnownMoney
        local charDB = self:GetCharLedgerDB()
        local nowExact = (GetTime and GetTime()) or snapTs

        if self.ReconcileAltMailMoneyDelta and self:ReconcileAltMailMoneyDelta(delta, snapTs, nowExact) then
            forceSnapshot = true
        end

        if charDB and merchantOpen then
            if delta < 0 then
                local isRepair = (InRepairMode and InRepairMode()) or ((nowExact - recentRepairTs) <= 1.0)
                if isRepair then
                    recentRepairTs = 0
                else
                    self:RecordEvent(charDB, "VENDOR_BUY", nil, 1, -delta, snapTs, "Vendor Purchase")
                end
            elseif delta > 0 then
                self:RecordEvent(charDB, "VENDOR_SELL", nil, 1, delta, snapTs, "Vendor Sale")
            end
        elseif ahOpen and delta < 0 then
            local hasNewerBuy = (pendingCommodityBuy and (pendingCommodityBuy.ts or 0) >= recentAHPostTs)
                or (pendingItemBid and (pendingItemBid.ts or 0) >= recentAHPostTs)
            if pendingPostDepositIgnore and (nowExact - recentAHPostTs) <= 2.5 and not hasNewerBuy then
                pendingPostDepositIgnore = false
            else
                recentAHMoneyDrop = -delta
                recentAHMoneyDropTs = nowExact
                -- Fallback for instant non-commodity buyout if AUCTION_HOUSE_SHOW_NOTIFICATION doesn't fire on this client build
                if pendingItemBid and pendingItemBid.isBuyout and (nowExact - (pendingItemBid.ts or 0)) <= 2.5 then
                    local bid = pendingItemBid
                    pendingItemBid = nil
                    local spent = self:ConsumeRecentAHMoneyDrop(2.5, bid.ts) or bid.amount
                    self:RecordLiveAHPurchase(bid.itemID, bid.qty or 1, spent)
                end
            end
        end
    end
    lastKnownMoney = current
    self:RecordNetWorthSnapshot(forceSnapshot, snapTs)
end

function Ledger:OnOwnedAuctionsUpdated()
    if C_AuctionHouse and C_AuctionHouse.GetNumOwnedAuctions and C_AuctionHouse.GetOwnedAuctionInfo then
        WGH.Utils.Wipe(ownedAuctionMap)
        local n = C_AuctionHouse.GetNumOwnedAuctions() or 0
        for i = 1, n do
            local info = C_AuctionHouse.GetOwnedAuctionInfo(i)
            if info and info.auctionID and info.itemKey and info.itemKey.itemID then
                local id = info.itemKey.itemID
                ownedAuctionMap[info.auctionID] = {
                    itemID = id,
                    name = WGH.Compat.GetItemInfoCached(id),
                    qty = (info.quantity and info.quantity > 0) and info.quantity or 1,
                }
            end
        end
    end
    self:RecordNetWorthSnapshot(false)
end

function Ledger:InvalidateRecipeLookup()
    -- Retained for Crafting:OnTradeSkillUpdate compatibility; FindRecipeBySpellID reads recipesBySpell in O(1) directly.
end

function Ledger:FindRecipeBySpellID(spellID)
    if not spellID or (issecretvalue and issecretvalue(spellID)) then
        return nil
    end
    local realmDB = WGH.Database:GetRealmDB()
    local bySpell = realmDB and realmDB.recipesBySpell
    return bySpell and bySpell[spellID] or nil
end

function Ledger:OnSpellCastSucceeded(_, unit, _, spellID)
    if issecretvalue and (issecretvalue(unit) or issecretvalue(spellID)) then
        return
    end
    if unit ~= "player" or not spellID then
        return
    end
    local recipe = self:FindRecipeBySpellID(spellID)
    if not recipe then
        return
    end
    local crafting = WGH:GetModule("Crafting")
    local charDB = self:GetCharLedgerDB()
    if not crafting or not charDB then
        return
    end
    local eval = crafting:EvaluateRecipe(recipe, crafting.BestPriceLookup)
    local totalCost = eval and eval.craftCost or nil
    if (not totalCost or totalCost <= 0) and eval and eval.breakdown then
        local partialSum = 0
        for _, b in ipairs(eval.breakdown) do
            if b.totalCost and b.totalCost > 0 then
                partialSum = partialSum + b.totalCost
            end
        end
        if partialSum > 0 then
            totalCost = WGH.Utils.Round(partialSum)
        end
    end
    if totalCost and totalCost > 0 then
        self:RecordEvent(charDB, "CRAFT", recipe.outputItemID, recipe.outputCount or 1, totalCost, time(), recipe.name)
    end
end

function Ledger:OnAuctionCanceled(_, auctionID)
    local charDB = self:GetCharLedgerDB()
    if not charDB then
        return
    end
    local itemID, itemName, cancelQty = nil, nil, 1
    local nowExact = (GetTime and GetTime()) or time()
    local byID = auctionID and (pendingCancelByID[auctionID] or ownedAuctionMap[auctionID]) or nil
    if byID then
        itemID = byID.itemID
        itemName = byID.name
        cancelQty = byID.qty or 1
        if auctionID then
            pendingCancelByID[auctionID] = nil
        end
        if lastPendingCancel == byID then
            lastPendingCancel = nil
        end
    elseif lastPendingCancel and (nowExact - (lastPendingCancel.ts or 0)) <= 5.0 then
        itemID = lastPendingCancel.itemID
        itemName = lastPendingCancel.name
        cancelQty = lastPendingCancel.qty or 1
        lastPendingCancel = nil
    end
    self:RecordEvent(charDB, "CANCELED", itemID, cancelQty, 0, time(), itemName)
end

local function RollEvictedEventIntoDayBucket(charDB, ev, nowTs)
    if not ev or not ev.ts or not ev.type then
        return
    end
    local dayBucket = math.floor(ev.ts / 86400)
    local minDayBucket = math.floor((nowTs or time()) / 86400) - MAX_ARCHIVED_DAYS
    if dayBucket < minDayBucket then
        return
    end
    charDB.archivedDays = charDB.archivedDays or {}
    local bucket = charDB.archivedDays[dayBucket]
    if not bucket then
        bucket = { sales = 0, ahBuys = 0, vendorSales = 0, vendorBuys = 0, craftSpend = 0 }
        charDB.archivedDays[dayBucket] = bucket
    end
    local c = ev.copper or 0
    local t = ev.type
    if t == "SALE" then
        bucket.sales = bucket.sales + c
    elseif t == "BUY" then
        bucket.ahBuys = bucket.ahBuys + c
    elseif t == "VENDOR_SELL" then
        bucket.vendorSales = bucket.vendorSales + c
    elseif t == "VENDOR_BUY" then
        bucket.vendorBuys = bucket.vendorBuys + c
    elseif t == "CRAFT" then
        bucket.craftSpend = bucket.craftSpend + c
    end
end

function Ledger:RecordEvent(charDB, eventType, itemID, qty, copper, timestamp, itemName)
    if not charDB or not eventType then
        return
    end
    timestamp = timestamp or time()
    qty = (qty and qty > 0) and qty or 1
    copper = copper or 0

    charDB.items = charDB.items or {}
    charDB.history = charDB.history or {}

    if not itemID and itemName and itemName ~= "" then
        itemID = self:ResolveItemIDByName(itemName, charDB)
    end

    local itemKey = itemID
    if not itemKey and itemName and itemName ~= "" and (eventType == "SALE" or eventType == "BUY" or eventType == "EXPIRED" or eventType == "CANCELED") then
        itemKey = "name:" .. itemName
    end

    if itemKey and (eventType == "SALE" or eventType == "BUY" or eventType == "EXPIRED" or eventType == "CANCELED") then
        local rec = charDB.items[itemKey]
        if not rec then
            rec = {
                itemID = type(itemKey) == "number" and itemKey or nil,
                name = itemName,
                soldEvents = 0,
                soldQty = 0,
                soldGold = 0,
                boughtQty = 0,
                boughtGold = 0,
                expiredEvents = 0,
                expiredQty = 0,
                canceledEvents = 0,
                canceledQty = 0,
            }
            charDB.items[itemKey] = rec
        end
        if itemName and itemName ~= "" and not rec.name then
            rec.name = itemName
        end

        if eventType == "SALE" then
            rec.soldEvents = (rec.soldEvents or 0) + 1
            rec.soldQty = (rec.soldQty or 0) + qty
            rec.soldGold = (rec.soldGold or 0) + copper
        elseif eventType == "BUY" then
            rec.boughtQty = (rec.boughtQty or 0) + qty
            rec.boughtGold = (rec.boughtGold or 0) + copper
        elseif eventType == "EXPIRED" then
            local prevExpQty = rec.expiredQty or rec.expiredEvents or 0
            rec.expiredEvents = (rec.expiredEvents or 0) + 1
            rec.expiredQty = prevExpQty + qty
        elseif eventType == "CANCELED" then
            local prevCancQty = rec.canceledQty or rec.canceledEvents or 0
            rec.canceledEvents = (rec.canceledEvents or 0) + 1
            rec.canceledQty = prevCancQty + qty
        end
    end

    local hist = charDB.history
    local prev = hist[#hist]
    -- Coalesce consecutive crafts of the same item within 5 minutes so crafting 200 potions = 1 entry instead of 200!
    if eventType == "CRAFT" and prev and prev.type == "CRAFT"
        and prev.itemID == itemID and prev.name == itemName
        and timestamp >= (prev.ts or 0) and (timestamp - (prev.ts or 0)) <= CRAFT_COALESCE_WINDOW then
        prev.qty = (prev.qty or 0) + qty
        prev.copper = (prev.copper or 0) + copper
        prev.ts = timestamp
    else
        hist[#hist + 1] = {
            ts = timestamp,
            type = eventType,
            itemID = itemID,
            name = itemName,
            qty = qty,
            copper = copper,
        }
    end

    -- Amortized O(1) batch compaction, rolling evicted entries into compact daily totals so 30d cashflow never loses data
    if #hist > (MAX_HISTORY + 100) then
        local drop = #hist - MAX_HISTORY
        for idx = 1, drop do
            RollEvictedEventIntoDayBucket(charDB, hist[idx], timestamp)
        end
        if charDB.archivedDays then
            local minKeepDay = math.floor(timestamp / 86400) - MAX_ARCHIVED_DAYS
            for dKey in pairs(charDB.archivedDays) do
                if dKey < minKeepDay then
                    charDB.archivedDays[dKey] = nil
                end
            end
        end
        for idx = 1, MAX_HISTORY do
            hist[idx] = hist[idx + drop]
        end
        for idx = MAX_HISTORY + 1, #hist do
            hist[idx] = nil
        end
    end

    if charDB == (WGH.realmDB and WGH.realmDB.ledger and WGH.realmDB.ledger.chars and WGH.realmDB.ledger.chars[WGH.Compat.GetCharacterKey()]) then
        local dash = WGH:GetModule("Dashboard")
        if dash and dash.NotifyDataChanged then
            dash:NotifyDataChanged()
        end
    end
end

function Ledger:EstimateActiveAHValue(charKey)
    local realmDB = WGH.Database:GetRealmDB()
    local pricing = WGH:GetModule("Pricing")
    if not realmDB or not realmDB.inventory or not pricing then
        return 0
    end
    local rec = realmDB.inventory[charKey]
    if not rec or not rec.auctions then
        return 0
    end
    local sum = 0
    for itemID, qty in pairs(rec.auctions) do
        local p = pricing:GetBestPrice(itemID)
        if p and p > 0 and qty > 0 then
            sum = sum + (p * qty)
        end
    end
    return WGH.Utils.Round(sum)
end

-- Multi-resolution in-place compaction:
--   * <= 48h old: full 5-min resolution
--   * 2d .. 30d old: 2-hour end-of-bucket snapshots
--   * > 30d old: 1-day end-of-day snapshots
-- Preserves multi-month 7d / 30d / All-Time graphs permanently in <= ~480 points with zero table.remove(1) shifts!
function Ledger:CompactNetWorthSeries(series, refNow)
    local n = series and #series or 0
    if n <= 2 then
        return
    end
    refNow = refNow or (series[n] and series[n].ts) or time()
    local cut48h = refNow - (2 * 86400)
    local cut30d = refNow - (30 * 86400)

    local writeIdx = 0
    local prevBucketKey = nil
    for i = 1, n do
        local pt = series[i]
        local ts = pt and pt.ts or 0
        if i == 1 or i == n or ts >= cut48h then
            prevBucketKey = nil
            writeIdx = writeIdx + 1
            series[writeIdx] = pt
        else
            local bucketKey = (ts < cut30d)
                and ("D" .. math.floor(ts / 86400))
                or ("H" .. math.floor(ts / 7200))
            if bucketKey == prevBucketKey and writeIdx > 1 then
                -- Overwrite with the newer point in the same bucket so carry-forward end-of-bucket balance is exact
                series[writeIdx] = pt
            else
                prevBucketKey = bucketKey
                writeIdx = writeIdx + 1
                series[writeIdx] = pt
            end
        end
    end
    for i = writeIdx + 1, n do
        series[i] = nil
    end

    -- Safety valve if a single 48h binge still produced > MAX_NETWORTH_POINTS points: thin oldest half into 15m buckets
    if #series > MAX_NETWORTH_POINTS then
        local curN = #series
        local halfIdx = math.floor(curN * 0.6)
        local w2 = 0
        local last15m = nil
        for i = 1, curN do
            local pt = series[i]
            if i == 1 or i > halfIdx then
                last15m = nil
                w2 = w2 + 1
                series[w2] = pt
            else
                local b15 = math.floor((pt.ts or 0) / 900)
                if b15 == last15m and w2 > 1 then
                    series[w2] = pt
                else
                    last15m = b15
                    w2 = w2 + 1
                    series[w2] = pt
                end
            end
        end
        for i = w2 + 1, curN do
            series[i] = nil
        end
        -- Hard cap fallback if all points share identical timestamps in synthetic stress tests
        if #series > MAX_NETWORTH_POINTS then
            local drop = #series - MAX_NETWORTH_POINTS
            local finalN = #series
            for i = 1, MAX_NETWORTH_POINTS do
                series[i] = series[i + drop]
            end
            for i = MAX_NETWORTH_POINTS + 1, finalN do
                series[i] = nil
            end
        end
    end
end

function Ledger:RecordNetWorthPoint(netWorthMap, charKey, gold, total, timestamp, force)
    if not netWorthMap or not charKey then
        return
    end
    timestamp = timestamp or time()
    gold = gold or 0
    total = total or gold

    netWorthMap[charKey] = netWorthMap[charKey] or {}
    local series = netWorthMap[charKey]
    local last = series[#series]

    if last then
        local elapsed = timestamp - (last.ts or 0)
        local diffGold = math.abs(gold - (last.gold or 0))
        local diffTotal = math.abs(total - (last.total or 0))
        local maxDiff = math.max(diffGold, diffTotal)
        if not force and elapsed < 300 and maxDiff < 100 then
            return
        end
        -- Insert pre-jump carry-forward anchor after >= 15m idle so offline/idle stretches stay flat instead of diagonal ramps!
        if elapsed >= IDLE_STEP_GAP_SEC and maxDiff >= 100 and (timestamp - 1) > (last.ts or 0) then
            series[#series + 1] = { ts = timestamp - 1, gold = last.gold, total = last.total }
        end
    end

    series[#series + 1] = { ts = timestamp, gold = gold, total = total }
    if #series > NETWORTH_COMPACT_TRIGGER then
        self:CompactNetWorthSeries(series, timestamp)
    end
end

function Ledger:RecordNetWorthSnapshot(force, explicitTs)
    if not GetMoney then
        return
    end
    local rootDB = self:GetRootLedgerDB()
    if not rootDB then
        return
    end
    local charKey = WGH.Compat.GetCharacterKey()
    local gold = GetMoney() or 0
    local ahVal = self:EstimateActiveAHValue(charKey)
    self:RecordNetWorthPoint(rootDB.netWorth, charKey, gold, gold + ahVal, explicitTs or time(), force)
    local dash = WGH:GetModule("Dashboard")
    if dash and dash.NotifyDataChanged then
        dash:NotifyDataChanged()
    end
end
