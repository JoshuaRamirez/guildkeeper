select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Data/Departures.lua" -- stamp
-- Departures.lua
-- Layer: data. Who was removed from the guild and who left it, so Recruiting never asks them back by itself
-- (2026-12-04, task:guildkeeper-kick-exclusion).
--
-- The guild lead, 2026-12-04, of the three recommendations for keeping kicked people out of the recruiting queue:
-- "take all recommendations". Those were: read removals and departures from the guild's event log and the moment a
-- Remove Members press shows in the roster; keep removed people out of recruiting for good and people who left for a
-- while (90 days), QUIETLY (no watch-list alarm, no sound); and carry the removals to every helper's GuildKeeper
-- through setup strings and the guild sync, because a helper's ledger is empty and knows nobody.
--
-- TWO LISTS, per guild, in the guild's bucket (GuildKeeperDB.guilds[<guild>], made on first write):
--   kicked  { [key] = { key, name, at, by, source, updatedAt, updatedBy, removed } }
--           One record per person, a version like Core/Exceptions.lua's: the later (updatedAt, updatedBy) wins, and a
--           clear is a newer version with `removed = true` (a tombstone), so an unblock travels between officers
--           exactly as a removal does and an old copy can never block the person again. Shared (setups, the sync).
--   quits   { [key] = { key, name, at, source } }
--           The latest time each person left by themselves. Kept here only: every client reads the same event log.
--   kickExcused { [key] = at }
--           The removal (its time) a kick exception covered when it was seen (below). Kept here only.
--
-- THE KICK EXCEPTIONS OUTRANK A REMOVAL (the guild lead's decision, 2026-12-05). Someone on the active kick-exceptions
-- list (GuildKeeper_GM/Data/KickExceptions.lua, a helper's setup, the in-game timed ones: Policy.KickException) is
-- never blocked by a removal: some lines there say "protect in case of reinvite", and the first read of the event log
-- would otherwise file a permanent block for exactly the person he kicked and protected. The removal is still filed
-- and synced (a guildmate without the exception still holds it); it simply does not block here. The removal an
-- exception covered is remembered in kickExcused, so it does not block once the exception ends either; only a newer
-- removal does. Reading never writes (2026-12-05 review): Departures.Excuse remembers, when a removal is filed or
-- taken in, after a read of the log, when an exception or a setup changes, and at login; a digest or the list page
-- builds the exceptions list once (Departures.ExceptionIndex), not once per record.
--
-- THE KEY is the name without case (accented and Cyrillic capitals too), without "-Realm" (cut at the first hyphen, as
-- WatchList.Norm) and with its spaces collapsed: Forever names are "First Last" on one ruleset, and the event log, the
-- roster and a /who name the same person in different forms. It is made from the shown name, so a record is always
-- kept under the key Validate gives it.
--
-- VERSIONS. A removal read from the event log carries the day it happened, by "log": every reader of the same entry
-- holds the same version, and any clear made by hand is newer. A Remove press settled, a block or a clear made here is
-- stamped now, by this character.
--
-- WHAT IT DOES, and nothing more: Departures.Blocks answers "may Recruiting approach this person?", and the queue
-- (Pipeline/Queue.lua), the ledger (Data/Ledger.lua IsEligible), the plan (Pipeline/Actions.lua) and the queue
-- window's invite buttons (UI/QueueFrame.lua) ask it. It never warns in chat, plays a sound, or touches the watch
-- list: a person removed for cause belongs on the watch list, and that stays the guild lead's call.

local _, GK = ...
local L = GK.L

local Departures = GK.NewModule("Departures")

local DAY = 86400
Departures.DAY = DAY
Departures.KICK, Departures.QUIT = "kick", "quit"
Departures.NAME_MAX = 49 -- two parts of 12 two-byte letters and a space (Core/Text.lua WORST_BYTES)
-- Two reads of one log entry can land hours apart: the log says "3 days, 4 hours ago", not when. Within this, a
-- kick read again is the same kick, so a clear stays cleared however often the log is read.
Departures.SAME_EVENT = 2 * DAY
-- The longest cooldown a setting can ask for; a quit older than this can never block anyone, so it is dropped.
Departures.MAX_DAYS = 365
-- Quits kept per guild at most (a busy guild loses a few a day); the oldest go first.
Departures.QUITS_MAX = 3000
Departures.SOURCES = { log = true, settle = true, manual = true, share = true, net = true }

-- What /gk diag says (Core/Diagnostics.lua DepartureLines): captures by kind and source, blocks by where they were
-- asked and why, clears, and what the setups and the sync brought.
local stats
local function NewStats()
	return {
		captured = { kick = 0, quit = 0 },
		bySource = { log = 0, settle = 0, manual = 0 },   -- filed here; setups and the sync are shareTaken, netTaken
		blocked = { kick = 0, quit = 0 },
		byPath = {},
		checks = 0,
		cleared = 0,
		guarded = 0,
		harvests = 0,
		lastHarvestEvents = 0,
		shareTaken = 0,
		netTaken = 0,
	}
end
--- The counters, made on first use (nothing runs at a file's top level).
local function S()
	if not stats then stats = NewStats() end
	return stats
end

-- ---------------------------------------------------------------------------
-- Names and records
-- ---------------------------------------------------------------------------

local function Trim(text)
	if type(text) ~= "string" then return "" end
	return (text:gsub("^%s+", ""):gsub("%s+$", ""))
end

--- At most `n` bytes of `text`, never cutting a UTF-8 letter in two (a cut letter would make a name no reader matches).
local function CutUtf8(text, n)
	if #text <= n then return text end
	local i = n + 1
	-- back over continuation bytes to the start of the letter the cut falls in, and drop that letter whole
	while i > 1 and text:byte(i) >= 128 and text:byte(i) < 192 do i = i - 1 end
	return text:sub(1, i - 1)
end

--- Text safe to keep and to send: no control characters, no "|", spaces collapsed, at most NAME_MAX bytes.
local function Clean(text)
	text = Trim(text):gsub("[%c|]", " "):gsub("%s+", " ")
	return Trim(CutUtf8(text, Departures.NAME_MAX))
end

--- The name as it is shown: cleaned, "-Realm" dropped (from the FIRST hyphen, as WatchList.Norm: a character name
--- has none, and a realm may, "Azjol-Nerub"), case as given.
local function Display(name)
	local bare = Clean(name):gsub("%-.*$", "")
	return Trim(bare)
end
Departures.Display = Display

-- Capitals the game's names use beyond ASCII: Latin-1 (U+00C0..U+00DE but the multiplication sign) and Cyrillic
-- (U+0410..U+042F, and U+0401). string.lower leaves them alone, so "Émile" and "émile" would be two people.
local function LowerUtf8(text)
	text = text:lower()
	text = text:gsub("\195([\128-\158])", function(c)
		if c == "\151" then return "\195" .. c end
		return "\195" .. string.char(c:byte() + 32)
	end)
	text = text:gsub("\208([\144-\175])", function(c)
		local b = c:byte()
		if b < 160 then return "\208" .. string.char(b + 32) end
		return "\209" .. string.char(b - 32)
	end)
	text = text:gsub("\208\129", "\209\145")
	return text
end

--- The comparable form of a name: its Display form without case. nil for nothing. Every record is keyed by this,
--- written or checked, so a record filed is never one repair or a peer refuses.
function Departures.Key(name)
	if type(name) ~= "string" then return nil end
	local bare = Display(name)
	if bare == "" then return nil end
	return LowerUtf8(bare)
end

local function IsTime(v)
	return type(v) == "number" and v == v and v >= 0 and v < 4102444800 and v % 1 == 0
end

-- A version from a setup or a peer more than this ahead of our clock is refused: a forged or badly skewed one would
-- otherwise beat every real change for years.
Departures.FUTURE_SLACK = DAY

-- The version a removal read from the event log carries: the day it happened, by "log". The same on every client
-- that reads the same entry (the log says "3 days ago", not when, so the exact time differs by reader), and older
-- than any clear or block made by hand, so reading the log never undoes an officer's clear.
Departures.LOG_BY = "log"
local function LogVersion(at)
	return at - at % DAY
end

--- A kick record as kept, from any table (saved, a setup, a network one): checked and cleaned, or nil when it cannot
--- be one. Accepts the kept names and the wire's short ones (k, n, a, b, u, w, x).
function Departures.Validate(t)
	if type(t) ~= "table" then return nil end
	local name = Display(t.name or t.n)
	local key = Departures.Key(name)
	if not key then return nil end
	local given = t.key or t.k
	if given ~= nil and given ~= key then return nil end
	local at, updatedAt = t.at or t.a, t.updatedAt or t.u
	if not (IsTime(at) and IsTime(updatedAt)) then return nil end
	local by = Clean(t.by or t.b)
	local updatedBy = Clean(t.updatedBy or t.w or by)
	if updatedBy == "" then return nil end
	local removed = t.removed or t.x
	if removed ~= nil and type(removed) ~= "boolean" then return nil end
	local source = t.source
	if source ~= nil and not Departures.SOURCES[source] then source = nil end
	return {
		key = key, name = name, at = at, by = by ~= "" and by or nil, source = source,
		updatedAt = updatedAt, updatedBy = updatedBy, removed = removed == true or nil,
	}
end

--- The record in its wire and setup form: short keys, no source. Who did the removing (`by`) only with `withBy`
--- (the sync's whisper to a trusted rank): names and times are what every helper needs, as the brief said.
function Departures.Wire(rec, withBy)
	return { k = rec.key, n = rec.name, a = rec.at, b = withBy and rec.by or nil, u = rec.updatedAt,
		w = rec.updatedBy, x = rec.removed and true or nil }
end

--- One record's version as text, "updatedAt:updatedBy".
function Departures.Version(rec)
	return format("%d:%s", rec.updatedAt or 0, rec.updatedBy or "")
end

--- True when `a` is a later version than `b`: later updatedAt, then the greater updatedBy, then a clear over a block,
--- then the later kick. Total and the same on every peer (as Exceptions.Newer).
function Departures.Newer(a, b)
	if not b then return a ~= nil end
	if not a then return false end
	if a.updatedAt ~= b.updatedAt then return a.updatedAt > b.updatedAt end
	if a.updatedBy ~= b.updatedBy then return a.updatedBy > b.updatedBy end
	if (a.removed == true) ~= (b.removed == true) then return a.removed == true end
	return (a.at or 0) > (b.at or 0)
end

-- ---------------------------------------------------------------------------
-- The stores
-- ---------------------------------------------------------------------------

local function Bucket(guildKey)
	local ledger = GK.Ledger
	return ledger and ledger.Bucket and ledger.Bucket(guildKey or ledger.GuildKey()) or nil
end

--- This guild's kick records, or nil outside a guild. Only a write (`create`) makes the table.
function Departures.Kicks(guildKey, create)
	local bucket = Bucket(guildKey)
	if not bucket then return nil end
	if type(bucket.kicked) ~= "table" then
		if not create then return nil end
		bucket.kicked = {}
	end
	return bucket.kicked
end

--- This guild's excused removals (`{ [key] = at }`), or nil outside a guild. Only a write (`create`) makes the table.
function Departures.Excused(guildKey, create)
	local bucket = Bucket(guildKey)
	if not bucket then return nil end
	if type(bucket.kickExcused) ~= "table" then
		if not create then return nil end
		bucket.kickExcused = {}
	end
	return bucket.kickExcused
end

--- This guild's quit records, or nil outside a guild. Only a write (`create`) makes the table.
function Departures.Quits(guildKey, create)
	local bucket = Bucket(guildKey)
	if not bucket then return nil end
	if type(bucket.quits) ~= "table" then
		if not create then return nil end
		bucket.quits = {}
	end
	return bucket.quits
end

local function Me()
	return GK.Share and GK.Share.Me and GK.Share.Me() or GK.API.UnitName("player") or "?"
end

-- A batch (a setup's records, a sync delta, one read of the log): one "departures" event and one redraw at its end,
-- not one per record. Local records are handed over together, so the sync sends them in one message.
local batch

local function Changed(rec, source)
	if batch then
		batch.n = batch.n + 1
		if source == "local" and rec then batch.locals[#batch.locals + 1] = rec end
		return
	end
	if GK.Bus then
		GK.Bus.Publish("departures", rec, source)
		GK.Bus.Changed()
	end
end

--- Runs `fn(...)` with the change events held, then publishes once: ("departures", nil, "batch", localRecords).
--- Nested batches join the outer one. Returns what `fn` returns; an error in `fn` is raised again after the flush.
function Departures.Batch(fn, ...)
	if batch then return fn(...) end
	batch = { n = 0, locals = {} }
	local ok, a, b = pcall(fn, ...)
	local done = batch
	batch = nil
	if done.n > 0 and GK.Bus then
		GK.Bus.Publish("departures", nil, "batch", done.locals)
		GK.Bus.Changed()
	end
	if not ok then error(a, 0) end
	return a, b
end

-- ---------------------------------------------------------------------------
-- Writing
-- ---------------------------------------------------------------------------

--- Files a removal: `name` was removed at `at` by `by` (nil when not known), read from `source` ("log", "settle",
--- "manual"). Returns "added" (new, or a later removal than the one kept), "same" (this removal is kept already,
--- cleared or not), "older", or nil and why ("empty", "noguild").
function Departures.NoteKick(name, at, by, source, guildKey, now)
	local key = Departures.Key(name)
	if not key then return nil, "empty" end
	now = now or GK.Now()
	at = math.floor(tonumber(at) or now)
	if at > now then at = now end
	-- a log entry older than a pruned clear could otherwise come back as a new removal (2026-12-05 review)
	if source == "log" and now - at > Departures.MAX_DAYS * DAY then return "older" end
	local store = Departures.Kicks(guildKey, true)
	if not store then return nil, "noguild" end
	local old = store[key]
	if type(old) == "table" and type(old.at) == "number" then
		-- After a clear, a removal that happened after the clear is a new one (cleared, invited, removed again). A press
		-- settling is exact. The log's time is coarse, so a log entry counts only when it is under 30 days old (no
		-- months in its age) and a day past the clear.
		local afterClear = old.removed and type(old.updatedAt) == "number"
			and (source ~= "log" or now - at < 30 * DAY)
			and at > old.updatedAt + (source == "log" and DAY or 0)
		if not afterClear and math.abs(at - old.at) <= Departures.SAME_EVENT then
			-- the same removal; the exact time from a press beats the log's coarse one, without a new version
			if source == "settle" and old.source == "log" and not old.removed then
				old.at, old.source = at, "settle"
			end
			return "same"
		end
		if at < old.at then return "older" end
	end
	local updatedAt, updatedBy = now, Me()
	if source == "log" then updatedAt, updatedBy = LogVersion(at), Departures.LOG_BY end
	if type(old) == "table" and type(old.updatedAt) == "number" and old.updatedAt >= updatedAt then
		updatedAt = old.updatedAt + 1
	end
	local rec = {
		key = key, name = Display(name), at = at, by = by and Display(by) or nil, source = source,
		updatedAt = updatedAt, updatedBy = updatedBy,
	}
	if rec.by == "" then rec.by = nil end
	store[key] = rec
	S().captured.kick = S().captured.kick + 1
	if S().bySource[source] then S().bySource[source] = S().bySource[source] + 1 end
	Departures.Excuse(guildKey, key)
	Changed(rec, "local")
	return "added", rec
end

--- Files a departure: `name` left at `at`. Keeps the latest. Returns "added", "same" or "older", or nil and why.
function Departures.NoteQuit(name, at, source, guildKey, now)
	local key = Departures.Key(name)
	if not key then return nil, "empty" end
	now = now or GK.Now()
	at = math.floor(tonumber(at) or now)
	if at > now then at = now end
	if now - at > Departures.MAX_DAYS * DAY then return "older" end
	local store = Departures.Quits(guildKey, true)
	if not store then return nil, "noguild" end
	local old = store[key]
	if type(old) == "table" and type(old.at) == "number" then
		if math.abs(at - old.at) <= Departures.SAME_EVENT then return "same" end
		if at < old.at then return "older" end
	end
	store[key] = { key = key, name = Display(name), at = at, source = source }
	S().captured.quit = S().captured.quit + 1
	if S().bySource[source] then S().bySource[source] = S().bySource[source] + 1 end
	Changed(store[key], "quit")
	return "added", store[key]
end

--- Blocks a name by hand (/gkeeper kicked add): a removal now, by this character. Returns as NoteKick.
function Departures.Block(name, guildKey, now)
	now = now or GK.Now()
	local key = Departures.Key(name)
	local store = key and Departures.Kicks(guildKey)
	local old = store and store[key]
	-- a cleared or older removal is replaced; a live one is said to be there already
	if type(old) == "table" and not old.removed then return "same", old end
	if key and store and type(old) == "table" and old.removed then
		local updatedAt = math.max(now, (old.updatedAt or 0) + 1)
		local rec = { key = key, name = Display(name), at = now, by = Display(Me()), source = "manual",
			updatedAt = updatedAt, updatedBy = Me() }
		store[key] = rec
		S().captured.kick = S().captured.kick + 1
		S().bySource.manual = S().bySource.manual + 1
		Departures.Excuse(guildKey, key)
		Changed(rec, "local")
		return "added", rec
	end
	return Departures.NoteKick(name, now, Me(), "manual", guildKey, now)
end

--- Lets Recruiting approach a person again: a removal becomes a tombstone (so the clear reaches every officer and a
--- later read of the same log entry does not bring the block back), and a departure is forgotten. Returns true and
--- what was cleared ("kick", "quit" or "both"), or false and why in words.
function Departures.Clear(name, guildKey, now)
	local key = Departures.Key(name)
	if not key then return false, L["DEPART_NEED_NAME"] end
	if not Bucket(guildKey) then return false, L["DEPART_NO_GUILD"] end
	now = now or GK.Now()
	local kicks, quits = Departures.Kicks(guildKey), Departures.Quits(guildKey)
	local kick = kicks and kicks[key]
	local quit = quits and quits[key]
	local what
	if type(kick) == "table" and not kick.removed then
		local updatedAt = now
		if type(kick.updatedAt) == "number" and kick.updatedAt >= updatedAt then updatedAt = kick.updatedAt + 1 end
		local rec = { key = key, name = kick.name, at = kick.at, by = kick.by, source = "manual",
			updatedAt = updatedAt, updatedBy = Me(), removed = true }
		kicks[key] = rec
		what = "kick"
		Changed(rec, "local")
	end
	if type(quit) == "table" then
		quits[key] = nil
		what = what and "both" or "quit"
		Changed(nil, "quit")
	end
	if not what then return false, format(L["DEPART_NOT_LISTED"], Display(name)) end
	S().cleared = S().cleared + 1
	return true, what
end

--- Whether a checked record from elsewhere replaces `mine` (the one kept under its key, or nil): "taken", "older",
--- "same", or "malformed" for a version from the future. The one rule for the saved store (Merge) and the sync's
--- memory store (Core/ExceptionSync.lua MemoryStore), so the suite's simulated guild behaves as the game does.
--- Whether `rec` can be the removal behind a log reading whose version time is `versionAt` (the reading's day; the
--- reader's own time lies somewhere in that day): true whenever Takes on the reader's side may see one event. The
--- sync pushes a trusted copy over a reading only then; a different removal would be refused as older, every round
--- (2026-12-05 review), while a window too narrow would leave the two copies differing for ever.
function Departures.SameReading(rec, versionAt)
	local at, v = tonumber(rec and rec.at), tonumber(versionAt)
	if not (at and v) then return false end
	return at >= v - Departures.SAME_EVENT and at < v + DAY + Departures.SAME_EVENT
end

function Departures.Takes(rec, mine)
	if rec.updatedAt > GK.Now() + Departures.FUTURE_SLACK then return "malformed" end
	if type(mine) ~= "table" then return "taken" end
	-- my own reading of the log yields to the guild's record of the same removal, whichever version is later: two
	-- readers a day boundary apart would otherwise hold two versions for ever, and a helper cannot send its own
	local yields = mine.updatedBy == Departures.LOG_BY and not mine.removed
		and Departures.Version(mine) ~= Departures.Version(rec) and math.abs((mine.at or 0) - rec.at) <= Departures.SAME_EVENT
	if yields or Departures.Newer(rec, mine) then return "taken" end
	return Departures.Newer(mine, rec) and "older" or "same"
end

--- Takes in a kick record from elsewhere (a setup, a peer, a test). Last writer wins: "taken", "older", "same",
--- "malformed" or "noguild" (as Exceptions.Merge).
function Departures.Merge(incoming, guildKey, source)
	local rec = Departures.Validate(incoming)
	if not rec then return "malformed" end
	local store = Departures.Kicks(guildKey, true)
	if not store then return "noguild" end
	local verdict = Departures.Takes(rec, store[rec.key])
	if verdict ~= "taken" then return verdict end
	rec.source = (source == "share" or source == "net") and source or rec.source
	store[rec.key] = rec
	if source == "share" then S().shareTaken = S().shareTaken + 1 end
	if source == "net" then S().netTaken = S().netTaken + 1 end
	Departures.Excuse(guildKey, rec.key)
	Changed(rec, source or "net")
	return "taken"
end

-- ---------------------------------------------------------------------------
-- Reading
-- ---------------------------------------------------------------------------

--- The active kick-exceptions list (the file, a helper's setup, the in-game timed ones) as a set of keys: built once
--- by a caller that asks about many records (Digest, KickedList, Excuse), so the list is merged once, not per record.
function Departures.ExceptionIndex()
	local index = {}
	local policy = GK.Policy
	if not (policy and policy.KickExceptions) then return index end
	for _, entry in ipairs(policy.KickExceptions()) do
		local key = Departures.Key(entry.name)
		if key then index[key] = true end
	end
	-- and everyone an exception rule spares (3.2.1, Roster/ExceptionRules.lua): never blocked from re-invite either
	for _, entry in ipairs(policy.RuleExceptions and policy.RuleExceptions() or {}) do
		local key = Departures.Key(entry.name)
		if key then index[key] = true end
	end
	return index
end

--- Whether a name is on the active kick-exceptions list: from `index` when the caller built one, else one lookup.
local function Excepted(name, key, index)
	if index then return index[key] == true end
	local policy = GK.Policy
	return policy ~= nil and policy.KickException ~= nil and policy.KickException(name) ~= nil
end

--- The live kick record for a name (blocked now: not cleared, inside the block's days, and not covered by a kick
--- exception, now or when it was last remembered), or nil. A read: it writes nothing (Departures.Excuse does).
--- `index` (optional) is Departures.ExceptionIndex(), for a caller asking about many names.
function Departures.Kicked(name, now, guildKey, index)
	local key = Departures.Key(name)
	if not key then return nil end
	local store = Departures.Kicks(guildKey)
	local rec = store and store[key]
	if type(rec) ~= "table" or rec.removed then return nil end
	local days = tonumber(GK.Config.Get("ledger.kickBlockDays")) or 0
	if days > 0 and (now or GK.Now()) - (rec.at or 0) >= days * DAY then return nil end
	if Excepted(name, key, index) then return nil end
	-- a removal an exception covered (the same one, read again with the log's coarse time) still does not block
	local excused = Departures.Excused(guildKey)
	local excusedAt = excused and tonumber(excused[key])
	if excusedAt and (tonumber(rec.at) or 0) <= excusedAt + Departures.SAME_EVENT then return nil end
	return rec
end

--- Remembers every live removal a kick exception covers now (kickExcused), so it does not block once the exception
--- ends. The one place that writes it: run when a removal is filed or taken in, after each read of the event log, when
--- an exception or a helper's setup changes, and at login -- never from a read. `onlyKey` (optional) checks one
--- record. Returns how many were newly remembered.
function Departures.Excuse(guildKey, onlyKey)
	local store = Departures.Kicks(guildKey)
	if not store then return 0 end
	local index
	local n = 0
	for key, rec in pairs(store) do
		if (onlyKey == nil or key == onlyKey) and type(rec) == "table" and not rec.removed and type(rec.at) == "number" then
			local excepted
			if onlyKey then excepted = Excepted(rec.name, key, nil)
			else
				index = index or Departures.ExceptionIndex()
				excepted = index[key] == true
			end
			if excepted then
				local excused = Departures.Excused(guildKey, true)
				if excused and (tonumber(excused[key]) or -1) < rec.at then
					excused[key] = rec.at
					n = n + 1
				end
			end
		end
	end
	return n
end

--- The quit record for a name while its cooldown runs, or nil.
function Departures.Cooling(name, now, guildKey)
	local days = tonumber(GK.Config.Get("ledger.quitCooldownDays")) or 0
	if days <= 0 then return nil end
	local key = Departures.Key(name)
	local store = key and Departures.Quits(guildKey)
	local rec = store and store[key]
	if type(rec) ~= "table" or type(rec.at) ~= "number" then return nil end
	if (now or GK.Now()) - rec.at >= days * DAY then return nil end
	return rec
end

--- Whether Recruiting may approach this person: nil when it may; "kicked" or "quit" and the record when not. A
--- removal blocks only with ledger.kickBlock on; a departure only inside ledger.quitCooldownDays (0 is off).
--- `path` (optional) names the caller for the diagnostics' counts.
function Departures.Blocks(name, now, guildKey, path)
	S().checks = S().checks + 1
	if type(name) ~= "string" or name == "" then return nil end
	local why, rec
	if GK.Config.Get("ledger.kickBlock") ~= false then
		rec = Departures.Kicked(name, now, guildKey)
		if rec then why = "kicked" end
	end
	if not why then
		rec = Departures.Cooling(name, now, guildKey)
		if rec then why = "quit" end
	end
	if why and path then
		local kind = why == "kicked" and "kick" or "quit"
		S().blocked[kind] = S().blocked[kind] + 1
		S().byPath[path] = (S().byPath[path] or 0) + 1
	end
	return why, rec
end

--- The mark a queue row carries: "[KICKED]", "[LEFT]", or "".
function Departures.Mark(name, now, guildKey)
	local why = Departures.Blocks(name, now, guildKey)
	if why == "kicked" then return L["DEPART_MARK_KICKED"] end
	if why == "quit" then return L["DEPART_MARK_LEFT"] end
	return ""
end

--- Every blocked removal, newest first.
function Departures.KickedList(now, guildKey)
	now = now or GK.Now()
	local out = {}
	local index = Departures.ExceptionIndex()
	for _, rec in pairs(Departures.Kicks(guildKey) or {}) do
		if type(rec) == "table" and rec.name and Departures.Kicked(rec.name, now, guildKey, index) == rec then
			out[#out + 1] = rec
		end
	end
	table.sort(out, function(a, b)
		if (a.at or 0) ~= (b.at or 0) then return (a.at or 0) > (b.at or 0) end
		return a.key < b.key
	end)
	return out
end

--- Every departure still cooling down, the most recent first.
function Departures.QuitList(now, guildKey)
	now = now or GK.Now()
	local out = {}
	for _, rec in pairs(Departures.Quits(guildKey) or {}) do
		if type(rec) == "table" and rec.name and Departures.Cooling(rec.name, now, guildKey) == rec then
			out[#out + 1] = rec
		end
	end
	table.sort(out, function(a, b)
		if a.at ~= b.at then return a.at > b.at end
		return a.key < b.key
	end)
	return out
end

--- Every kick record in any state, by key, for the sync and the setups.
function Departures.All(guildKey)
	local out = {}
	for _, rec in pairs(Departures.Kicks(guildKey) or {}) do
		if type(rec) == "table" and type(rec.key) == "string" then out[#out + 1] = rec end
	end
	table.sort(out, function(a, b) return a.key < b.key end)
	return out
end

--- `{ [key] = "updatedAt:updatedBy" }` of every kick record, tombstones included.
function Departures.Versions(guildKey)
	local out = {}
	for _, rec in ipairs(Departures.All(guildKey)) do out[rec.key] = Departures.Version(rec) end
	return out
end

--- How many kick records there are, one hash of their versions (as Exceptions.Digest, so the sync's memory store
--- computes the same one), and how many block now.
---
--- `hashOnly` (the sync's hello, which reads the count and the hash and nothing else; 0.15.9) leaves out the third
--- answer, and with it the keying of every name on the kick-exceptions list that the third answer needs.
function Departures.Digest(guildKey, hashOnly)
	local parts, live, now = {}, 0, GK.Now()
	local index = not hashOnly and Departures.ExceptionIndex() or nil
	for _, rec in ipairs(Departures.All(guildKey)) do
		parts[#parts + 1] = rec.key .. "=" .. Departures.Version(rec) .. (rec.removed and "x" or "") .. ":0"
		if index and not rec.removed and Departures.Kicked(rec.name, now, guildKey, index) then live = live + 1 end
	end
	return #parts, GK.Share.Checksum(table.concat(parts, ";")), live
end

-- ---------------------------------------------------------------------------
-- Setups (Core/Share.lua)
-- ---------------------------------------------------------------------------

--- The kick records as a setup carries them: name, when, who, version, cleared. Tombstones included, so an unblock
--- reaches a helper too.
function Departures.ShareSection(guildKey)
	local out = {}
	for _, rec in ipairs(Departures.All(guildKey)) do out[#out + 1] = Departures.Wire(rec) end
	return out
end

--- Takes a setup's kick records in; the newer version of each wins. Returns how many changed and how many block now.
function Departures.TakeShare(section, guildKey)
	local started = GK.ClockMs and GK.ClockMs() or 0
	local changed = 0
	Departures.Batch(function()
		for _, wire in ipairs(type(section) == "table" and section or {}) do
			if Departures.Merge(wire, guildKey, "share") == "taken" then changed = changed + 1 end
		end
	end)
	if GK.Diagnostics and GK.Diagnostics.Note and GK.ClockMs then
		GK.Diagnostics.Note("departures.share", GK.ClockMs() - started)
	end
	return changed, #Departures.KickedList(nil, guildKey)
end

-- ---------------------------------------------------------------------------
-- Repair and pruning
-- ---------------------------------------------------------------------------

--- Drops what cannot be a record from one guild's two lists (a damaged saved file), and departures too old to block
--- anyone, keeping at most QUITS_MAX. A cleared kick (its tombstone) is kept for good, as the kick exceptions keep
--- every version (10 Dec 2026, crack 3 of the sync vault picture; his words, "so deleted rules and kicks stay
--- deleted"): until then it was dropped a year after the clear, and an officer away longer brought the kick back
--- with the copy they held, since nothing newer was left to beat it. A clear is about a hundred bytes, and clears are
--- rare. Returns how many damaged entries went (old departures are not a loss).
function Departures.RepairBucket(bucket, now)
	if type(bucket) ~= "table" then return 0 end
	local lost = 0
	if bucket.kicked ~= nil and type(bucket.kicked) ~= "table" then
		bucket.kicked = nil
		lost = lost + 1
	end
	if bucket.quits ~= nil and type(bucket.quits) ~= "table" then
		bucket.quits = nil
		lost = lost + 1
	end
	now = now or time()
	for key, rec in pairs(bucket.kicked or {}) do
		local valid = Departures.Validate(rec)
		if not valid or valid.key ~= key then
			bucket.kicked[key] = nil
			lost = lost + 1
		end
	end
	-- an excused removal is kept while its removal is: one with no live removal behind it can never matter again
	if bucket.kickExcused ~= nil and type(bucket.kickExcused) ~= "table" then
		bucket.kickExcused = nil
		lost = lost + 1
	end
	for key, at in pairs(bucket.kickExcused or {}) do
		local kick = bucket.kicked and bucket.kicked[key]
		if type(key) ~= "string" or not IsTime(at) then
			bucket.kickExcused[key] = nil
			lost = lost + 1
		elseif type(kick) ~= "table" or kick.removed then
			bucket.kickExcused[key] = nil
		end
	end
	local kept = {}
	for key, rec in pairs(bucket.quits or {}) do
		if type(rec) ~= "table" or not IsTime(rec.at) or Departures.Key(rec.name) ~= key then
			bucket.quits[key] = nil
			lost = lost + 1
		elseif now - rec.at > Departures.MAX_DAYS * DAY then
			bucket.quits[key] = nil
		else
			kept[#kept + 1] = rec
		end
	end
	if #kept > Departures.QUITS_MAX then
		table.sort(kept, function(a, b) return a.at > b.at end)
		for i = Departures.QUITS_MAX + 1, #kept do bucket.quits[kept[i].key] = nil end
	end
	return lost
end

-- ---------------------------------------------------------------------------
-- The last word
-- ---------------------------------------------------------------------------
-- As the watch list's (Data/WatchList.lua Guard), but quiet and for removals only: an invite or an accepted
-- application for a removed person that reaches GK.API is refused with one plain line (no sound), saying how to
-- allow them. Whispers are never touched here: an officer may talk to anyone.

local guarded = false

local function Refused(name)
	local why, rec = Departures.Blocks(name, nil, nil, "guard")
	if why ~= "kicked" or not rec then return false end
	S().guarded = S().guarded + 1
	GK.Print(format(L["DEPART_REFUSED"], rec.name, rec.at and date("%Y-%m-%d", rec.at) or "?", rec.name))
	return true
end

function Departures.Guard()
	if guarded then return end
	guarded = true
	local API = GK.API
	local invite, respond = API.GuildInvite, API.RespondToApplicant
	if invite then
		API.GuildInvite = function(target, ...)
			if type(target) == "string" and Refused(target) then return nil end
			return invite(target, ...)
		end
	end
	if respond then
		API.RespondToApplicant = function(club, player, accept, kind, name, ...)
			if accept and type(name) == "string" and Refused(name) then return nil end
			return respond(club, player, accept, kind, name, ...)
		end
	end
end

-- ---------------------------------------------------------------------------
-- Diagnostics
-- ---------------------------------------------------------------------------

--- What /gk diag prints: the counters, and how many each list holds and blocks now.
function Departures.Status(now, guildKey)
	local kicks, cleared = 0, 0
	for _, rec in pairs(Departures.Kicks(guildKey) or {}) do
		if type(rec) == "table" then
			if rec.removed then cleared = cleared + 1 else kicks = kicks + 1 end
		end
	end
	local quits = 0
	for _ in pairs(Departures.Quits(guildKey) or {}) do quits = quits + 1 end
	return {
		stats = S(), kicks = kicks, clearedKicks = cleared, quits = quits,
		blockingKicks = #Departures.KickedList(now, guildKey), coolingQuits = #Departures.QuitList(now, guildKey),
		kickBlock = GK.Config.Get("ledger.kickBlock") ~= false,
		kickDays = tonumber(GK.Config.Get("ledger.kickBlockDays")) or 0,
		quitDays = tonumber(GK.Config.Get("ledger.quitCooldownDays")) or 0,
	}
end

--- A fresh set of counters (a test's).
function Departures.ResetStats()
	stats = NewStats()
end

--- Notes one log read (Roster/EventLog.lua): how many entries it read.
function Departures.NoteHarvest(events)
	S().harvests = S().harvests + 1
	S().lastHarvestEvents = events or 0
	Departures.Excuse()
end

-- ---------------------------------------------------------------------------
-- Lifecycle
-- ---------------------------------------------------------------------------

--- The saved data is read: each guild's lists were repaired by Schema.Load (Schema.RepairDepartures); the last word
--- goes in front of the client's invite calls.
local function OnExceptions()
	Departures.Excuse()
end

function Departures:OnInit()
	Departures.Guard()
end

--- In the world: the file's and a setup's exceptions are read by now, so what they cover is remembered once; and an
--- exception added in game (or synced in) covers the removals it names from then on (Departures.Excuse).
function Departures:OnEnable()
	if GK.Bus then
		GK.Bus.Unsubscribe("exceptions", OnExceptions)
		GK.Bus.Subscribe("exceptions", OnExceptions)
	end
	Departures.Excuse()
end

function Departures:OnDisable()
	if GK.Bus then GK.Bus.Unsubscribe("exceptions", OnExceptions) end
end
