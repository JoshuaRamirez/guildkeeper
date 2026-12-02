select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Core/Members.lua" -- stamp
-- Members.lua
-- Layer: infrastructure. The member registry: how a group of the addon's modules
-- registers as a MEMBER of the suite, and the order in which a member starts.
-- Depends on Core.lua only (and, at call time, on Compat.lua's GK.API).
--
-- Design: Docs/guildkeeper-suite/03-design.md section 3, plan 05-plan.md section 1.2.
--
-- A member is a named group of modules that the core can bring up on its own load and,
-- later in this file, switch off and on live. NOTHING here changes what the addon does
-- when no member exists: with no RegisterMember call, every function below is idle and the
-- two handlers it registers return at once.
--
-- THE CORE NEVER NAMES A MEMBER. Everything it knows of one arrives through
-- RegisterMember, so this file holds no member's name.

local ADDON, GK = ...
local L = GK.L
local Lib = GK.Lib

local Members = {}
GK.Members = Members

-- THE ONE GLOBAL (2.9.0; GuildKeeper again from the fat core, 2026-11-28). An addon in its own folder is handed
-- its own empty namespace table by the client, not this one, so it finds the core through a global the core owns,
-- declared in its .toc as `## X-GuildKeeper-Global:` (both global contracts, the harness's and the bytecode check's,
-- are read from it): `GuildKeeper`. The plugin shells, GuildKeeper_GM, GuildWhispers, GuildPolls and BoL Whispers
-- read `_G.GuildKeeper` and stop quietly when it is absent. It is a name the suite owns, so assigning it taints
-- nothing of Blizzard's.
--
-- THE STORE. The core's saved variable is GuildKeeperDB (`## X-GuildKeeper-SavedVariable:`); a folder that loads
-- after this one may ask for it to load after its own files (`## X-GuildKeeper-Store: GuildKeeperDB`,
-- GuildKeeper_GM's .toc), so his guild's lines are in place for the migrations (Core/Init.lua).
GK.GLOBAL = Lib.Addon.Metadata(ADDON, "X-GuildKeeper-Global") or "GuildKeeper"
GK.SAVED = Lib.Addon.Metadata(ADDON, "X-GuildKeeper-SavedVariable") or "GuildKeeperDB"
_G[GK.GLOBAL] = GK   -- luacheck: ignore 122 (the core's own declared global; no game global is assigned)

--- The contract number this core declares (`## X-GuildKeeper-Core` in its .toc). A member
--- whose own .toc declares a different number is refused at its start. Nil when a .toc
--- carries none (a working copy under test); then a member must declare none either.
GK.contract = tonumber(Lib.Addon.Metadata(ADDON, "X-GuildKeeper-Core"))

-- ---------------------------------------------------------------------------
-- State
-- ---------------------------------------------------------------------------

local registry = {}       -- name -> member
local order = {}          -- the members, in registration order
local homesLoaded = {}    -- folder name -> true once that folder's ADDON_LOADED has passed
local settled = false     -- the core's own ADDON_LOADED has run (data loaded, or refused)
local loginPassed = false -- PLAYER_LOGIN has run: a member that starts now enables at once
local listening = false   -- Members.Ready has registered the registry's two events

local Member = {}
Member.__index = Member

local Copy = GK.Lib.Store.Copy

-- The member's own switch: `on` is what was asked, `active` is whether it is running right now
-- (between its modules' OnEnable and OnDisable). Everything a member registers is gated on
-- `active`, so a handler that fires after the member went off does nothing.
--
-- A member's state, in the words the suite page will show:
--   registered  known, not started yet (its folder has not finished loading)
--   started     its modules' OnInit has run; it may be enabled or switched off
--   inert       the core is inert (the saved data is from a newer build): nothing started
--   refused     the core would not start it (a different contract number)

--- Runs `fn` under pcall and reports a failure the way GK.RunPhase does, so one broken
--- module cannot take the core, or the member's other modules, down with it.
local function Guarded(m, module, phase, ...)
	local fn = module[phase]
	if type(fn) ~= "function" then return end
	local ok, err = pcall(fn, module, ...)
	if not ok then
		GK.Warn(L["ERR_MODULE"], m.name .. "/" .. module.name, phase, tostring(err))
	end
end

--- A copy of a list of strings, so a spec the member keeps editing cannot change what the
--- core recorded; anything that is not a list of strings comes back empty.
local function Strings(list)
	local out = {}
	if type(list) == "table" then
		for i = 1, #list do
			if type(list[i]) == "string" then out[#out + 1] = list[i] end
		end
	end
	return out
end

-- ---------------------------------------------------------------------------
-- Registration
-- ---------------------------------------------------------------------------

--- A member object that is NOT in the registry, handed back when a registration is refused,
--- so the member's own file (which goes on to call :NewModule on what it got) never raises.
--- Its modules are never started and it never starts.
local function Detached(name, reason)
	return setmetatable({
		name = tostring(name), modules = {}, state = "refused", reason = reason,
		detached = true, on = false, public = {},
	}, Member)
end

--- Registers a member and returns it. Nothing runs now: the member's files may only define
--- functions and tables and call this and :NewModule (a static rule); the member starts on
--- its own folder's ADDON_LOADED, after every one of its files has run.
---
--- `spec` fields (all optional but where said):
---   title, desc   locale keys for the suite page
---   home          the folder the member's files load from; default "GuildKeeper_<name>"
---   public        the table other members reach through GK.Use; default a new empty one
---   owns          dotted paths in the saved data that are the member's ("goldLedger", "roster.rules")
---   ownsGuild     keys inside each guilds[*] bucket that are the member's
---   defaults      the member's defaults, shaped like the saved data, under its owned paths
---   guildDefaults the defaults of the ownsGuild keys, by key
---   version       the member's data version (default 1); migrations[v] takes its part from v to v+1
---   readableFrom  the lowest member version that can read what this version writes (default 1)
---   migrations    { [v] = function(part) ... return part end }, add-only while rollback is promised
---   invariants    { { check = function(db) -> boolean, reason = "LOCALE_KEY", paths = {...} } }
--- A second registration of a name is refused loudly (an old copy left installed).
function GK.RegisterMember(name, spec)
	if type(name) ~= "string" or name == "" or type(spec) ~= "table" then
		GK.Warn(L["MEMBER_BAD_REGISTRATION"], tostring(name))
		return Detached(name, "bad registration")
	end
	if registry[name] then
		GK.Warn(L["MEMBER_DUPLICATE"], name)
		return Detached(name, L["MEMBER_DUPLICATE"]:format(name))
	end
	local m = setmetatable({
		name = name,
		home = type(spec.home) == "string" and spec.home or ("GuildKeeper_" .. name),
		title = spec.title, desc = spec.desc,
		owns = Strings(spec.owns),
		ownsGuild = Strings(spec.ownsGuild),
		defaults = type(spec.defaults) == "table" and Copy(spec.defaults) or {},
		guildDefaults = type(spec.guildDefaults) == "table" and Copy(spec.guildDefaults) or {},
		migrations = type(spec.migrations) == "table" and spec.migrations or {},
		invariants = type(spec.invariants) == "table" and spec.invariants or {},
		version = tonumber(spec.version) or 1,
		readableFrom = tonumber(spec.readableFrom) or 1,
		modules = {},
		public = type(spec.public) == "table" and spec.public or {},
		state = "registered",
		on = true,
		regs = {},         -- what the member registered through :On and :Listen, to take back on off
		hooks = {},        -- hooks that cannot be undone: installed once, gated
		hookCalls = {},    -- within one start or enable: how many times each hook was asked for
		generation = 0,    -- raised on every off, so a timer from before it does nothing
	}, Member)
	registry[name] = m
	order[#order + 1] = m
	-- A registration after its folder's start (a later, runtime call) starts on the next frame,
	-- by which time the caller has defined its modules.
	if settled and homesLoaded[m.home] then
		GK.After(0, function() Members.Start(m) end)
	end
	return m
end

--- Declares a module of this member and returns it: what GK.NewModule(name) is for the core,
--- except that it is NOT put on GK (one member reaches another only through GK.Use), and the
--- member's own start order, not the core's, runs it.
function Member:NewModule(name)
	local module = { name = tostring(name), member = self }
	if not self.detached then self.modules[#self.modules + 1] = module end
	return module
end

-- ---------------------------------------------------------------------------
-- What a member registers: events, timers, hooks and listeners, recorded and gated
-- ---------------------------------------------------------------------------
-- Everything a module does at enable goes through its member, so the core can take it back
-- (design section 3). Each call is refused (false) unless the member is starting or started.

--- The private hand-off the members' registrations use now fronts the suite's bus (Core/Bus.lua, plan
--- 1.3.3): the same three calls, the same topics, the same behaviour, one list of listeners for the
--- whole suite.

--- Adds `fn` to a topic's listeners and returns it.
function Members.Subscribe(topic, fn)
	return GK.Bus.Subscribe(topic, fn)
end

--- Removes one listener from a topic.
function Members.Unsubscribe(topic, fn)
	GK.Bus.Unsubscribe(topic, fn)
end

--- Calls every listener of a topic, each under pcall, over a copy of the list.
function Members.Publish(topic, ...)
	GK.Bus.Publish(topic, ...)
end

--- Whether the member may register things now: from the first OnInit on, not once refused.
local function Accepts(m)
	return not m.detached and (m.state == "started" or m.starting == true)
end

--- Puts a recorded registration in force; true when it is.
local function Activate(reg)
	if reg.kind == "event" then
		reg.live = GK.On(reg.event, reg.wrapper) == true
	else
		Members.Subscribe(reg.topic, reg.wrapper)
		reg.live = true
	end
	return reg.live
end

--- Takes a registration back: the handler leaves the dispatcher or the topic.
local function Deactivate(reg)
	if reg.kind == "event" then
		GK.Off(reg.event, reg.wrapper)
	else
		Members.Unsubscribe(reg.topic, reg.wrapper)
	end
	reg.live = false
end

--- Wraps `fn` so it runs only while the member is running, and a raise in it is reported, never thrown
--- into the game's own code.
local function Gated(m, label, fn)
	return function(...)
		if not m.active then return end
		local ok, err = pcall(fn, ...)
		if not ok then GK.Warn(L["ERR_HANDLER"], m.name .. " " .. label, tostring(err)) end
	end
end

--- Registers a game event handler through the core's dispatcher. Gated on the member running.
--- True when the event could be registered.
function Member:On(event, fn)
	if not Accepts(self) or type(event) ~= "string" or type(fn) ~= "function" then return false end
	local m = self
	local reg = { kind = "event", event = event, windowed = self.enabling == true }
	-- the dispatcher already runs each handler under pcall and reports it by event
	reg.wrapper = function(...) if m.active then return fn(...) end end
	self.regs[#self.regs + 1] = reg
	return Activate(reg)
end

--- Subscribes to a topic. Gated on the member running, dropped when it goes off.
function Member:Listen(topic, fn)
	if not Accepts(self) or type(topic) ~= "string" or type(fn) ~= "function" then return false end
	local m = self
	local reg = { kind = "listen", topic = topic, windowed = self.enabling == true }
	reg.wrapper = function(...) if m.active then return fn(...) end end
	self.regs[#self.regs + 1] = reg
	return Activate(reg)
end

--- Runs `fn` after `delay` seconds, unless the member has gone off since (a timer that fires after
--- off, even if the member is on again by then, does nothing). True when it was scheduled.
function Member:After(delay, fn)
	if not Accepts(self) or type(fn) ~= "function" then return false end
	local m, generation = self, self.generation
	return GK.After(delay, function()
		if m.active and m.generation == generation then
			local ok, err = pcall(fn)
			if not ok then GK.Warn(L["ERR_HANDLER"], m.name .. " timer", tostring(err)) end
		end
	end)
end

local NO_OWNER = {}

--- The hook already installed for this call, if there is one, with its callback made `fn`. A hook
--- cannot be taken back, so a module that hooks again at each enable must not stack another: the
--- same callback is the same hook, and inside one start or enable the Nth ask for an (owner, key)
--- is the Nth hook installed for it before (a module that passes a fresh closure every enable
--- still gets one hook, running its newest callback).
local function FindHook(m, owner, key, fn)
	for i = 1, #m.hooks do
		local h = m.hooks[i]
		if h.owner == owner and h.key == key and h.fn == fn then return h end
	end
	if not (m.starting or m.enabling) then return nil end
	local slot = owner or NO_OWNER
	local calls = m.hookCalls[slot]
	if not calls then calls = {}; m.hookCalls[slot] = calls end
	local nth = (calls[key] or 0) + 1
	calls[key] = nth
	local seen = 0
	for i = 1, #m.hooks do
		local h = m.hooks[i]
		if h.owner == owner and h.key == key then
			seen = seen + 1
			if seen == nth then
				h.fn = fn
				return h
			end
		end
	end
end

--- A hook the game cannot take back (hooksecurefunc): installed ONCE, and its wrapper does
--- nothing while the member is off. Forms: (name, fn) for a global function, (table, name, fn).
--- True when it is installed (now or before); false when the function does not exist.
function Member:Hook(a, b, c)
	local owner, name, fn = nil, a, b
	if type(a) == "table" then owner, name, fn = a, b, c end
	if not Accepts(self) or type(name) ~= "string" or type(fn) ~= "function" then return false end
	if FindHook(self, owner, name, fn) then return true end
	if type((owner or _G)[name]) ~= "function" then
		GK.Warn(L["ERR_API_MISSING"], name)
		return false
	end
	local rec = { owner = owner, key = name, fn = fn }
	local wrapper = Gated(self, "hook " .. name, function(...) return rec.fn(...) end)
	if owner then GK.API.hooksecurefunc(owner, name, wrapper) else GK.API.hooksecurefunc(name, wrapper) end
	self.hooks[#self.hooks + 1] = rec
	return true
end

--- A script hook on a frame, installed once, gated like :Hook. True when it is installed.
function Member:HookScript(frame, script, fn)
	if not Accepts(self) or type(frame) ~= "table" or type(frame.HookScript) ~= "function"
		or type(script) ~= "string" or type(fn) ~= "function" then
		return false
	end
	if FindHook(self, frame, script, fn) then return true end
	local rec = { owner = frame, key = script, fn = fn }
	local wrapper = Gated(self, "script " .. script, function(...) return rec.fn(...) end)
	local ok, err = pcall(frame.HookScript, frame, script, wrapper)
	if not ok then
		GK.Warn(L["ERR_API_FAILED"], "HookScript " .. script, tostring(err))
		return false
	end
	self.hooks[#self.hooks + 1] = rec
	return true
end

-- ---------------------------------------------------------------------------
-- Enabling
-- ---------------------------------------------------------------------------

--- Runs each module's OnEnable in order. The member counts as running from the first call, so
--- a handler that fires while it is being enabled is not lost.
local function EnableMember(m)
	if m.enabled then return end
	m.enabled = true
	m.active = true
	-- what the member registered outside an enable (at OnInit) comes back; what an enable
	-- registered is registered again by that enable's own OnEnable below
	for i = 1, #m.regs do
		if not m.regs[i].live then Activate(m.regs[i]) end
	end
	m.enabling = true
	m.hookCalls = {}
	for i = 1, #m.modules do Guarded(m, m.modules[i], "OnEnable") end
	m.enabling = false
end
Members.EnableMember = EnableMember

--- Takes a running member back to nothing: it stops being active first (so a handler that fires
--- during the switch does nothing), each module's OnDisable runs in REVERSE order, and every
--- event, listener and timer it registered is dropped. Hooks stay installed and do nothing.
local function DisableMember(m)
	if not m.enabled then return end
	m.active = false
	m.generation = m.generation + 1
	for i = #m.modules, 1, -1 do Guarded(m, m.modules[i], "OnDisable") end
	local kept = {}
	for i = 1, #m.regs do
		local reg = m.regs[i]
		if reg.live then Deactivate(reg) end
		if not reg.windowed then kept[#kept + 1] = reg end
	end
	m.regs = kept
	m.enabled = false
end

-- ---------------------------------------------------------------------------
-- Switching
-- ---------------------------------------------------------------------------
-- A switch is asked for by the settings page and carried out one frame later, never inside the
-- setter that asked. In combat it waits for PLAYER_REGEN_ENABLED. Asks are carried out in the order
-- they were made; a second ask for the same member before the first runs replaces its wish and
-- keeps its place in line. The switch is for this session: nothing is written to saved data.

local queue = {}          -- members with a wish waiting, in the order first asked
local scheduled = false   -- a one-frame drain is already on its way

local function InCombat()
	return GK.API.InCombatLockdown() == true
end

--- Carries out one wish.
local function Apply(m, want)
	if m.state ~= "started" or m.on == want then return end
	m.on = want
	if want then
		if loginPassed then EnableMember(m) end
	else
		DisableMember(m)
	end
	Members.Publish("module", m.name, want)
end

--- Carries out every waiting wish, in order, unless the player is in combat (then the end of
--- combat does it).
local function Drain()
	scheduled = false
	if #queue == 0 or InCombat() then return end
	local list = queue
	queue = {}
	for i = 1, #list do
		local m = list[i]
		local want = m.pending
		m.pending = nil
		if want ~= nil then Apply(m, want) end
	end
end

--- Asks for a member to be switched on or off. Returns "queued" (it runs next frame), "combat"
--- (it waits for combat to end, and the page should say so), true when the member is already as
--- asked, or false and the reason when it cannot be switched (unknown, never started, refused).
function Members.SetEnabled(name, on)
	local m = registry[name]
	if not m then return false, "unknown member" end
	if m.state ~= "started" then return false, m.reason or m.state end
	on = on == true
	if m.pending == nil then
		if m.on == on then return true end
		queue[#queue + 1] = m
	end
	m.pending = on
	if InCombat() then return "combat" end
	if not scheduled then
		scheduled = true
		if not GK.After(0, Drain) then Drain() end
	end
	return "queued"
end

function Member:SetEnabled(on)
	return Members.SetEnabled(self.name, on)
end

--- A wish waiting for combat to end is carried out when it ends. Registered by Members.Ready.
local function OnRegenEnabled()
	if #queue > 0 then Drain() end
end

-- ---------------------------------------------------------------------------
-- A member's own part of the saved data: migrations, repair, invariants
-- ---------------------------------------------------------------------------
-- The core repairs only the core's part. A member's part is the dotted paths it `owns` plus the
-- `ownsGuild` keys inside every guilds[*] bucket. Its migrations and its repair run on a COPY of
-- that part; only when every step has succeeded is the copy put back and the member's data version
-- stamped (modules.versions[name]). Anything that fails leaves the saved data exactly as it was.

--- Refuses a member: records why (for the suite page) and says it once.
local function Refuse(m, state, key, ...)
	m.state = state
	m.reason = L[key]:format(...)
	GK.Warn("%s", m.reason)
end

local function Segments(path)
	local out = {}
	for segment in path:gmatch("[^.]+") do out[#out + 1] = segment end
	return out
end

--- The value at a dotted path, or nil when any step is not a table.
local function GetPath(root, path)
	local node = root
	for _, key in ipairs(Segments(path)) do
		if type(node) ~= "table" then return nil end
		node = node[key]
	end
	return node
end

--- Whether `path` can be written under `root`: every step above the last is a table or absent.
local function CanWrite(root, path)
	local node = root
	local keys = Segments(path)
	for i = 1, #keys - 1 do
		local nextNode = node[keys[i]]
		if nextNode == nil then return true end
		if type(nextNode) ~= "table" then return false end
		node = nextNode
	end
	return true
end

--- Writes a value at a dotted path, making the tables above it (CanWrite said it could).
local function SetPath(root, path, value)
	local node = root
	local keys = Segments(path)
	for i = 1, #keys - 1 do
		if node[keys[i]] == nil then node[keys[i]] = {} end
		node = node[keys[i]]
	end
	node[keys[#keys]] = value
end

--- A copy of the member's part: its owned paths, and its owned keys of every guild bucket.
local function ExtractPart(db, m)
	local part = {}
	for _, path in ipairs(m.owns) do
		local value = GetPath(db, path)
		if value ~= nil then SetPath(part, path, Copy(value)) end
	end
	if #m.ownsGuild > 0 and type(db.guilds) == "table" then
		part.guilds = {}
		for bucketKey, bucket in pairs(db.guilds) do
			if type(bucket) == "table" then
				local mine = {}
				for _, key in ipairs(m.ownsGuild) do
					if bucket[key] ~= nil then mine[key] = Copy(bucket[key]) end
				end
				part.guilds[bucketKey] = mine
			end
		end
	end
	return part
end

--- How many replaced values the side record keeps (the newest win).
local REPLACED_CAP = 20

--- Keeps a value the repair is about to replace (it was the wrong type) in a bounded side record, so a
--- repair never loses one silently: the saved data's own `meta.replaced`, newest last, at most
--- REPLACED_CAP entries. Created only when something is replaced, so a file nothing was repaired in
--- gains no key.
local function KeepReplaced(m, path, value)
	local db = GK.db
	if type(db) ~= "table" then return end
	if type(db.meta) ~= "table" then db.meta = {} end
	local list = db.meta.replaced
	if type(list) ~= "table" then list = {}; db.meta.replaced = list end
	list[#list + 1] = { member = m.name, path = path, value = Copy(value), at = GK.Now() }
	while #list > REPLACED_CAP do table.remove(list, 1) end
end

--- Reconciles `saved` against `defaults` like Lib.Store.Reconcile (in place; absent filled, a table
--- recursed into, unknown keys kept), but hands every wrong-typed value it replaces to `keep(path, value)`
--- first. Returns the number of replacements.
local function ReconcileKeeping(saved, defaults, path, keep)
	local losses = 0
	for key, default in pairs(defaults) do
		local value = saved[key]
		local here = path .. "." .. tostring(key)
		if value == nil then
			saved[key] = Copy(default)
		elseif type(default) == "table" then
			if type(value) ~= "table" then
				keep(here, value)
				saved[key] = Copy(default)
				losses = losses + 1
			else
				losses = losses + ReconcileKeeping(value, default, here, keep)
			end
		elseif type(value) ~= type(default) then
			keep(here, value)
			saved[key] = default
			losses = losses + 1
		end
	end
	return losses
end

--- Fills one key from its default: absent is filled, the wrong type is replaced (a loss, the old value
--- kept by `keep`), a table is reconciled below. Never writes nil. Returns the losses.
local function FillKey(holder, key, default, path, keep)
	local value = holder[key]
	if value == nil then
		holder[key] = Copy(default)
		return 0
	end
	if type(default) == "table" then
		if type(value) ~= "table" then
			keep(path, value)
			holder[key] = Copy(default)
			return 1
		end
		return ReconcileKeeping(value, default, path, keep)
	end
	if type(value) ~= type(default) then
		keep(path, value)
		holder[key] = default
		return 1
	end
	return 0
end

--- Repairs the part against the member's own defaults: its owned paths, and the owned keys of EVERY
--- guild bucket (which the core's own repair never does). Every value it replaces is kept (see
--- KeepReplaced). Returns the number of losses.
local function RepairPart(m, part)
	local losses = 0
	local function keep(path, value) KeepReplaced(m, path, value) end
	for _, path in ipairs(m.owns) do
		local default = GetPath(m.defaults, path)
		if default ~= nil then
			local keys = Segments(path)
			local holder = part
			for i = 1, #keys - 1 do
				if type(holder[keys[i]]) ~= "table" then holder[keys[i]] = {} end
				holder = holder[keys[i]]
			end
			losses = losses + FillKey(holder, keys[#keys], default, path, keep)
		end
	end
	for bucketKey, mine in pairs(part.guilds or {}) do
		for _, key in ipairs(m.ownsGuild) do
			local default = m.guildDefaults[key]
			if default ~= nil then
				losses = losses + FillKey(mine, key, default, "guilds." .. tostring(bucketKey) .. "." .. key, keep)
			end
		end
	end
	return losses
end

--- Whether two values are deeply equal (tables by content, everything else by ==).
local function DeepEqual(a, b)
	if type(a) ~= "table" or type(b) ~= "table" then return a == b end
	for k, v in pairs(a) do if not DeepEqual(v, b[k]) then return false end end
	for k in pairs(b) do if a[k] == nil then return false end end
	return true
end

--- The first key a migration's result lacks that the part held before it (add-only: a step may add and
--- change, never remove), as a dotted path, or nil. Walks every table, so a removed nested key counts.
local function Lacks(before, after, prefix)
	for key, value in pairs(before) do
		local path = prefix and (prefix .. "." .. tostring(key)) or tostring(key)
		local now = after[key]
		if now == nil then return path end
		if type(value) == "table" then
			if type(now) ~= "table" then return path end
			local found = Lacks(value, now, path)
			if found then return found end
		end
	end
	return nil
end

--- Walks the member's migrations from `from` up to its version over the part. Returns the part, or
--- nil and why (a missing step, a step that raised, a step that returned no table).
local function Migrate(m, part, from)
	for v = from, m.version - 1 do
		local step = m.migrations[v]
		if type(step) ~= "function" then return nil, "no step for version " .. v end
		local ok, result = pcall(step, part)
		if not ok then return nil, tostring(result) end
		if type(result) ~= "table" then return nil, "step " .. v .. " returned no table" end
		part = result
	end
	return part
end

--- The first place in the part that is not the member's own (a step that wrote outside it), or nil.
local function Stray(m, part)
	local function Under(path, owned) return path == owned or path:sub(1, #owned + 1) == owned .. "." end
	local function Above(path)
		for _, owned in ipairs(m.owns) do
			if owned:sub(1, #path + 1) == path .. "." then return true end
		end
		return false
	end
	local guildKeys = {}
	for _, key in ipairs(m.ownsGuild) do guildKeys[key] = true end
	local function Walk(node, prefix)
		for key, value in pairs(node) do
			local path = prefix and (prefix .. "." .. tostring(key)) or tostring(key)
			local covered = false
			for _, owned in ipairs(m.owns) do
				if Under(path, owned) then covered = true end
			end
			if not covered then
				if prefix == nil and key == "guilds" and #m.ownsGuild > 0 and type(value) == "table" then
					for bucketKey, mine in pairs(value) do
						if type(mine) ~= "table" then return "guilds." .. tostring(bucketKey) end
						for innerKey in pairs(mine) do
							if not guildKeys[innerKey] then return "guilds." .. tostring(bucketKey) .. "." .. tostring(innerKey) end
						end
					end
				elseif Above(path) and type(value) == "table" then
					local found = Walk(value, path)
					if found then return found end
				else
					return path
				end
			end
		end
	end
	return Walk(part, nil)
end

--- Whether the finished part can be put back: every owned path and the stamp can be written.
local function CanCommit(db, m)
	for _, path in ipairs(m.owns) do
		if not CanWrite(db, path) then return false, path end
	end
	if not CanWrite(db, "modules.versions." .. m.name) then return false, "modules.versions" end
	return true
end

--- Writes what `new` holds into `live`, IN PLACE where both are tables, so a table a core module cached
--- at its OnInit is still the live one afterwards (it is never replaced by a copy). Nothing is removed:
--- a repair and an add-only migration never take a key away.
local function SyncInto(live, new)
	for key, value in pairs(new) do
		local was = live[key]
		if type(value) == "table" and type(was) == "table" then
			SyncInto(was, value)
		elseif was ~= value then
			live[key] = value
		end
	end
end

--- Puts the finished part back over the saved data, in place, and stamps the member's versions. With
--- `unchanged` (the stored version is current and the repair changed nothing) the saved data is not
--- written at all, only the stamp is kept right.
local function Commit(db, m, part, stored, from, unchanged)
	if not unchanged then
		for _, path in ipairs(m.owns) do
			local value = GetPath(part, path)
			local keys = Segments(path)
			local live = GetPath(db, path)
			if value ~= nil or live ~= nil then
				if value == nil then
					local holder = db
					for i = 1, #keys - 1 do holder = type(holder) == "table" and holder[keys[i]] or nil end
					if type(holder) == "table" then holder[keys[#keys]] = nil end
				elseif type(value) == "table" and type(live) == "table" then
					SyncInto(live, value)
				else
					SetPath(db, path, value)
				end
			end
		end
		for bucketKey, mine in pairs(part.guilds or {}) do
			local bucket = db.guilds and db.guilds[bucketKey]
			if type(bucket) == "table" then
				for _, key in ipairs(m.ownsGuild) do
					local value, live = mine[key], bucket[key]
					if type(value) == "table" and type(live) == "table" then
						SyncInto(live, value)
					elseif live ~= value then
						bucket[key] = value
					end
				end
			end
		end
	end
	local version = math.max(from, m.version)
	local readableFrom = math.max(stored and tonumber(stored.readableFrom) or 1, m.readableFrom)
	if not (stored and tonumber(stored.version) == version and tonumber(stored.readableFrom) == readableFrom) then
		SetPath(db, "modules.versions." .. m.name, { version = version, readableFrom = readableFrom })
	end
end

--- Steps 4 and 5 of a member's start: its migrations and then its repair, on a copy of its own part.
--- Returns true when the member may go on, or false after refusing it (it stays off, says why, and
--- its saved part is exactly as it was).
local function PrepareData(m)
	local db = GK.db
	if #m.owns == 0 and #m.ownsGuild == 0 then return true end
	local versions = type(db.modules) == "table" and type(db.modules.versions) == "table" and db.modules.versions or nil
	local stored = versions and versions[m.name]
	local from = 1
	if stored ~= nil then
		if type(stored) ~= "table" or tonumber(stored.version) == nil then
			Refuse(m, "refused", "MEMBER_NEWER_DATA", m.name)
			return false
		end
		if (tonumber(stored.readableFrom) or 1) > m.version then
			Refuse(m, "refused", "MEMBER_NEWER_DATA", m.name)
			return false
		end
		from = tonumber(stored.version) or 1
	elseif GK.startedEmpty == true then
		-- A FRESH INSTALL has nothing for a step to convert: the member starts at its current version,
		-- not at step 1 (a step that assumes data would raise on an empty part).
		from = m.version
	end
	local part = ExtractPart(db, m)
	local original = Copy(part)
	if from < m.version then
		local why
		part, why = Migrate(m, part, from)
		if not part then
			Refuse(m, "refused", "MEMBER_MIGRATION_FAILED", m.name, why)
			return false
		end
		-- ADD-ONLY (the promise that keeps a rollback readable): a step may add and change, never remove.
		local lacking = Lacks(original, part)
		if lacking then
			Refuse(m, "refused", "MEMBER_MIGRATION_FAILED", m.name, "it removed what the part held: " .. lacking)
			return false
		end
	end
	local losses = RepairPart(m, part)
	local stray = Stray(m, part)
	if stray then
		Refuse(m, "refused", "MEMBER_MIGRATION_FAILED", m.name, "it wrote outside its own part: " .. stray)
		return false
	end
	local can, where = CanCommit(db, m)
	if not can then
		Refuse(m, "refused", "MEMBER_MIGRATION_FAILED", m.name, "cannot write " .. tostring(where))
		return false
	end
	Commit(db, m, part, stored, from, from == m.version and DeepEqual(original, part))
	if losses > 0 then GK.Warn(L["MEMBER_REPAIRED_LOSS"], m.name, losses) end
	return true
end

--- Step 6's checks: each invariant of the member over the live data. One that fails or raises is
--- reported and NOTHING is reset (a reset of a failed check once deleted his lines of the day).
local function RunInvariants(m)
	for i = 1, #m.invariants do
		local inv = m.invariants[i]
		if type(inv) == "table" and type(inv.check) == "function" then
			local ok, held = pcall(inv.check, GK.db)
			if not ok then
				GK.Warn(L["MEMBER_INVARIANT"], m.name, tostring(held))
			elseif not held then
				GK.Warn(L["MEMBER_INVARIANT"], m.name, tostring(inv.reason and L[inv.reason] or "?"))
			end
		end
	end
end

-- ---------------------------------------------------------------------------
-- Start
-- ---------------------------------------------------------------------------

--- Brings one member up, in this order (design section 3): (1) the core is inert: record it,
--- start nothing, say why on the page; (2) its contract number is not the core's: refuse;
--- (3) a duplicate was refused at registration; (4) its migrations and (5) its repair, on its
--- own part; (6) its invariants, then each module's OnInit, in order. Enabling follows at
--- PLAYER_LOGIN, or at once when login has passed.
function Members.Start(m)
	if m.state ~= "registered" then return end
	if GK.inert or type(GK.db) ~= "table" then
		m.state = "inert"
		m.reason = L["MEMBER_INERT"]:format(m.name)
		return
	end
	local theirs = tonumber(Lib.Addon.Metadata(m.home, "X-GuildKeeper-Core"))
	if theirs ~= GK.contract then
		Refuse(m, "refused", "MEMBER_CONTRACT", m.name, tostring(theirs), tostring(GK.contract))
		return
	end
	if not PrepareData(m) then return end
	RunInvariants(m)
	for i = 1, #m.modules do
		local module = m.modules[i]
		-- off must undo on (design section 3): a module that enables without a way back cannot be switched
		if type(module.OnEnable) == "function" and type(module.OnDisable) ~= "function" then
			GK.Warn(L["ERR_MODULE"], m.name .. "/" .. module.name, "OnDisable", "missing: a module with an OnEnable must undo it")
		end
	end
	m.starting = true
	m.hookCalls = {}
	for i = 1, #m.modules do Guarded(m, m.modules[i], "OnInit", GK.db) end
	m.starting = false
	m.state = "started"
	if loginPassed and m.on then EnableMember(m) end
end

--- Called by Init.lua once the core's own ADDON_LOADED work is done, data loaded or refused:
--- every member whose folder has loaded by now starts, the core folder's own members among them.
function Members.Ready()
	-- the end of combat is listened for from here, once, not at load (plan 1.3.10)
	if not listening then
		listening = true
		GK.On("PLAYER_REGEN_ENABLED", OnRegenEnabled)
	end
	settled = true
	homesLoaded[ADDON] = true
	for i = 1, #order do
		if homesLoaded[order[i].home] then Members.Start(order[i]) end
	end
end

-- ---------------------------------------------------------------------------
-- Parts in their own folders (3.0.0)
-- ---------------------------------------------------------------------------
-- A folder built on the core whose files use the core's own namespace (GuildKeeper_GM, 3.0.0 on; Recruiting and
-- Roster were such folders until the fat core, 2026-11-28, which moved their files back in) declares core modules
-- with GK.NewModule, as files inside the core folder do, and they start through GK.CatchUp on their folder's load.
-- Every one of their files first asks PartLoads, with the folder name the client hands it, and stops
-- when the answer is no. The answer is worked out once per folder: the folder's contract number must be
-- this core's (the same rule as a member's), and the folder is registered as a member, so the suite
-- knows it is there; a second copy under the same name is refused like a duplicate member.
local parts = {}   -- folder -> true (loads) or false (refused)

--- Whether the files of a part's folder may load. `folder` is the first value the client passes a file.
function GK.PartLoads(folder)
	if type(folder) ~= "string" or folder == "" then return false end
	if folder == ADDON then return true end   -- a part's file loaded inside the core folder (the harness)
	local known = parts[folder]
	if known ~= nil then return known end
	-- A part that names the core it is built for (`## X-GuildKeeper-Needs`) never joins another.
	local needs = Lib.Addon.Metadata(folder, "X-GuildKeeper-Needs")
	if needs and needs ~= ADDON then
		GK.Warn(L["PART_WRONG_CORE"], folder, needs)
		parts[folder] = false
		return false
	end
	local theirs = tonumber(Lib.Addon.Metadata(folder, "X-GuildKeeper-Core"))
	if theirs ~= GK.contract then
		GK.Warn(L["MEMBER_CONTRACT"], folder, tostring(theirs), tostring(GK.contract))
		parts[folder] = false
		return false
	end
	-- A folder that names the store (GuildKeeper_GM: `## X-GuildKeeper-Store`) is the host the core is built into, not a
	-- part beside it: its files load, and it is not listed as a member that could be switched off.
	if Lib.Addon.Metadata(folder, "X-GuildKeeper-Store") then
		parts[folder] = true
		return true
	end
	local name = Lib.Addon.Metadata(folder, "X-GuildKeeper-Module") or folder:gsub("^GuildKeeper_", ""):gsub("^BoL_", "")
	-- AN OLD FOLDER LEFT INSTALLED (3.0.0): GuildKeeper_Recruiting was recruiting's folder in the 3.0.0 candidates,
	-- and BoL_Recruiter is now. Both name the module Recruiting; the one that loads second would run recruiting a
	-- second time, so it is refused, and the refusal names the folder to delete.
	local existing = registry[name]
	if existing and existing.home ~= folder then
		GK.Warn(L["PART_DUPLICATE"], folder, existing.home, folder)
		parts[folder] = false
		return false
	end
	local m = GK.RegisterMember(name, { home = folder })
	parts[folder] = not m.detached
	return parts[folder]
end

--- The parts whose folders loaded, by folder name, in load order.
function Members.Parts()
	local out = {}
	for i = 1, #order do
		if parts[order[i].home] then out[#out + 1] = order[i].home end
	end
	return out
end

--- Called by Init.lua at PLAYER_LOGIN, after the core's own OnEnable.
function Members.Enable()
	loginPassed = true
	for i = 1, #order do
		local m = order[i]
		if m.state == "started" and m.on then EnableMember(m) end
	end
end

--- Another folder's ADDON_LOADED, passed on by Init.lua's lifecycle handler (which is the one listener of
--- the event): a member's folder has finished loading, so its members start (once the core has settled).
function Members.AddonLoaded(name)
	if name == ADDON then return end   -- the core's own folder: Init.lua calls Members.Ready
	homesLoaded[name] = true
	if not settled then return end
	for i = 1, #order do
		if order[i].home == name then Members.Start(order[i]) end
	end
end

-- ---------------------------------------------------------------------------
-- Associates
-- ---------------------------------------------------------------------------
-- An associate is another addon (not a member: it has no `Dependencies: GuildKeeper` and keeps its
-- own saved data and its own on/off) that asks to appear on the suite page and open under GuildKeeper's
-- panel. It needs no catalogue line: it registers itself.

local associates = {}      -- name -> { name, title, desc, page, state }
local associateOrder = {}
local host                 -- function(associate) -> true when the panel opened it; set by the panel

--- Installs the function that opens an associate's page under the GuildKeeper panel. The panel
--- is built later than this file; until it installs one, every opener answers false.
function Members.SetHost(fn)
	host = type(fn) == "function" and fn or nil
end

--- What an opener answers: true (opened under GuildKeeper), "combat" (not now; the associate says
--- to try after combat and does NOT fall back to a category of its own) or false (the core could not
--- host it after all: the associate registers its own category and opens that).
local function Open(associate)
	if GK.inert or not host then return false end
	if InCombat() then return "combat" end
	local ok, opened = pcall(host, associate)
	if not ok then
		GK.Warn(L["ERR_API_FAILED"], "RegisterAssociate " .. associate.name, tostring(opened))
		return false
	end
	return opened == true
end

--- Registers an associate: spec = { title (string), desc (string, optional), page (a canvas frame),
--- state (function returning "on", "off" or "blocked") }. Callable at the associate's own
--- ADDON_LOADED or later, and again to replace what it gave. Returns `{ open = function }` at once, or
--- false when the core is inert (there is nothing to host it under) or the spec is unusable. No
--- category is returned: the panel does not exist yet when an associate loads.
function GK.RegisterAssociate(name, spec)
	if GK.inert then return false end
	if type(name) ~= "string" or name == "" or type(spec) ~= "table" or type(spec.title) ~= "string"
		or type(spec.page) ~= "table" or type(spec.state) ~= "function" then
		GK.Warn(L["ERR_API_FAILED"], "RegisterAssociate " .. tostring(name), "it needs a name, a title, a page and a state function")
		return false
	end
	local associate = { name = name, title = spec.title, desc = spec.desc, page = spec.page, state = spec.state }
	if not associates[name] then associateOrder[#associateOrder + 1] = name end
	associates[name] = associate
	return { open = function() return Open(associate) end }
end

--- The associates for the suite page, in registration order: { name, title, desc, page, state },
--- `state` being "on", "off" or "blocked" (what the associate answers, anything else read as "blocked").
function Members.Associates()
	local out = {}
	for i = 1, #associateOrder do
		local a = associates[associateOrder[i]]
		local ok, state = pcall(a.state)
		if not ok or (state ~= "on" and state ~= "off") then state = "blocked" end
		out[#out + 1] = { name = a.name, title = a.title, desc = a.desc, page = a.page, state = state }
	end
	return out
end

-- ---------------------------------------------------------------------------
-- Calls between members
-- ---------------------------------------------------------------------------

--- The public table of the member of that name, only while it is loaded (started) and on; nil
--- otherwise (unknown, not started yet, refused, inert, or switched off). The one way a member
--- reaches another: a caller that gets nil does without, which is what makes each member optional.
function GK.Use(name)
	local m = registry[name]
	if m and m.state == "started" and m.on then return m.public end
	return nil
end

-- ---------------------------------------------------------------------------
-- Reading
-- ---------------------------------------------------------------------------

--- The dotted saved-data paths owned by the members registered right now, for the core's own repair
--- to leave to them (plan 1.2.8). Empty while no member is registered.
function Members.OwnedPaths()
	local out = {}
	for i = 1, #order do
		for _, path in ipairs(order[i].owns) do out[#out + 1] = path end
	end
	return out
end

--- The registered member of that name, or nil.
function Members.Get(name)
	return registry[name]
end

--- What the suite page shows of a member: { state, reason, on, active, pending, title, desc }, or nil.
--- `pending` is the switch waiting for a frame or for combat to end (true = on, false = off).
function Members.State(name)
	local m = registry[name]
	if not m then return nil end
	return { state = m.state, reason = m.reason, on = m.on, active = m.active == true,
		pending = m.pending, title = m.title, desc = m.desc }
end

--- The registered members in registration order (a copy of the list).
function Members.List()
	local out = {}
	for i = 1, #order do out[i] = order[i] end
	return out
end
