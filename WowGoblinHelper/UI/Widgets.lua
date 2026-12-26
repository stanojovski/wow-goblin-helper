local _, ns = ...
local WGH = ns.WGH

local Widgets = {}
WGH.Widgets = Widgets

local BACKDROP_BLIZZARD = {
    bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark",
    edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Gold-Border",
    tile = true,
    tileSize = 32,
    edgeSize = 24,
    insets = { left = 6, right = 6, top = 6, bottom = 6 },
}

local BACKDROP_TAB = {
    bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark",
    edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
    tile = true,
    tileSize = 16,
    edgeSize = 12,
    insets = { left = 2, right = 2, top = 2, bottom = 2 },
}

local TOPLEVEL_PANEL_GLOBALS = {
    "WowGoblinHelperHubWindow",
    "WowGoblinHelperShoppingPopout",
    "WowGoblinHelperProfPanel",
    "WowGoblinHelperMerchantPanel",
}

function Widgets.RaisePanel(f)
    if not f then return end
    local maxLv = 10
    for i = 1, #TOPLEVEL_PANEL_GLOBALS do
        local sib = _G[TOPLEVEL_PANEL_GLOBALS[i]]
        if sib and sib ~= f and sib.IsShown and sib:IsShown() and sib.GetFrameLevel then
            local lv = sib:GetFrameLevel()
            if type(lv) == "number" and not WGH.Compat.IsSecretValue(lv) and lv > maxLv then
                maxLv = lv
            end
        end
    end
    if f.SetFrameLevel then
        f:SetFrameLevel(math.min(9000, maxLv + 40))
    end
    if f.Raise then
        f:Raise()
    end
end

function Widgets.CreatePanel(name, parent, width, height, hideTitleBar)
    local template = BackdropTemplateMixin and "BackdropTemplate" or nil
    local f = CreateFrame("Frame", name, parent, template)
    f:SetSize(width, height)
    -- Solid opaque dark fill behind UI-DialogBox-Background-Dark (whose .blp texture has ~72% alpha)
    local solidBg = f:CreateTexture(nil, "BACKGROUND", nil, -7)
    solidBg:SetPoint("TOPLEFT", f, "TOPLEFT", 5, -5)
    solidBg:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -5, 5)
    solidBg:SetColorTexture(0.06, 0.05, 0.04, 0.99)
    f.solidBg = solidBg
    if f.SetBackdrop then
        f:SetBackdrop(BACKDROP_BLIZZARD)
        f:SetBackdropColor(0.08, 0.06, 0.05, 0.98)
        f:SetBackdropBorderColor(0.85, 0.72, 0.42, 0.95)
    end
    if not hideTitleBar then
        local bar = f:CreateTexture(nil, "ARTWORK")
        bar:SetPoint("TOPLEFT", f, "TOPLEFT", 6, -6)
        bar:SetPoint("TOPRIGHT", f, "TOPRIGHT", -6, -6)
        bar:SetHeight(24)
        bar:SetColorTexture(0.18, 0.12, 0.06, 0.92)
        f.titleBar = bar

        local sep = f:CreateTexture(nil, "ARTWORK")
        sep:SetPoint("TOPLEFT", bar, "BOTTOMLEFT", 0, 0)
        sep:SetPoint("TOPRIGHT", bar, "BOTTOMRIGHT", 0, 0)
        sep:SetHeight(1)
        sep:SetColorTexture(0.55, 0.44, 0.22, 0.85)
    end
    f:EnableMouse(true)
    if parent == UIParent and f.SetToplevel then
        f:SetToplevel(true)
    end
    if name and name ~= "" and parent == UIParent and WGH.Utils and WGH.Utils.RegisterSpecialFrame then
        WGH.Utils.RegisterSpecialFrame(name)
    end
    return f
end

function Widgets.CreateButton(parent, text, width, height, onClick)
    local btn = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    btn:SetSize(width or 100, height or 22)
    btn:SetText(text or "")
    if onClick then
        btn:SetScript("OnClick", onClick)
    end
    return btn
end

function Widgets.CreateTabButton(parent, text, width, onClick)
    local template = BackdropTemplateMixin and "BackdropTemplate" or nil
    local btn = CreateFrame("Button", nil, parent, template)
    btn:SetSize(width or 110, 26)

    if btn.SetBackdrop then
        btn:SetBackdrop(BACKDROP_TAB)
    end

    local hl = btn:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    hl:SetColorTexture(1, 0.82, 0, 0.14)

    local label = btn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    label:SetPoint("CENTER", 0, 0)
    label:SetText(text)
    btn.label = label
    btn.isTabActive = false
    btn.isTabDisabled = false

    local function ApplyVisualState(self)
        if self.isTabDisabled then
            if self.SetBackdropColor then
                self:SetBackdropColor(0.07, 0.06, 0.05, 0.65)
                self:SetBackdropBorderColor(0.28, 0.25, 0.20, 0.55)
            end
            self.label:SetTextColor(0.48, 0.48, 0.48)
        elseif self.isTabActive then
            if self.SetBackdropColor then
                self:SetBackdropColor(0.24, 0.17, 0.07, 0.98)
                self:SetBackdropBorderColor(0.92, 0.76, 0.26, 1)
            end
            self.label:SetTextColor(1, 0.92, 0.55)
        else
            if self.SetBackdropColor then
                self:SetBackdropColor(0.10, 0.08, 0.06, 0.92)
                self:SetBackdropBorderColor(0.42, 0.35, 0.22, 0.85)
            end
            self.label:SetTextColor(0.82, 0.72, 0.48)
        end
    end

    function btn:SetActive(active)
        self.isTabActive = active and true or false
        ApplyVisualState(self)
    end

    function btn:SetTabEnabled(enabled, disabledTitle, disabledReason)
        if enabled == false then
            self.isTabDisabled = true
            self.disabledTitle = disabledTitle
            self.disabledReason = disabledReason
            if self.SetMotionScriptsWhileDisabled then
                self:SetMotionScriptsWhileDisabled(true)
            end
            self:Disable()
            hl:Hide()
        else
            self.isTabDisabled = false
            self.disabledTitle = nil
            self.disabledReason = nil
            self:Enable()
            hl:Show()
        end
        ApplyVisualState(self)
    end

    btn:SetScript("OnEnter", function(self)
        if self.isTabDisabled and self.disabledReason and GameTooltip then
            GameTooltip:SetOwner(self, "ANCHOR_TOP")
            GameTooltip:AddLine(self.disabledTitle or text, 1, 0.82, 0)
            GameTooltip:AddLine(self.disabledReason, 0.85, 0.85, 0.85, true)
            GameTooltip:Show()
        end
    end)
    btn:SetScript("OnLeave", function(self)
        if GameTooltip and GameTooltip:GetOwner() == self then
            GameTooltip:Hide()
        end
    end)

    btn:SetActive(false)
    btn:SetScript("OnClick", onClick)
    return btn
end

--------------------------------------------------------------------------------
-- TAINT-FREE CUSTOM DROPDOWN & SEARCH COMBOBOX WIDGETS
--------------------------------------------------------------------------------
local dropdownCatcher = nil
local dropdownMenu = nil
local dropdownScroll = nil
local dropdownContent = nil
local dropdownOptionButtons = {}
local DROPDOWN_MAX_VISIBLE_ROWS = 12

local function CloseActiveDropdown()
    if dropdownMenu then
        dropdownMenu:Hide()
    end
    if dropdownCatcher then
        dropdownCatcher:Hide()
    end
end

local function EnsureDropdownMenu()
    if dropdownMenu then
        return dropdownMenu
    end
    dropdownCatcher = CreateFrame("Button", nil, UIParent)
    dropdownCatcher:SetAllPoints(UIParent)
    dropdownCatcher:SetFrameStrata("FULLSCREEN_DIALOG")
    dropdownCatcher:SetFrameLevel(800)
    dropdownCatcher:SetScript("OnClick", CloseActiveDropdown)
    dropdownCatcher:Hide()

    local template = BackdropTemplateMixin and "BackdropTemplate" or nil
    dropdownMenu = CreateFrame("Frame", nil, UIParent, template)
    dropdownMenu:SetFrameStrata("FULLSCREEN_DIALOG")
    dropdownMenu:SetFrameLevel(810)
    dropdownMenu:EnableMouse(true)
    if dropdownMenu.SetBackdrop then
        dropdownMenu:SetBackdrop(BACKDROP_TAB)
        dropdownMenu:SetBackdropColor(0.06, 0.05, 0.04, 1.0)
        dropdownMenu:SetBackdropBorderColor(0.85, 0.72, 0.35, 1)
    end
    local solidBg = dropdownMenu:CreateTexture(nil, "BACKGROUND", nil, -1)
    solidBg:SetPoint("TOPLEFT", dropdownMenu, "TOPLEFT", 2, -2)
    solidBg:SetPoint("BOTTOMRIGHT", dropdownMenu, "BOTTOMRIGHT", -2, 2)
    solidBg:SetColorTexture(0.07, 0.06, 0.05, 0.98)

    dropdownScroll = CreateFrame("ScrollFrame", nil, dropdownMenu)
    dropdownScroll:SetPoint("TOPLEFT", dropdownMenu, "TOPLEFT", 4, -4)
    dropdownScroll:SetPoint("BOTTOMRIGHT", dropdownMenu, "BOTTOMRIGHT", -4, 4)
    dropdownScroll:EnableMouseWheel(true)
    dropdownScroll:SetScript("OnMouseWheel", function(self, delta)
        local cur = self:GetVerticalScroll() or 0
        local maxScroll = self:GetVerticalScrollRange() or 0
        if maxScroll <= 0 then
            return
        end
        local nextVal = math.max(0, math.min(maxScroll, cur - (delta * 44)))
        self:SetVerticalScroll(nextVal)
    end)

    dropdownContent = CreateFrame("Frame", nil, dropdownScroll)
    dropdownContent:SetSize(100, 22)
    dropdownScroll:SetScrollChild(dropdownContent)

    dropdownMenu:Hide()
    return dropdownMenu
end

function Widgets.CreateDropdown(parent, width, itemsOrFn, getValue, onSelect)
    local template = BackdropTemplateMixin and "BackdropTemplate" or nil
    local btn = CreateFrame("Button", nil, parent, template)
    btn:SetSize(width or 160, 22)
    if btn.SetBackdrop then
        btn:SetBackdrop(BACKDROP_TAB)
        btn:SetBackdropColor(0.11, 0.09, 0.06, 0.95)
        btn:SetBackdropBorderColor(0.58, 0.48, 0.26, 0.95)
    end

    local hl = btn:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    hl:SetColorTexture(1, 0.82, 0, 0.14)

    local arrow = btn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    arrow:SetPoint("RIGHT", btn, "RIGHT", -7, 0)
    arrow:SetText("|cffffd100v|r")

    local label = btn:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    label:SetPoint("LEFT", btn, "LEFT", 8, 0)
    label:SetPoint("RIGHT", arrow, "LEFT", -4, 0)
    label:SetJustifyH("LEFT")
    label:SetWordWrap(false)
    btn.label = label

    local function resolveItems()
        if type(itemsOrFn) == "function" then
            return itemsOrFn() or {}
        end
        return itemsOrFn or {}
    end

    function btn:RefreshText()
        local cur = getValue and getValue() or nil
        local list = resolveItems()
        local text = nil
        for _, item in ipairs(list) do
            if cur ~= nil and item.value == cur then
                text = item.label
                break
            end
        end
        if not text and list[1] then
            text = list[1].label
        end
        label:SetText(text or "")
    end

    btn:SetScript("OnShow", function(self)
        self:RefreshText()
    end)
    btn:SetScript("OnHide", function()
        if dropdownMenu and dropdownMenu.ownerBtn == btn then
            CloseActiveDropdown()
        end
    end)

    btn:SetScript("OnClick", function(self)
        local menu = EnsureDropdownMenu()
        if menu:IsShown() and menu.ownerBtn == self then
            CloseActiveDropdown()
            return
        end

        local list = resolveItems()
        if #list == 0 then
            return
        end
        local cur = getValue and getValue() or nil
        local rowH = 22
        local menuW = math.max(self:GetWidth(), 110)

        for _, ob in ipairs(dropdownOptionButtons) do
            ob:Hide()
        end

        for i, item in ipairs(list) do
            local opt = dropdownOptionButtons[i]
            if not opt then
                opt = CreateFrame("Button", nil, dropdownContent)
                opt:SetHeight(rowH)
                local obg = opt:CreateTexture(nil, "BACKGROUND")
                obg:SetAllPoints()
                opt.bg = obg
                local ohl = opt:CreateTexture(nil, "HIGHLIGHT")
                ohl:SetAllPoints()
                ohl:SetColorTexture(0.85, 0.68, 0.25, 0.22)
                opt.hl = ohl
                local ofs = opt:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
                ofs:SetPoint("LEFT", opt, "LEFT", 8, 0)
                ofs:SetJustifyH("LEFT")
                ofs:SetWordWrap(false)
                opt.fs = ofs
                dropdownOptionButtons[i] = opt
            end
            local isDisabled = (item.disabled == true)
            local isSel = (not isDisabled) and (cur ~= nil) and (item.value == cur)
            if isDisabled then
                opt.bg:SetColorTexture(0, 0, 0, 0)
                opt.hl:Hide()
                opt.fs:SetText("|cff807a70" .. tostring(item.label) .. "|r")
            elseif isSel then
                opt.bg:SetColorTexture(0.30, 0.22, 0.08, 0.70)
                opt.hl:Show()
                opt.fs:SetText("|cffffd100" .. tostring(item.label) .. "|r")
            else
                opt.bg:SetColorTexture(0, 0, 0, 0)
                opt.hl:Show()
                opt.fs:SetText(tostring(item.label))
            end
            local strW = (opt.fs.GetUnboundedStringWidth and opt.fs:GetUnboundedStringWidth()) or (opt.fs.GetStringWidth and opt.fs:GetStringWidth()) or 0
            if (strW + 24) > menuW then
                menuW = math.ceil(strW + 24)
            end
            if not isDisabled and type(item.itemID) == "number" and item.itemID > 0 then
                opt:SetScript("OnEnter", function(selfOpt)
                    if GameTooltip and GameTooltip.SetItemByID then
                        GameTooltip:SetOwner(selfOpt, "ANCHOR_RIGHT")
                        GameTooltip:SetItemByID(item.itemID)
                        GameTooltip:Show()
                    end
                end)
                opt:SetScript("OnLeave", function(selfOpt)
                    if GameTooltip and GameTooltip:GetOwner() == selfOpt then
                        GameTooltip:Hide()
                    end
                end)
            else
                opt:SetScript("OnEnter", nil)
                opt:SetScript("OnLeave", nil)
            end
            opt:SetScript("OnClick", function()
                if GameTooltip and GameTooltip:IsShown() then
                    GameTooltip:Hide()
                end
                CloseActiveDropdown()
                if not isDisabled then
                    if onSelect then
                        onSelect(item.value, item)
                    end
                    self:RefreshText()
                end
            end)
            opt:Show()
        end

        local innerW = menuW - 8
        dropdownContent:SetSize(innerW, #list * rowH)
        dropdownScroll:SetVerticalScroll(0)

        for i = 1, #list do
            local opt = dropdownOptionButtons[i]
            opt:SetPoint("TOPLEFT", dropdownContent, "TOPLEFT", 0, -(i - 1) * rowH)
            opt:SetWidth(innerW)
        end

        local visRows = math.min(#list, DROPDOWN_MAX_VISIBLE_ROWS)
        local menuH = (visRows * rowH) + 8
        menu.ownerBtn = self
        menu:SetSize(menuW, menuH)
        menu:ClearAllPoints()
        local btnBottom = self.GetBottom and self:GetBottom() or nil
        if type(btnBottom) == "number" and not WGH.Compat.IsSecretValue(btnBottom) and btnBottom < (menuH + 14) then
            menu:SetPoint("BOTTOMLEFT", self, "TOPLEFT", 0, 2)
        else
            menu:SetPoint("TOPLEFT", self, "BOTTOMLEFT", 0, -2)
        end
        dropdownCatcher:SetScript("OnClick", CloseActiveDropdown)
        dropdownCatcher:Show()
        menu:Show()
    end)

    function btn:SetDropdownEnabled(enabled)
        local isOn = (enabled ~= false)
        if not isOn and dropdownMenu and dropdownMenu.ownerBtn == self then
            CloseActiveDropdown()
        end
        if isOn then
            self:Enable()
            hl:Show()
            self:SetAlpha(1.0)
        else
            self:Disable()
            hl:Hide()
            self:SetAlpha(0.45)
        end
    end

    btn:RefreshText()
    return btn
end

-- Searchable Dropdown Combobox (`CreateSearchComboBox`):
--   * Clicking the box (or its `v` arrow) opens a mouse-wheel scrollable popup list (`itemsFn(queryText)`)
--     while keeping keyboard focus inside the EditBox so typing live-filters the open menu in place!
--   * Picking an entry displays its formatted icon + colored name and fires `onSelect(value, item)`.
function Widgets.CreateSearchComboBox(parent, width, placeholderText, itemsFn, onSelect, onEnterCommit)
    local template = BackdropTemplateMixin and "BackdropTemplate" or nil
    local wrap = CreateFrame("Frame", nil, parent, template)
    wrap:SetSize(width or 168, 22)
    if wrap.SetBackdrop then
        wrap:SetBackdrop(BACKDROP_TAB)
        wrap:SetBackdropColor(0.11, 0.09, 0.06, 0.95)
        wrap:SetBackdropBorderColor(0.58, 0.48, 0.26, 0.95)
    end

    local arrowBtn = CreateFrame("Button", nil, wrap)
    arrowBtn:SetSize(18, 20)
    arrowBtn:SetPoint("RIGHT", wrap, "RIGHT", -2, 0)
    local arrowFs = arrowBtn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    arrowFs:SetPoint("CENTER", 0, 0)
    arrowFs:SetText("|cffffd100v|r")

    local edit = CreateFrame("EditBox", nil, wrap)
    edit:SetPoint("TOPLEFT", wrap, "TOPLEFT", 7, -1)
    edit:SetPoint("BOTTOMRIGHT", arrowBtn, "BOTTOMLEFT", -2, 1)
    edit:SetFontObject("GameFontHighlightSmall")
    edit:SetAutoFocus(false)
    edit:SetJustifyH("LEFT")

    local pickedFs = wrap:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    pickedFs:SetPoint("LEFT", wrap, "LEFT", 7, 0)
    pickedFs:SetPoint("RIGHT", arrowBtn, "LEFT", -2, 0)
    pickedFs:SetJustifyH("LEFT")
    pickedFs:SetWordWrap(false)
    pickedFs:Hide()

    local placeholder = wrap:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    placeholder:SetPoint("LEFT", wrap, "LEFT", 7, 0)
    placeholder:SetPoint("RIGHT", arrowBtn, "LEFT", -2, 0)
    placeholder:SetJustifyH("LEFT")
    placeholder:SetWordWrap(false)
    placeholder:SetText(placeholderText or "Pick or search...")

    local selectedValue = nil
    local selectedItem = nil
    local isEnabled = true

    local function syncVisuals()
        local txt = edit:GetText() or ""
        local focused = edit:HasFocus()
        if focused then
            pickedFs:Hide()
            edit:SetAlpha(1.0)
            if txt == "" then placeholder:Show() else placeholder:Hide() end
        elseif selectedItem then
            edit:SetAlpha(0.0)
            placeholder:Hide()
            pickedFs:SetText(selectedItem.displayLabel or selectedItem.label or "")
            pickedFs:Show()
        elseif txt ~= "" then
            pickedFs:Hide()
            edit:SetAlpha(1.0)
            placeholder:Hide()
        else
            pickedFs:Hide()
            edit:SetAlpha(1.0)
            placeholder:Show()
        end
    end

    local function isMenuOwnedByWrap()
        return dropdownMenu and dropdownMenu:IsShown() and dropdownMenu.ownerBtn == wrap
    end

    local function openOrRefreshPopup()
        if not isEnabled then
            return
        end
        local menu = EnsureDropdownMenu()
        local query = edit:GetText() or ""
        local list = (type(itemsFn) == "function" and itemsFn(query)) or {}
        if #list == 0 then
            CloseActiveDropdown()
            return
        end

        local rowH = 22
        local menuW = math.max(wrap:GetWidth(), 180)
        for _, ob in ipairs(dropdownOptionButtons) do
            ob:Hide()
        end

        for i, item in ipairs(list) do
            local opt = dropdownOptionButtons[i]
            if not opt then
                opt = CreateFrame("Button", nil, dropdownContent)
                opt:SetHeight(rowH)
                local obg = opt:CreateTexture(nil, "BACKGROUND")
                obg:SetAllPoints()
                opt.bg = obg
                local ohl = opt:CreateTexture(nil, "HIGHLIGHT")
                ohl:SetAllPoints()
                ohl:SetColorTexture(0.85, 0.68, 0.25, 0.22)
                opt.hl = ohl
                local ofs = opt:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
                ofs:SetPoint("LEFT", opt, "LEFT", 8, 0)
                ofs:SetJustifyH("LEFT")
                ofs:SetWordWrap(false)
                opt.fs = ofs
                dropdownOptionButtons[i] = opt
            end
            local isDisabled = (item.disabled == true)
            local isSel = (not isDisabled) and (selectedValue ~= nil) and (item.value == selectedValue)
            if isDisabled then
                opt.bg:SetColorTexture(0, 0, 0, 0)
                opt.hl:Hide()
                opt.fs:SetText("|cff807a70" .. tostring(item.label) .. "|r")
            elseif isSel then
                opt.bg:SetColorTexture(0.30, 0.22, 0.08, 0.70)
                opt.hl:Show()
                opt.fs:SetText(tostring(item.label))
            else
                opt.bg:SetColorTexture(0, 0, 0, 0)
                opt.hl:Show()
                opt.fs:SetText(tostring(item.label))
            end
            local strW = (opt.fs.GetUnboundedStringWidth and opt.fs:GetUnboundedStringWidth()) or (opt.fs.GetStringWidth and opt.fs:GetStringWidth()) or 0
            if (strW + 26) > menuW then
                menuW = math.min(340, math.ceil(strW + 26))
            end

            opt:SetScript("OnEnter", function(selfOpt)
                if not isDisabled and GameTooltip and type(item.value) == "number" and item.value > 0 and GameTooltip.SetItemByID then
                    GameTooltip:SetOwner(selfOpt, "ANCHOR_RIGHT")
                    GameTooltip:SetItemByID(item.value)
                    GameTooltip:Show()
                end
            end)
            opt:SetScript("OnLeave", function(selfOpt)
                if GameTooltip and GameTooltip:GetOwner() == selfOpt then
                    GameTooltip:Hide()
                end
            end)
            opt:SetScript("OnClick", function()
                if GameTooltip and GameTooltip:IsShown() then
                    GameTooltip:Hide()
                end
                if isDisabled then
                    return
                end
                selectedValue = item.value
                selectedItem = item
                edit:SetText("")
                CloseActiveDropdown()
                edit:ClearFocus()
                syncVisuals()
                if onSelect then
                    onSelect(item.value, item)
                end
            end)
            opt:Show()
        end

        local innerW = menuW - 8
        dropdownContent:SetSize(innerW, #list * rowH)
        dropdownScroll:SetVerticalScroll(0)
        for i = 1, #list do
            local opt = dropdownOptionButtons[i]
            opt:SetPoint("TOPLEFT", dropdownContent, "TOPLEFT", 0, -(i - 1) * rowH)
            opt:SetWidth(innerW)
        end

        local visRows = math.min(#list, DROPDOWN_MAX_VISIBLE_ROWS)
        local menuH = (visRows * rowH) + 8
        menu.ownerBtn = wrap
        menu:SetSize(menuW, menuH)
        menu:ClearAllPoints()
        local btnBottom = wrap.GetBottom and wrap:GetBottom() or nil
        if type(btnBottom) == "number" and not WGH.Compat.IsSecretValue(btnBottom) and btnBottom < (menuH + 14) then
            menu:SetPoint("BOTTOMLEFT", wrap, "TOPLEFT", 0, 2)
        else
            menu:SetPoint("TOPLEFT", wrap, "BOTTOMLEFT", 0, -2)
        end

        dropdownCatcher:SetScript("OnClick", function()
            if arrowBtn.IsMouseOver and arrowBtn:IsMouseOver() then
                CloseActiveDropdown()
                edit:ClearFocus()
                syncVisuals()
                return
            end
            if wrap.IsMouseOver and wrap:IsMouseOver() then
                edit:SetFocus()
                return
            end
            CloseActiveDropdown()
            edit:ClearFocus()
            syncVisuals()
        end)
        dropdownCatcher:Show()
        menu:Show()
    end

    edit:SetScript("OnEditFocusGained", function()
        if not isEnabled then
            edit:ClearFocus()
            return
        end
        syncVisuals()
        openOrRefreshPopup()
    end)
    edit:SetScript("OnEditFocusLost", function()
        syncVisuals()
    end)
    edit:SetScript("OnTextChanged", function(_, userInput)
        if userInput then
            selectedValue = nil
            selectedItem = nil
            syncVisuals()
            openOrRefreshPopup()
        end
    end)
    edit:SetScript("OnEnterPressed", function(self)
        local txt = self:GetText() or ""
        CloseActiveDropdown()
        self:ClearFocus()
        syncVisuals()
        if onEnterCommit then
            onEnterCommit(selectedValue, txt)
        end
    end)
    edit:SetScript("OnEscapePressed", function(self)
        CloseActiveDropdown()
        self:ClearFocus()
        syncVisuals()
    end)

    arrowBtn:SetScript("OnClick", function()
        if not isEnabled then
            return
        end
        if isMenuOwnedByWrap() then
            CloseActiveDropdown()
            edit:ClearFocus()
            syncVisuals()
        else
            edit:SetFocus()
            openOrRefreshPopup()
        end
    end)

    wrap:SetScript("OnMouseDown", function()
        if isEnabled and not edit:HasFocus() then
            edit:SetFocus()
        end
    end)
    wrap:SetScript("OnEnter", function(self)
        if not isMenuOwnedByWrap() and selectedValue and type(selectedValue) == "number" and selectedValue > 0
            and GameTooltip and GameTooltip.SetItemByID then
            GameTooltip:SetOwner(self, "ANCHOR_TOP")
            GameTooltip:SetItemByID(selectedValue)
            GameTooltip:Show()
        end
    end)
    wrap:SetScript("OnLeave", function(self)
        if GameTooltip and GameTooltip:GetOwner() == self then
            GameTooltip:Hide()
        end
    end)
    wrap:SetScript("OnHide", function()
        if isMenuOwnedByWrap() then
            dropdownCatcher:SetScript("OnClick", CloseActiveDropdown)
            CloseActiveDropdown()
        end
    end)

    function wrap:GetSelectedValue()
        return selectedValue
    end

    function wrap:GetQueryText()
        return edit:GetText() or ""
    end

    function wrap:ClearSelection()
        selectedValue = nil
        selectedItem = nil
        edit:SetText("")
        if isMenuOwnedByWrap() then
            CloseActiveDropdown()
        end
        edit:ClearFocus()
        syncVisuals()
    end

    function wrap:RefreshIfOpen()
        if isMenuOwnedByWrap() then
            openOrRefreshPopup()
        else
            syncVisuals()
        end
    end

    function wrap:SetComboEnabled(enabled)
        isEnabled = (enabled ~= false)
        if not isEnabled then
            if isMenuOwnedByWrap() then
                CloseActiveDropdown()
            end
            edit:ClearFocus()
            edit:Disable()
            arrowBtn:Disable()
            self:SetAlpha(0.45)
        else
            edit:Enable()
            arrowBtn:Enable()
            self:SetAlpha(1.0)
        end
        syncVisuals()
    end

    syncVisuals()
    return wrap
end
