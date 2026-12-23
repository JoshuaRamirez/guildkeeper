select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Core/ExceptionSync.lua" -- stamp
-- ExceptionSync.lua
-- Layer: infrastructure. Keeps the timed kick exceptions (Core/Exceptions.lua) the same on every guildmate's
-- GuildKeeper (3.1.0-build.6), over Core/Net.lua. Design: docs/design/2026-11-30-guildkeeper-dual-bars-timed-exceptions-p2p.md,
-- section 4.
--
-- THREE MESSAGES.
--   H  HELLO    { v, g, c, h, ver }    to the guild (and the group): my protocol, guild, record count, hash, version
--   S  SUMMARY  { v, g, m, rep, want } whispered: every record's version, key -> "updatedAt:updatedBy"; `want`, the
--                                      keys whose reason a trusted peer was not sent and asks for
--                                      (a list too long for one summary goes a stretch at a time: `lo` and `hi`
--                                      say which keys this one covers, from lo up to but not including hi)
--   D  DELTA    { v, g, r }            whispered (catch-up) or to the guild (a change made here): records, wire form
--
-- ONE ROUND. A peer whose hash differs from a HELLO it hears whispers the sender its SUMMARY. The other side
-- whispers back a DELTA of every record it holds newer than the summary or missing from it, and -- once, `rep` --
-- its own SUMMARY when the summary showed records newer than its own, so the first side sends those. Both then hold
-- the newer of every record: last writer wins on (updatedAt, updatedBy), and a removal is a newer version too.
--
-- THE TRUST RULE. Net already dropped anyone not in my guild. Here: a message for another guild is dropped
-- (wrong-guild); records are taken only from a sender whose rank index is at or above `roster.trustRank` (default 1:
-- the Guild Master and Officers) -- anyone else's DELTA is dropped (untrusted-rank). Everyone running the roster
-- part receives and honours them; only the trusted can introduce, change or relay them. A reason travels only to a
-- trusted recipient: a change goes to the guild without it (flagged `q`), and a trusted peer that takes such a record
-- whispers the sender a SUMMARY with `want`, answered with the record and its reason -- to the trusted only.
--
-- WHEN. A HELLO at login (after the roster has come in), at most every two minutes on a guild roster change, every
-- fifteen minutes, and at once after a change made here (with the change itself sent to the guild as a DELTA).
--
-- A PAIR THAT CANNOT CONVERGE IS ANSWERED ONCE (2026-12-05 review). A guildmate below the trusted ranks may write a
-- record of their own (a clear on the Removed & Left page, /gkeeper kicked, a Kicker press settled): it is newer, so
-- no officer takes it, and they can never send it, so the two hashes differ for good. Answering every HELLO from such
-- a pair with the whole summary cost 12 summary parts and 213 addon messages a round (200 records, 2 officers, 1
-- helper), for ever. So where either side is untrusted, each peer remembers the two hashes it last answered at
-- (theirs, mine) and answers again only when one of them moves (or after ANSWERED_FOR, in case a whisper was lost);
-- and nobody whispers an untrusted peer a summary back for records it holds newer, since nothing it sent would be
-- taken. Two trusted peers always converge, so between them nothing changes.
-- Why the helper's own record still counts in the hash it advertises: leaving it out would make its summary lack
-- that key, every officer would send the guild's copy, and the helper would refuse it as older -- the same loop, one
-- message later. The hash says what the helper holds; the memo stops the guild paying for it more than once.

local _, GK = ...

local Sync = GK.NewModule("ExceptionSync", "roster")

Sync.PROTOCOL = 1
Sync.HELLO_EVERY = 15 * 60
Sync.HELLO_ON_ROSTER_GAP = 120
Sync.HELLO_ON_GROUP_GAP = 60
Sync.LOGIN_DELAY = 8
Sync.SUMMARY_GAP = 20          -- seconds before answering the same peer's HELLO with a summary again
Sync.SUMMARY_PARTS_MAX = 32    -- a summary split into more parts than this is refused (about 4,000 records)
Sync.ANSWERED_FOR = 4 * 60 * 60 -- seconds a pair with an untrusted side is not answered again while neither hash moves
Sync.DEFAULT_TRUST_RANK = 1

-- ---------------------------------------------------------------------------
-- A store the protocol reads and writes
-- ---------------------------------------------------------------------------
-- The live one is Core/Exceptions.lua for this guild. The suite gives each simulated player its own in-memory
-- one (Sync.MemoryStore), with the same merge rule, so a dozen players can converge in one process.

--- The live store over a record module (GK.Exceptions when `kind` is nil; Core/DepartureSync.lua passes its own).
function Sync.LiveStore(kind)
	local function K() return kind or GK.Exceptions end
	return {
		All = function() return K().All() end,
		Versions = function() return K().Versions() end,
		Digest = function(hashOnly) return K().Digest(nil, hashOnly) end,
		Merge = function(rec) return K().Merge(rec, nil, "net") end,
		-- a delta's records taken in as one change, where the record module can (Departures.Batch)
		Batch = function(fn) if K().Batch then return K().Batch(fn) end return fn() end,
	}
end

-- reach-audit: the simulated players of Tests/net.lua. `kind` (optional) is the record module the store keeps:
-- GK.Exceptions by default, GK.Departures for the kick records (Core/DepartureSync.lua).
function Sync.MemoryStore(kind)
	local E = function() return kind or GK.Exceptions end
	local records = {}
	local store = { records = records }
	function store.All()
		local out = {}
		for _, rec in pairs(records) do out[#out + 1] = rec end
		table.sort(out, function(a, b) return a.key < b.key end)
		return out
	end
	function store.Versions()
		local out = {}
		for key, rec in pairs(records) do out[key] = E().Version(rec) end
		return out
	end
	function store.Digest()
		local parts = {}
		for _, rec in ipairs(store.All()) do
			parts[#parts + 1] = rec.key .. "=" .. E().Version(rec) .. (rec.removed and "x" or "")
				.. ":" .. tostring(rec.expiresAt or 0)
		end
		return #parts, GK.Share.Checksum(table.concat(parts, ";"))
	end
	function store.Merge(incoming)
		local rec = E().Validate(incoming)
		if not rec then return "malformed" end
		if E().Future and E().Future(rec) then return "future" end
		local mine = records[rec.key]
		-- a record module with its own rule (Departures.Takes: the future refused, a log reading yields) decides
		if E().Takes then
			local verdict = E().Takes(rec, mine)
			if verdict == "taken" then records[rec.key] = rec end
			return verdict
		end
		if mine and not E().Newer(rec, mine) then
			if not E().Newer(mine, rec) and rec.reason and not mine.reason then mine.reason = rec.reason end
			return E().Newer(mine, rec) and "older" or "same"
		end
		if not rec.reason and mine and mine.reason and mine.addedAt == rec.addedAt and not rec.removed then
			rec.reason = mine.reason
		end
		records[rec.key] = rec
		return "taken"
	end
	return store
end

-- ---------------------------------------------------------------------------
-- One player's side of the protocol
-- ---------------------------------------------------------------------------
--   o.ep         a Net endpoint (Net.NewEndpoint, or the live one)
--   o.store      a store (above)
--   o.guildKey   fn() -> this guild's key
--   o.trustRank  fn() -> the highest rank index whose records are taken
--   o.myRank     fn() -> my own rank index (I send records only when the others would take them)
--   o.version    this GuildKeeper's version, for the peer list
--   o.group      fn() -> "RAID" | "PARTY" | nil
--   o.records    the record module (Validate, Wire, Version, Newer); GK.Exceptions when nil
--   o.kinds      { hello, summary, delta }: the three message letters; H, S and D when nil (the kick records use
--                their own, Core/DepartureSync.lua, so the two syncs never read each other's messages)
--   o.hold       fn(fn) -> fn: the combat gate's holder (the live sync's Sync.Holding); none in a simulation
--   o.op         the diagnostics' name for this sync's timings ("sync" when nil)
--   o.yieldingBy an updatedBy whose records yield to any trusted copy (the removals' "log"): an untrusted peer holding
--                one is sent ours even when theirs is later

function Sync.New(o)
	local R = o.records
	local E = function() return R or GK.Exceptions end
	local kinds = o.kinds or { hello = "H", summary = "S", delta = "D" }
	local op = o.op or "sync"
	local s = {
		ep = o.ep, store = o.store, version = o.version or "?",
		stats = { hellosSent = 0, hellosHeard = 0, summariesSent = 0, deltasSent = 0, rounds = 0, merged = 0,
			older = 0, malformed = 0, lastRoundMs = 0, slowestRoundMs = 0 },
		lastSummaryTo = {},
		-- a per-session start, so a peer's ids after a /reload never match an unfinished gathering of before
		nextSummary = (o.ep.random or math.random)(1, 899999),
		summaryParts = {},   -- senderKey -> { id, parts, got, m, want, rep, at }
		capOffset = {},      -- peerKey -> the group the next summary cut to its size starts at, for that peer
		lastRoundFrom = {},  -- senderKey -> when an untrusted peer's summary was last answered
		answered = {},       -- senderKey -> { theirs, mine, at, left }: the hashes a HELLO across the trust line was
		                     -- answered at, and how many more answers cover the rest of a list sent in stretches
	}
	local clock = o.ep.clock
	-- its part on board B (Core/SyncBoards.lua): the kick exceptions' (H, S, D) or the removals' (K, J, X)
	local board = GK.Board.Get("B")
	local boardPart = kinds.hello == "K" and "DepartureSync" or "ExceptionSync"
	local sends = {}
	for _, kind in pairs(kinds) do
		sends[kind] = function(payload, channel, target, prio) return s.ep.Send(kind, payload, channel, target, prio) end
	end
	local emit = GK.Board.Out(board, boardPart, { Net = sends })
	s.emit = emit

	local function Trusted(member)
		return member ~= nil and (tonumber(member.rankIndex) or 99) <= (o.trustRank() or Sync.DEFAULT_TRUST_RANK)
	end
	s.Trusted = Trusted

	local function IAmTrusted()
		return (tonumber(o.myRank()) or 99) <= (o.trustRank() or Sync.DEFAULT_TRUST_RANK)
	end

	local function Envelope(extra)
		extra.v = Sync.PROTOCOL
		extra.g = o.guildKey()
		return extra
	end

	--- A HELLO to `channel` ("GUILD", or a group channel). Returns whether it was queued.
	function s.Hello(channel)
		if not o.guildKey() then return false end
		local count, hash = o.store.Digest(true)
		local ok = emit[kinds.hello](Envelope({ c = count, h = hash, ver = s.version }), channel or "GUILD")
		if ok then s.stats.hellosSent = s.stats.hellosSent + 1 end
		return ok
	end

	--- Splits `entries` (a list) into groups whose encoded size stays under Net.PAYLOAD_BUDGET.
	local function Groups(entries, encode)
		local groups, cur, size = {}, {}, 0
		for _, e in ipairs(entries) do
			local n = #(GK.Share.Encode(encode(e)) or "") + 8
			if #cur > 0 and size + n > GK.Net.PAYLOAD_BUDGET then
				groups[#groups + 1] = cur
				cur, size = {}, 0
			end
			cur[#cur + 1] = e
			size = size + n
		end
		if #cur > 0 then groups[#groups + 1] = cur end
		return groups
	end

	--- Whether `key` lies in the stretch a summary covers: from `lo` up to but not including `hi`, either one open.
	local function Covers(range, key)
		local lo, hi = range.lo, range.hi
		return not (type(lo) == "string" and key < lo) and not (type(hi) == "string" and key >= hi)
	end

	--- The stretch of `groups` that goes to `target` this time, never more parts than a receiver takes, and the keys it
	--- covers. Thousands of records take several summaries; each peer is taken through the list in turn. Until
	--- 2026-12-23 a cut summary did not say what it covered, so its reader took every record outside it for missing
	--- and whispered them all, every round.
	local function Cut(groups, target, range)
		local most = Sync.SUMMARY_PARTS_MAX
		local peer = GK.Net.NameKey(target)
		if #groups <= most then
			s.capOffset[peer] = nil
			return groups, range
		end
		local offset = s.capOffset[peer] or 0
		if offset >= #groups then offset = 0 end
		s.capOffset[peer] = offset + most
		local start = math.min(offset, #groups - most)
		local out = {}
		for i = 1, most do out[i] = groups[start + i] end
		local after = groups[start + most + 1]
		return out, { lo = start > 0 and out[1][1] or range.lo, hi = after and after[1] or range.hi }
	end

	--- My summary, in as many parts as its size needs (each part names its number and the count, so the other side
	--- answers only once it holds them all). `range` (optional) keeps it to the keys another summary covered. Returns
	--- how many summaries the whole list takes.
	local function SendSummary(target, rep, want, range)
		range = range or {}
		local versions = o.store.Versions()
		local keys = {}
		for key in pairs(versions) do if Covers(range, key) then keys[#keys + 1] = key end end
		table.sort(keys)
		local groups = Groups(keys, function(key) return { [key] = versions[key] } end)
		if #groups == 0 then groups = { {} } end
		local rounds = math.ceil(#groups / Sync.SUMMARY_PARTS_MAX)
		groups, range = Cut(groups, target, range)
		local id = s.nextSummary
		s.nextSummary = (s.nextSummary % 999999) + 1
		for i, group in ipairs(groups) do
			local m = {}
			for _, key in ipairs(group) do m[key] = versions[key] end
			s.stats.summariesSent = s.stats.summariesSent + 1
			emit[kinds.summary](Envelope({ m = m, rep = rep or nil, want = i == 1 and want or nil,
				lo = i == 1 and range.lo or nil, hi = i == 1 and range.hi or nil,
				id = id, part = i, parts = #groups }), "WHISPER", target)
		end
		return rounds
	end

	--- Sends `records` (kept form) as DELTAs to a channel; reasons only when `withReason`.
	local function SendDelta(records, channel, target, withReason)
		if #records == 0 or not IAmTrusted() then return 0 end
		local sent = 0
		-- split by size, so no one payload is long enough to outlast the other side's patience
		for _, group in ipairs(Groups(records, function(rec) return E().Wire(rec, withReason) end)) do
			local wire = {}
			for i = 1, #group do wire[i] = E().Wire(group[i], withReason) end
			if emit[kinds.delta](Envelope({ r = wire }), channel, target) then sent = sent + 1 end
		end
		s.stats.deltasSent = s.stats.deltasSent + sent
		return sent
	end

	--- How my record stands against a peer's summary line `v` ("updatedAt:updatedBy"): "send" (mine is later, or theirs
	--- is a reading that yields to the guild's copy), "theirs" (theirs is later), or nil (the same version). The same
	--- version is the same record; otherwise only the two values a summary carries decide (2026-12-04 review: a
	--- tombstone, or a kick with a time, was always "newer" than its own summary line, and every round re-sent
	--- everything).
	local function Order(rec, v, member)
		if v == E().Version(rec) then return nil end
		local at, by = nil, nil
		if type(v) == "string" then at, by = v:match("^(%d+):(.*)$") end
		at = tonumber(at)
		local mineAt = tonumber(rec.updatedAt) or 0
		local mineBy = tostring(rec.updatedBy or "")
		local mineLater = not at or mineAt > at or (mineAt == at and mineBy > by)
		-- an untrusted peer's own unshared reading (the removals' "log" version) yields to the guild's copy
		-- (Departures.Takes) and can never be sent by them: mine goes, or the two differ for ever
		-- and only when it is the same event: a different removal would be refused as older, every round (2026-12-05)
		local yields = at ~= nil and o.yieldingBy ~= nil and by == o.yieldingBy and not Trusted(member) and IAmTrusted()
			and (E().SameReading == nil or E().SameReading(rec, at))
		if mineLater or yields then return "send" end
		return "theirs"
	end

	-- whether a list holds a reading of my own that yields (o.yieldingBy): only that is worth my summary back when I
	-- may not send; a hand clear of mine no trusted copy replaces would be summarised every round (2026-12-05 review)
	local function HasReading(list)
		if o.yieldingBy == nil then return false end
		for _, rec in ipairs(list) do
			if rec.updatedBy == o.yieldingBy then return true end
		end
		return false
	end

	-- H: answer a HELLO whose hash differs with my summary, at most once per SUMMARY_GAP per peer.
	-- Only a peer whose records count answers: a trusted one (it may hold records the newcomer lacks), or anyone when
	-- the newcomer is trusted (it may hold records they lack). Two helpers never answer each other, so a guild full of
	-- GuildKeepers does not whisper a newcomer once each.
	local function OnHello(payload, sender, _, member)
		s.stats.hellosHeard = s.stats.hellosHeard + 1
		local _, hash = o.store.Digest(true)
		if payload.h == hash then return true end
		local trusted = Trusted(member)
		if not (IAmTrusted() or trusted) then return true end
		local key = GK.Net.NameKey(sender)
		local last = s.lastSummaryTo[key]
		if last and clock() - last < Sync.SUMMARY_GAP then return true end
		-- across the trust line, the same two hashes are answered once: an untrusted side's own record keeps them apart
		-- for good, and answering it again changes nothing (see A PAIR THAT CANNOT CONVERGE, above)
		local memo
		if not (IAmTrusted() and trusted) then
			memo = s.answered[key]
			if memo and memo.theirs == payload.h and memo.mine == hash and clock() - memo.at < Sync.ANSWERED_FOR then
				if memo.left <= 0 then return true end
				memo.left = memo.left - 1
			else
				memo = { theirs = payload.h, mine = hash, at = clock() }
				s.answered[key] = memo
			end
		end
		s.lastSummaryTo[key] = clock()
		local rounds = SendSummary(sender, false)
		if memo and not memo.left then memo.left = rounds - 1 end
		return true
	end

	--- A summary in parts, kept until every part is in (a newer summary from the same peer starts over). Returns the
	--- whole summary, or nil with what the caller answers: true (waiting for the rest), or false and the reason.
	local function Gather(payload, sender)
		local parts = tonumber(payload.parts) or 1
		if parts <= 1 then return payload end
		local part = tonumber(payload.part)
		if not part or part < 1 or part > parts or parts > Sync.SUMMARY_PARTS_MAX then return nil, false, "malformed" end
		local key = GK.Net.NameKey(sender)
		local acc = s.summaryParts[key]
		-- a new id, a different count, part 1 again, or a gathering left unfinished too long: start over
		if not acc or acc.id ~= payload.id or acc.parts ~= parts or part == 1
			or clock() - (acc.at or 0) > GK.Net.ASSEMBLY_TIMEOUT * 2 then
			acc = { id = payload.id, parts = parts, got = {}, n = 0, m = {} }
			s.summaryParts[key] = acc
		end
		acc.at = clock()
		if acc.got[part] then return nil, false, "duplicate" end
		acc.got[part] = true
		acc.n = acc.n + 1
		for k, v in pairs(payload.m) do acc.m[k] = v end
		for _, field in ipairs({ "want", "lo", "hi" }) do
			if payload[field] then acc[field] = payload[field] end
		end
		if payload.rep then acc.rep = true end
		if acc.n < parts then return nil, true end
		s.summaryParts[key] = nil
		return acc
	end

	-- S: send what they lack; and, once, my summary when they hold something newer.
	local function OnSummary(payload, sender, _, member)
		if type(payload.m) ~= "table" then return false, "malformed" end
		local whole, answer, why = Gather(payload, sender)
		if not whole then return answer, why end
		payload = whole
		-- an untrusted peer's summaries are answered at most once per SUMMARY_GAP: each may ask for every record, and
		-- nothing an untrusted peer holds is taken anyway (2026-12-04 review: a guildmate could make every officer
		-- whisper the whole list again and again)
		if not Trusted(member) then
			local from = GK.Net.NameKey(sender)
			local last = s.lastRoundFrom[from]
			if last and clock() - last < Sync.SUMMARY_GAP then return false, "too-often" end
			s.lastRoundFrom[from] = clock()
		end
		local started = GK.ClockMs()
		s.stats.rounds = s.stats.rounds + 1
		local theirs = payload.m
		local newer, theyHaveNewer = {}, false
		local mineByKey = {}
		for _, rec in ipairs(o.store.All()) do
			mineByKey[rec.key] = rec
			-- a record outside the stretch their summary covers is not missing there: it was not asked about
			local order = Covers(payload, rec.key) and Order(rec, theirs[rec.key], member) or nil
			if order == "send" then newer[#newer + 1] = rec
			elseif order == "theirs" then theyHaveNewer = true end
		end
		for key in pairs(theirs) do
			if type(key) == "string" and not mineByKey[key] then theyHaveNewer = true end
		end
		-- the reasons a trusted peer asked for, with the records they belong to (never to anyone else)
		if type(payload.want) == "table" and Trusted(member) then
			local sending = {}
			for _, rec in ipairs(newer) do sending[rec.key] = true end
			for _, key in ipairs(payload.want) do
				local rec = mineByKey[key]
				if rec and rec.reason and not sending[key] then
					newer[#newer + 1] = rec
					sending[key] = true
				end
			end
		end
		local sent = SendDelta(newer, "WHISPER", sender, Trusted(member))
		-- my summary back when they hold something newer -- only to a trusted peer: an untrusted one's records would
		-- never be taken, so asking for them is a whole summary for nothing, every round (2026-12-05 review); and when
		-- I hold something newer I may not send (I am not trusted), so a trusted peer sees it and can send its copy over
		-- a reading of mine that yields (o.yieldingBy)
		if ((theyHaveNewer and Trusted(member)) or (sent == 0 and not IAmTrusted() and HasReading(newer)))
			and not payload.rep then
			SendSummary(sender, true, nil, { lo = payload.lo, hi = payload.hi })
		end
		local ms = GK.ClockMs() - started
		s.stats.lastRoundMs = ms
		if ms > s.stats.slowestRoundMs then s.stats.slowestRoundMs = ms end
		if GK.Diagnostics and GK.Diagnostics.Note then GK.Diagnostics.Note(op .. ".summary", ms) end
		return true
	end

	-- D: records, taken only from the trusted ranks.
	local function OnDelta(payload, sender)   -- its sender's rank was judged at the rank gate (trusted only)
		if type(payload.r) ~= "table" then return false, "malformed" end
		local started = GK.ClockMs()
		local taken = 0
		local want = {}
		local function Take()
			for _, wire in ipairs(payload.r) do
				local result = o.store.Merge(wire)
				-- a reason left out for the guild channel: a trusted peer asks the sender for it
				if type(wire) == "table" and wire.q and IAmTrusted() and (result == "taken" or result == "same") then
					local kept
					for _, rec in ipairs(o.store.All()) do if rec.key == wire.k then kept = rec break end end
					if kept and not kept.reason then want[#want + 1] = kept.key end
				end
				if result == "taken" then
					taken = taken + 1
				elseif result == "malformed" then
					s.stats.malformed = s.stats.malformed + 1
					s.ep.Drop("malformed")
				elseif result == "older" then
					s.stats.older = s.stats.older + 1
				elseif result == "future" then
					-- dated over a day ahead (a wrong clock): it would beat every later edit until then
					s.stats.future = (s.stats.future or 0) + 1
					s.ep.Drop("future")
				end
			end
		end
		if o.store.Batch then o.store.Batch(Take) else Take() end
		s.stats.merged = s.stats.merged + taken
		if #want > 0 then SendSummary(sender, true, want) end
		if GK.Diagnostics and GK.Diagnostics.Note then GK.Diagnostics.Note(op .. ".delta", GK.ClockMs() - started) end
		return true
	end

	-- connected from board B: GKNet1's letters into these, through guild, protocol, rank (records only from the trusted
	-- ranks), combat. o.hold is the combat gate's holder (the live sync's Sync.Holding); a simulated player has none.
	s.inputs = GK.Board.Connect(board, boardPart, { onHello = OnHello, onSummary = OnSummary, onDelta = OnDelta }, {
		guildKey = o.guildKey, guildField = "g", protocol = Sync.PROTOCOL, protocolField = "v",
		drop = function(reason) return false, reason end, ranks = { trusted = Trusted }, hold = o.hold,
	}, s.ep.Subscribe)

	--- A change made here: the record to the guild (and the group) at once, without its reason (a trusted peer asks
	--- for that, above); the caller then sends a HELLO, so anyone who missed it catches up.
	function s.Changed(rec)
		if not rec then return 0 end
		-- one record, or a list of them (a batch: Departures.Batch hands a whole log read over at once)
		local list = rec.key and { rec } or rec
		if #list == 0 then return 0 end
		local sent = SendDelta(list, "GUILD", nil, false)
		local group = o.group and o.group()
		if group then sent = sent + SendDelta(list, group, nil, false) end
		return sent
	end

	return s
end

-- ---------------------------------------------------------------------------
-- The live sync
-- ---------------------------------------------------------------------------

local live
local generation = 0
local lastRosterHello, lastGroupHello = -math.huge, -math.huge
local onLocal, onRoster, onGroup

--- This character's guild rank index, or 99 when the roster does not have it yet.
local function MyRank()
	local me = GK.Net.Member(GK.Share.Me())
	return me and me.rankIndex or 99
end

--- The highest rank index whose records are taken (roster.trustRank).
function Sync.TrustRank()
	return tonumber(GK.Config.Get("roster.trustRank")) or Sync.DEFAULT_TRUST_RANK
end

--- Whether this character's records are taken by the others (rank at or above roster.trustRank).
function Sync.IAmTrusted()
	return MyRank() <= Sync.TrustRank()
end

--- The live sync, or nil when it is not running (roster off, or no addon messages on this client).
function Sync.Live()
	return live
end

local function Clock() return GK.API.GetTime() or 0 end

local function Periodic(gen)
	GK.After(Sync.HELLO_EVERY, function()
		if gen ~= generation or not live then return end
		live.Hello("GUILD")
		Periodic(gen)
	end)
end

function Sync:OnEnable()
	if live then return end
	GK.Exceptions.Purge()
	if not GK.Net.Live() then return end
	generation = generation + 1
	local gen = generation
	local subscribed = {}
	local ep = {
		clock = Clock,
		stats = GK.Net.Live().stats,
		Drop = GK.Net.Live().Drop,
		-- F4 (the sync wiring diagram, 9 Dec 2026): held in combat, a battleground or an arena like the courier. What
		-- it sends goes at HELLO priority, which the transport holds while busy (Net.Hold); what it hears is held and
		-- taken after (Sync.Holding). Before, both ran on in combat at NOW priority.
		Send = function(kind, payload, channel, target, priority)
			return GK.Net.Send(kind, payload, channel, target, priority or GK.Net.PRIORITY.HELLO)
		end,
		Subscribe = function(kind, fn)
			subscribed[#subscribed + 1] = kind
			return GK.Net.Subscribe(kind, fn)
		end,
	}
	live = Sync.New({
		ep = ep,
		hold = function(fn) return GK.Sync.Holding(fn, "exceptions") end,   -- board B's combat gate
		store = Sync.LiveStore(),
		guildKey = function() return GK.Ledger.GuildKey() end,
		trustRank = Sync.TrustRank,
		myRank = MyRank,
		version = GK.version,
		group = GK.GroupChannel,
	})
	live.kinds = subscribed
	onLocal = function(rec, source)
		if source == "local" and live then
			live.Changed(rec)
			live.Hello("GUILD")
		end
	end
	onRoster = function()
		local now = Clock()
		if live and now - lastRosterHello >= Sync.HELLO_ON_ROSTER_GAP then
			lastRosterHello = now
			live.Hello("GUILD")
		end
	end
	onGroup = function()
		local now = Clock()
		local channel = GK.GroupChannel()
		if live and channel and now - lastGroupHello >= Sync.HELLO_ON_GROUP_GAP then
			lastGroupHello = now
			live.Hello(channel)
		end
	end
	GK.Bus.Subscribe("exceptions", onLocal)
	GK.On("GUILD_ROSTER_UPDATE", onRoster)
	GK.OnIfPresent("GROUP_ROSTER_UPDATE", onGroup)
	-- the first HELLO once the roster has had time to arrive, so the trust rule can read the ranks
	GK.After(Sync.LOGIN_DELAY, function()
		if gen ~= generation or not live then return end
		lastRosterHello = Clock()
		live.Hello("GUILD")
	end)
	Periodic(gen)
end

function Sync:OnDisable()
	generation = generation + 1
	if onLocal then GK.Bus.Unsubscribe("exceptions", onLocal) end
	if onRoster then GK.Off("GUILD_ROSTER_UPDATE", onRoster) end
	if onGroup then GK.Off("GROUP_ROSTER_UPDATE", onGroup) end
	onLocal, onRoster, onGroup = nil, nil, nil
	if live then
		for _, kind in ipairs(live.kinds or {}) do GK.Net.Unsubscribe(kind) end
	end
	live = nil
end

--- What /gk diag says about the sync: one table of the counters, or nil when it is not running.
function Sync.Status()
	if not live then return nil end
	local stats, queued, listening = GK.Net.Stats()
	local count, hash, active = GK.Exceptions.Digest()
	return { sync = live.stats, net = stats, queued = queued or 0, listening = listening == true,
		records = count, live = active or 0, hash = hash, trustRank = Sync.TrustRank(), myRank = MyRank() }
end
