select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/RulesFrame.lua" -- stamp
-- RulesFrame.lua
-- Layer: UI. Writing the promotion, demotion and kick rules.
--
-- A page of the options panel, beside Templates and Bands, because writing
-- policy is between-session work (REQUIREMENTS §12; USE-CASES.md §6). Its
-- shape is Templates': a list above, one editor below. The editor is a FORM
-- -- an action picker, a name, a box per source rank, a target picker, the
-- four clocks with their units, levels, reputation and the note fields --
-- and not a text box. The operator asked for that in so many words: "I dont
-- want a type a rule user experience". Roster/RuleGrammar.lua still exists
-- underneath for the slash command and for export; nothing on this page
-- shows it. What the form edits is a plain rule table, the same one
-- Rules.Add validates, so the page and the command cannot disagree.
--
-- THE LIST IS THE LADDER. Ranks top to bottom, each rule under the rung it
-- draws from, a rung with nothing touching it saying so. That answers the
-- question an officer actually has -- "what happens to somebody at rank X" --
-- which a list of rules sorted by action cannot (USE-CASES.md UC-A3).
--
-- SAVE IS EXPLICIT, unlike every other editor in this panel, and deliberately.
-- Those write through on each keystroke because a half-typed whisper is still
-- a whisper. A half-filled rule is not a rule -- most edits leave it invalid
-- -- and Rules.Add disarms the action's macro, so writing through would
-- empty a loaded macro on every change. The status line under the form does
-- the live part: every field change re-checks the draft and says what it
-- would do, before anything is committed (UC-C5).
--
-- A RULE IS CREATED ON ITS RUNG. There is no "New" button: each rank row
-- carries a +, and pressing it puts an UNSAVED rule under that rung, in the
-- ladder, selected, with that rank as its source. The operator asked for
-- this after the first form: a New button that reset the form in place said
-- nothing about what was being edited or where the rule would go. Nothing
-- selected means no form; unsaved edits refuse to be walked away from
-- silently -- switching rows while dirty is refused with a sentence.
--
-- A TOGGLE IS LABELLED BY ITS STATE. The checkbox on a rule row is ticked
-- when the rule is on. There is no select-all whose caption is the action it
-- would take (Guides/AddonEcosystem.md §2a.1).

local _, GK = ...
local L = GK.L

local UI = GK.NewModule("RulesFrame", "roster")

-- THE LADDER FILLS THE PAGE (core 3.2.1, the guild lead, 2026-12-08: "this waste of space is silly"). It
-- was six fixed rows with the bottom half of the page empty, each rule's condition cut at "...", and a whole
-- row per rank nothing touches. Now the list runs from under the permissions line down to the help text and
-- buttons at the page's foot, like the Watch List's and the Templates' lists; it scrolls only when the
-- ladder does not fit. A rule's condition has the row's full width beside its name and wraps onto more
-- lines rather than being cut, and a rank nothing touches is a short row with its note small and grey
-- beside the rank's name.
local ROW_HEIGHT = 22        -- a rank, or a rule whose condition is one line
local QUIET_HEIGHT = 18      -- a rank nothing touches
local LINE_PAD = 6          -- above and below a rule's wrapped condition
local MIN_ROWS = 3           -- the list is never shorter than this many rows, editor open or not
local VISIBLE_ROWS = 6       -- the list's height when the page has not been given one (a headless build)
local STATUS_LINES = 3       -- the help text's lines at the foot, beside the buttons
local WIDTH = 620
local FIELD_HEIGHT = 26

local COLOUR_RANK   = { 1.0, 0.82, 0.0 }
local COLOUR_RULE   = { 0.9, 0.9, 0.9 }
local COLOUR_OFF    = { 0.5, 0.5, 0.5 }
local COLOUR_QUIET  = { 0.55, 0.55, 0.55 }
local COLOUR_BAD    = { 1.0, 0.4, 0.4 }
local COLOUR_GOOD   = { 0.6, 0.85, 1.0 }
local COLOUR_CAN    = "|cff40ff40"
local COLOUR_CANNOT = "|cff808080"

local frame, rows, slider, status, perms, form, moreBody, list, deleteButton, defaultsButton, ladderButton
local repairButton, keepButton   -- the offer to repair the rules' ranks (Roster/RankOrder.lua)
local compactFormHeight, fullFormHeight = 0, 0
local listTop = 0           -- how far below the page's top the list starts
local heights = {}          -- each rendered row's height, from its last paint
local offset = 0
local selectedId = nil      -- a saved rule's id, or DRAFT_ID for the unsaved one
local dirty = false         -- the form differs from what is saved
local moreOpen = false      -- whether the secondary conditions fold is open
local rendered = {}

-- The one unsaved rule. Lives in the ladder as a row until saved or
-- cancelled; there is never more than one.
local DRAFT_ID = "draft"
local pending = nil         -- the unsaved rule's table, or nil

-- THE DRAFT is a rule table, edited in place by the form and read by Save.
-- Every widget writes through UI.Set, which is also what the suite calls, so
-- a test drives the same path a click does.
local draft = {}
local fields = {}   -- widgets by field name, for painting the draft back

local ACTIONS = { "kick", "promote", "demote" }
local UNITS = { "day", "week", "month", "year" }
local CLOCKS = { "atRankFor", "inGuildFor", "inactiveFor", "activeWithin" }
local CLOCK_LABELS = { atRankFor = "RULES_F_AT_RANK", inGuildFor = "RULES_F_IN_GUILD",
	inactiveFor = "RULES_F_INACTIVE", activeWithin = "RULES_F_ACTIVE" }
local MAX_RANK_BOXES = 10

-- The conditions that say nothing until they hold a value, in the form's order, with the label each has there.
local NEEDS_VALUE = {}
for i, clock in ipairs(CLOCKS) do NEEDS_VALUE[i] = { field = clock, label = CLOCK_LABELS[clock] } end
for _, need in ipairs({ { field = "rep", label = "RULES_F_REP" }, { field = "requireText", label = "RULES_F_NOTE" },
	{ field = "ignoreText", label = "RULES_F_SKIPNOTE" }, { field = "addonsFor", label = "RULES_F_ADDONS" } }) do
	NEEDS_VALUE[#NEEDS_VALUE + 1] = need
end

-- ---------------------------------------------------------------------------
-- What the page shows -- pure, so the suite can read it
-- ---------------------------------------------------------------------------

--- The ladder as rows: a header per rank, the rules under each rank they draw
--- from, and a quiet marker for a rank nothing touches. A rule with no source
--- ranks applies everywhere and is listed once under "any rank".
function UI.Rows(guildKey)
	local rules = GK.Rules.All(guildKey)
	if not rules then return {}, L["ROSTER_NO_GUILD"] end

	local count = GK.API.GuildControlGetNumRanks() or 0
	local rankCounts = GK.Census and GK.Census.RankCounts and GK.Census.RankCounts(guildKey) or {}
	local out = {}

	-- The guild's ranks changed before the rules knew their names (Roster/RankOrder.lua): what each rule was written
	-- for, what it would do now, and nothing else until he has said which is right.
	local offer = GK.RankOrder.Offer(guildKey)
	if offer then
		out[1] = { kind = "notice", text = L[offer.sure and "RANKS_OFFER" or "RANKS_OFFER_UNSURE"] }
		for _, line in ipairs(offer.lines) do
			out[#out + 1] = { kind = "notice", text = format(L[line.was and "RANKS_LINE" or "RANKS_LINE_UNSURE"],
				line.name, line.was or line.now, line.now) }
		end
		return out
	end

	local function RuleRow(rule)
		out[#out + 1] = {
			kind = "rule", id = rule.id, rule = rule,
			text = rule.name,
			detail = GK.Rules.Describe(rule),
			enabled = rule.enabled ~= false,
			unsaved = rule.id == DRAFT_ID or nil,
		}
	end

	-- The unsaved rule sits in the ladder like a saved one, under the rungs
	-- it names -- so a + press is visibly a rule where it will live.
	local function PendingRow(index)
		if not pending then return end
		local ranks = pending.ranks
		local here = index and (ranks and ranks[index])
			or (not index and not (ranks and next(ranks)))
		if here then
			RuleRow(pending)
			return true
		end
	end

	-- Held for a rank that is gone: first, because each waits for him.
	local gone = false
	for i = 1, #rules do
		if rules[i].lost then
			if not gone then out[#out + 1] = { kind = "notice", text = L["RANKS_HELD_HEADER"] } end
			gone = true
			RuleRow(rules[i])
		end
	end

	-- Ranks first, top to bottom. Index 0 is the guild master, and nothing is
	-- ever proposed against it, so it is not a rung. A rung nothing touches
	-- says so on its own line rather than taking a second one.
	for index = 1, count - 1 do
		local header = { kind = "rank", index = index, addFor = index,
		                 text = GK.Rules.RankName(index),
		                 memberCount = rankCounts[index] or 0 }
		out[#out + 1] = header
		local touched = false
		for i = 1, #rules do
			local rule = rules[i]
			if rule.ranks and rule.ranks[index] then
				RuleRow(rule)
				touched = true
			end
		end
		if PendingRow(index) then touched = true end
		if not touched then
			header.quiet = true
			header.detail = L["RULES_QUIET"]
		end
	end

	-- Then the rules that name no rank, under a header that is always there
	-- so a rank-less rule has a + to be born from.
	local header = { kind = "rank", addFor = false, text = L["RULES_ANY_RANK"] }
	out[#out + 1] = header
	local touched = false
	for i = 1, #rules do
		local rule = rules[i]
		if not rule.ranks or not next(rule.ranks) then
			RuleRow(rule)
			touched = true
		end
	end
	if PendingRow(nil) then touched = true end
	if not touched then
		header.quiet = true
		header.detail = L["RULES_QUIET"]
	end

	return out
end

--- Whether a number of days, weeks or months is filled in.
local function Positive(span) return span ~= nil and type(span.value) == "number" and span.value > 0 end

--- The draft's level range, or nil for all levels.
local function DraftLevels()
	if draft.levelsMode == "max" then
		local cap = GK.MaxLevel()
		return { min = cap, max = cap }
	elseif draft.levelsMode == "range" and draft.levels then
		return { min = draft.levels.min or 1, max = draft.levels.max or GK.MaxLevel() }
	end
end

--- The draft's note conditions, written into `rule`. One box, officer notes, covers both.
local function DraftNotes(rule, use)
	local officer = draft.officer or nil
	if use.requireText then
		if draft.emptyOnly then
			rule.requireText = { text = "-", emptyOnly = true, officer = officer }
		elseif draft.requireText and draft.requireText ~= "" then
			rule.requireText = { text = draft.requireText, officer = officer }
		end
	end
	if use.ignoreText and draft.ignoreText and draft.ignoreText ~= "" then
		rule.ignoreText = { text = draft.ignoreText, officer = officer }
	end
end

--- The Discord, the website and the guild addons (2.6.0), written into `rule`.
local function DraftOutside(rule, use)
	if use.inDiscord then rule.inDiscord = true end
	if use.claimed then rule.claimed = true end
	if use.website then rule.website = { live = draft.websiteLive or false } end
	if use.addonsFor and Positive(draft.addonsFor) then
		rule.addonsFor = { value = draft.addonsFor.value, unit = "day", live = draft.addonsLive or false }
	end
end

--- The unsaved rule's row in the ladder follows the form: name, ranks and description move as they are edited,
--- before anything is saved.
local function FollowPending(rule)
	if not (pending and selectedId == DRAFT_ID) then return end
	for key in pairs(pending) do if key ~= "id" then pending[key] = nil end end
	for key, value in pairs(rule) do pending[key] = value end
	pending.id = DRAFT_ID
end

--- A clean copy of the draft: only the criteria that are switched ON, and
--- nothing empty.
---
--- PRESENCE IS A CHECKBOX. A clock, a level range, a reputation test and a
--- note test each carry an `on` bit separate from their values, so a
--- criterion can keep its numbers while it is off and the form can show that
--- it exists (Guides/AddonEcosystem.md §2a.1, read from GRM's own dialog).
--- Ranks and levels are radio choices with "all" named, not the silent
--- meaning of nothing ticked.
function UI.Draft()
	local use = draft.use or {}
	local rule = { action = draft.action, name = draft.name, toRank = draft.toRank,
	               enabled = draft.enabled, levels = DraftLevels() }
	if draft.ranksMode == "selected" and draft.ranks and next(draft.ranks) then
		rule.ranks = {}
		for index in pairs(draft.ranks) do rule.ranks[index] = true end
	end
	for _, clock in ipairs(CLOCKS) do
		local span = draft[clock]
		if use[clock] and Positive(span) then
			rule[clock] = { value = span.value, unit = span.unit or "day" }
		end
	end
	if use.rep and draft.rep and draft.rep.standing then
		rule.rep = { op = draft.rep.op or ">=", standing = draft.rep.standing }
	end
	DraftNotes(rule, use)
	DraftOutside(rule, use)
	if rule.action == "kick" then rule.toRank = nil end
	FollowPending(rule)
	return rule
end

--- A condition that is ticked and empty, as the sentence that says so; nil when there is none. UI.Draft leaves such a
--- condition out, and a rule without it reaches more people than the form reads: "only these ranks" with no rank
--- ticked would be every rank. So the draft is refused until it is filled in or unticked.
function UI.Unfilled()
	local use = draft.use or {}
	if draft.ranksMode == "selected" and not next(draft.ranks or {}) then
		return format(L["RULES_NO_RANK"], L["RULES_SELECTED_RANKS"])
	end
	local filled = {
		rep = draft.rep ~= nil and draft.rep.standing ~= nil,
		requireText = draft.emptyOnly or (draft.requireText or "") ~= "",
		ignoreText = (draft.ignoreText or "") ~= "",
		addonsFor = Positive(draft.addonsFor),
	}
	for _, clock in ipairs(CLOCKS) do filled[clock] = Positive(draft[clock]) end
	for _, need in ipairs(NEEDS_VALUE) do
		if use[need.field] and not filled[need.field] then return format(L["RULES_NO_VALUE"], L[need.label]) end
	end
	return nil
end

--- The commonest reason among a trial's held members, as " (N: reason)", or nil when none are held.
function UI.HeldWhy(held)
	if type(held) ~= "table" or #held == 0 then return nil end
	local counts, best, bestN = {}, nil, 0
	for _, e in ipairs(held) do
		local r = tostring(e.reason or "?")
		counts[r] = (counts[r] or 0) + 1
		if counts[r] > bestN then best, bestN = r, counts[r] end
	end
	return format(L["RULES_STATUS_HELD_WHY"], bestN, best)
end

--- The line under the form for the draft: what is wrong with it, or what it
--- would do. Also whether it may be saved.
---
--- `selected` is the id being edited, so a conflict with itself is not
--- reported. Returns { ok = bool, text = ..., rule = the clean rule }.
function UI.Status(rule, selected, guildKey)
	if not rule or not rule.action then
		return { ok = false, text = L["RULES_HINT"] }
	end
	local valid, reason = GK.Rules.Check(rule)
	if not valid then return { ok = false, text = tostring(reason) } end

	local trial = GK.Policy.Trial(rule, guildKey)
	local line = format(L["RULES_STATUS_OK"], GK.Rules.Describe(rule),
		trial and #trial.proposed or 0, trial and #trial.held or 0)
	-- why they are held, the commonest reason with its count, so "hold 730" is never a bare number
	local why = trial and UI.HeldWhy(trial.held)
	if why then line = line .. why end

	-- Conflicts with what is already saved, before saving (UC-A5).
	for _, other in ipairs(GK.Rules.All(guildKey) or {}) do
		if other.id ~= selected and other.enabled ~= false
			and GK.Rules.Overlap(rule, other) then
			line = line .. format(L["RULES_STATUS_CONFLICT"], other.name)
		end
	end
	return { ok = true, text = line, rule = rule }
end

--- A parsed line as an edit: every criterion the line names, and a clear for
--- every one it does not, so saving a shorter sentence removes what was cut.
local FIELDS = { "action", "name", "ranks", "toRank", "atRankFor", "inGuildFor", "inactiveFor",
                 "activeWithin", "levels", "rep", "requireText", "ignoreText",
                 "inDiscord", "claimed", "website", "addonsFor", "enabled" }
function UI.Changes(rule)
	local changes = {}
	for _, field in ipairs(FIELDS) do
		if rule[field] ~= nil then changes[field] = rule[field]
		elseif field ~= "enabled" then changes[field] = GK.Rules.CLEAR end
	end
	return changes
end

--- Which of the three actions the operator's rank may take, as one coloured
--- line. Standing state, not a query (USE-CASES.md UC-F1).
function UI.PermissionLine()
	local parts = {}
	local can = {
		promote = GK.API.CanGuildPromote(),
		demote = GK.API.CanGuildDemote(),
		kick = GK.API.CanGuildRemove(),
	}
	for _, action in ipairs(ACTIONS) do
		parts[#parts + 1] = (can[action] and COLOUR_CAN or COLOUR_CANNOT)
			.. L["ACTION_" .. action:upper()] .. "|r"
	end
	return format(L["RULES_PERM_LINE"], table.concat(parts, "  "))
end

-- ---------------------------------------------------------------------------
-- The draft & 2.0 controls
-- ---------------------------------------------------------------------------

local Refresh, PaintForm, SetStatus, FitButtonWidth   -- forward

--- Whether a roster action's master switch (`roster.<action>Enabled`) is on.
function UI.ActionEnabled(action)
	if not action then return false end
	return GK.Config.Get("roster." .. action .. "Enabled") and true or false
end

--- Flips a roster action's master switch from the Rules page top bar.
function UI.SetActionEnabled(action, on)
	if not action then return false end
	local ok, reason = GK.Config.Set("roster." .. action .. "Enabled", on and true or false)
	if Refresh then Refresh() end
	GK.Bus.Changed()
	return ok, reason
end

--- Installs the starter three-rule ladder when the guild has no rules yet.
function UI.InstallDefaults()
	local made, why = GK.Rules.Defaults()
	if not made then
		if SetStatus then SetStatus({ ok = false, text = tostring(why) }) end
		return false, why
	end
	if Refresh then Refresh() end
	GK.Bus.Changed()
	return true, made
end

--- The Forever ladder (2.6.0): installs it, or undoes it when installed.
function UI.ToggleLadder()
	local ok, why
	if GK.Rules.Ladder() then
		ok, why = GK.Rules.UndoLadder()
	else
		ok, why = GK.Rules.InstallLadder()
	end
	if not ok then
		if SetStatus then SetStatus({ ok = false, text = tostring(why) }) end
		return false, why
	end
	if Refresh then Refresh() end
	GK.Bus.Changed()
	return true
end

--- Answers the offer to repair the rules' ranks: `fix` writes them again for the ranks they were written for, or, where
--- those are not known, holds each until its ranks are chosen; else they stay as they are.
function UI.AnswerRanks(fix)
	local offer = GK.RankOrder.Offer()
	local ok, why
	if fix then ok, why = GK.RankOrder.Repair() else ok, why = GK.RankOrder.Keep() end
	if ok == false then
		if SetStatus then SetStatus({ ok = false, text = tostring(why) }) end
		return false, why
	end
	if fix and offer and not offer.sure then GK.Print(L["RANKS_HELD_ALL"])
	elseif fix then GK.Print(L["RANKS_REPAIRED"], ok) end
	if Refresh then Refresh() end
	GK.Bus.Changed()
	return true
end

-- The pushes that carry the rules (Roster/RosterSetup.lua, Core/SyncCatalog.lua RoleFeature).
UI.RULE_SETUPS = { "gk.setup.roster", "gk.setup.kicker", "gk.setup.promoter" }

--- Where an officer's rules come from, for the line under the ladder (9 Dec 2026: an officer's page read "no rule
--- touches this rank" on every rank and said nothing of the guild master's push). Nil for the guild master, or
--- while the sync is not running. `live` and `takeOn` default to the running sync's.
function UI.SourceLine(live, takeOn)
	live = live or (GK.Sync and GK.Sync.Live and GK.Sync.Live())
	takeOn = takeOn or (GK.Sync and GK.Sync.TakeOn)
	if not (live and takeOn) then return nil end
	local mine = live.MyRank and live.MyRank()
	if mine == nil or mine == 0 then return nil end
	local from = live.state and live.state.appliedFrom
	local _, store = GK.Rules.All()
	if store and store.unlabelled then return format(L["RANKS_UNLABELLED"], store.unlabelled) end
	if store and store.pending then return format(L["RANKS_PENDING"], store.pending) end
	for _, id in ipairs(UI.RULE_SETUPS) do
		if from and from[id] then return format(L["RULES_SOURCE_TAKEN"], tostring(from[id])) end
	end
	for _, id in ipairs(UI.RULE_SETUPS) do
		local held = live.Winner and not takeOn(id) and live.Winner(id)
		if held then return format(L["RULES_SOURCE_HELD"], tostring(held.o)) end
	end
	return L["RULES_SOURCE_NONE"]
end

--- The lines under the ladder when no rule is chosen: the ladder's state
--- and the Discord claims file's.
function UI.LadderLine()
	local ladder = GK.Rules.Ladder()
	local first
	if ladder then
		first = format(L["LADDER_LINE"], date("%Y-%m-%d", ladder.at or 0))
	elseif GK.Rules.LadderFits() then
		first = L["LADDER_OFFERED"]
	end
	-- The claims file's line only where a rule reads it.
	local claims
	for _, rule in ipairs(GK.Rules.All() or {}) do
		if rule.inDiscord or rule.claimed then
			claims = GK.IsActive("lead") and GK.DiscordClaims.Line() or nil   -- the claims are the guild lead's
			break
		end
	end
	if first and claims then return first .. "\n" .. claims end
	return first or claims
end

--- How many secondary conditions (levels, rep, note, skipnote) are active on a rule or draft.
function UI.MoreCount(d)
	d = d or UI.Draft()
	if not d then return 0 end
	local n = 0
	if d.levels then n = n + 1 end
	if d.rep then n = n + 1 end
	if d.requireText then n = n + 1 end
	if d.ignoreText then n = n + 1 end
	if d.inDiscord then n = n + 1 end
	if d.claimed then n = n + 1 end
	if d.website then n = n + 1 end
	if d.addonsFor then n = n + 1 end
	return n
end

-- Test-only, and known to reach-audit as such.
function UI.IsMoreOpen() return moreOpen end

function UI.ToggleMore()
	moreOpen = not moreOpen
	if PaintForm then PaintForm() end
	UI.Layout()
	return moreOpen
end

--- The help text's height at the text size in use now, and the foot of the page: that and its gaps.
local function StatusHeight() return GK.Style.LinesHeight(STATUS_LINES, "WARN", 48) end
local function FooterHeight() return StatusHeight() + 12 end

SetStatus = function(result)
	if not status then return end
	status:SetText(result.text or "")
	status:SetTextColor(unpack(result.ok and COLOUR_GOOD or COLOUR_BAD))
end

--- UI.Status for the form as it stands, a ticked and empty condition first.
local function DraftStatus()
	local rule = UI.Draft()
	local unfilled = UI.Unfilled()
	if unfilled then return { ok = false, text = unfilled } end
	return UI.Status(rule, selectedId)
end

local function SyncStatus()
	if not selectedId then
		-- Only on a page being looked at: built at login, the guild's ranks
		-- are not known yet, and asking for them then only warns.
		local extra = frame and frame:IsVisible() and UI.LadderLine() or nil
		local source = frame and frame:IsVisible() and UI.SourceLine() or nil
		SetStatus({ ok = extra ~= nil, text = L["RULES_CHOOSE"] .. (source and ("\n" .. source) or "")
			.. (extra and ("\n" .. extra) or "") })
		return
	end
	local result = DraftStatus()
	if dirty and result.ok then result.text = format(L["RULES_DIRTY"], result.text) end
	SetStatus(result)
end

--- The rank names the form shows, from the client's list. Names only: the
--- index is the addon's business and stays out of the operator's sight.
local function RankName(index)
	return GK.API.GuildControlGetRankName(index + 1) or tostring(index)
end

--- A name for a rule nobody has named yet -- "Promote rule 3" -- so the form
--- never refuses on the one field that carries no policy. Replaced the
--- moment the operator types their own.
local function DefaultName(action)
	local _, store = GK.Rules.All()
	local label = L["ACTION_" .. (action or "promote"):upper()]:gsub("^%l", string.upper)
	return format(L["RULES_DEFAULT_NAME"], label, store and store.nextId or 1)
end

-- One writer for each field that is more than a plain value; UI.Set calls it. A number typed switches its
-- criterion on; a unit picked, or a box emptied, leaves the tick as it was: the box is the operator's.
local WRITE = {}

function WRITE.use(value)
	draft.use[value.field] = value.on and true or false
end

function WRITE.action(value)
	local wasAuto = draft.autoName and draft.name == DefaultName(draft.action)
	draft.action = value
	if wasAuto then draft.name = DefaultName(value) end
end

function WRITE.name(value)
	draft.name = value
	draft.autoName = (value == DefaultName(draft.action))
end

function WRITE.ranks(value)
	draft.ranks = draft.ranks or {}
	draft.ranks[value.index] = value.on and true or nil
	if value.on then draft.ranksMode = "selected" end
end

function WRITE.levels(value)
	draft.levels = draft.levels or {}
	if value.min ~= nil then draft.levels.min = value.min or nil end
	if value.max ~= nil then draft.levels.max = value.max or nil end
	-- A number typed chooses the range; a box emptied chooses nothing.
	if value.min or value.max then draft.levelsMode = "range" end
end

function WRITE.rep(value)
	draft.rep = draft.rep or {}
	if value.op then draft.rep.op = value.op end
	if value.standing ~= nil then draft.rep.standing = value.standing or nil end
	draft.use.rep = true
end

local function WriteClock(value, field)
	draft[field] = draft[field] or { unit = "day" }
	if value.value ~= nil then draft[field].value = value.value or nil end
	if value.unit then draft[field].unit = value.unit end
	if value.value then draft.use[field] = true end
end
for _, clock in ipairs(CLOCKS) do WRITE[clock] = WriteClock end

function WRITE.addonsFor(value)
	draft.addonsFor = draft.addonsFor or {}
	if value.value ~= nil then draft.addonsFor.value = value.value or nil end
	if value.value then draft.use.addonsFor = true end
end

local function WriteNote(value, field)
	draft[field] = value
	if value and value ~= "" then draft.use[field == "emptyOnly" and "requireText" or field] = true end
end
WRITE.requireText, WRITE.ignoreText, WRITE.emptyOnly = WriteNote, WriteNote, WriteNote

--- The one write path into the draft. `field` names a rule field or a form
--- choice; `value` is what the widget holds. For `ranks`, `value` is
--- `{ index = index, on = bool }`; for a clock, `{ value = n }` or
--- `{ unit = "week" }` merge into the span; for `use`, `{ field = name, on = bool }`
--- switches a criterion on or off without touching its values.
function UI.Set(field, value)
	draft.use = draft.use or {}
	local write = WRITE[field]
	if write then write(value, field) else draft[field] = value end
	dirty = true
	PaintForm()
	SyncStatus()
end

-- The rule the form was filled from. Every write puts a new table in the list (Rules.Update, a push from the sync).
local loadedRule = nil

--- A saved rule that changed elsewhere while its form is open and untouched: the form follows it. It used to keep
--- the old values, and Save wrote them back over the change. Edits in progress are never replaced.
--- And when the guild's ranks changed under an open form, its ranks are numbers of the order before: the form is filled
--- again, edits or not, and says so. Returns true then.
local function FollowSaved()
	local live = selectedId and GK.RankOrder.Live()
	if live and not GK.RankOrder.Same(draft.order, live) then
		dirty, pending = false, nil
		local saved = selectedId ~= DRAFT_ID and GK.Rules.Get(selectedId) or nil
		if saved then UI.LoadForm(saved) else UI.Clear() end
		SetStatus({ ok = false, text = L["RANKS_FORM_AGAIN"] })
		return true
	end
	if dirty or not loadedRule or not selectedId or selectedId == DRAFT_ID then return end
	local saved = GK.Rules.Get(selectedId)
	if saved == loadedRule then return end
	if saved then UI.LoadForm(saved) else UI.Clear() end
end

--- Loads a saved rule into the draft, and the draft into the widgets.
function UI.LoadForm(rule)
	loadedRule = rule
	-- a held rule shows the ranks the guild still has; the others are for him to pick
	local ranks, toRank = GK.RankOrder.FormRanks(rule)
	draft = { action = rule.action or "promote", name = rule.name, toRank = toRank,
	          enabled = rule.enabled ~= false, ranks = {}, use = {},
	          ranksMode = "all", levelsMode = "all", order = GK.RankOrder.Live() }
	if not draft.name then
		draft.name = DefaultName(draft.action)
		draft.autoName = true
	end
	for index in pairs(ranks or {}) do draft.ranks[index] = true end
	if next(draft.ranks) or (rule.lost and rule.lost.from) then draft.ranksMode = "selected" end
	for _, clock in ipairs(CLOCKS) do
		if rule[clock] then
			draft[clock] = { value = rule[clock].value, unit = rule[clock].unit or "day" }
			draft.use[clock] = true
		end
	end
	if rule.levels then
		local cap = GK.MaxLevel()
		draft.levels = { min = rule.levels.min, max = rule.levels.max }
		draft.levelsMode = (rule.levels.min == cap and rule.levels.max == cap) and "max" or "range"
	end
	if rule.rep then
		draft.rep = { op = rule.rep.op, standing = rule.rep.standing }
		draft.use.rep = true
	end
	if rule.requireText then
		if rule.requireText.emptyOnly then draft.emptyOnly = true
		else draft.requireText = rule.requireText.text end
		draft.officer = rule.requireText.officer or draft.officer
		draft.use.requireText = true
	end
	if rule.ignoreText then
		draft.ignoreText = rule.ignoreText.text
		draft.officer = rule.ignoreText.officer or draft.officer
		draft.use.ignoreText = true
	end
	draft.use.inDiscord = rule.inDiscord and true or nil
	draft.use.claimed = rule.claimed and true or nil
	if rule.website then
		draft.use.website = true
		draft.websiteLive = rule.website.live and true or false
	end
	if rule.addonsFor then
		draft.use.addonsFor = true
		draft.addonsFor = { value = rule.addonsFor.value }
		draft.addonsLive = rule.addonsFor.live and true or false
	end
	moreOpen = (rule.levels or rule.rep or rule.requireText or rule.ignoreText
		or rule.inDiscord or rule.claimed or rule.website or rule.addonsFor) ~= nil
	dirty = false
	PaintForm()
	UI.Layout()
	SyncStatus()
end

--- The current draft's fields. Test-only, and known to reach-audit as such:
--- the page reads `draft` directly.
function UI.DraftFields() return draft end

-- ---------------------------------------------------------------------------
-- Actions
-- ---------------------------------------------------------------------------

--- Whether the operator may leave what they are editing. Unsaved edits are
--- refused, with the sentence in the status line, rather than dropped.
local function MayLeave()
	if not dirty then return true end
	local name = pending and pending.name or (selectedId and GK.Rules.Get(selectedId) or {}).name
	SetStatus({ ok = false, text = format(L["RULES_FINISH_FIRST"], name or "?") })
	return false
end

--- Nothing selected: the form goes away and the ladder says what to do.
function UI.Clear()
	selectedId = nil
	pending = nil
	dirty = false
	moreOpen = false
	if form then form:Hide() end
	UI.Layout()
	SyncStatus()
	Refresh()
end

--- Starts an unsaved rule under a rung: `index` is its source rank, or
--- false for a rule that names no rank. Its target is the rank above, when
--- there is one. Refused while something else is unsaved.
function UI.AddFor(index)
	if pending and selectedId == DRAFT_ID then
		-- The one unsaved rule is already open; go back to it rather than
		-- start a second.
		return MayLeave() and UI.Select(DRAFT_ID)
	end
	if not MayLeave() then return false end
	pending = { id = DRAFT_ID, action = "promote", ranks = {}, enabled = true }
	if index then
		pending.ranks[index] = true
		if index > 1 then pending.toRank = index - 1 end
	end
	selectedId = DRAFT_ID
	UI.LoadForm(pending)
	pending.name = draft.name
	if form then form:Show() end
	UI.Layout()
	Refresh()
	return true
end

--- Saves the form: an update when a saved rule is selected, an add when
--- the unsaved one is. Refuses with the status line rather than a chat
--- warning, because the reason belongs next to the fields it is about.
function UI.Save()
	if not selectedId then SyncStatus() return false end
	if FollowSaved() then return false end
	local rule = UI.Draft()
	local result = DraftStatus()
	if not result.ok then SetStatus(result) return false end

	local saved, why
	if selectedId == DRAFT_ID then
		rule.id = nil
		saved, why = GK.Rules.Add(rule)
	else
		saved, why = GK.Rules.Update(selectedId, UI.Changes(rule))
	end
	if not saved then
		SetStatus({ ok = false, text = tostring(why) })
		return false
	end
	pending = nil
	selectedId = saved.id
	dirty = false
	UI.LoadForm(saved)
	SetStatus({ ok = true, text = format(L["RULES_SAVED"], saved.name) })
	Refresh()
	GK.Bus.Changed()
	return true
end

function UI.Delete()
	if not selectedId or selectedId == DRAFT_ID then
		SetStatus({ ok = false, text = L["RULES_NOTHING_SELECTED"] })
		return false
	end
	local ok, why = GK.Rules.Remove(selectedId)
	if not ok then SetStatus({ ok = false, text = tostring(why) }) return false end
	UI.Clear()
	return true
end

--- Discards the edits: a saved rule comes back as saved; the unsaved one
--- leaves the ladder.
function UI.Cancel()
	if selectedId == DRAFT_ID or not selectedId then
		UI.Clear()
	else
		local saved = GK.Rules.Get(selectedId)
		if saved then UI.LoadForm(saved) else UI.Clear() end
		Refresh()
	end
	return true
end

function UI.Select(id)
	if id == selectedId then return true end
	local rule = id == DRAFT_ID and pending or GK.Rules.Get(id)
	if not rule then return false end
	if not MayLeave() then return false end
	selectedId = id
	UI.LoadForm(rule)
	if form then form:Show() end
	UI.Layout()
	Refresh()
	return true
end

--- Whether the form is showing the unsaved rule. Test-only, and known to
--- reach-audit as such.
function UI.IsDrafting() return selectedId == DRAFT_ID end

--- The selected rule's id. Read by the suite only, and reported so by
--- reach-audit: the page reads `selectedId` directly, and the suite cannot.
function UI.Selected() return selectedId end

-- ---------------------------------------------------------------------------
-- Rows
-- ---------------------------------------------------------------------------

local function CreateRow(parent, index)
	local row = CreateFrame("Button", nil, parent)
	row:SetHeight(ROW_HEIGHT)
	-- Placed where it lands by Position; this is where the first paint finds it.
	row:SetPoint("TOPLEFT", parent, "TOPLEFT", 6, -(4 + (index - 1) * ROW_HEIGHT))
	row:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -24, -(4 + (index - 1) * ROW_HEIGHT))
	row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight")
	row:SetScript("OnClick", function(self)
		if self.ruleId then UI.Select(self.ruleId) end
	end)

	-- The + that starts a rule on this rung.
	row.add = GK.CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
	row.add:SetSize(22, 18)
	row.add:SetPoint("RIGHT", row, "RIGHT", -2, 0)
	row.add:SetText("+")
	row.add:SetScript("OnClick", function(self)
		local owner = self:GetParent()
		if owner.addFor ~= nil then UI.AddFor(owner.addFor) end
	end)

	row.toggle = GK.CreateFrame("CheckButton", nil, row, "UICheckButtonTemplate")
	row.toggle:SetSize(20, 20)
	row.toggle:SetPoint("LEFT", row, "LEFT", 14, 0)
	row.toggle:SetScript("OnClick", function(self)
		local owner = self:GetParent()
		if not owner.ruleId or owner.ruleId == DRAFT_ID then return end
		local ok, reason = GK.Rules.SetEnabled(owner.ruleId, self:GetChecked())
		if not ok then
			self:SetChecked(not self:GetChecked())
			if reason then GK.Warn(reason) end
		elseif owner.ruleId == selectedId then
			draft.enabled = self:GetChecked() and true or false -- else Save in the open form would undo the tick
		end
		Refresh()
		GK.Bus.Changed()
	end)

	row.text = GK.Style.Text(row, "BODY")
	row.text:SetPoint("LEFT", row, "LEFT", 38, 0)
	row.text:SetJustifyH("LEFT")
	row.text:SetWordWrap(false)

	-- A rule's condition: the rest of the row's width, wrapped.
	row.detail = GK.Style.Text(row, "MUTED")
	row.detail:SetJustifyH("LEFT")
	if row.detail.SetJustifyV then row.detail:SetJustifyV("TOP") end
	row.detail:SetWordWrap(true)

	-- A quiet rank's note: small and grey, just after the rank's name.
	-- The small font (HINT's); Paint tints it grey.
	row.note = GK.Style.Text(row, "HINT")
	row.note:SetJustifyH("LEFT")
	row.note:SetWordWrap(false)
	row.note:SetPoint("LEFT", row.text, "RIGHT", 10, 0)

	row:SetScript("OnEnter", function(self)
		if self.ruleId and self.fullDetail and self.fullDetail ~= "" then
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			GameTooltip:AddLine(self.fullDetail, 1, 1, 1, true)
			GameTooltip:Show()
		end
	end)
	row:SetScript("OnLeave", function() GameTooltip:Hide() end)

	return row
end

--- A string's measured width, or nil where nothing measures (a headless build).
local function Measured(fs)
	local w = fs.GetStringWidth and fs:GetStringWidth() or 0
	if type(w) ~= "number" or w <= 0 then return nil end
	return w
end

--- How wide a row is: the list's width less its margins and the scroll bar's lane.
local function RowWidth()
	local w = list and list.GetWidth and list:GetWidth() or 0
	if not w or w <= 0 then w = WIDTH - 20 end
	return w - 30
end

--- The width of the rule-name column: the longest rule name, up to two fifths of the row, so every
--- condition starts at the same place and has the rest.
local function NameColumn(items, rowWidth)
	local probe = rows and rows[1] and rows[1].text
	local widest = 0
	if probe then
		local keep = probe:GetText()
		for i = 1, #items do
			local item = items[i]
			if item.kind == "rule" then
				probe:SetText(item.unsaved and format(L["RULES_UNSAVED"], item.text or "") or (item.text or ""))
				widest = math.max(widest, Measured(probe) or 0)
			end
		end
		probe:SetText(keep or "")
	end
	if widest <= 0 then widest = 150 end
	return math.min(math.ceil(widest), math.floor(rowWidth * 0.4))
end

--- Paints one item into a row and returns the row's height.
local function Paint(row, item, nameWidth, rowWidth)
	if not item then row:Hide() return 0 end
	row:Show()
	row.ruleId = nil
	row.addFor = nil
	row.detail:SetText("")
	row.note:SetText("")
	row.text:ClearAllPoints()
	row.detail:ClearAllPoints()
	row.toggle:ClearAllPoints()
	row.add:ClearAllPoints()
	row.add:SetPoint("RIGHT", row, "RIGHT", -2, 0)
	local height = ROW_HEIGHT

	if item.kind == "notice" then
		row.add:Hide()
		row.toggle:Hide()
		row:UnlockHighlight()
		row.text:SetText("")
		row.fullDetail = nil
		row.detail:SetPoint("TOPLEFT", row, "TOPLEFT", 0, -5)
		row.detail:SetWidth(math.max(120, rowWidth - 6))
		row.detail:SetText(item.text)
		row.detail:SetTextColor(unpack(COLOUR_BAD))
		local tall = row.detail.GetStringHeight and row.detail:GetStringHeight() or 0
		if type(tall) == "number" and tall > 0 then height = math.max(ROW_HEIGHT, math.ceil(tall) + LINE_PAD) end
	elseif item.kind == "rank" then
		row.addFor = item.addFor
		row.add:Show()
		row.toggle:Hide()
		row:UnlockHighlight()
		row.text:SetPoint("LEFT", row, "LEFT", 0, 0)
		row.text:SetWidth(0)
		row.text:SetText((item.memberCount and item.memberCount > 0)
			and format("%s (%d)", item.text, item.memberCount) or item.text)
		row.text:SetTextColor(unpack(COLOUR_RANK))
		if item.quiet then
			row.note:SetText(item.detail)
			row.note:SetTextColor(unpack(COLOUR_QUIET))
			height = QUIET_HEIGHT
		end
		row.fullDetail = nil
	else
		row.ruleId = item.id
		row.add:Hide()
		row.toggle:SetPoint("TOPLEFT", row, "TOPLEFT", 14, -1)
		row.text:SetPoint("TOPLEFT", row, "TOPLEFT", 38, -5)
		row.text:SetWidth(nameWidth)
		row.detail:SetPoint("TOPLEFT", row, "TOPLEFT", 38 + nameWidth + 12, -5)
		row.detail:SetWidth(math.max(120, rowWidth - 38 - nameWidth - 12 - 6))
		if item.unsaved then
			-- Not yet a rule: no on/off box, and said so in the row.
			row.toggle:Hide()
			row.text:SetText(format(L["RULES_UNSAVED"], item.text or ""))
			row.text:SetTextColor(unpack(COLOUR_GOOD))
		else
			row.toggle:Show()
			row.toggle:SetChecked(item.enabled)
			row.text:SetText(item.text)
			row.text:SetTextColor(unpack(item.enabled and COLOUR_RULE or COLOUR_OFF))
		end
		row.detail:SetText(item.detail)
		row.detail:SetTextColor(unpack(COLOUR_QUIET))
		if item.id == selectedId then row:LockHighlight() else row:UnlockHighlight() end
		-- The whole condition shows, wrapped; the row grows to hold it. The tooltip says it again.
		row.fullDetail = item.detail
		local textHeight = row.detail.GetStringHeight and row.detail:GetStringHeight() or 0
		if type(textHeight) == "number" and textHeight > 0 then
			height = math.max(ROW_HEIGHT, math.ceil(textHeight) + LINE_PAD)
		end
	end
	row:SetHeight(height)
	return height
end

--- Whether the list has been given a height to fill.
local function ListHeight()
	local h = list and list.GetHeight and list:GetHeight() or 0
	if not h or h <= 0 then h = VISIBLE_ROWS * ROW_HEIGHT + 8 end
	return h
end

--- Puts the painted rows in the list from `offset` down, as many as fit; the rest are hidden.
local function Position()
	if not rows then return end
	local room = ListHeight() - 4
	local y = 4
	local full = false
	for i = 1, #rows do
		local row = rows[i]
		local h = heights[i]
		-- The first row that does not fit ends the list: none after it is placed out of order.
		if not full and i > offset and h and h > 0 and y + h > room then full = true end
		if full or i <= offset or not h or h <= 0 then
			row:Hide()
		else
			row:ClearAllPoints()
			row:SetPoint("TOPLEFT", list, "TOPLEFT", 6, -y)
			row:SetPoint("TOPRIGHT", list, "TOPRIGHT", -24, -y)
			row:Show()
			y = y + h
		end
	end
end

--- The first offset at which the end of the ladder is in view: zero when the whole ladder fits.
local function Overflow()
	local room = ListHeight() - 8
	local used, first = 0, #rendered
	while first > 0 and used + (heights[first] or ROW_HEIGHT) <= room do
		used = used + (heights[first] or ROW_HEIGHT)
		first = first - 1
	end
	return first
end

--- Paints every row of the ladder, measures it, sets the scroll bar to what does not fit and places
--- what does. The ladder is a few dozen rows at most, so each is painted rather than recycled.
local function Fit()
	if not rows or not list then return end
	local rowWidth = RowWidth()
	local nameWidth = NameColumn(rendered, rowWidth)
	for i = 1, math.max(#rows, #rendered) do
		if not rows[i] then rows[i] = CreateRow(list, i) end
		heights[i] = Paint(rows[i], rendered[i], nameWidth, rowWidth)
	end
	local overflow = Overflow()
	-- The selected rule stays in view: the editor under the list is about it.
	if selectedId then
		for i = 1, #rendered do
			if rendered[i].id == selectedId then
				local used = 0
				for k = offset + 1, i do used = used + (heights[k] or ROW_HEIGHT) end
				if i <= offset or used > ListHeight() - 8 then offset = i - 1 end
				break
			end
		end
	end
	if offset > overflow then offset = overflow end
	if slider then
		slider:SetMinMaxValues(0, overflow)
		slider:SetValue(offset)
		if overflow > 0 then slider:Show() else slider:Hide() end
	end
	Position()
end

local function UpdateRows()
	Position()
end

Refresh = function()
	if not frame or not frame:IsVisible() then return end
	local offer = GK.RankOrder.Offer()
	rendered = UI.Rows()
	perms:SetText(UI.PermissionLine())
	if fields.actionEnabled then
		for _, action in ipairs(ACTIONS) do
			local box = fields.actionEnabled[action]
			if box then box:SetChecked(UI.ActionEnabled(action)) end
		end
	end
	if deleteButton then
		deleteButton:SetEnabled(selectedId ~= nil and selectedId ~= DRAFT_ID)
	end
	if defaultsButton then
		local rules = GK.Rules.All()
		if not selectedId and rules and #rules == 0 then
			defaultsButton:Show()
		else
			defaultsButton:Hide()
		end
	end
	if ladderButton then
		local installed = GK.Rules.Ladder() ~= nil
		ladderButton:SetText(installed and L["LADDER_UNDO"] or L["LADDER_INSTALL"])
		FitButtonWidth(ladderButton, 140, 16)
		ladderButton:SetShown(not selectedId and not offer and (installed or GK.Rules.LadderFits()))
	end
	if repairButton and keepButton then
		repairButton:SetText(L[offer and not offer.sure and "RANKS_ONE_BY_ONE" or "RANKS_FIX"])
		FitButtonWidth(repairButton, 140, 16)
		repairButton:SetShown(not selectedId and offer ~= nil)
		keepButton:SetShown(not selectedId and offer ~= nil)
	end
	if not selectedId then SyncStatus() end
	UI.Layout()

	-- The rank boxes follow the guild's rank count, which can change between
	-- visits: a rank added in the guild UI appears here on the next show.
	local count = GK.API.GuildControlGetNumRanks() or 0
	for index = 1, MAX_RANK_BOXES do
		local box = fields.rankBoxes[index]
		if index <= count - 1 then
			box.label:SetText(RankName(index))
			box:Show()
		else
			box:Hide()
		end
	end

	Fit()
end

UI.Refresh = Refresh

-- ---------------------------------------------------------------------------
-- The form
-- ---------------------------------------------------------------------------

--- A button that opens a menu of choices and shows the chosen one.
---
--- MenuUtil is the current menu system (UI/Minimap.lua says why); the call
--- is guarded the same way, and without it the button does nothing rather
--- than raising in the middle of a form.
local function Picker(parent, width, Options, onPick)
	-- The stretch template is the grey, flat button the client uses where a
	-- choice opens a list; the red UIPanelButton is for commands, and eight of
	-- them on one form read as eight things to press.
	local button = GK.CreateFrame("Button", nil, parent, "UIMenuButtonStretchTemplate")
	button:SetSize(width, 22)
	button:SetScript("OnClick", function(self)
		local menu = _G.MenuUtil
		if not menu or not menu.CreateContextMenu then return end
		pcall(menu.CreateContextMenu, self, function(_, root)
			for _, option in ipairs(Options()) do
				root:CreateButton(option.text, function()
					onPick(option.value)
					self:SetText(option.text)
				end)
			end
		end)
	end)
	return button
end

local function Label(parent, text, anchor, x, y)
	local label = GK.Style.Text(parent, "LABEL")
	label:SetPoint("TOPLEFT", anchor, "TOPLEFT", x, y)
	label:SetText(text)
	label:SetJustifyH("LEFT")
	return label
end

local function NumberBox(parent, width, onChange)
	local box = GK.CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
	box:SetSize(width, 20)
	box:SetAutoFocus(false)
	box:SetNumeric(true)
	box:SetMaxLetters(5)
	box:SetScript("OnEscapePressed", box.ClearFocus)
	box:SetScript("OnEnterPressed", box.ClearFocus)
	-- `userInput` is the client's second argument: false when the text was
	-- set by code -- which it is, on every paint, and at show. Ignoring those
	-- is what stops a freshly painted form ticking every criterion it has a
	-- box for (Guides/AddonDevelopment.md §1bl, seen live 2026-09-02).
	box:SetScript("OnTextChanged", function(self, userInput)
		if not userInput then return end
		onChange(tonumber(self:GetText()) or false)
	end)
	return box
end

local function TextBox(parent, width, onChange)
	local box = GK.CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
	box:SetSize(width, 20)
	box:SetAutoFocus(false)
	box:SetMaxLetters(60)
	if box.SetJustifyH then box:SetJustifyH("LEFT") end
	box:SetScript("OnEscapePressed", box.ClearFocus)
	box:SetScript("OnEnterPressed", box.ClearFocus)
	box:SetScript("OnTextChanged", function(self, userInput)
		if not userInput then return end
		onChange(self:GetText() or "")
	end)
	return box
end

local function Check(parent, text, onChange)
	local box = GK.CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
	box:SetSize(20, 20)
	box.label = GK.Style.Text(box, "BODY")
	box.label:SetPoint("LEFT", box, "RIGHT", 2, 0)
	box.label:SetText(text)
	box:SetScript("OnClick", function(self) onChange(self:GetChecked() and true or false) end)
	return box
end

local function UnitOptions()
	local out = {}
	for _, unit in ipairs(UNITS) do
		out[#out + 1] = { text = L["UNIT_" .. unit:upper()], value = unit }
	end
	return out
end

local function RankOptions()
	local out = {}
	local count = GK.API.GuildControlGetNumRanks() or 0
	for index = 1, count - 1 do
		out[#out + 1] = { text = RankName(index), value = index }
	end
	return out
end

--- A radio: a group of check buttons of which exactly one is on. Built on
--- the client's radio template where it exists; the exclusivity is ours, so
--- losing the template costs styling and nothing else.
local function Radio(parent, text, onPick)
	local box = GK.CreateFrame("CheckButton", nil, parent, "UIRadioButtonTemplate")
	box:SetSize(18, 18)
	box.label = GK.Style.Text(box, "BODY")
	box.label:SetPoint("LEFT", box, "RIGHT", 2, 0)
	box.label:SetText(text)
	box:SetScript("OnClick", function(self)
		self:SetChecked(true)
		onPick()
	end)
	return box
end

FitButtonWidth = function(button, minWidth, pad)
	local fs = button.GetFontString and button:GetFontString()
	local sw = fs and fs.GetStringWidth and fs:GetStringWidth() or 0
	button:SetWidth(math.max(minWidth, math.ceil(sw + (pad or 16))))
end

local function CheckOffset(box, defaultOffset)
	local lw = box.label and box.label.GetStringWidth and box.label:GetStringWidth() or 0
	return math.max(defaultOffset, 26 + math.ceil(lw))
end

local function BuildForm(anchor)
	local formFrame = CreateFrame("Frame", nil, frame)
	formFrame:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 2, -8)
	formFrame:SetPoint("TOPRIGHT", anchor, "BOTTOMRIGHT", -2, -8)
	local y = 0
	local function Row(height) local at = y; y = y - (height or FIELD_HEIGHT); return at end

	-- Action and name.
	local r = Row()
	Label(formFrame, L["RULES_F_ACTION"], formFrame, 0, r - 6)
	fields.action = Picker(formFrame, 100, function()
		local out = {}
		for _, action in ipairs(ACTIONS) do
			out[#out + 1] = { text = L["ACTION_" .. action:upper()], value = action }
		end
		return out
	end, function(value) UI.Set("action", value) end)
	fields.action:SetPoint("TOPLEFT", formFrame, "TOPLEFT", 60, r)
	Label(formFrame, L["RULES_F_NAME"], formFrame, 180, r - 6)
	fields.name = TextBox(formFrame, 300, function(text) UI.Set("name", text) end)
	fields.name:SetPoint("TOPLEFT", formFrame, "TOPLEFT", 230, r - 1)

	-- The target, directly under the action, so the form reads as the
	-- sentence the rule is: "promote ... to Member ...".
	r = Row()
	Label(formFrame, L["RULES_F_TO"], formFrame, 0, r - 6)
	fields.toRank = Picker(formFrame, 160, RankOptions, function(value) UI.Set("toRank", value) end)
	fields.toRank:SetPoint("TOPLEFT", formFrame, "TOPLEFT", 130, r)

	-- Source ranks: all, or these, with one box per rank in three columns.
	r = Row()
	fields.ranksAll = Radio(formFrame, L["RULES_ALL_RANKS"], function() UI.Set("ranksMode", "all") end)
	fields.ranksAll:SetPoint("TOPLEFT", formFrame, "TOPLEFT", 0, r)
	fields.ranksSelected = Radio(formFrame, L["RULES_SELECTED_RANKS"], function() UI.Set("ranksMode", "selected") end)
	fields.ranksSelected:SetPoint("TOPLEFT", formFrame, "TOPLEFT", 150, r)
	r = Row(0)
	fields.rankBoxes = {}
	for index = 1, MAX_RANK_BOXES do
		local box = Check(formFrame, tostring(index), function(on)
			UI.Set("ranks", { index = index, on = on })
		end)
		local column, line = (index - 1) % 5, math.floor((index - 1) / 5)
		box:SetPoint("TOPLEFT", formFrame, "TOPLEFT", 20 + column * 112, r - line * 22)
		fields.rankBoxes[index] = box
	end
	y = y - 22 * 2

	-- The four clocks, each a checkbox that says the criterion applies,
	-- then its number and unit. Sentence-shaped: "☑ if at rank for [14] [days]".
	for i, clock in ipairs(CLOCKS) do
		if i % 2 == 1 then r = Row() end
		local x = (i % 2 == 1) and 0 or 310
		local use = Check(formFrame, L[CLOCK_LABELS[clock]], function(on) UI.Set("use", { field = clock, on = on }) end)
		use:SetPoint("TOPLEFT", formFrame, "TOPLEFT", x, r)
		local box = NumberBox(formFrame, 46, function(n) UI.Set(clock, { value = n }) end)
		box:SetPoint("TOPLEFT", formFrame, "TOPLEFT", x + CheckOffset(use, 160), r - 1)
		local unit = Picker(formFrame, 80, UnitOptions, function(value) UI.Set(clock, { unit = value }) end)
		unit:SetPoint("LEFT", box, "RIGHT", 6, 0)
		unit:SetText(L["UNIT_DAY"])
		fields[clock] = { use = use, value = box, unit = unit }
	end

	-- Fold strip for secondary conditions (levels, rep, note, skipnote).
	r = Row(24)
	fields.moreButton = GK.CreateFrame("Button", nil, formFrame, "UIMenuButtonStretchTemplate")
	fields.moreButton:SetSize(180, 20)
	fields.moreButton:SetPoint("TOPLEFT", formFrame, "TOPLEFT", 0, r)
	fields.moreButton:SetText(L["RULES_MORE"])
	FitButtonWidth(fields.moreButton, 180, 16)
	fields.moreButton:SetScript("OnClick", function() UI.ToggleMore() end)
	fields.moreBody = nil

	compactFormHeight = -y

	moreBody = CreateFrame("Frame", nil, formFrame)
	moreBody:SetPoint("TOPLEFT", formFrame, "TOPLEFT", 0, y)
	moreBody:SetPoint("TOPRIGHT", formFrame, "TOPRIGHT", 0, y)
	fields.form = formFrame
	fields.moreBody = moreBody

	local my = 0
	local function MoreRow(height) local at = my; my = my - (height or FIELD_HEIGHT); return at end

	-- Levels: all, max only, or a range.
	local mr = MoreRow()
	fields.levelsAll = Radio(moreBody, L["RULES_ALL_LEVELS"], function() UI.Set("levelsMode", "all") end)
	fields.levelsAll:SetPoint("TOPLEFT", moreBody, "TOPLEFT", 0, mr)
	fields.levelsMax = Radio(moreBody, L["RULES_MAX_LEVEL"], function() UI.Set("levelsMode", "max") end)
	fields.levelsMax:SetPoint("TOPLEFT", moreBody, "TOPLEFT", 150, mr)
	fields.levelsRange = Radio(moreBody, L["RULES_LEVEL_RANGE"], function() UI.Set("levelsMode", "range") end)
	fields.levelsRange:SetPoint("TOPLEFT", moreBody, "TOPLEFT", 310, mr)
	fields.levelMin = NumberBox(moreBody, 46, function(n) UI.Set("levels", { min = n }) end)
	fields.levelMin:SetPoint("TOPLEFT", moreBody, "TOPLEFT", 440, mr - 1)
	fields.levelMax = NumberBox(moreBody, 46, function(n) UI.Set("levels", { max = n }) end)
	fields.levelMax:SetPoint("LEFT", fields.levelMin, "RIGHT", 14, 0)

	-- Reputation: a gated row.
	mr = MoreRow()
	fields.repUse = Check(moreBody, L["RULES_F_REP"], function(on) UI.Set("use", { field = "rep", on = on }) end)
	fields.repUse:SetPoint("TOPLEFT", moreBody, "TOPLEFT", 0, mr)
	fields.repOp = Picker(moreBody, 40, function()
		return { { text = ">=", value = ">=" }, { text = "<=", value = "<=" }, { text = "=", value = "=" } }
	end, function(value) UI.Set("rep", { op = value }) end)
	fields.repOp:SetPoint("TOPLEFT", moreBody, "TOPLEFT", CheckOffset(fields.repUse, 160), mr)
	fields.repOp:SetText(">=")
	fields.rep = Picker(moreBody, 110, function()
		local out = {}
		for standing = 4, 8 do
			out[#out + 1] = { text = _G["FACTION_STANDING_LABEL" .. standing] or tostring(standing),
			                  value = standing }
		end
		return out
	end, function(value) UI.Set("rep", { standing = value }) end)
	fields.rep:SetPoint("LEFT", fields.repOp, "RIGHT", 4, 0)
	fields.rep:SetText(L["RULES_ANY"])

	-- Notes: two gated rows, then their scope.
	mr = MoreRow()
	fields.requireUse = Check(moreBody, L["RULES_F_NOTE"], function(on) UI.Set("use", { field = "requireText", on = on }) end)
	fields.requireUse:SetPoint("TOPLEFT", moreBody, "TOPLEFT", 0, mr)
	local reqOff = CheckOffset(fields.requireUse, 160)
	fields.requireText = TextBox(moreBody, math.max(96, 290 - reqOff),
		function(text) UI.Set("requireText", text) end)
	fields.requireText:SetPoint("TOPLEFT", moreBody, "TOPLEFT", reqOff, mr - 1)
	fields.ignoreUse = Check(moreBody, L["RULES_F_SKIPNOTE"],
		function(on) UI.Set("use", { field = "ignoreText", on = on }) end)
	fields.ignoreUse:SetPoint("TOPLEFT", moreBody, "TOPLEFT", 310, mr)
	local ignOff = 310 + CheckOffset(fields.ignoreUse, 160)
	fields.ignoreText = TextBox(moreBody, math.max(96, 600 - ignOff),
		function(text) UI.Set("ignoreText", text) end)
	fields.ignoreText:SetPoint("TOPLEFT", moreBody, "TOPLEFT", ignOff, mr - 1)
	mr = MoreRow()
	fields.emptyOnly = Check(moreBody, L["RULES_F_EMPTY"], function(on) UI.Set("emptyOnly", on) end)
	fields.emptyOnly:SetPoint("TOPLEFT", moreBody, "TOPLEFT", 20, mr)
	fields.officer = Check(moreBody, L["RULES_F_OFFICER"], function(on) UI.Set("officer", on) end)
	fields.officer:SetPoint("TOPLEFT", moreBody, "TOPLEFT", 310, mr)

	-- The Discord (2.6.0): two gates, read from MechaBot's claims file.
	mr = MoreRow()
	fields.inDiscord = Check(moreBody, L["RULES_F_DISCORD"], function(on) UI.Set("use", { field = "inDiscord", on = on }) end)
	fields.inDiscord:SetPoint("TOPLEFT", moreBody, "TOPLEFT", 0, mr)
	fields.claimed = Check(moreBody, L["RULES_F_CLAIMED"], function(on) UI.Set("use", { field = "claimed", on = on }) end)
	fields.claimed:SetPoint("TOPLEFT", moreBody, "TOPLEFT", 310, mr)

	-- The website and the guild addons: written now, checked once they exist.
	-- "Check now" is the requirement's own switch; off, it waits.
	mr = MoreRow()
	fields.website = Check(moreBody, L["RULES_F_WEBSITE"], function(on) UI.Set("use", { field = "website", on = on }) end)
	fields.website:SetPoint("TOPLEFT", moreBody, "TOPLEFT", 0, mr)
	fields.websiteLive = Check(moreBody, L["RULES_F_CHECK_NOW"], function(on) UI.Set("websiteLive", on) end)
	fields.websiteLive:SetPoint("TOPLEFT", moreBody, "TOPLEFT", CheckOffset(fields.website, 160), mr)
	fields.addons = Check(moreBody, L["RULES_F_ADDONS"], function(on) UI.Set("use", { field = "addonsFor", on = on }) end)
	fields.addons:SetPoint("TOPLEFT", moreBody, "TOPLEFT", 310, mr)
	local addOff = 310 + CheckOffset(fields.addons, 120)
	fields.addonsDays = NumberBox(moreBody, 36, function(n) UI.Set("addonsFor", { value = n }) end)
	fields.addonsDays:SetPoint("TOPLEFT", moreBody, "TOPLEFT", addOff, mr - 1)
	fields.addonsLive = Check(moreBody, L["RULES_F_CHECK_NOW"], function(on) UI.Set("addonsLive", on) end)
	fields.addonsLive:SetPoint("TOPLEFT", moreBody, "TOPLEFT", addOff + 44, mr)

	moreBody:SetHeight(-my)
	moreBody:SetShown(moreOpen == true)
	fullFormHeight = compactFormHeight + (-my)
	formFrame:SetHeight(moreOpen and fullFormHeight or compactFormHeight)
	return formFrame
end

--- Sets a box's text only when it differs, so painting never moves the cursor of the box being typed in.
local function PaintBox(box, value)
	local text = value and tostring(value) or ""
	if box:GetText() ~= text then box:SetText(text) end
end

local function PaintRanks()
	fields.ranksAll:SetChecked(draft.ranksMode ~= "selected")
	fields.ranksSelected:SetChecked(draft.ranksMode == "selected")
	for index = 1, MAX_RANK_BOXES do
		fields.rankBoxes[index]:SetChecked(draft.ranks and draft.ranks[index] or false)
		fields.rankBoxes[index]:SetEnabled(draft.ranksMode == "selected")
	end
	fields.toRank:SetText(draft.toRank and RankName(draft.toRank) or L["RULES_PICK_RANK"])
	fields.toRank:SetShown(draft.action ~= "kick")
end

local function PaintClocks(use)
	for _, clock in ipairs(CLOCKS) do
		local span = draft[clock] or {}
		fields[clock].use:SetChecked(use[clock] or false)
		PaintBox(fields[clock].value, span.value)
		fields[clock].unit:SetText(L["UNIT_" .. (span.unit or "day"):upper()])
	end
end

local function PaintLevelsAndRep(use)
	local mode, levels, rep = draft.levelsMode, draft.levels or {}, draft.rep or {}
	fields.levelsAll:SetChecked(mode ~= "max" and mode ~= "range")
	fields.levelsMax:SetChecked(mode == "max")
	fields.levelsRange:SetChecked(mode == "range")
	PaintBox(fields.levelMin, levels.min)
	PaintBox(fields.levelMax, levels.max)
	fields.repUse:SetChecked(use.rep or false)
	fields.repOp:SetText(rep.op or ">=")
	fields.rep:SetText(rep.standing and (_G["FACTION_STANDING_LABEL" .. rep.standing] or tostring(rep.standing))
		or L["RULES_ANY"])
end

local function PaintNotesAndLinks(use)
	fields.requireUse:SetChecked(use.requireText or false)
	fields.ignoreUse:SetChecked(use.ignoreText or false)
	PaintBox(fields.requireText, draft.requireText)
	PaintBox(fields.ignoreText, draft.ignoreText)
	fields.officer:SetChecked(draft.officer or false)
	fields.emptyOnly:SetChecked(draft.emptyOnly or false)
	fields.inDiscord:SetChecked(use.inDiscord or false)
	fields.claimed:SetChecked(use.claimed or false)
	fields.website:SetChecked(use.website or false)
	fields.websiteLive:SetChecked(draft.websiteLive or false)
	fields.addons:SetChecked(use.addonsFor or false)
	PaintBox(fields.addonsDays, draft.addonsFor and draft.addonsFor.value)
	fields.addonsLive:SetChecked(draft.addonsLive or false)
end

--- The "More conditions" fold: its body, the form's height, and its button's arrow and count.
local function PaintFold()
	if moreBody then
		moreBody:SetShown(moreOpen == true)
	end
	if form then
		form:SetHeight(moreOpen and fullFormHeight or compactFormHeight)
	end
	if fields.moreButton then
		local count = UI.MoreCount()
		local arrow = moreOpen and "v " or "> "
		fields.moreButton:SetText(count > 0
			and format("%s%s (%d)", arrow, L["RULES_MORE"], count)
			or (arrow .. L["RULES_MORE"]))
		FitButtonWidth(fields.moreButton, 180, 16)
	end
end

--- Paints the draft into every widget. The reverse of UI.Set.
PaintForm = function()
	if not fields.action then return end
	local use = draft.use or {}
	fields.action:SetText(L["ACTION_" .. (draft.action or "promote"):upper()])
	PaintBox(fields.name, draft.name)
	PaintRanks()
	PaintClocks(use)
	PaintLevelsAndRep(use)
	PaintNotesAndLinks(use)
	PaintFold()
end

-- ---------------------------------------------------------------------------
-- Construction
-- ---------------------------------------------------------------------------

local function Build()
	-- A provisional height; the real one is set once the form has measured
	-- itself, below. The settings canvas stretches the page anyway.
	frame = GK.CanvasPage("GuildKeeperRulesFrame", WIDTH, 100, L["OPT_SECTION_RULES"])
	-- Everything below the title moves down by the header's height (it was placed from the page's top).
	local T = frame.contentTop + 12

	perms = GK.Style.Text(frame, "LABEL")
	perms:SetPoint("TOPLEFT", frame, "TOPLEFT", 14, T - 12)

	fields.actionEnabled = {}
	local rightEdge = -14
	for i = #ACTIONS, 1, -1 do
		local act = ACTIONS[i]
		local box = Check(frame, L["ACTION_" .. act:upper()], function(on)
			UI.SetActionEnabled(act, on)
		end)
		local lw = box.label and box.label.GetStringWidth and box.label:GetStringWidth() or 0
		if lw <= 0 then lw = 56 end
		box:SetPoint("TOPRIGHT", frame, "TOPRIGHT", rightEdge - math.ceil(lw) - 4, T - 8)
		rightEdge = rightEdge - math.ceil(lw) - 4 - 20 - 12
		fields.actionEnabled[act] = box
	end

	list = GK.CreateFrame("Frame", nil, frame, "InsetFrameTemplate")
	list:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, T - 36)
	list:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -10, T - 36)
	list:SetHeight(VISIBLE_ROWS * ROW_HEIGHT + 8)
	-- Nothing the list holds draws outside it: a row the layout ever misplaces is cut at the list's
	-- edge rather than drawn over the editor below.
	if list.SetClipsChildren then list:SetClipsChildren(true) end
	listTop = 36 - T

	-- More are made as the ladder needs them (Fit).
	rows = {}
	for i = 1, VISIBLE_ROWS do rows[i] = CreateRow(list, i) end

	slider = GK.CreateFrame("Slider", nil, list, "UIPanelScrollBarTemplate")
	-- The template's own OnValueChanged calls GetParent():SetVerticalScroll, which only a ScrollFrame has.
	slider:SetScript("OnValueChanged", nil)
	slider:SetPoint("TOPRIGHT", list, "TOPRIGHT", -3, -18)
	slider:SetPoint("BOTTOMRIGHT", list, "BOTTOMRIGHT", -3, 18)
	slider:SetMinMaxValues(0, 0)
	slider:SetValueStep(1)
	slider:SetObeyStepOnDrag(true)
	slider:SetValue(0)
	slider:SetScript("OnValueChanged", function(_, value)
		offset = math.floor(value + 0.5)
		UpdateRows()
	end)
	list:EnableMouseWheel(true)
	list:SetScript("OnMouseWheel", function(_, delta)
		slider:SetValue(slider:GetValue() - delta)
	end)

	form = BuildForm(list)
	-- The height a page left to itself takes: the editor open under four rows. The settings canvas gives
	-- the page its own height, and the list takes whatever of it the rest leaves (UI.Layout).
	frame:SetHeight(listTop + (VISIBLE_ROWS - 2) * ROW_HEIGHT + 8 + form:GetHeight() + 8 + FooterHeight())

	-- The buttons and the status share one row: the buttons at the right,
	-- the status filling what is left. The page has to fit the settings
	-- canvas, which does not scroll, and a row saved here is a row that stays
	-- on screen.
	local function Button(text, anchor, fn)
		local button = GK.CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
		button:SetSize(96, 22)
		if anchor then
			button:SetPoint("RIGHT", anchor, "LEFT", -4, 0)
		else
			button:SetPoint("TOPRIGHT", form, "BOTTOMRIGHT", -4, -6)
		end
		button:SetText(text)
		FitButtonWidth(button, 96, 16)
		button:SetScript("OnClick", fn)
		return button
	end
	local save = Button(L["RULES_SAVE"], nil, function() UI.Save() end)
	local cancel = Button(L["RULES_CANCEL"], save, function() UI.Cancel() end)
	FitButtonWidth(cancel, 74, 16)
	deleteButton = Button(L["RULES_DELETE"], cancel, function() UI.Delete() end)
	defaultsButton = Button(L["RULES_INSTALL_DEFAULTS"], deleteButton, function() UI.InstallDefaults() end)
	FitButtonWidth(defaultsButton, 140, 16)
	ladderButton = Button(L["LADDER_INSTALL"], defaultsButton, function() UI.ToggleLadder() end)
	FitButtonWidth(ladderButton, 140, 16)
	repairButton = Button(L["RANKS_FIX"], ladderButton, function() UI.AnswerRanks(true) end)
	keepButton = Button(L["RANKS_KEEP"], repairButton, function() UI.AnswerRanks(false) end)
	repairButton:Hide()
	keepButton:Hide()
	frame.buttons = { save, cancel, deleteButton, defaultsButton, ladderButton, repairButton, keepButton }

	status = GK.Style.Text(frame, "WARN")
	status:SetHeight(StatusHeight())
	status:SetJustifyH("LEFT")
	if status.SetJustifyV then status:SetJustifyV("TOP") end
	if status.SetMaxLines then status:SetMaxLines(STATUS_LINES) end
	status:SetTextColor(unpack(COLOUR_BAD))

	UI.Clear()

	frame:SetScript("OnSizeChanged", function() UI.Layout(); Fit() end)
	frame:SetScript("OnShow", Refresh)
end

--- Anchors the status and the buttons under the form when it is showing,
--- and under the ladder when it is not.
function UI.Layout()
	if not frame or not status then return end
	local editing = (form and form:IsShown()) and true or false
	local above = editing and form or list
	if list then
		-- The list takes the page's height less what is above it, the editor when it is open, and the
		-- help text and buttons at the foot; never less than a few rows.
		local pageHeight = frame:GetHeight() or 0
		local formHeight = editing and ((form:GetHeight() or 0) + 8) or 0
		local fill = pageHeight - listTop - formHeight - FooterHeight()
		local height = math.max(MIN_ROWS * ROW_HEIGHT + 8, math.floor(fill))
		local was = list:GetHeight()
		list:SetHeight(height)
		-- A list that changed height places its rows again (9 Dec 2026, an officer's stream). Opening
		-- More conditions shrinks the list, and its rows stayed where the taller list had put them: the
		-- last rungs and their rules were drawn through the editor's Action, Name and To rank rows.
		if was ~= height and rows then Fit() end
	end
	if frame.buttons then
		frame.buttons[1]:SetShown(editing)
		frame.buttons[2]:SetShown(editing)
		frame.buttons[3]:SetShown(editing)
	end
	local prev = nil
	local buttonsWidth = 4
	for i = 1, #frame.buttons do
		local btn = frame.buttons[i]
		if btn and btn:IsShown() then
			btn:ClearAllPoints()
			if prev then
				btn:SetPoint("RIGHT", prev, "LEFT", -4, 0)
			else
				btn:SetPoint("TOPRIGHT", above, "BOTTOMRIGHT", -4, -6)
			end
			prev = btn
			buttonsWidth = buttonsWidth + (btn:GetWidth() or 96) + 4
		end
	end
	local rowWidth = (above and above.GetWidth and above:GetWidth()) or 0
	if rowWidth <= 0 then rowWidth = WIDTH - 20 end
	status:SetHeight(StatusHeight())
	status:ClearAllPoints()
	status:SetPoint("TOPLEFT", above, "BOTTOMLEFT", 4, -6)
	status:SetWidth(math.max(60, rowWidth - buttonsWidth - 10))
end

-- ---------------------------------------------------------------------------
-- Visibility and lifecycle
-- ---------------------------------------------------------------------------

function UI.Page()
	if not frame then Build() end
	return frame
end

function UI.Show()
	return GK.Settings.OpenTo("rules")
end

--- The form's widgets by field, for the suite to drive. Test-only, and
--- known to reach-audit as such: the client drives them through the frame.
function UI.Fields() return fields end

function UI:OnEnable()
	-- The page is built when the panel first shows it (round 19), not at login.
	GK.Bus.Subscribe("changed", function()
		FollowSaved()
		Refresh()
	end)
end
