select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Roster/EventLog.lua" -- stamp
-- EventLog.lua
-- Layer: roster. The server's own record of who joined, and when.
--
-- This is the one place a real join date can come from. Roster/Census.lua can
-- only ever report how long GuildKeeper has been WATCHING somebody; the event
-- log knows what happened before the addon was installed, and backfills it.
--
-- Verified against the client's own UI rather than a wiki: Blizzard's
-- Blizzard_Communities/GuildInfo.xml calls QueryGuildEventLog() from an OnShow
-- and GuildInfo.lua unpacks the result as
--
--     type, player1, player2, rank, year, month, day, hour = GetGuildEventInfo(i)
--
-- comparing `type` against exactly six strings. Those six are the whole
-- vocabulary. Guides/AddonDevelopment.md §1bh.
--
-- TWO PROPERTIES DECIDE HOW THIS IS USED, and both push the same way -- treat
-- it as a bonus rather than a foundation:
--
--   1. The timestamp is ELAPSED, not absolute, and it is the same coarse
--      year/month/day/hour tuple as "last online". A join two years ago is
--      accurate to a year. Good enough for "has been here long enough to
--      promote"; useless for an anniversary.
--   2. The log is FINITE and the server decides how deep it goes. However many
--      entries come back, the joins older than that are simply not in it, and
--      those members keep the floor the census gave them. How deep is G-20 --
--      the community number is 100 entries and no source consulted stated it,
--      so nothing here assumes a depth. It reads what arrives.

local ADDON, GK = ...
local L = GK.L

local EventLog = GK.NewModule("EventLog")

-- The six types Blizzard's own reader compares against, and nothing else. A
-- seventh would be dropped silently, which is correct: an unrecognised event
-- is not a join, and guessing what it might be is how a rank change gets
-- misread as a departure.
local JOIN, QUIT, REMOVE = "join", "quit", "remove"
local PROMOTE, DEMOTE, INVITE = "promote", "demote", "invite"

EventLog.TYPES = {
	[JOIN] = true, [QUIT] = true, [REMOVE] = true,
	[PROMOTE] = true, [DEMOTE] = true, [INVITE] = true,
}

local lastHarvest = nil

--- Resolves a name from the log to a census key.
---
--- The log names a player the way the server does, which for a same-realm
--- member is a bare name and for a connected-realm member carries the suffix.
--- The census is keyed by whatever GetGuildRosterInfo returned, which follows
--- the same rule -- so an exact hit is the common case and the fallback below
--- exists for the case where the two disagree.
---
--- The fallback matches on the short name and ONLY when it is unambiguous.
--- Two members whose names differ only by realm are exactly the situation
--- where a wrong match writes one player's join date onto another, and there
--- is no way to tell afterwards.
---
--- One resolver a read, and the short names listed once, at the first name with no exact hit: every such name used to be
--- compared with every member, 7 ms each in a guild of 2,500 records, and a log full of people who have left names many.
local function Resolver(members)
	local byShort
	return function(player)
		if not members or not player or player == "" then return nil end
		if members[player] then return player end
		if not byShort then
			byShort = {}
			for fullName in pairs(members) do
				local short = GK.SplitFullName(fullName)
				if short then
					if byShort[short] == nil then byShort[short] = fullName else byShort[short] = false end
				end
			end
		end
		return byShort[GK.SplitFullName(player) or ""] or nil
	end
end

--- Reads the log and files every join date it can place, and every removal and departure (2026-12-04).
---
--- Returns the number of events read and the number of census records improved.
--- Improved, not written: Census.NoteJoin refuses anything that is not strictly
--- better than what is already held, so re-reading the log on every update is
--- idempotent and an exact date recorded from our own invite is never
--- overwritten by the log's coarse one.
---
--- REMOVALS AND DEPARTURES (Data/Departures.lua) are filed by NAME, not through
--- the census: the person is no longer in the roster, which is the whole point,
--- and a helper whose census is empty must still learn who was removed. A
--- `remove` names the officer as player1 and the person removed as player2; a
--- `quit` names the person who left as player1. Reading `remove`'s player1 would
--- block every officer who ever removed anybody. The third return is how many
--- removals and departures were newly filed.
function EventLog.Harvest(guildKey)
	local count = GK.API.GetNumGuildEvents() or 0
	if count <= 0 then return 0, 0, 0 end

	local started = GK.ClockMs and GK.ClockMs() or 0
	local members = GK.Census.Members(guildKey)
	local Resolve = Resolver(members)
	local now = GK.Now()
	local improved, departed = 0, 0
	local D = GK.Departures

	-- RANK CHANGES ARE COLLECTED, NOT FILED AS THEY ARRIVE. A member promoted
	-- three times is three entries in this log, and Census.NoteRank refuses
	-- anything that is not a strictly better GRADE -- so the first one read
	-- would win and the other two would be discarded as equal. Which of the
	-- three is right depends on recency, not on grade, so the latest is chosen
	-- here and filed once.
	local latestRank = {}

	-- THE LOG'S OWN ORDER (2026-12-09). The guild lead: "is there any way to track the join order? if it's
	-- just date and not time". The log gives each join's age only to the hour, but it lists the joins in the
	-- order they happened. Which end is the oldest is read off the ages themselves (the first entry older
	-- than the last, or newer), never assumed; when every entry has the same age the order is not used.
	-- Each member's join gets its place in this read (`joinLog = { snap, pos }`, pos 1 the oldest), and two
	-- members carrying the same snap are ordered by it however close their hours are (Census.Current).
	local oldestFirst
	do
		local _, _, _, _, y1, m1, d1, h1 = GK.API.GetGuildEventInfo(1)
		local _, _, _, _, yn, mn, dn, hn = GK.API.GetGuildEventInfo(count)
		local first = GK.Census.ElapsedSeconds(y1, m1, d1, h1)
		local last = GK.Census.ElapsedSeconds(yn, mn, dn, hn)
		if first > last then oldestFirst = true elseif first < last then oldestFirst = false end
	end

	-- one batch: the removals filed by one read are one change and one message to the guild (Departures.Batch)
	local function Read()
		for i = 1, count do
			local kind, player1, player2, _, years, months, days, hours =
				GK.API.GetGuildEventInfo(i)

			local at = now - GK.Census.ElapsedSeconds(years, months, days, hours)

			if kind == JOIN then
				local key = Resolve(player1)
				if key and GK.Census.NoteJoin(key, at, GK.Census.LOGGED, guildKey) then
					improved = improved + 1
				end
				if key and oldestFirst ~= nil and type(members[key]) == "table" then
					members[key].joinLog = { snap = now, pos = oldestFirst and i or (count - i + 1) }
				end

			elseif kind == REMOVE then
				if D and D.NoteKick(player2, at, player1, "log", guildKey, now) == "added" then
					departed = departed + 1
				end

			elseif kind == QUIT then
				if D and D.NoteQuit(player1, at, "log", guildKey, now) == "added" then
					departed = departed + 1
				end

			elseif kind == PROMOTE or kind == DEMOTE then
				-- player1 acted on player2. The SUBJECT is player2, and reading it
				-- as player1 would date every officer's own rank to the last time
				-- they promoted somebody else.
				local key = Resolve(player2)
				if key and (not latestRank[key] or at > latestRank[key]) then
					latestRank[key] = at
				end
			end
		end
	end
	if D and D.Batch then D.Batch(Read) else Read() end

	for key, at in pairs(latestRank) do
		if GK.Census.NoteRank(key, at, GK.Census.LOGGED, guildKey) then
			improved = improved + 1
		end
	end

	lastHarvest = now
	if D and D.NoteHarvest then D.NoteHarvest(count) end
	if GK.Diagnostics and GK.Diagnostics.Note and GK.ClockMs then
		GK.Diagnostics.Note("eventlog.harvest", GK.ClockMs() - started)
	end
	return count, improved, departed
end

--- When the log was last read, or nil. Shown in the diagnostics rather than
--- kept private, because "no join dates were backfilled" has two very different
--- causes -- an empty log and a query that never answered -- and they are
--- indistinguishable from the census alone.
function EventLog.LastHarvest()
	return lastHarvest
end

--- Asks the server for the log.
---
--- A request, not a read. The answer arrives as GUILD_EVENT_LOG_UPDATE, and
--- that event carries no guarantee of firing -- so nothing here waits on it.
--- Harvest runs when it arrives, and if it never does the census keeps the
--- floors it already had, which is the degraded state this feature is designed
--- around rather than an error.
function EventLog.Request()
	if not GK.API.IsInGuild() then return false end
	GK.API.QueryGuildEventLog()
	return true
end

function EventLog:OnEnable()
	GK.On("GUILD_EVENT_LOG_UPDATE", function()
		local _, improved, departed = EventLog.Harvest()
		if improved > 0 then
			GK.Debug("event log backfilled %d join date(s)", improved)
		end
		if (departed or 0) > 0 then
			GK.Debug("event log filed %d removal(s) and departure(s)", departed)
		end
	end)

	-- After the roster, not before. Harvest can only file a date for somebody
	-- the census already knows about, so a log read that beats the first roster
	-- sweep resolves nothing and throws the answer away.
	GK.After(9, function()
		EventLog.Request()
	end)
end
