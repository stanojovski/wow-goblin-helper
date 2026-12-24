local _, ns = ...
local WGH = ns.WGH

local Options = WGH:RegisterModule("Options", {})

local panelFrame = nil
local categoryID = nil

local LOGO_TEXTURE = WGH.MEDIA_LOGO or "Interface\\AddOns\\WowGoblinHelper\\Media\\Logo"

local BACKDROP_CARD = {
    bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark",
    edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
    tile = true,
    tileSize = 16,
    edgeSize = 12,
    insets = { left = 3, right = 3, top = 3, bottom = 3 },
}

local BAG_CLEANUP_CAP_OPTIONS = {
    { value = 2500,   label = "25 Silver" },
    { value = 5000,   label = "50 Silver" },
    { value = 10000,  label = "1 Gold (Default)" },
    { value = 20000,  label = "2 Gold" },
    { value = 30000,  label = "3 Gold" },
    { value = 50000,  label = "5 Gold" },
    { value = 100000, label = "10 Gold" },
    { value = 0,      label = "No Upper Barrier" },
}

local function FormatOptionLabel(primary, hint)
    if hint and hint ~= "" then
        return "|cfff2efe9" .. primary .. "|r  |cff96928a(" .. hint .. ")|r"
    end
    return "|cfff2efe9" .. primary .. "|r"
end

local function BuildBarteringOptions()
    local det = (WGH.Compat and WGH.Compat.DetectBarteringRank and WGH.Compat.DetectBarteringRank()) or 0
    return {
        { value = "AUTO", label = string.format("Auto (Detected: %d/2, -%d%%)", det, det * 5) },
        { value = 0,      label = "Force Rank 0/2 (0%)" },
        { value = 1,      label = "Force Rank 1/2 (-5%)" },
        { value = 2,      label = "Force Rank 2/2 (-10%)" },
    }
end

local function BuildMasterChefOptions()
    local det = (WGH.Compat and WGH.Compat.DetectMasterChefRank and WGH.Compat.DetectMasterChefRank()) or 0
    local hasCooking = (WGH.Compat and WGH.Compat.PlayerHasCooking and WGH.Compat.PlayerHasCooking()) or false
    local cookTag = hasCooking and "" or ", No Cooking"
    return {
        { value = "AUTO", label = string.format("Auto (Detected: %d/5, +%d%%%s)", det, det * 10, cookTag) },
        { value = 0,      label = "Force Rank 0/5 (0%)" },
        { value = 1,      label = "Force Rank 1/5 (+10% extra)" },
        { value = 2,      label = "Force Rank 2/5 (+20% extra)" },
        { value = 3,      label = "Force Rank 3/5 (+30% extra)" },
        { value = 4,      label = "Force Rank 4/5 (+40% extra)" },
        { value = 5,      label = "Force Rank 5/5 (+50% extra)" },
    }
end

local function CreateHeroHeader(parent)
    local hero = CreateFrame("Frame", nil, parent)
    hero:SetPoint("TOPLEFT", parent, "TOPLEFT", 14, -10)
    hero:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -14, -10)
    hero:SetHeight(114)

    local lockup = CreateFrame("Frame", nil, hero)
    lockup:SetPoint("TOP", hero, "TOP", 0, -2)
    lockup:SetSize(340, 52)

    local logo = lockup:CreateTexture(nil, "ARTWORK")
    logo:SetSize(50, 50)
    logo:SetPoint("LEFT", lockup, "LEFT", 0, 0)
    logo:SetTexture(LOGO_TEXTURE)

    local title = lockup:CreateFontString(nil, "ARTWORK", "GameFontNormalHuge")
    title:SetPoint("LEFT", logo, "RIGHT", 14, 0)
    if title.GetFont and title.SetFont then
        local fontPath, _, fontFlags = title:GetFont()
        if fontPath then
            title:SetFont(fontPath, 24, fontFlags or "")
        end
    end
    title:SetTextColor(0.96, 0.78, 0.32)
    title:SetText("WoW Goblin Helper")

    local function SyncLockupWidth()
        local tw = (title.GetUnboundedStringWidth and title:GetUnboundedStringWidth())
            or (title.GetStringWidth and title:GetStringWidth())
            or 230
        if tw < 120 then
            tw = 230
        end
        lockup:SetWidth(50 + 14 + math.ceil(tw))
    end
    SyncLockupWidth()
    lockup:SetScript("OnShow", SyncLockupWidth)

    local tagline = hero:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    tagline:SetPoint("TOP", lockup, "BOTTOM", 0, -6)
    if tagline.GetFont and tagline.SetFont then
        local fontPath, _, fontFlags = tagline:GetFont()
        if fontPath then
            tagline:SetFont(fontPath, 13, fontFlags or "")
        end
    end
    tagline:SetTextColor(0.90, 0.76, 0.42)
    tagline:SetText("Your gold-making companion for World of Warcraft: Forever.")

    local ver = hero:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    ver:SetPoint("TOP", tagline, "BOTTOM", 0, -5)
    ver:SetTextColor(0.64, 0.66, 0.70)
    ver:SetText("Version " .. tostring(WGH.version))

    -- Ornamental bronze-gold horizontal divider with center rotated-diamond texture accent
    local divider = CreateFrame("Frame", nil, hero)
    divider:SetPoint("TOP", ver, "BOTTOM", 0, -12)
    divider:SetSize(380, 12)

    local diamondOuter = divider:CreateTexture(nil, "ARTWORK")
    diamondOuter:SetSize(6, 6)
    diamondOuter:SetPoint("CENTER", divider, "CENTER", 0, 0)
    diamondOuter:SetColorTexture(0.86, 0.68, 0.28, 0.92)
    if diamondOuter.SetRotation then
        diamondOuter:SetRotation(math.rad(45))
    end

    local leftRule = divider:CreateTexture(nil, "ARTWORK")
    leftRule:SetHeight(1)
    leftRule:SetPoint("LEFT", divider, "LEFT", 0, 0)
    leftRule:SetPoint("RIGHT", diamondOuter, "LEFT", -9, 0)
    leftRule:SetColorTexture(0.68, 0.52, 0.22, 0.55)

    local rightRule = divider:CreateTexture(nil, "ARTWORK")
    rightRule:SetHeight(1)
    rightRule:SetPoint("LEFT", diamondOuter, "RIGHT", 9, 0)
    rightRule:SetPoint("RIGHT", divider, "RIGHT", 0, 0)
    rightRule:SetColorTexture(0.68, 0.52, 0.22, 0.55)

    return -130
end

local function CreateSectionCard(parent, yTop, titleText, subtitleText)
    local template = BackdropTemplateMixin and "BackdropTemplate" or nil
    local card = CreateFrame("Frame", nil, parent, template)
    card:SetPoint("TOPLEFT", parent, "TOPLEFT", 14, yTop)
    card:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -14, yTop)
    if card.SetBackdrop then
        card:SetBackdrop(BACKDROP_CARD)
        card:SetBackdropColor(0.07, 0.06, 0.05, 0.72)
        card:SetBackdropBorderColor(0.52, 0.41, 0.21, 0.78)
    end

    local headerBg = card:CreateTexture(nil, "BACKGROUND", nil, 1)
    headerBg:SetPoint("TOPLEFT", card, "TOPLEFT", 3, -3)
    headerBg:SetPoint("TOPRIGHT", card, "TOPRIGHT", -3, -3)
    headerBg:SetHeight(26)
    headerBg:SetColorTexture(0.20, 0.14, 0.06, 0.45)

    local headerSep = card:CreateTexture(nil, "ARTWORK")
    headerSep:SetPoint("TOPLEFT", headerBg, "BOTTOMLEFT", 0, 0)
    headerSep:SetPoint("TOPRIGHT", headerBg, "BOTTOMRIGHT", 0, 0)
    headerSep:SetHeight(1)
    headerSep:SetColorTexture(0.50, 0.39, 0.19, 0.45)

    local title = card:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    title:SetPoint("LEFT", headerBg, "LEFT", 11, 0)
    title:SetText("|cffffd100" .. titleText .. "|r")

    if subtitleText and subtitleText ~= "" then
        local sub = card:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        sub:SetPoint("RIGHT", headerBg, "RIGHT", -11, 0)
        sub:SetTextColor(0.62, 0.59, 0.54)
        sub:SetText(subtitleText)
    end

    card.cursorY = -36
    return card
end

local function FinalizeSectionCard(card, yTop)
    local totalHeight = math.abs(card.cursorY) + 10
    card:SetHeight(totalHeight)
    return yTop - totalHeight - 12
end

local function AddCardCheckbox(card, primaryLabel, hintText, getFn, setFn, opts)
    opts = opts or {}
    local indent = opts.indent or 0
    local cb = CreateFrame("CheckButton", nil, card, "UICheckButtonTemplate")
    cb:SetPoint("TOPLEFT", card, "TOPLEFT", 12 + indent, card.cursorY)
    cb.Text:SetFontObject("GameFontHighlight")
    cb.Text:SetText(FormatOptionLabel(primaryLabel, hintText))

    function cb:SetRowEnabled(enabled)
        local isOn = (enabled ~= false)
        if isOn then
            self:Enable()
            self:SetAlpha(1.0)
        else
            self:Disable()
            self:SetAlpha(0.42)
        end
    end

    cb:SetScript("OnShow", function(self)
        local val = getFn() and true or false
        self:SetChecked(val)
        if opts.onSync then
            opts.onSync(val)
        end
    end)
    cb:SetScript("OnClick", function(self)
        local val = self:GetChecked() and true or false
        setFn(val)
        if opts.onSync then
            opts.onSync(val)
        end
    end)

    card.cursorY = card.cursorY - 28
    return cb
end

local function AddCardDropdown(card, primaryLabel, hintText, width, itemsOrFn, getFn, setFn, opts)
    opts = opts or {}
    local indent = opts.indent or 0
    local rowY = card.cursorY - 2

    local lbl = card:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    lbl:SetPoint("TOPLEFT", card, "TOPLEFT", 16 + indent, rowY - 4)
    lbl:SetJustifyH("LEFT")
    lbl:SetText(FormatOptionLabel(primaryLabel, hintText))

    local dd = WGH.Widgets.CreateDropdown(card, width or 225, itemsOrFn, getFn, setFn)
    dd:SetPoint("TOPRIGHT", card, "TOPRIGHT", -14, rowY)

    local row = {
        label = lbl,
        dropdown = dd,
        SetRowEnabled = function(_, enabled)
            local isOn = (enabled ~= false)
            lbl:SetAlpha(isOn and 1.0 or 0.42)
            if dd.SetDropdownEnabled then
                dd:SetDropdownEnabled(isOn)
            end
        end,
    }

    card.cursorY = card.cursorY - 32
    return row
end

function Options:OnInit()
    WGH:RegisterSlashHandler("options", function()
        self:Open()
    end, "Open WoW Goblin Helper settings")

    if not CreateFrame then
        return
    end

    panelFrame = CreateFrame("Frame", "WowGoblinHelperOptionsPanel")
    panelFrame.name = "WoW Goblin Helper"

    local scrollFrame = CreateFrame("ScrollFrame", "WowGoblinHelperOptionsScrollFrame", panelFrame, "UIPanelScrollFrameTemplate")
    scrollFrame:SetPoint("TOPLEFT", panelFrame, "TOPLEFT", 0, -4)
    scrollFrame:SetPoint("BOTTOMRIGHT", panelFrame, "BOTTOMRIGHT", -28, 4)

    local content = CreateFrame("Frame", nil, scrollFrame)
    content:SetWidth(610)
    scrollFrame:SetScrollChild(content)

    scrollFrame:SetScript("OnSizeChanged", function(_, w)
        if type(w) == "number" and w > 240 then
            content:SetWidth(w)
        end
    end)

    scrollFrame:EnableMouseWheel(true)
    scrollFrame:SetScript("OnMouseWheel", function(self, delta)
        local cur = self:GetVerticalScroll()
        local maxScroll = self:GetVerticalScrollRange()
        local nextVal = math.max(0, math.min(maxScroll, cur - (delta * 36)))
        self:SetVerticalScroll(nextVal)
    end)

    local function invalidateDealsAndCrafts()
        local crafting = WGH:GetModule("Crafting")
        if crafting and crafting.InvalidateCostCache then crafting:InvalidateCostCache() end
        local arb = WGH:GetModule("Arbitrage")
        if arb and arb.InvalidateCache then arb:InvalidateCache() end
        local prof = WGH:GetModule("Professions")
        if prof then
            if prof.GetPanel and prof:GetPanel() and prof:GetPanel():IsShown() and prof.RefreshActiveTab then
                prof:RefreshActiveTab()
            end
            if prof.RefreshCurrentInlineRecipe then
                prof:RefreshCurrentInlineRecipe()
            end
        end
    end

    local function notifyBagCleanupSettings()
        local bc = WGH:GetModule("BagCleanup")
        if bc and bc.OnSettingsChanged then
            bc:OnSettingsChanged()
        end
    end

    local y = CreateHeroHeader(content)

    -- 1. General & Interface Card
    local generalCard = CreateSectionCard(content, y, "General & Interface", "Core windows, minimap & vendor tools")
    AddCardCheckbox(generalCard, "Show Minimap Button", "Ledger, Catalog, Shopping List, Gold/Hr & Options",
        function() return WGH.db.settings.minimap.show end,
        function(v)
            local mb = WGH:GetModule("MinimapButton")
            if mb then mb:SetShown(v) end
        end)
    AddCardCheckbox(generalCard, "Auto-Close Professions Helper", "Close when Blizzard profession window closes",
        function() return WGH.db.settings.professions.closeWithBlizzardFrame end,
        function(v) WGH.db.settings.professions.closeWithBlizzardFrame = v end)
    AddCardCheckbox(generalCard, "Show Vendor Sniper & 1-Click Queued Reagents", "Only offers vendor buys when cheaper than AH",
        function() return WGH.db.settings.merchant.showHelper ~= false end,
        function(v)
            local merch = WGH:GetModule("Merchant")
            if merch and merch.SetHelperShown then
                merch:SetHelperShown(v)
            else
                WGH.db.settings.merchant.showHelper = v
            end
        end)
    AddCardCheckbox(generalCard, "Manual Shopping / Deals Loading", "Require button click before loading Deals tab",
        function() return WGH.db.settings.deals and WGH.db.settings.deals.manualLoad == true end,
        function(v)
            WGH.db.settings.deals = WGH.db.settings.deals or {}
            WGH.db.settings.deals.manualLoad = v and true or false
            local ah = WGH:GetModule("AuctionHouse")
            if ah and ah.OnDealsManualModeChanged then
                ah:OnDealsManualModeChanged()
            end
        end)
    AddCardCheckbox(generalCard, "Use External Price Fallback", "Auctionator / TSM when no local scan exists",
        function() return WGH.db.settings.useExternalPrices end,
        function(v) WGH.db.settings.useExternalPrices = v end)
    y = FinalizeSectionCard(generalCard, y)

    -- 2. Legacy Perks Card
    local perksCard = CreateSectionCard(content, y, "Legacy Perks", "Forever Legacy Tree auto-detection")
    AddCardDropdown(perksCard, "Bartering Discount", "Vendor buy cost reduction", 225, BuildBarteringOptions,
        function()
            local m = WGH.db.settings.legacyBarteringMode
            if m == 0 or m == 1 or m == 2 then
                return m
            end
            return "AUTO"
        end,
        function(v)
            WGH.db.settings.legacyBarteringMode = v
            invalidateDealsAndCrafts()
        end)
    AddCardDropdown(perksCard, "Master Chef", "Extra Cooking output proc rank", 225, BuildMasterChefOptions,
        function()
            local m = WGH.db.settings.legacyMasterChefMode
            if type(m) == "number" and m >= 0 and m <= 5 then
                return math.floor(m)
            end
            return "AUTO"
        end,
        function(v)
            WGH.db.settings.legacyMasterChefMode = v
            invalidateDealsAndCrafts()
        end)
    y = FinalizeSectionCard(perksCard, y)

    -- 3. Bag Cleanup Helper Card (with indented auto-dimmed sub-options)
    local bagCard = CreateSectionCard(content, y, "Bag Cleanup Helper", "Lowest-value slot borders when normal bags are full")
    local greenChildCheck = nil
    local barrierChildRow = nil
    local function syncBagCleanupChildren(isEnabled)
        if greenChildCheck then
            greenChildCheck:SetRowEnabled(isEnabled)
        end
        if barrierChildRow then
            barrierChildRow:SetRowEnabled(isEnabled)
        end
    end

    AddCardCheckbox(bagCard, "Highlight Up to 10 Lowest-Value Slots", "Active only when normal bags have 0 free slots",
        function()
            return not (WGH.db.settings.bagCleanup and WGH.db.settings.bagCleanup.enabled == false)
        end,
        function(v)
            WGH.db.settings.bagCleanup = WGH.db.settings.bagCleanup or {}
            WGH.db.settings.bagCleanup.enabled = v and true or false
            notifyBagCleanupSettings()
        end,
        { onSync = syncBagCleanupChildren })

    greenChildCheck = AddCardCheckbox(bagCard, "Allow Unbound Green (Uncommon) Drops", "Include BoE greens as cleanup candidates",
        function()
            return (WGH.db.settings.bagCleanup and WGH.db.settings.bagCleanup.includeUncommon == true) or false
        end,
        function(v)
            WGH.db.settings.bagCleanup = WGH.db.settings.bagCleanup or {}
            WGH.db.settings.bagCleanup.includeUncommon = v and true or false
            notifyBagCleanupSettings()
        end,
        { indent = 22 })

    barrierChildRow = AddCardDropdown(bagCard, "Max Stack Value Barrier", "Never highlight stacks above this value", 215, BAG_CLEANUP_CAP_OPTIONS,
        function()
            local c = WGH.db.settings.bagCleanup and WGH.db.settings.bagCleanup.maxStackCopper
            if type(c) == "number" and c >= 0 then
                return math.floor(c)
            end
            return 10000
        end,
        function(v)
            WGH.db.settings.bagCleanup = WGH.db.settings.bagCleanup or {}
            WGH.db.settings.bagCleanup.maxStackCopper = v
            notifyBagCleanupSettings()
        end,
        { indent = 22 })
    y = FinalizeSectionCard(bagCard, y)

    -- 4. Optional Tooltip Info Card
    local tooltipCard = CreateSectionCard(content, y, "Tooltip Information", "Extra market & alt lines on item tooltips")
    AddCardCheckbox(tooltipCard, "Show Neutral AH Prices", "Booty Bay / Tanaris / Everlook",
        function() return WGH.db.settings.tooltips.showNeutralAH end,
        function(v) WGH.db.settings.tooltips.showNeutralAH = v end)
    AddCardCheckbox(tooltipCard, "Show Expected Disenchant Value", "Hold Shift on item for full roll odds",
        function() return WGH.db.settings.tooltips.showDisenchantValue end,
        function(v) WGH.db.settings.tooltips.showDisenchantValue = v end)
    AddCardCheckbox(tooltipCard, "Show Owned (Realm) Count Across Alts", "Bags & bank breakdown across characters",
        function() return WGH.db.settings.tooltips.showAltInventory end,
        function(v) WGH.db.settings.tooltips.showAltInventory = v end)
    AddCardCheckbox(tooltipCard, "Show Personal Sale Rate", "Your historical AH sold/expired ratio",
        function() return WGH.db.settings.tooltips.showPersonalSaleRate end,
        function(v) WGH.db.settings.tooltips.showPersonalSaleRate = v end)
    AddCardCheckbox(tooltipCard, "Show Day-of-Week Price Hint", "Raid-night market cycle indicator",
        function() return WGH.db.settings.tooltips.showDayOfWeekHint end,
        function(v) WGH.db.settings.tooltips.showDayOfWeekHint = v end)
    AddCardCheckbox(tooltipCard, "Hold Shift to Show Full Stack Prices", "Multiply unit prices by hovered stack size",
        function() return WGH.db.settings.tooltips.showStackPrices end,
        function(v) WGH.db.settings.tooltips.showStackPrices = v end)
    y = FinalizeSectionCard(tooltipCard, y)

    content:SetHeight(math.abs(y) + 18)

    if Settings and Settings.RegisterCanvasLayoutCategory then
        local category = Settings.RegisterCanvasLayoutCategory(panelFrame, panelFrame.name)
        Settings.RegisterAddOnCategory(category)
        categoryID = category:GetID()
    elseif InterfaceOptions_AddCategory then
        InterfaceOptions_AddCategory(panelFrame)
    end
end

function Options:Open()
    WGH.Compat.OpenOptionsCategory(categoryID, panelFrame)
end
