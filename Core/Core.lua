-- Core.lua
-- Layer: infrastructure. Namespace, event dispatch, console output.
-- Depends on nothing but the WoW API, the locale table and LibBlades-1.0 (the
-- Blades of Law standard library, embedded under Libs/). Every other file
-- depends on this one.
--
-- Since 2.5.0 the helpers themselves live in the library, shared with the
-- other addons (Libs/README.md at the repository root has the table of what
-- each replaced). GuildKeeper keeps its own NAMES for them -- GK.Print,
-- GK.On, GK.After, GK.SplitChat -- so the ninety-odd call sites are unchanged
-- and the addon's own wording (locale strings, colours) stays here.

local ADDON, GK = ...

local L = GK.L

-- THE FILES THAT RAN (suite plan 1.2.9). Every GuildKeeper-owned file the .toc lists after this one begins
-- with a generated stamp line that appends its own path here (Tests/stamp.lua); Core/Manifest.lua is the
-- baked list to compare it with. The files before this one are not stamped: this table did not exist.
GK.Loaded = GK.Loaded or {}

--- The standard library. Read once, here: the only file that names LibStub.
local Lib = LibStub("LibBlades-1.0")
GK.Lib = Lib

--- The core's own folder (GuildKeeper), as the client names it.
GK.FOLDER = ADDON

-- ---------------------------------------------------------------------------
-- Identity
-- ---------------------------------------------------------------------------

--- Addon metadata moved to C_AddOns in 10.x and the global was removed in
--- retail; the library probes both (Lib.Addon.Metadata).
--- A folder's version, as the addon reports it.
---
--- The packager substitutes @project-version@ at build time. An unsubstituted
--- token means this is a working copy rather than a release, which is worth
--- knowing when a user pastes a version into a bug report.
function GK.ReadVersion(folder)
	local version = Lib.Addon.Metadata(folder, "Version") or "0.0.0-dev"
	if version:find("@") then version = "dev" end
	return version
end

-- BoL Core's own; the host's (GuildKeeper's) where there is one, from when the store is chosen (Core/Init.lua),
-- so his saved file and /gkeeper diag record the GuildKeeper release that wrote them, as before 3.0.0.
GK.version = GK.ReadVersion(ADDON)

-- ---------------------------------------------------------------------------
-- Output
-- ---------------------------------------------------------------------------

-- GK.Print writes one line to the default chat frame, prefixed and coloured.
-- GK.Warn writes a user-facing problem: distinct from Print so that a future
-- setting can silence chatter without silencing failures, and so that the
-- degraded states in REQUIREMENTS §11b are visually distinguishable from
-- progress. GK.Debug is design-time instrumentation, shown only while the
-- saved `debug` flag is on.
--
-- THE PREFIX IS "GuildKeeper" (the fat core, 2026-11-28): every install is GuildKeeper, with its features in
-- plugin addons beside it, so every line says GuildKeeper, as every GuildKeeper before 3.0.0 did (his chat archive
-- reads them). GK.SetBrand can still rename it (a test does). The three functions stay the same functions, so
-- anything that wraps one (the test harness wraps GK.Warn) keeps its wrapper.
local function NewLog(tag)
	return Lib.Log.New({
		tag = tag,
		color = "ffd100",
		debug = function() return type(GK.db) == "table" and GK.db.debug end,
	})
end
local log = NewLog("GuildKeeper")
GK.brand = nil   -- chosen with the store (GK.SetBrand)
GK.Print = function(...) return log.Print(...) end
GK.Warn = function(...) return log.Warn(...) end
GK.Debug = function(...) return log.Debug(...) end

--- Names the addon in chat and in every word: "GuildKeeper" under GuildKeeper, "BoL Recruiter" alone (or a part's
--- `## X-BoL-Brand`). The words are written with GuildKeeper's name and its /gkeeper (the names they were written
--- under); for any other host each is rewritten once, here, before a page or a line uses it.
function GK.SetBrand(name)
	if type(name) ~= "string" or name == "" or name == GK.brand then return end
	GK.brand = name
	log = NewLog(name)
	if name ~= "GuildKeeper" then
		-- the command too: the words name /gkeeper and /gk, which only GuildKeeper registers; alone it is /bol
		for key, value in pairs(L) do
			if type(value) == "string" and (value:find("GuildKeeper", 1, true) or value:find("/gk", 1, true)) then
				value = value:gsub("GuildKeeper", name):gsub("/gkeeper", "/bol"):gsub("/gk(%A)", "/bol%1")
				rawset(L, key, value)
			end
		end
	end
end

-- ---------------------------------------------------------------------------
-- Event dispatch
-- ---------------------------------------------------------------------------
-- One frame for the whole addon. Modules register by event name, so no module
-- needs its own frame or its own OnEvent branch tree.

-- A handler that errors must not prevent the handlers registered after it
-- from running, nor kill the dispatcher for every later event; the library
-- runs each under pcall and reports here. GK.Warn is looked up at report time,
-- not captured, so anything that wraps it (the test harness does) sees it.
local quietMissing = false   -- GK.OnIfPresent: an event this client lacks is skipped without a word

local dispatcher = Lib.Events.New({
	name = "GuildKeeperEventFrame",
	onError = function(event, err) GK.Warn(L["ERR_HANDLER"], event, err) end,
	onMissing = function(event) if not quietMissing then GK.Warn(L["ERR_EVENT_MISSING"], event) end end,
})

--- Registers `fn` to run when `event` fires. Multiple modules may register for
--- the same event; they run in registration order.
---
--- RegisterEvent RAISES on an unknown event name, and an event that exists in
--- one flavour or patch may not in the next -- so a name that was correct when
--- written can become a hard error at login after an update. Since this runs
--- during PLAYER_LOGIN, an unguarded call takes the whole addon down before
--- any of it loads. Guarded, the addon loses one signal and says so.
-- ---------------------------------------------------------------------------
-- The CPU meter, /gk perf (0.15.2)
-- ---------------------------------------------------------------------------
-- A guildmate, 11 Dec 21:22, of the stutter: "the whole time its on". Nothing in the addon could say what it was
-- spending, so the next report has numbers: /gk perf starts the meter, and while it runs every event handler, every
-- timer and the frame drivers (GK.PerfWrap) are timed with the client's clock and charged to where they were
-- registered. Off (the default) a handler costs one test of a flag and a timer nothing at all.
local perf = { on = false, sites = {}, started = 0, startedAt = 0 }
GK.Perf = perf

local function PerfNow()
	local clock = rawget(_G, "debugprofilestop")
	if type(clock) == "function" then return clock() end
	return 0
end

--- Charges `ms` milliseconds to `site`.
function perf.Charge(site, ms)
	local s = perf.sites[site]
	if not s then
		s = { site = site, calls = 0, ms = 0, worst = 0, over = 0 }
		perf.sites[site] = s
	end
	s.calls = s.calls + 1
	s.ms = s.ms + ms
	if ms > s.worst then s.worst = ms end
	if ms > perf.FRAME_MS then s.over = s.over + 1 end
end
perf.FRAME_MS = 16   -- one frame at 60 frames a second: a single call past it is a stutter of its own

--- Where a function was registered from, as "Folder/File.lua:line" (`level` as debug.getinfo counts).
function perf.Origin(level)
	-- the client's debugstack: one line naming the file and line `level` calls up from here
	local stack = rawget(_G, "debugstack")
	local line = type(stack) == "function" and stack(level + 1, 1, 0) or nil
	if type(line) ~= "string" then return "?" end
	line = line:gsub("\\", "/")
	local file, num = line:match("([^%[%]\"@:]+%.lua)[\"%]]*:(%d+)")
	if not file then return "?" end
	return (file:match("[Aa]dd[Oo]ns/(.+)$") or file) .. ":" .. num
end

--- `fn` timed under `site` while the meter runs; as `fn` itself while it does not.
function GK.PerfWrap(site, fn)
	return function(...)
		if not perf.on then return fn(...) end
		local t0 = PerfNow()
		fn(...)
		perf.Charge(site, PerfNow() - t0)
	end
end

--- Starts (or restarts) the meter with nothing charged yet.
function perf.Start()
	perf.sites = {}
	perf.on = true
	perf.started = PerfNow()
	perf.startedAt = (rawget(_G, "GetTime") or function() return 0 end)()
end

function perf.Stop() perf.on = false end

--- What the meter found: seconds measured, the total milliseconds, and the sites, costliest first.
function perf.Report()
	local list, total = {}, 0
	for _, s in pairs(perf.sites) do
		list[#list + 1] = s
		total = total + s.ms
	end
	table.sort(list, function(a, b)
		if a.ms ~= b.ms then return a.ms > b.ms end
		return a.site < b.site
	end)
	local seconds = (rawget(_G, "GetTime") or function() return 0 end)() - perf.startedAt
	return { seconds = seconds, total = total, sites = list }
end

-- each (event, handler) wrapped once, so GK.Off finds the handler GK.On registered
local perfWrapped = {}

function GK.On(event, fn)
	if type(fn) ~= "function" then return dispatcher:On(event, fn) end
	perfWrapped[event] = perfWrapped[event] or setmetatable({}, { __mode = "k" })
	local wrapped = perfWrapped[event][fn]
	if not wrapped then
		wrapped = GK.PerfWrap(event .. " " .. perf.Origin(2), fn)
		perfWrapped[event][fn] = wrapped
	end
	return dispatcher:On(event, wrapped)
end

--- GK.On for an event that may not exist in this client (the chat recorder's long list, ChatRecorder's rule:
--- one missing event must not stop the rest): false, and nothing said, when the client lacks it.
function GK.OnIfPresent(event, fn)
	quietMissing = true
	local ok = GK.On(event, fn)
	quietMissing = false
	return ok
end

--- The client's windows an addon waits for: their number in Enum.PlayerInteractionType
--- (PlayerInteractionManagerConstantsDocumentation.lua) and the older events for each.
local WINDOWS = {
	GuildBanker = { 10, "GUILDBANKFRAME_OPENED", "GUILDBANKFRAME_CLOSED" },
	MailInfo = { 17, "MAIL_SHOW", "MAIL_CLOSED" },
	Auctioneer = { 21, "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED" },
}

--- Calls `opened` when the client opens a window of WINDOWS and `closed` when it closes. This client opens them through
--- PLAYER_INTERACTION_MANAGER_FRAME_SHOW (Blizzard_GuildBankUI_Bootstrap.lua, MailFrame.lua); the older events are
--- documented, but on the guild lead's client the bank's never came (2026-12-23: its logs were read, its gold never).
--- Both are listened for, and an opening that comes both ways is one. Returns a function that stops listening.
function GK.OnWindow(kind, opened, closed)
	local spec = WINDOWS[kind]
	local types = _G.Enum and _G.Enum.PlayerInteractionType
	local wanted = types and types[kind] or spec[1]
	local openAt
	local function show()
		local now = GK.API.GetTime()
		if openAt and now - openAt < 1 then return end
		openAt = now
		opened()
	end
	local function hide()
		if not openAt then return end
		openAt = nil
		if closed then closed() end
	end
	local events = {
		[spec[2]] = show,
		[spec[3]] = hide,
		PLAYER_INTERACTION_MANAGER_FRAME_SHOW = function(shown) if shown == wanted then show() end end,
		PLAYER_INTERACTION_MANAGER_FRAME_HIDE = function(hidden) if hidden == wanted then hide() end end,
	}
	for event, fn in pairs(events) do GK.OnIfPresent(event, fn) end
	return function()
		for event, fn in pairs(events) do GK.Off(event, fn) end
	end
end

--- How many events the core listens for and how many handlers it holds, for /gk diag.
function GK.HandlerCounts()
	local events, handlers = 0, 0
	for _, list in pairs(dispatcher.handlers) do
		events = events + 1
		handlers = handlers + #list
	end
	return events, handlers
end

--- Removes a handler GK.On registered (2.9.0, for the suite's members: a member that is
--- switched off takes back what it registered). The frame stops listening for the event
--- when its last handler goes.
function GK.Off(event, fn)
	local wrapped = perfWrapped[event] and perfWrapped[event][fn]
	dispatcher:Off(event, wrapped or fn)
end


-- ---------------------------------------------------------------------------
-- Frames
-- ---------------------------------------------------------------------------

--- CreateFrame that survives a template Blizzard has removed.
---
--- Widget templates are not globals and cannot be probed, so the only way to
--- know a template still exists is to try. CreateFrame raises when it does
--- not, and a raise inside a UI build means the player gets no window at all
--- -- over styling. Falling back to an unstyled frame keeps the addon usable
--- and says what happened.
function GK.CreateFrame(kind, name, parent, template)
	if template then
		local ok, frame = pcall(CreateFrame, kind, name, parent, template)
		if ok and frame then return frame end
		GK.Warn(L["ERR_TEMPLATE_MISSING"], tostring(template))
	end
	return CreateFrame(kind, name, parent)
end

--- Every source a candidate can arrive from, as this build produces them.
---
--- A REGISTRY, because there wasn't one. The source is a bare string written at
--- six call sites in five files, and nothing tied them together -- so when a
--- roster-import feature was removed, its `"import"` string went with the code
--- and stayed in the ledger. Twenty-six entries carry a source this build can no
--- longer produce, and the results panel went on ranking it under "where should
--- I spend my clicks", which is a question about what to do next.
---
--- Kept in the data and marked in the display, exactly as a deleted template is:
--- the counts are real history and deserve to be shown, but a channel that
--- cannot be used is not a place to spend anything.
GK.SOURCES = {
	who = true,          -- a /who sweep
	chat = true,         -- someone asking in a public channel
	guildfinder = true,  -- a Guild Finder applicant
	manual = true,       -- typed, targeted or pasted in
	reply = true,        -- they answered a whisper
	welcome = true,      -- greeting someone who just joined
	helper = true,       -- contacted by a guild helper, taken in from their results (3.0.0)
}

--- Whether this build can still produce candidates from `source`.
function GK.IsLiveSource(source)
	return GK.SOURCES[source or ""] == true
end

--- A frame to be hosted INSIDE the settings panel, not floating over the world.
---
--- The three editors were each a movable window with its own title bar and
--- close button, all anchored near the screen centre, and opening two put one
--- on top of the other -- with a third addon's buttons drawing through both,
--- because same-strata frames interleave. The fix is not to arrange the pile
--- better; it is to stop making one. Configuration belongs in the place the
--- game already provides for it.
---
--- Deliberately does NOT set a parent, a point, or a size beyond its own: the
--- settings canvas owns placement, and a frame that anchors itself fights it.
--- `title` (core 3.0.1) heads the page as the game heads its own settings pages, the name in
--- GK.Style's PAGE_TITLE over the game's divider: the guild lead found the canvas pages unlike
--- the Tracking page beside them, which the game titles. `page.contentTop` is then the y offset
--- the page's content starts at (0 for a page with no title).
---
--- OnCommit / OnDefault / OnRefresh are the hooks the settings system calls on
--- a canvas page. Every editor here writes through Config.Set as the player
--- types, so there is nothing to commit later; they are defined anyway, because
--- absent is indistinguishable from broken from the caller's side.
function GK.CanvasPage(name, width, height, title)
	---@type table
	local page = CreateFrame("Frame", name, nil)
	page:SetSize(width, height)
	page.name = name
	page.contentTop = 0
	if title and GK.Style and GK.Style.PageHeader then GK.Style.PageHeader(page, title) end
	page.OnCommit = function() end
	page.OnDefault = function() end
	page.OnRefresh = function() end

	-- Hidden until the panel shows it. A settings page is not visible because
	-- it was built; it is visible because its category is the open one -- and
	-- every editor here refreshes on OnShow, which only fires on the edge. Left
	-- shown, the page would already be "shown" when the panel opened it, no
	-- edge would occur, and the content would never be drawn.
	page:Hide()
	return page
end

-- ---------------------------------------------------------------------------
-- Deferred work
-- ---------------------------------------------------------------------------

--- Runs `fn` after `delay` seconds; true when it was scheduled.
---
--- 2.5.0: a missing C_Timer is REFUSED and said, no longer answered by calling
--- `fn` at once. Running a delayed call immediately inverts its meaning -- the
--- /who timeout would fire before the reply it waits for, a paced second
--- message would go out before the first -- which GuildPrune had already found
--- and fixed in its own copy; the library holds the one correct version.
--- C_Timer exists on every client this addon loads on, so this is a guard on a
--- wrong branch, not a change anyone sees.
function GK.After(delay, fn)
	-- timed only while /gk perf runs: the caller is looked up then, never otherwise
	if perf.on and type(fn) == "function" then fn = GK.PerfWrap("timer " .. perf.Origin(2), fn) end
	if Lib.Timer.After(delay, fn) then return true end
	GK.Warn(L["ERR_API_MISSING"], "C_Timer.After")
	return false
end

-- ---------------------------------------------------------------------------
-- Module registry
-- ---------------------------------------------------------------------------
-- Modules declare themselves rather than being wired up by a central list, so
-- adding a file means adding it to the .toc and nothing else.

local modules = {}

-- THE LIFECYCLE (2.10.0, suite plan 1.3.10). The three events that start everything (ADDON_LOADED,
-- PLAYER_ENTERING_WORLD, PLAYER_LOGIN) used to be registered by Core/Init.lua at its top level. A core
-- file now only DEFINES: Init.lua assigns GK.Lifecycle.<EVENT> = function, and the registry listens for
-- the events itself, the first time any module is declared (every core file that has an init declares
-- one at its top, so this is before any event can arrive). The handler is looked up when the event
-- arrives, so the order the files load in does not matter.
GK.Lifecycle = {}
local lifecycleStarted = false
local LIFECYCLE_EVENTS = { "ADDON_LOADED", "PLAYER_ENTERING_WORLD", "PLAYER_LOGIN" }

local function StartLifecycle()
	for _, event in ipairs(LIFECYCLE_EVENTS) do
		GK.On(event, function(...)
			local handler = GK.Lifecycle[event]
			if handler then return handler(...) end
		end)
	end
end

-- ---------------------------------------------------------------------------
-- Capabilities (the fat core, 2026-11-28)
-- ---------------------------------------------------------------------------
-- Every feature's code is in this folder, and every feature is DORMANT until an addon built on it switches it
-- on: GuildKeeper_Recruiter (recruiting), GuildKeeper_Welcomer (welcoming), GuildKeeper_Kicker (kick),
-- GuildKeeper_Promoter (promote, demote), GuildKeeper_Bank (bank), and the guild lead setting (lead, Data/Lead.lua). The guild chat recorder has no capability:
-- it runs in every GuildKeeper (2026-12-06, Chat/Recorder.lua). A module declared with a capability
-- runs no phase -- so it registers no event, hook, timer, frame, word, menu entry or page -- until that capability
-- is on. Design: docs/design/2026-11-28-guildkeeper-fat-core-thin-shells.md, sections 1 and 2.

--- The capabilities, and the ones each brings with it: the three rank actions share the roster's rules,
--- standings and settings, which come on once whichever of them comes first.
GK.CAPABILITIES = {
	-- The message pools, sending in order and the Messages pages (2026-11-30): shared by recruiting and welcoming,
	-- as the roster is by kick, promote and demote. No plugin switches it on by itself.
	messages = {},
	recruiting = { "messages" },
	-- Greeting the people who join (GuildKeeper_Welcomer, 2026-11-30): it was part of recruiting until then.
	-- Design: Forever/Docs/GuildKeeper-Welcomer-Thin-Client-Design-2026-11-30.md.
	welcoming = { "messages" },
	roster = {},
	kick = { "roster" },
	promote = { "roster" },
	demote = { "roster" },
	-- The guild lead's pages (2026-12-21; GuildKeeper_GM until then): the gold ledger, the guild records, the message of
	-- the day, the Discord claims and the exact join times, with every feature the lead uses, so he never loses one to an
	-- unticked plugin box. Switched on by the account-wide setting lead.on when the store loads (Data/Lead.lua).
	lead = { "recruiting", "welcoming", "kick", "promote", "demote", "bank" },
	-- What the guild bank holds and its logs (2026-12-23; part of "lead" until then): shared by the lead's pages and the
	-- bank's stock lists. No plugin switches it on by itself.
	bankrecords = {},
	-- The guild bank's stock lists, buying what is short and the gold owed for it (GuildKeeper_Bank, 2026-12-23).
	-- Design: docs/design/2026-12-23-guildkeeper-bank.md.
	bank = { "bankrecords" },
	-- No module needs it since 2026-12-06 (the recorder runs in every GuildKeeper). Kept so an old GuildKeeper_Chat
	-- (before its 2026-12-06 stub) that still calls GuildKeeper.Activate("chat") is not warned about.
	chat = {},
}

-- capability -> { on = true, by = { { folder, at, ms } ... }, phase = { OnInit = ms, OnEnable = ms } }
local capabilities = {}

--- Whether a capability is switched on.
function GK.IsActive(capability)
	local c = capabilities[capability]
	return c ~= nil and c.on == true
end

--- What the diagnostics read: capability -> { on, by = { { folder, at } }, ms = { OnInit, OnEnable } }.
function GK.CapabilityState()
	local out = {}
	for name in pairs(GK.CAPABILITIES) do
		local c = capabilities[name]
		local by, ms = {}, {}
		if c then
			for i, who in ipairs(c.by) do by[i] = { folder = who.folder, at = who.at } end
			for phase, value in pairs(c.ms) do ms[phase] = value end
		end
		out[name] = { on = c ~= nil and c.on == true, by = by, ms = ms }
	end
	return out
end

--- Declares a module with an optional OnInit (fired once, after saved
--- variables are available) and OnEnable (fired once the player is in world).
--- `capability` (optional) names the feature the module is part of: the module is dormant until it is on.
function GK.NewModule(name, capability)
	if not lifecycleStarted then
		lifecycleStarted = true
		StartLifecycle()
	end
	if capability ~= nil and not GK.CAPABILITIES[capability] then
		error("GK.NewModule: unknown capability " .. tostring(capability) .. " for " .. tostring(name), 2)
	end
	local module = { name = name, capability = capability, phases = {} }
	modules[#modules + 1] = module
	GK[name] = module
	return module
end

--- The modules, in declaration order: { name, capability, awake, phases } copies, for the diagnostics.
function GK.ModuleList()
	local out = {}
	for i, module in ipairs(modules) do
		local phases = {}
		for phase, ms in pairs(module.phases) do phases[phase] = type(ms) == "number" and ms or 0 end
		out[i] = { name = module.name, capability = module.capability,
			awake = module.capability == nil or GK.IsActive(module.capability), phases = phases }
	end
	return out
end

--- Runs one lifecycle phase across every module, in declaration order.
--- A module that errors is reported and skipped; the phase continues, because
--- one broken subsystem should not prevent the rest of the addon loading.
-- THE PARTS' MODULES (3.0.0). Recruiting and Roster load from their own folders, after the core's, and
-- the client runs the core's ADDON_LOADED before their files: a module declared after a phase has run
-- missed it. `ran[phase]` holds how many modules the phase reached and the arguments it ran with, so
-- GK.CatchUp can run it for the modules declared since, in declaration order.
local ran = {}

--- Milliseconds, for the diagnostics' timings: the client's high-resolution clock, or 0 where there is none.
local function Now()
	local clock = rawget(_G, "debugprofilestop")
	if type(clock) == "function" then return clock() end
	return 0
end
--- The same clock for any part's timings (3.1.0-build.6: the sync and the Roster bar, Diagnostics.Note).
GK.ClockMs = Now

--- Runs `phase` for one module unless it is dormant. A module that errors is reported and skipped. `again`
--- (GK.RunPhase) runs a phase the module has had already, as every RunPhase always has (a test's reload);
--- the catch-up paths (GK.CatchUp, a capability waking) never do.
local function RunModule(module, phase, again, ...)
	if module.phases[phase] and not again then return end
	if module.capability and not GK.IsActive(module.capability) then return end
	module.phases[phase] = true
	local fn = module[phase]
	if fn then
		local started = Now()
		local ok, err = pcall(fn, module, ...)
		module.phases[phase] = Now() - started   -- milliseconds, for /gk diag (still truthy: the phase ran)
		if not ok then
			GK.Warn(L["ERR_MODULE"], module.name, phase, tostring(err))
		end
	end
end

local function RunModules(phase, from, again, ...)
	for i = from, #modules do RunModule(modules[i], phase, again, ...) end
end

local function RunPhase(phase, ...)
	ran[phase] = { upTo = #modules, n = select("#", ...), args = { ... } }
	RunModules(phase, 1, true, ...)
end

GK.RunPhase = RunPhase

--- Runs each phase that has already run (OnInit, then OnEnable) for the modules declared since, so a
--- part whose folder loads after the core's starts as if it had loaded with it. Called at every later
--- folder's ADDON_LOADED and safe to call any time: a module is never started twice.
function GK.CatchUp()
	for _, phase in ipairs({ "OnInit", "OnEnable" }) do
		local done = ran[phase]
		if done and done.upTo < #modules then
			local from = done.upTo + 1
			done.upTo = #modules
			RunModules(phase, from, false, unpack(done.args, 1, done.n))
		end
	end
end

--- Wakes the modules of a capability that has just come on: each phase that has already run (OnInit, then
--- OnEnable) runs now for them, in declaration order, and the time it took is kept for the diagnostics.
local function Wake(name)
	local c = capabilities[name]
	for _, phase in ipairs({ "OnInit", "OnEnable" }) do
		local done = ran[phase]
		if done then
			local started = Now()
			for i = 1, done.upTo do
				if modules[i].capability == name then RunModule(modules[i], phase, false, unpack(done.args, 1, done.n)) end
			end
			c.ms[phase] = (c.ms[phase] or 0) + (Now() - started)
		end
	end
end

--- Switches a capability on, for the addon `folder` (the shell's own folder name, from its `...`). Safe to call
--- any number of times, from any number of folders: a capability already on only records one more activator,
--- and nothing is registered twice. The capabilities it brings (GK.CAPABILITIES) come on first. Refused, with a
--- warning, for an unknown name or a folder whose `## X-GuildKeeper-Core` is not this core's contract number.
--- Returns true when the capability is on.
function GK.Activate(capability, folder)
	local brings = GK.CAPABILITIES[capability]
	if not brings then
		GK.Warn(L["CAPABILITY_UNKNOWN"], tostring(folder), tostring(capability))
		return false
	end
	if type(folder) == "string" and folder ~= GK.FOLDER then
		local theirs = tonumber(Lib.Addon.Metadata(folder, "X-GuildKeeper-Core"))
		if GK.contract ~= nil and theirs ~= GK.contract then
			GK.Warn(L["MEMBER_CONTRACT"], folder, tostring(theirs), tostring(GK.contract))
			return false
		end
	end
	for _, other in ipairs(brings) do GK.Activate(other, folder) end
	local c = capabilities[capability]
	local fresh = c == nil
	if fresh then
		c = { on = true, by = {}, ms = {} }
		capabilities[capability] = c
	end
	-- each folder is listed once, however many of its capabilities bring this one (Promoter: promote and demote)
	local listed = false
	for _, who in ipairs(c.by) do if who.folder == tostring(folder) then listed = true end end
	if not listed then
		c.by[#c.by + 1] = { folder = tostring(folder), at = type(GK.Now) == "function" and GK.Now() or nil }
	end
	if fresh then
		Wake(capability)
		-- A page cannot join the settings panel after the game has built it: said once, at the moment it happens.
		if ran.OnEnable and not GK.inert and GK.Print then GK.Print(L["CAPABILITY_LATE"], capability) end
	end
	return true
end
