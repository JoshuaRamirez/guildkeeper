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
Diagnostics.ORDER = { "recruiting", "roster", "kick", "promote", "demote", "chat", "messages", "welcoming" }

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

--- The sync's lines for /gk diag: counters, drops by reason, peers, records. Nil when the sync is not running.
function Diagnostics.SyncLines()
	local status = GK.ExceptionSync and GK.ExceptionSync.Status and GK.ExceptionSync.Status()
	if not status then return nil end
	local lines = {}
	local net, sync = status.net, status.sync
	lines[#lines + 1] = format(L["DIAG_SYNC"], status.records, status.live, status.hash or "-",
		status.myRank, status.trustRank, status.listening and L["DIAG_ON"] or L["DIAG_OFF"])
	lines[#lines + 1] = format(L["DIAG_SYNC_TRAFFIC"], net.sent, net.sentChunks, net.chunked, net.received,
		net.receivedChunks, net.reassembled, status.queued, net.queuePeak)
	lines[#lines + 1] = format(L["DIAG_SYNC_ROUNDS"], sync.hellosSent, sync.hellosHeard, sync.rounds, sync.merged,
		sync.older, sync.lastRoundMs, sync.slowestRoundMs)
	local drops = {}
	for _, reason in ipairs(GK.Net.DROP_REASONS) do
		local n = net.dropped[reason] or 0
		if n > 0 then drops[#drops + 1] = reason .. " " .. n end
	end
	lines[#lines + 1] = format(L["DIAG_SYNC_DROPS"], #drops > 0 and table.concat(drops, ", ") or "-")
	local peers = {}
	for _, p in pairs(net.peers) do peers[#peers + 1] = p end
	table.sort(peers, function(a, b) return (a.lastSeen or 0) > (b.lastSeen or 0) end)
	local now = GK.API.GetTime() or 0
	for i = 1, math.min(8, #peers) do
		local p = peers[i]
		lines[#lines + 1] = format(L["DIAG_SYNC_PEER"], tostring(p.name), tostring(p.version or "?"),
			tonumber(p.rankIndex) or -1, math.floor(math.max(0, now - (p.lastSeen or now))))
	end
	return lines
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
		chat = GK.Recorder and GK.IsActive("chat") and GK.Recorder.Status and GK.Recorder.Status() or nil,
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
		lines[#lines + 1] = format(L["DIAG_CHAT"], chat.lines, chat.cap, chat.chars, chat.hidden,
			math.floor(chat.bytes / 1024), chat.adopted, chat.guildOnly and L["DIAG_ON"] or L["DIAG_OFF"])
	end
	return lines
end

--- The lines after the features' (3.1.0-build.6): the guild sync, the Roster bar and the slowest operations timed
--- this session. Empty on an install that runs none of them.
function Diagnostics.MoreLines()
	local lines = {}
	for _, line in ipairs(Diagnostics.SyncLines() or {}) do lines[#lines + 1] = line end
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
	}
end

function Diagnostics:OnInit()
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
