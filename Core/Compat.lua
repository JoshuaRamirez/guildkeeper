select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Core/Compat.lua" -- stamp
-- Compat.lua
-- Layer: infrastructure. The single boundary between GuildKeeper and Blizzard.
--
-- REQUIREMENTS P3 asks that a Blizzard signature change degrade to a readable
-- message rather than a Lua error cascade. That is only achievable if calls
-- into the client go through one place, so this is the only file permitted to
-- name a Blizzard API directly. Everything else calls GK.API.<name>().
--
-- Guides/AddonDevelopment.md records which of these are restricted and why.
-- Restriction is NOT handled here: a restricted call still has to originate
-- from a hardware event, and only the caller knows whether it did.

local ADDON, GK = ...
local L = GK.L
local Lib = GK.Lib

local API = {}
GK.API = API

-- ---------------------------------------------------------------------------
-- Resolution
-- ---------------------------------------------------------------------------

--- Resolves a dotted path such as "C_GuildInfo.Invite" against the global
--- table. Returns nil when any link in the chain is absent, which is what a
--- removed or renamed API looks like from in here.
local Resolve = Lib.Addon.Resolve

-- Absences are reported once each. A missing API called in a click loop would
-- otherwise produce one chat line per press.
local reportedMissing = {}

-- So are failures, once per call per session (2.9.4). A call that fails every
-- frame -- the join tooltip passing a SECRET unit to UnitIsInMyGuild, 2026-11-24
-- -- otherwise filled chat with the same line many times a second.
local reportedFailed = {}

local function ReportMissing(path)
	if reportedMissing[path] then return end
	reportedMissing[path] = true
	GK.Warn(L["ERR_API_MISSING"], path)
end

-- ---------------------------------------------------------------------------
-- Binding
-- ---------------------------------------------------------------------------

--- Declares a wrapped call.
---
--- The wrapper resolves lazily on first use rather than at load, because some
--- APIs live in load-on-demand code that is not present when this file runs.
---
--- @param name string the name exposed as GK.API.<name>
--- @param paths table candidate paths, tried in order; the first that resolves wins
--- @param fallback function|nil called when nothing resolves; its result is returned
local function Bind(name, paths, fallback, optional)
	local resolved, attempted

	API[name] = function(...)
		if not attempted then
			attempted = true
			for i = 1, #paths do
				resolved = Resolve(paths[i])
				if resolved then break end
			end
			if not resolved and not optional then ReportMissing(paths[1]) end
		end

		if not resolved then
			return fallback and fallback(...) or nil
		end

		-- A protected call that is refused, or a signature that changed under
		-- us, must not take the click loop down with it. The caller gets a
		-- false and decides; §7.3 says the loop absorbs it and advances.
		local results = { pcall(resolved, ...) }
		if not results[1] then
			if not reportedFailed[paths[1]] then
				reportedFailed[paths[1]] = true
				GK.Warn(L["ERR_API_FAILED"], paths[1], tostring(results[2]))
			end
			return nil
		end
		return unpack(results, 2)
	end
end

GK.BindAPI = Bind

-- THE CORE'S OWN BINDINGS (2.10.0, plan 1.3.10). The Bind calls below are listed, not made, while this file
-- loads: a core file only defines. Compat's init makes them, in the order they are listed, before any
-- other module's init runs (this is the first module declared).
local Bindings = {}
local Compat = GK.NewModule("Compat")

function Compat:OnInit()
	for i = 1, #Bindings do
		local b = Bindings[i]
		-- a name something else already bound (a member's own GK.BindAPI, or a stand-in set before the
		-- init) is left as it is: the listing only fills what is missing
		if API[b[1]] == nil then Bind(b[1], b[2], b[3], b[4]) end
	end
end

-- ---------------------------------------------------------------------------
-- Guild
-- ---------------------------------------------------------------------------

-- Restricted in practice: must ride a hardware event.
-- Guides/AddonDevelopment.md §1b, D-3.
Bindings[#Bindings + 1] = { "GuildInvite", { "C_GuildInfo.Invite" } }

Bindings[#Bindings + 1] = { "IsGuildOfficer", { "C_GuildInfo.IsGuildOfficer" }, function() return false end }
Bindings[#Bindings + 1] = { "GuildRoster", { "C_GuildInfo.GuildRoster", "GuildRoster" } }
Bindings[#Bindings + 1] = { "GetGuildInfo", { "GetGuildInfo" } }
Bindings[#Bindings + 1] = { "IsInGuild", { "IsInGuild" }, function() return false end }
Bindings[#Bindings + 1] = { "CanGuildInvite", { "CanGuildInvite" }, function() return false end }
Bindings[#Bindings + 1] = { "GetNumGuildMembers", { "GetNumGuildMembers" }, function() return 0, 0, 0 end }
Bindings[#Bindings + 1] = { "GetGuildRosterInfo", { "GetGuildRosterInfo" } }

Bindings[#Bindings + 1] = { "GetGuildRosterLastOnline", { "GetGuildRosterLastOnline" } }

-- Rank permissions. All three default to FALSE when absent, because the
-- degraded state for a permission flag is "not allowed" -- an absent flag that
-- read as true would put a Kick button in front of someone whose rank cannot
-- kick, and the failure would surface as a server refusal they cannot explain.
Bindings[#Bindings + 1] = { "CanGuildPromote", { "CanGuildPromote" }, function() return false end }
Bindings[#Bindings + 1] = { "CanGuildDemote", { "CanGuildDemote" }, function() return false end }
Bindings[#Bindings + 1] = { "CanGuildRemove", { "CanGuildRemove" }, function() return false end }

Bindings[#Bindings + 1] = { "GuildControlGetNumRanks", { "GuildControlGetNumRanks" }, function() return 0 end }
Bindings[#Bindings + 1] = { "GuildControlGetRankName", { "GuildControlGetRankName" } }

-- ---------------------------------------------------------------------------
-- The guild event log
-- ---------------------------------------------------------------------------
-- The ONLY server-side record of when anybody joined. GetGuildRosterInfo
-- returns seventeen values and a join date is not among them
-- (Guides/AddonDevelopment.md §2), so without this the addon can only ever
-- report how long it has been WATCHING somebody.
--
-- Unrestricted, and used by the shipped UI: Blizzard_Communities/GuildInfo.xml
-- calls QueryGuildEventLog() from an OnShow and GuildInfo.lua reads the result.
-- §1bh.
--
-- NAME COLLISION, and it is a trap rather than a curiosity. The global
-- GetGuildEventInfo is the guild event log; C_Calendar.GetGuildEventInfo is a
-- CALENDAR event and returns a completely different tuple. Resolve() walks a
-- dotted path against _G, so the bare name here is the global one -- but a
-- future edit that "helpfully" namespaces it would silently swap one API for
-- the other and keep running.
Bindings[#Bindings + 1] = { "QueryGuildEventLog", { "QueryGuildEventLog" } }
Bindings[#Bindings + 1] = { "GetNumGuildEvents", { "GetNumGuildEvents" }, function() return 0 end }
Bindings[#Bindings + 1] = { "GetGuildEventInfo", { "GetGuildEventInfo" } }

-- ---------------------------------------------------------------------------
-- Macros
-- ---------------------------------------------------------------------------
-- The execution mechanism for every rank change. /gpromote, /gdemote and
-- /gremove are all registered into SecureCmdList rather than SlashCmdList
-- (§1bg), so addon code cannot reach them and a macro the player presses can.
--
-- All four are blocked in combat; Roster/Macro.lua checks before calling
-- rather than letting the failure arrive as a raise.
Bindings[#Bindings + 1] = { "CreateMacro", { "CreateMacro" } }
Bindings[#Bindings + 1] = { "EditMacro", { "EditMacro" } }
Bindings[#Bindings + 1] = { "DeleteMacro", { "DeleteMacro" } }
Bindings[#Bindings + 1] = { "GetMacroBody", { "GetMacroBody" } }
Bindings[#Bindings + 1] = { "GetMacroIndexByName", { "GetMacroIndexByName" }, function() return 0 end }
Bindings[#Bindings + 1] = { "GetNumMacros", { "GetNumMacros" }, function() return 0, 0 end }
Bindings[#Bindings + 1] = { "InCombatLockdown", { "InCombatLockdown" }, function() return false end }

-- ---------------------------------------------------------------------------
-- Who
-- ---------------------------------------------------------------------------

-- Restricted: HasRestrictions at 12.1.0. Guides/AddonDevelopment.md §1d.
Bindings[#Bindings + 1] = { "SendWho", { "C_FriendList.SendWho" } }

-- Reading results is unrestricted.
Bindings[#Bindings + 1] = { "GetNumWhoResults", { "C_FriendList.GetNumWhoResults" }, function() return 0, 0 end }
Bindings[#Bindings + 1] = { "GetWhoInfo", { "C_FriendList.GetWhoInfo" } }
Bindings[#Bindings + 1] = { "SetWhoToUi", { "C_FriendList.SetWhoToUi", "C_FriendList.SetWhoToUI" } }
Bindings[#Bindings + 1] = { "IsGameRuleActive", { "C_GameRules.IsGameRuleActive" } }

-- ---------------------------------------------------------------------------
-- Guild Finder
-- ---------------------------------------------------------------------------
-- Reading is unrestricted; only RespondToApplicant is flagged. See
-- Guides/AddonDevelopment.md §1e.

Bindings[#Bindings + 1] = { "GetGuildClubId", { "C_Club.GetGuildClubId" } }
Bindings[#Bindings + 1] = { "RequestApplicantList", { "C_ClubFinder.RequestApplicantList" } }
Bindings[#Bindings + 1] = { "ReturnClubApplicantList", { "C_ClubFinder.ReturnClubApplicantList" } }
Bindings[#Bindings + 1] = { "ReturnPendingClubApplicantList", { "C_ClubFinder.ReturnPendingClubApplicantList" } }
Bindings[#Bindings + 1] = { "RespondToApplicant", { "C_ClubFinder.RespondToApplicant" } }

-- ---------------------------------------------------------------------------
-- Chat
-- ---------------------------------------------------------------------------

-- Flagged HasRestrictions and RestrictedForMacroChatMessages at 12.1.0 -- but
-- THAT FLAG DOES NOT MEAN EVERY CALL IS GATED. The hardware-event requirement
-- covers "SAY", "YELL" and "CHANNEL", outdoors, since patch 8.2.5; "WHISPER"
-- and "GUILD" carry none. Guides/AddonDevelopment.md §1am, which corrects the
-- opposite reading this comment used to carry.
--
-- **[G] G-16.** Whether `C_ChatInfo.SendChatMessage`, preferred here, enforces
-- the same way as the global `SendChatMessage` the wiki documents is untested.
-- They are almost certainly one function behind two names, and if they are not,
-- the automatic greeting in Pipeline/Welcome.lua is the caller that finds out --
-- which is why every send there is pcall'd and falls back to the press-driven
-- path rather than assuming.
Bindings[#Bindings + 1] = { "SendChatMessage", { "C_ChatInfo.SendChatMessage", "SendChatMessage" } }

-- Post-hooks, which run after the game's own function and never taint it: the
-- gold ledger's mail hooks (2.5.14) and his /ginvite, seen as it goes out
-- (2.7.0, Tracking/Observer.lua). Absent degrades to no hook.
Bindings[#Bindings + 1] = { "hooksecurefunc", { "hooksecurefunc" }, function() end }
Bindings[#Bindings + 1] = { "ModifyMenu", { "Menu.ModifyMenu" }, function() end, true }

-- Which edit box has the keyboard, so the next /ginvite never takes the cursor
-- from a box he is typing in (2.7.0, UI/QueueFrame.lua).
Bindings[#Bindings + 1] = { "GetCurrentKeyBoardFocus", { "GetCurrentKeyBoardFocus" } }

-- The chat box he is typing in, and the game's own way to put text in it: the
-- call an item's or a name's shift-click makes (2.8.1). Forever has both, as
-- ChatFrameUtil (Blizzard_ChatFrameBase/Mainline/ChatFrameUtilOverrides.lua);
-- the older global names are its deprecated aliases.
Bindings[#Bindings + 1] = { "ChatActiveWindow", { "ChatFrameUtil.GetActiveWindow", "ChatEdit_GetActiveWindow" } }
Bindings[#Bindings + 1] = { "ChatInsertLink", { "ChatFrameUtil.InsertLink", "ChatEdit_InsertLink" }, function() return false end }

--- Shift-click on a name (2.8.1): the guild lead, 2026-11-21, "when i click a
--- name in here i want to shift click it and have it be put into the chat i am
--- writing, like from other addons". Into the chat box that is open, through
--- the game's own call; with none open, a line says to open one first.
---
--- NEVER OPENS ONE. Text an addon puts into Blizzard's chat box can make the
--- next protected command typed there run tainted (Guides/AddonDevelopment.md
--- §1i: an opened "/ginvite Name" is refused), so GuildKeeper only adds to a
--- box he opened himself, and a /ginvite still comes from the Inv copy box.
--- @return boolean whether it went in
function GK.InsertNameInChat(name)
	if type(name) ~= "string" or name == "" then return false end
	if not API.ChatActiveWindow() then
		GK.Print(L["NAME_OPEN_CHAT"])
		return false
	end
	return API.ChatInsertLink(name) ~= false
end

--- The most one chat message may carry, in BYTES (Retail Guides/AddonDevelopment.md
--- §1ea; Forever's §1l), and the splitter that keeps a long message under it:
--- after the last whole sentence that keeps at least half the limit, else at
--- the last space, else between UTF-8 characters, never inside one. Both are
--- the library's (Lib.Chat), shared with the retail addons since 2.5.0; the
--- names stay because the Info message and the welcome's follow-up use them.
GK.CHAT_LIMIT = Lib.Chat.LIMIT
GK.SplitChat = Lib.Chat.Split

--- True when the client has handed us a value it will not let us read.
---
--- During a keystone run, a PvP match or a boss encounter the client passes
--- addons SECRET values for chat text (ChatInfoDocumentation.lua, 12.1.0).
--- **`type()` still answers "string"**, so a type guard is not a guard at all;
--- the first index of it raises, and the raise names this addon:
---
---     Observer.lua:274: attempt to index local 'message'
---     (a secret string value, while execution tainted by 'GuildKeeper')
---
--- Observed in a dungeon on 2026-09-16. Guides/AddonDevelopment.md §5. The
--- check is the library's (Lib.Chat.IsSecret): where issecretvalue is absent
--- nothing is secret.
API.IsSecret = Lib.Chat.IsSecret

-- ---------------------------------------------------------------------------
-- Player and world
-- ---------------------------------------------------------------------------

Bindings[#Bindings + 1] = { "_RawUnitName", { "UnitName" } }
Bindings[#Bindings + 1] = { "UnitIsPlayer", { "UnitIsPlayer" }, function() return true end }
Bindings[#Bindings + 1] = { "UnitLevel", { "UnitLevel" }, function() return 0 end }
Bindings[#Bindings + 1] = { "GetMaxPlayerLevel", { "GetMaxPlayerLevel" } }
Bindings[#Bindings + 1] = { "GetClassInfo", { "GetClassInfo" } }
Bindings[#Bindings + 1] = { "GetRaceInfo", { "C_CreatureInfo.GetRaceInfo" } }
Bindings[#Bindings + 1] = { "GetRaceFaction", { "C_CreatureInfo.GetFactionInfo" } }
Bindings[#Bindings + 1] = { "UnitFactionGroup", { "UnitFactionGroup" } }

--- True when running on a World of Warcraft: Forever client
--- (Guides/AddonDevelopment.md §1). The ONE flavor check, in the library
--- (Lib.Flavor.Get): the project id, then the interface number (16000-19999),
--- then RegionalUniqueNamesEnabled() -- which was this function's only test
--- before 2.5.0 and still answers for a client that reports neither.
function GK.IsForever()
	return Lib.Flavor.IsForever()
end

--- Whether GuildKeeper offers to send a guild invite at all: not on Forever
--- (2.5.11). The guild lead, 2026-11-19: "send guild invites is not an option
--- in wow forever so shouldnt be in the addon". Forever blocks
--- C_GuildInfo.Invite from addon code and from macros alike
--- (Guides/AddonDevelopment.md §1i), so on Forever there is no invite setting,
--- button, switch or slash command, and nothing says "invite". Whispering,
--- the yes detection, the Accepted list and the Guild Finder stay. Asked
--- through GK.IsForever each time, so a test that swaps the flavour sees it.
---
--- CORRECTED IN 2.5.15. The guild lead, 2026-11-20: "yea but it was useful
--- before - that was an option in the settings, in the addon settings in the
--- settings menu - not the invite button which helped my copy their name and
--- paste it into chat". His 2026-11-19 words meant the one SETTING, "Send guild
--- invites". So on Forever the invite controls are back as 2.5.10 had them:
--- the row Inv button, the /ginvite copy bar (his chat box, his Enter; no
--- addon call to C_GuildInfo.Invite, which Forever blocks), "On yes: invite
--- next", "Invite yeses" and /gkeeper invite. Only the setting stays hidden
--- there: GK.InviteSettingOffered.
function GK.InvitesOffered()
	return true
end

--- Whether the "Send guild invites" setting is shown: not on Forever, where
--- the client lets no addon send one (2.5.11, kept in 2.5.15).
function GK.InviteSettingOffered()
	return not GK.IsForever()
end

--- The locale key for a line that mentions inviting: `key` where invites are
--- offered, its `key_FOREVER` twin (the same line without the invite) on
--- Forever (2.5.11).
function GK.InviteWording(key)
	if GK.InvitesOffered() then return key end
	return key .. "_FOREVER"
end

--- Whether a realm string is actually a Forever ruleset token rather than a
--- connected realm name (§1g; Lib.Names.IsRuleset).
GK.IsRulesetName = Lib.Names.IsRuleset

--- The active Forever ruleset display name and normalized key, derived from
--- C_GameRules.IsGameRuleActive (Guides/Rulesets.md; Guides/AddonDevelopment.md §1).
function GK.GetRuleset()
	local rules = _G.Enum and _G.Enum.GameRule
	if not rules then return "Normal", "Normal" end

	local hc = rules.HardcoreRuleset and GK.API.IsGameRuleActive(rules.HardcoreRuleset) == true
	local rp = rules.RPRuleset and GK.API.IsGameRuleActive(rules.RPRuleset) == true
	local pvp = rules.PvPRuleset and GK.API.IsGameRuleActive(rules.PvPRuleset) == true

	if hc then return "Hardcore", "Hardcore" end
	if rp and pvp then return "Roleplay PvP", "RoleplayPvP" end
	if rp then return "Roleplay", "Roleplay" end
	if pvp then return "PvP", "PvP" end
	return "Normal", "Normal"
end

function GK.GetNormalizedRuleset()
	local _, normalized = GK.GetRuleset()
	return normalized
end

--- On Forever, UnitName(unit) returns (firstName, surname) when
--- RegionalUniqueNamesEnabled() is active (Guides/AddonDevelopment.md §1).
--- Treating the second return as a realm turns "John Thornbridge" into
--- "John-Thornbridge". Joining the two parts here gives every caller the full
--- character name in one place.
API.UnitName = function(unit)
	local first, second = API._RawUnitName(unit)
	if not first or first == "" then return first, second end
	if type(second) == "string" and second ~= "" and GK.IsForever()
		and not second:find("-", 1, true) then
		return first .. " " .. second, nil
	end
	return first, second
end

--- Capitalises each word of a one- or two-part character name ("john
--- thornbridge" -> "John Thornbridge", "ALDEN VOSS" -> "Alden Voss") without
--- splitting multi-byte UTF-8 codepoints, and collapses internal whitespace.
GK.FormatCharacterName = Lib.Names.Format

--- Whether a string has the shape of a single-word or Forever two-part
--- character name (never three words, never a spaced realm after a hyphen).
function GK.IsValidCharacterName(name)
	return Lib.Names.IsValid(name, GK.IsForever())
end

--- The address string to pass to SendChatMessage / C_GuildInfo.Invite.
--- On Forever (or when the character has a two-part name or ruleset partition),
--- players are addressed by character name alone, never "Name-Ruleset".
function GK.TargetName(name, realm)
	return Lib.Names.Target(name, realm, GK.IsForever())
end

--- A realm name in the form the client addresses whispers and mail with.
---
--- "Normalized" is a specific transformation, not a vague one: spaces, hyphens
--- and periods are removed, and APOSTROPHES ARE KEPT. "Defias Brotherhood"
--- becomes "DefiasBrotherhood"; "Twilight\'s Hammer" becomes
--- "Twilight\'sHammer", not "TwilightsHammer".
--- (Guides/AddonDevelopment.md §1ax.)
---
--- Written out here rather than left to the API because two callers cannot get
--- it from the API. The fallback below is one; a realm parsed out of a pasted
--- "Name-Realm" is the other, and it arrives spaced exactly as a human typed it.
GK.NormalizeRealm = Lib.Names.NormalizeRealm

--- Splits "Name-Realm" into its parts, with the realm NORMALISED.
---
--- Nine sites did this by hand across five files, and exactly one of them
--- normalised -- the one where a bug had already been found. The other eight
--- were correct only if their input happened to be canonical already, which is a
--- belief about every caller, re-derived at every site. §1aw: two places that
--- must agree eventually stop agreeing, and eight is not two.
---
--- Normalising unconditionally is what makes this safe to use everywhere:
--- NormalizeRealm on an already-normalized string is a no-op, so applying it to
--- client-sourced names costs nothing and removes the need to be RIGHT about
--- which sources are canonical -- a better property than being right.
---
--- Falls back to the player's own realm (or Forever ruleset) for a bare one- or
--- two-part name, which is what every one of the nine copies did.
--- The client's thousands separator (LARGE_NUMBER_SEPARATOR, "," in English),
--- or a comma when it gives none (2.5.18).
function GK.ThousandsSeparator()
	local sep = rawget(_G, "LARGE_NUMBER_SEPARATOR")
	if type(sep) == "string" and sep ~= "" then return sep end
	return ","
end

--- The client's own smooth list (2.8.3): ScrollBox with a linear view and a
--- data provider, what the Guild & Communities roster uses. Forever has it
--- (graded in Guides/AddonDevelopment.md, G-F21); nil on a client without it,
--- and UI/ListView.lua falls back to its own recycled rows.
function GK.ScrollBoxKit()
	local createView = rawget(_G, "CreateScrollBoxListLinearView")
	local createProvider = rawget(_G, "CreateDataProvider")
	local util = rawget(_G, "ScrollUtil")
	if type(createView) ~= "function" or type(createProvider) ~= "function" or type(util) ~= "table"
		or type(util.InitScrollBoxListWithScrollBar) ~= "function" then
		return nil
	end
	local constants = rawget(_G, "ScrollBoxConstants")
	return {
		CreateView = createView,
		CreateDataProvider = createProvider,
		Init = util.InitScrollBoxListWithScrollBar,
		retain = type(constants) == "table" and constants.RetainScrollPosition or nil,
		noInterp = type(constants) == "table" and constants.NoScrollInterpolation or nil,
		-- The bar shows only when there is something to scroll (2.8.4), as
		-- Blizzard's own lists do (Blizzard_SharedXML ScrollUtil.lua).
		ManageBar = type(util.AddManagedScrollBarVisibilityBehavior) == "function"
			and util.AddManagedScrollBarVisibilityBehavior or nil,
	}
end

--- ChatRecorder's read-only API (version 1 or later), or nil when it is not
--- loaded (2.6.1): conversations are read through this one place. GuildKeeper's
--- own recorder keeps guild chat only since 2026-12-06 and does not publish it,
--- so this is nil unless an addon that keeps whispers publishes one.
function GK.ChatRecorder()
	local addon = rawget(_G, "ChatRecorder")
	local api = type(addon) == "table" and addon.API
	if type(api) == "table" and (tonumber(api.version) or 0) >= 1 then return api end
	return nil
end

--- 1297 -> "1,297", 1234567 -> "1,234,567", in the client's separator.
function GK.GroupDigits(n)
	local digits = tostring(math.floor(math.abs(tonumber(n) or 0)))
	local sep = GK.ThousandsSeparator()
	local out = digits:reverse():gsub("(%d%d%d)", "%1\0"):reverse()
	out = out:gsub("^%z", ""):gsub("%z", sep)
	if (tonumber(n) or 0) < 0 then out = "-" .. out end
	return out
end

function GK.SplitFullName(full)
	return Lib.Names.Split(full, GK.API.GetNormalizedRealmName, GK.IsForever())
end

Bindings[#Bindings + 1] = { "_RawGetRealmName", { "GetRealmName" } }
API.GetRealmName = function()
	if GK.IsForever() then
		return (GK.GetRuleset())
	end
	return _G.GetRealmName and API._RawGetRealmName() or nil
end

-- The fallback NORMALISES, because GetRealmName does not.
--
-- This was `{ "GetNormalizedRealmName", "GetRealmName" }` -- a fallback that
-- silently returned a different KIND of string than the thing it stood in for.
-- On a two-word realm it yields "Twisting Nether" where the primary yields
-- "TwistingNether", and that string goes into the player key and into the
-- whisper address, so the fallback path would both split one person into two
-- ledger entries and misaddress the message.
--
-- The primary is not merely a hypothetical absence: it returns nil during
-- VARIABLES_LOADED and while a loading screen is up, which is exactly when an
-- addon is doing its startup work.
Bindings[#Bindings + 1] = { "_RawGetNormalizedRealmName", { "GetNormalizedRealmName" }, function()
	return GK.NormalizeRealm(API.GetRealmName())
end }
API.GetNormalizedRealmName = function()
	if GK.IsForever() then
		return GK.GetNormalizedRuleset()
	end
	return API._RawGetNormalizedRealmName()
end
Bindings[#Bindings + 1] = { "InCombatLockdown", { "InCombatLockdown" }, function() return false end }
-- 3.2.1: the courier's background work waits inside a battleground or an arena (Core/SyncCatalog.lua, Sync.Busy).
-- IsInInstance() -> inInstance, instanceType ("none", "pvp", "arena", "party", "raid", "scenario").
Bindings[#Bindings + 1] = { "IsInInstance", { "IsInInstance" }, function() return false, "none" end }
Bindings[#Bindings + 1] = { "GetTime", { "GetTime" }, function() return os and os.clock() or 0 end }
Bindings[#Bindings + 1] = { "PlaySound", { "PlaySound" } }
Bindings[#Bindings + 1] = { "IsMacClient", { "IsMacClient" }, function() return false end }
Bindings[#Bindings + 1] = { "IsMetaKeyDown", { "IsMetaKeyDown" }, function() return false end }
Bindings[#Bindings + 1] = { "IsControlKeyDown", { "IsControlKeyDown" }, function() return false end }
Bindings[#Bindings + 1] = { "IsShiftKeyDown", { "IsShiftKeyDown" }, function() return false end }

--- Platform-matched copy and paste shortcut labels ("Cmd/Ctrl+C" and
--- "Cmd/Ctrl+V" on macOS, "Ctrl+C" and "Ctrl+V" elsewhere) for the Forever
--- /ginvite copy prompt.
function GK.CopyPasteKeys()
	if API.IsMacClient() == true then
		return "Cmd/Ctrl+C", "Cmd/Ctrl+V"
	end
	return "Ctrl+C", "Ctrl+V"
end

--- Localized `/ginvite <target>` chat command line to paste into Blizzard's
--- untainted chat edit box on Forever (Guides/AddonDevelopment.md §1i).
function GK.InviteCommandText(target)
	return GK.SlashCommandText("GUILD_INVITE", "/ginvite") .. " " .. tostring(target or "")
end

--- The wall clock in seconds: the realm server's time (GetServerTime) when the client has it, else the
--- client's time(). Roster decisions, the member pages and the courier sync's clock (Core/Clock.lua) read
--- "now" here and nowhere else, so a test can fix the moment by replacing GK.Now (since 2.8.5; before, a
--- fixture pinned to a date failed once the real clock passed it). The server's clock since 3.2.0: every
--- guildmate reads the same one, so a player whose own computer's clock is wrong by an hour no longer
--- writes records an hour in the future or the past (docs/design/2026-12-04-wow-core-p2p-courier-sync.md).
--- Before login, or in a headless run, GetServerTime is missing or answers 0 and time() is used.
function GK.Now()
	-- read straight from the client, not through a binding: a client without it is not "out of date" (a headless
	-- run, or a moment before login), it only means the client's own clock
	local server = rawget(_G, "GetServerTime")
	local t = type(server) == "function" and server() or nil
	if type(t) == "number" and t > 0 then return t end
	return time()
end

--- The first moment of `t`'s calendar day on this computer's clock, or of the day `ahead` days after it. Always asked
--- of the calendar, never counted in 86,400 seconds: the day daylight saving changes has 23 or 25 hours, and its
--- midnight is not on the same offset as its evening (so the offset is left out for the client to work out).
function GK.DayStart(t, ahead)
	local d = date("*t", t)
	return time({ year = d.year, month = d.month, day = d.day + (ahead or 0), hour = 0 })
end

-- Realm-local wall clock. The scheduler buckets conversions by hour and
-- weekday (REQUIREMENTS §5.4) and the population being measured is the
-- realm's, so the client's own timezone is the wrong clock to use.
Bindings[#Bindings + 1] = { "GetCalendarTime", { "C_DateAndTime.GetCurrentCalendarTime" } }

-- ---------------------------------------------------------------------------
-- Locale-safe game data
-- ---------------------------------------------------------------------------
-- REQUIREMENTS §13.1: /who filter syntax and class names are locale-dependent.
-- Hardcoding English here would make the addon silently find nobody on a
-- non-English client, which presents as an empty realm rather than as a bug.

--- Returns an array of { token, localized } for every playable class, ordered
--- stably so the scheduler's group identity does not shift between sessions.
---
--- `token` is the locale-independent identifier ("HUNTER") and is what gets
--- persisted. `localized` is display text, and is what the /who filter needs.
---
--- Enumerated with GetNumClasses/GetClassInfo, which is what Blizzard's own
--- ClubFinder.lua uses. An earlier version read CLASS_SORT_ORDER and
--- LOCALIZED_CLASS_NAMES_MALE -- FrameXML-era globals that are not present in
--- current retail. The failure was silent and total: the table came back
--- empty, so the query space had zero groups and the addon had nothing to
--- search, while reporting no error at all.
function GK.GetClassList()
	local list = {}

	local count = _G.GetNumClasses and _G.GetNumClasses()
	local info = _G.GetClassInfo

	if count and info then
		for index = 1, count do
			local localized, token = info(index)
			if token then
				list[#list + 1] = {
					token = token,
					localized = localized or token,
				}
			end
		end
	end

	if #list > 0 then return list end

	-- Fallback to the legacy globals, in case a flavour still carries them.
	local order = _G.CLASS_SORT_ORDER
	local names = _G.LOCALIZED_CLASS_NAMES_MALE
	if type(order) == "table" then
		for i = 1, #order do
			local token = order[i]
			list[#list + 1] = {
				token = token,
				localized = (names and names[token]) or token,
			}
		end
	end

	return list
end

--- The player's own faction as a locale-independent token, or nil if unknown.
function GK.GetPlayerFaction()
	local token = GK.API.UnitFactionGroup("player")
	return token
end

--- Realm-local weekday (1-7) and hour (0-23).
---
--- Falls back to the client's local time when the calendar API is
--- unavailable. That is wrong for a player whose machine sits in a different
--- timezone from their realm, and it is wrong *consistently* -- every bucket
--- shifts by the same offset, so the learned shape survives even though the
--- labels do not. Better than refusing to learn at all.
---
--- `at` (a Unix time, nil for now) asks about an earlier moment: counted back from now in whole hours, since the
--- calendar only gives the present.
function GK.RealmTimeBucket(at)
	local t = GK.API.GetCalendarTime()
	local weekday, hour, minute
	if type(t) == "table" and t.weekday and t.hour then
		weekday, hour, minute = t.weekday, t.hour, tonumber(t.minute) or 0
	else
		local d = date("*t")
		weekday, hour, minute = d.wday, d.hour, d.min
	end
	local ago = at and time() - at or 0
	if ago <= 0 then return weekday, hour end
	local back = math.max(0, math.ceil((ago - minute * 60) / 3600))
	local slot = ((weekday - 1) * 24 + hour - back) % 168
	return math.floor(slot / 24) + 1, slot % 24
end

-- ---------------------------------------------------------------------------
-- Global strings as patterns
-- ---------------------------------------------------------------------------

-- The ERR_ globals and their patterns, read once. Building a pattern is five
-- gsubs, the client declares thousands of ERR_ strings, and walking `_G` means
-- visiting every global the client and every other addon defined -- all of it
-- for each red error in the three seconds after an invite. The strings are the
-- client's own and do not change within a session.
local errorPatterns = nil

local function ErrorPatterns()
	if errorPatterns then return errorPatterns end
	errorPatterns = {}
	for name, template in pairs(_G) do
		if type(name) == "string" and type(template) == "string"
			and name:sub(1, 4) == "ERR_" then
			errorPatterns[#errorPatterns + 1] = {
				name = name, template = template,
				pattern = GK.GlobalStringPattern(name),
			}
		end
	end
	return errorPatterns
end

--- The name of the `ERR_*` global string a message came from, or nil.
---
--- The reverse of GlobalStringPattern, and it exists so an error can be RECORDED
--- by name rather than by the text the player happened to see. Storing the text
--- would key saved data on the client's language, which is the mistake §1r was
--- written about: the same client after a locale change could not read its own
--- records back.
---
--- Nothing knows in advance which errors matter. Rather than tabulate a list of
--- interesting `ERR_*` names -- which is exactly the kind of table that goes
--- stale a patch later (§1r again) -- this matches whatever arrived against
--- whatever the client declares, and lets the recording be about what happened.
---
--- Linear over the ERR_ strings (collected once, below), which is why it is
--- only called on an error.
---
--- @return string|nil name
function GK.ErrorStringName(message)
	if type(message) ~= "string" or message == "" then return nil end

	local best, bestLength
	local list = ErrorPatterns()
	for i = 1, #list do
		local item = list[i]
		if item.template == message then
			return item.name                      -- exact, no substitutions
		end
		-- Longest template wins: several ERR_ strings are prefixes of each
		-- other, and the shortest would match almost anything.
		if item.pattern and message:match(item.pattern)
			and (not best or #item.template > bestLength) then
			best, bestLength = item.name, #item.template
		end
	end
	return best
end

--- The text a secure slash command is actually typed as, on this client.
---
--- WHY NOT JUST WRITE "/gremove". Because the client builds its slash-command
--- lookup from globals: Blizzard_ChatFrameBase reads `_G["SLASH_" .. key .. i]`
--- for i = 1, 2, 3 ... until one is nil, uppercases each, and files the handler
--- under every one of them (Guides/AddonDevelopment.md §1bg). Those globals are
--- LOCALIZED. On a French client the command is not /gremove, and a macro built
--- from an English literal is a macro that does nothing at all -- silently, on
--- someone else's guild, with no error to read.
---
--- `fallback` is the English form, used when the global is absent. That is the
--- right degradation for an enUS client with a stripped locale table and the
--- wrong one for a genuinely localized client -- but a macro that might work
--- beats a macro that certainly cannot, and the diagnostics print which of the
--- two was used.
---
--- @return string command, boolean fromClient
function GK.SlashCommandText(key, fallback)
	local text = _G["SLASH_" .. key .. "1"]
	if type(text) == "string" and text:sub(1, 1) == "/" then
		return text, true
	end
	return fallback, false
end

--- Turns a Blizzard global string into a Lua pattern with captures.
---
--- The client's own message text is the only locale-correct way to recognise a
--- system message. Hardcoding "has declined your guild invitation" would work
--- on exactly one locale and fail silently on the other four, which is the
--- same class of bug as a hardcoded /who class filter.
---
--- Format specifiers become captures: `%s` -> `(.-)`, `%d` -> `(%d+)`. Every
--- Lua magic character in the surrounding literal text is escaped first, so a
--- message ending in "." matches a literal full stop rather than any
--- character.
---
--- @return string|nil pattern -- or nil when the global does not exist
--- A Blizzard global string as it stands, or nil when this client lacks it
--- (2.5.14: the gold ledger's COD subject, Guides/AddonDevelopment.md G-F6).
function GK.GlobalString(name)
	local text = _G[name]
	return type(text) == "string" and text or nil
end

--- A named frame of the client's (MailFrame, TradeFrame), or nil (2.5.14: the
--- gold ledger's buttons beside them).
function GK.GlobalFrame(name)
	local frame = _G[name]
	return type(frame) == "table" and frame or nil
end

--- Escape closes the named frame, as it closes the client's own windows.
function GK.CloseOnEscape(name)
	local list = rawget(_G, "UISpecialFrames")
	if type(list) ~= "table" then return false end
	for _, existing in ipairs(list) do
		if existing == name then return true end
	end
	list[#list + 1] = name
	return true
end

--- Silent-guarded wrapper around Blizzard's RegisterStateDriver for secure combat visibility.
function GK.RegisterStateDriver(frame, state, values)
	local fn = rawget(_G, "RegisterStateDriver")
	if type(fn) ~= "function" or not frame then return false end
	local ok = pcall(fn, frame, state, values)
	return ok == true
end

--- Silent-guarded wrapper around Blizzard's RegisterAttributeDriver: the client sets `attribute` from a macro
--- conditional on every state change, in combat too. The value "nil" clears the attribute (SecureStateDriver.lua,
--- resolveDriver).
function GK.RegisterAttributeDriver(frame, attribute, values)
	local fn = rawget(_G, "RegisterAttributeDriver")
	if type(fn) ~= "function" or not frame then return false end
	local ok = pcall(fn, frame, attribute, values)
	return ok == true
end

--- Silent-guarded wrapper around Blizzard's UnregisterStateDriver.
function GK.UnregisterStateDriver(frame, state)
	local fn = rawget(_G, "UnregisterStateDriver")
	if type(fn) ~= "function" or not frame then return false end
	local ok = pcall(fn, frame, state)
	return ok == true
end

-- ---------------------------------------------------------------------------
-- Addon messages (3.1.0-build.6, Core/Net.lua)
-- ---------------------------------------------------------------------------
-- The channel guildmates' GuildKeepers talk over: C_ChatInfo.RegisterAddonMessagePrefix and
-- C_ChatInfo.SendAddonMessage, with the pre-C_ChatInfo globals as the fallback. Silent when absent, like the state
-- driver above, rather than a Bindings line: a client (or a test) without them only means "sync off", which
-- /gk diag says, and is not worth a warning in chat.

--- `{ register = fn(prefix) -> ok, send = fn(prefix, text, channel, target) -> ok, code }`, or nil when this client
--- has no addon messages.
function GK.AddonChannel()
	local api = rawget(_G, "C_ChatInfo")
	local register = type(api) == "table" and api.RegisterAddonMessagePrefix or rawget(_G, "RegisterAddonMessagePrefix")
	local send = type(api) == "table" and api.SendAddonMessage or rawget(_G, "SendAddonMessage")
	if type(register) ~= "function" or type(send) ~= "function" then return nil end
	return {
		register = function(prefix)
			local ok, result = pcall(register, prefix)
			-- true, or (retail) Enum.RegisterAddonMessagePrefixResult.Success = 0; a prefix already ours is fine too
			return ok and (result == nil or result == true or result == 0 or result == 1)
		end,
		send = function(prefix, text, channel, target)
			local ok, result = pcall(send, prefix, text, channel, target)
			if not ok then return false, "error" end
			-- nil/true (classic) or Enum.SendAddonMessageResult.Success = 0 (retail); anything else was refused
			if result == nil or result == true or result == 0 then return true end
			return false, tostring(result)
		end,
	}
end

--- The group channel to use, "RAID" or "PARTY", or nil when not in a group.
function GK.GroupChannel()
	local inRaid, inGroup = rawget(_G, "IsInRaid"), rawget(_G, "IsInGroup")
	if type(inRaid) == "function" and inRaid() then return "RAID" end
	if type(inGroup) == "function" and inGroup() then return "PARTY" end
	return nil
end

function GK.GlobalStringPattern(name)
	local template = _G[name]
	if type(template) ~= "string" then return nil end

	-- Protect the format specifiers before escaping, then restore them, so the
	-- escaping pass cannot mangle them.
	local marker = "\1"
	local guarded = template
		:gsub("%%%d?%$?s", marker .. "s" .. marker)
		:gsub("%%%d?%$?d", marker .. "d" .. marker)

	local escaped = guarded:gsub("[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%1")

	local pattern = escaped
		:gsub(marker .. "s" .. marker, "(.-)")
		:gsub(marker .. "d" .. marker, "(%%d+)")

	return "^" .. pattern .. "$"
end

--- The level cap, from the client.
---
--- Never hardcoded. An earlier version pinned this at 80 and the config rule
--- refused anything higher, so on a client whose cap had moved to 90 the addon
--- could not search the band containing almost the entire endgame population.
--- It is the same mistake as assuming CLASS_SORT_ORDER exists, expressed as a
--- number instead of a symbol.
function GK.MaxLevel()
	local cap = GK.API.GetMaxPlayerLevel()
	if GK.IsForever() then
		if type(cap) == "number" and cap > 0 and cap <= 60 then return cap end
		return 60
	end
	if type(cap) == "number" and cap > 0 then return cap end
	-- Only reached if the API is missing. Deliberately generous: searching a
	-- few levels that cannot exist wastes a query, while stopping short of the
	-- real cap hides the players who matter most.
	return 90
end

--- Playable races the player could actually meet, as { token, localized }.
---
--- Needed because /who cannot subdivide a single level, and the level cap is
--- exactly where the population concentrates -- so the crowded band needs a
--- second axis or it truncates forever. Race is bounded, and the client will
--- hand over both spellings.
---
--- Same discipline as classes: `token` is locale-independent and is what gets
--- persisted; `localized` is what the /who filter needs, because the client
--- parses against its own display names.
---
--- Filtered to the player's own faction, plus neutral races. /who only returns
--- same-faction players, so querying the opposing races would spend clicks
--- that cannot possibly return anyone.
local raceCache

function GK.GetRaceList()
	if raceCache then return raceCache end

	local mine = GK.GetPlayerFaction()
	local list, seen = {}, {}

	-- Race IDs are sparse and grow with each expansion; scanning a generous
	-- range and skipping the gaps is cheaper than maintaining a table that
	-- goes stale, and it is done once per session.
	for raceID = 1, 120 do
		local info = GK.API.GetRaceInfo(raceID)
		if type(info) == "table" and info.raceName and info.raceName ~= "" then
			local faction = GK.API.GetRaceFaction(raceID)
			local tag = type(faction) == "table" and faction.groupTag or nil

			local usable = (tag == nil) or (tag == mine) or (tag == "Neutral")
			if usable and not seen[info.raceName] then
				seen[info.raceName] = true
				list[#list + 1] = {
					token = info.clientFileString or info.raceName,
					localized = info.raceName,
				}
			end
		end
	end

	raceCache = list
	return list
end

--- The origin tag the client attaches to a /who.
---
--- Blizzard's own code always passes one: the Who panel's edit box sends
--- `Social`, the /who slash command sends `Chat`. The argument is documented as
--- nilable, and this addon omitted it for a while, but matching the client
--- costs nothing and the parameter plainly exists to be used.
---
--- `Social` rather than `Chat`, to pair with SetWhoToUi(true) -- results are
--- being routed to the UI, not printed into the player's chat.
function GK.WhoOrigin()
	local enum = _G.Enum and _G.Enum.SocialWhoOrigin
	return enum and enum.Social or nil
end

--- Whether the realm has switched the /who list off entirely.
---
--- Found in the client's own /who handler, which returns early on this rule
--- and on kiosk mode. Worth checking because of how it fails: every search
--- comes back empty, which is indistinguishable from a quiet realm -- the same
--- silent-failure shape as §1f. Naming it turns an unexplained dead addon into
--- a stated reason.
---
--- The enum member is not listed in the generated constants documentation even
--- though the client references it, so it is probed rather than assumed.
function GK.IsWhoDisabled()
	local kiosk = _G.Kiosk
	if kiosk and kiosk.IsEnabled and kiosk.IsEnabled() then return true end

	local rule = _G.Enum and _G.Enum.GameRule
		and _G.Enum.GameRule.IngameWhoListDisabled
	if rule == nil then return false end

	return GK.API.IsGameRuleActive(rule) == true
end

Bindings[#Bindings + 1] = { "GetMapInfo", { "C_Map.GetMapInfo" } }

-- Each zone: its world-map id, its English name (used when the client gives none), the levels it is
-- for, and for a capital the faction whose city it is. The levels are what let the exhaustive /who
-- split (BoL_Recruiter Scheduler, 2026-11-28) ask a crowded level-60 slice about the zones level-60s
-- are in, rather than spending a click on Elwynn Forest. Capitals are for every level.
-- Blackrock Mountain has no world map of its own (its id would be Burning Steppes'), so it is listed
-- by name only: /who reports players inside it under that name.
local CLASSIC_ZONE_MAPS = {
	{ 1453, "Stormwind City", 1, 60, "Alliance" },
	{ 1454, "Orgrimmar", 1, 60, "Horde" },
	{ 1455, "Ironforge", 1, 60, "Alliance" },
	{ 1458, "Undercity", 1, 60, "Horde" },
	{ 1457, "Darnassus", 1, 60, "Alliance" },
	{ 1456, "Thunder Bluff", 1, 60, "Horde" },
	{ 1429, "Elwynn Forest", 1, 10 },
	{ 1411, "Durotar", 1, 10 },
	{ 1426, "Dun Morogh", 1, 10 },
	{ 1438, "Teldrassil", 1, 10 },
	{ 1412, "Mulgore", 1, 10 },
	{ 1420, "Tirisfal Glades", 1, 10 },
	{ 1436, "Westfall", 10, 20 },
	{ 1413, "The Barrens", 10, 25 },
	{ 1432, "Loch Modan", 10, 20 },
	{ 1439, "Darkshore", 10, 20 },
	{ 1421, "Silverpine Forest", 10, 20 },
	{ 1433, "Redridge Mountains", 15, 25 },
	{ 1442, "Stonetalon Mountains", 15, 27 },
	{ 1440, "Ashenvale", 18, 30 },
	{ 1431, "Duskwood", 18, 30 },
	{ 1437, "Wetlands", 20, 30 },
	{ 1424, "Hillsbrad Foothills", 20, 30 },
	{ 1441, "Thousand Needles", 25, 35 },
	{ 1416, "Alterac Mountains", 30, 40 },
	{ 1417, "Arathi Highlands", 30, 40 },
	{ 1443, "Desolace", 30, 40 },
	{ 1434, "Stranglethorn Vale", 30, 45 },
	{ 1445, "Dustwallow Marsh", 35, 45 },
	{ 1418, "Badlands", 35, 45 },
	{ 1435, "Swamp of Sorrows", 35, 45 },
	{ 1444, "Feralas", 40, 50 },
	{ 1425, "The Hinterlands", 40, 50 },
	{ 1446, "Tanaris", 40, 50 },
	{ 1427, "Searing Gorge", 43, 50 },
	{ 1447, "Azshara", 45, 55 },
	{ 1419, "Blasted Lands", 45, 55 },
	{ 1449, "Un'Goro Crater", 48, 55 },
	{ 1448, "Felwood", 48, 55 },
	{ 1428, "Burning Steppes", 50, 58 },
	{ nil, "Blackrock Mountain", 50, 60 },
	{ 1422, "Western Plaguelands", 51, 58 },
	{ 1423, "Eastern Plaguelands", 53, 60 },
	{ 1452, "Winterspring", 53, 60 },
	{ 1430, "Deadwind Pass", 55, 60 },
	{ 1451, "Silithus", 55, 60 },
	{ 1450, "Moonglade", 1, 60 },
}

local classicZonesCache

--- Every classic zone with its levels, as { name, low, high, faction }: `name` is the client's own
--- (localized) name through C_Map, so /who is asked in the client's language; `faction` is set
--- only for a capital. One entry per name, in the list's order. Cached: the names do not change.
function GK.GetClassicZoneEntries()
	if classicZonesCache then return classicZonesCache end
	local list, seen = {}, {}
	for i = 1, #CLASSIC_ZONE_MAPS do
		local entry = CLASSIC_ZONE_MAPS[i]
		local info = entry[1] and API.GetMapInfo and API.GetMapInfo(entry[1]) or nil
		local zoneName = (type(info) == "table" and type(info.name) == "string" and info.name ~= "")
			and info.name or entry[2]
		if not seen[zoneName] then
			seen[zoneName] = true
			list[#list + 1] = { name = zoneName, low = entry[3], high = entry[4], faction = entry[5] }
		end
	end
	classicZonesCache = list
	return list
end

--- Classic 1-60 zone names for zone narrowing (z-"Zone") when a class + level + race slice still
--- fills the 50-result /who cap on a Forever mega-realm (Guides/AddonDevelopment.md §2).
function GK.GetClassicZones()
	local names = {}
	for i, zone in ipairs(GK.GetClassicZoneEntries()) do names[i] = zone.name end
	return names
end

-- ---------------------------------------------------------------------------
-- Instances: is a /who zone a dungeon, a raid or a battleground?
-- ---------------------------------------------------------------------------
-- His words, 2026-11-23: "have it skip people who are in a dungeon". A /who row
-- carries only the zone's name (`area`), and inside an instance that name is the
-- instance's: his own saved ledger holds 14 whispers sent to players in "The
-- Deadmines", others in "The Hall of Thanes", "Blackfathom Deeps", "Warsong
-- Gulch". So the question is a name match, and the names are the game's own:
--
--   1. GetRealZoneText(<instance map id>) for every instance map below, the
--      client's name in the client's language (what MelloUI's Dungeon Info
--      shows, proven on Forever). The English is the fallback when the client
--      gives none. The ids are the client's Map table's, as MelloUI_DungeonInfo
--      2.1.79's generator read them from this client (dungeons and raids), plus
--      the three battlegrounds.
--   2. Every map the world map knows (C_Map.GetMapChildrenInfo from the world,
--      all descendants) whose type is Dungeon or Orphan -- Forever's
--      battlegrounds are orphan maps (MelloUI_Map 2.1.17) -- so an instance the
--      list does not name is still caught when the client has a map of it.
--
-- A name that is ALSO an open-world zone, continent or city on the world map is
-- never an instance: Forever has a dungeon called "Deadwind Pass", and a player
-- standing in the zone Deadwind Pass shows the same string. Whispered, as before.
--
-- Never an instance either: the Deeprun Tram (map 369). The client keeps it as
-- an instance map, and its world map may be a Dungeon one, but a ride on it is
-- not content a whisper interrupts.

local INSTANCE_MAPS = {
	{ 30, "Alterac Valley" }, { 33, "Shadowfang Keep" }, { 34, "The Stockade" },
	{ 36, "The Deadmines" }, { 43, "Wailing Caverns" }, { 47, "Razorfen Kraul" },
	{ 48, "Blackfathom Deeps" }, { 70, "Uldaman" }, { 90, "Gnomeregan" },
	{ 109, "The Temple of Atal'Hakkar" }, { 129, "Razorfen Downs" }, { 169, "Emerald Forest" },
	{ 189, "Scarlet Monastery" }, { 209, "Zul'Farrak" }, { 229, "Blackrock Spire" },
	{ 230, "Blackrock Depths" }, { 249, "Onyxia's Lair" }, { 269, "Elsewhen" },
	{ 289, "Scholomance" }, { 309, "Zul'Gurub" }, { 329, "Stratholme" },
	{ 349, "Maraudon" }, { 389, "Ragefire Chasm" }, { 409, "Molten Core" },
	{ 429, "Dire Maul" }, { 469, "Blackwing Lair" }, { 489, "Warsong Gulch" },
	{ 509, "Ruins of Ahn'Qiraj" }, { 529, "Arathi Basin" }, { 531, "Ahn'Qiraj" },
	{ 533, "Naxxramas" }, { 2784, "Demon Fall Canyon" }, { 2789, "The Tainted Scar" },
	{ 2791, "Storm Cliffs" }, { 2804, "The Crystal Vale" }, { 2806, "Shadow Hold" },
	{ 2807, "The Burning of Andorhal" }, { 2817, "Starfall Village" }, { 2832, "Nightmare Grove" },
	{ 2853, "Deadwind Pass" }, { 2856, "Scarlet Enclave" }, { 2875, "Karazhan Crypts" },
	{ 2902, "The Scarab Dais" }, { 2921, "Naxxramas" }, { 2959, "City of Dalaran" },
	{ 2970, "The Drowned City" }, { 2974, "Blackmaw Hold" }, { 2994, "Alcaz Prison" },
	{ 2998, "Excavation Site: Wetlands" }, { 2999, "Ruins of Lordaeron" }, { 3001, "The Shaper's Terrace" },
	{ 3039, "Krol'dok Stronghold" }, { 3065, "The Hall of Thanes" }, { 3109, "Manor Mistmantle" },
}
GK.INSTANCE_MAPS = INSTANCE_MAPS

local NOT_CONTENT_MAPS = { { 369, "Deeprun Tram" } }

-- Enum.UIMapType's values, fixed since the type was added (MelloUI_Map and
-- MelloUI_QuestList use the same numbers on Forever). Written out rather than
-- read from Enum, which the type checker's API stubs do not carry.
local MAP_ZONE, MAP_DUNGEON, MAP_ORPHAN = 3, 4, 6

local function PlainName(name)
	if type(name) ~= "string" or name == "" then return nil end
	local ok, lowered = pcall(string.lower, name)
	return ok and lowered or nil
end

local instanceZonesCache

--- The instance names, lowercased, as a set; built once, on first use.
function GK.GetInstanceZones()
	if instanceZonesCache then return instanceZonesCache end

	-- Bound here rather than at the top level, where the boundary gate counts
	-- every call (Tests/boundary-allowlist.txt). A test's stand-in wins.
	if not API.GetRealZoneText then Bind("GetRealZoneText", { "GetRealZoneText" }) end
	if not API.GetMapChildrenInfo then Bind("GetMapChildrenInfo", { "C_Map.GetMapChildrenInfo" }) end

	local instances, open = {}, {}
	for i = 1, #INSTANCE_MAPS do
		local entry = INSTANCE_MAPS[i]
		local name = PlainName(API.GetRealZoneText(entry[1])) or PlainName(entry[2])
		if name then instances[name] = true end
	end

	local dungeon, orphan, zone = MAP_DUNGEON, MAP_ORPHAN, MAP_ZONE
	local maps = API.GetMapChildrenInfo(947, nil, true)
	if type(maps) == "table" then
		for i = 1, #maps do
			local info = maps[i]
			local name = type(info) == "table" and PlainName(info.name)
			local kind = type(info) == "table" and info.mapType
			if name and type(kind) == "number" then
				if kind == dungeon or kind == orphan then
					instances[name] = true
				elseif kind <= zone then
					open[name] = true
				end
			end
		end
	end

	for i = 1, #NOT_CONTENT_MAPS do
		local entry = NOT_CONTENT_MAPS[i]
		open[PlainName(API.GetRealZoneText(entry[1])) or PlainName(entry[2])] = true
		open[PlainName(entry[2])] = true
	end
	for name in pairs(open) do instances[name] = nil end
	instanceZonesCache = instances
	return instances
end

--- True when a /who zone name is a dungeon, raid or battleground.
function GK.IsInstanceZone(zoneName)
	local name = PlainName(zoneName)
	return name ~= nil and GK.GetInstanceZones()[name] == true
end
