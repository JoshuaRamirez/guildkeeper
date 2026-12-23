select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Scheduler/Learning.lua" -- stamp
-- Learning.lua
-- Layer: scheduler. What the addon has learned about the query space.
--
-- Shared across guilds by decision (REQUIREMENTS §9.1): which class and level
-- ranges are receptive is a fact about the REALM'S POPULATION, not about the
-- recruiter's guild. Sharing learns fastest, since every conversion anywhere
-- feeds one set of weights.
--
-- Two quantities, measured very differently, and the difference is the point:
--
--   FreshYield      how many uncontacted unguilded players a query returns.
--                   An exponential moving average, so it tracks the present
--                   rather than the lifetime. This is the depletion signal:
--                   contacting people consumes them, so a drained group's
--                   yield falls even while its historical conversion rate
--                   stays high, and the scheduler rotates away without any
--                   separate exhaustion rule.
--
--   ConversionRate  what fraction of contacts became members. A ratio of
--                   small counts is noise, so this is never used raw -- see
--                   the shrinkage section below.

local _, GK = ...
local L = GK.L

local Learning = GK.NewModule("Learning", "recruiting")

local state

-- ---------------------------------------------------------------------------
-- State
-- ---------------------------------------------------------------------------

local function GroupState(key)
	if not state then return nil end
	state.groups = state.groups or {}
	local g = state.groups[key]
	if not g then
		g = {
			queries = 0,
			contacts = 0,
			joins = 0,
			yield = nil, ---@type number|nil -- nil means never queried; see EstimateYield
			lastVisitAt = 0,  -- in queries, not seconds; see EstimateYield
			buckets = {},
		}
		state.groups[key] = g
	end
	g.buckets = g.buckets or {}
	return g
end

Learning.GroupState = GroupState

-- Declared HERE, above RecordQuery, and not next to the function that reads
-- them. Lua resolves a name against the locals visible at that point in the
-- file, so a `local` written further down does not exist yet for code above
-- it: RecordQuery's invalidation was assigning a GLOBAL of the same name while
-- TypicalYield read the local, and the cache was never once invalidated. It
-- computed on the first call -- when nothing had been measured -- and stayed
-- frozen at that answer, and at nil, for the rest of the session.
--
-- Silent in both directions: correct-looking code, plus a stray global in the
-- client's shared namespace. Tests/run.lua now fails on any new global.
local typicalYield, typicalDirty = nil, true

--- Drops state for group keys nothing can ask for any more.
---
--- These are not inert. InheritSplit refuses to overwrite a child that already
--- has queries against it, so a stale row left over from an earlier partition
--- BLOCKS the inheritance and the new range starts life carrying numbers from a
--- different era. Live saved variables held nineteen of them.
---
--- @param reachable table set of keys that are still askable, from
---        Groups.ReachableKeys -- both band modes, not just the active one.
function Learning.PruneUnreachable(reachable)
	if not state or not state.groups or not reachable then return 0 end

	-- Nothing reachable at all means the partition has not been built yet, not
	-- that every group died. Refusing to act on an empty answer is the
	-- difference between a repair and a wipe.
	if not next(reachable) then return 0 end

	local dropped = 0
	for key in pairs(state.groups) do
		if not reachable[key] then
			state.groups[key] = nil
			dropped = dropped + 1
		end
	end
	if dropped > 0 then typicalDirty = true end
	return dropped
end

--- Reads a group's state WITHOUT creating it.
---
--- GroupState creates on demand, which is right on the write paths and wrong
--- on every read: a display that walked every group would materialise a state
--- entry for each one, persist them, and make "never queried" indistinguishable
--- from "queried and empty" for the rest of the addon's life.
function Learning.PeekGroup(key)
	if not state or not state.groups then return nil end
	return state.groups[key]
end

local function BucketKey(weekday, hour)
	return format("%d:%d", weekday, hour)
end

Learning.BucketKey = BucketKey

-- ---------------------------------------------------------------------------
-- Recording
-- ---------------------------------------------------------------------------

--- Records the outcome of one query against a group.
---
--- @param key        string   group key
--- @param freshCount number   candidates that survived the ledger -- the yield
--- @param truncated  boolean  whether the result set hit the cap
--- @param rawCount   number   rows the server returned -- what truncation means
---
--- Both are kept, and keeping only one was a real bug. Yield answers "is this
--- group worth a click"; raw answers "can I see through this range". They come
--- apart completely once the ledger is large: a range can return the full fifty
--- rows every time while yielding one fresh person, because the other
--- forty-nine were contacted last week.
function Learning.RecordQuery(key, freshCount, truncated, rawCount)
	local g = GroupState(key)
	if not g then return end

	g.queries = g.queries + 1
	state.totalQueries = (state.totalQueries or 0) + 1
	g.lastVisitAt = state.totalQueries
	g.truncated = truncated or nil

	-- Exponential moving average. A window of N gives alpha = 1/N, so the
	-- estimate forgets roughly N queries back -- long enough to be stable,
	-- short enough that a group drained this session stops looking rich.
	local window = GK.Config.Get("scheduler.freshYieldWindow")
	local alpha = 1 / math.max(1, window)

	if g.yield == nil then
		g.yield = freshCount
	else
		g.yield = g.yield + alpha * (freshCount - g.yield)
	end

	-- Same window, separate series. Only recorded when the caller supplies it,
	-- so a group whose raw count was never observed reports nil rather than a
	-- confident zero.
	typicalDirty = true

	if type(rawCount) == "number" then
		if g.raw == nil then
			g.raw = rawCount
		else
			g.raw = g.raw + alpha * (rawCount - g.raw)
		end
	end
end

-- ---------------------------------------------------------------------------
-- Which races a class actually appears as
-- ---------------------------------------------------------------------------
-- Collected so a class whose name contains another class's name can be
-- searched cleanly. "Hunter" occurs inside "Demon Hunter" and the /who class
-- filter is a substring match with no exact form (§1h, §1r), so a Hunter query
-- returns both -- but Demon Hunter is restricted to a handful of races, and
-- asking for any OTHER race returns Hunters alone.
--
-- OBSERVED, not tabulated. The allowed races are exactly the sort of fact that
-- goes stale: void elves became demon hunters in 12.0.0, so a table written a
-- patch earlier would now be quietly wrong and would send the addon looking
-- for clean hunters among void elves. Every /who row already carries a class
-- and a race, so the addon can simply watch.

--- Records that this class was seen as this race.
---
--- @param race string localized race name, as /who reports it
---
--- Stored by TOKEN, never by the name that arrived. `/who` reports races by
--- display name -- `WhoInfo.raceStr` has no token field, unlike its class
--- column -- so the name is translated on the way in.
---
--- Keying on the display name would make every observation unreadable to the
--- same client after a locale change, which is the exact failure that made
--- group keys carry class tokens. It nearly shipped that way here, in the same
--- session that filed the rule.
---
--- An unrecognised race is dropped rather than stored under its name: it is
--- one this client would never query, so a record of it could only mislead.
function Learning.NoteClassRace(classToken, race)
	if not state or not classToken then return end

	local token = GK.Groups.RaceTokenByName(race)
	if not token then return end

	state.classRaces = state.classRaces or {}
	local seen = state.classRaces[classToken]
	if not seen then
		seen = {}
		state.classRaces[classToken] = seen
	end
	seen[token] = (seen[token] or 0) + 1
end

--- Races this class has been observed as, as a set of TOKENS.
function Learning.ClassRaces(classToken)
	if not state or not state.classRaces then return nil end
	return state.classRaces[classToken]
end

--- Records that someone from this group was contacted.
function Learning.RecordContact(key, weekday, hour)
	local g = GroupState(key)
	if not g then return end

	g.contacts = g.contacts + 1
	state.contacts = (state.contacts or 0) + 1

	if GK.Config.Get("scheduler.timeBucketsEnabled") then
		local bk = BucketKey(weekday, hour)
		local bucket = g.buckets[bk]
		if not bucket then
			bucket = { contacts = 0, joins = 0 }
			g.buckets[bk] = bucket
		end
		bucket.contacts = bucket.contacts + 1
	end
end

--- Records that someone from this group joined the guild.
---
--- Attributed to the bucket the CONTACT happened in, not the join: the
--- question being learned is "when is it worth whispering people", and the
--- answer belongs to the moment of outreach.
function Learning.RecordJoin(key, weekday, hour)
	local g = GroupState(key)
	if not g then return end

	g.joins = g.joins + 1
	state.joins = (state.joins or 0) + 1

	if GK.Config.Get("scheduler.timeBucketsEnabled") then
		local bucket = g.buckets[BucketKey(weekday, hour)]
		if bucket then
			bucket.joins = bucket.joins + 1
		end
	end
end

--- Seeds two child groups from the parent they were split out of.
---
--- Without this, every split orphans the parent's accumulated data — which is
--- exactly what the earlier hand-tuned band change did, stranding a third of
--- everything learned in keys nothing reads any more. Since splitting is now
--- routine rather than a one-off migration, orphaning would compound.
---
--- Counts are divided rather than copied whole. The children between them cover
--- the parent's population once, not twice, and duplicating the evidence would
--- let a group's confidence grow simply by being subdivided.
---
--- DIVIDED EXACTLY: the left child takes the floor of half and the right the
--- rest, so a split followed by the reset's merge gives back the very numbers it
--- started from. Flooring both halves lost one count per odd split, and with a
--- range bisected six deep every sweep, a single contact or join was gone after
--- the first sweep that split its range.
function Learning.InheritSplit(parentKey, leftKey, rightKey)
	if not state or not state.groups then return end
	local parent = state.groups[parentKey]
	if not parent then return end

	local function part(n, isRight)
		n = n or 0
		local half = math.floor(n / 2)
		return isRight and (n - half) or half
	end

	for _, childKey in ipairs({ leftKey, rightKey }) do
		local child = GroupState(childKey)
		local isRight = childKey == rightKey
		if child and (child.queries or 0) == 0 then
			child.contacts = part(parent.contacts, isRight)
			child.joins = part(parent.joins, isRight)
			child.queries = part(parent.queries, isRight)
			child.lastVisitAt = parent.lastVisitAt
			-- Yield is fresh players per query OF THIS RANGE, and each child
			-- covers about half the parent's players, so each starts at half the
			-- parent's yield. The merge adds the children's yields back up, so
			-- split-then-merge is neutral; carrying the whole yield to both made
			-- every sweep's reset double it, compounding across sweeps.
			child.yield = parent.yield and parent.yield / 2 or nil

			-- Handed to the cap band only, the right child of the first split
			-- and the range most likely still to be too crowded to see through.
			if isRight then child.saturated = parent.saturated end

			child.buckets = {}
			for bucketKey, bucket in pairs(parent.buckets or {}) do
				child.buckets[bucketKey] = {
					contacts = part(bucket.contacts, isRight),
					joins = part(bucket.joins, isRight),
				}
			end
		end
	end

	-- The parent is gone from the partition; drop its state so it does not sit
	-- in saved variables forever.
	state.groups[parentKey] = nil
	typicalDirty = true
end

--- Moves a group's learning to a new key: the class's one range rebuilt to a
--- changed search window (Groups.ResetToWhole). Folded in when the new key
--- already holds learning, so nothing measured under either key is lost.
function Learning.Rekey(oldKey, newKey)
	if not state or not state.groups or oldKey == newKey then return end
	local old = state.groups[oldKey]
	if not old then return end
	local into = state.groups[newKey]
	state.groups[oldKey] = nil
	if not into then
		state.groups[newKey] = old
		return
	end
	for _, field in ipairs({ "contacts", "joins", "queries" }) do
		into[field] = (into[field] or 0) + (old[field] or 0)
	end
	if into.yield == nil then into.yield = old.yield end
	if into.raw == nil then into.raw = old.raw end
	into.lastVisitAt = math.max(into.lastVisitAt or 0, old.lastVisitAt or 0)
	into.buckets = into.buckets or {}
	for bucketKey, bucket in pairs(old.buckets or {}) do
		local b = into.buckets[bucketKey] or { contacts = 0, joins = 0 }
		b.contacts = b.contacts + (bucket.contacts or 0)
		b.joins = b.joins + (bucket.joins or 0)
		into.buckets[bucketKey] = b
	end
	typicalDirty = true
end

--- The yield actually measured for a group, or nil if it has never been
--- queried.
---
--- Distinct from EstimateYield, which answers optimistically for an unmeasured
--- group so the scheduler will explore it. Merging must not act on optimism --
--- it would undo splits that were never tested.

--- How crowded this range looks, in rows the server returns.
---
--- The quantity truncation is measured on, and therefore the only honest one
--- to test a merge against.
function Learning.ObservedRaw(key)
	if not state or not state.groups then return nil end
	local g = state.groups[key]
	if not g or g.raw == nil or (g.queries or 0) == 0 then return nil end
	return g.raw
end


--- Folds two child groups back into the parent range they are merging into.
---
--- The inverse of InheritSplit. Counts are SUMMED here where they were halved
--- there: the merged range covers exactly what the two children covered
--- between them, so the evidence adds up rather than averaging.
function Learning.MergeSplit(leftKey, rightKey, mergedKey)
	if not state or not state.groups then return end
	local left, right = state.groups[leftKey], state.groups[rightKey]
	if not left and not right then return end

	local merged = GroupState(mergedKey)
	if not merged then return end

	-- Raw counts SUM, like the counts below: the merged range covers what the
	-- two children covered between them, so their crowding adds. Averaging
	-- would report the merged range as half as crowded as it is and merge it
	-- straight back.
	local lraw = left and left.raw
	local rraw = right and right.raw
	if lraw or rraw then merged.raw = (lraw or 0) + (rraw or 0) end

	local function add(field)
		merged[field] = ((left and left[field]) or 0) + ((right and right[field]) or 0)
	end
	add("contacts"); add("joins"); add("queries")

	-- Yield is per query, so the merged range expects roughly what its parts
	-- returned between them.
	-- Two parts that were never asked stay "never asked" (nil): a zero says "asked, and nobody was there", and the
	-- scheduler would leave the range for last.
	local ly = left and left.yield
	local ry = right and right.yield
	merged.yield = (ly or ry) and (ly or 0) + (ry or 0) or nil

	merged.lastVisitAt = math.max(
		(left and left.lastVisitAt) or 0, (right and right.lastVisitAt) or 0)

	-- Whether the range was too crowded to see through survives, so Results
	-- can still say so after the reset. (The race cursor that used to travel
	-- with it is retired: a sweep now drains every race of a full level in the
	-- same sweep, so there is no lap to resume.)
	merged.saturated = (right and right.saturated) or (left and left.saturated)

	merged.buckets = {}
	for _, child in ipairs({ left, right }) do
		for bucketKey, bucket in pairs((child and child.buckets) or {}) do
			local into = merged.buckets[bucketKey] or { contacts = 0, joins = 0 }
			into.contacts = into.contacts + (bucket.contacts or 0)
			into.joins = into.joins + (bucket.joins or 0)
			merged.buckets[bucketKey] = into
		end
	end

	-- The children go, having been folded into the parent. **This can delete a
	-- manual band's history**, and the collision is not hypothetical: "use the
	-- discovered layout" turns the adaptive partition's own edges into bands,
	-- so the bands it produces are exactly the keys adaptive mode merges away.
	--
	-- Left as it is, deliberately. Keeping the row would double-count the same
	-- queries under two keys, and the modes are alternative readings of the
	-- same ranges rather than separate populations. What is lost is history,
	-- not correctness: a band switched to after a merge starts unmeasured and
	-- measures itself again.
	--
	-- Worth knowing because PruneUnreachable protects the other mode's rows
	-- from being *pruned* (§1ag), and that protection is partial for exactly
	-- this reason. A band whose range does not coincide with a split edge --
	-- 1-50 and 51-90, say -- is untouched by either.
	state.groups[leftKey] = nil
	state.groups[rightKey] = nil
	typicalDirty = true
end

-- ---------------------------------------------------------------------------
-- Hierarchical shrinkage
-- ---------------------------------------------------------------------------
-- REQUIREMENTS §5.4 asks for conversion learned per hour-of-day x weekday.
-- Roughly 100 groups x 168 buckets leaves almost every cell empty, and a rate
-- computed from an empty cell is noise wearing the costume of signal.
--
-- The fix is to never let an estimate stand alone. Each level falls back
-- toward the level above it, in proportion to how little evidence it has:
--
--     bucket  ->  group  ->  global  ->  prior
--
-- A cell with no data returns exactly its parent's estimate. A cell with
-- plenty asserts itself. Nothing needs a minimum-sample threshold, and there
-- is no point at which the numbers suddenly start being trusted -- confidence
-- grows continuously with evidence, which is the honest shape.

--- Beta prior. Deliberately pessimistic: cold recruiting converts poorly, and
--- a prior that assumed otherwise would make every unmeasured group look
--- attractive and starve the ones that actually work.
local function GlobalRate()
	local a = GK.Config.Get("scheduler.conversionPriorA")
	local b = GK.Config.Get("scheduler.conversionPriorB")
	local contacts = (state and state.contacts) or 0
	local joins = (state and state.joins) or 0
	return (joins + a) / (contacts + a + b)
end

Learning.GlobalRate = GlobalRate

--- Shrinks an observed ratio toward a parent estimate.
---
--- `strength` is expressed in pseudo-observations: a strength of 20 means the
--- parent's opinion carries the weight of 20 real contacts, so 20 real
--- contacts of your own are needed before your evidence matters as much as
--- the level above you.
local function Shrink(successes, trials, parentRate, strength)
	return (successes + strength * parentRate) / (trials + strength)
end

Learning.Shrink = Shrink

--- The conversion estimate for a group, optionally at a time of day.
---
--- Callers pass the bucket they intend to act in, which is normally now. With
--- time buckets disabled the group-level estimate is returned unchanged.
function Learning.ConversionRate(key, weekday, hour)
	local g = Learning.PeekGroup(key)   -- a read: it must not make a record for a range nobody asked about
	if not g then return GlobalRate() end

	local strength = GK.Config.Get("scheduler.shrinkageStrength")
	local global = GlobalRate()

	local groupRate = Shrink(g.joins, g.contacts, global, strength)

	if not GK.Config.Get("scheduler.timeBucketsEnabled") or not weekday then
		return groupRate
	end

	local bucket = g.buckets and g.buckets[BucketKey(weekday, hour)]
	if not bucket then return groupRate end

	return Shrink(bucket.joins, bucket.contacts, groupRate, strength)
end

-- ---------------------------------------------------------------------------
-- Yield and staleness
-- ---------------------------------------------------------------------------

--- Expected fresh candidates from one query against this group.
---
--- A group never queried returns the result cap rather than zero. That is
--- optimism under uncertainty, and it is what makes the scheduler explore: an
--- unmeasured group looks maximally promising until measured, so every group
--- gets tried early without needing a separate exploration phase.
---
--- The subtler half is what happens to a group that WAS measured and came
--- back empty. Its observed yield is zero, and leaving it there is an
--- epistemic error: the observation was about the realm at that moment, and
--- the realm refreshes. People roll alts, ding into the band, and leave
--- guilds. So the estimate regresses back toward the prior as the group goes
--- unobserved -- confidence in "this group is empty" decays with the age of
--- the evidence for it.
---
--- Coverage does not depend on this any more -- selection is a plain rotation
--- and visits every group by construction. It still matters for the REPORT: a
--- multiplier cannot rescue a factor of zero however large it grows -- an
--- earlier version of this file got that wrong and starved a group for 768
--- consecutive queries in test. Recovery keeps the base term positive so
--- staleness has something to act on.
-- Memoised because Score calls EstimateYield once per group and Next calls
-- Score once per group, so computing a mean over every group inside it would
-- be quadratic on a path that runs inside a keypress.

--- The yield a group can be expected to produce, averaged over those actually
--- measured. Nil until something has been measured.
---
--- This is the number a drained group should recover TOWARD. It is not the
--- result cap: the cap is what the server will return, while this is what a
--- group of this realm's population actually produces after the ledger has
--- removed everyone already contacted. On live data those differ by two orders
--- of magnitude -- best observed 1.87 against a cap of 50.
function Learning.TypicalYield()
	if not typicalDirty then return typicalYield end
	typicalDirty = false
	typicalYield = nil

	if not state or not state.groups then return nil end

	-- The LIVE partition, not every row ever written. A row for a range that
	-- no longer exists is not a measurement of anything the scheduler can pick,
	-- and leftovers are systematically the worst rows in the table: a retired
	-- range's last recorded query is the one that retired it.
	local sum, n = 0, 0
	for _, group in ipairs(GK.Groups.All()) do
		local g = state.groups[group.key]
		if g and g.yield ~= nil and (g.queries or 0) > 0 then
			sum = sum + g.yield
			n = n + 1
		end
	end

	if n == 0 then return nil end
	typicalYield = sum / n
	return typicalYield
end

--- What one query on this group is worth, in fresh candidates.
---
--- An unmeasured group is scored at the result cap. That is deliberate
--- optimism and it is bounded: it makes every group get visited once before
--- any is revisited, which is coverage-first behaviour and costs exactly one
--- query per group, once.
---
--- A MEASURED group recovers toward the typical yield, not toward the cap.
--- Recovering toward the cap discarded the measurement almost immediately --
--- a group observed at 0.1 was estimated at 16.7 after a single cycle, against
--- a best-ever observation of 1.87 anywhere in the query space. The scheduler
--- was ranking on a number nothing had ever approached, and it showed: the two
--- groups with the LOWEST yields had collected the most queries.
---
--- Recovery is real -- people log in, and a range drained an hour ago is not
--- drained now. What it recovers to has to be something a group could actually
--- produce.
function Learning.EstimateYield(key, groupCount)
	local cap = GK.Config.Get("scan.resultCap")

	local g = Learning.PeekGroup(key)
	if not g then return cap end

	local observed = g.yield
	if observed == nil then return cap end
	if not groupCount then return observed end

	-- Never below what was actually seen: a group producing more than average
	-- is not talked down toward it.
	local ceiling = math.max(observed, Learning.TypicalYield() or observed)

	-- How stale the observation is, in cycles.
	local total = (state and state.totalQueries) or 0
	local cycles = (total - (g.lastVisitAt or 0)) / math.max(1, groupCount)

	-- Saturating recovery: 0 immediately after observing, approaching 1 as the
	-- observation ages. Hyperbolic rather than exponential so that a group
	-- observed as empty is re-examined promptly but never leaps straight back
	-- to looking as good as one that has actually just produced people.
	local rate = GK.Config.Get("scheduler.yieldRecovery")
	local recovery = 1 - 1 / (1 + rate * math.max(0, cycles))

	return observed + (ceiling - observed) * recovery
end

--- How overdue a group is, as a multiplier that grows without bound.
---
--- Measured in queries rather than seconds, so it advances only when the
--- player is actually recruiting. A week away from the game should not make
--- every group equally stale and flatten the ranking on return.
---
--- Unbounded growth is the entire point: it is what turns "nobody eligible
--- gets missed" from a hope into a guarantee, because any neglected group
--- eventually outscores any fixed-weight competitor no matter how well that

-- ---------------------------------------------------------------------------
-- Lifecycle
-- ---------------------------------------------------------------------------

function Learning:OnInit(db)
	db.schedulerState = db.schedulerState or {}
	state = db.schedulerState
	state.groups = state.groups or {}
	state.totalQueries = state.totalQueries or 0
	state.contacts = state.contacts or 0
	state.joins = state.joins or 0

	-- The retired one-race-per-lap cursor (before 2026-11-28) is dropped from
	-- saved variables; nothing reads it, and a stale one would only mislead.
	for _, g in pairs(state.groups) do
		if type(g) == "table" then g.raceToken = nil; g.zoneName = nil end
	end
end

Learning.State = function() return state end
