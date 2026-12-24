select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Data/Trim.lua" -- stamp
-- Trim.lua
-- Layer: data. Trim options on everything GuildKeeper saves (2026-12-06, the guild lead: "i want trim options on all
-- the data to be responsible for the other officers"). One list of stores, each with how long it is kept and/or how
-- many entries at most, a size readout, and the trims that hold them there. The Data page (UI/DataFrame.lua) shows it.
--
-- THE RULES.
--   * Defaults are what an ordinary officer should carry, so somebody who never opens the page stays bounded.
--   * A trim never removes what correctness needs: a contact still inside the recontact window (the guild's shared
--     record of who was whispered, Pipeline/Claims.lua), a contact whose door is closed (joined, declined, already
--     in a guild, a reply still waiting), a current member, a live kick, a kick exception, the watch list, an open
--     poll, or a sync removal still inside its window. Those stores are listed as exempt with the reason.
--   * Trims are local. Nothing a trim removes is a removal for anyone else: the contacts it drops are already out of
--     the shared record, the census refuses removals (Core/SyncCatalog.lua, Sync.CENSUS), and Info and chat are not
--     synced. A row a guildmate sends back is parked, not re-filed (Census.NoteJoin's session-only pending).
--   * The guild lead can push recommended limits (the courier's settings feature "gk.trim", and a setup string). A
--     pushed limit is a ceiling: each person keeps the lower of theirs and the lead's, so anyone can keep LESS.
--   * Trims run at login (after a delay, in small steps) and at logout, never in combat.

local _, GK = ...
local L = GK.L

local Trim = GK.NewModule("Trim")

Trim.STEP = 400              -- removals per step
Trim.STEP_GAP = 0.05         -- seconds between steps
Trim.LOGIN_DELAY = 30        -- seconds after login before the first trim, so login itself never waits on it
Trim.COMBAT_RETRY = 5        -- seconds between looks while in combat
Trim.SAMPLE = 64             -- entries measured for a size readout; the rest is extrapolated

-- ---------------------------------------------------------------------------
-- Limits: own, pushed, effective
-- ---------------------------------------------------------------------------

--- The paths a guild lead may push, and where each person's own value lives. 0 is "no limit" for every one.
--- `own` reads this person's value; `check` says whether a value is allowed.
local function ConfigLimit(path)
	return {
		path = path,
		own = function() return GK.Config.Get(path) end,
		set = function(v) return (GK.Config.Set(path, v)) end,
		check = function(v) return type(v) == "number" and (GK.Config.CheckRule(path, v)) == true end,
	}
end

local function ChatDB() return GK.Recorder and GK.Recorder.db or nil end

local LIMITS = {
	ConfigLimit("trim.contactsDays"),
	ConfigLimit("trim.departedDays"),
	ConfigLimit("trim.departedMax"),
	ConfigLimit("trim.infoDays"),
	{
		path = "chat.days",
		own = function() local db = ChatDB() return db and db.settings.days or nil end,
		set = function(v)
			local db = ChatDB()
			if not db then return false end
			db.settings.days = GK.Recorder.ClampDays(v)
			return true
		end,
		check = function(v) return type(v) == "number" and v >= 0 and v <= (GK.Recorder and GK.Recorder.DAYS_MAX or 365) end,
	},
	{
		path = "chat.cap",
		own = function() local db = ChatDB() return db and db.settings.cap or nil end,
		set = function(v)
			local db = ChatDB()
			if not db then return false end
			db.settings.cap = GK.Recorder.ClampCap(v)
			return true
		end,
		check = function(v)
			local CR = GK.Recorder
			return type(v) == "number" and CR ~= nil and v >= CR.CAP_MIN and v <= CR.CAP_MAX
		end,
	},
}
local byPath = {}
for _, lim in ipairs(LIMITS) do byPath[lim.path] = lim end
Trim.LIMITS = LIMITS

--- The guild lead's pushed limits: GuildKeeperDB.trimPushed = { [path] = number, from = name, at = time }.
function Trim.Pushed()
	local db = GK.db
	if not db then return {} end
	db.trimPushed = type(db.trimPushed) == "table" and db.trimPushed or {}
	return db.trimPushed
end

--- The lower of two limits where 0 (or nil) is "no limit".
function Trim.Lower(a, b)
	a, b = tonumber(a) or 0, tonumber(b) or 0
	if a <= 0 then return b > 0 and b or 0 end
	if b <= 0 then return a end
	return math.min(a, b)
end

--- The limit in force: the lower of this person's own value and the guild lead's pushed one.
function Trim.Effective(path)
	local lim = byPath[path]
	if not lim then return 0 end
	return Trim.Lower(lim.own(), Trim.Pushed()[path])
end

--- This person's own value, set from the page. Returns true when it was taken.
function Trim.SetOwn(path, value)
	local lim = byPath[path]
	value = tonumber(value)
	if not lim or not value or not lim.check(math.floor(value)) then return false end
	return lim.set(math.floor(value)) and true or false
end

--- The guild lead's limit for one path, taken from a push or a setup string. A value that is not allowed is refused.
function Trim.TakePushed(path, value, from)
	local lim = byPath[path]
	if not lim then return false end
	if value == nil then
		Trim.Pushed()[path] = nil
		return true
	end
	if not lim.check(value) then return false end
	local pushed = Trim.Pushed()
	pushed[path] = value
	pushed.from = from and tostring(from) or pushed.from
	pushed.at = GK.Now()
	return true
end

--- What this person recommends: their own values, as a push or a setup string carries them.
function Trim.Recommended()
	local out = {}
	for _, lim in ipairs(LIMITS) do
		local v = lim.own()
		if type(v) == "number" then out[lim.path] = v end
	end
	return out
end

--- A setup string's limits, taken in. Returns how many were taken.
function Trim.TakeRecommended(data, from)
	if type(data) ~= "table" then return 0 end
	local n = 0
	for _, lim in ipairs(LIMITS) do
		if data[lim.path] ~= nil and Trim.TakePushed(lim.path, data[lim.path], from) then n = n + 1 end
	end
	return n
end

-- ---------------------------------------------------------------------------
-- Sizes
-- ---------------------------------------------------------------------------

--- About how many bytes a value takes in the saved file (keys, values, quotes and separators).
local function Bytes(v, depth)
	local t = type(v)
	if t == "string" then return #v + 4 end
	if t ~= "table" then return 8 end
	if (depth or 0) > 6 then return 16 end
	local n = 4
	for k, x in pairs(v) do n = n + Bytes(k, 7) + Bytes(x, (depth or 0) + 1) + 6 end
	return n
end
Trim.Bytes = Bytes

--- The entries of a table and their size in the saved file, measured on a sample and extrapolated.
--- `want(key, value)` limits it to some entries. Returns count, bytes.
function Trim.Measure(t, want)
	if type(t) ~= "table" then return 0, 0 end
	local count, sampled, bytes = 0, 0, 0
	for k, v in pairs(t) do
		if not want or want(k, v) then
			count = count + 1
			if sampled < Trim.SAMPLE then
				sampled = sampled + 1
				bytes = bytes + Bytes(k, 7) + Bytes(v, 1) + 6
			end
		end
	end
	if sampled == 0 then return 0, 0 end
	return count, math.floor(bytes / sampled * count + 0.5)
end

-- ---------------------------------------------------------------------------
-- The stores
-- ---------------------------------------------------------------------------

local function Bucket() return GK.Ledger and GK.Ledger.Bucket and GK.Ledger.GuildKey() and GK.Ledger.Bucket(GK.Ledger.GuildKey()) end
local function Members() return GK.Census and GK.Census.Members and GK.Census.Members() or nil end
local function Departed(_, r) return type(r) == "table" and r.left and true or false end

--- A contact whose door is closed: removing it would let Recruiting ask them again (Ledger.IsEligible).
function Trim.ContactKept(entry)
	return type(entry) ~= "table" or GK.Ledger.DoorClosed(entry)
end

--- What the trim does with a contact last whispered before `cutoff`: "drop" it, "shed" its story (a closed door keeps
--- who and the door, a marker; a waiting reply keeps its words), or nil to leave it.
local function ContactFate(entry, cutoff)
	if type(entry) ~= "table" or (tonumber(entry.lastContact) or 0) >= cutoff then return nil end
	if not Trim.ContactKept(entry) then return "drop" end
	if (entry.tier or 1) ~= GK.Ledger.MARKER and not GK.Ledger.ReplyWaits(entry) then return "shed" end
	return nil
end

--- How many days contacts are kept: the setting, but never inside the recontact window (those are the guild's
--- shared record of who was whispered, and dropping them would be a removal for every recruiter).
function Trim.ContactDays()
	local days = Trim.Effective("trim.contactsDays")
	if days <= 0 then return 0 end
	local window = tonumber(GK.Config.Get("ledger.recontactDays")) or 30
	return math.max(days, window + 1)
end

-- Each store: key, label (locale key), measure() -> count, bytes, limits = { days = path, max = path },
-- plan(now) -> a list of steps { fn, n } (fn does up to n removals and returns how many it did), or exempt = reason
-- (locale key). Exempt stores are only measured.
Trim.STORES = {
	{
		key = "contacts", label = "TRIM_S_CONTACTS", hint = "TRIM_H_CONTACTS", limits = { days = "trim.contactsDays" },
		measure = function() local b = Bucket() return Trim.Measure(b and b.entries) end,
		plan = function(now)
			local b = Bucket()
			local days = Trim.ContactDays()
			if not b or days <= 0 then return {} end
			local cutoff = now - days * 86400
			local drop, shed = {}, {}
			for key, e in pairs(b.entries) do
				local fate = ContactFate(e, cutoff)
				if fate == "drop" then drop[#drop + 1] = key elseif fate == "shed" then shed[#shed + 1] = key end
			end
			-- Asked again at each one: the steps wait out a fight, and somebody whispered or heard from since the plan
			-- was made is kept.
			return {
				list = drop,
				each = function(key) return ContactFate(b.entries[key], cutoff) == "drop" and GK.Ledger.Remove(b, key) or 0 end,
				also = {
					list = shed,
					each = function(key) return ContactFate(b.entries[key], cutoff) == "shed" and GK.Ledger.Shed(b, key) or 0 end,
				},
			}
		end,
	},
	{
		key = "departed", label = "TRIM_S_DEPARTED", hint = "TRIM_H_DEPARTED",
		limits = { days = "trim.departedDays", max = "trim.departedMax" },
		measure = function() return Trim.Measure(Members(), Departed) end,
		plan = function(now)
			local members = Members()
			if not members then return {} end
			local days, max = Trim.Effective("trim.departedDays"), Trim.Effective("trim.departedMax")
			local rows = {}
			for name, r in pairs(members) do
				if Departed(name, r) then rows[#rows + 1] = { name = name, at = tonumber(r.leftAt) or 0 } end
			end
			table.sort(rows, function(a, b)
				if a.at ~= b.at then return a.at < b.at end
				return a.name < b.name
			end)
			local cutoff = days > 0 and now - days * 86400 or nil
			local over = max > 0 and #rows - max or 0
			local drop = {}
			for i, row in ipairs(rows) do
				if i <= over or (cutoff and row.at < cutoff) then drop[#drop + 1] = row.name end
			end
			return { list = drop, each = function(name)
				-- a member who came back since the plan was made is kept
				local r = members[name]
				if type(r) ~= "table" or not r.left then return 0 end
				members[name] = nil
				return 1
			end }
		end,
	},
	{
		key = "info", label = "TRIM_S_INFO", hint = "TRIM_H_INFO", limits = { days = "trim.infoDays" },
		measure = function()
			local b = Bucket()
			local n1, b1 = Trim.Measure(b and b.infoSent)
			local n2, b2 = Trim.Measure(b and b.flyerSent)
			return n1 + n2, b1 + b2
		end,
		plan = function(now)
			local b = Bucket()
			local days = Trim.Effective("trim.infoDays")
			if not b or days <= 0 then return {} end
			return { list = { b }, each = function(bucket) return GK.Ledger.PruneInfoSent(bucket, now, days * 86400) end }
		end,
	},
	{
		key = "chat", label = "TRIM_S_CHAT", hint = "TRIM_H_CHAT", limits = { days = "chat.days", max = "chat.cap" },
		measure = function()
			local db = ChatDB()
			if not db then return 0, 0 end
			local n, bytes = #db.lines, 0
			for i = 1, math.min(n, Trim.SAMPLE) do bytes = bytes + #tostring(db.lines[i]) + 4 end
			return n, n > 0 and math.floor(bytes / math.min(n, Trim.SAMPLE) * n + 0.5) or 0
		end,
		plan = function(now)
			local db = ChatDB()
			if not db then return {} end
			return { list = { db }, each = function(chat) return GK.Recorder.Trim(chat, now) or 0 end }
		end,
	},
	-- Exempt: measured, never trimmed here, each for the reason it names.
	{ key = "departures", label = "TRIM_S_DEPARTURES", exempt = "TRIM_X_DEPARTURES",
		measure = function()
			local b = Bucket()
			local n1, b1 = Trim.Measure(b and b.kicked)
			local n2, b2 = Trim.Measure(b and b.quits)
			return n1 + n2, b1 + b2
		end },
	{ key = "exceptions", label = "TRIM_S_EXCEPTIONS", exempt = "TRIM_X_EXCEPTIONS",
		measure = function() local b = Bucket() return Trim.Measure(b and b.kickExceptions) end },
	{ key = "watch", label = "TRIM_S_WATCH", exempt = "TRIM_X_WATCH",
		measure = function() local db = GK.db return Trim.Measure(db and db.watchList and db.watchList.entries) end },
	{ key = "members", label = "TRIM_S_MEMBERS", exempt = "TRIM_X_MEMBERS",
		measure = function() return Trim.Measure(Members(), function(k, r) return not Departed(k, r) end) end },
	{ key = "courier", label = "TRIM_S_COURIER", exempt = "TRIM_X_COURIER",
		measure = function()
			local saved = GK.db and GK.db.courier
			local count, bytes = 0, 0
			for _, g in pairs(saved and saved.guilds or {}) do
				for _, st in pairs(type(g) == "table" and g.topics or {}) do
					local n, b = Trim.Measure(type(st) == "table" and st.rep)
					count, bytes = count + n, bytes + b
				end
			end
			return count, bytes
		end },
	{ key = "learning", label = "TRIM_S_LEARNING", exempt = "TRIM_X_LEARNING",
		measure = function()
			local s = GK.db and GK.db.schedulerState
			return Trim.Measure(s and s.groups)
		end },
	{ key = "records", label = "TRIM_S_RECORDS", exempt = "TRIM_X_RECORDS",
		measure = function()
			local db = GK.db or {}
			local count, bytes = 0, 0
			for _, t in ipairs({ db.goldLedger, db.bankWatch, db.guildWatch, db.bankStock }) do
				if type(t) == "table" then
					local n = 0
					for _ in pairs(t) do n = n + 1 end
					count, bytes = count + n, bytes + Bytes(t)
				end
			end
			return count, bytes
		end },
}

--- How many shared recruiting contacts the sync has dropped as past their window (Core/Courier.lua, EXPIRY), over
--- every guild's copy, and when it last did: count, realm time or nil.
function Trim.ContactsExpired()
	local saved = GK.db and GK.db.courier
	local count, at = 0, nil
	for _, g in pairs(saved and saved.guilds or {}) do
		local st = type(g) == "table" and type(g.topics) == "table" and g.topics["gk.contacts"] or nil
		if type(st) == "table" then
			count = count + (tonumber(st.expired) or 0)
			local when = tonumber(st.expiredAt)
			if when and (not at or when > at) then at = when end
		end
	end
	return count, at
end

function Trim.Store(key)
	for _, s in ipairs(Trim.STORES) do
		if s.key == key then return s end
	end
	return nil
end

-- ---------------------------------------------------------------------------
-- Running
-- ---------------------------------------------------------------------------

local function InCombat()
	local api = GK.API
	return type(api) == "table" and type(api.InCombatLockdown) == "function" and api.InCombatLockdown() and true or false
end
Trim.InCombat = InCombat

local job          -- the running trim: { queue = { {store, list, each, i} ... }, removed = { [store] = n }, why }
local generation = 0

--- The work for every store with limits: one queue item per list.
local function Queue(now)
	local queue = {}
	for _, s in ipairs(Trim.STORES) do
		if s.plan then
			local ok, plan = pcall(s.plan, now)
			if ok and type(plan) == "table" then
				for _, part in ipairs({ plan, plan.also }) do
					if type(part) == "table" and type(part.list) == "table" and #part.list > 0 then
						queue[#queue + 1] = { store = s.key, list = part.list, each = part.each, i = 0 }
					end
				end
			elseif not ok then
				GK.Warn(L["TRIM_FAILED"], s.key, tostring(plan))
			end
		end
	end
	return queue
end

--- Does up to `budget` removals. Returns true when the job is finished.
local function Work(j, budget)
	while budget > 0 do
		local item = j.queue[1]
		if not item then return true end
		item.i = item.i + 1
		local key = item.list[item.i]
		if key == nil then
			table.remove(j.queue, 1)
		else
			local ok, n = pcall(item.each, key)
			if ok then
				n = tonumber(n) or 0
				j.removed[item.store] = (j.removed[item.store] or 0) + n
			else
				GK.Warn(L["TRIM_FAILED"], item.store, tostring(n))
			end
			budget = budget - 1
		end
	end
	return j.queue[1] == nil
end

local function Finish(j)
	local db = GK.db
	local total = 0
	for _, n in pairs(j.removed) do total = total + n end
	if db then db.trimLast = { at = GK.Now(), why = j.why, removed = j.removed, total = total } end
	if job == j then job = nil end
	if total > 0 and GK.Bus then GK.Bus.Changed() end
	if j.done then j.done(total, j.removed) end
	return total
end

local function Step(gen)
	if gen ~= generation or not job then return end
	if InCombat() then
		GK.After(Trim.COMBAT_RETRY, function() Step(gen) end)
		return
	end
	if Work(job, Trim.STEP) then
		Finish(job)
	else
		GK.After(Trim.STEP_GAP, function() Step(gen) end)
	end
end

--- Starts a trim in small steps. `why` is "login", "now" or "logout". Returns false when one is already running.
function Trim.Start(why, done)
	if job then return false end
	generation = generation + 1
	job = { queue = Queue(GK.Now()), removed = {}, why = why, done = done }
	local gen = generation
	GK.After(0, function() Step(gen) end)
	return true
end

--- Runs the whole trim now, in one go (the logout: the game is closing and nothing is drawn). Never in combat:
--- returns nil then. Returns how many entries went.
function Trim.RunNow(why)
	if InCombat() then return nil end
	if not job then job = { queue = Queue(GK.Now()), removed = {}, why = why or "now" } end
	generation = generation + 1   -- any scheduled step of a sliced job stops; this finishes it
	local j = job
	Work(j, math.huge)
	return Finish(j)
end

function Trim.Running() return job ~= nil end

--- The last trim: { at, why, removed = { [store] = n }, total }, or nil.
function Trim.Last() return GK.db and GK.db.trimLast or nil end

-- ---------------------------------------------------------------------------
-- The courier's push, the page and the hooks
-- ---------------------------------------------------------------------------

--- The settings feature a guild lead pushes: their limits, taken as ceilings (never as one's own values).
function Trim.Feature()
	local paths = {}
	for i, lim in ipairs(LIMITS) do paths[i] = lim.path end
	return {
		id = "gk.trim", addon = "GuildKeeper", title = "SYNC_F_TRIM", group = "guild", paths = paths,
		collect = function() return Trim.Recommended() end,
		apply = function(path, value) return Trim.TakePushed(path, value, "sync") end,
	}
end

local function OnLogout() Trim.RunNow("logout") end

function Trim:OnInit()
	GK.On("PLAYER_LOGOUT", OnLogout)
	if GK.Sync and GK.Sync.RegisterSettings then GK.Sync.RegisterSettings(Trim.Feature()) end
	if GK.Settings and GK.Settings.AddPage then
		GK.Settings.AddPage({ key = "data", label = "OPT_SECTION_DATA", module = "DataFrame", order = 125 })
	end
end

function Trim:OnEnable()
	-- again after an OnDisable, once: Off first so it is never registered twice
	GK.Off("PLAYER_LOGOUT", OnLogout)
	GK.On("PLAYER_LOGOUT", OnLogout)
	local gen = generation
	GK.After(Trim.LOGIN_DELAY, function()
		if gen == generation then Trim.Start("login") end
	end)
end

--- Takes back what OnEnable started: the logout trim and any trim in steps. What was trimmed stays trimmed.
function Trim:OnDisable()
	GK.Off("PLAYER_LOGOUT", OnLogout)
	generation = generation + 1
	job = nil
end
