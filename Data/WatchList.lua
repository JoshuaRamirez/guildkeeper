select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Data/WatchList.lua" -- stamp
-- WatchList.lua
-- Layer: data. People the guild lead removed for cause, and what to do when
-- one of them shows up again (2.5.19).
--
-- The guild lead, 2026-11-21: "add them and anyone i've had to kick like that
-- ... and see about keeping a standing list of that in case they come back or
-- whatever in disc or in game i can know".
--
-- ONE LIST, TWO READERS. The list itself lives outside the game, in MechaBot's
-- private store (Retail/MechaBot/store/watchlist.json), because MechaBot reads
-- it for Discord and an addon cannot read a file at run time. `mechabot
-- watch_list.py sync` writes it into Data/WatchListSeed.lua (gitignored: it
-- names real people), which the .toc loads and OnInit merges here. What is
-- added, edited or removed in game lives in SavedVariables, and the same sync
-- reads it back into the store, so neither side can lose the other's change.
--
-- MERGING BY TIME, WITH TOMBSTONES. Every entry carries `updatedAt`; the newer
-- copy of an id wins, whichever side it came from. A removal is an entry with
-- `removed = true`, never a deleted key: deleting would let the next sync bring
-- the person straight back from the other side's older copy.
--
-- WHAT IT DOES, and nothing more:
--   * a listed person never enters the queue, so is never whispered or invited
--     by GuildKeeper (Pipeline/Queue.lua Admit, Pipeline/Actions.lua Process);
--   * a loud line in the chat frame, with a sound, when one whispers him, turns
--     up in a /who, talks in a chat channel, asks to join, or is in the roster;
--   * a mark on their row.
-- It never removes, kicks or ignores anyone by itself: he says when.
--
-- MATCHING. Exact on a character name (case-insensitive, realm ignored: Forever
-- names are a first name and a surname on one ruleset) or on the character's
-- GUID. "Maybe" for a near miss -- the same surname, or one letter off the
-- whole name -- because the same person can come back on a new character.
-- A maybe is a hint: it warns and marks, it never keeps anyone out.

local ADDON, GK = ...
local L = GK.L

local WatchList = GK.NewModule("WatchList")

local db

-- SOUNDKIT.RAID_WARNING: louder than the whisper chime, which is the point.
WatchList.SOUND = 8959

-- How long the same person in the same place stays quiet after a warning.
-- A chatty channel would otherwise print a warning per line.
WatchList.QUIET_SECONDS = 600

-- The places a warning can come from, each with its own wording.
WatchList.CONTEXTS = {
	whisper = "WATCH_CTX_WHISPER",
	who     = "WATCH_CTX_WHO",
	chat    = "WATCH_CTX_CHAT",
	apply   = "WATCH_CTX_APPLY",
	roster  = "WATCH_CTX_ROSTER",
	queue   = "WATCH_CTX_QUEUE",
	send    = "WATCH_CTX_SEND",   -- a whisper or invite refused at the last word (3.0.0)
	welcome = "WATCH_CTX_WELCOME", -- joined the guild and was not greeted (GuildKeeper Welcomer, 2026-11-30)
}

-- Where an entry's removal happened.
WatchList.WHERE = { "game", "discord", "game+discord" }

local quietUntil = {}
local rosterWarned = {}
local counter = 0

-- ---------------------------------------------------------------------------
-- Names
-- ---------------------------------------------------------------------------

--- The comparable form of a character name: realm dropped, spaces collapsed,
--- lowercased. "Example Person-Normal" and "example  person" are one name.
function WatchList.Norm(name)
	if type(name) ~= "string" then return nil end
	local bare = name:match("^([^-]+)") or name
	bare = GK.Text.Lower((bare:gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " ")))
	if bare == "" then return nil end
	return bare
end

--- The last word of a normalised name, when the name has more than one.
local function Surname(norm)
	return norm and norm:match("%s(%S+)$") or nil
end

--- Where the letter after the one at `i` starts: an accented or Cyrillic letter is two bytes and one letter.
local function After(s, i)
	i = i + 1
	local b = s:byte(i)
	while b and b >= 128 and b < 192 do
		i = i + 1
		b = s:byte(i)
	end
	return i
end

local function Letters(s)
	return select(2, s:gsub("[^\128-\191]", ""))
end

--- True when `a` and `b` differ by exactly one letter: one changed, added or
--- removed. Names are short, so the direct walk is cheaper than a table.
function WatchList.OneOff(a, b)
	if not a or not b or a == b then return false end
	local la, lb = Letters(a), Letters(b)
	if math.abs(la - lb) > 1 then return false end
	if la > lb then a, b, la, lb = b, a, lb, la end
	local i, j, edits = 1, 1, 0
	while i <= #a and j <= #b do
		local ni, nj = After(a, i), After(b, j)
		if a:sub(i, ni - 1) == b:sub(j, nj - 1) then
			i, j = ni, nj
		else
			edits = edits + 1
			if edits > 1 then return false end
			if la == lb then i = ni end
			j = nj
		end
	end
	-- what is left of the longer name: its last letter, when nothing before it differed
	return edits + Letters(a:sub(i)) + Letters(b:sub(j)) == 1
end

-- ---------------------------------------------------------------------------
-- Entries
-- ---------------------------------------------------------------------------

local function Store()
	db.watchList = type(db.watchList) == "table" and db.watchList or {}
	db.watchList.entries = type(db.watchList.entries) == "table" and db.watchList.entries or {}
	return db.watchList.entries
end

local function List(value)
	if type(value) == "table" then return value end
	if type(value) == "string" and value ~= "" then return { value } end
	return {}
end

--- Splits a typed "a, b" into its names, trimmed, empties dropped.
function WatchList.SplitNames(text)
	local out = {}
	if type(text) ~= "string" then return out end
	for part in text:gmatch("[^,;\n]+") do
		local trimmed = part:gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " ")
		if trimmed ~= "" then out[#out + 1] = trimmed end
	end
	return out
end

--- Every live entry, newest removal first.
function WatchList.Entries()
	local out = {}
	for _, entry in pairs(Store()) do
		if type(entry) == "table" and not entry.removed then out[#out + 1] = entry end
	end
	table.sort(out, function(a, b)
		if (a.date or "") ~= (b.date or "") then return (a.date or "") > (b.date or "") end
		return (a.id or "") < (b.id or "")
	end)
	return out
end

function WatchList.Count() return #WatchList.Entries() end

function WatchList.Get(id)
	local entry = id and Store()[id]
	if type(entry) ~= "table" or entry.removed then return nil end
	return entry
end

local function Today()
	return date("%Y-%m-%d", time())
end

local function NewId()
	counter = counter + 1
	return format("gk-%d-%d", time(), counter)
end

--- The first in-game name of an entry, for display.
function WatchList.Label(entry)
	local names = entry and List(entry.names) or {}
	if names[1] then return names[1] end
	local discord = entry and List(entry.discordNames) or {}
	return discord[1] or "?"
end

local function Apply(entry, fields)
	if fields.names ~= nil then entry.names = List(fields.names) end
	if fields.discordNames ~= nil then entry.discordNames = List(fields.discordNames) end
	if fields.guid and fields.guid ~= "" then
		entry.guids = List(entry.guids)
		local seen = false
		for _, g in ipairs(entry.guids) do if g == fields.guid then seen = true end end
		if not seen then entry.guids[#entry.guids + 1] = fields.guid end
	end
	if fields.date ~= nil then entry.date = fields.date end
	if fields.where ~= nil then entry.where = fields.where end
	if fields.reason ~= nil then entry.reason = fields.reason end
	if fields.evidence ~= nil then entry.evidence = fields.evidence end
	entry.updatedAt = time()
end

--- Adds a person. `fields`: names (string or list), discordNames, guid, date
--- (default today), where (default "game"), reason, evidence.
--- @return table|nil entry, string? why
function WatchList.Add(fields)
	fields = fields or {}
	local names = List(fields.names)
	local discord = List(fields.discordNames)
	if #names == 0 and #discord == 0 then return nil, L["WATCH_NEED_NAME"] end
	for _, name in ipairs(names) do
		local how, existing = WatchList.Match(name)
		if how == "exact" then return existing, format(L["WATCH_ALREADY"], name) end
	end
	local entry = { id = NewId(), addedBy = "guildkeeper", guids = {} }
	Apply(entry, {
		names = names, discordNames = discord, guid = fields.guid,
		date = fields.date ~= nil and fields.date ~= "" and fields.date or Today(),
		where = fields.where or "game",
		reason = fields.reason or "",
		evidence = fields.evidence or L["WATCH_EVIDENCE_GK"],
	})
	Store()[entry.id] = entry
	WatchList.ListChanged()
	-- Out of the queue at once: whoever was waiting there is not whispered. The watch list does not reach
	-- into Recruiting's queue (2.10.0, plan 1.3.11): it shares the new listing on the bus, and the queue,
	-- when there is one, removes the person itself (Pipeline/Queue.lua).
	GK.Bus.Publish("listing", entry)
	GK.Bus.Changed()
	return entry
end

function WatchList.Update(id, fields)
	local entry = WatchList.Get(id)
	if not entry then return nil, L["WATCH_NO_ENTRY"] end
	Apply(entry, fields or {})
	WatchList.ListChanged()
	GK.Bus.Changed()
	return entry
end

--- Takes a person off the list. Kept as a tombstone so a sync cannot bring
--- the older copy back.
function WatchList.Remove(id)
	local entry = WatchList.Get(id)
	if not entry then return false end
	entry.removed = true
	entry.updatedAt = time()
	WatchList.Reindex()
	GK.Bus.Changed()
	return true
end

-- ---------------------------------------------------------------------------
-- Matching
-- ---------------------------------------------------------------------------

-- THE LOOK-UP'S INDEX (0.15.3). Match walked every entry, every listed name and every spelling for each name asked
-- about, and the chat handler asks about every sender of every line of every channel the player is in: at the
-- auction house, the trade and general channels run at tens of lines a second from strangers. Measured with 400
-- people listed (the guild master's list reaches every install by sync): 0.24 ms a line, 580 ms a minute of the
-- auction house, in one frame at a time. The list is now read once into an index (exact names, character ids,
-- surnames, and each name with one letter left out, which finds every name one letter off) and each answer is kept
-- until the list changes. The answers are the scan's: the index only finds the candidates, and the one-letter test
-- is the same OneOff as before.
local index, indexStale, answers, answerCount = nil, true, {}, 0
local ANSWER_LIMIT = 4000

--- The list's entries changed in a way the index must see (a removal, a synced write). Add, Update and Merge reach
--- it through ListChanged.
function WatchList.Reindex()
	indexStale = true
	if answerCount > 0 then answers, answerCount = {}, 0 end
end

local function Variants(norm)
	local out = { norm }
	local i = 1
	while i <= #norm do
		local nextLetter = After(norm, i)
		out[#out + 1] = norm:sub(1, i - 1) .. norm:sub(nextLetter)
		i = nextLetter
	end
	return out
end

local function BuildIndex()
	local built = { exact = {}, guid = {}, surname = {}, near = {} }
	for _, entry in pairs(Store()) do
		if type(entry) == "table" and not entry.removed then
			for _, g in ipairs(List(entry.guids)) do
				if built.guid[g] == nil then built.guid[g] = entry end
			end
			for _, listed in ipairs(List(entry.names)) do
				local other = WatchList.Norm(listed)
				if other then
					if built.exact[other] == nil then built.exact[other] = entry end
					local s = Surname(other)
					if s and #s >= 3 and not built.surname[s] then built.surname[s] = { entry, listed } end
					for _, v in ipairs(Variants(other)) do
						local bucket = built.near[v]
						if not bucket then bucket = {} built.near[v] = bucket end
						bucket[#bucket + 1] = { other, entry, listed }
					end
				end
			end
		end
	end
	return built
end

local function Lookup(name, guid)
	local norm = WatchList.Norm(name)
	if not norm and not guid then return nil end
	if not index or indexStale then
		index, indexStale = BuildIndex(), false
		answers, answerCount = {}, 0
	end
	if guid and guid ~= "" and index.guid[guid] then return "exact", index.guid[guid] end
	if not norm then return nil end
	if index.exact[norm] then return "exact", index.exact[norm] end
	local s1 = Surname(norm)
	local same = s1 and index.surname[s1]   -- the index holds none under three letters
	if same then return "maybe", same[1], same[2] end
	for _, v in ipairs(Variants(norm)) do
		local bucket = index.near[v]
		if bucket then
			for _, c in ipairs(bucket) do
				if WatchList.OneOff(norm, c[1]) then return "maybe", c[2], c[3] end
			end
		end
	end
	return nil
end

--- Is this character on the list?
--- @return string|nil how -- "exact", "maybe", or nil
--- @return table|nil entry
--- @return string|nil near -- for a maybe, the listed name it is close to
function WatchList.Match(name, realm, guid)
	local _ = realm
	if type(name) ~= "string" and not guid then return nil end
	local key = (type(name) == "string" and name or "") .. "\0" .. (guid or "")
	local hit = answers[key]
	if hit == nil then
		local how, entry, near = Lookup(name, guid)
		hit = how and { how, entry, near } or false
		if answerCount >= ANSWER_LIMIT then answers, answerCount = {}, 0 end
		answers[key], answerCount = hit, answerCount + 1
	end
	if not hit then return nil end
	return hit[1], hit[2], hit[3]
end

--- The entry when this character is listed exactly, else nil.
function WatchList.Listed(name, realm, guid)
	local how, entry = WatchList.Match(name, realm, guid)
	if how == "exact" then return entry end
	return nil
end

--- The row mark for a name: "" when not listed.
function WatchList.Mark(name, realm, guid)
	local how = WatchList.Match(name, realm, guid)
	if how == "exact" then return L["WATCH_MARK"] end
	if how == "maybe" then return L["WATCH_MARK_MAYBE"] end
	return ""
end

-- ---------------------------------------------------------------------------
-- Warnings
-- ---------------------------------------------------------------------------

local function Context(context)
	return L[WatchList.CONTEXTS[context] or "WATCH_CTX_QUEUE"]
end

--- The warning line for a sighting, or nil when the name is not listed.
function WatchList.WarningText(context, name, realm, guid)
	local how, entry, near = WatchList.Match(name, realm, guid)
	if not how or not entry then return nil end
	local shown = (name and name:match("^([^-]+)")) or WatchList.Label(entry)
	local why = (entry.reason and entry.reason ~= "") and entry.reason or L["WATCH_NO_REASON"]
	if how == "exact" then
		return format(L["WATCH_WARN"], shown, Context(context), entry.date or "?",
			entry.where or "?", why), how, entry
	end
	return format(L["WATCH_WARN_MAYBE"], shown, Context(context), near or WatchList.Label(entry),
		entry.date or "?", why), how, entry
end

--- Warns in the chat frame, with a sound, when a listed person turns up.
--- Quiet for QUIET_SECONDS per listed person afterwards, wherever they turn up next: one person found by /who, then
--- queued, then refused a whisper was three red lines and three raid-warning sounds, which read as three people
--- (the guild lead, 2026-12-06: "i think the watch feature is duplicating it"). A sighting that only might be them
--- (a near name) is quieted apart from an exact one, so the exact warning and its sound are never swallowed.
--- @return boolean warned
function WatchList.Notice(context, name, realm, guid)
	local text, how, entry = WatchList.WarningText(context, name, realm, guid)
	if not text or not entry then return false end
	local key = (entry.id or WatchList.Norm(name) or guid or "?") .. "|" .. tostring(how)
	local now = GK.API.GetTime and GK.API.GetTime() or 0
	if quietUntil[key] and now < quietUntil[key] then return false end
	quietUntil[key] = now + WatchList.QUIET_SECONDS
	GK.Print(text)
	if how == "exact" and GK.API.PlaySound then GK.API.PlaySound(WatchList.SOUND) end
	return true
end

-- ---------------------------------------------------------------------------
-- The other side's copy
-- ---------------------------------------------------------------------------

--- Merges entries from outside the game (Data/WatchListSeed.lua). The newer
--- copy of an id wins; a tombstone is a copy like any other.
--- @return number changed
function WatchList.Merge(entries)
	if type(entries) ~= "table" then return 0 end
	local store, changed = Store(), 0
	for _, incoming in ipairs(entries) do
		if type(incoming) == "table" and type(incoming.id) == "string" and incoming.id ~= "" then
			local mine = store[incoming.id]
			local theirs = tonumber(incoming.updatedAt) or 0
			if type(mine) ~= "table" or (tonumber(mine.updatedAt) or 0) < theirs then
				store[incoming.id] = GK.Schema.Copy(incoming)
				changed = changed + 1
			end
		end
	end
	if changed > 0 then WatchList.ListChanged() end
	return changed
end

-- ---------------------------------------------------------------------------
-- Sightings
-- ---------------------------------------------------------------------------

--- A speaker is checked against the list. The client can hide the name or the guid (Patch 12.0): a hidden one is left
--- out before it is compared, which would raise.
local function Heard(context, sender, guid)
	if GK.API.IsSecret(sender) then sender = nil end
	if GK.API.IsSecret(guid) then guid = nil end
	if not sender or sender == "" then return end
	WatchList.Notice(context, sender, nil, guid)
end

local function OnWhisper(_, sender, _, _, _, _, _, _, _, _, _, guid) Heard("whisper", sender, guid) end
local function OnChannel(_, sender, _, _, _, _, _, _, _, _, _, guid) Heard("chat", sender, guid) end

-- THE ROSTER CHECK'S MEMORY (0.15.2). Every roster update compared every member against every listed name (the
-- loose "maybe" match included), about 9 ms a time at 900 members, and the client sends roster updates all evening.
-- A name is checked again only when the list gained or changed an entry (Add, Update, Merge: a removal can only take
-- a match away, and a match found is warned once a session anyway), when the store was replaced, and when its guid
-- is not the one it was checked with.
local checked, checkedGuid, checkedStore, listVersion = {}, {}, nil, 0

--- The list may have changed: every name is checked again at the next roster check.
function WatchList.ListChanged() listVersion = listVersion + 1 WatchList.Reindex() end

--- Every listed person in the roster, warned once per session each, in join order.
--- The members are read straight from the census and only the few that match are put in order (0.15.7): the check
--- used to build and sort the whole current list, 0.24 ms at 900 members, to look at names nearly all checked already.
function WatchList.CheckRoster()
	if not GK.Census or not GK.Census.Members then return 0 end
	local store = Store()
	if checkedStore ~= store then checked, checkedGuid, checkedStore = {}, {}, store end
	local members = GK.Census.Members()
	local warned = 0
	if not members then return warned end
	local matches
	for _, record in pairs(members) do
		if not record.left then
			local name = record.name
			-- the same name and guid against the same list gives the same answer, and its warning is given already
			local fresh = name == nil or checked[name] ~= listVersion or checkedGuid[name] ~= (record.guid or false)
			if name ~= nil then checked[name], checkedGuid[name] = listVersion, record.guid or false end
			if fresh then
				local how, entry = WatchList.Match(name, record.realm, record.guid)
				if how and entry then
					matches = matches or {}
					matches[#matches + 1] = { record = record, entry = entry }
				end
			end
		end
	end
	if not matches then return warned end
	table.sort(matches, function(a, b) return GK.Census.JoinsBefore(a.record, b.record) end)
	for _, found in ipairs(matches) do
		local record, entry = found.record, found.entry
		local name = record.name
		local key = (entry.id or "?") .. "|" .. (WatchList.Norm(name) or "?")
		if not rosterWarned[key] then
			rosterWarned[key] = true
			if WatchList.Notice("roster", name, record.realm, record.guid) then
				warned = warned + 1
			end
		end
	end
	return warned
end

--- A new session warns about the roster again.
function WatchList.ResetSession()
	rosterWarned = {}
	quietUntil = {}
	checked, checkedGuid = {}, {}
end

--- One check a moment after a burst of roster updates (0.15.2): each update queued its own check before, so a
--- burst of ten ran ten. The delay is as before: this module's handler runs before the census has read the update.
local checkQueued = false
function WatchList.CheckRosterSoon()
	if checkQueued then return false end
	checkQueued = GK.After(1, function()
		checkQueued = false
		WatchList.CheckRoster()
	end) and true or false
	return checkQueued
end

-- ---------------------------------------------------------------------------
-- Lifecycle
-- ---------------------------------------------------------------------------

-- ---------------------------------------------------------------------------
-- The last word (3.0.0)
-- ---------------------------------------------------------------------------
-- People removed for cause are never whispered or invited by GuildKeeper, whatever is installed or
-- switched off: a guild helper runs the core and one part, and the queue's checks are Recruiting's. So
-- the core keeps the last word where every whisper and invite leaves the addon: the client calls in
-- GK.API (Core/Compat.lua binds them first). A whisper to a listed name, an invite of one, or an
-- application accepted from one is refused here, said once, and goes nowhere. Guild chat, officer chat
-- and every other channel pass untouched. Exact matches only: a "maybe" warns and never blocks.

--- Whether `name` (with or without "-Realm") or `guid` is on the list exactly, which refuses contact.
function WatchList.Refuses(name, guid)
	return WatchList.Listed(name, nil, guid) ~= nil
end

local guarded = false

--- Puts the last word in front of the client's whisper, invite and accept calls. Once per session.
function WatchList.Guard()
	if guarded then return end
	guarded = true
	local API = GK.API
	local send, invite, respond = API.SendChatMessage, API.GuildInvite, API.RespondToApplicant
	if send then
		API.SendChatMessage = function(text, chatType, language, target, ...)
			if chatType == "WHISPER" and type(target) == "string" and WatchList.Refuses(target) then
				WatchList.Notice("send", target)
				return nil
			end
			return send(text, chatType, language, target, ...)
		end
	end
	if invite then
		API.GuildInvite = function(target, ...)
			if type(target) == "string" and WatchList.Refuses(target) then
				WatchList.Notice("send", target)
				return nil
			end
			return invite(target, ...)
		end
	end
	if respond then
		API.RespondToApplicant = function(club, player, accept, kind, name, ...)
			if accept and WatchList.Refuses(type(name) == "string" and name or nil, player) then
				WatchList.Notice("apply", name, nil, player)
				return nil
			end
			return respond(club, player, accept, kind, name, ...)
		end
	end
end

function WatchList:OnInit(saved)
	db = saved
	Store()
	local seed = GK.WatchListSeed
	if type(seed) == "table" then
		WatchList.Merge(seed.entries)
	end
	WatchList.Guard()
end

function WatchList:OnEnable()
	GK.On("CHAT_MSG_WHISPER", OnWhisper)
	GK.On("CHAT_MSG_CHANNEL", OnChannel)
	-- A moment after the update: this module loads before Roster/Census.lua,
	-- so its handler runs first, against the census of the update before.
	GK.On("GUILD_ROSTER_UPDATE", WatchList.CheckRosterSoon)
end
