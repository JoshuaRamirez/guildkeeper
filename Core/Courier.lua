select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Core/Courier.lua" -- stamp
-- Courier.lua
-- Layer: infrastructure. The courier sync (3.2.0): every addon's shared data and pushed settings, kept the same on
-- every guildmate's GuildKeeper over Core/Net.lua, carried by whoever is online to whoever comes online later.
-- Design: docs/design/2026-12-04-wow-core-p2p-courier-sync.md. The guild lead, 2026-12-04: "make all the sync go
-- through core", "i want all the syncable stuff synced".
--
-- TOPICS. A topic is one dataset ("gk.watch", "polls.history", "deals.prices") or the settings ("settings"). The
-- addon that owns a dataset registers it (Core/SyncCatalog.lua, GuildKeeper.Sync.Register) with two functions:
-- `snapshot` (what it holds now, key -> value) and `apply` (a guildmate's change to write in). The courier keeps its
-- own copy of every record with its stamp (the replica), so it can tell a change made here from one it wrote in.
--
-- A RECORD. { v = value, h = stamp "t.c.w" (Core/Clock.lua), o = the writer's name, r = the writer's rank index when
-- it wrote, n = how many guildmates relayed it to me, d = 1 when it is a removal (a tombstone), p = true while it is
-- PENDING (relayed by someone who cannot vouch for it, below), x = the hash of the value; a = written into the addon,
-- b = stamped back at the data's own change time, u = not (yet) written in, w = waiting for its addon to be able to take it, k = the hash of the addon's own value, kept as no better than this }. The newer stamp wins.
--
-- FIVE MESSAGES (Net kinds, one capital letter each; H, S, D and W are the older syncs').
--   C  HELLO    to the guild: per topic "count:root:floor[:P]", the root hash of the topic's 32 bucket hashes
--   B  BUCKETS  whispered: my 32 bucket hashes of one topic, when its root differs from mine
--   K  KEYS     whispered: one page of one bucket: key -> version, the page's key range [lo, hi). Each page stands on
--               its own, so a topic of any size is compared in bounded pieces (no part count to cap, unlike the
--               32-part summary of the kick exceptions)
--   E  DELTA    records: whispered in a catch-up, to the guild for a change made here
--   V  VERIFY   whispered to a record's writer: "did you write this?" and the writer's yes or no
--
-- WHO IS BELIEVED. Net drops anyone outside the guild. Then, per topic, its trust:
--   open       any guildmate may write (polls, price samples)
--   trusted    only a writer at or above roster.trustRank (Guild Master and Officers by default)
--   authority  the settings: anyone may push their own, and a guildmate APPLIES only the best-ranked one above them
-- A record names its writer, and a courier could lie about it. The game vouches for the sender of every message, not
-- for what it says, so: a record the writer sends itself is believed; one relayed by a guildmate at the writer's rank
-- or above, who holds it believed, is believed; anything else is PENDING -- kept and carried, never applied -- until
-- the writer, asked with a VERIFY when online, says yes (or a vouching guildmate brings the same version).
--
-- THE GUILD MASTER'S PUSH (2026-12-06). On the guild master's own GuildKeeper every settings feature is pushed unless
-- unticked; every other rank pushes only what it ticks (c.PushState). A push relayed by an officer is still held
-- pending until the guild master is online to say yes: the game vouches only for who SENDS a message, so an
-- officer relaying "the guild master's" settings could have written them, and nothing short of a public-key signature
-- (the client has none; GuildKeeper carries none) tells the two apart. Each guildmate who takes a push acknowledges it
-- ("<feature>#ack@<me>", a record of the settings topic, c.ScanAcks), so the pusher's Sync screen says when it went out
-- and who took it.
--
-- THE GUILD MASTER'S SEAL (10 Dec 2026, crack 7 of the sync vault picture; his words, "yes: any officer may pass on
-- the guild master's settings, so members get them without meeting him online", keeping his 9 Dec rule that only the
-- guild master pushes the trusted-rank setting). The guild master's GuildKeeper makes itself a key (Core/Seal.lua,
-- RSA over SHA-256) and seals each push record it writes: the record's key, stamp, writer and whole value, signed, with
-- the public key beside it (`g` and `K` on the record). An officer relays it unchanged, as any record; a guildmate
-- believes a relayed push of the guild master's when its seal is good and its key is the one known for him. The key
-- is known for him straight from him (any record he sent himself: "direct"), or, before that, from the first
-- guildmate of a trusted rank who relayed one ("relay"). Then: an altered or unsealed record in his name is refused
-- (forged); a different key relayed later undoes what the first key let in and waits for him (key-conflict); his own
-- key heard from him replaces one learned from a relay, and undoes what that one let in when they differ, naming who
-- relayed it. An officer's own values go out under the officer's own name (a key ending "@<officer>"), never his.
--
-- THE GUILD MASTER'S OWN SETTINGS (2026-12-09, the guild lead 23:19: "only the guild master pushes the trusted-rank
-- setting"). A feature's `gmOnly(path, value)` names what in it only the guild master's push may set (roster.trustRank:
-- who lower ranks believe with trusted data such as join dates; any other rank's push could widen it). Below rank 0 a
-- push leaves those settings out (c.ScanSettings); and a push taken from anyone but the guild master has them dropped
-- here, whatever the Take box says and whatever version sent them, each drop written in the Sync log with the
-- pusher's name (reason "gm-only").
--
-- REMOVALS. A removal is a record too (a tombstone), so a guildmate who was offline learns of it. A tombstone older
-- than its topic's horizon (60 days by default) is dropped, and the topic's floor moves to its stamp: a record I do
-- not hold and that was last written before my floor is refused, because it may be the ghost of one removed and
-- forgotten. A guildmate back after longer than that purges what the others no longer hold (the rejoin).
--
-- EXPIRY (2026-12-09, the guild lead: "expire shared recruiting contacts past the 30-day window"). A topic whose
-- records end by themselves (spec.expired: the recruiters' contacts, which block re-contact only for their window)
-- loses them with no tombstone: every copy works out the same end from the value itself, so nobody needs telling. An
-- expired record leaves the replica (c.Collect, in slices; and the scan, when its addon no longer lists it), is never
-- taken from a guildmate (dropped "expired", so a copy on an older GuildKeeper cannot send it back), and nor is a
-- removal of a record not held here, which is never asked for either (StaleVersion). The topic's saved state counts
-- what went (`expired`, `expiredAt`) for the Data page.
--
-- A PUSH TOO LARGE FOR ONE RECORD (23 Dec 2026). The guild master's Welcomer setup had grown to 20,706 bytes, over
-- RECORD_MAX, and was never sent. A push over RECORD_MAX now goes as PARTS: its encoded bytes cut into slices of
-- SETUP_PART, each a record of the settings topic ("<feature>#<i>@<me>"), and a HEAD ("<feature>#set@<me>") that says
-- how many there are, the hash of each and of the whole. A feature id holds no "#", so a GuildKeeper before this one
-- reads none of these as a push (Winner there looks for "<feature>@"): it keeps and relays them unchanged, as it does
-- the acknowledgements. Of a writer's two heads (the whole push "<feature>@<me>" and the set) the newer stamp counts
-- (c.Head); a push that fits again goes back to the one record, and the set's head then says n = 0. A set is taken
-- only when every part its head names is here, believed and exact; until then what was taken before stays. The seal,
-- the acknowledgement (of the head's stamp) and the withdrawal work on these records as on any other.
--
-- ASKING MANY AT ONCE (23 Dec 2026). Confirming a pending record took one message each way, at one message a second:
-- 47 minutes for 2,820 member numbers. Now the questions to one writer wait VERIFY_WAIT seconds, those the writer
-- sends itself meanwhile are not asked, and the rest go many to a message (`l`, Courier.PackAsks), answered in one
-- ("1" or "0" for each, in order). Only a writer whose GuildKeeper reads such lists gets one: every courier message
-- says so (`vb`), and one not heard from yet is asked about a single record first, which every version answers.
--
-- CARRYING. A GuildKeeper keeps and passes on the topics of addons it does not have (Courier.CARRY_*: bounded), so an
-- officer's GuildPolls results reach a member who has GuildPolls even when the only one online in between does not.

local _, GK = ...

local Courier = {}
GK.Courier = Courier

Courier.PROTOCOL = 1
Courier.BUCKETS = 32
Courier.MAX_HOPS = 16
Courier.HORIZON = 60 * 86400
Courier.ANSWER_GAP = 20          -- seconds before answering the same peer about the same topic again
Courier.ANSWER_TURN = 300        -- realm seconds the same few answer a guildmate; then the next few take a turn, so a
                                 -- record only some guildmates hold reaches everyone on a lossy night
Courier.VERIFY_GAP = 60          -- seconds before asking a writer about the same record again
Courier.RECORD_MAX = 12000       -- bytes one record's encoded value may take (Net.MAX_CHUNKS caps a payload at ~15 KB)
Courier.SETUP_PART = 4000        -- bytes of one part of a push over RECORD_MAX: one lost message costs one part
Courier.SETUP_MAX = 60000        -- bytes a push may take in parts; past this it is not sent, and the Sync log names it
Courier.VERIFY_WAIT = 2          -- seconds questions to a writer gather before they are sent
Courier.VERIFY_DIRECT = 20       -- seconds after a writer's own message about a topic during which nothing is asked
Courier.VERIFY_LATEST = 60       -- seconds a question waits on the writer's own sending at most (a small catch-up is over
                                 -- by then; in a long one a list of questions is four times shorter than the records)
Courier.VERIFY_FEW = 10          -- so few questions wait VERIFY_DIRECT at most: a push or a poll is believed soon
Courier.VERIFY_PROBE = 10        -- seconds between looks at the questions still open to a writer
Courier.VERIFY_SINGLES = 10      -- questions per look to a GuildKeeper that reads no lists: the game's one a second
Courier.VERIFY_TRIES = 3         -- questions a writer leaves unanswered before waiting for their next hello
Courier.VERIFY_PAGE = 2000       -- bytes one list of questions keeps under
Courier.VERIFY_ITEMS = 200       -- records one list may ask about
Courier.VERIFY_WINDOW = 4        -- lists out to one writer at a time: what the writer sends meanwhile is not asked
Courier.VERIFY_OPEN = 8          -- lists out to all writers together
Courier.VERIFY_TIMEOUT = 120     -- seconds after a list left this computer before it is asked again
Courier.VERIFY_LATE = 64         -- lists given up on whose answer is still read when it comes
Courier.SETUP_GAP = 20           -- seconds per part between two versions of a push in parts: what sending it takes
Courier.CARRY_TOPICS = 24        -- topics of addons I do not have that I carry
Courier.CARRY_RECORDS = 4000     -- records per carried topic
Courier.BROADCAST_MAX = 24       -- a change of more records than this goes by hello and catch-up, not to the guild
Courier.PAGE_BUDGET = 1100       -- bytes one KEYS page or catch-up DELTA keeps under (~5 chunks): one lost chunk costs
                                 -- one small payload, not a 20-chunk one
Courier.HAND_TRIES = 2        -- times one version of a push is handed to a guildmate on an older GuildKeeper
Courier.HAND_AGAIN = 900      -- seconds before the second time: an acknowledgement has long come if they took it
Courier.HAND_GAP = 15         -- seconds between looks at whether the next guildmate's hand-over can go
Courier.RESEND_GAP = 120         -- seconds before the same version goes to the same guildmate again in a catch-up
Courier.FOLLOW_UP = 60           -- seconds after a catch-up that differed before I whisper that guildmate a hello again
Courier.FOLLOW_UPS = 4           -- follow-ups to one guildmate about one topic before waiting for the next round
Courier.SPLIT_AFTER = 2          -- a record asked for this many times by the same guildmate goes in small pages
Courier.SMALL_PAGE = 200         -- bytes a small page keeps under (one chunk)
Courier.SETTINGS_TRIES = 2      -- times a session a push whose apply raises is tried before waiting for the next session
Courier.PEER_FRESH = 1800        -- seconds a guildmate's hello counts toward choosing answerers (and they must be online)
-- one letter each on the shared GKNet1 prefix; never one another sync uses (ExceptionSync H S D, DepartureSync K J X,
-- the Welcomer's claims W, the recruiters' contact claims R): Tests/courier.lua holds them apart
Courier.KINDS = { HELLO = "C", BUCKETS = "B", KEYS = "P", DELTA = "E", VERIFY = "V" }
Courier.DROPS = { "wrong-guild", "malformed", "ttl", "future", "beyond-horizon", "origin-not-member", "untrusted-rank",
	"forged", "too-large", "private", "carry-full", "topic-off", "protocol", "expired", "gm-only", "unsealed",
	"key-unknown", "key-conflict" }

--- The text a guild master's seal signs for a settings record: its key, stamp, writer and whole value (or "x" for a
--- withdrawal). The value's encoding is the same on every computer (Share.Encode writes keys in a fixed order).
function Courier.SealText(key, rec)
	return "GKS1\n" .. tostring(key) .. "\n" .. tostring(rec.h) .. "\n" .. tostring(GK.Net.NameKey(rec.o)) .. "\n"
		.. (rec.d and "x" or (GK.Share.Encode(rec.v) or ""))
end

--- The keys of a push sent in parts: its head, and part `i`.
function Courier.SetKey(fid, writerKey) return fid .. "#set@" .. writerKey end
function Courier.PartKey(fid, i, writerKey) return fid .. "#" .. i .. "@" .. writerKey end

local Clock = GK.Clock

-- ---------------------------------------------------------------------------
-- Small helpers
-- ---------------------------------------------------------------------------

local function Hash(text) return GK.Share.Checksum(text) end

local bucketOf = setmetatable({}, { __mode = "k" })   -- key -> bucket (strings are never collected: cleared by size)
local bucketCount = 0

--- The bucket (1..BUCKETS) a key falls in: the same on every computer.
function Courier.Bucket(key)
	local b = bucketOf[key]
	if b then return b end
	-- djb2 over the bytes (exact in doubles): spreads keys that differ in one character, which Adler-32's high half,
	-- for short keys, does not
	local h = 5381
	for i = 1, #key do h = (h * 33 + key:byte(i)) % 4294967296 end
	b = h % Courier.BUCKETS + 1
	bucketCount = bucketCount + 1
	if bucketCount > 50000 then bucketOf, bucketCount = setmetatable({}, { __mode = "k" }), 0 end
	bucketOf[key] = b
	return b
end

--- A value's hash, or nil when it cannot be written as data.
function Courier.ValueHash(v)
	local bytes = GK.Share.Encode(v)
	return bytes and Hash(bytes) or nil, bytes and #bytes or 0
end

--- A deep copy of a data value (through the encoder: only data survives).
local function Copy(v)
	if type(v) ~= "table" then return v end
	local bytes = GK.Share.Encode(v)
	return bytes and GK.Share.Decode(bytes) or nil
end

--- A record's version as a summary carries it: the stamp, then after "|" an "x" for a removal and a "p" while pending
--- (after a separator: a writer's name may hold an x or a p).
function Courier.Version(rec)
	-- then after "=" the value's hash: a copy of a real stamp over another value never reads as the same record
	return rec.h .. "|" .. (rec.d and "x" or "") .. (rec.p and "p" or "") .. "=" .. (rec.x or "")
end

--- A version read back: { h, d, p, x }, or nil.
function Courier.ParseVersion(v)
	if type(v) ~= "string" then return nil end
	local h, flags, x = v:match("^([^|]+)|(%a*)=(%w*)$")
	if not h then return nil end
	return { h = h, d = flags:find("x", 1, true) and 1 or nil, p = flags:find("p", 1, true) ~= nil or nil,
		x = x ~= "" and x or nil }
end

--- Whether a topic id is one the courier keeps: letters, digits, dots, dashes, underscores; at most 40.
function Courier.ValidId(id)
	return type(id) == "string" and #id <= 40 and id:match("^[%w%._%-]+$") ~= nil
end

--- Whether record `a` should replace `b` (the newer stamp; at the same stamp, a believed copy replaces a pending one).
function Courier.Replaces(a, b)
	if not b then return true end
	local cmp = Clock.CompareText(a.h, b.h)
	if cmp ~= 0 then return cmp > 0 end
	return (b.p and not a.p) and true or false
end

--- Questions to one writer about one topic as one text: per record its key, stamp (without the writer, who is the one
--- asked; the second left out when it is the last record's) and value hash. `items` { key, h, x }; takes them in
--- order from `from` until the page is full. Returns the text, the items in it, and the index of the next one; a
--- record that cannot be written so ends the page (alone, it returns nil: it is asked by itself).
function Courier.PackAsks(items, writerKey, from)
	local out, taken, size, lastT = {}, {}, 0, nil
	local i = from or 1
	while items[i] and #taken < Courier.VERIFY_ITEMS do
		local item = items[i]
		local s = Clock.Decode(item.h)
		if not s or s.w ~= writerKey or Clock.Encode(s) ~= item.h or item.key:find("\n", 1, true)
			or not (item.x == nil or (item.x ~= "" and item.x:match("^%w+$"))) then
			break
		end
		local text = item.key .. "\n" .. (s.t == lastT and "" or string.format("%d", s.t)) .. "." .. s.c .. "\n"
			.. (item.x or "") .. "\n"
		if size > 0 and size + #text > Courier.VERIFY_PAGE then break end
		out[#out + 1], taken[#taken + 1] = text, item
		size, lastT = size + #text, s.t
		i = i + 1
	end
	if #taken == 0 then return nil, nil, i end
	return table.concat(out), taken, i
end

--- The questions of such a text back: { key, h, x } in order, or nil when it is not one (or asks about too many).
function Courier.UnpackAsks(text, writerKey)
	if type(text) ~= "string" or #text > Courier.VERIFY_PAGE * 2 then return nil end
	local items, at, lastT = {}, 1, nil
	while at <= #text do
		local _, stop, key, t, n, x = text:find("^([^\n]*)\n(%d*)%.(%d+)\n(%w*)\n", at)
		if not stop then return nil end
		if t == "" then t = lastT end
		if not t or #items >= Courier.VERIFY_ITEMS then return nil end
		lastT = t
		items[#items + 1] = { key = key, h = t .. "." .. n .. "." .. writerKey, x = x ~= "" and x or nil }
		at = stop + 1
	end
	if #items == 0 then return nil end
	return items
end

local function NewStats()
	local s = { sent = {}, heard = {}, dropped = {}, topics = {}, peers = {}, relays = 0, maxHops = 0, taken = 0,
		applied = 0, tombstones = 0, gced = 0, zombies = 0, pending = 0, verified = 0, forged = 0, settingsApplied = 0,
		settingsRank = 0, settingsBox = 0, pinsKept = 0, scans = 0, stamped = 0, bytesOut = 0, expired = 0,
		-- the confirmations: questions sent (payloads, game messages, records), records in lists, those a list confirmed,
		-- those that came another way before they were asked; and the answers given (records, payloads)
		asks = { sent = 0, frames = 0, records = 0, listed = 0, confirmed = 0, spared = 0, answered = 0, answers = 0 } }
	for _, kind in pairs(Courier.KINDS) do s.sent[kind] = 0; s.heard[kind] = 0 end
	for _, reason in ipairs(Courier.DROPS) do s.dropped[reason] = 0 end
	return s
end

-- ---------------------------------------------------------------------------
-- One player's courier
-- ---------------------------------------------------------------------------
--   o.ep         a Net endpoint (Send, Subscribe, clock, Drop) -- the live one or a simulated player's
--   o.me         my name
--   o.guildKey   fn() -> this guild's key
--   o.member     fn(name) -> { rankIndex, online } when in my guild now, else nil
--   o.trustRank  fn() -> the highest rank index trusted with "trusted" topics
--   o.now        fn() -> server seconds (GK.Now)
--   o.state      the saved table: { topics = {}, clock = {}, prefs = {}, applied = {} } (made when absent)
--   o.catalog    the registry (Core/SyncCatalog.lua): Topic(id), Topics(), Features(), Feature(id)
--   o.version    this GuildKeeper's version
--   o.note       optional fn(op, ms) -> the diagnostics' timings
--   o.after      optional fn(delay, fn) -> a timer (GK.After live, the world's virtual clock in the simulation)
--   o.breathe    optional fn(units) called between records of a long scan or digest, with the work done since the last
--                call (records, or a bucket's keys). The live one (Core/SyncCatalog.lua, Sync.Runner) yields the
--                coroutine the scan runs in once a frame's budget is spent, so no frame does more than a slice
--                (3.2.1: one scan of 30,747 contacts ran past the client's limit, "script ran too long"). Never called
--                inside a pcall. Absent: nothing gives way (the simulation, and every call outside a slice).

function Courier.New(o)
	local state = o.state
	state.topics = state.topics or {}
	state.clock = state.clock or {}
	state.prefs = state.prefs or {}
	state.applied = state.applied or {}
	local prefs = state.prefs
	prefs.data = prefs.data or {}
	prefs.push = prefs.push or {}
	prefs.take = prefs.take or {}
	prefs.pins = prefs.pins or {}
	if prefs.carry == nil then prefs.carry = true end

	local meKey = GK.Net.NameKey(o.me)
	local c = {
		ep = o.ep, me = o.me, meKey = meKey, state = state, prefs = prefs, catalog = o.catalog,
		clock = Clock.New({ now = o.now, writer = meKey, state = state.clock }),
		stats = NewStats(), lastAnswer = {}, lastVerify = {}, followUps = {}, resent = {}, peerTopics = {}, digests = {},
		pendingBy = {},   -- writer's name key -> { [topic .. "\n" .. key] = true }: asked again when they say hello
		able = {},        -- topic -> whether its addon could write records in when last asked, this session
		raised = {},      -- feature .. "#" .. push stamp -> how often its apply raised this session
		tooLarge = {},    -- feature -> the bytes of a push too large to send, as last collected
		handed = {},      -- guildmate, feature and stamp -> { n, at }: a push handed over without a comparison
		toHand = {},      -- guildmates waiting for a hand-over: a list, and [name key] = true
		sizes = {},       -- feature -> the bytes of my push as last collected (/gkeeper sync status)
		owned = {},       -- topic .. "\n" .. name -> the size already logged as too large to send (OwnDrop)
		sets = {},        -- feature .. "@" .. writer -> { h, v }: a push in parts put together, by its head's stamp
		asks = {},        -- writer's name key -> the questions to them still open (AskWriter)
		late = {},        -- lists given up on, oldest first: { who, tag, list } (an answer still counts)
		partsAt = {},     -- feature -> when its parts were last written (Courier.SETUP_GAP)
		lists = {},       -- name key -> whether their GuildKeeper reads lists of questions (nil: not heard yet)
		direct = {},      -- name key .. "\n" .. topic -> when they last sent me something about it themselves
		lost = {},        -- topic .. "\n" .. key .. "\n" .. stamp -> true: an edit that lost, logged once (NoteLoss)
	}
	local stats = c.stats
	local note = o.note or function(_, _) end
	local ms = GK.ClockMs or function() return 0 end
	local breathe = o.breathe or function(_) end
	-- 3.2.1: what a scan already knows about each record of a topic, this session only (never saved): the bytes the
	-- value encoded to and their hash, so an unchanged value is not hashed again (most of a scan's work, before)
	c.encoded = {}    -- topic -> { [key] = bytes }
	c.hashed = {}     -- topic -> { [key] = hash of those bytes }
	-- 3.2.1: while a scan of a topic gives way between frames, the keys a guildmate's records (or a collection) changed
	-- meanwhile: its snapshot is older than those, so they are left to the next scan
	c.scanning = {}   -- topic -> { [key] = true }

	-- -----------------------------------------------------------------------
	-- Preferences (the Sync screen's checkboxes)
	-- -----------------------------------------------------------------------

	--- Whether a data topic syncs here (its "Sync" box). On unless switched off.
	function c.DataOn(id) return prefs.data[id] ~= false end
	--- Whether I take a settings feature from higher ranks (its "Take" box). On unless switched off.
	function c.TakeOn(f) return prefs.take[f] ~= false end
	--- Whether one setting is pinned here (never overwritten by a push).
	function c.Pinned(f, path) return prefs.pins[f] ~= nil and prefs.pins[f][path] == true end
	--- Whether a pushed path of feature `f` (its catalog entry) is pinned: on its own name, or on any name the feature
	--- says is the same setting (`samePin`, a set: a setup renamed so 0.2.0 ignores it, whose pin was saved under the
	--- old name; Core/SyncCatalog.lua SETUP_LEAF).
	local function PinnedPath(f, path)
		if c.Pinned(f.id, path) then return true end
		local same = type(f.samePin) == "table" and f.samePin or nil
		if not (same and same[path]) then return false end
		for other in pairs(same) do
			if c.Pinned(f.id, other) then return true end
		end
		return false
	end

	local function MyRank()
		local m = o.member(o.me)
		return m and tonumber(m.rankIndex) or 99
	end
	c.MyRank = MyRank

	--- Whether I push a settings feature to lower ranks (its "Push" box). A box I ticked or unticked is my answer.
	--- Untouched, it is on for the guild master (rank 0) and off for every other rank (the guild lead, 2026-12-06:
	--- his settings go to officers without ticking each box). Nil while the roster does not know my rank yet: then
	--- nothing is pushed and nothing withdrawn.
	function c.PushState(f)
		local v = prefs.push[f]
		if v ~= nil then return v == true end
		local m = o.member(o.me)
		local rank = m and tonumber(m.rankIndex)
		if rank == nil then return nil end
		return rank == 0
	end
	function c.PushOn(f) return c.PushState(f) == true end
	--- Whether a feature's Push is on only by the guild master's default (no box touched).
	function c.PushByDefault(f) return prefs.push[f] == nil and c.PushOn(f) end

	local function Trusted(rank) return (tonumber(rank) or 99) <= (tonumber(o.trustRank()) or 1) end

	local function Count(tbl, key, n)
		tbl[key] = (tbl[key] or 0) + (n or 1)
	end

	local function TopicStats(id)
		local t = stats.topics[id]
		if not t then
			t = { out = 0, inn = 0, bytes = 0, taken = 0, tomb = 0, relays = 0, drops = 0, expired = 0 }
			stats.topics[id] = t
		end
		return t
	end

	local function Drop(reason, topic)
		Count(stats.dropped, reason)
		if topic then TopicStats(topic).drops = TopicStats(topic).drops + 1 end
		if c.ep.log then c.ep.log.Drop(reason, topic) end   -- the sync log (Core/SyncLog.lua): who, what, and why
		return false, reason
	end
	c.Drop = Drop

	--- Something of my own that is too large to send: no guildmate had a part in it, so the sync log names the thing and
	--- its size and nobody else (Drop names whoever's message was handled last). Logged once per size, counted always.
	local function OwnDrop(reason, topic, name, size)
		Count(stats.dropped, "too-large")
		TopicStats(topic).drops = TopicStats(topic).drops + 1
		local tag = topic .. "\n" .. name
		local log = c.ep.log
		if c.owned[tag] == size or not (log and log.on) then return end   -- a log switched on later still gets its line
		c.owned[tag] = size
		log.Add("dropped", nil, Courier.KINDS.DELTA, topic, reason, name, size)
	end

	-- -----------------------------------------------------------------------
	-- Topic state and digests
	-- -----------------------------------------------------------------------

	local function Spec(id) return o.catalog.Topic(id) end

	--- Whether this GuildKeeper applies a topic (has its addon and its box is on), as against only carrying it.
	local function Local(id)
		local spec = Spec(id)
		if not spec then return false end
		if spec.kind == "settings" then return true end
		if spec.available then
			local ok, on = pcall(spec.available)
			if not (ok and on) then return false end
		end
		return c.DataOn(id)
	end
	c.Local = Local

	local function CarriedCount()
		local n = 0
		for id in pairs(state.topics) do if not Spec(id) then n = n + 1 end end
		return n
	end

	--- A topic's saved state, made when absent (a carried one only while there is room and carrying is on).
	local function Topic(id, create)
		local st = state.topics[id]
		if st or not create then return st end
		if not Courier.ValidId(id) then return nil end
		if not Spec(id) and (not prefs.carry or CarriedCount() >= Courier.CARRY_TOPICS) then return nil end
		st = { rep = {}, floor = 0, lastSync = 0 }
		state.topics[id] = st
		return st
	end
	c.Topic = Topic

	local function Dirty(id, key)
		local touched = key and c.scanning[id]
		if touched then touched[key] = true end
		local d = c.digests[id]
		if not d then return end
		if key then
			d.buckets[Courier.Bucket(key)] = nil
			-- (12 Dec 2026) the key is settled into its bucket's list at the next build, which then buckets only the
			-- keys touched since, not the whole topic (Build)
			d.touched = d.touched or {}
			d.touched[key] = true
		else
			c.digests[id] = nil
		end
		d.gen = (d.gen or 0) + 1
		d.root = nil
	end
	c.Dirty = Dirty

	--- Whether a record's value is past its topic's own end (spec.expired), at `now` (o.now() when nil). A topic
	--- without an end, a carried topic (no spec here) and a removal never expire.
	local function Expired(spec, v, now)
		if not (spec and spec.expired) or v == nil then return false end
		local ok, gone = pcall(spec.expired, v, now or o.now())
		return ok and gone == true
	end
	c.Expired = Expired

	--- Whether a version a guildmate lists (Courier.Version) for a key I do not hold is not worth asking for: in a topic
	--- whose records end by themselves, a removal of a record I do not hold (Take drops it: its end was its removal
	--- here, or I never had it). A live record is always asked for: only its value says whether it has ended (it may
	--- name a longer window than mine), and Take judges that when it comes.
	local function StaleVersion(spec, v)
		if not (spec and spec.expired) then return false end
		local parsed = Courier.ParseVersion(v)
		return parsed ~= nil and parsed.d ~= nil
	end

	--- Takes an expired record out of the replica, with no tombstone, and counts it (this session, and saved for the
	--- Data page). A record its addon took is taken back out of it too (`expired` in the apply's context).
	local function Expire(id, spec, st, key, now)
		local rec = st.rep[key]
		if not rec then return end
		st.rep[key] = nil
		if st.held then st.held[key] = nil end
		if c.encoded[id] then c.encoded[id][key] = nil end
		if c.hashed[id] then c.hashed[id][key] = nil end
		Dirty(id, key)
		stats.expired = stats.expired + 1
		TopicStats(id).expired = TopicStats(id).expired + 1
		st.expired = (tonumber(st.expired) or 0) + 1
		st.expiredAt = now
		if rec.a and not rec.p and spec and spec.apply and Local(id) then
			pcall(spec.apply, key, nil, { origin = rec.o, expired = true })
		end
	end

	--- Builds a digest's missing buckets and its root. Gives way (o.breathe) after each bucket: false when a write came
	--- in meanwhile (the digest was dropped or a bucket marked), and the caller builds again.
	---
	--- (12 Dec 2026, a guildmate's "keeps spiking my cpu usage") The digest keeps each bucket's keys (`sets`) from one
	--- build to the next. A digest built before walked and bucketed every key of the topic each time, in one frame
	--- when a hello or a catch-up page asked for it: the recruiters' 31,340 shared contacts, again for every contact
	--- that came in. Now only the keys touched since (Dirty) are settled into their buckets, against the replica as
	--- it is now, and only their buckets are hashed again. The first build walks the topic once, giving way as it goes.
	local function Build(id, d)
		local st = Topic(id)
		local gen = d.gen
		local rep = st and st.rep or {}
		if not d.sets then
			-- the first build: every key, in slices (a write meanwhile is in d.touched, settled just below)
			local sets, count, walked = {}, 0, 0
			d.touched = {}
			for key in pairs(rep) do
				local b = Courier.Bucket(key)
				sets[b] = sets[b] or {}
				sets[b][key] = true
				count = count + 1
				walked = walked + 1
				if walked >= 250 then
					walked = 0
					breathe(250)
					if c.digests[id] ~= d then return false end
				end
			end
			d.sets, d.count = sets, count
			for b = 1, Courier.BUCKETS do d.buckets[b] = nil end
		end
		local sets = d.sets
		if d.touched and next(d.touched) then
			local touched = d.touched
			d.touched = {}
			for key in pairs(touched) do
				local b = Courier.Bucket(key)
				local set = sets[b]
				local had = set ~= nil and set[key] == true
				if rep[key] then
					if not had then
						sets[b] = set or {}
						sets[b][key] = true
						d.count = d.count + 1
					end
				elseif had then
					set[key] = nil
					d.count = d.count - 1
				end
				d.buckets[b] = nil
			end
		end
		local lists = d.lists or {}
		d.lists = lists
		local roots = {}
		for b = 1, Courier.BUCKETS do
			if not d.buckets[b] then
				local keys = {}
				for key in pairs(sets[b] or {}) do keys[#keys + 1] = key end
				lists[b] = keys
				table.sort(keys)
				local parts = {}
				for i, key in ipairs(keys) do parts[i] = key .. "=" .. Courier.Version(rep[key]) end
				local h = #keys == 0 and "0" or Hash(table.concat(parts, ";"))
				breathe(#keys)
				if c.digests[id] ~= d or d.gen ~= gen then return false end
				d.buckets[b] = h
			end
			roots[b] = d.buckets[b]
		end
		d.root = d.count == 0 and "0" or Hash(table.concat(roots, ","))
		return true
	end

	--- The 32 bucket hashes, the root hash and the record count of a topic (cached; a write marks its bucket).
	local function Digest(id)
		while true do
			local d = c.digests[id]
			if not d then
				d = { buckets = {}, keys = nil, gen = 0 }
				c.digests[id] = d
			end
			if d.root or Build(id, d) then return d end
		end
	end
	c.Digest = Digest

	-- -----------------------------------------------------------------------
	-- Sending
	-- -----------------------------------------------------------------------

	local function Envelope(extra)
		extra.v = Courier.PROTOCOL
		extra.g = o.guildKey()
		extra.sl = 1   -- this GuildKeeper's settings catch-up goes ahead of its other ones (0.18.0)
		extra.vb = 1   -- this GuildKeeper reads and answers lists of questions (an older one ignores the field)
		return extra
	end

	--- Whether a catch-up to this guildmate is still draining through the throttle: no new one starts until it has
	--- (each hello would otherwise queue the whole catch-up again behind the last).
	local FollowUp, NoteBusy
	--- The settings have a place of their own in the queue (PRIORITY.SETTINGS) and wait for no other topic's catch-up,
	--- only for their own.
	local function Busy(target, id)
		if c.ep.Pending == nil then return false end
		local P = GK.Net.PRIORITY
		if id == "settings" then return c.ep.Pending(target, P.SETTINGS) - c.ep.Pending(target, P.HELLO) > 0 end
		return c.ep.Pending(target, P.BULK) > 0
	end
	--- The place in the queue of a catch-up of a topic, and of the questions and answers about its records.
	local function Lane(id) return id == "settings" and GK.Net.PRIORITY.SETTINGS or GK.Net.PRIORITY.BULK end
	local function AskLane(id) return id == "settings" and GK.Net.PRIORITY.NOW or GK.Net.PRIORITY.HELLO end
	c.Busy = Busy

	-- what this courier sends, by its output pins on board A (Core/SyncBoards.lua): each wired to GKNet1's pin of the
	-- same letter, built once
	local sends = {}
	for _, kind in pairs(Courier.KINDS) do
		sends[kind] = function(payload, channel, target, prio) return c.ep.Send(kind, payload, channel, target, prio) end
	end
	local emit = GK.Board.Out(GK.Board.Get("A"), "Courier", { Net = sends })
	c.emit = emit

	local function Send(kind, payload, channel, target, prio, topic)
		local ok, n = emit[kind](Envelope(payload), channel, target, prio)
		if ok then
			Count(stats.sent, kind)
			if topic then
				local t = TopicStats(topic)
				t.out = t.out + 1
				t.bytes = t.bytes + (n or 1) * 240
				stats.bytesOut = stats.bytesOut + (n or 1) * 240
			end
		end
		return ok, n
	end

	local function Wire(key, rec)
		return { k = key, v = (not rec.d) and rec.v or nil, h = rec.h, o = rec.o, r = rec.r, d = rec.d, n = rec.n,
			p = rec.p or nil, g = rec.g, K = rec.K }
	end

	--- Splits a list into groups whose encoded size stays under `budget` (Courier.PAGE_BUDGET by default).
	local function Groups(items, encode, budget)
		budget = budget or Courier.PAGE_BUDGET
		local groups, cur, size = {}, {}, 0
		for _, item in ipairs(items) do
			local n = #(GK.Share.Encode(encode(item)) or "") + 8
			if #cur > 0 and size + n > budget then
				groups[#groups + 1] = cur
				cur, size = {}, 0
			end
			cur[#cur + 1] = item
			size = size + n
		end
		if #cur > 0 then groups[#groups + 1] = cur end
		return groups
	end

	local resent = c.resent   -- peer .. "\n" .. topic .. "\n" .. key -> { h, at }: a catch-up does not repeat itself

	local function SendRecords(id, keys, channel, target, prio)
		local st = Topic(id)
		if not st or #keys == 0 then return 0 end
		if st.stale then
			-- back after longer than removals are remembered: what I held before I left may be gone for everyone
			-- else, so it waits until a guildmate with history has been compared with (the rejoin purges the rest)
			local kept = {}
			for _, key in ipairs(keys) do
				local rec = st.rep[key]
				local stamp = rec and Clock.Decode(rec.h)
				if rec and (rec.d or not stamp or stamp.t > (st.away or 0)) then kept[#kept + 1] = key end
			end
			keys = kept
			if #keys == 0 then return 0 end
		end
		local budget
		if channel == "WHISPER" and prio == Lane(id) then
			local now, kept = c.ep.clock(), {}
			local peer = GK.Net.NameKey(target) or "?"
			for _, key in ipairs(keys) do
				local tag = peer .. "\n" .. id .. "\n" .. key
				local last = resent[tag]
				local rec = st.rep[key]
				if rec and not (last and last.h == Courier.Version(rec) and now - last.at < Courier.RESEND_GAP) then
					-- asked for again: the last one did not arrive. A page that keeps not arriving is cut small, so a
					-- lossy line lets one-chunk pages through where a five-chunk page almost never would.
					local tries = (last and last.h == Courier.Version(rec)) and (last.n or 1) + 1 or 1
					resent[tag] = { h = Courier.Version(rec), at = now, n = tries }
					if tries >= Courier.SPLIT_AFTER then budget = Courier.SMALL_PAGE end
					kept[#kept + 1] = key
				end
			end
			keys = kept
			if #keys == 0 then return 0 end
		end
		local sent = 0
		for _, group in ipairs(Groups(keys, function(key) return Wire(key, st.rep[key]) end, budget)) do
			local r = {}
			for i, key in ipairs(group) do r[i] = Wire(key, st.rep[key]) end
			if Send(Courier.KINDS.DELTA, { tp = id, r = r }, channel, target, prio, id) then sent = sent + 1 end
		end
		return sent
	end

	--- Whether a private topic may go to this guildmate (trusted ranks only).
	local function Private(id)
		local spec = Spec(id)
		if spec then return spec.private == true end
		local st = state.topics[id]
		return st ~= nil and st.private == true
	end
	c.Private = Private

	local function MayHear(id, member)
		if not Private(id) then return true end
		return member ~= nil and Trusted(member.rankIndex)
	end

	-- -----------------------------------------------------------------------
	-- HELLO
	-- -----------------------------------------------------------------------

	--- My topics as a HELLO lists them: id -> "count:root:floor" (":P" for a private one).
	function c.HelloTopics()
		local t = {}
		local trusted = Trusted(MyRank())
		for id in pairs(state.topics) do
			local private = Private(id)
			if not private or trusted then
				local d = Digest(id)
				t[id] = d.count .. ":" .. d.root .. ":" .. (state.topics[id].floor or 0) .. (private and ":P" or "")
			end
		end
		return t
	end

	--- A HELLO to `channel` (the guild by default; a whisper to `target` asks that guildmate alone, about `only`).
	--- Returns whether it was queued.
	function c.Hello(channel, target, only)
		if c.stopped or not o.guildKey() then return false end
		local started = ms()
		c.Collect()
		local topics = c.HelloTopics()
		if only then topics = { [only] = topics[only] } end
		if not target then
			-- a new round: each guildmate may be followed up again, and the session's bookkeeping forgets what is old
			c.followUps = {}
			local now = c.ep.clock()
			for k, t in pairs(c.lastAnswer) do if now - t > Courier.ANSWER_GAP then c.lastAnswer[k] = nil end end
			for k, t in pairs(c.lastVerify) do if now - t > Courier.VERIFY_GAP then c.lastVerify[k] = nil end end
			for k, e in pairs(c.resent) do if now - e.at > 3600 then c.resent[k] = nil end end   -- tries kept an hour
		end
		local ok = Send(Courier.KINDS.HELLO, { t = topics, ver = o.version, w = target and 1 or nil }, channel or "GUILD",
			target, only == "settings" and GK.Net.PRIORITY.SETTINGS or GK.Net.PRIORITY.HELLO)
		note("courier.hello", ms() - started)
		return ok
	end

	local function SendBuckets(id, target)
		local d = Digest(id)
		local b = {}
		for i = 1, Courier.BUCKETS do b[i] = d.buckets[i] end
		return Send(Courier.KINDS.BUCKETS, { tp = id, b = b, f = state.topics[id].floor or 0 }, "WHISPER", target,
			Lane(id), id)
	end

	--- A guildmate holds these records as I do (its digest, a bucket or a key page shows the same version): a record I
	--- stamped back has left this computer and is the guild's now, so it is never held back below a floor (`b` off).
	--- `keys` nil: every record of the topic.
	local function Confirm(st, keys)
		if keys then
			for _, key in ipairs(keys) do
				local rec = st.rep[key]
				if rec then rec.b = nil end
			end
		else
			for _, rec in pairs(st.rep) do rec.b = nil end
		end
	end

	--- A peer's floor heard: when it is past my last convergence, I was away longer than its tombstones live, and
	--- this round purges what it no longer holds from before it (the rejoin).
	local function NoteFloor(st, floor, id)
		floor = tonumber(floor) or 0
		-- the highest floor any guildmate has said: a record I stamped back that is older than it may be the very one
		-- whose removal was forgotten, so it is held back (HoldBelow), never lifted over the floor
		if floor > (st.heardFloor or 0) then
			st.heardFloor = floor
			if id then c.HoldBelow(id, st) end
		end
		-- st.away: when this computer last heard the guild about the topic, before this session
		if floor > (st.away or 0) and (st.away or 0) > 0 and floor > (st.rejoin or 0) then st.rejoin = floor end
		-- a guildmate with history whose removals all still stand (none collected since I left): nothing of mine is
		-- a ghost, and what I held may go out again
		if st.stale and floor > 0 and floor <= (st.away or 0) then st.stale = nil end
	end

	--- A catch-up about a topic is under way between this guildmate and me, or they sent records of their own: what they
	--- wrote may be on its way, so nothing is asked of them for a moment (AskReady).
	local function Direct(id, sender) c.direct[GK.Net.NameKey(sender) .. "\n" .. id] = c.ep.clock() end

	local function MayAnswer(key)
		local last = c.lastAnswer[key]
		if last and c.ep.clock() - last < Courier.ANSWER_GAP then return false end
		c.lastAnswer[key] = c.ep.clock()
		return true
	end

	--- Whether I am one of the few who answer this guildmate about this topic: the same few on every computer (the
	--- lowest hashes of "turn|newcomer|answerer" among the guildmates whose hellos listed the topic, me included), so a
	--- guild full of GuildKeepers does not whisper a newcomer once each. The turn is realm time / ANSWER_TURN, the
	--- same on every computer, so over a night every guildmate takes a turn.
	local function Rank(text)
		local h = 5381
		for i = 1, #text do h = (h * 33 + text:byte(i)) % 4294967296 end
		-- Knuth's multiplicative step (exact in doubles, in two 16-bit halves): names one letter apart land far
		-- apart, and the turn moves them, so the same guildmates are not always the lowest
		local k = 2654435761
		return ((h % 65536) * k + (math.floor(h / 65536) * k % 65536) * 65536) % 4294967296
	end
	local function Answerer(peerKey, id)
		local turn = math.floor(o.now() / Courier.ANSWER_TURN) .. "|" .. peerKey .. "|"
		local mine = Rank(turn .. meKey)
		local lower = 0
		for key, p in pairs(stats.peers) do
			local m = key ~= peerKey and key ~= meKey and p.topics and p.topics[id]
				and o.now() - (p.lastSeen or 0) < Courier.PEER_FRESH and o.member(p.name or key)
			if m and m.online ~= false and Rank(turn .. key) < mine then
				lower = lower + 1
			end
		end
		return lower < (o.answerers or 3)
	end
	c.Answerer = Answerer

	--- A comparison not answered because the last catch-up to them still waits: said in the sync log, where it read as
	--- a message received and never answered.
	function NoteBusy(id, sender)
		stats.busy = (stats.busy or 0) + 1
		local log = c.ep.log
		if log and log.on then log.Add("held", sender, Courier.KINDS.BUCKETS, id, "catching-up") end
	end

	--- A guildmate on a GuildKeeper before 0.18.0 (no `sl`) puts its side of the settings comparison behind all else it
	--- sends, so it may never come. My own pushes they have not acknowledged are handed to them without one: each
	--- version of a push Courier.HAND_TRIES times at most, HAND_AGAIN apart. ONE GUILDMATE AT A TIME (c.toHand), and
	--- only while nothing of the hellos' place or above waits to go: forty of them at one login would hold up
	--- everything else for hours.
	local function HandTo(sender)
		local st = Topic("settings")
		if not st then return 0 end
		local peerKey, now = GK.Net.NameKey(sender), o.now()
		local keys = {}
		for _, f in ipairs(o.catalog.Features()) do
			local head, isSet = c.Head(st, f.id, meKey)
			local ack = st.rep[Courier.AckKey(f.id, peerKey)]
			local took = ack and not ack.d and type(ack.v) == "table" and head and ack.v.h == head.h
			local tag = head and peerKey .. "\n" .. f.id .. "\n" .. head.h
			local given = tag and c.handed[tag]
			if head and not head.d and not took
				and (not given or (given.n < Courier.HAND_TRIES and now - given.at >= Courier.HAND_AGAIN)) then
				c.handed[tag] = { n = (given and given.n or 0) + 1, at = now }
				if st.rep[f.id .. "@" .. meKey] then keys[#keys + 1] = f.id .. "@" .. meKey end
				if isSet then
					keys[#keys + 1] = Courier.SetKey(f.id, meKey)
					for i = 1, type(head.v) == "table" and tonumber(head.v.n) or 0 do
						keys[#keys + 1] = Courier.PartKey(f.id, i, meKey)
					end
				end
			end
		end
		return SendRecords("settings", keys, "WHISPER", sender, GK.Net.PRIORITY.SETTINGS)
	end

	local handing = false
	local function HandNext()
		handing = false
		if c.stopped then return end
		local clear = true
		for _, item in ipairs(c.ep.queue or {}) do
			if (item.prio or GK.Net.PRIORITY.NOW) <= GK.Net.PRIORITY.HELLO then clear = false break end
		end
		while clear and #c.toHand > 0 do
			local sender = table.remove(c.toHand, 1)
			c.toHand[GK.Net.NameKey(sender)] = nil
			local m = o.member(sender)
			if m and m.online and (tonumber(HandTo(sender)) or 0) > 0 then break end
		end
		if #c.toHand > 0 then c.HandSoon() end
	end
	--- Looks in HAND_GAP seconds whether the next in line can be served.
	function c.HandSoon()
		local after = o.after or c.ep.schedule
		if handing or not after then return end
		handing = true
		after(Courier.HAND_GAP, HandNext)
	end

	--- Puts a guildmate on an older GuildKeeper in line for a hand-over (HandTo).
	function c.HandOver(payload, sender, member)
		local mine, theirs = MyRank(), tonumber(member.rankIndex)
		if payload.sl or not Topic("settings") or not mine or not theirs or theirs <= mine then return false end
		local peerKey = GK.Net.NameKey(sender)
		if c.toHand[peerKey] or not MayAnswer(peerKey .. "#hand") then return false end
		c.toHand[#c.toHand + 1], c.toHand[peerKey] = sender, true
		c.HandSoon()
		return true
	end

	local function OnHello(payload, sender, member)
		if type(payload.t) ~= "table" then return Drop("malformed") end
		local peerKey = GK.Net.NameKey(sender)
		local peer = stats.peers[peerKey] or {}
		stats.peers[peerKey] = peer
		peer.old = payload.sl == nil or nil   -- before 0.18.0
		peer.name, peer.lastSeen, peer.rank, peer.ver = sender, o.now(), member.rankIndex, payload.ver
		peer.topics = {}
		-- the writer of records I hold pending is online now: ask them
		for item in pairs(c.pendingBy[peerKey] or {}) do
			local id, key = item:match("^(.-)\n(.*)$")
			local st = id and state.topics[id]
			local rec = st and st.rep[key]
			if rec and rec.p and GK.Net.NameKey(rec.o) == peerKey then
				c.AskWriter(id, key, rec, { name = sender, online = true })
			else
				c.pendingBy[peerKey][item] = nil
			end
		end
		for id, text in pairs(payload.t) do
			if type(id) == "string" and type(text) == "string" then
				peer.topics[id] = true
				local _, root, floor, private = text:match("^(%d+):(%w+):(%d+)(:?P?)$")
				if root and (private == "" or Trusted(MyRank())) then
					local st = Topic(id, true)
					if st and private ~= "" and not Spec(id) then st.private = true end
					if st then
						-- the same digest as theirs: what I stamped back is the guild's (before the floor can hold it back)
						local same = Digest(id).root == root
						if same then Confirm(st) end
						-- back after longer than their tombstones live: purge what they no longer hold (the rejoin)
						NoteFloor(st, floor, id)
						st.heard = o.now()
						if same then
							st.lastSync, st.rejoin, st.stale = o.now(), nil, nil
						elseif (payload.w == 1 or Answerer(peerKey, id) or (id == "settings" and MyRank() == 0))
							and MayHear(id, member) then
							-- (his own settings: the guild master always answers, whoever's turn it is)
							if Busy(sender, id) then
								NoteBusy(id, sender)
							elseif MayAnswer(peerKey .. "#" .. id) then
								SendBuckets(id, sender)
								Direct(id, sender)
							end
							if id == "settings" then c.HandOver(payload, sender, member) end
						end
					end
				end
			end
		end
		return true
	end

	-- -----------------------------------------------------------------------
	-- BUCKETS and KEYS
	-- -----------------------------------------------------------------------

	--- Sends one bucket of a topic as KEYS pages, each covering [lo, hi) of the sorted keys.
	local function SendKeys(id, b, target, rep)
		local d = Digest(id)
		local st = Topic(id)
		if not st then return end
		local keys = d.lists[b] or {}
		table.sort(keys)
		local groups = Groups(keys, function(key) return { [key] = Courier.Version(st.rep[key]) } end)
		if #groups == 0 then groups = { {} } end
		for i, group in ipairs(groups) do
			local m = {}
			for _, key in ipairs(group) do m[key] = Courier.Version(st.rep[key]) end
			local lo = i > 1 and group[1] or nil
			local hi = groups[i + 1] and groups[i + 1][1] or nil
			Send(Courier.KINDS.KEYS, { tp = id, b = b, m = m, lo = lo, hi = hi, rep = rep or nil, f = st.floor or 0,
				full = Spec(id) and 1 or nil },
				"WHISPER", target,
				Lane(id), id)
		end
		return #groups
	end

	--- A catch-up that found differences asks again a minute later, by whisper, until the roots match or the
	--- follow-ups run out: on a lossy night one lost page costs a minute, not a round.
	function FollowUp(id, sender, theirs)
		local tag = GK.Net.NameKey(sender) .. "#" .. id
		local d = Digest(id)
		local differ = false
		for b = 1, Courier.BUCKETS do
			if theirs[b] ~= d.buckets[b] then differ = true break end
		end
		if not differ then
			c.followUps[tag] = nil
			return
		end
		local n = (c.followUps[tag] or 0) + 1
		local after = o.after or c.ep.schedule
		if n > Courier.FOLLOW_UPS or not after then return end
		c.followUps[tag] = n
		after(Courier.FOLLOW_UP, function()
			if c.stopped then return end   -- the courier stopped meanwhile (Sync.Stop): its timers send nothing
			if c.ep.online and c.ep.online(sender) == false then return end
			c.Hello("WHISPER", sender, id)
		end)
	end

	local function OnBuckets(payload, sender, member)
		local id = payload.tp
		if type(id) ~= "string" or type(payload.b) ~= "table" then return Drop("malformed") end
		if not MayHear(id, member) then return Drop("private", id) end
		local st = Topic(id, true)
		if not st then return Drop("carry-full", id) end
		local same = Digest(id)
		for b = 1, Courier.BUCKETS do
			if payload.b[b] == same.buckets[b] and same.lists[b] then Confirm(st, same.lists[b]) end
		end
		NoteFloor(st, payload.f, id)
		Direct(id, sender)
		if Busy(sender, id) then
			NoteBusy(id, sender)
			return true
		end
		local d = Digest(id)
		FollowUp(id, sender, payload.b)
		for b = 1, Courier.BUCKETS do
			if payload.b[b] ~= d.buckets[b] then
				if payload.b[b] == "0" and not st.rejoin then
					-- they hold nothing here: the records themselves, without a key list first
					local keys = d.lists[b] or {}
					table.sort(keys)
					SendRecords(id, keys, "WHISPER", sender, Lane(id))
				else
					SendKeys(id, b, sender)
				end
			end
		end
		return true
	end

	local function InRange(key, lo, hi)
		return (lo == nil or key >= lo) and (hi == nil or key < hi)
	end

	--- A purge of the rejoin: a record I hold that the others forgot, written before their floor.
	local function Purge(id, st, key)
		local rec = st.rep[key]
		st.rep[key] = nil
		Dirty(id, key)
		stats.zombies = stats.zombies + 1
		local spec = Spec(id)
		if spec and spec.kind ~= "settings" and Local(id) and not rec.p and spec.apply then
			pcall(spec.apply, key, nil, { origin = rec.o, purge = true })
		end
	end

	local function CompareKeys(id, st, payload)
		local theirs = payload.m
		local newer, theyHaveNewer = {}, false
		local d = Digest(id)
		for _, key in ipairs(d.lists[payload.b] or {}) do
			if InRange(key, payload.lo, payload.hi) then
				local rec = st.rep[key]
				local v = theirs[key]
				local stamp = Clock.Decode(rec.h)
				-- a ghost: they hold the topic themselves (not only carry it, capped), lack this, and it was written before
				-- both their floor and my last convergence (so they had it once, removed it and forgot the removal)
				if v == nil and st.rejoin and payload.full == 1 and stamp and stamp.t < st.rejoin
					and stamp.t <= (st.away or 0) and not rec.d then
					Purge(id, st, key)
				elseif type(v) ~= "string" then
					newer[#newer + 1] = key
				else
					local their = Courier.ParseVersion(v)
					if not their or Courier.Replaces(rec, their) then newer[#newer + 1] = key
					elseif Courier.Replaces(their, rec) then theyHaveNewer = true end
				end
			end
		end
		-- (a record they list that is past every window I keep is not newer: it would be dropped as expired)
		local spec = Spec(id)
		for key, v in pairs(theirs) do
			if type(key) == "string" and not st.rep[key] and Courier.Bucket(key) == payload.b
				and not StaleVersion(spec, v) then
				theyHaveNewer = true
			end
		end
		return newer, theyHaveNewer
	end

	local function OnKeys(payload, sender, member)
		local id = payload.tp
		local b = tonumber(payload.b)
		if type(id) ~= "string" or type(payload.m) ~= "table" or not b or b < 1 or b > Courier.BUCKETS then
			return Drop("malformed")
		end
		if not MayHear(id, member) then return Drop("private", id) end
		local st = Topic(id, true)
		if not st then return Drop("carry-full", id) end
		local started = ms()
		payload.b = b
		local same = {}
		for key, v in pairs(payload.m) do
			local rec = type(key) == "string" and st.rep[key]
			if rec and rec.b and v == Courier.Version(rec) then same[#same + 1] = key end
		end
		Confirm(st, same)
		NoteFloor(st, payload.f, id)
		Direct(id, sender)
		local newer, theyHaveNewer = CompareKeys(id, st, payload)
		SendRecords(id, newer, "WHISPER", sender, Lane(id))
		if theyHaveNewer and not payload.rep then SendKeys(id, b, sender, true) end
		-- a page that matched: converged with this peer on it (unless a rejoin is under way)
		if #newer == 0 and not theyHaveNewer and not st.rejoin then st.lastSync = o.now() end
		note("courier.summary", ms() - started)
		return true
	end

	-- -----------------------------------------------------------------------
	-- The guild master's seal (crack 7; THE GUILD MASTER'S SEAL above)
	-- -----------------------------------------------------------------------

	local function GmKeys()
		state.gmKeys = state.gmKeys or {}
		return state.gmKeys
	end
	local function IsGm(member) return member ~= nil and tonumber(member.rankIndex) == 0 end

	--- A record of the guild master's seal judged on arrival (Admit): a seal it carries must be good ("forged"); one
	--- with none, while his key is known here, is refused ("unsealed": he seals every push since 10 Dec 2026, so an
	--- unsealed one is not his). Leaves c.sealGood true for a good seal, for Take to read.
	function c.SealCheck(w, originMember)
		c.sealGood = nil
		if not (GK.Seal and IsGm(originMember)) then return true end
		if type(w.g) ~= "string" or type(w.K) ~= "string" then
			local pin = GmKeys()[GK.Net.NameKey(w.o)]
			if pin and pin.k then return false, "unsealed" end
			return true
		end
		if not GK.Seal.Verify(w.K, Courier.SealText(w.k, w), w.g) then return false, "forged" end
		c.sealGood = true
		return true
	end

	--- Writes one seal event in the sync log ("held", as the record waits for him): `reason`, the guild master, and the
	--- guildmate who relayed the key concerned.
	local function SealLog(reason, peer, gm, by)
		stats.sealHeld = (stats.sealHeld or 0) + 1
		local log = c.ep.log
		if log and log.on then log.Add("held", peer, Courier.KINDS.DELTA, "settings", reason, gm, by) end
	end

	--- Takes back belief in the guild master's pushes that came by relay under another key than `keep` (every key when
	--- nil): pending again until he says yes, and undone where taken (TakenGone reads `z`).
	function c.Unbelieve(gmKey, keep)
		local st = Topic("settings")
		for key, rec in pairs(st and st.rep or {}) do
			if GK.Net.NameKey(rec.o) == gmKey and (tonumber(rec.n) or 0) > 0 and not rec.p
				and (keep == nil or rec.K ~= keep) then
				rec.p, rec.z = true, true
				Dirty("settings", key)
				c.NotePending("settings", key, rec)
			end
		end
	end

	--- A relayed push of the guild master's with a good seal: believed when its key is the one known for him; the first
	--- key, relayed by a guildmate of a trusted rank, becomes the known one until he is heard himself.
	function c.SealedRelay(w, sender, senderMember, originMember)
		if not IsGm(originMember) then return false end
		local gmKey = GK.Net.NameKey(w.o)
		local keys = GmKeys()
		local pin = keys[gmKey]
		if pin and pin.k == w.K then return true end
		if pin and pin.how == "direct" then
			SealLog("key-unknown", sender, w.o, nil)
			return false
		end
		if pin then
			if not pin.conflict then
				-- two keys relayed for him: neither is believed until he is heard himself
				keys[gmKey] = { conflict = true, from = pin.from, other = sender, at = o.now() }
				c.Unbelieve(gmKey, nil)
				SealLog("key-conflict", sender, w.o, pin.from)
			end
			return false
		end
		if not Trusted(senderMember.rankIndex) then return false end
		keys[gmKey] = { k = w.K, how = "relay", from = sender, at = o.now() }
		return true
	end

	--- The guild master's key heard from him: known from now on. One learned from a relay that differs is replaced,
	--- what it let in is undone, and the log names who relayed it.
	function c.PinDirect(writer, key)
		if not IsGm(o.member(writer)) then return end
		local gmKey = GK.Net.NameKey(writer)
		local keys = GmKeys()
		local pin = keys[gmKey]
		if pin and pin.how == "direct" and pin.k == key then return end
		if pin and pin.k ~= key then
			c.Unbelieve(gmKey, key)
			SealLog("key-replaced", writer, writer, pin.from or pin.other)
		end
		keys[gmKey] = { k = key, how = "direct", at = o.now() }
	end

	--- Seals one of my own push records when I am the guild master and it carries no seal of my key: a record already
	--- out is stamped again first (`stamped` false), so guildmates who hold it unsealed take the sealed one. Makes my
	--- key the first time (Core/Seal.lua; it gives way between steps). Returns whether it sealed one.
	function c.SealOwn(st, key, stamped)
		if not GK.Seal or MyRank() ~= 0 then return false end
		local rec = st.rep[key]
		if not rec then return false end
		if type(state.seal) ~= "table" then
			state.seal = GK.Seal.NewKey(nil, breathe)
			if type(state.seal) ~= "table" then return false end
		end
		if c.sealFor ~= state.seal.n then c.sealPub, c.sealFor = GK.Seal.Public(state.seal), state.seal.n end
		if not c.sealPub or (rec.g and rec.K == c.sealPub) then return false end
		if not stamped then rec = c.Stamp(st, key, (not rec.d) and Copy(rec.v) or nil, rec.x) end
		local g = GK.Seal.Sign(state.seal, Courier.SealText(key, rec), breathe)
		if not g then return false end
		rec.g, rec.K = g, c.sealPub
		return true
	end

	-- -----------------------------------------------------------------------
	-- DELTA: taking a record
	-- -----------------------------------------------------------------------

	--- Whether a guildmate's record is believed: the writer sent it, or a sender at the writer's rank or above who
	--- holds it believed relayed it. Open topics are always believed (anyone may write them anyway).
	--- An owned open topic (spec.owner) and a settings push are not anyone's to write: those follow the rank rule. A
	--- settings push is believed from a relay ranked strictly above its writer only (an equal could forge it).
	local function Believed(spec, w, sender, senderMember, originMember, sealed)
		if spec and spec.trust == "open" and not spec.owner then return true end
		-- held pending where it comes from: not believed here either, whoever sends it (even its named writer, who
		-- may hold a forgery of itself pending)
		if w.p then return false end
		if GK.Net.NameKey(sender) == GK.Net.NameKey(w.o) then return true end
		if originMember == nil then return false end
		local relay, writer = tonumber(senderMember.rankIndex) or 99, tonumber(originMember.rankIndex) or 99
		local trust = spec and spec.trust or (w.k:find("@", 1, true) and "authority" or "carry")
		if trust == "authority" then
			return relay < writer or (sealed == true and c.SealedRelay(w, sender, senderMember, originMember))
		end
		return relay <= writer
	end

	--- The checks every incoming record passes before it is kept. Returns the writer's roster record (or nil for an
	--- open topic's departed writer) or false and why.
	local function Admit(spec, st, w)
		if (tonumber(w.n) or 0) >= Courier.MAX_HOPS then return false, "ttl" end
		local stamp = Clock.Decode(w.h)
		if not stamp then return false, "malformed" end
		if not c.clock.Observe(stamp) then return false, "future" end
		-- (a row this computer holds back itself is no ghost to it: a guildmate's copy is taken, so both agree)
		if not st.rep[w.k] and not (st.held and st.held[w.k]) and stamp.t < (st.floor or 0) then
			return false, "beyond-horizon"
		end
		local originMember = o.member(w.o)
		-- a topic I only carry: its owners judge its rank rule; a carrier only keeps the writer a guildmate
		local trust = spec and spec.trust or (w.k:find("@", 1, true) and "authority" or "carry")
		if trust ~= "open" and not originMember then return false, "origin-not-member" end
		if trust == "trusted" and not Trusted(originMember.rankIndex) then return false, "untrusted-rank" end
		if trust == "authority" and w.k:match("@(.+)$") ~= GK.Net.NameKey(w.o) then return false, "forged" end
		if trust == "authority" then
			local sealOk, sealWhy = c.SealCheck(w, originMember)
			if not sealOk then return false, sealWhy end
		end
		-- an owned key (a poll's "author|time"): only its owner writes it
		if spec and spec.owner then
			local ok, owner = pcall(spec.owner, w.k)
			if not ok or GK.Net.NameKey(owner) ~= GK.Net.NameKey(w.o) then return false, "forged" end
		end
		if not w.d and (#(GK.Share.Encode(w.v) or "") > Courier.RECORD_MAX) then return false, "too-large" end
		return originMember or true
	end

	local function Valid(w)
		return type(w) == "table" and type(w.k) == "string" and #w.k <= 120 and type(w.h) == "string"
			and type(w.o) == "string" and (w.d ~= nil or w.v ~= nil)
	end

	--- Writes a believed record of a data topic into its addon. A refusal leaves it unapplied (`u`), so the next scan
	--- does not mistake the addon's own value for a removal. A record the addon cannot take yet (not installed, not
	--- ready, its box off) is also marked waiting (`w`) and written in when it can (WriteWaiting); one the addon's
	--- apply refused is its answer, and is not asked again.
	local function ApplyData(id, spec, key, rec)
		if not (spec and spec.kind ~= "settings" and Local(id) and spec.apply) or rec.p then
			if not rec.p then
				c.able[id] = false
				rec.w = true
			end
			rec.u = true
			return
		end
		local ok, took = pcall(spec.apply, key, (not rec.d) and Copy(rec.v) or nil,
			{ origin = rec.o, rank = rec.r, stamp = rec.h, hops = rec.n })
		rec.w = nil
		if ok and took ~= false then
			rec.a, rec.u = true, nil
			stats.applied = stats.applied + 1
		else
			rec.u = true
		end
	end

	local function NotePending(id, key, rec)
		local who = GK.Net.NameKey(rec.o)
		if not who then return end
		c.pendingBy[who] = c.pendingBy[who] or {}
		c.pendingBy[who][id .. "\n" .. key] = true
	end
	c.NotePending = NotePending

	-- a question about a record: a list of them only to a GuildKeeper that reads one (OnVerify)
	local function Asked(item) c.lastVerify[item.id .. "#" .. item.key .. "#" .. item.h] = c.ep.clock() end

	local function AskOne(item, q)
		Asked(item)
		local ok, n = Send(Courier.KINDS.VERIFY, { tp = item.id, k = item.key, h = item.h, x = item.x, q = 1 }, "WHISPER",
			q.name, AskLane(item.id), item.id)
		if ok then
			local a = stats.asks
			a.sent, a.frames, a.records = a.sent + 1, a.frames + (n or 1), a.records + 1
		end
	end

	--- Whether another list may go to this writer: a few to each (one, while the last round went unanswered: a silent
	--- writer does not keep the others waiting), and to all together.
	local function RoomToAsk(q)
		if q.out >= (q.tries > 0 and 1 or Courier.VERIFY_WINDOW) then return false end
		local all = 0
		for _, other in pairs(c.asks) do all = all + other.out end
		return all < Courier.VERIFY_OPEN
	end

	--- Stops waiting for a list: asked again by whoever calls, but its answer still counts when it comes (the records
	--- in it are compared again then, as for any answer).
	local function GiveUp(who, q, tag)
		c.late[#c.late + 1] = { who = who, tag = tag, list = q.lists[tag] }
		if #c.late > Courier.VERIFY_LATE then table.remove(c.late, 1) end
		q.lists[tag], q.out = nil, q.out - 1
	end

	--- Forgets the questions to a writer until their next hello (pendingBy).
	local function StopAsking(who, q)
		for tag in pairs(q.lists) do GiveUp(who, q, tag) end
		c.asks[who] = nil
	end

	--- Asks again what was not answered in time. The time runs from when the last list left this computer: in combat
	--- and in battlegrounds they wait in the queue (Net.hold), and behind other writers' lists too. A round of them is
	--- one try, however many there were.
	local function Overdue(who, q, now)
		if q.out == 0 then return end
		local queued = c.ep.Pending and c.ep.Pending(q.name, nil, Courier.KINDS.VERIFY) > 0
		local again = false
		for tag, list in pairs(q.lists) do
			if queued then
				list.at = now
			elseif now - list.at > Courier.VERIFY_TIMEOUT then
				again = true
				for _, item in ipairs(list.items) do
					local key = item.id .. "\n" .. item.key
					q.items[key] = q.items[key] or item
				end
				GiveUp(who, q, tag)
			end
		end
		if again then q.tries = q.tries + 1 end
	end

	--- Sends lists of questions about one topic while there is room for them (RoomToAsk). At HELLO's place in the
	--- queue: behind a change made now, ahead of the catch-ups. The last buckets first: a catch-up sends the first ones
	--- first, so what the writer is sending and what is asked meet in the middle, and little is both sent and asked.
	local function AskLists(id, ready, who, q)
		local at = {}
		for _, item in ipairs(ready) do at[item] = Clock.Decode(item.h) or { t = 0, c = 0, w = "" } end
		table.sort(ready, function(x, y)
			local bx, by = Courier.Bucket(x.key), Courier.Bucket(y.key)
			if bx ~= by then return bx > by end
			local cmp = Clock.Compare(at[x], at[y])
			if cmp ~= 0 then return cmp < 0 end
			return x.key < y.key
		end)
		local i = 1
		while ready[i] and RoomToAsk(q) do
			local text, items, after = Courier.PackAsks(ready, who, i)
			if not text or not items or #items == 1 then
				AskOne(ready[i], q)
				q.items[id .. "\n" .. ready[i].key] = nil
				i = i + 1
			else
				c.askNumber = (c.askNumber or 0) + 1
				local tag = string.format("%d.%d", o.now(), c.askNumber)
				local ok, n = Send(Courier.KINDS.VERIFY, { tp = id, q = 1, b = tag, l = text }, "WHISPER", q.name,
					GK.Net.PRIORITY.HELLO, id)
				if not ok then return end
				local a = stats.asks
				a.sent, a.frames, a.records, a.listed = a.sent + 1, a.frames + (n or 1), a.records + #items, a.listed + #items
				q.lists[tag] = { id = id, items = items, at = c.ep.clock() }
				q.out = q.out + 1
				for _, item in ipairs(items) do
					q.items[id .. "\n" .. item.key] = nil
					Asked(item)
				end
				i = after
			end
		end
	end

	--- What is still worth asking of what waits: by topic, without what is settled or replaced meanwhile, and without
	--- what the writer may be sending me now (they sent something about the topic themselves a moment ago).
	local function AskReady(who, q)
		local open, ready, now = {}, {}, c.ep.clock()
		for tag, item in pairs(q.items) do
			local st = Topic(item.id)
			local rec = st and st.rep[item.key]
			if not (rec and rec.p and rec.h == item.h and rec.x == item.x) then
				q.items[tag] = nil
				if rec and not rec.p then stats.asks.spared = stats.asks.spared + 1 end
			else
				open[item.id] = open[item.id] or {}
				table.insert(open[item.id], item)
			end
		end
		for id, items in pairs(open) do
			local direct = c.direct[who .. "\n" .. id]
			local sending = direct and now - direct < Courier.VERIFY_DIRECT
			local latest = #items <= Courier.VERIFY_FEW and Courier.VERIFY_DIRECT or Courier.VERIFY_LATEST
			for _, item in ipairs(items) do
				if not sending or now - item.at >= latest then
					ready[id] = ready[id] or {}
					table.insert(ready[id], item)
				end
			end
		end
		return ready
	end

	local AskLater

	--- Sends what may be asked of one writer now, and looks again later while anything is open.
	local function AskNow(who)
		local q = c.asks[who]
		if not q then return end
		-- gone, or nothing answered for a while: asked again when they next say hello (pendingBy)
		if not o.guildKey() or (c.ep.online and c.ep.online(q.name) == false) then
			StopAsking(who, q)
			return
		end
		local now = c.ep.clock()
		Overdue(who, q, now)
		if q.tries >= Courier.VERIFY_TRIES then
			StopAsking(who, q)
			return
		end
		-- (nothing can go now: what waits is not gone through)
		if c.lists[who] == true and not RoomToAsk(q) then
			AskLater(who, q, Courier.VERIFY_PROBE)
			return
		end
		local singles = Courier.VERIFY_SINGLES
		for id, ready in pairs(AskReady(who, q)) do
			if c.lists[who] == true then
				AskLists(id, ready, who, q)
			elseif c.lists[who] == false then
				for i = 1, math.min(#ready, singles) do
					AskOne(ready[i], q)
					q.items[id .. "\n" .. ready[i].key] = nil
				end
				singles = math.max(0, singles - #ready)
			elseif not q.probed or now - q.probed >= Courier.VERIFY_PROBE then
				-- not heard from yet: one question, which every version answers; what they send says the rest
				q.probed, q.tries = now, q.tries + 1
				AskOne(ready[1], q)
				q.items[id .. "\n" .. ready[1].key] = nil
			end
		end
		if next(q.items) == nil and q.out == 0 then
			c.asks[who] = nil
			return
		end
		AskLater(who, q, Courier.VERIFY_PROBE)
	end
	c.AskNow = AskNow

	function AskLater(who, q, delay)
		local after = o.after or c.ep.schedule
		if q.timer or not after then return end
		q.timer = true
		after(delay, function()
			q.timer = nil
			if not c.stopped and c.asks[who] == q then AskNow(who) end
		end)
	end

	--- Asks a pending record's writer whether they wrote it, when they are online: with the others waiting for them, a
	--- moment later (at once where there is no timer).
	local function AskWriter(id, key, rec, originMember)
		local who = GK.Net.NameKey(rec.o)
		if not (originMember and originMember.online) or not who or who == meKey then return end
		local ask = id .. "#" .. key .. "#" .. rec.h
		local last = c.lastVerify[ask]
		if last and c.ep.clock() - last < Courier.VERIFY_GAP then return end
		local item = { id = id, key = key, h = rec.h, x = rec.x, at = c.ep.clock() }
		local q = c.asks[who]
		if not (o.after or c.ep.schedule) then
			AskOne(item, { name = originMember.name or rec.o })
			return
		end
		if not q then
			q = { items = {}, lists = {}, out = 0, tries = 0 }
			c.asks[who] = q
		end
		q.name = originMember.name or rec.o
		local waiting = q.items[id .. "\n" .. key]
		if waiting and waiting.h == item.h and waiting.x == item.x then item.at = waiting.at end
		q.items[id .. "\n" .. key] = item
		AskLater(who, q, Courier.VERIFY_WAIT)
	end
	c.AskWriter = AskWriter

	--- What a record is, in a few words for the sync log: its topic's `describe(key, value)` when it has one, else
	--- its key; "removed" for a removal.
	local function Describe(spec, key, v, removed)
		if removed then return key .. " (removed)" end
		if spec and spec.describe then
			local ok, text = pcall(spec.describe, key, v)
			if ok and type(text) == "string" and text ~= "" then return GK.Text.Cut(text, 120) end
		end
		return key
	end

	--- (10 Dec 2026, crack 1 of the sync vault picture; his words, "yes: an offline edit that loses is written to the
	--- sync log with what it replaced".) A topic stamped at its data's own change time (spec.since: the watch list, the
	--- kick marks) is the latest edit's: two officers who edit the same entry while not online together each keep
	--- theirs until they meet, and then the earlier of the two is gone without a word. Now the officer whose own edit
	--- was replaced is told, once per version, in the sync log ("overwritten": what the edit was, and whose later
	--- edit replaced it). (The other side never sees the earlier edit: the catch-up sends only what is newer.)
	local function NoteLoss(id, spec, key, h, lost, by, peer)
		local tag = id .. "\n" .. key .. "\n" .. tostring(h)
		if c.lost[tag] then return end
		c.lost[tag] = true
		stats.lost = (stats.lost or 0) + 1
		local log = c.ep.log
		if log and log.on then
			log.Add("received", peer, Courier.KINDS.DELTA, id, "overwritten", Describe(spec, key, lost.v, lost.d), by)
		end
	end
	c.NoteLoss = NoteLoss

	--- Whether record `a` of a latest-edit-wins topic is another edit than `b`: another writer, both believed, and
	--- another value (or one a removal and the other not).
	local function OtherEdit(spec, a, b)
		if spec.kind == "settings" or a.p or b.p then return false end
		if GK.Net.NameKey(a.o) == GK.Net.NameKey(b.o) then return false end
		if (a.d and 1 or 0) ~= (b.d and 1 or 0) then return true end
		return not a.d and a.x ~= b.x
	end

	--- One incoming record. Returns "taken", "older", "same" or nil and why it was refused.
	local function Take(id, spec, st, w, sender, senderMember)
		if not Valid(w) then return nil, "malformed" end
		-- a topic whose records end by themselves: an expired one is never taken back, whoever sends it (a copy on an
		-- older GuildKeeper still holds it), and nor is a removal of one I do not hold (its end was its removal here)
		if spec and spec.expired then
			if w.d and not st.rep[w.k] then return nil, "expired" end
			if not w.d and Expired(spec, w.v) then return nil, "expired" end
		end
		local originMember, why = Admit(spec, st, w)
		if not originMember then return nil, why end
		if originMember == true then originMember = nil end
		local fromWriter = GK.Net.NameKey(sender) == GK.Net.NameKey(w.o)
		local rec = { v = (not w.d) and w.v or nil, h = w.h, o = w.o, r = originMember and originMember.rankIndex or tonumber(w.r),
			d = w.d and 1 or nil, n = fromWriter and 0 or (tonumber(w.n) or 0) + 1 }
		local sealed = c.sealGood
		c.sealGood = nil
		if sealed then rec.g, rec.K = w.g, w.K end
		-- the guild master's key, heard from him: the one his relayed pushes are judged by from now on
		if fromWriter and sealed then c.PinDirect(w.o, rec.K) end
		rec.p = not Believed(spec, w, sender, senderMember, originMember, sealed) or nil
		local mine = st.rep[w.k]
		-- crack 1: an edit that loses to another officer's, between my edit and theirs, is said in the sync log
		if not Courier.Replaces(rec, mine) then
			return Courier.Replaces(mine, rec) and "older" or "same"
		end
		if mine and GK.Net.NameKey(mine.o) == meKey and spec and spec.since then
			if not rec.d then rec.x = Courier.ValueHash(rec.v) end
			if OtherEdit(spec, rec, mine) then NoteLoss(id, spec, w.k, mine.h, mine, rec.o, sender) end
		end
		if not spec and not mine then
			local n = 0
			for _ in pairs(st.rep) do n = n + 1 end
			if n >= Courier.CARRY_RECORDS then return nil, "carry-full" end
		end
		if not rec.d then rec.x = Courier.ValueHash(rec.v) end
		st.rep[w.k] = rec
		if st.held then st.held[w.k] = nil end
		Dirty(id, w.k)
		if not fromWriter then
			stats.relays = stats.relays + 1
			TopicStats(id).relays = TopicStats(id).relays + 1
		end
		if rec.n > stats.maxHops then stats.maxHops = rec.n end
		if rec.d then TopicStats(id).tomb = TopicStats(id).tomb + 1 end
		if rec.p then
			stats.pending = stats.pending + 1
			NotePending(id, w.k, rec)
			AskWriter(id, w.k, rec, originMember)
		elseif mine and mine.p then
			stats.verified = stats.verified + 1
		end
		ApplyData(id, spec, w.k, rec)
		return "taken"
	end

	local function OnDelta(payload, sender, member)
		local id = payload.tp
		if type(id) ~= "string" or type(payload.r) ~= "table" then return Drop("malformed") end
		if not MayHear(id, member) then return Drop("private", id) end
		local st = Topic(id, true)
		if not st then return Drop("carry-full", id) end
		local spec = Spec(id)
		local started = ms()
		local taken = 0
		local from = GK.Net.NameKey(sender)
		for _, w in ipairs(payload.r) do
			-- the writer sends its records itself: nothing about this topic is asked of them just now
			if type(w) == "table" and GK.Net.NameKey(w.o) == from then Direct(id, sender) end
			local result, why = Take(id, spec, st, w, sender, member)
			if result == "taken" then taken = taken + 1 elseif why then Drop(why, id) end
		end
		stats.taken = stats.taken + taken
		if taken > 0 then st.heard = o.now() end
		TopicStats(id).taken = TopicStats(id).taken + taken
		if taken > 0 then
			-- settings at once; a data topic's next scan (soon, o.taken) adopts what was written in
			if spec and spec.kind == "settings" then c.ResolveSettings() elseif spec and o.taken then o.taken(id) end
		end
		note("courier.delta", ms() - started)
		return true
	end

	-- -----------------------------------------------------------------------
	-- VERIFY
	-- -----------------------------------------------------------------------

	--- Whether I wrote exactly this stamp and this value under this key.
	local function Mine(st, key, h, x)
		local rec = st and st.rep[key]
		return rec ~= nil and rec.h == h and rec.x == x and GK.Net.NameKey(rec.o) == meKey and not rec.p
	end

	--- The writer's answer (the game vouches for who sent it) about one record I hold pending: believed from now on, or
	--- taken out. Nothing when the record changed since. Returns whether it was settled as theirs.
	local function Settle(id, key, h, x, from, yes)
		local st = Topic(id)
		if not st then return false end
		local rec = st.rep[key]
		if not (rec and rec.p and rec.h == h and rec.x == x and from == GK.Net.NameKey(rec.o)) then return false end
		if yes then
			rec.p, rec.z = nil, nil
			Dirty(id, key)
			stats.verified = stats.verified + 1
			ApplyData(id, Spec(id), key, rec)
			return true
		end
		st.rep[key] = nil
		Dirty(id, key)
		stats.forged = stats.forged + 1
		Drop("forged", id)
		return false
	end

	--- A list of questions, asked of me as the writer: one answer for all of them, "1" where I wrote exactly that
	--- stamp and value and "0" where not; and of those, my own newer versions follow.
	local function AnswerList(payload, sender)
		local id = payload.tp
		local items = Courier.UnpackAsks(payload.l, meKey)
		if not items or type(payload.b) ~= "string" or #payload.b > 32 then return Drop("malformed") end
		local st = Topic(id)
		local answer, newer = {}, {}
		for i, item in ipairs(items) do
			local yes = Mine(st, item.key, item.h, item.x)
			answer[i] = yes and "1" or "0"
			local rec = st and st.rep[item.key]
			if not yes and rec and not rec.p and GK.Net.NameKey(rec.o) == meKey then newer[#newer + 1] = item.key end
		end
		Send(Courier.KINDS.VERIFY, { tp = id, b = payload.b, a = table.concat(answer) }, "WHISPER", sender,
			AskLane(id), id)
		stats.asks.answered, stats.asks.answers = stats.asks.answered + #items, stats.asks.answers + 1
		SendRecords(id, newer, "WHISPER", sender, Lane(id))
		return true
	end

	--- The list this answers: one still open to them, or one given up on. Returns it, and closes it when `close`.
	local function ListOf(from, tag, close)
		local q = c.asks[from]
		if q and q.lists[tag] then
			local list = q.lists[tag]
			if close then q.lists[tag], q.out, q.tries = nil, q.out - 1, 0 end
			return list
		end
		for i, late in ipairs(c.late) do
			if late.who == from and late.tag == tag then
				if close then
					table.remove(c.late, i)
					if q then q.tries = 0 end
				end
				return late.list
			end
		end
	end

	--- The answer to a list I sent: taken only from the one I asked, once, and only when it answers every record of it.
	local function ListAnswered(payload, sender)
		local from = GK.Net.NameKey(sender)
		local list = ListOf(from, payload.b, false)
		if not list or list.id ~= payload.tp then return true end   -- not asked, or answered before
		if type(payload.a) ~= "string" or #payload.a ~= #list.items or payload.a:find("[^01]") then return Drop("malformed") end
		ListOf(from, payload.b, true)
		local yes = 0
		for i, item in ipairs(list.items) do
			if Settle(list.id, item.key, item.h, item.x, from, payload.a:sub(i, i) == "1") then yes = yes + 1 end
		end
		stats.asks.confirmed = stats.asks.confirmed + yes
		local log = c.ep.log
		if log and log.on and not log.cur.dropped then
			log.cur.dropped = true   -- logged here, with its numbers, instead of as a plain message received
			log.Add("received", sender, Courier.KINDS.VERIFY, list.id, "confirmed", yes, #list.items, log.cur.ver)
		end
		local spec = Spec(list.id)
		if yes > 0 and spec and spec.kind == "settings" then c.ResolveSettings() end
		c.AskNow(from)
		return true
	end

	local function OnVerify(payload, sender, member)
		local id, key, h, x = payload.tp, payload.k, payload.h, payload.x
		local started = ms()
		if type(id) == "string" and payload.b ~= nil then
			if payload.q and not MayHear(id, member) then return Drop("private", id) end
			local ok, why = (payload.q and AnswerList or ListAnswered)(payload, sender)
			note("courier.verify", ms() - started)
			return ok, why
		end
		if type(id) ~= "string" or type(key) ~= "string" or type(h) ~= "string" then return Drop("malformed") end
		if x ~= nil and type(x) ~= "string" then return Drop("malformed") end
		if payload.q then
			-- asked: I am the writer. Only someone who may see the topic is answered at all; yes when I wrote exactly
			-- this stamp AND this value; otherwise no, and my own newer version follows.
			if not MayHear(id, member) then return Drop("private", id) end
			local st = Topic(id)
			local rec = st and st.rep[key]
			local yes = Mine(st, key, h, x)
			Send(Courier.KINDS.VERIFY, { tp = id, k = key, h = h, x = x, a = yes and 1 or 0 }, "WHISPER", sender,
				AskLane(id), id)
			stats.asks.answered, stats.asks.answers = stats.asks.answered + 1, stats.asks.answers + 1
			if not yes and rec and not rec.p and GK.Net.NameKey(rec.o) == meKey then
				SendRecords(id, { key }, "WHISPER", sender, AskLane(id))
			end
			-- (an older GuildKeeper asks one record a second: its hello may wait behind thousands of questions)
			c.HandOver(payload, sender, member)
		else
			local from = GK.Net.NameKey(sender)
			local q = c.asks[from]
			if q then q.tries = 0 end
			local spec = Spec(id)
			if Settle(id, key, h, x, from, payload.a == 1) and spec and spec.kind == "settings" then c.ResolveSettings() end
		end
		note("courier.verify", ms() - started)
		return true
	end

	-- -----------------------------------------------------------------------
	-- Scanning: what changed here
	-- -----------------------------------------------------------------------

	--- Stamps a value as mine. `at`, for a record no scan has seen before, is when the data itself last changed (the
	--- topic's `since`): an old copy first seen now (an officer upgrading later, holding the list as it was) is stamped
	--- then, not now, so it never beats a removal or an edit the guild made in between. The clock does not move for
	--- it: nothing was changed now. Never later than now (a computer clock ahead is no newer).
	local function Stamp(st, key, v, x, at)
		local stamp
		at = tonumber(at)
		if at then at = math.floor(at) end
		if at and at > 0 and at < o.now() then
			stamp = { t = at, c = 0, w = meKey }
		else
			stamp = c.clock.Tick()
		end
		local rec = { v = v, h = Clock.Encode(stamp), o = o.me, r = MyRank(), n = 0, x = x,
			b = (stamp.c == 0 and stamp.t == at) or nil }   -- b: stamped back; held back below a floor heard later
		if v == nil then rec.d, rec.v, rec.x = 1, nil, nil end
		st.rep[key] = rec
		stats.stamped = stats.stamped + 1
		return rec
	end
	c.Stamp = Stamp

	--- The highest floor this computer knows for a topic: its own, or any a guildmate has said.
	local function FloorKnown(st) return math.max(st.floor or 0, st.heardFloor or 0) end

	--- Holds back what I stamped back at the data's own change time (`b`) and is older than the floor known: it may
	--- be the row whose removal the guild collected and forgot, so it is not synced -- out of the replica, the digest
	--- and every answer, so the digests still agree. The addon keeps its row; `held` (key -> value hash) keeps the
	--- next scan from taking it for new.
	function c.HoldBelow(id, st)
		local floor = FloorKnown(st)
		-- (2026-12-09) no floor, nothing below it: every stamp decoded for nothing, in one frame (31,000 contacts are
		-- all stamped back). Else the keys first and in slices, since records may be written in while it gives way.
		if floor <= 0 then return end
		local keys = {}
		for key in pairs(st.rep) do keys[#keys + 1] = key end
		for i, key in ipairs(keys) do
			if i % 10 == 0 then breathe(1) end
			local rec = st.rep[key]
			local stamp = rec and rec.b and not rec.d and Clock.Decode(rec.h)
			if stamp and stamp.t < floor then
				st.held = st.held or {}
				st.held[key] = rec.x
				st.rep[key] = nil
				Dirty(id, key)
			end
		end
	end

	--- When a topic's data says its record last changed (spec.since), or nil.
	local function Since(spec, key, v)
		if not spec.since then return nil end
		local ok, at = pcall(spec.since, key, v)
		return ok and tonumber(at) or nil
	end

	--- A copy of the value (Copy), read back from the bytes already made.
	local function Fresh(v, bytes)
		if type(v) ~= "table" then return v end
		return bytes and GK.Share.Decode(bytes) or nil
	end

	--- One key of an addon's snapshot against its record (Diff): stamps it as mine when it is new or changed, and adds
	--- it to `changed` when it does.
	local function DiffOne(id, spec, st, key, v, x, size, bytes, changed)
		local rec = st.rep[key]
		if not x or size > Courier.RECORD_MAX then
			OwnDrop(x and "record-too-large" or "not-data", id, key, size)
		elseif rec and rec.k and not rec.d and rec.x ~= x then
			-- kept before: the addon's own value is the one it kept (nothing to do), or it changed it since,
			-- which is a change of mine like any other
			if x ~= rec.k then
				Stamp(st, key, Fresh(v, bytes), x)
				changed[#changed + 1] = key
			end
		elseif rec and (rec.a or rec.u) and not rec.d and rec.x ~= x then
			-- the addon holds something else than the record I wrote in (or it refused it): mine only when its
			-- own rule says mine is strictly better (a better join date, more price samples), so two copies
			-- never overwrite each other back and forth
			if spec.better and spec.better(v, rec.v) then
				Stamp(st, key, Fresh(v, bytes), x)
				changed[#changed + 1] = key
			else
				-- the addon keeps its own and it is no better: the record stays the guild's, its stamp AND its
				-- value's hash, so its version is the same as every guildmate's and the hellos stop asking.
				-- `k` (kept) holds the hash of the value the addon kept, so the next scan knows that value is
				-- not a change of mine, and any other one (an edit, a removal) is.
				rec.a, rec.u, rec.w, rec.k = nil, nil, nil, x
			end
		elseif rec and (rec.a or rec.u or rec.k) then
			rec.a, rec.u, rec.w, rec.k = nil, nil, nil, nil
		elseif (not rec or rec.d or rec.x ~= x) and not (not rec and st.held and st.held[key] == x) then
			-- (a row held back below a floor and unchanged, HoldBelow, is still not synced)
			-- first seen: at the data's own change time (held back when that is below a floor known: it may
			-- be a removal the guild has forgotten); changed since I stamped it: now
			-- (a held row the addon changed is changed now: a kick mark's reason edits without moving its time)
			local at = not rec and not (st.held and st.held[key]) and Since(spec, key, v) or nil
			if at and math.floor(at) < FloorKnown(st) then
				st.held = st.held or {}
				st.held[key] = x
			else
				if st.held then st.held[key] = nil end
				Stamp(st, key, Fresh(v, bytes), x, at)
				changed[#changed + 1] = key
			end
		end
	end

	--- The removal half of Diff: every record the snapshot no longer holds. Walks the replica's keys taken first:
	--- records may be written into it while this gives way, and a table may not gain keys while pairs walks it.
	local function DiffGone(id, spec, st, snap, touched, cache, changed)
		local keys = {}
		for key in pairs(st.rep) do keys[#keys + 1] = key end
		local now = o.now()
		for i, key in ipairs(keys) do
			if i % 10 == 0 then breathe(1) end
			local rec = st.rep[key]
			if snap[key] == nil then cache.encoded[key], cache.hashed[key] = nil, nil end
			-- (a record gone meanwhile, or changed by a guildmate since the snapshot, is the next scan's)
			if rec and not touched[key] then
				if snap[key] == nil and not rec.d and Expired(spec, rec.v, now) then
					Expire(id, spec, st, key, now)   -- past its end: gone everywhere at once, so no removal of mine
				elseif snap[key] == nil and rec.a and not rec.d then
					rec.a, rec.u = nil, true   -- written in, but the addon does not hold it: not a removal of mine
				elseif snap[key] == nil and not rec.d and (rec.k or (not rec.p and not rec.u)) then
					-- gone from the addon: a removal of mine (a kept value too: the addon held its own and removed it)
					Stamp(st, key, nil)
					changed[#changed + 1] = key
				elseif snap[key] == nil and rec.d then
					rec.a, rec.k = nil, nil
				end
			end
		end
	end

	--- Compares an addon's snapshot with the replica: a new or changed value is stamped as mine, a value gone is a
	--- removal. Returns the keys stamped.
	--- (3.2.1) Gives way between records (o.breathe): a key a guildmate's record or a collection changed meanwhile is
	--- left to the next scan, since this snapshot is older than that change. An unchanged value's hash comes from the
	--- session's cache (c.encoded, c.hashed) instead of being worked out again.
	local function Diff(id, spec, st, snap)
		local changed = {}
		local outer = c.scanning[id]
		local touched = {}
		c.scanning[id] = touched
		local encoded = c.encoded[id] or {}
		local hashed = c.hashed[id] or {}
		c.encoded[id], c.hashed[id] = encoded, hashed
		local now = o.now()
		for key, v in pairs(snap) do
			breathe(1)
			-- a value already past its topic's end is no record of mine (the addon's clock and mine may differ by a
			-- second at the edge): left out, so it is never stamped and sent only to be dropped, and its record expires
			if spec.expired and Expired(spec, v, now) then
				snap[key] = nil
			elseif type(key) == "string" and #key <= 120 and not touched[key] then
				-- the value's hash and size, from the cache when it encodes to the same bytes as last time
				local bytes = GK.Share.Encode(v)
				local x = bytes and (encoded[key] == bytes and hashed[key] or nil)
				if bytes and not x then
					x = Hash(bytes)
					encoded[key], hashed[key] = bytes, x
				end
				DiffOne(id, spec, st, key, v, x, bytes and #bytes or 0, bytes, changed)
			end
		end
		for key in pairs(st.held or {}) do
			if snap[key] == nil then st.held[key] = nil end
		end
		DiffGone(id, spec, st, snap, touched, { encoded = encoded, hashed = hashed }, changed)
		c.scanning[id] = outer
		return changed
	end

	--- Writes into a topic's addon every believed record waiting since the addon could not take it (`w`), or with `all`
	--- every one it has not taken (`u`: also those it refused or does not show, as the Sync box coming back on asks).
	--- Never every `u` at each login: a poll a guildmate removed here, or a price from another realm the addon
	--- refused, would be written in again every session. Returns how many were tried.
	local function WriteWaiting(id, spec, all)
		local st = Topic(id)
		if not (st and spec) then return 0 end
		local n = 0
		for key, rec in pairs(st.rep) do
			if (rec.w or (all and rec.u)) and not rec.p then
				ApplyData(id, spec, key, rec)
				n = n + 1
			end
		end
		return n
	end

	--- Scans one data topic (or every one, `id` nil) and sends what changed. Returns how many records were stamped.
	--- A topic's snapshot, in slices (0.15.2). The snapshot runs in a coroutine of its own and is handed `give(units)`;
	--- each time it gives way this scan breathes, so a snapshot of tens of thousands of records (a recruiter's
	--- contacts) is spread over frames instead of holding one. A snapshot that takes no `give` runs as before, in one
	--- go. Its own coroutine rather than a pcall: the client's Lua cannot yield across a pcall, and a raise inside the
	--- coroutine is caught by resume just as pcall caught it. Returns ok and the snapshot (or the error).
	local function Snapshot(spec)
		local co = coroutine.create(spec.snapshot)
		local function give(units) coroutine.yield(units or 1) end
		local ok, res = coroutine.resume(co, give)
		while ok and coroutine.status(co) == "suspended" do
			breathe(type(res) == "number" and res or 1)
			ok, res = coroutine.resume(co)
		end
		return ok, res
	end
	c.Snapshot = Snapshot

	function c.Scan(id)
		if not o.guildKey() then return 0 end   -- not in this courier's guild now: its records are not compared
		if id == nil then
			local total = 0
			for _, spec in ipairs(o.catalog.Topics()) do
				if spec.kind ~= "settings" then total = total + c.Scan(spec.id) end
			end
			return total + c.ScanSettings()
		end
		local spec = Spec(id)
		if not (spec and spec.snapshot and Local(id)) then
			c.able[id] = false
			return 0
		end
		-- able now and not when last asked (or not yet asked this session: installed since the last one): what the
		-- guild sent meanwhile is written in before the addon's own data is compared
		if c.able[id] ~= true then
			c.able[id] = true
			WriteWaiting(id, spec)
		end
		-- the topic is held (and said in my hello) even where I may not write it: guildmates' records come in
		if not (spec.private and not Trusted(MyRank())) then Topic(id, true) end
		if spec.trust == "trusted" and not Trusted(MyRank()) then return 0 end
		local started = ms()
		local ok, snap = Snapshot(spec)
		if not ok or type(snap) ~= "table" then return 0 end
		local st = Topic(id, true)
		local changed = Diff(id, spec, st, snap)
		stats.scans = stats.scans + 1
		if #changed > 0 then
			-- (12 Dec 2026) each key stamped marks its own bucket: the whole digest is no longer built again for one
			for _, key in ipairs(changed) do Dirty(id, key) end
			if #changed <= Courier.BROADCAST_MAX and not spec.private then
				SendRecords(id, changed, "GUILD", nil, GK.Net.PRIORITY.NOW)
			end
		end
		note("courier.scan", ms() - started)
		return #changed
	end

	-- -----------------------------------------------------------------------
	-- Settings: pushed down the ranks
	-- -----------------------------------------------------------------------

	--- A push's settings without those only the guild master's push may set (f.gmOnly): a new table, and the names
	--- left out (a list, or nil when none were).
	local function WithoutGmOnlyNamed(f, leaves)
		if type(f.gmOnly) ~= "function" then return leaves, nil end
		local out, gone = {}, nil
		for path, value in pairs(leaves) do
			local ok, kept, names = pcall(f.gmOnly, path, value)
			if not ok then kept, names = nil, { path } end   -- a guard that raised keeps nothing of that setting
			if kept ~= nil then out[path] = kept end
			for _, name in ipairs(type(names) == "table" and names or {}) do
				gone = gone or {}
				gone[#gone + 1] = name
			end
		end
		return out, gone
	end
	local function WithoutGmOnly(f, leaves) return (WithoutGmOnlyNamed(f, leaves)) end

	--- What a push applies here, without counting or logging what it leaves out (F7's bookkeeping).
	local function TakenPartQuiet(f, win)
		local m = o.member(win.o)
		if m and tonumber(m.rankIndex) == 0 then return win.v end
		return WithoutGmOnly(f, win.v)
	end

	--- What a push applies here: all of it from the guild master; from anyone else, without what only the guild
	--- master sets, each setting dropped counted and written in the Sync log with the pusher's name.
	local function TakenPart(f, win)
		local m = o.member(win.o)
		if m and tonumber(m.rankIndex) == 0 then return win.v end
		local kept, gone = WithoutGmOnlyNamed(f, win.v)
		for _, name in ipairs(gone or {}) do
			Count(stats.dropped, "gm-only")
			TopicStats("settings").drops = TopicStats("settings").drops + 1
			local log = c.ep.log
			if log and log.on then log.Add("dropped", win.o, Courier.KINDS.DELTA, "settings", "gm-only", name) end
		end
		return kept
	end

	--- The record that speaks for a writer's push of a feature: the whole push or the head of one in parts, whichever
	--- was stamped later (a withdrawal among them). Returns it, and whether it is the head of a set.
	function c.Head(st, fid, writerKey)
		local whole, set = st.rep[fid .. "@" .. writerKey], st.rep[Courier.SetKey(fid, writerKey)]
		if not set then return whole, false end
		if whole and Clock.CompareText(whole.h, set.h) > 0 then return whole, false end
		return set, true
	end

	--- Whether what a set's head says can be a set: a whole count of parts, one hash each, a size within the limit.
	local function SetHead(v)
		return type(v) == "table" and type(v.n) == "number" and v.n >= 1 and v.n % 1 == 0
			and v.n <= math.ceil(Courier.SETUP_MAX / Courier.SETUP_PART) and type(v.p) == "table"
			and type(v.s) == "number" and v.s <= Courier.SETUP_MAX
	end

	--- The settings of a push in parts, or nil while a part is missing, not believed, or not the one the head names.
	--- Kept by the head's stamp, so parts of a newer push arriving do not take the present one apart.
	local function Assemble(st, fid, writerKey, head)
		local tag = fid .. "@" .. writerKey
		local kept = c.sets[tag]
		if kept and kept.h == head.h then return kept.v or nil end
		if not SetHead(head.v) then return nil end
		local text = {}
		for i = 1, head.v.n do
			local rec = st.rep[Courier.PartKey(fid, i, writerKey)]
			if not rec or rec.d or rec.p or type(rec.v) ~= "string" or rec.x ~= head.v.p[i] then return nil end
			text[i] = rec.v
		end
		local bytes = table.concat(text)
		local leaves = #bytes == head.v.s and Hash(bytes) == head.v.x and GK.Share.Decode(bytes) or nil
		if type(leaves) ~= "table" then leaves = nil end
		c.sets[tag] = { h = head.h, v = leaves or false }   -- false: every part is here and it is still not a push
		return leaves
	end

	--- One scan's writing of my push of one feature. `Put` stamps a record of mine when its value differs (or `force`),
	--- seals it, and notes it as changed; `Gone` withdraws one.
	local function PushWriter(st, changed)
		local w = {}
		local function Seal(key, stamped)
			if c.SealOwn(st, key, stamped) and not stamped then changed[#changed + 1] = key end
		end
		w.Seal = Seal
		function w.Put(key, v, x, force)
			local rec = st.rep[key]
			local new = force or not rec or rec.d or rec.x ~= x
			if new then
				Stamp(st, key, Copy(v), x)
				changed[#changed + 1] = key
			end
			Seal(key, new and true or false)
		end
		function w.Gone(key)
			local rec = st.rep[key]
			if not rec then return end
			local live = not rec.d
			if live then
				Stamp(st, key, nil)
				changed[#changed + 1] = key
			end
			Seal(key, live)
		end
		--- Withdraws my parts from number `from` on.
		function w.PartsGone(fid, from)
			for i = from, math.ceil(Courier.SETUP_MAX / Courier.SETUP_PART) do w.Gone(Courier.PartKey(fid, i, meKey)) end
		end
		return w
	end

	--- Whether a changed push in parts waits: the parts of the version before may still be in the queue, and each edit
	--- would add its own behind them. Looked at again when the wait is over.
	local function PartsWait(st, fid, x)
		local set = st.rep[Courier.SetKey(fid, meKey)]
		local at = c.partsAt[fid]
		if not at or not set or set.d or type(set.v) ~= "table" or set.v.n == 0 or set.v.x == x then return false end
		local left = Courier.SETUP_GAP * set.v.n - (c.ep.clock() - at)
		if left <= 0 then return false end
		if not c.partsTimer and o.after then
			c.partsTimer = true
			o.after(left, function()
				c.partsTimer = nil
				if not c.stopped then c.ScanSettings() end
			end)
		end
		return true
	end

	--- Writes my push of a feature: whole when it fits one record, in parts when not. What does not speak for the push
	--- is written first and the head last, so the head is the later stamp and whoever hears part of it waits.
	local function WritePush(st, f, leaves, x, size, w)
		local whole, setKey = f.id .. "@" .. meKey, Courier.SetKey(f.id, meKey)
		if size <= Courier.RECORD_MAX then
			local set = st.rep[setKey]
			if set then
				local empty = { n = 0 }
				if set.d or type(set.v) ~= "table" or set.v.n ~= 0 then
					-- (a withdrawn one too: pushed again whole, the set must not read as the withdrawal of it)
					if not set.d then w.Put(setKey, empty, (Courier.ValueHash(empty))) end
				else
					w.Seal(setKey, false)
				end
				w.PartsGone(f.id, 1)
			end
			local _, isSet = c.Head(st, f.id, meKey)
			w.Put(whole, leaves, x, isSet)
			return
		end
		-- (the last push that fitted one record stays as it is, for guildmates whose GuildKeeper reads no parts)
		if st.rep[whole] then w.Seal(whole, false) end
		if PartsWait(st, f.id, x) then return end
		local before = st.rep[setKey] and st.rep[setKey].h
		local bytes = GK.Share.Encode(leaves)
		local head = { n = math.ceil(size / Courier.SETUP_PART), s = size, x = x, p = {} }
		for i = 1, head.n do
			local part = bytes:sub((i - 1) * Courier.SETUP_PART + 1, i * Courier.SETUP_PART)
			head.p[i] = (Courier.ValueHash(part))
			w.Put(Courier.PartKey(f.id, i, meKey), part, head.p[i])
		end
		w.PartsGone(f.id, head.n + 1)
		local rec, isSet = c.Head(st, f.id, meKey)
		w.Put(setKey, head, (Courier.ValueHash(head)), rec ~= nil and not isSet)
		if st.rep[setKey].h ~= before then c.partsAt[f.id] = c.ep.clock() end
	end

	--- Sends the settings records changed: the parts of a large push behind everything else, so nothing else waits.
	--- (A guildmate who misses them compares and gets them in the settings' own place in the queue.)
	local function SendSettings(changed)
		local first, parts = {}, {}
		for _, key in ipairs(changed) do
			local list = key:match("#%d+@") and parts or first
			list[#list + 1] = key
		end
		SendRecords("settings", first, "GUILD", nil, GK.Net.PRIORITY.NOW)
		SendRecords("settings", parts, "GUILD", nil, GK.Net.PRIORITY.BULK)
	end

	--- Whether a feature's settings can be read and written now (f.ready). While they cannot, its push is neither made,
	--- taken nor undone: a passing state would be sent to the guild, or kept as this taker's own.
	local function Ready(f)
		if type(f.ready) ~= "function" then return true end
		local ok, yes = pcall(f.ready)
		return not ok or yes ~= false
	end

	--- The settings features that can be judged now.
	local function ReadyFeatures()
		local out = {}
		for _, f in ipairs(o.catalog.Features()) do if Ready(f) then out[#out + 1] = f end end
		return out
	end

	--- My push of one settings feature, as its Push box stands: written, or withdrawn.
	local function ScanFeature(st, f, w)
		-- nil while my rank is not known yet: a default push neither goes out nor is withdrawn
		local on = c.PushState(f.id)
		if on == false then
			w.Gone(Courier.SetKey(f.id, meKey))
			w.PartsGone(f.id, 1)
			w.Gone(f.id .. "@" .. meKey)
			c.sizes[f.id], c.tooLarge[f.id] = nil, nil
		end
		if on ~= true or not Ready(f) then return end
		local ok, leaves = pcall(f.collect)
		if not ok or type(leaves) ~= "table" then return end
		if MyRank() ~= 0 then leaves = WithoutGmOnly(f, leaves) end
		local x, size = Courier.ValueHash(leaves)
		c.tooLarge[f.id] = nil
		c.sizes[f.id] = size
		if x and size > Courier.SETUP_MAX then
			-- every guildmate would refuse it: never sent, and the Sync page and the Sync log say which and how large
			OwnDrop("setup-too-large", "settings", f.id, size)
			c.tooLarge[f.id] = size
		elseif x then
			c.owned["settings\n" .. f.id] = nil
			WritePush(st, f, leaves, x, size, w)
		end
	end

	--- My push records: per settings feature whose Push box is on, one ("<feature>@<me>") or, too large for that, its
	--- parts and their head; a box switched off withdraws mine (a removal). Then my acknowledgements of the pushes I
	--- took (ScanAcks). Returns how many were stamped.
	function c.ScanSettings()
		if not o.guildKey() then return 0 end
		if not Spec("settings") then return 0 end
		local st = Topic("settings", true)
		if not st then return 0 end
		local changed = {}
		local w = PushWriter(st, changed)
		for _, f in ipairs(o.catalog.Features()) do ScanFeature(st, f, w) end
		c.ScanAcks(changed)
		if #changed > 0 then
			Dirty("settings")
			SendSettings(changed)
		end
		return #changed
	end

	--- The key of my acknowledgement of a feature's push ("<feature>#ack@<me>"). A feature id holds no "#", so it
	--- never starts with a feature's push prefix ("<feature>@"): Winner, here and on older GuildKeepers, never reads one.
	function Courier.AckKey(fid, writerKey) return fid .. "#ack@" .. writerKey end

	--- What I say of the guild master's push of a feature: `h` the push whose settings I took; `n` and `s` one I did not
	--- take, and why ("box": Take is off; "history", "refused", "error"); `s` alone: taken, and what still keeps it from
	--- use here (f.state). `b`: written by 0.18.0 or later. A GuildKeeper before that reads `h` alone.
	local function Acknowledgement(f)
		local h, left = state.applied[f.id], state.untaken and state.untaken[f.id]
		if type(h) ~= "string" then h = nil end
		if not h and not left then return nil end
		if left then return { h = left.n ~= h and h or nil, n = left.n, s = left.s, b = 1 } end
		local ok, why = pcall(f.state or function() end)
		return { h = h, s = ok and type(why) == "string" and why or nil, b = 1 }
	end

	--- Notes that a push was not taken and why, or (`s` nil) that nothing stands in its way. Returns whether that is new.
	local function Untaken(fid, stamp, s)
		state.untaken = state.untaken or {}
		local was = state.untaken[fid]
		if (was and was.n) == (s and stamp or nil) and (was and was.s) == s then return false end
		state.untaken[fid] = s and { n = stamp, s = s } or nil
		return true
	end

	--- My acknowledgements: per feature, the push stamp I last took ({ h = stamp }), so the pusher's Sync screen can
	--- say who took it. Stamped as records of the settings topic, so they reach the pusher by the same catch-up as
	--- everything else (and a relayed one is believed by the same rule as a push). Adds the keys stamped to `changed`
	--- (or sends them itself). Returns how many were stamped.
	function c.ScanAcks(changed)
		local st = Topic("settings", true)
		if not st then return 0 end
		local own = changed == nil
		changed = changed or {}
		local n = 0
		for _, f in ipairs(o.catalog.Features()) do
			local v = Acknowledgement(f)
			if v then
				local key = Courier.AckKey(f.id, meKey)
				local rec = st.rep[key]
				local x = Courier.ValueHash(v)
				if not rec or rec.d or rec.x ~= x then
					Stamp(st, key, v, x)
					changed[#changed + 1] = key
					n = n + 1
				end
			end
		end
		if own and n > 0 then
			Dirty("settings")
			SendRecords("settings", changed, "GUILD", nil, GK.Net.PRIORITY.NOW)
		end
		return n
	end

	--- What became of my push of a feature: { at = when I last pushed it (realm seconds), took = how many guildmates
	--- acknowledged taking exactly that push, names = theirs (sorted) }, { tooLarge = bytes } when Push is on and it is
	--- over Courier.SETUP_MAX, or nil when I have no push of it out.
	function c.PushReport(fid)
		if c.tooLarge[fid] and c.PushOn(fid) then return { tooLarge = c.tooLarge[fid], took = 0, names = {} } end
		local st = Topic("settings")
		if not st then return nil end
		local mine = c.Head(st, fid, meKey)
		if not mine or mine.d then return nil end
		local stamp = Clock.Decode(mine.h)
		local names = {}
		local prefix = fid .. "#ack@"
		for key, rec in pairs(st.rep) do
			if key:sub(1, #prefix) == prefix and not rec.d and not rec.p and type(rec.v) == "table"
				and rec.v.h == mine.h then
				names[#names + 1] = tostring(rec.o)
			end
		end
		table.sort(names)
		return { at = stamp and stamp.t or nil, took = #names, names = names, others = c.PushOthers(fid, mine) }
	end

	--- Everyone known to run GuildKeeper below my rank who has not taken my push of a feature, or cannot use it yet, and
	--- why: { { name, why } } by name. Known: they acknowledged some push once, or said hello this session. Why: what
	--- they say themselves (Acknowledgement), "version" (a GuildKeeper that cannot read these settings), "sending" (online
	--- now) or "away" (not online with me since the push).
	function c.PushOthers(fid, mine)
		local st, users, out = Topic("settings"), {}, {}
		local f = o.catalog.Feature(fid)
		if not st then return out end
		for key, rec in pairs(st.rep) do
			local who = key:match("#ack@(.+)$")
			if who and not rec.d and not rec.p then users[who] = rec.o end
		end
		for key, peer in pairs(stats.peers) do users[key] = users[key] or peer.name end
		for key, name in pairs(users) do
			local m = o.member(name)
			if key ~= meKey and m and (tonumber(m.rankIndex) or 0) > MyRank() then
				local rec = st.rep[Courier.AckKey(fid, key)]
				local v = rec and not rec.d and not rec.p and type(rec.v) == "table" and rec.v or {}
				local peer = stats.peers[key]
				local why
				if v.h == mine.h then
					why = v.s or (f and f.byName and not v.b and "version") or nil
				elseif v.n == mine.h then
					why = v.s or "refused"
				elseif f and f.byName and peer and peer.old then
					why = "version"
				else
					why = m.online and "sending" or "away"
				end
				if why then out[#out + 1] = { name = tostring(m.name or name), why = why } end
			end
		end
		table.sort(out, function(a, b) return a.name < b.name end)
		return out
	end

	--- True once, the first time the guild master's pushes go out only by default (no Push box touched): the line
	--- saying so is printed then and never again.
	function c.DefaultPushNotice()
		if prefs.defaultPushNoted then return false end
		for _, f in ipairs(o.catalog.Features()) do
			if c.PushByDefault(f.id) then
				prefs.defaultPushNoted = true
				return true
			end
		end
		return false
	end

	--- The push a feature takes here: the best-ranked believed push from a writer ranked above me (lower rank index).
	--- Nil when none applies, and why.
	--- Among pushers of the same rank (10 Dec 2026, crack 5 of the sync vault picture; his words, "yes: of two pushers
	--- of the same rank, takers keep the first push until it is withdrawn"): the one this taker took already, while it
	--- stands; else the one pushed first (the older stamp). Before, the newest won, so two officers editing in turn
	--- flipped every taker between their values.
	--- A push in parts comes back put together ({ h, o, r, v, parts }), or with `waiting` while it is not all here: it
	--- keeps its place, so a taker neither falls back to an older push nor takes a lower rank's for a minute.
	function c.Winner(fid)
		local st = Topic("settings")
		if not st then return nil, "none" end
		local mine = MyRank()
		local best, bestRank, why = nil, nil, "none"
		local prefix = fid .. "@"
		local held = state.appliedFrom and GK.Net.NameKey(state.appliedFrom[fid])
		local function Before(rec, other)
			local recHeld, otherHeld = GK.Net.NameKey(rec.o) == held, GK.Net.NameKey(other.o) == held
			if recHeld ~= otherHeld then return recHeld end
			return Clock.CompareText(rec.h, other.h) < 0
		end
		local setPrefix = fid .. "#set@"
		for key, rec in pairs(st.rep) do
			local writer = key:sub(1, #prefix) == prefix and key:sub(#prefix + 1)
				or key:sub(1, #setPrefix) == setPrefix and key:sub(#setPrefix + 1) or nil
			if writer and c.Head(st, fid, writer) == rec and not rec.d and not rec.p and type(rec.v) == "table" then
				local m = o.member(rec.o)
				local rank = m and tonumber(m.rankIndex)
				if rank and rank < mine then
					if not best or rank < bestRank or (rank == bestRank and Before(rec, best)) then
						best, bestRank = rec, rank
					end
				elseif rank then
					why = "rank"
				end
			end
		end
		if best then
			local writer = GK.Net.NameKey(best.o)
			local _, isSet = c.Head(st, fid, writer)
			if isSet then
				local leaves = Assemble(st, fid, writer, best)
				best = { h = best.h, o = best.o, r = best.r, v = leaves, parts = best.v.n, waiting = leaves == nil }
			end
		end
		return best, best and "ok" or why
	end

	--- F7 (the sync wiring diagram, 9 Dec 2026): a withdrawn push used to leave its values on every taker. Now each
	--- setting a push sets is remembered with the value it had here before (state.own[feature][path] = { v = mine }, or
	--- { d = true } for "the shipped default") and the value the push gave it (`t`). When the push this taker took is
	--- withdrawn (a removal) or its pusher no longer ranks above it, each setting that still holds the pushed value
	--- goes back to its own value or the default (f.restore); one changed here since is kept. Then a push that wins in
	--- its place is taken as any push (11 Dec 2026, task:wow-guild-helper-addons:step-6): so the guild master's
	--- trusted ranks, which only his push sets (the 9 Dec rule), go back to this taker's own when he withdraws, even
	--- when an officer's push wins at once. The officer's push cannot set them, and nothing of a withdrawn push stays;
	--- before, they stayed or went depending on whether the officer's push or the withdrawal arrived first.
	local function Same(a, b)
		if a == b then return true end
		if type(a) ~= "table" or type(b) ~= "table" then return false end
		return GK.Share.Encode(a) == GK.Share.Encode(b)
	end

	local function KeepOwn(f, leaves)
		state.own = state.own or {}
		local own = state.own[f.id]
		-- a push taken before own values were kept (an older GuildKeeper): what is here now is that push's, not mine
		local untracked = own == nil and state.applied[f.id] ~= nil
		if not own then own = {}; state.own[f.id] = own end
		local mine -- what is here now: nil not read yet, false not to be had (every value then counts as the default)
		if untracked then mine = false end
		for path, value in pairs(leaves) do
			if not PinnedPath(f, path) then
				if own[path] == nil then
					if mine == nil then
						local ok, got = pcall(f.collect)
						mine = ok and type(got) == "table" and got or false
					end
					if mine and mine[path] ~= nil then own[path] = { v = Copy(mine[path]) } else own[path] = { d = true } end
				end
				own[path].t = Copy(value)
			end
		end
	end

	--- A push taken by an older GuildKeeper and still winning: remembered as taken over the defaults, so withdrawing
	--- it later puts back what it changed (and leaves what was changed here since).
	local function AdoptUntracked(f, win)
		if state.own and state.own[f.id] then return end
		KeepOwn(f, TakenPartQuiet(f, win))
	end

	--- Whether the push this feature took is gone: its record withdrawn, or its pusher known and no longer above me.
	--- Unknown (a roster not read yet, a replica without the record) is not gone: nothing is undone on a guess.
	local function TakenGone(fid)
		local from = state.appliedFrom and state.appliedFrom[fid]
		if type(state.applied[fid]) ~= "string" or not from then return false end
		local st = Topic("settings")
		local rec = st and c.Head(st, fid, tostring(GK.Net.NameKey(from)))
		if not rec then return false end
		if rec.d or rec.z then return true end   -- withdrawn, or let in by a key found false (SealedRelay)
		-- two keys relayed for its writer: nothing of theirs is believed until they are heard themselves
		local pin = rec.p and state.gmKeys and state.gmKeys[GK.Net.NameKey(rec.o)]
		if pin and pin.conflict then return true end
		local m, me = o.member(rec.o), o.member(o.me)
		local rank, mine = m and tonumber(m.rankIndex), me and tonumber(me.rankIndex)
		return rank ~= nil and mine ~= nil and rank >= mine
	end

	--- Writes several settings, `write(path)` each. One refused is tried again once others are in: two that limit each
	--- other (a lowest and a highest level) are each checked against the other's present value, so 50-60 over 1-40 is
	--- refused or taken by which happens to come first. Ends when a pass writes nothing more. Returns how many were
	--- written, whether one raised, and why the last one refused was.
	local function WriteTogether(paths, write)
		local written, raised, reason = 0, false, nil
		local again = paths
		repeat
			local refused, before = {}, written
			for _, path in ipairs(again) do
				local ok, took, why = pcall(write, path)
				if not ok then raised = true
				elseif took == false then refused[#refused + 1], reason = path, why or reason
				else written = written + 1 end
			end
			again = refused
		until #again == 0 or written == before
		return written, raised, reason
	end

	--- Undoes a withdrawn push: each setting it set that still holds the pushed value goes back to this taker's own
	--- value, or the default.
	local function Revert(f)
		local own = state.own and state.own[f.id] or {}
		local paths = {}
		local okNow, now = pcall(f.collect)
		now = okNow and type(now) == "table" and now or {}
		for path, e in pairs(own) do
			if type(e) == "table" and not PinnedPath(f, path) and (e.t == nil or Same(now[path], e.t)) then
				paths[#paths + 1] = path
			end
		end
		local back = WriteTogether(paths, function(path)
			local e = own[path]
			if not e.d then return f.apply(path, Copy(e.v)) end
			return type(f.restore) == "function" and f.restore(path)
		end)
		local from = state.appliedFrom and state.appliedFrom[f.id]
		state.applied[f.id] = nil
		if state.appliedFrom then state.appliedFrom[f.id] = nil end
		if state.own then state.own[f.id] = nil end
		stats.reverted = (stats.reverted or 0) + 1
		local log = c.ep.log
		if log and log.on then log.Add("received", from, Courier.KINDS.DELTA, "settings", "withdrawn", f.id, back) end
		return back
	end
	c.Revert = Revert

	--- Applies every feature's winning push whose Take box is on and that changed since it was last applied.
	local function Resolve()
		local started = ms()
		local applied, noted = 0, false
		for _, f in ipairs(ReadyFeatures()) do
			local win, why = c.Winner(f.id)
			local kept = state.untaken and state.untaken[f.id]
			if kept and (not win or kept.n ~= win.h or (kept.s == "box" and c.TakeOn(f.id))) then
				noted = Untaken(f.id) or noted
			end
			if win and win.v and state.applied[f.id] == win.h then AdoptUntracked(f, win) end
			-- the push taken here is gone: undone FIRST, whether or not another push now wins (11 Dec 2026). Before,
			-- it was undone only when no push won, so a push that won in its place kept what it does not set (the
			-- guild master's trusted ranks under an officer's push) when it arrived before the withdrawal, and lost
			-- them when it arrived after: what a member ended with hung on the order on the wire.
			local gone = TakenGone(f.id) and not (win and state.applied[f.id] == win.h)
			if gone then
				Revert(f)
				applied = applied + 1
			end
			if not win then
				if not gone and why == "rank" then stats.settingsRank = stats.settingsRank + 1 end
			elseif win and not c.TakeOn(f.id) then
				stats.settingsBox = stats.settingsBox + 1
				if state.applied[f.id] ~= win.h then noted = Untaken(f.id, win.h, "box") or noted end
			elseif win and win.waiting then
				stats.settingsWaiting = (stats.settingsWaiting or 0) + 1   -- taken whole or not at all
			elseif win and state.applied[f.id] ~= win.h
				and (c.raised[f.id .. "#" .. win.h] or 0) < Courier.SETTINGS_TRIES then
				-- marked taken BEFORE its apply runs: an apply that announces its change (a setup's, on the bus)
				-- has the pushes judged again, and that must find this one done, not take it again
				local before = state.applied[f.id]
				local part = TakenPart(f, win)
				KeepOwn(f, part)
				state.applied[f.id] = win.h
				local paths = {}
				for path in pairs(part) do
					if PinnedPath(f, path) then stats.pinsKept = stats.pinsKept + 1 else paths[#paths + 1] = path end
				end
				local written, raised, refusal = WriteTogether(paths, function(path)
					return f.apply(path, Copy(part[path]), win.o)   -- who pushed it: the sync log names them
				end)
				if raised then
					-- an apply that raised did not take it: not marked, so a later judging tries again, but only
					-- SETTINGS_TRIES times a session (a setup's apply writes the roster settings before it can raise,
					-- so trying at every judging would overwrite local edits again and again). A refusal, `false`
					-- from the setter's own rules, is an answer and stays taken.
					state.applied[f.id] = before
					local tag = f.id .. "#" .. win.h
					c.raised[tag] = (c.raised[tag] or 0) + 1
					noted = Untaken(f.id, win.h, "error") or noted
				else
					state.appliedFrom = state.appliedFrom or {}
					state.appliedFrom[f.id] = win.o
					noted = Untaken(f.id, win.h, written == 0 and #paths > 0 and (refusal or "refused") or nil) or noted
					applied = applied + 1
					local log = c.ep.log
					if win.parts and log and log.on then
						log.Add("received", win.o, Courier.KINDS.DELTA, "settings", "setup-taken", f.id, win.parts)
					end
				end
			end
		end
		stats.settingsApplied = stats.settingsApplied + applied
		if applied > 0 or noted then
			c.ScanAcks()
			note("courier.settings_push", ms() - started)
		end
		return applied
	end

	function c.ResolveSettings()
		-- not again from inside itself (an apply's bus change): the pass under way judges every feature anyway
		if c.resolving or not o.guildKey() then return 0 end
		c.resolving = true
		local ok, applied = pcall(Resolve)
		c.resolving = nil
		if not ok then error(applied, 0) end
		return applied
	end

	-- -----------------------------------------------------------------------
	-- Collecting old removals
	-- -----------------------------------------------------------------------

	--- Stops this courier: a timer it set (a follow-up hello) that fires later sends nothing.
	function c.Stop() c.stopped = true end

	--- Drops tombstones older than their topic's horizon and moves the topic's floor to the newest one dropped; and
	--- (2026-12-09) every record past its topic's own end (Expire). Gives way between records (o.breathe): it walks the
	--- topics' ids and each replica's keys taken first, since records may be written in while it gives way.
	--- Returns the tombstones dropped and the records expired.
	function c.Collect()
		local now = o.now()
		local dropped, expired = 0, 0
		local ids = {}
		for id in pairs(state.topics) do ids[#ids + 1] = id end
		for _, id in ipairs(ids) do
			local st = state.topics[id]
			local spec = Spec(id)
			local horizon = spec and spec.horizon or Courier.HORIZON
			local keys = {}
			for key in pairs(st and st.rep or {}) do keys[#keys + 1] = key end
			for i, key in ipairs(keys) do
				if i % 10 == 0 then breathe(1) end
				local rec = st.rep[key]
				local stamp = rec and rec.d and Clock.Decode(rec.h)
				if stamp and now - stamp.t > horizon then
					st.rep[key] = nil
					st.floor = math.max(st.floor or 0, stamp.t)
					Dirty(id, key)
					dropped = dropped + 1
				elseif rec and not rec.d and Expired(spec, rec.v, now) then
					Expire(id, spec, st, key, now)
					expired = expired + 1
				end
			end
			if st then c.HoldBelow(id, st) end
		end
		stats.gced = stats.gced + dropped
		return dropped, expired
	end

	--- A topic's records are taken back into its addon after its Sync box comes on (the guild's copy wins), then
	--- what is here only is stamped. `later`: the caller scans it in slices itself (Sync.SetData, 3.2.1).
	function c.Reapply(id, later)
		local spec = Spec(id)
		if not (o.guildKey() and Topic(id) and spec) then return 0 end
		local n = WriteWaiting(id, spec, true)
		c.able[id] = true
		if not later then c.Scan(id) end
		return n
	end

	-- -----------------------------------------------------------------------
	-- The subscriptions
	-- -----------------------------------------------------------------------

	-- Mended once (3.2.0's saved replicas): a record whose addon kept its own value had its value hash replaced by
	-- the addon's while its stamp stayed the guild's, so its version matched nobody's and never would. The hash is
	-- the value's again, and the record is marked kept.
	if not state.mended then
		for _, st in pairs(state.topics) do
			for _, rec in pairs(st.rep or {}) do
				if not rec.d and rec.v ~= nil then
					local x = Courier.ValueHash(rec.v)
					-- the hash 3.2.0 wrote is the addon's kept value's
					if x and x ~= rec.x then rec.x, rec.k = x, rec.x end
				end
			end
		end
		state.mended = 1
	end

	for id, st in pairs(state.topics) do
		for key, rec in pairs(st.rep or {}) do if rec.p then NotePending(id, key, rec) end end
		local spec = Spec(id)
		local horizon = spec and spec.horizon or Courier.HORIZON
		-- the last time the guild was heard about it (a hello, a record taken, a convergence), saved: this session's
		-- "away since"; past the horizon, what I held may hold ghosts
		st.away = math.max(st.lastSync or 0, st.heard or 0)
		if st.away > 0 and o.now() - st.away > horizon then st.stale = true end
	end

	--- One input pin: counted as heard, and the guildmate named as the roster names them: every answer and catch-up
	--- is whispered to that name. The sender of an addon message may carry a ruleset suffix the roster's name lacks
	--- (Forever's gap G-F22), and a whisper to such a name would fail with its error hidden (Net.HideEcho). Net found
	--- the member by the name's key, so who it is does not change.
	local function Pin(kind, fn)
		return function(payload, sender, _, member)
			Count(stats.heard, kind)
			if type(payload.tp) == "string" then TopicStats(payload.tp).inn = TopicStats(payload.tp).inn + 1 end
			local from = (type(member) == "table" and type(member.name) == "string" and member.name ~= "") and member.name
				or sender
			local who = GK.Net.NameKey(from)
			local lists = tonumber(payload.vb) == 1
			local news = who and c.lists[who] ~= lists
			if who then c.lists[who] = lists end
			local ok, why = fn(payload, from, member)
			if news and c.asks[who] and c.asks[who].probed then c.AskNow(who) end   -- how they may be asked is known now
			if ok == false then return true end   -- counted here already; the transport need not count it again
			return ok, why
		end
	end
	local K = Courier.KINDS
	c.pins = { onHello = Pin(K.HELLO, OnHello), onBuckets = Pin(K.BUCKETS, OnBuckets), onKeys = Pin(K.KEYS, OnKeys),
		onDelta = Pin(K.DELTA, OnDelta), onVerify = Pin(K.VERIFY, OnVerify) }
	-- connected from board A: GKNet1's pins into these, through the standard gates (guild, protocol, rank, combat).
	-- Another protocol means one of us needs an update: the gate says so in the sync log and the peer table.
	-- o.hold is the combat gate's holder (the live courier: Sync's Holding); a simulated player has none.
	c.inputs = GK.Board.Connect(GK.Board.Get("A"), "Courier", c.pins, {
		guildKey = o.guildKey, guildField = "g", protocol = Courier.PROTOCOL, protocolField = "v", drop = Drop,
		hold = o.hold,
	}, c.ep.Subscribe)

	return c
end
