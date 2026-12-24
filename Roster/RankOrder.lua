select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Roster/RankOrder.lua" -- stamp
-- RankOrder.lua
-- Layer: roster. What a stored rank number means when the guild's ranks change.
--
-- The client numbers ranks by their place (0 is the guild master), and GuildKeeper stored those numbers. On 23 Dec 2026
-- the guild master added a rank, Warden, in the middle: every rank below it moved down one number, and each of his six
-- rules then acted one rank too high ("Remove Familiars" chose Neophytes). task:wow-guild-helper-addons:step-10.
--
-- NOW A RULE SET KNOWS THE ORDER ITS NUMBERS BELONG TO: `store.order`, the rank names by index (0-based). While that is
-- not the guild's order at this moment the rules propose nobody (Rules.For). RankOrder.Check then writes every number
-- again by the rank's NAME, which the client keeps with the rank and its members when it moves.
--
-- NEVER A GUESS. A name that is gone is a rename only when the members who held the old name are the ones who hold the
-- new one. Otherwise the rule is HELD (`rule.lost`: the names it was written for): it proposes nobody until its rank is
-- picked, or a rank of that name is there again. A held rule's numbers are ones no member has, so an older GuildKeeper
-- that reads the same saved file finds nobody either.
--
-- Rules written before this version have no order. Where the guild's own records show an older order (GuildWatch's rank
-- log, the ranks of members who left), the rules wait, and the Roster Rules page offers the repair with one press.
--
-- ON THE WIRE a rule set travels by rank name with the sender's whole rank order (RankOrder.Wire). It is given numbers
-- only where the guild's ranks are that same order; until they are, it waits (`store.pending`) and proposes nobody.

local _, GK = ...
local L = GK.L

local RankOrder = GK.NewModule("RankOrder")

local LOST = 99                    -- a held rule's source rank: no member has it (the client allows ten ranks)
local GROUP_GAP = 6 * 3600         -- rank changes closer together than this are one piece of work
local WITNESSES = 12               -- members remembered per rank, to recognise a rename
local WITNESS_AGE = 600
RankOrder.LOST = LOST
RankOrder.THRESHOLDS = { "roster.trustRank", "pipeline.welcomeOfficerRank" }
RankOrder.FILTERS = { "ui.filterDemote", "ui.filterRemove", "ui.filterPromote" }

local function Copy(v) return GK.Schema.Copy(v) end

-- ---------------------------------------------------------------------------
-- Orders
-- ---------------------------------------------------------------------------

--- The guild's rank names now, by 0-based index, or nil while the client does not know them all.
function RankOrder.Live()
	local ok, n = pcall(GK.API.GuildControlGetNumRanks)
	n = ok and tonumber(n) or 0
	if n < 1 then return nil end
	local names = {}
	for i = 1, n do
		local named, name = pcall(GK.API.GuildControlGetRankName, i)
		if not named or type(name) ~= "string" or name == "" then return nil end
		names[i - 1] = name
	end
	return names
end

--- Equal in value, tables compared through (an order, a set of ranks, a list of rules).
local function Same(a, b)
	if a == b then return true end
	if type(a) ~= "table" or type(b) ~= "table" then return false end
	for i, v in pairs(a) do if not Same(v, b[i]) then return false end end
	for i in pairs(b) do if a[i] == nil then return false end end
	return true
end
RankOrder.Same = Same

--- name -> index; false for a name two ranks share.
local function Index(names)
	local out = {}
	for i, name in pairs(names or {}) do
		if out[name] == nil then out[name] = i else out[name] = false end
	end
	return out
end
RankOrder.Index = Index

local function Bucket(guildKey) return GK.Ledger.Bucket(guildKey or GK.Ledger.GuildKey()) end
local function StoreOf(guildKey)
	local bucket = Bucket(guildKey)
	return bucket and bucket.rules or nil
end

-- ---------------------------------------------------------------------------
-- A rule by name, and back
-- ---------------------------------------------------------------------------

--- A rule with its ranks by name: `from` (sorted names, nil for every rank) and `to`.
local function Named(rule, names)
	local out = Copy(rule)
	out.ranks, out.toRank, out.lost = nil, nil, nil
	if rule.lost then
		out.from, out.to, out.ask = Copy(rule.lost.from), rule.lost.to, rule.lost.ask
		return out
	end
	local function Name(i) return names[i] or ("#" .. tostring(i)) end
	if rule.ranks then   -- (an empty set matches nobody, and stays one; nil is every rank)
		out.from = {}
		for i, on in pairs(rule.ranks) do if on then out.from[#out.from + 1] = Name(i) end end
		table.sort(out.from)
	end
	if rule.toRank then out.to = Name(rule.toRank) end
	return out
end

--- A named rule with the numbers of `index` (Index of an order), or held when a rank it names is not there.
local function Numbered(named, index)
	local out = Copy(named)
	local from, to, ask = out.from, out.to, out.ask
	out.from, out.to, out.ask, out.lost = nil, nil, nil, nil
	local missing, ranks = {}, from and {} or nil
	for _, name in ipairs(from or {}) do
		if index[name] then ranks[index[name]] = true else missing[#missing + 1] = name end
	end
	if to and not index[to] then missing[#missing + 1] = to end
	out.ranks, out.toRank = ranks, to and index[to] or nil
	if #missing == 0 and not ask and (not (from or to) or GK.Rules.Check(out)) then return out end
	out.lost = { from = from, to = to, missing = missing, ask = ask }
	out.ranks = { [LOST] = true }
	out.toRank = to and (out.action == "demote" and LOST + 1 or LOST - 1) or nil
	return out
end

-- ---------------------------------------------------------------------------
-- A whole rule set
-- ---------------------------------------------------------------------------

local function EachList(store, fn)
	if type(store.list) == "table" then fn(store.list) end
	if type(store.ladder) == "table" and type(store.ladder.before) == "table" then fn(store.ladder.before) end
end

--- Writes a rule set's numbers again: from the order `names` to the order `live`. `renames` (old name -> new name) and
--- `doubted` (name -> true: its members say it is another rank now) come from what the members show. Returns the rules
--- newly held, and whether anything moved.
local function Renumber(store, names, live, renames, doubted)
	local index, held, moved = Index(live), {}, false
	renames, doubted = renames or {}, doubted or {}
	local function New(name) return renames[name] or name end
	local function Doubt(named)
		if named.to and doubted[named.to] then return true end
		for _, name in ipairs(named.from or {}) do if doubted[name] then return true end end
		return named.ask
	end
	EachList(store, function(list)
		for i, rule in ipairs(list) do
			local named = Named(rule, names)
			named.ask = Doubt(named)
			if named.to then named.to = New(named.to) end
			for k, name in ipairs(named.from or {}) do named.from[k] = New(name) end
			if named.from then table.sort(named.from) end
			local new = Numbered(named, index)
			if new.lost and not rule.lost and list == store.list then held[#held + 1] = new end
			if not Same(new.ranks or {}, rule.ranks or {}) or new.toRank ~= rule.toRank then moved = true end
			list[i] = new
		end
	end)
	-- the ranks never removed: one that is gone keeps every removal waiting, since whom it protected is not known
	local exempt, gone = {}, {}
	local function Protect(name)
		name = New(name)
		if index[name] and not doubted[name] then exempt[index[name]] = true else gone[#gone + 1] = name end
	end
	for i, on in pairs(store.exemptRanks or {}) do if on then Protect(names[i] or ("#" .. tostring(i))) end end
	for _, name in ipairs(store.exemptLost or {}) do Protect(name) end
	if not Same(exempt, store.exemptRanks or {}) then moved = true end
	table.sort(gone)
	store.exemptRanks, store.exemptLost = exempt, #gone > 0 and gone or nil
	store.order = live
	return held, moved
end

--- Whether a rule set names any rank at all.
local function NamesRanks(store)
	local any = next(store.exemptRanks or {}) ~= nil
	EachList(store, function(list)
		for _, rule in ipairs(list) do if rule.toRank or (rule.ranks and next(rule.ranks)) then any = true end end
	end)
	return any
end

--- My own rank number, or nil while the roster is not read.
local function Me()
	local me = GK.Share and GK.Share.Me and GK.Share.Me()
	local m = me and GK.Net and GK.Net.Member(me)
	return m and tonumber(m.rankIndex) or nil
end

--- A rule set as it travels: every rank by name, with the whole order the names are of. Nil while its own numbers are
--- not settled. One taken from another computer and not changed here goes back out as it came (`store.sent`), but for the guild master's: his go out with the ranks of now,
--- also those he took as an officer.
function RankOrder.Wire(store)
	if type(store) ~= "table" then return nil end
	if store.sent and (store.pending or Me() ~= 0) then return Copy(store.sent) end
	if store.ask or not (store.order or not NamesRanks(store)) then return nil end
	local order = store.order or {}
	local out = { list = {}, nextId = store.nextId, exemptNames = Copy(store.exemptNames or {}), exempt = {}, order = {} }
	for i = 0, #order do out.order[i + 1] = order[i] end
	for i, rule in ipairs(store.list or {}) do out.list[i] = Named(rule, order) end
	for i, on in pairs(store.exemptRanks or {}) do
		if on then out.exempt[#out.exempt + 1] = order[i] or ("#" .. tostring(i)) end
	end
	for _, name in ipairs(store.exemptLost or {}) do out.exempt[#out.exempt + 1] = name end
	table.sort(out.exempt)
	if type(store.ladder) == "table" then
		out.ladder = Copy(store.ladder)
		out.ladder.before = {}
		for i, rule in ipairs(store.ladder.before or {}) do out.ladder.before[i] = Named(rule, order) end
	end
	return out
end

--- The rank order a rule set was sent with, 0-based, or nil.
local function SentOrder(wire)
	if type(wire.order) ~= "table" or #wire.order == 0 then return nil end
	local out = {}
	for i, name in ipairs(wire.order) do out[i - 1] = tostring(name) end
	return out
end

local function List(v) return type(v) == "table" and v or {} end

--- Whether a rule set that travelled names a rank.
local function WireNamesRanks(wire)
	if #List(wire.exempt) > 0 then return true end
	for _, list in ipairs({ List(wire.list), List(List(wire.ladder).before) }) do
		for _, named in ipairs(list) do if type(named) == "table" and (named.from or named.to) then return true end end
	end
	return false
end

--- A rule set that travelled (Wire) with the numbers of the order `names`.
local function WithNumbers(wire, names)
	local index = Index(names)
	local function Rules(list)
		local out = {}
		for _, named in ipairs(List(list)) do
			if type(named) == "table" then
				local rule = Copy(named)
				rule.ranks, rule.toRank = nil, nil   -- never a number from another computer
				out[#out + 1] = Numbered(rule, index)
			end
		end
		return out
	end
	local store = { list = Rules(wire.list), nextId = tonumber(wire.nextId) or 1, exemptRanks = {},
		exemptNames = Copy(List(wire.exemptNames)), order = names }
	local gone = {}
	for _, name in ipairs(List(wire.exempt)) do
		if index[name] then store.exemptRanks[index[name]] = true else gone[#gone + 1] = name end
	end
	store.exemptLost = #gone > 0 and gone or nil
	if type(wire.ladder) == "table" then
		store.ladder = Copy(wire.ladder)
		store.ladder.before = Rules(wire.ladder.before)
	end
	return store
end

--- A rule set from another computer, for use here. Used only when the guild's ranks here are the very order it was sent
--- with: a name may have been given to another rank between the two. Else it waits, and Check looks again whenever the
--- ranks change (each computer hears of a change within seconds of the others, and the guild master pushes anew).
function RankOrder.Unwire(wire)
	local live, sent = RankOrder.Live(), SentOrder(wire)
	if WireNamesRanks(wire) and not (live and sent and Same(sent, live)) then
		return { list = {}, nextId = tonumber(wire.nextId) or 1, exemptRanks = {}, exemptNames = Copy(List(wire.exemptNames)),
			order = live or {}, pending = #List(wire.list), sent = Copy(wire) }
	end
	local store = WithNumbers(wire, live or {})
	store.sent = Copy(wire)
	return store
end

--- This GuildKeeper's own rules put back after a guildmate's push was withdrawn. They are his to decide about, so none
--- is dropped: `data` is what RosterSetup.Collect gave when the push was taken. Written under other ranks than the
--- guild has now, they are asked about.
function RankOrder.Restored(data)
	local live = RankOrder.Live()
	local store
	if type(data.ranked) == "table" then
		local order = SentOrder(data.ranked)
		store = WithNumbers(data.ranked, order or live or {})
		if order and not (live and Same(order, live)) then
			store.order = nil
			store.ask = { names = order, live = live or order }
		end
	else
		store = Copy(type(data.own) == "table" and data.own or data.rules)
		store.list, store.nextId = List(store.list), tonumber(store.nextId) or 1
		store.exemptRanks, store.exemptNames = List(store.exemptRanks), List(store.exemptNames)
	end
	return store
end

-- ---------------------------------------------------------------------------
-- What the members show
-- ---------------------------------------------------------------------------

--- The roster now: { member name -> rank name }, how many, and whether every rank name is one of `live` (a roster read
--- before the ranks arrived still has the old names).
local function Roster(live)
	local out, n, fresh, index = {}, 0, true, Index(live)
	local ok, total = pcall(GK.API.GetNumGuildMembers)
	for i = 1, ok and tonumber(total) or 0 do
		local name, rankName = GK.API.GetGuildRosterInfo(i)
		if type(name) == "string" and type(rankName) == "string" and rankName ~= "" then
			out[name], n = rankName, n + 1
			if index[rankName] == nil then fresh = false end
		end
	end
	return out, n, fresh
end

local function Witnesses(roster)
	local names, out = {}, {}
	for name in pairs(roster) do names[#names + 1] = name end
	table.sort(names)
	for _, name in ipairs(names) do
		local rank = roster[name]
		out[rank] = out[rank] or {}
		if #out[rank] < WITNESSES then table.insert(out[rank], name) end
	end
	return out
end

--- What the remembered members of a rank hold now: { rank name -> how many }, and how many are still here.
local function Tally(seen, name, roster)
	local tally, present = {}, 0
	for _, member in ipairs(seen.witness and seen.witness[name] or {}) do
		local now = roster[member]
		if now then tally[now], present = (tally[now] or 0) + 1, present + 1 end
	end
	return tally, present
end

--- The renames the members prove, and the names they contradict: those who held the name now hold another.
local function Evidence(seen, live, roster)
	local was, now = Index(seen.names), Index(live)
	local renames, doubted, claimed = {}, {}, {}
	for name, index in pairs(was) do
		local tally, present = Tally(seen, name, roster)
		if now[name] == nil then
			local new, count, several
			for rank, n in pairs(tally) do
				if was[rank] == nil and now[rank] then
					several, new, count = new ~= nil, rank, n
				end
			end
			if new and not several and count * 2 >= present and (count >= 2 or #(seen.witness[name] or {}) == 1) then
				renames[name] = new
				claimed[new] = (claimed[new] or 0) + 1
			end
		elseif index and present > 0 then
			-- the name is still there. Do those who held it hold it? A name taken from one rank and given to another
			-- (Neophyte renamed Familiar, and Familiar renamed Initiate) would move a rule to other members.
			if (tally[name] or 0) == 0 then doubted[name] = true end
			for rank, n in pairs(tally) do if rank ~= name and n * 2 > present then doubted[name] = true end end
		end
	end
	for old, new in pairs(renames) do if claimed[new] > 1 then renames[old] = nil end end
	return renames, doubted
end

-- ---------------------------------------------------------------------------
-- The order before, for what was stored without one
-- ---------------------------------------------------------------------------

--- The order before the last piece of work on the ranks, from the guild lead's rank log, or nil. The log must lead to
--- the order now, line by line; else it is not used.
local function FromLog(live)
	local watch = GK.GuildWatch
	local ok, b = pcall(function() return watch and watch.Bucket and watch.Bucket() end)
	local log = ok and type(b) == "table" and type(b.log) == "table" and b.log.ranks
	if type(log) ~= "table" then return nil end
	local names, last = {}, nil
	for i, name in pairs(live) do names[i] = name end
	for i = #log, 1, -1 do
		local e = log[i]
		if type(e) ~= "table" or type(e.rank) ~= "number" then return nil end
		if e.from ~= e.to then
			if last and last - (tonumber(e.at) or 0) > GROUP_GAP then break end
			if names[e.rank - 1] ~= e.to then return nil end
			names[e.rank - 1] = e.from
			last = tonumber(e.at) or 0
		end
	end
	if not last or Same(names, live) then return nil end
	return names
end

--- The rank names by index as the members' records have them, of those who left or of those still here. `mixed`: an
--- index whose records do not agree.
local function FromRecords(guildKey, left)
	local tally, names, mixed = {}, {}, {}
	for _, m in pairs(GK.Census and GK.Census.Members(guildKey) or {}) do
		if type(m) == "table" and (m.left and true or false) == left and type(m.rankIndex) == "number" and (m.rankName or "") ~= "" then
			local t = tally[m.rankIndex] or {}
			tally[m.rankIndex] = t
			t[m.rankName] = (t[m.rankName] or 0) + 1
		end
	end
	for index, t in pairs(tally) do
		local best, count, all = nil, 0, 0
		for name, n in pairs(t) do
			all = all + n
			if n > count then best, count = name, n end
		end
		if count * 3 >= all * 2 then names[index] = best else mixed[index] = true end
	end
	return names, mixed
end

--- Before the roster is first read into the records under this version (Census.Sweep): the order they show is kept, for
--- ranks that changed while the player was away. Kept until the rules are settled (Check).
function RankOrder.BeforeSweep(guildKey)
	local bucket = Bucket(guildKey)
	if not bucket or bucket.rankOrder or bucket.rankRecords then return end
	local names = FromRecords(guildKey, false)
	if next(names) then bucket.rankRecords = names end
end

--- The order the records of the members here had before that read, when a rank of now had another number in it.
local function FromPresent(live, index, guildKey)
	local bucket = Bucket(guildKey)
	local names = bucket and bucket.rankRecords or FromRecords(guildKey, false)
	for i, name in pairs(names) do if live[i] ~= name and index[name] then return names end end
	return nil
end

--- The moments at which GuildKeeper before 0.18.0 dated a whole rank's members because their rank got another number:
--- three or more records of the same second whose number moved. { [rankSince] = true }, and whether that was
--- most of a rank as it is now. `names`: the older order, when known: then only a move that kept the rank's name counts.
local function MassMoves(guildKey, names)
	local count, moments, current, size = {}, {}, false, {}
	local function Moved(m)
		return type(m) == "table" and type(m.rankWas) == "number" and type(m.rankIndex) == "number" and m.rankWas ~= m.rankIndex
			and m.rankFrom == GK.Census.KNOWN and type(m.rankSince) == "number"
			and (names == nil or names[m.rankWas] == m.rankName)
	end
	-- the same step for one rank's members: promotions of one evening do not share the second, the step and the rank
	local function Key(m) return m.rankSince .. ":" .. m.rankWas .. ":" .. m.rankIndex .. ":" .. tostring(m.rankName) end
	local members = GK.Census and GK.Census.Members(guildKey) or {}
	for _, m in pairs(members) do
		if Moved(m) then count[Key(m)] = (count[Key(m)] or 0) + 1 end
		if type(m) == "table" and not m.left and m.rankName then size[m.rankName] = (size[m.rankName] or 0) + 1 end
	end
	for _, m in pairs(members) do
		if Moved(m) and count[Key(m)] >= 3 then
			moments[m.rankSince] = true
			-- (most of a rank: three members promoted together are three members, not a rank with another number)
			if not m.left and count[Key(m)] * 2 > (size[m.rankName] or 0) then current = true end
		end
	end
	return moments, current
end

--- The older order the guild's records show, as far as they show it: names by index, or nil when nothing says the
--- numbers ever meant something else. Second: true when the records do not agree, so no repair can be offered.
function RankOrder.Older(live, guildKey)
	local index = Index(live)
	local log, present = FromLog(live), FromPresent(live, index, guildKey)
	local left, mixed = FromRecords(guildKey, true)
	local differs, unsure = false, false
	local names = {}
	for i = 0, LOST do
		local a, b = log and log[i] or present and present[i], left[i]
		-- only a name the guild still has, at another place, shows that the numbers moved
		local moved = a and index[a] and index[a] ~= i
		local movedLeft = b and index[b] and index[b] ~= i
		names[i] = a or b
		if moved or movedLeft then differs = true end
		if a and movedLeft and b ~= a then unsure = true end
		if log and present and present[i] and present[i] ~= a then unsure = true end
		if not a and mixed[i] then unsure = true end
	end
	if differs then return names, unsure end
	-- nothing names the older order, but a whole rank's members changed number in the same second
	local _, mass = MassMoves(guildKey)
	if mass then return {}, true end
	return nil, false
end

-- ---------------------------------------------------------------------------
-- Settings that hold a rank number
-- ---------------------------------------------------------------------------

--- Moves the two "this rank and above" settings and the member pages' rank filters from the order `names` to `live`.
--- `labels`: the value each setting had when `names` was the order; one changed since is left as it is. Returns the
--- settings moved, as { path, from, to } by name.
local function MoveSettings(names, live, renames, labels)
	local index, moved = Index(live), {}
	local function Now(i)
		local name = names[i]
		name = name and (renames and renames[name] or name)
		return name and index[name] or nil
	end
	for _, path in ipairs(RankOrder.THRESHOLDS) do
		local value = tonumber(GK.Config.Get(path))
		local label = labels and labels[path]
		if value and names[value] and (not labels or label == value) then
			local to = Now(value)
			-- the rank itself is gone: the next rank above it that is still there, so nobody is trusted anew
			local i = value - 1
			while not to and i >= 0 do to, i = Now(i), i - 1 end
			if to and to ~= value and GK.Config.Set(path, to) then
				moved[#moved + 1] = { path = path, from = names[value], to = live[to] }
			end
		end
	end
	for _, path in ipairs(RankOrder.FILTERS) do
		local text = GK.Config.Get(path)
		if type(text) == "string" and text:find("r=", 1, true) and GK.Demote and GK.Demote.ParseFilter then
			local filter = GK.Demote.ParseFilter(text)
			local ranks = {}
			for i in pairs(filter.ranks) do local to = Now(i) if to then ranks[to] = true end end
			filter.ranks = ranks
			GK.Config.Set(path, GK.Demote.FormatFilter(filter))
		end
	end
	return moved
end

local function Labels()
	local out = {}
	for _, path in ipairs(RankOrder.THRESHOLDS) do out[path] = tonumber(GK.Config.Get(path)) end
	return out
end

-- ---------------------------------------------------------------------------
-- Dates a renumbering wrote
-- ---------------------------------------------------------------------------

--- Before this version a member whose rank only got another number was dated as if promoted or demoted that moment. The
--- older date is gone from the record, so the false one becomes what it truly is, "at this rank at least since then"
--- (Census.SINCE), which the game's own guild log may correct; the lines "from Familiar to Familiar" leave the log.
--- Returns the records and the lines.
function RankOrder.MendDates(names, guildKey)
	local dates, lines = 0, 0
	-- only a date of the second in which a whole rank was dated: a member moved by hand on another moment keeps theirs
	local moments = MassMoves(guildKey, names)
	for _, m in pairs(GK.Census and GK.Census.Members(guildKey) or {}) do
		if type(m) == "table" and m.rankWas ~= nil and m.rankFrom == GK.Census.KNOWN and m.rankWas ~= m.rankIndex
			and moments[m.rankSince] and names[m.rankWas] == m.rankName then
			m.rankFrom, m.rankWas = GK.Census.SINCE, nil
			dates = dates + 1
		end
	end
	local watch = GK.GuildWatch
	local ok, b = pcall(function() return watch and watch.Bucket and watch.Bucket() end)
	local log = ok and type(b) == "table" and type(b.log) == "table" and b.log.rank
	if type(log) ~= "table" then return dates, lines end
	for i = #log, 1, -1 do
		local e = log[i]
		if type(e) == "table" and e.from ~= nil and e.from == e.to then
			table.remove(log, i)
			lines = lines + 1
		end
	end
	return dates, lines
end

-- ---------------------------------------------------------------------------
-- The check
-- ---------------------------------------------------------------------------

--- The rules mean something else than a moment ago: every page looks again, and the pushes are compared anew.
local function Announce()
	GK.Rules.Replaced()
	if GK.Sync and GK.Sync.Touch then GK.Sync.Touch("settings") end
end

local RULE_SETUPS = { "gk.setup.roster", "gk.setup.kicker", "gk.setup.promoter" }

--- Whether the rules here are another computer's: a helper's setup, or exactly what a push gave (`state.own`: what each
--- taken push set). Nil while my own rank is not known. Rules that differ from the push are this GuildKeeper's own: a
--- push refused for its history was marked taken all the same before 0.18.0.
local function CameFromElsewhere(store)
	if GK.Helper and GK.Helper.Active and GK.Helper.Active() then return true end
	local saved = GK.db and GK.db.courier
	local state = type(saved) == "table" and List(List(saved.guilds)[GK.Ledger.GuildKey()]) or {}
	for _, id in ipairs(RULE_SETUPS) do
		if List(state.applied)[id] then
			local me = Me()
			if me == nil then return nil end
			for _, kept in pairs(List(List(state.own)[id])) do
				local pushed = List(List(List(kept).t).rules).list
				if me ~= 0 and type(pushed) == "table" and Same(pushed, store.list) then return true end
			end
		end
	end
	return false
end

--- Whether a rule's own words name exactly the ranks it acts on when its numbers mean `order` ("Remove Familiars" on the
--- Familiars, "Adept to Knight" from Adept to Knight), and no other rank of the guild, now or before. Second: the ranks
--- its words name, by name.
local function Says(rule, order, words)
	local text, at = tostring(rule.name or ""):lower(), {}
	for _, name in ipairs(words) do   -- the longest first: "Knight Captain" is not "Knight"
		local i, j = text:find(name:lower(), 1, true)
		if i then
			at[name] = i
			text = text:sub(1, i - 1) .. string.rep("\1", j - i + 1) .. text:sub(j + 1)
		end
	end
	local to = rule.toRank and order[rule.toRank]
	if rule.toRank and not (to and at[to]) then return false, at end
	local meant = {}
	if to then meant[to] = true end
	for i, on in pairs(rule.ranks or {}) do
		local name = on and order[i]
		if on and not (name and at[name] and name ~= to and (not to or at[name] < at[to])) then return false, at end
		if on then meant[name] = true end
	end
	for name in pairs(at) do if not meant[name] then return false, at end end
	return true, at
end

--- Whether he has already set the rules right by hand after the ranks changed: each rule names in its own words the very
--- ranks its numbers have now, or names none and has only ranks whose number never moved. One that does not leaves it to
--- him (the offer). Two different ranks that moved must be named between them: one alone may be an ordinary word ("Remove
--- inactive members" in a guild with a rank Member).
--- `names`: the older order, or nil when the records do not agree on it.
local function SetRight(store, live, names)
	local words, known = {}, {}
	for _, order in ipairs({ live, names or {} }) do
		for _, name in pairs(order) do
			if not known[name] then known[name], words[#words + 1] = true, name end
		end
	end
	table.sort(words, function(a, b) if #a ~= #b then return #a > #b end return a < b end)
	local function Still(i) return names ~= nil and names[i] ~= nil and names[i] == live[i] end
	local function Stayed(rule)
		if rule.toRank and not Still(rule.toRank) then return false end
		for i, on in pairs(rule.ranks or {}) do if on and not Still(i) then return false end end
		return true
	end
	for i, on in pairs(store.exemptRanks or {}) do if on and not Still(i) then return false end end
	local named, count = {}, 0
	for _, rule in ipairs(store.list or {}) do
		local says, at = Says(rule, live, words)
		if not says and (next(at) or not Stayed(rule)) then return false end
		for i, name in pairs(says and live or {}) do
			if at[name] and not named[name] and not Still(i) then named[name], count = true, count + 1 end
		end
	end
	if count == 1 or (count == 0 and names == nil) then return false end
	-- the rules an undo of the ladder puts back were written before: by the older order where their words say so, else held
	local before = type(store.ladder) == "table" and List(store.ladder.before) or {}
	for i, rule in ipairs(before) do
		local says, at = Says(rule, live, words)
		if not says and (next(at) or not Stayed(rule)) then
			local old = names and Says(rule, names, words)
			local byName = Named(rule, old and names or live)
			byName.ask = not old and true or nil
			before[i] = Numbered(byName, Index(live))
		end
	end
	return true
end

--- A push by number that an officer holds, once settled here: what the courier remembers as "the pushed value" becomes
--- the same set as it is kept now, so that a withdrawal still finds it and gives this officer's own rules back.
local function KeepAsPushed(store, was)
	local saved = GK.db and GK.db.courier
	local state = type(saved) == "table" and List(List(saved.guilds)[GK.Ledger.GuildKey()]) or {}
	local wire
	for _, id in ipairs(RULE_SETUPS) do
		for _, kept in pairs(List(List(state.own)[id])) do
			local pushed = List(kept).t
			if type(pushed) == "table" and Same(List(pushed.rules).list, was) then
				wire = wire or RankOrder.Wire(store)
				pushed.ranked = Copy(wire)
				pushed.rules = { list = {}, nextId = store.nextId, exemptRanks = {}, exemptNames = Copy(store.exemptNames or {}) }
			end
		end
	end
	store.sent = wire
end

--- Rules stored without an order (written before this version): settled when nothing says their numbers moved; put away
--- for the guild master's rules by name when they came from another computer; else held for one press. Rules that say
--- their ranks in their own titles, and rightly (SetRight), are used on in every case.
local function SettleOld(store, live, guildKey)
	if not NamesRanks(store) then
		store.order = live
		return
	end
	local elsewhere = CameFromElsewhere(store)
	if elsewhere == nil then return end   -- my own rank is not read yet: looked at again with the roster
	local names, unsure = RankOrder.Older(live, guildKey)
	-- right by their own words: used on, also an officer's, so that no evening is lost until both have this version
	if (names or elsewhere) and SetRight(store, live, not unsure and names or nil) then
		store.order = live
		if elsewhere then KeepAsPushed(store, store.list) end
		return
	end
	if elsewhere then
		local was = store.list
		store.unlabelled = #store.list > 0 and #store.list or nil
		store.list, store.exemptRanks, store.ladder, store.order = {}, {}, nil, live
		KeepAsPushed(store, was)
	elseif not names then
		store.order = live
		return
	else
		store.ask = { names = not unsure and names or nil, live = live }
		GK.Warn(L[unsure and "RANKS_ASK_UNSURE" or "RANKS_ASK"])
	end
	Announce()
end

local function Report(before, held, moved, renames, settings)
	for old, new in pairs(renames or {}) do GK.Print(L["RANKS_RENAMED"], old, new) end
	if moved and #before > #held then GK.Print(L["RANKS_MOVED"], #before - #held) end
	for _, s in ipairs(settings) do GK.Print(L["RANKS_SETTING"], s.from, s.to) end
	for _, rule in ipairs(held) do
		local gone = rule.lost.missing
		GK.Warn(#gone > 0 and format(L["RANKS_RULE_HELD"], rule.name, table.concat(gone, ", "))
			or format(L["RANKS_RULE_DOUBT"], rule.name))
	end
end

--- Whether nothing needs looking at: the ranks as last seen, not long ago, and the rules settled or waiting for a press.
local function Quiet(seen, store, live, now)
	if not Same(seen.names, live) or not seen.witness or now - (seen.at or 0) >= WITNESS_AGE then return false end
	if not store or store.ask then return true end
	if store.pending and Same(SentOrder(store.sent), live) then return false end
	return store.order ~= nil and Same(store.order, live)
end

--- The rules another computer sent for another rank order, once the guild's ranks here are that order: in use from now.
--- Returns the rule set to go on with, and whether it began.
local function Begin(bucket, store, live)
	if not (store and store.pending) then return store, false end
	if not Same(SentOrder(store.sent), live) then
		store.order = live
		return store, false
	end
	bucket.rules = RankOrder.Unwire(store.sent)
	Announce()
	return bucket.rules, true
end

--- Settles everything stored by rank number with the guild's ranks as they are now. Returns "same", "moved", "asked",
--- "wait" (the client's roster still has the ranks before: look again) or nil when nothing can be known yet.
--- `last`: do not wait for the roster any longer.
function RankOrder.Check(guildKey, last)
	local live = RankOrder.Live()
	local bucket = live and Bucket(guildKey)
	if not live or not bucket then return nil end
	local seen, store = bucket.rankOrder, bucket.rules
	local now = GK.Now()
	local changed = seen ~= nil and not Same(seen.names, live)
	if seen and Quiet(seen, store, live, now) then
		return store and store.ask and "asked" or "same"
	end
	local roster, members, fresh = Roster(live)
	if changed and members > 0 and not fresh and not last then return "wait" end
	local renames, doubted, settings = {}, {}, {}
	if changed then
		renames, doubted = Evidence(seen, live, roster)
		settings = MoveSettings(seen.names, live, renames, seen.labels)
	elseif not seen then
		local older, unsure = RankOrder.Older(live, guildKey)
		if older and not unsure then RankOrder.MendDates(older, guildKey) end
		seen = { prev = older, changedAt = older and now or nil }
	end
	local result = changed and "moved" or "same"
	local rules, began = Begin(bucket, store, live)
	store = rules
	if began then result = "moved" end
	if store and not store.order and not store.ask then SettleOld(store, live, guildKey) end
	if store and store.ask then
		result = "asked"
	elseif store and store.order and not Same(store.order, live) then
		local before = Copy(store.list or {})
		local held, moved = Renumber(store, store.order, live, renames, doubted)
		if #before > 0 then Report(before, held, moved, renames, settings) end
		Announce()
		result = "moved"
	elseif #settings > 0 then
		Report({}, {}, false, nil, settings)
	end
	bucket.rankOrder = { names = live, at = now, labels = Labels(),
		witness = members > 0 and Witnesses(roster) or seen.witness,
		prev = changed and seen.names or seen.prev, changedAt = changed and now or seen.changedAt }
	if not store or store.order or store.ask then bucket.rankRecords = nil end
	return result
end

--- Whether a rule set's numbers mean the guild's ranks as they are at this moment.
function RankOrder.Stands(store, guildKey)
	if not store.order and not store.ask then RankOrder.Check(guildKey) end
	if store.ask or store.pending then return false end
	local live = RankOrder.Live()
	-- (while the client does not name the ranks: only rules that name none can be used)
	if not live then return not NamesRanks(store) and not store.exemptLost end
	return store.order ~= nil and Same(store.order, live)
end

--- Whether the roster rules can be compared, sent and taken now: the ranks are known, and the rules mean them, or wait
--- for a decision or for the ranks they were sent with. Between a change of ranks and the look at it they are neither.
function RankOrder.Settled(guildKey)
	local store = StoreOf(guildKey)
	if not RankOrder.Live() then return not store or not (store.sent or NamesRanks(store)) end
	if not store or store.ask or store.pending then return true end
	return RankOrder.Stands(store, guildKey) or (StoreOf(guildKey) or store).ask ~= nil
end

--- Whether rules may be written now: false and why while the guild master has yet to say what the present ones mean.
function RankOrder.MayWrite(store, guildKey)
	if RankOrder.Stands(store, guildKey) then return true end
	return false, L[store.ask and "RANKS_DECIDE_FIRST" or "RANKS_NOT_KNOWN"]
end

--- The exemption by rank that is gone, or the rules that wait, as a short word for the guild master's Sync page:
--- "unlabelled" (his rules came without rank names), "ranks" (a rule waits for a rank), or nil.
function RankOrder.State(guildKey)
	local store = StoreOf(guildKey)
	if not store then return nil end
	if store.unlabelled then return "unlabelled" end
	if store.ask or store.pending or store.exemptLost then return "ranks" end
	for _, rule in ipairs(store.list or {}) do if rule.lost then return "ranks" end end
	return nil
end

-- ---------------------------------------------------------------------------
-- The repair the guild master is offered
-- ---------------------------------------------------------------------------

--- The repair waiting for a press: { sure = bool, lines = { { name, was, now } } }, or nil. `now` is the ranks the rule
--- acts on as it stands, `was` those it was written for (nil when the records do not agree).
function RankOrder.Offer(guildKey)
	local store = StoreOf(guildKey)
	if not store or not store.ask then return nil end
	local function Words(named)
		local from = named.from and table.concat(named.from, ", ") or L["RULES_ANY_RANK"]
		return named.to and format(L["RANKS_FROM_TO"], from, named.to) or from
	end
	local names, lines = store.ask.names, {}
	for _, rule in ipairs(store.list or {}) do
		lines[#lines + 1] = { id = rule.id, name = rule.name, now = Words(Named(rule, store.ask.live)),
			was = names and Words(Named(rule, names)) or nil }
	end
	return { sure = names ~= nil, lines = lines }
end

--- He confirmed: every number is written again by the ranks it was written for. Returns how many rules stand and how
--- many are held, or false and why.
function RankOrder.Repair(guildKey)
	local store, live = StoreOf(guildKey), RankOrder.Live()
	if not store or not store.ask then return false, L["RANKS_NOTHING"] end
	if not live then return false, L["RANKS_NOT_KNOWN"] end
	local names, asked = store.ask.names, store.ask.live
	if not names then return RankOrder.Hold(guildKey) and 0 end
	store.ask = nil
	local held = Renumber(store, names, live)
	-- (the settings were followed since he was asked, when the ranks changed once more: not a second time)
	Report({}, held, false, nil, Same(asked, live) and MoveSettings(names, live) or {})
	local bucket = Bucket(guildKey)
	if bucket.rankOrder then bucket.rankOrder.labels = Labels() end
	Announce()
	return #store.list - #held, #held
end

--- He will look at each rule: those that name a rank are held until its ranks are chosen, so none acts on a rank he has
--- not confirmed. For an order before that is not known. Returns how many are held, or false and why.
function RankOrder.Hold(guildKey)
	local store = StoreOf(guildKey)
	if not store or not store.ask then return false, L["RANKS_NOTHING"] end
	local index, held = Index(store.ask.live), 0
	EachList(store, function(list)
		for i, rule in ipairs(list) do
			local named = Named(rule, store.ask.live)
			named.ask = (named.from or named.to) and true or nil
			list[i] = Numbered(named, index)
			if list[i].lost and list == store.list then held = held + 1 end
		end
	end)
	-- (which ranks were never removed from is as uncertain: no removal until he keeps or changes them)
	local exempt = {}
	for i, on in pairs(store.exemptRanks or {}) do if on then exempt[#exempt + 1] = store.ask.live[i] end end
	if #exempt > 0 then store.exemptLost = exempt end
	store.order, store.ask = store.ask.live, nil
	RankOrder.Check(guildKey)
	Announce()
	return held
end

--- He says the rules are right as they are: their numbers mean the ranks as they were when he was asked. It also lets
--- go of a never-removed rank that is gone.
function RankOrder.Keep(guildKey)
	local store = StoreOf(guildKey)
	if not store or not (store.ask or store.exemptLost) then return false, L["RANKS_NOTHING"] end
	if store.ask then store.order, store.ask = store.ask.live, nil end
	store.exemptLost = nil
	RankOrder.Check(guildKey)
	Announce()
	return true
end

--- A held rule whose ranks were given anew: what was given counts, the rest stays by name (Rules.Update).
function RankOrder.Rewrite(rule, changes)
	local live, old = RankOrder.Live(), rule.lost
	if not old or not live or (changes.ranks == nil and changes.toRank == nil) then return rule end
	local given = Named({ ranks = rule.ranks, toRank = rule.toRank }, live)
	local named = Copy(rule)
	named.lost, named.ranks, named.toRank = nil, nil, nil
	if changes.ranks ~= nil then named.from = given.from else named.from = old.from end
	if changes.toRank ~= nil then named.to = given.to else named.to = old.to end
	named.ask = old.ask and not ((changes.ranks ~= nil or not old.from) and (changes.toRank ~= nil or not old.to)) or nil
	return Numbered(named, Index(live))
end

--- A rule to check before it is written: a held one's own ranks where all are there, else none (what is missing is said
--- by the hold), never its stand-in numbers.
function RankOrder.Probe(rule)
	if not rule.lost then return rule end
	local out = Copy(rule)
	out.ranks, out.toRank = nil, rule.action ~= "kick" and 0 or nil
	if #rule.lost.missing == 0 and not rule.lost.ask then out.ranks, out.toRank = RankOrder.FormRanks(rule) end
	return out
end

--- The ranks a form shows for a rule: a held one's that the guild has, and none for one whose ranks are in doubt: he
--- picks them, so that saving another change never puts a doubtful rank in force. Returns the set and the target.
function RankOrder.FormRanks(rule)
	if not rule.lost then return rule.ranks, rule.toRank end
	if rule.lost.ask then return {}, nil end
	local index, ranks = Index(RankOrder.Live()), {}
	for _, name in ipairs(rule.lost.from or {}) do if index[name] then ranks[index[name]] = true end end
	return ranks, rule.lost.to and index[rule.lost.to] or nil
end

--- The rank names by number before the ranks last changed, when `at` (a record's own date) is older than that, or nil.
function RankOrder.NamesBefore(at, guildKey)
	local bucket = Bucket(guildKey)
	local seen = bucket and bucket.rankOrder
	if seen and seen.prev and seen.changedAt and type(at) == "number" and at < seen.changedAt then return seen.prev end
	return nil
end

-- ---------------------------------------------------------------------------
-- When it looks
-- ---------------------------------------------------------------------------

local queued, tries = false, 0

local function Look()
	queued = false
	if RankOrder.Check(nil, tries >= 5) == "wait" then
		tries = tries + 1
		RankOrder.Soon()
	else
		tries = 0
	end
end

--- Looks in a moment: adding a rank in the middle is several changes one after the other.
function RankOrder.Soon()
	if queued then return end
	queued = true
	if not GK.After(3, Look) then queued = false end
end

function RankOrder:OnEnable()
	GK.On("GUILD_RANKS_UPDATE", RankOrder.Soon)
	GK.On("GUILD_ROSTER_UPDATE", RankOrder.Soon)
end

function RankOrder:OnDisable()
	GK.Off("GUILD_RANKS_UPDATE", RankOrder.Soon)
	GK.Off("GUILD_ROSTER_UPDATE", RankOrder.Soon)
end
