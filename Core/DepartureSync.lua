select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Core/DepartureSync.lua" -- stamp
-- DepartureSync.lua
-- Layer: infrastructure. Keeps the guild's removals (Data/Departures.lua) the same on every guildmate's GuildKeeper
-- that recruits or works the roster (2026-12-04, task:guildkeeper-kick-exclusion).
--
-- The guild lead, 2026-12-04: "take all recommendations", the third being that a guild helper who only recruits,
-- whose ledger is empty, learns who was removed and never asks them back. A setup string carries the
-- removals once (Core/Share.lua); this keeps them current between setups.
--
-- THE SAME PROTOCOL AS THE KICK EXCEPTIONS (Core/ExceptionSync.lua Sync.New): HELLO with a count and a hash, a
-- SUMMARY of versions whispered to a peer whose hash differs, a DELTA of what they lack; last writer wins on
-- (updatedAt, updatedBy) and a clear is a newer version (a tombstone). Its own three letters -- K (hello), J
-- (summary), X (delta) -- so the two syncs never read each other's records. THE TRUST RULE is the same too: records
-- are taken only from a sender whose rank is at or above roster.trustRank (the Guild Master and Officers by
-- default); everyone honours them, only the trusted introduce, change or relay them. Nothing here carries a reason.
--
-- WHO RUNS IT. A GuildKeeper with Recruiting or the roster switched on (a helper who recruits, an officer who removes
-- members, the guild lead). The core alone listens to nothing, as Core/Net.lua promises.

local _, GK = ...

local DepartureSync = GK.NewModule("DepartureSync")
-- Woken with either capability, so a part switched on after login starts the sync too (a module with no capability
-- runs its phases once, at login; GK.Activate wakes only the modules of the capability that came on).
local WithRecruiting = GK.NewModule("DepartureSyncRecruiting", "recruiting")
local WithRoster = GK.NewModule("DepartureSyncRoster", "roster")

DepartureSync.KINDS = { hello = "K", summary = "J", delta = "X" }
DepartureSync.HELLO_EVERY = 15 * 60
DepartureSync.HELLO_ON_ROSTER_GAP = 120
DepartureSync.LOGIN_DELAY = 10

local live
local generation = 0
local lastRosterHello = -math.huge
local onLocal, onRoster

local function Clock() return GK.API.GetTime() or 0 end

local function MyRank()
	local me = GK.Net.Member(GK.Share.Me())
	return me and me.rankIndex or 99
end

--- Whether this install should sync removals: Recruiting or the roster is on.
function DepartureSync.Wanted()
	return GK.IsActive("recruiting") or GK.IsActive("roster")
end

--- The live sync, or nil when it is not running.
function DepartureSync.Live()
	return live
end

--- Whether this character's removals are taken by the others.
function DepartureSync.IAmTrusted()
	return MyRank() <= GK.ExceptionSync.TrustRank()
end

--- A sync over any endpoint and store (the suite's simulated players; the live one below).
function DepartureSync.New(o)
	o.records = GK.Departures
	o.kinds = DepartureSync.KINDS
	o.op = "departures.sync"
	o.yieldingBy = GK.Departures.LOG_BY
	return GK.ExceptionSync.New(o)
end

local function Periodic(gen)
	GK.After(DepartureSync.HELLO_EVERY, function()
		if gen ~= generation or not live then return end
		live.Hello("GUILD")
		Periodic(gen)
	end)
end

function DepartureSync:OnEnable()
	if live or not DepartureSync.Wanted() then return end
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
	live = DepartureSync.New({
		ep = ep,
		hold = function(fn) return GK.Sync.Holding(fn, "departures") end,   -- board B's combat gate
		store = GK.ExceptionSync.LiveStore(GK.Departures),
		guildKey = function() return GK.Ledger.GuildKey() end,
		trustRank = GK.ExceptionSync.TrustRank,
		myRank = MyRank,
		version = GK.version,
		group = GK.GroupChannel,
	})
	live.kinds = subscribed
	-- a removal or a clear made here (a press settled, the log read, /gkeeper kicked): to the guild at once; a batch
	-- (one read of the log) as one message and one HELLO
	onLocal = function(rec, source, locals)
		if not live then return end
		if source == "local" and rec then
			live.Changed(rec)
			live.Hello("GUILD")
		elseif source == "batch" and type(locals) == "table" and #locals > 0 then
			live.Changed(locals)
			live.Hello("GUILD")
		end
	end
	onRoster = function()
		local now = Clock()
		if live and now - lastRosterHello >= DepartureSync.HELLO_ON_ROSTER_GAP then
			lastRosterHello = now
			live.Hello("GUILD")
		end
	end
	GK.Bus.Subscribe("departures", onLocal)
	GK.On("GUILD_ROSTER_UPDATE", onRoster)
	GK.After(DepartureSync.LOGIN_DELAY, function()
		if gen ~= generation or not live then return end
		lastRosterHello = Clock()
		live.Hello("GUILD")
	end)
	Periodic(gen)
end

function WithRecruiting:OnEnable() DepartureSync:OnEnable() end
function WithRecruiting:OnDisable() end
function WithRoster:OnEnable() DepartureSync:OnEnable() end
function WithRoster:OnDisable() end

function DepartureSync:OnDisable()
	generation = generation + 1
	if onLocal then GK.Bus.Unsubscribe("departures", onLocal) end
	if onRoster then GK.Off("GUILD_ROSTER_UPDATE", onRoster) end
	onLocal, onRoster = nil, nil
	if live then
		for _, kind in ipairs(live.kinds or {}) do GK.Net.Unsubscribe(kind) end
	end
	live = nil
end

--- What /gk diag says about it: the sync's counters and the records, or nil when it is not running.
function DepartureSync.Status()
	if not live then return nil end
	local count, hash, blocking = GK.Departures.Digest()
	return { sync = live.stats, records = count, blocking = blocking or 0, hash = hash,
		trustRank = GK.ExceptionSync.TrustRank(), myRank = MyRank() }
end
