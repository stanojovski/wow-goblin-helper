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

function Widgets.CreatePanel(name, parent, width, height, hideTitleBar)
    local template = BackdropTemplateMixin and "BackdropTemplate" or nil
    local f = CreateFrame("Frame", name, parent, template)
    f:SetSize(width, height)
    if f.SetBackdrop then
        f:SetBackdrop(BACKDROP_BLIZZARD)
        f:SetBackdropColor(0.08, 0.06, 0.05, 0.97)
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
-- TAINT-FREE CUSTOM DROPDOWN & SEARCH BOX WIDGETS
--------------------------------------------------------------------------------
local dropdownCatcher = nil
local dropdownMenu = nil
local dropdownOptionButtons = {}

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
            if item.value == cur then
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
                opt = CreateFrame("Button", nil, menu)
                opt:SetHeight(rowH)
                local obg = opt:CreateTexture(nil, "BACKGROUND")
                obg:SetAllPoints()
                opt.bg = obg
                local ohl = opt:CreateTexture(nil, "HIGHLIGHT")
                ohl:SetAllPoints()
                ohl:SetColorTexture(0.85, 0.68, 0.25, 0.22)
                local ofs = opt:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
                ofs:SetPoint("LEFT", opt, "LEFT", 8, 0)
                ofs:SetJustifyH("LEFT")
                ofs:SetWordWrap(false)
                opt.fs = ofs
                dropdownOptionButtons[i] = opt
            end
            local isSel = (item.value == cur)
            if isSel then
                opt.bg:SetColorTexture(0.30, 0.22, 0.08, 0.70)
                opt.fs:SetText("|cffffd100" .. tostring(item.label) .. "|r")
            else
                opt.bg:SetColorTexture(0, 0, 0, 0)
                opt.fs:SetText(tostring(item.label))
            end
            local strW = (opt.fs.GetUnboundedStringWidth and opt.fs:GetUnboundedStringWidth()) or (opt.fs.GetStringWidth and opt.fs:GetStringWidth()) or 0
            if (strW + 24) > menuW then
                menuW = math.ceil(strW + 24)
            end
            opt:SetScript("OnClick", function()
                CloseActiveDropdown()
                if onSelect then
                    onSelect(item.value, item)
                end
                self:RefreshText()
            end)
            opt:Show()
        end

        for i = 1, #list do
            local opt = dropdownOptionButtons[i]
            opt:SetPoint("TOPLEFT", menu, "TOPLEFT", 4, -4 - (i - 1) * rowH)
            opt:SetWidth(menuW - 8)
        end

        menu.ownerBtn = self
        menu:SetSize(menuW, (#list * rowH) + 8)
        menu:ClearAllPoints()
        menu:SetPoint("TOPLEFT", self, "BOTTOMLEFT", 0, -2)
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

function Widgets.CreateSearchBox(parent, width, placeholderText, onChanged, onEnter)
    local box = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
    box:SetSize(width or 180, 22)
    box:SetAutoFocus(false)
    if box.SetTextInsets then
        box:SetTextInsets(4, 20, 0, 0)
    end

    local placeholder = box:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    placeholder:SetPoint("LEFT", box, "LEFT", 6, 0)
    placeholder:SetPoint("RIGHT", box, "RIGHT", -20, 0)
    placeholder:SetJustifyH("LEFT")
    placeholder:SetWordWrap(false)
    placeholder:SetText(placeholderText or "Search...")

    local clearBtn = CreateFrame("Button", nil, box)
    clearBtn:SetSize(16, 16)
    clearBtn:SetPoint("RIGHT", box, "RIGHT", -3, 0)
    local clearFs = clearBtn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    clearFs:SetPoint("CENTER", 0, 0)
    clearFs:SetText("|cff999999x|r")
    clearBtn:SetScript("OnEnter", function() clearFs:SetText("|cffffffffx|r") end)
    clearBtn:SetScript("OnLeave", function() clearFs:SetText("|cff999999x|r") end)
    clearBtn:Hide()

    local function updateDecorations()
        local txt = box:GetText() or ""
        if txt == "" then
            clearBtn:Hide()
            if box:HasFocus() then placeholder:Hide() else placeholder:Show() end
        else
            clearBtn:Show()
            placeholder:Hide()
        end
    end

    clearBtn:SetScript("OnClick", function()
        box:SetText("")
        box:ClearFocus()
        updateDecorations()
        if onChanged then onChanged("", true) end
    end)

    box:SetScript("OnEditFocusGained", updateDecorations)
    box:SetScript("OnEditFocusLost", updateDecorations)
    box:SetScript("OnTextChanged", function(_, userInput)
        updateDecorations()
        if userInput and onChanged then onChanged(box:GetText() or "", true) end
    end)
    box:SetScript("OnEnterPressed", function(self)
        self:ClearFocus()
        updateDecorations()
        if onEnter then onEnter(self:GetText() or "") end
    end)
    box:SetScript("OnEscapePressed", function(self)
        local hadText = (self:GetText() or "") ~= ""
        self:SetText("")
        self:ClearFocus()
        updateDecorations()
        if hadText and onChanged then onChanged("", true) end
    end)

    updateDecorations()
    return box
end
