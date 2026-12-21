local _, ns = ...
local WGH = ns.WGH

local Professions = WGH:RegisterModule("Professions", {})
Professions.views = {}

local panel = nil
local toggleBtn = nil
local titleText = nil
local activeTab = "PROFIT"
local tabs = {}
local onShowHooked = {}
local onHideHooked = {}

-- Inline Blizzard Professions overlay state
local inlineOverlay = nil
local inlineCraftHit = nil
local activeInlineEval = nil
local inlineHooked = false
local inlineLines = {}
local itemInfoPending = false

function Professions:GetPanel()
    return panel
end

function Professions:GetActiveTab()
    return activeTab
end

function Professions:SyncWindowEvents()
    local E = WGH.Events
    if not WGH:IsModuleEnabled("Professions") then
        E:UnregisterAll(self)
        return
    end
    E:Register("TRADE_SKILL_SHOW", self, self.OnTradeSkillShow)
    local blizzOpen = (WGH.Compat.GetTradeSkillParentFrame() ~= nil)
    local panelOpen = (panel ~= nil and panel:IsShown())
    if blizzOpen or panelOpen then
        E:Register("TRADE_SKILL_CLOSE", self, self.OnTradeSkillClose)
        E:Register("TRADE_SKILL_LIST_UPDATE", self, self.OnTradeSkillListUpdate)
        E:Register("TRADE_SKILL_DATA_SOURCE_CHANGED", self, self.OnTradeSkillListUpdate)
        E:Register("SKILL_LINES_CHANGED", self, self.OnTradeSkillListUpdate)
        E:Register("BAG_UPDATE_DELAYED", self, self.OnBagUpdate)
        E:Register("GET_ITEM_INFO_RECEIVED", self, self.OnItemInfoReceived)
        E:Register("ITEM_DATA_LOAD_RESULT", self, self.OnItemInfoReceived)
    else
        E:Unregister("TRADE_SKILL_CLOSE", self)
        E:Unregister("TRADE_SKILL_LIST_UPDATE", self)
        E:Unregister("TRADE_SKILL_DATA_SOURCE_CHANGED", self)
        E:Unregister("SKILL_LINES_CHANGED", self)
        E:Unregister("BAG_UPDATE_DELAYED", self)
        E:Unregister("GET_ITEM_INFO_RECEIVED", self)
        E:Unregister("ITEM_DATA_LOAD_RESULT", self)
    end
end

function Professions:OnEnable()
    self:SyncWindowEvents()
    if WGH.Compat.GetTradeSkillParentFrame() then
        self:EnsureToggleButton()
        self:EnsureInlineOverlay()
    end
end

function Professions:OnDisable()
    WGH.Events:UnregisterAll(self)
    if panel then panel:Hide() end
    if toggleBtn then toggleBtn:Hide() end
    if inlineOverlay then inlineOverlay:Hide() end
end

function Professions:OnTradeSkillShow()
    self:SyncWindowEvents()
    self:EnsureToggleButton()
    self:EnsureInlineOverlay()
    WGH.Compat.After(0.1, function()
        self:SyncWindowEvents()
        self:EnsureToggleButton()
        self:EnsureInlineOverlay()
        local crafting = WGH:GetModule("Crafting")
        if crafting then
            crafting:ScanCurrentProfession()
        end
        if panel and panel:IsShown() then
            self:RefreshActiveTab()
        end
        self:RefreshCurrentInlineRecipe()
    end)
end

function Professions:OnTradeSkillClose()
    -- Switching between professions via side-tabs fires TRADE_SKILL_CLOSE while ProfessionsFrame stays open!
    -- Defer 1 tick and only hide if the Blizzard profession frame actually closed.
    WGH.Compat.After(0, function()
        if WGH.Compat.GetTradeSkillParentFrame() then
            self:SyncWindowEvents()
            self:EnsureToggleButton()
            return
        end
        if toggleBtn then
            toggleBtn:Hide()
        end
        if inlineOverlay then
            inlineOverlay:Hide()
        end
        local s = WGH.Database:GetSettings()
        if (not s or not s.professions or s.professions.closeWithBlizzardFrame ~= false) and panel then
            panel:Hide()
        end
        self:SyncWindowEvents()
    end)
end

function Professions:OnTradeSkillListUpdate()
    self:EnsureToggleButton()
    local crafting = WGH:GetModule("Crafting")
    if crafting then
        crafting:ScanCurrentProfession()
    end
    if panel and panel:IsShown() then
        self:RefreshActiveTab()
    end
    self:RefreshCurrentInlineRecipe()
end

function Professions:OnBagUpdate()
    if panel and panel:IsShown() and activeTab == "QUEUE" and self.RefreshQueueAndShopping then
        self:RefreshQueueAndShopping()
    end
end

function Professions:OnQueueUpdated()
    if panel and panel:IsShown() and activeTab == "QUEUE" and self.RefreshQueueAndShopping then
        self:RefreshQueueAndShopping()
    end
end

function Professions:OnItemInfoReceived(_, _, success)
    if not success or itemInfoPending then
        return
    end
    local profShown = (ProfessionsFrame and ProfessionsFrame:IsShown()) or (panel and panel:IsShown())
    if not profShown then
        return
    end
    itemInfoPending = true
    WGH.Compat.After(0.25, function()
        itemInfoPending = false
        if panel and panel:IsShown() then
            self:RefreshActiveTab()
        end
        self:RefreshCurrentInlineRecipe()
    end)
end

function Professions:EnsureToggleButton()
    local parent = WGH.Compat.GetTradeSkillParentFrame()
    if not parent then
        return
    end
    if not toggleBtn then
        toggleBtn = WGH.Widgets.CreateButton(parent, "Goblin Helper", 108, 19, function()
            self:TogglePanel()
        end)
    else
        toggleBtn:SetParent(parent)
        toggleBtn:SetSize(108, 19)
    end
    local closeBtn = parent.CloseButton
    local nineSlice = parent.NineSlice
    local titleCont = parent.TitleContainer
    toggleBtn:ClearAllPoints()
    if titleCont then
        toggleBtn:SetPoint("RIGHT", titleCont, "RIGHT", -4, 0)
    else
        toggleBtn:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -28, -2)
    end
    if closeBtn and closeBtn.GetFrameStrata then
        toggleBtn:SetFrameStrata(closeBtn:GetFrameStrata())
    else
        toggleBtn:SetFrameStrata("HIGH")
    end
    local targetLevel = parent:GetFrameLevel() + 550
    if closeBtn and closeBtn.GetFrameLevel then
        targetLevel = math.max(targetLevel, closeBtn:GetFrameLevel() + 5)
    end
    if nineSlice and nineSlice.GetFrameLevel then
        targetLevel = math.max(targetLevel, nineSlice:GetFrameLevel() + 20)
    end
    if titleCont and titleCont.GetFrameLevel then
        targetLevel = math.max(targetLevel, titleCont:GetFrameLevel() + 10)
    end
    toggleBtn:SetFrameLevel(targetLevel)
    toggleBtn:Show()

    if not onShowHooked[parent] and parent.HookScript then
        onShowHooked[parent] = true
        parent:HookScript("OnShow", function()
            self:EnsureToggleButton()
        end)
    end
    if not onHideHooked[parent] and parent.HookScript then
        onHideHooked[parent] = true
        parent:HookScript("OnHide", function()
            self:OnTradeSkillClose()
        end)
    end
end

--------------------------------------------------------------------------------
-- INLINE BLIZZARD PROFESSIONS OVERLAY (Craft Cost / AH Buyout / AH Net / Profit)
--------------------------------------------------------------------------------
function Professions:EnsureInlineOverlay()
    local schematicForm = ProfessionsFrame and ProfessionsFrame.CraftingPage and ProfessionsFrame.CraftingPage.SchematicForm
    if not schematicForm then
        return
    end

    if not inlineOverlay then
        inlineOverlay = CreateFrame("Frame", "WowGoblinHelperProfInline", schematicForm)
        inlineOverlay:SetSize(250, 114)

        local header = inlineOverlay:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        header:SetPoint("TOPLEFT", 0, 0)
        header:SetText("|cffffd100Goblin Helper|r")
        inlineOverlay.header = header

        local rowDefs = {
            { key = "craftCost", label = "Craft Cost:" },
            { key = "ahBuyout",  label = "AH Buyout:" },
            { key = "ahNet",     label = "AH Net (5% cut):" },
            { key = "profit",    label = "Profit:" },
            { key = "margin",    label = "Margin:" },
        }
        for i, def in ipairs(rowDefs) do
            local y = -20 - (i - 1) * 15
            local lbl = inlineOverlay:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            lbl:SetPoint("TOPLEFT", 0, y)
            lbl:SetText("|cffcccccc" .. def.label .. "|r")

            local val = inlineOverlay:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            val:SetPoint("TOPRIGHT", inlineOverlay, "TOPRIGHT", 0, y)
            val:SetJustifyH("RIGHT")
            inlineLines[def.key] = val
        end

        local tip = inlineOverlay:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        tip:SetPoint("TOPLEFT", 0, -98)
        tip:SetWidth(250)
        tip:SetJustifyH("LEFT")
        inlineLines.tip = tip

        inlineCraftHit = CreateFrame("Frame", nil, inlineOverlay)
        inlineCraftHit:SetPoint("TOPLEFT", 0, -18)
        inlineCraftHit:SetSize(250, 17)
        inlineCraftHit:EnableMouse(false)
        inlineCraftHit:SetScript("OnEnter", function(hit)
            local ev = activeInlineEval
            if not (ev and ev.hasBoPReagents and GameTooltip) then
                return
            end
            GameTooltip:SetOwner(hit, "ANCHOR_RIGHT")
            GameTooltip:AddLine("|cffffd100Craft Cost (Buyable Mats Only)|r")
            GameTooltip:AddLine("Buyable Reagents: |cffffffff" .. WGH.Utils.FormatMoney(ev.craftCost or 0) .. "|r", 0.85, 0.85, 0.85)
            GameTooltip:AddLine(" ")
            GameTooltip:AddLine("|cffffaa44Excludes BoP mats (must farm):|r")
            local bopList = ev.excludedBoP or {}
            for _, b in ipairs(bopList) do
                GameTooltip:AddLine("  • " .. tostring(b.count or 1) .. "x " .. tostring(b.itemLink or b.name or "BoP Item"), 0.9, 0.9, 0.9)
            end
            if ev.netProfit and ev.netProfit > 0 and #bopList == 1 and (bopList[1].count or 0) > 0 then
                local perBoP = WGH.Utils.Round(ev.netProfit / bopList[1].count)
                GameTooltip:AddLine(" ")
                GameTooltip:AddLine(
                    "|cff44ff44Implied value per " .. tostring(bopList[1].name or "BoP mat") .. ":|r " .. WGH.Utils.FormatMoney(perBoP),
                    0.85, 0.85, 0.85
                )
            end
            GameTooltip:Show()
        end)
        inlineCraftHit:SetScript("OnLeave", function(hit)
            if GameTooltip and GameTooltip:GetOwner() == hit then
                GameTooltip:Hide()
            end
        end)
        inlineCraftHit:Hide()
    end

    if not inlineHooked and hooksecurefunc and schematicForm.Init then
        inlineHooked = true
        hooksecurefunc(schematicForm, "Init", function(form, recipeInfo)
            if not WGH:IsModuleEnabled("Professions") then
                if inlineOverlay then inlineOverlay:Hide() end
                return
            end
            self:UpdateInlineOverlay(form, recipeInfo)
        end)
    end
end

function Professions:RefreshCurrentInlineRecipe()
    local schematicForm = ProfessionsFrame and ProfessionsFrame.CraftingPage and ProfessionsFrame.CraftingPage.SchematicForm
    if not schematicForm or not schematicForm:IsShown() then
        return
    end
    local recipeInfo = schematicForm.GetRecipeInfo and schematicForm:GetRecipeInfo() or schematicForm.currentRecipeInfo
    if recipeInfo then
        self:UpdateInlineOverlay(schematicForm, recipeInfo)
    end
end

function Professions:UpdateInlineOverlay(schematicForm, recipeInfo)
    if not inlineOverlay then
        self:EnsureInlineOverlay()
    end
    if not inlineOverlay then
        return
    end
    if not recipeInfo or not recipeInfo.recipeID then
        inlineOverlay:Hide()
        return
    end

    inlineOverlay:ClearAllPoints()
    if schematicForm and schematicForm.Reagents and schematicForm.Reagents:IsShown() then
        inlineOverlay:SetPoint("TOPLEFT", schematicForm.Reagents, "BOTTOMLEFT", 0, -16)
    elseif schematicForm then
        inlineOverlay:SetPoint("BOTTOMLEFT", schematicForm, "BOTTOMLEFT", 24, 46)
    end

    local crafting = WGH:GetModule("Crafting")
    local pricing = WGH:GetModule("Pricing")
    if not crafting or not pricing then
        inlineOverlay:Hide()
        return
    end

    local active = crafting:GetActiveRecipes()
    if #active == 0 then
        active = crafting:ScanCurrentProfession()
    end
    local targetRecipe = nil
    for _, r in ipairs(active) do
        if r.recipeID == recipeInfo.recipeID then
            targetRecipe = r
            break
        end
    end
    if not targetRecipe then
        inlineOverlay:Hide()
        return
    end

    local eval = crafting:EvaluateRecipe(targetRecipe, crafting.BestPriceLookup, crafting:GetRecipeMap())
    if not eval then
        activeInlineEval = nil
        inlineOverlay:Hide()
        return
    end
    activeInlineEval = eval

    if eval.hasBoPReagents and eval.craftCost ~= nil then
        local costText = (eval.craftCost > 0) and WGH.Utils.FormatMoney(eval.craftCost) or "|cffffaa44BoP Only|r"
        inlineLines.craftCost:SetText("|cffffaa44[!]|r " .. costText)
        if inlineCraftHit then
            inlineCraftHit:EnableMouse(true)
            inlineCraftHit:Show()
        end
    else
        inlineLines.craftCost:SetText(WGH.Utils.FormatMoney(eval.craftCost))
        if inlineCraftHit then
            inlineCraftHit:EnableMouse(false)
            inlineCraftHit:Hide()
        end
    end

    if targetRecipe.outputItemID then
        inlineLines.ahBuyout:SetText(WGH.Utils.FormatMoney(eval.ahValue))
        inlineLines.ahNet:SetText(WGH.Utils.FormatMoney(eval.ahNet))
        inlineLines.profit:SetText(WGH.Utils.FormatProfitLoss(eval.netProfit))
    else
        inlineLines.ahBuyout:SetText("|cff888888Spell (No Item)|r")
        inlineLines.ahNet:SetText("|cff888888-|r")
        inlineLines.profit:SetText("|cff888888-|r")
    end

    if eval.marginPct then
        local pct = WGH.Utils.Round(eval.marginPct * 100)
        local col = pct > 0 and "|cff44ff44" or (pct < 0 and "|cffff5555" or "|cffcccccc")
        local sign = pct > 0 and "+" or ""
        inlineLines.margin:SetText(string.format("%s%s%d%%|r", col, sign, pct))
    else
        inlineLines.margin:SetText("|cff888888-|r")
    end

    if eval.missingPriceCount > 0 then
        inlineLines.tip:SetText("|cffffcc00Missing AH price for " .. eval.missingPriceCount .. " mat(s).|r")
    elseif eval.hasBoPReagents and eval.excludedBoP and #eval.excludedBoP > 0 then
        if #eval.excludedBoP == 1 then
            local b = eval.excludedBoP[1]
            inlineLines.tip:SetText(string.format("|cffffaa44Excludes BoP:|r %dx %s (hover [!])", b.count or 1, b.name or "BoP"))
        else
            inlineLines.tip:SetText(string.format("|cffffaa44Excludes BoP:|r %d BoP mat types (hover [!])", #eval.excludedBoP))
        end
    elseif eval.subCrafts and #eval.subCrafts > 0 then
        local s = eval.subCrafts[1]
        inlineLines.tip:SetText(string.format("|cff44ff44Sub-craft:|r %s (saves %s)", s.name, WGH.Utils.FormatMoney(s.totalSavings)))
    elseif eval.bonusYieldPct and eval.bonusYieldPct > 0 then
        inlineLines.tip:SetText(string.format("|cff44ff44Master Chef:|r +%d%% extra yield (%.1fx avg)", eval.bonusYieldPct, eval.expectedOutput or 1))
    else
        inlineLines.tip:SetText("")
    end

    inlineOverlay:Show()
end

--------------------------------------------------------------------------------
-- STANDALONE PROFESSIONS PANEL SHELL
--------------------------------------------------------------------------------
function Professions:TogglePanel()
    if not panel then
        self:BuildPanel()
    end
    if panel:IsShown() then
        panel:Hide()
    else
        self:ShowPanel()
    end
end

function Professions:ShowPanel()
    if not panel then
        self:BuildPanel()
    end
    panel:ClearAllPoints()
    local parent = WGH.Compat.GetTradeSkillParentFrame()
    if parent then
        panel:SetPoint("TOPLEFT", parent, "TOPRIGHT", 6, 0)
    else
        panel:SetPoint("CENTER")
    end
    panel:Show()
    local crafting = WGH:GetModule("Crafting")
    if crafting then
        crafting:ScanCurrentProfession()
    end
    self:SwitchTab(activeTab)
end

function Professions:SyncSkillTabAvailability(profName, skill, maxSkill)
    local planner = WGH:GetModule("SkillUpPlanner")
    local capState = planner and planner:GetCapState(skill, maxSkill) or "ACTIVE"
    if tabs.SKILLUP and tabs.SKILLUP.SetTabEnabled then
        if capState == "MAXED" then
            tabs.SKILLUP:SetTabEnabled(
                false,
                "Skill-Up Planner — Maxed",
                string.format("%s is already maxed (%d/%d). No further skill-ups are available.", profName or "This profession", skill or 0, maxSkill or 0)
            )
        else
            tabs.SKILLUP:SetTabEnabled(true)
        end
    end
    return capState
end

function Professions:SwitchTab(tabKey)
    activeTab = tabKey
    self:RefreshActiveTab()
end

function Professions:RefreshActiveTab()
    local profName, skill, maxSkill = WGH.Compat.GetCurrentProfessionInfo()
    if titleText then
        if profName then
            titleText:SetText(string.format("|cffffd100WoW Goblin Helper|r |cffdddddd— %s (%d/%d)|r", profName, skill, maxSkill))
        else
            titleText:SetText("|cffffd100WoW Goblin Helper|r |cffdddddd— Professions|r")
        end
    end

    local capState = self:SyncSkillTabAvailability(profName, skill, maxSkill)
    if activeTab == "SKILLUP" and capState == "MAXED" then
        activeTab = "PROFIT"
    end

    for key, btn in pairs(tabs) do
        btn:SetActive(key == activeTab)
    end
    for key, view in pairs(self.views) do
        if key == activeTab then
            view:Show()
        else
            view:Hide()
        end
    end

    if activeTab == "PROFIT" and self.RefreshProfits then
        self:RefreshProfits()
    elseif activeTab == "QUEUE" and self.RefreshQueueAndShopping then
        self:RefreshQueueAndShopping()
    elseif activeTab == "SKILLUP" and self.RefreshSkillUp then
        self:RefreshSkillUp()
    end
end

function Professions:BuildPanel()
    panel = WGH.Widgets.CreatePanel("WowGoblinHelperProfPanel", UIParent, 650, 488)
    panel:SetFrameStrata("HIGH")
    panel:SetMovable(true)
    panel:RegisterForDrag("LeftButton")
    panel:SetScript("OnDragStart", panel.StartMoving)
    panel:SetScript("OnDragStop", panel.StopMovingOrSizing)
    panel:SetScript("OnShow", function()
        self:SyncWindowEvents()
    end)
    panel:SetScript("OnHide", function()
        self:SyncWindowEvents()
    end)
    panel:Hide()

    titleText = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    titleText:SetPoint("TOPLEFT", 14, -12)
    titleText:SetText("|cffffd100WoW Goblin Helper|r |cffdddddd— Professions|r")

    local closeBtn = CreateFrame("Button", nil, panel, "UIPanelCloseButton")
    closeBtn:SetPoint("TOPRIGHT", -2, -2)
    closeBtn:SetScript("OnClick", function()
        panel:Hide()
    end)

    local tabProfit = WGH.Widgets.CreateTabButton(panel, "Profitable Crafts", 135, function() self:SwitchTab("PROFIT") end)
    tabProfit:SetPoint("TOPLEFT", 12, -38)
    tabs.PROFIT = tabProfit

    local tabQueue = WGH.Widgets.CreateTabButton(panel, "Queue & Shopping", 145, function() self:SwitchTab("QUEUE") end)
    tabQueue:SetPoint("LEFT", tabProfit, "RIGHT", 4, 0)
    tabs.QUEUE = tabQueue

    local tabSkill = WGH.Widgets.CreateTabButton(panel, "Skill-Up Planner", 135, function() self:SwitchTab("SKILLUP") end)
    tabSkill:SetPoint("LEFT", tabQueue, "RIGHT", 4, 0)
    tabs.SKILLUP = tabSkill

    if self.BuildProfitView then self:BuildProfitView() end
    if self.BuildQueueView then self:BuildQueueView() end
    if self.BuildSkillUpView then self:BuildSkillUpView() end
end
