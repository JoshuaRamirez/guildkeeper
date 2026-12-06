select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Chat/Recorder.lua" -- stamp
-- Recorder.lua
-- Layer: the chat recorder (capability "chat", switched on by GuildKeeper_Chat). ChatRecorder 1.0.0's recorder,
-- moved into the core on 2026-11-28 (his words: "2: replace ChatRecorder with Guild-only toggle").
--
-- WHAT IS RECORDED, AND WHERE (Forever/Guides/AddonDevelopment.md §1w).
--   * Logs/WoWChatLog.txt and the combat log: written by the CLIENT, switched on here at every login with
--     LoggingChat(true) and LoggingCombat(true). They survive a crash, which a saved variable does not, and they
--     are the only copy of a line the game hides from addons.
--   * GuildKeeperChatDB.lines: every CHAT_MSG_* event this client fires (or, with "guild and officer chat only"
--     on, those channels' lines alone), observed and never filtered: no chat frame hook, no message filter.
--
-- WHY ITS OWN SAVED FILE. GuildKeeperChatDB is declared by GuildKeeper_Chat's .toc, so it is written to
-- SavedVariables/GuildKeeper_Chat.lua, never into GuildKeeper.lua (5.9 MB already). A saved variables file is one
-- Lua chunk, and Lua 5.1 allows 262,143 unique constants per chunk (WIM's history broke on exactly that limit).
--
-- WHY ONE STRING PER LINE. A line stored as a table of eight fields costs up to eight constants; as one
-- tab-separated string it costs one. The text is the LAST field, so a tab inside a message cannot shift the others.
-- The format is ChatRecorder's, unchanged, so the Mac archive tool (Tools/cs/ChatArchive) reads both files alike.
--
-- THE OLD HISTORY (design section 5). ChatRecorder is now a stub that still declares ChatRecorderDB. When that
-- holds lines and no `movedTo` mark, they are taken in once: the whole table when GuildKeeperChatDB is empty, else
-- merged by time with each line's character mapped. ChatRecorderDB is then left a mark saying where they went.
-- Nothing is written until logout, so a crash before then leaves the old file as it was and the next login adopts again.

local _, GK = ...
local L = GK.L

local Recorder = GK.NewModule("Recorder", "chat")

local CR = Recorder
CR.VERSION = 1            -- the API version (Chat/API.lua): unchanged, every v1 field means what it meant
CR.SCHEMA = 2             -- 2 (2026-11-30): a line may carry a detail field (flag "x"); see Encode
CR.PEOPLE_MAX = 5000      -- people remembered by GUID (class, race, realm), the longest unseen dropped first
CR.CAP_DEFAULT, CR.CAP_MIN, CR.CAP_MAX = 20000, 1000, 100000
CR.SEP = "\t"
CR.SAVED = "GuildKeeperChatDB"   -- the chat plugin's saved variable
CR.OLD = "ChatRecorderDB"        -- the ChatRecorder stub's

-- Every CHAT_MSG_* event in the Forever client's own generated API documentation
-- (Blizzard_APIDocumentationGenerated/ChatInfoDocumentation.lua and its neighbours, 1.60.1), less the
-- two that carry addon traffic rather than anything printed: CHAT_MSG_ADDON and CHAT_MSG_ADDON_LOGGED.
CR.EVENTS = {
	"CHAT_MSG_ACHIEVEMENT", "CHAT_MSG_AFK", "CHAT_MSG_BG_SYSTEM_ALLIANCE", "CHAT_MSG_BG_SYSTEM_HORDE",
	"CHAT_MSG_BG_SYSTEM_NEUTRAL", "CHAT_MSG_BN", "CHAT_MSG_BN_INLINE_TOAST_ALERT",
	"CHAT_MSG_BN_INLINE_TOAST_BROADCAST", "CHAT_MSG_BN_INLINE_TOAST_BROADCAST_INFORM",
	"CHAT_MSG_BN_INLINE_TOAST_CONVERSATION", "CHAT_MSG_BN_WHISPER", "CHAT_MSG_BN_WHISPER_INFORM",
	"CHAT_MSG_BN_WHISPER_PLAYER_OFFLINE", "CHAT_MSG_CHANNEL", "CHAT_MSG_CHANNEL_JOIN",
	"CHAT_MSG_CHANNEL_LEAVE", "CHAT_MSG_CHANNEL_LEAVE_PREVENTED", "CHAT_MSG_CHANNEL_LIST",
	"CHAT_MSG_CHANNEL_NOTICE", "CHAT_MSG_CHANNEL_NOTICE_USER", "CHAT_MSG_COLLECTED_APPEARANCE",
	"CHAT_MSG_COMBAT_FACTION_CHANGE", "CHAT_MSG_COMBAT_HONOR_GAIN", "CHAT_MSG_COMBAT_MISC_INFO",
	"CHAT_MSG_COMBAT_XP_GAIN", "CHAT_MSG_COMMUNITIES_CHANNEL", "CHAT_MSG_CURRENCY", "CHAT_MSG_DND",
	"CHAT_MSG_EMOTE", "CHAT_MSG_FILTERED", "CHAT_MSG_GUILD", "CHAT_MSG_GUILD_ACHIEVEMENT",
	"CHAT_MSG_GUILD_DISCORD", "CHAT_MSG_GUILD_ITEM_LOOTED", "CHAT_MSG_IGNORED", "CHAT_MSG_INSTANCE_CHAT",
	"CHAT_MSG_INSTANCE_CHAT_LEADER", "CHAT_MSG_LOOT", "CHAT_MSG_MONEY", "CHAT_MSG_MONSTER_EMOTE",
	"CHAT_MSG_MONSTER_PARTY", "CHAT_MSG_MONSTER_SAY", "CHAT_MSG_MONSTER_WHISPER", "CHAT_MSG_MONSTER_YELL",
	"CHAT_MSG_OFFICER", "CHAT_MSG_OPENING", "CHAT_MSG_PARTY", "CHAT_MSG_PARTY_LEADER",
	"CHAT_MSG_PET_BATTLE_COMBAT_LOG", "CHAT_MSG_PET_BATTLE_INFO", "CHAT_MSG_PET_INFO", "CHAT_MSG_PING",
	"CHAT_MSG_RAID", "CHAT_MSG_RAID_BOSS_EMOTE", "CHAT_MSG_RAID_BOSS_WHISPER", "CHAT_MSG_RAID_LEADER",
	"CHAT_MSG_RAID_WARNING", "CHAT_MSG_RESTRICTED", "CHAT_MSG_SAY", "CHAT_MSG_SKILL", "CHAT_MSG_SYSTEM",
	"CHAT_MSG_TARGETICONS", "CHAT_MSG_TEXT_EMOTE", "CHAT_MSG_TRADESKILLS", "CHAT_MSG_VOICE_TEXT",
	"CHAT_MSG_WHISPER", "CHAT_MSG_WHISPER_INFORM", "CHAT_MSG_YELL",
}

--- The guild's own channels: what "guild and officer chat only" keeps (the event names without CHAT_MSG_).
CR.GUILD = { GUILD = true, OFFICER = true, GUILD_ACHIEVEMENT = true, GUILD_DISCORD = true }

-- Events where the line is his own words going out, whoever the second argument names.
local OUTBOUND = { WHISPER_INFORM = true, BN_WHISPER_INFORM = true }

-- The detail field (schema 2): short keys, "k=v" pairs joined by ";". What WIM keeps of a line is its time, words,
-- direction, the other side's name (a BattleTag for Battle.net) and class, and a GM mark; this keeps all of that and
-- what WIM drops: the chat flag the event carries (GM, DEV, AFK, DND), the channel's number and base name, the
-- language, the line ID, the Battle.net account and BattleTag, the second name an emote or whisper names, the
-- mobile mark and the zone channel. Only the keys with a value are written.
CR.META_KEYS = { "f", "n", "cb", "l", "t", "i", "p", "bt", "m", "z" }

local function IsSecret(v)
	local probe = rawget(_G, "issecretvalue")
	return probe ~= nil and probe(v) and true or false
end

--- A field that may not hold the separator. Names, GUIDs and channel names never contain a tab, so
--- this only guards the file format against a value the game should never send.
local function Field(v)
	if v == nil then return "" end
	v = tostring(v)
	if v:find("\t", 1, true) then v = v:gsub("\t", " ") end
	return v
end

--- A detail value: no tab, no line break, and none of the detail field's own separators.
local function MetaValue(v)
	if v == nil then return nil end
	v = tostring(v)
	if v == "" or v == "0" then return nil end
	return (v:gsub("[\t\r\n;=]", " "))
end

--- The detail field from a table of key -> value, in CR.META_KEYS order; "" when there is nothing to say.
function CR.EncodeMeta(m)
	if type(m) ~= "table" then return "" end
	local parts = {}
	for _, k in ipairs(CR.META_KEYS) do
		local v = MetaValue(m[k])
		if v then parts[#parts + 1] = k .. "=" .. v end
	end
	return table.concat(parts, ";")
end

--- The inverse of EncodeMeta. Keys it does not know are kept, so a newer recorder's detail reads back whole.
function CR.DecodeMeta(text)
	local m = {}
	if type(text) ~= "string" then return m end
	for k, v in text:gmatch("([^;=]+)=([^;]*)") do m[k] = v end
	return m
end

function CR.ClampCap(n)
	n = math.floor(tonumber(n) or CR.CAP_DEFAULT)
	if n < CR.CAP_MIN then return CR.CAP_MIN end
	if n > CR.CAP_MAX then return CR.CAP_MAX end
	return n
end

--- Reads a database, creating or completing it. Never discards a line it does not understand.
function CR.LoadDB(saved)
	local db = type(saved) == "table" and saved or {}
	db.schema = db.schema or CR.SCHEMA
	db.settings = type(db.settings) == "table" and db.settings or {}
	local s = db.settings
	if s.chatLog == nil then s.chatLog = true end
	if s.combatLog == nil then s.combatLog = true end
	if s.buffer == nil then s.buffer = true end
	if s.guildOnly == nil then s.guildOnly = false end   -- everything, as ChatRecorder kept
	s.cap = CR.ClampCap(s.cap or CR.CAP_DEFAULT)
	db.lines = type(db.lines) == "table" and db.lines or {}
	db.chars = type(db.chars) == "table" and db.chars or {}
	db.seq = tonumber(db.seq) or #db.lines
	db.hidden = tonumber(db.hidden) or 0
	-- schema 2: who each character is (realm, faction, class, client, guild) and who each sender was, by GUID
	db.charInfo = type(db.charInfo) == "table" and db.charInfo or {}
	db.people = type(db.people) == "table" and db.people or {}
	local people = 0
	for _ in pairs(db.people) do people = people + 1 end
	db.peopleCount = people
	if (tonumber(db.schema) or 0) < CR.SCHEMA then db.schema = CR.SCHEMA end
	return db
end

--- This character's full name: "First" or "First Last" (§1f: on Forever the second return of
--- UnitName is a surname, joined with the client's own separator).
function CR.PlayerName()
	local unitName = rawget(_G, "UnitName")
	if type(unitName) ~= "function" then return "?" end
	local first, second = unitName("player")
	if not first then return "?" end
	if second and second ~= "" then
		local constants = rawget(_G, "Constants")
		local consts = type(constants) == "table" and constants.CharacterNameSeparatorConsts
		local sep = consts and consts.CHARACTERNAME_SURNAME_SEPARATOR or " "
		return first .. sep .. second
	end
	return first
end

--- The index of a character in db.chars, adding it on first sight.
function CR.CharIndex(db, name)
	for i = 1, #db.chars do
		if db.chars[i] == name then return i end
	end
	db.chars[#db.chars + 1] = name
	return #db.chars
end

--- Drops the oldest lines past the cap, in one pass (table.remove(t, 1) per line is O(n) each).
function CR.Compact(db)
	local lines, cap = db.lines, db.settings.cap
	local extra = #lines - cap
	if extra <= 0 then return 0 end
	local kept = {}
	for i = extra + 1, #lines do kept[#kept + 1] = lines[i] end
	db.lines = kept
	return extra
end

--- One line as stored: seq, time, event (without CHAT_MSG_), character index, who, GUID, channel,
--- flags, text. Flags: "s" when the game hid the words or the sender from addons, "o" when the line
--- is his own words going out, "c" when the game marked the line censored, "x" when a detail field
--- (EncodeMeta) stands between the flags and the text. A line without "x" is exactly schema 1's.
function CR.Encode(seq, t, short, charIndex, who, guid, channel, flags, text, meta)
	if meta and meta ~= "" then
		return table.concat({
			seq, t, short, charIndex, Field(who), Field(guid), Field(channel), flags .. "x", Field(meta), text or "",
		}, CR.SEP)
	end
	return table.concat({
		seq, t, short, charIndex, Field(who), Field(guid), Field(channel), flags, text or "",
	}, CR.SEP)
end

--- The inverse of Encode. Returns nil for a line that is not in the format, so a damaged line is
--- skipped by readers, never fatal and never rewritten.
function CR.Decode(line)
	if type(line) ~= "string" then return nil end
	local seq, t, ev, c, who, guid, chan, flags, text =
		line:match("^(%d+)\t(%d+)\t([^\t]*)\t(%d+)\t([^\t]*)\t([^\t]*)\t([^\t]*)\t([^\t]*)\t(.*)$")
	if not seq then return nil end
	local metaText = ""
	if flags:find("x", 1, true) then
		local m, rest = text:match("^([^\t]*)\t(.*)$")
		if not m then return nil end
		metaText, text = m, rest
	end
	return {
		seq = tonumber(seq), t = tonumber(t), ev = ev, c = tonumber(c), who = who, guid = guid,
		chan = chan, flags = flags, secret = flags:find("s", 1, true) ~= nil, out = flags:find("o", 1, true) ~= nil,
		censored = flags:find("c", 1, true) ~= nil, metaText = metaText, meta = CR.DecodeMeta(metaText),
		text = text,
	}
end

--- Whether a line from `event` is kept under the current settings.
function CR.Keeps(db, event)
	if not (db and db.settings.buffer) then return false end
	if db.settings.guildOnly then return CR.GUILD[(event:gsub("^CHAT_MSG_", ""))] == true end
	return true
end

--- The detail of one event from the chat event's own arguments (CHAT_MSG_* payload order), each read only when
--- the game lets an addon read it. `x` holds them: lang, who2, specialFlags, zoneChannelID, channelIndex,
--- channelBaseName, lineID, bnSenderID, isMobile.
function CR.Meta(x, channelName)
	if type(x) ~= "table" then return nil end
	local m = {}
	local function Take(key, v)
		if v ~= nil and not IsSecret(v) then m[key] = v end
	end
	-- every value is tested for secrecy BEFORE it is compared or truth-tested: touching a secret value can raise
	Take("f", x.specialFlags)
	Take("n", x.channelIndex)
	if not IsSecret(x.channelBaseName) and x.channelBaseName ~= channelName then Take("cb", x.channelBaseName) end
	Take("l", x.lang)
	Take("t", x.who2)
	Take("i", x.lineID)
	Take("p", x.bnSenderID)
	if not IsSecret(x.isMobile) and x.isMobile then m.m = 1 end
	Take("z", x.zoneChannelID)
	local bnId = tonumber(m.p)
	local bn = rawget(_G, "C_BattleNet")
	if bnId and bnId > 0 and type(bn) == "table" and type(bn.GetAccountInfoByID) == "function" then
		local ok, info = pcall(bn.GetAccountInfoByID, bnId)
		if ok and type(info) == "table" then Take("bt", info.battleTag) end
	end
	return m
end

--- Remembers who sent a line, by GUID: class, race, name and realm, from the game's own cache (no server call).
--- One string per person (one constant in the saved file); the longest unseen are dropped past PEOPLE_MAX.
function CR.Remember(db, guid, now)
	-- players only: an NPC's GUID (MONSTER_* lines) or an unknown sender would fill the table with empty rows
	if IsSecret(guid) or type(guid) ~= "string" or guid:sub(1, 7) ~= "Player-" then return end
	local known = db.people[guid]
	if known and tonumber(known:match("([^\t]*)$")) == now then return end
	local info = rawget(_G, "GetPlayerInfoByGUID")
	local _, class, _, race, _, name, realm
	if type(info) == "function" then
		local ok, a, b, c, d, e, f, g = pcall(info, guid)
		if ok then _, class, _, race, _, name, realm = a, b, c, d, e, f, g end
	end
	if IsSecret(class) or IsSecret(race) or IsSecret(name) or IsSecret(realm) then return end
	if not class then
		if known then db.people[guid] = (known:gsub("[^\t]*$", tostring(now))) end
		return   -- not in the client's cache: nothing worth keeping yet
	end
	db.people[guid] = table.concat({ Field(class), Field(race), Field(name), Field(realm), now }, "\t")
	db.peopleCount = (db.peopleCount or 0) + (known and 0 or 1)
	if db.peopleCount > CR.PEOPLE_MAX + math.floor(CR.PEOPLE_MAX / 10) then CR.ForgetPeople(db) end
end

--- Drops the longest-unseen people down to PEOPLE_MAX.
function CR.ForgetPeople(db)
	local rows = {}
	for guid, v in pairs(db.people) do rows[#rows + 1] = { guid, tonumber(tostring(v):match("([^\t]*)$")) or 0 } end
	table.sort(rows, function(a, b) if a[2] ~= b[2] then return a[2] < b[2] end return a[1] < b[1] end)
	for i = 1, #rows - CR.PEOPLE_MAX do db.people[rows[i][1]] = nil end
	db.peopleCount = math.min(#rows, CR.PEOPLE_MAX)
end

--- Who this character is, kept beside its index: realm, faction, class, the client it was recorded on, guild, GUID.
function CR.DescribeChar(db, index)
	local function Call(name, ...)
		local fn = rawget(_G, name)
		if type(fn) ~= "function" then return nil end
		local ok, a, b = pcall(fn, ...)
		if ok then return a, b end
	end
	local _, class = Call("UnitClass", "player")
	local faction = Call("UnitFactionGroup", "player")
	-- GetGuildInfo is often nil this early at login: keep the guild an earlier session saw rather than blank it
	local guild = Call("GetGuildInfo", "player") or (db.charInfo[index] and db.charInfo[index]:match("^[^\t]*\t[^\t]*\t[^\t]*\t[^\t]*\t([^\t]*)"))
	local _, build = Call("GetBuildInfo")
	local project = rawget(_G, "WOW_PROJECT_ID")
	db.charInfo[index] = table.concat({ Field(Call("GetRealmName")), Field(faction), Field(class),
		Field(project and (tostring(project) .. "/" .. tostring(build or "")) or build), Field(guild),
		Field(Call("UnitGUID", "player")) }, "\t")
end

--- Records one event. Observe only: nothing is returned to the chat system and nothing is changed.
--- `x` (optional) is the rest of the event's arguments, for the detail field (CR.Meta).
function CR.Record(db, event, text, who, channelName, guid, now, x)
	if not CR.Keeps(db, event) then return nil end
	local short = event:gsub("^CHAT_MSG_", "")
	local flags = ""
	local meta = ""
	if IsSecret(text) or IsSecret(who) or IsSecret(guid) or IsSecret(channelName) then
		-- The words exist, the game will not let an addon read them; the client's own chat log
		-- still has them. Keep that a line was here, and when, so the archive can say so.
		flags = "s"
		text, who, guid, channelName = "", "", "", ""
		db.hidden = db.hidden + 1
	end
	now = now or time()
	-- The detail is extra: whatever goes wrong while gathering it (a secret value, an API missing on this
	-- client), the line itself is still recorded, as schema 1 would have.
	local secret = flags ~= ""
	local okMeta, encoded = true, ""
	if not secret then okMeta, encoded = pcall(function() return CR.EncodeMeta(CR.Meta(x, channelName)) end) end
	if okMeta and type(encoded) == "string" then meta = encoded end
	-- his own words: a whisper going out, or his own line in a channel (WIM keeps that with no direction at all)
	local mine = not secret and guid ~= "" and CR.playerGUID ~= nil and guid == CR.playerGUID
	if OUTBOUND[short] or mine then flags = flags .. "o" end
	if not secret and x and not IsSecret(x.lineID) and x.lineID then
		local info = rawget(_G, "C_ChatInfo")
		if type(info) == "table" and type(info.IsChatLineCensored) == "function" then
			local ok, censored = pcall(info.IsChatLineCensored, x.lineID)
			if ok and censored == true then flags = flags .. "c" end
		end
	end
	if type(text) ~= "string" then text = tostring(text or "") end
	if not secret then pcall(CR.Remember, db, guid, now) end
	db.seq = db.seq + 1
	local line = CR.Encode(db.seq, now, short, CR.charIndex or CR.CharIndex(db, CR.PlayerName()),
		who, guid, channelName, flags, text, meta)
	local lines = db.lines
	lines[#lines + 1] = line
	if #lines > db.settings.cap + math.floor(db.settings.cap / 10) then CR.Compact(db) end
	if CR.OnLine then CR.OnLine(line) end
	return line
end

-- ---------------------------------------------------------------------------
-- Bringing ChatRecorder's history over, once
-- ---------------------------------------------------------------------------

--- Takes ChatRecorderDB's lines into `db` (GuildKeeperChatDB, already loaded) and returns how many were added
--- and the mark to leave in its place, or 0 and nil when there is nothing to take (no old table, an empty one,
--- or one already marked as moved).
function CR.Adopt(db, old)
	if type(old) ~= "table" or old.movedTo ~= nil or type(old.lines) ~= "table" or #old.lines == 0 then
		return 0, nil
	end
	old = CR.LoadDB(old)
	local added
	-- Only a store that has never run takes the old table whole. One with no lines but a character in it (guild and
	-- officer only on a character in no guild, or the history switched off) has its own switches, and charInfo
	-- indexed by its own character list: it is merged into, so neither is overwritten by ChatRecorder's.
	if #db.lines == 0 and #db.chars == 0 then
		-- The whole table: its lines, characters, sequence, hidden count, settings and the archive's export.
		db.lines, db.chars, db.seq, db.hidden = old.lines, old.chars, old.seq, db.hidden + old.hidden
		local guildOnly = db.settings.guildOnly
		db.settings = old.settings
		db.settings.guildOnly = guildOnly or false
		if type(old.export) == "table" then db.export = old.export end
		added = #db.lines
	else
		-- A merge: each old line re-encoded with its character mapped into this table's list. A line already here is
		-- skipped only when every field but the sequence number matches (time, event, character, sender, GUID,
		-- channel, flags, words), and an old line is matched at most as many times as it is here: the old history's
		-- own repeats (one message in General and Trade in the same second, two hidden lines in one second) are real
		-- lines and all come over. The result is put in time order, keeping the order lines had within a second.
		local function Key(r, name)
			-- the flags without schema 2's own marks (x detail, c censored, o from a GUID): an old line and the same
			-- line recorded since must still match
			return table.concat({ r.t, r.ev, name, r.who, r.guid, r.chan, (r.flags:gsub("[xco]", "")), r.text }, "\t")
		end
		local have, rows = {}, {}
		local lastT = 0
		for _, line in ipairs(old.lines) do
			local r = CR.Decode(line)
			if r then
				rows[#rows + 1] = { t = r.t, r = r, old = true }
				lastT = r.t
			else
				-- a line it cannot read comes over as it is, beside the line before it (LoadDB's rule: never discarded;
				-- the old table is replaced by the note below, so a line left behind would be gone)
				rows[#rows + 1] = { t = lastT, line = line, raw = true }
			end
		end
		for _, line in ipairs(db.lines) do
			local r = CR.Decode(line)
			if r then
				local k = Key(r, db.chars[r.c] or "?")
				have[k] = (have[k] or 0) + 1
			end
			rows[#rows + 1] = { t = r and r.t or 0, line = line }
		end
		added = 0
		for _, row in ipairs(rows) do
			if row.raw then
				added = added + 1
			elseif row.old then
				local r = row.r
				local name = old.chars[r.c] or "?"
				local k = Key(r, name)
				if (have[k] or 0) > 0 then
					have[k] = have[k] - 1
					row.skip = true
				else
					db.seq = db.seq + 1
					row.line = CR.Encode(db.seq, r.t, r.ev, CR.CharIndex(db, name), r.who, r.guid, r.chan,
							(r.flags:gsub("x", "")), r.text, r.metaText)
					added = added + 1
				end
			end
		end
		for i, row in ipairs(rows) do row.i = i end
		table.sort(rows, function(x, y)
			if x.t ~= y.t then return x.t < y.t end
			return x.i < y.i
		end)
		local lines = {}
		for _, row in ipairs(rows) do
			if not row.skip then lines[#lines + 1] = row.line end
		end
		db.lines = lines
		db.hidden = db.hidden + old.hidden
		if type(old.export) == "table" and type(db.export) ~= "table" then db.export = old.export end
	end
	-- the recorder's own rule, never a stricter one: nothing is dropped until the history runs a tenth over its cap
	-- (ChatRecorder held 21,990 lines at a 20,000 cap, legitimately; adopting them must not cut 1,990)
	if #db.lines > db.settings.cap + math.floor(db.settings.cap / 10) then CR.Compact(db) end
	return added, { movedTo = CR.SAVED, movedAt = GK.Now(), moved = added }
end

-- ---------------------------------------------------------------------------
-- The client's logs
-- ---------------------------------------------------------------------------

--- Switches the client's logs to match the settings. Called at login and from the settings page.
function CR.ApplyLogging(db)
	local chat, combat = rawget(_G, "LoggingChat"), rawget(_G, "LoggingCombat")
	if type(chat) == "function" then chat(db.settings.chatLog and true or false) end
	if type(combat) == "function" then combat(db.settings.combatLog and true or false) end
end

function CR.IsLogging()
	local chatFn, combatFn = rawget(_G, "LoggingChat"), rawget(_G, "LoggingCombat")
	local chat = type(chatFn) == "function" and chatFn() or false
	local combat = type(combatFn) == "function" and combatFn() or false
	return chat and true or false, combat and true or false
end

-- ---------------------------------------------------------------------------
-- Lifecycle: nothing of this runs until GuildKeeper_Chat switches chat on
-- ---------------------------------------------------------------------------

CR.registered = 0
CR.adopted = 0
CR.handlers = {}   -- event -> the handler OnInit registered, for OnDisable

--- Binds the store, brings the old history over and starts listening. At OnInit the saved variables of
--- GuildKeeper_Chat (and of the ChatRecorder stub, which it loads after) are in place: the store starts at
--- GuildKeeper_GM's load, which loads after GuildKeeper_Chat (its ## OptionalDeps), or at PLAYER_LOGIN.
function Recorder:OnInit()
	local db = CR.LoadDB(rawget(_G, CR.SAVED))
	rawset(_G, CR.SAVED, db)   -- the chat plugin's declared saved variable
	CR.db = db
	local added, mark = CR.Adopt(db, rawget(_G, CR.OLD))
	if mark then
		rawset(_G, CR.OLD, mark)   -- the ChatRecorder stub's declared saved variable, now only a note
		CR.adopted = added
		GK.Print(L["CHAT_ADOPTED"], added)
	end
	for _, event in ipairs(CR.EVENTS) do
		local name = event
		-- Each handler knows its own event: the dispatcher does not pass the name (LibBlades Events).
		local fn = function(text, who, lang, channelName, who2, specialFlags, zoneChannelID, channelIndex,
				channelBaseName, _, lineID, guid, bnSenderID, isMobile)
			CR.Record(CR.db, name, text, who, channelName, guid, nil, {
				lang = lang, who2 = who2, specialFlags = specialFlags, zoneChannelID = zoneChannelID,
				channelIndex = channelIndex, channelBaseName = channelBaseName, lineID = lineID,
				bnSenderID = bnSenderID, isMobile = isMobile,
			})
		end
		if GK.OnIfPresent(name, fn) then
			CR.handlers[name] = fn
			CR.registered = CR.registered + 1
		end
	end
	-- The read-only API other addons use (Chat/API.lua), published only while chat is on.
	if CR.API then rawset(_G, "ChatRecorder", { API = CR.API, VERSION = CR.VERSION }) end
	GK.Settings.AddPage({ key = "chat", label = "OPT_SECTION_CHAT", module = "ChatFrame", order = 120,
		capability = "chat" })   -- under GuildKeeper Chat's own entry (2026-12-01)
	if GK.Settings.AddOverview then
		GK.Settings.AddOverview({ order = 40, title = "OVERVIEW_CHAT_TITLE", body = "OVERVIEW_CHAT_BODY",
			capability = "chat" })
	end
end

function Recorder:OnEnable()
	CR.charIndex = CR.CharIndex(CR.db, CR.PlayerName())
	local unitGUID = rawget(_G, "UnitGUID")
	CR.playerGUID = type(unitGUID) == "function" and unitGUID("player") or nil
	CR.DescribeChar(CR.db, CR.charIndex)
	CR.ApplyLogging(CR.db)
end

--- Takes back what OnInit gave: every chat event's handler and the API, so a switched-off recorder records
--- nothing and other addons see no recorder. The store stays as it is (it is the chat plugin's saved file).
function Recorder:OnDisable()
	for event, fn in pairs(CR.handlers) do GK.Off(event, fn) end
	CR.handlers, CR.registered = {}, 0
	if rawget(_G, "ChatRecorder") and rawget(_G, "ChatRecorder").API == CR.API then rawset(_G, "ChatRecorder", nil) end
end

--- For /gk diag: what the recorder holds and does.
function CR.Status()
	local db = CR.db
	if not db then return nil end
	local bytes = 0
	for _, line in ipairs(db.lines) do bytes = bytes + #line + 4 end
	local people = 0
	for _ in pairs(db.people) do people = people + 1 end
	return { lines = #db.lines, cap = db.settings.cap, chars = #db.chars, hidden = db.hidden,
		bytes = bytes, adopted = CR.adopted, guildOnly = db.settings.guildOnly == true, events = CR.registered,
		people = people, schema = db.schema }
end
