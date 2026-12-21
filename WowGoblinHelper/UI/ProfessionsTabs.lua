local _, ns = ...
local WGH = ns.WGH
local Professions = WGH:GetModule("Professions")

-- Tab 1: Profitable Crafts state
local profitList, profitDetail, profitSearchBox, profitableOnlyBtn
local selectedEval = nil
local showProfitableOnly = false

-- Tab 2: Queue & Shopping state
local queueList, shoppingList, shoppingTotalText, stockScopeBtn
local selectedQueueEntry = nil

-- Tab 3: Skill-Up Planner state
local skillList, skillModeBtn, skillDetail, skillCapBanner, skillCapBannerText
local useNetResale = true
local selectedSkillEntry = nil

local function FormatRecipeCraftCost(e)
    if not e or e.craftCost == nil then
        return WGH.Utils.FormatMoney(nil)
    end
    if e.hasBoPReagents then
        if e.craftCost > 0 then
            return "|cffffaa44[!]|r " .. WGH.Utils.FormatMoney(e.craftCost)
        end
        return "|cffffaa44BoP Only|r"
    end
    return WGH.Utils.FormatMoney(e.craftCost)
end

--------------------------------------------------------------------------------
-- TAB 1: PROFITABLE CRAFTS
--------------------------------------------------------------------------------
function Professions:BuildProfitView()
    local panel = self:GetPanel()
    if not panel then
        return
    end
    local view = CreateFrame("Frame", nil, panel)
    view:SetPoint("TOPLEFT", 12, -70)
    view:SetPoint("BOTTOMRIGHT", -12, 12)
    self.views.PROFIT = view

    profitSearchBox = WGH.Widgets.CreateSearchBox(view, 210, "Filter recipes...", function()
        self:RefreshProfits()
    end)
    profitSearchBox:SetPoint("TOPLEFT", 6, -2)

    profitableOnlyBtn = WGH.Widgets.CreateButton(view, "Filter: Profit > 0", 126, 22, function()
        showProfitableOnly = not showProfitableOnly
        self:RefreshProfits()
    end)
    profitableOnlyBtn:SetPoint("TOPRIGHT", 0, -2)

    local cols = {
        {
            title = "Recipe",
            width = 216,
            defaultAsc = true,
            sortKey = function(e) return e.recipe and e.recipe.name or "" end,
            getter = function(e)
                e.itemID = e.recipe.outputItemID
                e.itemLink = e.recipe.outputLink
                return e.recipe.outputLink or e.recipe.name
            end,
        },
        { title = "Craft Cost", width = 104, align = "RIGHT", defaultAsc = true, sortKey = "craftCost", getter = FormatRecipeCraftCost },
        { title = "AH Net", width = 104, align = "RIGHT", sortKey = "ahNet", getter = function(e) return WGH.Utils.FormatMoney(e.ahNet) end },
        { title = "Profit", width = 112, align = "RIGHT", defaultSort = true, sortKey = "netProfit", getter = function(e) return WGH.Utils.FormatProfitLoss(e.netProfit) end },
        {
            title = "Margin",
            width = 60,
            align = "RIGHT",
            sortKey = "marginPct",
            getter = function(e)
                if not e.marginPct then return "|cff888888-|r" end
                local pct = WGH.Utils.Round(e.marginPct * 100)
                local col = pct > 0 and "|cff44ff44" or (pct < 0 and "|cffff5555" or "|cffcccccc")
                local sign = pct > 0 and "+" or ""
                return string.format("%s%s%d%%|r", col, sign, pct)
            end,
        },
    }

    profitList = WGH.Widgets.CreateScrollList(view, 626, 298, 22, cols, function(entry)
        selectedEval = entry
        self:UpdateProfitDetail()
        if entry and entry.recipe then
            WGH.Compat.SelectRecipeInFrame(entry.recipe.recipeID)
        end
    end)
    profitList:SetPoint("TOPLEFT", 0, -28)

    profitDetail = view:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    profitDetail:SetPoint("BOTTOMLEFT", 4, 30)
    profitDetail:SetWidth(618)
    profitDetail:SetHeight(34)
    profitDetail:SetJustifyH("LEFT")
    profitDetail:SetJustifyV("BOTTOM")
    profitDetail:SetWordWrap(true)
    profitDetail:SetText("|cffaaaaaaSelect a recipe to see per-reagent cost breakdown and queue options.|r")

    local openQueueBtn = WGH.Widgets.CreateButton(view, "View Queue", 96, 24, function()
        self:SwitchTab("QUEUE")
    end)
    openQueueBtn:SetPoint("BOTTOMLEFT", 0, 2)

    local profitQ5Btn = WGH.Widgets.CreateButton(view, "Queue +5", 84, 24, function()
        if selectedEval and selectedEval.recipe then
            WGH:GetModule("CraftingQueue"):Add(selectedEval.recipe, 5)
            WGH:Print("Queued 5x " .. selectedEval.recipe.name .. ".")
        else
            WGH:Print("Select a recipe first to queue.")
        end
    end)
    profitQ5Btn:SetPoint("BOTTOMRIGHT", 0, 2)

    local profitQ1Btn = WGH.Widgets.CreateButton(view, "Queue +1", 84, 24, function()
        if selectedEval and selectedEval.recipe then
            WGH:GetModule("CraftingQueue"):Add(selectedEval.recipe, 1)
            WGH:Print("Queued 1x " .. selectedEval.recipe.name .. ".")
        else
            WGH:Print("Select a recipe first to queue.")
        end
    end)
    profitQ1Btn:SetPoint("RIGHT", profitQ5Btn, "LEFT", -6, 0)
end

function Professions:RefreshProfits()
    local crafting = WGH:GetModule("Crafting")
    if not crafting or not profitList then
        return
    end
    if profitableOnlyBtn then
        if showProfitableOnly then
            if profitableOnlyBtn.LockHighlight then profitableOnlyBtn:LockHighlight() end
        else
            if profitableOnlyBtn.UnlockHighlight then profitableOnlyBtn:UnlockHighlight() end
        end
    end

    local allEvals = crafting:EvaluateActiveRecipes()
    local query = profitSearchBox and (profitSearchBox:GetText() or "") or ""
    query = string.lower(query:match("^%s*(.-)%s*$") or "")

    local filtered = {}
    for _, ev in ipairs(allEvals) do
        local passProfit = (not showProfitableOnly) or (ev.netProfit and ev.netProfit > 0)
        if passProfit then
            if query == "" or string.find(string.lower(ev.recipe.name or ""), query, 1, true) then
                filtered[#filtered + 1] = ev
            end
        end
    end

    profitList:SetData(filtered, true)
    selectedEval = profitList:GetSelected()
    self:UpdateProfitDetail()
end

function Professions:UpdateProfitDetail()
    if not profitDetail then
        return
    end
    if not selectedEval then
        profitDetail:SetText("|cffaaaaaaSelect a recipe to see per-reagent cost breakdown and queue options.|r")
        return
    end
    local e = selectedEval
    local parts = {}
    for _, b in ipairs(e.breakdown or {}) do
        local tag = ""
        local costStr
        if b.method == "BOP" then
            costStr = "|cffffaa44BoP (Farm)|r"
        else
            if b.method == "VENDOR" then
                tag = " |cff44ff44(Vendor)|r"
            elseif b.method == "CRAFT" then
                tag = b.isBoP and " |cffffaa44(Sub-craft+BoP)|r" or " |cff44ff44(Sub-craft)|r"
            end
            costStr = b.totalCost and WGH.Utils.FormatMoney(b.totalCost) or "|cffff5555?|r"
        end
        parts[#parts + 1] = string.format("%dx %s: %s%s", b.count, b.name, costStr, tag)
    end
    local text = table.concat(parts, "  |  ")
    if e.bonusYieldPct and e.bonusYieldPct > 0 then
        text = text .. string.format("   |cff44ff44[Master Chef +%d%%: %.1fx avg]|r", e.bonusYieldPct, e.expectedOutput or 1)
    end
    if e.subCrafts and #e.subCrafts > 0 then
        local s = e.subCrafts[1]
        text = text .. string.format("   |cff44ff44[Saves %s crafting %s]|r", WGH.Utils.FormatMoney(s.totalSavings), s.name)
    elseif e.missingPriceCount > 0 then
        text = text .. "   |cffffcc00(Scan AH for missing mat prices)|r"
    end
    profitDetail:SetText(text)
end

--------------------------------------------------------------------------------
-- TAB 2: CRAFTING QUEUE & AUTO SHOPPING LIST
--------------------------------------------------------------------------------
function Professions:BuildQueueView()
    local panel = self:GetPanel()
    if not panel then
        return
    end
    local view = CreateFrame("Frame", nil, panel)
    view:SetPoint("TOPLEFT", 12, -70)
    view:SetPoint("BOTTOMRIGHT", -12, 12)
    self.views.QUEUE = view

    local qCols = {
        {
            title = "Queued Recipe",
            width = 418,
            getter = function(e)
                e.itemID = e.outputItemID
                e.itemLink = e.outputLink
                return e.outputLink or e.name
            end,
        },
        { title = "Qty", width = 64, align = "RIGHT", getter = function(e) return tostring(e.qty) end },
        { title = "Reagents", width = 114, align = "RIGHT", getter = function(e) return tostring(e.reagents and #e.reagents or 0) .. " types" end },
    }

    queueList = WGH.Widgets.CreateScrollList(view, 626, 138, 22, qCols, function(entry)
        selectedQueueEntry = entry
    end)
    queueList:SetPoint("TOPLEFT", 0, 0)

    local remBtn = WGH.Widgets.CreateButton(view, "Remove 1", 80, 22, function()
        if selectedQueueEntry then
            WGH:GetModule("CraftingQueue"):Remove(selectedQueueEntry.recipeID, 1)
        end
    end)
    remBtn:SetPoint("TOPLEFT", queueList, "BOTTOMLEFT", 0, -4)

    local clearBtn = WGH.Widgets.CreateButton(view, "Clear Queue", 90, 22, function()
        WGH:GetModule("CraftingQueue"):Clear()
    end)
    clearBtn:SetPoint("LEFT", remBtn, "RIGHT", 5, 0)

    local popoutBtn = WGH.Widgets.CreateButton(view, "Pop Out List", 96, 22, function()
        local pop = WGH:GetModule("ShoppingPopout")
        if pop and pop.Toggle then
            pop:Toggle()
        end
    end)
    popoutBtn:SetPoint("LEFT", clearBtn, "RIGHT", 5, 0)

    stockScopeBtn = WGH.Widgets.CreateButton(view, "Stock: All Alts", 112, 22, function()
        local cq = WGH:GetModule("CraftingQueue")
        if cq then
            cq:SetStockAllAlts(not cq:GetStockAllAlts())
        end
    end)
    stockScopeBtn:SetPoint("LEFT", popoutBtn, "RIGHT", 5, 0)

    local craftQBtn = WGH.Widgets.CreateButton(view, "Craft 1 Queued", 112, 22, function()
        if not selectedQueueEntry or not selectedQueueEntry.recipe then
            WGH:Print("Select a queued recipe first.")
            return
        end
        local canCraft, reason = WGH.Compat.CanCraftRecipeNow(selectedQueueEntry.recipe)
        if not canCraft then
            if reason == "no_window" then
                WGH:Print("Open your profession window first to craft.")
            elseif reason == "wrong_profession" then
                WGH:Print("Open " .. (selectedQueueEntry.profession or "the matching profession") .. " to craft " .. selectedQueueEntry.name .. ".")
            else
                WGH:Print("Missing reagents in your bags to craft " .. selectedQueueEntry.name .. ".")
            end
            return
        end
        WGH.Compat.CraftRecipe(selectedQueueEntry.recipe, 1)
    end)
    craftQBtn:SetPoint("TOPRIGHT", queueList, "BOTTOMRIGHT", 0, -4)

    local sCols = {
        {
            title = "Missing Reagent (click AH items to search)",
            width = 286,
            getter = function(s)
                local display = WGH.Utils.ResolveItemDisplay(s)
                if s.source == "VENDOR" then
                    return "|cff44ff44[Vendor]|r " .. display
                elseif s.source == "BOP" then
                    return "|cffffaa44[BoP]|r " .. display
                end
                return display
            end,
        },
        { title = "Need", width = 52, align = "RIGHT", getter = function(s) return tostring(s.needed) end },
        { title = "Own", width = 52, align = "RIGHT", getter = function(s) return tostring(s.owned) end },
        { title = "Buy", width = 52, align = "RIGHT", getter = function(s) return "|cffffcc00" .. tostring(s.missing) .. "|r" end },
        {
            title = "Est Cost",
            width = 148,
            align = "RIGHT",
            getter = function(s)
                if s.source == "BOP" then
                    return "|cffffaa44Farm (BoP)|r"
                end
                return WGH.Utils.FormatMoney(s.totalCost)
            end,
        },
    }

    shoppingList = WGH.Widgets.CreateScrollList(view, 626, 184, 22, sCols, function(s)
        if s.source == "VENDOR" then
            local crafting = WGH:GetModule("Crafting")
            local src = (crafting and crafting.GetVendorSupplySource and crafting:GetVendorSupplySource(s.itemID)) or "NPC Supplier"
            WGH:Print("Buy " .. tostring(s.missing) .. "x " .. (s.itemLink or s.name) .. " from |cffffd100" .. src .. "|r (" .. WGH.Utils.FormatMoney(s.unitPrice) .. " each).")
            return
        elseif s.source == "BOP" then
            WGH:Print("Farm " .. tostring(s.missing) .. "x " .. (s.itemLink or s.name) .. " — |cffffaa44Bind on Pickup|r reagent (cannot be bought on the AH).")
            return
        end
        local ah = WGH:GetModule("AuctionHouse")
        if ah then
            local searchName = (s.name and not s.name:find("^Item %d+$")) and s.name or WGH.Compat.GetItemInfoCached(s.itemID)
            ah:RunAHSearchByItem(s.itemID, searchName)
        end
    end)
    shoppingList:SetPoint("TOPLEFT", 0, -170)

    shoppingTotalText = view:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    shoppingTotalText:SetPoint("BOTTOMLEFT", 4, 6)
    shoppingTotalText:SetText("Total Estimated Shopping Cost: 0c")
end

function Professions:RefreshQueueAndShopping()
    local cq = WGH:GetModule("CraftingQueue")
    if not cq or not queueList or not shoppingList then
        return
    end
    if stockScopeBtn then
        local allAlts = cq:GetStockAllAlts()
        stockScopeBtn:SetText(allAlts and "Stock: All Alts" or "Stock: This Char")
    end
    local qEntries = cq:GetList()
    local shopping, grandTotal = cq:GetShoppingList()
    queueList:SetData(qEntries, true)
    selectedQueueEntry = queueList:GetSelected()
    shoppingList:SetData(shopping, true)
    if #qEntries > 0 and #shopping == 0 then
        shoppingTotalText:SetText("|cff44ff44All queued reagents acquired (including mail/alts)! Ready to craft.|r")
    else
        shoppingTotalText:SetText("Total Estimated Shopping Cost: " .. WGH.Utils.FormatMoney(grandTotal) .. "  |cff888888(Active AH excluded)|r")
    end
end

--------------------------------------------------------------------------------
-- TAB 3: CHEAPEST SKILL-UP PLANNER
--------------------------------------------------------------------------------
function Professions:BuildSkillUpView()
    local panel = self:GetPanel()
    if not panel then
        return
    end
    local view = CreateFrame("Frame", nil, panel)
    view:SetPoint("TOPLEFT", 12, -70)
    view:SetPoint("BOTTOMRIGHT", -12, 12)
    self.views.SKILLUP = view
    local planner = WGH:GetModule("SkillUpPlanner")

    local bannerTemplate = BackdropTemplateMixin and "BackdropTemplate" or nil
    skillCapBanner = CreateFrame("Frame", nil, view, bannerTemplate)
    skillCapBanner:SetPoint("TOPLEFT", 0, 0)
    skillCapBanner:SetSize(626, 24)
    if skillCapBanner.SetBackdrop then
        skillCapBanner:SetBackdrop({
            bgFile = "Interface\\Buttons\\WHITE8x8",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            edgeSize = 10,
            insets = { left = 2, right = 2, top = 2, bottom = 2 },
        })
        skillCapBanner:SetBackdropColor(0.28, 0.14, 0.03, 0.95)
        skillCapBanner:SetBackdropBorderColor(0.95, 0.65, 0.18, 0.95)
    end
    skillCapBannerText = skillCapBanner:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    skillCapBannerText:SetPoint("LEFT", 10, 0)
    skillCapBannerText:SetPoint("RIGHT", -10, 0)
    skillCapBannerText:SetJustifyH("LEFT")
    skillCapBannerText:SetWordWrap(false)
    skillCapBanner:Hide()

    local cols = {
        {
            title = "Recipe",
            width = 186,
            defaultAsc = true,
            sortKey = function(s) return s.recipe and s.recipe.name or "" end,
            getter = function(s)
                s.itemID = s.recipe.outputItemID
                s.itemLink = s.recipe.outputLink
                return s.recipe.outputLink or s.recipe.name
            end,
        },
        {
            title = "Chance",
            width = 88,
            sortKey = "chance",
            getter = function(s)
                return planner and planner:GetDifficultyLabel(s.difficulty) or ""
            end,
        },
        { title = "Craft Cost", width = 102, align = "RIGHT", defaultAsc = true, sortKey = "craftCost", getter = FormatRecipeCraftCost },
        { title = "Net / Craft", width = 108, align = "RIGHT", sortKey = "netPerCraft", getter = function(s) return WGH.Utils.FormatProfitLoss(s.netPerCraft) end },
        {
            title = "Net / +1 Skill",
            width = 112,
            align = "RIGHT",
            defaultSort = true,
            sortKey = function(s) return s.netPerPoint or -s.costPerPoint end,
            getter = function(s) return WGH.Utils.FormatProfitLoss(s.netPerPoint or -s.costPerPoint) end,
        },
    }

    skillList = WGH.Widgets.CreateScrollList(view, 626, 332, 22, cols, function(entry)
        selectedSkillEntry = entry
        if entry and entry.recipe then
            WGH.Compat.SelectRecipeInFrame(entry.recipe.recipeID)
        end
        if skillDetail then
            local srcNote = ""
            if entry.resaleSource == "VENDOR" then
                srcNote = " [resale: NPC Vendor]"
            elseif entry.resaleSource == "AH" then
                srcNote = " [resale: AH Net]"
            end
            skillDetail:SetText(string.format(
                "%s (%d%% skill-up) — Per craft: %s  |  Per +1 skill: %s%s",
                entry.recipe.name,
                WGH.Utils.Round(entry.chance * 100),
                WGH.Utils.FormatProfitLoss(entry.netPerCraft),
                WGH.Utils.FormatProfitLoss(entry.netPerPoint or -entry.costPerPoint),
                srcNote
            ))
        end
    end)
    skillList:SetPoint("TOPLEFT", 0, 0)

    skillDetail = view:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    skillDetail:SetPoint("BOTTOMLEFT", 4, 34)
    skillDetail:SetText("Ranked by best expected net per +1 skill point (Net / +1 Skill = Net / Craft / Skill-Up %).")

    skillModeBtn = WGH.Widgets.CreateButton(view, "Mode: Net Resale", 130, 24, function()
        useNetResale = not useNetResale
        skillModeBtn:SetText(useNetResale and "Mode: Net Resale" or "Mode: Raw Mats")
        self:RefreshSkillUp()
    end)
    skillModeBtn:SetPoint("BOTTOMLEFT", 0, 2)

    local q5Btn = WGH.Widgets.CreateButton(view, "Queue +5", 84, 24, function()
        if selectedSkillEntry then
            WGH:GetModule("CraftingQueue"):Add(selectedSkillEntry.recipe, 5)
            WGH:Print("Queued 5x " .. selectedSkillEntry.recipe.name .. " for leveling.")
        else
            WGH:Print("Select a recipe first to queue.")
        end
    end)
    q5Btn:SetPoint("BOTTOMRIGHT", 0, 2)

    local q1Btn = WGH.Widgets.CreateButton(view, "Queue +1", 84, 24, function()
        if selectedSkillEntry then
            WGH:GetModule("CraftingQueue"):Add(selectedSkillEntry.recipe, 1)
            WGH:Print("Queued 1x " .. selectedSkillEntry.recipe.name .. " for leveling.")
        else
            WGH:Print("Select a recipe first to queue.")
        end
    end)
    q1Btn:SetPoint("RIGHT", q5Btn, "LEFT", -6, 0)
end

function Professions:RefreshSkillUp()
    local planner = WGH:GetModule("SkillUpPlanner")
    if not planner or not skillList then
        return
    end
    local plan, capState, skill, maxSkill = planner:GetPlanForActiveProfession(useNetResale)
    if skillCapBanner and skillCapBannerText then
        if capState == "TIER_CAPPED" then
            local profName = WGH.Compat.GetCurrentProfessionInfo()
            skillCapBannerText:SetText(string.format(
                "|cffffcc00Tier Cap Reached (%s %d/%d):|r |cffffffffVisit a trainer to unlock the next rank before crafting!|r",
                profName or "Skill",
                skill or 0,
                maxSkill or 0
            ))
            skillCapBanner:Show()
            skillList:ClearAllPoints()
            skillList:SetPoint("TOPLEFT", 0, -28)
            skillList:SetVisibleHeight(304)
        else
            skillCapBanner:Hide()
            skillList:ClearAllPoints()
            skillList:SetPoint("TOPLEFT", 0, 0)
            skillList:SetVisibleHeight(332)
        end
    end
    skillList:SetData(plan, true)
    selectedSkillEntry = skillList:GetSelected()
end
