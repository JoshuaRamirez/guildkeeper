select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Tracking/GuildWatch.lua" -- stamp
-- GuildWatch.lua
-- Layer: tracking. Everything the guild does that the client shows an addon
-- (2026-12-06): the roster's changes over time, the guild event log kept whole,
-- the message of the day and the guild information, the ranks, the member
-- count, and the guild news where the client has it.
--
-- The guild lead, 2026-12-06: "i want to literally track everything i can lol".
--
-- WHAT THE CORE ALREADY KEEPS, and this does not repeat: the census
-- (Roster/Census.lua) holds each member's CURRENT level, rank, zone, notes and
-- last online, and their join date; Roster/EventLog.lua reads the event log
-- for join dates, rank dates and removals. Neither keeps a HISTORY. This file
-- keeps the history, in his own addon, because nobody else needs it.
--
-- THE ROSTER, DIFFED. GUILD_ROSTER_UPDATE, read at most every ROSTER_SECONDS:
-- GetGuildRosterInfo's name, rank, level, zone, both notes, online state and
-- class, compared with the last read. A change is a line in `log[kind]`:
--   level   { at, who, from, to }        rank   { at, who, from, to } (rank names)
--   note    { at, who, from, to }        onote  { at, who, from, to } (officer note)
--   online  { at, who, on = true|false, z (zone) }
--   zone    { at, who, from, to }        (only while online)
--   join    { at, who }                  leave  { at, who }  (seen appear, seen go)
-- The first read of a guild is the baseline and logs nothing. A read that is
-- short (a row with no name, or fewer than half the members last seen) logs no
-- leaves, because an empty roster at login is not an empty guild (Census.Sweep
-- learned this).
--
-- THE EVENT LOG, WHOLE. The core asks for it (GUILD_EVENT_LOG_UPDATE); this
-- keeps every line of the six types (join, invite, quit, remove, promote,
-- demote: Blizzard_Communities/GuildInfo.lua's own reader) the way the bank's
-- logs are kept, read again and again without counting a line twice
-- (Tracking/Records.lua). When the roster shows someone arrive, go or change
-- rank, the log is asked for again, at most every EVENTLOG_SECONDS, which is
-- what the guild window does when it opens.
--
-- THE REST. The message of the day (GUILD_MOTD and C_GuildInfo.GetMOTD) and the
-- guild information text (C_GuildInfo.GetInfoText) when they change; the ranks'
-- names and permission flags (GuildControlGetRankName,
-- C_GuildInfo.GuildControlGetRankFlags) when they change; the member count, at
-- most once an hour or when the total moves; the guild news on
-- GUILD_NEWS_UPDATE, only where the client has that event.
--
-- Kept per guild (GuildKeeperDB.guildWatch.guilds[guild]), each kind capped (MAX).

-- The guild lead's (capability "lead", 2026-12-21; a file of GuildKeeper_GM until then): its module is dormant, and
-- registers nothing, unless the lead setting is on (Data/Lead.lua).
local ADDON, GK = ...
local L = GK.L

local GuildWatch = GK.NewModule("GuildWatch", "lead")

--- Each kind's cap: the oldest goes first.
GuildWatch.MAX = {
	level = 1000, rank = 500, note = 500, onote = 500, online = 2000, zone = 1000, join = 400, leave = 400,
	motd = 200, info = 50, ranks = 200, events = 1500, news = 500, counts = 1000,
}
GuildWatch.ROSTER_SECONDS = 5      -- the roster is read at most this often
GuildWatch.EVENTLOG_SECONDS = 300  -- the event log is asked for again at most this often
GuildWatch.COUNT_SECONDS = 3600    -- a member count is kept at most this often, unless the total moves

--- The event log's six types (Roster/EventLog.lua, Blizzard_Communities/GuildInfo.lua).
GuildWatch.EVENT_TYPES = { join = true, invite = true, quit = true, remove = true, promote = true, demote = true }

local lastRead, lastEventAsk, pendingRead, pendingAsk, afterCombat = nil, nil, false, false, false
local spareMembers = nil   -- the members table of the read before last, emptied and used again by the next read

local function Records() return GK.Records end
local function api() return GuildWatch.API or GK.API end
local function Now()
	local a = api()
	return a.time and a.time() or time()
end
local function Clock()
	local a = api()
	return a.GetTime and a.GetTime() or 0
end
local function readable(v) return Records().Readable(v) end

local EVENT_NAMES = { "p1", "p2" }

--- What an event log line says; without its names when `bare`.
local function eventKey(e, bare)
	return table.concat({ e.type or "", bare and "" or (e.p1 or ""):lower(), bare and "" or (e.p2 or ""):lower(),
		tostring(e.rank or "") }, "|")
end

local function fill(b)
	if type(b.members) ~= "table" then b.members = {} end
	if type(b.log) ~= "table" then b.log = {} end
	for kind in pairs(GuildWatch.MAX) do
		if kind ~= "events" and type(b.log[kind]) ~= "table" then b.log[kind] = {} end
	end
	if type(b.events) ~= "table" then b.events = {} end
	if Records() then Records().JoinNameless(b, "events", eventKey, EVENT_NAMES) end
	if type(b.ranks) ~= "table" then b.ranks = {} end
end

function GuildWatch.InitDB(root)
	if type(root) ~= "table" then root = {} end
	if type(root.guilds) ~= "table" then root.guilds = {} end
	for _, b in pairs(root.guilds) do if type(b) == "table" then fill(b) end end
	GuildWatch.db = root
	return root
end

function GuildWatch.Bucket(guildKey)
	if not GuildWatch.db then return nil end
	return Records().Bucket(GuildWatch.db, guildKey, fill)
end

--- Appends one line to a kind's log.
function GuildWatch.Log(b, kind, record)
	record.k = kind
	return Records().Push(b.log[kind], record, GuildWatch.MAX[kind])
end

-- ---------------------------------------------------------------------------
-- The roster
-- ---------------------------------------------------------------------------

--- Whether a member differs from the last read in anything a line is logged for.
local function MemberChanged(p, m)
	return p.l ~= m.l or p.r ~= m.r or (p.n or "") ~= (m.n or "") or (p.o or "") ~= (m.o or "") or p.on ~= m.on
		or p.z ~= m.z
end

--- Logs what changed for one member since the last read (the short name is worked out here, only for a member who
--- changed: most are unchanged at each read). Returns true when the rank changed.
local function LogMember(name, p, m, now, log)
	local who = Records().ShortName(name) or name
	local rankChanged = false
	if p.l ~= m.l and m.l then log("level", { at = now, who = who, from = p.l, to = m.l }) end
	-- (the same name under another number: a rank was added or moved, the member's rank did not change)
	if p.r ~= m.r and m.r and not (p.rn and p.rn == m.rn) then
		log("rank", { at = now, who = who, from = p.rn, to = m.rn })
		rankChanged = true
	end
	if (p.n or "") ~= (m.n or "") then log("note", { at = now, who = who, from = p.n, to = m.n }) end
	if (p.o or "") ~= (m.o or "") and readable(m.o) then
		log("onote", { at = now, who = who, from = p.o, to = m.o })
	end
	if p.on ~= m.on then
		log("online", { at = now, who = who, on = m.on, z = m.z })
	elseif m.on and p.z ~= m.z and m.z and m.z ~= "" then
		log("zone", { at = now, who = who, from = p.z, to = m.z })
	end
	return rankChanged
end

--- Reads the whole roster and logs what changed since the last read. Returns
--- how many lines were logged, or nil when the roster could not be read.
function GuildWatch.ReadRoster(now)
	local b = GuildWatch.Bucket()
	local a = api()
	if not (b and a.GetNumGuildMembers and a.GetGuildRosterInfo) then return nil end
	local total = a.GetNumGuildMembers() or 0
	if total <= 0 then return nil end
	now = now or Now()
	-- Round 26: the table of this read is the one emptied from the read before last (its entries are dropped, its
	-- room is kept), and a member who is the same in every field keeps the record of the last read, so a read of an
	-- unchanged roster builds no record and grows no table. A member who differs gets a new record, as before.
	local prev = b.members
	local cur = spareMembers
	spareMembers = nil
	if cur then for k in pairs(cur) do cur[k] = nil end else cur = {} end
	local rows, short = 0, false
	for i = 1, total do
		local name, rankName, rankIndex, level, _, zone, note, onote, online, _, classFile = a.GetGuildRosterInfo(i)
		if name and name ~= "" and readable(name) then
			local on = online and true or false
			local p = prev[name]
			if p and p.r == rankIndex and p.rn == rankName and p.l == level and p.z == zone and p.n == note
				and p.o == onote and p.on == on and p.c == classFile then
				cur[name] = p
			else
				cur[name] = { r = rankIndex, rn = rankName, l = level, z = zone, n = note, o = onote, on = on,
					c = classFile }
			end
			rows = rows + 1
		else
			short = true
		end
	end
	local before = 0
	for _ in pairs(b.members) do before = before + 1 end
	if rows < before / 2 or rows < total then short = true end
	-- A first look (or one far smaller than this read) is a baseline only when the read is nearly whole: a
	-- partial baseline would make the next full read log everyone else as a join.
	if before < rows / 2 then
		if rows < total * 0.9 then return nil end
		before = 0
	end

	local logged, changedMembers = 0, false
	local function log(kind, record)
		GuildWatch.Log(b, kind, record)
		logged = logged + 1
	end
	if before > 0 then
		for name, m in pairs(cur) do
			local p = b.members[name]
			if not p then
				log("join", { at = now, who = Records().ShortName(name) or name })
				changedMembers = true
			elseif MemberChanged(p, m) then
				if LogMember(name, p, m, now, log) then changedMembers = true end
			end
		end
		if not short then
			for name in pairs(b.members) do
				if not cur[name] then
					log("leave", { at = now, who = Records().ShortName(name) or name })
					changedMembers = true
				end
			end
		end
	end
	-- Keep what was read; a short read keeps the members it did not see.
	if short then
		for name, m in pairs(b.members) do if not cur[name] then cur[name] = m end end
	end
	spareMembers = prev
	b.members = cur
	b.rosterAt = now
	GuildWatch.ReadCount(now, total, a)
	GuildWatch.ReadTexts(now)
	if changedMembers then GuildWatch.AskEventLog() end
	return logged
end

--- The member count: at most once an hour, or when the total moves.
function GuildWatch.ReadCount(now, total, a)
	local b = GuildWatch.Bucket()
	if not b then return false end
	a = a or api()
	local t, online = a.GetNumGuildMembers()
	t = t or total
	if not t or t <= 0 then return false end
	local list = b.log.counts
	local last = list[#list]
	if last and last.total == t and now - (last.at or 0) < GuildWatch.COUNT_SECONDS then return false end
	GuildWatch.Log(b, "counts", { at = now, total = t, online = online })
	return true
end

--- The message of the day and the guild information text: a change is logged with the new text.
function GuildWatch.ReadTexts(now, motd)
	-- An empty answer before the guild's data has arrived is not a cleared message: only GUILD_MOTD's own
	-- text may clear one.
	local fromEvent = motd ~= nil
	local b = GuildWatch.Bucket()
	local a = api()
	if not b then return 0 end
	now = now or Now()
	local logged = 0
	if motd == nil and a.GetMOTD then motd = a.GetMOTD() end
	if type(motd) == "string" and readable(motd) and motd ~= b.motd
		and (motd ~= "" or fromEvent or b.motd == nil) then
		if b.motd ~= nil then
			GuildWatch.Log(b, "motd", { at = now, from = b.motd, to = motd })
			logged = logged + 1
		end
		b.motd = motd
	end
	local info = a.GetGuildInfoText and a.GetGuildInfoText()
	if type(info) == "string" and readable(info) and info ~= b.info and (info ~= "" or b.info == nil) then
		if b.info ~= nil then
			GuildWatch.Log(b, "info", { at = now, from = b.info, to = info })
			logged = logged + 1
		end
		b.info = info
	end
	return logged
end

--- The ranks' names and permission flags (as a string of 1s and 0s); a change is logged.
function GuildWatch.ReadRanks(now)
	local b = GuildWatch.Bucket()
	local a = api()
	if not (b and a.GuildControlGetNumRanks and a.GuildControlGetRankName) then return 0 end
	local n = a.GuildControlGetNumRanks() or 0
	if n <= 0 then return 0 end
	now = now or Now()
	local logged, seen = 0, b.ranksSeen
	for i = 1, n do
		local name = a.GuildControlGetRankName(i)
		local flags = a.GuildControlGetRankFlags and a.GuildControlGetRankFlags(i)
		local bits
		if type(flags) == "table" then
			local parts = {}
			for j = 1, #flags do parts[j] = flags[j] and "1" or "0" end
			bits = table.concat(parts)
		end
		local p = b.ranks[i]
		if seen and (not p or p.name ~= name or (bits and p.flags ~= bits)) then
			GuildWatch.Log(b, "ranks", { at = now, rank = i, from = p and p.name, to = name,
				flagsFrom = p and p.flags, flagsTo = bits })
			logged = logged + 1
		end
		b.ranks[i] = { name = name, flags = bits or (p and p.flags) }
	end
	for i = n + 1, #b.ranks do
		if seen then
			GuildWatch.Log(b, "ranks", { at = now, rank = i, from = b.ranks[i] and b.ranks[i].name })
			logged = logged + 1
		end
		b.ranks[i] = nil
	end
	b.ranksSeen = true
	return logged
end

-- ---------------------------------------------------------------------------
-- The event log, kept whole
-- ---------------------------------------------------------------------------


--- Every line of the guild event log; returns how many were new.
function GuildWatch.ReadEventLog(now)
	local b = GuildWatch.Bucket()
	local a = api()
	if not (b and a.GetNumGuildEvents and a.GetGuildEventInfo) then return 0 end
	now = now or Now()
	local lines = {}
	for i = 1, a.GetNumGuildEvents() or 0 do
		local kind, p1, p2, rank, years, months, days, hours = a.GetGuildEventInfo(i)
		if GuildWatch.EVENT_TYPES[kind] and (p1 == nil or readable(p1)) and (p2 == nil or readable(p2)) then
			local age, slack = Records().LogAge(years, months, days, hours)
			lines[#lines + 1] = { type = kind, p1 = Records().ShortName(p1) or p1, p2 = Records().ShortName(p2) or p2,
				rank = rank, age = age, slack = slack }
		end
	end
	return Records().RecordLog(b, "events", "eventsFloor", GuildWatch.MAX.events, Records().OldestFirst(lines), now, eventKey, function(x)
		return { k = "event", type = x.type, p1 = x.p1, p2 = x.p2, rank = x.rank }
	end, EVENT_NAMES)
end

--- Asks for the event log again (the core's request), at most every EVENTLOG_SECONDS. An ask that comes too soon is
--- made once that time is over: it was dropped, and who removed the last person to go stayed unknown until somebody else
--- came or went (2026-12-23).
function GuildWatch.AskEventLog()
	local now = Clock()
	if lastEventAsk and now - lastEventAsk < GuildWatch.EVENTLOG_SECONDS then
		if not pendingAsk then
			pendingAsk = true
			GK.After(GuildWatch.EVENTLOG_SECONDS - (now - lastEventAsk), function()
				pendingAsk = false
				GuildWatch.AskEventLog()
			end)
		end
		return false
	end
	lastEventAsk = now
	if GK.EventLog and GK.EventLog.Request then return GK.EventLog.Request() end
	return false
end

-- ---------------------------------------------------------------------------
-- Guild news, where the client has it
-- ---------------------------------------------------------------------------

local function newsKey(n)
	return table.concat({ tostring(n.type or ""), n.who or "", n.what or "", tostring(n.y or 0), tostring(n.m or 0),
		tostring(n.d or 0) }, "|")
end

--- GUILD_NEWS_UPDATE: each news item not kept yet. Returns how many were new.
function GuildWatch.ReadNews(now)
	local b = GuildWatch.Bucket()
	local a = api()
	if not (b and a.GetNumGuildNews and a.GetGuildNewsInfo) then return 0 end
	now = now or Now()
	local have = {}
	for _, n in ipairs(b.log.news) do have[newsKey(n)] = true end
	local added = 0
	for i = 1, a.GetNumGuildNews() or 0 do
		local info = a.GetGuildNewsInfo(i)
		if type(info) == "table" and not info.isHeader and readable(info.whoText) then
			local n = { type = info.newsType, who = info.whoText, what = info.whatText, y = info.year, m = info.month,
				d = info.day }
			local k = newsKey(n)
			if not have[k] then
				have[k] = true
				n.at = now
				GuildWatch.Log(b, "news", n)
				added = added + 1
			end
		end
	end
	return added
end

-- ---------------------------------------------------------------------------
-- Views
-- ---------------------------------------------------------------------------

local function when(at) return date("%Y-%m-%d %H:%M", at or 0) end
local function txt(v)
	if v == nil or v == "" then return L["RECORDS_EMPTY_TEXT"] end
	return tostring(v)
end

--- One logged line as text.
function GuildWatch.LineText(r)
	local k = r.k
	if k == "online" then
		return format(L[r.on and "ACTIVITY_ONLINE" or "ACTIVITY_OFFLINE"], when(r.at), r.who or "?", txt(r.z))
	elseif k == "join" or k == "leave" then
		return format(L["ACTIVITY_" .. k:upper()], when(r.at), r.who or "?")
	elseif k == "motd" or k == "info" then
		return format(L["ACTIVITY_" .. k:upper()], when(r.at), txt(r.to))
	elseif k == "ranks" then
		if r.to == nil then return format(L["ACTIVITY_RANK_GONE"], when(r.at), r.rank or 0, txt(r.from)) end
		return format(L["ACTIVITY_RANKS"], when(r.at), r.rank or 0, txt(r.from), txt(r.to))
	elseif k == "counts" then
		return format(L["ACTIVITY_COUNTS"], when(r.at), r.total or 0, r.online or 0)
	elseif k == "news" then
		return format(L["ACTIVITY_NEWS"], when(r.at), txt(r.who), txt(r.what))
	elseif k == "event" or r.p1 ~= nil then
		return format(L["ACTIVITY_EVENT_" .. (r.type or ""):upper()] or "%s %s %s", when(r.at), r.p1 or "?",
			r.p2 or "?", r.rank or "")
	end
	return format(L["ACTIVITY_" .. (k or ""):upper()] or "%s %s %s %s", when(r.at), r.who or "?", txt(r.from),
		txt(r.to))
end

--- The activity timeline, newest first: every kind (or the kinds in `only`,
--- a set), the event log's lines included, each whose text holds every word.
--- `max` caps the result (the window shows a page, not 15,000 lines); the second return is how many there are in all.
function GuildWatch.Timeline(words, only, max)
	local b = GuildWatch.Bucket()
	local list = {}
	if not b then return list, 0 end
	local kinds = {}
	for kind in pairs(b.log) do
		if kind ~= "counts" and (not only or only[kind]) then kinds[#kinds + 1] = kind end
	end
	table.sort(kinds)
	for _, kind in ipairs(kinds) do
		for _, r in ipairs(b.log[kind]) do list[#list + 1] = r end
	end
	if not only or only.event then
		for _, e in ipairs(b.events) do list[#list + 1] = e end
	end
	local out = list
	if words and words ~= "" then
		out = {}
		for _, r in ipairs(list) do
			if Records().Matches(GuildWatch.LineText(r), words) then out[#out + 1] = r end
		end
	end
	Records().NewestFirst(out)
	local all = #out
	if max and all > max then
		for i = all, max + 1, -1 do out[i] = nil end
	end
	return out, all
end

-- ---------------------------------------------------------------------------
-- Events
-- ---------------------------------------------------------------------------

function GuildWatch.Changed()
	if GK.Bus and GK.Bus.Changed then GK.Bus.Changed() end
end

--- GUILD_ROSTER_UPDATE: read now, or once ROSTER_SECONDS have passed since the last read.
function GuildWatch.OnRoster()
	local now = Clock()
	if lastRead and now - lastRead < GuildWatch.ROSTER_SECONDS then
		if not pendingRead then
			pendingRead = true
			GK.After(GuildWatch.ROSTER_SECONDS - (now - lastRead), function()
				pendingRead = false
				GuildWatch.OnRoster()
			end)
		end
		return
	end
	if Records().InCombat() then
		afterCombat = true
		return
	end
	lastRead = now
	if (GuildWatch.ReadRoster() or 0) > 0 then GuildWatch.Changed() end
end

function GuildWatch.HandleEvent(event, ...)
	if not GuildWatch.db then return end
	-- Nothing is read in combat (Records.InCombat): what arrived is read once the fight is over.
	if event == "PLAYER_REGEN_ENABLED" then
		if afterCombat then
			afterCombat = false
			local logged = GuildWatch.ReadRanks() + GuildWatch.ReadEventLog() + GuildWatch.ReadNews()
			if logged > 0 then GuildWatch.Changed() end
			GuildWatch.OnRoster()
		end
		return
	end
	if Records().InCombat() then
		afterCombat = true
		return
	end
	if event == "GUILD_ROSTER_UPDATE" then
		GuildWatch.OnRoster()
	elseif event == "GUILD_EVENT_LOG_UPDATE" then
		if GuildWatch.ReadEventLog() > 0 then GuildWatch.Changed() end
	elseif event == "GUILD_MOTD" then
		if GuildWatch.ReadTexts(nil, (...)) > 0 then GuildWatch.Changed() end
	elseif event == "GUILD_RANKS_UPDATE" then
		if GuildWatch.ReadRanks() > 0 then GuildWatch.Changed() end
	elseif event == "GUILD_NEWS_UPDATE" then
		if GuildWatch.ReadNews() > 0 then GuildWatch.Changed() end
	elseif event == "PLAYER_GUILD_UPDATE" then
		GuildWatch.ReadRanks()
	end
end

GuildWatch.EVENTS = { "GUILD_ROSTER_UPDATE", "GUILD_EVENT_LOG_UPDATE", "GUILD_MOTD", "GUILD_RANKS_UPDATE",
	"PLAYER_GUILD_UPDATE", "PLAYER_REGEN_ENABLED" }
-- Only where the client has it: the guild news is not known to exist on Forever.
GuildWatch.OPTIONAL_EVENTS = { "GUILD_NEWS_UPDATE" }

local handlers = {}

function GuildWatch:OnInit(db)
	Records().BindIfPresent("GuildControlGetRankFlags", { "C_GuildInfo.GuildControlGetRankFlags", "GuildControlGetRankFlags" })
	Records().BindIfPresent("GetGuildInfoText", { "C_GuildInfo.GetInfoText", "GetGuildInfoText" })
	Records().BindIfPresent("GetNumGuildNews", { "GetNumGuildNews" })
	Records().BindIfPresent("GetGuildNewsInfo", { "C_GuildInfo.GetGuildNewsInfo" })
	GuildWatch.API = GuildWatch.API or GK.API
	db.guildWatch = GuildWatch.InitDB(db.guildWatch)
end

function GuildWatch:OnEnable()
	local function add(event, optional)
		local fn = function(...) GuildWatch.HandleEvent(event, ...) end
		local on = optional and GK.OnIfPresent or GK.On
		if on(event, fn) ~= false then handlers[event] = fn end
	end
	for _, event in ipairs(GuildWatch.EVENTS) do add(event, false) end
	for _, event in ipairs(GuildWatch.OPTIONAL_EVENTS) do add(event, true) end
	-- The ranks and the texts once at login: they have no event of their own until they change.
	GK.After(12, function()
		if Records().InCombat() then afterCombat = true return end
		GuildWatch.ReadRanks()
		GuildWatch.ReadTexts()
	end)
end

function GuildWatch:OnDisable()
	for event, fn in pairs(handlers) do GK.Off(event, fn) end
	handlers = {}
end
