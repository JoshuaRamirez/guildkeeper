select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/Inbox.lua" -- stamp
-- Inbox.lua
-- Layer: UI. Commands queued while the game was closed, applied at login through GuildKeeper's own /gkeeper words
-- (2026-12-11; the guild lead: "can u create a scripted solution to what i just did there? eventually to do other
-- things for guild keeper too").
--
-- WHERE THEY COME FROM. `gk-offline` (Tools/cs/GkOffline in the workspace) writes GuildKeeperInbox, a saved variable
-- of this .toc, into SavedVariables/GuildKeeper.lua while the game is CLOSED (it refuses while it runs: the client
-- writes that file at logout and would overwrite the edit). It never touches GuildKeeperDB: it only queues words.
--
--   GuildKeeperInbox = {
--     queue = { { id = "...", verb = "keep", args = "Name until 2026-12-21 because away", queuedAt = epoch, by = "gk-offline" } },
--     log   = { { id = "...", verb = "keep", args = "...", appliedAt = epoch, result = "kept" } },   -- the last 50
--   }
--
-- HOW THEY ARE APPLIED. Each entry, in order, through the same handler the typed word runs (SlashCommands.Run), so
-- the tool never needs to know how GuildKeeper keeps its data. Not before the word is offered (its part switched on)
-- and the guild's rules exist (GK.Policy.Rules): until then the entry stays queued, said once, and is tried again a
-- few seconds later and on the next roster update. An entry is applied once: it leaves the queue before it runs and
-- its result goes to the log, with one line in chat.
--
-- THE VERBS. Each names the word it needs and applies one entry; an unknown verb is refused and dropped.
--   keep        `Name[-Realm] until YYYY-MM-DD because <text>` (or `for 10d`): the typed /gkeeper keep with a span or
--               a reason, which always SETS. A bare name is refused, because bare /gkeeper keep toggles.
--   keep-clear  `Name[-Realm]`: clears a keep that is in force, through bare /gkeeper keep; when nobody is kept it
--               says so and runs nothing, so it can never turn a keep on.
-- A new verb is one more entry in Inbox.VERBS (and its parsing in gk-offline).

local _, GK = ...
local L = GK.L

local Inbox = GK.NewModule("Inbox")

--- The saved variable (GuildKeeper.toc ## SavedVariables).
Inbox.SAVED = "GuildKeeperInbox"
--- How many applied entries the log keeps.
Inbox.LOG_CAP = 50
--- Seconds after login before the first try, then between tries while a word or the rules are not there yet.
Inbox.DELAY = 5
Inbox.RETRY = 10
--- Timed tries before only roster updates try again (five minutes).
Inbox.TRIES = 30

local state = { scheduled = false, tries = 0, noted = false, last = nil }

local function Trim(text)
	return (tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

--- The name at the front of keep's arguments, cut where /gkeeper keep's own parser cuts it (UI/RosterCommands.lua
--- ParseKeep): before the first " for ", " until " or " because ". Nil when there is none.
function Inbox.NameOf(args)
	local text = Trim(args)
	local cut
	for _, word in ipairs({ "for", "until", "because" }) do
		local at = text:find("%s+" .. word .. "%s+")
		if at and (not cut or at < cut) then cut = at end
	end
	local who = Trim(cut and text:sub(1, cut - 1) or text)
	if who == "" then return nil end
	return who, cut ~= nil
end

local function Kept(rules, who)
	local short = GK.SplitFullName(who)
	return short ~= nil and GK.Policy.Exemption(rules, short) ~= nil
end

--- The entry itself, lapsed or not: every keep that is set writes a new one, so the same entry means the word changed
--- nothing.
local function EntryOf(rules, who)
	local short = GK.SplitFullName(who)
	return short and rules.exemptNames[short:lower()]
end

--- verb -> { word = the /gkeeper word it runs through, apply = fn(args, rules) -> result }.
Inbox.VERBS = {
	keep = {
		word = "keep",
		apply = function(args, rules)
			local who, given = Inbox.NameOf(args)
			if not who then return "refused: no name" end
			if not given then return "refused: no span or reason (a bare keep toggles)" end
			local before = EntryOf(rules, who)
			GK.SlashCommands.Run("keep", Trim(args))
			-- somebody kept already stays kept when the word refuses (a span or a date it cannot read): not this entry's
			-- doing, and its new end or reason was not taken
			if EntryOf(rules, who) == before then return "failed: not changed" end
			return Kept(rules, who) and "kept" or "failed: not kept"
		end,
	},
	["keep-clear"] = {
		word = "keep",
		apply = function(args, rules)
			local who, extra = Inbox.NameOf(args)
			if not who then return "refused: no name" end
			-- a span or a reason would make the word SET a keep, the one thing this verb must never do
			if extra then return "refused: a name only" end
			if not Kept(rules, who) then return "not kept, nothing to clear" end
			GK.SlashCommands.Run("keep", who)
			return Kept(rules, who) and "failed: still kept" or "cleared"
		end,
	},
}

--- The inbox as saved, its two lists made sure; nil when there is none (nothing was ever queued).
function Inbox.Store()
	local db = rawget(_G, Inbox.SAVED)
	if type(db) ~= "table" then return nil end
	if type(db.queue) ~= "table" then db.queue = {} end
	if type(db.log) ~= "table" then db.log = {} end
	return db
end

--- How many entries wait.
function Inbox.Pending()
	local db = Inbox.Store()
	return db and #db.queue or 0
end

local function Offered(word)
	for _, w in ipairs(GK.SlashCommands.Words()) do
		if w == word then return true end
	end
	return false
end

local function Record(db, entry, result)
	local item = type(entry) == "table" and entry or {}
	db.log[#db.log + 1] = { id = item.id, verb = item.verb, args = item.args, appliedAt = GK.Now(), result = result }
	while #db.log > Inbox.LOG_CAP do table.remove(db.log, 1) end
	GK.Print(format(L["INBOX_APPLIED"], tostring(item.verb or "?"), Trim(item.args), result))
end

--- Applies what it can, in order. "empty" when nothing waits, "done" when the queue emptied, "waiting" when the
--- guild's rules or the next entry's word are not there yet (the entry stays queued).
function Inbox.Apply()
	state.last = GK.Now()
	local db = Inbox.Store()
	if not db or #db.queue == 0 then return "empty" end
	local rules = GK.Policy and GK.Policy.Rules and GK.Policy.Rules()
	if not rules then return "waiting" end
	while #db.queue > 0 do
		local entry = db.queue[1]
		local verb = type(entry) == "table" and Inbox.VERBS[entry.verb] or nil
		if not verb then
			table.remove(db.queue, 1)
			Record(db, entry, "refused: unknown verb")
		elseif not Offered(verb.word) then
			if not state.noted then
				state.noted = true
				GK.Print(format(L["INBOX_WAITING"], #db.queue, verb.word))
			end
			return "waiting"
		else
			table.remove(db.queue, 1)
			local ok, result = pcall(verb.apply, tostring(entry.args or ""), rules)
			Record(db, entry, ok and tostring(result) or ("failed: " .. tostring(result)))
		end
	end
	return "done"
end

--- One timed try; another follows while something waits, up to Inbox.TRIES.
function Inbox.Tick()
	state.scheduled = false
	local outcome = Inbox.Apply()
	if outcome == "waiting" and state.tries < Inbox.TRIES then
		state.tries = state.tries + 1
		state.scheduled = GK.After(Inbox.RETRY, Inbox.Tick)
	end
	return outcome
end

--- GUILD_ROSTER_UPDATE: the guild (and a part switched on late) may be there now. At most once per Inbox.RETRY, and
--- not while a timed try is coming.
function Inbox.RosterUpdated()
	if state.scheduled or Inbox.Pending() == 0 then return end
	if state.last and GK.Now() - state.last < Inbox.RETRY then return end
	Inbox.Apply()
end

--- Forgets this session's tries (a test's reload).
function Inbox.ResetSession()
	state.scheduled, state.tries, state.noted, state.last = false, 0, false, nil
end

function Inbox:OnEnable()
	GK.On("GUILD_ROSTER_UPDATE", Inbox.RosterUpdated)
	state.scheduled = GK.After(Inbox.DELAY, Inbox.Tick)
end

function Inbox:OnDisable()
	GK.Off("GUILD_ROSTER_UPDATE", Inbox.RosterUpdated)
	Inbox.ResetSession()
end
