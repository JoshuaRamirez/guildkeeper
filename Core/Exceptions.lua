select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Core/Exceptions.lua" -- stamp
-- Exceptions.lua
-- Layer: infrastructure. The timed kick exceptions kept in game (3.1.0-build.6).
--
-- The guild lead, 2026-11-30: "i want to be able to add people to the exception list for a certain amount of time
-- if they ask and such." Until now the only list was GuildKeeper_GM/Data/KickExceptions.lua, written by hand and
-- read at load. This is the in-game list beside it: per guild (GuildKeeperDB.guilds[<guild>].kickExceptions, made on
-- first use, as kickMarks is), each record for a set time or for good, shared with guildmates by
-- Core/ExceptionSync.lua. Design: docs/design/2026-11-30-guildkeeper-dual-bars-timed-exceptions-p2p.md, section 3.
--
-- A RECORD IS A VERSION, not a fact: `updatedAt` and `updatedBy` say which of two copies wins (the later, then the
-- greater name), and a removal is a newer version with `removed = true` (a tombstone), so a removal travels between
-- players exactly as an add does and an old copy can never bring the person back. Expiry is read, never written:
-- a record past `expiresAt` simply stops matching (Exceptions.IsLive), so nothing has to run for it to end.
--
-- Policy.KickExceptions merges these live records with the file and a helper's setup, and every reader
-- (Policy, Demote, Roster, RosterSetup, the Roster bar) goes through it.

local _, GK = ...
local L = GK.L

-- No phase of its own: a core-only install never touches the table. Core/ExceptionSync.lua (the roster's) purges it
-- once a session.
local Exceptions = GK.NewModule("Exceptions")

local DAY = 86400
Exceptions.DAY = DAY
Exceptions.PERMANENT = 0
--- The durations the Exceptions tab offers, in days; 0 is Permanent.
Exceptions.PRESETS = { 7, 14, 30, 60, 90, 0 }
Exceptions.MAX_DAYS = 3650
-- (10 Dec 2026, crack 2 of the sync vault picture; his words, "yes: kick exceptions dated over a day ahead are refused,
-- as removals are".) A version from a peer more than this ahead of our clock is refused: one stamped by a computer whose
-- clock is wrong would otherwise beat every later edit until that date (Data/Departures.lua FUTURE_SLACK, the same).
Exceptions.FUTURE_SLACK = DAY
Exceptions.REASON_MAX = 80
Exceptions.NAME_MAX = 49 -- two parts of 12 two-byte letters and a space (Core/Text.lua WORST_BYTES)

-- ---------------------------------------------------------------------------
-- Shape
-- ---------------------------------------------------------------------------

local function Trim(text)
	if type(text) ~= "string" then return "" end
	return (text:gsub("^%s+", ""):gsub("%s+$", ""))
end

--- Text safe to keep and to send: no control characters, no "|" (the chat escape), at most `max` bytes.
local function Clean(text, max)
	text = Trim(text):gsub("[%c|]", " "):gsub("%s+", " ")
	if #text > max then text = text:sub(1, max) end
	return Trim(text)
end
Exceptions.Clean = Clean

local function Key(name)
	return GK.Policy and GK.Policy.ExceptionKey and GK.Policy.ExceptionKey(name)
		or (type(name) == "string" and Trim(name):gsub("%-[^%-]*$", ""):lower() or nil)
end

local function IsTime(v)
	return type(v) == "number" and v == v and v >= 0 and v < 4102444800 and v % 1 == 0
end

--- A record as kept, from any table (a saved one, a network one): the fields checked and cleaned, or nil when it
--- cannot be one. Accepts both the kept names and the wire's short ones (k, n, a, e, r, b, u, w, x).
function Exceptions.Validate(t)
	if type(t) ~= "table" then return nil end
	local name = Clean(t.name or t.n, Exceptions.NAME_MAX)
	local key = Key(name)
	if not key or key == "" then return nil end
	local given = t.key or t.k
	if given ~= nil and given ~= key then return nil end
	local addedAt, expiresAt = t.addedAt or t.a, t.expiresAt or t.e or 0
	local updatedAt = t.updatedAt or t.u
	if not (IsTime(addedAt) and IsTime(expiresAt) and IsTime(updatedAt)) then return nil end
	local addedBy = Clean(t.addedBy or t.b, Exceptions.NAME_MAX)
	local updatedBy = Clean(t.updatedBy or t.w or addedBy, Exceptions.NAME_MAX)
	if addedBy == "" or updatedBy == "" then return nil end
	local removed = t.removed or t.x
	if removed ~= nil and type(removed) ~= "boolean" then return nil end
	local reason = t.reason or t.r
	reason = reason ~= nil and Clean(reason, Exceptions.REASON_MAX) or ""
	return {
		key = key, name = name, addedAt = addedAt, expiresAt = expiresAt,
		reason = reason ~= "" and reason or nil, addedBy = addedBy,
		updatedAt = updatedAt, updatedBy = updatedBy, removed = removed == true or nil,
	}
end

--- The record in its wire form: short keys, the reason only when `withReason`. A reason left out is flagged (`q`), so
--- a trusted peer knows to ask the sender for it (Core/ExceptionSync.lua).
function Exceptions.Wire(rec, withReason)
	return {
		k = rec.key, n = rec.name, a = rec.addedAt, e = rec.expiresAt, b = rec.addedBy,
		u = rec.updatedAt, w = rec.updatedBy, x = rec.removed and true or nil,
		r = withReason and rec.reason or nil,
		q = (not withReason and rec.reason and not rec.removed) and true or nil,
	}
end

--- One record's version as text, "updatedAt:updatedBy", for summaries and the hash.
function Exceptions.Version(rec)
	return format("%d:%s", rec.updatedAt or 0, rec.updatedBy or "")
end

--- Whether a version is dated more than FUTURE_SLACK ahead of `now` (this computer's realm clock when nil).
function Exceptions.Future(rec, now)
	return type(rec) == "table" and type(rec.updatedAt) == "number"
		and rec.updatedAt > (now or GK.Now()) + Exceptions.FUTURE_SLACK
end

--- True when `a` is a later version than `b`: later updatedAt, then the greater updatedBy, then (the same writer
--- in the same second) a removal over an add, then the later end. Total and the same on every peer.
function Exceptions.Newer(a, b)
	if not b then return a ~= nil end
	if not a then return false end
	if a.updatedAt ~= b.updatedAt then return a.updatedAt > b.updatedAt end
	if a.updatedBy ~= b.updatedBy then return a.updatedBy > b.updatedBy end
	if (a.removed == true) ~= (b.removed == true) then return a.removed == true end
	return (a.expiresAt or 0) > (b.expiresAt or 0)
end

-- ---------------------------------------------------------------------------
-- The store
-- ---------------------------------------------------------------------------

--- This guild's records, `{ [key] = record }`, or nil outside a guild (or before the saved data is read). Only a
--- write (`create`) makes the table: reading never adds anything to the saved data.
function Exceptions.Store(guildKey, create)
	local ledger = GK.Ledger
	local bucket = ledger and ledger.Bucket and ledger.Bucket(guildKey or ledger.GuildKey())
	if not bucket then return nil end
	if type(bucket.kickExceptions) ~= "table" then
		if not create then return nil end
		bucket.kickExceptions = {}
	end
	return bucket.kickExceptions
end

--- Whether a record protects its person at `now`: not removed, and permanent or not yet at its end.
function Exceptions.IsLive(rec, now)
	if type(rec) ~= "table" or rec.removed then return false end
	local ends = rec.expiresAt or 0
	return ends == 0 or (now or GK.Now()) < ends
end

--- The record for a name in any state (live, expired or removed), or nil.
function Exceptions.Get(name, guildKey)
	local key = Key(name)
	local store = key and Exceptions.Store(guildKey)
	local rec = store and store[key]
	return type(rec) == "table" and rec or nil
end

--- The live record for a name at `now`, or nil.
function Exceptions.Find(name, now, guildKey)
	local rec = Exceptions.Get(name, guildKey)
	return Exceptions.IsLive(rec, now) and rec or nil
end

--- Every live record at `now`, soonest ending first and the permanent ones last, then by name.
function Exceptions.Active(now, guildKey)
	now = now or GK.Now()
	local out = {}
	for _, rec in pairs(Exceptions.Store(guildKey) or {}) do
		if Exceptions.IsLive(rec, now) then out[#out + 1] = rec end
	end
	table.sort(out, function(a, b)
		local ea, eb = a.expiresAt == 0 and math.huge or a.expiresAt, b.expiresAt == 0 and math.huge or b.expiresAt
		if ea ~= eb then return ea < eb end
		return a.key < b.key
	end)
	return out
end

--- Every record in any state, by key, for the sync.
function Exceptions.All(guildKey)
	local out = {}
	for _, rec in pairs(Exceptions.Store(guildKey) or {}) do
		if type(rec) == "table" then out[#out + 1] = rec end
	end
	table.sort(out, function(a, b) return a.key < b.key end)
	return out
end

--- `{ [key] = "updatedAt:updatedBy" }` of every record, tombstones included.
function Exceptions.Versions(guildKey)
	local out = {}
	for _, rec in ipairs(Exceptions.All(guildKey)) do out[rec.key] = Exceptions.Version(rec) end
	return out
end

--- How many records there are and one hash of all their versions, so two peers can tell in one message whether
--- they agree. The hash is Adler-32 (Core/Share.lua) of the sorted versions; reasons are not in it, because a
--- helper never holds them and must still agree.
function Exceptions.Digest(guildKey)
	local parts, live, now = {}, 0, GK.Now()
	for _, rec in ipairs(Exceptions.All(guildKey)) do
		parts[#parts + 1] = rec.key .. "=" .. Exceptions.Version(rec) .. (rec.removed and "x" or "")
			.. ":" .. tostring(rec.expiresAt or 0)
		if Exceptions.IsLive(rec, now) then live = live + 1 end
	end
	return #parts, GK.Share.Checksum(table.concat(parts, ";")), live
end

local function Notify(rec, source)
	if GK.Policy and GK.Policy.InvalidateExceptions then GK.Policy.InvalidateExceptions() end
	if GK.Roster and GK.Roster.InvalidateReadyCounts then GK.Roster.InvalidateReadyCounts() end
	if GK.Bus then
		GK.Bus.Publish("exceptions", rec, source)
		GK.Bus.Changed()
	end
end

--- Takes in a record from elsewhere (a peer, a test). Last writer wins: "taken" when it was newer and is kept now,
--- "older" when what is kept already wins, "same" when it is the same version (a reason it brings is kept if the
--- copy here had none), "future" when it is dated over a day ahead, "malformed" when it is not a record, "noguild"
--- outside a guild.
function Exceptions.Merge(incoming, guildKey, source)
	local rec = Exceptions.Validate(incoming)
	if not rec then return "malformed" end
	if Exceptions.Future(rec) then return "future" end
	local store = Exceptions.Store(guildKey, true)
	if not store then return "noguild" end
	local mine = store[rec.key]
	if type(mine) == "table" and not Exceptions.Newer(rec, mine) then
		if not Exceptions.Newer(mine, rec) and rec.reason and not mine.reason then
			mine.reason = rec.reason
			return "same"
		end
		return Exceptions.Newer(mine, rec) and "older" or "same"
	end
	-- a reason does not travel to everyone: keep the one here when the newer copy came without it and is the same
	-- add extended (same addedAt), so an officer's note is not lost because a helper relayed the record
	if not rec.reason and type(mine) == "table" and mine.reason and mine.addedAt == rec.addedAt and not rec.removed then
		rec.reason = mine.reason
	end
	store[rec.key] = rec
	Notify(rec, source or "net")
	return "taken"
end

--- Whether a change made here reaches the guildmates' GuildKeepers: false when the sync runs and this character's
--- rank is below the trust rank (its changes are kept here only); true otherwise (or nil when there is no sync).
function Exceptions.Shared()
	local sync = GK.ExceptionSync
	if not (sync and sync.Live and sync.Live()) then return nil end
	return sync.IAmTrusted()
end

--- The line added to "added"/"removed" when the change stays on this GuildKeeper, or nil.
function Exceptions.LocalOnlyNote()
	if Exceptions.Shared() == false then return L["EXEMPT_LOCAL_ONLY"] end
	return nil
end

--- Whether this character may add, extend or remove an exception, or change a kick exception rule.
---
--- F9 (the sync wiring diagram, 9 Dec 2026): one permission for editing and for sharing. Editing needed the right to
--- remove members, while guildmates take a change only from a rank at or above the trusted ranks (roster.trustRank):
--- an editor outside them changed rules and exceptions that never left the computer. Now editing takes both: the
--- right to remove members and a trusted rank, so every change made here is one the guildmates take. While this
--- character's rank is not known yet (the roster not read), the right alone decides, as before.
function Exceptions.CanEdit()
	if GK.API.CanGuildRemove() ~= true then return false end
	local Net = GK.Net
	local me = Net and Net.Member and Net.Member(GK.Share and GK.Share.Me and GK.Share.Me() or GK.API.UnitName("player"))
	local rank = me and tonumber(me.rankIndex)
	if rank == nil then return true end
	return rank <= (tonumber(GK.Config.Get("roster.trustRank")) or 1)
end

local function Me()
	return GK.Share and GK.Share.Me and GK.Share.Me() or GK.API.UnitName("player") or "?"
end

--- Adds a member for `days` days (0 = permanent) from `now`, or replaces the time of one already there (Extend).
--- `opts.expiresAt` (a Unix time after now and within MAX_DAYS) gives the end itself instead of `days`: a request
--- not to be kicked ends a week after the return it states (Roster/LeaveRequests.lua), not at a whole day from now.
--- Returns true, "added" | "updated", the record; or false and the reason in words.
function Exceptions.Put(name, days, reason, opts)
	opts = opts or {}
	if not opts.force and not Exceptions.CanEdit() then return false, L["EXEMPT_NO_RIGHTS"] end
	name = Clean(name, Exceptions.NAME_MAX)
	local key = Key(name)
	if not key or key == "" then return false, L["EXEMPT_NEEDS_NAME"] end
	local now = opts.now or GK.Now()
	local ends = opts.expiresAt
	if ends ~= nil then
		if not IsTime(ends) or ends <= now or ends > now + Exceptions.MAX_DAYS * DAY then
			return false, format(L["EXEMPT_BAD_DAYS"], Exceptions.MAX_DAYS)
		end
		days = nil
	else
		days = tonumber(days)
		if not days or days < 0 or days > Exceptions.MAX_DAYS or days % 1 ~= 0 then
			return false, format(L["EXEMPT_BAD_DAYS"], Exceptions.MAX_DAYS)
		end
	end
	local store = Exceptions.Store(opts.guildKey, true)
	if not store then return false, L["EXEMPT_NO_GUILD"] end
	local by = opts.by or Me()
	local old = store[key]
	local live = Exceptions.IsLive(old, now)
	-- the version never goes backwards: a clock behind the last writer's still makes a newer version
	local updatedAt = now
	if type(old) == "table" and old.updatedAt and old.updatedAt >= updatedAt then updatedAt = old.updatedAt + 1 end
	reason = reason ~= nil and Clean(reason, Exceptions.REASON_MAX) or nil
	if reason == "" then reason = nil end
	-- the name as the roster spells it ("ann lee" typed is "Ann Lee"), or as it was first added
	local display = live and old.name or nil
	if not display then
		local member = GK.Census and GK.Census.Find and GK.Census.Find(name)
		display = member and member.name and (member.name:gsub("%-[^%-]*$", "")) or name
	end
	local rec = {
		key = key,
		name = display,
		addedAt = live and old.addedAt or now,
		addedBy = live and old.addedBy or by,
		expiresAt = ends or (days == 0 and 0 or now + days * DAY),
		reason = reason or (live and old.reason) or nil,
		updatedAt = updatedAt,
		updatedBy = by,
	}
	store[key] = rec
	Notify(rec, "local")
	return true, live and "updated" or "added", rec
end

--- Takes a member off: a tombstone, so the removal reaches every peer. Returns true and the record, or false and
--- the reason in words.
function Exceptions.Remove(name, opts)
	opts = opts or {}
	if not opts.force and not Exceptions.CanEdit() then return false, L["EXEMPT_NO_RIGHTS"] end
	local key = Key(name)
	if not key then return false, L["EXEMPT_NEEDS_NAME"] end
	if not (GK.Ledger and GK.Ledger.Bucket(opts.guildKey or GK.Ledger.GuildKey())) then return false, L["EXEMPT_NO_GUILD"] end
	local store = Exceptions.Store(opts.guildKey) or {}
	local now = opts.now or GK.Now()
	local old = store[key]
	if not Exceptions.IsLive(old, now) then return false, format(L["EXEMPT_NOT_LISTED"], Trim(name)) end
	local updatedAt = now
	if old.updatedAt and old.updatedAt >= updatedAt then updatedAt = old.updatedAt + 1 end
	local rec = {
		key = key, name = old.name, addedAt = old.addedAt, addedBy = old.addedBy, expiresAt = old.expiresAt,
		updatedAt = updatedAt, updatedBy = opts.by or Me(), removed = true,
	}
	store[key] = rec
	Notify(rec, "local")
	return true, rec
end

--- Drops anything in the table that is not a record (a damaged saved file). Returns how many went. (`_now` is kept
--- for the callers that pass one: nothing is dropped by age.)
function Exceptions.Purge(_now, guildKey)
	local store = Exceptions.Store(guildKey)
	if not store then return 0 end
	local gone = 0
	for key, rec in pairs(store) do
		-- Every version is kept, removals and ended records included (a record is about a hundred bytes). Dropping
		-- one lets an older copy from an officer who was away -- longer, or permanent before someone shortened it --
		-- win again when it syncs, because nothing newer is left to beat it. Only what is not a record goes.
		local dead = type(rec) ~= "table" or Exceptions.Validate(rec) == nil
		if dead then
			store[key] = nil
			gone = gone + 1
		end
	end
	return gone
end

-- ---------------------------------------------------------------------------
-- Words
-- ---------------------------------------------------------------------------

--- "13d left", "5h left", "Permanent", "Ended".
function Exceptions.LeftText(rec, now)
	if not rec then return "" end
	if (rec.expiresAt or 0) == 0 then return L["EXEMPT_PERMANENT"] end
	local left = rec.expiresAt - (now or GK.Now())
	if left <= 0 then return L["EXEMPT_ENDED"] end
	if left >= DAY then return format(L["EXEMPT_DAYS_LEFT"], math.floor(left / DAY)) end
	return format(L["EXEMPT_HOURS_LEFT"], math.max(1, math.ceil(left / 3600)))
end

--- The day an exception ends, "2026-12-23", or "Permanent" (2026-12-08: the Kicker sees until when, not only how
--- long is left).
function Exceptions.EndDate(rec)
	if not rec or (rec.expiresAt or 0) == 0 then return L["EXEMPT_PERMANENT"] end
	return date("%Y-%m-%d", rec.expiresAt)
end

--- "until 2026-12-23, 13d left", or "Permanent", for a line in chat or a tooltip.
function Exceptions.UntilText(rec, now)
	if not rec or (rec.expiresAt or 0) == 0 then return L["EXEMPT_PERMANENT"] end
	return format(L["EXEMPT_UNTIL_DATE"], Exceptions.EndDate(rec), Exceptions.LeftText(rec, now))
end

--- A duration as typed: "30", "30d", "perm", "permanent", "0". Returns days (0 = permanent), or nil.
function Exceptions.ParseDays(text)
	text = Trim(type(text) == "number" and tostring(text) or text):lower()
	if text == "perm" or text == "permanent" or text == "p" or text == L["EXEMPT_PERMANENT"]:lower() then return 0 end
	local n = tonumber(text:match("^(%d+)d?$") or "")
	if not n or n > Exceptions.MAX_DAYS then return nil end
	return n
end

