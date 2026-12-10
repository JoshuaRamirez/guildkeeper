select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Data/ReleaseNotes.lua" -- stamp
-- ReleaseNotes.lua
-- Layer: data. What GuildKeeper and each of its plugins show in the "what's new" window (Core/WhatsNew.lua) for
-- their CURRENT release, drawn from the release notes (Forever/Publish/<Folder>/RELEASE and notes/, CHANGELOG.md):
-- the few things a player would notice, one line each, the key words between ** and drawn in gold. The words are
-- the locale's (WN_*), so every language gets its own.
--
-- The plugins hold no code (the fat core, docs/design/2026-11-28-guildkeeper-fat-core-thin-shells.md), so their
-- notes are kept here, each with its plugin's name and release version, keyed by the PART it switches on (the core
-- never names a plugin's folder) and shown only while that part is on. When a release changes, its entry's version and lines change with it: a new version is
-- what makes the window show again.
--
-- THE PICTURE is a real texture in Media/, never a placeholder: WhatsNewSync.tga is the Sync page as the UI
-- simulator draws it (enUS): its Push and Take rows, 512x256, shown at 384x192. Core/WhatsNew.lua refuses a picture that is not under
-- Interface\AddOns\, and Tests/whatsnew.lua fails a picture whose file is not in Media/.

local _, GK = ...
local L = GK.L

local RN = {}
GK.ReleaseNotes = RN

--- Whether `capability` is switched on this session: the plugin that brings it, or the guild lead's own addon, is installed.
function RN.On(capability)
	return function() return GK.IsActive(capability) end
end

--- The texture the Sync section shows.
RN.SYNC_PICTURE = { texture = "Interface\\AddOns\\GuildKeeper\\Media\\WhatsNewSync", width = 384, height = 192 }

--- Each addon's notes, in the order the window shows them.
function RN.Entries()
	return {
		{ key = "GuildKeeper", name = "GuildKeeper", version = "0.11.0", sections = {
			{ heading = L["WN_GK_H_SYNCLOG"], items = { L["WN_GK_SYNCLOG"] }, picture = RN.SYNC_PICTURE },
			{ heading = L["WN_GK_H_TRUST"], items = { L["WN_GK_TRUST"] } },
			{ heading = L["WN_GK_H_JOINDATES"], items = { L["WN_GK_JOINDATES"] } },
			{ heading = L["WN_GK_H_EXPIRE"], items = { L["WN_GK_EXPIRE"] } },
		} },
		{ key = "recruiting", name = "GuildKeeper Recruiter", version = "0.2.0",
			shown = RN.On("recruiting"), sections = {
			{ heading = L["WN_REC_H"], items = { L["WN_REC_REMOVED"], L["WN_REC_LEFT"], L["WN_REC_QUEUE"] } },
		} },
		{ key = "welcoming", name = "GuildKeeper Welcomer", version = "0.1.0",
			shown = RN.On("welcoming"), sections = {
			{ heading = L["WN_WEL_H"], items = { L["WN_WEL_WHISPER"], L["WN_WEL_PAGE"] } },
		} },
		{ key = "kick", name = "GuildKeeper Kicker", version = "0.1.0",
			shown = RN.On("kick"), sections = {
			{ heading = L["WN_KICK_H"], items = { L["WN_KICK_PAGE"], L["WN_KICK_EXEMPT"] } },
		} },
		{ key = "promote", name = "GuildKeeper Promoter", version = "0.1.0",
			shown = RN.On("promote"), sections = {
			{ heading = L["WN_PRO_H"], items = { L["WN_PRO_PAGES"], L["WN_PRO_FILTER"] } },
		} },
	}
end

for _, entry in ipairs(RN.Entries()) do
	GK.WhatsNew.Register(entry.key, entry)
end
