local addonName, ns = ...
local AceComm = LibStub("AceComm-3.0")
local AceSerializer = LibStub("AceSerializer-3.0")

SLASH_AUTOINVITE1 = "/autoinvite"
SLASH_AUTOINVITE2 = "/ai"

-- TODO: Encode these in guild info text
local MAX_GUILDINVITE_LEVEL = 70 -- maximum level that automated invites are allowed
local REQUIRE_0_XP = false
local MAX_OFFICER_RANK = 2

local prefix = "AutoInvite"
local invitationString = ""
local pendingInvitations = {}
local invitationHistory = {}
local newGuild = nil -- Guild name of most recent guild invitation

local function prettyPrint(msg)
    DEFAULT_CHAT_FRAME:AddMessage("|cff33ff99[AutoInvite] |r" .. msg)
end

AUTOINVITE_DEBUG = false
local function debugPrint(msg)
    if AUTOINVITE_DEBUG then
        prettyPrint("|cffcccccc[Debug] |r" .. msg)
    end
end

local function UpdateMacro()

    if InCombatLockdown() then return end

    -- TODO: handle long list of pending invites (longer than can fit in one macro)
    local macroName = "_AutoInvite"
    local macroTexture = "Inv_misc_punchcards_white"
    local macroEnd = "/run AutoInvite.MacroClicked()"
    local index = GetMacroIndexByName(macroName)
	if index and index ~= 0 then
		local macroBody = ""
        local count = 0
        local max = 8
        for k, v in pairs(pendingInvitations) do
            macroBody = macroBody .. "/ginvite " .. k .. "\n"
            macroTexture = "Inv_misc_punchcards_blue"
            count = count + 1
            if count >= max then
                break
            end
        end

        macroBody = macroBody .. macroEnd
        EditMacro(index, macroName, macroTexture, macroBody)
	else
        if C_GuildInfo.IsGuildOfficer() then
    		CreateMacro(macroName, macroTexture, macroBody)
        end
	end

end

local function getOfficers()
    local numGuildMembers = GetNumGuildMembers()
    local officers = {}
    for i = 1,numGuildMembers do
        n, rankName, rankIndex, level, classDisplayName, zone, publicNote, officerNote, isOnline = GetGuildRosterInfo(i)
        n = gsub(n, "%-[^|]+", "")
        if rankIndex <= MAX_OFFICER_RANK and isOnline then
            officers[#officers + 1] = n
        end
    end
    return officers
end

local function sendAddonMessage(msg, msgChannel, msgTarget)
    if prefix then
        -- Add the realm name to prevent dead characters with the same name interfering
        local realm = GetNormalizedRealmName()
        AceComm:SendCommMessage(prefix, msg, msgChannel, msgTarget .. "-" .. realm)
    end
end

local function verifySignature(message, sig)
    -- Don't validate empty messages
    if #message == 0 then 
        return false 
    end

    -- Can't validate if we can't see the shared secret
    if not C_GuildInfo.CanViewOfficerNote() then
        return false
    end

    -- Get the secret from the officer note of the GM
    -- Officer note of the GM should contain ":SS:shared_secret_string:" that is also in the discord bot
    local sharedSecret = nil
    for i = 1,GetNumGuildMembers() do
        _, _, rankIndex, _, _, _, _, officerNote = GetGuildRosterInfo(i)
        if rankIndex == 0 then
            sharedSecret = string.match(officerNote, ":SS:(.+):")
        end
    end

    debugPrint("Shared secret: " .. sharedSecret)
    debugPrint("sig: " .. sig)

    if sharedSecret and #sharedSecret > 0 then
        local hash = sha256(sharedSecret .. message)
        debugPrint("hash: " .. hash)
        return hash == sig            
    end

    return false
end

local function verifyInvitation(invitation, from, checkSignature)

    local validSignature, invitationData
    
    local success, e = pcall(function() 
        local decodedMessage = base64.decode(invitation)
        local sig, message = string.split("\n", decodedMessage)
        if checkSignature then
            validSignature = verifySignature(message, sig)
        end
        invitationData = unpickle(message)
    end)

    if not success then
        return false, "Invalid invitation: " .. tostring(e)
    end

    if not validSignature and checkSignature then
        return false, "Invalid signature"
    end

    if not invitationData.c or string.upper(invitationData.c) ~= string.upper(from) then
        return false, "Invitation character name mismatch"
    end

    if not invitationData.e or invitationData.e < GetServerTime() then
        return false, "Invitation expired"
    end

    local guildName = GetGuildInfo("player")
    if guildName and (not invitationData.g or invitationData.g ~= guildName) then
        return false, "Invitation guild name mismatch"
    end

    if not invitationData.d then
        return false, "Invitation missing discord username"
    end

    return true, invitationData

end

local function processInvitation(invitation, from)
    local success, result = verifyInvitation(invitation, from, true) -- check signature
    if success then
        pendingInvitations[from] = result
        UpdateMacro()
        prettyPrint("Received invitation request from |cffffff00" .. from .. " (" .. result.d ..")|r")
        if Frontier_Saved and Frontier_Saved.invitationSound then
            PlaySoundFile(Frontier_Saved.invitationSound)
        end
    else
        prettyPrint("Error verifying invitation from " .. from .. ": " .. result)
    end
end

local pendingOfficerRequest = false
local pendingWhoRequest = false
local pendingGuildName = ""

local function processMessage(prefix, msg, channel, from)
    local success, deserialized = AceSerializer:Deserialize(msg)
    if success then
        if deserialized.command == "REQUEST_OFFICERS" then
            debugPrint("Received REQUEST_OFFICERS command from " .. from)
            local officers = getOfficers()
            local obj = {}
            obj.command = "RESPONSE_OFFICERS"
            obj.officers = officers
            sendAddonMessage(AceSerializer:Serialize(obj), "WHISPER", from)
        elseif deserialized.command == "RESPONSE_OFFICERS" then
            debugPrint("Received RESPONSE_OFFICERS command from " .. from .. ": " .. table.concat(deserialized.officers, ", "))
            if pendingOfficerRequest then
                pendingOfficerRequest = false
                local officers = deserialized.officers
                local obj = {}
                obj.invitation = invitationString
                obj.command = "REQUEST_INVITE"
                if #officers > 0 then
                    for i=1,#officers do
                        sendAddonMessage(AceSerializer:Serialize(obj), "WHISPER", officers[i])
                    end
                    prettyPrint("Invitation request sent succesfully. An officer should invite you shortly.")
                else
                    prettyPrint("No officers online.")
                end
            end
        elseif deserialized.command == "REQUEST_INVITE" then
            debugPrint("received REQUEST_INVITE command from " .. from)
            processInvitation(deserialized.invitation, from)
        end
    end
end

AutoInvite = {}
function AutoInvite.InvitePending()
    for k, v in pairs(pendingInvitations) do
        C_GuildInfo.Invite(k)
        pendingInvitations[k] = nil
        invitationHistory[k] = v
        UpdateMacro()
        return
    end
end

function AutoInvite.ClearPending()
    for k, v in pairs(pendingInvitations) do
        pendingInvitations[k] = nil
        invitationHistory[k] = v
    end
    UpdateMacro()
end

function AutoInvite.MacroClicked()
    local macroName = "_AutoInvite"
    local index = GetMacroIndexByName(macroName)
	if index and index ~= 0 then
        local macroBody = GetMacroBody(index)
        local lines = {string.split("\n", macroBody)}
        for i=1,#lines do
            local player = string.match(lines[i], "/ginvite (.+)")
            if player and pendingInvitations[player] then
                invitationHistory[player] = pendingInvitations[player]
                pendingInvitations[player] = nil
            end
        end
    end
    UpdateMacro()
end

local function handleSlashCommand(msg)
    if string.sub(msg, 1, 10) == "invitation" then
        if UnitLevel("player") > MAX_GUILDINVITE_LEVEL then
            prettyPrint("Maximum level for automated invites is level " .. tostring(MAX_GUILDINVITE_LEVEL))
            return
        end

        -- To prevent shenanigans with the mailbox and bank
        if REQUIRE_0_XP and UnitXP("player") ~= 0 then
            prettyPrint("Must have 0 xp to request an invite.")
            return
        end
        invitationString = string.match(msg, "invitation ([^%s]+)")
        local playerName = UnitName("player")
        local success, result = verifyInvitation(invitationString, playerName, false) -- ignore signature since requesters don't have the shared secret
        if not success then
            prettyPrint("Invalid invitation: " .. result)
        else
            FriendsFrame:UnregisterEvent("WHO_LIST_UPDATE")
            C_FriendList.SetWhoToUi(true)
            C_FriendList.SendWho("g-\"" .. result.g .. "\"")
            pendingWhoRequest = true
            pendingGuildName = result.g
        end
    elseif string.upper(msg) == "LISTPENDING" then
        for k, v in pairs(pendingInvitations) do
            prettyPrint("|cffffff00" .. k .. " (" .. v.d ..")|r")
        end
    elseif string.upper(msg) == "INVITEPENDING" then
        AutoInvite.InvitePending()
    end
end

local function setGuildNote(name, note)
    for i = 1, GetNumGuildMembers() do
        local playerName, _, _, _, _, _, prevNote = GetGuildRosterInfo(i)
        local member = string.match(playerName, "([^-]+)-?")
        if string.upper(member) == string.upper(name) then
            GuildRosterSetPublicNote(i, note);
            return
        end
    end
end

local function checkJoinerLevel(joiner)
    for i = 1, GetNumGuildMembers() do
        local playerName, _, _, lvl = GetGuildRosterInfo(i)
        local member = string.match(playerName, "([^-]+)-?")
        if string.upper(member) == string.upper(joiner) then
            if lvl > MAX_GUILDINVITE_LEVEL then
                prettyPrint("|cffffff00Warning: " .. joiner .. " joined guild at level " .. lvl)
            end
        end
    end
end

function shuffle(t)
    local tbl = {}
    for i = 1, #t do
        tbl[i] = t[i]
    end
    for i = #tbl, 2, -1 do
        local j = math.random(i)
        tbl[i], tbl[j] = tbl[j], tbl[i]
    end
    return tbl
end

local function handleEvent(self, event, ...)
    if event == "ADDON_LOADED" then
        local args = ...
        if args and args == addonName then
            C_Timer.After(1, function() UpdateMacro() end)
        end
    elseif event == "PLAYER_ENTERING_WORLD" then
        local isLogin, isReload = ...
        if isLogin or isReload then
            AceComm:RegisterComm(prefix, processMessage)
        end
    elseif event == "WHO_LIST_UPDATE" then
        if pendingWhoRequest then
            pendingWhoRequest = false
            FriendsFrame:RegisterEvent("WHO_LIST_UPDATE")
            C_FriendList.SetWhoToUi(false)
            local numWhoResults = C_FriendList.GetNumWhoResults()
            if numWhoResults > 0 then
                local onlineMembers = {}
                for i = 1, numWhoResults do
                    -- Make sure guild name matches exactly
                    local info = C_FriendList.GetWhoInfo(i)
                    if info.fullGuildName and pendingGuildName and string.upper(info.fullGuildName) == string.upper(pendingGuildName) then
                        onlineMembers[#onlineMembers + 1] = info.fullName
                    end
                end

                -- Choose 5 random guildmembers to request the officer list from
                onlineMembers = shuffle(onlineMembers)
                for i = 1, math.min(5,#onlineMembers) do
                    local obj = {}
                    obj.command = "REQUEST_OFFICERS"
                    sendAddonMessage(AceSerializer:Serialize(obj), "WHISPER", onlineMembers[i])
                end

                pendingOfficerRequest = true
                C_Timer.After(10, function() 
                    -- We should receive a response within 10 seconds
                    if pendingOfficerRequest then
                        prettyPrint("Couldn't get a list of online officers, no response received from: " .. strjoin(", ", unpack(onlineMembers)))
                    end
                end)
            else
                prettyPrint("No officers online.")
            end
        end
    elseif event == "CHAT_MSG_SYSTEM" then
        local text = ...
        if C_GuildInfo.IsGuildOfficer() then
            local joiner = string.match(text, "(.+) has joined the guild.")
            if joiner then
                local v = pendingInvitations[joiner]
                if v then
                    pendingInvitations[joiner] = nil
                    invitationHistory[joiner] = v
                    UpdateMacro()
                end
                local invitation = invitationHistory[joiner]
                if invitation and invitation.d then
                    -- TODO: is 1 second long enough or do we have to wait for GUILD_ROSTER_UPDATE
                    C_Timer.After(1, function() 
                        setGuildNote(joiner, invitation.d)                    
                        checkJoinerLevel(joiner)
                    end)
                end
            end
            local promoter, promoted = string.match(text, "(.+) has promoted (.+) to ")
            if promoter and promoted and string.upper(promoted) == string.upper(UnitName("player")) then
                UpdateMacro()
            end
        end
    elseif event == "PLAYER_GUILD_UPDATE" then
        local arg1 = ...
        if string.lower(arg1) == "player" then
            local guild = GetGuildInfo("player")
            if guild and guild == newGuild then
                newGuild = nil
                C_GuildInfo.GuildRoster()
            end
        end
    elseif event == "GUILD_INVITE_REQUEST" then
        local _, arg2 = ...
        newGuild = arg2
    elseif event == "PLAYER_REGEN_ENABLED" then
        UpdateMacro()
    end
end

local AutoInviteFrame = CreateFrame("Frame")
AutoInviteFrame:RegisterEvent("ADDON_LOADED")
AutoInviteFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
AutoInviteFrame:RegisterEvent("WHO_LIST_UPDATE")
AutoInviteFrame:RegisterEvent("CHAT_MSG_SYSTEM")
AutoInviteFrame:RegisterEvent("PLAYER_GUILD_UPDATE")
AutoInviteFrame:RegisterEvent("GUILD_INVITE_REQUEST")
AutoInviteFrame:RegisterEvent("PLAYER_REGEN_ENABLED")
AutoInviteFrame:SetScript("OnEvent", handleEvent)

-- TODO: set up slash command
SlashCmdList["AUTOINVITE"] = handleSlashCommand