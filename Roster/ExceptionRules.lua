select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Roster/ExceptionRules.lua" -- stamp
-- ExceptionRules.lua
-- Layer: roster. Kick exceptions by rule, guild-wide (3.2.1).
--
-- The guild lead, 2026-12-06: "i want to be able to setup kick exceptions that are rule based such as class, level,
-- rank, etc as global rules". Beside the per-name exceptions (Core/Exceptions.lua, the hand-kept file), a RULE is a
-- set of conditions on a member, every one of which must hold. A member matching any rule that is on (and not past
-- its end) is never removed: Policy.KickException answers for them exactly as for a name on the list, so the pass,
-- the Remove page, the Roster bar, the marks and the re-invite block (Data/Departures.lua) all honour it.
--
-- THE CONDITIONS, each read from the guild roster the census keeps (Roster/Census.lua):
--   class    one or more classes                       class mage,warrior
--   level    at least, at most, or between              level 60 | level 50-60 | level >=50 | level <=20
--   rank     one or more ranks, or at or above one      rank Officer,Veteran | rank 2 | rank >=Veteran
--   note     the public note contains                   note "alt"
--   onote    the officer note contains                  onote "raider"
--   online   last online within N days                  online 14d
--   zone     the zone contains                          zone "Stormwind"
--   altof    an alt of a listed main: the member IS one of the mains, or their public or officer note names one
--            as a whole word (the roster has no alt link of its own; GRM and most guilds write "alt of Name")
--                                                      altof "Ann Lee,Bo"
--   joined   joined within N days                      joined 14d
-- NOT a condition: profession. GetGuildRosterInfo does not carry one on this client, and nothing else on the roster
-- does; a condition the addon cannot read would match nobody, or everybody, without saying so.
--
-- WHAT "CANNOT TELL" MEANS HERE. A rule spares; it never removes. So a condition the census cannot answer (a join
-- date that is only a floor, a member never seen offline-dated) is NOT met: the rule does not spare on a guess, and
-- the member is judged by the removal rules as before -- which themselves hold anyone they cannot judge
-- (Roster/Policy.lua). Being on the companion app counts as online now, the safe direction for a rule that keeps.
--
-- GLOBAL. Kept per guild (GuildKeeperDB.guilds[<guild>].kickRules, keyed by the rule's name in lower case) and
-- carried by the courier sync (Core/Courier.lua) as the topic "gk.exrules", trust "trusted": only a writer at or
-- above roster.trustRank is believed, the newer stamp wins a conflict, and a removal is a tombstone, so it reaches an
-- officer who was away. Not private: a helper's GuildKeeper must hold the conditions to honour them. Only a rank that
-- can remove members may change a rule here (Exceptions.CanEdit); below the trust rank the change stays local and
-- says so (Exceptions.LocalOnlyNote).

local _, GK = ...
local L = GK.L

local R = {}
GK.ExceptionRules = R

R.TOPIC = "gk.exrules"
R.NAME_MAX = 49 -- two parts of 12 two-byte letters and a space (Core/Text.lua WORST_BYTES)
R.REASON_MAX = 80
R.TEXT_MAX = 48
R.MAINS_MAX = 20
R.DAYS_MAX = 3650
R.LEVEL_MAX = 200
R.RANK_MAX = 9

--- Every class token the client has used, in its own spelling (GetGuildRosterInfo's classFile).
R.CLASSES = { "WARRIOR", "PALADIN", "HUNTER", "ROGUE", "PRIEST", "DEATHKNIGHT", "SHAMAN", "MAGE", "WARLOCK", "MONK",
	"DRUID", "DEMONHUNTER", "EVOKER" }
local IS_CLASS = {}
for _, c in ipairs(R.CLASSES) do IS_CLASS[c] = true end

-- The conditions in the order they are written and described.
R.CONDITIONS = { "class", "level", "rank", "note", "onote", "online", "zone", "altof", "joined" }

-- ---------------------------------------------------------------------------
-- Shape
-- ---------------------------------------------------------------------------

local Trim, Clean = GK.Text.Trim, GK.Text.Clean

local function IsTime(v)
	return type(v) == "number" and v == v and v >= 0 and v < 4102444800 and v % 1 == 0
end

local function Int(v, lo, hi)
	return type(v) == "number" and v == v and v % 1 == 0 and v >= lo and v <= hi
end

--- A rule's key: its name, cleaned, in lower case; nil when there is no name.
function R.Key(name)
	local clean = Clean(name, R.NAME_MAX)
	if clean == "" then return nil end
	return clean:lower()
end

--- A rank's name as a rule keeps it, or nil.
local function RankText(v)
	if type(v) ~= "string" or v == "" or #v > R.NAME_MAX then return nil end
	return v
end

local function SameList(a, b)
	if type(a) ~= "table" or type(b) ~= "table" or #a ~= #b then return a == b end
	for i, v in ipairs(a) do if b[i] ~= v then return false end end
	return true
end

--- The conditions with the names of the ranks they mean, from the guild's ranks now. Names that are there stay. `old`:
--- the rule replaced. Where its rank condition has no names (written before 0.18.0) and is not changed, its numbers may
--- be of the ranks before the last change: it then names the ranks of both orders, so nobody it spared loses that.
local function Label(when, old)
	local live = GK.RankOrder and GK.RankOrder.Live()
	if type(when) ~= "table" or not live or when.rankNames or when.upToName then return when end
	local out = GK.Schema.Copy(when)
	local was = type(old) == "table" and type(old.when) == "table" and old.when or {}
	local before = type(old) == "table" and not was.rankNames and not was.upToName and GK.RankOrder.NamesBefore(old.at) or nil
	local index = GK.RankOrder.Index(live)
	if type(out.ranks) == "table" then
		if before and not SameList(was.ranks, out.ranks) then before = nil end
		local seen, ranks, names = {}, {}, {}
		local function Take(number, name)
			if number and not seen[number] then
				seen[number] = true
				ranks[#ranks + 1], names[#names + 1] = number, name
			end
		end
		for _, r in ipairs(out.ranks) do
			Take(r, live[r])
			if before and before[r] and index[before[r]] then Take(index[before[r]], before[r]) end
		end
		if #names == #ranks then out.ranks, out.rankNames = ranks, names end
	elseif out.rankUpTo then
		local name = before and was.rankUpTo == out.rankUpTo and before[out.rankUpTo]
		if name and index[name] and index[name] > out.rankUpTo then out.rankUpTo = index[name] end
		out.upToName = live[out.rankUpTo]
	end
	return out
end

--- The conditions with today's numbers for the ranks they name; one the guild no longer has keeps its old number.
function R.Today(when)
	if type(when) ~= "table" or not (when.rankNames or when.upToName) then return when end
	local index = GK.RankOrder and GK.RankOrder.Index(GK.RankOrder.Live()) or {}
	local out = GK.Schema.Copy(when)
	for i, name in ipairs(out.rankNames or {}) do out.ranks[i] = index[name] or out.ranks[i] end
	if out.upToName then out.rankUpTo = index[out.upToName] or out.rankUpTo end
	return out
end

--- A rule's rank condition worked out against the guild's ranks once, for any number of members: the ranks it spares by
--- number and by name. A rule without names, or with a name the guild no longer has, spares by its number too, now and in
--- the order before: a mistake then keeps a member, never removes one.
local function SparedRanks(rule, index)
	local w = rule.when
	local out = { numbers = {}, names = {} }
	local before = GK.RankOrder and GK.RankOrder.NamesBefore(rule.at) or {}
	if w.ranks then
		for i, r in ipairs(w.ranks) do
			local name = w.rankNames and w.rankNames[i]
			if name then out.names[name] = true end
			out.numbers[name and index[name] or r] = true
			if not (name and index[name]) and before[r] then out.names[before[r]] = true end
		end
	else
		local now = w.upToName and index[w.upToName]
		out.upTo = now or w.rankUpTo
		if not now then for i = 0, w.rankUpTo do if before[i] then out.names[before[i]] = true end end end
	end
	return out
end

--- Whether a member's rank is one of the conditions'. `pass`: a table the caller keeps while it asks about many members.
local function RankHolds(rule, record, pass)
	pass = pass or {}
	pass.index = pass.index or GK.RankOrder and GK.RankOrder.Index(GK.RankOrder.Live()) or {}
	local spared = pass[rule]
	if not spared then
		spared = SparedRanks(rule, pass.index)
		pass[rule] = spared
	end
	local number = record.rankIndex
	return spared.numbers[number or -1] == true or spared.names[record.rankName or ""] == true
		or (spared.upTo ~= nil and type(number) == "number" and number <= spared.upTo)
end

--- The conditions, checked and cleaned: a new table, or nil and why (a locale key's words). At least one condition.
function R.ValidateWhen(w)
	if type(w) ~= "table" then return nil, L["EXRULE_NO_CONDITIONS"] end
	local out, any = {}, false
	if w.class ~= nil then
		if type(w.class) ~= "table" or #w.class == 0 or #w.class > #R.CLASSES then return nil, L["EXRULE_BAD_CLASS"] end
		local seen, list = {}, {}
		for _, c in ipairs(w.class) do
			if type(c) ~= "string" or not IS_CLASS[c] then return nil, L["EXRULE_BAD_CLASS"] end
			if not seen[c] then seen[c] = true list[#list + 1] = c end
		end
		table.sort(list)
		out.class, any = list, true
	end
	if w.lvMin ~= nil or w.lvMax ~= nil then
		if w.lvMin ~= nil and not Int(w.lvMin, 1, R.LEVEL_MAX) then return nil, L["EXRULE_BAD_LEVEL"] end
		if w.lvMax ~= nil and not Int(w.lvMax, 1, R.LEVEL_MAX) then return nil, L["EXRULE_BAD_LEVEL"] end
		if w.lvMin and w.lvMax and w.lvMin > w.lvMax then return nil, L["EXRULE_BAD_LEVEL"] end
		out.lvMin, out.lvMax, any = w.lvMin, w.lvMax, true
	end
	if w.ranks ~= nil then
		if type(w.ranks) ~= "table" or #w.ranks == 0 or #w.ranks > R.RANK_MAX + 1 then return nil, L["EXRULE_BAD_RANK"] end
		local seen, list, names = {}, {}, {}
		for i, r in ipairs(w.ranks) do
			if not Int(r, 0, R.RANK_MAX) then return nil, L["EXRULE_BAD_RANK"] end
			if not seen[r] then seen[r] = true list[#list + 1] = r end
			names[r] = type(w.rankNames) == "table" and RankText(w.rankNames[i]) or nil
		end
		table.sort(list)
		out.ranks, any = list, true
		-- the ranks' names when the rule was written, in the same order (0.18.0): kept only when all are there
		local named = {}
		for i, r in ipairs(list) do named[i] = names[r] end
		if #named == #list then out.rankNames = named end
	end
	if w.rankUpTo ~= nil then
		if not Int(w.rankUpTo, 0, R.RANK_MAX) or out.ranks then return nil, L["EXRULE_BAD_RANK"] end
		out.rankUpTo, any = w.rankUpTo, true
		out.upToName = RankText(w.upToName)
	end
	for _, field in ipairs({ "note", "onote", "zone" }) do
		if w[field] ~= nil then
			local text = Clean(w[field], R.TEXT_MAX)
			if text == "" then return nil, format(L["EXRULE_NEEDS_TEXT"], field) end
			out[field], any = text, true
		end
	end
	for _, field in ipairs({ "online", "joined" }) do
		if w[field] ~= nil then
			if not Int(w[field], 1, R.DAYS_MAX) then return nil, format(L["EXRULE_BAD_DAYS"], R.DAYS_MAX) end
			out[field], any = w[field], true
		end
	end
	if w.mains ~= nil then
		if type(w.mains) ~= "table" or #w.mains == 0 or #w.mains > R.MAINS_MAX then return nil, L["EXRULE_BAD_MAINS"] end
		local seen, list = {}, {}
		for _, name in ipairs(w.mains) do
			local clean = Clean(name, R.NAME_MAX)
			if clean == "" then return nil, L["EXRULE_BAD_MAINS"] end
			if not seen[clean:lower()] then seen[clean:lower()] = true list[#list + 1] = clean end
		end
		out.mains, any = list, true
	end
	if not any then return nil, L["EXRULE_NO_CONDITIONS"] end
	return out
end

--- A rule as kept, from any table (saved, from a guildmate, from a test): checked and cleaned, or nil and why.
--- Fields: name, reason, on, ends (0 = no end), when, addedBy, addedAt, by (last writer), at (last change).
function R.Validate(t)
	if type(t) ~= "table" then return nil, L["EXRULE_NOT_A_RULE"] end
	local name = Clean(t.name, R.NAME_MAX)
	if name == "" then return nil, L["EXRULE_NEEDS_NAME"] end
	local when, why = R.ValidateWhen(t.when)
	if not when then return nil, why end
	local ends = t.ends or 0
	if not IsTime(ends) then return nil, L["EXRULE_NOT_A_RULE"] end
	local at, addedAt = t.at, t.addedAt or t.at
	if not (IsTime(at) and IsTime(addedAt)) then return nil, L["EXRULE_NOT_A_RULE"] end
	local by = Clean(t.by, R.NAME_MAX)
	local addedBy = Clean(t.addedBy or t.by, R.NAME_MAX)
	if by == "" or addedBy == "" then return nil, L["EXRULE_NOT_A_RULE"] end
	if t.on ~= nil and type(t.on) ~= "boolean" then return nil, L["EXRULE_NOT_A_RULE"] end
	local reason = t.reason ~= nil and Clean(t.reason, R.REASON_MAX) or ""
	return {
		name = name, reason = reason ~= "" and reason or nil, on = t.on ~= false, ends = ends, when = when,
		addedBy = addedBy, addedAt = addedAt, by = by, at = at,
	}
end

-- ---------------------------------------------------------------------------
-- The store
-- ---------------------------------------------------------------------------

--- This guild's rules, `{ [key] = rule }`, or nil outside a guild. Only a write (`create`) makes the table.
function R.Store(guildKey, create)
	local ledger = GK.Ledger
	local bucket = ledger and ledger.Bucket and ledger.Bucket(guildKey or ledger.GuildKey())
	if not bucket then return nil end
	if type(bucket.kickRules) ~= "table" then
		if not create then return nil end
		bucket.kickRules = {}
	end
	return bucket.kickRules
end

--- Every rule, valid ones only, sorted by name.
function R.All(guildKey)
	local out = {}
	for key, rule in pairs(R.Store(guildKey) or {}) do
		if type(rule) == "table" and R.Key(rule.name) == key and R.Validate(rule) then out[#out + 1] = rule end
	end
	table.sort(out, function(a, b) return a.name:lower() < b.name:lower() end)
	return out
end

function R.Get(name, guildKey)
	local key = R.Key(name)
	local store = key and R.Store(guildKey)
	local rule = store and store[key]
	return type(rule) == "table" and rule or nil
end

--- Whether a rule is in force at `now`: on, and no end or not yet at it.
function R.IsLive(rule, now)
	if type(rule) ~= "table" or rule.on == false then return false end
	local ends = rule.ends or 0
	return ends == 0 or (now or GK.Now()) < ends
end

--- Every rule in force at `now`, by name.
function R.Active(now, guildKey)
	now = now or GK.Now()
	local out = {}
	for _, rule in ipairs(R.All(guildKey)) do
		if R.IsLive(rule, now) then out[#out + 1] = rule end
	end
	return out
end

local function Changed()
	if GK.Policy and GK.Policy.InvalidateExceptions then GK.Policy.InvalidateExceptions() end
	if GK.Roster and GK.Roster.InvalidateReadyCounts then GK.Roster.InvalidateReadyCounts() end
	if GK.Bus then
		GK.Bus.Publish("exceptions", nil, "rules")
		GK.Bus.Changed()
	end
end

local function Touch()
	if GK.Sync and GK.Sync.Touch then GK.Sync.Touch(R.TOPIC) end
end

local function Me()
	return GK.Share and GK.Share.Me and GK.Share.Me() or GK.API.UnitName("player") or "?"
end

--- Adds a rule or replaces the one of the same name. `spec` = { name, when, reason, on, ends }. Returns true,
--- "added" | "updated", the rule; or false and why. Only a rank that can remove members (opts.force for a test).
function R.Put(spec, opts)
	opts = opts or {}
	if not opts.force and not GK.Exceptions.CanEdit() then return false, L["EXEMPT_NO_RIGHTS"] end
	if type(spec) ~= "table" then return false, L["EXRULE_NOT_A_RULE"] end
	local key = R.Key(spec.name)
	if not key then return false, L["EXRULE_NEEDS_NAME"] end
	local store = R.Store(opts.guildKey, true)
	if not store then return false, L["EXEMPT_NO_GUILD"] end
	-- whole seconds: GetServerTime is whole on the client, but a clock with a fraction (the simulator's) must not
	-- make every save fail the store's check
	local now = math.floor(opts.now or GK.Now())
	local old = store[key]
	local at = now
	-- never backwards: a clock behind the last writer's still makes a newer change
	if type(old) == "table" and IsTime(old.at) and old.at >= at then at = old.at + 1 end
	local by = opts.by or Me()
	local rule, why = R.Validate({
		name = spec.name, when = Label(spec.when, old), reason = spec.reason, on = spec.on ~= false,
		ends = type(spec.ends) == "number" and math.floor(spec.ends) or spec.ends or 0,
		addedBy = type(old) == "table" and old.addedBy or by, addedAt = type(old) == "table" and old.addedAt or now,
		by = by, at = at,
	})
	if not rule then return false, why end
	store[key] = rule
	Changed()
	Touch()
	return true, type(old) == "table" and "updated" or "added", rule
end

--- Switches a rule on or off. Returns true and the rule, or false and why.
function R.SetOn(name, on, opts)
	local rule = R.Get(name, opts and opts.guildKey)
	if not rule then return false, format(L["EXRULE_NOT_FOUND"], Trim(name)) end
	return R.Put({ name = rule.name, when = rule.when, reason = rule.reason, on = on and true or false,
		ends = rule.ends }, opts)
end

--- Takes a rule away (the courier sends the removal to the guild). Returns true and the removed rule, or false and why.
function R.Remove(name, opts)
	opts = opts or {}
	if not opts.force and not GK.Exceptions.CanEdit() then return false, L["EXEMPT_NO_RIGHTS"] end
	local key = R.Key(name)
	local store = R.Store(opts.guildKey)
	local rule = (key and store) and store[key] or nil
	if not (key and store) or type(rule) ~= "table" then return false, format(L["EXRULE_NOT_FOUND"], Trim(name)) end
	store[key] = nil
	Changed()
	Touch()
	return true, rule
end

-- ---------------------------------------------------------------------------
-- Matching
-- ---------------------------------------------------------------------------

local function Contains(haystack, needle)
	return type(haystack) == "string" and haystack:lower():find(needle:lower(), 1, true) ~= nil
end

--- Whether `text` starts (or, with `last`, ends) with a letter. Accented and Cyrillic letters are two bytes, the first
--- of them 195 or more; a curly quote or a dash begins with 226 and is no letter.
local function IsLetter(text, last)
	local c = last and text:match("[%z\1-\127\194-\244][\128-\191]*$") or text
	return c:match("^[%a\195-\223]") ~= nil
end

--- Whether `text` names `name` as a whole word (letters on neither side), without case.
local function NamesWord(text, name)
	if type(text) ~= "string" or text == "" then return false end
	local hay, needle = text:lower(), name:lower()
	local from = 1
	while true do
		local s, e = hay:find(needle, from, true)
		if not s then return false end
		if not IsLetter(hay:sub(1, s - 1), true) and not IsLetter(hay:sub(e + 1)) then return true end
		from = s + 1
	end
end

local function ShortKey(name)
	return GK.Policy and GK.Policy.ExceptionKey and GK.Policy.ExceptionKey(name)
		or (type(name) == "string" and Trim(name):gsub("%-[^%-]*$", ""):lower() or nil)
end

--- Whether a member (a census record) meets every condition. Returns true, or false and the first unmet one. `pass`: a
--- table to keep while asking about many members, so the ranks are worked out once.
function R.Matches(rule, record, now, pass)
	if type(rule) ~= "table" or type(record) ~= "table" or type(rule.when) ~= "table" then return false, "none" end
	local w = rule.when
	now = now or GK.Now()
	if w.class then
		local mine, ok = record.classFile and tostring(record.classFile):upper() or nil, false
		for _, c in ipairs(w.class) do if c == mine then ok = true break end end
		if not ok then return false, "class" end
	end
	if w.lvMin or w.lvMax then
		local level = tonumber(record.level) or 0
		if (w.lvMin and level < w.lvMin) or (w.lvMax and level > w.lvMax) then return false, "level" end
	end
	if (w.ranks or w.rankUpTo) and not RankHolds(rule, record, pass) then return false, "rank" end
	if w.note and not Contains(record.publicNote, w.note) then return false, "note" end
	if w.onote and not Contains(record.officerNote, w.onote) then return false, "onote" end
	if w.zone and not Contains(record.zone, w.zone) then return false, "zone" end
	if w.online then
		local idle = GK.Census.OfflineDays(record, now)
		if not idle or idle > w.online then return false, "online" end
	end
	if w.joined then
		local days, floored = GK.Census.TenureDays(record, now)
		-- a floor ("in the guild at least since the addon first looked") cannot show they joined recently
		if not days or floored or days > w.joined then return false, "joined" end
	end
	if w.mains then
		local mine, ok = ShortKey(record.name or record.fullName), false
		for _, main in ipairs(w.mains) do
			local short = Trim(main):gsub("%-[^%-]*$", "")
			if ShortKey(main) == mine or NamesWord(record.publicNote, short) or NamesWord(record.officerNote, short) then
				ok = true
				break
			end
		end
		if not ok then return false, "altof" end
	end
	return true
end

--- The first rule in force that spares this member (by name order), or nil.
function R.Spares(record, now, guildKey)
	now = now or GK.Now()
	for _, rule in ipairs(R.Active(now, guildKey)) do
		if R.Matches(rule, record, now) then return rule end
	end
	return nil
end

--- The same, over a list of rules in force that the caller already holds (`R.Active`'s answer). A rules pass asks about
--- every member, and `R.Active` copies and sorts the saved rules each time it is called (round 23, 18 Dec 2026).
function R.SparesFrom(active, record, now)
	active.pass = active.pass or {}
	for _, rule in ipairs(active) do
		if R.Matches(rule, record, now, active.pass) then return rule end
	end
	return nil
end

--- What a rule (saved or not) would do now: how many current members it spares, and how many of those a removal
--- rule matches today (the ones it actually keeps off the Remove list). `rule` needs only `when`.
function R.Preview(rule, guildKey, now)
	now = now or GK.Now()
	local out = { spares = 0, kept = 0, names = {} }
	if type(rule) ~= "table" or not R.ValidateWhen(rule.when) then return out end
	local policy = GK.Policy
	local context = policy and policy.Context and policy.Context(guildKey, now) or nil
	local pass = {}
	for _, record in ipairs(GK.Census.Current(guildKey)) do
		if R.Matches(rule, record, now, pass) then
			out.spares = out.spares + 1
			out.names[#out.names + 1] = record.name
			if context and GK.Config.Get("roster.kickEnabled") and not policy.ExclusionReason(record, context)
				and policy.SparingRule and policy.SparingRule(record, context) then
				out.kept = out.kept + 1
			end
		end
	end
	table.sort(out.names)
	return out
end

-- ---------------------------------------------------------------------------
-- Words: the written form of the conditions, and back
-- ---------------------------------------------------------------------------
-- The keywords are the same in every language, as the roster rules' are (Roster/RuleGrammar.lua): the line is also
-- what /gk exempt rule add takes, and a guild lead's line must work on an officer's German client.

local function ClassToken(text)
	local t = Trim(text):upper():gsub("[%s_%-']", "")
	if IS_CLASS[t] then return t end
	-- a class name in the client's language ("Magier"), where the client names them (GK.GetClassList)
	for _, c in ipairs(GK.GetClassList and GK.GetClassList() or {}) do
		if type(c.localized) == "string" and c.localized:upper():gsub("[%s_%-']", "") == t and IS_CLASS[c.token] then
			return c.token
		end
	end
	return nil
end
R.ClassToken = ClassToken

local function Days(text)
	local n, unit = tostring(text or ""):lower():match("^(%d+)([dwmy]?)$")
	n = tonumber(n)
	if not n then return nil end
	local per = ({ d = 1, w = 7, m = 30, y = 365 })[unit ~= "" and unit or "d"]
	n = n * per
	if n < 1 or n > R.DAYS_MAX then return nil end
	return n
end

local function List(text)
	local out = {}
	for piece in tostring(text or ""):gmatch("[^,]+") do
		local p = Trim(piece)
		if p ~= "" then out[#out + 1] = p end
	end
	return out
end

local function Fail(key, ...)
	return nil, select("#", ...) > 0 and format(L[key], ...) or L[key]
end

local ARG = { class = true, level = true, rank = true, note = true, onote = true, online = true, zone = true,
	altof = true, joined = true, reason = true, ends = true }

--- Parses a line of conditions (and `reason "..."`, `ends 30d`, `off`): returns `{ when = {...}, reason, ends
--- (days, 0 = none), on }`, or nil and why. `lookup(name)` resolves rank names to indexes (RuleGrammar.RankLookup).
function R.Parse(text, lookup)
	local tokens = GK.RuleGrammar and GK.RuleGrammar.Tokens(text or "") or {}
	local w, extra = {}, { on = true, ends = 0 }
	local i = 1
	while i <= #tokens do
		local word = tokens[i].text:lower()
		if tokens[i].quoted then return Fail("EXRULE_UNKNOWN", tokens[i].text) end
		if word == "off" or word == "on" then
			extra.on = word == "on"
			i = i + 1
		elseif ARG[word] then
			local arg = tokens[i + 1]
			if not arg or arg.text == "" then return Fail("EXRULE_NEEDS_VALUE", word) end
			local value = arg.text
			if word == "class" then
				w.class = {}
				for _, piece in ipairs(List(value)) do
					local token = ClassToken(piece)
					if not token then return Fail("EXRULE_UNKNOWN_CLASS", piece) end
					w.class[#w.class + 1] = token
				end
			elseif word == "level" then
				local lo, hi = value:match("^(%d+)%-(%d+)$")
				local op, n = value:match("^([<>]=?)(%d+)$")
				if lo then w.lvMin, w.lvMax = tonumber(lo), tonumber(hi)
				elseif op then
					n = tonumber(n)
					if op:sub(1, 1) == ">" then w.lvMin = op == ">" and n + 1 or n else w.lvMax = op == "<" and n - 1 or n end
				elseif value:match("^%d+$") then w.lvMin, w.lvMax = tonumber(value), tonumber(value)
				else return Fail("EXRULE_BAD_LEVEL") end
			elseif word == "rank" then
				local atOrAbove = value:match("^>=(.+)$")
				local function One(piece)
					local n = tonumber(piece)
					if n and n % 1 == 0 and n >= 0 then return n end
					return lookup and lookup(Trim(piece)) or nil
				end
				if atOrAbove then
					local n = One(atOrAbove)
					if not n then return Fail("EXRULE_UNKNOWN_RANK", atOrAbove) end
					w.rankUpTo, w.ranks = n, nil
				else
					w.ranks, w.rankUpTo = {}, nil
					for _, piece in ipairs(List(value)) do
						local n = One(piece)
						if not n then return Fail("EXRULE_UNKNOWN_RANK", piece) end
						w.ranks[#w.ranks + 1] = n
					end
				end
			elseif word == "online" or word == "joined" then
				local n = Days(value)
				if not n then return Fail("EXRULE_BAD_DAYS", R.DAYS_MAX) end
				w[word] = n
			elseif word == "altof" then
				w.mains = List(value)
			elseif word == "reason" then
				extra.reason = value
			elseif word == "ends" then
				local n = Days(value)
				if not n then return Fail("EXRULE_BAD_DAYS", R.DAYS_MAX) end
				extra.ends = n
			else
				w[word] = value
			end
			i = i + 2
		else
			return Fail("EXRULE_UNKNOWN", tokens[i].text)
		end
	end
	local when, why = R.ValidateWhen(w)
	if not when then return nil, why end
	extra.when = when
	return extra
end

local function Quote(text)
	text = tostring(text):gsub('"', "'")
	if text:find("[%s,]") then return '"' .. text .. '"' end
	return text
end

--- The conditions as the line R.Parse reads back. `names` = true writes rank names (for reading), else indexes.
function R.Render(when, names)
	if type(when) ~= "table" then return "" end
	when = R.Today(when)
	local parts = {}
	local function Rank(i)
		if names and GK.Rules and GK.Rules.RankName then
			local n = GK.Rules.RankName(i)
			if n and n ~= tostring(i) then return Quote(n) end
		end
		return tostring(i)
	end
	if when.class then
		local list = {}
		for i, c in ipairs(when.class) do list[i] = c:lower() end
		parts[#parts + 1] = "class " .. table.concat(list, ",")
	end
	if when.lvMin and when.lvMax then
		parts[#parts + 1] = "level " .. (when.lvMin == when.lvMax and tostring(when.lvMin) or (when.lvMin .. "-" .. when.lvMax))
	elseif when.lvMin then parts[#parts + 1] = "level >=" .. when.lvMin
	elseif when.lvMax then parts[#parts + 1] = "level <=" .. when.lvMax end
	if when.ranks then
		local list = {}
		for i, r in ipairs(when.ranks) do list[i] = Rank(r) end
		local text = table.concat(list, ",")
		parts[#parts + 1] = "rank " .. (text:find("[%s]") and ('"' .. text:gsub('"', "") .. '"') or text)
	end
	if when.rankUpTo then parts[#parts + 1] = "rank " .. Quote(">=" .. Rank(when.rankUpTo):gsub('"', "")) end
	if when.note then parts[#parts + 1] = "note " .. Quote(when.note) end
	if when.onote then parts[#parts + 1] = "onote " .. Quote(when.onote) end
	if when.online then parts[#parts + 1] = "online " .. when.online .. "d" end
	if when.zone then parts[#parts + 1] = "zone " .. Quote(when.zone) end
	if when.mains then parts[#parts + 1] = "altof " .. Quote(table.concat(when.mains, ",")) end
	if when.joined then parts[#parts + 1] = "joined " .. when.joined .. "d" end
	return table.concat(parts, " ")
end

--- "ends in 13d" / "no end" / "ended", for the list and chat.
function R.EndsText(rule, now)
	if not rule or (rule.ends or 0) == 0 then return L["EXRULE_NO_END"] end
	return GK.Exceptions.LeftText({ expiresAt = rule.ends }, now)
end

-- ---------------------------------------------------------------------------
-- The courier topic: every guildmate's GuildKeeper holds the same rules
-- ---------------------------------------------------------------------------

--- The topic over a store of rules (the live one, or a test's table per simulated player).
function R.Topic(storeFn, onApply)
	return {
		id = R.TOPIC, addon = "GuildKeeper", title = "SYNC_T_EXRULES", trust = "trusted",
		available = function() return storeFn ~= nil end,
		snapshot = function()
			local out = {}
			for key, rule in pairs(storeFn() or {}) do
				local clean = type(rule) == "table" and R.Key(rule.name) == key and R.Validate(rule)
				if clean then out[key] = clean end
			end
			return out
		end,
		since = function(_, v) return type(v) == "table" and tonumber(v.at) or nil end,
		apply = function(key, v)
			local store = storeFn(true)
			if not store then return false end
			if v == nil then
				store[key] = nil
			else
				local rule = R.Validate(v)
				-- a rule filed under another rule's key would be two names for one rule
				if not rule or R.Key(rule.name) ~= key then return false end
				store[key] = rule
			end
			if onApply then onApply() end
			return true
		end,
	}
end

R.LIVE_TOPIC = R.Topic(function(create) return R.Store(nil, create) end, Changed)
R.LIVE_TOPIC.available = function() return GK.IsActive("roster") end
if GK.Sync and GK.Sync.Register then GK.Sync.Register(R.LIVE_TOPIC) end
