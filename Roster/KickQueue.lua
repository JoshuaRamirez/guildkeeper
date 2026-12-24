select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Roster/KickQueue.lua" -- stamp
-- KickQueue.lua
-- Layer: roster. The guild kick queue and its completed-kick log (task:wow-kick-queue).
--
-- Keeps the FIFO queue of guild members waiting to be removed in this guild's saved bucket (`kickMarks`, shared with
-- Remove Members and the Roster bar so there is one list everywhere), tombstones (`kickQueueTombstones`) so an entry
-- removed or kicked in game never comes back from an older external seed file on /reload, and the completed-kick log
-- (`kickQueueLog`) recording who was removed, by whom, when and why.
--
-- OUTSIDE THE GAME. MechaBot (`mechabot kick_queue.py` and `/kickqueue` in Discord) writes `Data/KickQueueSeed.lua`
-- (gitignored, optional in `GuildKeeper.toc`, never shipped in public zips) without ever touching `SavedVariables`
-- while the game runs. At login or `/reload`, `TryMergeSeed` merges newer entries into this guild's queue once the
-- guild key is known.

local _, GK = ...
local L = GK.L

local KickQueue = GK.NewModule("KickQueue", "roster")

KickQueue.LOG_CAP = 200
KickQueue.TOMBSTONE_CAP = 500
KickQueue.REASON_MAX = 160
KickQueue.SOURCE_GAME = "game"
KickQueue.SOURCE_OUTSIDE = "outside"

local seqCounter = 0
local seedAppliedFor = nil
local rosterHandler = nil
local diagRegistered = false

local stats = {
	added = 0,
	updated = 0,
	removed = 0,
	kicked = 0,
	seedAdded = 0,
	seedRemoved = 0,
	seedSkipped = 0,
}

--- Cleans an optional reason: control characters and pipe escapes stripped, spaces collapsed, UTF-8 safe cap.
function KickQueue.CleanReason(reason)
	if type(reason) ~= "string" then return nil end
	local clean = GK.Text.Clean(reason, KickQueue.REASON_MAX)
	if clean == "" then return nil end
	return clean
end

local function Bucket(guildKey)
	local ledger = GK.Ledger
	if not (ledger and ledger.Bucket) then return nil end
	local key = (type(guildKey) == "string" and guildKey ~= "" and guildKey) or (ledger.GuildKey and ledger.GuildKey())
	if not key then return nil end
	return ledger.Bucket(key), key
end

local function Marks(guildKey, create)
	local bucket = Bucket(guildKey)
	if not bucket then return nil end
	if type(bucket.kickMarks) ~= "table" then
		if not create then return nil end
		bucket.kickMarks = {}
	end
	return bucket.kickMarks
end

local function Tombstones(guildKey, create)
	local bucket = Bucket(guildKey)
	if not bucket then return nil end
	if type(bucket.kickQueueTombstones) ~= "table" then
		if not create then return nil end
		bucket.kickQueueTombstones = {}
	end
	return bucket.kickQueueTombstones
end

--- This guild's completed-kick log array (oldest to newest as stored), or nil when absent.
function KickQueue.LogStore(guildKey, create)
	local bucket = Bucket(guildKey)
	if not bucket then return nil end
	if type(bucket.kickQueueLog) ~= "table" then
		if not create then return nil end
		bucket.kickQueueLog = {}
	end
	return bucket.kickQueueLog
end

local function PruneTombstones(tombs)
	local list = {}
	for k, ts in pairs(tombs) do
		if type(ts) == "number" then
			list[#list + 1] = { key = k, ts = ts }
		else
			tombs[k] = nil
		end
	end
	if #list <= KickQueue.TOMBSTONE_CAP then return end
	table.sort(list, function(a, b)
		if a.ts ~= b.ts then return a.ts < b.ts end
		return a.key < b.key
	end)
	for i = 1, #list - KickQueue.TOMBSTONE_CAP do
		tombs[list[i].key] = nil
	end
end

local function PutTombstone(guildKey, key, at)
	local tombs = Tombstones(guildKey, true)
	if not tombs then return end
	local prev = tonumber(tombs[key]) or 0
	tombs[key] = math.max(prev, tonumber(at) or GK.Now())
	PruneTombstones(tombs)
end

local function NextSeq(marks)
	local best = seqCounter
	for _, entry in pairs(marks or {}) do
		if type(entry) == "table" and type(entry.seq) == "number" and entry.seq > best then
			best = entry.seq
		end
	end
	seqCounter = best + 1
	return seqCounter
end

local function NotifyChanged()
	if GK.Roster and GK.Roster.InvalidateReadyCounts then GK.Roster.InvalidateReadyCounts() end
	if GK.Bus and GK.Bus.Changed then GK.Bus.Changed() end
end

local function ShortDisplay(name)
	local clean = GK.Text.Trim(tostring(name or "")):gsub("[%c|]", " "):gsub("%s+", " ")
	return GK.Demote and GK.Demote.ShortName(clean) or (clean:gsub("%-[^%-]*$", ""))
end

-- ---------------------------------------------------------------------------
-- Queue operations
-- ---------------------------------------------------------------------------

--- Adds or updates a member in the kick queue.
--- Returns `true, "marked" | "updated", entry`, or `false, "empty" | "exception" | "noguild", exception`.
function KickQueue.Add(name, reason, opts)
	opts = type(opts) == "table" and opts or {}
	local key = GK.Policy.ExceptionKey(name)
	if not key then return false, "empty" end
	local exception = GK.Policy.KickException(name)
	if exception then return false, "exception", exception end
	local marks = Marks(opts.guildKey, true)
	if not marks then return false, "noguild" end

	local now = tonumber(opts.at) or GK.Now()
	local updatedAt = tonumber(opts.updatedAt) or now
	local cleanReason = KickQueue.CleanReason(reason)
	local tombs = Tombstones(opts.guildKey, false)
	if tombs then tombs[key] = nil end

	local old = marks[key]
	if type(old) == "table" then
		if cleanReason ~= nil then old.reason = cleanReason end
		old.updatedAt = math.max(tonumber(old.updatedAt) or tonumber(old.at) or 0, updatedAt)
		if opts.by and opts.by ~= "" then old.by = GK.Text.Trim(opts.by) end
		if opts.source and opts.source ~= "" then old.source = opts.source end
		stats.updated = stats.updated + 1
		NotifyChanged()
		return true, "updated", old
	end

	local by = GK.Text.Trim(tostring(opts.by or ""))
	if by == "" then by = GK.API.UnitName("player") or "?" end
	local entry = {
		name = ShortDisplay(name),
		by = by,
		at = now,
		updatedAt = updatedAt,
		seq = NextSeq(marks),
		reason = cleanReason,
		source = opts.source or "game",
	}
	marks[key] = entry
	stats.added = stats.added + 1
	NotifyChanged()
	return true, "marked", entry
end

--- Removes a member from the kick queue and writes a tombstone so an older external seed never brings the entry back.
function KickQueue.Remove(name, opts)
	opts = type(opts) == "table" and opts or {}
	local key = GK.Policy.ExceptionKey(name)
	if not key then return false end
	local marks = Marks(opts.guildKey, false)
	if not marks or type(marks[key]) ~= "table" then return false end
	local old = marks[key]
	marks[key] = nil
	local stamp = math.max(tonumber(opts.updatedAt) or GK.Now(), tonumber(old.updatedAt) or tonumber(old.at) or 0)
	PutTombstone(opts.guildKey, key, stamp)
	stats.removed = stats.removed + 1
	NotifyChanged()
	return true, old
end

--- Empties the active kick queue for this guild, writing tombstones for each removed entry.
function KickQueue.Clear(opts)
	opts = type(opts) == "table" and opts or {}
	local marks = Marks(opts.guildKey, false)
	if not marks then return 0 end
	local now = tonumber(opts.updatedAt) or GK.Now()
	local removed = 0
	for key, old in pairs(marks) do
		if type(old) == "table" then
			local stamp = math.max(now, tonumber(old.updatedAt) or tonumber(old.at) or 0)
			PutTombstone(opts.guildKey, key, stamp)
			removed = removed + 1
		end
		marks[key] = nil
	end
	if removed > 0 then
		stats.removed = stats.removed + removed
		NotifyChanged()
	end
	return removed
end

--- The entry for `name` in the active kick queue, or nil.
function KickQueue.Get(name, guildKey)
	local key = GK.Policy.ExceptionKey(name)
	local marks = key and Marks(guildKey, false)
	local entry = marks and marks[key]
	return type(entry) == "table" and entry or nil
end

--- Every active entry in FIFO queue order (earliest `at`, then `seq`, then `name`).
function KickQueue.Entries(guildKey)
	local out = {}
	for _, entry in pairs(Marks(guildKey, false) or {}) do
		if type(entry) == "table" and type(entry.name) == "string" then
			out[#out + 1] = entry
		end
	end
	table.sort(out, function(a, b)
		local ta, tb = tonumber(a.at) or 0, tonumber(b.at) or 0
		if ta ~= tb then return ta < tb end
		local sa, sb = tonumber(a.seq) or 0, tonumber(b.seq) or 0
		if sa ~= sb then return sa < sb end
		return a.name:lower() < b.name:lower()
	end)
	return out
end

--- How many entries wait in the active kick queue.
function KickQueue.Count(guildKey)
	local n = 0
	for _, entry in pairs(Marks(guildKey, false) or {}) do
		if type(entry) == "table" and type(entry.name) == "string" then n = n + 1 end
	end
	return n
end

--- When an entry was put on the queue: skipping moves it back (`at`), and does not make it newer.
function KickQueue.AddedAt(entry)
	return tonumber(entry.addedAt) or tonumber(entry.at)
end

--- Moves `name` (or the current head of the queue) to the back of the FIFO queue.
function KickQueue.Skip(name, guildKey)
	local entries = KickQueue.Entries(guildKey)
	if #entries == 0 then return false end
	local target
	if name ~= nil then
		target = KickQueue.Get(name, guildKey)
	else
		target = entries[1]
	end
	if not target then return false end
	if #entries == 1 then return true, target.name end
	local marks = Marks(guildKey, false)
	local maxAt = GK.Now()
	for i = 1, #entries do
		local t = tonumber(entries[i].at) or 0
		if t > maxAt then maxAt = t end
	end
	target.addedAt = KickQueue.AddedAt(target) -- `at` is the place in the queue from here on
	target.at = maxAt
	target.updatedAt = math.max(tonumber(target.updatedAt) or 0, GK.Now())
	target.seq = NextSeq(marks)
	NotifyChanged()
	return true, target.name
end

--- Roster names of queued members currently in `roster` and not spared by an exception, in FIFO queue order.
function KickQueue.RosterNames(roster, guildKey)
	local only = GK.Helper and GK.Helper.Only and GK.Helper.Only("kick")
	if only then
		return GK.Demote.MarkedNames(roster, guildKey)
	end
	local byKey = {}
	for _, rec in ipairs(roster or {}) do
		local k = GK.Policy.ExceptionKey(rec.full or rec.name)
		if k then byKey[k] = rec end
	end
	local out = {}
	for _, entry in ipairs(KickQueue.Entries(guildKey)) do
		local k = GK.Policy.ExceptionKey(entry.name)
		local rec = k and byKey[k]
		if rec and not GK.Policy.KickException(rec.full or rec.name) then
			out[#out + 1] = rec.name
		end
	end
	return out
end

--- Inspects the queue against the live roster: returns `{ rows, nextTarget, readyCount, goneCount, complete, me }`.
function KickQueue.Inspect(now, guildKey)
	local roster, me, complete = GK.Demote.ReadRoster(now)
	local byKey = {}
	for _, rec in ipairs(roster) do
		local k = GK.Policy.ExceptionKey(rec.full or rec.name)
		if k then byKey[k] = rec end
	end
	local numRanks = GK.Demote.NumRanks()
	local removeList = GK.Demote.remove
	local entries = KickQueue.Entries(guildKey)
	local rows, nextTarget, readyCount, goneCount = {}, nil, 0, 0
	for i, entry in ipairs(entries) do
		local k = GK.Policy.ExceptionKey(entry.name)
		local rec = k and byKey[k] or nil
		local inGuild = rec ~= nil
		local canKick = false
		local cantWhy
		local acted, unconfirmed = false, false
		if rec then
			acted = removeList.Acted(rec.name)
			unconfirmed = removeList.unconfirmed[rec.name] == true
			local ok, why = removeList.Can(rec, me, numRanks)
			canKick = ok == true
			cantWhy = (not canKick) and why or nil
		elseif complete then
			goneCount = goneCount + 1
			cantWhy = "KQ_WHY_NOT_IN_GUILD"
		else
			cantWhy = "DEMOTE_WHY_NOT_FOUND"
		end
		local row = {
			pos = i,
			name = rec and rec.name or entry.name,
			rank = rec and rec.rank or (complete and L["KQ_NOT_IN_GUILD"] or "?"),
			level = rec and rec.level or nil,
			online = rec and rec.online or false,
			by = entry.by or "?",
			at = tonumber(entry.at) or 0,
			added = KickQueue.AddedAt(entry) and date("%Y-%m-%d", KickQueue.AddedAt(entry)) or "?",
			reason = entry.reason or "",
			source = entry.source or "game",
			inGuild = inGuild,
			canKick = canKick,
			cantWhy = cantWhy,
			acted = acted,
			unconfirmed = unconfirmed,
			rec = rec,
			entry = entry,
		}
		if inGuild and canKick and not acted and not unconfirmed then
			readyCount = readyCount + 1
			if not nextTarget then nextTarget = row end
		end
		rows[#rows + 1] = row
	end
	return {
		rows = rows,
		nextTarget = nextTarget,
		readyCount = readyCount,
		goneCount = goneCount,
		complete = complete,
		me = me,
	}
end

--- Removes queued entries that are confirmed no longer in the guild on a complete roster read.
function KickQueue.RemoveGone(guildKey)
	local state = KickQueue.Inspect(nil, guildKey)
	if not state.complete then return 0, "incomplete" end
	local dropped = 0
	for _, row in ipairs(state.rows) do
		if not row.inGuild then
			if KickQueue.Remove(row.name, { guildKey = guildKey }) then
				dropped = dropped + 1
			end
		end
	end
	return dropped
end

-- ---------------------------------------------------------------------------
-- Completed-kick log
-- ---------------------------------------------------------------------------

--- Records a settled kick with who, when and why, removes the member from the queue, and writes a tombstone.
function KickQueue.RecordKick(name, info)
	info = type(info) == "table" and info or {}
	local key = GK.Policy.ExceptionKey(name)
	if not key then return nil end
	local guildKey = info.guildKey
	local marks = Marks(guildKey, false)
	local existing = marks and type(marks[key]) == "table" and marks[key] or nil
	local now = tonumber(info.at) or GK.Now()
	local by = GK.Text.Trim(tostring(info.by or ""))
	if by == "" then by = GK.API.UnitName("player") or "?" end
	local reason = KickQueue.CleanReason(info.reason) or (existing and existing.reason) or nil
	local display = (existing and existing.name) or ShortDisplay(name)

	if existing and marks then
		marks[key] = nil
	end
	local stamp = math.max(now, existing and (tonumber(existing.updatedAt) or tonumber(existing.at) or 0) or 0)
	PutTombstone(guildKey, key, stamp)

	local log = KickQueue.LogStore(guildKey, true)
	local record = {
		name = display,
		by = by,
		at = now,
		reason = reason,
		queuedBy = info.queuedBy or (existing and existing.by) or nil,
		queuedAt = tonumber(info.queuedAt) or (existing and KickQueue.AddedAt(existing)) or nil,
		source = info.source or (existing and existing.source) or "game",
	}
	if log then
		log[#log + 1] = record
		while #log > KickQueue.LOG_CAP do
			table.remove(log, 1)
		end
	end
	stats.kicked = stats.kicked + 1
	NotifyChanged()
	return record
end

--- Completed kicks for this guild, newest first.
function KickQueue.Log(guildKey)
	local log = KickQueue.LogStore(guildKey, false)
	local out = {}
	if not log then return out end
	for i = #log, 1, -1 do
		if type(log[i]) == "table" and type(log[i].name) == "string" then
			out[#out + 1] = log[i]
		end
	end
	return out
end

function KickQueue.LogCount(guildKey)
	local log = KickQueue.LogStore(guildKey, false)
	return log and #log or 0
end

-- ---------------------------------------------------------------------------
-- Outside-the-game seed merge (`Data/KickQueueSeed.lua`)
-- ---------------------------------------------------------------------------

local function SeedMatchesGuild(seedGuild, guildKey)
	if type(seedGuild) ~= "string" or GK.Text.Trim(seedGuild) == "" then return true end
	local want = GK.Text.Trim(seedGuild):lower()
	local have = tostring(guildKey or ""):lower()
	return have == want or have:find(want .. "-", 1, true) == 1
end

--- Merges an external seed table (`GK.KickQueueSeed`) into `guildKey` by `updatedAt` against live entries & tombstones.
function KickQueue.MergeSeed(seed, guildKey)
	if type(seed) ~= "table" or type(seed.entries) ~= "table" then return 0, 0 end
	local _, gkey = Bucket(guildKey)
	if not gkey then return nil, "noguild" end
	if not SeedMatchesGuild(seed.guild, gkey) then return 0, 0 end

	local started = GK.ClockMs()
	local marks = Marks(gkey, true)
	local tombs = Tombstones(gkey, true)
	if not (marks and tombs) then return nil, "noguild" end
	local added, removed = 0, 0

	for _, incoming in ipairs(seed.entries) do
		if type(incoming) == "table" then
			local rawName = incoming.name or incoming.key
			local key = GK.Policy.ExceptionKey(rawName)
			local theirs = tonumber(incoming.updatedAt) or tonumber(incoming.addedAt) or 0
			if key and theirs > 0 then
				local mine = marks[key]
				local mineAt = type(mine) == "table" and (tonumber(mine.updatedAt) or tonumber(mine.at) or 0) or 0
				local tombAt = tonumber(tombs[key]) or 0
				local latest = math.max(mineAt, tombAt)
				if theirs > latest then
					if incoming.removed == true then
						if type(mine) == "table" then
							marks[key] = nil
							removed = removed + 1
						end
						PutTombstone(gkey, key, theirs)
					elseif not GK.Policy.KickException(rawName) then
						local by = GK.Text.Trim(tostring(incoming.by or "mechabot"))
						if by == "" then by = "mechabot" end
						local oldSeq = type(mine) == "table" and mine.seq or NextSeq(marks)
						marks[key] = {
							name = ShortDisplay(rawName),
							by = by,
							at = tonumber(incoming.addedAt) or theirs,
							updatedAt = theirs,
							seq = oldSeq,
							reason = KickQueue.CleanReason(incoming.reason),
							source = KickQueue.SOURCE_OUTSIDE,
						}
						tombs[key] = nil
						added = added + 1
					else
						stats.seedSkipped = stats.seedSkipped + 1
					end
				else
					stats.seedSkipped = stats.seedSkipped + 1
				end
			end
		end
	end

	if GK.Diagnostics and GK.Diagnostics.Note then
		GK.Diagnostics.Note("kickqueue.seedMerge", GK.ClockMs() - started)
	end
	if added > 0 or removed > 0 then
		stats.seedAdded = stats.seedAdded + added
		stats.seedRemoved = stats.seedRemoved + removed
		NotifyChanged()
	end
	return added, removed
end

--- Applies `GK.KickQueueSeed` once for the active guild in this session, announcing any newly queued entries.
function KickQueue.TryMergeSeed()
	local seed = GK.KickQueueSeed
	if type(seed) ~= "table" then return 0, 0 end
	local _, gkey = Bucket()
	if not gkey then return nil, "noguild" end
	if seedAppliedFor == gkey then return 0, 0 end
	seedAppliedFor = gkey
	local added, removed = KickQueue.MergeSeed(seed, gkey)
	if (added or 0) > 0 or (removed or 0) > 0 then
		GK.Print(format(L["KQ_SEED_APPLIED"], added or 0, removed or 0, KickQueue.Count(gkey)))
	end
	return added, removed
end

--- Resets the session's seed-applied guard (used by tests simulating `/reload`).
function KickQueue.ResetSession()
	seedAppliedFor = nil
end

-- ---------------------------------------------------------------------------
-- Slash input parsing (`Name [because | -- | : reason]`)
-- ---------------------------------------------------------------------------

--- Splits `<Name>` and optional `<reason>` from chat input. Supports `"Name" reason`, `Name -- reason`,
--- `Name : reason`, `Name because reason`, and roster-matched 1- or 2-word character names followed by a reason.
function KickQueue.ParseAdd(text, guildKey)
	local raw = GK.Text.Trim(text)
	if raw == "" then return nil, nil end

	local quoted, afterQuote = raw:match('^"([^"]+)"%s*(.*)$')
	if quoted and GK.Text.Trim(quoted) ~= "" then
		local tail = GK.Text.Trim(afterQuote or "")
		tail = tail:gsub("^%-%-+%s*", ""):gsub("^:%s*", ""):gsub("^[Bb][Ee][Cc][Aa][Uu][Ss][Ee]%s+", "")
		return GK.Text.Trim(quoted), KickQueue.CleanReason(tail)
	end

	local dashAt = raw:find("%s+%-%-+%s+")
	if dashAt then
		local who = GK.Text.Trim(raw:sub(1, dashAt - 1))
		local why = raw:sub(dashAt):match("^%s+%-%-+%s+(.+)$")
		if who ~= "" then return who, KickQueue.CleanReason(why) end
	end

	local colonName, colonWhy = raw:match("^(.-)%s*:%s+(.+)$")
	if colonName and GK.Text.Trim(colonName) ~= "" then
		return GK.Text.Trim(colonName), KickQueue.CleanReason(colonWhy)
	end

	local lower = raw:lower()
	local becauseAt = lower:find("%s+because%s+")
	if becauseAt then
		local who = GK.Text.Trim(raw:sub(1, becauseAt - 1))
		local why = raw:sub(becauseAt):match("^%s+%S+%s+(.+)$")
		if who ~= "" then return who, KickQueue.CleanReason(why) end
	end

	local words = {}
	for w in raw:gmatch("%S+") do words[#words + 1] = w end
	if #words >= 3 and GK.Census and GK.Census.Find then
		for take = 2, 1, -1 do
			local candidate = table.concat(words, " ", 1, take)
			-- "Bob Smith inactive" with a Bob in the guild and no Bob Smith is not about Bob: one name is taken alone
			-- only when the next word cannot be a surname.
			local surname = take == 1 and (words[2]:find("^%u") or candidate:find("^%l"))
			local hit = not surname and GK.Census.Find(candidate, guildKey)
			if hit and not hit.left then
				return hit.name or candidate, KickQueue.CleanReason(table.concat(words, " ", take + 1))
			end
		end
	end

	return raw, nil
end

-- ---------------------------------------------------------------------------
-- Diagnostics & lifecycle
-- ---------------------------------------------------------------------------

function KickQueue.Stats()
	return {
		added = stats.added,
		updated = stats.updated,
		removed = stats.removed,
		kicked = stats.kicked,
		seedAdded = stats.seedAdded,
		seedRemoved = stats.seedRemoved,
		seedSkipped = stats.seedSkipped,
	}
end

function KickQueue:OnInit()
	if not diagRegistered and GK.SlashCommands and GK.SlashCommands.AddDiagnostic then
		diagRegistered = true
		GK.SlashCommands.AddDiagnostic(function()
			local timing = GK.Diagnostics and GK.Diagnostics.Timing and GK.Diagnostics.Timing("kickqueue.seedMerge")
			local maxMs = timing and timing.max or 0
			GK.Print(format("  kickQueue: queued=%d logged=%d added=%d removed=%d kicked=%d seed=%d/-%d slowest=%.2fms",
				KickQueue.Count(), KickQueue.LogCount(), stats.added, stats.removed, stats.kicked,
				stats.seedAdded, stats.seedRemoved, maxMs))
		end)
	end
end

function KickQueue:OnEnable()
	KickQueue.TryMergeSeed()
	if not rosterHandler then
		rosterHandler = function()
			if not seedAppliedFor and GK.KickQueueSeed then
				KickQueue.TryMergeSeed()
			end
		end
		GK.On("GUILD_ROSTER_UPDATE", rosterHandler)
	end
end

function KickQueue:OnDisable()
	if rosterHandler then
		GK.Off("GUILD_ROSTER_UPDATE", rosterHandler)
		rosterHandler = nil
	end
end
