select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Core/SyncLog.lua" -- stamp
-- SyncLog.lua
-- Layer: infrastructure. The sync's log, readable in the game (9 Dec 2026). The guild lead, 19:33: "i'd like to see
-- some logs on the sync feature", "in the game i mean". An officer's GuildKeeper said "0 guildmates seen with
-- GuildKeeper" while the guild master's worked, and nothing in the game said why.
--
-- TWO THINGS ARE KEPT.
--   The PEER TABLE: every guildmate whose GuildKeeper was heard (or who sent and was refused), with the version and
--   sync protocol their messages carried, when they were last heard, and how many messages went each way. Numbers
--   only, kept always (a few table writes per message): it is what answers "why does it say 0 guildmates seen".
--   The LOG: a ring of the last SyncLog.MAX entries, one per message sent, received, dropped, held or refused: a time,
--   a direction, the peer, their version, the topic and kind, the outcome and its reason. An entry is a small table of
--   values the transport already holds; no text is made until the log page shows it. And none is made at all unless
--   the log is switched on (the "Keep logging" box) or the log page is open: every call site reads `log.on` first, so
--   a log that is off costs one field read per message.
--
-- ON BY DEFAULT (9 Dec 2026, 23:00). The guild lead: "can the sync log turn on automatically", after a guildmate's
-- install found bugs while its log was off, so the first failure was never written down. The live log keeps logging
-- from the first load, for everyone. Only a player who turns it off (/gkeeper sync log off, or unticking the box) is
-- marked `GuildKeeperDB.syncLog.off`, and that mark holds over every /reload until they turn it on again. A save from
-- before this (0.8.1 to 0.10.0) wrote `keep = false` at every logout whether or not anyone touched the box, so it
-- cannot tell "never ticked" from "unticked": it is read as on, and the old field is dropped at the next logout.
--
-- QUIET IN COMBAT AND PVP. While Sync.Busy would say so (in combat, inside a battleground or an arena) the kept log
-- makes no entries (`log.quiet`, set from the combat and zone events, so a message costs one field read there too);
-- the log page held open still shows what happens. The guild lead's 8 Dec "script ran too long" in PvP is why.
--
-- THE COST. SyncLog.MAX entries in memory (300), the newest SyncLog.SAVE (100) in the saved file at logout, replacing
-- the last slice: the saved file never grows past it. Tests/synclog.lua measures 100 entries at their longest.
--
-- WHERE IT IS READ. Options -> Sync log (UI/SyncLogFrame.lua; "Show log" on the Sync page), /gkeeper sync log, and
-- /gkeeper sync peers (the peer table, in chat). The last SyncLog.SAVE entries are kept at logout (GuildKeeperDB.syncLog),
-- so a /reload does not lose what led up to it.
--
-- A LOG PER ENDPOINT. SyncLog.New() makes one; the live endpoint (Core/Net.lua) has SyncLog.live, a simulated player in
-- the suites its own, so two clients of different versions each say what they saw.

local _, GK = ...
local L = GK.L
local format = string.format

local SyncLog = {}
GK.SyncLog = SyncLog

SyncLog.MAX = 300    -- entries kept in memory
SyncLog.SAVE = 100   -- entries kept at logout

-- What each message letter on the shared prefix is (Core/Net.lua's kinds): the sync it belongs to and what it does.
-- Courier: Core/Courier.lua; ExceptionSync H S D; DepartureSync K J X; the Welcomer's claims W; the recruiters' R.
SyncLog.KINDS = {
	C = { sync = "courier", kind = "hello" }, B = { sync = "courier", kind = "catch-up" },
	P = { sync = "courier", kind = "catch-up" }, E = { sync = "courier", kind = "push" },
	V = { sync = "courier", kind = "verify" },
	H = { sync = "exceptions", kind = "hello" }, S = { sync = "exceptions", kind = "catch-up" },
	D = { sync = "exceptions", kind = "push" },
	K = { sync = "departures", kind = "hello" }, J = { sync = "departures", kind = "catch-up" },
	X = { sync = "departures", kind = "push" },
	W = { sync = "welcome", kind = "claim W" }, R = { sync = "contacts", kind = "claim R" },
}

--- The sync protocol this GuildKeeper speaks for a message letter, or nil when that sync has none.
function SyncLog.OurProtocol(letter)
	local k = SyncLog.KINDS[letter]
	if not k then return nil end
	if k.sync == "courier" then return GK.Courier and GK.Courier.PROTOCOL end
	if k.sync == "exceptions" or k.sync == "departures" then return GK.ExceptionSync and GK.ExceptionSync.PROTOCOL end
	if k.sync == "welcome" or k.sync == "contacts" then return GK.Net and GK.Net.TAG_PROTOCOL end
	return nil
end

--- What a peer's version stands as against mine: "ok", "older" (theirs speaks an older protocol), "newer", or nil.
function SyncLog.Compare(theirs, ours)
	theirs, ours = tonumber(theirs), tonumber(ours)
	if not theirs or not ours then return nil end
	if theirs == ours then return "ok" end
	return theirs < ours and "older" or "newer"
end

local function NameKey(name)
	return GK.Net and GK.Net.NameKey and GK.Net.NameKey(name) or (type(name) == "string" and name:lower() or nil)
end

--- A new log. `opts.clock` fn() -> seconds for the entries' times (GK.Now live: realm seconds, shown as a time of day).
function SyncLog.New(opts)
	opts = opts or {}
	local log = {
		on = false,        -- whether entries are made: kept or viewing (log.Refresh)
		keep = false,      -- the "Keep logging" box
		viewing = false,   -- the log page is open
		quiet = false,     -- in combat, or inside a battleground or an arena: the kept log waits (the page still logs)
		ring = {}, head = 0, count = 0,
		built = 0,         -- entries made this session: the suite's proof that an off log makes none
		peers = {},        -- nameKey -> { name, ver, proto, ours, status, last, inn, out }
		guildOut = 0,      -- messages to the whole guild (they reach every peer)
		clock = opts.clock or function() return 0 end,
		-- the message being handled now (Net.Receive sets it, Net.Send for its own drops): what a drop deep inside a
		-- subscriber (the courier's record checks) is about. Plain values, nothing made.
		cur = { peer = nil, letter = nil, topic = nil, ver = nil, proto = nil, dropped = false },
	}

	function log.Refresh() log.on = log.viewing or (log.keep and not log.quiet) end

	--- One entry. `dir` "sent" | "received" | "dropped" | "held" | "refused" | "throttled"; `reason` a word
	--- (Net.DROP_REASONS, Courier.DROPS and the few below), `a1`, `a2` its values. Callers check log.on first.
	function log.Add(dir, peer, letter, topic, reason, a1, a2, ver)
		if not log.on then return nil end
		log.head = log.head % SyncLog.MAX + 1
		local e = log.ring[log.head]
		if e then
			e.t, e.dir, e.peer, e.letter, e.topic, e.reason, e.a1, e.a2, e.ver = log.clock(), dir, peer, letter, topic,
				reason, a1, a2, ver
		else
			e = { t = log.clock(), dir = dir, peer = peer, letter = letter, topic = topic, reason = reason, a1 = a1,
				a2 = a2, ver = ver }
			log.ring[log.head] = e
		end
		if log.count < SyncLog.MAX then log.count = log.count + 1 end
		log.built = log.built + 1
		return e
	end

	--- A drop while a message is being handled: logged with that message's peer, kind and topic.
	function log.Drop(reason, topic)
		local cur = log.cur
		cur.dropped = true
		if not log.on then return end
		local a1, a2
		if reason == "protocol" then a1, a2 = cur.proto, SyncLog.OurProtocol(cur.letter) end
		local dir = (reason == "non-guild" or reason == "wrong-guild") and "refused" or "dropped"
		log.Add(dir, cur.peer, cur.letter, topic or cur.topic, reason, a1, a2, cur.ver)
	end

	--- A drop named outright (my own sending, an expiry): leaves the message being received alone.
	function log.DropFor(reason, peer, letter, topic)
		if not log.on then return end
		log.Add("dropped", peer, letter, topic, reason)
	end

	--- What the message being handled is, kept to put back later (a message held in combat, taken after).
	function log.Context()
		local cur = log.cur
		return { peer = cur.peer, letter = cur.letter, topic = cur.topic, ver = cur.ver, proto = cur.proto }
	end

	--- Puts a kept context back as the message being handled.
	function log.Restore(ctx)
		local cur = log.cur
		cur.dropped = false
		if type(ctx) ~= "table" then
			cur.peer, cur.letter, cur.topic, cur.ver, cur.proto = nil, nil, nil, nil, nil
			return
		end
		cur.peer, cur.letter, cur.topic, cur.ver, cur.proto = ctx.peer, ctx.letter, ctx.topic, ctx.ver, ctx.proto
	end

	--- The entries, oldest first.
	function log.Entries()
		local out = {}
		local start = log.count < SyncLog.MAX and 1 or log.head + 1
		for i = 0, log.count - 1 do
			out[#out + 1] = log.ring[(start - 1 + i) % SyncLog.MAX + 1]
		end
		return out
	end

	function log.Clear()
		log.ring, log.head, log.count = {}, 0, 0
	end

	-- -------------------------------------------------------------------
	-- The peer table (always kept)
	-- -------------------------------------------------------------------

	local function Peer(key, name)
		local p = log.peers[key]
		if not p then
			p = { name = name, inn = 0, out = 0 }
			log.peers[key] = p
		end
		if name then p.name = name end
		return p
	end

	--- A whole message heard from a guildmate (after reassembly), with what its envelope says of them.
	function log.Heard(key, name, ver, proto, letter)
		if not key then return end
		local p = Peer(key, name)
		p.inn = p.inn + 1
		p.last = log.clock()
		p.status = nil   -- in the guild after all (a refusal before was a roster not read yet)
		if type(ver) == "string" then p.ver = ver end
		local ours = SyncLog.OurProtocol(letter)
		proto = tonumber(proto)
		if proto ~= nil and ours ~= nil then
			-- per sync: the courier and the exception sync each have a protocol, and one in step must not hide the
			-- other's mismatch (2026-12-09 review)
			local sync = SyncLog.KINDS[letter].sync
			p.cmp = p.cmp or {}
			p.cmp[sync] = SyncLog.Compare(proto, ours)
			if sync == "courier" or p.cmp[sync] ~= "ok" or p.proto == nil then p.proto, p.ours = proto, ours end
		end
	end

	--- A message from someone my roster does not show in my guild: listed, so a roster that knows nobody shows up.
	function log.Stranger(key, name)
		if not key then return end
		local p = Peer(key, name)
		p.refused = (p.refused or 0) + 1
		p.last = log.clock()
		p.status = "not-in-roster"
	end

	--- A message whispered to one guildmate, or (no target) sent to the whole guild.
	function log.Sent(target)
		if target then
			local key = NameKey(target)
			if key then
				local p = log.peers[key] or Peer(key, target)
				p.out = p.out + 1
			end
		else
			log.guildOut = log.guildOut + 1
		end
	end

	--- The peer table's rows, most recently heard first: { name, ver, proto, ours, state, last, inn, out, refused }.
	function log.Peers()
		local rows = {}
		for _, p in pairs(log.peers) do
			local state = p.status
			if not state then
				local off
				for _, cmp in pairs(p.cmp or {}) do
					if cmp == "older" or cmp == "newer" then off = cmp end
				end
				state = off and ("update-" .. off) or (p.ver and "ok" or "unknown")
			end
			rows[#rows + 1] = { name = p.name, ver = p.ver, proto = p.proto, ours = p.ours, state = state, last = p.last,
				inn = p.inn, out = p.out + log.guildOut, refused = p.refused or 0 }
		end
		table.sort(rows, function(a, b)
			if (a.last or 0) ~= (b.last or 0) then return (a.last or 0) > (b.last or 0) end
			return tostring(a.name) < tostring(b.name)
		end)
		return rows
	end

	return log
end

-- ---------------------------------------------------------------------------
-- The words (only when shown)
-- ---------------------------------------------------------------------------

local OUTCOME = { sent = "SYNCLOG_D_SENT", received = "SYNCLOG_D_RECEIVED", dropped = "SYNCLOG_D_DROPPED",
	held = "SYNCLOG_D_HELD", refused = "SYNCLOG_D_REFUSED", throttled = "SYNCLOG_D_THROTTLED" }

--- A reason in plain words: "SYNCLOG_R_<reason>" with its values, or the reason word itself.
function SyncLog.ReasonText(e)
	if e.reason == nil then return "" end
	local key = "SYNCLOG_R_" .. tostring(e.reason):upper():gsub("%-", "_")
	local text = rawget(L, key)
	if not text then return tostring(e.reason) end
	if e.reason == "protocol" then
		return format(text, tostring(e.ver or "?"), tostring(e.a1 or "?"), tostring(e.a2 or "?"))
	end
	-- a push named by its feature, as the Sync page titles it; one of my own too large to send, with its limit
	if e.reason == "setup-too-large" or e.reason == "setup-taken" then
		local spec = GK.Sync and GK.Sync.catalog.Feature(e.a1)
		return format(text, spec and GK.Sync.Title(spec) or tostring(e.a1), tonumber(e.a2) or 0, GK.Courier.SETUP_MAX)
	end
	if e.reason == "record-too-large" then
		return format(text, tostring(e.a1), tonumber(e.a2) or 0, GK.Courier.RECORD_MAX)
	end
	if text:find("%", 1, true) then
		local ok, out = pcall(format, text, e.a1 or 0, e.a2 or 0)
		return ok and out or text
	end
	return text
end

--- What a message letter is in words: "hello", "catch-up", "push", "verify", "claim W", "claim R", or the letter.
function SyncLog.KindText(letter)
	local k = letter and SyncLog.KINDS[letter]
	return k and k.kind or tostring(letter or "?")
end

--- The topic an entry is about: its dataset ("gk.census", "settings") or else its sync ("exceptions", "courier").
function SyncLog.TopicText(e)
	if e.topic then return tostring(e.topic) end
	local k = e.letter and SyncLog.KINDS[e.letter]
	return k and k.sync or ""
end

-- What a GuildKeeper finds too large, or not data, among its own: about nobody else.
local OWN = { ["setup-too-large"] = true, ["record-too-large"] = true, ["not-data"] = true }

--- One entry as a line: "19:34:05 dropped Ghoritch (0.5.2) hello settings: peer version 0.5.2 speaks protocol 0, we speak 1".
function SyncLog.Line(e)
	local when = date("%H:%M:%S", math.floor(tonumber(e.t) or 0))
	local who = e.peer and tostring(e.peer) or L[OWN[e.reason] and "SYNCLOG_OWN" or "SYNCLOG_GUILD"]
	if e.ver then who = who .. " (" .. tostring(e.ver) .. ")" end
	local reason = SyncLog.ReasonText(e)
	local outcome = L[OUTCOME[e.dir] or "SYNCLOG_D_SENT"]
	return format("%s %s %s %s %s%s", when, outcome, who, SyncLog.KindText(e.letter), SyncLog.TopicText(e),
		reason ~= "" and (": " .. reason) or "")
end

--- Whether an entry passes the filters (each a lower-case word or "", matched anywhere in its field).
function SyncLog.Matches(e, peer, topic, outcome)
	local function Has(field, want)
		if not want or want == "" then return true end
		return GK.Text.Lower(tostring(field or "")):find(want, 1, true) ~= nil
	end
	return Has(e.peer, peer) and Has(SyncLog.TopicText(e) .. " " .. SyncLog.KindText(e.letter), topic)
		and Has(e.dir .. " " .. L[OUTCOME[e.dir] or "SYNCLOG_D_SENT"] .. " " .. tostring(e.reason or ""), outcome)
end

--- The log's text, oldest first, through the filters.
function SyncLog.Text(log, peer, topic, outcome)
	local lines = {}
	for _, e in ipairs(log.Entries()) do
		if SyncLog.Matches(e, peer, topic, outcome) then lines[#lines + 1] = SyncLog.Line(e) end
	end
	return table.concat(lines, "\n"), #lines
end

--- One peer row as a line: "Ghoritch  0.7.0  heard 2 min ago  in 14 / out 9", with "update to sync" when it applies.
function SyncLog.PeerLine(row, now)
	local ago = row.last and math.max(0, math.floor((now or 0) - row.last)) or nil
	local when = ago and (ago < 120 and format(L["SYNCLOG_AGO_S"], ago) or format(L["SYNCLOG_AGO_M"], math.floor(ago / 60)))
		or L["SYNCLOG_NEVER"]
	-- nothing said for a peer in step (or one whose protocol is not known); a word for every other state
	local state = (row.state == "ok" or row.state == "unknown") and ""
		or L["SYNCLOG_S_" .. row.state:upper():gsub("%-", "_")]
	return (format(L["SYNCLOG_PEER_LINE"], tostring(row.name or "?"), tostring(row.ver or "?"), when, row.inn, row.out,
		state):gsub("%s+$", ""))
end

--- The peer table as lines, or one line saying nobody was heard.
function SyncLog.PeerLines(log)
	local rows = log.Peers()
	if #rows == 0 then return { L["SYNCLOG_NO_PEERS"] } end
	local out, now = {}, log.clock()
	for i, row in ipairs(rows) do out[i] = SyncLog.PeerLine(row, now) end
	return out
end

-- ---------------------------------------------------------------------------
-- The live log
-- ---------------------------------------------------------------------------

SyncLog.live = SyncLog.New({ clock = function() return GK.Now and GK.Now() or time() end })
SyncLog.live.keep, SyncLog.live.on = true, true   -- on by default; SyncLog.Load reads the player's off mark

local function Saved()
	local db = GK.db
	if not db then return nil end
	db.syncLog = type(db.syncLog) == "table" and db.syncLog or {}
	return db.syncLog
end

--- The "Keep logging" box, and /gkeeper sync log on|off: the player's own choice, so off is marked in the save.
function SyncLog.SetKeep(on)
	local log = SyncLog.live
	log.keep = on and true or false
	log.Refresh()
	local saved = Saved()
	if saved then
		saved.off = (not log.keep) or nil
		saved.keep = nil
	end
end

--- In combat or PvP (true), or out of it: the kept log waits while quiet.
function SyncLog.SetQuiet(on)
	SyncLog.live.quiet = on and true or false
	SyncLog.live.Refresh()
end

--- Looks again whether the log is quiet (Sync.Busy: in combat, in a battleground or an arena).
function SyncLog.CheckQuiet()
	local sync = GK.Sync
	SyncLog.SetQuiet(sync and sync.Busy and sync.Busy() or false)
end

--- The log page opened or closed: entries are made while it is open.
function SyncLog.SetViewing(on)
	SyncLog.live.viewing = on and true or false
	SyncLog.live.Refresh()
end

--- Keeps the newest SyncLog.SAVE entries in the saved data (at logout).
function SyncLog.Save()
	local saved = Saved()
	if not saved then return end
	local entries = SyncLog.live.Entries()
	local tail = {}
	for i = math.max(1, #entries - SyncLog.SAVE + 1), #entries do
		local e = entries[i]
		tail[#tail + 1] = { t = e.t, dir = e.dir, peer = e.peer, letter = e.letter, topic = e.topic, reason = e.reason,
			a1 = e.a1, a2 = e.a2, ver = e.ver }
	end
	saved.tail = tail
	saved.off = (not SyncLog.live.keep) or nil
	saved.keep = nil
end

--- Reads the switch and the kept entries back (after the saved data is read), ahead of this session's.
function SyncLog.Load()
	local saved = Saved()
	if not saved then return end
	local log = SyncLog.live
	log.keep = saved.off ~= true
	log.Refresh()
	if type(saved.tail) == "table" and log.count == 0 then
		for _, e in ipairs(saved.tail) do
			if type(e) == "table" and type(e.dir) == "string" then
				log.head = log.head % SyncLog.MAX + 1
				log.ring[log.head] = { t = tonumber(e.t) or 0, dir = e.dir, peer = e.peer, letter = e.letter,
					topic = e.topic, reason = e.reason, a1 = e.a1, a2 = e.a2, ver = e.ver, saved = true }
				if log.count < SyncLog.MAX then log.count = log.count + 1 end
			end
		end
	end
end

local Module = GK.NewModule("SyncLogLive")

function Module:OnInit()
	SyncLog.Load()
	GK.On("PLAYER_LOGOUT", SyncLog.Save)
	-- quiet in combat and PvP: InCombatLockdown is not yet true while PLAYER_REGEN_DISABLED runs, so that one says it
	GK.On("PLAYER_REGEN_DISABLED", function() SyncLog.SetQuiet(true) end)
	GK.On("PLAYER_REGEN_ENABLED", SyncLog.CheckQuiet)
	GK.On("PLAYER_ENTERING_WORLD", SyncLog.CheckQuiet)
	GK.OnIfPresent("ZONE_CHANGED_NEW_AREA", SyncLog.CheckQuiet)
end
