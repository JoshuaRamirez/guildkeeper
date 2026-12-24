select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Core/SyncCatalog.lua" -- stamp
-- SyncCatalog.lua
-- Layer: infrastructure. What the courier sync (Core/Courier.lua) carries and how any addon joins it (3.2.0):
-- GuildKeeper.Sync, the one way an addon's data and settings reach guildmates. Design:
-- docs/design/2026-12-04-wow-core-p2p-courier-sync.md, sections 5 and 6.
--
-- AN ADDON'S DATA. `GuildKeeper.Sync.Register(spec)` from any addon that loads after GuildKeeper (OptionalDeps:
-- GuildKeeper), at file load or later:
--   id         "polls.history": letters, digits, dots, dashes; the addon's own prefix
--   addon      the addon's folder name, for the Sync screen
--   title      what the Sync screen calls it (a plain string, or a GuildKeeper locale key)
--   trust      "open" (any guildmate writes) or "trusted" (roster.trustRank and above)
--   snapshot   fn() -> { [key] = value }: what the addon holds now (values are data: strings, numbers, booleans, tables)
--   apply      fn(key, value or nil, meta) -> false to refuse: a guildmate's change, written into the addon
--   better     optional fn(mine, theirs) -> true when the addon's own value should win over a refused or merged one
--   private    optional: only the trusted ranks receive it, and never by the guild channel
--   owner      optional fn(key) -> the one guildmate who may write that key (a poll's author): anyone else's write
--              is refused as forged, and a relay is believed by the rank rule, as for "trusted"
--   available  optional fn() -> whether the addon's part is on now (when not, the topic is only carried)
--   horizon    optional seconds a removal is remembered (Courier.HORIZON)
--   since      optional fn(key, value) -> when the data itself last changed (seconds), where it keeps that: a record
--              the courier first sees then (an officer upgrading later) is stamped at that time, not at the scan,
--              so an old copy never beats a removal or an edit made since
-- It is synced from then on: the courier scans the snapshot (at login, every ten minutes, after any change the bus
-- hears and after Sync.Touch(id)), stamps what changed, and writes in what guildmates changed.
--
-- AN ADDON'S SETTINGS. `GuildKeeper.Sync.RegisterSettings(feature)`:
--   id, addon, title, group    as above ("deals.thresholds")
--   collect    fn() -> { [path] = value }: the feature's settings as they are here
--   apply      fn(path, value) -> false to refuse: one setting a higher rank pushed
--   gmOnly     optional fn(path, value) -> what of it any rank may push (nil for none of it), and a list of the
--              setting names left out: those only the guild master's push sets (Sync.GM_ONLY, 2026-12-09)
-- A feature is pushed down the ranks when its Push box is ticked on the pusher's Sync screen (on until unticked for the
-- guild master, 2026-12-06), and taken only where
-- its Take box is ticked and the pusher's rank is above the taker's (Core/Courier.lua, "Settings").

local _, GK = ...
local L = GK.L

local Sync = {}
GK.Sync = Sync

local topics, topicOrder = {}, {}
local features, featureOrder = {}, {}

local SETTINGS = { id = "settings", addon = "GuildKeeper", title = "SYNC_TOPIC_SETTINGS", kind = "settings",
	trust = "authority" }
topics.settings = SETTINGS

local function Refuse(why) return false, why end

--- Adds an addon's dataset. Returns true, or false and why.
function Sync.Register(spec)
	if type(spec) ~= "table" or not GK.Courier.ValidId(spec.id) or spec.id == "settings" then return Refuse("id") end
	if type(spec.snapshot) ~= "function" or type(spec.apply) ~= "function" then return Refuse("functions") end
	if spec.trust ~= "open" and spec.trust ~= "trusted" then return Refuse("trust") end
	if spec.owner ~= nil and type(spec.owner) ~= "function" then return Refuse("functions") end
	if topics[spec.id] then return Refuse("taken") end
	spec.kind = "data"
	spec.addon = tostring(spec.addon or "?")
	topics[spec.id] = spec
	topicOrder[#topicOrder + 1] = spec.id
	if GK.Bus then GK.Bus.Publish("sync", "topic", spec.id) end
	return true
end

--- Adds an addon's settings feature. Returns true, or false and why.
function Sync.RegisterSettings(f)
	if type(f) ~= "table" or not GK.Courier.ValidId(f.id) or f.id:find("@", 1, true) then return Refuse("id") end
	if type(f.collect) ~= "function" or type(f.apply) ~= "function" then return Refuse("functions") end
	if features[f.id] then return Refuse("taken") end
	f.addon = tostring(f.addon or "?")
	features[f.id] = f
	featureOrder[#featureOrder + 1] = f.id
	if GK.Bus then GK.Bus.Publish("sync", "feature", f.id) end
	return true
end

--- The registry as the courier reads it.
Sync.catalog = {
	Topic = function(id) return topics[id] end,
	Topics = function()
		local out = { SETTINGS }
		for _, id in ipairs(topicOrder) do out[#out + 1] = topics[id] end
		return out
	end,
	Feature = function(id) return features[id] end,
	Features = function()
		local out = {}
		for i, id in ipairs(featureOrder) do out[i] = features[id] end
		return out
	end,
}

--- What a catalog title says: a GuildKeeper locale key's words, or the text itself.
function Sync.Title(spec)
	local t = spec and spec.title or "?"
	return rawget(L, t) or t
end

-- ---------------------------------------------------------------------------
-- GuildKeeper's own settings: features over Config paths (each setting is checked by Config.Set's rules)
-- ---------------------------------------------------------------------------

--- The settings only the guild master's push sets (the guild lead, 9 Dec 2026 23:19: "only the guild master pushes
--- the trusted-rank setting"). roster.trustRank says which ranks lower ranks believe with trusted data (join dates,
--- the watch list, kick marks); every rank may push, so an officer's push could widen it. Another rank's push leaves
--- these out, and a GuildKeeper drops them from any push but the guild master's (Core/Courier.lua).
Sync.GM_ONLY = { ["roster.trustRank"] = true }

--- A Config feature's guard: a setting in Sync.GM_ONLY is left out whole.
local function ConfigGmOnly(path, value)
	if Sync.GM_ONLY[path] then return nil, { path } end
	return value
end

--- A setup push (a role's whole setup, Core/Share.lua) without the settings only the guild master sets: the roster
--- setup carries the whole roster settings table (Roster/RosterSetup.lua), roster.trustRank in it. Returns a copy
--- (the value itself when nothing is left out) and the names left out, or nil.
function Sync.SetupWithoutGmOnly(_, value)
	if type(value) ~= "table" or type(value.roster) ~= "table" then return value end
	local gone
	for key in pairs(value.roster) do
		if Sync.GM_ONLY["roster." .. tostring(key)] then
			gone = gone or {}
			gone[#gone + 1] = "roster." .. tostring(key)
		end
	end
	if not gone then return value end
	local out = {}
	for k, v in pairs(value) do out[k] = v end
	out.roster = {}
	for k, v in pairs(value.roster) do
		if not Sync.GM_ONLY["roster." .. tostring(k)] then out.roster[k] = v end
	end
	table.sort(gone)
	return out, gone
end

-- ---------------------------------------------------------------------------
-- The level bands are each player's own (2026-12-09)
-- ---------------------------------------------------------------------------
-- The guild lead, 9 Dec 2026 23:20: "level bands shouldn't push but a standard default should exist. everything
-- should be plug and play." No push sends them and none applies them: the "Use level bands" box, the band list and
-- the pattern Make bands remembers. A GuildKeeper before 0.10.3 still sends them (in the Searching push and in the
-- recruiter setup); they are ignored here, taken all the same so the push is not tried again, and the sync log says
-- so ("bands-local"). A fresh install has the standard bands instead (Scheduler/Groups.lua, Groups.SettleBands).
-- A setup string pasted by hand still carries them: that is one helper being handed one person's setup.

--- The scan keys that never travel by push.
Sync.LOCAL_SCAN = { "bandMode", "manualBands", "bandPattern" }
local LOCAL_PATH = {}
for _, k in ipairs(Sync.LOCAL_SCAN) do LOCAL_PATH["scan." .. k] = true end

--- The sync log's line for level bands a push carried and this GuildKeeper ignored.
local function LogLocalOnly(from)
	local log = GK.SyncLog and GK.SyncLog.live
	if log and log.on then
		log.Add("dropped", from, GK.Courier and GK.Courier.KINDS and GK.Courier.KINDS.DELTA, "settings", "bands-local")
	end
end

--- A setup's `scan` without the level bands; true as well when it carried any.
local function WithoutBands(scan)
	if type(scan) ~= "table" then return scan, false end
	local out, had = {}, false
	for k, v in pairs(scan) do
		if LOCAL_PATH["scan." .. tostring(k)] then had = true else out[k] = v end
	end
	return out, had
end

--- A settings feature over a list of Config paths.
function Sync.ConfigFeature(id, title, group, paths, available)
	local gmOnly = false
	for _, path in ipairs(paths) do if Sync.GM_ONLY[path] then gmOnly = true end end
	return {
		-- the Sync screen's "set by the guild master" (UI/SyncFrame.lua): this feature holds one of those settings
		gmOnly = gmOnly and ConfigGmOnly or nil, gmOnlyNote = gmOnly or nil,
		id = id, addon = "GuildKeeper", title = title, group = group, paths = paths, available = available,
		collect = function()
			local out = {}
			for _, path in ipairs(paths) do
				local v = GK.Config.Get(path)
				if v ~= nil then out[path] = type(v) == "table" and GK.Lib.Store.Copy(v) or v end
			end
			return out
		end,
		apply = function(path, value, from)
			-- an older pusher's level bands: ignored, and taken so it is not tried again
			if LOCAL_PATH[path] then
				LogLocalOnly(from)
				return true
			end
			for _, p in ipairs(paths) do
				if p == path then return (GK.Config.Set(path, value)) end
			end
			return false
		end,
		-- F7: a withdrawn push taken before own values were kept puts the setting back to its shipped default
		restore = function(path)
			for _, p in ipairs(paths) do
				if p == path then return (GK.Config.Reset(path)) end
			end
			return false
		end,
	}
end

local function Prefixed(prefix, list)
	local out = {}
	for i, key in ipairs(list) do out[i] = prefix .. key end
	return out
end

Sync.CORE_FEATURES = {
	{ "gk.recruiting", "SYNC_F_RECRUITING", "recruiting", Prefixed("pipeline.", { "whisperEnabled", "inviteEnabled",
		"inviteOnReply", "yesInviteNext", "inviteWaitJoin", "inviteWaitSeconds", "templateRotation", "infoMessage",
		"flyerMessage" }) },
	-- no "bandMode": the level bands are each player's own (Sync.LOCAL_SCAN)
	{ "gk.scan", "SYNC_F_SCAN", "recruiting", Prefixed("scan.", { "minLevel", "maxLevel", "unguildedOnly",
		"order", "splitFullLevels", "resultCap", "mergeHeadroom" }) },
	{ "gk.recontact", "SYNC_F_RECONTACT", "recruiting", Prefixed("ledger.", { "recontactDays", "recontactEnabled",
		"presenceAware" }) },
	{ "gk.scheduler", "SYNC_F_SCHEDULER", "recruiting", Prefixed("scheduler.", { "freshYieldWindow", "conversionPriorA",
		"conversionPriorB", "yieldRecovery", "timeBucketsEnabled", "shrinkageStrength" }) },
	{ "gk.chatwatch", "SYNC_F_CHATWATCH", "recruiting", { "chatWatchEnabled" } },
	{ "gk.welcoming", "SYNC_F_WELCOMING", "welcoming", Prefixed("pipeline.", { "welcomeEnabled", "welcomeAuto",
		"welcomeDelay", "welcomeWhisper", "welcomeGuild", "welcomeGuildRandom", "welcomeGuildWait", "welcomeGuildSkip",
		"welcomeGuildGroup", "welcomeGuildLine", "welcomeGuildWaitMin", "welcomeGuildWaitMax", "welcomeGuildGreetings",
		"welcomeGuildGreetedFor", "welcomeFollowup", "welcomeOfficerRank" }) },
	{ "gk.roster", "SYNC_F_ROSTER", "roster", Prefixed("roster.", { "pressGapSeconds", "trustRank", "keepTag",
		"scanOfficerNotes" }) },
	{ "gk.kick", "SYNC_F_KICK", "roster", Prefixed("roster.", { "kickEnabled", "kickAfterDays", "kickGraceDays",
		"kickMaxLevel" }) },
	{ "gk.promote", "SYNC_F_PROMOTE", "roster", Prefixed("roster.", { "promoteEnabled", "promoteAfterDays",
		"promoteActiveWithinDays" }) },
	{ "gk.demote", "SYNC_F_DEMOTE", "roster", Prefixed("roster.", { "demoteEnabled", "demoteAfterDays" }) },
	{ "gk.motd", "SYNC_F_MOTD", "guild", Prefixed("motd.", { "enabled", "order", "lines", "discord" }) },
}

--- What a setup string carries that a PUSH never does: the roster roles' lists of names (his kick list, from his
--- kick marks, and who to promote and demote) and the kick exceptions. A push goes to every rank and its record to
--- every guildmate who carries the settings, while those are officers' and private (design 4.4): the marks sync as
--- gk.marks, the exceptions by their own sync. A setup string handed to one helper still carries them.
Sync.SETUP_PRIVATE = { "lists", "exceptions", "exceptionsUntil" }

local function Settings(data)
	if type(data) ~= "table" then return data end
	local out = {}
	for k, v in pairs(data) do out[k] = v end
	for _, k in ipairs(Sync.SETUP_PRIVATE) do out[k] = nil end
	-- the level bands never go by push (Sync.LOCAL_SCAN); `had` says an older pusher's carried some
	local had
	out.scan, had = WithoutBands(out.scan)
	return out, had
end

--- The name a role's setup is pushed under: "setup" (the recruiter's and the welcomer's), or a name a GuildKeeper of
--- Core 0.2.0 does not apply for the roster, kicker and promoter setups (2026-12-05 review). 0.2.0 takes those three
--- through Helper.SetLists, which switches helper mode on whatever they carry, so an officer with Take ticked could
--- no longer take a helper's results and a pasted setup would no longer be refused there; and it takes the combined
--- Roster one WITHOUT merging, so a push with no lists would clear that member's lists and kick exceptions. Under
--- these names they are ignored there instead: members on 0.2.0 get none of these pushes until they update. Both
--- names are taken here, the old one from an officer still on 0.2.0 (its lists dropped all the same).
Sync.SETUP_LEAF = { roster = "rosterSetup", kicker = "kickerSetup", promoter = "promoterSetup" }

--- The setup roles (Core/Share.lua: the recruiter's message pools, the welcomer's, the roster's rules) as
--- whole-setup features, applied by the same code a pasted setup string is, without the private lists.
local function RoleFeature(role)
	local leaf = Sync.SETUP_LEAF[role.key] or "setup"
	--- Whether the guild master's roster rules are coming in: an officer who recruits has contacts of his own, and those
	--- say nothing about whose roster rules hold. Until 0.18.0 they kept every push of the rules out (Share.MayTakeSetup),
	--- so an officer with one contact never had the guild master's rules. His own come back when the push is withdrawn.
	--- (`from` nil: the courier puts this GuildKeeper's own setup back.)
	local function GuildMastersRules(from)
		if not Sync.SETUP_LEAF[role.key] then return false end
		if from == nil then return true end
		local m = GK.Net.Member(from)
		return m ~= nil and m ~= false and tonumber(m.rankIndex) == 0
	end
	return {
		-- what stands between the rules taken and their use here, for the pusher's Sync page (Courier: ScanAcks)
		state = Sync.SETUP_LEAF[role.key] and function() return GK.RankOrder and GK.RankOrder.State() end or nil,
		byName = Sync.SETUP_LEAF[role.key] ~= nil or nil,   -- needs 0.18.0 on the taker's side
		-- not between a change of the guild's ranks and the look at it, nor before the ranks are known (Courier: Ready)
		ready = Sync.SETUP_LEAF[role.key] and function() return GK.RankOrder == nil or GK.RankOrder.Settled() end or nil,
		id = "gk.setup." .. role.key, addon = "GuildKeeper", title = role.title, group = "setup",
		-- a pin on either name holds against a push under either (a pin made on 0.2.0 is saved under "setup")
		samePin = leaf ~= "setup" and { setup = true, [leaf] = true } or nil,
		-- the roster, kicker and promoter setups carry the roster settings, roster.trustRank among them
		gmOnly = Sync.SetupWithoutGmOnly, gmOnlyNote = Sync.SETUP_LEAF[role.key] ~= nil or nil,
		collect = function() return { [leaf] = (Settings(role.collect(GK.db))) } end,
		apply = function(path, value, from)
			if (path ~= "setup" and path ~= leaf) or type(value) ~= "table" then return false end
			-- F6 (the sync wiring diagram, 9 Dec 2026): a pushed setup passes the same history check as a pasted
			-- one (Share.MayTakeSetup), so a push cannot replace the settings of a GuildKeeper with years of its own
			-- contacts. A refusal is an answer: the push stays taken and is not tried again; the Sync log says why.
			local may = GuildMastersRules(from) or GK.Share.MayTakeSetup(GK.db)
			if not may then
				local log = GK.SyncLog and GK.SyncLog.live
				if log and log.on then log.Add("refused", nil, "E", "settings", "setup-history", "gk.setup." .. role.key) end
				return false, "history"
			end
			-- a raise goes on to the courier, which then does not mark the push taken (tried again next time).
			-- The lists are dropped here too: a 3.2.0 pusher's record still carries them; and the level bands, which
			-- a pusher before 0.10.3 still sends.
			local settings, hadBands = Settings(value)
			if hadBands then LogLocalOnly(from) end
			local put = from == nil and role.restore or role.apply
			put(GK.db, settings)
			GK.Bus.Changed()
			return true
		end,
	}
end

Sync.RoleFeature = RoleFeature   -- the suite builds one over a probe role (Tests/wiring-faults.lua, F6)

-- ---------------------------------------------------------------------------
-- GuildKeeper's own datasets
-- ---------------------------------------------------------------------------

local function Bucket() return GK.Ledger and GK.Ledger.Bucket and GK.Ledger.Bucket(GK.Ledger.GuildKey()) end

local function WatchStore()
	local db = GK.db
	if not db then return nil end
	db.watchList = type(db.watchList) == "table" and db.watchList or {}
	db.watchList.entries = type(db.watchList.entries) == "table" and db.watchList.entries or {}
	return db.watchList.entries
end

--- The watch list: names, character ids, date, where and whether removed. Never the reason, the evidence or the
--- Discord names (as a setup string carries it, Share.WatchSection).
Sync.WATCH = {
	id = "gk.watch", addon = "GuildKeeper", title = "SYNC_T_WATCH", trust = "trusted",
	snapshot = function()
		local out = {}
		for id, e in pairs(WatchStore() or {}) do
			if type(e) == "table" and type(id) == "string" then
				out[id] = { names = e.names, guids = e.guids, date = e.date, where = e.where, removed = e.removed and true or nil }
			end
		end
		return out
	end,
	-- the list's own rule (Data/WatchList.lua): the newer updatedAt wins. Kept out of the value, since a guildmate's
	-- copy gets its own updatedAt when written in
	since = function(id)
		local e = (WatchStore() or {})[id]
		return type(e) == "table" and tonumber(e.updatedAt) or nil
	end,
	-- what an entry is, for the sync log when an edit of it loses to a later one (Courier: NoteLoss)
	describe = function(id, v)
		local names = type(v) == "table" and type(v.names) == "table" and table.concat(v.names, ", ") or ""
		return names ~= "" and names or id
	end,
	apply = function(id, v)
		local store = WatchStore()
		if not store then return false end
		if v == nil then
			-- a removal is done, not only accepted: else the next scan would stamp the row back for everyone
			if store[id] ~= nil then
				store[id] = nil
				if GK.WatchList then GK.WatchList.Reindex() end
				GK.Bus.Changed()
			end
			return true
		end
		if type(v) ~= "table" then return false end
		local e = store[id]
		local fresh = type(e) ~= "table"
		if fresh then
			e = { id = id, addedBy = "sync", reason = "", evidence = L["SYNC_WATCH_EVIDENCE"] }
			store[id] = e
		end
		e.names, e.guids, e.date, e.where = v.names, v.guids, v.date, v.where
		e.removed = v.removed and true or nil
		e.updatedAt = GK.Now()
		if GK.WatchList then GK.WatchList.ListChanged() end
		if fresh and not e.removed then GK.Bus.Publish("listing", e) end
		GK.Bus.Changed()
		return true
	end,
}

--- The census's join dates: the better date wins (Census.Better: the better grade, or between two floors the
--- earlier), never the newer write. Written by officers only: a join date decides promotions (Policy's inGuildFor),
--- so a member must not be able to write one. Every rank TAKES them (9 Dec 2026, his words: "share join dates with
--- Knights so their Promoter matches mine"): a Knight who installed recently holds "in the guild since today" floors
--- for everyone, and before Census.Better the guild master's older floors of the same grade never replaced them, so
--- his promote rule held every member as "join date not known yet".
--- `guildKey` (optional) is a fn() -> the census's guild key; absent, the current guild's. The tests build one topic
--- per simulated player over its own census.
function Sync.CensusTopic(guildKey)
	local function Key() return guildKey and guildKey() or nil end
	return {
		id = "gk.census", addon = "GuildKeeper", title = "SYNC_T_CENSUS", trust = "trusted",
		available = function()
			return GK.Census ~= nil and (guildKey and GK.Ledger.Bucket(Key()) or Bucket()) ~= nil
		end,
		snapshot = function()
			local out = {}
			for name, r in pairs(GK.Census.Members(Key()) or {}) do
				if type(r) == "table" and r.joinedAt and r.tenureFrom then out[name] = { j = r.joinedAt, g = r.tenureFrom } end
			end
			return out
		end,
		apply = function(name, v)
			-- a removal is refused: a join date is an observation the census keeps (it never removes rows itself)
			if type(v) ~= "table" or type(v.j) ~= "number" then return false end
			GK.Census.NoteJoin(name, v.j, v.g, Key())
			return true
		end,
		better = function(mine, theirs)
			return type(theirs) ~= "table" or GK.Census.Better(mine.g, mine.j, theirs.g, theirs.j)
		end,
	}
end

Sync.CENSUS = Sync.CensusTopic()

--- F3: the guild master's member numbers (Census.GuildNumber), one record per member, { n = number }. Written by the
--- guild master only: his copy's snapshot is his own numbers, and a record is taken only from rank 0. Every other copy's
--- snapshot is the numbers it took, so it passes them on unchanged and never writes one of its own.
--- `guildKey` as CensusTopic's; `myRank` (optional) fn() -> this character's rank index (the tests' players).
function Sync.NumbersTopic(guildKey, myRank)
	local function Key() return guildKey and guildKey() or nil end
	local function AmGuildMaster()
		if myRank then return myRank() == 0 end
		local me = GK.Net.Member(GK.Share.Me())
		return me ~= nil and tonumber(me.rankIndex) == 0
	end
	return {
		id = "gk.numbers", addon = "GuildKeeper", title = "SYNC_T_NUMBERS", trust = "trusted",
		available = function()
			return GK.Census ~= nil and (guildKey and GK.Ledger.Bucket(Key()) or Bucket()) ~= nil
		end,
		snapshot = function()
			local out = {}
			local gm = AmGuildMaster()
			if gm then GK.Census.NumberJoins(Key()) end
			for name, r in pairs(GK.Census.Members(Key()) or {}) do
				if type(r) == "table" then
					local n = gm and r.joinNumber or r.guildNumber
					if type(n) == "number" then out[name] = { n = n } end
				end
			end
			return out
		end,
		apply = function(name, v, meta)
			-- only the guild master's (rank 0 when written); a removal is refused, as the census's
			if type(v) ~= "table" or type(meta) ~= "table" or tonumber(meta.rank) ~= 0 then return false end
			return GK.Census.NoteGuildNumber(name, tonumber(v.n), Key())
		end,
	}
end

Sync.NUMBERS = Sync.NumbersTopic()

--- The kick list's marks: officers only, and private (a mark's reason is the guild lead's).
Sync.MARKS = {
	id = "gk.marks", addon = "GuildKeeper", title = "SYNC_T_MARKS", trust = "trusted", private = true,
	available = function() return GK.Demote ~= nil and GK.Demote.Marks ~= nil and GK.IsActive("roster") end,
	snapshot = function()
		local out = {}
		for key, m in pairs(GK.Demote.Marks() or {}) do
			if type(m) == "table" then out[key] = { name = m.name, by = m.by, at = m.at, reason = m.reason } end
		end
		return out
	end,
	since = function(_, v) return type(v) == "table" and tonumber(v.at) or nil end,
	-- what a mark is, for the sync log when an edit of it loses to a later one (Courier: NoteLoss)
	describe = function(key, v)
		if type(v) ~= "table" then return key end
		local reason = type(v.reason) == "string" and v.reason ~= "" and (": " .. v.reason) or ""
		return tostring(v.name or key) .. reason
	end,
	apply = function(key, v)
		local marks = GK.Demote.Marks()
		if not marks then return false end
		marks[key] = type(v) == "table" and { name = v.name, by = v.by, at = v.at, reason = v.reason } or nil
		if GK.Roster and GK.Roster.InvalidateReadyCounts then GK.Roster.InvalidateReadyCounts() end
		GK.Bus.Changed()
		return true
	end,
}

-- ---------------------------------------------------------------------------
-- The live courier
-- ---------------------------------------------------------------------------

local Live = GK.NewModule("CourierSync")
Sync.LOGIN_DELAY = 10
Sync.HELLO_EVERY = 10 * 60
Sync.SCAN_GAP = 15             -- seconds between scans the bus asks for
Sync.ANSWERERS = 3             -- guildmates who answer a newcomer's hello about one topic

local live, generation, attempts = nil, 0, 0
local liveGuild = nil          -- the guild the running courier's records belong to
local wanted = false           -- started and not stopped since: a change of guild starts it again
local scanQueued, lastScan = false, -math.huge
local onChanged, runner

-- ---------------------------------------------------------------------------
-- 3.2.1: the courier's work in slices, and never in combat or PvP
-- ---------------------------------------------------------------------------
-- The guild lead, 2026-12-08, while in PvP: "Core/Share.lua:187: script ran too long", from the scan (Courier.Scan,
-- ValueHash) of his 30,747 shared contacts in one frame. Now every scan, round and follow-up of the courier is a job of
-- the runner: a coroutine resumed once a frame, which gives way (Courier o.breathe) after Sync.SLICE_MS or
-- Sync.SLICE_UNITS records, whichever comes first. And none of it runs while Sync.Busy (in combat, in a battleground
-- or an arena): the jobs, the guildmates' courier messages (held, then taken in order) and the transport's background
-- traffic (Net.Hold) wait, and go on after PLAYER_REGEN_ENABLED or on leaving the instance (his 6 Dec words, "the
-- roster bar doesn't need to change during combat", in the same spirit).
Sync.SLICE_MS = 5           -- milliseconds of work per frame, at most (about; one record or bucket may finish it)
Sync.SLICE_UNITS = 250      -- records per frame, at most (the same bound where the client has no clock to read)
Sync.BUSY_RETRY = 3         -- seconds between looks while busy (the events below wake it at once)
Sync.HELD_MAX = 400         -- guildmates' courier messages held while busy; past this they are left (hellos catch up)

--- Whether the courier's background work waits: in combat, or inside a battleground or an arena.
function Sync.Busy()
	local api = GK.API
	if type(api) ~= "table" then return false end
	if type(api.InCombatLockdown) == "function" and api.InCombatLockdown() then return true end
	if type(api.IsInInstance) == "function" then
		local inside, kind = api.IsInInstance()
		if inside and (kind == "pvp" or kind == "arena") then return true end
	end
	return false
end

--- A runner of jobs in slices. `opts`:
---   after(delay, fn)  a timer (GK.After)              busy() -> true while jobs wait (Sync.Busy)
---   ms() -> clock     milliseconds (GK.ClockMs; 0 where there is none: only `units` bounds a slice)
---   sliceMs, units    a slice's budget                retry   seconds between looks while busy
---   onError(err)      a job that raised (the client's error handler, live)
--- Returns the runner: Add(fn, key) queues a job (a key already queued is not queued twice), Breathe(units) is the
--- jobs' way of giving way (a no-op outside a job), Wake() looks again at once, and counters for the suite and /gk diag.
function Sync.NewRunner(opts)
	local r = { jobs = {}, queued = {}, slices = 0, maxUnits = 0, maxMs = 0, waits = 0, done = 0, failed = 0 }
	local co, spent, started, token, scheduled = nil, 0, 0, 0, false
	local Step

	local function Schedule(delay)
		if scheduled then return end
		scheduled = true
		token = token + 1
		local mine = token
		opts.after(delay, function()
			if mine ~= token then return end
			scheduled = false
			Step()
		end)
	end

	function Step()
		if opts.busy() then
			r.waits = r.waits + 1
			Schedule(opts.retry)
			return
		end
		if not co then
			local job = table.remove(r.jobs, 1)
			if not job then return end
			if job.key then r.queued[job.key] = nil end
			co = coroutine.create(job.fn)
		end
		spent, started = 0, opts.ms()
		local ok, err = coroutine.resume(co)
		local took = opts.ms() - started
		r.slices = r.slices + 1
		if spent > r.maxUnits then r.maxUnits = spent end
		if took > r.maxMs then r.maxMs = took end
		if not ok then
			co = nil
			r.failed = r.failed + 1
			if opts.onError then opts.onError(err) end
		elseif coroutine.status(co) == "dead" then
			co = nil
			r.done = r.done + 1
		end
		if co or #r.jobs > 0 then Schedule(0) end
	end

	--- Gives way when this slice's budget is spent. Only inside a job's own coroutine: anywhere else (an event, a
	--- message, a test calling the courier directly) it does nothing.
	function r.Breathe(units)
		if not co or coroutine.running() ~= co then return end
		spent = spent + (units or 1)
		if spent >= opts.units or opts.ms() - started >= opts.sliceMs then coroutine.yield() end
	end

	function r.Add(fn, key)
		if key and r.queued[key] then return false end
		if key then r.queued[key] = true end
		r.jobs[#r.jobs + 1] = { fn = fn, key = key }
		Schedule(0)
		return true
	end

	--- Looks again now (combat ended, an instance left) instead of at the next retry.
	function r.Wake()
		if not (co or #r.jobs > 0) then return end
		scheduled = false
		token = token + 1
		Schedule(0)
	end

	--- Whether a job is part-way through or waiting.
	function r.Pending() return co ~= nil or #r.jobs > 0 end

	return r
end

local function ReportError(err)
	local handler = rawget(_G, "geterrorhandler")
	if type(handler) == "function" then handler()(err) else GK.Warn("%s", tostring(err)) end
end

local function Runner()
	runner = runner or Sync.NewRunner({
		after = GK.After, busy = Sync.Busy, ms = GK.ClockMs or function() return 0 end,
		sliceMs = Sync.SLICE_MS, units = Sync.SLICE_UNITS, retry = Sync.BUSY_RETRY, onError = ReportError,
	})
	return runner
end
Sync.Runner = Runner

--- Wraps a courier subscription: while busy the message is held (up to Sync.HELD_MAX) and taken by a job after.
local held = {}
--- The sync log's entry for a message held (or, past HELD_MAX, left) while busy.
local function LogHeld(reason, payload, sender)
	local log = GK.SyncLog and GK.SyncLog.live
	if not (log and log.on) then return end
	local cur = log.cur
	cur.dropped = true   -- logged here; not "received" as well
	log.Add(reason == "held-full" and "dropped" or "held", sender, cur.letter,
		type(payload) == "table" and payload.tp or nil, reason, nil, nil, cur.ver)
end

--- `owner` names who the held messages are for (nil for the courier): stopping the courier leaves the others'.
local function Holding(fn, owner)
	return function(...)
		if not Sync.Busy() then return fn(...) end
		if #held >= Sync.HELD_MAX then
			LogHeld("held-full", ...)
			return true
		end
		LogHeld("busy-in", ...)
		local log = GK.SyncLog and GK.SyncLog.live
		-- the message's context, put back when it is taken: its drops then name it, not the last one heard
		held[#held + 1] = { fn = fn, n = select("#", ...), args = { ... }, ctx = log and log.on and log.Context() or nil,
			owner = owner }
		Runner().Add(function()
			while #held > 0 do
				local m = table.remove(held, 1)
				local syncLog = GK.SyncLog and GK.SyncLog.live
				if syncLog then syncLog.Restore(m.ctx) end
				m.fn(unpack(m.args, 1, m.n))
				Runner().Breathe(1)
			end
		end, "held")
		return true
	end
end
Sync.Holding = Holding

--- The live courier, or nil when it is not running.
function Sync.Live() return live end

--- The courier's saved table: GuildKeeperDB.courier = { prefs = {...}, guilds = { [guildKey] = {...} } }.
function Sync.Saved()
	local db = GK.db
	if not db then return nil end
	db.courier = type(db.courier) == "table" and db.courier or {}
	db.courier.prefs = type(db.courier.prefs) == "table" and db.courier.prefs or {}
	db.courier.guilds = type(db.courier.guilds) == "table" and db.courier.guilds or {}
	return db.courier
end

-- The saved file is one Lua chunk, and a chunk holds at most 262,143 different values ("constant table overflow"):
-- a file past that is written and never loads again, and every record in it is lost. The replicas alone were 75,000
-- of a guild lead's 209,000 (22 Dec 2026), so a large topic is saved as strings of Sync.PACK_SIZE records each.
Sync.PACK_FROM = 500   -- a topic with fewer records is saved as it is
Sync.PACK_SIZE = 50

local function PackTopic(st)
	if type(st) ~= "table" or type(st.rep) ~= "table" then return st end
	local keys = {}
	for key in pairs(st.rep) do keys[#keys + 1] = key end
	if #keys < Sync.PACK_FROM then return st end
	table.sort(keys)
	local packed = {}
	for from = 1, #keys, Sync.PACK_SIZE do
		local part = {}
		for i = from, math.min(from + Sync.PACK_SIZE - 1, #keys) do part[keys[i]] = st.rep[keys[i]] end
		local text = GK.Share.Encode(part)
		if not text then return st end
		packed[#packed + 1] = text
	end
	local copy = {}
	for k, v in pairs(st) do copy[k] = v end
	copy.rep, copy.packed = {}, packed   -- an older GuildKeeper finds an empty replica and asks the guild for it
	return copy
end

--- The courier's table as it is saved: a copy with the large topics packed. The running courier keeps its own.
function Sync.PackSaved(saved)
	if type(saved) ~= "table" or type(saved.guilds) ~= "table" then return saved end
	local copy = {}
	for k, v in pairs(saved) do copy[k] = v end
	copy.guilds = {}
	for guild, state in pairs(saved.guilds) do
		local g = state
		if type(state) == "table" and type(state.topics) == "table" then
			g = {}
			for k, v in pairs(state) do g[k] = v end
			g.topics = {}
			for id, st in pairs(state.topics) do g.topics[id] = PackTopic(st) end
		end
		copy.guilds[guild] = g
	end
	return copy
end

--- Unpacks a saved courier table where it stands. A string that cannot be read is left out: guildmates send its
--- records again. A record that is there already is kept.
function Sync.UnpackSaved(saved)
	for _, state in pairs(type(saved) == "table" and type(saved.guilds) == "table" and saved.guilds or {}) do
		for _, st in pairs(type(state) == "table" and type(state.topics) == "table" and state.topics or {}) do
			if type(st) == "table" and type(st.packed) == "table" then
				st.rep = type(st.rep) == "table" and st.rep or {}
				for _, text in ipairs(st.packed) do
					for key, rec in pairs(GK.Share.Decode(text) or {}) do
						if st.rep[key] == nil then st.rep[key] = rec end
					end
				end
				st.packed = nil
			end
		end
	end
	return saved
end

--- The Sync screen's boxes, kept whether or not the courier runs.
function Sync.Prefs()
	local saved = Sync.Saved()
	local p = saved and saved.prefs or {}
	p.data, p.push, p.take, p.pins = p.data or {}, p.push or {}, p.take or {}, p.pins or {}
	if p.carry == nil then p.carry = true end
	return p
end

local function Clock() return GK.API.GetTime() or 0 end

local topicQueued = {}
local takenQueued, takenLast = {}, {}

--- The scan after guildmates' records were written in (0.15.2): at most one per topic each Sync.SCAN_GAP seconds.
--- It only adopts what was written in, so nothing waits on it; at one a second, a member whose recruiters add
--- contacts all evening scanned the whole topic about every second they did. A prompt scan already queued
--- (Sync.Touch) covers it.
local function ScanTaken(id)
	if not live or topicQueued[id] or takenQueued[id] then return end
	takenQueued[id] = true
	local wait = math.max(1, Sync.SCAN_GAP - (Clock() - (takenLast[id] or -math.huge)))
	GK.After(wait, function()
		takenQueued[id] = nil
		takenLast[id] = Clock()
		if live then Runner().Add(function() if live then live.Scan(id) end end, "scan:" .. id) end
	end)
end

local function ScanSoon(id)
	if not live then return end
	if id then
		if topicQueued[id] then return end
		topicQueued[id] = true
		GK.After(1, function()
			topicQueued[id] = nil
			if live then Runner().Add(function() if live then live.Scan(id) end end, "scan:" .. id) end
		end)
		return
	end
	if scanQueued then return end
	scanQueued = true
	local wait = math.max(1, Sync.SCAN_GAP - (Clock() - lastScan))
	GK.After(wait, function()
		scanQueued = false
		if not live then return end
		lastScan = Clock()
		Runner().Add(function() if live then live.Scan() end end, "scan")
	end)
end

--- Asks for a scan of one topic soon (an addon calls this after a change, so it goes out at once).
function Sync.Touch(id) ScanSoon(id) end

local function Round(gen)
	if gen ~= generation or not live then return end
	-- a job of the runner (3.2.1): in slices, and not while busy
	Runner().Add(function()
		if gen ~= generation or not live then return end
		live.Collect()
		live.Scan()
		if gen ~= generation or not live then return end
		-- the guild master's first round on this version: his settings now go out without a ticked box, and he is told
		if live.DefaultPushNotice() then GK.Print(L["SYNC_GM_PUSH_DEFAULT"]) end
		live.ResolveSettings()
		live.Hello("GUILD")
	end, "round")
end

local function Periodic(gen)
	GK.After(Sync.HELLO_EVERY, function()
		if gen ~= generation or not live then return end
		Round(gen)
		Periodic(gen)
	end)
end

--- Starts the courier: when the client has addon messages and the guild is known (tried again for a few minutes).
function Sync.Start()
	if live or not GK.Net.Live() then return false end
	wanted = true
	local guildKey = GK.Ledger and GK.Ledger.GuildKey and GK.Ledger.GuildKey()
	if not guildKey then
		attempts = attempts + 1
		if attempts <= 20 then GK.After(15, function() if wanted then Sync.Start() end end) end
		return false
	end
	local saved = Sync.Saved()
	if not saved then return false end
	saved.guilds[guildKey] = type(saved.guilds[guildKey]) == "table" and saved.guilds[guildKey] or {}
	local state = saved.guilds[guildKey]
	state.prefs = Sync.Prefs()
	generation = generation + 1
	local gen = generation
	local net = GK.Net.Live()
	local kinds = {}
	live = GK.Courier.New({
		ep = {
			clock = Clock, stats = net.stats, Drop = net.Drop, log = net.log,
			Send = function(...) return GK.Net.Send(...) end,
			Pending = function(target, prio, kind) return net.Pending and net.Pending(target, prio, kind) or 0 end,
			online = function(name) return GK.Net.Online(name) end,
			Subscribe = function(kind, fn)
				kinds[#kinds + 1] = kind
				return GK.Net.Subscribe(kind, fn)
			end,
		},
		-- board A's combat gate: what another player sends waits while busy (Core/SyncBoards.lua)
		hold = function(fn) return Holding(fn) end,
		-- nil from the moment the character is in another guild, or in none: nothing of this guild is then sent,
		-- compared or taken in, until CheckGuild starts the other guild's
		me = GK.Share.Me(), guildKey = function() return GK.Ledger.GuildKey() == guildKey and guildKey or nil end,
		member = GK.Net.Member, now = GK.Now, state = state, catalog = Sync.catalog, version = GK.version,
		trustRank = function() return tonumber(GK.Config.Get("roster.trustRank")) or 1 end,
		note = GK.Diagnostics and GK.Diagnostics.Note,
		taken = function(id) ScanTaken(id) end,
		-- a follow-up hello is a job too: never sent in combat or PvP, and its digest built in slices
		after = function(delay, fn) GK.After(delay, function() Runner().Add(fn) end) end,
		breathe = function(units) Runner().Breathe(units) end,
	})
	live.kinds = kinds
	liveGuild = guildKey
	-- a change here (a roster update among them): scan soon, and judge the pushes again at once, so a pusher's
	-- demotion stops their push the moment the roster shows it (a no-op when the winners are the same)
	onChanged = function()
		ScanSoon()
		if live then live.ResolveSettings() end
	end
	GK.Bus.Subscribe("changed", onChanged)
	GK.After(Sync.LOGIN_DELAY, function() Round(gen) end)
	Periodic(gen)
	return true
end

function Sync.Stop()
	generation = generation + 1
	wanted = false
	-- messages for the courier that is stopping; those held for the kick exception and removal syncs stay (F4)
	local keep = {}
	for _, m in ipairs(held) do if m.owner then keep[#keep + 1] = m end end
	held = keep
	if onChanged then GK.Bus.Unsubscribe("changed", onChanged) end
	onChanged = nil
	if live then
		live.Stop()
		for _, kind in ipairs(live.kinds or {}) do GK.Net.Unsubscribe(kind) end
	end
	live, liveGuild = nil, nil
end

--- The character joined a guild, or went to another one, while playing: the courier starts over that guild's own
--- records. Before, it went on with the last guild's until the next /reload, and one who joined more than five
--- minutes after login had none at all. A guild not known at the moment changes nothing.
function Sync.CheckGuild()
	if not wanted then return false end
	local key = GK.Ledger.GuildKey()
	if not key or key == liveGuild then return false end
	if live then Sync.Stop() end
	attempts = 0
	return Sync.Start()
end

--- Combat over, or an instance left: what waited goes on now.
local function Wake()
	if runner then runner.Wake() end
end

function Live:OnInit(saved)
	Sync.UnpackSaved((saved or GK.db or {}).courier)
	GK.On("PLAYER_LOGOUT", function()
		if GK.db then GK.db.courier = Sync.PackSaved(GK.db.courier) end
	end)
	GK.Net.Hold = Sync.Busy
	GK.On("PLAYER_REGEN_ENABLED", Wake)
	GK.OnIfPresent("ZONE_CHANGED_NEW_AREA", Wake)
	GK.On("PLAYER_ENTERING_WORLD", Wake)
	-- the roster too: the guild's name can arrive after the first of them
	GK.On("PLAYER_GUILD_UPDATE", Sync.CheckGuild)
	GK.On("GUILD_ROSTER_UPDATE", Sync.CheckGuild)
	Sync.Register(Sync.WATCH)
	Sync.Register(Sync.CENSUS)
	Sync.Register(Sync.NUMBERS)
	Sync.Register(Sync.MARKS)
	for _, row in ipairs(Sync.CORE_FEATURES) do Sync.RegisterSettings(Sync.ConfigFeature(row[1], row[2], row[3], row[4])) end
end

function Live:OnDisable()
	Sync.Stop()
end

function Live:OnEnable()
	for _, role in ipairs(GK.Share.Roles()) do Sync.RegisterSettings(RoleFeature(role)) end
	Sync.Start()
end

-- ---------------------------------------------------------------------------
-- The Sync screen's switches
-- ---------------------------------------------------------------------------

local function Set(list, key, on)
	Sync.Prefs()[list][key] = on
	GK.Bus.Changed()
end

--- A data topic's Sync box. Switched back on, the guild's copy is written in first.
function Sync.SetData(id, on)
	Set("data", id, on and true or false)
	if on and live then
		live.Reapply(id, true)
		Runner().Add(function() if live then live.Scan(id) end end, "scan:" .. id)
	end
end
--- A settings feature's Push box (off withdraws my push).
function Sync.SetPush(id, on)
	Set("push", id, on and true or false)
	-- a job, not in the click: a large setup is several records, and each is sealed (0.1 s and more apiece)
	if live then
		Runner().Add(function()
			if live then live.ScanSettings() end
			GK.Bus.Publish("sync")
		end, "scan:settings")
	end
end
--- A settings feature's Take box.
function Sync.SetTake(id, on)
	Set("take", id, on and true or false)
	if live and on then live.state.applied[id] = nil; live.ResolveSettings() end
end
--- One setting pinned here: never overwritten by a push.
function Sync.SetPin(id, path, on)
	local pins = Sync.Prefs().pins
	pins[id] = pins[id] or {}
	pins[id][path] = on and true or nil
	GK.Bus.Changed()
end
--- Whether this GuildKeeper carries other addons' data for guildmates.
function Sync.SetCarry(on) Sync.Prefs().carry = on and true or false; GK.Bus.Changed() end

function Sync.DataOn(id) return Sync.Prefs().data[id] ~= false end
--- A feature's Push box: as ticked, or untouched on for the guild master and off for every other rank.
function Sync.PushOn(id)
	if live then return live.PushOn(id) end
	local v = Sync.Prefs().push[id]
	if v ~= nil then return v == true end
	local me = GK.Share and GK.Share.Me and GK.Share.Me()
	local m = me and GK.Net.Member(me)
	return m ~= nil and tonumber(m.rankIndex) == 0
end
--- What became of my push of a feature (Courier c.PushReport), or nil.
function Sync.PushReport(id) return live and live.PushReport(id) or nil end
function Sync.TakeOn(id) return Sync.Prefs().take[id] ~= false end
function Sync.CarryOn() return Sync.Prefs().carry ~= false end

-- ---------------------------------------------------------------------------
-- What the Sync screen and /gk diag read
-- ---------------------------------------------------------------------------

--- How many guildmates' hellos listed a topic (the screen's "n have it").
function Sync.PeersWith(id)
	if not live then return 0 end
	local n = 0
	for _, p in pairs(live.stats.peers) do if p.topics and p.topics[id] then n = n + 1 end end
	return n
end

--- A topic's record count here (0 when the courier is not running).
function Sync.Count(id)
	if not live then return 0 end
	local st = live.Topic(id)
	if not st then return 0 end
	local n = 0
	for _ in pairs(st.rep) do n = n + 1 end
	return n
end

--- One table for /gk diag and the screen: the courier's counters and the transport's, or nil when not running.
function Sync.Status()
	if not live then return nil end
	local net, queued = GK.Net.Stats()
	local carried = 0
	for id in pairs(live.state.topics) do if not topics[id] then carried = carried + 1 end end
	local r = runner
	return { courier = live.stats, net = net, queued = queued or 0, myRank = live.MyRank(), carried = carried,
		skew = live.clock.skew,
		-- 3.2.1: the slices so far, the most work and the longest one, how often it waited for combat or PvP to end
		slices = r and { slices = r.slices, maxUnits = r.maxUnits, maxMs = r.maxMs, waits = r.waits, held = #held,
			busy = Sync.Busy() } or nil }
end
