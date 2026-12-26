local _, ns = ...
local WGH = ns.WGH

local Utils = {}
WGH.Utils = Utils

function Utils.Round(num)
    if not num then
        return 0
    end
    if num >= 0 then
        return math.floor(num + 0.5)
    else
        return math.ceil(num - 0.5)
    end
end

local ICON_GOLD   = "|TInterface\\MoneyFrame\\UI-GoldIcon:12:12:2:0|t"
local ICON_SILVER = "|TInterface\\MoneyFrame\\UI-SilverIcon:12:12:2:0|t"
local ICON_COPPER = "|TInterface\\MoneyFrame\\UI-CopperIcon:12:12:2:0|t"

function Utils.FormatMoney(copper, showSign)
    if copper == nil then
        return "|cff888888N/A|r"
    end
    copper = Utils.Round(copper)
    local prefix = ""
    if copper < 0 then
        prefix = "|cffff4444-|r"
        copper = -copper
    elseif showSign and copper > 0 then
        prefix = "|cff44ff44+|r"
    end

    local gold = math.floor(copper / 10000)
    local silver = math.floor((copper % 10000) / 100)
    local cop = copper % 100

    if gold > 0 then
        return string.format("%s%d%s %d%s %d%s", prefix, gold, ICON_GOLD, silver, ICON_SILVER, cop, ICON_COPPER)
    elseif silver > 0 then
        return string.format("%s%d%s %d%s", prefix, silver, ICON_SILVER, cop, ICON_COPPER)
    else
        return string.format("%s%d%s", prefix, cop, ICON_COPPER)
    end
end

-- Formats a profit/loss amount with full green text for positive (+) and full red text for negative (-)
function Utils.FormatProfitLoss(copper)
    if copper == nil then
        return "|cff888888N/A|r"
    end
    copper = Utils.Round(copper)
    local color, sign
    if copper > 0 then
        color = "|cff44ff44"
        sign = "+"
    elseif copper < 0 then
        color = "|cffff5555"
        sign = "-"
        copper = -copper
    else
        color = "|cffcccccc"
        sign = ""
    end

    local gold = math.floor(copper / 10000)
    local silver = math.floor((copper % 10000) / 100)
    local cop = copper % 100

    if gold > 0 then
        return string.format("%s%s%d%s %d%s %d%s|r", color, sign, gold, ICON_GOLD, silver, ICON_SILVER, cop, ICON_COPPER)
    elseif silver > 0 then
        return string.format("%s%s%d%s %d%s|r", color, sign, silver, ICON_SILVER, cop, ICON_COPPER)
    else
        return string.format("%s%s%d%s|r", color, sign, cop, ICON_COPPER)
    end
end

function Utils.FormatPercent(ratio)
    if not ratio then
        return ""
    end
    local pct = Utils.Round(ratio * 100)
    local color
    if pct <= 75 then
        color = "|cff00ff00" -- Great deal / cheap
    elseif pct <= 95 then
        color = "|cff88ff88"
    elseif pct <= 105 then
        color = "|cffffffff" -- Market average
    elseif pct <= 125 then
        color = "|cffffcc00"
    else
        color = "|cffff5555" -- Overpriced
    end
    return string.format("%s%d%%|r", color, pct)
end

function Utils.GetItemIDFromLink(itemLink)
    if type(itemLink) == "number" then
        return itemLink
    end
    if type(itemLink) ~= "string" then
        return nil
    end
    local id = itemLink:match("item:(%d+)")
    if id then
        return tonumber(id)
    end
    return tonumber(itemLink)
end

-- Extracts random-suffix ID from an itemLink (field 7 of |Hitem:id:ench:g1:g2:g3:g4:suffix:...|h), normalized to positive integer
function Utils.GetItemSuffixFromLink(itemLink)
    if type(itemLink) == "number" then
        return itemLink ~= 0 and math.abs(itemLink) or nil
    end
    if type(itemLink) ~= "string" then
        return nil
    end
    local suffixStr = itemLink:match("item:%d+:[^:]*:[^:]*:[^:]*:[^:]*:[^:]*:([%-]?%d+)")
    if suffixStr then
        local s = tonumber(suffixStr)
        if s and s ~= 0 then
            return math.abs(s)
        end
    end
    return nil
end

local sortScratch = {}

function Utils.Wipe(tbl)
    if not tbl then
        return {}
    end
    if wipe then
        return wipe(tbl)
    end
    for k in pairs(tbl) do
        tbl[k] = nil
    end
    return tbl
end

function Utils.TrimmedMean(values, trimFraction)
    local n = #values
    if n == 0 then
        return nil
    end
    if n <= 2 then
        local sum = 0
        for i = 1, n do
            sum = sum + values[i]
        end
        return Utils.Round(sum / n)
    end

    for i = 1, n do
        sortScratch[i] = values[i]
    end
    for i = n + 1, #sortScratch do
        sortScratch[i] = nil
    end
    table.sort(sortScratch)

    trimFraction = trimFraction or 0.15
    local trimCount = math.floor(n * trimFraction)
    local startIdx = 1 + trimCount
    local endIdx = n - trimCount
    if startIdx > endIdx then
        startIdx = 1
        endIdx = n
    end

    local sum = 0
    local count = 0
    for i = startIdx, endIdx do
        sum = sum + sortScratch[i]
        count = count + 1
    end
    if count == 0 then
        return nil
    end
    return Utils.Round(sum / count)
end

function Utils.Median(values)
    local n = #values
    if n == 0 then
        return nil
    end
    for i = 1, n do
        sortScratch[i] = values[i]
    end
    for i = n + 1, #sortScratch do
        sortScratch[i] = nil
    end
    table.sort(sortScratch)
    local mid = math.floor(n / 2)
    if n % 2 == 1 then
        return sortScratch[mid + 1]
    else
        return Utils.Round((sortScratch[mid] + sortScratch[mid + 1]) / 2)
    end
end

function Utils.GetDayKey(timestamp)
    timestamp = timestamp or time()
    return math.floor(timestamp / 86400)
end

local cachedDowDayKey = nil
local cachedDowVal = 1

function Utils.GetDayOfWeek(timestamp)
    timestamp = timestamp or time()
    local dk = math.floor(timestamp / 86400)
    if dk == cachedDowDayKey then
        return cachedDowVal
    end
    local d = date("*t", timestamp)
    cachedDowDayKey = dk
    cachedDowVal = (d and d.wday) or 1 -- 1 = Sunday .. 7 = Saturday
    return cachedDowVal
end

function Utils.TableCount(tbl)
    if not tbl then
        return 0
    end
    local c = 0
    for _ in pairs(tbl) do
        c = c + 1
    end
    return c
end

function Utils.FormatAge(seconds)
    if not seconds or seconds < 0 then
        seconds = 0
    end
    if seconds < 60 then
        return "just now"
    end
    local mins = math.floor(seconds / 60)
    if mins < 60 then
        return string.format("%dm ago", mins)
    end
    local hours = math.floor(mins / 60)
    local remMins = mins % 60
    if remMins == 0 then
        return string.format("%dh ago", hours)
    end
    return string.format("%dh %dm ago", hours, remMins)
end

local QUALITY_HEX = {
    [0] = "9d9d9d",
    [1] = "ffffff",
    [2] = "1eff00",
    [3] = "0070dd",
    [4] = "a335ee",
    [5] = "ff8000",
    [6] = "e6cc80",
    [7] = "00ccff",
}

function Utils.ColorByQuality(text, quality)
    local s = tostring(text or "?")
    if s:find("^|c") then
        return s
    end
    local hex = QUALITY_HEX[quality or 1] or "ffffff"
    return "|cff" .. hex .. s .. "|r"
end

-- Shared cell display resolver for item rows ({ itemID, itemLink, name }) without empty |h[]|h placeholders
function Utils.ResolveItemDisplay(entry, bracketFallback)
    if not entry then
        return "?"
    end
    if entry.itemLink and not entry.itemLink:find("|h%[%]|h") then
        return entry.itemLink
    end
    if entry.itemID and WGH.Compat then
        local name, link = WGH.Compat.GetItemInfoCached(entry.itemID)
        if not name and WGH.Compat.RequestLoadItemData then
            WGH.Compat.RequestLoadItemData(entry.itemID)
        end
        if link and not link:find("|h%[%]|h") then
            entry.itemLink = link
        end
        if name and name ~= "" then
            entry.name = name
        end
    end
    if entry.itemLink then
        return entry.itemLink
    end
    if entry.name and entry.name ~= "" then
        if bracketFallback and not entry.name:find("^%[") then
            return "|cffffffff[" .. entry.name .. "]|r"
        end
        return entry.name
    end
    return entry.itemID and ("Item " .. entry.itemID) or "?"
end

local specialFrameNames = {}
local specialFrameSet = {}
local closeSpecialHooked = false

-- Closes standalone WGH frames on ESC via a post-hook on CloseSpecialWindows (never mutates/taints Blizzard's UISpecialFrames!)
function Utils.RegisterSpecialFrame(frameName)
    if not frameName or frameName == "" or specialFrameSet[frameName] then
        return
    end
    specialFrameSet[frameName] = true
    specialFrameNames[#specialFrameNames + 1] = frameName

    if not closeSpecialHooked and hooksecurefunc and type(CloseSpecialWindows) == "function" then
        closeSpecialHooked = true
        hooksecurefunc("CloseSpecialWindows", function()
            for i = 1, #specialFrameNames do
                local f = _G[specialFrameNames[i]]
                if f and f.IsShown and f:IsShown() and f.Hide then
                    f:Hide()
                end
            end
        end)
    end
end

-- Attempts to Shift-Click insert an item link into an open Chat editBox (returns true if consumed)
function Utils.TryInsertItemLink(itemLink, itemID)
    if not (IsShiftKeyDown and IsShiftKeyDown()) then
        return false
    end
    local link = itemLink
    if (not link or link:find("|h%[%]|h")) and itemID and WGH.Compat then
        local _, cachedLink = WGH.Compat.GetItemInfo(itemID)
        link = cachedLink
    end
    if not link then
        return false
    end
    if ChatEdit_GetActiveWindow and ChatEdit_GetActiveWindow() then
        if ChatEdit_InsertLink and ChatEdit_InsertLink(link) then
            return true
        end
    end
    if ChatFrameUtil and ChatFrameUtil.GetActiveWindow and ChatFrameUtil.GetActiveWindow() and ChatFrameUtil.InsertLink then
        if ChatFrameUtil.InsertLink(link) then
            return true
        end
    end
    return false
end
