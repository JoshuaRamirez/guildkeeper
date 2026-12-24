select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Roster/Census.lua" -- stamp
-- Census.lua
-- Layer: roster. Who is in the guild, and since when.
--
-- THE PREMISE OF THIS WHOLE MODULE IS THAT THE JOIN DATE IS NOT IN THE DATA.
--
-- `GetGuildRosterInfo` returns seventeen values -- name, rank, level, zone,
-- both notes, online state, class, achievement points, GUID and the rest --
-- and not one of them is a join date. Nothing else in the API surface carries
-- one either. Guides/AddonDevelopment.md §2 has the full return list.
--
-- So tenure is RECONSTRUCTED, from four sources of very different quality, and
-- the whole reason this file is careful is that a reconstruction presented as
-- a fact will eventually get somebody removed from a guild they had been in
-- for years. Every record therefore carries the grade of its own date:
--
--   KNOWN     GuildKeeper invited them and watched them appear. Exact, to the
--             second, because both halves happened in front of us.
--   LOGGED    a "join" event in the guild event log. Real, and coarse: the
--             server reports elapsed time as a year/month/day/hour tuple
--             (Roster/EventLog.lua), so old joins are accurate to a month.
--   OBSERVED  they were absent from one roster read and present in the next.
--             Bracketed by the two reads, which is tight within a session and
--             loose across a logout.
--   SINCE     they were already there the first time this addon looked. This
--             is NOT a join date. It is a FLOOR -- "in the guild at least this
--             long" -- and it is the grade almost every member of an
--             established guild will carry on the day the feature is switched
--             on.
--
-- What makes the floor safe to act on is that every rule in Roster/Policy.lua
-- uses tenure as a MINIMUM: promote after 30 days, do not kick inside a 14-day
-- grace. A floor of "at least 200 days" satisfies both, whatever the truth is
-- above it. An upper-bound rule -- "kick trials who never showed up" -- gets no
-- answer at all from a floor, and Policy refuses to guess rather than
-- silently treating "at least 200" as "exactly 200".

local ADDON, GK = ...
local L = GK.L

local Census = GK.NewModule("Census")

-- How well the join date is known, best first. Ordered so that a later source
-- may overwrite an earlier one only when it is strictly better -- an event-log
-- date must not overwrite the exact one we recorded ourselves.
local KNOWN, LOGGED, OBSERVED, SINCE = "known", "logged", "observed", "since"

Census.KNOWN, Census.LOGGED, Census.OBSERVED, Census.SINCE = KNOWN, LOGGED, OBSERVED, SINCE

local RANK = { [KNOWN] = 4, [LOGGED] = 3, [OBSERVED] = 2, [SINCE] = 1 }

Census.GRADE_RANK = RANK

--- Whether a date graded `incoming` should replace one graded `existing`.
---
--- Strictly better, never equal. Two OBSERVED sightings of the same person are
--- the same evidence twice, and letting the second win would move the join
--- date forward every session -- tenure would count DOWN.
function Census.Supersedes(incoming, existing)
	if not existing then return true end
	return (RANK[incoming] or 0) > (RANK[existing] or 0)
end

--- Whether a join date `at` graded `grade` should replace the one held (`heldAt`, graded `heldGrade`).
---
--- The better grade, as Supersedes; and between two FLOORS (SINCE), the earlier. A floor says "in the guild at least
--- since then", so an earlier floor is strictly more of the same evidence and never counts tenure down. This is how
--- an officer who installed GuildKeeper recently (every member floored at "today") takes the guild master's older
--- floors by sync (9 Dec 2026: a Knight's promote rule held all 730 Neophytes as "join date not known yet" while the
--- guild master's identical rule promoted). Two OBSERVED dates stay first-wins, for the reason Supersedes gives.
function Census.Better(grade, at, heldGrade, heldAt)
	if Census.Supersedes(grade, heldGrade) then return true end
	return grade == SINCE and heldGrade == SINCE and type(at) == "number" and type(heldAt) == "number"
		and at < heldAt
end

-- The same nominal reduction Blizzard's own display uses, and the same one
-- Retail/Addons/GuildPrune settled on. Months are 30 days and years are 365,
-- so a member offline for years carries an error measured in days.
-- Guides/AddonDevelopment.md §2 records that there is no finer source.
local HOUR = 3600
local DAY = 24 * HOUR

--- Reduces the client's year/month/day/hour tuple to seconds.
---
--- Summed rather than read coarsest-first. Blizzard's `TimeUtil.GetRecentTimeDate`
--- displays only the largest non-zero unit and discards the rest, which is a
--- display choice; whether the discarded fields are meaningful is G-19. Summing
--- is correct if the tuple is cumulative and over-counts by at most the next
--- unit down if it is not -- and over-counting inactivity is the direction that
--- gets somebody kicked, which is why the gap is written down rather than
--- assumed away.
function Census.ElapsedSeconds(years, months, days, hours)
	return (years or 0) * 365 * DAY
	     + (months or 0) * 30 * DAY
	     + (days or 0) * DAY
	     + (hours or 0) * HOUR
end

-- ---------------------------------------------------------------------------
-- Storage
-- ---------------------------------------------------------------------------

--- The member table for a guild, created on first use.
---
--- Hung off the same per-guild bucket the ledger uses, so §9.1's partitioning
--- holds for free: rank index 3 means different things in different guilds, and
--- a census shared between them would mis-target every rule built on one.
function Census.Members(guildKey)
	local bucket = GK.Ledger.Bucket(guildKey or GK.Ledger.GuildKey())
	if not bucket then return nil end
	bucket.members = bucket.members or {}
	return bucket.members
end

--- One member's record, or nil.
function Census.Get(fullName, guildKey)
	local members = Census.Members(guildKey)
	return members and members[fullName] or nil
end

-- ---------------------------------------------------------------------------
-- Recording
-- ---------------------------------------------------------------------------

-- Join dates offered for somebody the census has not seen yet. Session-only:
-- a date for a player who never appears on a roster is a date for somebody who
-- is not in the guild, and persisting it would accumulate forever.
local pending = {}

--- Files a join date, if it is better than the one already held.
---
--- Returns true when the record moved. Callers use that to decide whether to
--- say anything: backfilling forty dates from the event log at login should not
--- produce forty chat lines, but a single correction of a floor to a real date
--- is worth knowing about.
function Census.NoteJoin(fullName, at, grade, guildKey)
	local members = Census.Members(guildKey)
	if not members or not fullName or not at then return false end

	local record = members[fullName]
	if not record then
		-- THE DATE CAN ARRIVE BEFORE THE MEMBER DOES, and the best date always
		-- does. Tracking/Observer.lua notices a conversion on the same
		-- GUILD_ROSTER_UPDATE that Census.Sweep is about to read, and it is
		-- registered first, so the exact join time is offered while the census
		-- still has no row to put it on.
		--
		-- Dropping it would mean the ONE join this addon witnesses end to end
		-- is the one it dates worst -- the sweep would file a `since` floor a
		-- moment later and that floor would then outrank every subsequent
		-- correction. So it is held, and Upsert claims it when the row appears.
		pending[fullName] = { at = at, grade = grade }
		return false
	end

	if not Census.Better(grade, at, record.tenureFrom, record.joinedAt) then return false end

	-- Blizzard's GetGuildEventInfo truncates elapsed times under 1 hour to
	-- (0,0,0,0), so EventLog.Harvest computes `at = now` > `record.firstSeen`.
	-- Clamp coarse LOGGED timestamps to firstSeen; leave exact KNOWN dates alone.
	if grade == LOGGED and record.firstSeen and record.firstSeen > 0 and at > record.firstSeen then
		at = record.firstSeen
	end

	record.joinedAt = at
	record.tenureFrom = grade
	return true
end

--- Files a rank-change date, if it is better than the one already held.
function Census.NoteRank(fullName, at, grade, guildKey)
	local members = Census.Members(guildKey)
	if not members or not fullName or not at then return false end

	local record = members[fullName]
	if not record then return false end
	if not Census.Supersedes(grade, record.rankFrom) then return false end

	record.rankSince = at
	record.rankFrom = grade
	return true
end

-- Lower-case short name -> the members of that name, one index for each census table (a weak key, so a census that is
-- replaced takes its index with it). Made when Census.Find first needs it and dropped when Upsert adds a member;
-- whatever else changes the table (a trim, a record's name or leaving) is caught by Census.Find's check of what it
-- finds. Any code that adds a record to the census other than through Upsert must call Census.ForgetIndex.
local findIndex = setmetatable({}, { __mode = "k" })

local function ShortNameIndex(members)
	local index = findIndex[members]
	if index then return index end
	index = {}
	for _, member in pairs(members) do
		local key = (member.name or ""):lower()
		local list = index[key]
		if list then list[#list + 1] = member else index[key] = { member } end
	end
	findIndex[members] = index
	return index
end

--- Drops the short-name index of `members` (the census when nil), after a record was added by other means than Upsert.
function Census.ForgetIndex(members)
	members = members or Census.Members()
	if members then findIndex[members] = nil end
end

--- Upserts one roster row.
---
--- `index` is a roster index, valid only for the duration of one read: the
--- server reorders the roster freely and an index held across an update
--- addresses a different player. Nothing is persisted from it but the values
--- read here and now.
local function Upsert(members, index, now, firstEver, read, isSecret, lastOnline)
	local name, rankName, rankIndex, level, _, zone, publicNote, officerNote,
	      isOnline, _, classFile, achievementPoints, _, isMobile, _, repStanding,
	      guid = read(index)

	-- A secret name (Patch 12.0) is dropped before it is tested: the row counts as not yet read (incomplete), so it
	-- can mark neither a join nor a departure.
	if not name or isSecret(name) or name == "" then return nil end

	local record = members[name]
	local created = false
	if not record then
		created = true
		local short, realm = GK.SplitFullName(name)
		record = {
			name = short,
			realm = realm,
			fullName = name,
			-- Now, either way -- but the GRADE differs, and the difference is
			-- the whole distinction between a floor and a date.
			--
			-- On the FIRST sweep of a guild, everybody found was already there
			-- and the addon has no idea for how long, so `now` is a floor:
			-- "in the guild at least since today", which is true and gets
			-- truer. On any LATER sweep, this member was absent from a roster
			-- the addon actually read and is present now, so `now` really is
			-- close to when they joined -- bracketed by the two reads, which is
			-- tight within a session and loose across a logout.
			--
			-- `now` rather than nil in both cases. A nil join date would have
			-- to render as "unknown", and unknown is worse information than a
			-- floor: it cannot be compared, cannot be sorted, and cannot
			-- satisfy a minimum-tenure rule even when the member obviously
			-- qualifies a year later.
			joinedAt = now,
			tenureFrom = firstEver and SINCE or OBSERVED,
			firstSeen = now,
			-- Time at the CURRENT RANK, graded exactly like the join date and
			-- for exactly the same reason. A promotion ladder is written in
			-- terms of it -- "a trial becomes a member after 30 days AT that
			-- rank" -- and the client reports a rank but never says since when.
			--
			-- Seeded to the join date rather than to `now`, because a member
			-- found on the first sweep has held this rank for at most as long
			-- as they have been in the guild, and that is a better floor than
			-- "since today". It is still a floor.
			rankSince = now,
			rankFrom = firstEver and SINCE or OBSERVED,
		}
		members[name] = record
		findIndex[members] = nil

		local held = pending[name]
		if held and Census.Better(held.grade, held.at, record.tenureFrom, record.joinedAt) then
			local at = held.at
			if held.grade == LOGGED and record.firstSeen and record.firstSeen > 0 and at > record.firstSeen then
				at = record.firstSeen
			end
			record.joinedAt = at
			record.tenureFrom = held.grade
		end
		pending[name] = nil
	end

	record.guid = guid or record.guid

	-- A RANK THAT MOVED IS A DATED EVENT, and this is the only place the addon
	-- can see one happen. Recorded as KNOWN: both the before and the after were
	-- read from the roster by this addon, which is the strongest grade there
	-- is -- stronger than the event log's coarse tuple, and it supersedes it.
	local previous = record.rankIndex
	local current = rankIndex or 0
	-- A RANK THAT ONLY GOT ANOTHER NUMBER IS NOT A CHANGE OF RANK (23 Dec 2026): a rank added in the middle moves every
	-- rank below it down one, and 959 members were dated as promoted or demoted that minute. The name says which it is.
	local renumbered = (rankName or "") ~= "" and record.rankName == rankName
	if previous ~= nil and previous ~= current and not renumbered then
		record.rankSince = now
		record.rankFrom = KNOWN
		record.rankWas = previous
	end

	record.rankIndex = current
	record.rankName = rankName or ""
	record.level = level or record.level or 0
	record.classFile = classFile or record.classFile
	record.zone = zone
	record.publicNote = publicNote or ""
	record.officerNote = officerNote or ""
	record.isOnline = isOnline and true or false

	-- ONLINE VIA THE PHONE IS NOT ONLINE. The companion app shows a member as
	-- present while they are demonstrably not playing, and an activity rule
	-- that counts it will hold back a promotion for somebody who logged in
	-- properly and spare somebody who did not. Recorded separately rather than
	-- folded into isOnline, because both facts are wanted: the roster should
	-- still show them as reachable.
	record.isMobile = isMobile and true or false
	record.repStanding = repStanding or record.repStanding
	record.achievementPoints = achievementPoints or record.achievementPoints

	-- A member who is present again has not left, whatever we recorded before.
	-- Rejoining is common enough -- a kick reversed, an alt moved back -- that
	-- leaving the departure flag set would keep them out of every policy pass
	-- forever.
	if record.left then
		record.left = nil
		record.leftAt = nil
	end

	if record.isOnline then
		record.lastOnline = now
		record.offlineSeconds = 0
	else
		local years, months, days, hours = lastOnline(index)
		local elapsed = Census.ElapsedSeconds(years, months, days, hours)
		record.offlineSeconds = elapsed
		record.lastOnline = now - elapsed
	end

	record.seenAt = now
	return record, created
end

-- ---------------------------------------------------------------------------
-- The sweep
-- ---------------------------------------------------------------------------

-- The names the last sweep of each census table saw (a weak key, so a replaced census takes its state with it):
-- { serial = the sweep's number, stamps = fullName -> the number of the sweep that last saw it, size = names held }.
local sweepState = setmetatable({}, { __mode = "k" })

--- How many names the sweep's own table holds for the census (tests; a census that has not been swept holds none).
function Census.SweepStateSize(guildKey)
	local members = Census.Members(guildKey)
	local state = members and sweepState[members]
	return state and state.size or 0
end

--- True when `n` is a positive finite integer (>= 1). Shared by NumberJoins,
--- JoinNumber, and JoinNumberHealth so malformed, non-numeric, or non-finite
--- values are treated consistently as unnumbered.
local HUGE, FLOOR = math.huge, math.floor
local function ValidJoinNumber(n)
	return type(n) == "number" and n >= 1 and n < HUGE and n == FLOOR(n)
end

--- Reads the whole roster into the census.
---
--- Returns the number of rows read, the number of members new to the census,
--- and the number marked as departed. Returns nil when the roster could not be
--- trusted, which the caller must not treat as an empty guild.
function Census.Sweep(guildKey)
	local members = Census.Members(guildKey)
	if not members then return nil end

	-- The client's calls are taken once for the whole read, not looked up again for each of 900 rows (round 24).
	local api = GK.API
	local read, isSecret, lastOnline = api.GetGuildRosterInfo, api.IsSecret, api.GetGuildRosterLastOnline
	local total = api.GetNumGuildMembers() or 0

	-- AN EMPTY ROSTER IS NOT AN EMPTY GUILD. GUILD_ROSTER_UPDATE fires at login
	-- before the data has arrived and reports zero members; accepting that here
	-- would mark every member as having left, and the next real update would
	-- mark them all as having rejoined -- destroying every join date in the
	-- census on the way through. Tracking/Observer.lua learned this the same
	-- way and guards the same case.
	if total <= 0 then return nil end
	if GK.RankOrder then GK.RankOrder.BeforeSweep(guildKey) end

	local now = GK.Now()
	-- The names present in this read are kept between sweeps, each stamped with the number of the sweep that saw it,
	-- so a sweep builds no table of 900 names (about 24 KB of garbage a roster update; addon performance round 10).
	local state = sweepState[members]
	if not state then
		state = { serial = 0, stamps = {}, size = 0 }
		sweepState[members] = state
	end
	local serial = state.serial + 1
	state.serial = serial
	local stamps = state.stamps
	local incomplete = 0
	local added = 0
	local highest = 0          -- the highest valid join number among the members this read found
	local unnumbered = false   -- a member this read found has no valid join number

	-- An EMPTY census is the only evidence that this is the first look. There
	-- is no separate "have we swept before" flag on purpose: a flag and a table
	-- are two facts that can disagree, and the disagreement would show up as a
	-- guild whose founders are all graded `observed` -- dated to the moment the
	-- addon was installed, and indistinguishable from a real join.
	local firstEver = next(members) == nil
	local joins      -- the records this read added, for the bus below (made when there is one)

	for i = 1, total do
		local record, created = Upsert(members, i, now, firstEver, read, isSecret, lastOnline)
		if record then
			local fullName = record.fullName
			if stamps[fullName] == nil then state.size = state.size + 1 end
			stamps[fullName] = serial
			-- Whether this member needs a number is read here, with the record in hand, so the numbering below can
			-- be left out of a sweep that finds nobody to number (addon performance round 18).
			local joinNumber = record.joinNumber
			-- (ValidJoinNumber, written out: a call for each of 900 members costs a third of what is saved)
			if type(joinNumber) == "number" and joinNumber >= 1 and joinNumber < HUGE and joinNumber == FLOOR(joinNumber) then
				if joinNumber > highest then highest = joinNumber end
			else
				unnumbered = true
			end
			if created then
				added = added + 1
				-- On the first look everybody found was already there: that is a floor, not a join.
				if not firstEver then
					joins = joins or {}
					joins[#joins + 1] = record
				end
			end
		else
			-- A nil row below the reported total means the roster is still in
			-- flight. Counted rather than ignored, because a partial read must
			-- not be allowed to mark the missing rows as departures.
			incomplete = incomplete + 1
		end
	end

	local departed = 0
	if incomplete == 0 then
		for fullName, record in pairs(members) do
			if stamps[fullName] ~= serial and not record.left then
				record.left = true
				record.leftAt = now
				departed = departed + 1
			end
		end
	end

	-- Names that are no longer in the census at all (a trim) would stay in the stamps for ever: start the table over
	-- when it holds twice what the census does, keeping only the names this sweep saw.
	if state.size > 2 * (total + 100) then
		local kept = 0
		for fullName, stamp in pairs(stamps) do
			if stamp == serial then kept = kept + 1 else stamps[fullName] = nil end
		end
		state.size = kept
	end

	-- NUMBERING WALKS EVERY RECORD, so it runs only when this read could have changed what it finds: a new member, a
	-- member found without a valid number or with one above the count, the first sweep of this census table, or a
	-- count that is not the one the last numbering left (addon performance round 18; it ran 30 times a minute and
	-- found nobody to number almost every time). Records that this read did not find are not looked at: the only
	-- code that creates a record is Upsert, and the numbering that follows creation numbers it.
	local bucket = GK.Ledger.Bucket(guildKey or GK.Ledger.GuildKey())
	local counted = state.counted
	if added > 0 or unnumbered or serial == 1 or counted == nil or not bucket
		or bucket.joinCount ~= counted or highest > counted then
		state.counted = Census.NumberJoins(guildKey)
	end

	-- A JOIN IS TOLD ON THE BUS (suite plan 1.3.4): the census is the one that sees every person the
	-- first time a roster read shows them, with or without Recruiting. Said after the numbering, so a
	-- listener finds the record whole, and ONE FRAME LATER (3.0.0): Recruiting's Observer reads the same
	-- GUILD_ROSTER_UPDATE and dates a join it witnessed (NoteJoin), and since recruiting is its own folder
	-- (BoL_Recruiter) its handler runs after this one. Told at once, an invited person would be told as
	-- `observed` and made `known` a moment later; told on the next frame, every reader of this roster
	-- update has run, and the bus carries the date and grade the record ends with.
	if joins then
		GK.After(0, function()
			for i = 1, #joins do
				local record = joins[i]
				GK.Bus.Publish("joined", record.fullName, record.joinedAt, record.tenureFrom)
			end
		end)
	end

	return total - incomplete, added, departed, incomplete
end

-- ---------------------------------------------------------------------------
-- Join numbers (2.5.17)
-- ---------------------------------------------------------------------------

-- The guild lead, 2026-11-20: "can my invites say the number of the guildie
-- when they join?". Every person the census has ever held gets a number, once,
-- in the order the roster first showed them: the founders found on the first
-- sweep, then each join. Someone who leaves keeps theirs, and comes back with
-- it, so a rejoin is not counted twice. The count lives on the guild's bucket
-- beside `members`, never inside it, because everything that walks `members`
-- expects a member record.

--- Non-negative finite integer count, or 0 for nil/malformed/non-finite inputs.
local function ValidJoinCount(raw)
	return (type(raw) == "number" and raw >= 0 and raw < math.huge) and math.floor(raw) or 0
end

local function PositiveTime(t)
	return (type(t) == "number" and t > 0) and t or nil
end

--- Gives a number to every record without one, oldest join date first, and
--- returns the count so far. The first call on a census that has none numbers
--- everyone it holds; after that each sweep numbers only the new people.
---
--- Historical assigned joinNumbers stay permanently frozen and bucket.joinCount
--- stays strictly monotonic. Sorting unnumbered records by `joinedAt` first
--- fixes pre-backfilled, pending, and unnumbered sets, and NoteJoin's `<1h`
--- clamp prevents EventLog future-dating going forward; live post-offline login
--- bursts (where Census.Sweep runs at t+4s before EventLog.Request at t+9s)
--- remain a separate future timing design.
function Census.NumberJoins(guildKey)
	local bucket = GK.Ledger.Bucket(guildKey or GK.Ledger.GuildKey())
	if not bucket or not bucket.members then return nil end
	local fresh = {}
	local highest = 0
	for _, record in pairs(bucket.members) do
		if type(record) == "table" then
			if ValidJoinNumber(record.joinNumber) then
				if record.joinNumber > highest then highest = record.joinNumber end
			else
				fresh[#fresh + 1] = record
			end
		end
	end
	local count = math.max(ValidJoinCount(bucket.joinCount), highest)
	table.sort(fresh, function(a, b)
		local ja = PositiveTime(a.joinedAt) or PositiveTime(a.firstSeen) or 0
		local jb = PositiveTime(b.joinedAt) or PositiveTime(b.firstSeen) or 0
		if ja ~= jb then return ja < jb end
		local fa = PositiveTime(a.firstSeen) or 0
		local fb = PositiveTime(b.firstSeen) or 0
		if fa ~= fb then return fa < fb end
		return (a.fullName or "") < (b.fullName or "")
	end)
	for i = 1, #fresh do
		count = count + 1
		fresh[i].joinNumber = count
	end
	bucket.joinCount = count
	return count
end

--- Which person to join this member was (1 for the first), or nil when the
--- census has not seen them. `name` may carry a realm or not.
function Census.JoinNumber(name, guildKey)
	if not name then return nil end
	local record = Census.Get(name, guildKey) or Census.Find(name, guildKey)
	return (record and ValidJoinNumber(record.joinNumber)) and record.joinNumber or nil
end

-- ---------------------------------------------------------------------------
-- The guild's number: the guild master's, the same on every computer (F3)
-- ---------------------------------------------------------------------------
-- F3 (the sync wiring diagram, 9 Dec 2026): each GuildKeeper numbered the joins it saw itself, from its own first
-- sweep, so two greeters could announce different numbers for the same newcomer. Chosen: the guild master's numbers
-- are the guild's. Rather than a rule every client works out from synced data, because the order the numbers follow is
-- what the guild master's census saw (and task:guildkeeper-roster-member-number refines from his own chat and welcomes),
-- and those clues are on his computer only. The guild master's GuildKeeper shares its numbers (the courier topic
-- gk.numbers, written only by rank 0); every other copy keeps the one it took as `guildNumber`. For someone the guild
-- master has not numbered yet (he is offline, or his census has not swept them), the number is worked out from synced
-- data alone, the same way everywhere: the highest number he gave, plus this member's place by name among those who
-- joined after that member and have no number of his yet. With no number of his known at all, this copy's own.

--- A join's time for ordering: the join date, else when the census first saw them.
local function JoinTime(r)
	return PositiveTime(r.joinedAt) or PositiveTime(r.firstSeen) or 0
end

--- Whether this character is the guild master (rank 0 on the roster read here).
function Census.AmGuildMaster()
	local Net = GK.Net
	local me = Net and Net.Member and Net.Member(GK.Share and GK.Share.Me and GK.Share.Me() or GK.API.UnitName("player"))
	return me ~= nil and tonumber(me.rankIndex) == 0
end

--- The number the guild gives this member (the guild master's), or nil. `amGuildMaster` true on his own copy (nil:
--- read from the roster).
function Census.GuildNumber(name, guildKey, amGuildMaster)
	if not name then return nil end
	if amGuildMaster == nil then amGuildMaster = Census.AmGuildMaster() end
	local record = Census.Get(name, guildKey) or Census.Find(name, guildKey)
	if not record then return nil end
	if amGuildMaster then return ValidJoinNumber(record.joinNumber) and record.joinNumber or nil end
	if ValidJoinNumber(record.guildNumber) then return record.guildNumber end
	local members = Census.Members(guildKey) or {}
	local base, baseAt = 0, nil
	for _, r in pairs(members) do
		if type(r) == "table" and ValidJoinNumber(r.guildNumber) and r.guildNumber > base then
			base, baseAt = r.guildNumber, JoinTime(r)
		end
	end
	if base == 0 then return ValidJoinNumber(record.joinNumber) and record.joinNumber or nil end
	local after = {}
	for _, r in pairs(members) do
		if type(r) == "table" and not ValidJoinNumber(r.guildNumber) and JoinTime(r) > baseAt then after[#after + 1] = r end
	end
	-- by name, not by join time: each computer saw the join at its own moment (seconds apart), so only the names are
	-- the same everywhere. The guild master's own number replaces this once his census has them.
	table.sort(after, function(a, b) return (a.fullName or "") < (b.fullName or "") end)
	for i = 1, #after do
		if after[i] == record then return base + i end
	end
	return nil   -- joined before his last number and never numbered by him: no number rather than a different one
end

--- Takes the guild master's number for a member. False when it is not one (the courier then keeps it unapplied).
function Census.NoteGuildNumber(name, n, guildKey)
	if not ValidJoinNumber(n) then return false end
	local record = Census.Get(name, guildKey)
	if not record then return false end
	record.guildNumber = n
	return true
end

--- The number the next person to join will get.
function Census.NextJoinNumber(guildKey)
	local count = Census.NumberJoins(guildKey)
	return count and count + 1 or nil
end

--- Pure read-only O(N) join-number health summary for a guild.
---
--- Reads `GK.db.guilds[key]` directly without creating buckets or tables and
--- without assigning joinNumbers or mutating joinCount. Walks ALL recorded
--- members (both current and departed). `grades` sums all-time members
--- (current + departed), distinct from current-only `Census.GradeCounts`.
function Census.JoinNumberHealth(guildKey)
	local grades = { known = 0, logged = 0, observed = 0, since = 0 }
	local key = guildKey or (GK.Ledger and GK.Ledger.GuildKey and GK.Ledger.GuildKey())
	local guilds = GK.db and GK.db.guilds
	---@type table?
	local bucket = (type(guilds) == "table" and key) and guilds[key] or nil
	if type(bucket) ~= "table" or type(bucket.members) ~= "table" then
		return {
			total = 0,
			numbered = 0,
			unnumbered = 0,
			joinCount = 0,
			gaps = 0,
			duplicates = 0,
			nextNumber = nil,
			grades = grades,
		}
	end
	local members = bucket.members

	local total, numbered, unnumbered, unique, maxN = 0, 0, 0, 0, 0
	local seen = {}
	for _, record in pairs(members) do
		if type(record) == "table" then
			total = total + 1
			local grade = record.tenureFrom or SINCE
			if grades[grade] == nil then grade = SINCE end
			grades[grade] = grades[grade] + 1

			local n = record.joinNumber
			if ValidJoinNumber(n) then
				numbered = numbered + 1
				if not seen[n] then
					seen[n] = true
					unique = unique + 1
				end
				if n > maxN then maxN = n end
			else
				unnumbered = unnumbered + 1
			end
		end
	end

	local joinCount = ValidJoinCount(bucket.joinCount)
	local ceiling = math.max(joinCount, maxN)
	local duplicates = numbered - unique
	local gaps = ceiling - unique
	local nextNumber = total > 0 and (ceiling + unnumbered + 1) or nil

	return {
		total = total,
		numbered = numbered,
		unnumbered = unnumbered,
		joinCount = joinCount,
		gaps = gaps,
		duplicates = duplicates,
		nextNumber = nextNumber,
		grades = grades,
	}
end

-- ---------------------------------------------------------------------------
-- Join places (2.9.2)
-- ---------------------------------------------------------------------------

-- The guild lead, 2026-11-23, yes to: "show each member's join number in the game, in a tooltip, like
-- '#123, joined 11 Nov', kept up to date as people join and leave". NOT the join number above: that one
-- counts everyone who ever joined and never changes. This is a PLACE among the people in the guild now,
-- in join order (Census.Current's order: join date, then the earliest record of them, then name), so it moves up when someone ahead
-- leaves and a newcomer is always last. Never written to the saved data, so it cannot go stale: Census.JoinPlaces keeps the
-- last answer in memory and uses it again only while every input of Census.JoinOrder is the same (round 13).

-- What Census.JoinOrder reads from a member, kept as a list so the next read can tell nothing has changed: the name, the
-- join time, the first sighting, the grade, the event log's read and place, the first message, the welcome, and whether
-- the clock has passed the event log's 30 days (the one place the time of the read matters: Census.JoinWindow).
local placesKept = setmetatable({}, { __mode = "k" })
local function JoinInputs(r, now)
	local log = type(r.joinLog) == "table" and r.joinLog or nil
	local at = r.joinedAt or r.firstSeen or 0
	return { r.fullName, r.joinedAt, r.firstSeen, r.tenureFrom, log and log.snap, log and log.pos, r.welcomedAt, r.firstSpoke,
		r.tenureFrom == LOGGED and now - at > 30 * DAY }
end

local function JoinInputsSame(kept, members, now)
	local seen, live = kept.seen, 0
	for _, r in pairs(members) do
		if not r.left then
			live = live + 1
			local was = seen[r]
			if not was then return false end
			local log = type(r.joinLog) == "table" and r.joinLog or nil
			if was[1] ~= r.fullName or was[2] ~= r.joinedAt or was[3] ~= r.firstSeen or was[4] ~= r.tenureFrom
				or was[5] ~= (log and log.snap) or was[6] ~= (log and log.pos) or was[7] ~= r.welcomedAt
				or was[8] ~= r.firstSpoke then return false end
			if was[4] == LOGGED and was[9] ~= (now - (r.joinedAt or r.firstSeen or 0) > 30 * DAY) then return false end
		end
	end
	return live == kept.count
end

--- Every current member's place in join order (Census.JoinOrder): fullName -> place (1 for the longest in the
--- guild), how many current members there are, and how each place was set: fullName -> "exact", "message" or
--- "random".
---
--- Kept between calls (round 13): the answer is worked out again only when something Census.JoinOrder reads has changed. The
--- tables returned are the kept ones, so a caller reads them and does not write to them.
function Census.JoinPlaces(guildKey, now)
	local members = Census.Members(guildKey)
	now = now or GK.Now()
	local kept = members and placesKept[members]
	if kept and JoinInputsSame(kept, members, now) then return kept.places, kept.count, kept.how end
	local ordered, how = Census.JoinOrder(guildKey, now)
	local places = {}
	for i = 1, #ordered do places[ordered[i].fullName] = i end
	if members then
		local seen = {}
		for i = 1, #ordered do seen[ordered[i]] = JoinInputs(ordered[i], now) end
		placesKept[members] = { places = places, count = #ordered, how = how, seen = seen }
	end
	return places, #ordered, how
end

--- A current member's place in join order, their record, and how the place was set ("exact", "message" or
--- "random"); nil when they are not a current member. `name` may carry a realm or not.
function Census.JoinPlace(name, guildKey, now)
	local record = Census.Find(name, guildKey)
	if not record then return nil end
	local places, _, how = Census.JoinPlaces(guildKey, now)
	local place = places[record.fullName]
	if not place then return nil end
	return place, record, how[record.fullName]
end

-- ---------------------------------------------------------------------------
-- Reading
-- ---------------------------------------------------------------------------

--- How many members carry each grade of join date.
---
--- Reported in the diagnostics because it is the honest health metric for this
--- whole feature: a guild where every record is `since` has no join dates at
--- all, only a start line, and any promotion rule read off it is really a rule
--- about how long GuildKeeper has been installed.
function Census.GradeCounts(guildKey)
	local counts = { known = 0, logged = 0, observed = 0, since = 0 }
	local members = Census.Current(guildKey)
	for i = 1, #members do
		local grade = members[i].tenureFrom or Census.SINCE
		counts[grade] = (counts[grade] or 0) + 1
	end
	return counts, #members
end

--- Every current member, as an array sorted by tenure, longest first.
---
--- Departed members are excluded but NOT deleted: a record of who left and
--- when is the only way to tell a guild that is growing from one that is
--- churning, and it costs a few dozen bytes each.
-- What Census.JoinsBefore reads from a member, kept per record so the next read can tell nothing that orders them has changed
-- (round 14): the join time, whether the event log's place is a table and its read and position, the first sighting, the name.
local currentKept = setmetatable({}, { __mode = "k" })

function Census.Current(guildKey)
	local members = Census.Members(guildKey)
	if not members then return {} end

	local kept = currentKept[members]
	if kept then
		local seen, live = kept.seen, 0
		local same = true
		for _, r in pairs(members) do
			if not r.left then
				live = live + 1
				local was = seen[r]
				local log = r.joinLog
				local isTable = type(log) == "table"
				if not was or was[1] ~= r.joinedAt or was[2] ~= isTable or was[3] ~= (isTable and log.snap or nil)
					or was[4] ~= (isTable and log.pos or nil) or was[5] ~= r.firstSeen or was[6] ~= r.fullName then
					same = false
					break
				end
			end
		end
		if same and live == kept.count then
			local list, out = kept.list, {}
			for i = 1, live do out[i] = list[i] end
			return out
		end
	end

	local out = {}
	for _, record in pairs(members) do
		if not record.left then out[#out + 1] = record end
	end

	table.sort(out, Census.JoinsBefore)

	local seen, list = {}, {}
	for i = 1, #out do
		local r = out[i]
		local log = r.joinLog
		local isTable = type(log) == "table"
		seen[r] = { r.joinedAt, isTable, isTable and log.snap or nil, isTable and log.pos or nil, r.firstSeen, r.fullName }
		list[i] = r
	end
	currentKept[members] = { seen = seen, list = list, count = #out }
	return out
end

--- Join order (2026-12-09, the roster's "#" column): the join time; then, for two members in the same read
--- of the guild event log, the log's own order (EventLog.Harvest's `joinLog`); then the earliest record
--- GuildKeeper has of them; then the name.
function Census.JoinsBefore(a, b)
	if a.joinedAt ~= b.joinedAt then return (a.joinedAt or 0) < (b.joinedAt or 0) end
	local la, lb = a.joinLog, b.joinLog
	if type(la) == "table" and type(lb) == "table" and la.snap == lb.snap and la.pos ~= lb.pos then
		return (la.pos or 0) < (lb.pos or 0)
	end
	local fa, fb = a.firstSeen or 0, b.firstSeen or 0
	if fa ~= fb then return fa < fb end
	return (a.fullName or "") < (b.fullName or "")
end

--- When a member may have joined, as the earliest and latest moments the evidence allows, by the grade of
--- their date: KNOWN is the second itself; LOGGED is the event log's age, whole hours only, so up to an hour
--- before (a nominal month either way once it is over 30 days old); OBSERVED is between two roster reads,
--- taken as up to a day before (the reads are not kept); SINCE is a floor, any time before.
function Census.JoinWindow(record, now)
	local at = record.joinedAt or record.firstSeen or 0
	local grade = record.tenureFrom or SINCE
	if grade == KNOWN then return at, at end
	if grade == LOGGED then
		if (now or GK.Now()) - at > 30 * DAY then return at - 31 * DAY, at + 31 * DAY end
		return at - HOUR, at
	end
	if grade == OBSERVED then return at - DAY, at end
	return -math.huge, at
end

--- Whether two members' order is settled by the event log: both in the same read of it.
local function LogOrdered(a, b)
	local la, lb = a.joinLog, b.joinLog
	return type(la) == "table" and type(lb) == "table" and la.snap == lb.snap and la.pos ~= lb.pos
end

-- ---------------------------------------------------------------------------
-- Join order within a shared hour (2026-12-09)
-- ---------------------------------------------------------------------------
-- The guild lead, 9 Dec 23:02: "for those known only to the hour set them in order of their known time to say
-- something in the guild. for those who that doesn't slot randomize them. give everyone an index."
--
-- Every member gets one plain number. A member whose own join time is exact (KNOWN), or whose possible join time
-- overlaps nobody else's, is placed by it ("exact"). Anyone else is placed by the first time GuildKeeper knows them
-- to have said something in guild chat, when that falls inside their possible join window ("message"): they had
-- joined by then. Failing that, at a point in their window drawn from a hash of their name and join time
-- ("random"): random among themselves, but the same on every reload and on every officer's screen.

--- A fixed number in [0, 1) for a member, the same on every reload: a hash of the name and the join second.
function Census.SeedFraction(record)
	local text = (record.fullName or "") .. "@" .. tostring(math.floor(record.joinedAt or record.firstSeen or 0))
	local h = 5381
	for i = 1, #text do h = (h * 33 + text:byte(i)) % 2147483647 end
	return h / 2147483647
end

--- Notes that a member said something in guild chat at `at`: kept as `firstSpoke`, the earliest known, and only
--- from this membership (not before their possible join window). True when it changed the record.
function Census.NoteSpoke(name, at, guildKey)
	if type(name) ~= "string" or name == "" or type(at) ~= "number" then return false end
	local record = Census.Get(name, guildKey) or Census.Find(name, guildKey)
	if not record or record.left then return false end
	local lo = Census.JoinWindow(record, at)
	if at < lo then return false end
	if record.firstSpoke and record.firstSpoke <= at then return false end
	record.firstSpoke = at
	return true
end

--- Notes that his own guild-chat line at `at` welcomed a member: kept as `welcomedAt`, the earliest of this
--- membership. The guild lead, 9 Dec 23:04: "you can also actually read my welcomes - their timestamp provides a
--- clue too!" A welcome comes moments after the join, so it orders a shared hour ahead of a first message.
function Census.NoteWelcomed(name, at, guildKey)
	if type(name) ~= "string" or name == "" or type(at) ~= "number" then return false end
	local record = Census.Get(name, guildKey)
	if not record or record.left then return false end
	local lo = Census.JoinWindow(record, at)
	if at < lo then return false end
	if record.welcomedAt and record.welcomedAt <= at then return false end
	record.welcomedAt = at
	return true
end

--- The members a line of his names: each word and each pair of words looked up in `byLower` (lower-case full name
--- -> full name), so a line costs a few lookups, never a search per member. Calls fn(fullName) for each.
function Census.NamesIn(text, byLower, fn)
	if type(text) ~= "string" then return end
	local words = {}
	for w in text:gmatch("[^%s,.!?;:()\"]+") do words[#words + 1] = w:lower() end
	local seen = {}
	for i = 1, #words do
		local one, two = words[i], words[i + 1] and (words[i] .. " " .. words[i + 1]) or nil
		for _, k in ipairs({ two or "", one }) do
			local full = byLower[k]
			if full and not seen[full] then seen[full] = true; fn(full) end
		end
	end
end

--- Notes his own guild line `text` at `at`: every current member it names is marked welcomed then.
function Census.NoteWelcomeLine(text, at, guildKey)
	local members = Census.Members(guildKey)
	if not members then return 0 end
	local byLower = {}
	for fullName, record in pairs(members) do
		if type(record) == "table" and not record.left then byLower[fullName:lower()] = fullName end
	end
	local n = 0
	Census.NamesIn(text, byLower, function(full) if Census.NoteWelcomed(full, at, guildKey) then n = n + 1 end end)
	return n
end

--- Every current member in join order, and how each place was set (fullName -> "exact"|"welcome"|"message"|"random").
---
--- Members whose join time is exact (KNOWN), or whose possible join window overlaps nobody else's, stand at their
--- join time. The rest come in groups: everyone the same read gave the same join time and grade (the event log's
--- whole hour, one roster read's bracket, the first sweep's floor). Each group gets as many moments inside its
--- window as it has members, drawn from the seeded hash. Members who have said something in guild chat take those
--- moments in the order they first spoke ("message"); members who have not are dealt in by the hash ("random").
function Census.JoinOrder(guildKey, now)
	now = now or GK.Now()
	local current = Census.Current(guildKey)
	local approx = Census.ApproximatePlaces(current, now)
	local keys, how, groups, groupOrder = {}, {}, {}, {}
	for i = 1, #current do
		local r = current[i]
		if (r.tenureFrom or SINCE) == KNOWN or not approx[r.fullName] then
			keys[r] = r.joinedAt or r.firstSeen or 0
			how[r.fullName] = "exact"
		else
			local id = (r.tenureFrom or SINCE) .. "@" .. tostring(r.joinedAt or r.firstSeen or 0)
			if not groups[id] then groups[id] = {}; groupOrder[#groupOrder + 1] = id end
			local g = groups[id]
			g[#g + 1] = r
		end
	end
	for _, id in ipairs(groupOrder) do
		local g = groups[id]
		local lo, hi = Census.JoinWindow(g[1], now)
		-- the moments: one per member, from each member's hash, in time order
		local slots = {}
		for i = 1, #g do slots[i] = Census.SeedFraction(g[i]) end
		table.sort(slots)
		for i = 1, #slots do
			slots[i] = (lo == -math.huge) and (hi - 1 + slots[i]) or (lo + slots[i] * (hi - lo))
		end
		-- one read of the guild event log listed the whole group: its order is the join order
		local snap = type(g[1].joinLog) == "table" and g[1].joinLog.snap or nil
		local logged = snap ~= nil
		for i = 1, #g do
			if not (type(g[i].joinLog) == "table" and g[i].joinLog.snap == snap and g[i].joinLog.pos) then logged = false end
		end
		if logged then
			table.sort(g, function(a, b) return a.joinLog.pos < b.joinLog.pos end)
			for i = 1, #g do keys[g[i]] = slots[i]; how[g[i].fullName] = "exact" end
			g = {}
		end
		-- who has no clue: dealt a moment by their hash; the rest take the others in the order of their clue: his
		-- welcome to them when there is one (it follows the join by moments), else their first guild message
		local spoke, silent, clue = {}, {}, {}
		for i = 1, #g do
			local r = g[i]
			if type(r.welcomedAt) == "number" then clue[r] = r.welcomedAt
			elseif type(r.firstSpoke) == "number" then clue[r] = r.firstSpoke end
			if clue[r] then spoke[#spoke + 1] = r else silent[#silent + 1] = r end
		end
		table.sort(spoke, function(a, b)
			if clue[a] ~= clue[b] then return clue[a] < clue[b] end
			return (a.fullName or "") < (b.fullName or "")
		end)
		table.sort(silent, function(a, b) return (a.fullName or "") < (b.fullName or "") end)
		local taken = {}
		for _, r in ipairs(silent) do
			local at = math.floor(Census.SeedFraction(r) * #slots) + 1
			while taken[at] do at = at % #slots + 1 end
			taken[at] = true
			keys[r] = slots[at]
			how[r.fullName] = "random"
		end
		local j = 1
		for _, r in ipairs(spoke) do
			while taken[j] do j = j + 1 end
			taken[j] = true
			keys[r] = slots[j]
			how[r.fullName] = type(r.welcomedAt) == "number" and "welcome" or "message"
		end
	end
	local ordered = {}
	for i = 1, #current do ordered[i] = current[i] end
	table.sort(ordered, function(a, b)
		local ka, kb = keys[a], keys[b]
		if ka ~= kb then return ka < kb end
		return (a.fullName or "") < (b.fullName or "")
	end)
	return ordered, how
end

--- Reads the chat history GuildKeeper keeps (Chat/Recorder.lua's lines) for each member's first guild message,
--- `slice` lines at a time from line `from`. Returns the next line to read (nil when done) and how many records
--- changed. Names are matched through one table built per call, never a search per line.
function Census.ScanSpoken(lines, from, slice, guildKey)
	if type(lines) ~= "table" then return nil, 0 end
	local members = Census.Members(guildKey)
	if not members then return nil, 0 end
	local byShort, byLower = {}, {}
	for fullName, record in pairs(members) do
		if type(record) == "table" and not record.left then
			byShort[(GK.SplitFullName(fullName) or fullName):lower()] = fullName
			byLower[fullName:lower()] = fullName
		end
	end
	from = from or 1
	local last = math.min(#lines, from + (slice or 500) - 1)
	local changed = 0
	for i = from, last do
		local line = lines[i]
		local t, ev, who, flags, rest
		if type(line) == "string" then
			t, ev, who, flags, rest = line:match("^%d+\t(%d+)\t([^\t]*)\t%d+\t([^\t]*)\t[^\t]*\t[^\t]*\t([^\t]*)\t(.*)$")
		end
		-- his own guild lines (flag o) are his welcomes: each member they name was welcomed then
		if t and ev == "GUILD" and flags and flags:find("o", 1, true) then
			Census.NamesIn(rest, byLower, function(full)
				if Census.NoteWelcomed(full, tonumber(t), guildKey) then changed = changed + 1 end
			end)
		end
		if t and ev == "GUILD" and who ~= "" then
			local key = members[who] and who or byShort[(GK.SplitFullName(who) or who):lower()]
			if key and Census.NoteSpoke(key, tonumber(t), guildKey) then changed = changed + 1 end
		end
	end
	if last >= #lines then return nil, changed end
	return last + 1, changed
end

--- The current members whose place is APPROXIMATE: someone else may have joined within their window
--- (Census.JoinWindow) and the event log does not settle which came first. fullName -> true.
function Census.ApproximatePlaces(current, now)
	now = now or GK.Now()
	local spans = {}
	for i = 1, #current do
		local lo, hi = Census.JoinWindow(current[i], now)
		spans[i] = { r = current[i], lo = lo, hi = hi }
	end
	table.sort(spans, function(a, b)
		if a.lo ~= b.lo then return a.lo < b.lo end
		return Census.JoinsBefore(a.r, b.r)
	end)
	local approx = {}
	-- Sorted by the window's start, every window that overlaps this one and starts later starts before
	-- this one ends: the inner loop stops at the first that does not. A member already known to be approximate
	-- needs no further partner of its own, so the loop then looks only at members not yet known to be: `nextOpen`
	-- is a skip list (index -> the next index at or after it that is not yet approximate), which keeps a guild
	-- of members who share a floor (every window open to the past) from comparing every pair (round 11: 405,000
	-- comparisons and 8 ms at 900 members, on every read of the join places).
	local n = #spans
	local nextOpen = {}
	for i = 1, n + 1 do nextOpen[i] = i end
	local function open(i)
		local root = i
		while nextOpen[root] ~= root do root = nextOpen[root] end
		while nextOpen[i] ~= root do
			local after = nextOpen[i]
			nextOpen[i] = root
			i = after
		end
		return root
	end
	local function mark(i)
		if nextOpen[i] ~= i then return end
		approx[spans[i].r.fullName] = true
		nextOpen[i] = i + 1
	end
	for i = 1, n do
		local x = spans[i]
		local settled = nextOpen[i] ~= i
		local j = i + 1
		while j <= n do
			if settled then j = open(j) if j > n then break end end
			local y = spans[j]
			if y.lo > x.hi then break end
			-- Two exact moments that differ are ordered; so is a pair the log orders.
			local bothPoints = x.lo == x.hi and y.lo == y.hi and x.hi ~= y.hi
			if not bothPoints and not LogOrdered(x.r, y.r) then
				if not settled then settled = true mark(i) end
				mark(j)
			end
			j = j + 1
		end
	end
	return approx
end

--- Every member recorded as having left the guild, most recent departure first.
---
--- UI-DESIGN.md §4.5: `Census.Sweep` sets `record.left = true` and `record.leftAt`,
--- and never deletes departed rows. Surfacing them lets the Standings page
--- show who left and when without a separate departure log.
function Census.Departed(guildKey)
	local members = Census.Members(guildKey)
	if not members then return {} end

	local out = {}
	for _, record in pairs(members) do
		if record.left then out[#out + 1] = record end
	end

	table.sort(out, function(a, b)
		if a.leftAt ~= b.leftAt then return (a.leftAt or 0) > (b.leftAt or 0) end
		return (a.fullName or "") < (b.fullName or "")
	end)
	return out
end

--- Member count per rank index for current (non-departed) members.
function Census.RankCounts(guildKey)
	local counts = {}
	local total = 0
	for _, record in ipairs(Census.Current(guildKey)) do
		local idx = record.rankIndex or 0
		counts[idx] = (counts[idx] or 0) + 1
		total = total + 1
	end
	return counts, total
end

--- A current member by short or full name, or nil.
---
--- The census is keyed by full name; an operator types the short one. A
--- connected-realm member shares a short name with nobody on the roster in
--- practice, and if two ever did, the first in join order is returned and the
--- operator sees which -- the name is echoed in every reply.
function Census.Find(name, guildKey)
	if type(name) ~= "string" or name == "" then return nil end
	local record = Census.Get(name, guildKey)
	if record and not record.left then return record end
	local short = GK.SplitFullName(name)
	if not short then return nil end
	short = short:lower()
	local members = Census.Members(guildKey)
	if not members then return nil end
	-- The earliest-joined current member of that name, as Census.Current's order would put first. Through the index
	-- (0.15.12): a guild line from a sender spelled differently from the key came here every time, and each time
	-- lower-cased all 900 names to compare (0.06 ms a line; before 0.15.6 it also sorted them).
	local list = ShortNameIndex(members)[short]
	if list then
		local best
		local sound = true
		for i = 1, #list do
			local member = list[i]
			-- a member removed since the index was made, or renamed, means the index is out of date: search
			if members[member.fullName] ~= member or (member.name or ""):lower() ~= short then sound = false break end
			if not member.left and (best == nil or Census.JoinsBefore(member, best)) then best = member end
		end
		if sound and best then return best end
		if not sound then findIndex[members] = nil end
	end
	-- Not in the index, or only members who have left: the search the index replaced, so an answer of nobody is
	-- never an index's guess.
	local best
	for _, member in pairs(members) do
		if not member.left and (member.name or ""):lower() == short
			and (best == nil or Census.JoinsBefore(member, best)) then
			best = member
		end
	end
	return best
end

--- Days in the guild, and whether that number is a floor rather than a date.
---
--- TWO RETURNS, ALWAYS. A caller that wants only the number still has to
--- receive the qualifier, because the one-return version of this function is
--- exactly how a floor gets rendered as a fact. `Roster/Policy.lua` refuses
--- upper-bound comparisons on the strength of the second value.
function Census.TenureDays(record, now)
	if not record or not record.joinedAt then return nil, true end
	local days = ((now or GK.Now()) - record.joinedAt) / DAY
	if days < 0 then days = 0 end
	return days, record.tenureFrom == SINCE
end

--- Days at the current rank, and whether that number is a floor.
---
--- Two returns for the same reason TenureDays has two: a promotion ladder that
--- cannot tell a measurement from a lower bound will promote on the strength of
--- a date the addon invented on the day it was installed.
function Census.RankDays(record, now)
	if not record or not record.rankSince then return nil, true end
	local days = ((now or GK.Now()) - record.rankSince) / DAY
	if days < 0 then days = 0 end
	return days, record.rankFrom == SINCE
end

--- Days since they were last seen online. Zero for someone online now.
function Census.OfflineDays(record, now)
	if not record then return nil end
	if record.isOnline then return 0 end
	-- The offline time is as of the read that saw it (seenAt). Judged later
	-- -- at login, before the first roster of the session -- the time since
	-- that read is offline time too (2.5.16; before, it was dropped).
	if record.offlineSeconds then
		local since = (record.seenAt and now) and math.max(0, now - record.seenAt) or 0
		return (record.offlineSeconds + since) / DAY
	end
	if record.lastOnline then return ((now or GK.Now()) - record.lastOnline) / DAY end
	return nil
end

Census.DAY = DAY
Census.HOUR = HOUR

-- ---------------------------------------------------------------------------
-- Lifecycle
-- ---------------------------------------------------------------------------

function Census:OnEnable()
	-- The roster arrives on the same event Observer watches. Two listeners on
	-- one event is exactly what GK.On exists for, and the order matters:
	-- Observer credits GuildKeeper with conversions and greets new members, and
	-- it registered first, so it still sees the join before the census has
	-- absorbed it.
	GK.On("GUILD_ROSTER_UPDATE", function() Census.Sweep() end)

	-- One request at login. C_GuildInfo.GuildRoster is silently ignored inside
	-- ten seconds of the previous call (Guides/AddonDevelopment.md §2), so this
	-- is a request rather than a guarantee -- the event above is what actually
	-- drives the read.
	GK.After(4, function()
		if GK.API.IsInGuild() then GK.API.GuildRoster() end
	end)
end
