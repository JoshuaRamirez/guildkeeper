select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Scheduler/Groups.lua" -- stamp
-- Groups.lua
-- Layer: scheduler. The query space.
--
-- A GROUP is one /who query: a class crossed with a level band. Roughly 13
-- classes x 8 bands, so about a hundred of them (REQUIREMENTS §5.4). That
-- granularity is deliberate -- fine enough to learn that 70-80 hunters
-- convert well, coarse enough that each group accumulates data at a usable
-- rate rather than a hundred groups each seeing one contact a month.
--
-- Group identity is PERSISTED, so the key must be stable across sessions and
-- across locales. Class tokens ("HUNTER") are locale-independent; localized
-- class names are display text and never appear in a key. Getting this
-- backwards would give a German client a disjoint set of groups from an
-- English one and silently discard everything it had learned.

local _, GK = ...
local L = GK.L

local Groups = GK.NewModule("Groups", "recruiting")

-- ---------------------------------------------------------------------------
-- Identity
-- ---------------------------------------------------------------------------

--- The persisted key for a group. Locale-independent by construction.
function Groups.Key(classToken, low, high)
	return format("%s:%d-%d", classToken, low, high)
end

--- Parses a key back into its parts, or nil for a key this build cannot read.
---
--- THE COMMENT HERE USED TO OVERCLAIM, and the correction is the point. It said
--- this was "how a group written by a future version is skipped rather than
--- crashing the selection loop" -- but nothing in the addon calls it, so that
--- protection did not exist. The selection loop never parses: Groups.All()
--- GENERATES keys from the class list and the bands, and a stored key from a
--- future version reaches only Learning's rows, where PruneUnreachable drops it
--- for not being in the live set. The scenario is handled, by something else.
---
--- Kept because the round trip is worth asserting -- a key that cannot be read
--- back is a key that has silently changed shape -- and that is a real use even
--- though only the suite has it. Described accurately now: an inaccurate comment
--- is worse than none, because it stops the next reader looking (§1i).
---
--- Tests/reach-audit.py reports this as called only by the suite. Acknowledged.
function Groups.Parse(key)
	local classToken, low, high = key:match("^(%u+):(%d+)%-(%d+)$")
	if not classToken then return nil end
	return classToken, tonumber(low), tonumber(high)
end

-- ---------------------------------------------------------------------------
-- Enumeration
-- ---------------------------------------------------------------------------

--- The top of the search range: the configured value, or the client's cap
--- when set to auto (0).
function Groups.MaxLevel()
	local configured = GK.Config.Get("scan.maxLevel")
	if type(configured) == "number" and configured > 0 then return configured end
	return GK.MaxLevel()
end

-- ---------------------------------------------------------------------------
-- Adaptive partitioning
-- ---------------------------------------------------------------------------
-- Bands are DISCOVERED, not configured. Each class starts as one range
-- covering every level, and a range that comes back at the result cap is split
-- and replaced by its two halves. Repeat, and the partition converges on
-- whatever shape the realm's population actually has.
--
-- This replaces a fixed layout that was tuned by hand from one evening's
-- observation. Fixed bands encode a guess about where players are; a partition
-- that splits on truncation measures it, adapts to a quiet realm and a busy
-- one, and needs no retuning when the cap moves.
--
-- THE FIRST SPLIT IS NOT IN HALF. A full range ending at the level cap is cut
-- into [low, cap-1] and [cap, cap], because the cap is not merely the busiest
-- band -- it is a single level holding more players than the whole levelling
-- range. Halving 1-90 to 1-45 and 46-90 would leave the crowded half still
-- crowded and waste a split discovering that. Isolating the cap first is worth
-- the special case.

--- The two ranges a truncating range should become, or nil if it cannot split.
---
--- SPLIT UNTIL NOTHING IS LEFT HIDDEN (his words, 2026-11-27: "the splitting
--- on that automatic should continue until there are no more left"). A range
--- ending at the cap cuts the cap off first; any other range of two levels or
--- more is halved, all the way down to a single level. There is no span floor:
--- a full 1-4 becomes 1-2 and 3-4, and those become single levels, before race
--- is ever tried. Only a single level cannot split, and that is where race and
--- then zone take over (Scheduler.lua, "Draining").
---
--- WHY THIS NO LONGER RUNS AWAY. Recursive halving once took twelve classes
--- to **374 ranges** and a sweep that never finished, because the partition
--- only ever grew: splits persisted from one sweep to the next, and narrowing
--- stepped one race per lap, so crowded groups were revisited lap after lap.
--- Both causes are gone. The partition goes back to one range per class at
--- every sweep boundary and at login (ResetToWhole), so within a sweep a class
--- can split at most (levels - 1) times; and a crowded single level drains
--- every race and zone in the same sweep from a list that is never refilled.
--- The sweep is therefore finite by construction, and the tests drive it with
--- every query full to prove it.
function Groups.SplitRange(low, high, cap)
	if not low or not high or not cap or low >= high then return nil end

	if high == cap then
		return { low = low, high = high - 1 }, { low = high, high = high }
	end

	local mid = math.floor((low + high) / 2)
	return { low = low, high = mid }, { low = mid + 1, high = high }
end

--- Whether a full result for this range will be answered by SPLITTING it.
---
--- SplitRange answers "could this range be halved"; this answers "will it be".
--- They differ in manual mode, where nothing splits. Anything deciding whether
--- to park the race cursor must ask this one: asking SplitRange left a full
--- manual band un-narrowed forever, returning the same fifty players each visit.
function Groups.WillSplit(group)
	if not Groups.IsAdaptive() then return false end
	return Groups.SplitRange(group.low, group.high, Groups.MaxLevel()) ~= nil
end

--- The discovered partition for one class, seeded on first use.
function Groups.Partition(classToken)
	local db = GK.db

	-- No class means no discovered partition to return -- the whole point is
	-- that each class learns its own. Answer with the unsplit range rather than
	-- indexing a nil key, so callers that ask a general question get a general
	-- answer instead of an error.
	if not db or not classToken then
		return { { low = GK.Config.Get("scan.minLevel"), high = Groups.MaxLevel() } }
	end

	db.scan.partitions = db.scan.partitions or {}
	local ranges = db.scan.partitions[classToken]

	if not ranges or #ranges == 0 then
		-- One range covering everything. The splits do the rest.
		ranges = { { low = GK.Config.Get("scan.minLevel"), high = Groups.MaxLevel() } }
		db.scan.partitions[classToken] = ranges
	end

	return ranges
end

--- Replaces a truncating range with its two halves.
---
--- Learning is carried across. A split would otherwise orphan everything the
--- parent had accumulated -- which is exactly what the earlier hand-tuned band
--- change did, stranding a third of the data in group keys nothing reads. The
--- children inherit the parent's rates as their starting estimate, which is
--- also the honest prior: the population they cover is the population it
--- covered.
---
--- @return boolean true if the range was split
function Groups.SplitOn(group)
	local db = GK.db
	if not db then return false end

	-- A hand-set band is an instruction, not a starting guess. Halving it
	-- because it came back full would be the addon overruling the operator on
	-- the one setting they went to the trouble of writing out.
	if not Groups.IsAdaptive() then return false end

	local cap = Groups.MaxLevel()
	local left, right = Groups.SplitRange(group.low, group.high, cap)
	if not left or not right then return false end

	-- The stored range that HOLDS the group, not only one equal to it. A group
	-- is its range clamped to the search window (LevelBands), so after the
	-- window moves the two differ, and an exact match never found the range:
	-- the split silently failed and the same full query repeated every visit.
	-- The clamped halves replace the stored range; the part outside the window
	-- is not searched, and the next reset rebuilds the class to the window.
	local ranges = Groups.Partition(group.classToken)
	for i = 1, #ranges do
		if ranges[i].low <= group.low and ranges[i].high >= group.high then
			table.remove(ranges, i)
			table.insert(ranges, i, right)
			table.insert(ranges, i, left)

			GK.Learning.InheritSplit(
				group.key,
				Groups.Key(group.classToken, left.low, left.high),
				Groups.Key(group.classToken, right.low, right.high))
			return true
		end
	end

	return false
end

--- Every group key that could be asked for, under EITHER band mode.
---
--- Not `Groups.All()`, which answers for the mode that is switched on right
--- now. Pruning against that would delete the adaptive partition's learning the
--- moment someone tried manual bands, and the manual bands' learning the moment
--- they switched back -- so the cost of looking at the other mode would be
--- everything the addon knew about this one.
---
--- A key is reachable if some setting reaches it. Learning is expensive to
--- acquire and cheap to keep.
function Groups.ReachableKeys()
	local db = GK.db
	local keys = {}
	if not db or not db.scan then return keys end

	for classToken, ranges in pairs(db.scan.partitions or {}) do
		for _, range in ipairs(ranges) do
			keys[Groups.Key(classToken, range.low, range.high)] = true
		end
	end

	for _, class in ipairs(GK.GetClassList() or {}) do
		for _, band in ipairs(Groups.ManualBands(true)) do
			keys[Groups.Key(class.token, band.low, band.high)] = true
			-- the band as it is searched, cut to the search window (LevelBands)
			local low = math.max(band.low, GK.Config.Get("scan.minLevel"))
			local high = math.min(band.high, Groups.MaxLevel())
			if low <= high then keys[Groups.Key(class.token, low, high)] = true end
		end
	end

	return keys
end

--- Puts every class back to one range covering everything.
---
--- Called at the start of each sweep. THE PARTITION IS NOT A STANDING FACT
--- ABOUT THE REALM, it is a response to what the last sweep ran into -- and
--- that was the design error. Splitting on truncation and merging on a
--- predicted row count made the shape persistent, so a class that truncated
--- once was queried twice for as long as the two halves *predicted* more than
--- fifty rows between them. Live data sat exactly there: four classes at 51-54
--- predicted rows, permanently split, while the operator watched "1-89" go past
--- and reasonably asked why it was not simply searching 1-90.
---
--- The stated rule is per sweep -- one range unless a query in THIS sweep comes
--- back full -- so the sweep boundary is where the shape resets. A crowded
--- class costs one extra query per sweep to rediscover that it is crowded, and
--- buys back a partition that cannot go stale, a prediction that is never
--- trusted in place of a measurement, and behaviour that matches what the
--- operator was told it does.
---
--- Learning is preserved: MergeSplit folds the children's counts into the
--- parent rather than discarding them. This is now the ONLY merge: a quiet
--- pair used to rejoin mid-sweep too, which only reshuffled the list under the
--- sweep's cursor while this reset puts everything back a few clicks later.
---
--- The one range is the CURRENT search window. A class seeded under an older
--- window kept that range for good, and every group built from it was clamped,
--- so its key never matched its stored range again; the class is rebuilt to the
--- window here and its learning moved with it.
---
--- @return number how many merges it made
function Groups.ResetToWhole()
	local db = GK.db
	if not db or not db.scan then return 0 end
	if not Groups.IsAdaptive() then return 0 end

	local bottom, top = GK.Config.Get("scan.minLevel"), Groups.MaxLevel()
	local reset = 0
	for classToken, ranges in pairs(db.scan.partitions or {}) do
		while #ranges > 1 do
			local left, right = ranges[1], ranges[2]
			local merged = { low = left.low, high = right.high }
			table.remove(ranges, 2)
			ranges[1] = merged
			GK.Learning.MergeSplit(
				Groups.Key(classToken, left.low, left.high),
				Groups.Key(classToken, right.low, right.high),
				Groups.Key(classToken, merged.low, merged.high))
			reset = reset + 1
		end
		local whole = ranges[1]
		if whole and bottom <= top and (whole.low ~= bottom or whole.high ~= top) then
			GK.Learning.Rekey(Groups.Key(classToken, whole.low, whole.high),
				Groups.Key(classToken, bottom, top))
			ranges[1] = { low = bottom, high = top }
		end
	end
	return reset
end

--- Whether the partition discovers its own bands or uses the player's.
function Groups.IsAdaptive()
	return GK.Config.Get("scan.bandMode") ~= "manual"
end

--- The bands the player set by hand, in ascending order.
---
--- Shared across classes on purpose. A per-class manual layout would be
--- thirteen lists to maintain by hand, and someone who wants that wants
--- adaptive -- which derives exactly that, per class, from measurement.
--- The bands that are SWITCHED ON. A band can be switched off without
--- deleting it (the player, 2026-11-14: "i want to enable disable my
--- brackets, individually in the list with checkboxes"); an off band is stored
--- with `off = true` and is not searched. `includeOff` returns every stored
--- band, each carrying `off`, for the list editor and for anything that must
--- not forget a band just because it is paused (learned statistics).
function Groups.ManualBands(includeOff)
	local db = GK.db
	local bands = db and db.scan and db.scan.manualBands
	if type(bands) ~= "table" then return {} end

	local copy = {}
	for i = 1, #bands do
		local band = bands[i]
		if type(band) == "table" and band.low and band.high and band.low <= band.high
			and (includeOff or not band.off) then
			copy[#copy + 1] = { low = band.low, high = band.high, off = band.off and true or nil }
		end
	end
	table.sort(copy, function(a, b) return a.low < b.low end)
	return copy
end

-- ---------------------------------------------------------------------------
-- The standard bands (2026-12-09)
-- ---------------------------------------------------------------------------
-- The guild lead, 9 Dec 2026 23:20: "level bands shouldn't push but a standard default should exist. everything
-- should be plug and play." The bands are each player's own: no push sends or applies them (Core/SyncCatalog.lua,
-- Sync.LOCAL_SCAN). A fresh install, and anyone who never made a band list, gets the standard set: his own layout
-- that night, one band per level from 1 to the level cap, every band switched on, "Use level bands" ticked.

--- The standard bands: one per level from 1 to the level cap, all on.
function Groups.StandardBands()
	return Groups.PatternBands(1, Groups.MaxLevel(), 1) or {}
end

local function SameBands(a, b)
	if type(a) ~= "table" or type(b) ~= "table" or #a ~= #b then return false end
	for i = 1, #a do
		if type(a[i]) ~= "table" or type(b[i]) ~= "table" or a[i].low ~= b[i].low or a[i].high ~= b[i].high
			or (a[i].off and true or false) ~= (b[i].off and true or false) then
			return false
		end
	end
	return true
end

--- Whether `bands` is the list a recruiter-setup push from someone else put here: a push this file took
--- (the courier's appliedFrom) whose record carries exactly these bands. Such a list is not the player's own.
local function PushedHere(db, bands)
	local guilds = type(db.courier) == "table" and type(db.courier.guilds) == "table" and db.courier.guilds or {}
	for _, g in pairs(guilds) do
		local from = type(g) == "table" and type(g.appliedFrom) == "table" and g.appliedFrom["gk.setup.recruiter"]
		local rep = type(g) == "table" and type(g.topics) == "table" and type(g.topics.settings) == "table"
			and g.topics.settings.rep
		if type(from) == "string" and type(rep) == "table" then
			for key, rec in pairs(rep) do
				if type(key) == "string" and key:find("^gk%.setup%.recruiter@") and type(rec) == "table"
					and rec.o == from and type(rec.v) == "table" then
					for _, setup in pairs(rec.v) do
						local scan = type(setup) == "table" and setup.scan
						if type(scan) == "table" and SameBands(scan.manualBands, bands) then return true end
					end
				end
			end
		end
	end
	return false
end

--- Gives this file the standard bands once, unless the player has a band list of their own (kept exactly, with
--- their Use level bands box and pattern). Returns true when the standard bands were put in.
function Groups.SettleBands()
	local db = GK.db
	local scan = db and type(db.scan) == "table" and db.scan
	if not scan or scan.bandsSettled == true then return false end
	scan.bandsSettled = true
	local bands = scan.manualBands
	if type(bands) == "table" and #bands > 0 and not PushedHere(db, bands) then return false end
	scan.manualBands = Groups.StandardBands()
	scan.bandMode = "manual"
	scan.bandPattern = { from = 1, to = 0, every = 1 }
	return true
end

function Groups:OnInit()
	Groups.SettleBands()
end

--- Whether any band is stored at all, on or off. Distinguishes "every band is
--- switched off" (search nothing) from "no list yet" (search everything): the
--- two look the same through ManualBands(), and confusing them would make
--- unticking the last box search the whole level range.
function Groups.HasManualBands()
	return #Groups.ManualBands(true) > 0
end

--- Switches one stored band on or off. Returns true when it was found.
function Groups.SetManualBandEnabled(low, high, enabled)
	local db = GK.db
	local bands = db and db.scan and db.scan.manualBands
	if type(bands) ~= "table" then return false end
	for i = 1, #bands do
		if bands[i].low == low and bands[i].high == high then
			bands[i].off = (not enabled) or nil
			return true
		end
	end
	return false
end

--- Adds a band. Returns false and a reason rather than storing nonsense.
function Groups.AddManualBand(low, high)
	local db = GK.db
	if not db or not db.scan then return false, L["BAND_UNAVAILABLE"] end

	low, high = tonumber(low), tonumber(high)
	if not low or not high then return false, L["BAND_NOT_A_NUMBER"] end

	low, high = math.floor(low), math.floor(high)
	if low > high then low, high = high, low end   -- typed backwards; obvious fix

	local cap = Groups.MaxLevel()
	if low < 1 or high > cap then
		return false, format(L["BAND_OUT_OF_RANGE"], 1, cap)
	end

	db.scan.manualBands = db.scan.manualBands or {}
	local bands = db.scan.manualBands

	-- Overlaps are refused, unlike gaps. A gap is a decision -- skip the empty
	-- levels -- but an overlap has no reading under which it is wanted: it
	-- spends a second query re-finding people the first one already returned.
	for i = 1, #bands do
		local band = bands[i]
		if low <= band.high and high >= band.low then
			return false, format(L["BAND_OVERLAPS"], band.low, band.high)
		end
	end

	bands[#bands + 1] = { low = low, high = high }
	table.sort(bands, function(a, b) return a.low < b.low end)
	return true
end

function Groups.RemoveManualBand(low, high)
	local db = GK.db
	local bands = db and db.scan and db.scan.manualBands
	if type(bands) ~= "table" then return false end

	for i = 1, #bands do
		if bands[i].low == low and bands[i].high == high then
			table.remove(bands, i)
			return true
		end
	end
	return false
end

-- ---------------------------------------------------------------------------
-- Bands from a pattern, several bands at once, and one step of undo (2.5.8)
-- ---------------------------------------------------------------------------
-- The guild lead, 2026-11-18: "i want something that will let me configure a
-- pattern, like every n levels to setup these bands, and have them created
-- automatically. and i want to shift click if possible and command (mac) or
-- control(pc) click - like for selecting bands of rows or individual ones or
-- deselecting etc."

--- The list as it was before the last Make bands or Delete selected, for
--- Undo. One step, this session only: it is a safety net for the button just
--- pressed, not a history.
local undoBands = nil

local function CopyBands(bands)
	local out = {}
	for i = 1, #(bands or {}) do
		local b = bands[i]
		out[i] = { low = b.low, high = b.high, off = b.off and true or nil }
	end
	return out
end

local function KeepForUndo()
	local db = GK.db
	undoBands = CopyBands(db and db.scan and db.scan.manualBands)
end

--- The bands a pattern makes: `from` to `to`, `every` levels each. A top band
--- that does not fill is shorter (50-60 every 4 is 50-53, 54-57, 58-60). Pure;
--- stores nothing.
--- @return table|nil bands, string|nil reason
function Groups.PatternBands(from, to, every)
	from, to, every = tonumber(from), tonumber(to), tonumber(every)
	if not from or not to or not every then return nil, L["BAND_PATTERN_NUMBERS"] end
	from, to, every = math.floor(from), math.floor(to), math.floor(every)
	if from > to then from, to = to, from end   -- typed backwards; obvious fix
	local cap = Groups.MaxLevel()
	if from < 1 or to > cap then return nil, format(L["BAND_OUT_OF_RANGE"], 1, cap) end
	if every < 1 then return nil, L["BAND_PATTERN_EVERY"] end

	local bands, low = {}, from
	while low <= to do
		local high = math.min(low + every - 1, to)
		bands[#bands + 1] = { low = low, high = high }
		low = high + 1
	end
	return bands
end

--- The pattern last used, or the one offered the first time: from the search
--- window's bottom to the level cap, 5 levels a band. In the saved pattern
--- `from` 0 means the window's bottom and `to` 0 the level cap, so the first
--- offer follows both.
--- @return number from, number to, number every
function Groups.BandPattern()
	local p = GK.db and GK.db.scan and GK.db.scan.bandPattern
	local cap = Groups.MaxLevel()
	local from = (type(p) == "table" and tonumber(p.from)) or 0
	local to = (type(p) == "table" and tonumber(p.to)) or 0
	local every = (type(p) == "table" and tonumber(p.every)) or 5
	if from < 1 then from = GK.Config.Get("scan.minLevel") or 1 end
	if to == 0 or to > cap then to = cap end
	if every < 1 then every = 5 end
	return from, to, every
end

--- Replaces the band list with the bands a pattern makes, all switched on,
--- remembers the pattern for next time, and keeps the old list for Undo.
--- The search mode is left as it is: the "Use level bands" box says whether
--- the list is searched.
--- @return boolean ok
--- @return number|string countOrReason
--- @return number|nil replaced
function Groups.MakePatternBands(from, to, every)
	local db = GK.db
	if not db or not db.scan then return false, L["BAND_UNAVAILABLE"], nil end
	local bands, reason = Groups.PatternBands(from, to, every)
	if not bands then return false, reason or L["BAND_PATTERN_NUMBERS"], nil end

	local replaced = #(db.scan.manualBands or {})
	KeepForUndo()
	db.scan.manualBands = bands
	-- The pattern as PatternBands read it: its first and last level are the
	-- bands' own ends, and `every` was a whole number of at least 1.
	local f, t = bands[1].low, bands[#bands].high
	local e = math.floor(tonumber(every) or 1)
	db.scan.bandPattern = { from = f, to = (t == Groups.MaxLevel()) and 0 or t, every = e }
	return true, #bands, replaced
end

--- Whether Undo has something to put back.
function Groups.CanUndoBands()
	return undoBands ~= nil
end

--- Puts back the list as it was before the last Make bands or Delete selected.
--- @return boolean ok, number count
function Groups.UndoBands()
	local db = GK.db
	if not undoBands or not db or not db.scan then return false, 0 end
	db.scan.manualBands = undoBands
	undoBands = nil
	return true, #db.scan.manualBands
end

--- A band's identity in a selection: "low-high". Bands never overlap, so it
--- is unique.
function Groups.BandKey(band)
	return band.low .. "-" .. band.high
end

--- Removes every band whose key is in `keys` (a set). Kept for Undo.
--- @return number removed
function Groups.RemoveManualBands(keys)
	local db = GK.db
	local bands = db and db.scan and db.scan.manualBands
	if type(bands) ~= "table" or type(keys) ~= "table" then return 0 end
	local kept, removed = {}, 0
	for i = 1, #bands do
		if keys[Groups.BandKey(bands[i])] then removed = removed + 1
		else kept[#kept + 1] = bands[i] end
	end
	if removed > 0 then
		KeepForUndo()
		db.scan.manualBands = kept
	end
	return removed
end

--- Switches every band whose key is in `keys` on or off.
--- @return number changed
function Groups.SetManualBandsEnabled(keys, enabled)
	local db = GK.db
	local bands = db and db.scan and db.scan.manualBands
	if type(bands) ~= "table" or type(keys) ~= "table" then return 0 end
	local changed = 0
	for i = 1, #bands do
		if keys[Groups.BandKey(bands[i])] then
			bands[i].off = (not enabled) or nil
			changed = changed + 1
		end
	end
	return changed
end

--- Fills the band list from whatever the adaptive partition has learned.
---
--- The useful way into manual mode. Starting from an empty list means guessing
--- at a layout; starting from the discovered one means editing a layout that
--- was measured, which is the same reason a good default beats a blank form.
function Groups.AdoptDiscoveredBands()
	local db = GK.db
	if not db or not db.scan then return false end

	local edges, seen = {}, {}
	for _, class in ipairs(GK.GetClassList()) do
		for _, range in ipairs(Groups.Partition(class.token)) do
			if not seen[range.low] then
				seen[range.low] = true
				edges[#edges + 1] = range.low
			end
		end
	end
	table.sort(edges)

	local cap = Groups.MaxLevel()
	local bands = {}
	for i = 1, #edges do
		local high = (edges[i + 1] and edges[i + 1] - 1) or cap
		if edges[i] <= high then
			bands[#bands + 1] = { low = edges[i], high = high }
		end
	end

	-- It replaces the list, so the list it replaced is kept for Undo (2.5.8).
	KeepForUndo()
	db.scan.manualBands = bands
	return true, #bands
end

--- Levels inside the search window that no manual band covers.
---
--- Reported rather than prevented. Gaps are legal -- skipping 20-60 on a realm
--- with nobody there is a reasonable thing to do deliberately -- but they are
--- invisible once set, and a band list that silently searches four fifths of
--- the range looks identical to one that searches all of it.
function Groups.ManualGaps()
	local low = GK.Config.Get("scan.minLevel")
	local high = Groups.MaxLevel()
	local bands = Groups.ManualBands()

	local gaps, cursor = {}, low
	for i = 1, #bands do
		local band = bands[i]
		if band.low > cursor then
			gaps[#gaps + 1] = { low = cursor, high = math.min(band.low - 1, high) }
		end
		cursor = math.max(cursor, band.high + 1)
		if cursor > high then break end
	end
	if cursor <= high then gaps[#gaps + 1] = { low = cursor, high = high } end

	return gaps
end

-- ---------------------------------------------------------------------------
-- Holding other sources to the bands
-- ---------------------------------------------------------------------------
-- The bands used to shape only the /who sweep. Someone heard in a channel or
-- applying through the Guild Finder reached the queue at any level, so invites
-- went out to levels the player had deliberately left out. The lead,
-- 2026-11-12, asked for those two sources to be held to the bands too. People
-- added by hand are not: adding someone yourself is the decision.

--- Sources whose leads must fall inside the bands before anything is sent.
Groups.BANDED_SOURCES = { chat = true, guildfinder = true }

--- Whether a level falls inside what the player searches.
---
--- The search window always applies. In manual mode the level must also sit in
--- one of the listed bands; an empty list means the whole window, as it does
--- for the sweep (LevelBands). Returns nil for an unknown level -- not knowing
--- is not the same as being outside, and the caller decides what to do.
function Groups.LevelAllowed(level)
	if type(level) ~= "number" or level <= 0 then return nil end
	local low, high = GK.Config.Get("scan.minLevel"), Groups.MaxLevel()
	if level < low or level > high then return false end
	if Groups.IsAdaptive() then return true end

	local bands = Groups.ManualBands()
	if #bands == 0 then return not Groups.HasManualBands() end
	for i = 1, #bands do
		if level >= bands[i].low and level <= bands[i].high then return true end
	end
	return false
end

--- Whether any level is excluded at all. When nothing is, an unknown level
--- cannot be outside, and there is no reason to spend a /who finding it out.
function Groups.RestrictsLevels()
	local low, high = GK.Config.Get("scan.minLevel"), Groups.MaxLevel()
	if low > 1 or high < GK.MaxLevel() then return true end
	if Groups.IsAdaptive() then return false end
	return Groups.HasManualBands() and #Groups.ManualGaps() > 0
end

--- Every range to search, clamped to the search window.
function Groups.LevelBands(classToken)
	local low = GK.Config.Get("scan.minLevel")
	local high = Groups.MaxLevel()

	local source
	if Groups.IsAdaptive() then
		source = Groups.Partition(classToken)
	else
		source = Groups.ManualBands()
	end

	local bands = {}
	for _, range in ipairs(source) do
		local bottom = math.max(range.low, low)
		local top = math.min(range.high, high)
		if bottom <= top then
			bands[#bands + 1] = { low = bottom, high = top }
		end
	end

	-- No list yet means the whole window. A list whose bands are ALL switched
	-- off means nothing: the player paused every one.
	if #bands == 0 and (Groups.IsAdaptive() or not Groups.HasManualBands()) then
		bands[1] = { low = low, high = high }
	end
	return bands
end

--- Every group in the current query space, as an array of
--- { key, classToken, className, low, high }.
---
--- Rebuilt from config rather than stored, so changing the level range or the
--- band size takes effect immediately and cannot leave orphaned groups being
--- scheduled. Learned statistics are keyed separately and survive the rebuild
--- for any group whose key is unchanged.
function Groups.All()
	local classes = GK.GetClassList()
	local list = {}

	for c = 1, #classes do
		local class = classes[c]
		-- Each class has its OWN partition. Populations differ by class, so a
		-- shared band layout would be wrong for most of them by construction.
		for _, band in ipairs(Groups.LevelBands(class.token)) do
			list[#list + 1] = {
				key = Groups.Key(class.token, band.low, band.high),
				classToken = class.token,
				className = class.localized,
				low = band.low,
				high = band.high,
				classIndex = c,
			}
		end
	end

	-- ACROSS rather than UP. In "level" order the same grid is walked one
	-- level band at a time across every class. Sorted rather than rebuilt, so
	-- it works for adaptive partitions too, where each class has its own
	-- bands: groups are ordered by where their range starts, then by the
	-- class order above. table.sort is not stable, hence the explicit tie
	-- breaks.
	if GK.Config.Get("scan.order") == "level" then
		table.sort(list, function(a, b)
			if a.low ~= b.low then return a.low < b.low end
			if a.classIndex ~= b.classIndex then return a.classIndex < b.classIndex end
			return a.high < b.high
		end)
	end

	return list
end

--- The group a player belongs to, from their OWN class and level.
---
--- Deliberately not "the group that was queried". The two differ, because the
--- `c-` filter is a substring match: a Hunter query also returns every Demon
--- Hunter online. Filing those under the Hunter group would credit one class's
--- conversions to another, and telling the classes apart is the entire job the
--- scheduler's ranking exists to do.
---
--- Returns nil when no discovered range covers the level, so an unattributable
--- contact stays unattributed rather than being filed under a guess.
function Groups.GroupFor(classToken, level)
	if not classToken or type(level) ~= "number" then return nil end

	for _, band in ipairs(Groups.LevelBands(classToken)) do
		if level >= band.low and level <= band.high then
			return Groups.Key(classToken, band.low, band.high)
		end
	end

	return nil
end

--- Human-readable label. Display only -- never persisted, never a key.
---
--- A narrowed slice (Scheduler.lua, "Draining") carries the race and zone it
--- will ask for, and the label names them, so the button says exactly what the
--- next press searches: "Warrior 60-60 · Human · Stormwind City".
function Groups.Label(group)
	local label = format("%s %d-%d", group.className or group.classToken, group.low, group.high)
	local race = group.raceToken and Groups.RaceByToken(group.raceToken)
	if race then label = label .. " · " .. race.localized end
	if type(group.zoneName) == "string" and group.zoneName ~= "" then
		label = label .. " · " .. group.zoneName
	end
	return label
end

-- ---------------------------------------------------------------------------
-- Query text
-- ---------------------------------------------------------------------------

--- Classes whose name CONTAINS this one's, and which a query for it will
--- therefore also return. Empty for every class without an overlap.
function Groups.ContaminatingClasses(classToken)
	local out = {}
	for token in pairs(Groups.ClassFilterMatches(classToken)) do
		if token ~= classToken then out[#out + 1] = token end
	end
	return out
end

--- The races worth narrowing a class query to, best first.
---
--- TWO different questions, and they take opposite answers.
---
--- WHICH RACES THIS CLASS CAN BE -- exclusion. A paladin is never a gnome, and
--- `/who c-"Paladin" r-"Gnome"` returns nothing, every time, forever. Live
--- saved variables had exactly that: PALADIN:90-90 sitting on a race cursor of
--- Gnome while the addon's own observations listed the six races it had
--- actually seen paladins as. The data to avoid it was already collected and
--- was only being used to reorder.
---
--- Restricting is safe here because the observed set is not how discovery
--- happens. Every UNFILTERED query for a class -- which is what runs whenever
--- the band is not truncating, so almost always -- reports each result's race
--- and can only add to the set. Narrowing is the rare path; it does not have to
--- find new pairings, only to spend its queries on pairings that exist.
---
--- WHICH RACES A CONTAMINATING CLASS CAN BE -- ordering, never exclusion. For
--- Hunter, putting every race except night elf and void elf first gets a clean
--- result out of a substring filter. But never having observed a race as a
--- demon hunter is weak evidence that none exists (§1n: absence of a
--- counter-example is not proof), and excluding them outright would stop the
--- addon finding night elf hunters at all. Last costs nothing and hides nobody.
---
--- The asymmetry is the point: the first set says where this class IS and is
--- built from sightings of it; the second says where a different class MIGHT
--- be, and is built from not having seen it.
function Groups.RaceOrderFor(classToken)
	local races = GK.GetRaceList()

	-- Only the races this class has actually been seen as, when any have been.
	-- No observations yet means no opinion, so the full list stands.
	local own = GK.Learning.ClassRaces(classToken)
	if own and next(own) then
		local possible = {}
		for i = 1, #races do
			if own[races[i].token] then possible[#possible + 1] = races[i] end
		end
		if #possible > 0 then races = possible end
	end

	local contaminants = Groups.ContaminatingClasses(classToken)
	if #contaminants == 0 then return races end

	local dirty = {}
	for i = 1, #contaminants do
		local seen = GK.Learning.ClassRaces(contaminants[i])
		for token in pairs(seen or {}) do dirty[token] = true end
	end

	local clean, mixed = {}, {}
	for i = 1, #races do
		local race = races[i]
		if dirty[race.token] then
			mixed[#mixed + 1] = race
		else
			clean[#clean + 1] = race
		end
	end

	for i = 1, #mixed do clean[#clean + 1] = mixed[i] end
	return clean
end

--- The /who filter string for a group.
---
--- This is the one place the LOCALIZED class name is required rather than
--- avoided. The client parses `c-"..."` against its own display names, so a
--- German client needs "Jäger" and would match nothing against "HUNTER".
---
--- That is the whole reason Compat.GetClassList returns both forms: the
--- locale-independent token is what gets persisted as a group key, and the
--- localized name is what gets sent to the client. Using either one for the
--- other's job breaks something quietly -- a hardcoded English filter finds
--- nobody on a non-English realm, and a localized key makes a client's
--- learned statistics unreadable to itself after a locale change.
-- ---------------------------------------------------------------------------
-- What a filter can actually match
-- ---------------------------------------------------------------------------
-- **`c-` and `r-` match a SUBSTRING, not a name.** [O] Searching `c-"Hunter"`
-- returns Hunters and Demon Hunters together, because "Hunter" occurs inside
-- "Demon Hunter". There is no exact-match operator to ask for instead.
--
-- Three separate things downstream assumed equality and were wrong:
--
--   * the filter verifier read a Demon Hunter row as proof the server had
--     ignored `c-` altogether, and latched that verdict permanently;
--   * every Demon Hunter found this way was filed under the Hunter group, so
--     one class's conversion rate was built from another class's players;
--   * the Hunter group's measured yield counted them, inflating a number the
--     scheduler multiplies by a conversion rate that excludes them.
--
-- The overlaps are computed from the client's own localized names rather than
-- hardcoded, which costs nothing and holds in every locale for free: "Jäger"
-- sits inside "Dämonenjäger" and "Chasseur" inside "Chasseur de démons" for
-- exactly the same reason. Races collide far more than classes do -- Orc
-- inside Mag'har Orc, Gnome inside Mechagnome, Tauren inside Highmountain
-- Tauren, and Elf inside four separate races.

--- Case-insensitive substring test, matching how the server reads the filter.
---
--- Plain find, never a pattern: race names carry apostrophes and hyphens, and
--- one day a class name will carry something the pattern matcher treats as
--- syntax.
local function Contains(haystack, needle)
	if type(haystack) ~= "string" or type(needle) ~= "string" then return false end
	if needle == "" then return false end
	return haystack:lower():find(needle:lower(), 1, true) ~= nil
end

Groups.Contains = Contains

local function LocalizedFor(list, token)
	for i = 1, #list do
		if list[i].token == token then return list[i].localized end
	end
	return nil
end

--- The set of class tokens a `c-` filter for this class may legitimately
--- return. Always contains the class asked for; contains more only where the
--- client's own names overlap.
function Groups.ClassFilterMatches(classToken)
	local classes = GK.GetClassList()
	local wanted = LocalizedFor(classes, classToken) or classToken

	local allowed = {}
	for i = 1, #classes do
		if Contains(classes[i].localized, wanted) then
			allowed[classes[i].token] = true
		end
	end

	-- The asked-for class is allowed even if the list could not be read, so a
	-- missing class list degrades to the old equality check rather than to
	-- rejecting every row.
	allowed[classToken] = true
	return allowed
end

--- The locale-independent token for a localized race name.
---
--- `/who` reports races by display name only -- `WhoInfo.raceStr` has no token
--- field, unlike its class column -- so anything derived from a row has to be
--- translated before it is stored.
---
--- Returns nil for a race this client does not list, which is the honest
--- answer: an unrecognised race is one the addon would never query anyway.
function Groups.RaceTokenByName(localized)
	if not localized or localized == "" then return nil end
	for _, race in ipairs(GK.GetRaceList()) do
		if race.localized == localized then return race.token end
	end
	return nil
end

--- Finds a race by its locale-independent token.
function Groups.RaceByToken(token)
	if not token then return nil end
	for _, race in ipairs(GK.GetRaceList()) do
		if race.token == token then return race end
	end
	return nil
end

--- The race a group should ask for next, given the one it asked for last.
---
--- Walks the class's own ordering, so a contaminated class works through the
--- races its contaminant cannot be before the ones it can. Returns nil after
--- the last, which is how a caller knows a full lap has been made.
function Groups.NextRaceToken(classToken, current)
	local races = Groups.RaceOrderFor(classToken)
	if #races == 0 then return nil end
	if not current then return races[1].token end

	for i = 1, #races do
		if races[i].token == current then
			local following = races[i + 1]
			return following and following.token or nil
		end
	end

	-- The current race is not in the list at all -- a faction change, or a
	-- race removed by a patch. Start over rather than stall on a token that
	-- can never be found.
	return races[1].token
end

--- How many levels either side of a zone's own range still count as its
--- levels. A level-31 is often still finishing Ashenvale (18-30).
Groups.ZONE_LEVEL_MARGIN = 2

--- The zones a full class + levels + race slice is split across, best first
--- (Forever only; Guides/AddonDevelopment.md §2).
---
--- The player's own faction's capitals come first -- every level gathers there
--- -- then every zone whose levels overlap the slice's, in the list's order.
--- Zones for other levels are left out (a level-60 is not in Elwynn Forest in
--- any number worth a click), and so are the other faction's capitals: /who
--- shows only the player's own faction. Faction unknown, every capital stays.
---
--- Falls back to the plain name list on a core older than its level data.
--- @return string[] localized zone names
function Groups.ZoneOrderFor(low, high)
	if not (GK.IsForever and GK.IsForever()) then return {} end
	if not GK.GetClassicZoneEntries then
		return GK.GetClassicZones and GK.GetClassicZones() or {}
	end

	local faction = GK.GetPlayerFaction and GK.GetPlayerFaction() or nil
	if faction ~= "Alliance" and faction ~= "Horde" then faction = nil end
	local margin = Groups.ZONE_LEVEL_MARGIN

	local capitals, levelled = {}, {}
	for _, zone in ipairs(GK.GetClassicZoneEntries()) do
		if zone.faction then
			if not faction or zone.faction == faction then capitals[#capitals + 1] = zone.name end
		elseif (zone.low or 1) - margin <= high and (zone.high or 60) + margin >= low then
			levelled[#levelled + 1] = zone.name
		end
	end
	for i = 1, #levelled do capitals[#capitals + 1] = levelled[i] end
	return capitals
end

--- @param raceToken string|nil locale-independent race token, or nil for none
--- @param zoneName string|nil localized zone name for mega-realm fallback
function Groups.Filter(group, raceToken, zoneName)
	-- A group IS its range now. The old depth/cursor slicing is gone: the
	-- partition holds the subdivision, so there is nothing left to compute.
	local filter = format("%d-%d c-\"%s\"", group.low, group.high,
		group.className or group.classToken)

	-- Race is the second subdivision axis, used when levels run out. A band of
	-- a single level -- which is where most of the population sits -- cannot be
	-- halved, so without this the crowded band truncates forever and the same
	-- fifty players come back every time.
	-- A TOKEN, never a position. The per-class ordering shifts as the addon
	-- learns which races a contaminating class appears as, so a stored index
	-- would silently start pointing at a different race -- revisiting some and
	-- skipping others, while the code that counts a full lap kept agreeing
	-- with itself. Same reason group keys carry class tokens rather than
	-- localized names.
	if raceToken then
		local race = Groups.RaceByToken(raceToken)
		if race then
			filter = filter .. format(" r-\"%s\"", race.localized)
		end
	end

	if type(zoneName) == "string" and zoneName ~= "" then
		filter = filter .. format(" z-\"%s\"", zoneName)
	end

	return filter
end
