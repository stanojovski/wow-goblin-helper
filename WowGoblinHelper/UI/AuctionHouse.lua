local _, ns = ...
local WGH = ns.WGH

local AH = WGH:RegisterModule("AuctionHouse", {})
AH.views = {}

local contentFrame = nil
local activeTab = nil -- nil when a native Blizzard tab is active; "DEALS" | "CANCEL" otherwise
local bottomTabs = {}
local hookedTabs = {}
local displayModeHooked = false
local pendingRefresh = false
local shopPopBtn = nil

--------------------------------------------------------------------------------
-- LIFECYCLE & SHARED STATE ACCESSORS
--------------------------------------------------------------------------------
function AH:GetContentFrame()
    return contentFrame
end

function AH:GetActiveTab()
    return activeTab
end

function AH:IsContentShown()
    return contentFrame ~= nil and contentFrame:IsShown()
end

local function RegisterAHSessionEvents(self)
    local E = WGH.Events
    E:Register("AUCTION_HOUSE_CLOSED", self, self.OnAHClosed)
    E:Register("BAG_UPDATE_DELAYED", self, self.OnBagUpdate)
    E:Register("OWNED_AUCTIONS_UPDATED", self, self.OnOwnedAuctionsUpdated)
    E:Register("AUCTION_CANCELED", self, self.OnAuctionCanceled)
    E:Register("CHAT_MSG_SYSTEM", self, self.OnSystemChatMsg)
    E:Register("GET_ITEM_INFO_RECEIVED", self, self.OnItemInfoReceived)
    E:Register("ITEM_DATA_LOAD_RESULT", self, self.OnItemInfoReceived)
    E:Register("ITEM_KEY_ITEM_INFO_RECEIVED", self, self.OnItemKeyInfoReceived)
    E:Register("COMMODITY_SEARCH_RESULTS_UPDATED", self, self.OnLiveSearchResult)
    E:Register("ITEM_SEARCH_RESULTS_UPDATED", self, self.OnLiveSearchResult)
    E:Register("AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED", self, self.OnAHThrottleDropped)
    E:Register("AUCTION_HOUSE_THROTTLED_SYSTEM_READY", self, self.OnAHThrottleSystemReady)
    E:Register("UI_ERROR_MESSAGE", self, self.OnPostError)
    E:Register("AUCTION_HOUSE_SHOW_ERROR", self, self.OnPostError)
end

local function UnregisterAHSessionEvents(self)
    local E = WGH.Events
    E:Unregister("AUCTION_HOUSE_CLOSED", self)
    E:Unregister("BAG_UPDATE_DELAYED", self)
    E:Unregister("OWNED_AUCTIONS_UPDATED", self)
    E:Unregister("AUCTION_CANCELED", self)
    E:Unregister("CHAT_MSG_SYSTEM", self)
    E:Unregister("GET_ITEM_INFO_RECEIVED", self)
    E:Unregister("ITEM_DATA_LOAD_RESULT", self)
    E:Unregister("ITEM_KEY_ITEM_INFO_RECEIVED", self)
    E:Unregister("COMMODITY_SEARCH_RESULTS_UPDATED", self)
    E:Unregister("ITEM_SEARCH_RESULTS_UPDATED", self)
    E:Unregister("AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED", self)
    E:Unregister("AUCTION_HOUSE_THROTTLED_SYSTEM_READY", self)
    E:Unregister("UI_ERROR_MESSAGE", self)
    E:Unregister("AUCTION_HOUSE_SHOW_ERROR", self)
end

function AH:OnEnable()
    local E = WGH.Events
    E:Register("AUCTION_HOUSE_SHOW", self, self.OnAHShow)
    if AuctionHouseFrame then
        if self.GuardBlizzSellFrames then
            self:GuardBlizzSellFrames()
        end
        if AuctionHouseFrame.IsShown and AuctionHouseFrame:IsShown() then
            self:OnAHShow()
        end
    else
        E:Register("ADDON_LOADED", self, self.OnAddonLoaded)
    end
end

function AH:OnAddonLoaded(_, addonName)
    if addonName == "Blizzard_AuctionHouseUI" then
        WGH.Events:Unregister("ADDON_LOADED", self)
        if self.GuardBlizzSellFrames then
            self:GuardBlizzSellFrames()
        end
    end
end

function AH:OnItemKeyInfoReceived()
    if AuctionHouseFrame and AuctionHouseFrame:IsShown() and self.SyncAllSellFrameEvents then
        self:SyncAllSellFrameEvents()
    end
end

function AH:RecoverInFlightAHActions()
    if self.RecoverPendingEmptyingSlot then
        self:RecoverPendingEmptyingSlot()
    end
    if self.OnCancelFailed then
        self:OnCancelFailed()
    end
end

function AH:OnPostError()
    self:RecoverInFlightAHActions()
end

function AH:OnSystemChatMsg(_, msg)
    if type(msg) ~= "string" or (issecretvalue and issecretvalue(msg)) then
        return
    end
    local removedMsg = (type(ERR_AUCTION_REMOVED) == "string" and ERR_AUCTION_REMOVED ~= "") and ERR_AUCTION_REMOVED or "Auction canceled."
    if msg == removedMsg and self.OnAuctionCanceledSystemMsg then
        self:OnAuctionCanceledSystemMsg()
    end
end

function AH:OnDisable()
    WGH.Events:UnregisterAll(self)
    if self.ResetGuardSession then
        self:ResetGuardSession(false)
    end
    if self.ResetCancelTracking then
        self:ResetCancelTracking()
    end
    if self.ResetDealsVisitState then
        self:ResetDealsVisitState()
    end
    self:HideOverlay()
    for _, btn in pairs(bottomTabs) do
        btn:Hide()
    end
end

function AH:OnAHShow()
    RegisterAHSessionEvents(self)
    if self.ResetGuardSession then
        self:ResetGuardSession(true)
    end
    if self.ResetCancelTracking then
        self:ResetCancelTracking()
    end
    if self.ResetDealsVisitState then
        self:ResetDealsVisitState()
    end
    self:EnsureAttachedUI()
    self:UpdateShoppingBadge()
    for _, btn in pairs(bottomTabs) do
        btn:Show()
    end
    self:HideOverlay()
    if self.WarmBagItemsForAH then
        self:WarmBagItemsForAH()
    end
end

function AH:OnAHClosed()
    UnregisterAHSessionEvents(self)
    if self.ResetGuardSession then
        self:ResetGuardSession(true)
    end
    if self.ResetCancelTracking then
        self:ResetCancelTracking()
    end
    if self.ResetDealsVisitState then
        self:ResetDealsVisitState()
    end
    self:HideOverlay()
    for _, btn in pairs(bottomTabs) do
        btn:Hide()
    end
end

function AH:OnBagUpdate()
    if self.OnGuardBagUpdate then
        self:OnGuardBagUpdate()
    end
end

function AH:OnItemInfoReceived(_, _, success)
    if success and AuctionHouseFrame and AuctionHouseFrame:IsShown() and self.SyncAllSellFrameEvents then
        self:SyncAllSellFrameEvents()
    end
    if not success or not self:IsContentShown() or pendingRefresh then
        return
    end
    pendingRefresh = true
    WGH.Compat.After(0.25, function()
        pendingRefresh = false
        if not self:IsContentShown() then
            return
        end
        if activeTab == "DEALS" and self.RefreshDeals then
            self:RefreshDeals(false, true)
        elseif activeTab == "CANCEL" and self.RefreshCancelList then
            self:RefreshCancelList()
        end
    end)
end

--------------------------------------------------------------------------------
-- BLIZZARD TAB INTEGRATION & PURE ZERO-TAINT OVERLAY SHELL
--------------------------------------------------------------------------------
local BACKDROP_AH_TAB = {
    bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark",
    edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
    tile = true,
    tileSize = 16,
    edgeSize = 12,
    insets = { left = 2, right = 2, top = 2, bottom = 2 },
}

local function CreateNativeStyleBottomTab(parent, text, width, onClick)
    local template = BackdropTemplateMixin and "BackdropTemplate" or nil
    local btn = CreateFrame("Button", nil, parent, template)
    btn:SetSize(width or 100, 28)
    btn:SetFrameLevel(parent:GetFrameLevel() + 10)

    if btn.SetBackdrop then
        btn:SetBackdrop(BACKDROP_AH_TAB)
    end

    local label = btn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    label:SetPoint("CENTER", 0, 1)
    label:SetText(text)
    btn.label = label

    local hl = btn:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    hl:SetColorTexture(1, 0.82, 0, 0.14)

    function btn:SetActive(active)
        if active then
            if self.SetBackdropColor then
                self:SetBackdropColor(0.24, 0.17, 0.06, 0.98)
                self:SetBackdropBorderColor(0.95, 0.78, 0.25, 1)
            end
            self.label:SetTextColor(1, 0.94, 0.60)
        else
            if self.SetBackdropColor then
                self:SetBackdropColor(0.08, 0.07, 0.06, 0.92)
                self:SetBackdropBorderColor(0.45, 0.40, 0.30, 0.85)
            end
            self.label:SetTextColor(0.85, 0.75, 0.45)
        end
    end

    btn:SetActive(false)
    btn:SetScript("OnClick", onClick)
    return btn
end

function AH:GetLastBlizzardTab()
    if not AuctionHouseFrame then
        return nil
    end
    if AuctionHouseFrame.Tabs and #AuctionHouseFrame.Tabs > 0 then
        return AuctionHouseFrame.Tabs[#AuctionHouseFrame.Tabs]
    end
    return AuctionHouseFrame.AuctionsTab or AuctionHouseFrameTab3 or nil
end

function AH:GetBlizzTabs()
    local list = {}
    local seen = {}
    local function add(t)
        if t and not seen[t] then
            seen[t] = true
            list[#list + 1] = t
        end
    end
    if AuctionHouseFrame then
        if AuctionHouseFrame.Tabs then
            for _, t in ipairs(AuctionHouseFrame.Tabs) do add(t) end
        end
        add(AuctionHouseFrame.BuyTab)
        add(AuctionHouseFrame.SellTab)
        add(AuctionHouseFrame.AuctionsTab)
    end
    add(AuctionHouseFrameTab1)
    add(AuctionHouseFrameTab2)
    add(AuctionHouseFrameTab3)
    return list
end

local function SyncOverlayFrameLevel()
    if not contentFrame or not AuctionHouseFrame or not AuctionHouseFrame.GetFrameLevel then
        return
    end
    local baseLevel = AuctionHouseFrame:GetFrameLevel() or 1
    local targetLevel = baseLevel + 120
    local portrait = AuctionHouseFrame.PortraitContainer
    if portrait and portrait.GetFrameLevel then
        local pLevel = portrait:GetFrameLevel()
        if type(pLevel) == "number" and pLevel > (baseLevel + 75) and targetLevel >= (pLevel - 20) then
            targetLevel = pLevel - 25
        end
    end
    local closeBtn = AuctionHouseFrame.CloseButton
    if closeBtn and closeBtn.GetFrameLevel then
        local cLevel = closeBtn:GetFrameLevel()
        if type(cLevel) == "number" and cLevel > (baseLevel + 75) and targetLevel >= (cLevel - 20) then
            targetLevel = cLevel - 25
        end
    end
    contentFrame:SetFrameLevel(math.max(baseLevel + 50, targetLevel))
end

local function ClearNativeSearchFocus()
    local sb = AuctionHouseFrame and AuctionHouseFrame.SearchBar and AuctionHouseFrame.SearchBar.SearchBox or nil
    if sb and sb.HasFocus and sb:HasFocus() and sb.ClearFocus then
        sb:ClearFocus()
    end
end

function AH:EnsureAttachedUI()
    if not AuctionHouseFrame then
        return
    end
    if self.GuardBlizzSellFrames then
        self:GuardBlizzSellFrames()
    end

    if not bottomTabs.DEALS then
        local anchorTab = self:GetLastBlizzardTab()

        local tabDeals = CreateNativeStyleBottomTab(AuctionHouseFrame, "Shopping / Deals", 118, function()
            self:SelectTab("DEALS")
        end)
        if anchorTab then
            tabDeals:SetPoint("LEFT", anchorTab, "RIGHT", 6, 0)
        else
            tabDeals:SetPoint("TOPLEFT", AuctionHouseFrame, "BOTTOMLEFT", 260, 2)
        end
        bottomTabs.DEALS = tabDeals

        local tabCancel = CreateNativeStyleBottomTab(AuctionHouseFrame, "Canceling", 90, function()
            self:SelectTab("CANCEL")
        end)
        tabCancel:SetPoint("LEFT", tabDeals, "RIGHT", 4, 0)
        bottomTabs.CANCEL = tabCancel
    end

    if not contentFrame then
        self:BuildContentFrame()
    end

    for _, blizzTab in ipairs(self:GetBlizzTabs()) do
        if blizzTab and blizzTab.HookScript and not hookedTabs[blizzTab] then
            hookedTabs[blizzTab] = true
            blizzTab:HookScript("OnClick", function()
                self:HideOverlay()
            end)
        end
    end

    if not displayModeHooked and hooksecurefunc and type(AuctionHouseFrame.SetDisplayMode) == "function" then
        displayModeHooked = true
        hooksecurefunc(AuctionHouseFrame, "SetDisplayMode", function(_, displayMode)
            if activeTab ~= nil or self:IsContentShown() then
                self:OnNativeDisplayModeChanged(displayMode)
            end
        end)
    end
end

-- Dismisses ONLY our own WGH overlay when Blizzard switches display modes (never touches Blizzard child frames or tabs!)
function AH:OnNativeDisplayModeChanged()
    if activeTab ~= nil or self:IsContentShown() then
        self:HideOverlay()
    end
end

-- Dismisses ONLY our own WGH overlay when Blizzard populates the Sell tab from a bag right-click
function AH:OnNativePostItem()
    if activeTab ~= nil or self:IsContentShown() then
        self:HideOverlay()
    end
end

function AH:HideOverlay()
    if self.StopLiveQueue then
        self:StopLiveQueue()
    end
    activeTab = nil
    if contentFrame then
        contentFrame:Hide()
    end
    for _, btn in pairs(bottomTabs) do
        btn:SetActive(false)
    end
end

function AH:SelectTab(tabKey)
    if not contentFrame then
        self:EnsureAttachedUI()
    end
    if not contentFrame then
        return
    end
    ClearNativeSearchFocus()
    if self.StopLiveQueue then
        self:StopLiveQueue()
    end
    activeTab = tabKey
    SyncOverlayFrameLevel()
    contentFrame:Show()
    self:UpdateShoppingBadge()

    for key, btn in pairs(bottomTabs) do
        btn:SetActive(key == tabKey)
    end
    for key, view in pairs(self.views) do
        if key == tabKey then
            view:Show()
        else
            view:Hide()
        end
    end

    if tabKey == "DEALS" and self.RefreshDeals then
        self:RefreshDeals()
    elseif tabKey == "CANCEL" and self.QueryOwnedAuctions then
        self:QueryOwnedAuctions()
    end
end

function AH:UpdateShoppingBadge()
    if not shopPopBtn then
        return
    end
    local cq = WGH:GetModule("CraftingQueue")
    local totalCrafts = cq and cq.GetTotalQueuedCount and cq:GetTotalQueuedCount() or 0
    if totalCrafts > 0 then
        shopPopBtn:SetText(string.format("Shopping List (%d)", totalCrafts))
        if shopPopBtn.LockHighlight then shopPopBtn:LockHighlight() end
    else
        shopPopBtn:SetText("Shopping List")
        if shopPopBtn.UnlockHighlight then shopPopBtn:UnlockHighlight() end
    end
end

function AH:BuildContentFrame()
    contentFrame = CreateFrame("Frame", "WowGoblinHelperAHContent", AuctionHouseFrame)
    contentFrame:SetPoint("TOPLEFT", AuctionHouseFrame, "TOPLEFT", 6, -24)
    contentFrame:SetPoint("BOTTOMRIGHT", AuctionHouseFrame, "BOTTOMRIGHT", -6, 30)
    SyncOverlayFrameLevel()
    contentFrame:EnableMouse(true)
    if contentFrame.EnableMouseWheel then
        contentFrame:EnableMouseWheel(true)
        contentFrame:SetScript("OnMouseWheel", function() end)
    end

    local bg = contentFrame:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(0.06, 0.05, 0.04, 1.0)

    local bottomBorder = contentFrame:CreateTexture(nil, "ARTWORK")
    bottomBorder:SetPoint("BOTTOMLEFT", contentFrame, "BOTTOMLEFT", 0, 0)
    bottomBorder:SetPoint("BOTTOMRIGHT", contentFrame, "BOTTOMRIGHT", 0, 0)
    bottomBorder:SetHeight(1)
    bottomBorder:SetColorTexture(0.45, 0.36, 0.20, 0.9)

    contentFrame:Hide()

    local topTitle = contentFrame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    topTitle:SetPoint("TOPLEFT", 60, -11)
    topTitle:SetText("|cffffd100WoW Goblin Helper|r |cffdddddd— Integrated Auction House|r")

    local scanBtn = WGH.Widgets.CreateButton(contentFrame, "Full AH Scan", 118, 22, function()
        local pricing = WGH:GetModule("Pricing")
        if pricing then
            pricing:StartFullScan()
        end
    end)
    scanBtn:SetPoint("TOPRIGHT", -10, -7)

    local quickScanBtn = WGH.Widgets.CreateButton(contentFrame, "Quick Scan (Mats)", 132, 22, function()
        local pricing = WGH:GetModule("Pricing")
        if pricing then
            pricing:StartQuickScan()
        end
    end)
    quickScanBtn:SetPoint("RIGHT", scanBtn, "LEFT", -6, 0)

    shopPopBtn = WGH.Widgets.CreateButton(contentFrame, "Shopping List", 126, 22, function()
        local pop = WGH:GetModule("ShoppingPopout")
        if pop and pop.Toggle then
            pop:Toggle()
        end
    end)
    shopPopBtn:SetPoint("RIGHT", quickScanBtn, "LEFT", -6, 0)
    self:UpdateShoppingBadge()

    local pricing = WGH:GetModule("Pricing")
    if pricing and pricing.SetProgressCallback then
        pricing:SetProgressCallback(function(isScanning, mode, text)
            if isScanning then
                if self.IsLiveQueueActive and self:IsLiveQueueActive() then
                    self:StopLiveQueue()
                end
                if scanBtn:IsEnabled() then
                    scanBtn:SetEnabled(false)
                end
                if quickScanBtn:IsEnabled() then
                    quickScanBtn:SetEnabled(false)
                end
                if mode == "QUICK" then
                    quickScanBtn:SetText(text or "Scanning...")
                    scanBtn:SetText("Full AH Scan")
                else
                    scanBtn:SetText(text or "Scanning...")
                    quickScanBtn:SetText("Quick Scan (Mats)")
                end
            else
                scanBtn:SetEnabled(true)
                quickScanBtn:SetEnabled(true)
                scanBtn:SetText("Full AH Scan")
                quickScanBtn:SetText("Quick Scan (Mats)")
                -- Re-warm player's bag items in C++ CAuctionHouse cache immediately after scan completion!
                if self.WarmBagItemsForAH then
                    self:WarmBagItemsForAH()
                end
                if AuctionHouseFrame and AuctionHouseFrame:IsShown() and self.SyncAllSellFrameEvents then
                    self:SyncAllSellFrameEvents()
                end
                if self:IsContentShown() and activeTab == "DEALS" and self.RefreshDeals then
                    self:RefreshDeals(true)
                end
            end
        end)
    end

    if self.BuildDealsView then self:BuildDealsView() end
    if self.BuildCancelingView then self:BuildCancelingView() end
end

function AH:RunAHSearchByItem(itemID, itemName)
    if not (AuctionHouseFrame and AuctionHouseFrame:IsShown()) then
        WGH:Print("Open the Auction House to search.")
        return
    end

    if (not itemName or itemName == "") and itemID then
        itemName = WGH.Compat.GetItemInfo(itemID)
    end

    local pricing = WGH:GetModule("Pricing")
    if pricing and pricing:IsScanBusy() and pricing.OnExternalBrowseQuery then
        pricing:OnExternalBrowseQuery()
    end

    self:HideOverlay()

    -- Pure zero-taint AH search: hides only our own overlay, sets text via C++ EditBox:SetText, and queries via C_AuctionHouse.
    -- Never calls buyTab:Click(), SetTabSelected(), SetDisplayMode(), or Show()/Hide() on Blizzard AH panes!
    if itemName and itemName ~= "" then
        if AuctionHouseFrame.SearchBar and AuctionHouseFrame.SearchBar.SearchBox then
            AuctionHouseFrame.SearchBar.SearchBox:SetText(itemName)
        end
        if C_AuctionHouse and C_AuctionHouse.SendBrowseQuery then
            local priceSort = (Enum and Enum.AuctionHouseSortOrder and Enum.AuctionHouseSortOrder.Price) or 0
            C_AuctionHouse.SendBrowseQuery({
                searchString = itemName,
                sorts = { { sortOrder = priceSort, reverseSort = false } },
                filters = {},
            })
        end
        local brf = AuctionHouseFrame.BrowseResultsFrame
        if brf and brf.IsShown and not brf:IsShown() then
            WGH:Print("Search sent for |cffffd100" .. tostring(itemName) .. "|r — click the |cff44ff44Buy|r tab to view results.")
        end
    end
end
