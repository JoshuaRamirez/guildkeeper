select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Core/Helper.lua" -- stamp
-- Helper.lua
-- Layer: infrastructure. A guild helper's GuildKeeper, and the guild lead's side of their work (3.0.0).
--
-- The guild lead, 2026-11-27: "someone in the guild is asking to help out with recruiting and kicking.
-- I need mini versions of the addons that we can give in piecemeal to people with various
-- responsibilities." A helper installs the core and one part and pastes the setup string he gives them
-- (Core/Share.lua). From then on their GuildKeeper is in HELPER MODE:
--
--   * it starts from nothing of his: his saved file (4.7 MB, years of contacts) never leaves his machine,
--     and the helper's census and ledger are built from their own live roster and their own work;
--   * the Remove, Promote and Demote pages work from HIS lists, carried in the setup: he decides, they
--     press, and only people on his list for that page can be ticked (Roster asks Helper.Only);
--   * names on his kick-exceptions list are never removed by them either (Helper.KickExceptions);
--   * what they do is recorded, one line per act -- whispered, invited, joined, declined; removed,
--     promoted, demoted -- and exported as a results string (Helper.ExportResults).
--
-- HIS SIDE. He pastes a helper's results string into his own GuildKeeper (Helper.TakeResults): every
-- whisper and invite goes into his ledger as a contact, so neither he nor another helper contacts the
-- same person twice, and each removal is shared on the bus (Roster takes the name off his kick list). A
-- results string read twice changes nothing the second time: every act carries the helper's own running
-- number and his GuildKeeper keeps the highest it has taken from each helper.
--
-- A REINSTALLED HELPER (10 Dec 2026, crack 6 of the sync vault picture; his words, "yes: a reinstalled helper is
-- recognised and the count starts over for them"). A helper's numbers live in their saved file, so a reinstall starts
-- them at 1 again, and his GuildKeeper dropped every act numbered at or below the highest it had taken: the new
-- install's results, all of them. Now each install of a helper's GuildKeeper has its own name (`install`, made once,
-- with `base`, the number it started from), the results carry it, and his side keeps the highest number per install:
-- a new install's count starts over, and a results string from any install, pasted again, still changes nothing.
--
-- Helper mode is switched on by the first setup a fresh GuildKeeper takes, or by hand (/gkeeper helper on)
-- on one that has history of its own; /gkeeper helper off ends it and keeps everything recorded.

local _, GK = ...
local L = GK.L

local Helper = GK.NewModule("Helper")
local db

Helper.LOG_CAP = 3000        -- a helper's acts kept for export; the oldest go first
Helper.RESULTS_CAP = 500     -- roster acts kept per helper on his side, for /gkeeper helpers

--- The acts a results string carries, and the ledger outcome each one is in his ledger.
Helper.ACTS = {
	whispered = true, invited = "invited", joined = "joined", declined = "declined", refused = "refused",
	removed = true, promoted = true, demoted = true,
}

local function State()
	return db and type(db.helper) == "table" and db.helper or nil
end

--- Whether this character is in the guild the setup was for (yes while either is not known).
local function Here(s)
	local guild = GK.Ledger and GK.Ledger.GuildKey()
	return not s.guild or not guild or s.guild == guild
end

--- Whether this GuildKeeper is a helper's.
function Helper.Active()
	local s = State()
	return s ~= nil and s.on == true
end

--- A name for this install of a helper's GuildKeeper: when it was made and a random part, so two installs never
--- share one (it is never shown; only compared).
local function NewInstall()
	return format("%x-%x", GK.Now(), math.random(0, 0xfffffff))
end

--- This install's name and the number its count started from, made once (an install from before 10 Dec 2026 is
--- named now, starting from the number it had reached, so his side takes nothing of it twice).
local function Install(s)
	if type(s.install) ~= "string" or s.install == "" then
		s.install = NewInstall()
		s.base = tonumber(s.seq) or 0
	end
	return s.install, tonumber(s.base) or 0
end

--- Switches helper mode on (keeping anything already recorded). Returns the state.
function Helper.On()
	if not db then return nil end
	if type(db.helper) ~= "table" then
		db.helper = { log = {}, seq = 0, roles = {}, lists = {}, exceptions = {}, startedAt = GK.Now() }
	end
	Install(db.helper)
	db.helper.on = true
	if GK.Roster and GK.Roster.InvalidateReadyCounts then GK.Roster.InvalidateReadyCounts() end
	GK.Bus.Changed()
	return db.helper
end

--- Ends helper mode. What was recorded stays, so the last results can still be exported.
function Helper.Off()
	local s = State()
	if s then s.on = false end
	if GK.Roster and GK.Roster.InvalidateReadyCounts then GK.Roster.InvalidateReadyCounts() end
	GK.Bus.Changed()
end

local function CopyOf(v)
	if type(v) ~= "table" then return v end
	local out = {}
	for k, x in pairs(v) do out[k] = CopyOf(x) end
	return out
end

--- Helper mode as it is now, for Helper.Restore: everything but the log, which only grows and is not copied.
function Helper.Keep()
	local s = State()
	if not s then return nil end
	local kept = {}
	for k, v in pairs(s) do kept[k] = k == "log" and v or CopyOf(v) end
	return kept
end

--- Puts helper mode back as Helper.Keep gave it: a setup that could not be applied switches nothing on and is not
--- recorded as taken.
function Helper.Restore(kept)
	if not db then return end
	db.helper = kept
	if GK.Roster and GK.Roster.InvalidateReadyCounts then GK.Roster.InvalidateReadyCounts() end
	GK.Bus.Changed()
end

--- A setup is being taken in: helper mode on, and the role, who it came from and when, kept.
function Helper.Begin(kind, payload)
	local s = Helper.On()
	if not s then return end
	if s.guild and payload.guild and s.guild ~= payload.guild then
		for _, rec in ipairs(Helper.Log()) do rec.guild = rec.guild or s.guild end
		s.roles, s.lists, s.exceptions, s.exceptionsUntil = {}, {}, {}, nil
	end
	s.roles[kind] = { from = payload.from, at = payload.at, importedAt = GK.Now() }
	-- when the setup being taken in was MADE (3.1.0-build.6): its exceptions are as of then, not of the paste
	s.setupMadeAt = tonumber(payload.at) or GK.Now()
	s.lead = payload.from or s.lead
	s.guild = payload.guild or s.guild
end

--- Keeps his lists for a page (Roster's setup): `lists` = { kick = {...}, promote = {...}, demote = {...} },
--- each a list of { name, to } records; `exceptions` = names never to remove. With `merge` (the kicker and
--- promoter setups, 2026-11-28) only the lists the setup carries are replaced, so a helper who takes a kicker
--- setup and then a promoter one keeps both; the exceptions are replaced only when the setup carries them.
function Helper.SetLists(lists, exceptions, merge, exceptionsUntil)
	local s = Helper.On()
	if not s then return end
	if not (merge and type(s.lists) == "table") then s.lists = {} end
	for action, list in pairs(type(lists) == "table" and lists or {}) do
		if type(action) == "string" and type(list) == "table" then
			local copy = {}
			for _, rec in ipairs(list) do
				if type(rec) == "table" and type(rec.name) == "string" and rec.name ~= "" then
					copy[#copy + 1] = { name = rec.name, to = type(rec.to) == "string" and rec.to or nil }
				end
			end
			s.lists[action] = copy
		end
	end
	if merge and type(exceptions) ~= "table" then
		if GK.Roster and GK.Roster.InvalidateReadyCounts then GK.Roster.InvalidateReadyCounts() end
		return
	end
	s.exceptions = {}
	for _, name in ipairs(type(exceptions) == "table" and exceptions or {}) do
		if type(name) == "string" and name ~= "" then s.exceptions[#s.exceptions + 1] = name end
	end
	if GK.Policy and GK.Policy.InvalidateExceptions then GK.Policy.InvalidateExceptions() end
	-- when a timed exception ends (3.1.0-build.6): name -> epoch seconds; a setup from before 3.1.0-build.6 has none (all permanent)
	s.exceptionsUntil = nil
	-- when this setup's exceptions were MADE by the guild lead: a removal synced after that overrides its line, an
	-- older one never does (so an old setup pasted again cannot bring back an exception removed since)
	s.exceptionsAt = tonumber(s.setupMadeAt) or GK.Now()
	if type(exceptionsUntil) == "table" then
		s.exceptionsUntil = {}
		for name, at in pairs(exceptionsUntil) do
			if type(name) == "string" and type(at) == "number" and at > 0 then s.exceptionsUntil[name] = at end
		end
	end
	if GK.Roster and GK.Roster.InvalidateReadyCounts then GK.Roster.InvalidateReadyCounts() end
	-- the removals the guild lead's exceptions cover are remembered now (their ends set above), so they stay lifted
	-- after one ends (Data/Departures.lua Excuse)
	if GK.Departures and GK.Departures.Excuse then GK.Departures.Excuse() end
end

--- The comparable form of a name: no realm, no case, spaces collapsed.
local function Key(name)
	if type(name) ~= "string" then return nil end
	local bare = (name:match("^([^-]+)") or name):gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " "):lower()
	return bare ~= "" and bare or nil
end
Helper.Key = Key

--- His list for a page as given (records { name, to }), or nil when this is not a helper's GuildKeeper
--- or no list for that page was given.
function Helper.List(action)
	local s = State()
	if not (s and s.on == true and Here(s)) then return nil end
	return s.lists and s.lists[action] or nil
end

--- The set of names on his list for `action`, by Helper.Key, or nil when the page is not limited (not a
--- helper, or no roster setup taken). An empty list limits the page to nobody.
function Helper.Only(action)
	local s = State()
	-- limited by the roster setup (all three pages), or by the kicker setup (Remove) or the promoter one
	-- (Promote, Demote) that carries this page's list
	local roles = s and s.on == true and Here(s) and s.roles
	local limited = roles and (roles.roster or (action == "kick" and roles.kicker)
		or ((action == "promote" or action == "demote") and roles.promoter))
	if not (s and limited) then return nil end
	local set = {}
	for _, rec in ipairs(s.lists and s.lists[action] or {}) do
		local k = Key(rec.name)
		if k then set[k] = rec end
	end
	return set
end

--- His kick exceptions, shaped as the kick-exceptions file's rows ({ name, added, why }), for Policy.
function Helper.KickExceptions()
	local out = {}
	local s = State()
	if not (s and s.on and Here(s)) then return out end
	local untilAt = type(s.exceptionsUntil) == "table" and s.exceptionsUntil or {}
	-- a setup taken in before 3.1.0-build.6 has no exceptionsAt: the newest setup it records that CARRIES exceptions
	-- (the roster or kicker one; a recruiter or promoter setup has none) stands for it
	local madeAt = tonumber(s.exceptionsAt)
	if not madeAt then
		madeAt = 0
		local roles = type(s.roles) == "table" and s.roles or {}
		for _, kind in ipairs({ "roster", "kicker" }) do
			local role = roles[kind]
			local at = type(role) == "table" and (tonumber(role.at) or tonumber(role.importedAt)) or 0
			if at > madeAt then madeAt = at end
		end
	end
	for _, name in ipairs(s.exceptions or {}) do
		-- { name, added, why, ends (0 = for good), where from }: the file's row shape, two fields longer
		out[#out + 1] = { name, false, L["HELPER_EXCEPTION_WHY"], untilAt[name] or 0, "setup", madeAt }
	end
	return out
end

-- ---------------------------------------------------------------------------
-- What a helper did
-- ---------------------------------------------------------------------------

--- Records one act of this helper: `act` one of Helper.ACTS, `name` the character, `extra` (optional)
--- { realm, rank }. Nothing when this is not a helper's GuildKeeper.
---
--- A removal or rank change is seen in the roster by the page's press and by a loaded macro alike: when both held the
--- same person, the second report within SAME_ACT seconds is the first one again.
Helper.SAME_ACT = 60
local ROSTER_ACTS = { removed = true, promoted = true, demoted = true }
local function NotedAlready(log, act, name, rank)
	if not ROSTER_ACTS[act] then return false end
	local since = GK.Now() - Helper.SAME_ACT
	for i = #log, 1, -1 do
		local rec = log[i]
		if (tonumber(rec.at) or 0) < since then return false end
		if rec.act == act and rec.name == name and rec.rank == rank then return true end
	end
	return false
end

function Helper.Note(act, name, extra)
	local s = State()
	if not (s and s.on == true and Here(s)) or not Helper.ACTS[act] or type(name) ~= "string" or name == "" then return false end
	s.log = type(s.log) == "table" and s.log or {}
	extra = type(extra) == "table" and extra or {}
	if NotedAlready(s.log, act, name, extra.rank) then return false end
	s.seq = (tonumber(s.seq) or 0) + 1
	s.log[#s.log + 1] = { seq = s.seq, act = act, name = name, realm = extra.realm, rank = extra.rank, at = GK.Now(),
		guild = s.guild }
	while #s.log > Helper.LOG_CAP do table.remove(s.log, 1) end
	return true
end

--- This helper's acts, oldest first.
function Helper.Log()
	local s = State()
	return s and s.log or {}
end

--- Counts of this helper's acts by kind.
function Helper.Counts(log)
	local counts = {}
	for _, rec in ipairs(log or Helper.Log()) do counts[rec.act] = (counts[rec.act] or 0) + 1 end
	return counts
end

--- One line of counts: "12 whispered, 3 invited, 1 joined, 2 removed".
function Helper.CountsText(counts)
	local parts = {}
	for _, act in ipairs({ "whispered", "invited", "joined", "declined", "refused", "removed", "promoted", "demoted" }) do
		if counts[act] then parts[#parts + 1] = format(L["HELPER_COUNT_" .. act:upper()], counts[act]) end
	end
	if #parts == 0 then return L["HELPER_NOTHING_YET"] end
	return table.concat(parts, ", ")
end

--- This helper's results as a string for the guild lead, or nil and why.
function Helper.ExportResults()
	if not Helper.Active() and #(Helper.Log()) == 0 then return nil, L["HELPER_NOT_HELPER"] end
	local guild = GK.Ledger.GuildKey()
	if not guild then return nil, L["SHARE_NO_GUILD"] end
	local log = {}
	for _, rec in ipairs(Helper.Log()) do
		if not rec.guild or rec.guild == guild then log[#log + 1] = { seq = rec.seq, act = rec.act, name = rec.name, realm = rec.realm, rank = rec.rank, at = rec.at } end
	end
	local install, base
	if State() then install, base = Install(State()) end
	return GK.Share.Pack("results", {
		format = GK.Share.FORMAT, guild = guild, from = GK.Share.Me(), at = GK.Now(), addon = GK.version, log = log,
		install = install, base = base,
	})
end

-- ---------------------------------------------------------------------------
-- His side: a helper's results taken in
-- ---------------------------------------------------------------------------

local function Taken()
	db.helperResults = type(db.helperResults) == "table" and db.helperResults or {}
	return db.helperResults
end

--- What his GuildKeeper has taken from each helper: { [helper] = { seen, at, counts, roster } }.
function Helper.Helpers()
	return db and type(db.helperResults) == "table" and db.helperResults or {}
end

--- The acts of a results string not taken before, oldest first, and the counts to keep (crack 6): the highest number
--- per install, `seen` for acts from before installs had names. Records the install's highest. Returns the acts and
--- whether this is a reinstall (a new install starting from nothing, from a helper already heard from).
local function FreshActs(mine, payload)
	local install = type(payload.install) == "string" and payload.install ~= "" and payload.install or nil
	local base = install and math.max(0, tonumber(payload.base) or 0) or nil
	mine.installs = type(mine.installs) == "table" and mine.installs or {}
	local reinstalled = install ~= nil and mine.installs[install] == nil and base == 0
		and ((tonumber(mine.seen) or 0) > 0 or next(mine.installs) ~= nil)
	local seen = tonumber(mine.seen) or 0
	local seenHere = install and (tonumber(mine.installs[install]) or base) or seen
	-- one install's log is shared by every character on the account: what came in another's name is not new
	for _, other in pairs(install and Taken() or {}) do
		local had = type(other.installs) == "table" and tonumber(other.installs[install])
		if had then seenHere, seen = math.max(seenHere, had), math.max(seen, tonumber(other.seen) or 0) end
	end
	local fresh, highest, highestHere = {}, seen, seenHere
	for _, rec in ipairs(type(payload.log) == "table" and payload.log or {}) do
		local seq = type(rec) == "table" and tonumber(rec.seq)
		local here = seq and install and seq > base
		if seq and seq > (here and seenHere or seen) and Helper.ACTS[rec.act] and type(rec.name) == "string"
			and rec.name ~= "" then
			fresh[#fresh + 1] = rec
			if here then highestHere = math.max(highestHere, seq) else highest = math.max(highest, seq) end
		end
	end
	if install then mine.installs[install] = highestHere end
	mine.seen = highest
	table.sort(fresh, function(a, b) return a.seq < b.seq end)
	return fresh, reinstalled
end

--- Takes a helper's results in (Share.Import calls this for a results string). Returns true and the
--- lines saying what was taken, or false and the reason.
function Helper.TakeResults(payload)
	if Helper.Active() then return false, { L["HELPER_RESULTS_ON_HELPER"] } end
	local from = type(payload.from) == "string" and payload.from or nil
	if not from then return false, { L["SHARE_DAMAGED"] } end
	if Key(from) == Key(GK.Share.Me()) then return false, { L["HELPER_RESULTS_OWN"] } end
	local mine = Taken()[from] or { seen = 0, counts = {}, roster = {} }
	Taken()[from] = mine
	local fresh, reinstalled = FreshActs(mine, payload)
	local counts = {}
	for _, rec in ipairs(fresh) do
		local at = tonumber(rec.at) or GK.Now()
		local outcome = Helper.ACTS[rec.act]
		if rec.act == "removed" or rec.act == "promoted" or rec.act == "demoted" then
			mine.roster = type(mine.roster) == "table" and mine.roster or {}
			mine.roster[#mine.roster + 1] = { act = rec.act, name = rec.name, rank = rec.rank, at = at }
			while #mine.roster > Helper.RESULTS_CAP do table.remove(mine.roster, 1) end
			-- Roster takes a removed person off his kick list; the core names no part
			GK.Bus.Publish("helped", rec.act, rec.name, from)
		else
			-- into his ledger: a contact first (an invite or a reply implies one), then the outcome
			local key = GK.Ledger.ResolveKey(nil, rec.name, rec.realm)
			local entry = key and GK.Ledger.Get(key)
			local last, pitch = entry and tonumber(entry.lastContact), entry and entry.templateId
			if rec.act == "whispered" or not entry then
				GK.Ledger.RecordContact({ name = rec.name, realm = rec.realm, source = "helper" }, nil, at)
				key = GK.Ledger.ResolveKey(nil, rec.name, rec.realm)
				entry = key and GK.Ledger.Get(key)
			end
			-- a contact of his own since then stands: an older whisper never moves the date back
			if entry and last and last > at then entry.lastContact, entry.templateId = last, pitch end
			if entry then entry.via = from end
			if key and type(outcome) == "string" then GK.Ledger.RecordPast(key, outcome, at) end
		end
		counts[rec.act] = (counts[rec.act] or 0) + 1
		mine.counts = type(mine.counts) == "table" and mine.counts or {}
		mine.counts[rec.act] = (mine.counts[rec.act] or 0) + 1
	end
	mine.at = GK.Now()
	GK.Bus.Changed()
	local lines = {}
	if reinstalled then lines[1] = format(L["HELPER_RESULTS_REINSTALLED"], from) end
	if #fresh == 0 then
		lines[#lines + 1] = format(L["HELPER_RESULTS_NOTHING_NEW"], from)
	else
		lines[#lines + 1] = format(L["HELPER_RESULTS_TAKEN"], from, Helper.CountsText(counts))
	end
	return true, lines
end

function Helper:OnInit(saved)
	db = saved
end
