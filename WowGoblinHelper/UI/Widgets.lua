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

local function DefaultEntryKey(entry)
    if type(entry) ~= "table" then
        return nil
    end
    if entry.groupKey ~= nil then return entry.groupKey end
    if entry.auctionID ~= nil then return entry.auctionID end
    if entry.recipeID ~= nil then return entry.recipeID end
    if entry.recipe and entry.recipe.recipeID ~= nil then return entry.recipe.recipeID end
    if entry.itemID ~= nil then
        return tostring(entry.itemID) .. ":" .. tostring(entry.dealType or "")
    end
    return entry.name
end

-- Virtualized scroll list with scrollbar indicator, Shift-Click item-link support & scroll/selection preservation
function Widgets.CreateScrollList(parent, width, height, rowHeight, columns, onRowClick, keyFn)
    local container = CreateFrame("Frame", nil, parent)
    container:SetSize(width, height)
    keyFn = keyFn or DefaultEntryKey

    local header = CreateFrame("Frame", nil, container)
    header:SetPoint("TOPLEFT", 0, 0)
    header:SetPoint("TOPRIGHT", 0, 0)
    header:SetHeight(20)
    local hbg = header:CreateTexture(nil, "BACKGROUND")
    hbg:SetAllPoints()
    hbg:SetColorTexture(0.17, 0.12, 0.07, 0.96)

    local hsep = header:CreateTexture(nil, "ARTWORK")
    hsep:SetPoint("BOTTOMLEFT", header, "BOTTOMLEFT", 0, 0)
    hsep:SetPoint("BOTTOMRIGHT", header, "BOTTOMRIGHT", 0, 0)
    hsep:SetHeight(1)
    hsep:SetColorTexture(0.52, 0.42, 0.22, 0.85)

    local headerBtns = {}
    local activeSortCol = nil
    local activeSortAsc = false

    for cIdx, col in ipairs(columns) do
        if col.defaultSort and not activeSortCol then
            activeSortCol = cIdx
            activeSortAsc = (col.defaultAsc == true)
        end
    end

    local x = 6
    for cIdx, col in ipairs(columns) do
        local hBtn = CreateFrame("Button", nil, header)
        hBtn:SetPoint("LEFT", header, "LEFT", x, 0)
        hBtn:SetSize(col.width, 20)

        local fs = hBtn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        if col.align == "RIGHT" then
            fs:SetPoint("RIGHT", hBtn, "RIGHT", 0, 0)
        elseif col.align == "CENTER" then
            fs:SetPoint("CENTER", hBtn, "CENTER", 0, 0)
        else
            fs:SetPoint("LEFT", hBtn, "LEFT", 0, 0)
        end
        fs:SetJustifyH(col.align or "LEFT")
        fs:SetWordWrap(false)
        hBtn.fs = fs

        if col.sortKey then
            local hhl = hBtn:CreateTexture(nil, "HIGHLIGHT")
            hhl:SetAllPoints()
            hhl:SetColorTexture(1, 0.82, 0, 0.12)
            hBtn:SetScript("OnClick", function()
                if activeSortCol == cIdx then
                    activeSortAsc = not activeSortAsc
                else
                    activeSortCol = cIdx
                    activeSortAsc = (col.defaultAsc == true)
                end
                container:ApplyActiveSort()
                container:Refresh()
            end)
        else
            hBtn:EnableMouse(false)
        end

        headerBtns[cIdx] = hBtn
        x = x + col.width + 4
    end

    local function UpdateHeaderLabels()
        for cIdx, col in ipairs(columns) do
            local hBtn = headerBtns[cIdx]
            if hBtn and hBtn.fs then
                if activeSortCol == cIdx and col.sortKey then
                    local arrow = activeSortAsc and " ^" or " v"
                    hBtn.fs:SetText("|cfffff2a6" .. col.title .. arrow .. "|r")
                else
                    hBtn.fs:SetText("|cffffd100" .. col.title .. "|r")
                end
            end
        end
    end
    UpdateHeaderLabels()

    local bodyHeight = height - 22
    local visibleRows = math.max(1, math.floor(bodyHeight / rowHeight))
    local maxPoolRows = visibleRows
    local rowWidth = width - 10
    local rows = {}
    local data = {}
    local offset = 0
    local selectedIndex = nil
    local selectedKey = nil
    local onScrollCb = nil

    -- Interactive proportional scrollbar track & draggable gold thumb on right edge
    local sbFrame = CreateFrame("Button", nil, container)
    sbFrame:SetPoint("TOPRIGHT", container, "TOPRIGHT", 0, -22)
    sbFrame:SetSize(10, visibleRows * rowHeight)
    sbFrame:SetFrameLevel(container:GetFrameLevel() + 10)
    sbFrame:Hide()

    local sbTrack = sbFrame:CreateTexture(nil, "BORDER")
    sbTrack:SetPoint("TOPRIGHT", sbFrame, "TOPRIGHT", -1, 0)
    sbTrack:SetPoint("BOTTOMRIGHT", sbFrame, "BOTTOMRIGHT", -1, 0)
    sbTrack:SetWidth(6)
    sbTrack:SetColorTexture(0.14, 0.11, 0.08, 0.88)

    local sbThumbBtn = CreateFrame("Button", nil, sbFrame)
    sbThumbBtn:SetWidth(10)
    sbThumbBtn:SetFrameLevel(sbFrame:GetFrameLevel() + 2)

    local sbThumb = sbThumbBtn:CreateTexture(nil, "OVERLAY")
    sbThumb:SetPoint("TOPRIGHT", sbThumbBtn, "TOPRIGHT", -1, 0)
    sbThumb:SetPoint("BOTTOMRIGHT", sbThumbBtn, "BOTTOMRIGHT", -1, 0)
    sbThumb:SetWidth(6)

    local isThumbHovered = false
    local isThumbDragging = false
    local grabDeltaY = 0
    local curThumbTop = 0
    local curThumbH = 18

    local function ApplyThumbColor()
        if isThumbDragging then
            sbThumb:SetColorTexture(1.00, 0.86, 0.35, 1.00)
        elseif isThumbHovered then
            sbThumb:SetColorTexture(0.95, 0.78, 0.30, 0.96)
        else
            sbThumb:SetColorTexture(0.85, 0.68, 0.25, 0.88)
        end
    end
    ApplyThumbColor()

    local function GetTrackRelCursorY()
        if not GetCursorPosition then return nil end
        local scale = sbFrame:GetEffectiveScale()
        local top = sbFrame:GetTop()
        if not top or not scale or scale <= 0 then return nil end
        local _, cy = GetCursorPosition()
        return top - (cy / scale)
    end

    local function StopThumbDrag()
        if not isThumbDragging then return end
        isThumbDragging = false
        sbFrame:SetScript("OnUpdate", nil)
        ApplyThumbColor()
        container:Refresh()
    end

    local function UpdateDragFromCursor()
        if IsMouseButtonDown and not IsMouseButtonDown("LeftButton") then
            StopThumbDrag()
            return
        end
        local relY = GetTrackRelCursorY()
        local maxOff = math.max(0, #data - visibleRows)
        if not relY or maxOff <= 0 then return end
        local trackH = visibleRows * rowHeight
        local maxTravel = math.max(1, trackH - curThumbH)
        local clampedTop = math.max(0, math.min(maxTravel, relY - grabDeltaY))
        curThumbTop = clampedTop
        sbThumbBtn:ClearAllPoints()
        sbThumbBtn:SetPoint("TOPRIGHT", sbFrame, "TOPRIGHT", 0, -clampedTop)

        local newOffset = math.max(0, math.min(maxOff, WGH.Utils.Round((clampedTop / maxTravel) * maxOff)))
        if newOffset ~= offset then
            offset = newOffset
            container:Refresh()
            if onScrollCb then
                onScrollCb(offset + 1, math.min(#data, offset + visibleRows), data)
            end
        end
    end

    local function BeginThumbDrag(anchorDelta)
        local relY = GetTrackRelCursorY()
        if not relY then return end
        isThumbDragging = true
        grabDeltaY = anchorDelta
        ApplyThumbColor()
        UpdateDragFromCursor()
        sbFrame:SetScript("OnUpdate", UpdateDragFromCursor)
    end

    sbThumbBtn:SetScript("OnEnter", function() isThumbHovered = true; ApplyThumbColor() end)
    sbThumbBtn:SetScript("OnLeave", function() isThumbHovered = false; ApplyThumbColor() end)
    sbThumbBtn:SetScript("OnMouseDown", function(_, btn)
        if btn == "LeftButton" then
            local relY = GetTrackRelCursorY()
            BeginThumbDrag(relY and (relY - curThumbTop) or (curThumbH * 0.5))
        end
    end)
    sbThumbBtn:SetScript("OnMouseUp", function(_, btn)
        if btn == "LeftButton" then StopThumbDrag() end
    end)
    sbFrame:SetScript("OnMouseDown", function(_, btn)
        if btn == "LeftButton" then BeginThumbDrag(curThumbH * 0.5) end
    end)
    sbFrame:SetScript("OnMouseUp", function(_, btn)
        if btn == "LeftButton" then StopThumbDrag() end
    end)
    sbFrame:SetScript("OnHide", StopThumbDrag)

    for i = 1, visibleRows do
        local row = CreateFrame("Button", nil, container)
        row:SetPoint("TOPLEFT", 0, -22 - (i - 1) * rowHeight)
        row:SetSize(rowWidth, rowHeight)

        local bg = row:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints()
        row.bg = bg

        local hl = row:CreateTexture(nil, "HIGHLIGHT")
        hl:SetAllPoints()
        hl:SetColorTexture(0.85, 0.68, 0.25, 0.18)

        row.cells = {}
        local cx = 6
        for cIdx, col in ipairs(columns) do
            local fs = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            local canTruncate = (cIdx == 1) and (col.noTruncate ~= true)
            if canTruncate then
                -- Only the primary Item/Recipe name column truncates if an item name is unusually long
                fs:SetPoint("LEFT", row, "LEFT", cx, 0)
                fs:SetWidth(col.width)
            elseif col.align == "RIGHT" then
                fs:SetPoint("RIGHT", row, "LEFT", cx + col.width, 0)
            elseif col.align == "CENTER" then
                fs:SetPoint("CENTER", row, "LEFT", cx + (col.width * 0.5), 0)
            else
                fs:SetPoint("LEFT", row, "LEFT", cx, 0)
            end
            fs:SetJustifyH(col.align or "LEFT")
            fs:SetWordWrap(false)
            row.cells[cIdx] = fs
            cx = cx + col.width + 4
        end

        row:SetScript("OnClick", function(self)
            local item = self.dataIndex and data[self.dataIndex]
            if not item then
                return
            end
            if WGH.Utils and WGH.Utils.TryInsertItemLink and WGH.Utils.TryInsertItemLink(item.itemLink, item.itemID) then
                return
            end
            selectedIndex = self.dataIndex
            selectedKey = keyFn(item)
            container:Refresh()
            if onRowClick then
                onRowClick(item, self.dataIndex)
            end
        end)

        row:SetScript("OnEnter", function(self)
            local item = self.dataIndex and data[self.dataIndex]
            if not item or not GameTooltip then return end
            local recipeSpellID = item.recipeID or (item.recipe and item.recipe.recipeID) or nil
            if item.itemLink or item.itemID or recipeSpellID then
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                local shown = item.itemLink and pcall(GameTooltip.SetHyperlink, GameTooltip, item.itemLink) or false
                if not shown and item.itemID then
                    shown = pcall(GameTooltip.SetItemByID, GameTooltip, item.itemID)
                end
                if not shown and recipeSpellID and GameTooltip.SetSpellByID then
                    shown = pcall(GameTooltip.SetSpellByID, GameTooltip, recipeSpellID)
                end
                if shown then GameTooltip:Show() else GameTooltip:Hide() end
            end
        end)
        row:SetScript("OnLeave", function()
            if GameTooltip then GameTooltip:Hide() end
        end)

        rows[i] = row
    end

    container:EnableMouseWheel(true)
    container:SetScript("OnMouseWheel", function(_, delta)
        local maxOffset = math.max(0, #data - visibleRows)
        local newOffset = math.max(0, math.min(maxOffset, offset - delta * 2))
        if newOffset ~= offset then
            offset = newOffset
            container:Refresh()
            if onScrollCb then
                onScrollCb(offset + 1, math.min(#data, offset + visibleRows), data)
            end
        end
    end)

    local sortValMap = {}
    local sortTieMap = {}
    local sortIsStrMap = {}

    local function ResolveSortVal(entry, sortKey)
        if type(sortKey) == "function" then
            return sortKey(entry)
        end
        return entry and entry[sortKey]
    end

    local function SyncSelectedIndexFromKey(clearKeyIfMissing)
        if selectedKey == nil then
            selectedIndex = nil
            return
        end
        for idx, entry in ipairs(data) do
            if keyFn(entry) == selectedKey then
                selectedIndex = idx
                return
            end
        end
        selectedIndex = nil
        if clearKeyIfMissing then
            selectedKey = nil
        end
    end

    function container:ApplyActiveSort()
        UpdateHeaderLabels()
        if not activeSortCol or not data or #data <= 1 then return end
        local col = columns[activeSortCol]
        local sk = col and col.sortKey
        if not sk then return end
        local asc = activeSortAsc

        -- Pre-compute normalized sort values & tie-breakers once in O(N) instead of O(N log N) inside comparator!
        for i = 1, #data do
            local item = data[i]
            local raw = ResolveSortVal(item, sk)
            if type(raw) == "string" then
                sortValMap[item] = string.lower(raw)
                sortIsStrMap[item] = true
            else
                sortValMap[item] = raw
                sortIsStrMap[item] = false
            end
            local k = keyFn(item)
            sortTieMap[item] = (type(k) == "number") and k or tostring(k or "")
        end

        table.sort(data, function(a, b)
            local va, vb = sortValMap[a], sortValMap[b]
            if va == vb then
                local ta, tb = sortTieMap[a], sortTieMap[b]
                if type(ta) == type(tb) then return ta < tb end
                return tostring(ta) < tostring(tb)
            end
            if va == nil then return false end
            if vb == nil then return true end
            if sortIsStrMap[a] ~= sortIsStrMap[b] then
                local sa, sb = tostring(va), tostring(vb)
                if asc then return sa < sb else return sa > sb end
            end
            if asc then return va < vb else return va > vb end
        end)

        WGH.Utils.Wipe(sortValMap)
        WGH.Utils.Wipe(sortTieMap)
        WGH.Utils.Wipe(sortIsStrMap)
        SyncSelectedIndexFromKey(false)
    end

    function container:SetData(newData, preserveScroll)
        data = newData or {}
        self:ApplyActiveSort()
        local maxOffset = math.max(0, #data - visibleRows)
        if preserveScroll then
            offset = math.max(0, math.min(maxOffset, offset))
            SyncSelectedIndexFromKey(true)
        else
            offset = 0
            selectedIndex = nil
            selectedKey = nil
        end
        self:Refresh()
    end

    function container:SelectByIndex(idx)
        if idx and data[idx] then
            selectedIndex = idx
            selectedKey = keyFn(data[idx])
            if idx <= offset then
                offset = math.max(0, idx - 1)
            elseif idx > offset + visibleRows then
                offset = math.max(0, idx - visibleRows)
            end
        else
            selectedIndex = nil
            selectedKey = nil
        end
        self:Refresh()
    end

    function container:SetVisibleHeight(newHeight)
        newHeight = tonumber(newHeight) or height
        self:SetHeight(newHeight)
        visibleRows = math.max(1, math.min(maxPoolRows, math.floor((newHeight - 22) / rowHeight)))
        sbFrame:SetSize(10, visibleRows * rowHeight)
        offset = math.max(0, math.min(math.max(0, #data - visibleRows), offset))
        self:Refresh()
    end

    function container:GetSelected()
        return selectedIndex and data[selectedIndex] or nil
    end

    function container:GetActiveSortKey()
        local col = activeSortCol and columns[activeSortCol] or nil
        return col and col.sortKey or nil
    end

    function container:GetVisibleRange()
        return offset + 1, math.min(#data, offset + visibleRows), data
    end

    function container:SetOnScroll(fn)
        onScrollCb = fn
    end

    function container:Refresh()
        for i = visibleRows + 1, maxPoolRows do
            rows[i].dataIndex = nil
            rows[i]:Hide()
        end
        for i = 1, visibleRows do
            local row = rows[i]
            local idx = offset + i
            local entry = data[idx]
            if entry then
                row.dataIndex = idx
                row:Show()
                if idx == selectedIndex then
                    row.bg:SetColorTexture(0.36, 0.27, 0.10, 0.55)
                elseif idx % 2 == 0 then
                    row.bg:SetColorTexture(0.11, 0.09, 0.07, 0.65)
                else
                    row.bg:SetColorTexture(0.07, 0.06, 0.05, 0.65)
                end
                for cIdx, col in ipairs(columns) do
                    local val = col.getter and col.getter(entry) or ""
                    row.cells[cIdx]:SetText(val)
                end
            else
                row.dataIndex = nil
                row:Hide()
            end
        end

        local total = #data
        if total > visibleRows then
            local trackH = visibleRows * rowHeight
            local thumbH = math.max(18, math.floor(trackH * (visibleRows / total)))
            local maxOff = total - visibleRows
            curThumbH = thumbH
            sbFrame:Show()
            sbThumbBtn:SetHeight(thumbH)
            if not isThumbDragging then
                curThumbTop = (maxOff > 0) and math.floor((trackH - thumbH) * (offset / maxOff)) or 0
                sbThumbBtn:ClearAllPoints()
                sbThumbBtn:SetPoint("TOPRIGHT", sbFrame, "TOPRIGHT", 0, -curThumbTop)
            end
            sbThumbBtn:Show()
        else
            sbFrame:Hide()
            sbThumbBtn:Hide()
        end
    end

    return container
end
