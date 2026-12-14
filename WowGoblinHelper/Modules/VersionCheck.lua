local _, ns = ...
local WGH = ns.WGH

-- Zero-Taint Peer Version Sync & Login Update Notifier
-- Shares `WGH.version` silently across Guild / Party / Raid / Instance addon channels (`WGHVer`),
-- persists any higher discovered version in `WowGoblinHelperDB.latestKnownVersion`, and prints
-- a friendly reminder on login whenever the player's installed addon is behind.
local VersionCheck = WGH:RegisterModule("VersionCheck", {})

local ADDON_PREFIX = "WGHVer"
local BROADCAST_COOLDOWN_SEC = 60
local REPLY_COOLDOWN_SEC = 30

local lastBroadcastAt = 0
local lastReplyByChannel = {}
local replyPendingByChannel = {}
local notifiedVersionThisSession = nil
local loginCheckScheduled = false

local ALLOWED_REPLY_CHANNELS = {
    GUILD = true,
    PARTY = true,
    RAID = true,
    INSTANCE_CHAT = true,
}

-- Strictly parses "X.Y.Z" or "vX.Y.Z" with bounded components; returns major, minor, patch, canonicalString (or nil)
function VersionCheck.ParseVersion(verStr)
    if type(verStr) ~= "string" then
        return nil
    end
    local majS, minS, patS = verStr:match("^v?(%d+)%.(%d+)%.(%d+)$")
    if not majS then
        return nil
    end
    local maj = tonumber(majS)
    local min = tonumber(minS)
    local pat = tonumber(patS)
    if not maj or not min or not pat or maj > 99 or min > 999 or pat > 999 then
        return nil
    end
    return maj, min, pat, string.format("%d.%d.%d", maj, min, pat)
end

-- Returns 1 if a > b, -1 if a < b, 0 if a == b, or nil if either version string is invalid
function VersionCheck.CompareVersions(verA, verB)
    local a1, a2, a3 = VersionCheck.ParseVersion(verA)
    local b1, b2, b3 = VersionCheck.ParseVersion(verB)
    if not a1 or not b1 then
        return nil
    end
    if a1 ~= b1 then
        return a1 > b1 and 1 or -1
    end
    if a2 ~= b2 then
        return a2 > b2 and 1 or -1
    end
    if a3 ~= b3 then
        return a3 > b3 and 1 or -1
    end
    return 0
end

function VersionCheck:GetBestKnownVersion()
    local cur = WGH.version or "0.0.0"
    local saved = WGH.db and WGH.db.latestKnownVersion
    if saved and VersionCheck.CompareVersions(saved, cur) == 1 then
        return saved
    end
    return cur
end

function VersionCheck:ReconcileSavedVersion()
    if not WGH.db or not WGH.db.latestKnownVersion then
        return
    end
    local cmp = VersionCheck.CompareVersions(WGH.db.latestKnownVersion, WGH.version)
    if cmp ~= 1 then
        -- Installed version has caught up to (or surpassed) the previously seen version
        WGH.db.latestKnownVersion = nil
    end
end

function VersionCheck:PrintUpdateNoticeIfOutdated()
    self:ReconcileSavedVersion()
    local latest = WGH.db and WGH.db.latestKnownVersion
    if not latest then
        return false
    end
    if VersionCheck.CompareVersions(latest, WGH.version) ~= 1 then
        return false
    end
    if notifiedVersionThisSession == latest then
        return false
    end
    notifiedVersionThisSession = latest
    WGH:Print(string.format(
        "|cff00ff88Update v%s is available!|r (You have v%s) — run |cffffd100Update-WGH.bat|r (or |cffffd100update-wgh.sh|r) to update.",
        latest,
        tostring(WGH.version)
    ))
    return true
end

local function SafeSendAddonVersion(channel, verStr)
    if not channel or not ALLOWED_REPLY_CHANNELS[channel] then
        return false
    end
    if InCombatLockdown and InCombatLockdown() then
        return false
    end
    if not C_ChatInfo or type(C_ChatInfo.SendAddonMessage) ~= "function" then
        return false
    end
    local payload = "V:" .. tostring(verStr)
    local ok = pcall(C_ChatInfo.SendAddonMessage, ADDON_PREFIX, payload, channel)
    return ok and true or false
end

function VersionCheck:BroadcastVersion(force)
    if InCombatLockdown and InCombatLockdown() then
        return
    end
    local now = time()
    if not force and (now - lastBroadcastAt) < BROADCAST_COOLDOWN_SEC then
        return
    end
    local _, _, _, cleanVer = VersionCheck.ParseVersion(WGH.version)
    if not cleanVer then
        return
    end

    local sentAny = false
    if IsInGuild and IsInGuild() then
        sentAny = SafeSendAddonVersion("GUILD", cleanVer) or sentAny
    end

    local instCat = _G.LE_PARTY_CATEGORY_INSTANCE or 2
    if IsInGroup and IsInGroup(instCat) then
        sentAny = SafeSendAddonVersion("INSTANCE_CHAT", cleanVer) or sentAny
    elseif IsInRaid and IsInRaid() then
        sentAny = SafeSendAddonVersion("RAID", cleanVer) or sentAny
    elseif IsInGroup and IsInGroup() then
        sentAny = SafeSendAddonVersion("PARTY", cleanVer) or sentAny
    end

    if sentAny then
        lastBroadcastAt = now
    end
end

-- Ingests a raw `"V:X.Y.Z"` payload on `channel`; returns "OUTDATED" | "AHEAD" | "SAME" | "INVALID"
function VersionCheck:ProcessIncomingPayload(text, channel, sendFn)
    if type(text) ~= "string" then
        return "INVALID"
    end
    local rawVer = text:match("^V:([%d%.]+)$")
    local _, _, _, remoteVer = VersionCheck.ParseVersion(rawVer)
    if not remoteVer then
        return "INVALID"
    end

    local vsInstalled = VersionCheck.CompareVersions(remoteVer, WGH.version)
    if not vsInstalled then
        return "INVALID"
    end

    if vsInstalled == 1 then
        local bestNow = self:GetBestKnownVersion()
        if VersionCheck.CompareVersions(remoteVer, bestNow) == 1 and WGH.db then
            WGH.db.latestKnownVersion = remoteVer
        end
        self:PrintUpdateNoticeIfOutdated()
        return "OUTDATED"
    elseif vsInstalled == -1 then
        -- A guildmate/friend just logged in with an older build; share our newer version (coalesced & rate-limited)
        if channel and ALLOWED_REPLY_CHANNELS[channel] then
            local now = time()
            if not replyPendingByChannel[channel] and (now - (lastReplyByChannel[channel] or 0)) >= REPLY_COOLDOWN_SEC then
                if type(sendFn) == "function" then
                    lastReplyByChannel[channel] = now
                    local _, _, _, myClean = VersionCheck.ParseVersion(WGH.version)
                    if myClean then
                        sendFn(channel, myClean)
                    end
                elseif WGH.Compat and WGH.Compat.After then
                    replyPendingByChannel[channel] = true
                    WGH.Compat.After(2.0, function()
                        replyPendingByChannel[channel] = nil
                        lastReplyByChannel[channel] = time()
                        local _, _, _, myClean = VersionCheck.ParseVersion(WGH.version)
                        if myClean then
                            SafeSendAddonVersion(channel, myClean)
                        end
                    end)
                end
            end
        end
        return "AHEAD"
    end

    return "SAME"
end

function VersionCheck:OnInit()
    self:ReconcileSavedVersion()
    if C_ChatInfo and type(C_ChatInfo.RegisterAddonMessagePrefix) == "function" then
        pcall(C_ChatInfo.RegisterAddonMessagePrefix, ADDON_PREFIX)
    end
    WGH:RegisterSlashHandler("version", function()
        local best = self:GetBestKnownVersion()
        if VersionCheck.CompareVersions(best, WGH.version) == 1 then
            WGH:Print(string.format(
                "Installed: |cffffd100v%s|r — |cff00ff88Update v%s available!|r Run |cffffd100Update-WGH.bat|r (or |cffffd100update-wgh.sh|r) to update.",
                tostring(WGH.version),
                best
            ))
        else
            WGH:Print(string.format("Installed: |cff00ff88v%s|r (up to date).", tostring(WGH.version)))
        end
        self:BroadcastVersion(true)
    end, "Show installed addon version and check peers for updates")
end

function VersionCheck:OnEnable()
    local E = WGH.Events
    E:Register("PLAYER_ENTERING_WORLD", self, self.OnEnteringWorld)
    E:Register("GROUP_ROSTER_UPDATE", self, self.OnGroupRosterUpdate)
    E:Register("CHAT_MSG_ADDON", self, self.OnAddonMessage)
end

function VersionCheck:OnDisable()
    WGH.Events:UnregisterAll(self)
end

function VersionCheck:OnEnteringWorld()
    if not loginCheckScheduled and WGH.Compat and WGH.Compat.After then
        loginCheckScheduled = true
        WGH.Compat.After(3.0, function()
            loginCheckScheduled = false
            self:PrintUpdateNoticeIfOutdated()
            self:BroadcastVersion(false)
        end)
    else
        self:PrintUpdateNoticeIfOutdated()
        self:BroadcastVersion(false)
    end
end

function VersionCheck:OnGroupRosterUpdate()
    self:BroadcastVersion(false)
end

function VersionCheck:OnAddonMessage(_, prefix, text, channel)
    if prefix ~= ADDON_PREFIX then
        return
    end
    self:ProcessIncomingPayload(text, channel)
end

-- Unit-test reset helper
function VersionCheck:ResetSessionNoticeForTest()
    notifiedVersionThisSession = nil
    lastReplyByChannel = {}
    replyPendingByChannel = {}
end
