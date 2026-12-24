select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Core/Net.lua" -- stamp
-- Net.lua
-- Layer: infrastructure. How one GuildKeeper talks to the GuildKeepers of guildmates (3.1.0-build.6).
--
-- The guild lead, 2026-11-30: "the core addon needs to be able to network with other players running the addon in
-- the same guild so that the exceptions can transfer p2p/group somehow - i know addons can do this". This is the
-- transport; Core/ExceptionSync.lua is the first thing that uses it. Design:
-- docs/design/2026-11-30-guildkeeper-dual-bars-timed-exceptions-p2p.md, section 4.
--
-- THE CHANNEL. Addon messages under one prefix (Net.PREFIX), through GK.AddonChannel (Core/Compat.lua): GUILD to
-- everyone in the guild who runs GuildKeeper, PARTY or RAID to a group, WHISPER to one player. A message is at most
-- 255 bytes, so a payload is cut into chunks and put back together on the other side.
--
-- WHAT A MESSAGE IS. A table written with Share.Encode (Core/Share.lua: strings, numbers, booleans and tables, read
-- back by a parser that builds data and nothing else). NOTHING IN A MESSAGE IS EVER RUN: there is no loadstring
-- here or anywhere a message reaches. In front of it, the Adler-32 of the encoded bytes, checked before the parser
-- sees them. Each chunk is `<kind><id>.<seq>.<n>|<bytes>`, the kind one capital letter.
--
-- WHO IS HEARD. A message from anyone who is not in my guild's roster right now is dropped before it is read,
-- whatever channel it came on (a party member from another guild included). What a guildmate's message may DO is
-- its subscriber's rule (ExceptionSync: records only from the trusted ranks); the transport hands the subscriber
-- the sender's roster record to decide with.
--
-- DORMANT UNTIL USED. Nothing is registered (no prefix, no event) until a feature subscribes, so an install whose
-- features use no sync -- the core alone -- listens to nothing. (Since 2026-12-04 a recruiting install subscribes
-- for the guild's removals, Core/DepartureSync.lua, so a helper never asks back someone the guild removed.)
--
-- THE THROTTLE. The client lets an addon send a burst of messages and then about one a second; past that it drops
-- them, and a flood can disconnect the player. Everything goes through one queue drained by a token bucket
-- (Net.BURST at once, Net.REFILL more each second), so a large catch-up takes longer instead of costing anything.
-- Since 3.2.0 the queue has three priorities (Net.PRIORITY): a change made now and a verify ask go first, a hello next,
-- a catch-up last, so a courier's catch-up of thousands of records never holds up anything a player is waiting for.
-- A fourth, URGENT, goes ahead of them all, for the one message another client is timing against (a welcome claim).
-- Every chunk's wait in the queue is timed (Diagnostics "net.throttle_wait").
--
-- NOTHING IN ANYONE'S CHAT (the guild lead, 2026-12-04: "i cant clutter peoples stuff up"). Only the hidden addon
-- channels (GUILD, PARTY, RAID, WHISPER through CHAT_MSG_ADDON): no chat channel is ever joined. A whisper goes only
-- to a guildmate the roster shows online, checked when it is queued AND again when it leaves the queue (a throttled
-- catch-up can wait minutes, and the player may log off meanwhile): an addon whisper to an offline player makes the
-- game print "No player named ..." in the sender's chat. Should one slip through between two roster updates, that
-- one line is hidden -- only for a name this GuildKeeper whispered in the last WHISPER_ECHO seconds (Net.HideEcho).

local _, GK = ...

local Net = GK.NewModule("Net")

Net.PREFIX = "GKNet1"          -- at most 16 characters (the client's limit)
Net.PROTOCOL = 1
Net.MESSAGE_LIMIT = 255        -- the client's, per addon message
Net.CHUNK = 240                -- what one chunk may carry including its header, under the limit with room
Net.MAX_CHUNKS = 64            -- a payload over ~15 KB is refused rather than sent
Net.ASSEMBLY_TIMEOUT = 30      -- seconds an unfinished payload waits for its NEXT chunk (restarted by each one)
Net.PAYLOAD_BUDGET = 5000      -- bytes a feature should keep one payload under (~23 chunks): split larger ones
Net.MAX_ASSEMBLIES = 8         -- unfinished payloads held per sender
Net.BURST = 8
Net.REFILL = 1                 -- messages per second after the burst
Net.ROSTER_TTL = 10            -- seconds the guild roster index is reused
Net.WHISPER_ECHO = 10          -- seconds a "No player named" line for a name we whispered is hidden
Net.CHANNELS = { GUILD = true, PARTY = true, RAID = true, WHISPER = true }
-- 1 leaves first; a send that names none is NOW (the 3.1 behaviour). URGENT (0) is for a message another GuildKeeper is
-- timing against, never for records: a welcome claim must land inside the other officer's welcome delay, and every
-- sync sends at NOW, so a claim at NOW could wait a minute behind a catch-up (2026-12-05 review). It still takes a
-- token like any chunk, so nothing goes faster than the throttle allows.
-- SETTINGS (0.18.0): the catch-up of pushed settings. It waited in BULK behind thousands of contacts, prices and member
-- numbers at one message a second, so an officer away on the day of a push had not received it after hours together
-- (23 Dec 2026). It is a few dozen messages: ahead of the hellos and every other catch-up, behind what changes now.
Net.PRIORITY = { URGENT = 0, NOW = 1, SETTINGS = 1.5, HELLO = 2, BULK = 3 }
Net.HOLD_RETRY = 2   -- seconds between looks while background traffic is held (opts.hold)
Net.DROP_REASONS = { "non-guild", "wrong-guild", "untrusted-rank", "bad-checksum", "malformed", "duplicate",
	"timeout", "self", "wrong-prefix", "too-large", "send-failed", "unknown-kind", "offline",
	-- an untrusted peer's summary inside the sync's gap (Core/ExceptionSync.lua, 2026-12-04)
	"too-often",
	-- a guildmate's GuildKeeper speaks another sync protocol: one of the two needs an update (2026-12-09, Core/SyncLog.lua)
	"protocol",
	-- a recruiter's or greeter's message without its guild and protocol tag from a GuildKeeper that tags them (F8)
	"untagged" }

-- ---------------------------------------------------------------------------
-- Names
-- ---------------------------------------------------------------------------

-- name -> key, remembered: the roster index keys every guild member (900 names) again after each roster update, and
-- the work (three substitutions and a lower-casing) answered the same for the same name every time (0.15.8). Emptied
-- when it grows past what a guild and its visitors need, so it cannot grow without bound.
local keyOf, keyCount = {}, 0
local KEY_CACHE_MAX = 4096

--- A character's name with no realm and no case, for matching a sender against the roster.
function Net.NameKey(name)
	if type(name) ~= "string" then return nil end
	local key = keyOf[name]
	if key ~= nil then return key or nil end
	local plain = name:gsub("^%s+", ""):gsub("%s+$", ""):gsub("%-[^%-]*$", "")
	key = plain ~= "" and plain:lower() or false
	if keyCount >= KEY_CACHE_MAX then keyOf, keyCount = {}, 0 end
	keyOf[name] = key
	keyCount = keyCount + 1
	return key or nil
end

local ID_ALPHABET = "0123456789abcdefghijklmnopqrstuvwxyz"
local function Base36(n)
	local out = ""
	repeat
		local d = n % 36
		out = ID_ALPHABET:sub(d + 1, d + 1) .. out
		n = math.floor(n / 36)
	until n == 0
	return out
end

-- ---------------------------------------------------------------------------
-- Counters
-- ---------------------------------------------------------------------------

local function NewStats()
	local dropped = {}
	for _, reason in ipairs(Net.DROP_REASONS) do dropped[reason] = 0 end
	return {
		sent = 0, sentChunks = 0, sentBytes = 0, chunked = 0,
		received = 0, receivedChunks = 0, receivedBytes = 0, reassembled = 0,
		dropped = dropped, queuePeak = 0, peers = {}, waitMs = 0, waitPeakMs = 0, waited = 0,
	}
end

-- ---------------------------------------------------------------------------
-- An endpoint: one player's side of the channel
-- ---------------------------------------------------------------------------
-- Everything about the client is passed in, so the suite can run a dozen players in one process
-- (Tests/net.lua) and the live endpoint below is the same code with the client's functions.
--
--   opts.me        this player's name
--   opts.send      fn(prefix, text, channel, target) -> ok   (the client's SendAddonMessage)
--   opts.clock     fn() -> seconds, fractional               (GetTime)
--   opts.member    fn(sender) -> roster record { name, rankIndex } or nil when not in my guild
--   opts.schedule  fn(delay, fn)                             (C_Timer.After); nil = the caller pumps
--   opts.random    fn(lo, hi) -> integer                     (the first message id)
--   opts.online    fn(target) -> false when the roster shows the target offline (nil = not known: sent)
--   opts.whispered fn(target)                                (a whisper left: Net.HideEcho may hide its echo)
--   opts.hold      fn() -> true while background traffic waits   (3.2.1: in combat, a battleground or an arena)
--   opts.log       a sync log (Core/SyncLog.lua, SyncLog.New): what was sent, heard, dropped, and the peer table

function Net.NewEndpoint(opts)
	local ep = {
		me = opts.me,
		meKey = Net.NameKey(opts.me),
		send = opts.send,
		clock = opts.clock,
		member = opts.member,
		schedule = opts.schedule,
		handlers = {},
		queue = {},
		tokens = Net.BURST,
		refilledAt = opts.clock(),
		pumping = false,
		nextId = (opts.random and opts.random(1, 1679615) or 1),
		assemblies = {},   -- senderKey -> { [id] = { n, parts = {}, got, at, kind } }
		done = {},         -- senderKey .. "#" .. id -> time finished, for duplicates
		stats = NewStats(),
		online = opts.online,
		whispered = opts.whispered,
		hold = opts.hold,
		log = opts.log,
	}
	local log = opts.log

	local function Drop(reason)
		ep.stats.dropped[reason] = (ep.stats.dropped[reason] or 0) + 1
		if log then log.Drop(reason) end
		return false, reason
	end
	ep.Drop = Drop

	--- A drop of my own sending (or an expiry), about the message named here: never the one being received, whose
	--- context (log.cur) a reply sent from inside its handler must not overwrite (2026-12-09 review).
	local function DropFor(reason, peer, letter, topic)
		ep.stats.dropped[reason] = (ep.stats.dropped[reason] or 0) + 1
		if log and log.on then log.DropFor(reason, peer, letter, topic) end
		return false, reason
	end

	--- Subscribes `fn(payload, sender, channel, member)` to messages of `kind` (one capital letter).
	function ep.Subscribe(kind, fn)
		if type(kind) ~= "string" or not kind:match("^%u$") or type(fn) ~= "function" then return false end
		ep.handlers[kind] = fn
		return true
	end

	function ep.Unsubscribe(kind)
		ep.handlers[kind] = nil
	end

	local function Refill()
		local now = ep.clock()
		local gained = (now - ep.refilledAt) * Net.REFILL
		if gained > 0 then
			ep.tokens = math.min(Net.BURST, ep.tokens + gained)
			ep.refilledAt = now
		end
	end

	--- Sends what the throttle allows now; schedules itself again while anything is left. Returns how many went.
	function ep.Pump()
		Refill()
		local went = 0
		-- background traffic (hellos and catch-up pages, Net.PRIORITY.HELLO and BULK) waits while `hold` says so; the
		-- queue is in priority order, so once its head waits everything behind it does
		local held = false
		while #ep.queue > 0 and ep.tokens >= 1 do
			if ep.hold and (ep.queue[1].prio or 1) > Net.PRIORITY.NOW and ep.hold() then
				held = true
				break
			end
			local item = table.remove(ep.queue, 1)
			if item.channel == "WHISPER" and ep.online and ep.online(item.target) == false then
				DropFor("offline", item.target, item.kind)    -- logged off while it waited: not sent, no token spent
			else
				ep.tokens = ep.tokens - 1
				local waited = math.max(0, (ep.clock() - (item.at or ep.clock())) * 1000)
				ep.stats.waited = ep.stats.waited + 1
				ep.stats.waitMs = ep.stats.waitMs + waited
				if waited > ep.stats.waitPeakMs then ep.stats.waitPeakMs = waited end
				if waited > 0 and GK.Diagnostics and GK.Diagnostics.Note then GK.Diagnostics.Note("net.throttle_wait", waited) end
				local ok = ep.send(Net.PREFIX, item.text, item.channel, item.target)
				if ok then
					ep.stats.sentChunks = ep.stats.sentChunks + 1
					ep.stats.sentBytes = ep.stats.sentBytes + #item.text
					went = went + 1
					if item.channel == "WHISPER" and ep.whispered then ep.whispered(item.target) end
				else
					DropFor("send-failed", item.target, item.kind)
				end
			end
		end
		if #ep.queue > 0 and ep.schedule and not ep.pumping then
			ep.pumping = true
			ep.schedule(held and Net.HOLD_RETRY or 1 / Net.REFILL, function()
				ep.pumping = false
				ep.Pump()
			end)
		end
		return went
	end

	--- Puts one chunk in the queue behind every chunk of its priority or a higher one (lower number).
	local function Enqueue(item)
		local q = ep.queue
		local at = #q + 1
		while at > 1 and (q[at - 1].prio or 1) > item.prio do at = at - 1 end
		table.insert(q, at, item)
	end

	--- Queues one payload (a table) of `kind` to `channel` (and `target` for a whisper), at `priority` (Net.PRIORITY,
	--- default NOW). Returns true and the number of chunks, or false and why.
	function ep.Send(kind, payload, channel, target, priority)
		local topic = type(payload) == "table" and type(payload.tp) == "string" and payload.tp or nil
		if not Net.CHANNELS[channel] or (channel == "WHISPER") ~= (type(target) == "string" and target ~= "") then
			return DropFor("malformed", target, kind, topic)
		end
		if type(kind) ~= "string" or not kind:match("^%u$") then return DropFor("malformed", target, kind, topic) end
		if channel == "WHISPER" and ep.online and ep.online(target) == false then
			return DropFor("offline", target, kind, topic)
		end
		local bytes = GK.Share.Encode(payload)
		if not bytes then return DropFor("malformed", target, kind, topic) end
		local body = GK.Share.Checksum(bytes) .. bytes
		local id = Base36(ep.nextId)
		ep.nextId = (ep.nextId % 1679615) + 1
		-- the header's size depends on n, so cut with the room the largest header of this payload needs
		local n = 1
		local room
		repeat
			local header = #kind + #id + 1 + #tostring(n) + 1 + #tostring(n) + 1
			room = Net.CHUNK - header
			local need = math.max(1, math.ceil(#body / room))
			if need == n then break end
			n = need
		until false
		if n > Net.MAX_CHUNKS then return DropFor("too-large", target, kind, topic) end
		local prio = tonumber(priority) or Net.PRIORITY.NOW
		local queuedAt = ep.clock()
		for seq = 1, n do
			local piece = body:sub((seq - 1) * room + 1, seq * room)
			Enqueue({ text = kind .. id .. "." .. seq .. "." .. n .. "|" .. piece, channel = channel, target = target, kind = kind,
				prio = prio, at = queuedAt })
		end
		ep.stats.sent = ep.stats.sent + 1
		if n > 1 then ep.stats.chunked = ep.stats.chunked + 1 end
		if #ep.queue > ep.stats.queuePeak then ep.stats.queuePeak = #ep.queue end
		ep.Pump()
		if log then
			log.Sent(channel == "WHISPER" and target or nil)
			if log.on then
				-- how many of this payload's chunks still wait: the throttle, or held while in combat or PvP
				local waiting = 0
				local mark = kind .. id .. "."
				for _, item in ipairs(ep.queue) do if item.text:sub(1, #mark) == mark then waiting = waiting + 1 end end
				if waiting == 0 then
					log.Add("sent", target, kind, topic, nil, nil, nil, nil)
				elseif ep.hold and prio > Net.PRIORITY.NOW and ep.hold() then
					log.Add("held", target, kind, topic, "busy-out", waiting, n)
				else
					log.Add("throttled", target, kind, topic, "throttled", waiting, n)
				end
			end
		end
		return true, n
	end

	--- How many chunks are still queued to `target` (a whisper) at `priority` or below in urgency (any when nil).
	function ep.Pending(target, priority, kind)
		local key, n = Net.NameKey(target), 0
		for _, item in ipairs(ep.queue) do
			if item.target and Net.NameKey(item.target) == key and (not priority or item.prio >= priority)
				and (not kind or item.kind == kind) then
				n = n + 1
			end
		end
		return n
	end

	--- Forgets unfinished payloads and remembered ids older than the timeout. Returns how many payloads timed out.
	function ep.Expire()
		local now, gone = ep.clock(), 0
		for senderKey, list in pairs(ep.assemblies) do
			for id, a in pairs(list) do
				if now - a.at > Net.ASSEMBLY_TIMEOUT then
					list[id] = nil
					gone = gone + 1
					DropFor("timeout", a.sender, a.kind)
				end
			end
			if next(list) == nil then ep.assemblies[senderKey] = nil end
		end
		for key, at in pairs(ep.done) do
			if now - at > Net.ASSEMBLY_TIMEOUT then ep.done[key] = nil end
		end
		return gone
	end

	local function Peer(member, senderKey, sender, version)
		local p = ep.stats.peers[senderKey]
		if not p then
			p = { name = sender }
			ep.stats.peers[senderKey] = p
		end
		p.lastSeen = ep.clock()
		p.rankIndex = member.rankIndex
		if version then p.version = version end
		return p
	end
	ep.Peer = Peer

	--- A whole payload, put back together and read: noted in the log and the peer table, then handed to its
	--- subscriber. (Out of ep.Receive, which the linter's complexity limit holds to the wire's own checks.)
	local function Hand(kind, n, payload, channel, sender, senderKey, member)
		local ver = type(payload.ver) == "string" and payload.ver or nil
		if ver and #ver > 24 then ver = ver:sub(1, 24) end   -- kept in the log and its saved slice: bounded
		local topic = type(payload.tp) == "string" and payload.tp or nil
		if log then
			local cur = log.cur
			cur.letter, cur.topic, cur.ver, cur.proto = kind, topic, ver, tonumber(payload.v)
			log.Heard(senderKey, member.name or sender, ver, tonumber(payload.v), kind)
		end
		ep.stats.received = ep.stats.received + 1
		if n > 1 then ep.stats.reassembled = ep.stats.reassembled + 1 end
		Peer(member, senderKey, sender, ver)
		local ok, accepted, why = pcall(ep.handlers[kind], payload, sender, channel, member)
		if not ok then return Drop("malformed") end
		if accepted == false then
			if why then
				-- a subscriber that logged its own drop (the courier's Drop) is counted here, not logged twice
				if log and log.cur.dropped then
					ep.stats.dropped[why] = (ep.stats.dropped[why] or 0) + 1
				else
					Drop(why)
				end
			end
			return false, why
		end
		-- a subscriber that dropped it itself (the courier counts its own) has logged why; else it was taken
		if log and log.on and not log.cur.dropped then
			log.Add("received", sender, kind, topic, nil, nil, nil, ver)
		end
		return true
	end

	--- One addon message as the client hands it over (CHAT_MSG_ADDON). Returns true when it completed a payload
	--- that a subscriber took, or false and why it went no further.
	function ep.Receive(prefix, text, channel, sender)
		if prefix ~= Net.PREFIX then return false, "wrong-prefix" end   -- another addon's: not ours to count
		local senderKey = Net.NameKey(sender)
		if log then
			local cur = log.cur
			cur.dropped = false
			cur.peer, cur.topic, cur.ver, cur.proto = sender, nil, nil, nil
			-- the letter only while logging: no string is made for an off log
			cur.letter = log.on and type(text) == "string" and text:sub(1, 1) or nil
		end
		if not senderKey then return Drop("malformed") end
		if senderKey == ep.meKey then
			ep.stats.dropped.self = (ep.stats.dropped.self or 0) + 1   -- the guild channel echoes our own back: not logged
			return false, "self"
		end
		ep.stats.receivedChunks = ep.stats.receivedChunks + 1
		ep.stats.receivedBytes = ep.stats.receivedBytes + (type(text) == "string" and #text or 0)
		local member = ep.member(sender)
		if not member then
			if log then log.Stranger(senderKey, sender) end
			return Drop("non-guild")
		end
		if type(text) ~= "string" or #text > Net.MESSAGE_LIMIT then return Drop("malformed") end
		local kind, id, seq, n, piece = text:match("^(%u)(%w+)%.(%d+)%.(%d+)|(.*)$")
		seq, n = tonumber(seq), tonumber(n)
		if not kind or not seq or not n or n < 1 or n > Net.MAX_CHUNKS or seq < 1 or seq > n then
			return Drop("malformed")
		end
		if not ep.handlers[kind] then return Drop("unknown-kind") end
		if ep.done[senderKey .. "#" .. id] then return Drop("duplicate") end
		ep.Expire()
		local list = ep.assemblies[senderKey]
		if not list then
			list = {}
			ep.assemblies[senderKey] = list
		end
		local a = list[id]
		if not a then
			local open = 0
			for _ in pairs(list) do open = open + 1 end
			if open >= Net.MAX_ASSEMBLIES then return Drop("malformed") end
			a = { n = n, kind = kind, parts = {}, got = 0, at = ep.clock(), sender = sender }
			list[id] = a
		elseif a.n ~= n or a.kind ~= kind then
			return Drop("malformed")
		end
		if a.parts[seq] then return Drop("duplicate") end
		a.parts[seq] = piece
		a.got = a.got + 1
		-- the wait is for the next chunk, not the whole payload: a long one drained by a throttled sender arrives
		-- over many seconds and must not be dropped while its chunks are still coming
		a.at = ep.clock()
		if a.got < a.n then return false, "partial" end
		list[id] = nil
		if next(list) == nil then ep.assemblies[senderKey] = nil end
		ep.done[senderKey .. "#" .. id] = ep.clock()
		local body = table.concat(a.parts)
		local check, bytes = body:sub(1, 8), body:sub(9)
		if #check ~= 8 or GK.Share.Checksum(bytes) ~= check then return Drop("bad-checksum") end
		local payload = GK.Share.Decode(bytes)
		if type(payload) ~= "table" then return Drop("malformed") end
		return Hand(kind, a.n, payload, channel, sender, senderKey, member)
	end

	return ep
end

-- ---------------------------------------------------------------------------
-- The live endpoint
-- ---------------------------------------------------------------------------

local live, liveChannel
local rosterIndex, rosterAt, rosterDirty = nil, nil, true
local subscribers = 0
local registered = false
local onMessage, onRoster

--- My guild's roster as `{ [nameKey] = { name, rankIndex, rankName } }`, rebuilt at most every ROSTER_TTL seconds
--- and after the roster changes.
function Net.RosterIndex()
	local now = GK.API.GetTime() or 0
	if rosterIndex and not rosterDirty and rosterAt and now - rosterAt < Net.ROSTER_TTL then return rosterIndex end
	local index = {}
	if GK.API.IsInGuild() then
		local total = GK.API.GetNumGuildMembers() or 0
		for i = 1, total do
			local name, rankName, rankIndex, _, _, _, _, _, online = GK.API.GetGuildRosterInfo(i)
			local key = Net.NameKey(name)
			if key then
				index[key] = { name = name, rankIndex = tonumber(rankIndex) or 99, rankName = rankName, online = online and true or false }
			end
		end
	end
	rosterIndex, rosterAt, rosterDirty = index, now, false
	return index
end

--- The roster record of a sender when they are in my guild now, or nil.
function Net.Member(sender)
	local key = Net.NameKey(sender)
	return key and Net.RosterIndex()[key] or nil
end

-- ---------------------------------------------------------------------------
-- The guild and protocol tag on the recruiters' and greeters' messages (F8)
-- ---------------------------------------------------------------------------
-- F8 (the sync wiring diagram, 9 Dec 2026): the recruiters' claims (kind "R") and the greeters' (kind "W") carried no
-- guild and no protocol, so the wrong-guild and protocol drops the courier makes never applied to them. Now each
-- carries `gu` (the guild key) and `pv` (Net.TAG_PROTOCOL); the courier's own `g` and `v` are not used because a
-- greeter's claim already has a `g` (its guild-line delay). A tagged message from another guild or protocol is
-- dropped. An untagged one comes from a GuildKeeper before this one: taken for one version (Net.ACCEPT_UNTAGGED), each
-- written in the Sync log, unless that guildmate's GuildKeeper has tagged its messages before (then it is dropped:
-- a new client does not send untagged ones).
Net.TAG_PROTOCOL = 1
Net.ACCEPT_UNTAGGED = true   -- one version of compatibility with untagged R and W (set false in the next release)

local tagged = {}   -- name key -> true: a guildmate whose GuildKeeper tags its R and W messages

--- Tags a recruiter's or greeter's payload with this guild and the tag protocol; returns it.
function Net.Tag(payload)
	if type(payload) ~= "table" then return payload end
	payload.gu = GK.Ledger and GK.Ledger.GuildKey and GK.Ledger.GuildKey() or nil
	payload.pv = Net.TAG_PROTOCOL
	return payload
end

--- Forgets which guildmates tag (the suite's fresh start).
function Net.ResetTagged() tagged = {} end

--- The tag's checks as board C's guild and protocol gates see them (Core/Board.lua, Core/SyncBoards.lua): the guild
--- key and protocol in `gu` and `pv`, and one version of compatibility with an older GuildKeeper that tags nothing.
local tagContext
function Net.TagContext()
	if tagContext then return tagContext end
	tagContext = {
		guildKey = function() return GK.Ledger and GK.Ledger.GuildKey and GK.Ledger.GuildKey() end,
		guildField = "gu", protocol = Net.TAG_PROTOCOL, protocolField = "pv",
		drop = function(reason) return false, reason end,
		tagged = function(sender)
			local key = Net.NameKey(sender)
			if key then tagged[key] = true end
		end,
		wrongProtocol = function(payload)
			local log = GK.SyncLog and GK.SyncLog.live
			if log then log.cur.proto = tonumber(payload.pv) end
		end,
		-- untagged: taken from an older GuildKeeper this version (and said so in the sync log, once), refused from a
		-- guildmate whose GuildKeeper has tagged before, or once compatibility ends (Net.ACCEPT_UNTAGGED false)
		untagged = function(sender)
			local key = Net.NameKey(sender)
			if not Net.ACCEPT_UNTAGGED or (key and tagged[key]) then return false, "untagged" end
			local log = GK.SyncLog and GK.SyncLog.live
			if log and log.on then
				local cur = log.cur
				cur.dropped = true   -- logged here, once: taken, from an older GuildKeeper
				log.Add("received", sender, cur.letter, nil, "untagged-older", nil, nil, cur.ver)
			end
			return true
		end,
	}
	return tagContext
end

--- Wraps a subscriber of R or W in the tag's checks: board C's guild and protocol gates (no rank rule, no holder).
function Net.TagGate(fn)
	local ctx = Net.TagContext()
	return GK.Board.gates.guild.make(GK.Board.gates.protocol.make(fn, ctx), ctx)
end

--- Whether the roster shows a guildmate online: false when it shows them offline, nil when they are not in it.
function Net.Online(name)
	local m = Net.Member(name)
	if not m then return nil end
	return m.online == true
end

local echoes = {}   -- nameKey -> time we last whispered them

--- Notes an addon whisper that left, so its "No player named" echo (if any) can be hidden.
function Net.Whispered(name)
	local key = Net.NameKey(name)
	if key then echoes[key] = GK.API.GetTime() or 0 end
end

--- The chat filter: true (hide) for the game's "No player named X is currently playing." when X is someone this
--- GuildKeeper whispered in the last WHISPER_ECHO seconds. Every other system line passes untouched.
function Net.HideEcho(_, _, message)
	local pattern = Net.echoPattern
	-- a line the game keeps secret (in a fight) cannot be read, and trying to raises an error in the chat window
	if not pattern or type(message) ~= "string" or (GK.API.IsSecret and GK.API.IsSecret(message)) then return false end
	local name = message:match(pattern)
	local key = name and Net.NameKey(name)
	local at = key and echoes[key]
	if at and (GK.API.GetTime() or 0) - at <= Net.WHISPER_ECHO then return true end
	return false
end

--- The pattern the echo filter reads, from the client's own localized line (ERR_CHAT_PLAYER_NOT_FOUND_S).
function Net.EchoPattern(format)
	if type(format) ~= "string" or not format:find("%s", 1, true) then return nil end
	local escaped = format:gsub("([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1")
	return "^" .. escaped:gsub("%%%%s", "(.+)", 1) .. "$"
end

--- The live endpoint, made on first use, or nil when this client has no addon messages.
function Net.Live()
	if live then return live end
	liveChannel = liveChannel or GK.AddonChannel()
	if not liveChannel then return nil end
	live = Net.NewEndpoint({
		me = GK.Share and GK.Share.Me and GK.Share.Me() or GK.API.UnitName("player") or "?",
		send = liveChannel.send,
		clock = function() return GK.API.GetTime() or 0 end,
		member = Net.Member,
		schedule = GK.After,
		random = math.random,
		online = Net.Online,
		whispered = Net.Whispered,
		-- set by the courier (Core/SyncCatalog.lua: Sync.Busy), read at each pump
		hold = function() return type(Net.Hold) == "function" and Net.Hold() == true end,
		log = GK.SyncLog and GK.SyncLog.live,
	})
	return live
end

--- Whether this client can sync at all.
function Net.Available()
	return Net.Live() ~= nil
end

--- Subscribes a feature to `kind` on the live endpoint, registering the prefix and the event the first time.
--- Returns false when this client has no addon messages.
function Net.Subscribe(kind, fn)
	local ep = Net.Live()
	if not ep then return false end
	if not ep.Subscribe(kind, fn) then return false end
	subscribers = subscribers + 1
	if not registered then
		registered = true
		liveChannel.register(Net.PREFIX)
		onMessage = function(prefix, text, channel, sender) ep.Receive(prefix, text, channel, sender) end
		onRoster = function() rosterDirty = true end
		GK.On("CHAT_MSG_ADDON", onMessage)
		GK.On("GUILD_ROSTER_UPDATE", onRoster)
		-- a guildmate logging off: the roster index is stale until the next roster update, so mark it now
		GK.OnIfPresent("CHAT_MSG_SYSTEM", onRoster)
		-- ChatFrameUtil's on newer clients, which may no longer have the old global (2026-12-22)
		local util = rawget(_G, "ChatFrameUtil")
		local addFilter = type(util) == "table" and util.AddMessageEventFilter
			or rawget(_G, "ChatFrame_AddMessageEventFilter")
		Net.echoPattern = Net.echoPattern or Net.EchoPattern(rawget(_G, "ERR_CHAT_PLAYER_NOT_FOUND_S"))
		if type(addFilter) == "function" and Net.echoPattern and not Net.filtering then
			Net.filtering = true
			pcall(addFilter, "CHAT_MSG_SYSTEM", Net.HideEcho)
		end
	end
	return true
end

--- Takes a subscription back; the event goes with the last one.
function Net.Unsubscribe(kind)
	if not live or not live.handlers[kind] then return end
	live.Unsubscribe(kind)
	subscribers = math.max(0, subscribers - 1)
	if subscribers == 0 and registered then
		registered = false
		GK.Off("CHAT_MSG_ADDON", onMessage)
		GK.Off("GUILD_ROSTER_UPDATE", onRoster)
		GK.Off("CHAT_MSG_SYSTEM", onRoster)
	end
end

--- Sends on the live endpoint. Returns false when this client has no addon messages.
function Net.Send(kind, payload, channel, target, priority)
	local ep = Net.Live()
	if not ep then return false, "unavailable" end
	return ep.Send(kind, payload, channel, target, priority)
end

--- The live endpoint's counters (a copy of the totals and the drop reasons, the peers as they are), or nil.
function Net.Stats()
	if not live then return nil end
	return live.stats, #live.queue, registered
end
