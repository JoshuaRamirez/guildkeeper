select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Roster/Macro.lua" -- stamp
-- Macro.lua
-- Layer: roster. Turns a list of verdicts into a macro the player presses.
--
-- WHY A MACRO, for all three actions and not just the kick.
--
-- /gremove, /gpromote and /gdemote are registered into SecureCmdList rather
-- than SlashCmdList -- verified in the client's own
-- Blizzard_ChatFrameBase/Shared/SlashCommands.lua, where each is added through
-- CheckAddSecureSlashCommand while /ginvite next to it uses the ordinary
-- CheckAddSlashCommand (Guides/AddonDevelopment.md §1bg). Addon code cannot
-- reach a secure command. A macro the player presses runs on a hardware event
-- through untainted code, and can.
--
-- So the division of labour is fixed by the client, not chosen:
--
--   the addon    reads the roster, dates the tenure, applies the policy,
--                packs the names, and afterwards reports what actually changed
--   the player   presses the key
--
-- THERE IS NO /run LINE IN THESE MACROS, and that is a departure from the
-- obvious design. A callback would let the addon learn the macro had fired and
-- load the next batch itself -- Retail/Addons/GuildPrune does exactly that, and
-- its README names that line as the single biggest risk in the addon, because
-- running addon Lua taints the execution path that the secure commands above it
-- depend on, and because rebuilding a macro from inside its own body splices new
-- text into the macro that is still executing.
--
-- Both hazards disappear if the addon stops asking to be told. It can SEE the
-- result: a promotion changes a rank on the next roster read, a removal takes
-- the member off it entirely. Advancing the batch on the observed change rather
-- than on the keypress is both safer and better evidence -- a macro that fired
-- and was refused by the server advances nothing, which is correct, where a
-- callback would have moved on and left those names unpressed and unreported.

local ADDON, GK = ...
local L = GK.L

local Macro = GK.NewModule("Macro")

-- Imposed by the client, not chosen. Guides/AddonDevelopment.md §4.
local BODY_LIMIT = 255
local NAME_LIMIT = 16
local ICON = "INV_MISC_QUESTIONMARK"

-- One macro per action, never a shared one. A single macro holding a promotion
-- and a removal is one keypress that does both, and the two are not equally
-- reversible: a demotion can be undone with another press, and a removal cannot
-- be undone at all. Separate macros also mean an operator can bind the two safe
-- ones and leave the third off the bars entirely.
--
-- Names are under the client's 16-character limit, with room to spare rather
-- than exactly at it -- a name silently truncated at creation would not be found
-- by GetMacroIndexByName on the next pass, and the addon would create a second
-- macro every time it built one.
local SPEC = {
	promote = { macroName = "GKeeper Promote", command = "GUILD_PROMOTE",  fallback = "/gpromote" },
	demote  = { macroName = "GKeeper Demote",  command = "GUILD_DEMOTE",   fallback = "/gdemote" },
	kick    = { macroName = "GKeeper Kick",    command = "GUILD_UNINVITE", fallback = "/gremove" },
}

-- The names from before the GuildCrier -> GuildKeeper rename. A macro is an
-- account-level object the rename could not reach (Guides/AddonDevelopment.md
-- §1bi, the orphans of a rename), and one left behind is a LOADED WEAPON with
-- the old name on a bar: its body is whatever the last run packed. So they are
-- deleted, not ignored, the first time this file enables outside combat.
local RETIRED_NAMES = { "GCrier Promote", "GCrier Demote", "GCrier Kick" }

Macro.SPEC = SPEC
Macro.BODY_LIMIT = BODY_LIMIT
Macro.NAME_LIMIT = NAME_LIMIT

for action, spec in pairs(SPEC) do
	assert(#spec.macroName <= NAME_LIMIT, action)
end

-- ---------------------------------------------------------------------------
-- Building
-- ---------------------------------------------------------------------------

--- The shortest form of a name the server will still accept.
---
--- A same-realm member is addressed without the suffix, which buys roughly one
--- more name per macro -- and at ten to twelve names per press, one more name is
--- close to a ten percent saving on the number of presses.
function Macro.ShortestName(record)
	if not record.realm then return record.fullName or record.name end
	local mine = GK.API.GetNormalizedRealmName()
	if mine and record.realm == mine then return record.name end
	if GK.IsForever and GK.IsForever() then return record.name end
	if GK.IsRulesetName and GK.IsRulesetName(record.realm) then return record.name end
	return record.fullName or record.name
end

--- Packs as many members as fit into one macro body.
---
--- Returns the body, the members it covers, and how many did not fit. The
--- overflow is RETURNED rather than logged, because the caller has to show it:
--- a macro that silently covers eleven of forty names looks exactly like one
--- that covers all of them, right up until the roster fails to change.
function Macro.Build(action, entries)
	local spec = SPEC[action]
	if not spec then return nil end

	local command = GK.SlashCommandText(spec.command, spec.fallback)

	local lines, packed = {}, {}
	local length = 0

	for i = 1, #entries do
		local entry = entries[i]
		local record = entry.record or entry

		-- SEVERAL RANKS IN ONE PRESS. /gpromote moves exactly one step, so a
		-- member three ranks below their target needs the command three times.
		-- The alternative -- one step per press, re-planned each time -- makes a
		-- three-rank promotion take three presses and three roster reads to
		-- confirm, and leaves the member sitting at an intermediate rank they
		-- were never meant to hold in between.
		--
		-- ALL OF A MEMBER'S MOVES OR NONE. Packing two of three would leave
		-- them mid-ladder with nothing recording that, and the next pass would
		-- read the intermediate rank as their real one.
		local moves = (entry.verdict and entry.verdict.moves) or record.plannedMoves or 1
		if moves < 1 then moves = 1 end

		local line = command .. " " .. Macro.ShortestName(record)
		local block = {}
		for _ = 1, moves do block[#block + 1] = line end
		local text = table.concat(block, "\n")

		local addition = #text + (#lines > 0 and 1 or 0)   -- the newline
		if length + addition > BODY_LIMIT then break end
		lines[#lines + 1] = text
		length = length + addition
		packed[#packed + 1] = record
	end

	return table.concat(lines, "\n"), packed, #entries - #packed
end

-- ---------------------------------------------------------------------------
-- Writing
-- ---------------------------------------------------------------------------

--- Writes a body into this action's macro slot, creating it on first use.
---
--- Returns false plus a localized reason on every failure path. No caller may
--- read a missing return as success: the whole point of the macro design is
--- that the addon never claims an action it did not observe.
function Macro.Write(action, body)
	local spec = SPEC[action]
	if not spec then return false, L["ROSTER_NO_RULE"] end

	-- CreateMacro and EditMacro are both blocked in combat. Checked rather than
	-- attempted, so the failure arrives as a sentence instead of as a taint
	-- error from inside a protected call.
	if GK.API.InCombatLockdown() then
		return false, L["ROSTER_MACRO_COMBAT"]
	end

	local index = GK.API.GetMacroIndexByName(spec.macroName) or 0

	if index > 0 then
		GK.API.EditMacro(index, spec.macroName, ICON, body)
		return true, index
	end

	local global = GK.API.GetNumMacros() or 0
	local limit = _G.MAX_ACCOUNT_MACROS or 120
	if global >= limit then
		return false, format(L["ROSTER_MACRO_FULL"], global, limit)
	end

	index = GK.API.CreateMacro(spec.macroName, ICON, body, false)
	if not index or index == 0 then
		return false, L["ROSTER_MACRO_REFUSED"]
	end
	return true, index
end

--- Empties an action's macro.
---
--- Called whenever a run ends or the policy changes, because a loaded macro is
--- a live weapon: the names in it were chosen against a roster that is now days
--- old, and the player's finger does not know that.
function Macro.Clear(action)
	local spec = SPEC[action]
	if not spec then return false end
	if GK.API.InCombatLockdown() then return false, L["ROSTER_MACRO_COMBAT"] end

	local index = GK.API.GetMacroIndexByName(spec.macroName) or 0
	if index == 0 then return true end

	GK.API.EditMacro(index, spec.macroName, ICON, "")
	return true
end

-- ---------------------------------------------------------------------------
-- Runs
-- ---------------------------------------------------------------------------
-- A RUN is one action's worth of work: a list of members, a macro holding as
-- many of them as fit, and the record of which ones the roster later agreed
-- had actually changed.

local runs = {}

-- Actions whose macro a cancel could not empty because it was combat (plan 1.3.6), emptied when combat
-- ends; and the listener for that end, defined with the login check below, which waits for it too.
local cancelWaiting = {}
local ListenForRegen
-- A kick macro that holds someone who became a kick exception in combat, rewritten when combat ends (2026-12-08).
local recheckWaiting = false
-- The names said in chat during this wait: someone who becomes an exception later in the same combat is said too.
local recheckTold = {}

-- THE KICK MACRO NEVER HOLDS A KICK EXCEPTION (2026-12-08). A run is planned once and pressed for minutes: the pass
-- that chose its names left every exception out, but an exception can arrive while it is armed (a letter, a
-- whisper, an officer's sync, a rule switched on). So the kick run asks Policy.KickException again whenever it
-- loads a batch, and when the exceptions change it rewrites a loaded macro that holds one of them. In combat a macro
-- cannot be edited: the rewrite waits for the end of combat and chat says not to press it until then.
local function Excepted(record)
	local policy = GK.Policy
	return policy ~= nil and policy.KickException ~= nil
		and policy.KickException(record.fullName or record.name, record) ~= nil
end
Macro.Excepted = Excepted

--- Takes every kick exception out of a kick run's list (in place). Returns the names taken out.
local function DropExcepted(action, list)
	local dropped = {}
	if action ~= "kick" then return dropped end
	for i = #list, 1, -1 do
		if Excepted(list[i]) then
			table.insert(dropped, 1, list[i].name)
			table.remove(list, i)
		end
	end
	return dropped
end

local HELPED = { kick = "removed", promote = "promoted", demote = "demoted" }

--- Files one act of a batch that the roster shows: in the member's record and, on a helper's GuildKeeper, in the
--- results for the guild lead, as a press on the member pages is.
local function Confirmed(action, record)
	Macro.NoteHistory(record, action, record.plannedCause)
	if GK.Helper then
		GK.Helper.Note(HELPED[action], record.name, { rank = action ~= "kick" and record.rankName or nil })
	end
end

--- Asks for the guild's event log after a kick batch. The log says who was removed and who left by themselves, and
--- its reading blocks the removed from being recruited again (Data/Departures.lua). It was read only at login.
local function AskEventLog(action, settled)
	if action == "kick" and settled > 0 and GK.EventLog then GK.EventLog.Request() end
end

--- Takes out of a run's list (in place) everyone the plan no longer fits, and names them in chat: somebody who has
--- left the guild since, or, in a promote or demote run, whose rank somebody else changed. A run is planned once and
--- pressed for minutes: such a promotion would go a step too far, and a kick batch holding somebody already gone read
--- as pressed at the next roster update.
local function DropOutdated(action, run)
	local gone = {}
	for i = #run.pending, 1, -1 do
		local record = run.pending[i]
		if record.left or (action ~= "kick" and record.rankIndex ~= run.plannedRank[record]) then
			table.insert(gone, 1, record.name)
			table.remove(run.pending, i)
		end
	end
	if #gone > 0 then GK.Print(format(L["ROSTER_MACRO_OUTDATED"], action, table.concat(gone, ", "))) end
end

--- Starts a run and loads the first batch.
function Macro.Start(action, entries)
	if not SPEC[action] then return false, L["ROSTER_NO_RULE"] end
	if #entries == 0 then return false, L["ROSTER_NOTHING_TO_DO"] end

	-- The VERDICT travels with the record, because it carries `moves` and the
	-- macro cannot be built without it. Flattening to bare records here was the
	-- bug that made every multi-rank rule silently move one step.
	local pending = {}
	for i = 1, #entries do
		local entry = entries[i]
		local record = entry.record or entry
		record.plannedMoves = entry.verdict and entry.verdict.moves or 1
		-- What is acting on them: the rule's name, or "by hand" for a
		-- deliberate act. Written into the record's history when the roster
		-- confirms the move, so the ledger can answer "under which rule".
		local verdict = entry.verdict
		record.plannedCause = verdict and (verdict.byHand and "hand"
			or (verdict.rule and verdict.rule.name)) or nil
		-- the one second try is this run's: the record is saved, and a refusal months ago used to take it away for good
		record.retried = nil
		pending[i] = record
	end
	DropExcepted(action, pending)
	if #pending == 0 then return false, L["ROSTER_NOTHING_TO_DO"] end

	local plannedRank = {}
	for _, record in ipairs(pending) do plannedRank[record] = record.rankIndex end
	runs[action] = {
		pending = pending,
		plannedRank = plannedRank,
		loaded = nil,
		done = 0,
		refused = 0,
		startedAt = GK.Now(),
	}

	return Macro.LoadNext(action)
end

--- Loads the next batch into the macro. Ends the run when nothing is left.
function Macro.LoadNext(action)
	local run = runs[action]
	if not run then return false, L["ROSTER_NO_RUN"] end
	DropExcepted(action, run.pending)
	DropOutdated(action, run)

	if #run.pending == 0 then
		Macro.Clear(action)
		runs[action] = nil
		return false, L["ROSTER_RUN_COMPLETE"]
	end

	local body, packed, left = Macro.Build(action, run.pending)
	if not packed or #packed == 0 then
		-- One member whose lines are longer than a whole macro body: a long
		-- name moved many ranks. It would otherwise loop forever loading an
		-- empty macro, so it is dropped with an explanation rather than
		-- retried.
		local dropped = table.remove(run.pending, 1)
		GK.Print(format(L["ROSTER_MACRO_TOO_LONG"], tostring(dropped.name)))
		return Macro.LoadNext(action)
	end

	local ok, reason = Macro.Write(action, body)
	if not ok then return false, reason end

	-- The rank each member held at the moment the macro was written. Settle
	-- compares against THIS rather than against whatever the policy pass saw,
	-- because minutes can pass between planning and pressing and an officer
	-- may have moved somebody by hand in between -- which would otherwise read
	-- as the macro having worked.
	for i = 1, #packed do
		packed[i].rankAtLoad = packed[i].rankIndex
	end

	run.loaded = packed
	return true, #packed, left
end

--- The batch currently sitting in the macro, or nil.
function Macro.Loaded(action)
	local run = runs[action]
	return run and run.loaded or nil
end

function Macro.Run(action)
	return runs[action]
end

--- The kick exceptions changed: a loaded kick macro holding one of them is written again without them (the rest of
--- the batch stays loaded; an emptied run ends and its macro is emptied). Said in chat, once per person. In combat
--- nothing can be written: it waits for the end of combat, and says so. Returns the names taken out.
function Macro.RecheckKick()
	local run = runs.kick
	if not (run and run.loaded) then return {} end
	local held, inBatch = {}, {}
	for _, record in ipairs(run.loaded) do
		inBatch[record] = true
		if Excepted(record) then held[#held + 1] = record.name end
	end
	if #held == 0 then return held end
	if GK.API.InCombatLockdown() then
		if not recheckWaiting then
			recheckWaiting = true
			recheckTold = {}
			ListenForRegen()
		end
		for _, name in ipairs(held) do
			if not recheckTold[name] then
				recheckTold[name] = true
				GK.Print(format(L["ROSTER_MACRO_EXCEPTED_COMBAT"], name))
			end
		end
		return {}
	end
	recheckWaiting = false
	-- those of the batch the macro has removed already are counted here: the new batch leaves them out
	local settled = 0
	for i = #run.pending, 1, -1 do
		local record = run.pending[i]
		if record.left and inBatch[record] then
			table.remove(run.pending, i)
			settled = settled + 1
			Confirmed("kick", record)
		end
	end
	run.done = run.done + settled
	AskEventLog("kick", settled)
	run.loaded = nil
	Macro.LoadNext("kick")
	for _, name in ipairs(held) do GK.Print(format(L["ROSTER_MACRO_EXCEPTED"], name)) end
	if GK.Roster and GK.Roster.InvalidateReadyCounts then GK.Roster.InvalidateReadyCounts() end
	if GK.Bus then GK.Bus.Changed() end
	return held
end

--- Abandons a run and empties its macro. In combat the macro cannot be edited, so it is emptied when combat
--- ends and the cancel says so: it returns true, "waiting" rather than claiming an empty macro it does
--- not have (it used to report success and leave the names in the macro).
function Macro.Cancel(action)
	if not runs[action] then return false, L["ROSTER_NO_RUN"] end
	runs[action] = nil
	if Macro.Clear(action) then return true end
	cancelWaiting[action] = true
	ListenForRegen()
	GK.Print(format(L["ROSTER_MACRO_CANCEL_WAITS"], action))
	return true, "waiting"
end

-- ---------------------------------------------------------------------------
-- The login check (suite plan 1.3.5)
-- ---------------------------------------------------------------------------
-- A run lives in this session only. After a first login or a /reload the macro can still hold the last
-- batch's rank lines, and nothing remembers whose they were: pressed, they would act on a roster that is
-- days old. So the first world entry of a session empties a GKeeper rank macro whose lines are ALL rank
-- commands. Never on a zone change (the world entry's two flags are both false then), never a macro with
-- anything else in it, and no marker line is written into a macro to recognise it by (a marker would be
-- sent to chat on every press and eat the 255 bytes). In combat the macro API is closed, so it waits for
-- the end of combat. It runs from Core/Init.lua whether the core went inert or not, so it binds the four
-- calls it needs itself when the core's init never ran.

local ORDER = { "promote", "demote", "kick" }

local NEEDED = {
	{ "InCombatLockdown", { "InCombatLockdown" }, function() return false end },
	{ "GetMacroIndexByName", { "GetMacroIndexByName" }, function() return 0 end },
	{ "GetMacroBody", { "GetMacroBody" } },
	{ "EditMacro", { "EditMacro" } },
}

local function BindNeeded()
	for i = 1, #NEEDED do
		local b = NEEDED[i]
		if GK.API[b[1]] == nil then GK.BindAPI(b[1], b[2], b[3]) end
	end
end

--- Every spelling of the three rank commands this client has, lower case: the localised ones the client
--- registers (all of a command's aliases) and the English fallback.
local function RankWords()
	local words = {}
	for _, action in ipairs(ORDER) do
		local spec = SPEC[action]
		words[spec.fallback:lower()] = true
		for n = 1, 8 do
			local text = GK.GlobalString("SLASH_" .. spec.command .. n)
			if text and text:sub(1, 1) == "/" then words[text:lower()] = true end
		end
	end
	return words
end

--- Whether a macro body is rank commands and nothing else (blank lines aside). An empty body is not.
function Macro.IsRankBody(body)
	if type(body) ~= "string" then return false end
	local words = RankWords()
	local seen = false
	for line in (body .. "\n"):gmatch("(.-)\r?\n") do
		local trimmed = line:match("^%s*(.-)%s*$")
		if trimmed ~= "" then
			if not words[trimmed:match("^(%S+)"):lower()] then return false end
			seen = true
		end
	end
	return seen
end

--- Empties each GKeeper rank macro that holds only rank commands and no loaded batch of this session.
--- Returns how many were emptied, or nil when it is combat and nothing could be touched.
function Macro.EmptyLeftovers()
	BindNeeded()
	if GK.API.InCombatLockdown() then return nil end
	local emptied = 0
	for _, action in ipairs(ORDER) do
		local spec = SPEC[action]
		local run = runs[action]
		local index = GK.API.GetMacroIndexByName(spec.macroName) or 0
		if index > 0 and not (run and run.loaded) and Macro.IsRankBody(GK.API.GetMacroBody(index)) then
			GK.API.EditMacro(index, spec.macroName, ICON, "")
			emptied = emptied + 1
			GK.Print(format(L["ROSTER_MACRO_LOGIN_EMPTIED"], spec.macroName))
		end
	end
	return emptied
end

local loginWaiting = false
local regenListening = false

local function OnRegenEnabled()
	-- still locked (the event can arrive a moment before the lockdown lifts): keep waiting
	if loginWaiting and Macro.EmptyLeftovers() ~= nil then
		loginWaiting = false
	end
	-- a kick exception that arrived in combat while its name was loaded (2026-12-08)
	if recheckWaiting and not GK.API.InCombatLockdown() then
		recheckWaiting = false
		Macro.RecheckKick()
	end
	-- a cancelled run's macro (plan 1.3.6); one a newer batch has been loaded into since is no longer ours
	for action in pairs(cancelWaiting) do
		local run = runs[action]
		if run and run.loaded then
			cancelWaiting[action] = nil
		elseif Macro.Clear(action) then
			cancelWaiting[action] = nil
			GK.Print(format(L["ROSTER_MACRO_CANCEL_EMPTIED"], action))
		end
	end
end

function ListenForRegen()
	if regenListening then return end
	regenListening = true
	GK.On("PLAYER_REGEN_ENABLED", OnRegenEnabled)
end

--- PLAYER_ENTERING_WORLD's two flags: true on a first login and on a /reload, both false on a zone change.
function Macro.LoginCheck(isInitialLogin, isReloadingUi)
	if not (isInitialLogin or isReloadingUi) then return false end
	if Macro.EmptyLeftovers() == nil then
		loginWaiting = true
		ListenForRegen()
	end
	return true
end

--- Appends one confirmed act to a member's record.
---
--- Capped, newest last, because a record that grows without bound is a saved
--- variable that grows without bound. Twenty acts on one member is a decade of
--- ladder, and the guild event log is the archive beyond that.
local HISTORY_CAP = 20
function Macro.NoteHistory(record, action, cause, at)
	record.history = record.history or {}
	local history = record.history
	history[#history + 1] = { at = at or GK.Now(), action = action, cause = cause }
	while #history > HISTORY_CAP do table.remove(history, 1) end
	record.lastAction = history[#history]
end

--- Reconciles a loaded batch against what the roster now says.
---
--- THIS IS THE ONLY PLACE AN ACTION IS EVER REPORTED AS HAVING HAPPENED, and
--- the evidence is the roster rather than the keypress. `Changed` is asked, per
--- member, whether the thing the macro was supposed to do is visible now.
---
--- A member the roster says is unchanged is counted as REFUSED and put back at
--- the front of the queue exactly once -- not retried forever. A server that
--- refused an action once will refuse it again, and a macro that reloads the
--- same failing name is a key the operator presses until they give up.
function Macro.Settle(action, Changed)
	local run = runs[action]
	if not run or not run.loaded then return 0, 0 end

	local batch = run.loaded
	local settled, refused = 0, 0
	local retry = {}

	for i = 1, #batch do
		local record = batch[i]
		if Changed(record) then
			settled = settled + 1
			Confirmed(action, record)
		else
			refused = refused + 1
			if not record.retried then
				record.retried = true
				retry[#retry + 1] = record
			end
		end
	end

	-- Everything still pending, minus what settled, with the refusals first so
	-- a single stubborn name does not sit behind forty that will succeed.
	local remaining = {}
	for i = 1, #retry do remaining[#remaining + 1] = retry[i] end
	for i = 1, #run.pending do
		local record = run.pending[i]
		local wasInBatch = false
		for j = 1, #batch do
			if batch[j] == record then wasInBatch = true break end
		end
		if not wasInBatch then remaining[#remaining + 1] = record end
	end

	run.pending = remaining
	run.loaded = nil
	run.done = run.done + settled
	run.refused = run.refused + refused
	AskEventLog(action, settled)

	return settled, refused
end

-- ---------------------------------------------------------------------------
-- Lifecycle
-- ---------------------------------------------------------------------------

--- Deletes macros left under the pre-rename names. Returns how many went.
---
--- Skipped in combat, where the macro API is closed; the next enable tries
--- again. Said in chat once per deletion, because a macro vanishing off a bar
--- with no explanation reads as the client misbehaving.
function Macro.RetireOldNames()
	if GK.API.InCombatLockdown() then return 0 end
	local gone = 0
	for i = 1, #RETIRED_NAMES do
		local old = RETIRED_NAMES[i]
		local index = GK.API.GetMacroIndexByName(old) or 0
		if index > 0 then
			GK.API.DeleteMacro(index)
			gone = gone + 1
			GK.Print(format(L["ROSTER_MACRO_RETIRED"], old))
		end
	end
	return gone
end

function Macro:OnEnable()
	Macro.RetireOldNames()
	if not Macro.exceptionsHandler and GK.Bus then
		Macro.exceptionsHandler = function() Macro.RecheckKick() end
		GK.Bus.Subscribe("exceptions", Macro.exceptionsHandler)
	end
end
