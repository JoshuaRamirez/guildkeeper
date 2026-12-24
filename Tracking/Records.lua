select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Tracking/Records.lua" -- stamp
-- Records.lua
-- Layer: tracking. What the guild bank watcher, the guild watcher and the gold
-- ledger's bank log share (2026-12-06): reading a server log that has no ids,
-- and keeping every list under a cap.
--
-- The guild lead, 2026-12-06: "i want to also track bank tab donations and
-- activity etc - i want to literally track everything i can lol".
--
-- A SERVER LOG HAS NO IDS. The guild bank's logs and the guild event log give
-- each line as "who did what, so long ago": whole hours, then days, months,
-- years. The same line read again later is recognised by what it says and by
-- a time within the log's own rounding of the one recorded. Each line read
-- takes the closest record not yet taken, so two alike lines are two records.
-- This is the rule the gold ledger's bank deposits have used since 2.11.0
-- (Tracking/GoldLedger.lua), written once here for every log.
--
-- EVERY LIST IS CAPPED. GuildKeeperDB is about 7.8 MB already (2026-12-06), so
-- each kind of record has its own cap and the oldest goes first. A log list
-- remembers the newest time it dropped (its floor), so a dropped line still in
-- the server's log is not read back in.

-- The guild lead's (capability "lead", 2026-12-21; a file of GuildKeeper_GM until then): its module is dormant, and
-- registers nothing, unless the lead setting is on (Data/Lead.lua).
local ADDON, GK = ...

local Records = GK.NewModule("Records", "lead")

local HOUR, DAY = 3600, 86400

--- How long ago a log line is, in seconds, and how far off that can be. The
--- logs round down to the hour; months are taken as 30 days, so a line months
--- old gets days of slack.
function Records.LogAge(years, months, days, hours)
	years, months, days, hours = years or 0, months or 0, days or 0, hours or 0
	local age = ((years * 12 + months) * 30 + days) * DAY + hours * HOUR
	local slack = (years > 0 or months > 0) and 3 * DAY or HOUR + 120
	return age, slack
end

--- A value the client lets an addon read (not nil, not a secret value).
function Records.Readable(v)
	return v ~= nil and not (GK.API.IsSecret and GK.API.IsSecret(v))
end

--- "John Carterfield-Normal" -> "John Carterfield" (a suffix is a ruleset, Guides/AddonDevelopment.md §1f).
function Records.ShortName(full)
	if type(full) ~= "string" then return nil end
	local s = full:gsub("%-[^%-]*$", ""):gsub("^%s+", ""):gsub("%s+$", "")
	if s == "" then return nil end
	return s
end

--- Drops the oldest records (by `at`) past `max`. Returns the newest `at` dropped, or nil.
function Records.Cap(list, max)
	local floor
	while #list > max do
		local drop = 1
		for i, r in ipairs(list) do
			if (r.at or 0) < (list[drop].at or 0) then drop = i end
		end
		floor = math.max(floor or 0, list[drop].at or 0)
		table.remove(list, drop)
	end
	return floor
end

--- Appends a record and keeps the list under `max`, oldest first out.
function Records.Push(list, record, max)
	list[#list + 1] = record
	Records.Cap(list, max)
	return record
end

--- Sorts `list` newest first by `field` ("at" unless named). Records of one moment (a whole bank visit has one time,
--- and the game's logs count in hours) keep a fixed order: the one recorded later first, or, with `asGiven`, the
--- order they came in. table.sort alone may deal equal times differently whenever a record is added.
function Records.NewestFirst(list, field, asGiven)
	field = field or "at"
	local place = {}
	for i, r in ipairs(list) do place[r] = i end
	table.sort(list, function(a, b)
		local x, y = a[field] or 0, b[field] or 0
		if x ~= y then return x > y end
		if asGiven then return place[a] < place[b] end
		return place[a] > place[b]
	end)
	return list
end

--- Puts the lines of ONE log, `lines[from]` to the last, oldest first. The ages at its two ends say which way the
--- client gave them (as Roster/EventLog.lua does); a log of one age is left as it came.
function Records.OldestFirst(lines, from)
	local i, j = from or 1, #lines
	if j <= i or lines[i].age >= lines[j].age then return lines end
	while i < j do
		lines[i], lines[j] = lines[j], lines[i]
		i, j = i + 1, j - 1
	end
	return lines
end

--- Whether a record and a log line can be one line of which one side lacks a name the other has: no name that both
--- have differs. `names` are the fields a name is kept in.
local function Completes(r, x, names)
	local lacking = false
	for _, f in ipairs(names) do
		local a, b = r[f] or "", x[f] or ""
		if a == "" or b == "" then
			lacking = lacking or a ~= b
		elseif a:lower() ~= b:lower() then
			return false
		end
	end
	return lacking
end

local function FillNames(r, x, names)
	for _, f in ipairs(names) do
		if (r[f] or "") == "" then r[f] = x[f] end
	end
end

--- Which of its names a record has, as text.
local function Known(r, names)
	local out = ""
	for _, f in ipairs(names) do out = out .. ((r[f] or "") == "" and "-" or "+") end
	return out
end

--- Joins the lines recorded twice before RecordLog knew `names` (once without a name, once with it): the first record
--- stays, in its place, with every name. It takes one copy of each kind (no name, the first, the second, both): two
--- alike copies were two lines. When they were read does not tell (the client can answer twice in one second). Once for
--- a saved list.
function Records.JoinNameless(store, listKey, keyOf, names)
	local mark = listKey .. "Joined"
	if store[mark] then return 0 end
	store[mark] = true
	local kept, byKey, copies, joined = {}, {}, {}, 0
	local _, slack = Records.LogAge()
	for _, r in ipairs(store[listKey]) do
		local k, known = keyOf(r, true), Known(r, names)
		local same = byKey[k] or {}
		byKey[k] = same
		local best, bestGap
		for _, o in ipairs(same) do
			local gap = math.abs((o.at or 0) - (r.at or 0))
			if gap <= slack and not copies[o][known] and Completes(o, r, names) and (best == nil or gap < bestGap) then
				best, bestGap = o, gap
			end
		end
		if best then
			FillNames(best, r, names)
			copies[best][known] = true
			joined = joined + 1
		else
			kept[#kept + 1] = r
			same[#same + 1] = r
			copies[r] = { [known] = true }
		end
	end
	store[listKey] = kept
	return joined
end

--- Records the log lines not recorded yet.
---
--- `store` holds the list at store[listKey] and its floor at store[floorKey].
--- `lines` are read now, oldest first (Records.OldestFirst), each with `age` and `slack` (Records.LogAge). `keyOf`
--- gives what a line says (the same for a record and the line it came from; without its names when its second
--- argument is true). The client gives a line without a name it has not looked up yet, and with it at a later read:
--- `names`, the fields a name is kept in, makes the two one line, and fills the name in. (2026-12-22: 613 of the guild
--- lead's 1,500 saved events lacked a name, and 578 of those were there a second time with it.)
--- `make` turns a line into a record. Each record gets `at` (when, worked out
--- from how long ago) and `seen` (when first read). Returns how many were new.
function Records.RecordLog(store, listKey, floorKey, max, lines, now, keyOf, make, names)
	local list = store[listKey]
	local byKey = {}
	for _, r in ipairs(list) do
		local k = keyOf(r)
		local same = byKey[k] or {}
		same[#same + 1] = r
		byKey[k] = same
	end
	local seen = {}
	for i, x in ipairs(lines) do seen[i] = { x = x, at = now - x.age, i = i } end
	-- Oldest first, each taking the closest record not yet taken. Lines of one hour stay in the log's order.
	table.sort(seen, function(a, b)
		if a.at ~= b.at then return a.at < b.at end
		return a.i < b.i
	end)
	local taken, added = {}, 0
	local floor = store[floorKey]
	local found = {}
	for _, s in ipairs(seen) do
		local best, bestGap
		for _, r in ipairs(byKey[keyOf(s.x)] or {}) do
			local gap = math.abs((r.at or 0) - s.at)
			if not taken[r] and gap <= s.x.slack and (best == nil or gap < bestGap) then
				best, bestGap = r, gap
			end
		end
		if best then
			taken[best] = true
			found[s] = true
		end
	end
	-- Then the lines that say more, or less, than their record: after the exact ones, so none loses its record.
	local bare = {}
	for _, r in ipairs(names and list or {}) do
		if not taken[r] then
			local k = keyOf(r, true)
			bare[k] = bare[k] or {}
			table.insert(bare[k], r)
		end
	end
	for _, s in ipairs(seen) do
		local best, bestGap
		for _, r in ipairs(not found[s] and names and bare[keyOf(s.x, true)] or {}) do
			local gap = math.abs((r.at or 0) - s.at)
			if not taken[r] and gap <= s.x.slack and Completes(r, s.x, names) and (best == nil or gap < bestGap) then
				best, bestGap = r, gap
			end
		end
		-- A line at or before the floor was dropped by the cap and is still in the log.
		local dropped = floor ~= nil and s.at <= floor + s.x.slack
		if best then
			taken[best] = true
			FillNames(best, s.x, names)
		elseif not found[s] and not dropped then
			local r = make(s.x)
			r.at, r.seen = s.at, now
			list[#list + 1] = r
			taken[r] = true
			added = added + 1
		end
	end
	if added > 0 then
		local dropped = Records.Cap(list, max)
		if dropped then store[floorKey] = math.max(store[floorKey] or 0, dropped) end
	end
	return added
end

--- Every word of `words` (case ignored, accented and Cyrillic letters too) is somewhere in `hay`. No words: true.
function Records.Matches(hay, words)
	if not words or words == "" then return true end
	hay = GK.Text.Lower(hay or "")
	for w in GK.Text.Lower(words):gmatch("%S+") do
		if not hay:find(w, 1, true) then return false end
	end
	return true
end

--- An item link's name, "[Linen Cloth]" -> "Linen Cloth"; anything else as it is.
function Records.ItemName(link)
	if type(link) ~= "string" then return "" end
	return link:match("%[(.-)%]") or link
end

--- An item link's id ("item:2589:..." -> "2589"), or the link itself.
function Records.ItemKey(link)
	if type(link) ~= "string" then return nil end
	return link:match("item:(%d+)") or link
end

--- An item link without what depends on who reads it: after the eighth value of "item:..." come the reader's own level
--- and specialisation, so the same log line has another link at the next level. The item's id where there is no more.
function Records.LinkKey(link)
	if type(link) ~= "string" then return "" end
	local values = link:match("item:([%-%d:]+)")
	if not values then return link end
	local kept = {}
	for v in (values .. ":"):gmatch("([^:]*):") do
		kept[#kept + 1] = v
		if #kept == 8 then break end
	end
	while kept[#kept] == "" do kept[#kept] = nil end
	return "item:" .. table.concat(kept, ":")
end

--- Binds GK.API[name] to the first of `paths` this client has, and leaves it unbound (nil) when it has none:
--- a missing API is then skipped by its caller, where GK.BindAPI would say "missing" once in chat. For the
--- records' optional reads, which a client without them simply does not keep.
function Records.BindIfPresent(name, paths, fallback)
	local resolve = GK.Lib and GK.Lib.Addon and GK.Lib.Addon.Resolve
	for _, path in ipairs(paths) do
		if resolve and resolve(path) then
			GK.BindAPI(name, { path }, fallback)
			return true
		end
	end
	return false
end

--- True while the client is in combat lockdown. Nothing here reads the guild in combat: a read of the message of
--- the day in combat was reported as taint on 2026-11-29 (Roster/Motd.lua's header), so the watchers wait for
--- PLAYER_REGEN_ENABLED instead.
function Records.InCombat()
	return GK.API.InCombatLockdown and GK.API.InCombatLockdown() == true or false
end

--- The guild this character is in, as the core keys it ("Blades of Law-Normal"), or nil.
function Records.GuildKey()
	return GK.Ledger and GK.Ledger.GuildKey and GK.Ledger.GuildKey() or nil
end

--- A per-guild table under root.guilds, made when first asked for; nil when not in a guild.
function Records.Bucket(root, guildKey, fill)
	guildKey = guildKey or Records.GuildKey()
	if not (root and guildKey) then return nil end
	root.guilds = root.guilds or {}
	local b = root.guilds[guildKey]
	if type(b) ~= "table" then
		b = {}
		root.guilds[guildKey] = b
	end
	if fill then fill(b) end
	return b
end
