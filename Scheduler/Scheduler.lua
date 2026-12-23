select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Scheduler/Scheduler.lua" -- stamp
-- Scheduler.lua
-- Layer: scheduler. Decides which /who query runs next.
--
-- This is the heart of GuildKeeper. Because /who, whispering and inviting are
-- all gated behind hardware events (Guides/AddonDevelopment.md §1d), the addon
-- cannot reduce the player's clicks -- so its entire value is in choosing what
-- each click buys. Every other subsystem exists to feed or display this one.
--
-- Selection is a PLAIN ROUND-ROBIN: the groups are visited strictly in order,
-- one per press, cycling back to the first. Predictable, and a cycle is exactly
-- one pass. A group whose answer fills the cap is followed down before the
-- round-robin moves on (2026-11-28, "Draining" below): its halves, then its
-- races, then its zones, so a sweep sees everyone it can.
--
-- It was smooth weighted round-robin, scoring each group by
--
--     score(g) = FreshYield(g) x ConversionRate(g) x Staleness(g)
--
-- and interleaving by credit, which produced the 1,2,1,3,1,2,1,4... visiting
-- order. Removed on request: the player wants to know which group the next
-- press queries by looking at the list, and a scheduler that is cleverer than
-- that is only worth it if the cleverness is visible and wanted. It was neither.
--
-- **Learning.lua still records everything** -- yield, conversion rate, staleness
-- -- and the Results panel still reports it. It no longer CHOOSES. That is a
-- deliberate split rather than an oversight: "which groups pay off" is a
-- question worth answering for the player even when nothing acts on the answer
-- automatically, and the measurements are what would be needed to bring
-- weighting back if it were ever wanted again.

local _, GK = ...
local L = GK.L

local Scheduler = GK.NewModule("Scheduler", "recruiting")

local state

-- Where the round-robin stood before the last Next, so a refused press can put
-- it back (Scheduler.Rewind). Session only: a refusal is immediate.
local rewindTo

-- Forward declaration: selection needs it, and it lives with the cycle
-- bookkeeping it maintains.
local Reconcile

-- Forward declaration: every reader of the sweep's place checks the bands first.
local FollowBands

--- The groups this recruiter's sweep walks (2026-12-09): its share of Groups.All() among the recruiters pressing /who
--- in the guild (Pipeline/Claims.lua, "the /who split"), or all of them when it scans alone. The share changes when a
--- recruiter starts or stops; the place survives it: what this sweep visited stays visited, a drain of a group that
--- is no longer this recruiter's is dropped (its new owner asks for it), and the cursor walks on through the list.
local function Searched()
	local groups = GK.Groups.All()
	if GK.Claims and GK.Claims.MyGroups then return GK.Claims.MyGroups(groups) end
	return groups
end
Scheduler.Searched = Searched

-- ---------------------------------------------------------------------------
-- Selection
-- ---------------------------------------------------------------------------

-- ---------------------------------------------------------------------------
-- Draining (2026-11-28)
-- ---------------------------------------------------------------------------
-- His words, 2026-11-27: "the splitting on that automatic should continue until
-- there are no more left". A full answer is followed down to the end before the
-- sweep moves on:
--
--   * a range of two levels or more splits (Groups.SplitRange) and the next
--     press takes its left half, at the parent's own place in the list;
--   * a single level -- or a manual band, which is never split -- that is still
--     full becomes a DRAIN: one slice per race the class can be, all asked in
--     this sweep, one after another;
--   * a race slice still full on Forever adds one slice per zone for its levels
--     (Groups.ZoneOrderFor) in front of the rest;
--   * a zone slice, or a race slice off Forever, still full is a saturated
--     leaf: the narrowest question /who can be asked, and still too many.
--
-- ALL OF THAT IS ONE SWITCH, scan.splitFullLevels (2026-11-30; on by
-- default). Off, a single level still full is one query, saturated, and the
-- sweep moves on: no race slice and no zone slice is ever asked. Switched off
-- while a drain is under way, the drain is dropped at the next Next, Peek or
-- Progress -- its group marked visited and saturated, nothing recorded from
-- its slices -- so no stale slice is asked and no slice's answer reaches the
-- group's learning (the unfiltered question that started it was recorded
-- already, by Who.lua, and stands).
--
-- Only when its drain is empty is the group marked visited. The drain list is
-- never refilled, a single level cannot split, and the partition resets at
-- each sweep boundary, so every sweep is finite; see Groups.SplitRange for why
-- the old runaway cannot come back.

--- Whether a full single level is drained by race and zone (scan.splitFullLevels).
function Scheduler.SplitsFullLevels()
	return GK.Config.Get("scan.splitFullLevels") ~= false
end

-- Assigned below, after Close: dropping a drain closes its group.
local CancelDrain

--- A slice of a group: the same group, asking for one race and maybe one zone.
local function Slice(group, slice)
	local copy = {}
	for k, v in pairs(group) do copy[k] = v end
	copy.raceToken = slice.raceToken
	copy.zoneName = slice.zoneName
	return copy
end

--- The live group the drain belongs to, or nil (and the drain is dropped) when
--- that group is gone -- a reset, a band edit, a mode change.
local function DrainGroup(groups)
	local drain = state.drain
	if not drain then return nil end
	if type(drain.slices) == "table" and #drain.slices > 0 then
		for i = 1, #groups do
			if groups[i].key == drain.key then return groups[i], drain end
		end
	end
	state.drain = nil
	return nil
end

--- Where the round-robin goes next, as an index into `groups`. Pure.
---
--- From the group last returned, the next one not yet visited this sweep. Two
--- things make that more than "cursor + 1":
---
---   * a split replaces the group at the cursor with its left half, which has a
---     different key -- so the slot itself is taken, and the crowded branch is
---     followed rather than left until the list wraps;
---   * a group already visited is passed over, so nothing the list's reshaping
---     slid under the cursor is queried twice in one sweep.
---
--- With nothing visited -- the whole first lap -- this is plain list order.
local function Choose(groups)
	local count = #groups
	local cursor = state.cursor or 0
	local seen = state.seen or {}

	local start = cursor % count + 1
	local at = groups[cursor]
	if at and state.lastKey and at.key ~= state.lastKey and not seen[at.key] then
		start = cursor
	end

	for step = 0, count - 1 do
		local i = (start - 1 + step) % count + 1
		if not seen[groups[i].key] then return i end
	end
	return start
end

--- Picks the next group (or slice of one) to query, and commits to it.
---
--- @return table|nil group -- or nil when the query space is empty
function Scheduler.Next()
	if not state then return nil end
	FollowBands()
	CancelDrain()

	local groups = Searched()
	local count = #groups
	if count == 0 then return nil end

	Reconcile(groups)

	local drainGroup, drain = DrainGroup(groups)
	if drainGroup and drain then
		rewindTo = nil
		return Slice(drainGroup, drain.slices[1])
	end

	local cursor = Choose(groups)
	rewindTo = { cursor = state.cursor, lastKey = state.lastKey }
	state.cursor = cursor
	state.lastKey = groups[cursor].key
	return groups[cursor]
end

--- Undoes the last Next, for a press whose query was refused before it was
--- sent. A drain slice needs nothing: Next never moves one until it settles.
function Scheduler.Rewind()
	if not state or not rewindTo then return end
	state.cursor, state.lastKey = rewindTo.cursor, rewindTo.lastKey
	rewindTo = nil
end

--- What the next press will query, without committing to it.
---
--- Required by §7.2: the button announces its action before it is pressed.
--- Does not move anything -- the UI calls this on every redraw -- and always
--- answers what Next would. The one exception is a drain the switch has
--- turned off (CancelDrain): dropping it is the setting's doing, not the
--- press's, and Next would drop it first all the same.
function Scheduler.Peek()
	if not state then return nil end
	FollowBands()
	CancelDrain()

	local groups = Searched()
	local count = #groups
	if count == 0 then return nil end

	local drainGroup, drain = DrainGroup(groups)
	if drainGroup and drain then return Slice(drainGroup, drain.slices[1]) end

	return groups[Choose(groups)]
end

-- ---------------------------------------------------------------------------
-- The sweep's place (2026-12-06)
-- ---------------------------------------------------------------------------
-- The guild lead, 2026-12-06: "when i change the level bands it should start at
-- the bottom. i should also be able to move where the cursor is at in the loop".
--
-- The place is `cursor` and `lastKey`, an index into Groups.All() and the key
-- found there, plus `seen`, what this sweep has visited. A change to the bands
-- reshapes that list under the index, so the next search used to land somewhere
-- in the middle of the new list. Now:
--
--   * A CHANGE TO WHAT IS SEARCHED STARTS A NEW SWEEP AT THE BOTTOM: the band
--     mode, the level window, the search order, and (custom bands on) the bands
--     that are switched on. Detected by comparing a signature of those settings
--     rather than by hooking each editor, so every way in counts the same -- the
--     page, /gk set, Undo, a pasted setup, an officer's push over the sync --
--     including ways added later. Editing the custom list while custom bands are
--     OFF changes nothing searched, so it does not move the place.
--   * MOVING THE PLACE BY HAND moves only the cursor, and clears `seen` from the
--     new place to the end of the list so those groups are searched again. It
--     never resets the learned splits: that is what a new sweep does, not a move.

--- What decides the list the sweep walks. Adaptive splits are left out on
--- purpose: they are the sweep's own doing, not a setting.
local function BandsSignature()
	local parts = {
		tostring(GK.Config.Get("scan.bandMode")), tostring(GK.Config.Get("scan.minLevel")),
		tostring(GK.Groups.MaxLevel()), tostring(GK.Config.Get("scan.order")),
	}
	if not GK.Groups.IsAdaptive() then
		parts[#parts + 1] = GK.Groups.HasManualBands() and "list" or "none"
		for _, band in ipairs(GK.Groups.ManualBands()) do
			parts[#parts + 1] = band.low .. "-" .. band.high
		end
	end
	return table.concat(parts, "|")
end

--- Starts a new sweep at the bottom: the lowest band and the first class, with
--- nothing visited, no drain, and (adaptive) one range per class again. The
--- finished sweeps' count and the last sweep's figures are kept.
function Scheduler.Restart()
	if not state then return false end
	GK.Groups.ResetToWhole()
	state.cursor = 0
	state.lastKey = nil
	state.seen = {}
	state.seenCount = 0
	state.drain = nil
	state.timeouts = nil
	state.sweep = nil
	state.bandsSig = BandsSignature()
	rewindTo = nil
	return true
end

--- One redraw of every surface on the next frame, however many restarts land in this one (11 Dec 2026).
---
--- The guild lead: "when i change the active level to start with, it should update the button - do u see?"
--- The restart below happens the first time anything looks after a band edit -- usually the bands page
--- redrawing itself -- and told nobody, so the page said "Next: 25 - 25" while the bar's button still said
--- "Search: Warrior 30-30" until the next search. Deferred, not published here, because the look that finds
--- the change is itself inside a surface's redraw.
local redrawQueued = false
local function RedrawSoon()
	if redrawQueued or not GK.Bus then return end
	redrawQueued = true
	if not (GK.After and GK.After(0, function()
		redrawQueued = false
		GK.Bus.Changed()
	end)) then
		redrawQueued = false
	end
end

--- Restarts the sweep when what it searches has changed since it last looked.
--- @return boolean whether it restarted
FollowBands = function()
	local sig = BandsSignature()
	if state.bandsSig == sig then return false end
	local first = state.bandsSig == nil
	state.bandsSig = sig
	if first then return false end   -- a database from before this rule: nothing to compare
	Scheduler.Restart()
	GK.Debug("bands changed: the sweep starts again at the bottom")
	RedrawSoon()
	return true
end

Scheduler.FollowBands = function() return state ~= nil and FollowBands() end

--- Where the sweep stands, as an index into `groups`: a drain's own group, or
--- where Choose goes next.
local function PlaceIndex(groups)
	local drain = state.drain
	if drain and type(drain.slices) == "table" and #drain.slices > 0 then
		for i = 1, #groups do
			if groups[i].key == drain.key then return i end
		end
	end
	return Choose(groups)
end

--- The group the next search asks for, its index, and the list.
--- @return table|nil group, number|nil index, table groups
function Scheduler.Place()
	if not state then return nil, nil, {} end
	FollowBands()
	CancelDrain()
	local groups = Searched()
	if #groups == 0 then return nil, nil, groups end
	local index = PlaceIndex(groups)
	return groups[index], index, groups
end

--- Puts the place at groups[target]: the next search asks for it. A drain
--- under way belongs to the place being left and is dropped (its group stays
--- unvisited, so the sweep comes back to it). Everything from the target to
--- the end of the list is marked unvisited.
local function MoveTo(groups, target)
	state.drain = nil
	state.timeouts = nil
	rewindTo = nil
	local seen = state.seen or {}
	for i = target, #groups do seen[groups[i].key] = nil end
	local count = 0
	for _ in pairs(seen) do count = count + 1 end
	state.seen, state.seenCount = seen, count
	state.cursor = target - 1
	state.lastKey = target > 1 and groups[target - 1].key or nil
	GK.Bus.Publish("changed")
	return groups[target]
end

--- Whether the list is walked a band at a time across every class.
local function Across()
	return GK.Config.Get("scan.order") == "level"
end

--- Moves the place back to the bottom: the first group, with this sweep's
--- visits cleared. The learned splits stay.
--- @return table|nil the group the next search asks for
function Scheduler.MoveToStart()
	if not state then return nil end
	local _, _, groups = Scheduler.Place()
	if #groups == 0 then return nil end
	return MoveTo(groups, 1)
end

--- Moves the place to the band holding `level`. Class by class, that is the
--- current class's band; across all classes, the first class in that band.
--- @return table|nil group, string|nil reason
function Scheduler.MoveToLevel(level)
	if not state then return nil, L["BTN_NO_GROUPS"] end
	level = tonumber(level)
	local current, _, groups = Scheduler.Place()
	if not current then return nil, L["BTN_NO_GROUPS"] end
	if not level then return nil, L["SWEEP_FROM_USAGE"] end
	level = math.floor(level)
	for i = 1, #groups do
		local g = groups[i]
		if level >= g.low and level <= g.high and (Across() or g.classToken == current.classToken) then
			return MoveTo(groups, i)
		end
	end
	return nil, format(L["SWEEP_NO_BAND"], level)
end

--- Moves the place one band forward (+1) or back (-1), wrapping at the ends.
--- Class by class, that is the class's next band; across all classes, the
--- first class of the next band.
--- @return table|nil group
function Scheduler.Step(dir)
	if not state then return nil end
	local current, at, groups = Scheduler.Place()
	if not current then return nil end
	local count = #groups
	if not Across() then
		return MoveTo(groups, (at - 1 + (dir < 0 and -1 or 1)) % count + 1)
	end
	-- Across: the list is sorted by where each range starts, so a band is a run
	-- of equal `low`s.
	local function RowStart(i)
		while i > 1 and groups[i - 1].low == groups[i].low do i = i - 1 end
		return i
	end
	if dir < 0 then
		local start = RowStart(at)
		local prev = start > 1 and start - 1 or count
		return MoveTo(groups, RowStart(prev))
	end
	for i = at + 1, count do
		if groups[i].low ~= current.low then return MoveTo(groups, i) end
	end
	return MoveTo(groups, 1)
end

-- ---------------------------------------------------------------------------
-- Cycles
-- ---------------------------------------------------------------------------
-- The player asked for a continual sweep with completed cycles counted. A
-- cycle closes when every group has been visited at least once since the last
-- boundary. Under a plain round-robin that is simply one pass -- but the test
-- is still "every live key seen" rather than a query count, because the
-- partition changes shape mid-cycle: a split adds a key that has not been
-- visited, and counting to N would close a cycle over a group nobody queried.

--- Drops bookkeeping for groups that no longer exist.
---
--- The partition changes shape at runtime: a range that truncates splits into
--- two, a quiet pair merges back into one. Both retire a key. Left alone, a
--- retired key keeps counting toward the cycle -- so a cycle closes while a
--- live group has never been visited, and the coverage figure shown to the
--- player is a claim that is not true.
---
--- Cheap and idempotent, so it runs on every selection rather than trying to
--- detect exactly when the shape changed. An earlier version keyed off the
--- group COUNT, which misses the case that matters most: a split and a merge
--- in the same cycle leave the count unchanged while both key sets moved.
function Reconcile(groups)
	local live = {}
	for i = 1, #groups do live[groups[i].key] = true end

	if state.seen then
		local count = 0
		for key in pairs(state.seen) do
			if live[key] then count = count + 1 else state.seen[key] = nil end
		end
		state.seenCount = count
	end

	-- The learning rows too, and NOT against `live`: that is the active band
	-- mode only, so pruning against it would delete the adaptive partition's
	-- history the moment someone looked at manual bands. Reachable under either
	-- mode is the test.
	GK.Learning.PruneUnreachable(GK.Groups.ReachableKeys())
end

Scheduler.Reconcile = Reconcile

--- Marks a group as visited and closes the cycle when the set is complete.
--- @return boolean true if this visit completed a cycle
function Scheduler.MarkVisited(key, groupCount)
	if not state then return false end

	state.seen = state.seen or {}
	Reconcile(Searched())

	if not state.seen[key] then
		state.seen[key] = true
		state.seenCount = (state.seenCount or 0) + 1
	end

	if (state.seenCount or 0) >= groupCount then
		state.cycles = (state.cycles or 0) + 1
		state.seen = {}
		state.seenCount = 0

		-- Reports the rollover; does NOT reshape the partition here.
		--
		-- Reshaping from inside this function retires the range the caller is
		-- still holding, and the caller's next step reads that range's state --
		-- which recreates it, empty, exactly as §1t describes. It left one
		-- orphan row per sweep and advanced a race cursor on a phantom. The
		-- caller resets after it has finished with the group.
		return true
	end
	return false
end

-- ---------------------------------------------------------------------------
-- Settling one answer
-- ---------------------------------------------------------------------------

--- This sweep's counts, kept so Results and the debug log can say what the
--- draining did: ranges split, slices seen through (came back short of the
--- cap), groups narrowed into a drain, leaves still full at the narrowest
--- question, and slices given up on after two answers never came.
local function SweepStats()
	local sweep = state.sweep
	if type(sweep) ~= "table" then
		sweep = { splits = 0, drained = 0, narrowed = 0, saturated = 0, unseen = 0, queries = 0 }
		state.sweep = sweep
	end
	return sweep
end

-- How many answers a slice may fail to get before the sweep gives up on it for
-- this sweep. Two: a dropped query is usually the rate limit, and the retry
-- comes after the backoff; a slice that fails twice must not pin the sweep.
local MAX_TIMEOUTS = 2

-- A login within this long of the last answer resumes the sweep in progress,
-- splits and drain included; later than this it starts a new one from one range
-- per class. A drained sweep on a crowded realm is long, and a /reload in the
-- middle of it must not throw the work away.
Scheduler.RESUME_SECONDS = 2 * 60 * 60

--- Whether this recruiter's sweep walks the group `key` now.
local function IsSearched(key)
	for _, group in ipairs(Searched()) do
		if group.key == key then return true end
	end
	return false
end

local function SliceId(group)
	return format("%s|%s|%s", group.key, group.raceToken or "", group.zoneName or "")
end

--- Marks a group visited and, if that closed the sweep, ends it: the counts
--- become last sweep's, the drain is dropped and the partition goes back to
--- one range per class -- LAST, after everything that still needs the group.
local function Close(key)
	local ended = Scheduler.MarkVisited(key, #Searched())
	if ended then
		local sweep = SweepStats()
		sweep.endedAt = GK.API.GetTime()
		state.lastSweep = sweep
		state.sweep = nil
		state.drain = nil
		state.timeouts = nil
		GK.Debug("sweep %d done: %d queries, %d splits, %d seen through, %d narrowed, %d saturated, %d unseen, %.0fs",
			state.cycles or 0, sweep.queries or 0, sweep.splits or 0, sweep.drained or 0,
			sweep.narrowed or 0, sweep.saturated or 0, sweep.unseen or 0,
			(sweep.endedAt or 0) - (sweep.startedAt or sweep.endedAt or 0))
		GK.Groups.ResetToWhole()
	end
	return ended
end

--- Starts a drain of every race this class can be, on a full group that cannot
--- split. @return boolean whether there was anything to drain
local function StartRaceDrain(group)
	local slices = {}
	for _, race in ipairs(GK.Groups.RaceOrderFor(group.classToken)) do
		slices[#slices + 1] = { raceToken = race.token }
	end
	if #slices == 0 then return false end
	state.drain = { key = group.key, slices = slices, saturated = 0, fresh = 0 }
	return true
end

--- Drops a drain when scan.splitFullLevels is off. The group is marked
--- saturated (its unfiltered question came back full and nothing narrower
--- will be asked) and visited, which may close the sweep. Nothing is recorded
--- for the slices: the group's learning keeps the one unfiltered observation.
--- @return boolean whether a drain was dropped
--- @return boolean whether dropping it completed the sweep
CancelDrain = function()
	local drain = state and state.drain
	if not drain then return false, false end
	if Scheduler.SplitsFullLevels() then return false, false end
	state.drain = nil
	if not IsSearched(drain.key) then return true, false end
	local g = GK.Learning.GroupState(drain.key)
	if g then g.saturated = true end
	local sweep = SweepStats()
	sweep.saturated = sweep.saturated + 1
	GK.Debug("drain of %s dropped: %d slices not asked (split full levels is off)",
		drain.key, type(drain.slices) == "table" and #drain.slices or 0)
	return true, Close(drain.key)
end

--- What one answer means for the sweep. Called once per answered query (and
--- per query that never answered), AFTER its observation is recorded.
---
--- @param group     table   the group or slice that was asked (Next/Peek's answer)
--- @param truncated boolean the answer filled the cap
--- @param info      table|nil { timedOut = true } for a query that never answered;
---                  { own = n } the fresh players of the asked class it found
--- @return string outcome -- "split", "narrowed", "drained", "saturated", "retry",
---                  "unseen" or "visited"
--- @return boolean whether this answer completed the sweep
function Scheduler.Settle(group, truncated, info)
	if not state or not group then return "visited", false end
	-- A band change since the last look is older than this answer: the new sweep
	-- starts first, so what the answer starts (a split, a drain) belongs to it.
	FollowBands()
	info = info or {}
	local sweep = SweepStats()
	sweep.startedAt = sweep.startedAt or GK.API.GetTime()
	state.lastAnswerAt = time()

	-- An answer for a group that is no longer searched (the bands changed, or the group went to another recruiter,
	-- while it was on its way) is no visit: counted as one, it could end the sweep with a group never asked.
	if not IsSearched(group.key) then
		if not info.timedOut then sweep.queries = sweep.queries + 1 end
		return "visited", false
	end

	-- A query that never answered: once more, then give it up for this sweep.
	if info.timedOut then
		state.timeouts = state.timeouts or {}
		local id = SliceId(group)
		local tries = (state.timeouts[id] or 0) + 1
		state.timeouts[id] = tries
		if tries < MAX_TIMEOUTS then return "retry", false end
		state.timeouts[id] = nil
		sweep.unseen = sweep.unseen + 1
		truncated = false
	else
		sweep.queries = sweep.queries + 1
	end

	local narrowed = group.raceToken ~= nil or group.zoneName ~= nil
	local drain = state.drain
	local outcome

	-- A slice that was already out when the switch went off: its drain is
	-- dropped and its answer is not folded into anything.
	if narrowed and drain and drain.key == group.key and not Scheduler.SplitsFullLevels() then
		local _, ended = CancelDrain()
		return "saturated", ended
	end

	if narrowed and drain and drain.key == group.key then
		-- Off the list, wherever it sits (normally the head).
		for i = 1, #drain.slices do
			local s = drain.slices[i]
			if s.raceToken == group.raceToken and s.zoneName == group.zoneName then
				table.remove(drain.slices, i)
				break
			end
		end
		drain.fresh = (drain.fresh or 0) + (info.own or 0)

		if info.timedOut then
			outcome = "unseen"
		elseif truncated then
			local zones = (group.zoneName == nil) and GK.Groups.ZoneOrderFor(group.low, group.high) or {}
			if #zones > 0 then
				for i = #zones, 1, -1 do
					table.insert(drain.slices, 1, { raceToken = group.raceToken, zoneName = zones[i] })
				end
				sweep.narrowed = sweep.narrowed + 1
				outcome = "narrowed"
			else
				drain.saturated = drain.saturated + 1
				sweep.saturated = sweep.saturated + 1
				outcome = "saturated"
			end
		else
			sweep.drained = sweep.drained + 1
			outcome = "drained"
		end

		if #drain.slices > 0 then return outcome, false end

		-- The drain is done: one observation for it as a whole, so the group's
		-- learning describes the range, not an average single-race slice.
		local g = GK.Learning.GroupState(group.key)
		if g then g.saturated = (drain.saturated > 0) or nil end
		GK.Learning.RecordQuery(group.key, drain.fresh or 0, drain.saturated > 0, nil)
		state.drain = nil
		return outcome, Close(group.key)
	end

	if narrowed then
		-- A slice asked from outside a drain (a caller passing one by hand):
		-- nothing to continue, so it counts as a visit to its group.
		return "visited", Close(group.key)
	end

	if info.timedOut then return "unseen", Close(group.key) end

	if truncated then
		if GK.Groups.SplitOn(group) then
			sweep.splits = sweep.splits + 1
			return "split", false
		end
		-- Off: a full single level is the narrowest question asked.
		if Scheduler.SplitsFullLevels() and StartRaceDrain(group) then
			sweep.narrowed = sweep.narrowed + 1
			return "narrowed", false
		end
		local g = GK.Learning.GroupState(group.key)
		if g then g.saturated = true end
		sweep.saturated = sweep.saturated + 1
		return "saturated", Close(group.key)
	end

	local g = GK.Learning.GroupState(group.key)
	if g then g.saturated = nil end
	sweep.drained = sweep.drained + 1
	return "drained", Close(group.key)
end

--- Cycle number and how far through the current one the sweep is.
function Scheduler.Progress()
	if not state then return { cycles = 0, seen = 0, total = 0, fraction = 0 } end
	FollowBands()
	CancelDrain()   -- a drain the switch turned off is not "slices waiting"

	local groups = Searched()
	Reconcile(groups)
	local count = #groups

	-- Groups the sweep visited but could not see all of. "% covered" counts a
	-- truncating group as visited, which is right for cycle bookkeeping and
	-- wrong as a claim about coverage -- so the claim is reported separately
	-- rather than quietly folded into a percentage that would read as
	-- complete.
	--
	-- The flag is only a claim about a range that cannot be split. It survives
	-- a merge for the same reason the race cursor does -- the crowding is a
	-- property of the realm, not of the partition -- and for the same reason it
	-- must not be READ off a range that can still be split: nothing has queried
	-- the merged range at that size, so "could not be seen through" is not
	-- something anything has found out about it.
	--
	-- Left ungated this would have been reported after every sweep boundary and
	-- every login, which is now most of the time.
	local saturated = 0
	for i = 1, count do
		local group = groups[i]
		local g = GK.Learning.PeekGroup(group.key)
		local narrowedAsFarAsItGoes = not GK.Groups.WillSplit(group)
		if g and g.saturated and narrowedAsFarAsItGoes then
			saturated = saturated + 1
		end
	end

	-- What the draining did: this sweep's counts so far, and the last finished
	-- sweep's, which is the one worth showing once there is one.
	local sweep = state.sweep or {}
	local last = state.lastSweep
	local drain = state.drain

	return {
		cycles = state.cycles or 0,
		seen = state.seenCount or 0,
		saturated = saturated,
		total = count,
		fraction = (count > 0) and ((state.seenCount or 0) / count) or 0,
		splits = sweep.splits or 0,
		drained = sweep.drained or 0,
		narrowed = sweep.narrowed or 0,
		saturatedLeaves = sweep.saturated or 0,
		unseen = sweep.unseen or 0,
		pendingSlices = (drain and type(drain.slices) == "table") and #drain.slices or 0,
		splitFullLevels = Scheduler.SplitsFullLevels(),
		last = last and {
			splits = last.splits or 0, drained = last.drained or 0, narrowed = last.narrowed or 0,
			saturated = last.saturated or 0, unseen = last.unseen or 0, queries = last.queries or 0,
		} or nil,
	}
end

-- ---------------------------------------------------------------------------
-- Reporting
-- ---------------------------------------------------------------------------

--- Every group with what has been measured about it.
---
--- THIS IS THE READER the per-group learning had been missing. Yield and
--- conversion were recorded from the beginning and consumed only by the scoring
--- -- so when the weighted selection came out, an entire measured subsystem was
--- left writing to nobody. A previous `Explain` existed for this and had no
--- callers at all, which is why removing the weighting did not reveal the gap:
--- the gap was already there and was hidden by a function nothing invoked.
---
--- Selection does not consult any of this. That is the point of showing it:
--- "which classes and level bands are worth the clicks" is a question for the
--- player to answer, and the addon no longer answers it on their behalf.
---
--- Sorted by yield, which is the number that ranks. `queries` travels with it
--- for the reason every rate in this addon carries its sample size -- a group
--- queried twice is not evidence, however it looks.
function Scheduler.GroupReport()
	if not state then return {} end

	local groups = GK.Groups.All()
	local count = #groups
	local weekday, hour = GK.RealmTimeBucket()
	local Learning = GK.Learning

	local rows = {}
	for i = 1, count do
		local group = groups[i]
		local g = Learning.PeekGroup(group.key)
		rows[#rows + 1] = {
			key = group.key,
			label = GK.Groups.Label(group),
			yield = Learning.EstimateYield(group.key, count),
			conversion = Learning.ConversionRate(group.key, weekday, hour),
			queries = g and g.queries or 0,
			contacts = g and g.contacts or 0,
			joins = g and g.joins or 0,
		}
	end

	table.sort(rows, function(a, b)
		if a.yield ~= b.yield then return a.yield > b.yield end
		return a.key < b.key   -- stable, so the list does not shuffle on redraw
	end)
	return rows
end

-- ---------------------------------------------------------------------------
-- Lifecycle
-- ---------------------------------------------------------------------------

function Scheduler:OnInit(db)
	db.schedulerState = db.schedulerState or {}
	state = db.schedulerState

	-- `state.current` held the SWRR credit per group and is deliberately NOT
	-- initialised any more. Existing databases keep the stale table until
	-- something clears it; it is inert, and Reconcile no longer touches it.
	-- Left rather than deleted, for the reason Reconcile keeps unrecognised
	-- keys: it costs nothing and a downgrade would want it back.
	state.cursor = state.cursor or 0
	state.seen = state.seen or {}
	state.seenCount = state.seenCount or 0
	state.cycles = state.cycles or 0
end

function Scheduler:OnEnable()
	-- A LOGIN IS A SWEEP BOUNDARY. The partition records what the last sweep
	-- ran into (§1ae), and the last sweep was in a session that has ended --
	-- possibly days ago, on a realm with a different population. Waiting for
	-- the next rollover to re-measure means carrying that shape for a whole
	-- sweep first.
	--
	-- It also means a stale shape cannot outlive the code that created it: this
	-- rule shipped while a partition split under the old rules was still in
	-- saved variables, and without this it would have taken a completed sweep
	-- to clear rather than a reload.
	--
	-- EXCEPT a sweep answered within the last RESUME_SECONDS (2026-11-28). A
	-- drained sweep on a crowded realm runs long, and a /reload halfway through
	-- it would otherwise throw away its splits and its drain and start again
	-- from one range per class. That sweep is resumed as it stood. A new sweep
	-- clears what the old one had visited along with its shape.
	local recent = type(state.lastAnswerAt) == "number"
		and (time() - state.lastAnswerAt) < Scheduler.RESUME_SECONDS
		and type(state.sweep) == "table"   -- a sweep with answers in it, not yet finished
	if recent then
		FollowBands()   -- a resumed sweep still restarts if its bands changed since
		return
	end

	Scheduler.Restart()
end
