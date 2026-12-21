local _, ns = ...
local WGH = ns.WGH

local Options = WGH:RegisterModule("Options", {})

local panelFrame = nil
local categoryID = nil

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

local function CreateCheckbox(parent, label, yOffset, getFn, setFn)
    local cb = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
    cb:SetPoint("TOPLEFT", 16, yOffset)
    cb.Text:SetText(label)
    cb.Text:SetFontObject("GameFontNormal")
    cb:SetScript("OnShow", function(self)
        self:SetChecked(getFn() and true or false)
    end)
    cb:SetScript("OnClick", function(self)
        setFn(self:GetChecked() and true or false)
    end)
    return cb
end

local function CreateDropdownRow(parent, label, yOffset, width, itemsOrFn, getFn, setFn)
    local lbl = parent:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    lbl:SetPoint("TOPLEFT", 22, yOffset - 4)
    lbl:SetText(label)

    local dd = WGH.Widgets.CreateDropdown(parent, width or 225, itemsOrFn, getFn, setFn)
    dd:SetPoint("TOPLEFT", 315, yOffset)
    return dd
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
    content:SetWidth(580)
    scrollFrame:SetScrollChild(content)

    scrollFrame:EnableMouseWheel(true)
    scrollFrame:SetScript("OnMouseWheel", function(self, delta)
        local cur = self:GetVerticalScroll()
        local maxScroll = self:GetVerticalScrollRange()
        local nextVal = math.max(0, math.min(maxScroll, cur - (delta * 36)))
        self:SetVerticalScroll(nextVal)
    end)

    local title = content:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", 16, -12)
    title:SetText("WoW Goblin Helper |cffaaaaaa(v" .. WGH.version .. ")|r")

    local subtitle = content:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    subtitle:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -6)
    subtitle:SetText("Gold-making toolkit for World of Warcraft: Forever. Customize optional behaviors below.")

    local y = -58
    local function addHeader(text)
        local h = content:CreateFontString(nil, "ARTWORK", "GameFontNormal")
        h:SetPoint("TOPLEFT", 16, y)
        h:SetText("|cffffd100" .. text .. "|r")
        y = y - 22
    end

    local function addCheck(label, getFn, setFn)
        CreateCheckbox(content, label, y, getFn, setFn)
        y = y - 28
    end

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

    addHeader("General & UI")
    addCheck("Show Minimap Button (Ledger, Shopping List, Gold/Hr Overlay & Options)",
        function() return WGH.db.settings.minimap.show end,
        function(v)
            local mb = WGH:GetModule("MinimapButton")
            if mb then mb:SetShown(v) end
        end)
    addCheck("Close Professions Helper When Profession Window Closes",
        function() return WGH.db.settings.professions.closeWithBlizzardFrame end,
        function(v) WGH.db.settings.professions.closeWithBlizzardFrame = v end)
    addCheck("Show Vendor Sniper & 1-Click Queued Reagents (When Cheaper Than AH)",
        function() return WGH.db.settings.merchant.showHelper ~= false end,
        function(v)
            local merch = WGH:GetModule("Merchant")
            if merch and merch.SetHelperShown then
                merch:SetHelperShown(v)
            else
                WGH.db.settings.merchant.showHelper = v
            end
        end)
    addCheck("Manual Shopping / Deals Loading (Require Button Click in Deals Tab)",
        function() return WGH.db.settings.deals and WGH.db.settings.deals.manualLoad == true end,
        function(v)
            WGH.db.settings.deals = WGH.db.settings.deals or {}
            WGH.db.settings.deals.manualLoad = v and true or false
            local ah = WGH:GetModule("AuctionHouse")
            if ah and ah.OnDealsManualModeChanged then
                ah:OnDealsManualModeChanged()
            end
        end)
    addCheck("Use External Price Fallback (Auctionator / TSM if installed)",
        function() return WGH.db.settings.useExternalPrices end,
        function(v) WGH.db.settings.useExternalPrices = v end)

    y = y - 10
    addHeader("Legacy Perks")
    CreateDropdownRow(content, "Legacy Tree — Bartering Discount:", y, 225, BuildBarteringOptions,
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
    y = y - 30
    CreateDropdownRow(content, "Legacy Tree — Master Chef (Cooking):", y, 225, BuildMasterChefOptions,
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
    y = y - 34

    addHeader("Optional Tooltip Info")
    addCheck("Show Neutral AH Prices (Booty Bay / Tanaris / Everlook)",
        function() return WGH.db.settings.tooltips.showNeutralAH end,
        function(v) WGH.db.settings.tooltips.showNeutralAH = v end)
    addCheck("Show Expected Disenchant Value (Hold Shift on Item for Roll Odds)",
        function() return WGH.db.settings.tooltips.showDisenchantValue end,
        function(v) WGH.db.settings.tooltips.showDisenchantValue = v end)
    addCheck("Show Owned (Realm) Count Across Alts",
        function() return WGH.db.settings.tooltips.showAltInventory end,
        function(v) WGH.db.settings.tooltips.showAltInventory = v end)
    addCheck("Show Personal Sale Rate",
        function() return WGH.db.settings.tooltips.showPersonalSaleRate end,
        function(v) WGH.db.settings.tooltips.showPersonalSaleRate = v end)
    addCheck("Show Day-of-Week Price Hint (Raid-Night Cycle)",
        function() return WGH.db.settings.tooltips.showDayOfWeekHint end,
        function(v) WGH.db.settings.tooltips.showDayOfWeekHint = v end)
    addCheck("Hold Shift to Show Full Stack Prices",
        function() return WGH.db.settings.tooltips.showStackPrices end,
        function(v) WGH.db.settings.tooltips.showStackPrices = v end)

    content:SetHeight(math.abs(y) + 28)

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
