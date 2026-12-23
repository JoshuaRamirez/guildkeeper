select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Roster/JoinTimes.lua" -- stamp
-- JoinTimes.lua
-- Layer: roster. Exact join times from the chat archive, filed into GuildKeeper's census (10 Dec 2026).
--
-- The guild lead, 9 Dec: "is there any way to track the join order? if it's just date and not time :(" A join
-- GuildKeeper did not watch is known only to the guild event log's hour, or to the bracket between two roster reads,
-- and members whose windows overlap get an approximate place ("~#207"). The archive on his Mac holds the exact second
-- for many of those joins: the "X has joined the guild." line from the game's chat log and the addon's chat record,
-- and the recruiting record's join time. chat-archive (Tools/cs/ChatArchive/JoinTimes.cs) writes them to
-- Data/JoinTimes.lua in this folder on every run; this files them.
--
-- Why here: this folder is never published, so the names never reach CurseForge, and the file is an addon file, not
-- SavedVariables, so nothing outside the game ever writes the saved file. The census itself is written only by the
-- client, through Census.NoteJoin, which keeps an exact (known) time over any coarser one and never the other way.
--
-- A time is filed only where it falls inside the member's own possible join window (Census.JoinWindow): a member
-- known to the hour takes a time from that hour, an observed one from the day before the read, a floor anything
-- earlier. Of several times in the window (a rejoin), the earliest, since the census keeps a member's first join.
-- A time outside the window is someone else's join or another membership, and is left alone.

-- The guild lead's (capability "lead", 2026-12-21; a file of GuildKeeper_GM until then): its module is dormant, and
-- registers nothing, unless the lead setting is on (Data/Lead.lua).
local ADDON, GK = ...

local JoinTimes = GK.NewModule("JoinTimes", "lead")

--- Files the exact times in `data` (name -> { times, earliest first }) into the census of `guildKey`. Returns how
--- many records moved to an exact time, and how many had times none of which fit their window.
function JoinTimes.Apply(data, guildKey, now)
	local Census = GK.Census
	if type(data) ~= "table" or not guildKey or not Census then return 0, 0 end
	local members = Census.Members(guildKey)
	if not members then return 0, 0 end
	now = now or GK.Now()
	local filed, outside = 0, 0
	for name, times in pairs(data) do
		local record = members[name]
		if type(record) == "table" and type(times) == "table" and (record.tenureFrom or Census.SINCE) ~= Census.KNOWN then
			local lo, hi = Census.JoinWindow(record, now)
			local pick
			for i = 1, #times do
				local t = times[i]
				if type(t) == "number" and t >= lo and t <= hi and (not pick or t < pick) then pick = t end
			end
			if pick then
				if Census.NoteJoin(name, pick, Census.KNOWN, guildKey) then filed = filed + 1 end
			else
				outside = outside + 1
			end
		end
	end
	return filed, outside
end

--- Applies the file's times for the current guild, once its key is known. Kept on the module for /gk diagnostics.
function JoinTimes.Run()
	local all = GK.JoinTimesData
	local guildKey = GK.Ledger and GK.Ledger.GuildKey and GK.Ledger.GuildKey()
	if type(all) ~= "table" or not guildKey then return nil end
	local filed, outside = JoinTimes.Apply(all[guildKey], guildKey)
	JoinTimes.last = { filed = filed, outside = outside, at = GK.Now() }
	return filed, outside
end

local generation, onJoined = 0, nil

function JoinTimes:OnEnable()
	generation = generation + 1
	local mine = generation
	-- the guild's key can be missing for a few seconds after login: try again a few times
	local tries = 0
	local function attempt()
		if mine ~= generation then return end
		tries = tries + 1
		if JoinTimes.Run() == nil and tries < 6 and GK.After then GK.After(10, attempt) end
	end
	attempt()
	-- a member the census meets this session (joined while nobody watched) is dated as soon as the row appears
	onJoined = GK.Bus.Subscribe("joined", function() JoinTimes.Run() end)
end

function JoinTimes:OnDisable()
	generation = generation + 1
	if onJoined then GK.Bus.Unsubscribe("joined", onJoined) end
	onJoined = nil
end
