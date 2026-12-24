select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Roster/Policy.lua" -- stamp
-- Policy.lua
-- Layer: roster. Configuration plus one member, in; one verdict, out.
--
-- Pure. It reads no API and changes no state -- the client is sampled once by
-- Policy.Context() and handed in -- so every rule here can be exercised
-- without a game running, which for a module that decides who gets removed
-- from a guild is not merely a convenience.
--
-- WHAT THE CLIENT ALLOWS, reproduced rather than invented. Blizzard's own
-- roster gates its three buttons in Blizzard_Communities/GuildRoster.lua:
--
--     local canPromote = CanGuildPromote() and rankOrder > myRankOrder + 1
--     local canDemote  = CanGuildDemote() and rankOrder < maxRankOrder
--                        and rankOrder > myRankOrder
--     RemoveButton:SetEnabled(CanGuildRemove() and rankOrder > myRankOrder)
--
-- All three comparisons are STRICT, and the extra +1 on promote is not a typo:
-- promoting somebody one step must still leave them below you. Blizzard's
-- numbers are 1-based `guildRankOrder`; GetGuildRosterInfo gives a 0-based
-- `rankIndex`. Differences survive the shift, so `rankIndex > myRankIndex + 1`
-- is the same test -- but `rankOrder < maxRankOrder` ("not already the lowest
-- rank") is an ABSOLUTE comparison and has to be rewritten as
-- `rankIndex < numRanks - 1`. Guides/AddonDevelopment.md §3.
--
-- Reproducing them matters because the server enforces none of it in the slash
-- command: /gpromote and /gdemote call straight through to C_GuildInfo with no
-- permission check in the handler (§1bg). A macro built without these tests
-- would be a list of silent server refusals.

local _, GK = ...
local L = GK.L

local Policy = GK.NewModule("Policy", "roster")

local PROMOTE, DEMOTE, KICK, HOLD = "promote", "demote", "kick", "hold"
Policy.PROMOTE, Policy.DEMOTE, Policy.KICK, Policy.HOLD = PROMOTE, DEMOTE, KICK, HOLD

-- THE FIVE STANDINGS. Every member is in exactly one, against the policy, and
-- every verdict names which (USE-CASES.md §0). "hold" above is what the LOOP
-- sees -- nothing acts on it -- and it covers three different situations that
-- an operator needs told apart:
--
--   held      a rule would apply but cannot be judged: a floored date, a
--             contradiction between rules, presence known only through the
--             companion app. The answer is "wait, or go and look".
--   excluded  out of reach by design: the rank gate, an exemption, the
--             operator themself, no permission. The answer is "that is the
--             policy, or the client, and it is working".
--   quiet     nothing applies. The nearest rule and why it did not match.
--
-- A list that showed only the positives would have thrown these away, which
-- is exactly why a competitor's empty queue cannot say why it is empty
-- (Guides/AddonEcosystem.md §2a.1). `acting` is not decided here: it is the
-- batch currently in a macro, which Roster/Roster.lua overlays.
local PROPOSED, HELD, EXCLUDED, QUIET, ACTING =
	"proposed", "held", "excluded", "quiet", "acting"
Policy.PROPOSED, Policy.HELD, Policy.EXCLUDED, Policy.QUIET, Policy.ACTING =
	PROPOSED, HELD, EXCLUDED, QUIET, ACTING
Policy.STANDINGS = { ACTING, PROPOSED, HELD, EXCLUDED, QUIET }

-- the order the actions are tried in, and no rules at all, kept so that `Policy.Evaluate` makes no table for either (round 23)
local ACTION_ORDER = { KICK, DEMOTE, PROMOTE }
local NO_RULES = {}

local function Verdict(action, reason, ...)
	return { action = action,
	         standing = action == HOLD and QUIET or PROPOSED,
	         reason = select("#", ...) > 0 and format(reason, ...) or reason }
end

--- Marks a verdict with its standing and, where one applies, the action it
--- is a standing FOR. An exemption excludes from all three actions and
--- carries none; a rank-gated match is excluded from the one that matched.
local function Standing(verdict, standing, forAction)
	verdict.standing = standing
	verdict.forAction = forAction
	return verdict
end

-- ---------------------------------------------------------------------------
-- Per-guild rules
-- ---------------------------------------------------------------------------
-- RANK-VALUED SETTINGS DO NOT TRAVEL. "Rank 3" is Raider in one guild and
-- Officer in the next, so a rank stored globally silently re-targets the moment
-- the player joins a second guild -- and what it re-targets is a KICK. Day
-- thresholds are a policy and do travel; those live in Config with the rest.
--
-- The same split Retail/Addons/GuildPrune arrived at, for the same reason.

local DEFAULT_RULES = {
	exemptRanks = {},
	exemptNames = {},
}

--- The rules for one guild, created on first use.
function Policy.Rules(guildKey)
	local bucket = GK.Ledger.Bucket(guildKey or GK.Ledger.GuildKey())
	if not bucket then return nil end
	local rules = bucket.rules
	if not rules then
		rules = GK.Schema.Copy(DEFAULT_RULES)
		bucket.rules = rules
	end
	rules.exemptRanks = rules.exemptRanks or {}
	rules.exemptNames = rules.exemptNames or {}
	return rules
end

Policy.DEFAULT_RULES = DEFAULT_RULES

--- Adds or removes an exemption. `kind` is "ranks" or anything else for names.
---
--- Names are stored lowercased and SHORT. The roster addresses a same-realm
--- member without a suffix and a connected-realm member with one, so a list
--- keyed on the full name protects one form and not the other -- and the form
--- it fails to protect is the one that gets kicked.
---
--- A NAMED exemption carries a reason and, optionally, an expiry. Sparing one
--- member from a policy is itself a policy decision, and one with no record is
--- how a ledger and a rule set silently diverge (USE-CASES.md UC-A6). `detail`
--- is `{ reason = text, until = epoch }`; either may be nil. Older entries are
--- a bare `true` and still count.
function Policy.SetExempt(kind, value, exempt, guildKey, detail)
	local rules = Policy.Rules(guildKey)
	if not rules then return false end

	if kind == "ranks" then
		if type(value) ~= "number" then return false end
		rules.exemptRanks[value] = exempt and true or nil
		rules.sent = nil
		if GK.Roster and GK.Roster.InvalidateReadyCounts then GK.Roster.InvalidateReadyCounts() end
		return true
	end

	if type(value) ~= "string" or value == "" then return false end
	local short = GK.SplitFullName(value)
	if not short then return false end
	rules.sent = nil
	if not exempt then
		rules.exemptNames[short:lower()] = nil
		if GK.Roster and GK.Roster.InvalidateReadyCounts then GK.Roster.InvalidateReadyCounts() end
		return true
	end
	local entry = { since = GK.Now() }
	if type(detail) == "table" then
		if type(detail.reason) == "string" and detail.reason ~= "" then
			entry.reason = detail.reason
		end
		if type(detail["until"]) == "number" then entry["until"] = detail["until"] end
	end
	rules.exemptNames[short:lower()] = entry
	if GK.Roster and GK.Roster.InvalidateReadyCounts then GK.Roster.InvalidateReadyCounts() end
	return true
end

--- The exemption on a name, or nil. A lapsed one is nil: an until-date that
--- has passed means the member is back under the policy, and nothing here
--- deletes the entry, so the record of WHY they were spared survives.
function Policy.Exemption(rules, name, now)
	local entry = rules and rules.exemptNames[(name or ""):lower()]
	if not entry then return nil end
	if entry == true then return { legacy = true } end
	if entry["until"] and entry["until"] <= (now or GK.Now()) then return nil end
	return entry
end

local function IsExemptName(rules, record, now)
	return Policy.Exemption(rules, record.name, now)
end

--- The kick-exceptions file's line for a member, or nil (2.9.3).
---
--- The retired GuildKeeper_GM's Data/KickExceptions.lua is a hand-written list of people never to remove. It is read
--- here only until its rows are in the in-game store (Data/Lead.lua ImportExceptions), which is then the one copy.
--- Read on every call, so a test (or a /reload after an edit) sees the file as
--- it is. Matched without case and without the "-Realm" ending: the roster
--- shows a same-realm member bare and a connected-realm one with a suffix,
--- and a list that protected one form only would fail on the other -- the
--- same reasoning as the named exemptions above. Forever names have spaces
--- but never a hyphen, so the last "-..." is always the realm. Returns
--- `{ name, added, reason }` from the file's line.
local function ExceptionKey(name)
	if type(name) ~= "string" then return nil end
	name = name:gsub("^%s+", ""):gsub("%s+$", ""):gsub("%-[^%-]*$", "")
	if name == "" then return nil end
	return name:lower()
end
Policy.ExceptionKey = ExceptionKey

--- Every readable line of the file, in its order, as `{ name, added, reason }`.
--- A malformed line is left out rather than raising: the file is edited by
--- hand, and an error here would stop the addon loading at all.
function Policy.KickExceptions()
	local out = {}
	local list = GK.KickExceptions
	if type(list) ~= "table" then list = {} end
	-- a helper's GuildKeeper also has the guild lead's exceptions, from the roster setup (3.0.0)
	if GK.Helper then
		local merged = {}
		for _, row in ipairs(list) do merged[#merged + 1] = row end
		for _, row in ipairs(GK.Helper.KickExceptions()) do merged[#merged + 1] = row end
		list = merged
	end
	local seen = {}
	for _, row in ipairs(list) do
		if type(row) == "table" and ExceptionKey(row[1]) then
			-- a helper's row carries the end of a timed exception and where it came from (3.1.0-build.6): past its
			-- end it no longer protects
			local expiresAt = tonumber(row[4]) or 0
			-- a removal synced from the officers AFTER the setup was taken in beats that setup's line for the same
			-- person; an older one never does (the line may be from the guild lead's own file, which no removal reaches)
			local origin = type(row[5]) == "string" and row[5] or "file"
			local takenAt = tonumber(row[6]) or 0
			local stored = origin == "setup" and GK.Exceptions and GK.Exceptions.Get and GK.Exceptions.Get(row[1]) or nil
			local removedHere = stored ~= nil and stored.removed == true and (stored.updatedAt or 0) > takenAt
			if (expiresAt == 0 or GK.Now() < expiresAt) and not removedHere then
				seen[ExceptionKey(row[1])] = true
				out[#out + 1] = {
					name = (row[1]:gsub("^%s+", ""):gsub("%s+$", "")),
					added = type(row[2]) == "string" and row[2] or nil,
					reason = type(row[3]) == "string" and row[3] ~= "" and row[3] or nil,
					expiresAt = expiresAt > 0 and expiresAt or nil,
					origin = origin,
				}
			end
		end
	end
	-- The exceptions added in game (3.1.0-build.6, Core/Exceptions.lua), live ones only: one that has ended or been
	-- removed stops matching here, so every reader stops protecting the person at once. The file wins a name both
	-- hold (it is permanent and edited only by hand).
	local exceptions = GK.Exceptions
	if exceptions and exceptions.Active then
		for _, rec in ipairs(exceptions.Active(GK.Now())) do
			if not seen[rec.key] then
				seen[rec.key] = true
				out[#out + 1] = {
					name = rec.name,
					added = date("%Y-%m-%d", rec.addedAt),
					reason = rec.reason,
					expiresAt = rec.expiresAt > 0 and rec.expiresAt or nil,
					addedBy = rec.addedBy,
					origin = "game",
				}
			end
		end
	end
	return out
end

-- One merged list for the length of a rules pass (3.1.0-build.6): the pass asks about every member, and building the
-- list reads the file, a helper's setup and the in-game store. Outside a pass every call reads them afresh.
local exceptionCache

--- Forgets the merged list (the store and a new setup call this; a pass also drops it when it ends).
function Policy.InvalidateExceptions()
	exceptionCache = nil
end

--- Runs `fn(...)` with the merged kick exceptions built once for the whole call (round 12, 17 Dec 2026): a loop that asks
--- Policy.KickException about every member outside a rules pass otherwise rebuilt the merged list, from the file, a helper's
--- setup and the in-game store, for every member (900 times a roster update on the Remove page). Nests inside a pass or
--- another batch, and drops the list when the outermost call ends, even on an error. Returns the first three things `fn` returns.
function Policy.Batch(fn, ...)
	if exceptionCache ~= nil then return fn(...) end
	exceptionCache = {}
	local ok, a, b, c = pcall(fn, ...)
	exceptionCache = nil
	if not ok then error(a, 0) end
	return a, b, c
end

local function ExceptionIndex()
	local index = {}
	for _, entry in ipairs(Policy.KickExceptions()) do
		local k = ExceptionKey(entry.name)
		if k and not index[k] then index[k] = entry end
	end
	return index
end

--- The exception rule (Roster/ExceptionRules.lua) that spares a census record now, as a kick-exceptions entry
--- (`origin = "rule"`, `rule` = the rule), or nil.
function Policy.RuleException(record, now)
	local rules = GK.ExceptionRules
	if not (rules and type(record) == "table") then return nil end
	now = now or GK.Now()
	local rule
	if exceptionCache and rules.SparesFrom then
		-- the rules in force are listed once for the pass (round 23): `Active` copies and sorts the saved rules, and the
		-- pass asked it about every member; with none in force there is nothing to remember per member either
		local active = exceptionCache.active
		if not active then
			active = rules.Active(now)
			exceptionCache.active = active
		end
		if #active == 0 then return nil end
		exceptionCache.rules = exceptionCache.rules or {}
		local k = record.fullName or record.name
		local hit = k and exceptionCache.rules[k]
		if hit == nil then
			rule = rules.SparesFrom(active, record, now)
			if k then exceptionCache.rules[k] = rule or false end
		else
			rule = hit or nil
		end
	elseif exceptionCache then
		exceptionCache.rules = exceptionCache.rules or {}
		local k = record.fullName or record.name
		local hit = k and exceptionCache.rules[k]
		if hit == nil then
			rule = rules.Spares(record, now)
			if k then exceptionCache.rules[k] = rule or false end
		else
			rule = hit or nil
		end
	else
		rule = rules.Spares(record, now)
	end
	if not rule then return nil end
	return {
		name = record.name or record.fullName,
		reason = rule.reason,
		rule = rule,
		expiresAt = (rule.ends or 0) > 0 and rule.ends or nil,
		addedBy = rule.addedBy,
		origin = "rule",
	}
end

--- The census record for a name: a current member, else the latest departed one of that name (whose last known
--- class, level and rank the exception rules still read, so a re-invite block honours them).
local function RecordFor(name)
	local census = GK.Census
	if not (census and census.Find) then return nil end
	local record = census.Find(name)
	if record then return record end
	local key = ExceptionKey(name)
	for _, rec in ipairs(census.Departed and census.Departed() or {}) do
		if ExceptionKey(rec.fullName or rec.name) == key then return rec end
	end
	return nil
end

--- The kick exception for a name, or nil: a line of the file, a helper's setup or the in-game list first, then an
--- exception rule that spares the member of that name. `record` (optional) is the census record, when the caller has it.
function Policy.KickException(name, record)
	local key = ExceptionKey(name or (record and (record.fullName or record.name)))
	if not key then return nil end
	local entry
	if exceptionCache then
		if not exceptionCache.index then exceptionCache.index = ExceptionIndex() end
		entry = exceptionCache.index[key]
	else
		entry = ExceptionIndex()[key]
	end
	if entry then return entry end
	if not GK.ExceptionRules then return nil end
	return Policy.RuleException(record or RecordFor(name))
end

--- Every census member (current and departed) an exception rule spares now, as kick-exceptions entries.
function Policy.RuleExceptions(now)
	local out = {}
	if not (GK.ExceptionRules and GK.Census) then return out end
	now = now or GK.Now()
	if #GK.ExceptionRules.Active(now) == 0 then return out end
	for _, list in ipairs({ GK.Census.Current(), GK.Census.Departed() }) do
		for _, record in ipairs(list) do
			local entry = Policy.RuleException(record, now)
			if entry then out[#out + 1] = entry end
		end
	end
	return out
end

--- "on the kick exceptions list (asked by mail)", for a verdict or a refusal.
function Policy.KickExceptionText(entry)
	local text
	if entry and entry.origin == "rule" and entry.rule then
		-- spared by an exception rule: which one, and its reason (3.2.1)
		text = entry.reason and format(L["ROSTER_KICK_EXCEPTION_RULE_WHY"], entry.rule.name, entry.reason)
			or format(L["ROSTER_KICK_EXCEPTION_RULE"], entry.rule.name)
	elseif entry and entry.reason then
		text = format(L["ROSTER_KICK_EXCEPTION_WHY"], entry.reason)
	else
		text = L["ROSTER_KICK_EXCEPTION"]
	end
	-- a timed one says how long it has left (3.1.0-build.6)
	if entry and entry.expiresAt and GK.Exceptions then
		text = text .. " " .. format(L["EXEMPT_UNTIL_SUFFIX"], GK.Exceptions.LeftText(entry, GK.Now()))
	end
	return text
end

local function IsExemptRank(rules, record)
	return rules.exemptRanks[record.rankIndex or -1] == true
end

-- ---------------------------------------------------------------------------
-- The client, sampled once
-- ---------------------------------------------------------------------------

--- Everything the rules need to know about the client, read in one place.
---
--- Sampled rather than queried per member for two reasons. A pass over four
--- hundred members would otherwise make four hundred identical permission
--- calls; and, more importantly, a permission that changed halfway through a
--- pass would produce a verdict list that was never true all at once.
function Policy.Context(guildKey, now)
	local me = GK.API.UnitName("player")
	local myRankIndex = nil

	local total = GK.API.GetNumGuildMembers() or 0
	for i = 1, total do
		local name, _, rankIndex = GK.API.GetGuildRosterInfo(i)
		if name and GK.SplitFullName(name) == me then
			myRankIndex = rankIndex or 0
			break
		end
	end

	return {
		now = now or GK.Now(),
		selfName = me,
		-- Nil, not zero, when the sweep did not find us. Zero is the GUILD
		-- MASTER's rank index, so defaulting to it would silently grant every
		-- permission comparison in this file.
		myRankIndex = myRankIndex,
		numRanks = GK.API.GuildControlGetNumRanks() or 0,
		canPromote = GK.API.CanGuildPromote() and true or false,
		canDemote = GK.API.CanGuildDemote() and true or false,
		canRemove = GK.API.CanGuildRemove() and true or false,
		rules = Policy.Rules(guildKey),
		-- the guild's ranks by number and by name: a census record read before the ranks changed is not judged (Matches)
		rankNames = GK.RankOrder.Live(),
		rankIndexes = GK.RankOrder.Index(GK.RankOrder.Live()),
		-- Sampled once, alongside the permissions, and for the same reason: a
		-- pass that re-read the rules per member could produce a verdict list
		-- that was never true all at once.
		ruleSets = {
			[PROMOTE] = GK.Rules.For(PROMOTE, guildKey),
			[DEMOTE] = GK.Rules.For(DEMOTE, guildKey),
			[KICK] = GK.Rules.For(KICK, guildKey),
		},
		-- The settings every verdict reads, sampled here for the same reason and so that a pass over 900 members does
		-- not read them 2,700 times and more (round 15, 17 Dec 2026). A context built by hand without this table reads
		-- each setting when it is asked, as before.
		config = {
			enabled = {
				[PROMOTE] = GK.Config.Get("roster." .. PROMOTE .. "Enabled"),
				[DEMOTE] = GK.Config.Get("roster." .. DEMOTE .. "Enabled"),
				[KICK] = GK.Config.Get("roster." .. KICK .. "Enabled"),
			},
			keepTag = GK.Config.Get("roster.keepTag"),
			scanOfficerNotes = GK.Config.Get("roster.scanOfficerNotes"),
		},
	}
end

-- ---------------------------------------------------------------------------
-- The rules
-- ---------------------------------------------------------------------------

--- Substring, case-insensitive, and PLAIN rather than a pattern, so a tag
--- containing a magic character still matches itself.
local function NoteCarriesTag(record, tag, includeOfficer)
	if type(tag) ~= "string" or tag == "" then return false end
	local needle = tag:lower()
	if (record.publicNote or ""):lower():find(needle, 1, true) then return true end
	if includeOfficer and (record.officerNote or ""):lower():find(needle, 1, true) then
		return true
	end
	return false
end

Policy.NoteCarriesTag = NoteCarriesTag

--- Whether the client would permit this action against this member.
---
--- Returns false plus the reason, so a held verdict can say "your rank cannot
--- do that" instead of presenting a shorter list with no explanation. §11b.
---
--- `toRank` (optional) is where a rule takes them (round 2, 2026-12-05): a promotion of several steps must end
--- below you too, or the macro's last presses are refused by the server and the run is still reported done.
function Policy.Permits(action, record, context, toRank)
	local mine = context.myRankIndex
	if not mine then return false, L["ROSTER_NO_SELF_RANK"] end

	local theirs = record.rankIndex or 0

	if action == KICK then
		if not context.canRemove then return false, L["ROSTER_CANNOT_REMOVE"] end
		if theirs <= mine then return false, L["ROSTER_RANK_TOO_HIGH"] end
		return true
	end

	if action == PROMOTE then
		if not context.canPromote then return false, L["ROSTER_CANNOT_PROMOTE"] end
		-- The +1. Promoting them one step must still leave them below you.
		if theirs <= mine + 1 then return false, L["ROSTER_RANK_TOO_HIGH"] end
		if type(toRank) == "number" and toRank <= mine then return false, L["ROSTER_RANK_TOO_HIGH"] end
		return true
	end

	if action == DEMOTE then
		if not context.canDemote then return false, L["ROSTER_CANNOT_DEMOTE"] end
		if theirs <= mine then return false, L["ROSTER_RANK_TOO_HIGH"] end
		-- Already at the bottom. A numRanks of 0 means GuildControl has not
		-- answered yet, and an unknown floor is not a licence to demote past
		-- one -- so the test is skipped only when the number is real.
		if context.numRanks > 0 and theirs >= context.numRanks - 1 then
			return false, L["ROSTER_ALREADY_LOWEST"]
		end
		local floor = context.rules and context.rules.demoteFloorRank
		if floor and theirs >= floor then return false, L["ROSTER_AT_FLOOR"] end
		return true
	end

	return false, L["ROSTER_NO_RULE"]
end

-- ---------------------------------------------------------------------------
-- Matching one rule
-- ---------------------------------------------------------------------------

--- Whether a graded quantity is known to reach a lower bound.
---
--- THREE OUTCOMES, NOT TWO, and the third is the point. A floored value that
--- already clears the bound is settled -- "in the guild at least 200 days"
--- satisfies 30 whatever the truth above it is. A floored value BELOW the bound
--- settles nothing: they may have been here a decade. Returning false there
--- would read as "has not been here long enough", which is a claim the census
--- cannot support.
---
--- Nothing acts on `nil`, so unknown and unmet behave identically at the point
--- of decision. They are still distinguished, because the REASON reaches the
--- operator and "not long enough" and "not known well enough" call for
--- different responses -- wait, versus go and look.
local function Reaches(value, floored, required)
	if not value then return nil end
	if value >= required then return true end
	if floored then return nil end
	return false
end

Policy.Reaches = Reaches

local function NoteText(record, criterion)
	local parts = {}
	if criterion.public ~= false then parts[#parts + 1] = record.publicNote or "" end
	if criterion.officer then parts[#parts + 1] = record.officerNote or "" end
	return table.concat(parts, "\n"):lower()
end

--- The criteria read from outside the game (2.6.0): the Discord, the
--- website, the guild addons. Same three returns as Policy.Matches.
---
--- THE DISCORD is known only through a claim: Discord does not know game
--- characters, so a character nobody has claimed cannot be placed in the
--- Discord or out of it -- and his words were "if they havent told anyone
--- about their char in discord no promotion" (Data/DiscordClaims.lua). No
--- claims file at all is "cannot tell", not "no": MechaBot has not written
--- one yet, which is not the member's doing.
---
--- THE WEBSITE AND THE ADDONS are written before their data exists.
--- Switched off ("later") they are skipped, and the rule's description says
--- they wait. Switched on with nothing to read, they hold rather than
--- refuse -- "not known", the same as a floored date.
function Policy.Outside(rule, record)
	if rule.inDiscord or rule.claimed then
		local Claims = GK.DiscordClaims
		if not (Claims and Claims.Loaded()) then return false, L["RULE_NO_CLAIMS_FILE"], true end
		local claim = Claims.For(record)
		if not claim then return false, L["RULE_NOT_CLAIMED"] end
		if rule.inDiscord and claim.inServer == false then return false, L["RULE_NOT_IN_DISCORD"] end
	end
	if rule.website and rule.website.live then
		return false, L["RULE_NO_WEBSITE_DATA"], true
	end
	if rule.addonsFor and rule.addonsFor.live then
		return false, L["RULE_NO_ADDON_DATA"], true
	end
	return true
end

--- Whether a member already holds the rule's target rank or is past it. A target rank is a direction, whatever the source
--- ranks: with "all ranks" a promotion to rank 4 also matched ranks 2 and 4, and moved them up from there.
--- (Rules.Validate asks the same of source ranks that are named.)
local function PastTarget(rule, rank)
	local to = rule.toRank
	if not to then return false end
	if rule.action == PROMOTE then return rank <= to end
	return rule.action == DEMOTE and rank >= to
end

-- One check per kind of condition, in the order Policy.Matches asks them. Each returns Policy.Matches' own three
-- values: true when the rule does not ask or the member passes, else false, the reason, and whether it is "cannot tell".

local function LevelFits(rule, record)
	if rule.levels then
		local level = record.level or 0
		if level < rule.levels.min or level > rule.levels.max then
			return false, format(L["RULE_LEVEL_OUT"], rule.levels.min, rule.levels.max)
		end
	end
	return true
end

local function PresenceFits(rule, record, context)
	if not (rule.inactiveFor or rule.activeWithin) then return true end
	local Days = GK.Rules.Days
	-- ONLINE VIA THE COMPANION APP IS NOT ACTIVITY, AND IT IS NOT INACTIVITY
	-- EITHER. The client reports an app-connected member as online and
	-- GetGuildRosterLastOnline then reports nothing, so there is no figure for
	-- how long since they actually played -- the one number both timing
	-- criteria are written in terms of.
	--
	-- So this is UNKNOWN rather than either answer, and unknown satisfies
	-- neither: it cannot show they have been away long enough to remove, and it
	-- cannot show they have been present enough to promote. The same three-way
	-- treatment `Reaches` gives a floored date, for the same reason -- the
	-- alternative is picking whichever answer the code happens to fall into.
	local appOnly = record.isOnline and record.isMobile
	local idle = (record.isOnline and not record.isMobile) and 0
		or (GK.Census.OfflineDays(record, context.now) or 0)

	if rule.inactiveFor then
		if appOnly then return false, L["RULE_APP_ONLY"], true end
		local needed = Days(rule.inactiveFor)
		if idle < needed then
			return false, format(L["RULE_TOO_ACTIVE"], math.floor(idle), math.floor(needed))
		end
	end

	if rule.activeWithin then
		if appOnly then return false, L["RULE_APP_ONLY"], true end
		local within = Days(rule.activeWithin)
		if idle > within then
			return false, format(L["RULE_NOT_ACTIVE_ENOUGH"],
				math.floor(idle), math.floor(within))
		end
	end
	return true
end

local function TimeServedFits(rule, record, context)
	local Days = GK.Rules.Days
	if rule.inGuildFor then
		local needed = Days(rule.inGuildFor)
		local tenure, floored = GK.Census.TenureDays(record, context.now)
		local ok = Reaches(tenure, floored, needed)
		-- the removal's words are about removing; a promotion or demotion held the same way says what is missing and
		-- where it comes from (9 Dec 2026: an officer's promote rule held all 730 Neophytes with no reason shown)
		if ok == nil then
			return false, rule.action == KICK and L["ROSTER_TENURE_UNCERTAIN"] or L["RULE_TENURE_UNCERTAIN"], true
		end
		if not ok then
			return false, format(L["RULE_TOO_NEW_GUILD"],
				math.floor(tenure or 0), math.floor(needed))
		end
	end

	if rule.atRankFor then
		local needed = Days(rule.atRankFor)
		local held, floored = GK.Census.RankDays(record, context.now)
		local ok = Reaches(held, floored, needed)
		if ok == nil then return false, L["RULE_RANK_DATE_UNCERTAIN"], true end
		if not ok then
			return false, format(L["RULE_TOO_NEW_RANK"],
				math.floor(held or 0), math.floor(needed))
		end
	end
	return true
end

local function RepFits(rule, record)
	if rule.rep then
		local standing = record.repStanding
		if not standing then return false, L["RULE_NO_REP"], true end
		local op, want = rule.rep.op or ">=", rule.rep.standing or 0
		local ok = (op == ">=" and standing >= want)
			or (op == "<=" and standing <= want)
			or (op == "=" and standing == want)
		if not ok then return false, format(L["RULE_REP"], op, want) end
	end
	return true
end

local function NotesFit(rule, record)
	if rule.requireText and rule.requireText.text ~= "" then
		local haystack = NoteText(record, rule.requireText)
		if rule.requireText.emptyOnly then
			if haystack:gsub("%s", "") ~= "" then
				return false, L["RULE_NOTE_NOT_EMPTY"]
			end
		elseif not haystack:find(rule.requireText.text:lower(), 1, true) then
			return false, format(L["RULE_NOTE_MISSING"], rule.requireText.text)
		end
	end

	if rule.ignoreText and rule.ignoreText.text ~= "" then
		local haystack = NoteText(record, rule.ignoreText)
		if haystack:find(rule.ignoreText.text:lower(), 1, true) then
			return false, format(L["RULE_NOTE_EXCLUDES"], rule.ignoreText.text)
		end
	end
	return true
end

local CHECKS = { LevelFits, PresenceFits, TimeServedFits, Policy.Outside, RepFits, NotesFit }

--- Whether one rule matches one member.
---
--- Returns true, or false plus a localized reason naming the criterion that
--- refused. The reason is what makes a rule set debuggable: "no rule applies"
--- is unusable across a dozen rules, and "offline 12 days, needs 30" is not.
---
--- A THIRD RETURN, true when the refusal is "cannot tell" rather than "does
--- not": a floored date, app-only presence, an unread reputation. The loop
--- treats both the same -- nothing acts -- but the operator does not, and the
--- standing (held versus quiet) is decided from this flag.
function Policy.Matches(rule, record, context)
	-- A record whose number does not have its name in the guild was read before the ranks changed: which rank its member
	-- holds is known at the next roster read, not now.
	local names, name = context.rankNames, record.rankName
	if names and name and name ~= "" and names[record.rankIndex or -1] ~= name then
		return false, L["RULE_RANK_STALE"], true
	end
	-- Source ranks. A nil set means every rank.
	if (rule.ranks and not rule.ranks[record.rankIndex or -1]) or PastTarget(rule, record.rankIndex or 0) then
		return false, L["RULE_WRONG_RANK"]
	end
	for i = 1, #CHECKS do
		local ok, why, unsure = CHECKS[i](rule, record, context)
		if not ok then return false, why, unsure end
	end
	return true
end

-- ---------------------------------------------------------------------------
-- Evaluating a member against every rule
-- ---------------------------------------------------------------------------

--- How many rank steps this rule would move the member.
---
--- GRM shows this as "# Moves" and repeats the command that many times, which
--- is what makes a multi-rank ladder work in one press. Reproduced, because a
--- one-step-per-pass design makes a three-rank promotion take three logins and
--- three roster reads to confirm.
local function Moves(rule, record)
	if not rule.toRank then return 1 end
	local from = record.rankIndex or 0
	local delta = from - rule.toRank
	return delta < 0 and -delta or delta
end

Policy.Moves = Moves

--- The first removal rule that matches a member, or nil: the rule the
--- kick-exceptions file kept them from. Uncertain matches do not count; the
--- pass would not have removed them either.
local function SparingRule(record, context)
	for _, rule in ipairs(context.ruleSets[KICK] or {}) do
		if Policy.Matches(rule, record, context) then return rule end
	end
	return nil
end
Policy.SparingRule = SparingRule

--- Whom the kick-exceptions file kept off the removal list, for the pass's
--- summary (2.9.3): `{ rule = <the removal rule that matched>, exception =
--- <the file's line> }`, or nil when the file kept them from nothing -- not
--- listed, removal off, no removal rule matches, or already out of every
--- rule's reach for another reason (the keep tag, a named exemption, you).
function Policy.Spared(record, context)
	if not context.rules then return nil end
	local sampled = context.config
	local removalOn
	if sampled then removalOn = sampled.enabled[KICK] else removalOn = GK.Config.Get("roster.kickEnabled") end
	if not removalOn then return nil end
	local exception = Policy.KickException(record.name, record)
	if not exception then return nil end
	if Policy.ExclusionReason(record, context) then return nil end
	local rule = SparingRule(record, context)
	return rule and { rule = rule, exception = exception } or nil
end

--- Why a member is out of every rule's reach, or nil when they are not.
---
--- ONE FUNCTION FOR THE PASS AND THE DRY RUN. Evaluate and Trial both have to
--- honour the same exclusions -- the operator, the exempt names and ranks,
--- the keep tag, a departed record -- and two copies of that list is how a
--- dry run comes to propose somebody the real pass would spare.
function Policy.ExclusionReason(record, context)
	local Get = GK.Config.Get
	local rules = context.rules
	if record.left then return L["ROSTER_DEPARTED"] end

	-- You. A policy that can demote its own operator is one misconfiguration
	-- away from removing the rank needed to undo it.
	if record.name == context.selfName then return L["ROSTER_IS_YOU"] end

	local kept = IsExemptName(rules, record, context.now)
	if kept then
		local reason = kept.reason
			and format(L["ROSTER_EXEMPT_NAME_WHY"], kept.reason)
			or L["ROSTER_EXEMPT_NAME"]
		if kept["until"] then
			reason = reason .. " " ..
				format(L["ROSTER_EXEMPT_UNTIL"], date("%Y-%m-%d", kept["until"]))
		end
		return reason
	end
	if IsExemptRank(rules, record) then
		return format(L["ROSTER_EXEMPT_RANK"], record.rankName or "?")
	end

	local sampled = context.config
	local tag, officer
	if sampled then
		tag, officer = sampled.keepTag, sampled.scanOfficerNotes
	else
		tag, officer = Get("roster.keepTag"), Get("roster.scanOfficerNotes")
	end
	if NoteCarriesTag(record, tag, officer) then
		return format(L["ROSTER_KEEP_TAG"], tag)
	end
	return nil
end

--- Evaluates one member against the whole rule set.
---
--- PRECEDENCE between actions is unchanged and deliberate: kick is tested
--- before demote, because both are driven by inactivity and the ordinary shape
--- of a policy is "demote at thirty days, remove at ninety" -- testing demote
--- first would mean nobody was ever removed. Promotion is tested last because
--- it is the only one requiring the member to be ACTIVE, so it never contends.
---
--- WITHIN an action, a member matched by two rules with DIFFERENT targets is
--- held rather than resolved. First-match-wins would pick one silently, and the
--- operator would see a plausible list with no sign that the rule they were
--- relying on had lost.
function Policy.Evaluate(record, context)
	local Get = GK.Config.Get
	local rules = context.rules
	if not rules then return Verdict(HOLD, L["ROSTER_NO_GUILD"]) end

	local excluded = Policy.ExclusionReason(record, context)
	if excluded then return Standing(Verdict(HOLD, excluded), EXCLUDED) end

	-- The nearest miss so far (the rule, why it missed, the action it was for, and whether it could not be judged), in
	-- four locals and not a table, because the pass runs this for every member (round 23).
	local nearRule, nearWhy, nearAction, nearUncertain = nil, nil, nil, false
	-- Every action that could not judge them, in precedence order. A member
	-- the companion app hides is HELD for the kick AND the promotion, and a
	-- count that filed them under one would tell the other list it was empty
	-- for a different reason than the true one. Made only for the first one that cannot be judged.
	local heldFor = nil

	-- On the kick-exceptions file (2.9.3): the removal rules are not applied
	-- at all, and the rule that WOULD have removed them is remembered, so the
	-- list can say who the file kept and why. Demotion and promotion go on
	-- as for anyone else: the file is about removal only.
	local exception = Policy.KickException(record.name, record)
	local spared = nil
	local sampled = context.config

	for step = 1, 3 do
		local action = ACTION_ORDER[step]
		local enabled
		if sampled then enabled = sampled.enabled[action] else enabled = Get("roster." .. action .. "Enabled") end
		if enabled and action == KICK and exception then
			spared = SparingRule(record, context)
			enabled = false
		end
		if enabled then
			-- the first rule that matched, and the first later one that aims at a different rank (a contradiction)
			local first, clash
			for _, rule in ipairs(context.ruleSets[action] or NO_RULES) do
				local ok, why, uncertain = Policy.Matches(rule, record, context)
				if ok then
					if not first then
						first = rule
					elseif not clash and rule.toRank ~= first.toRank then
						clash = rule
					end
				else
					if uncertain and not (heldFor and heldFor[action]) then
						heldFor = heldFor or {}
						heldFor[action] = true
						heldFor[#heldFor + 1] = action
					end
					if not nearRule or (uncertain and not nearUncertain) then
						-- An uncertain miss outranks a plain one as the thing
						-- to report: "not known well enough" is actionable,
						-- "level is outside 1-60" is just a rule that was not
						-- for them.
						nearRule, nearWhy, nearAction, nearUncertain = rule, why, action, uncertain or false
					end
				end
			end

			if first then
				-- Contradiction, reported rather than resolved.
				if clash then
					local verdict = Verdict(HOLD, format(L["RULE_CONFLICT"], first.name, clash.name))
					verdict.rule = first
					return Standing(verdict, HELD, action)
				end

				local rule = first
				local allowed, why = Policy.Permits(action, record, context, rule.toRank)
				if not allowed then
					local verdict = Verdict(HOLD, why)
					verdict.rule = rule
					verdict.gated = (why == L["ROSTER_RANK_TOO_HIGH"])
					return Standing(verdict, EXCLUDED, action)
				end

				local verdict = Verdict(action, format(L["RULE_MATCHED"], rule.name))
				verdict.rule = rule
				verdict.moves = Moves(rule, record)
				verdict.toRank = rule.toRank
				return Standing(verdict, PROPOSED, action)
			end
		end
	end

	-- A removal rule matched them and the file kept them: said, on the
	-- removal list, as kept and why -- not as quiet, which would read as
	-- "no rule applies" and hide that the file did anything.
	if spared then
		local verdict = Verdict(HOLD, format(L["ROSTER_KICK_SPARED"], spared.name,
			Policy.KickExceptionText(exception)))
		verdict.rule = spared
		verdict.spared = { rule = spared, exception = exception }
		return Standing(verdict, EXCLUDED, KICK)
	end

	-- The nearest miss, not a bare "no rule applies". Across a dozen rules the
	-- useful answer is which one nearly fired and what stopped it.
	if nearRule then
		local verdict = Verdict(HOLD, format(L["RULE_NEAREST"], nearRule.name, nearWhy))
		verdict.rule = nearRule
		if nearUncertain then
			verdict.heldFor = heldFor
			return Standing(verdict, HELD, nearAction)
		end
		return Standing(verdict, QUIET, nearAction)
	end
	return Standing(Verdict(HOLD, L["ROSTER_NO_RULE"]), QUIET)
end

-- The criteria a rule can carry, each tested alone by Policy.Unmet.
local CRITERIA = { "levels", "inactiveFor", "activeWithin", "inGuildFor", "atRankFor",
                   "inDiscord", "claimed", "website", "addonsFor", "rep", "requireText", "ignoreText" }

--- EVERY reason one rule does not match one member, not just the first
--- (2.6.0). A Neophyte three days in and unclaimed is held for two things,
--- and a list that named one would send him to fix it and find the other.
--- Each criterion is tested alone through Policy.Matches, so this cannot
--- disagree with what the pass decides. Returns a list of reasons and
--- whether any of them is "cannot tell".
function Policy.Unmet(rule, record, context)
	local out, uncertain, said = {}, false, {}
	for _, key in ipairs(CRITERIA) do
		if rule[key] ~= nil then
			local one = { ranks = rule.ranks, [key] = rule[key] }
			local ok, why, unsure = Policy.Matches(one, record, context)
			-- "In the Discord" and "has said which character" share their
			-- answer when there is no claim: said once.
			if not ok and why and not said[why] then
				said[why] = true
				out[#out + 1] = why
				if unsure then uncertain = true end
			end
		end
	end
	return out, uncertain
end

--- The promotion rule for this member's rank, and why it does not fire:
--- `{ rule = r, reasons = {...}, uncertain = bool }`, `{ rule = r, due = true }`
--- when it would, or nil when no promote rule starts at their rank.
--- EVERY rule starting at their rank is asked, not the first (round 2, 2026-12-05): the pass promotes by whichever
--- one matches, so a member a second rule promotes was shown "Held" with the first rule's reasons. A due rule wins;
--- with none due, the first rule's reasons are given, as before.
function Policy.Promotion(record, context)
	local first
	for _, rule in ipairs(context.ruleSets and context.ruleSets[PROMOTE] or {}) do
		if not rule.ranks or rule.ranks[record.rankIndex or -1] then
			local reasons, uncertain = Policy.Unmet(rule, record, context)
			if #reasons == 0 then
				-- due by the rule, and in reach: the same gate the pass applies (round 2 review), so the page never
				-- shows "Due" for someone Tick the due and the pass leave out
				local allowed, why = Policy.Permits(PROMOTE, record, context, rule.toRank)
				if allowed then return { rule = rule, due = true } end
				first = first or { rule = rule, reasons = { why }, uncertain = false, gated = true }
			else
				first = first or { rule = rule, reasons = reasons, uncertain = uncertain }
			end
		end
	end
	return first
end

--- The promotion's state in words, for the member lists: "Due: Acolyte", or
--- "Held: in the guild 3 days, needs 10; hasn't said in Discord which
--- character this is". Nil when no promote rule starts at their rank.
function Policy.PromotionText(record, context)
	return Policy.PromotionTextOf(Policy.Promotion(record, context))
end

--- The same words from a promotion already worked out (`Policy.Promotion`'s answer), so a page that shows both the short
--- and the full text asks the rules once for each member (addon performance round 16).
function Policy.PromotionTextOf(p)
	if not p then return nil end
	local to = GK.Rules.RankName(p.rule.toRank)
	if p.due then return format(L["PROMOTION_DUE"], to) end
	return format(L["PROMOTION_HELD"], to, table.concat(p.reasons, "; "))
end

--- One member's verdict, by name, for "why is this person (not) on the list".
---
--- Accepts the short or the full name. Returns the record and its verdict, or
--- nil plus a reason when the name is not on the census.
function Policy.Why(name, guildKey, now)
	if type(name) ~= "string" or name == "" then return nil, L["ROSTER_NEEDS_NAME"] end
	local record = GK.Census.Find(name, guildKey)
	if not record then return nil, format(L["ROSTER_NOT_A_MEMBER"], name) end
	local context = Policy.Context(guildKey, now)
	return record, Policy.Evaluate(record, context)
end

--- What ONE rule, saved or not, would do to the current roster.
---
--- The dry run behind "see what a rule would do before saving it"
--- (USE-CASES.md UC-C5). It asks the same question Evaluate asks, of one rule
--- instead of the set, and sorts the answers three ways: members the rule
--- matches and the client would permit, members it matches but cannot judge
--- or reach, and everyone else. Exemptions and the operator are honoured, so
--- the count is what would actually be proposed and not a flattering one.
function Policy.Trial(rule, guildKey, now)
	local ok, why = GK.Rules.Check(rule)
	if not ok then return nil, why end
	local context = Policy.Context(guildKey, now)
	local out = { proposed = {}, held = {}, excluded = {}, missed = 0 }
	local members = GK.Census.Current(guildKey)
	for i = 1, #members do
		local record = members[i]
		local excluded = Policy.ExclusionReason(record, context)
		-- A removal rule's dry run leaves out the kick-exceptions file's
		-- people, as the pass does (2.9.3).
		if not excluded and rule.action == KICK then
			local exception = Policy.KickException(record.name, record)
			if exception then excluded = Policy.KickExceptionText(exception) end
		end
		if excluded then
			out.excluded[#out.excluded + 1] = { record = record, reason = excluded }
		else
			local matched, reason, uncertain = Policy.Matches(rule, record, context)
			if matched then
				local allowed, gate = Policy.Permits(rule.action, record, context, rule.toRank)
				if allowed then
					out.proposed[#out.proposed + 1] = { record = record }
				else
					out.excluded[#out.excluded + 1] = { record = record, reason = gate }
				end
			elseif uncertain then
				out.held[#out.held + 1] = { record = record, reason = reason }
			else
				out.missed = out.missed + 1
			end
		end
	end
	return out
end

-- ---------------------------------------------------------------------------
-- A pass over everybody
-- ---------------------------------------------------------------------------

--- Evaluates the whole current roster.
---
--- Returns a table keyed by action, each holding an array of
--- `{ record = ..., verdict = ... }`. Holds are returned alongside the rest
--- rather than filtered out, because "why is this person not on the list" is
--- the question an operator actually asks, and a list that has already
--- discarded the answer cannot be asked it.
---
--- Alongside the per-action lists it returns the same entries grouped by
--- STANDING under `standings`, and `counts[action][standing]` for the three
--- actions plus `any` for verdicts that belong to no single action (an
--- exemption excludes from all three). The counts are what a tab shows before
--- it is opened; the groups are what a list shows once it is.
---
--- A third argument, `namesOnly`, leaves out what only a summary reads: each verdict's `promotion` text and the `spared` list
--- (round 15, 17 Dec 2026). The Remove and Promote pages ask for one list of names at every roster update and use neither.
local PassOnce

function Policy.Pass(guildKey, now, namesOnly)
	-- the merged kick exceptions are built once for the whole pass, and dropped when it ends (even on an error)
	local outer = exceptionCache == nil
	if outer then exceptionCache = {} end
	local ok, result = pcall(PassOnce, guildKey, now, namesOnly)
	if outer then exceptionCache = nil end
	if not ok then error(result, 0) end
	return result
end

function PassOnce(guildKey, now, namesOnly)
	local context = Policy.Context(guildKey, now)
	local out = { [PROMOTE] = {}, [DEMOTE] = {}, [KICK] = {}, [HOLD] = {},
	              context = context,
	              standings = { [PROPOSED] = {}, [HELD] = {}, [EXCLUDED] = {}, [QUIET] = {} },
	              counts = { [PROMOTE] = {}, [DEMOTE] = {}, [KICK] = {}, any = {} },
	              -- Whom the kick-exceptions file kept off the removal list
	              -- (2.9.3), so the summary can say it worked.
	              spared = {},
	              gated = 0 }

	local members = GK.Census.Current(guildKey)
	out.members = #members
	for i = 1, #members do
		local record = members[i]
		local verdict = Policy.Evaluate(record, context)
		local entry = { record = record, verdict = verdict }
		-- Where their next promotion stands, whatever the verdict (2.6.0):
		-- "Held: hasn't said in Discord which character this is".
		if not namesOnly then verdict.promotion = Policy.PromotionText(record, context) end
		local into = out[verdict.action]
		into[#into + 1] = entry
		local group = out.standings[verdict.standing]
		group[#group + 1] = entry
		-- A held member counts under every action that could not judge them.
		local standing, counts = verdict.standing, out.counts
		local held = verdict.heldFor
		if held then
			for t = 1, #held do
				local bucket = counts[held[t]]
				bucket[standing] = (bucket[standing] or 0) + 1
			end
		else
			local bucket = counts[verdict.forAction or "any"]
			bucket[standing] = (bucket[standing] or 0) + 1
		end
		if verdict.gated then out.gated = out.gated + 1 end
		local spared = not namesOnly and Policy.Spared(record, context)
		if spared then
			out.spared[#out.spared + 1] = { record = record, rule = spared.rule,
			                                exception = spared.exception }
		end
	end

	return out
end

--- Why an action's proposed list is empty, as one sentence from a fixed set.
---
--- FIVE DIFFERENT SITUATIONS RENDER AS THE SAME EMPTY LIST -- no rules, every
--- rule off, nobody matching, everybody who matches held or out of reach, no
--- roster read yet -- and an operator cannot tell "nobody qualifies" from "it
--- is broken" without being told which (USE-CASES.md UC-C4). Returns nil when
--- the list is not empty. Checked in the order an operator would want to hear
--- them: the reasons that say "nothing is wrong" come last.
function Policy.EmptyCause(plan, action, guildKey)
	if not plan or not plan.context then return L["ROSTER_NO_GUILD"] end
	if #(plan[action] or {}) > 0 then return nil end
	local context = plan.context

	if (plan.members or 0) == 0 then return L["ROSTER_NO_CENSUS"] end

	local can = (action == KICK and context.canRemove)
		or (action == PROMOTE and context.canPromote)
		or (action == DEMOTE and context.canDemote)
	if not can then return L["EMPTY_NO_PERMISSION"] end

	if not GK.Config.Get("roster." .. action .. "Enabled") then
		return L["EMPTY_ACTION_OFF"]
	end

	local all, on = 0, 0
	for _, rule in ipairs(GK.Rules.All(guildKey) or {}) do
		if rule.action == action then
			all = all + 1
			if rule.enabled ~= false then on = on + 1 end
		end
	end
	-- No rule written is "no rules" for removal too (2.6.0): the Roster
	-- management sliders stopped standing in for a remove rule.
	if all == 0 then return L["EMPTY_NO_RULES"] end
	if all > 0 and on == 0 then return L["EMPTY_RULES_OFF"] end
	if #GK.Rules.For(action, guildKey) == 0 then return L["EMPTY_RANKS"] end

	local counts = plan.counts[action] or {}
	local held, excluded = counts[HELD] or 0, counts[EXCLUDED] or 0
	if held > 0 and excluded == 0 then return format(L["EMPTY_ALL_HELD"], held) end
	if excluded > 0 and held == 0 then return format(L["EMPTY_ALL_GATED"], excluded) end
	if held > 0 and excluded > 0 then
		return format(L["EMPTY_HELD_AND_GATED"], held, excluded)
	end
	if action == KICK then
		local soon = Policy.NearestInactive(plan, guildKey)
		if soon then return soon end
	end
	return L["EMPTY_NOBODY_MATCHES"]
end

--- For an empty removal list, how far off the nearest member is (2.5.16):
--- "Nobody yet: offline 30 days is needed, and the longest anyone has been
--- offline is 9 days (Name)." The guild he asked this for was ten days old,
--- so no 30-day rule could have fired, and "nobody matches" read as broken.
--- Only members the rule could reach count: in its level range and below his
--- rank. Nil when there is no offline-days rule to measure against.
function Policy.NearestInactive(plan, guildKey)
	local need
	for _, rule in ipairs(GK.Rules.For(KICK, guildKey)) do
		local days = rule.inactiveFor and GK.Rules.Days(rule.inactiveFor)
		if days and (not need or days < need.days) then need = { days = days, rule = rule } end
	end
	if not need then return nil end
	local now = plan.context and plan.context.now or GK.Now()
	local best, bestRecord, reachable = nil, nil, 0
	local levels, ranks = need.rule.levels, need.rule.ranks
	for _, entry in ipairs(plan.standings[QUIET] or {}) do
		local record = entry.record
		local inRange = not levels or ((record.level or 0) >= levels.min and (record.level or 0) <= levels.max)
		local inRanks = not (ranks and next(ranks)) or ranks[record.rankIndex or -1] == true
		if inRange and inRanks then
			reachable = reachable + 1
			local days = GK.Census.OfflineDays(record, now)
			if days and days > 0 and (not best or days > best) then best, bestRecord = days, record end
		end
	end
	-- A rule that reaches nobody at all: "nobody matches" says it already.
	if reachable == 0 then return nil end
	if not bestRecord then return format(L["EMPTY_NOT_YET_NOBODY"], math.floor(need.days)) end
	return format(L["EMPTY_NOT_YET"], math.floor(need.days), math.floor(best or 0), bestRecord.fullName or "?")
end
