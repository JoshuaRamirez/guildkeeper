select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Sources/Who.lua" -- stamp
-- Who.lua
-- Layer: source. Runs one /who query and turns the result into candidates.
--
-- `C_FriendList.SendWho` is restricted (Guides/AddonDevelopment.md §1d), so
-- Query() MUST be reached from a hardware event -- a click or a keypress. This
-- file does not and cannot enforce that; only the caller knows how it got
-- here. What this file does own is everything *around* the call, which is
-- where all the value is: choosing the filter, noticing truncation, filtering
-- results against the ledger, and feeding what it learned back to the
-- scheduler.
--
-- Reading results is unrestricted, so once the query lands, all of the work
-- below is free.

local _, GK = ...
local L = GK.L

local Who = GK.NewModule("Who", "recruiting")

-- ---------------------------------------------------------------------------
-- Throttle
-- ---------------------------------------------------------------------------
-- The server rate-limits /who and simply drops queries sent too fast, without
-- saying so. A dropped query costs the player a click, which is the scarce
-- resource, so the button is disarmed rather than allowed to waste one.
--
-- G-7 in the guides records that the real server limit is unmeasured. This is
-- a conservative guess that the addon corrects downward from observation: a
-- query that never answers raises the interval.

local MIN_INTERVAL = 5
local RESPONSE_TIMEOUT = 8

-- Negative infinity, not zero. GetTime() is seconds since the client started,
-- so a zero here would read as "queried at launch" and silently refuse the
-- first query of every session made within the cooldown of logging in.
local lastQueryAt = -math.huge
local interval = MIN_INTERVAL
local pending = nil

-- Monotonic, so a timeout can tell whether it belongs to the query still in
-- flight or to one that already answered. Comparing timestamps would work
-- until two queries landed in the same frame.
local requestId = 0

--- Seconds until another query may be sent. Zero when ready.
function Who.CooldownRemaining()
	local elapsed = GK.API.GetTime() - lastQueryAt
	return math.max(0, interval - elapsed)
end

function Who.IsBusy()
	return pending ~= nil
end

-- ---------------------------------------------------------------------------
-- Results
-- ---------------------------------------------------------------------------

--- Turns one raw /who row into a candidate, or nil if it should be skipped.
local function ToCandidate(info, group)
	if type(info) ~= "table" then return nil end

	local fullName = info.fullName
	if not fullName or fullName == "" then return nil end

	-- Unguilded only, per REQUIREMENTS §5.2. /who reports the guild, so this
	-- costs nothing and guarantees every click lands on someone who can
	-- actually accept.
	if GK.Config.Get("scan.unguildedOnly") then
		local guild = info.fullGuildName
		if guild and guild ~= "" then return nil end
	end

	local name, realm = GK.SplitFullName(fullName)

	return {
		name = name,
		realm = realm,
		fullName = GK.TargetName(name, realm) or fullName,
		level = info.level,
		classToken = info.filename,   -- locale-independent
		className = info.classStr,    -- display only
		race = info.raceStr,
		zone = info.area,
		guild = info.fullGuildName,
		source = "who",
		-- From the player's own class and level, NOT from the group that was
		-- queried. A Hunter query returns Demon Hunters too (Groups.lua, "What
		-- a filter can actually match"), and filing them under HUNTER would
		-- build one class's conversion rate out of another class's players.
		group = GK.Groups.GroupFor(info.filename, info.level),
	}
end

-- ---------------------------------------------------------------------------
-- Settling G-13 from ordinary use
-- ---------------------------------------------------------------------------
-- Does `totalNumWhos` report the true number of matching players, or is it
-- capped at 50 like `numWhos`? The documentation says both, four lines apart.
--
-- No experiment is needed. Every query already returns both numbers, and a
-- sweep runs hundreds of them across ranges chosen precisely because they are
-- crowded. The evidence walks past on its own; it only has to be written down.
--
-- Two observations decide it, and they are asymmetric:
--
--   * ONE total above the cap PROVES the total is real. A single counter-
--     example settles it forever, so `highestTotal` is kept rather than a flag.
--   * Totals never exceeding the cap, across many sets that filled the cap, is
--     only evidence -- absence of proof. So it is reported as a count, and the
--     verdict stays "probably capped" rather than becoming a claim.
--
-- Persisted, because the interesting case is rare and a session is short.

local function NoteTotalSignal(shown, total, cap)
	local db = GK.db
	if not db or not db.scan then return end

	local seen = db.scan.whoTotals
	if not seen then
		seen = { filledCap = 0, totalExceeded = 0, highestTotal = 0, totalDiffered = 0 }
		db.scan.whoTotals = seen
	end

	if total > (seen.highestTotal or 0) then seen.highestTotal = total end
	if total > shown then seen.totalExceeded = (seen.totalExceeded or 0) + 1 end

	-- `totalExceeded` proves `total <= shown`, which is not the same as
	-- `total == shown`: it leaves open that the server sometimes reports FEWER
	-- than it returned. Nothing suggests it does, and that is the point --
	-- "nothing suggests it" was an assumption sitting inside a resolved gap
	-- (§1n). One more counter turns it into a measurement, at no cost.
	if total ~= shown then
		seen.totalDiffered = (seen.totalDiffered or 0) + 1
	end

	-- Only sets that FILLED the cap are evidence. A query returning four rows
	-- says nothing about what the server does when it has more to report, and
	-- counting those would let quiet ranges manufacture a verdict.
	if shown >= cap then seen.filledCap = (seen.filledCap or 0) + 1 end
end

-- How many cap-filling results are needed before silence means something.
local TOTAL_SIGNAL_EVIDENCE = 20

--- What the addon has established about `totalNumWhos`.
---
--- @return string verdict -- "real", "probably-capped", or "unknown"
--- @return table  evidence
function Who.TotalSignal()
	local db = GK.db
	local seen = db and db.scan and db.scan.whoTotals
	if not seen then return "unknown", { filledCap = 0, highestTotal = 0 } end

	if (seen.totalExceeded or 0) > 0 then return "real", seen end
	if (seen.filledCap or 0) >= TOTAL_SIGNAL_EVIDENCE then
		return "probably-capped", seen
	end
	return "unknown", seen
end

Who.TOTAL_SIGNAL_EVIDENCE = TOTAL_SIGNAL_EVIDENCE

--- Reads the current result set.
--- @return table candidates, boolean truncated, number rawCount, table races
local function ReadResults(group)
	local shown, total = GK.API.GetNumWhoResults()
	shown = shown or 0
	total = total or shown

	local candidates = {}
	-- EVERY row the server returned, including the guilded ones ToCandidate
	-- discards. The filter check must see the server's whole answer, or a run
	-- of guilded players could hide a mismatch.
	local rows = {}

	for i = 1, shown do
		local info = GK.API.GetWhoInfo(i)
		if type(info) == "table" then
			rows[#rows + 1] = {
				level = info.level,
				classToken = info.filename,
				race = info.raceStr,
			}

			-- Every row teaches which races a class appears as, which is what
			-- lets a substring-contaminated class be searched cleanly later.
			-- Free: the row is already in hand, and a Demon Hunter arriving in
			-- a Hunter result is itself the observation that makes the next
			-- Hunter query avoid its races.
			GK.Learning.NoteClassRace(info.filename, info.raceStr)

			-- The watch list sees every row, guilded ones too (2.5.19): someone
			-- removed for cause turning up anywhere is what he wants to know.
			if GK.WatchList and info.fullName then
				GK.WatchList.Notice("who", info.fullName, nil, info.guid)
			end
		end
		local candidate = ToCandidate(info, group)
		if candidate then
			candidates[#candidates + 1] = candidate
		end
	end

	-- Two truncation signals, OR'd. One is a server-reported total larger than
	-- the set returned; the other is a set that exactly fills the cap.
	--
	-- An earlier comment here called the first one "the reliable one". Nothing
	-- supports that, and it may not fire at all: the documentation contradicts
	-- itself on whether `totalNumWhos` is capped at 50 alongside `numWhos`
	-- (Guides/AddonDevelopment.md §1n, D-5/G-13). Under one reading this is two
	-- signals; under the other it is one signal and a decoration.
	--
	-- The OR is what makes that safe to not know -- truncation is caught either
	-- way. Below, the addon settles it rather than leaving it unknown.
	local cap = GK.Config.Get("scan.resultCap")
	local truncated = (total > shown) or (shown >= cap)

	NoteTotalSignal(shown, total, cap)

	return candidates, truncated, shown, rows
end

--- Drops anyone the ledger says is not currently contactable.
---
--- Also harvests a signal on the way past. Anyone who appears in a /who
--- result AND is already in the ledger was online after we whispered them, so
--- they almost certainly saw it -- which is exactly what REQUIREMENTS §9's presence-aware
--- rule needs to distinguish "ignored me" from "never read it". The sweep is
--- already looking at these rows, so the observation costs nothing.
---
--- Someone the ledger would let us whisper, but whose row puts them in a
--- dungeon, raid or battleground (GK.IsInstanceZone, Core/Compat.lua), is held
--- rather than passed on (his words, 2026-11-23: "have it skip people who are
--- in a dungeon"). Held means nothing at all is written: no contact, no
--- refusal, no ledger entry, so the next sweep that finds them outside it
--- offers them as usual. A search hit already waiting in the queue from an
--- earlier sweep, now seen inside one, leaves the queue the same way. Replies
--- and chat leads are not search hits and stay where they are.
---
--- @return table eligible, table held
local function FilterEligible(candidates)
	local eligible, held, now = {}, {}, time()
	for i = 1, #candidates do
		local candidate = candidates[i]
		local key = GK.Ledger.PlayerKey(nil, candidate.name, candidate.realm)
		if key then
			local eligibleNow = GK.Ledger.IsEligible(key, now)
			if not eligibleNow then
				GK.Observer.NoteStillOnline(key)
			elseif GK.IsInstanceZone(candidate.zone) then
				candidate.key = key
				held[#held + 1] = candidate
				local queued = GK.Queue.Get(key)
				if queued and queued.source == "who" then GK.Queue.Remove(key, true) end
			else
				candidate.key = key
				eligible[#eligible + 1] = candidate
			end
		end
	end
	return eligible, held
end

-- ---------------------------------------------------------------------------
-- Verifying the filter is honoured
-- ---------------------------------------------------------------------------
-- The whole query model rests on the server honouring a filter this addon
-- assembles and never sees parsed: the client forwards the string untouched
-- (Guides/AddonDevelopment.md §1h). If any component is ignored, the failure is
-- silent and total in a specific way -- every group returns the same
-- population, and the scheduler spends its life ranking noise.
--
-- All three components are checkable from the answer, which is cheaper and
-- more honest than asking anyone to run an experiment:
--
--   level  every returned row's level inside the requested band
--   class  every returned row's class among those the filter string can match
--   race   every returned row's race among those the filter string can match
--
-- One row that disagrees proves that component was dropped.
--
-- "Among those it can match" rather than "equal to" is load-bearing, and it
-- was learned the hard way. `c-` and `r-` match substrings, so a Hunter query
-- legitimately returns Demon Hunters. Under an equality test the first such
-- row read as proof the server had ignored `c-` entirely -- and the verdict
-- latches, so a self-check meant to catch a silent failure would instead have
-- reported a permanent failure that was not happening.

local verdict = { level = nil, class = nil, race = nil }

--- Per-component verdicts: true honoured, false ignored, nil not yet observed.
function Who.FilterVerdict()
	return verdict
end

local warned = {}

local function Judge(component, matched, mismatched, message)
	if matched + mismatched == 0 then return end

	if mismatched > 0 then
		if verdict[component] ~= false then
			verdict[component] = false
			if not warned[component] then
				warned[component] = true
				GK.Warn(message)
			end
		end
	elseif verdict[component] == nil then
		verdict[component] = true
		GK.Debug("%s filter honoured (%d rows)", component, matched)
	end
end

--- Counts, per component, the rows that fit what was asked for and those that do not.
---
--- Reads EVERY row the server returned, before the guild and eligibility
--- filters remove any. Judging only the survivors would let a run of guilded
--- or already-contacted rows hide a mismatch -- a sampling error that makes a
--- verification pass while checking the wrong population.
local function Tally(request, rows)
	local group = request.group
	local low, high = group.low, group.high

	local allowedClasses = GK.Groups.ClassFilterMatches(group.classToken)

	local lvlOk, lvlBad = 0, 0
	local clsOk, clsBad = 0, 0
	local raceOk, raceBad = 0, 0

	for i = 1, #rows do
		local row = rows[i]

		if row.level then
			if row.level >= low and row.level <= high then lvlOk = lvlOk + 1
			else lvlBad = lvlBad + 1 end
		end

		-- Compared on the TOKEN, so a locale never enters the judgement. The
		-- allowed set is derived from the localized names, but what it holds
		-- is tokens.
		if row.classToken and group.classToken then
			if allowedClasses[row.classToken] then clsOk = clsOk + 1
			else clsBad = clsBad + 1 end
		end

		-- Races have only their localized names here, so the substring test is
		-- applied directly. It collides far more often than classes do: Orc
		-- inside Mag'har Orc, Gnome inside Mechagnome, Elf inside four others.
		if request.askedRace and row.race then
			if GK.Groups.Contains(row.race, request.askedRace.localized) then
				raceOk = raceOk + 1
			else
				raceBad = raceBad + 1
			end
		end
	end

	return { lvlOk = lvlOk, lvlBad = lvlBad, clsOk = clsOk, clsBad = clsBad, raceOk = raceOk, raceBad = raceBad }
end

--- Judges each component of the filter by the rows counted.
local function VerifyFilter(t)
	Judge("level", t.lvlOk, t.lvlBad, L["WHO_LEVEL_IGNORED"])
	Judge("class", t.clsOk, t.clsBad, L["WHO_CLASS_IGNORED"])
	Judge("race", t.raceOk, t.raceBad, L["WHO_RACE_IGNORED"])
end

--- Whether an answer belongs to another /who: one the player typed, or one another addon sent (LayerSwap uses /who too).
--- WHO_LIST_UPDATE names no query, so only the rows can tell. Taken as ours, such an answer filed strangers' numbers
--- under the group, and proved the filter ignored for the rest of the session.
---
--- It is another's when no row fits the level and none the class, or when a component the server has honoured before is
--- missed by most rows: a server does not stop honouring a filter, and one player who has just gained a level is not
--- most rows. An empty answer says nothing and stays ours.
local function IsAnothers(t)
	if t.lvlOk == 0 and t.lvlBad > 0 and t.clsOk == 0 and t.clsBad > 0 then return true end
	return (verdict.level == true and t.lvlBad > t.lvlOk) or (verdict.class == true and t.clsBad > t.clsOk)
end

-- ---------------------------------------------------------------------------
-- Query
-- ---------------------------------------------------------------------------

local function Finish(candidates, truncated, rawCount, held)
	held = held or {}
	local request = pending
	pending = nil
	if not request then return end

	local group = request.group

	-- Only this group's own class counts toward its yield, even though every
	-- candidate is handed on. Yield is multiplied by a conversion rate built
	-- from the same population, and a substring collision breaks that pairing:
	-- counting the Demon Hunters a Hunter query drags in would inflate one
	-- factor of the score while the other still excluded them.
	--
	-- The bycatch is not discarded -- it is already paid for, it is genuinely
	-- unguilded, and it is attributed to its own group on the way past.
	--
	-- Someone held because they are in a dungeon (FilterEligible) still counts:
	-- they are fresh and unguilded, only busy, and a group whose players are
	-- often in dungeons must not learn that it finds nobody.
	local own = 0
	for i = 1, #candidates do
		if candidates[i].classToken == group.classToken then own = own + 1 end
	end
	for i = 1, #held do
		if held[i].classToken == group.classToken then own = own + 1 end
	end

	-- RECORD FIRST, RESHAPE SECOND. Settling the answer can retire this very
	-- range -- a split hands its state to two children and deletes it, a reset
	-- folds it into its class -- and writing the observation afterwards
	-- recreated the key that had just been deleted. In live saved variables the
	-- signature was exact: every split class carried a leftover parent row
	-- holding one query and a yield of zero, counted forever by anything
	-- averaging the table. The successor also inherits the freshest measurement.
	--
	-- RAW IS ONLY MEASURED BY AN UNFILTERED QUERY. It answers "can one query
	-- see through this range", and a query narrowed to one race answers a
	-- different question -- how crowded the range is for THAT race. Live:
	-- PALADIN:90-90 averaged 27.9 rows while carrying a race cursor, so part of
	-- that average was single-race queries.
	--
	-- A NARROWED SLICE RECORDS NOTHING ON ITS OWN (2026-11-28). A crowded level
	-- now drains every race (and zone) in one sweep, and folding each slice's
	-- answer into the group would make its yield the average single-race slice
	-- and its truncated flag whatever the last slice said. The scheduler sums
	-- the drain and records it once, as one observation of the whole range.
	local narrowed = request.askedRace ~= nil or request.askedZone ~= nil
	if not narrowed then
		GK.Learning.RecordQuery(group.key, own, truncated, rawCount)
	end

	-- Then the reshape, then the visit, then -- last, inside the scheduler --
	-- any sweep-boundary reset, after everything that still needs this group.
	-- Marking the visit BEFORE the split used to let the last group of a sweep
	-- close it, split, and have the reset merge the halves straight back
	-- unqueried.
	local outcome, sweepEnded = GK.Scheduler.Settle(group, truncated, { own = own })
	GK.Debug("who %s: %d rows%s -> %s%s", GK.Groups.Label(group), rawCount or 0,
		truncated and " (full)" or "", outcome, sweepEnded and ", sweep done" or "")

	if request.callback then
		request.callback(candidates, {
			group = group,
			truncated = truncated,
			rawCount = rawCount,
			freshCount = #candidates,
			ownCount = own,
			inInstanceCount = #held,
			outcome = outcome,
			sweepEnded = sweepEnded,
		})
	end
end

--- Sends one /who for the given group.
---
--- MUST be called from a hardware event. Returns false and a reason when the
--- query cannot be sent, so the caller can tell the player why their click did
--- nothing rather than leaving them to guess.
function Who.Query(group, callback)
	-- Checked before the cooldown, because this is not a wait -- it will not
	-- clear on its own, and telling the player to wait for it would be a lie.
	if GK.IsWhoDisabled() then return false, L["WHO_DISABLED"] end

	if pending then return false, L["WHO_BUSY"] end

	local remaining = Who.CooldownRemaining()
	if remaining > 0 then
		return false, format(L["WHO_COOLDOWN"], math.ceil(remaining))
	end

	-- The slice asks for what it carries: a race and a zone when the scheduler
	-- is draining a crowded level (Scheduler.lua, "Draining"), nothing more
	-- for a whole range.
	local raceToken, zoneName = group.raceToken, group.zoneName

	requestId = requestId + 1
	local id = requestId

	local askedRace = GK.Groups.RaceByToken(raceToken)

	pending = {
		id = id,
		group = group,
		callback = callback,
		askedRace = askedRace,
		askedZone = zoneName,
	}
	lastQueryAt = GK.API.GetTime()

	-- Route results to the Who UI rather than the chat frame. Without this,
	-- every query dumps its whole result set into the player's chat, which
	-- during a click grind is unusable.
	GK.API.SetWhoToUi(true)
	GK.API.SendWho(GK.Groups.Filter(group, raceToken, zoneName), GK.WhoOrigin())

	-- A query the server silently dropped never fires WHO_LIST_UPDATE. Without
	-- a timeout the addon would wait forever and the button would stay dead.
	GK.After(RESPONSE_TIMEOUT, function()
		if pending and pending.id == id then
			pending = nil

			-- No answer came, so the answer handler never switched the flag off.
			-- Left on, the player's own /who opens the Who window and prints
			-- nothing in chat, and another addon that uses /who (LayerSwap) works
			-- against a setting it did not choose (Tests/who-flag.lua).
			GK.API.SetWhoToUi(false)

			-- Back off. The server told us nothing, so the only honest reading
			-- is that we are asking too often.
			interval = math.min(interval + 2, 30)

			-- Told to the sweep, which asks once more and then gives the slice
			-- up for this sweep, so a query the server keeps dropping cannot
			-- hold the sweep (or a drain) on itself.
			local outcome = GK.Scheduler.Settle(group, false, { timedOut = true })
			GK.Debug("who %s: no answer -> %s", GK.Groups.Label(group), outcome)

			if callback then
				callback({}, { group = group, timedOut = true, freshCount = 0 })
			end
		end
	end)

	return true
end

--- Looks one player up by name, to learn their level.
---
--- A chat message carries no level, and nothing but /who can supply one, so
--- this is how a chat lead is held to the level bands. MUST be called from a
--- hardware event, like Query. It shares Query's cooldown and its one slot in
--- flight, but none of the sweep's bookkeeping: a lookup is not a group, and
--- recording it would put a one-row result into the learning.
---
--- @param callback function(level|nil, info) -- level nil when not found
function Who.Lookup(candidate, callback)
	if GK.IsWhoDisabled() then return false, L["WHO_DISABLED"] end
	if pending then return false, L["WHO_BUSY"] end
	local remaining = Who.CooldownRemaining()
	if remaining > 0 then
		return false, format(L["WHO_COOLDOWN"], math.ceil(remaining))
	end
	if not candidate or not candidate.name then return false end

	requestId = requestId + 1
	local id = requestId
	pending = { id = id, lookup = candidate, callback = callback }
	lastQueryAt = GK.API.GetTime()

	GK.API.SetWhoToUi(true)
	GK.API.SendWho(format('n-"%s"', candidate.name), GK.WhoOrigin())

	GK.After(RESPONSE_TIMEOUT, function()
		if pending and pending.id == id then
			pending = nil
			GK.API.SetWhoToUi(false) -- as in Query's timeout: no answer came to switch it off
			interval = math.min(interval + 2, 30)
			if callback then callback(nil, { timedOut = true }) end
		end
	end)
	return true
end

--- The level of the row naming this candidate, from the result in hand.
--- `n-` is a substring match, so the row must be THIS player, not a longer
--- name that contains theirs.
---
--- @return number|nil level
--- @return boolean anothers  there are rows and none contains the name asked for: the answer to another /who, which used
---   to drop the lead as "not found"
local function LookupLevel(candidate)
	local shown = GK.API.GetNumWhoResults() or 0
	local wantName = candidate.name and candidate.name:lower()
	local rows, fitting = 0, 0
	local wantRealm = candidate.realm and candidate.realm:lower()
	for i = 1, shown do
		local info = GK.API.GetWhoInfo(i)
		if type(info) == "table" and info.fullName then
			local name, realm = GK.SplitFullName(info.fullName)
			if name and name:lower() == wantName
				and (not wantRealm or not realm or realm:lower() == wantRealm) then
				return info.level, false
			end
			rows = rows + 1
			if info.fullName:lower():find(wantName, 1, true) then fitting = fitting + 1 end
		end
	end
	return nil, rows > 0 and fitting == 0
end

-- ---------------------------------------------------------------------------
-- Lifecycle
-- ---------------------------------------------------------------------------

function Who:OnEnable()
	GK.On("WHO_LIST_UPDATE", function()
		if not pending then return end

		if pending.lookup then
			local request = pending
			local level, anothers = LookupLevel(request.lookup)
			if anothers then return end -- ours is still to come, or the timeout
			pending = nil
			interval = math.max(MIN_INTERVAL, interval - 0.5)
			GK.API.SetWhoToUi(false)
			if request.callback then
				request.callback(level, { timedOut = false })
			end
			return
		end

		local group = pending.group
		local candidates, truncated, rawCount, rows = ReadResults(group)

		local tally = Tally(pending, rows)
		if IsAnothers(tally) then return end -- ours is still to come, or the timeout
		VerifyFilter(tally)

		local eligible, held = FilterEligible(candidates)

		-- The query answered, so the current interval is survivable. Ease back
		-- toward the floor rather than snapping, so one lucky response does
		-- not undo a genuine backoff.
		interval = math.max(MIN_INTERVAL, interval - 0.5)

		GK.API.SetWhoToUi(false)
		Finish(eligible, truncated, rawCount, held)
	end)
end
