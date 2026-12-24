select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Roster/Rules.lua" -- stamp
-- Rules.lua
-- Layer: roster. Named, ordered rules — the promotion and demotion bands.
--
-- REPLACES A SINGLE THRESHOLD PER ACTION, which could express exactly one
-- sentence: "promote everyone at the trial rank after 30 days". A real guild
-- ladder is several sentences and they differ in more than the number --
-- different source ranks, different targets, different activity requirements,
-- often a level floor for one band and none for the next.
--
-- Prior art is Guild Roster Manager's macro tool, read from its own screens
-- (Guides/AddonEcosystem.md §2a). Its shape is right and this is not a copy of
-- it; where the two differ, Guides/AddonEcosystem.md §2a says why.
--
-- THE THING THAT MAKES THIS DIFFERENT FROM A CONFIG TABLE is that a rule set
-- can contradict itself. Two rules can match one member and send them to two
-- different ranks, and a first-match-wins engine resolves that silently -- the
-- operator sees a plausible list and never learns that the rule they were
-- relying on lost. Every conflict here is detected and reported, and a member
-- under contradictory rules is HELD rather than guessed at.

local _, GK = ...
local L = GK.L

local Rules = GK.NewModule("Rules", "roster")

local PROMOTE, DEMOTE, KICK = "promote", "demote", "kick"
Rules.ACTIONS = { PROMOTE, DEMOTE, KICK }

-- Units, in days. Months are nominal at 30 and years at 365, the same
-- approximation the client's own offline tuple forces on everything else
-- (Guides/AddonDevelopment.md §2). Stated here rather than hidden so that a
-- rule reading "12 months" is understood as 360 days and not as a calendar.
local UNIT_DAYS = { day = 1, week = 7, month = 30, year = 365 }
Rules.UNIT_DAYS = UNIT_DAYS

--- A duration as plain days, or nil when unset.
function Rules.Days(span)
	if type(span) ~= "table" then return nil end
	local per = UNIT_DAYS[span.unit or "day"]
	if not per or type(span.value) ~= "number" then return nil end
	return span.value * per
end

-- ---------------------------------------------------------------------------
-- Storage
-- ---------------------------------------------------------------------------
-- Per guild, with the rank-valued settings, and for the same reason: a rule
-- naming rank 3 means something different in the next guild, and a rule set
-- that followed the player would silently re-target a kick.

function Rules.All(guildKey)
    local bucket = GK.Ledger.Bucket(guildKey or GK.Ledger.GuildKey())
    if not bucket then return nil end
    bucket.rules = bucket.rules or {}
    -- `rules` also holds the exempt lists. The rule list lives under its own key rather than as array part
    -- of the same table, because a mixed array-and-hash table is exactly the
    -- shape Schema's repair cannot reason about.
    bucket.rules.list = bucket.rules.list or {}
    bucket.rules.nextId = bucket.rules.nextId or 1
    return bucket.rules.list, bucket.rules
end

--- THE RULES ARE THE ONLY PLACE THAT DECIDES (2.6.0). From 2.5.16 to 2.5.20,
--- while no remove rule was written, the Roster management sliders were one
--- (offline days, a grace, a level ceiling), and the promote and demote
--- sliders were read by nothing but "Install starter ladder". Two places
--- deciding who leaves a guild is one too many: once the guild lead dictated
--- his ladder as rules (2026-11-21), the sliders were taken off the panel and
--- this path retired. The three on/off switches stay.

--- Every enabled rule for one action, in order. None while the rules' rank numbers do not mean the guild's ranks as they
--- are now, and never a rule held for a rank that is gone (Roster/RankOrder.lua); no removal while a rank that is never
--- removed from is gone.
function Rules.For(action, guildKey)
	local list, store = Rules.All(guildKey)
	if not list or not store or #list == 0 or not GK.RankOrder.Stands(store, guildKey) then return {} end
	if action == KICK and store.exemptLost then return {} end
	list = store.list
	local out = {}
	for i = 1, #list do
		local rule = list[i]
		if rule.action == action and rule.enabled ~= false and not rule.lost then out[#out + 1] = rule end
	end
	return out
end

function Rules.Get(id, guildKey)
	local list = Rules.All(guildKey)
	if not list then return nil end
	for i = 1, #list do
		if list[i].id == id then return list[i], i end
	end
	return nil
end

-- ---------------------------------------------------------------------------
-- Validation
-- ---------------------------------------------------------------------------
-- REFUSED AT THE POINT OF ENTRY, exactly as Data/Config.lua refuses a bad
-- setting, and for the reason stated there: a rule enforced only by the UI is a
-- rule a slash command walks straight past. The difference is that a rule is a
-- composite, so what is checked is the shape rather than one value.

local function Reason(key, ...)
	return false, select("#", ...) > 0 and format(L[key], ...) or L[key]
end

--- Checks one rule on its own. Returns true, or false plus a localized reason.
function Rules.Check(rule)
	if type(rule) ~= "table" then return Reason("RULE_NOT_A_RULE") end

	local action = rule.action
	if action ~= PROMOTE and action ~= DEMOTE and action ~= KICK then
		return Reason("RULE_UNKNOWN_ACTION")
	end

	if type(rule.name) ~= "string" or rule.name == "" then
		return Reason("RULE_NEEDS_NAME")
	end

	-- A KICK HAS NO TARGET RANK and the other two must have one. Left
	-- unchecked, a promote rule with no target silently becomes "promote by
	-- one step", which is a different rule than the one somebody wrote.
	if action == KICK then
		if rule.toRank ~= nil then return Reason("RULE_KICK_HAS_NO_RANK") end
	else
		if type(rule.toRank) ~= "number" or rule.toRank < 0 then
			return Reason("RULE_NEEDS_TARGET")
		end
	end

	-- Every rule needs at least one clock. A rule with no timing matches
	-- everybody in its rank set on the first pass, which for a kick rule is
	-- the whole guild.
	local clock = Rules.Days(rule.atRankFor) or Rules.Days(rule.inGuildFor)
		or Rules.Days(rule.inactiveFor)
	if not clock then return Reason("RULE_NEEDS_A_CLOCK") end

	if rule.levels then
		local lo, hi = rule.levels.min, rule.levels.max
		if type(lo) ~= "number" or type(hi) ~= "number" or lo > hi then
			return Reason("RULE_BAD_LEVELS")
		end
	end

	if rule.ranks ~= nil and type(rule.ranks) ~= "table" then
		return Reason("RULE_BAD_RANKS")
	end

	-- The guild addons requirement (2.6.0) is a span like the clocks, and is
	-- not one of them: it says nothing about when, only how long they have
	-- used the addons, so it cannot stand in for the clock checked above.
	if rule.addonsFor ~= nil and not Rules.Days(rule.addonsFor) then
		return Reason("RULE_BAD_ADDONS")
	end
	if rule.website ~= nil and type(rule.website) ~= "table" then
		return Reason("RULE_BAD_WEBSITE")
	end

	-- A promote rule that moves nobody. The target must be strictly above the
	-- ranks it draws from, and a demote rule strictly below, or the rule is a
	-- no-op that still consumes a macro line and reads as active.
	if rule.ranks and rule.toRank then
		for rankIndex in pairs(rule.ranks) do
			if action == PROMOTE and rule.toRank >= rankIndex then
				return Reason("RULE_PROMOTE_NOT_UP")
			end
			if action == DEMOTE and rule.toRank <= rankIndex then
				return Reason("RULE_DEMOTE_NOT_DOWN")
			end
		end
	end

	return true
end

-- ---------------------------------------------------------------------------
-- Conflicts
-- ---------------------------------------------------------------------------

--- Whether two rules could both match the same member.
---
--- Deliberately CONSERVATIVE: it answers "might these overlap", not "do they".
--- A false alarm costs one line of explanation; a missed conflict costs a
--- silent first-match-wins, which is the failure this exists to prevent.
function Rules.Overlap(a, b)
	if a.action ~= b.action or a.lost or b.lost then return false end
	if a.toRank == b.toRank then return false end   -- same outcome, no conflict

	-- Rank sets. A nil set means "every rank", which overlaps anything.
	if a.ranks and b.ranks then
		local shared = false
		for rankIndex in pairs(a.ranks) do
			if b.ranks[rankIndex] then shared = true break end
		end
		if not shared then return false end
	end

	-- Level ranges that cannot both hold.
	if a.levels and b.levels then
		if a.levels.max < b.levels.min or b.levels.max < a.levels.min then
			return false
		end
	end

	return true
end

--- Every pair of rules that could send one member two ways.
function Rules.Conflicts(guildKey)
	local list = Rules.All(guildKey)
	local out = {}
	if not list then return out end

	for i = 1, #list do
		for j = i + 1, #list do
			local a, b = list[i], list[j]
			if a.enabled ~= false and b.enabled ~= false and Rules.Overlap(a, b) then
				out[#out + 1] = { a = a, b = b }
			end
		end
	end
	return out
end

-- ---------------------------------------------------------------------------
-- Editing
-- ---------------------------------------------------------------------------

--- Adds a rule. Returns the rule, or false plus a reason.
function Rules.Add(rule, guildKey)
	local list, store = Rules.All(guildKey)
	if not list or not store then return false, L["ROSTER_NO_GUILD"] end

	local ok, why = Rules.Check(rule)
	if not ok then return false, why end
	local may, wait = GK.RankOrder.MayWrite(store, guildKey)
	if not may then return false, wait end

	store.sent = nil   -- changed here: no longer the set another computer sent
	rule.id = store.nextId
	store.nextId = store.nextId + 1
	if rule.enabled == nil then rule.enabled = true end
	list[#list + 1] = rule
	Rules.Changed(rule.action)
	return rule
end

--- Announces that an action's rule set is no longer what a loaded macro was
--- built from.
---
--- A MACRO IS A LIVE WEAPON (Roster/Macro.lua), and one packed under a rule
--- that has since been edited, disabled or deleted carries names the policy
--- no longer proposes. So every write here ends with this, and Roster/Roster.lua
--- answers it by disarming that action. Rules loads before Roster and cannot
--- name it at file scope; it is looked up at call time, and absent in a suite
--- that loaded the storage alone.
--- AND EVERY PAGE THAT SHOWS WHAT THE RULES DECIDE WORKS IT OUT AGAIN (9 Dec 2026). The guild lead: "after rules
--- are added u have to reload - for the roster rules - can that be real time". Until then this only disarmed: the
--- Remove, Promote and Demote pages worked their lists out again on a roster read alone, and nothing told the tabs,
--- the standings or the Roster bar to redraw unless a macro happened to be armed. So a write here now says so on the
--- bus ("rules", the action: the pages mark their lists stale) and asks for one redraw on the next frame ("changed"),
--- one however many rules a ladder or a guildmate's setup wrote in the same frame, so a 959-member roster is read
--- once per frame and not once per rule.
local redrawQueued = false
function Rules.Changed(action)
	local roster = GK.Roster
	if roster and roster.OnRuleChanged then roster.OnRuleChanged(action) end
	if not GK.Bus then return end
	GK.Bus.Publish("rules", action)
	if redrawQueued then return end
	redrawQueued = true
	local queued = GK.After and GK.After(0, function()
		redrawQueued = false
		GK.Bus.Changed()
	end)
	if not queued then
		redrawQueued = false
		GK.Bus.Changed()
	end
end

--- The whole rule set was replaced at once: a roster setup taken in, pasted or pushed by a guildmate's sync
--- (Roster/RosterSetup.lua). Every action's rules may differ, so it is the same change, said for each (9 Dec 2026).
function Rules.Replaced()
	Rules.Changed(KICK)
	Rules.Changed(PROMOTE)
	Rules.Changed(DEMOTE)
end

--- Replaces a rule in place, refusing an edit that would make it invalid.
---
--- Reached from `/gkeeper rules set` and the rules page since 2026-09-02;
--- until then it was called only by the suite, which Tests/reach-audit.py
--- reported, and the note here said editing was "a job for the panel that is
--- not built yet".
---
--- Trialled on a copy before it is committed, the same way Config.Set trials a
--- write: a rule that half-applied would be a rule nobody wrote.
function Rules.Update(id, changes, guildKey)
	local rule, index = Rules.Get(id, guildKey)
	if not rule or not index then return false, L["RULE_NOT_FOUND"] end
	local _, store = Rules.All(guildKey)
	local may, wait = GK.RankOrder.MayWrite(store, guildKey)
	if not may then return false, wait end

	local candidate = GK.Schema.Copy(rule)
	for key, value in pairs(changes) do
		if value == Rules.CLEAR then candidate[key] = nil else candidate[key] = value end
	end

	-- (a held rule first gets the ranks it is given: until then its numbers are stand-ins, and only what is not a rank
	-- can be checked)
	candidate = GK.RankOrder.Rewrite(candidate, changes)
	local ok, why = Rules.Check(GK.RankOrder.Probe(candidate))
	if not ok then return false, why end

	local list = Rules.All(guildKey)
	if not list then return false, L["ROSTER_NO_GUILD"] end
	list[index] = candidate
	store.sent = nil
	Rules.Changed(candidate.action)
	return candidate
end

--- Sentinel for Update, because a nil value cannot be stored in the changes
--- table and "remove this criterion" has to be expressible.
Rules.CLEAR = setmetatable({}, { __tostring = function() return "<clear>" end })

function Rules.Remove(id, guildKey)
	local rule, index = Rules.Get(id, guildKey)
	if not rule or not index then return false, L["RULE_NOT_FOUND"] end
	local list, store = Rules.All(guildKey)
	if not list then return false, L["ROSTER_NO_GUILD"] end
	table.remove(list, index)
	store.sent = nil
	Rules.Changed(rule.action)
	return true
end

function Rules.SetEnabled(id, enabled, guildKey)
	local rule = Rules.Get(id, guildKey)
	if not rule then return false, L["RULE_NOT_FOUND"] end
	rule.enabled = enabled and true or false
	local _, store = Rules.All(guildKey)
	store.sent = nil
	Rules.Changed(rule.action)
	return rule
end

-- ---------------------------------------------------------------------------
-- A starting set
-- ---------------------------------------------------------------------------

--- Installs a ladder derived from the guild's own rank list and the thresholds
--- in Config.
---
--- NOT SEEDED AUTOMATICALLY, and the reason is the one in Core/Schema.lua for
--- defaulting all three actions off: these rules decide who leaves a guild, and
--- a set that appeared on its own would be a set nobody chose. It is offered,
--- and installing it is a decision somebody makes.
---
--- Derived rather than hardcoded, because rank indexes mean nothing in the
--- abstract: the lowest rank in THIS guild is the trial rank, and the one above
--- it is where a trial goes. A hardcoded 3 would be Officer somewhere.
function Rules.Defaults(guildKey)
	local list = Rules.All(guildKey)
	if not list then return false, L["ROSTER_NO_GUILD"] end

	local ranks = GK.API.GuildControlGetNumRanks() or 0
	if ranks < 3 then return false, L["RULE_TOO_FEW_RANKS"] end

	local lowest = ranks - 1
	local Get = GK.Config.Get
	local made = {}

	local promote = {
		action = PROMOTE,
		name = L["RULE_DEFAULT_PROMOTE"],
		toRank = lowest - 1,
		ranks = { [lowest] = true },
		-- At rank, not in guild: a trial promoted yesterday has served their
		-- whole guild tenure and no time at the new rank.
		atRankFor = { value = Get("roster.promoteAfterDays"), unit = "day" },
		activeWithin = { value = Get("roster.promoteActiveWithinDays"), unit = "day" },
	}
	if Rules.Add(promote, guildKey) then made[#made + 1] = promote end

	local demote = {
		action = DEMOTE,
		name = L["RULE_DEFAULT_DEMOTE"],
		toRank = lowest,
		ranks = {},
		inactiveFor = { value = Get("roster.demoteAfterDays"), unit = "day" },
	}
	-- Everything above the bottom rank, since there is nowhere below it to go.
	for i = 1, lowest - 1 do demote.ranks[i] = true end
	if Rules.Add(demote, guildKey) then made[#made + 1] = demote end

	local kick = {
		action = KICK,
		name = L["RULE_DEFAULT_KICK"],
		inactiveFor = { value = Get("roster.kickAfterDays"), unit = "day" },
		-- The grace period, carried across as a rule rather than a setting.
		inGuildFor = { value = Get("roster.kickGraceDays"), unit = "day" },
	}
	-- And the level ceiling, which until 2.5.16 nothing read at all.
	local ceiling = Get("roster.kickMaxLevel") or 0
	if ceiling > 0 then kick.levels = { min = 1, max = ceiling } end
	if Rules.Add(kick, guildKey) then made[#made + 1] = kick end

	return made
end

--- A rank's name from the client, or its index as text when the client has
--- no name for it. Names everywhere an operator reads; indexes are the
--- addon's business (Guides/AddonEcosystem.md §2a.1).
function Rules.RankName(index)
	if type(index) ~= "number" then return "?" end
	return GK.API.GuildControlGetRankName(index + 1) or tostring(index)
end

--- One line describing a rule, for chat and for the rule list.
function Rules.Describe(rule)
	local parts = {}
	if rule.lost then
		-- held: the ranks it was written for, by name, one of which the guild no longer has
		if rule.lost.to then parts[1] = format(L["RULE_TO_RANK"], rule.lost.to) end
		if rule.lost.from then parts[#parts + 1] = format(L["RULE_FROM_RANKS"], table.concat(rule.lost.from, ", ")) end
		parts[#parts + 1] = #rule.lost.missing > 0
			and format(L["RULE_RANK_GONE"], table.concat(rule.lost.missing, ", ")) or L["RULE_RANK_DOUBT"]
	elseif rule.toRank then
		parts[#parts + 1] = format(L["RULE_TO_RANK"], Rules.RankName(rule.toRank))
	end
	if not rule.lost and rule.ranks and next(rule.ranks) then
		local from = {}
		for rankIndex in pairs(rule.ranks) do from[#from + 1] = rankIndex end
		table.sort(from)
		for i = 1, #from do from[i] = Rules.RankName(from[i]) end
		parts[#parts + 1] = format(L["RULE_FROM_RANKS"], table.concat(from, ", "))
	end
	local function addSpan(key, span)
		local days = Rules.Days(span)
		if days then parts[#parts + 1] = format(L[key], math.floor(days)) end
	end
	addSpan("RULE_DESC_AT_RANK", rule.atRankFor)
	addSpan("RULE_DESC_IN_GUILD", rule.inGuildFor)
	addSpan("RULE_DESC_INACTIVE", rule.inactiveFor)
	addSpan("RULE_DESC_ACTIVE", rule.activeWithin)
	if rule.levels then
		parts[#parts + 1] = format(L["RULE_DESC_LEVELS"], rule.levels.min, rule.levels.max)
	end
	if rule.requireText and rule.requireText.emptyOnly then
		parts[#parts + 1] = L["RULE_DESC_EMPTY_NOTE"]
	elseif rule.requireText and rule.requireText.text ~= "" then
		parts[#parts + 1] = format(L["RULE_DESC_NEEDS_NOTE"], rule.requireText.text)
	end
	if rule.ignoreText and rule.ignoreText.text ~= "" then
		parts[#parts + 1] = format(L["RULE_DESC_SKIPS_NOTE"], rule.ignoreText.text)
	end
	if rule.inDiscord then parts[#parts + 1] = L["RULE_DESC_IN_DISCORD"] end
	if rule.claimed then parts[#parts + 1] = L["RULE_DESC_CLAIMED"] end
	if rule.website then
		parts[#parts + 1] = rule.website.live and L["RULE_DESC_WEBSITE"] or L["RULE_DESC_WEBSITE_LATER"]
	end
	local addons = Rules.Days(rule.addonsFor)
	if addons then
		parts[#parts + 1] = format(rule.addonsFor.live and L["RULE_DESC_ADDONS"] or L["RULE_DESC_ADDONS_LATER"],
			math.floor(addons))
	end
	return table.concat(parts, ", ")
end

-- ---------------------------------------------------------------------------
-- The Forever ladder (2.6.0)
-- ---------------------------------------------------------------------------
-- The guild lead, 2026-11-21, for Blades of Law on Forever. Written down in
-- full, with his words, in Forever/GUILD-RANKS.md; this is the same ladder as
-- rules. Ranks by NAME, resolved against the guild's own rank list when it is
-- installed, so it lands on Familiar wherever Familiar is -- and is refused in
-- a guild without these ranks rather than guessed onto whatever is at index 6.
--
-- INSTALLED ONCE, SEEN AND UNDONE. Installing keeps a copy of the rules it
-- replaced, the date and the version; the Roster Rules page says it is
-- installed and offers Undo, which puts that copy back. His own "Remove
-- Familiars" rule keeps its id and becomes 5 days (he said 5; it was 7).

Rules.LADDER_VERSION = "forever-2026-11-21"

local function Span(n, unit) return { value = n, unit = unit or "day" } end

--- The ladder, rank names in place of indexes.
function Rules.ForeverLadder()
	return {
		{ action = KICK, name = "Remove Familiars", from = "Familiar", inactiveFor = Span(5) },
		{ action = KICK, name = "Remove Neophytes", from = "Neophyte", inactiveFor = Span(10) },
		{ action = PROMOTE, name = "Familiar to Neophyte", from = "Familiar", to = "Neophyte",
		  inGuildFor = Span(5) },
		{ action = PROMOTE, name = "Neophyte to Acolyte", from = "Neophyte", to = "Acolyte",
		  inGuildFor = Span(10), inDiscord = true, claimed = true },
		{ action = PROMOTE, name = "Acolyte to Adept", from = "Acolyte", to = "Adept",
		  inGuildFor = Span(30), inDiscord = true, claimed = true, levels = "max",
		  website = { live = false } },
		{ action = PROMOTE, name = "Adept to Knight", from = "Adept", to = "Knight",
		  inGuildFor = Span(3, "month"), inDiscord = true, claimed = true, levels = "max",
		  website = { live = false }, addonsFor = { value = 10, unit = "day", live = false } },
	}
end

--- The guild's rank indexes by lowercased name, from the client.
local function RankIndexes()
	local out = {}
	-- Asked of a client that may not answer yet (or, in a stub, at all): no
	-- ranks is "the ladder does not fit", never an error on a page.
	local ok, count = pcall(GK.API.GuildControlGetNumRanks)
	count = ok and tonumber(count) or 0
	for i = 1, count do
		local name = GK.API.GuildControlGetRankName(i)
		if name then out[name:lower()] = i - 1 end
	end
	return out
end

--- The ladder as rule tables for this guild, or nil plus the rank it lacks.
function Rules.LadderRules()
	local index = RankIndexes()
	local out = {}
	for _, spec in ipairs(Rules.ForeverLadder()) do
		local from = index[spec.from:lower()]
		if not from then return nil, spec.from end
		local rule = { action = spec.action, name = spec.name, ranks = { [from] = true }, enabled = true }
		if spec.to then
			rule.toRank = index[spec.to:lower()]
			if not rule.toRank then return nil, spec.to end
		end
		for _, key in ipairs({ "inactiveFor", "inGuildFor", "addonsFor", "website" }) do
			if spec[key] then rule[key] = GK.Schema.Copy(spec[key]) end
		end
		rule.inDiscord, rule.claimed = spec.inDiscord, spec.claimed
		if spec.levels == "max" then
			local cap = GK.MaxLevel()
			rule.levels = { min = cap, max = cap }
		end
		out[#out + 1] = rule
	end
	return out
end

--- Whether the ladder is installed here: the record, or nil.
function Rules.Ladder(guildKey)
	local _, store = Rules.All(guildKey)
	return store and store.ladder or nil
end

--- Installs the Forever ladder. A rule of the same action and source rank as
--- one of the ladder's -- his "Remove Familiars" -- is updated in place and
--- keeps its id; everything else is left as it was. Returns the record, or
--- false plus a reason.
function Rules.InstallLadder(guildKey, now)
	local list, store = Rules.All(guildKey)
	if not list or not store then return false, L["ROSTER_NO_GUILD"] end
	if store.ladder then return false, L["LADDER_ALREADY"] end
	local wanted, missing = Rules.LadderRules()
	if not wanted then return false, format(L["LADDER_NO_RANK"], missing) end
	local may, wait = GK.RankOrder.MayWrite(store, guildKey)
	if not may then return false, wait end
	for _, rule in ipairs(wanted) do
		local ok, why = Rules.Check(rule)
		if not ok then return false, why end
	end

	local before = GK.Schema.Copy(list)
	local made, kept = 0, 0
	for _, rule in ipairs(wanted) do
		local from = next(rule.ranks)
		local same
		for i = 1, #list do
			local other = list[i]
			if other.action == rule.action and other.ranks and other.ranks[from]
				and next(other.ranks, next(other.ranks)) == nil
				and (other.toRank == rule.toRank) then
				same = i
				break
			end
		end
		if same then
			rule.id = list[same].id
			list[same] = rule
			kept = kept + 1
		else
			rule.id = store.nextId
			store.nextId = store.nextId + 1
			list[#list + 1] = rule
			made = made + 1
		end
	end
	store.sent = nil
	store.ladder = { version = Rules.LADDER_VERSION, at = now or GK.Now(), before = before,
	                 made = made, kept = kept }
	Rules.Changed(KICK)
	Rules.Changed(PROMOTE)
	return store.ladder
end

--- Puts back the rules the ladder replaced. Returns true, or false plus a reason.
function Rules.UndoLadder(guildKey)
	local list, store = Rules.All(guildKey)
	if not list or not store then return false, L["ROSTER_NO_GUILD"] end
	if not store.ladder then return false, L["LADDER_NOT_INSTALLED"] end
	local may, wait = GK.RankOrder.MayWrite(store, guildKey)
	if not may then return false, wait end
	local before = store.ladder.before or {}
	for i = #list, 1, -1 do list[i] = nil end
	for i = 1, #before do list[i] = GK.Schema.Copy(before[i]) end
	store.ladder, store.sent = nil, nil
	-- every action: the copy put back holds demote rules too, and a rule written since is gone (round 2)
	Rules.Changed(KICK)
	Rules.Changed(PROMOTE)
	Rules.Changed(DEMOTE)
	return true
end

--- Whether this guild could take the ladder: every rank it names exists.
function Rules.LadderFits()
	local rules = Rules.LadderRules()
	return rules ~= nil
end

--- The install the v35 -> v36 migration asked for, once the client knows the
--- guild's ranks. Says so in chat, with how to undo it. Returns the record or nil.
function Rules.InstallPending(guildKey, now)
	local _, store = Rules.All(guildKey)
	if not store or not store.ladderPending then return nil end
	if not Rules.LadderFits() then return nil end
	store.ladderPending = nil
	local record = Rules.InstallLadder(guildKey, now)
	if record then GK.Print(L["LADDER_INSTALLED"], record.kept + record.made) end
	return record or nil
end

function Rules:OnEnable()
	GK.On("GUILD_ROSTER_UPDATE", function() Rules.InstallPending() end)
end
