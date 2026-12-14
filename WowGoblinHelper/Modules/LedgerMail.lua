local _, ns = ...
local WGH = ns.WGH

local Ledger = WGH:GetModule("Ledger")

local MAX_ALT_TRANSFERS = 250
local POST_CLOSE_RECONCILE_SEC = 15.0

local mailScanPending = false
local initialMailScanNeeded = false
local compiledSubjectPatterns = {}

-- State-and-delta alt-to-alt mail gold transfer tracker (zero reliance on fragile slot indices or MAIL_CLOSED timing)
local stagedSendMailMoney = 0
local stagedSendMailCOD = 0
local stagedAttachCount = 0
local pendingOutgoingMail = nil    -- { srcKey, destKey, recipientLower, hintCopper, attachCount, armedAt }
local slotToOpenTransfer = {}      -- [mailIndex] = tr (or "AH_SALE:<copper>")
local armedLootTransfers = {}      -- [tr] = armedAt (persists across MAIL_CLOSED until PLAYER_MONEY arrives!)
local lastMailSessionExact = -999
local recentAHSaleLootCopper = 0
local recentAHSaleLootExact = -999

local function CountLiveSendMailAttachments()
    return WGH.Compat.ScanSendMailAttachments()
end

local function IsOpenAllMailBusy()
    return OpenAllMail ~= nil and OpenAllMail.timeUntilNextRetrieval ~= nil
end

--------------------------------------------------------------------------------
-- ALT-TO-ALT MAIL GOLD TRANSFER ENGINE (STATE + WALLET DELTA + SELF-HEALING)
--------------------------------------------------------------------------------
function Ledger:BindPendingTransfersForChar(charKey, fullLower)
    if not charKey then
        return 0
    end
    if not fullLower or fullLower == "" then
        local inv = WGH:GetModule("Inventory")
        local fullName = WGH.Compat.GetCharacterNames()
        fullLower = (inv and inv.NormalizeAltName and inv:NormalizeAltName(fullName)) or ""
    end
    if fullLower == "" then
        return 0
    end
    local root = self:GetRootLedgerDB()
    local list = root and root.altTransfers
    if not list then
        return 0
    end
    local bound = 0
    for _, tr in ipairs(list) do
        if tr.destKey == nil and tr.recipientLower == fullLower and tr.srcKey ~= charKey then
            tr.destKey = charKey
            bound = bound + 1
        end
    end
    return bound
end

function Ledger:CommitAltTransfer(srcKey, destKey, recipientLower, copper, sendTs)
    local root = self:GetRootLedgerDB()
    if not root or not srcKey or not copper or copper <= 0 then
        return nil
    end
    root.altTransfers = root.altTransfers or {}
    local list = root.altTransfers
    local nowTs = sendTs or time()

    -- Prune stale unbound (>31d) stranger mails so they never accumulate
    local expireUnbound = nowTs - (31 * 86400)
    local writeIdx = 0
    for i = 1, #list do
        local item = list[i]
        if not (item and item.destKey == nil and (item.sendTs or 0) < expireUnbound) then
            writeIdx = writeIdx + 1
            list[writeIdx] = item
        end
    end
    for i = writeIdx + 1, #list do
        list[i] = nil
    end

    local rec = {
        srcKey = srcKey,
        destKey = destKey, -- nil if recipient hasn't logged into WGH yet; activates only if/when that character logs in
        recipientLower = recipientLower,
        copper = copper,
        sendTs = nowTs,
        recvTs = nil,
    }
    list[#list + 1] = rec

    if #list > (MAX_ALT_TRANSFERS + 30) then
        local drop = #list - MAX_ALT_TRANSFERS
        local total = #list
        for i = 1, MAX_ALT_TRANSFERS do
            list[i] = list[i + drop]
        end
        for i = MAX_ALT_TRANSFERS + 1, total do
            list[i] = nil
        end
    end
    return rec
end

function Ledger:StageOutgoingMail(recipient, hintCopper, attachCount, isCOD, nowExact)
    if isCOD then
        pendingOutgoingMail = nil
        return nil
    end
    local inv = WGH:GetModule("Inventory")
    local recipientLower = (inv and inv.NormalizeAltName and inv:NormalizeAltName(recipient))
        or (type(recipient) == "string" and string.lower(recipient:match("^%s*(.-)%s*$") or ""))
        or ""
    if recipientLower == "" then
        return nil
    end
    local myKey = WGH.Compat.GetCharacterKey()
    local destKey = (inv and inv.ResolveAltCharKey and inv:ResolveAltCharKey(recipient)) or nil
    if not myKey or destKey == myKey then
        return nil
    end
    pendingOutgoingMail = {
        srcKey = myKey,
        destKey = destKey,
        recipientLower = recipientLower,
        hintCopper = (type(hintCopper) == "number" and hintCopper > 0) and hintCopper or 0,
        attachCount = (type(attachCount) == "number" and attachCount >= 0) and attachCount or 0,
        armedAt = nowExact or (GetTime and GetTime()) or time(),
    }
    return pendingOutgoingMail
end

function Ledger:OnMailSendInfoUpdate()
    stagedAttachCount = CountLiveSendMailAttachments()
end

function Ledger:OnMailFailed()
    pendingOutgoingMail = nil
end

function Ledger:InstallMailHooks()
    if not hooksecurefunc then
        return
    end
    local function onLootSlot(index)
        if WGH:IsModuleEnabled("Ledger") and type(index) == "number" then
            self:InspectSingleMail(index)
        end
    end
    if TakeInboxMoney then
        hooksecurefunc("TakeInboxMoney", onLootSlot)
    end
    if TakeInboxItem then
        hooksecurefunc("TakeInboxItem", onLootSlot)
    end
    if AutoLootMailItem then
        hooksecurefunc("AutoLootMailItem", onLootSlot)
    end
    if SetSendMailMoney then
        hooksecurefunc("SetSendMailMoney", function(copper)
            stagedSendMailMoney = (type(copper) == "number" and copper > 0) and copper or 0
        end)
    end
    if SetSendMailCOD then
        hooksecurefunc("SetSendMailCOD", function(copper)
            stagedSendMailCOD = (type(copper) == "number" and copper > 0) and copper or 0
        end)
    end
    if SendMail then
        hooksecurefunc("SendMail", function(recipient)
            if not WGH:IsModuleEnabled("Ledger") then
                return
            end
            local isCOD = (stagedSendMailCOD > 0)
                or (GetSendMailCOD and ((GetSendMailCOD() or 0) > 0))
                or (SendMailCODButton and SendMailCODButton.GetChecked and SendMailCODButton:GetChecked() == true)
                or false

            local hintCopper = stagedSendMailMoney
            if hintCopper <= 0 and GetSendMailMoney then
                local liveMoney = GetSendMailMoney()
                if type(liveMoney) == "number" and liveMoney > 0 then
                    hintCopper = liveMoney
                end
            end
            if hintCopper <= 0 and SendMailMoney and MoneyInputFrame_GetCopper then
                local sendMoneyMode = (not SendMailSendMoneyButton)
                    or (not SendMailSendMoneyButton.GetChecked)
                    or (SendMailSendMoneyButton:GetChecked() == true)
                if sendMoneyMode then
                    local uiMoney = MoneyInputFrame_GetCopper(SendMailMoney)
                    if type(uiMoney) == "number" and uiMoney > 0 then
                        hintCopper = uiMoney
                    end
                end
            end

            local liveAttach = CountLiveSendMailAttachments()
            local attachCount = (stagedAttachCount > liveAttach) and stagedAttachCount or liveAttach

            stagedSendMailMoney = 0
            stagedSendMailCOD = 0
            stagedAttachCount = 0

            self:StageOutgoingMail(recipient, hintCopper, attachCount, isCOD)
        end)
    end
end

function Ledger:FindOpenAltTransferForMail(myKey, myFullLower, senderKey, money, wasReturned, claimedSet)
    local root = self:GetRootLedgerDB()
    local list = root and root.altTransfers
    if not list or not myKey or not money or money <= 0 then
        return nil
    end
    local cutoffTs = time() - (31 * 86400)
    for _, tr in ipairs(list) do
        if tr.recvTs == nil and not (claimedSet and claimedSet[tr]) and tr.copper == money and (tr.sendTs or 0) >= cutoffTs then
            if wasReturned then
                if tr.srcKey == myKey then
                    return tr
                end
            else
                local destMatches = (tr.destKey == myKey)
                    or (tr.destKey == nil and myFullLower and myFullLower ~= "" and tr.recipientLower == myFullLower)
                local srcMatches = (not senderKey) or (tr.srcKey == senderKey)
                if destMatches and srcMatches and tr.srcKey ~= myKey then
                    if tr.destKey == nil then
                        tr.destKey = myKey
                    end
                    return tr
                end
            end
        end
    end
    return nil
end

function Ledger:ReconcileAltMailMoneyDelta(delta, snapTs, nowExact)
    nowExact = nowExact or (GetTime and GetTime()) or snapTs
    local matched = false

    -- 1. Outgoing SendMail -> PLAYER_MONEY negative delta
    if delta < 0 and pendingOutgoingMail then
        if (nowExact - (pendingOutgoingMail.armedAt or 0)) <= 8.0 then
            local spent = -delta
            local hint = pendingOutgoingMail.hintCopper or 0
            local expectedPostage = 30 * math.max(1, pendingOutgoingMail.attachCount or 0)
            local mailedCopper = nil
            if hint > 0 and spent >= hint and (spent - hint) <= 1000 then
                mailedCopper = hint
            elseif hint <= 0 and spent > 360 and spent > expectedPostage then
                -- Wallet-delta capture when SetSendMailMoney was bypassed (>360c exceeds max 12-item 0-gold postage)
                mailedCopper = spent - expectedPostage
            end
            if mailedCopper and mailedCopper > 0 then
                self:CommitAltTransfer(
                    pendingOutgoingMail.srcKey,
                    pendingOutgoingMail.destKey,
                    pendingOutgoingMail.recipientLower,
                    mailedCopper,
                    snapTs
                )
                pendingOutgoingMail = nil
                matched = true
            end
        else
            pendingOutgoingMail = nil
        end

    -- 2. Incoming Inbox Loot -> PLAYER_MONEY positive delta (persists across MAIL_CLOSED & OpenAllMail!)
    elseif delta > 0 then
        for tr, armedAt in pairs(armedLootTransfers) do
            if (nowExact - armedAt) > POST_CLOSE_RECONCILE_SEC or tr.recvTs ~= nil then
                armedLootTransfers[tr] = nil
            end
        end

        local remGain = delta

        -- Priority A: Transfers explicitly armed by pre-loot slot inspection (exact-amount match first, then oldest)
        local armedList = nil
        for tr in pairs(armedLootTransfers) do
            armedList = armedList or {}
            armedList[#armedList + 1] = tr
        end
        if armedList then
            table.sort(armedList, function(a, b)
                local aExact = (a.copper == remGain)
                local bExact = (b.copper == remGain)
                if aExact ~= bExact then return aExact end
                return (a.sendTs or 0) < (b.sendTs or 0)
            end)
            for _, tr in ipairs(armedList) do
                if tr.recvTs == nil and remGain >= tr.copper then
                    tr.recvTs = snapTs
                    remGain = remGain - tr.copper
                    armedLootTransfers[tr] = nil
                    matched = true
                end
            end
        end

        -- Priority B: Active or just-closed (<15s) mailbox session delta reconciliation
        -- (Handles OpenAllMail slot shifts, coalesced AH + alt loot ticks, Postal, TSM, etc.)
        local inMailWindow = (MailFrame and MailFrame:IsShown()) or ((nowExact - lastMailSessionExact) <= POST_CLOSE_RECONCILE_SEC)
        if remGain > 0 and inMailWindow then
            local ahDeduction = ((nowExact - recentAHSaleLootExact) <= 3.0) and recentAHSaleLootCopper or 0
            local unexplainedGain = math.max(0, remGain - ahDeduction)
            if recentAHSaleLootCopper > 0 and (nowExact - recentAHSaleLootExact) <= 3.0 then
                recentAHSaleLootCopper = math.max(0, recentAHSaleLootCopper - math.min(remGain, recentAHSaleLootCopper))
            end

            local root = self:GetRootLedgerDB()
            local list = root and root.altTransfers
            if list then
                local myKey = WGH.Compat.GetCharacterKey()
                local inv = WGH:GetModule("Inventory")
                local fullName = WGH.Compat.GetCharacterNames()
                local myFullLower = (inv and inv.NormalizeAltName and inv:NormalizeAltName(fullName)) or ""
                local cutoffTs = snapTs - (31 * 86400)

                for pass = 1, 2 do
                    for _, tr in ipairs(list) do
                        local requireSeen = (pass == 1)
                        if tr.recvTs == nil and (tr.sendTs or 0) >= cutoffTs and (not requireSeen or tr.seenInInbox == true) then
                            local isMine = (tr.destKey == myKey)
                                or (tr.destKey == nil and myFullLower ~= "" and tr.recipientLower == myFullLower and tr.srcKey ~= myKey)
                            if isMine then
                                if remGain == tr.copper or (unexplainedGain >= tr.copper and remGain >= tr.copper) then
                                    tr.destKey = myKey
                                    tr.recvTs = snapTs
                                    remGain = remGain - tr.copper
                                    unexplainedGain = math.max(0, unexplainedGain - tr.copper)
                                    armedLootTransfers[tr] = nil
                                    matched = true
                                end
                            end
                        end
                    end
                    if remGain <= 0 then break end
                end
            end
        end
    end

    return matched
end

-- Self-healing invariant: if a full idle inbox scan shows a previously seen open transfer for `myKey` is gone,
-- close its `recvTs` against `myKey`'s Net Worth step (or `nowTs`) so it can never get stuck open!
function Ledger:SelfHealDisappearedInboxTransfers(myKey, presentSet, nowTs, nowExact)
    local root = self:GetRootLedgerDB()
    local list = root and root.altTransfers
    if not list or not myKey then
        return 0
    end
    nowTs = nowTs or time()
    nowExact = nowExact or (GetTime and GetTime()) or nowTs
    local mySeries = root.netWorth and root.netWorth[myKey] or nil
    local healed = 0

    for _, tr in ipairs(list) do
        if tr.recvTs == nil and tr.destKey == myKey and tr.seenInInbox == true and not (presentSet and presentSet[tr]) then
            local armedAt = armedLootTransfers[tr]
            local stillInFlight = armedAt and ((nowExact - armedAt) <= 4.0)
            if not stillInFlight then
                local bestTs = nil
                if type(mySeries) == "table" and #mySeries >= 2 then
                    for i = #mySeries, 2, -1 do
                        local pt = mySeries[i]
                        local prev = mySeries[i - 1]
                        if (pt.ts or 0) < (tr.sendTs or 0) then
                            break
                        end
                        if ((pt.gold or 0) - (prev.gold or 0)) >= tr.copper then
                            bestTs = pt.ts
                            break
                        end
                    end
                end
                tr.recvTs = bestTs or nowTs
                armedLootTransfers[tr] = nil
                healed = healed + 1
            end
        end
    end
    return healed
end

--------------------------------------------------------------------------------
-- PASSIVE MAILBOX INVOICE PARSER & DEDUPLICATION
--------------------------------------------------------------------------------
local function ParseSubjectWithGlobal(subject, globalFmt, fallbackPrefix)
    if type(subject) ~= "string" or subject == "" then
        return nil, nil
    end
    local payload = nil
    if type(globalFmt) == "string" then
        local pat = compiledSubjectPatterns[globalFmt]
        if not pat then
            pat = "^" .. globalFmt:gsub("([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1"):gsub("%%%%s", "(.+)") .. "$"
            compiledSubjectPatterns[globalFmt] = pat
        end
        payload = subject:match(pat)
    end
    if not payload and fallbackPrefix then
        payload = subject:match("^" .. fallbackPrefix .. "%s*(.+)$")
    end
    if not payload or payload == "" then
        return nil, nil
    end
    local baseName, qtyStr = payload:match("^(.-)%s*%((%d+)%)$")
    if baseName and baseName ~= "" and qtyStr then
        return baseName, tonumber(qtyStr) or 1
    end
    return payload, 1
end

function Ledger:ParseSoldSubject(subject)
    return ParseSubjectWithGlobal(subject, AUCTION_SOLD_MAIL_SUBJECT, "Auction successful:")
end

function Ledger:ParseWonSubject(subject)
    return ParseSubjectWithGlobal(subject, AUCTION_WON_MAIL_SUBJECT, "Auction won:")
end

function Ledger:ParseExpiredSubject(subject)
    return ParseSubjectWithGlobal(subject, AUCTION_EXPIRED_MAIL_SUBJECT, "Auction expired:")
end

function Ledger:ComputeSaleNetCopper(bid, buyout, deposit, consignment, headerMoney, count)
    count = (count and count > 0) and count or 1
    if headerMoney and headerMoney > 0 then
        if deposit and deposit > 0 and headerMoney > deposit then
            return headerMoney - deposit
        end
        return headerMoney
    end
    local gross = (buyout and buyout > 0) and buyout or (bid or 0)
    if gross and gross > 0 then
        if count > 1 and consignment and consignment > 0 and gross < (consignment * 10) then
            gross = gross * count
        end
        return math.max(0, gross - (consignment or 0))
    end
    return 0
end

function Ledger:ComputeBuyerPaidCopper(bid, buyout, count, isCommodity)
    count = (count and count > 0) and count or 1
    local raw = (buyout and buyout > 0) and buyout or (bid or 0)
    if raw <= 1 then
        return 0
    end
    if count > 1 and isCommodity then
        return raw * count
    end
    return raw
end

function Ledger:BuildMailDedupKey(prefix, nameOrID, count, copper, daysLeft, nowTs, occurrenceCounts)
    nowTs = nowTs or time()
    local expBucket = math.floor((nowTs + ((daysLeft or 0) * 86400)) / 120)
    local baseKey = string.format("%s|%s|%d|%d", tostring(prefix), tostring(nameOrID), count or 1, expBucket)
    local occ = (occurrenceCounts[baseKey] or 0) + 1
    occurrenceCounts[baseKey] = occ
    return baseKey .. "#" .. occ
end

function Ledger:ConsumeLiveBuyCredit(charDB, itemID, itemName, qty)
    local credits = charDB and charDB.liveBuyCredits
    if not credits then
        return false
    end
    qty = (qty and qty > 0) and qty or 1
    if itemID and (credits[itemID] or 0) >= qty then
        credits[itemID] = credits[itemID] - qty
        if credits[itemID] <= 0 then credits[itemID] = nil end
        if itemName and credits["name:" .. itemName] then
            credits["name:" .. itemName] = math.max(0, credits["name:" .. itemName] - qty)
            if credits["name:" .. itemName] <= 0 then credits["name:" .. itemName] = nil end
        end
        return true
    end
    local nKey = itemName and ("name:" .. itemName) or nil
    if nKey and (credits[nKey] or 0) >= qty then
        credits[nKey] = credits[nKey] - qty
        if credits[nKey] <= 0 then credits[nKey] = nil end
        return true
    end
    return false
end

function Ledger:OnMailShow()
    local E = WGH.Events
    E:Register("MAIL_CLOSED", self, self.OnMailClosed)
    E:Register("MAIL_INBOX_UPDATE", self, self.OnMailInboxUpdate)
    E:Register("MAIL_SEND_INFO_UPDATE", self, self.OnMailSendInfoUpdate)
    E:Register("MAIL_FAILED", self, self.OnMailFailed)
    initialMailScanNeeded = true
    stagedSendMailMoney = 0
    stagedSendMailCOD = 0
    stagedAttachCount = 0
    lastMailSessionExact = (GetTime and GetTime()) or time()
    if GetInboxNumItems and (GetInboxNumItems() or 0) > 0 then
        self:ScanMailboxPassive()
    end
end

function Ledger:OnMailClosed()
    local E = WGH.Events
    E:Unregister("MAIL_CLOSED", self)
    E:Unregister("MAIL_INBOX_UPDATE", self)
    E:Unregister("MAIL_SEND_INFO_UPDATE", self)
    E:Unregister("MAIL_FAILED", self)
    initialMailScanNeeded = false
    mailScanPending = false
    stagedSendMailMoney = 0
    stagedSendMailCOD = 0
    stagedAttachCount = 0
    -- Keep `armedLootTransfers` & `lastMailSessionExact` alive so server PLAYER_MONEY arriving after MAIL_CLOSED still reconciles!
    lastMailSessionExact = (GetTime and GetTime()) or time()
    WGH.Utils.Wipe(slotToOpenTransfer)
end

function Ledger:OnMailInboxUpdate()
    lastMailSessionExact = (GetTime and GetTime()) or time()
    if initialMailScanNeeded and GetInboxNumItems and (GetInboxNumItems() or 0) > 0 then
        initialMailScanNeeded = false
        self:ScanMailboxPassive()
        return
    end
    if IsOpenAllMailBusy() then
        return
    end
    if mailScanPending then
        return
    end
    mailScanPending = true
    WGH.Compat.After(0.35, function()
        mailScanPending = false
        if IsOpenAllMailBusy() then
            return
        end
        self:ScanMailboxPassive()
    end)
end

-- Backfills an open transfer from sender's Net Worth drop if an inbox mail wasn't observed at send time
local function EnsureBackfilledAltTransfer(self, srcKey, myKey, myFullLower, money, now, claimedSet)
    local existing = self:FindOpenAltTransferForMail(myKey, myFullLower, srcKey, money, false, claimedSet)
    if existing then
        return existing
    end
    local root = self:GetRootLedgerDB()
    local srcSeries = root and root.netWorth and root.netWorth[srcKey]
    local list = root and root.altTransfers or {}
    if not srcSeries or #srcSeries < 2 then
        return nil
    end
    local minSearchTs = now - (30 * 86400)
    for i = #srcSeries, 2, -1 do
        local pt = srcSeries[i]
        local prev = srcSeries[i - 1]
        local ts = pt and pt.ts or 0
        if ts < minSearchTs then
            break
        end
        local drop = (prev.gold or 0) - (pt.gold or 0)
        local postage = drop - money
        if postage >= 0 and postage <= 1000 then
            local alreadyUsed = false
            for _, tr in ipairs(list) do
                if tr.srcKey == srcKey and tr.sendTs and math.abs(tr.sendTs - ts) <= 2 then
                    alreadyUsed = true
                    break
                end
            end
            if not alreadyUsed then
                return self:CommitAltTransfer(srcKey, myKey, myFullLower, money, ts)
            end
        end
    end
    return nil
end

function Ledger:ProcessInboxEntry(i, charDB, now, occurrenceCounts, claimedSet, presentSet)
    slotToOpenTransfer[i] = nil
    local _, _, sender, subject, money, codAmount, daysLeft, hasItem, _, wasReturned = GetInboxHeaderInfo(i)
    local invoiceType, itemName, _, bid, buyout, deposit, consignment, _, _, _, count = GetInboxInvoiceInfo(i)
    local isNotPlayerCOD = (not codAmount or codAmount == 0) and not wasReturned

    if not invoiceType and isNotPlayerCOD and subject then
        if money and money > 0 then
            local parsedName, parsedQty = self:ParseSoldSubject(subject)
            if parsedName then
                invoiceType = "seller"
                itemName = parsedName
                count = parsedQty
            end
        elseif hasItem then
            local wonName, wonQty = self:ParseWonSubject(subject)
            if wonName then
                invoiceType = "buyer"
                itemName = wonName
                count = wonQty
            end
        end
    end

    if not invoiceType and money and money > 0 and (not codAmount or codAmount == 0) then
        local inv = WGH:GetModule("Inventory")
        local senderKey = (type(sender) == "string" and inv and inv.ResolveAltCharKey) and inv:ResolveAltCharKey(sender) or nil
        local myKey = WGH.Compat.GetCharacterKey()
        local fullName = WGH.Compat.GetCharacterNames()
        local myFullLower = (inv and inv.NormalizeAltName and inv:NormalizeAltName(fullName)) or ""
        local tr = nil
        if wasReturned then
            tr = self:FindOpenAltTransferForMail(myKey, myFullLower, senderKey, money, true, claimedSet)
        elseif senderKey and myKey and senderKey ~= myKey then
            tr = EnsureBackfilledAltTransfer(self, senderKey, myKey, myFullLower, money, now, claimedSet)
        else
            tr = self:FindOpenAltTransferForMail(myKey, myFullLower, nil, money, false, claimedSet)
        end
        if tr then
            tr.seenInInbox = true
            slotToOpenTransfer[i] = tr
            if claimedSet then claimedSet[tr] = true end
            if presentSet then presentSet[tr] = true end
        end
    elseif invoiceType == "seller" and money and money > 0 then
        slotToOpenTransfer[i] = -money -- negative tag indicates AH sale header money on this slot
    end

    if invoiceType == "seller" then
        local saleQty = (count and count > 0) and count or 1
        if (not itemName or itemName == "") and subject then
            local parsedName, parsedQty = self:ParseSoldSubject(subject)
            itemName = parsedName or itemName
            if count == nil or count <= 1 then
                saleQty = parsedQty or saleQty
            end
        end
        local netCopper = self:ComputeSaleNetCopper(bid, buyout, deposit, consignment, money, saleQty)
        if netCopper > 0 and itemName and itemName ~= "" then
            local key = self:BuildMailDedupKey("seller", itemName, saleQty, netCopper, daysLeft, now, occurrenceCounts)
            if not charDB.seenMail[key] then
                charDB.seenMail[key] = now
                local itemID = self:ResolveItemIDByName(itemName, charDB)
                self:RecordEvent(charDB, "SALE", itemID, saleQty, netCopper, now, itemName)
            end
        end
    elseif invoiceType == "buyer" then
        local attachName, attachID, attachCount = WGH.Compat.GetInboxAttachmentInfo(i, 1)
        local itemID = attachID
        if attachCount and attachCount > 0 and (not count or count <= 1) then
            count = attachCount
        end
        if (not itemName or itemName == "") and attachName then
            itemName = attachName
        end
        if not itemID and itemName then
            itemID = self:ResolveItemIDByName(itemName, charDB)
        end
        local buyQty = (count and count > 0 and count <= 5000) and count or 1
        local key = self:BuildMailDedupKey("buyer", itemID or itemName, buyQty, 0, daysLeft, now, occurrenceCounts)
        if not charDB.seenMail[key] then
            charDB.seenMail[key] = now
            if not self:ConsumeLiveBuyCredit(charDB, itemID, itemName, buyQty) then
                local isComm = itemID and (WGH.Compat.IsItemCommodityCached(itemID) == true) or false
                local paidCopper = self:ComputeBuyerPaidCopper(bid, buyout, buyQty, isComm)
                if paidCopper <= 0 and itemID then
                    local pricing = WGH:GetModule("Pricing")
                    local estUnit = pricing and pricing:GetBestPrice(itemID) or nil
                    if estUnit and estUnit > 0 then
                        paidCopper = estUnit * buyQty
                    end
                end
                if paidCopper > 0 then
                    self:RecordEvent(charDB, "BUY", itemID, buyQty, paidCopper, now, itemName)
                end
            end
        end
    elseif isNotPlayerCOD and subject and hasItem then
        local parsedExpName, parsedExpQty = self:ParseExpiredSubject(subject)
        if parsedExpName then
            local attachName, attachID, attachCount = WGH.Compat.GetInboxAttachmentInfo(i, 1)
            local itemID = attachID
            local expName = (itemID and WGH.Compat.GetItemInfoCached(itemID)) or attachName or parsedExpName
            if not itemID and expName then
                itemID = self:ResolveItemIDByName(expName, charDB)
            end
            local expQty = (attachCount and attachCount > 0) and attachCount or (parsedExpQty or 1)
            if itemID or expName then
                local key = self:BuildMailDedupKey("EXP", itemID or expName, expQty, 0, daysLeft, now, occurrenceCounts)
                if not charDB.seenMail[key] then
                    charDB.seenMail[key] = now
                    self:RecordEvent(charDB, "EXPIRED", itemID, expQty, 0, now, expName)
                end
            end
        end
    end
end

function Ledger:InspectSingleMail(index)
    if not (GetInboxNumItems and GetInboxHeaderInfo and GetInboxInvoiceInfo) then
        return
    end
    local numItems = GetInboxNumItems() or 0
    if index < 1 or index > numItems then
        return
    end
    local charDB = self:GetCharLedgerDB()
    if not charDB then
        return
    end
    local now = time()
    local nowExact = (GetTime and GetTime()) or now
    lastMailSessionExact = nowExact

    local occurrenceCounts = {}
    local claimedSet = {}
    for i = 1, index do
        self:ProcessInboxEntry(i, charDB, now, occurrenceCounts, claimedSet, nil)
    end

    local slotTag = slotToOpenTransfer[index]
    if type(slotTag) == "table" and slotTag.recvTs == nil then
        armedLootTransfers[slotTag] = nowExact
        slotToOpenTransfer[index] = nil
    elseif type(slotTag) == "number" and slotTag < 0 then
        if (nowExact - recentAHSaleLootExact) > 3.0 then
            recentAHSaleLootCopper = 0
        end
        recentAHSaleLootCopper = recentAHSaleLootCopper + (-slotTag)
        recentAHSaleLootExact = nowExact
        slotToOpenTransfer[index] = nil
    end
end

function Ledger:ScanMailboxPassive()
    if not (MailFrame and MailFrame:IsShown()) then
        return
    end
    if not (GetInboxNumItems and GetInboxHeaderInfo and GetInboxInvoiceInfo) then
        return
    end
    local charDB = self:GetCharLedgerDB()
    if not charDB then
        return
    end

    local now = time()
    local nowExact = (GetTime and GetTime()) or now
    lastMailSessionExact = nowExact
    WGH.Utils.Wipe(slotToOpenTransfer)

    local numItems, totalItems = GetInboxNumItems()
    numItems = numItems or 0
    local occurrenceCounts = {}
    local claimedSet = {}
    local presentSet = {}

    for i = 1, numItems do
        self:ProcessInboxEntry(i, charDB, now, occurrenceCounts, claimedSet, presentSet)
    end

    if not IsOpenAllMailBusy() and (not totalItems or totalItems <= numItems) then
        local myKey = WGH.Compat.GetCharacterKey()
        if myKey then
            self:SelfHealDisappearedInboxTransfers(myKey, presentSet, now, nowExact)
        end
    end

    local cutoff = now - (35 * 86400)
    for k, ts in pairs(charDB.seenMail) do
        if ts < cutoff then
            charDB.seenMail[k] = nil
        end
    end

    self:RecordNetWorthSnapshot(false)
end
