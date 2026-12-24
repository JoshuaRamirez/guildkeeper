select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Roster/Demote.lua" -- stamp
-- Demote.lua
-- Layer: roster. Pick guild members and act on each one, one press per person:
-- demote one rank (2.5.14; the GuildDemote addon until then) or remove from the
-- guild (2.5.16).
--
-- The guild lead, 2026-11-20: "see about combining a bunch of the little
-- utility addons for managing the guild into guild keeper", then, of the
-- Demote Members page, "and i should have one for kicking". One list per
-- action, built by the same function, so the two pages cannot drift apart. The
-- pages are UI/DemoteFrame.lua; this file holds the roster reading, the rules
-- and the queues, with no frames, so the suite runs all of it.
--
-- WHY A SECURE MACRO BUTTON. /gdemote and /gremove are registered with
-- CheckAddSecureSlashCommand in the Forever client's own SlashCommands.lua, so
-- addon code cannot call them (Guides/AddonDevelopment.md §1j, §1u). A
-- SecureActionButtonTemplate button running the command on the player's click
-- is the only route an addon has. Forever refused that route for /ginvite
-- (§1i); whether it refuses /gdemote or /gremove too is not known until each is
-- pressed once in game.

local _, GK = ...
local L = GK.L

local Demote = GK.NewModule("Demote", "roster")

-- How long a press waits for the roster to show it: after SLOW the page says there is no change yet, after CONFIRM the
-- person is marked unconfirmed and the button moves on (list.Follow).
Demote.SLOW_SECONDS = 4
Demote.CONFIRM_SECONDS = 8

local function RequestRoster() GK.API.GuildRoster() end

-- "John Thornbridge-Normal" -> "John Thornbridge". Forever names never
-- contain a hyphen, and the suffix is a ruleset, not a realm the command needs.
function Demote.ShortName(full)
	if not full then return nil end
	return (full:gsub("%-[^%-]*$", ""))
end

--- How long a member has been offline, in days: 0 when online, nil when the
--- client has not said. The census's reading (Census.OfflineDays, which since
--- 2.5.16 counts the time since the roster was read), else the roster's own.
function Demote.OfflineDays(rec, index, now)
	if rec.online then return 0 end
	now = now or GK.Now()
	local record = GK.Census and GK.Census.Get(rec.name)
	local days = record and GK.Census.OfflineDays(record, now)
	if days then return days end
	local y, m, d, h = GK.API.GetGuildRosterLastOnline(index)
	if not y then return nil end
	return (y or 0) * 365 + (m or 0) * 30 + (d or 0) + (h or 0) / 24
end

--- "Online", "3d 4h", "0d 6h", or "45d": days and hours up to 30 days, days
--- alone past that (the hours no longer tell anyone anything); "?" unknown.
Demote.HOURS_UNTIL_DAYS = 30
function Demote.LastOnlineText(days)
	if days == nil then return "?" end
	if days == 0 then return L["LASTON_ONLINE"] end
	local whole = math.floor(days)
	if whole >= Demote.HOURS_UNTIL_DAYS then return format(L["LASTON_D"], whole) end
	return format(L["LASTON_DH"], whole, math.floor((days - whole) * 24))
end

--- The roster as plain records, highest rank first, the player's own, and whether the read was whole.
--- Rank index 0 is Guild Master; the highest index is the lowest rank.
--- WHOLE means the client reported members and gave a row for every one: AN EMPTY ROSTER IS NOT AN EMPTY GUILD, and a
--- nil row below the total means the roster is still in flight (Roster/Census.lua Sweep, the same rule). Someone
--- missing from a read that is not whole may simply not have arrived yet (list.Settle waits on it).
function Demote.ReadRoster(now)
	local api = GK.API
	local list, me = {}, nil
	local myName = api.UnitName("player")
	local total = api.GetNumGuildMembers() or 0
	local missing = 0
	-- Each member's place in the guild by join date (Census.JoinPlaces: 1 is the longest in the guild),
	-- worked out once for the whole roster, so a filter or a sort never changes anyone's number.
	local places = GK.Census and GK.Census.JoinPlaces and GK.Census.JoinPlaces(nil, now) or {}
	for i = 1, total do
		local name, rankName, rankIndex, level, className, _, _, _, online,
			_, classFile = api.GetGuildRosterInfo(i)
		if not name or name == "" then missing = missing + 1 end
		if name and name ~= "" then
			local short = Demote.ShortName(name)
			local rec = { name = short, full = name, rank = rankName or "?",
				rankIndex = rankIndex or 0, level = level or 0, class = className,
				classFile = classFile, online = online and true or false }
			rec.offlineDays = Demote.OfflineDays(rec, i, now)
			local census = GK.Census and GK.Census.Get(name)
			rec.joinedAt = census and census.joinedAt or nil
			rec.joinGrade = census and census.tenureFrom or nil
			rec.joinPlace = census and places[census.fullName] or nil
			list[#list + 1] = rec
			if short == myName then me = rec end
		end
	end
	table.sort(list, function(a, b)
		if a.rankIndex ~= b.rankIndex then return a.rankIndex < b.rankIndex end
		return a.name < b.name
	end)
	return list, me, total > 0 and missing == 0
end

--- Longest offline first, online last, unknown after them (2.5.16: "finding
--- inactive people is the point"). Ties keep rank, then name.
function Demote.SortByOffline(list)
	table.sort(list, function(a, b)
		local x, y = a.offlineDays or -1, b.offlineDays or -1
		if x ~= y then return x > y end
		if a.rankIndex ~= b.rankIndex then return a.rankIndex < b.rankIndex end
		return a.name < b.name
	end)
	return list
end

--- The "#" column (2026-12-09): the member's place in the guild by join order, "#207", or "?" when the
--- census does not know them yet. The guild lead: "i want to see what number everyone is in the guild in
--- the roster". Every member a plain number ("give everyone an index", 9 Dec 23:02); the hover says how it was set.
function Demote.PlaceText(place)
	if type(place) ~= "number" then return "?" end
	return "#" .. tostring(place)
end

--- The join date and how sure it is (2.5.18). The guild lead, 2026-11-21:
--- "instead of last online i need join date". From the census's grades:
--- a date the game's event log or a roster change gave is shown plain;
--- one bracketed between two roster reads (`observed`) with "~"; and a floor
--- (`since`: already there when GuildKeeper first looked) as "before <date>",
--- never as a date of its own. "?" when the census does not know them.
function Demote.JoinText(rec)
	local at = rec and rec.joinedAt
	if type(at) ~= "number" then return "?" end
	local day = date("%Y-%m-%d", at)
	if rec.joinGrade == "since" then return format(L["JOIN_BEFORE"], day) end
	if rec.joinGrade == "observed" then return format(L["JOIN_ABOUT"], day) end
	return day
end

-- The columns a member list sorts by (2.5.18: "all of these should be
-- sortable"). Each with its first-click direction: names A to Z, the highest
-- rank first (by rank order, not the rank's name), the highest level first,
-- the longest offline first, the earliest join first. A second click reverses.
-- Online sorts as 0 days offline; an unknown value always goes last.
local SORT_KEYS = {
	-- "#" (2026-12-09): the longest in the guild first.
	place  = { value = function(r) return r.joinPlace end, desc = false },
	name   = { value = function(r) return (r.name or ""):lower() end, desc = false },
	rank   = { value = function(r) return r.rankIndex end, desc = false },
	level  = { value = function(r) return r.level end, desc = true },
	laston = { value = function(r) return r.offlineDays end, desc = true },
	joined = { value = function(r) return r.joinedAt end, desc = false },
	-- Promote's "Next rank" (2.6.0): due first, then held, then no rule.
	next   = { value = function(r) return r.nextOrder end, desc = false },
	-- Remove's "Why" (2.12.0): marked and inactive, marked, inactive, nothing.
	why    = { value = function(r) return r.whyOrder end, desc = false },
}
Demote.SORT_KEYS = SORT_KEYS

--- "laston:desc" -> "laston", true. Anything unreadable is rank order.
function Demote.ParseSort(text)
	local key, dir = tostring(text or ""):match("^(%a+):(%a+)$")
	if not SORT_KEYS[key] then return "rank", false end
	return key, dir == "desc"
end

--- The first-click direction of a column.
function Demote.DefaultDescending(key)
	return SORT_KEYS[key] and SORT_KEYS[key].desc or false
end

--- Sorts member records by one column, ties by rank then name.
function Demote.Sort(list, key, descending)
	local spec = SORT_KEYS[key] or SORT_KEYS.rank
	table.sort(list, function(a, b)
		local x, y = spec.value(a), spec.value(b)
		if x ~= y then
			if x == nil then return false end
			if y == nil then return true end
			if descending then return x > y end
			return x < y
		end
		if a.rankIndex ~= b.rankIndex then return (a.rankIndex or 0) < (b.rankIndex or 0) end
		return (a.name or "") < (b.name or "")
	end)
	return list
end

-- ---------------------------------------------------------------------------
-- Filters (2.8.3)
-- ---------------------------------------------------------------------------
-- The guild lead, 2026-11-21: "want date filters", "and rank filter",
-- "similar filters figured out for all 3 screens". The same set on Promote,
-- Demote and Remove Members, each page adding what it needs:
--   ranks   any number of ranks ticked; none ticked is every rank;
--   joined  any, today, the last 7 or 30 days, older than 30 days, or a
--           from/to range of days (YYYY-MM-DD, either end may be open);
--   laston  any, or offline at least 1, 7, 14 or 30 days (Demote, Remove);
--   next    any, due, held, or no rule for their rank (Promote);
--   why     any, marked by hand, proposed as inactive, or either (Remove, 2.12.0);
--   online  Online only.
-- Kept per page as one short string ("r=5,6;j=7d;l=14d;w=marked;o=1").

local DAY = 86400
Demote.JOINED = { "any", "today", "7d", "30d", "older30", "range" }
Demote.LASTON = { "any", "1d", "7d", "14d", "30d" }
Demote.NEXT = { "any", "due", "held", "none" }
Demote.WHY = { "any", "marked", "inactive", "either" }
local LASTON_DAYS = { ["1d"] = 1, ["7d"] = 7, ["14d"] = 14, ["30d"] = 30 }
local function OneOf(list, v)
	for i = 1, #list do if list[i] == v then return v end end
	return "any"
end
local function Day(text)
	text = tostring(text or "")
	local y, m, d = text:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
	if not y or tonumber(m) < 1 or tonumber(m) > 12 or tonumber(d) < 1 or tonumber(d) > 31 then return "" end
	return text
end
Demote.FilterDay = Day

--- An empty filter: everyone.
function Demote.NewFilter()
	return { ranks = {}, joined = "any", from = "", to = "", laston = "any", next = "any", why = "any", online = false }
end

--- "r=5,6;j=range;f=2026-11-10;t=;l=7d;n=due;o=1" -> a filter. Anything it
--- cannot read is left at "any".
function Demote.ParseFilter(text)
	local out = Demote.NewFilter()
	for key, value in tostring(text or ""):gmatch("(%a)=([^;]*)") do
		if key == "r" then
			for n in value:gmatch("%d+") do out.ranks[tonumber(n)] = true end
		elseif key == "j" then out.joined = OneOf(Demote.JOINED, value)
		elseif key == "f" then out.from = Day(value)
		elseif key == "t" then out.to = Day(value)
		elseif key == "l" then out.laston = OneOf(Demote.LASTON, value)
		elseif key == "n" then out.next = OneOf(Demote.NEXT, value)
		elseif key == "w" then out.why = OneOf(Demote.WHY, value)
		elseif key == "o" then out.online = value == "1"
		end
	end
	if out.joined == "range" and out.from == "" and out.to == "" then out.joined = "any" end
	return out
end

--- The filter as kept in the settings; "" when it filters nothing.
function Demote.FormatFilter(filter)
	local parts, ranks = {}, {}
	for idx, on in pairs(filter.ranks or {}) do if on then ranks[#ranks + 1] = idx end end
	table.sort(ranks)
	if #ranks > 0 then parts[#parts + 1] = "r=" .. table.concat(ranks, ",") end
	if filter.joined and filter.joined ~= "any" then parts[#parts + 1] = "j=" .. filter.joined end
	if filter.joined == "range" then
		parts[#parts + 1] = "f=" .. (filter.from or "")
		parts[#parts + 1] = "t=" .. (filter.to or "")
	end
	if filter.laston and filter.laston ~= "any" then parts[#parts + 1] = "l=" .. filter.laston end
	if filter.next and filter.next ~= "any" then parts[#parts + 1] = "n=" .. filter.next end
	if filter.why and filter.why ~= "any" then parts[#parts + 1] = "w=" .. filter.why end
	if filter.online then parts[#parts + 1] = "o=1" end
	return table.concat(parts, ";")
end

--- Whether the filter leaves anyone out at all.
function Demote.FilterActive(filter)
	return Demote.FormatFilter(filter) ~= ""
end

--- Whether a join date passes the filter's "Joined" choice. A floor (`since`: already there when GuildKeeper first
--- looked, shown as "before <date>") only says they joined by then: it can show that somebody joined long enough ago,
--- never that they joined today, this month or after a day.
local function JoinedMatches(rec, filter, now)
	local joined, at = filter.joined or "any", rec.joinedAt
	if joined == "any" then return true end
	if type(at) ~= "number" then return false end
	if joined == "older30" then return at < now - 30 * DAY end
	local floored = rec.joinGrade == "since"
	if joined == "range" then
		local day = date("%Y-%m-%d", at)
		if filter.from ~= "" and (floored or day < filter.from) then return false end
		return filter.to == "" or day <= filter.to
	end
	if floored then return false end
	if joined == "today" then return at >= GK.DayStart(now) end
	return at >= now - (joined == "7d" and 7 or 30) * DAY
end

--- Whether a roster record passes the filter. A filter on a date leaves out
--- anyone whose date is unknown. `nextOrder` is read as the Promote page set
--- it (Demote.NextText): 0 due, 1 held, nil no rule.
function Demote.Matches(rec, filter, now)
	if not filter then return true end
	if filter.online and not rec.online then return false end
	if next(filter.ranks or {}) ~= nil and not filter.ranks[rec.rankIndex] then return false end
	if not JoinedMatches(rec, filter, now) then return false end
	local need = LASTON_DAYS[filter.laston]
	if need then
		local days = rec.online and 0 or rec.offlineDays
		if type(days) ~= "number" or days < need then return false end
	end
	local nx = filter.next or "any"
	if nx == "due" and rec.nextOrder ~= 0 then return false end
	if nx == "held" and rec.nextOrder ~= 1 then return false end
	if nx == "none" and rec.nextOrder ~= nil then return false end
	-- `marked` and `inactive` are read as the Remove page set them (Demote.SetWhy).
	local why = filter.why or "any"
	if why == "marked" and not rec.marked then return false end
	if why == "inactive" and not rec.inactive then return false end
	if why == "either" and not (rec.marked or rec.inactive) then return false end
	return true
end

--- How many ranks the guild has; 10 when the client will not say.
function Demote.NumRanks()
	local n = GK.API.GuildControlGetNumRanks()
	return (type(n) == "number" and n > 0) and n or 10
end

--- One list of picks, for one action.
---   demote: Blizzard_Communities/GuildRoster.lua,
---     canDemote = CanGuildDemote() and rankOrder < maxRankOrder and rankOrder > myRankOrder
---   kick: the same file, RemoveButton:SetEnabled(CanGuildRemove() and rankOrder > myRankOrder)
--- with rankIndex = rankOrder - 1. Reasons are locale keys.
local SPEC = {
	demote = { command = "GUILD_DEMOTE", fallback = "/gdemote" },
	kick   = { command = "GUILD_UNINVITE", fallback = "/gremove" },
	-- 2.5.18: Blizzard_Communities/GuildRoster.lua, canPromote =
	-- CanGuildPromote() and rankOrder > myRankOrder + 1 (one rank up must
	-- still be below the player's own).
	promote = { command = "GUILD_PROMOTE", fallback = "/gpromote" },
}

local function NewList(action)
	-- `acted`: everyone pressed in this batch, never pressed again in it
	-- (2.5.20). The guild lead, 2026-11-21: "when i clicked it too fast it
	-- accidentally promoted people too far" -- the button kept the same name
	-- until the roster showed the change, so each fast press ran the command on
	-- the same person again. `unconfirmed`: pressed, and the roster never
	-- showed it inside the wait; taken off the list, shown, never pressed again
	-- on their own. A batch ends with Clear picks or an empty list.
	local list = { action = action, queue = {}, pending = nil, acted = {}, unconfirmed = {}, listeners = {}, watchers = {} }

	--- Calls `fn(name)` in the same click as every press on this list, from any button (3.1.0-build.6). The Roster
	--- bar and the page work the same list with two secure buttons: each empties its own command at once, so the
	--- other button can never run the command a second time before the roster shows it.
	function list.Listen(fn)
		if type(fn) == "function" then list.listeners[#list.listeners + 1] = fn end
	end

	--- Calls `fn()` when the picks change by hand (a tick, a Shift range, Clear, Skip), so another button working this
	--- list (the Roster bar) is never left holding a command for someone just unticked.
	function list.Watch(fn)
		if type(fn) == "function" then list.watchers[#list.watchers + 1] = fn end
	end

	--- Says the picks changed. The member pages change `queue` themselves for a click, and call this once after it.
	function list.Picked()
		for i = 1, #list.watchers do pcall(list.watchers[i]) end
	end

	--- Whether this person was already pressed in this batch.
	function list.Acted(name) return list.acted[name] == true end

	function list.Can(rec, me, numRanks)
		if not rec then return false, "DEMOTE_WHY_NOBODY" end
		if action == "kick" then
			if not GK.API.CanGuildRemove() then return false, "REMOVE_WHY_RANK" end
			-- On the kick-exceptions file (2.9.3): never removed, so never
			-- ticked, and the row says why.
			local exception = GK.Policy.KickException(rec.full or rec.name)
			if exception then
				-- spared by an exception rule (3.2.1): said apart, and the tooltip names the rule
				return false, exception.origin == "rule" and "REMOVE_WHY_EXCEPTION_RULE" or "REMOVE_WHY_EXCEPTION"
			end
		elseif action == "promote" then
			if not GK.API.CanGuildPromote() then return false, "PROMOTE_WHY_RANK" end
		elseif not GK.API.CanGuildDemote() then
			return false, "DEMOTE_WHY_RANK"
		end
		if not me then return false, "DEMOTE_WHY_NOT_FOUND" end
		if rec.name == me.name then return false, "REMOVE_WHY_SELF" end
		if action == "demote" and rec.rankIndex >= (numRanks - 1) then return false, "DEMOTE_WHY_LOWEST" end
		if rec.rankIndex <= me.rankIndex then return false, "DEMOTE_WHY_HIGHER" end
		if action == "promote" and rec.rankIndex <= me.rankIndex + 1 then return false, "PROMOTE_WHY_NEXT" end
		-- A guild helper's GuildKeeper (3.0.0): only the people on the guild lead's list for this page,
		-- carried in the roster setup he gave them. He decides, they press.
		local only = GK.Helper and GK.Helper.Only(action)
		if only and not only[GK.Helper.Key(rec.full or rec.name)] then return false, "HELPER_NOT_ON_LIST" end
		return true
	end

	function list.IsQueued(name)
		for i, n in ipairs(list.queue) do if n == name then return i end end
		return nil
	end

	function list.Toggle(name)
		local i = list.IsQueued(name)
		if i then
			table.remove(list.queue, i)
		elseif not list.acted[name] then
			list.queue[#list.queue + 1] = name
		end
		list.Picked()
	end

	--- Ticks everyone named who is not ticked yet; returns how many were added.
	function list.TickAll(names)
		local added = 0
		for _, name in ipairs(names) do
			if not list.IsQueued(name) and not list.acted[name] then
				list.queue[#list.queue + 1] = name
				added = added + 1
			end
		end
		if added > 0 then list.Picked() end
		return added
	end

	function list.Clear()
		for i = #list.queue, 1, -1 do list.queue[i] = nil end
		-- a press still waiting to be seen stays pressed (3.1.0-build.6): clearing the picks must not let the Roster
		-- bar (or a new tick) offer the same person again before the roster shows it or the wait runs out
		local waiting = list.pending
		list.acted, list.unconfirmed = {}, {}
		if waiting then list.acted[waiting.name] = true end
		list.Picked()
	end

	--- Whether a press is waiting to be seen in the roster: the button stays
	--- locked until it is, or until the wait runs out.
	function list.Locked() return list.pending ~= nil end

	--- Whole seconds until the gap after the last press has passed; 0 when
	--- the next press may go.
	function list.GapLeft(now)
		if not list.readyAt then return 0 end
		local left = list.readyAt - (now or 0)
		return left > 0 and math.ceil(left) or 0
	end

	function list.Head() return list.queue[1] end

	--- Skip: the head goes to the back. Not while a press waits for the roster: the person would stay in the list with
	--- the wait forgotten, and the same rank change would be offered again.
	function list.Skip()
		if list.pending then return end
		local head = list.Head()
		if not head then return end
		table.remove(list.queue, 1)
		list.queue[#list.queue + 1] = head
		list.Picked()
	end

	function list.MacroFor(name)
		if not name then return "" end
		local spec = SPEC[action]
		return GK.SlashCommandText(spec.command, spec.fallback) .. " " .. name
	end

	--- After a press: remember the rank so the next roster read can tell
	--- whether the server actually did it.
	function list.MarkPressed(rec, now)
		if not rec then return end
		list.pending = { name = rec.name, fromIndex = rec.rankIndex, at = now or 0 }
		list.acted[rec.name] = true
		-- And no next press before the gap has passed (2.5.20).
		list.readyAt = (now or 0) + (tonumber(GK.Config.Get("roster.pressGapSeconds")) or 2)
		for i = 1, #list.listeners do pcall(list.listeners[i], rec.name) end
	end

	--- The wait ran out with no change in the roster: the person leaves the
	--- list as unconfirmed, and the button moves on.
	function list.MarkUnconfirmed(name)
		local p = list.pending
		if not p or p.name ~= name then return false end
		local i = list.IsQueued(name)
		if i then table.remove(list.queue, i) end
		list.unconfirmed[name] = true
		list.pending = nil
		return true
	end

	--- What follows a press, the same wherever it was made (a member page, the Kick Queue, the Roster bar): the roster
	--- is asked for after a second, and when it has not shown the change after Demote.CONFIRM_SECONDS the person is
	--- marked unconfirmed and said so. Call it right after MarkPressed. A later press of the same person has its own
	--- wait: this one's timers see the newer `at` and do nothing.
	---   onSlow        fn() after Demote.SLOW_SECONDS with no change yet; the roster is then asked for once more
	---   onUnconfirmed fn() once the person is marked unconfirmed
	function list.Follow(onUnconfirmed, onSlow)
		local pressed = list.pending
		if not pressed then return false end
		local name, at = pressed.name, pressed.at
		local function Waiting()
			local p = list.pending
			return p ~= nil and p.name == name and p.at == at
		end
		GK.After(1, RequestRoster)
		if onSlow then
			GK.After(Demote.SLOW_SECONDS, function()
				if not Waiting() then return end
				onSlow()
				RequestRoster()
			end)
		end
		GK.After(Demote.CONFIRM_SECONDS, function()
			if not Waiting() then return end
			list.MarkUnconfirmed(name)
			GK.Print(L["MEMBERS_UNCONFIRMED"], name)
			onUnconfirmed()
		end)
		return true
	end

	--- On every roster read: "done" when the press shows (a lower rank, or for
	--- a removal, gone from the roster), "waiting" while it does not yet,
	--- "gone" when someone being demoted left, nil when nothing is pending.
	--- `complete` is ReadRoster's third value: false for a read that is not whole.
	function list.Settle(byName, complete)
		local p = list.pending
		if not p then return nil end
		local rec = byName[p.name]
		-- AN EMPTY ROSTER IS NOT AN EMPTY GUILD (2026-12-05 review, as Census.Sweep): someone missing from an empty or
		-- half-loaded read may not have arrived yet, and a removal filed from it is permanent and synced to the guild.
		-- Nothing changes; the next whole read settles it.
		if not rec and (complete == false or next(byName) == nil) then return "waiting" end
		local function Drop()
			local i = list.IsQueued(p.name)
			if i then table.remove(list.queue, i) end
			list.pending = nil
			-- The list is done: the next ticks are a new batch.
			if #list.queue == 0 then list.acted = {} end
		end
		if action == "kick" then
			if not rec then
				Drop()
				local now = GK.Now()
				local actor = GK.API.UnitName("player") or "?"
				-- Gone from the guild: logged with who, when and why, and taken off the kick queue (task:wow-kick-queue).
				if GK.KickQueue and GK.KickQueue.RecordKick then
					GK.KickQueue.RecordKick(p.name, { by = actor, at = now })
				else
					Demote.Unmark(p.name)
				end
				-- and never recruited again (2026-12-04, Data/Departures.lua): filed now, not when the event
				-- log is next read, so a recruiter on this GuildKeeper cannot whisper them in between
				if GK.Departures then
					GK.Departures.NoteKick(p.name, now, actor, "settle")
				end
				-- and a line in a helper's results for the guild lead (3.0.0)
				if GK.Helper then GK.Helper.Note("removed", p.name) end
				if GK.Roster and GK.Roster.InvalidateReadyCounts then GK.Roster.InvalidateReadyCounts() end
				return "done"
			end
			return "waiting"
		end
		if action == "promote" then
			if rec and rec.rankIndex < p.fromIndex then
				Drop()
				if GK.Helper then GK.Helper.Note("promoted", p.name, { rank = rec.rank }) end
				if GK.Roster and GK.Roster.InvalidateReadyCounts then GK.Roster.InvalidateReadyCounts() end
				return "done", rec
			end
			if not rec then
				Drop()
				if GK.Roster and GK.Roster.InvalidateReadyCounts then GK.Roster.InvalidateReadyCounts() end
				return "gone"
			end
			return "waiting"
		end
		if rec and rec.rankIndex > p.fromIndex then
			Drop()
			if GK.Helper then GK.Helper.Note("demoted", p.name, { rank = rec.rank }) end
			if GK.Roster and GK.Roster.InvalidateReadyCounts then GK.Roster.InvalidateReadyCounts() end
			return "done", rec
		end
		if not rec then
			Drop()
			if GK.Roster and GK.Roster.InvalidateReadyCounts then GK.Roster.InvalidateReadyCounts() end
			return "gone"
		end
		return "waiting"
	end

	--- Drops picks that can no longer be acted on (lowest rank, left the
	--- guild), except the one waiting on its press.
	function list.Prune(byName, me, numRanks)
		for i = #list.queue, 1, -1 do
			local rec = byName[list.queue[i]]
			if not rec or not list.Can(rec, me, numRanks) then
				if not (list.pending and list.pending.name == list.queue[i]) then
					table.remove(list.queue, i)
				end
			end
		end
	end

	return list
end

Demote.NewList = NewList

-- The demote list keeps the names 2.5.14 gave it, so nothing calling
-- GK.Demote changes; the remove list is GK.Demote.remove.
local demoteList = NewList("demote")
Demote.list = demoteList
Demote.remove = NewList("kick")
Demote.promote = NewList("promote")
Demote.queue = demoteList.queue
Demote.CanDemote = demoteList.Can
Demote.IsQueued = demoteList.IsQueued
Demote.Toggle = demoteList.Toggle
Demote.Clear = demoteList.Clear
Demote.Head = demoteList.Head
Demote.Skip = demoteList.Skip
Demote.MacroFor = demoteList.MacroFor
Demote.MarkPressed = demoteList.MarkPressed
Demote.Settle = demoteList.Settle
Demote.Prune = demoteList.Prune
setmetatable(Demote, { __index = function(_, key) if key == "pending" then return demoteList.pending end end })

--- The names on the guild lead's list for `action` on a helper's GuildKeeper (3.0.0), or nil elsewhere.
local function HisNames(action)
	local list = GK.Helper and GK.Helper.Only(action) and GK.Helper.List(action)
	if not (GK.Helper and GK.Helper.Only(action)) then return nil end
	local out = {}
	for _, rec in ipairs(list or {}) do out[#out + 1] = Demote.ShortName(rec.name) end
	return out
end
Demote.HisNames = HisNames

--- The names the rules propose for `action` right now (Policy.Pass); on a helper's GuildKeeper, the
--- names on the guild lead's list instead.
function Demote.ProposedNames(action, now)
	local his = HisNames(action)
	if his then return his end
	local plan = GK.Policy.Pass(nil, now, true)
	local out = {}
	for _, entry in ipairs(plan[action] or {}) do
		out[#out + 1] = Demote.ShortName(entry.record.fullName or entry.record.name)
	end
	return out
end

--- For Promote Members' "Tick the due" (2.5.18): the promotions due, and
--- whether he has any promote rule at all (none written means none due, and
--- the page says where to write one).
function Demote.DueNames(now)
	local rules = GK.Rules and GK.Rules.For and GK.Rules.For("promote") or {}
	return Demote.ProposedNames("promote", now), #rules > 0
end

--- The Promote page's "Next rank" for one roster row (2.6.0): "Due:
--- Acolyte" in green, or "Held: ..." with every reason, or nil when no
--- promote rule starts at their rank. `context` is one Policy.Context for the
--- whole list, so every row is judged against the same moment.
function Demote.NextText(rec, context)
	if not rec or not context then return nil end
	rec.promotionFull = nil
	local census = GK.Census and GK.Census.Find(rec.full or rec.name)
	if not census then return nil end
	local p = GK.Policy.Promotion(census, context)
	if not p then rec.nextOrder = nil return nil end
	rec.nextOrder = p.due and 0 or 1
	-- the full words, for the row's tooltip, from the same working-out (round 16)
	rec.promotionFull = GK.Policy.PromotionTextOf(p)
	if p.due then return "|cff40ff40" .. rec.promotionFull .. "|r" end
	-- The reasons first: the column is narrow and the rank they would go to
	-- is one up from the Rank column. The row's tooltip has the whole line.
	return "|cffbfbfbf" .. format(L["PROMOTION_HELD_SHORT"], table.concat(p.reasons, "; ")) .. "|r"
end

--- The names the inactive check proposes for removal right now (Policy.Pass),
--- for the Remove Members page's "Tick the inactive" button.
function Demote.InactiveNames(now)
	local his = HisNames("kick")
	if his then return his end
	local plan = GK.Policy.Pass(nil, now, true)
	local out = {}
	for _, entry in ipairs(plan.kick or {}) do
		out[#out + 1] = Demote.ShortName(entry.record.fullName or entry.record.name)
	end
	return out
end

-- ---------------------------------------------------------------------------
-- The kick list (2.12.0)
-- ---------------------------------------------------------------------------
-- The guild lead, 2026-11-25: "have the ability for me to put (manually)
-- certain chars on a kick list, that way i can do it from the kick members
-- thing, like something similar it lets me do re: selecting people who need
-- to be kicked".
--
-- People he marks by hand for removal, kept in the guild's own bucket
-- (`kickMarks`, so an alt in another guild has its own list), each with who
-- marked them, when, and an optional reason. Keyed like the kick-exceptions
-- file (Policy.ExceptionKey: no case, no "-Realm"). Marking only lists: the
-- Remove Members page shows them beside the inactive, "Tick the marked" ticks
-- them, and nobody leaves the guild without his press per person there.
--
-- The exceptions file wins: an excepted name cannot be marked, and someone
-- marked and later added to the file cannot be ticked (list.Can). A mark is
-- taken off when the removal shows in the roster (list.Settle) or by Unmark.

--- This guild's kick list, `{ [key] = { name, by, at, reason } }`, or nil
--- outside a guild.
function Demote.Marks(guildKey)
	local bucket = GK.Ledger.Bucket(guildKey or GK.Ledger.GuildKey())
	if not bucket then return nil end
	if type(bucket.kickMarks) ~= "table" then bucket.kickMarks = {} end
	return bucket.kickMarks
end

--- The mark on a member, or nil.
function Demote.MarkFor(name, guildKey)
	local key = GK.Policy.ExceptionKey(name)
	local marks = key and Demote.Marks(guildKey)
	local entry = marks and marks[key]
	return type(entry) == "table" and entry or nil
end

--- Marks a member for removal. `reason` may be nil or "". Returns
--- `true, "marked" | "updated"`, or `false, why, exceptionEntry` where why
--- is "empty", "exception" or "noguild".
function Demote.Mark(name, reason, guildKey, now)
	if GK.KickQueue and GK.KickQueue.Add then
		local ok, what, extra = GK.KickQueue.Add(name, reason, { guildKey = guildKey, at = now })
		if not ok then return false, what, extra end
		return true, what
	end
	local key = GK.Policy.ExceptionKey(name)
	if not key then return false, "empty" end
	local exception = GK.Policy.KickException(name)
	if exception then return false, "exception", exception end
	local marks = Demote.Marks(guildKey)
	if not marks then return false, "noguild" end
	reason = type(reason) == "string" and reason:gsub("^%s+", ""):gsub("%s+$", "") or ""
	local old = marks[key]
	if type(old) == "table" then
		if reason ~= "" then old.reason = reason end
		if GK.Roster and GK.Roster.InvalidateReadyCounts then GK.Roster.InvalidateReadyCounts() end
		if GK.Bus and GK.Bus.Changed then GK.Bus.Changed() end
		return true, "updated"
	end
	marks[key] = {
		name = Demote.ShortName((name:gsub("^%s+", ""):gsub("%s+$", ""))),
		by = GK.API.UnitName("player") or "?",
		at = now or GK.Now(),
		reason = reason ~= "" and reason or nil,
	}
	if GK.Roster and GK.Roster.InvalidateReadyCounts then GK.Roster.InvalidateReadyCounts() end
	if GK.Bus and GK.Bus.Changed then GK.Bus.Changed() end
	return true, "marked"
end

--- Takes a member off the kick list; whether they were on it.
function Demote.Unmark(name, guildKey)
	if GK.KickQueue and GK.KickQueue.Remove then
		return (GK.KickQueue.Remove(name, { guildKey = guildKey })) == true
	end
	local key = GK.Policy.ExceptionKey(name)
	local marks = key and Demote.Marks(guildKey)
	if not marks or marks[key] == nil then return false end
	marks[key] = nil
	if GK.Roster and GK.Roster.InvalidateReadyCounts then GK.Roster.InvalidateReadyCounts() end
	if GK.Bus and GK.Bus.Changed then GK.Bus.Changed() end
	return true
end

--- Every mark, by name A to Z.
function Demote.MarkedList(guildKey)
	local out = {}
	for _, entry in pairs(Demote.Marks(guildKey) or {}) do
		if type(entry) == "table" and type(entry.name) == "string" then out[#out + 1] = entry end
	end
	table.sort(out, function(a, b) return a.name:lower() < b.name:lower() end)
	return out
end

--- The roster names (as `roster` has them) of everyone marked, for "Tick
--- the marked". Someone marked who is no longer in the roster is left out,
--- and so is anyone the kick-exceptions file names (added to it after the mark).
function Demote.MarkedNames(roster, guildKey)
	return GK.Policy.Batch(Demote.MarkedNamesOnce, roster, guildKey)
end

function Demote.MarkedNamesOnce(roster, guildKey)
	-- a helper's GuildKeeper: the guild lead's kick list stands for the marks (3.0.0)
	local only = GK.Helper and GK.Helper.Only("kick")
	if only then
		local mine = {}
		for _, rec in ipairs(roster or {}) do
			if only[GK.Helper.Key(rec.full or rec.name)] and not GK.Policy.KickException(rec.full or rec.name) then
				mine[#mine + 1] = rec.name
			end
		end
		return mine
	end
	local marks = Demote.Marks(guildKey)
	local out = {}
	if not marks then return out end
	for _, rec in ipairs(roster or {}) do
		local key = GK.Policy.ExceptionKey(rec.full or rec.name)
		if key and type(marks[key]) == "table" and not GK.Policy.KickException(rec.full or rec.name) then
			out[#out + 1] = rec.name
		end
	end
	return out
end

--- The roster record a typed name means (no case, no realm), or nil.
function Demote.FindInRoster(roster, name)
	local key = GK.Policy.ExceptionKey(name)
	if not key then return nil end
	for _, rec in ipairs(roster or {}) do
		if GK.Policy.ExceptionKey(rec.full or rec.name) == key then return rec end
	end
	return nil
end

--- "Marked by Blades of Law on 2026-11-25." and the reason, for a row's tooltip.
function Demote.MarkText(entry)
	if not entry then return nil end
	local at = GK.KickQueue and GK.KickQueue.AddedAt(entry) or entry.at
	local day = type(at) == "number" and date("%Y-%m-%d", at) or "?"
	local text = format(L["KICKLIST_TIP_MARKED"], entry.by or "?", day)
	if entry.reason then text = text .. " " .. format(L["KICKLIST_TIP_REASON"], entry.reason) end
	return text
end

-- Why a member is on the Remove Members page's list: the Why column's words
-- and their sort order (marked and inactive first, then marked, inactive).
local WHY = {
	both     = { order = 0, key = "REMOVE_WHY_BOTH", color = "|cffff8040" },
	marked   = { order = 1, key = "REMOVE_WHY_MARKED", color = "|cffff8040" },
	inactive = { order = 2, key = "REMOVE_WHY_INACTIVE", color = "|cffffd100" },
}

--- Sets `rec.marked`, `rec.inactive`, `rec.why`, `rec.whyOrder` and
--- `rec.whyText` on one roster record. `inactive` is a set of names.
function Demote.SetWhy(rec, inactive, marks)
	local key = GK.Policy.ExceptionKey(rec.full or rec.name)
	local mark = key and marks and marks[key]
	rec.marked = type(mark) == "table" and mark or nil
	rec.inactive = inactive and inactive[rec.name] or nil
	local why = (rec.marked and rec.inactive and "both") or (rec.marked and "marked")
		or (rec.inactive and "inactive") or nil
	rec.why = why
	rec.whyOrder = why and WHY[why].order or nil
	rec.whyText = why and (WHY[why].color .. L[WHY[why].key] .. "|r") or ""
	-- on the kick exceptions, by name or by a rule (3.2.1): the column says which rule spared them
	local exception = GK.Policy.KickException(rec.full or rec.name)
	rec.spared = exception
	if exception and not why then
		rec.whyOrder = 3
		rec.whyText = "|cff80c0ff" .. (exception.origin == "rule" and exception.rule
			and format(L["REMOVE_WHY_SPARED_RULE"], exception.rule.name) or L["REMOVE_WHY_SPARED"]) .. "|r"
	end
	return rec
end
