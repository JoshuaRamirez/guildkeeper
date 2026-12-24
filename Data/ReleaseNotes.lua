select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Data/ReleaseNotes.lua" -- stamp
-- ReleaseNotes.lua
-- Layer: data. What GuildKeeper and each of its plugins show in the "what's new" window (Core/WhatsNew.lua) for
-- their CURRENT release (and GuildKeeper's earlier ones, RN.History), drawn from the release notes (Forever/Publish/<Folder>/RELEASE and notes/, CHANGELOG.md):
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
-- Interface\AddOns\, and Tests/whatsnew.lua fails a picture whose path is not in Media/.
-- The file is NOT in git: it is drawn with Blizzard's UI textures and font (Retail/Guides/ArtAssets.md section 8), so
-- it is gitignored and drawn on each machine by `dotnet run --project Tests/cs/Checks -- whatsnew-picture`.
-- Tests/release.sh, Tests/package.sh and Forever/Publish/export.sh draw it when it is absent, and the package step
-- refuses a zip without it.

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

--- GuildKeeper's earlier versions, oldest first: one page each behind the window's back arrow (2026-12-10; the guild
--- lead: "show each version number with back and forth arrows"). Every version uploaded to CurseForge, from its
--- release notes; a version that never went up on its own (0.10.1, 0.10.2, 0.10.4, 0.12.1) is inside the one that
--- carried it. The 0.12.5 page is that window as it was, the Push and Take picture with its sync section: the picture
--- stays with the notes it illustrates rather than on every page. When a release changes, the version it replaces
--- moves here (its window as it was) and the new one becomes the entry's sections.
function RN.History()
	return {
		{ version = "0.1.0", sections = { { heading = L["WN_V0_1_0_H"], items = { L["WN_V0_1_0_1"] } } } },
		{ version = "0.2.0", sections = { { heading = L["WN_V0_2_0_H"], items = { L["WN_V0_2_0_1"], L["WN_V0_2_0_2"], L["WN_V0_2_0_3"] } } } },
		{ version = "0.2.1", sections = { { heading = L["WN_V0_2_1_H"], items = { L["WN_V0_2_1_1"], L["WN_V0_2_1_2"], L["WN_V0_2_1_3"] } } } },
		{ version = "0.2.2", sections = { { heading = L["WN_V0_2_2_H"], items = { L["WN_V0_2_2_1"], L["WN_V0_2_2_2"], L["WN_V0_2_2_3"] } } } },
		{ version = "0.2.3", sections = { { heading = L["WN_V0_2_3_H"], items = { L["WN_V0_2_3_1"], L["WN_V0_2_3_2"], L["WN_V0_2_3_3"] } } } },
		{ version = "0.2.4", sections = { { heading = L["WN_V0_2_4_H"], items = { L["WN_V0_2_4_1"], L["WN_V0_2_4_2"], L["WN_V0_2_4_3"] } } } },
		{ version = "0.2.5", sections = { { heading = L["WN_V0_2_5_H"], items = { L["WN_V0_2_5_1"], L["WN_V0_2_5_2"] } } } },
		{ version = "0.3.0", sections = { { heading = L["WN_V0_3_0_H"], items = { L["WN_V0_3_0_1"], L["WN_V0_3_0_2"], L["WN_V0_3_0_3"] } } } },
		{ version = "0.4.0", sections = { { heading = L["WN_V0_4_0_H"], items = { L["WN_V0_4_0_1"], L["WN_V0_4_0_2"], L["WN_V0_4_0_3"] } } } },
		{ version = "0.5.0", sections = { { heading = L["WN_V0_5_0_H"], items = { L["WN_V0_5_0_1"], L["WN_V0_5_0_2"] } } } },
		{ version = "0.5.1", sections = { { heading = L["WN_V0_5_1_H"], items = { L["WN_V0_5_1_1"], L["WN_V0_5_1_2"] } } } },
		{ version = "0.5.2", sections = { { heading = L["WN_V0_5_2_H"], items = { L["WN_V0_5_2_1"], L["WN_V0_5_2_2"] } } } },
		{ version = "0.6.0", sections = { { heading = L["WN_V0_6_0_H"], items = { L["WN_V0_6_0_1"], L["WN_V0_6_0_2"], L["WN_V0_6_0_3"] } } } },
		{ version = "0.7.0", sections = { { heading = L["WN_V0_7_0_H"], items = { L["WN_V0_7_0_1"], L["WN_V0_7_0_2"], L["WN_V0_7_0_3"] } } } },
		{ version = "0.8.0", sections = { { heading = L["WN_V0_8_0_H"], items = { L["WN_V0_8_0_1"], L["WN_V0_8_0_2"], L["WN_V0_8_0_3"] } } } },
		{ version = "0.8.1", sections = { { heading = L["WN_V0_8_1_H"], items = { L["WN_V0_8_1_1"], L["WN_V0_8_1_2"] } } } },
		{ version = "0.8.2", sections = { { heading = L["WN_V0_8_2_H"], items = { L["WN_V0_8_2_1"], L["WN_V0_8_2_2"] } } } },
		{ version = "0.9.0", sections = { { heading = L["WN_V0_9_0_H"], items = { L["WN_V0_9_0_1"], L["WN_V0_9_0_2"], L["WN_V0_9_0_3"] } } } },
		{ version = "0.9.1", sections = { { heading = L["WN_V0_9_1_H"], items = { L["WN_V0_9_1_1"], L["WN_V0_9_1_2"], L["WN_V0_9_1_3"] } } } },
		{ version = "0.10.0", sections = { { heading = L["WN_V0_10_0_H"], items = { L["WN_V0_10_0_1"], L["WN_V0_10_0_2"] } } } },
		{ version = "0.10.3", sections = { { heading = L["WN_V0_10_3_H"], items = { L["WN_V0_10_3_1"] } } } },
		{ version = "0.11.0", sections = { { heading = L["WN_V0_11_0_H"], items = { L["WN_V0_11_0_1"], L["WN_V0_11_0_2"] } } } },
		{ version = "0.12.0", sections = { { heading = L["WN_V0_12_0_H"], items = { L["WN_V0_12_0_1"], L["WN_V0_12_0_2"], L["WN_V0_12_0_3"] } } } },
		{ version = "0.12.2", sections = { { heading = L["WN_V0_12_2_H"], items = { L["WN_V0_12_2_1"], L["WN_V0_12_2_2"], L["WN_V0_12_2_3"] } } } },
		{ version = "0.12.3", sections = { { heading = L["WN_V0_12_3_H"], items = { L["WN_V0_12_3_1"] } } } },
		{ version = "0.12.4", sections = { { heading = L["WN_V0_12_4_H"], items = { L["WN_V0_12_4_1"] } } } },
		{ version = "0.12.5", sections = {
			{ heading = L["WN_GK_H_BOARDS"], items = { L["WN_GK_BOARDS"] } },
			{ heading = L["WN_GK_H_BANDS"], items = { L["WN_GK_BANDS"] } },
			{ heading = L["WN_GK_H_SYNCFIX"], items = { L["WN_GK_SYNCFIX"] } },
			{ heading = L["WN_GK_H_SYNCLOG"], items = { L["WN_GK_SYNCLOG"] }, picture = RN.SYNC_PICTURE },
		} },
		{ version = "0.13.0", sections = {
			{ heading = L["WN_GK_H_PAGES"], items = { L["WN_GK_PAGES"], L["WN_GK_PAGES_OPEN"] } },
		} },
		{ version = "0.14.0", sections = {
			{ heading = L["WN_GK_H_SEAL"], items = { L["WN_GK_SEAL"] } },
			{ heading = L["WN_GK_H_SYNCFIX"], items = { L["WN_GK_CRACKS"] } },
		} },
		{ version = "0.15.0", sections = {
			{ heading = L["WN_GK_H_INBOX"], items = { L["WN_GK_INBOX"], L["WN_GK_INBOX2"] } },
		} },
		{ version = "0.15.1", sections = {
			{ heading = L["WN_GK_H_SYNCFIX"], items = { L["WN_GK_LIGHTER"], L["WN_GK_BANDBTN"] } },
		} },
		{ version = "0.15.2", sections = {
			{ heading = L["WN_GK_H_STEADY"], items = { L["WN_GK_STEADY"], L["WN_GK_PERF"] } },
		} },
		{ version = "0.15.3", sections = {
			{ heading = L["WN_GK_H_CROWD"], items = { L["WN_GK_CROWD"], L["WN_GK_PERF"] } },
		} },
		{ version = "0.15.4", sections = {
			{ heading = L["WN_GK_H_ROSTER"], items = { L["WN_GK_ROSTER"], L["WN_GK_PERF"] } },
		} },
		{ version = "0.15.5", sections = {
			{ heading = L["WN_GK_H_BAR"], items = { L["WN_GK_BAR"], L["WN_GK_PERF"] } },
		} },
		{ version = "0.15.6", sections = {
			{ heading = L["WN_GK_H_CHATLINE"], items = { L["WN_GK_CHATLINE"], L["WN_GK_PERF"] } },
		} },
		{ version = "0.15.7", sections = {
			{ heading = L["WN_GK_H_WATCHCHECK"], items = { L["WN_GK_WATCHCHECK"], L["WN_GK_PERF"] } },
		} },
		{ version = "0.15.8", sections = {
			{ heading = L["WN_GK_H_SYNCNAMES"], items = { L["WN_GK_SYNCNAMES"], L["WN_GK_PERF"] } },
		} },
		{ version = "0.15.9", sections = {
			{ heading = L["WN_GK_H_HELLOKEYS"], items = { L["WN_GK_HELLOKEYS"], L["WN_GK_PERF"] } },
		} },
		{ version = "0.15.10", sections = {
			{ heading = L["WN_GK_H_QUEUETOP"], items = { L["WN_GK_QUEUETOP"], L["WN_GK_PERF"] } },
		} },
		{ version = "0.15.11", sections = {
			{ heading = L["WN_GK_H_IDLEFRAMES"], items = { L["WN_GK_IDLEFRAMES"], L["WN_GK_PERF"] } },
		} },
		{ version = "0.15.12", sections = {
			{ heading = L["WN_GK_H_FINDINDEX"], items = { L["WN_GK_FINDINDEX"], L["WN_GK_PERF"] } },
		} },
		{ version = "0.15.13", sections = {
			{ heading = L["WN_GK_H_PRESENT"], items = { L["WN_GK_PRESENT"], L["WN_GK_PERF"] } },
		} },
		{ version = "0.15.14", sections = {
			{ heading = L["WN_GK_H_JOINPLACES"], items = { L["WN_GK_JOINPLACES"], L["WN_GK_PERF"] } },
		} },
		{ version = "0.15.15", sections = {
			{ heading = L["WN_GK_H_EXBATCH"], items = { L["WN_GK_EXBATCH"], L["WN_GK_PERF"] } },
		} },
		{ version = "0.15.16", sections = {
			{ heading = L["WN_GK_H_JOINCACHE"], items = { L["WN_GK_JOINCACHE"], L["WN_GK_PERF"] } },
		} },
		{ version = "0.15.17", sections = {
			{ heading = L["WN_GK_H_LISTCACHE"], items = { L["WN_GK_LISTCACHE"], L["WN_GK_PERF"] } },
		} },
		{ version = "0.15.18", sections = {
			{ heading = L["WN_GK_H_PASSLEAN"], items = { L["WN_GK_PASSLEAN"], L["WN_GK_PERF"] } },
		} },
		{ version = "0.15.19", sections = {
			{ heading = L["WN_GK_H_PROMOSHARE"], items = { L["WN_GK_PROMOSHARE"], L["WN_GK_PERF"] } },
		} },
		{ version = "0.15.20", sections = {
			{ heading = L["WN_GK_H_PRESENTSWAP"], items = { L["WN_GK_PRESENTSWAP"], L["WN_GK_PERF"] } },
		} },
		{ version = "0.15.21", sections = {
			{ heading = L["WN_GK_H_NUMSKIP"], items = { L["WN_GK_NUMSKIP"], L["WN_GK_PERF"] } },
		} },
		{ version = "0.15.22", sections = {
			{ heading = L["WN_GK_H_LAZYPAGES"], items = { L["WN_GK_LAZYPAGES"], L["WN_GK_PERF"] } },
		} },
		{ version = "0.15.23", sections = {
			{ heading = L["WN_GK_H_WHISPERLAZY"], items = { L["WN_GK_WHISPERLAZY"], L["WN_GK_PERF"] } },
		} },
		{ version = "0.15.24", sections = {
			{ heading = L["WN_GK_H_CHATGARB"], items = { L["WN_GK_CHATGARB"], L["WN_GK_PERF"] } },
		} },
		{ version = "0.15.25", sections = {
			{ heading = L["WN_GK_H_READYLEAN"], items = { L["WN_GK_READYLEAN"], L["WN_GK_PERF"] } },
		} },
		{ version = "0.15.26", sections = {
			{ heading = L["WN_GK_H_RULESLEAN"], items = { L["WN_GK_RULESLEAN"], L["WN_GK_PERF"] } },
		} },
		{ version = "0.15.27", sections = {
			{ heading = L["WN_GK_H_ROSTERREAD"], items = { L["WN_GK_ROSTERREAD"], L["WN_GK_PERF"] } },
		} },
		{ version = "0.15.28", sections = {
			{ heading = L["WN_GK_H_KICKQUEUE"], items = { L["WN_GK_KICKQUEUE"], L["WN_GK_KICKQUEUE_ADD"], L["WN_GK_KICKQUEUE_NEXT"] } },
			{ heading = L["WN_GK_H_SEEDLOAD"], items = { L["WN_GK_SEEDLOAD"] } },
		} },
		{ version = "0.15.29", sections = {
			{ heading = L["WN_GK_H_WHOFLAG"], items = { L["WN_GK_WHOFLAG"], L["WN_GK_WHOFLAG_ADDONS"] } },
		} },
		{ version = "0.15.30", sections = {
			{ heading = L["WN_GK_H_ROSTERCOMBAT"], items = { L["WN_GK_ROSTERCOMBAT"], L["WN_GK_ROSTERCOMBAT_NOW"] } },
		} },
		{ version = "0.15.31", sections = {
			{ heading = L["WN_GK_H_RANKFIX"], items = { L["WN_GK_RANKFIX_TARGET"], L["WN_GK_RANKFIX_SKIP"], L["WN_GK_RANKFIX_MACRO"] } },
		} },
		{ version = "0.16.0", sections = {
			{ heading = L["WN_GK_H_REVIEW"], items = { L["WN_GK_REVIEW_REPLY"], L["WN_GK_REVIEW_ROSTER"], L["WN_GK_REVIEW_RULES"] } },
			{ heading = L["WN_GK_H_LEAD"], items = { L["WN_GK_LEAD"] } },
		} },
		{ version = "0.16.1", sections = {
			{ heading = L["WN_GK_H_ONCE"], items = { L["WN_GK_ONCE_ANSWERS"], L["WN_GK_ONCE_LOOKING"], L["WN_GK_ONCE_RECORDS"], L["WN_GK_ONCE_LETTERS"] } },
		} },
		{ version = "0.16.2", sections = {
			{ heading = L["WN_GK_H_STAY"], items = { L["WN_GK_STAY_COUNT"], L["WN_GK_STAY_BACK"] } },
		} },
		{ version = "0.16.3", sections = {
			{ heading = L["WN_GK_H_SAFE"], items = { L["WN_GK_SAFE_FILE"], L["WN_GK_SAFE_CAP"] } },
		} },
		{ version = "0.16.4", sections = {
			{ heading = L["WN_GK_H_FIND"], items = { L["WN_GK_FIND_BOX"], L["WN_GK_FIND_QUEUE"] } },
		} },
		{ version = "0.16.5", sections = {
			{ heading = L["WN_GK_H_LISTS"], items = { L["WN_GK_LISTS_SYNC"], L["WN_GK_LISTS_RECORDS"] } },
		} },
		{ version = "0.17.0", sections = {
			{ heading = L["WN_GK_H_PARTS"], items = { L["WN_GK_PARTS_SETUP"], L["WN_GK_PARTS_NUMBERS"] } },
			{ heading = L["WN_GK_H_QUEUEKEYS"], items = { L["WN_GK_QUEUEKEYS_WATCH"], L["WN_GK_QUEUEKEYS_ESC"] } },
		} },
	}
end

--- Each addon's notes, in the order the window shows them.
function RN.Entries()
	return {
		{ key = "GuildKeeper", name = "GuildKeeper", version = "0.18.0", history = RN.History(), sections = {
			{ heading = L["WN_GK_H_RANKS"], items = { L["WN_GK_RANKS_FOLLOW"], L["WN_GK_RANKS_HELD"] } },
			{ heading = L["WN_GK_H_ARRIVE"], items = { L["WN_GK_ARRIVE_LATER"], L["WN_GK_ARRIVE_WHO"] } },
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
