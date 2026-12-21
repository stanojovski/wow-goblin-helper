local _, ns = ...
local WGH = ns.WGH
local Widgets = WGH.Widgets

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
