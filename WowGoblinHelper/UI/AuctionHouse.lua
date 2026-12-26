local _, ns = ...
local WGH = ns.WGH

local AH = WGH:RegisterModule("AuctionHouse", {})
AH.views = {}

local contentFrame = nil
local activeTab = nil -- nil when a native Blizzard tab is active; "DEALS" | "CANCEL" otherwise
local bottomTabs = {}
local blizzTabProxies = {}
local hookedTabs = {}
local displayModeHooked = false
local pendingRefresh = false
local shopPopBtn = nil
local headerScanBtn = nil
local headerQuickBtn = nil
local titleMaskFrame = nil
local titleMaskText = nil
local bodyMouseShield = nil
local footerMaskFrame = nil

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

local TAB_WINDOW_TITLES = {
    DEALS  = "Shopping / Deals",
    CANCEL = "Canceling",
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
    if (issecretvalue and issecretvalue(msg)) or type(msg) ~= "string" then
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
    btn:SetFrameLevel(math.max(2, (parent:GetFrameLevel() or 1) + 2))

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
    btn.hl = hl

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
        if AuctionHouseFrame.TabSystem and type(AuctionHouseFrame.TabSystem.tabs) == "table" then
            for _, t in ipairs(AuctionHouseFrame.TabSystem.tabs) do add(t) end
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

function AH:PopulateOverlayIgnoreSet(ignore)
    if contentFrame then ignore[contentFrame] = true end
    for _, btn in pairs(bottomTabs) do
        ignore[btn] = true
    end
    for _, proxy in pairs(blizzTabProxies) do
        ignore[proxy] = true
    end
end

local function SetBlizzOverlaySilenced(silenced)
    if not AuctionHouseFrame then
        return
    end
    local targetAlpha = silenced and 0 or 1
    for _, key in ipairs(BLIZZ_CONTENT_KEYS) do
        local pane = AuctionHouseFrame[key]
        if pane and pane.SetAlpha then
            pane:SetAlpha(targetAlpha)
        end
    end
    local af = AuctionHouseFrame.AuctionsFrame
    if af and af.CancelAuctionButton and af.CancelAuctionButton.SetAlpha then
        af.CancelAuctionButton:SetAlpha(targetAlpha)
    end
    local titleFS = AH.ResolveBlizzTitleRegion and AH.ResolveBlizzTitleRegion(AuctionHouseFrame) or nil
    if titleFS and titleFS.SetAlpha then
        titleFS:SetAlpha(targetAlpha)
    end
end

local function RestoreBlizzTabAlphas(self)
    for _, proxy in pairs(blizzTabProxies) do
        proxy:Hide()
    end
    for _, tab in ipairs(self:GetBlizzTabs()) do
        if tab and tab.SetAlpha then
            if not tab.GetAlpha or tab:GetAlpha() < 0.99 then
                tab:SetAlpha(1)
            end
        end
    end
end

local function SyncBottomTabLayering(self, ahFrame)
    local nineLvl = (ahFrame and ahFrame.NineSlice and ahFrame.NineSlice.GetFrameLevel and ahFrame.NineSlice:GetFrameLevel()) or nil
    local anchorTab = self:GetLastBlizzardTab()
    local baseStrata = (anchorTab and anchorTab.GetFrameStrata and anchorTab:GetFrameStrata())
        or (ahFrame and ahFrame.GetFrameStrata and ahFrame:GetFrameStrata())
        or "MEDIUM"
    local baseTabLvl = (anchorTab and anchorTab.GetFrameLevel and anchorTab:GetFrameLevel())
        or ((ahFrame and ahFrame.GetFrameLevel and ahFrame:GetFrameLevel() or 1) + 1)
    local safeTabLvl = nineLvl and math.min(baseTabLvl + 1, math.max(1, nineLvl - 4)) or (baseTabLvl + 1)
    for _, btn in pairs(bottomTabs) do
        if btn.SetFrameStrata then
            btn:SetFrameStrata(baseStrata)
        end
        if btn.SetFrameLevel then
            btn:SetFrameLevel(safeTabLvl)
        end
    end
    return nineLvl
end

local function SyncBlizzTabProxies(self, nineLvl)
    if not contentFrame or not AuctionHouseFrame then
        return
    end
    local ahLeft = AuctionHouseFrame.GetLeft and AuctionHouseFrame:GetLeft() or nil
    local ahBottom = AuctionHouseFrame.GetBottom and AuctionHouseFrame:GetBottom() or nil
    local ahStrata = (AuctionHouseFrame.GetFrameStrata and AuctionHouseFrame:GetFrameStrata()) or "MEDIUM"
    local tabs = self:GetBlizzTabs()

    for idx, tab in ipairs(tabs) do
        local proxy = blizzTabProxies[idx]
        if AH.IsBlizzTabVisuallySelected(tab, AuctionHouseFrame) then
            local tLeft = tab.GetLeft and tab:GetLeft() or nil
            local tTop = tab.GetTop and tab:GetTop() or nil
            local tWidth = (tab.GetWidth and tab:GetWidth()) or 88
            local labelText = (tab.Text and tab.Text.GetText and tab.Text:GetText())
                or (tab.GetText and tab:GetText())
                or ""

            if not proxy then
                proxy = CreateNativeStyleBottomTab(contentFrame, labelText, tWidth, function()
                    if PlaySound and SOUNDKIT and SOUNDKIT.IG_CHARACTER_INFO_TAB then
                        pcall(PlaySound, SOUNDKIT.IG_CHARACTER_INFO_TAB)
                    end
                    self:HideOverlay()
                end)
                blizzTabProxies[idx] = proxy
            end

            local tHeight = (tab.GetHeight and tab:GetHeight()) or 32
            if proxy.label then
                proxy.label:SetText(labelText)
            end
            local hasNativeArt = AH.ApplyNativeInactiveTabArt(proxy, tab)
            proxy:SetSize((tWidth and tWidth > 20) and tWidth or 88, hasNativeArt and math.max(26, tHeight) or 28)
            proxy:ClearAllPoints()
            if ahLeft and ahBottom and tLeft and tTop then
                proxy:SetPoint("TOPLEFT", AuctionHouseFrame, "BOTTOMLEFT", tLeft - ahLeft, tTop - ahBottom)
            else
                proxy:SetPoint("TOPLEFT", AuctionHouseFrame, "BOTTOMLEFT", 16 + ((idx - 1) * 92), 2)
            end

            -- Keep proxy at the exact native tab strata & tucked strictly BELOW NineSlice's bottom gold border!
            local tabStrata = (tab.GetFrameStrata and tab:GetFrameStrata()) or ahStrata
            local tabLvl = (tab.GetFrameLevel and tab:GetFrameLevel()) or 2
            local proxyLvl = nineLvl and math.min(tabLvl + 1, math.max(1, nineLvl - 3)) or (tabLvl + 1)
            if proxy.SetFrameStrata then
                proxy:SetFrameStrata(tabStrata)
            end
            if proxy.SetFrameLevel then
                proxy:SetFrameLevel(proxyLvl)
            end
            proxy:Show()

            -- Pure C++ Region:SetAlpha(0) hides the 35px golden glow lip without firing OnHide or writing any Lua key!
            if tab.SetAlpha then
                tab:SetAlpha(0)
            end
        else
            if proxy then
                proxy:Hide()
            end
            if tab.SetAlpha and (not tab.GetAlpha or tab:GetAlpha() < 0.99) then
                tab:SetAlpha(1)
            end
        end
    end
end

function AH:SyncOverlayChrome(tabKey)
    if not contentFrame or not AuctionHouseFrame then
        return
    end
    SetBlizzOverlaySilenced(true)

    local blizzTabs = self:GetBlizzTabs()
    local shellStrata, shellLevel, interactiveStrata, interactiveLevel, titleStrata, titleLevel =
        AH.ComputeOverlayLayering(AuctionHouseFrame, blizzTabs)

    -- Tier 1: Keep background shell strictly below PortraitContainer, NineSlice & CloseButton
    if contentFrame.SetFrameStrata then
        contentFrame:SetFrameStrata(shellStrata)
    end
    if contentFrame.SetFrameLevel then
        contentFrame:SetFrameLevel(shellLevel)
    end

    -- Tier 2: Raise interactive views (y <= -60, clear of portrait/borders), header buttons & transparent mouse shields
    -- strictly above 500-level Sell/Auctions widgets while preserving scrollbar (+12) & manual prompt (+15) offsets
    if bodyMouseShield then
        if bodyMouseShield.SetFrameStrata then
            bodyMouseShield:SetFrameStrata(interactiveStrata)
        end
        if bodyMouseShield.SetFrameLevel then
            bodyMouseShield:SetFrameLevel(math.max(shellLevel + 1, interactiveLevel - 1))
        end
        bodyMouseShield:Show()
    end

    for _, hdrBtn in ipairs({ headerScanBtn, headerQuickBtn, shopPopBtn }) do
        if hdrBtn then
            if hdrBtn.SetFrameStrata then
                hdrBtn:SetFrameStrata(interactiveStrata)
            end
            if hdrBtn.SetFrameLevel then
                hdrBtn:SetFrameLevel(interactiveLevel)
            end
        end
    end

    for _, view in pairs(self.views) do
        AH.ApplyFrameTreeLayer(view, interactiveStrata, interactiveLevel)
    end

    if titleMaskFrame then
        if titleMaskFrame.SetFrameStrata then
            titleMaskFrame:SetFrameStrata(titleStrata)
        end
        if titleMaskFrame.SetFrameLevel then
            titleMaskFrame:SetFrameLevel(titleLevel)
        end
        if titleMaskText then
            titleMaskText:SetText(TAB_WINDOW_TITLES[tabKey or activeTab] or "WoW Goblin Helper")
        end
        titleMaskFrame:Show()
    end

    if footerMaskFrame then
        local leftOff = 186
        local mf = AuctionHouseFrame.MoneyFrameBorder or AuctionHouseFrame.MoneyFrameInset or AuctionHouseFrame.MoneyFrame
        local ahLeft = AuctionHouseFrame.GetLeft and AuctionHouseFrame:GetLeft() or nil
        local mfRight = (mf and mf.GetRight and mf:GetRight()) or nil
        if ahLeft and mfRight and (mfRight - ahLeft) > 60 and (mfRight - ahLeft) < 400 then
            leftOff = math.max(180, math.ceil((mfRight - ahLeft) + 6))
        end
        footerMaskFrame:ClearAllPoints()
        footerMaskFrame:SetPoint("BOTTOMLEFT", AuctionHouseFrame, "BOTTOMLEFT", leftOff, 5)
        footerMaskFrame:SetPoint("BOTTOMRIGHT", AuctionHouseFrame, "BOTTOMRIGHT", -6, 5)
        footerMaskFrame:SetHeight(21)
        if footerMaskFrame.SetFrameStrata then
            footerMaskFrame:SetFrameStrata(interactiveStrata)
        end
        if footerMaskFrame.SetFrameLevel then
            footerMaskFrame:SetFrameLevel(interactiveLevel)
        end
        footerMaskFrame:Show()
    end

    local nineLvl = SyncBottomTabLayering(self, AuctionHouseFrame)
    SyncBlizzTabProxies(self, nineLvl)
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
        SyncBottomTabLayering(self, AuctionHouseFrame)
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
    SetBlizzOverlaySilenced(false)
    RestoreBlizzTabAlphas(self)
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
    contentFrame:Show()
    self:SyncOverlayChrome(tabKey)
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
    contentFrame:EnableMouse(true)
    if contentFrame.EnableMouseWheel then
        contentFrame:EnableMouseWheel(true)
        contentFrame:SetScript("OnMouseWheel", function() end)
    end

    -- Single solid seamless dark fill — Blizzard's real NineSlice gold borders, PortraitContainer, and CloseButton
    -- stay strictly above contentFrame while underlying Sell/Auctions panes are silenced via SetAlpha(0)!
    local bg = contentFrame:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(0.06, 0.05, 0.04, 1.0)

    local bottomBorder = contentFrame:CreateTexture(nil, "ARTWORK")
    bottomBorder:SetPoint("BOTTOMLEFT", contentFrame, "BOTTOMLEFT", 0, 0)
    bottomBorder:SetPoint("BOTTOMRIGHT", contentFrame, "BOTTOMRIGHT", 0, 0)
    bottomBorder:SetHeight(1)
    bottomBorder:SetColorTexture(0.45, 0.36, 0.20, 0.9)

    -- 100% transparent title text holder (renders directly on Blizzard's real textured wood/bronze title bar with zero box!)
    titleMaskFrame = CreateFrame("Frame", nil, contentFrame)
    titleMaskFrame:SetPoint("TOP", AuctionHouseFrame, "TOP", 0, -5)
    titleMaskFrame:SetSize(260, 17)
    titleMaskText = titleMaskFrame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    titleMaskText:SetPoint("CENTER", titleMaskFrame, "CENTER", 0, 0)

    -- 100% transparent body mouse shield below portrait/title-divider (y <= -60) so invisible alpha=0 500-level
    -- Sell/Auctions buttons never intercept mouse clicks even though contentFrame stays below PortraitContainer!
    bodyMouseShield = CreateFrame("Frame", nil, contentFrame)
    bodyMouseShield:SetPoint("TOPLEFT", AuctionHouseFrame, "TOPLEFT", 7, -60)
    bodyMouseShield:SetPoint("BOTTOMRIGHT", AuctionHouseFrame, "BOTTOMRIGHT", -7, 30)
    bodyMouseShield:EnableMouse(true)

    -- 100% transparent right-footer mouse blocker (blocks clicks on alpha=0 "Cancel Auction" while keeping Blizzard's stone footer intact!)
    footerMaskFrame = CreateFrame("Frame", nil, contentFrame)
    footerMaskFrame:SetPoint("BOTTOMLEFT", AuctionHouseFrame, "BOTTOMLEFT", 186, 5)
    footerMaskFrame:SetPoint("BOTTOMRIGHT", AuctionHouseFrame, "BOTTOMRIGHT", -6, 5)
    footerMaskFrame:SetHeight(21)
    footerMaskFrame:EnableMouse(true)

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
    headerScanBtn = scanBtn

    local quickScanBtn = WGH.Widgets.CreateButton(contentFrame, "Quick Scan (Mats)", 132, 22, function()
        local pricing = WGH:GetModule("Pricing")
        if pricing then
            pricing:StartQuickScan()
        end
    end)
    quickScanBtn:SetPoint("RIGHT", scanBtn, "LEFT", -6, 0)
    headerQuickBtn = quickScanBtn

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
