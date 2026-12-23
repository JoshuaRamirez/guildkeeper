select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Pipeline/Claims.lua" -- stamp
-- Claims.lua
-- Layer: pipeline. Recruiters tell each other who they have whispered, so nobody is pitched twice (2026-12-06,
-- task:guildkeeper-suite:step-10).
--
-- The guild lead, 2026-12-06: "when someone whispers can it network to the other people online that it happened so
-- we don't double whisper during recruiting", then "how is that double whisper working? i think the watch feature is
-- duplicating it". WHY IT HAPPENED: the scan bands (gk.scan) and Chat Watch (gk.chatwatch) are pushed to every
-- recruiter, so every recruiter's /who and every recruiter's Chat Watch find the same people, and each copy's ledger
-- (Data/Ledger.lua) knew only its own whispers. A "LFG guild" line in a public channel reached every recruiter at
-- the same moment and was queued by every one of them.
--
-- TWO CLAIMS, over the guild's addon channel (GK.Net kind "R", sent URGENT, ahead of any sync traffic, as the
-- Welcomer's greeting claim is):
--   HOLD     a cold lead (a /who hit, a Chat Watch line) just entered my queue: "I am about to pitch them". Every other
--            copy drops them from its queue and will not queue them for Claims.HOLD_SECONDS. Two copies holding the
--            same person settle it as greeting claims do: the lower name keeps them, and the winner says so again, so a
--            hold lost on the way still settles on the next one.
--   CONTACT  I whispered or invited them: sent the moment before the whisper leaves. Every other copy treats them as
--            contacted for the recontact window (ledger.recontactDays), by guid, Name-Realm and bare name, as the
--            ledger does. A contact beats a hold.
-- Helpers count and so do officers: anyone in the guild may claim (the claims carry who, never what was said).
--
-- LATECOMERS. Somebody logging in mid-evening missed the live claims, so the contacts also go through the courier
-- (Core/SyncCatalog.lua) as the topic "gk.contacts": each recruiter's own recent contacts, who, when and by whom,
-- never the message, each record owned by the recruiter who made it (nobody can write a contact in somebody else's
-- name). A relay is believed by the courier's rank rule; a record only a lower rank could pass on waits for its
-- writer to vouch for it.
--
-- COORDINATION, 2026-12-09. His words: "yes: share holds with late joiners, hold finder and manual entries, and split
-- /who scans among online recruiters" (task:guildkeeper-recruiter-coordination).
--   HOLDS FOR LATECOMERS. The live holds go through the courier too, as the topic "gk.holds": each recruiter's own
--            unexpired holds, who and until when (realm time), owned by the recruiter who holds them, under the same
--            rules as the contacts. A hold learned late runs out when the original does; a removed one is forgotten.
--   FINDER AND HAND-TYPED ENTRIES are held when they enter the queue (Claims.HELD), as /who and Chat Watch finds
--            are. They are not dropped by somebody else's claim (Claims.COLD still says which rows are); the press
--            refuses them instead, so the same applicant in three officers' queues is contacted once. A typed invite
--            (forceInvite) is left alone.
--   THE /WHO SPLIT. A recruiter pressing /who says so on the addon channel (kind "R", k = "s") at most once a
--            minute; whoever has said so within Claims.SCAN_TTL is scanning. Each unit of the sweep (a class, or a
--            class and a hand-set band) goes to one of the recruiters scanning by rendezvous hashing: everyone
--            computes the same owner from the unit and the names alone, a recruiter joining or leaving moves only
--            its own share, and a beat lost on the way can only make two recruiters scan the same unit for a while,
--            never leave one that nobody scans while its owner is scanning. A recruiter gone or stopped has its units
--            taken over within Claims.SCAN_TTL. Alone, a recruiter scans everything. A newcomer's first beat is
--            answered at once by the others, so it learns the split within seconds.
--
-- WHAT IT CANNOT DO. Two recruiters pressing on the same person within the same half second, with every claim between
-- them lost, both whisper: nothing on the addon channel arrives faster than it arrives. The hold is what makes that
-- window small: the claims cross while the lead sits in the queue, before anyone presses.

local _, GK = ...

local Claims = GK.NewModule("Claims", "recruiting")

Claims.KIND = "R"
Claims.HOLD_SECONDS = 15 * 60    -- a lead someone else is about to pitch stays theirs this long
Claims.BATCH = 25                -- at most this many people per claim message
Claims.PAGE_BYTES = 160          -- and at most this many encoded bytes: one chunk on the wire (Net.CHUNK), so one lost
                                 -- frame loses one small claim, not a 25-person one (a five-chunk message dies whole
                                 -- when any one of its frames is lost: measured in Tests/contacts.lua at 33% loss)
Claims.REASSERT_GAP = 5          -- seconds before saying the same claim again to settle a tie
Claims.REPEAT = 2                -- seconds after which every claim is said once more: one lost message settles nothing
Claims.TOPIC = "gk.contacts"
Claims.WINDOW_DAYS = 30          -- the recontact window a contact carries no `w` for (ledger.recontactDays' default)
Claims.WINDOW_MAX = 3650         -- the longest window a contact's `w` may name (ledger.recontactDays' rule)

-- EXPIRY (2026-12-09, the guild lead: "expire shared recruiting contacts past the 30-day window and report how much
-- the file shrinks"). A contact blocks re-contact for its window and then does nothing but cost load time and sync
-- work (his file: 30,985 of them, about 13 of its 18.4 MB counting the courier's copy). Each contact carries its
-- writer's window as `w` (days) when that is not the default 30, so every copy ends it on the same day; one without
-- `w` ends after this copy's own window (ledger.recontactDays: the guild's, when the guild lead pushes it). The
-- courier then drops it with no tombstone, in slices and never in combat or PvP (Core/Courier.lua, EXPIRY), refuses
-- it from a guildmate, and the board here forgets it (b.Forget).

--- A contact's window in seconds: its own `w` (days) when it carries a sane one, else `fallback` seconds.
function Claims.WindowOf(v, fallback)
	local w = type(v) == "table" and v.w or nil
	if type(w) == "number" and w >= 1 and w <= Claims.WINDOW_MAX and w == math.floor(w) then return w * 86400 end
	return fallback
end

--- Whether a contact `v` ({ t = when, w = days or nil }) is past its window at `now`, with `fallback` seconds for
--- one that names none. A value that is not a contact is not this rule's to end.
function Claims.Expired(v, now, fallback)
	if type(v) ~= "table" or type(v.t) ~= "number" or type(now) ~= "number" then return false end
	return now - v.t >= Claims.WindowOf(v, fallback)
end
--- The sources whose leads are held and dropped: the cold ones. A reply, an applicant and a welcome are answers to
--- this recruiter, never a pitch somebody else could make.
Claims.COLD = { who = true, chat = true }
--- The sources held when they enter the queue (2026-12-09): the cold ones, and the guild-finder applicants and names
--- typed in by hand that several recruiters may have at once. A typed invite (forceInvite) never is.
Claims.HELD = { who = true, chat = true, guildfinder = true, manual = true }
Claims.HOLD_TOPIC = "gk.holds"
Claims.HOLD_HORIZON = 60 * 60    -- a removed hold is remembered this long by the courier (holds last 15 minutes)
Claims.SCAN_BEAT = 60            -- a recruiter pressing /who says so at most this often
Claims.SCAN_TTL = 150            -- and is counted as scanning this long after (a lost beat is forgiven)
Claims.SCAN_ANSWER_GAP = 5       -- a newcomer's beat is answered at once, but not more often than this

-- ---------------------------------------------------------------------------
-- Who a person is
-- ---------------------------------------------------------------------------

local function Lower(s) return type(s) == "string" and s ~= "" and s:lower() or nil end

--- A person's name and realm from either a bare name and a realm or a "Name-Realm".
local function Split(name, realm)
	if type(name) ~= "string" or name == "" then return nil, nil end
	local short, embedded = name:match("^([^-]+)-(.+)$")
	if short then return short, embedded end
	return name, (type(realm) == "string" and realm ~= "") and realm or nil
end

--- Every key a person is known by: their guid, "name-realm" and, where a bare name means them (no realm, or the
--- realm is mine, or Forever), the bare name. Lowercased, realm without spaces, as a whisper target reads.
--- `bare(realm)` says whether a bare name stands for someone on that realm.
function Claims.Keys(name, realm, guid, bare)
	local keys = {}
	if type(guid) == "string" and guid ~= "" then keys[#keys + 1] = guid end
	local short, r = Split(name, realm)
	local n = Lower(short)
	if n then
		local rk = r and r:gsub("%s", ""):lower() or nil
		if rk and rk ~= "" then keys[#keys + 1] = n .. "-" .. rk end
		if not rk or rk == "" or (bare and bare(r)) then keys[#keys + 1] = n end
	end
	return keys
end

--- The one key a record is filed under: "name-realm", else the bare name, else the guid.
local function PrimaryKey(name, realm, guid)
	local short, r = Split(name, realm)
	local n = Lower(short)
	if n then
		local rk = r and r:gsub("%s", ""):lower() or nil
		return (rk and rk ~= "") and (n .. "-" .. rk) or n
	end
	return Lower(guid) and guid or nil
end
Claims.PrimaryKey = PrimaryKey

--- One person as a claim carries them: "Name-Realm" (or "Name"), and a table only when there is a guid to carry,
--- so a page holds twice as many people in one frame.
function Claims.Entry(person)
	local short, r = Split(person.name, person.realm)
	if type(person.guid) == "string" and person.guid ~= "" then return { n = short, r = r, g = person.guid } end
	if not short then return nil end
	return r and (short .. "-" .. r) or short
end

--- A claim's entry read back: { name, realm, guid }, or nil for anything else.
function Claims.ReadEntry(e)
	if type(e) == "string" and e ~= "" and #e <= 80 then
		local name, realm = Split(e)
		return { name = name, realm = realm }
	end
	if type(e) == "table" and (type(e.n) == "string" or type(e.g) == "string") then
		return { name = type(e.n) == "string" and e.n or nil, realm = type(e.r) == "string" and e.r or nil,
			guid = type(e.g) == "string" and e.g or nil }
	end
	return nil
end

local function NameKey(name)
	return GK.Net and GK.Net.NameKey and GK.Net.NameKey(name) or Lower(name)
end

-- ---------------------------------------------------------------------------
-- A board: one recruiter's view of who is spoken for
-- ---------------------------------------------------------------------------
-- Everything about the client is passed in, so the suite can run three recruiters in one process over a simulated
-- network (Tests/contacts.lua), and the live board below is the same code with the client's functions.
--
--   o.me       this recruiter's name
--   o.send     fn(payload, kind, again) -> ok    the claim, to the guild (Claims.Priority says how soon)
--   o.clock    fn() -> seconds                   (GetTime: holds)
--   o.now      fn() -> realm epoch seconds       (GK.Now: contacts)
--   o.window   fn() -> seconds                   how long a contact counts (the recontact window)
--   o.bare     fn(realm) -> bool                 whether a bare name means someone on that realm
--   o.store    fn() -> table or nil              saved contacts: [by|key] = { n, r, g, t, by }
--   o.lost     fn(person, by, kind)              someone else has them: drop them from the queue
--   o.after    fn(delay, fn) or nil              a timer (nil: claims go out at once)

function Claims.New(o)
	local me = NameKey(o.me) or "?"
	local b = {
		me = me,
		mine = {},     -- key -> { kind = "h"|"c", until = clock (h), at = epoch (c) }
		holds = {},    -- key -> { by, until }: other recruiters' holds (this session only)
		stats = { sent = 0, heard = 0, held = 0, contacted = 0, dropped = 0, refused = 0, reasserted = 0, collided = 0,
			learned = 0 },
	}
	local out, outKeys = {}, {}
	local flushArmed = false
	local said = {}       -- primary key -> clock it was last said
	local index, indexOf = {}, nil   -- key -> saved record, rebuilt when the saved table changes

	local function Window() return tonumber(o.window()) or 0 end

	--- The saved contacts, indexed by every key of each person (rebuilt when the guild's table is a new one).
	--- When a saved contact stops blocking: its time plus its window (its own, else mine). The index keeps, per key,
	--- the contact that ends LAST (not the newest: an older one may name a longer window), so when that one has
	--- ended every other contact of the same person has too.
	local function Ends(rec)
		return (tonumber(rec.t) or 0) + (Claims.WindowOf(rec, Window()) or 0)
	end

	local function Index()
		local store = o.store and o.store() or nil
		if store ~= indexOf then
			index, indexOf = {}, store
			if store then
				local now, window = o.now(), Window()
				for rk, rec in pairs(store) do
					if type(rec) ~= "table" or type(rec.t) ~= "number" or Claims.Expired(rec, now, window) then
						store[rk] = nil   -- past the window (or unreadable): it blocks nobody any more
					else
						for _, k in ipairs(Claims.Keys(rec.n, rec.r, rec.g, o.bare)) do
							local had = index[k]
							if not had or Ends(had) < Ends(rec) then index[k] = rec end
						end
					end
				end
			end
		end
		return index
	end

	local function LiveContact(rec)
		return rec and type(rec.t) == "number" and not Claims.Expired(rec, o.now(), Window())
	end

	--- Who has this person, or nil: "contacted" (whispered or invited, within the window) or "held" (in their queue).
	function b.Blocked(name, realm, guid)
		local keys = Claims.Keys(name, realm, guid, o.bare)
		local idx = Index()
		for _, k in ipairs(keys) do
			local rec = idx[k]
			if LiveContact(rec) then return "contacted", rec.by end
		end
		local clock = o.clock()
		for _, k in ipairs(keys) do
			local h = b.holds[k]
			if h and clock < h["until"] then return "held", h.by end
		end
		return nil
	end

	local function Mine(keys)
		local clock = o.clock()
		for _, k in ipairs(keys) do
			local m = b.mine[k]
			if m and (m.kind == "c" and o.now() - m.at < Window() or m.kind == "h" and clock < m["until"]) then
				return m
			end
		end
		return nil
	end

	local function SetMine(keys, rec)
		rec.keys = keys
		for _, k in ipairs(keys) do b.mine[k] = rec end
	end

	--- Gives a claim of mine up, under every key it was made with: the other side may know the person by fewer (no
	--- guid), and a hold left under one of them was still told to latecomers as mine.
	local function Release(m)
		for _, k in ipairs(m.keys) do
			if b.mine[k] == m then b.mine[k] = nil end
		end
	end

	-- Four outgoing lines, sent in this order: contacts, claims said again, new contacts said again... (a bucket per
	-- kind, and "!" for a claim said again: it goes URGENT, ahead of the holds of a long /who page still waiting for
	-- the throttle, because the people at the top of the queue are the ones about to be pressed).
	local LINES = { "c", "c!", "h!", "h" }

	local function Flush()
		flushArmed = false
		for _, line in ipairs(LINES) do
			local list = out[line] or {}
			out[line], outKeys[line] = {}, {}
			local kind, again = line:sub(1, 1), line:sub(2) == "!"
			local t = kind == "c" and o.now() or nil
			local page, size = {}, 0
			local function Send()
				if #page == 0 then return end
				local ok = o.send({ k = kind, p = page, t = t }, kind, again)
				if ok then b.stats.sent = b.stats.sent + 1 end
				page, size = {}, 0
			end
			for _, entry in ipairs(list) do
				local bytes = GK.Share.Encode(entry)
				local cost = bytes and #bytes + 1 or 40
				if #page > 0 and (size + cost > Claims.PAGE_BYTES or #page >= Claims.BATCH) then Send() end
				page[#page + 1] = entry
				size = size + cost
			end
			Send()
		end
	end

	--- Puts a person on the next claim message. `now` sends it at once (a contact: before the whisper leaves);
	--- `again` marks a claim said again.
	local function Say(kind, person, now, again)
		local pk = PrimaryKey(person.name, person.realm, person.guid)
		local line = again and (kind .. "!") or kind
		if pk then said[pk] = o.clock() end
		out[line], outKeys[line] = out[line] or {}, outKeys[line] or {}
		if pk and not outKeys[line][pk] then
			outKeys[line][pk] = true
			out[line][#out[line] + 1] = Claims.Entry(person)
		end
		if now or not o.after then
			Flush()
		elseif not flushArmed then
			flushArmed = true
			o.after(0, Flush)
		end
	end

	--- Says a claim once more after Claims.REPEAT, if it is still mine and still that kind.
	local function Repeat(kind, person, keys)
		if not o.after then return end
		o.after(Claims.REPEAT, function()
			local m = b.mine[keys[1]]
			if m and m.kind == kind and Mine(keys) == m then Say(kind, person, false, true) end
		end)
	end

	--- Claims a cold lead that just entered the queue. False (and who) when somebody else has them.
	function b.Hold(person)
		local why, by = b.Blocked(person.name, person.realm, person.guid)
		if why then return false, why, by end
		local keys = Claims.Keys(person.name, person.realm, person.guid, o.bare)
		if #keys == 0 then return true end
		local m = Mine(keys)
		if m and m.kind == "c" then return true end
		SetMine(keys, { kind = "h", ["until"] = o.clock() + Claims.HOLD_SECONDS, u = o.now() + Claims.HOLD_SECONDS,
			p = { name = person.name, realm = person.realm, guid = person.guid } })
		b.stats.held = b.stats.held + 1
		Say("h", person)
		Repeat("h", person, keys)
		return true
	end

	--- Claims a person the moment before they are whispered or invited. False (and why, by whom) when another
	--- recruiter has them, unless `force` (an invite the player typed: theirs to make, said all the same).
	function b.Contact(person, force)
		local why, by = b.Blocked(person.name, person.realm, person.guid)
		if why and not force then
			b.stats.refused = b.stats.refused + 1
			return false, why, by
		end
		local keys = Claims.Keys(person.name, person.realm, person.guid, o.bare)
		if #keys == 0 then return true end
		SetMine(keys, { kind = "c", at = o.now() })
		b.stats.contacted = b.stats.contacted + 1
		Say("c", person, true)
		Repeat("c", person, keys)
		return true
	end

	local function Lose(person, by, kind)
		b.stats.dropped = b.stats.dropped + 1
		if o.lost then o.lost(person, by, kind) end
	end

	--- Writes another recruiter's contact in (a live claim or the courier's catch-up). `days`: the writer's own window
	--- when it is not the default (the record's `w`). Returns true when it is new.
	function b.Learn(by, person, at, days)
		by = NameKey(by)
		if not by or by == me or type(at) ~= "number" then return false end
		local now = o.now()
		if at > now then at = now end   -- a clock ahead of mine does not stretch the window
		local w = Claims.WindowOf({ w = days }, nil) and days or nil
		if Claims.Expired({ t = at, w = w }, now, Window()) then return false end
		local pk = PrimaryKey(person.name, person.realm, person.guid)
		local store = o.store and o.store() or nil
		if not pk or not store then return false end
		local rk = by .. "|" .. pk
		local old = store[rk]
		if type(old) == "table" and type(old.t) == "number" and old.t >= at then return false end
		local rec = { n = person.name, r = person.realm, g = person.guid, t = at, by = by, w = w }
		store[rk] = rec
		local idx = Index()
		for _, k in ipairs(Claims.Keys(person.name, person.realm, person.guid, o.bare)) do
			local had = idx[k]
			if not had or Ends(had) <= Ends(rec) then idx[k] = rec end
		end
		b.stats.learned = b.stats.learned + 1
		return true
	end

	--- Takes back what the courier says another recruiter's record no longer holds: a removal, or `expired` (past
	--- its window).
	function b.Forget(by, pk, expired)
		local store = o.store and o.store() or nil
		if not store or type(pk) ~= "string" then return end
		local rk = (NameKey(by) or "?") .. "|" .. pk
		local rec = store[rk]
		store[rk] = nil
		if type(rec) ~= "table" then return end
		-- (2026-12-09) an expired one leaves the index by its own keys: a whole rebuild per forgotten contact walked every
		-- saved one, and the courier now forgets them by the thousand as they expire. (The index holds the contact that
		-- ends last, Ends: any other of the same person has ended too.) A removal of a live contact rebuilds, so
		-- another live record of the same person is found again.
		if indexOf ~= store then return end
		for _, k in ipairs(Claims.Keys(rec.n, rec.r, rec.g, o.bare)) do
			if index[k] == rec then
				if not expired then
					indexOf = nil
					return
				end
				index[k] = nil
			end
		end
	end

	--- Says my claim again to settle a tie, unless it was said (or is about to be repeated) in the last few seconds:
	--- the other side then hears it anyway, and a burst of /who leads must not double the traffic behind the throttle.
	local function Reassert(kind, person)
		local pk = PrimaryKey(person.name, person.realm, person.guid)
		if not pk or (said[pk] and o.clock() - said[pk] < Claims.REASSERT_GAP) then return end
		b.stats.reasserted = b.stats.reasserted + 1
		Say(kind, person, false, true)
	end

	--- A guildmate's claim (GK.Net "R"): { k = "h"|"c", p = { { n, r, g }, ... }, t = when (contacts) }.
	function b.Receive(payload, sender)
		local by = NameKey(sender)
		if type(payload) ~= "table" or not by or by == me then return false end
		local kind = payload.k
		if kind == "s" then return b.HeardScan(by, payload) end   -- a beat: no people in it
		if type(payload.p) ~= "table" or (kind ~= "h" and kind ~= "c") then return false end
		b.stats.heard = b.stats.heard + 1
		local at = tonumber(payload.t) or o.now()
		for i = 1, math.min(#payload.p, Claims.BATCH * 4) do
			local person = Claims.ReadEntry(payload.p[i])
			if person then
				local keys = Claims.Keys(person.name, person.realm, person.guid, o.bare)
				if #keys > 0 then
					local m = Mine(keys)
					if kind == "c" then
						b.Learn(by, person, at)
						if m and m.kind == "c" then
							b.stats.collided = b.stats.collided + 1   -- both whispered: it went out before either heard
						else
							if m then Release(m) end
							Lose(person, by, "c")
						end
					else
						local contacted = b.Blocked(person.name, person.realm, person.guid) == "contacted"
						if m and m.kind == "c" then
							Reassert("c", person)            -- I already pitched them: say so again
						elseif m and by >= me then
							Reassert("h", person)            -- both hold them: the lower name keeps them
						elseif not contacted then
							if m then Release(m) end
							local hold = { by = by, ["until"] = o.clock() + Claims.HOLD_SECONDS,
								pk = PrimaryKey(person.name, person.realm, person.guid) }
							for _, k in ipairs(keys) do b.holds[k] = hold end
							Lose(person, by, "h")
						end
					end
				end
			end
		end
		return true
	end

	-- -----------------------------------------------------------------------
	-- Holds for latecomers (the courier topic gk.holds)
	-- -----------------------------------------------------------------------

	--- My own unexpired holds: { n, r, g, u = realm time it runs out } each.
	function b.OwnHolds()
		local list, done, clock = {}, {}, o.clock()
		for _, m in pairs(b.mine) do
			if m.kind == "h" and not done[m] and clock < m["until"] and m.p and type(m.u) == "number" then
				done[m] = true
				list[#list + 1] = { n = m.p.name, r = m.p.realm, g = m.p.guid, u = m.u }
			end
		end
		return list
	end

	--- Writes in another recruiter's hold learned through the courier, to run out when theirs does (`u`, realm
	--- time). Returns true when it now blocks the person here.
	function b.LearnHold(by, person, u)
		by = NameKey(by)
		if not by or by == me or type(u) ~= "number" then return false end
		local left = math.min(u - o.now(), Claims.HOLD_SECONDS)   -- a clock ahead of mine does not stretch it
		if left <= 0 then return false end
		local keys = Claims.Keys(person.name, person.realm, person.guid, o.bare)
		if #keys == 0 then return false end
		local m = Mine(keys)
		if m and (m.kind == "c" or by >= me) then return false end   -- mine: a contact, or a hold the lower name keeps
		if b.Blocked(person.name, person.realm, person.guid) == "contacted" then return false end
		local untilClock = o.clock() + left
		for _, k in ipairs(keys) do
			local h = b.holds[k]
			if h and h.by == by and h["until"] >= untilClock then return false end   -- known already
		end
		if m then Release(m) end
		local hold = { by = by, ["until"] = untilClock, pk = PrimaryKey(person.name, person.realm, person.guid) }
		for _, k in ipairs(keys) do b.holds[k] = hold end
		Lose(person, by, "h")
		return true
	end

	--- Takes back a hold the courier says its recruiter no longer has.
	function b.ForgetHold(by, pk)
		by = NameKey(by)
		if not by or type(pk) ~= "string" then return end
		for k, h in pairs(b.holds) do
			if h.by == by and h.pk == pk then b.holds[k] = nil end
		end
	end

	-- -----------------------------------------------------------------------
	-- Who is scanning: the /who split
	-- -----------------------------------------------------------------------
	local scanners = {}          -- name key -> clock last heard
	local lastBeat = -math.huge  -- when I last said I scan
	local lastScan = -math.huge  -- when I last pressed /who

	local function Beat()
		lastBeat = o.clock()
		local ok = o.send({ k = "s" }, "s", false)
		if ok then b.stats.sent = b.stats.sent + 1 end
		b.stats.beats = (b.stats.beats or 0) + 1
	end

	--- A /who press here: says so to the guild at most once a Claims.SCAN_BEAT.
	function b.Scanning()
		local clock = o.clock()
		lastScan = clock
		if clock - lastBeat >= Claims.SCAN_BEAT then Beat() end
	end

	--- Another recruiter's beat. A newcomer (not counted as scanning a moment ago) is answered at once when I scan,
	--- so it learns the split in seconds rather than a minute.
	function b.HeardScan(by, payload)
		local clock = o.clock()
		if payload.x then
			scanners[by] = nil   -- stopped
			return true
		end
		local was = scanners[by]
		scanners[by] = clock
		local fresh = not was or clock - was >= Claims.SCAN_TTL
		if fresh and clock - lastScan < Claims.SCAN_TTL and clock - lastBeat >= Claims.SCAN_ANSWER_GAP then Beat() end
		return true
	end

	--- The recruiters scanning now, sorted: everyone heard within Claims.SCAN_TTL, and me.
	function b.Scanners()
		local clock, names = o.clock(), { me }
		for name, at in pairs(scanners) do
			if name ~= me and clock - at < Claims.SCAN_TTL then names[#names + 1] = name end
		end
		table.sort(names)
		return names
	end

	--- How many other recruiters' contacts are saved here.
	function b.Count()
		local n = 0
		for _ in pairs((o.store and o.store()) or {}) do n = n + 1 end
		return n
	end

	return b
end

-- ---------------------------------------------------------------------------
-- The /who split: rendezvous hashing
-- ---------------------------------------------------------------------------

--- A number from a string, the same on every client (no bit library needed: everything stays below 2^53).
local MOD = 2147483647
local function Hash(s)
	local h = 5381
	for i = 1, #s do h = (h * 33 + s:byte(i)) % MOD end
	for _ = 1, 3 do h = (h * 48271) % MOD end   -- a few rounds of a Lehmer step, so close strings land far apart
	return h
end
Claims.Hash = Hash

--- Who scans a unit: the recruiter whose weight for it is highest (ties to the lower name). Everyone computes it
--- from the unit and the names alone.
function Claims.Owner(unit, names)
	local best, bestW
	for _, name in ipairs(names) do
		local w = Hash(unit .. "|" .. name)
		if not best or w > bestW or (w == bestW and name < best) then best, bestW = name, w end
	end
	return best
end

--- The units `me` scans, as a set, out of `units` among the recruiters `names` (me among them).
function Claims.MyUnits(units, names, me)
	local out = {}
	local alone = #names <= 1
	for _, u in ipairs(units) do
		if alone or Claims.Owner(u, names) == me then out[u] = true end
	end
	return out
end

--- The unit of the sweep a group belongs to: its class while the partition is adaptive (its ranges split and merge
--- as the sweep goes, the class never changes), its class and band when the bands are set by hand.
function Claims.Unit(group, adaptive)
	if adaptive then return group.classToken or group.key end
	return group.key
end

-- ---------------------------------------------------------------------------
-- The courier topic gk.holds: each recruiter's own live holds, for whoever logs in later
-- ---------------------------------------------------------------------------

function Claims.HoldTopicSpec(board)
	return {
		id = Claims.HOLD_TOPIC, addon = "GuildKeeper", title = "SYNC_T_HOLDS", trust = "open",
		horizon = Claims.HOLD_HORIZON,
		available = function() return board() ~= nil end,
		owner = function(key) return key:match("^([^|]+)|") end,
		snapshot = function()
			local out, b = {}, board()
			if not b then return out end
			for _, h in ipairs(b.OwnHolds()) do
				local pk = PrimaryKey(h.n, h.r, h.g)
				if pk then out[b.me .. "|" .. pk] = { n = h.n, r = h.r, g = h.g, u = h.u } end
			end
			return out
		end,
		since = function(_, v) return type(v) == "table" and tonumber(v.u) or nil end,
		apply = function(key, v)
			local by, pk = key:match("^([^|]+)|(.+)$")
			local b = board()
			if not by or not b then return false end
			if by == b.me then return true end   -- my own, come back
			if v == nil then
				b.ForgetHold(by, pk)
				return true
			end
			if type(v) ~= "table" or type(v.u) ~= "number" then return false end
			b.LearnHold(by, { name = v.n, realm = v.r, guid = v.g }, v.u)
			return true
		end,
	}
end

-- ---------------------------------------------------------------------------
-- The courier topic: each recruiter's own recent contacts, for whoever logs in later
-- ---------------------------------------------------------------------------

--- The topic over a board. `board()` is the board (nil while recruiting is off here); `own()` lists this
--- recruiter's own contacts within the window: { n, r, g, t, w } each. `window()` is this copy's recontact window in
--- seconds (Claims.GuildWindow when nil): a contact naming no window of its own ends after it.
--- The topic's records end by themselves (`expired`: Core/Courier.lua, EXPIRY), on every GuildKeeper that
--- registers it, recruiting or not.
function Claims.TopicSpec(board, own, window)
	window = window or function() return Claims.GuildWindow() end
	return {
		id = Claims.TOPIC, addon = "GuildKeeper", title = "SYNC_T_CONTACTS", trust = "open",
		available = function() return board() ~= nil end,
		owner = function(key) return key:match("^([^|]+)|") end,
		snapshot = function(give)
			local out, b = {}, board()
			if not b then return out end
			for i, c in ipairs(own(give) or {}) do
				if give and i % 100 == 0 then give(100) end
				local pk = PrimaryKey(c.n, c.r, c.g)
				if pk then out[b.me .. "|" .. pk] = { n = c.n, r = c.r, g = c.g, t = c.t, w = c.w } end
			end
			return out
		end,
		since = function(_, v) return type(v) == "table" and tonumber(v.t) or nil end,
		expired = function(v, now) return Claims.Expired(v, now, window()) end,
		apply = function(key, v, ctx)
			local by, pk = key:match("^([^|]+)|(.+)$")
			local b = board()
			if not by or not b then return false end
			if by == b.me then return true end   -- my own, come back: my ledger already has it
			if v == nil then
				b.Forget(by, pk, type(ctx) == "table" and ctx.expired == true)
				return true
			end
			if type(v) ~= "table" or type(v.t) ~= "number" then return false end
			local person = { name = v.n, realm = v.r, guid = v.g }
			if b.Learn(by, person, v.t, v.w) and b.onLearned then b.onLearned(person, by) end
			return true
		end,
	}
end

-- ---------------------------------------------------------------------------
-- The live board
-- ---------------------------------------------------------------------------

local live
local netOn = false

function Claims.Live() return live end

local function Store()
	local Ledger = GK.Ledger
	local bucket = Ledger and Ledger.Bucket and Ledger.Bucket(Ledger.GuildKey())
	if not bucket then return nil end
	bucket.peerContacts = type(bucket.peerContacts) == "table" and bucket.peerContacts or {}
	return bucket.peerContacts
end

--- This copy's recontact window in days: ledger.recontactDays (the guild's, when the guild lead pushes it).
local function WindowDays()
	local days = tonumber(GK.Config and GK.Config.Get and GK.Config.Get("ledger.recontactDays"))
	return days or Claims.WINDOW_DAYS
end

local function Window()
	return WindowDays() * 86400
end
Claims.GuildWindow = Window

local function Bare(realm)
	if GK.IsForever and GK.IsForever() then return true end
	local mine = GK.API.GetNormalizedRealmName and GK.API.GetNormalizedRealmName()
	return type(realm) == "string" and type(mine) == "string" and realm:gsub("%s", ""):lower() == mine:gsub("%s", ""):lower()
end

--- Drops a person someone else has from the queue: cold rows only (a reply or an applicant is this recruiter's to
--- answer; the press then says why it does not pitch them).
local function DropQueued(person)
	local Queue, Ledger = GK.Queue, GK.Ledger
	if not (Queue and Queue.Get and Ledger) then return end
	local dropped = false
	-- one key at a time: any of them may be nil (a claim often carries no guid), and a list would end there
	local function Drop(key)
		local row = key and Queue.Get(key)
		if row and Claims.COLD[row.source] and not row.forceInvite then
			Queue.Remove(key, true)
			dropped = true
		end
	end
	Drop(Ledger.ResolveKey(person.guid, person.name, person.realm))
	Drop(Ledger.PlayerKey(nil, person.name, person.realm))
	Drop(person.guid)
	if Bare(person.realm) then Drop(Ledger.PlayerKey(nil, person.name, nil)) end
	if dropped and GK.Controller and GK.Controller.Notify then GK.Controller.Notify() end
end

--- How far the realm's clock is ahead of this computer's (10 Dec 2026, crack 4 of the sync vault picture; his words,
--- "yes: recruiting contacts are dated by the realm's clock"). The ledger dates a contact by this computer's clock,
--- which its own recontact window is right to use; the contacts shared with guildmates are judged by the realm's, so
--- a computer whose clock was slow sent contacts already expired. Kept in the saved file and moved only when the
--- clocks drift apart by more than SKEW_STEP, so a shared contact's date does not change from one scan to the next
--- (each change would send every contact again).
Claims.SKEW_STEP = 300
local function Skew()
	local now = (GK.Now() or 0) - time()
	local db = GK.db
	local kept = db and tonumber(db.contactSkew)
	if kept and math.abs(now - kept) <= Claims.SKEW_STEP then return kept end
	if db then db.contactSkew = now end
	return now
end
Claims.Skew = Skew

--- My own contacts within the window, from the ledger (which outlives a /reload), each dated by the realm's clock:
--- its own time moved by the clocks' skew (Skew).
--- `give(units)`, when passed, gives way part-way through (the courier's snapshot, 0.15.2): the ledger can hold tens of
--- thousands of entries, and walking them all in one frame was a hitch of up to a tenth of a second on every scan.
local function Own(give)
	local Ledger = GK.Ledger
	local bucket = Ledger and Ledger.Bucket and Ledger.Bucket(Ledger.GuildKey())
	if not bucket then return {} end
	local out, now, window = {}, time(), Window()
	-- my window rides on each contact only when it is not the default: a 30-day contact's value (and so its record's
	-- hash) is the same as before 2026-12-09, so nothing already shared is sent again
	local days = WindowDays()
	local w = days ~= Claims.WINDOW_DAYS and days or nil
	local skew, seen = nil, 0
	for _, e in pairs(bucket.entries or {}) do
		seen = seen + 1
		if give and seen % 100 == 0 then give(100) end
		if type(e) == "table" and type(e.lastContact) == "number" and now - e.lastContact < window
			and (e.name or e.guid) then
			skew = skew or Skew()
			out[#out + 1] = { n = e.name, r = e.realm, g = e.guid, t = e.lastContact + skew, w = w }
		end
	end
	return out
end
Claims.Own = Own

local function Person(candidate)
	return { name = candidate.name, realm = candidate.realm, guid = candidate.guid }
end

--- Who has this person, or nil: "contacted" or "held", and the recruiter's name. Ledger.IsEligible asks this.
function Claims.Blocks(name, realm, guid)
	if not live then return nil end
	return live.Blocked(name, realm, guid)
end

--- A cold lead entered the queue (Pipeline/Queue.lua).
function Claims.Hold(candidate)
	if not live or type(candidate) ~= "table" then return true end
	return live.Hold(Person(candidate))
end

--- The moment before a whisper or invite (Pipeline/Actions.lua Process). False, why and by whom when another
--- recruiter has them.
function Claims.Contact(candidate, force)
	if not live or type(candidate) ~= "table" then return true end
	return live.Contact(Person(candidate), force)
end

--- A /who press went out (UI/Controller.lua Scan): the guild hears this recruiter is scanning.
function Claims.Scanning()
	if live then live.Scanning() end
end

--- The groups this recruiter's sweep walks: its share among the recruiters scanning, or every group when it scans
--- alone (or its share would be empty).
function Claims.MyGroups(groups)
	if not live or type(groups) ~= "table" or #groups == 0 then return groups end
	local names = live.Scanners()
	if #names <= 1 then return groups end
	local adaptive = GK.Groups and GK.Groups.IsAdaptive and GK.Groups.IsAdaptive()
	local units, seen = {}, {}
	for _, g in ipairs(groups) do
		local u = Claims.Unit(g, adaptive)
		if not seen[u] then seen[u] = true; units[#units + 1] = u end
	end
	local mine = Claims.MyUnits(units, names, live.me)
	local out = {}
	for _, g in ipairs(groups) do
		if mine[Claims.Unit(g, adaptive)] then out[#out + 1] = g end
	end
	if #out == 0 then return groups end
	return out
end

--- What /gk diag says.
function Claims.Status()
	if not live then return { on = false } end
	local s = {}
	for k, v in pairs(live.stats) do s[k] = v end
	s.on, s.coordinated, s.saved = true, netOn, live.Count()
	s.scanners = #live.Scanners()
	return s
end

--- A contact, and any claim said again, go URGENT, ahead of everything (they are what another recruiter's press is
--- racing); a new hold goes NOW, with the changes made here and still ahead of every hello and catch-up, so a /who
--- page of holds never delays a contact.
function Claims.Priority(kind, again)
	local P = GK.Net.PRIORITY
	return (kind == "c" or again) and P.URGENT or P.NOW
end

-- what the claims send, by their output pin on board C (Core/SyncBoards.lua), built once
local out
local function Out()
	if not out then
		out = GK.Board.Out(GK.Board.Get("C"), "Claims", { Net = {
			R = function(payload, channel, target, prio) return GK.Net.Send(Claims.KIND, payload, channel, target, prio) end,
		} })
	end
	return out
end

function Claims.NewLive()
	return Claims.New({
		me = GK.Share.Me(),
		send = function(payload, kind, again)
			if not netOn then return false end
			-- F8: tagged with the guild and the tag protocol (Net.Tag), checked on arrival (board C's guild and protocol gates)
			local ok, sent = pcall(Out().R, GK.Net.Tag(payload), "GUILD", nil, Claims.Priority(kind, again))
			return ok and sent ~= false
		end,
		clock = function() return GK.API.GetTime() or 0 end,
		now = GK.Now,
		window = Window,
		bare = Bare,
		store = Store,
		lost = DropQueued,
		after = GK.After,
	})
end

function Claims:OnInit()
	if GK.Sync and GK.Sync.Register then
		GK.Sync.Register(Claims.TopicSpec(Claims.Live, Own))
		GK.Sync.Register(Claims.HoldTopicSpec(Claims.Live))
	end
end

function Claims:OnEnable()
	if live then return end
	live = Claims.NewLive()
	live.onLearned = function(person) DropQueued(person) end
	if not netOn and GK.Net and GK.Net.Subscribe then
		-- connected from board C: through guild and protocol (the tag), rank (any guildmate), combat (held while busy)
		local ctx = setmetatable({ hold = function(fn) return GK.Sync.Holding(fn, "claims") end },
			{ __index = GK.Net.TagContext() })
		local subscribed = false
		GK.Board.Connect(GK.Board.Get("C"), "Claims", {
			onClaim = function(payload, sender) return live and live.Receive(payload, sender) end,
		}, ctx, function(kind, fn) subscribed = GK.Net.Subscribe(kind, fn) == true end)
		netOn = subscribed
	end
end

function Claims:OnDisable()
	if netOn and GK.Net and GK.Net.Unsubscribe then GK.Net.Unsubscribe(Claims.KIND) end
	netOn = false
	live = nil
end
