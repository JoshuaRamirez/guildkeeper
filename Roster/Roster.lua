select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Roster/Roster.lua" -- stamp
-- Roster.lua
-- Layer: roster. The cycle: plan, arm, press, settle, report.
--
-- Everything below Roster/ answers one question each -- who is here and since
-- when (Census), what the server remembers (EventLog), what should happen
-- (Policy), how it can be made to happen (Macro). This file is the loop that
-- runs them, and it is the only one that reports an action as done.
--
-- THE LOOP IS DRIVEN BY OBSERVATION, NOT BY THE KEYPRESS. The addon has no way
-- to know a macro was pressed and, more usefully, does not need one: a
-- promotion shows up as a rank that moved, a removal as a member who is no
-- longer on the roster. So the next batch is loaded when the previous one is
-- seen to have landed, and a batch the server refused loads again instead of
-- being counted and forgotten. Roster/Macro.lua explains why that is also the
-- safer of the two designs.

local _, GK = ...
local L = GK.L

local Roster = GK.NewModule("Roster", "roster")

local readyCache = nil
local READY_TTL = 60

--- Drops the cached action ready counts so the next ReadyCounts() re-evaluates.
--- `fromRoster`: the roster itself changed (a settle). The bar is then only marked stale, and works its next click
--- out within RosterBar.ROSTER_GAP seconds, where any other cause redraws it at once.
function Roster.InvalidateReadyCounts(fromRoster)
	readyCache = nil
	-- the Roster bar's next click reads the same things (3.1.0-build.6)
	if fromRoster == true and GK.RosterBar and GK.RosterBar.MarkStale then
		GK.RosterBar.MarkStale()
	elseif GK.RosterBar and GK.RosterBar.Invalidate then
		GK.RosterBar.Invalidate()
	end
end

-- ---------------------------------------------------------------------------
-- Did it land?
-- ---------------------------------------------------------------------------
-- One predicate per action, each asked about one member after a roster read.
-- They compare against `rankAtLoad` -- the rank recorded when the macro was
-- WRITTEN -- rather than against the plan, because an officer moving somebody
-- by hand between planning and pressing would otherwise be credited to the
-- macro.

local LANDED = {
	-- Rank indexes count DOWNWARD in authority: 0 is the guild master. A
	-- promotion therefore makes the number smaller.
	promote = function(record)
		return record.rankAtLoad and (record.rankIndex or 0) < record.rankAtLoad
	end,
	demote = function(record)
		return record.rankAtLoad and (record.rankIndex or 0) > record.rankAtLoad
	end,
	-- Not "left the guild" -- `left` is set by the census sweep only when the
	-- roster read was complete, which is exactly the condition under which the
	-- absence means anything.
	kick = function(record)
		return record.left == true
	end,
}

Roster.LANDED = LANDED

-- ---------------------------------------------------------------------------
-- Planning
-- ---------------------------------------------------------------------------

--- What the policy would do right now.
function Roster.Plan(guildKey, now)
	return GK.Policy.Pass(guildKey, now)
end

--- Loads one action's candidates into its macro.
---
--- Returns false plus a reason when it cannot -- no candidates, no permission,
--- combat, a full macro list. Every one of those is a sentence the operator can
--- act on, which §11b requires and which an empty macro does not provide.
--- Whether this install may act on `action` at all: only where its own plugin switched it on (the fat core,
--- 2026-11-28). The roster's pages and words come with any of kick, promote and demote; acting on one does not: a
--- promoter-only helper's GuildKeeper never arms a kick, whatever settings a setup string carried.
function Roster.Allowed(action)
	return GK.IsActive(action)
end

function Roster.Arm(action, guildKey)
	if not GK.Macro.SPEC[action] then return false, L["ROSTER_NO_RULE"] end
	if not Roster.Allowed(action) then return false, format(L["ROSTER_ACTION_OFF"], action) end

	local plan = Roster.Plan(guildKey)
	local entries = plan[action]
	if not entries or #entries == 0 then
		return false, L["ROSTER_NOTHING_TO_DO"]
	end

	local ok, count, left = GK.Macro.Start(action, entries)
	if not ok then return false, count end

	Roster.InvalidateReadyCounts()
	return true, count, left, #entries
end

--- Abandons a run.
function Roster.Disarm(action)
	Roster.InvalidateReadyCounts()
	return GK.Macro.Cancel(action)
end

--- A rule for this action changed. Whatever is armed for it was built under
--- the old set, so it is dropped -- silently when nothing was armed, with a
--- line when something was, because the operator's finger does not know the
--- macro just went empty.
function Roster.OnRuleChanged(action)
	Roster.InvalidateReadyCounts()
	if not GK.Macro.Run(action) then return false end
	local _, waiting = GK.Macro.Cancel(action)
	-- in combat the cancel has said the macro waits; "was emptied" would not be true yet
	if waiting ~= "waiting" then GK.Print(format(L["ROSTER_DISARMED_BY_EDIT"], action)) end
	GK.Bus.Changed()
	return true
end

--- Promotes, demotes or removes ONE member because the operator said so.
---
--- Outside any rule, but not outside the gate: the same permission and rank
--- checks the policy applies, the same macro, the same settlement, so a
--- deliberate act is recorded exactly as a policy act is, with "by hand" in
--- the cause where a rule's name would be (USE-CASES.md UC-D5). One step for a
--- promotion or demotion; a ladder is what rules are for.
function Roster.ArmNamed(action, name, guildKey)
	if not GK.Macro.SPEC[action] then return false, L["ROSTER_NEEDS_ARGUMENT"] end
	if not Roster.Allowed(action) then return false, format(L["ROSTER_ACTION_OFF"], action) end
	name = (name or ""):gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " ")
	if not GK.IsValidCharacterName(name) then
		return false, L["ROSTER_NEEDS_NAME"]
	end

	local record = GK.Census.Find(name, guildKey)
	if not record then return false, format(L["ROSTER_NOT_A_MEMBER"], name) end

	-- The kick-exceptions file holds by hand too (2.9.3): taking them off the
	-- file is the way to remove them, so a typed name cannot undo it by accident.
	if action == "kick" then
		local exception = GK.Policy.KickException(record.name)
		if exception then
			return false, format(L["ROSTER_KICK_REFUSED"], record.name, GK.Policy.KickExceptionText(exception))
		end
	end

	-- a helper acts on the guild lead's list for this page only (Core/Helper.lua): by hand too
	local only = GK.Helper and GK.Helper.Only and GK.Helper.Only(action)
	if only and not only[GK.Helper.Key(record.name) or ""] then return false, L["HELPER_NOT_ON_LIST"] end

	local context = GK.Policy.Context(guildKey)
	if record.name == context.selfName then return false, L["ROSTER_IS_YOU"] end
	local allowed, why = GK.Policy.Permits(action, record, context)
	if not allowed then return false, why end

	local entry = { record = record,
	                verdict = { action = action, moves = 1, byHand = true,
	                            reason = L["ROSTER_BY_HAND"] } }
	local ok, count = GK.Macro.Start(action, { entry })
	if not ok then return false, count end
	Roster.InvalidateReadyCounts()
	GK.Bus.Changed()
	return true, record.name
end

--- The policy's verdicts with the armed batches laid over them.
---
--- Policy is pure and does not know what is in a macro; this does. A member
--- sitting in a loaded macro is ACTING rather than proposed, and the counts
--- move with them. Also attaches, per action, the sentence explaining an empty
--- list, so a reader of this table never has to guess.
function Roster.Standings(guildKey, now)
	local plan = GK.Policy.Pass(guildKey, now)
	local acting = {}
	plan.standings[GK.Policy.ACTING] = acting

	local loaded = {}
	for action in pairs(GK.Macro.SPEC) do
		for _, record in ipairs(GK.Macro.Loaded(action) or {}) do
			loaded[record] = action
		end
	end

	local proposed = plan.standings[GK.Policy.PROPOSED]
	local kept = {}
	for i = 1, #proposed do
		local entry = proposed[i]
		local action = loaded[entry.record]
		if action then
			entry.verdict.standing = GK.Policy.ACTING
			acting[#acting + 1] = entry
			-- Counted as proposed by the pass; moved, not added.
			local counts = plan.counts[entry.verdict.forAction]
			counts[GK.Policy.PROPOSED] = counts[GK.Policy.PROPOSED] - 1
			counts[GK.Policy.ACTING] = (counts[GK.Policy.ACTING] or 0) + 1
		else
			kept[#kept + 1] = entry
		end
	end
	plan.standings[GK.Policy.PROPOSED] = kept

	plan.emptyCause = {}
	for action in pairs(GK.Macro.SPEC) do
		plan.emptyCause[action] = GK.Policy.EmptyCause(plan, action, guildKey)
	end
	return plan
end

local function CountHelperAction(action, only, ctx, guildKey)
	local count = 0
	local seen = {}
	local list = action == "promote" and (GK.Demote and GK.Demote.promote)
		or action == "demote" and (GK.Demote and GK.Demote.list)
		or action == "kick" and (GK.Demote and GK.Demote.remove)
		or nil
	local members = GK.Census and GK.Census.Current and GK.Census.Current(guildKey) or {}
	for i = 1, #members do
		local rec = members[i]
		if rec and not rec.left and rec.name ~= ctx.selfName then
			local full = rec.fullName or rec.name
			local hk = GK.Helper.Key(full)
			local ek = GK.Policy.ExceptionKey(full)
			if hk and only[hk] and ek and not seen[ek] then
				local short = GK.Demote and GK.Demote.ShortName(full) or rec.name
				local acted = list and list.Acted and list.Acted(short) or false
				local excepted = action == "kick" and GK.Policy.KickException(full) ~= nil
				if not acted and not excepted and GK.Policy.Permits(action, rec, ctx) then
					seen[ek] = true
					count = count + 1
				end
			end
		end
	end
	return count
end

local function CountKick(plan, ctx, guildKey)
	local only = GK.Helper and GK.Helper.Only and GK.Helper.Only("kick")
	if only then return CountHelperAction("kick", only, ctx, guildKey) end
	local seen = {}
	local count = 0
	for _, entry in ipairs(plan.kick or {}) do
		local rec = entry.record
		local key = rec and GK.Policy.ExceptionKey(rec.fullName or rec.name)
		if key and not seen[key] then
			seen[key] = true
			count = count + 1
		end
	end
	local marks = GK.Demote and GK.Demote.Marks and GK.Demote.Marks(guildKey) or nil
	if marks then
		for _, entry in pairs(marks) do
			if type(entry) == "table" and type(entry.name) == "string" then
				local rec = GK.Census and GK.Census.Find and GK.Census.Find(entry.name, guildKey)
				if rec and not rec.left and rec.name ~= ctx.selfName then
					local full = rec.fullName or rec.name
					local key = GK.Policy.ExceptionKey(full)
					if key and not seen[key]
						and not GK.Policy.KickException(full)
						and GK.Policy.Permits("kick", rec, ctx) then
						seen[key] = true
						count = count + 1
					end
				end
			end
		end
	end
	return count
end

local function CountAction(action, plan, ctx, guildKey)
	if not GK.IsActive(action) then return 0 end
	if action == "kick" then return CountKick(plan, ctx, guildKey) end
	local only = GK.Helper and GK.Helper.Only and GK.Helper.Only(action)
	if only then return CountHelperAction(action, only, ctx, guildKey) end
	local counts = plan.counts and plan.counts[action]
	if not counts then return 0 end
	return (counts[GK.Policy.PROPOSED] or 0) + (counts[GK.Policy.ACTING] or 0)
end

local function HasActiveCensus(guildKey)
	local members = GK.Census and GK.Census.Members and GK.Census.Members(guildKey)
	if not members then return false end
	for _, record in pairs(members) do
		if record and not record.left then return true end
	end
	return false
end

--- The rules' plan behind the cached ready counts (3.1.0-build.6, the Roster bar's next click), or nil outside a guild
--- or with no census: the same pass, never a second one.
function Roster.ReadyPlan(guildKey, now)
	local counts = Roster.ReadyCounts(guildKey, now)
	local c = readyCache
	local gkey = guildKey or (GK.Ledger and GK.Ledger.GuildKey and GK.Ledger.GuildKey()) or ""
	if not (counts.inGuild and c and c.guildKey == gkey) then return counts, nil end
	return counts, c.plan
end

--- Cached, capability-gated action readiness counts shared across all roster surfaces.
--- Never invalidated on recruiting whisper chatter; refreshed on roster/rule/mark/config
--- updates or after READY_TTL seconds.
function Roster.ReadyCounts(guildKey, now)
	if not GK.API.IsInGuild() then
		return { promote = 0, demote = 0, kick = 0, total = 0, inGuild = false }
	end
	local ts = now or GK.Now()
	local gkey = guildKey or (GK.Ledger and GK.Ledger.GuildKey and GK.Ledger.GuildKey()) or ""
	local promoteOn = GK.IsActive("promote")
	local demoteOn = GK.IsActive("demote")
	local kickOn = GK.IsActive("kick")
	local helperOn = GK.Helper and GK.Helper.Active and GK.Helper.Active() == true or false
	local c = readyCache
	if c and c.guildKey == gkey
		and c.promoteOn == promoteOn and c.demoteOn == demoteOn and c.kickOn == kickOn
		and c.helperOn == helperOn
		and (ts - c.at) >= 0 and (ts - c.at) < READY_TTL then
		return {
			promote = c.promote,
			demote = c.demote,
			kick = c.kick,
			total = c.total,
			inGuild = c.inGuild,
		}
	end
	if not HasActiveCensus(guildKey) then
		return { promote = 0, demote = 0, kick = 0, total = 0, inGuild = true }
	end
	-- names only (round 22): the counts and the bar's names never read a promotion text or the spared list, a third of
	-- the pass at 900 members, and this is the call a member could feel (once a minute, the bar's next click)
	local plan = GK.Policy.Pass(guildKey, ts, true)
	local ctx = plan.context
	local promote = CountAction("promote", plan, ctx, guildKey)
	local demote = CountAction("demote", plan, ctx, guildKey)
	local kick = CountAction("kick", plan, ctx, guildKey)
	local total = promote + demote + kick
	readyCache = {
		guildKey = gkey,
		at = ts,
		plan = plan,
		promoteOn = promoteOn,
		demoteOn = demoteOn,
		kickOn = kickOn,
		helperOn = helperOn,
		promote = promote,
		demote = demote,
		kick = kick,
		total = total,
		inGuild = true,
	}
	return {
		promote = promote,
		demote = demote,
		kick = kick,
		total = total,
		inGuild = true,
	}
end

-- ---------------------------------------------------------------------------
-- Settling
-- ---------------------------------------------------------------------------

--- Reconciles every armed run against the roster that has just been read.
---
--- Runs after Census.Sweep, which is guaranteed by load order: Census registers
--- its GUILD_ROSTER_UPDATE handler first and GK.On runs handlers in
--- registration order, so the records this reads are the ones the sweep just
--- refreshed. A settle against a stale census would report nothing landing,
--- forever.
-- What the roster looked like at the last settle: each row's name, rank and level, kept in three arrays that are
-- rewritten in place, so asking costs a pass of the client's reads and allocates nothing (addon performance round 2).
local seenNames, seenRanks, seenLevels, seenCount = {}, {}, {}, -1

--- Whether the roster now differs from the one seen at the last call (a joiner, a leaver, a rank or a level
--- changed), and remembers this one. True the first time.
local function RosterChanged()
	local api = GK.API
	local total = api.GetNumGuildMembers() or 0
	local changed = total ~= seenCount
	for i = 1, total do
		local name, _, rankIndex, level = api.GetGuildRosterInfo(i)
		if seenNames[i] ~= name or seenRanks[i] ~= rankIndex or seenLevels[i] ~= level then
			changed = true
			seenNames[i], seenRanks[i], seenLevels[i] = name, rankIndex, level
		end
	end
	for i = total + 1, seenCount do seenNames[i], seenRanks[i], seenLevels[i] = nil, nil, nil end
	seenCount = total
	return changed
end

--- Whether anything a loaded macro holds shows in the roster. Until something does, the macro has not been pressed (or
--- the server refused all of it): settling then would unload the batch while its names stay in the macro, so a kick
--- exception made later could not take a name out of it.
local function AnyLanded(batch, Landed)
	for i = 1, #batch do if Landed(batch[i]) then return true end end
	return false
end

local function SettleAll()
	-- The ready counts and the Roster bar's next click are worked out from the roster, and the plan behind them is
	-- the costliest single pass in the core (8 ms at 900 members). A roster update that changes nobody's name, rank
	-- or level leaves them as they were; READY_TTL still renews them each minute for the drift of offline days.
	-- An armed macro run is settled against every read, so it keeps the old rule.
	local armed = false
	for action in pairs(GK.Macro.SPEC) do
		if GK.Macro.Run(action) then armed = true end
	end
	if armed then Roster.InvalidateReadyCounts()
	elseif RosterChanged() then Roster.InvalidateReadyCounts(true) end
	for action in pairs(GK.Macro.SPEC) do
		local run = GK.Macro.Run(action)
		-- Not in combat: the next batch cannot be written then, and a batch settled without one ended the run there.
		if run and run.loaded and not GK.API.InCombatLockdown() and AnyLanded(run.loaded, LANDED[action]) then
			local settled, refused = GK.Macro.Settle(action, LANDED[action])

			if settled > 0 or refused > 0 then
				GK.Print(format(L["ROSTER_SETTLED"], settled, action, refused))
			end

			if settled > 0 then
				-- Only advance on evidence. A batch that landed nothing leaves
				-- the same names in the macro, so the next press retries them
				-- rather than skipping past a server that is refusing.
				local ok, count, left = GK.Macro.LoadNext(action)
				if ok then
					GK.Print(format(L["ROSTER_NEXT_BATCH"], count, left))
				elseif count == L["ROSTER_RUN_COMPLETE"] then
					GK.Print(format(L["ROSTER_RUN_DONE"], action, run.done, run.refused))
				else
					GK.Warn(tostring(count))
				end
				GK.Bus.Changed()
			end
		end
	end
end

Roster.SettleAll = SettleAll

-- ---------------------------------------------------------------------------
-- Reading
-- ---------------------------------------------------------------------------

--- A member's tenure as a string, carrying its own uncertainty.
---
--- "34d" and "at least 34d" are different claims and the difference is the
--- whole point of Roster/Census.lua, so it is rendered rather than rounded
--- away. A reader who sees "≥" knows the addon started watching mid-story;
--- a reader who sees a bare number knows it did not.
function Roster.TenureText(record, now)
	local days, floored = GK.Census.TenureDays(record, now)
	if not days then return L["ROSTER_TENURE_UNKNOWN"] end
	return format(floored and L["ROSTER_TENURE_AT_LEAST"] or L["ROSTER_TENURE_DAYS"],
	              math.floor(days))
end

--- How many members carry each grade of join date: the census's count since 3.0.0, kept here by name.
Roster.GradeCounts = function(guildKey) return GK.Census.GradeCounts(guildKey) end

-- ---------------------------------------------------------------------------
-- Lifecycle
-- ---------------------------------------------------------------------------

function Roster:OnEnable()
	GK.On("GUILD_ROSTER_UPDATE", SettleAll)
	GK.On("PLAYER_REGEN_ENABLED", SettleAll)   -- what landed during the fight
	-- A join GuildKeeper caused is dated exactly by Recruiting's Observer itself (3.0.0): Roster set
	-- Observer.onJoin to do it until then, which tied Roster to Recruiting being installed.
end
