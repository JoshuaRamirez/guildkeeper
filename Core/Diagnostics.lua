select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Core/Diagnostics.lua" -- stamp
-- Diagnostics.lua
-- Layer: infrastructure. What /gk diag says about the features (the fat core, 2026-11-28; diagnostics by default,
-- his standing rule of 2026-11-24): which capabilities are on, who switched each on and when, how long their
-- modules' OnInit and OnEnable took, and what the install registered (event handlers, slash words, minimap entries,
-- settings sections and pages), plus the chat recorder's counts. Design section 6.

local _, GK = ...
local L = GK.L

local Diagnostics = GK.NewModule("Diagnostics")

--- The capabilities in a fixed order, for the lines and the tests.
-- "messages" and "welcoming" (2026-11-30, GuildKeeper_Welcomer) at the end, so the lines before them keep their order.
-- "lead" (2026-12-21, the guild lead setting: Data/Lead.lua) after them, for the same reason.
Diagnostics.ORDER = { "recruiting", "roster", "kick", "promote", "demote", "chat", "messages", "welcoming", "lead",
	"bankrecords", "bank" }

-- ---------------------------------------------------------------------------
-- Timings (3.1.0-build.6): what the sync and the Roster bar spend, and the slowest of it
-- ---------------------------------------------------------------------------

local timings = {}

--- Records one run of `op` that took `ms` milliseconds (GK.ClockMs differences).
function Diagnostics.Note(op, ms)
	if type(op) ~= "string" or type(ms) ~= "number" or ms ~= ms then return end
	local t = timings[op]
	if not t then
		t = { op = op, count = 0, total = 0, max = 0 }
		timings[op] = t
	end
	t.count = t.count + 1
	t.total = t.total + ms
	if ms > t.max then t.max = ms end
end

--- Runs `fn(...)`, notes its time under `op`, returns what it returned.
function Diagnostics.Time(op, fn, ...)
	local started = GK.ClockMs()
	local results = { fn(...) }
	Diagnostics.Note(op, GK.ClockMs() - started)
	return unpack(results)
end

--- The `n` operations with the longest single run, slowest first: { op, count, total, max }.
function Diagnostics.Slowest(n)
	local list = {}
	for _, t in pairs(timings) do list[#list + 1] = t end
	table.sort(list, function(a, b)
		if a.max ~= b.max then return a.max > b.max end
		return a.op < b.op
	end)
	local out = {}
	for i = 1, math.min(n or 5, #list) do out[i] = list[i] end
	return out
end

--- One operation's timing, or nil.
function Diagnostics.Timing(op)
	return timings[op]
end

--- The sync's lines for /gk diag: counters, drops by reason, peers, records. Nil when neither the transport nor the
--- kick exception sync is running.
---
--- F10 (the sync wiring diagram, 9 Dec 2026): the transport's lines (traffic, drops by reason, peers) are read from
--- the transport itself (Net.Stats). They came only through the kick exception sync's status, so with the roster part
--- off /gk diag showed no transport drops at all, whatever the courier, the claims or the greeters lost.
function Diagnostics.SyncLines()
	local status = GK.ExceptionSync and GK.ExceptionSync.Status and GK.ExceptionSync.Status()
	local net, queued = nil, 0
	if GK.Net and GK.Net.Stats then net, queued = GK.Net.Stats() end
	if not status and not net then return nil end
	local lines = {}
	local sync = status and status.sync
	net = net or status.net
	if status then
		lines[#lines + 1] = format(L["DIAG_SYNC"], status.records, status.live, status.hash or "-",
			status.myRank, status.trustRank, status.listening and L["DIAG_ON"] or L["DIAG_OFF"])
	end
	lines[#lines + 1] = format(L["DIAG_SYNC_TRAFFIC"], net.sent, net.sentChunks, net.chunked, net.received,
		net.receivedChunks, net.reassembled, queued or 0, net.queuePeak)
	if sync then
		lines[#lines + 1] = format(L["DIAG_SYNC_ROUNDS"], sync.hellosSent, sync.hellosHeard, sync.rounds, sync.merged,
			sync.older, sync.lastRoundMs, sync.slowestRoundMs)
	end
	local drops = {}
	for _, reason in ipairs(GK.Net.DROP_REASONS) do
		local n = net.dropped[reason] or 0
		if n > 0 then drops[#drops + 1] = reason .. " " .. n end
	end
	lines[#lines + 1] = format(L["DIAG_SYNC_DROPS"], #drops > 0 and table.concat(drops, ", ") or "-")
	local peers = {}
	for _, p in pairs(net.peers or {}) do peers[#peers + 1] = p end
	table.sort(peers, function(a, b) return (a.lastSeen or 0) > (b.lastSeen or 0) end)
	local now = GK.API.GetTime() or 0
	for i = 1, math.min(8, #peers) do
		local p = peers[i]
		lines[#lines + 1] = format(L["DIAG_SYNC_PEER"], tostring(p.name), tostring(p.version or "?"),
			tonumber(p.rankIndex) or -1, math.floor(math.max(0, now - (p.lastSeen or now))))
	end
	-- per setting pushed from here: who took it, and who did not and why
	for _, line in ipairs(GK.SyncFrame and GK.SyncFrame.PushLines and GK.SyncFrame.PushLines() or {}) do
		lines[#lines + 1] = line
	end
	return lines
end

--- Why the courier sync is not running, in words (the Sync page and /gk diag say it).
function Diagnostics.CourierWhyOff()
	if not (GK.Net and GK.Net.Live and GK.Net.Live()) then return L["SYNC_WHY_NO_MESSAGES"] end
	local guildKey = GK.Ledger and GK.Ledger.GuildKey and GK.Ledger.GuildKey()
	if not guildKey then return L["SYNC_WHY_NO_GUILD"] end
	return L["SYNC_WHY_STARTING"]
end

--- The courier's timed operations, in the order /gk diag lists them.
Diagnostics.COURIER_TIMINGS = { "courier.scan", "courier.delta", "courier.summary", "courier.hello", "courier.verify",
	"courier.settings_push", "net.throttle_wait" }

local function N(v) return tonumber(v) or 0 end

--- A list joined, or "-" when empty.
local function Joined(list, sep)
	return #list > 0 and table.concat(list, sep or ", ") or "-"
end

--- "id records" per registered dataset, "(off)" after one whose Sync box is off.
local function CourierTopics(Sync)
	local out = {}
	for _, spec in ipairs(Sync.catalog.Topics()) do
		if spec.kind == "data" then
			out[#out + 1] = format("%s %d%s", spec.id, Sync.Count(spec.id), Sync.DataOn(spec.id) and "" or " (off)")
		end
	end
	return out
end

--- Sent and heard per kind, in the order hello, buckets, keys, delta, verify.
local function CourierKinds(c)
	local K = GK.Courier.KINDS
	local out = {}
	for _, kind in ipairs({ K.HELLO, K.BUCKETS, K.KEYS, K.DELTA, K.VERIFY }) do
		out[#out + 1] = N(c.sent[kind])
		out[#out + 1] = N(c.heard[kind])
	end
	return out
end

--- "reason n" for every drop reason seen.
local function CourierDrops(c)
	local out = {}
	for _, reason in ipairs(GK.Courier.DROPS) do
		local n = N(c.dropped[reason])
		if n > 0 then out[#out + 1] = reason .. " " .. n end
	end
	return out
end

--- "topic bytes" per topic that sent any, by id.
local function CourierBytes(c)
	local ids, out = {}, {}
	for id in pairs(c.topics or {}) do ids[#ids + 1] = id end
	table.sort(ids)
	for _, id in ipairs(ids) do
		local bytes = N(c.topics[id].bytes)
		if bytes > 0 then out[#out + 1] = format("%s %d", id, bytes) end
	end
	return out
end

--- One line per guildmate heard, latest first, at most eight.
local function CourierPeers(c, lines)
	local peers = {}
	for _, p in pairs(c.peers or {}) do peers[#peers + 1] = p end
	table.sort(peers, function(a, b) return N(a.lastSeen) > N(b.lastSeen) end)
	local now = GK.Now and GK.Now() or 0
	for i = 1, math.min(8, #peers) do
		local p = peers[i]
		local n = 0
		for _ in pairs(p.topics or {}) do n = n + 1 end
		lines[#lines + 1] = format(L["DIAG_COURIER_PEER"], tostring(p.name), tostring(p.ver or "?"),
			tonumber(p.rank) or -1, n, math.floor(math.max(0, now - (p.lastSeen or now))))
	end
end

--- "op max/average ms xcount" per courier operation timed this session.
local function CourierTimings()
	local out = {}
	for _, op in ipairs(Diagnostics.COURIER_TIMINGS) do
		local t = Diagnostics.Timing(op)
		if t then out[#out + 1] = format("%s %.1f/%.1f ms x%d", op, t.max, t.total / math.max(1, t.count), t.count) end
	end
	return out
end

--- The courier sync's lines for /gk diag (3.2.0): whether it runs, my rank, the topics and their records, messages by
--- kind, relays, removals, trust, settings, drops, the throttle, bytes, peers, clocks and timings. One line when it is
--- not running, saying why.
function Diagnostics.CourierLines()
	local Sync = GK.Sync
	local status = Sync and Sync.Status and Sync.Status()
	if not status then return { format(L["DIAG_COURIER_OFF"], Diagnostics.CourierWhyOff()) } end
	local c, net, skew = status.courier, status.net or {}, status.skew or {}
	local lines = {
		format(L["DIAG_COURIER"], tonumber(status.myRank) or -1, N(status.carried),
			Sync.CarryOn() and L["DIAG_ON"] or L["DIAG_OFF"], N(status.queued)),
		format(L["DIAG_COURIER_TOPICS"], Joined(CourierTopics(Sync))),
		format(L["DIAG_COURIER_KINDS"], unpack(CourierKinds(c))),
		format(L["DIAG_COURIER_RECORDS"], N(c.stamped), N(c.taken), N(c.applied), N(c.relays), N(c.maxHops),
			N(c.tombstones), N(c.gced), N(c.zombies)),
		format(L["DIAG_COURIER_TRUST"], N(c.pending), N(c.verified), N(c.forged)),
		format(L["DIAG_COURIER_SETTINGS"], N(c.settingsApplied), N(c.settingsRank), N(c.settingsBox), N(c.pinsKept)),
		format(L["DIAG_COURIER_DROPS"], Joined(CourierDrops(c))),
		format(L["DIAG_COURIER_THROTTLE"], N(net.waited), N(net.waitMs), N(net.waitPeakMs)),
		format(L["DIAG_COURIER_BYTES"], N(c.bytesOut), Joined(CourierBytes(c))),
	}
	CourierPeers(c, lines)
	lines[#lines + 1] = format(L["DIAG_COURIER_SKEW"], N(skew.heard), N(skew.ahead), math.floor(N(skew.maxAhead)),
		N(skew.refused))
	lines[#lines + 1] = format(L["DIAG_COURIER_TIMINGS"], Joined(CourierTimings(), "; "))
	return lines
end

--- The lines about removed and departed people (2026-12-04, Data/Departures.lua): what is kept and blocking, what was
--- filed from where, what was kept out where, and the removals' sync. Nil before the saved data is read.
function Diagnostics.DepartureLines()
	local D = GK.Departures
	if not (D and D.Status and GK.Ledger and GK.Ledger.GuildKey()) then return nil end
	local s = D.Status()
	local st = s.stats
	local lines = {}
	local kickFor = s.kickDays == 0 and L["EXEMPT_PERMANENT"] or format(L["OPT_DAYS"], s.kickDays)
	if not s.kickBlock then kickFor = L["DIAG_OFF"] end
	local quitFor = s.quitDays == 0 and L["OPT_COOLDOWN_OFF"] or format(L["OPT_DAYS"], s.quitDays)
	lines[#lines + 1] = format(L["DIAG_DEPARTURES"], s.kicks, s.blockingKicks, s.clearedKicks, s.quits,
		s.coolingQuits, kickFor, quitFor)
	local src = st.bySource
	lines[#lines + 1] = format(L["DIAG_DEPARTURES_CAPTURE"], st.captured.kick, st.captured.quit, src.log, src.settle,
		src.manual, st.shareTaken, st.netTaken, st.harvests, st.lastHarvestEvents)
	local paths = {}
	for path, n in pairs(st.byPath) do paths[#paths + 1] = path .. " " .. n end
	table.sort(paths)
	lines[#lines + 1] = format(L["DIAG_DEPARTURES_BLOCKS"], st.blocked.kick, st.blocked.quit,
		#paths > 0 and table.concat(paths, ", ") or "-", st.cleared, st.guarded)
	local sync = GK.DepartureSync and GK.DepartureSync.Status and GK.DepartureSync.Status()
	if sync then
		local x = sync.sync
		lines[#lines + 1] = format(L["DIAG_DEPARTURES_SYNC"], sync.records, sync.blocking, sync.hash or "-",
			x.hellosSent, x.hellosHeard, x.rounds, x.merged, x.older, x.slowestRoundMs)
	end
	return lines
end

--- The line about the recruiters' contact claims (2026-12-06, Pipeline/Claims.lua): what this copy said and heard,
--- how many leads it left to another recruiter, and the other recruiters' contacts it keeps. Nil with recruiting off.
function Diagnostics.ClaimLines()
	local C = GK.Claims
	local s = C and C.Status and C.Status()
	if not (s and s.on) then return nil end
	return { format(L["DIAG_CLAIMS"], s.coordinated and L["DIAG_ON"] or L["DIAG_OFF"], s.held, s.contacted, s.sent,
		s.heard, s.dropped, s.refused, s.collided, s.saved) }
end

--- One table of everything an install registered, from the hosts' own counts. The install tests compare it with
--- the design's surface table (section 3); /gk diag prints it.
function Diagnostics.Surfaces()
	local events, handlers = GK.HandlerCounts()
	local minimap = GK.Minimap and GK.Minimap.Counts and GK.Minimap.Counts() or { menu = 0, tooltip = 0 }
	local panel = GK.Settings and GK.Settings.Counts and GK.Settings.Counts() or { sections = 0, pages = 0, keys = {} }
	local words = GK.SlashCommands and GK.SlashCommands.Words and GK.SlashCommands.Words() or {}
	local caps = GK.CapabilityState()
	local modules = { awake = 0, dormant = 0, byCapability = {} }
	for _, m in ipairs(GK.ModuleList()) do
		local key = m.capability or "core"
		local entry = modules.byCapability[key]
		if not entry then
			entry = { count = 0, OnInit = 0, OnEnable = 0 }
			modules.byCapability[key] = entry
		end
		entry.count = entry.count + 1
		entry.OnInit = entry.OnInit + (m.phases.OnInit or 0)
		entry.OnEnable = entry.OnEnable + (m.phases.OnEnable or 0)
		if m.awake then modules.awake = modules.awake + 1 else modules.dormant = modules.dormant + 1 end
	end
	local censusHealth = GK.Census and GK.Census.JoinNumberHealth and GK.Census.JoinNumberHealth() or nil
	local rosterCounts = GK.IsActive("roster") and GK.Roster and GK.Roster.ReadyCounts and GK.Roster.ReadyCounts() or nil
	local rosterWindow = GK.IsActive("roster") and GK.RosterWindow and {
		built = GK.RosterWindow.Widgets() ~= nil,
		shown = GK.RosterWindow.IsShown(),
		tab   = GK.RosterWindow.ActiveTab(),
	} or nil
	return {
		capabilities = caps, modules = modules, events = events, handlers = handlers, words = words,
		menu = minimap.menu, tooltip = minimap.tooltip, leftClick = minimap.leftClick == true,
		menuWindows = minimap.windows or 0, menuOptions = minimap.options or 0,
		sections = panel.sections, pages = panel.keys, overview = panel.overview,
		census = (censusHealth and censusHealth.nextNumber ~= nil) and censusHealth or nil,
		rosterCounts = rosterCounts, rosterWindow = rosterWindow,
		chat = GK.Recorder and GK.Recorder.Status and GK.Recorder.Status() or nil,   -- every GuildKeeper (2026-12-06)
	}
end

--- The lines /gk diag prints for the features.
function Diagnostics.Lines()
	local s = Diagnostics.Surfaces()
	local lines = {}
	for _, name in ipairs(Diagnostics.ORDER) do
		local c = s.capabilities[name]
		local m = s.modules.byCapability[name] or { count = 0, OnInit = 0, OnEnable = 0 }
		local by = {}
		for _, who in ipairs(c.by) do by[#by + 1] = who.folder end
		lines[#lines + 1] = format(L["DIAG_CAPABILITY"], name, c.on and L["DIAG_ON"] or L["DIAG_OFF"],
			#by > 0 and table.concat(by, ", ") or "-", m.count, m.OnInit, m.OnEnable)
	end
	lines[#lines + 1] = format(L["DIAG_SURFACES"], s.modules.awake, s.modules.dormant, s.events, s.handlers,
		#s.words, s.menu, s.sections, #s.pages) .. format(L["DIAG_MENU_SECTIONS"], s.menuWindows, s.menuOptions)
	---@type table?
	local census = s.census
	if census then
		local g = census.grades or {}
		lines[#lines + 1] = format(L["DIAG_CENSUS_NUMBERS"],
			GK.GroupDigits(census.numbered), GK.GroupDigits(census.total),
			GK.GroupDigits(census.unnumbered), GK.GroupDigits(census.gaps),
			GK.GroupDigits(census.duplicates), GK.Text.Ordinal(census.nextNumber),
			GK.GroupDigits(g.known or 0), GK.GroupDigits(g.logged or 0),
			GK.GroupDigits(g.observed or 0), GK.GroupDigits(g.since or 0))
	end
	---@type table?
	local chat = s.chat
	if chat then
		lines[#lines + 1] = format(L["DIAG_CHAT"], chat.lines or 0, chat.cap or 0, chat.days or 0, chat.chars or 0, chat.hidden or 0,
			math.floor((chat.bytes or 0) / 1024), chat.adopted or 0, chat.record and L["DIAG_ON"] or L["DIAG_OFF"],
			chat.officer and L["DIAG_ON"] or L["DIAG_OFF"])
	end
	return lines
end

--- The lines after the features' (3.1.0-build.6): the guild sync, the courier sync (3.2.0: always at least one line,
--- saying whether it runs), the Roster bar and the slowest operations timed this session.
function Diagnostics.MoreLines()
	local lines = {}
	for _, line in ipairs(Diagnostics.SyncLines() or {}) do lines[#lines + 1] = line end
	for _, line in ipairs(Diagnostics.CourierLines()) do lines[#lines + 1] = line end
	for _, line in ipairs(Diagnostics.DepartureLines() or {}) do lines[#lines + 1] = line end
	for _, line in ipairs(Diagnostics.ClaimLines() or {}) do lines[#lines + 1] = line end
	local bar = GK.IsActive("roster") and GK.RosterBar and GK.RosterBar.Status and GK.RosterBar.Status() or nil
	if bar then
		lines[#lines + 1] = format(L["DIAG_ROSTER_BAR"], bar.shown and L["DIAG_ON"] or L["DIAG_OFF"],
			bar.label or "-", bar.refreshes, bar.presses, bar.settled)
	end
	local slow = {}
	for _, t in ipairs(Diagnostics.Slowest(5)) do
		slow[#slow + 1] = format("%s %.1f/%.1f ms x%d", t.op, t.max, t.total / math.max(1, t.count), t.count)
	end
	if #slow > 0 then lines[#lines + 1] = format(L["DIAG_SLOWEST"], table.concat(slow, "; ")) end
	return lines
end

--- The recruiting queue's lines (3.1.0): rows by state, replies read, Info, Info + Skip, re-invites, timings.
--- None when recruiting is off or the queue window is not loaded.
function Diagnostics.QueueLines()
	if not (GK.IsActive("recruiting") and GK.QueueFrame and GK.QueueFrame.DiagnosticCounts and GK.QueueStates) then
		return {}
	end
	local d = GK.QueueFrame.DiagnosticCounts()
	local parts = {}
	for _, state in ipairs(GK.QueueStates.ORDER) do
		local n = d.states[state] or 0
		if n > 0 then parts[#parts + 1] = format("%s %d", (GK.QueueStates.Name(state)), n) end
	end
	local r, inv = d.replies, d.invites
	return {
		format(L["DIAG_QUEUE_STATES"], d.rows, #parts > 0 and table.concat(parts, ", ") or "-"),
		format(L["DIAG_QUEUE_REPLIES"], r.accepted or 0, r.refused or 0, r.question or 0, r.acknowledged or 0,
			r.automatic or 0, r.smallTalk or 0, r.slowestMs or 0),
		format(L["DIAG_QUEUE_ACTIONS"], d.infoRecorded, d.infoUndelivered, d.infoRefused, d.infoGreyed, d.infoSkips, d.flyerRecorded,
			inv.rearmed, inv.resent, d.slowestModelMs, d.slowestRefreshMs),
		Diagnostics.SavedQueueLine(),
	}
end

--- The saved queue's line (2026-12-02): the setting, what the first roster put back and what it
--- left out and why, and the last save this session (a save runs at logout, so it reads "-" until a
--- /gk diag after one, which only a test can make).
function Diagnostics.SavedQueueLine()
	local s = GK.Queue and GK.Queue.saved or {}
	local hours = tonumber(GK.Config.Get("pipeline.persistQueueHours")) or 24
	local setting = GK.Config.Get("pipeline.persistQueue") == false and L["DIAG_OFF"]
		or (hours == 0 and L["OPT_PERSIST_FOREVER"] or hours == 1 and L["OPT_ONE_HOUR"] or format(L["OPT_HOURS"], hours))
	local save = (s.at or 0) > 0 and format(L["DIAG_SAVED_QUEUE_SAVE"], s.rows or 0, s.bytes or 0, s.ms or 0) or "-"
	return format(L["DIAG_SAVED_QUEUE"], setting, s.tried and L["DIAG_ON"] or L["DIAG_OFF"], s.restored or 0,
		s.expired or 0, s.watch or 0, s.contacted or 0, s.replied or 0, s.member or 0, s.damaged or 0, save)
end

-- THE CPU METER (0.15.2): the first /gkeeper perf starts it, the next prints what it found and keeps it running,
-- "/gkeeper perf off" stops it. What a stutter report needs, in one paste (Core/Core.lua, GK.Perf).
function Diagnostics.Perf(rest)
	local perf = GK.Perf
	local word = tostring(rest or ""):lower()
	if word == "off" then
		perf.Stop()
		GK.Print(L["PERF_STOPPED"])
		return
	end
	if not perf.on or word == "reset" then
		perf.Start()
		GK.Print(L["PERF_STARTED"])
		return
	end
	local r = perf.Report()
	if #r.sites == 0 then
		GK.Print(L["PERF_NONE"])
		return
	end
	local over = 0
	for _, s in ipairs(r.sites) do over = over + s.over end
	local seconds = math.max(1, r.seconds)
	GK.Print(format(L["PERF_HEADER"], seconds, r.total, r.total / seconds, over, perf.FRAME_MS))
	-- the rate of the game's roster updates (the fewest calls any one handler of GUILD_ROSTER_UPDATE had: one line
	-- that three pages share is charged three times), the number every roster handler's cost scales with and that
	-- nobody had counted in a large guild (performance round 11)
	local updates
	for _, s in ipairs(r.sites) do
		if s.site:find("^GUILD_ROSTER_UPDATE ") and (not updates or s.calls < updates) then updates = s.calls end
	end
	if updates and updates > 0 then GK.Print(format(L["PERF_ROSTER"], updates, seconds, seconds / updates)) end
	for i = 1, math.min(8, #r.sites) do
		local s = r.sites[i]
		GK.Print(format(L["PERF_LINE"], s.ms, s.calls, s.worst, s.site))
	end
end

function Diagnostics:OnInit()
	if GK.SlashCommands and GK.SlashCommands.Register then
		GK.SlashCommands.Register("perf", L["CMD_HELP_PERF"], Diagnostics.Perf)
	end
	if GK.SlashCommands and GK.SlashCommands.AddDiagnostic then
		GK.SlashCommands.AddDiagnostic(function()
			for _, line in ipairs(Diagnostics.Lines()) do GK.Print(line) end
			for _, line in ipairs(Diagnostics.MoreLines()) do GK.Print(line) end
		end)
		-- The recruiting queue's own lines (3.1.0), after the features'.
		GK.SlashCommands.AddDiagnostic(function()
			for _, line in ipairs(Diagnostics.QueueLines()) do GK.Print(line) end
		end)
	end
end
