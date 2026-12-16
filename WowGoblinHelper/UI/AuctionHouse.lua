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
local scanDirtiedBlizzBrowse = false
local shopPopBtn = nil

local BLIZZ_CONTENT_KEYS = {
    "BrowseResultsFrame",
    "CategoriesList",
    "SearchBar",
    "ItemBuyFrame",
    "CommoditiesBuyFrame",
    "ItemSellFrame",
    "CommoditiesSellFrame",
    "AuctionsFrame",
    "WoWTokenResults",
}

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
    self:HideOverlay(true)
    for _, btn in pairs(bottomTabs) do
        btn:Hide()
    end
end

function AH:OnAHShow()
    RegisterAHSessionEvents(self)
    scanDirtiedBlizzBrowse = false
    if self.ResetGuardSession then
        self:ResetGuardSession(true)
    end
    if self.ResetCancelTracking then
        self:ResetCancelTracking()
    end
    self:EnsureAttachedUI()
    self:UpdateShoppingBadge()
    for _, btn in pairs(bottomTabs) do
        btn:Show()
    end
    self:HideOverlay(true)
    if self.WarmBagItemsForAH then
        self:WarmBagItemsForAH()
    end
end

function AH:OnAHClosed()
    UnregisterAHSessionEvents(self)
    scanDirtiedBlizzBrowse = false
    if self.ResetGuardSession then
        self:ResetGuardSession(true)
    end
    if self.ResetCancelTracking then
        self:ResetCancelTracking()
    end
    self:HideOverlay(true)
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
-- BLIZZARD TAB INTEGRATION & SHELL CONTAINER
--------------------------------------------------------------------------------
local function SetBlizzTabSelected(tabBtn, selected)
    if not tabBtn then
        return
    end
    if tabBtn.SetTabSelected then
        pcall(tabBtn.SetTabSelected, tabBtn, selected)
    elseif selected and PanelTemplates_SelectTab then
        pcall(PanelTemplates_SelectTab, tabBtn)
    elseif (not selected) and PanelTemplates_DeselectTab then
        pcall(PanelTemplates_DeselectTab, tabBtn)
    end
end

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

function AH:HideBlizzContent()
    if not AuctionHouseFrame then
        return
    end
    for _, key in ipairs(BLIZZ_CONTENT_KEYS) do
        local f = AuctionHouseFrame[key]
        if f and f.Hide then
            f:Hide()
        end
    end
    for _, blizzTab in ipairs(self:GetBlizzTabs()) do
        SetBlizzTabSelected(blizzTab, false)
    end
end

local function RefreshBlizzBrowseScroll(brf)
    if not brf or not brf.ItemList then
        return
    end
    if brf.ItemList.RefreshScrollFrame then
        pcall(brf.ItemList.RefreshScrollFrame, brf.ItemList)
    elseif brf.ItemList.DirtyScrollFrame then
        pcall(brf.ItemList.DirtyScrollFrame, brf.ItemList)
    end
end

function AH:EnsureBlizzTabVisible(clickedTab, skipScanReset)
    if not AuctionHouseFrame then
        return
    end
    local buyTab = AuctionHouseFrame.BuyTab or (AuctionHouseFrame.Tabs and AuctionHouseFrame.Tabs[1]) or AuctionHouseFrameTab1
    local sellTab = AuctionHouseFrame.SellTab or (AuctionHouseFrame.Tabs and AuctionHouseFrame.Tabs[2]) or AuctionHouseFrameTab2
    local auctionsTab = AuctionHouseFrame.AuctionsTab or (AuctionHouseFrame.Tabs and AuctionHouseFrame.Tabs[3]) or AuctionHouseFrameTab3

    local target = clickedTab or buyTab
    for _, t in ipairs(self:GetBlizzTabs()) do
        SetBlizzTabSelected(t, t == target)
    end

    if target == buyTab then
        if scanDirtiedBlizzBrowse and not skipScanReset then
            scanDirtiedBlizzBrowse = false
            local brf = AuctionHouseFrame.BrowseResultsFrame
            if brf and brf.Reset then
                pcall(brf.Reset, brf)
            end
        end
        local inItemBuy = (AuctionHouseFrame.ItemBuyFrame and AuctionHouseFrame.ItemBuyFrame:IsShown())
            or (AuctionHouseFrame.CommoditiesBuyFrame and AuctionHouseFrame.CommoditiesBuyFrame:IsShown())
        if not inItemBuy then
            if AuctionHouseFrame.CategoriesList then AuctionHouseFrame.CategoriesList:Show() end
            if AuctionHouseFrame.SearchBar then AuctionHouseFrame.SearchBar:Show() end
            local brf = AuctionHouseFrame.BrowseResultsFrame
            if brf then
                brf:Show()
                RefreshBlizzBrowseScroll(brf)
                WGH.Compat.After(0.15, function()
                    if brf:IsShown() then
                        RefreshBlizzBrowseScroll(brf)
                    end
                end)
            end
        end
    elseif target == sellTab then
        if self.WarmBagItemsForAH then
            self:WarmBagItemsForAH()
        end
        local csf = AuctionHouseFrame.CommoditiesSellFrame
        local isf = AuctionHouseFrame.ItemSellFrame
        local dm = AuctionHouseFrame.displayMode
        local modes = AuctionHouseFrameDisplayMode
        local wantComm = (modes and dm == modes.CommoditiesSell) or (csf and csf.GetItem and csf:GetItem() ~= nil)
        if wantComm and csf then
            if isf and isf.Hide then isf:Hide() end
            csf:Show()
            if AuctionHouseFrame.CommoditiesSellList and AuctionHouseFrame.CommoditiesSellList.Show then
                AuctionHouseFrame.CommoditiesSellList:Show()
            end
        elseif isf and not (csf and csf:IsShown()) then
            isf:Show()
            if AuctionHouseFrame.ItemSellList and AuctionHouseFrame.ItemSellList.Show then
                AuctionHouseFrame.ItemSellList:Show()
            end
        end
        if self.SyncAllSellFrameEvents then
            self:SyncAllSellFrameEvents()
        end
    elseif target == auctionsTab then
        if AuctionHouseFrame.AuctionsFrame then
            AuctionHouseFrame.AuctionsFrame:Show()
        end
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
            blizzTab:HookScript("OnClick", function(clicked)
                self:HideOverlay(true, clicked)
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

-- Restores the corresponding native Blizzard AH pane when Blizzard switches display modes while a WGH tab is open
function AH:OnNativeDisplayModeChanged(displayMode)
    if activeTab == nil and not self:IsContentShown() then
        return
    end
    if not AuctionHouseFrame then
        self:HideOverlay(false, nil, true)
        return
    end
    local buyTab = AuctionHouseFrame.BuyTab or (AuctionHouseFrame.Tabs and AuctionHouseFrame.Tabs[1]) or AuctionHouseFrameTab1
    local sellTab = AuctionHouseFrame.SellTab or (AuctionHouseFrame.Tabs and AuctionHouseFrame.Tabs[2]) or AuctionHouseFrameTab2
    local auctionsTab = AuctionHouseFrame.AuctionsTab or (AuctionHouseFrame.Tabs and AuctionHouseFrame.Tabs[3]) or AuctionHouseFrameTab3
    local modes = AuctionHouseFrameDisplayMode

    if modes and displayMode ~= nil then
        if displayMode == modes.Buy then
            self:HideOverlay(true, buyTab, true)
            return
        elseif displayMode == modes.CommoditiesSell then
            self:HideOverlay(false, nil, true)
            if sellTab then
                for _, t in ipairs(self:GetBlizzTabs()) do
                    SetBlizzTabSelected(t, t == sellTab)
                end
            end
            if AuctionHouseFrame.ItemSellFrame and AuctionHouseFrame.ItemSellFrame.Hide then
                AuctionHouseFrame.ItemSellFrame:Hide()
            end
            if AuctionHouseFrame.CommoditiesSellFrame and AuctionHouseFrame.CommoditiesSellFrame.Show then
                AuctionHouseFrame.CommoditiesSellFrame:Show()
            end
            if AuctionHouseFrame.CommoditiesSellList and AuctionHouseFrame.CommoditiesSellList.Show then
                AuctionHouseFrame.CommoditiesSellList:Show()
            end
            return
        elseif displayMode == modes.ItemSell then
            self:HideOverlay(false, nil, true)
            if sellTab then
                for _, t in ipairs(self:GetBlizzTabs()) do
                    SetBlizzTabSelected(t, t == sellTab)
                end
            end
            if AuctionHouseFrame.CommoditiesSellFrame and AuctionHouseFrame.CommoditiesSellFrame.Hide then
                AuctionHouseFrame.CommoditiesSellFrame:Hide()
            end
            if AuctionHouseFrame.ItemSellFrame and AuctionHouseFrame.ItemSellFrame.Show then
                AuctionHouseFrame.ItemSellFrame:Show()
            end
            if AuctionHouseFrame.ItemSellList and AuctionHouseFrame.ItemSellList.Show then
                AuctionHouseFrame.ItemSellList:Show()
            end
            return
        elseif displayMode == modes.Auctions then
            self:HideOverlay(true, auctionsTab, true)
            return
        elseif displayMode == modes.WoWToken then
            self:HideOverlay(false, nil, true)
            if buyTab then
                for _, t in ipairs(self:GetBlizzTabs()) do
                    SetBlizzTabSelected(t, t == buyTab)
                end
            end
            if AuctionHouseFrame.WoWTokenResults and AuctionHouseFrame.WoWTokenResults.Show then
                AuctionHouseFrame.WoWTokenResults:Show()
            end
            return
        end
    end

    self:HideOverlay(false, nil, true)
end

-- Called when Blizzard populates the Sell tab (e.g. right-clicking an item in bags while viewing Shopping / Deals or Canceling)
function AH:OnNativePostItem()
    if activeTab ~= nil or self:IsContentShown() then
        self:HideOverlay(false, nil, true)
    end
    if not AuctionHouseFrame or (AuctionHouseFrame.IsShown and not AuctionHouseFrame:IsShown()) then
        return
    end
    local sellTab = AuctionHouseFrame.SellTab or (AuctionHouseFrame.Tabs and AuctionHouseFrame.Tabs[2]) or AuctionHouseFrameTab2
    if sellTab then
        for _, t in ipairs(self:GetBlizzTabs()) do
            SetBlizzTabSelected(t, t == sellTab)
        end
    end
    local csf = AuctionHouseFrame.CommoditiesSellFrame
    local isf = AuctionHouseFrame.ItemSellFrame
    local csfShown = csf and csf.IsShown and csf:IsShown()
    local isfShown = isf and isf.IsShown and isf:IsShown()
    if not csfShown and not isfShown then
        if csf and csf.GetItem and csf:GetItem() ~= nil then
            csf:Show()
            if AuctionHouseFrame.CommoditiesSellList and AuctionHouseFrame.CommoditiesSellList.Show then
                AuctionHouseFrame.CommoditiesSellList:Show()
            end
        elseif isf and isf.GetItem and isf:GetItem() ~= nil then
            isf:Show()
            if AuctionHouseFrame.ItemSellList and AuctionHouseFrame.ItemSellList.Show then
                AuctionHouseFrame.ItemSellList:Show()
            end
        elseif isf and isf.Show then
            isf:Show()
        end
    end
end

function AH:HideOverlay(restoreBlizz, clickedTab, skipScanReset)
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
    if restoreBlizz then
        self:EnsureBlizzTabVisible(clickedTab, skipScanReset)
    end
end

function AH:SelectTab(tabKey)
    if not contentFrame then
        self:EnsureAttachedUI()
    end
    if not contentFrame then
        return
    end
    if not activeTab then
        self:HideBlizzContent()
    end
    if self.StopLiveQueue then
        self:StopLiveQueue()
    end
    activeTab = tabKey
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
    contentFrame:SetFrameLevel(AuctionHouseFrame:GetFrameLevel() + 50)
    contentFrame:EnableMouse(true)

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
                if self:IsContentShown() then
                    scanDirtiedBlizzBrowse = true
                end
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

    scanDirtiedBlizzBrowse = false
    self:HideOverlay(false, nil, true)

    -- Switch panes strictly via C widget Show/Hide + C_AuctionHouse.SendBrowseQuery (never call buyTab:Click() or
    -- SearchBar:StartSearch(), which run AuctionHouseFrame:SetDisplayMode tainted and taint ContainerFrameCombinedBags!)
    for _, key in ipairs(BLIZZ_CONTENT_KEYS) do
        local f = AuctionHouseFrame[key]
        if f and f.Hide then
            f:Hide()
        end
    end
    local buyTab = AuctionHouseFrame.BuyTab or (AuctionHouseFrame.Tabs and AuctionHouseFrame.Tabs[1]) or AuctionHouseFrameTab1
    for _, t in ipairs(self:GetBlizzTabs()) do
        SetBlizzTabSelected(t, t == buyTab)
    end
    if AuctionHouseFrame.CategoriesList then AuctionHouseFrame.CategoriesList:Show() end
    if AuctionHouseFrame.SearchBar then AuctionHouseFrame.SearchBar:Show() end
    if AuctionHouseFrame.BrowseResultsFrame then AuctionHouseFrame.BrowseResultsFrame:Show() end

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
    end
end
