select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Chat/Recorder.lua" -- stamp
-- Recorder.lua
-- Layer: the guild chat recorder, ON in every GuildKeeper by default (2026-12-06, his words: "i want to retire the
-- sep addon, and i want the default to record gchat, but to have trim options"). Until then it was capability "chat",
-- dormant until the GuildKeeper_Chat plugin switched it on, and a character without that plugin lost its guild chat.
--
-- WHAT IS RECORDED. Guild chat, guild achievements and the guild's Discord lines, and officer chat (the game sends
-- CHAT_MSG_OFFICER only to those whose rank can read it, so that gate is the game's; the "officer chat" switch only
-- lets someone who can read it keep it out). Nothing else: whispers belong to BoL Whispers and GuildWhispers. The
-- GuildKeeper_Chat plugin kept EVERY chat line, whispers included; that stops here, and no whisper API is published
-- any more (GuildKeeper's whisper window falls back to this session's whispers, Core/Compat.lua GK.ChatRecorder).
--
-- WHERE. GuildKeeperChat, declared by GuildKeeper's own .toc, so it is saved in SavedVariables/GuildKeeper.lua beside
-- GuildKeeperDB. A saved variables file is one Lua chunk and Lua 5.1 allows 262,143 unique constants in it (WIM's
-- history broke on exactly that limit); GuildKeeper.lua held about 93,000 on his account on 2026-12-05, so the
-- history is bounded BY DEFAULT for members who never open the settings: CR.DAYS_DEFAULT days and CR.CAP_DEFAULT
-- lines, one constant each, trimmed at login and at logout and never in combat.
--
-- WHY ONE STRING PER LINE. A line stored as a table of eight fields costs up to eight constants; as one
-- tab-separated string it costs one. The text is the LAST field, so a tab inside a message cannot shift the others.
-- The format is ChatRecorder's, unchanged, so the Mac archive tool (Tools/cs/ChatArchive) reads every file alike.
--
-- THE OLD HISTORY (the GoldLedger pattern). GuildKeeper_Chat and ChatRecorder are stubs that still declare their
-- saved variables (GuildKeeperChatDB, ChatRecorderDB) and do nothing else. Their GUILD lines are COPIED in once each,
-- merged by time with each line's character mapped, and the old tables are left exactly as they were: the copy is
-- marked here (GuildKeeperChat.adopted), never there. Nothing is written until logout, so a crash before then leaves
-- every file as it was and the next login copies again.

local _, GK = ...
local L = GK.L

-- No capability: every GuildKeeper records guild chat (the "chat" capability stays declared, Core/Core.lua, so an
-- old GuildKeeper_Chat that still calls GuildKeeper.Activate("chat") is not warned about).
local Recorder = GK.NewModule("Recorder")

local CR = Recorder
CR.VERSION = 1            -- the API version (Chat/API.lua): unchanged, every v1 field means what it meant
CR.SCHEMA = 2             -- 2 (2026-11-30): a line may carry a detail field (flag "x"); see Encode
CR.PEOPLE_MAX = 2000      -- people remembered by GUID (class, race, realm), the longest unseen dropped first
-- At most this many lines. A busy guild night on his account was 849 guild lines (2026-12-05), so 10,000 holds a
-- week of heavy chat; each is one constant and about 130 bytes, about 1.3 MB of the saved file at most.
CR.CAP_DEFAULT, CR.CAP_MIN, CR.CAP_MAX = 10000, 500, 50000
-- Kept for this many days; 0 keeps lines until the line limit drops them. Seven matches the Mac archive's own trim.
CR.DAYS_DEFAULT, CR.DAYS_MAX = 7, 365
CR.SEP = "\t"
CR.SAVED = "GuildKeeperChat"     -- GuildKeeper's own saved variable for the history (GuildKeeper.toc)
-- The old saved variables, copied from in this order: GuildKeeper_Chat's, then ChatRecorder's (when that was not
-- already moved into GuildKeeper_Chat's, in which case its lines are there).
CR.SOURCES = { "GuildKeeperChatDB", "ChatRecorderDB" }

--- The guild's own channels (the event names without CHAT_MSG_): what is recorded, and what is copied in.
CR.GUILD = { GUILD = true, OFFICER = true, GUILD_ACHIEVEMENT = true, GUILD_DISCORD = true }

-- The events listened to: the guild's channels above, nothing else.
CR.EVENTS = { "CHAT_MSG_GUILD", "CHAT_MSG_OFFICER", "CHAT_MSG_GUILD_ACHIEVEMENT", "CHAT_MSG_GUILD_DISCORD" }

-- Events where the line is his own words going out, whoever the second argument names (kept for adopted lines'
-- meaning; no such event is listened to now).
local OUTBOUND = { WHISPER_INFORM = true, BN_WHISPER_INFORM = true }

-- The detail field (schema 2): short keys, "k=v" pairs joined by ";": the chat flag the event carries (GM, DEV, AFK,
-- DND), the channel's number and base name, the language, the line ID, the Battle.net account and BattleTag, the
-- second name an emote names, the mobile mark and the zone channel. Only the keys with a value are written.
CR.META_KEYS = { "f", "n", "cb", "l", "t", "i", "p", "bt", "m", "z" }

local function InCombat()
	local api = GK.API
	return type(api) == "table" and type(api.InCombatLockdown) == "function" and api.InCombatLockdown() and true or false
end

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
	if not v:find("[\t\r\n;=]") then return v end   -- the common value has none: no new string (round 21)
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

function CR.ClampDays(n)
	n = math.floor(tonumber(n) or CR.DAYS_DEFAULT)
	if n < 0 then return 0 end
	if n > CR.DAYS_MAX then return CR.DAYS_MAX end
	return n
end

--- Reads a database, creating or completing it. Never discards a line it does not understand.
function CR.LoadDB(saved)
	local db = type(saved) == "table" and saved or {}
	db.schema = db.schema or CR.SCHEMA
	db.settings = type(db.settings) == "table" and db.settings or {}
	local s = db.settings
	if s.record == nil then s.record = true end        -- on by default (his decision, 2026-12-06)
	if s.officer == nil then s.officer = true end       -- officer chat, for those the game shows it to
	-- The client's own chat and combat logs are OFF unless asked for: they write files on the player's disk, and a
	-- member who never opened the settings did not ask for that. An adopted GuildKeeper_Chat history brings its own.
	if s.chatLog == nil then s.chatLog = false end
	if s.combatLog == nil then s.combatLog = false end
	s.cap = CR.ClampCap(s.cap or CR.CAP_DEFAULT)
	s.days = CR.ClampDays(s.days or CR.DAYS_DEFAULT)
	db.lines = type(db.lines) == "table" and db.lines or {}
	db.chars = type(db.chars) == "table" and db.chars or {}
	db.seq = tonumber(db.seq) or #db.lines
	db.hidden = tonumber(db.hidden) or 0
	db.adopted = type(db.adopted) == "table" and db.adopted or {}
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

--- A limit in force: this person's own setting, or the guild lead's pushed one when that is lower (Data/Trim.lua).
--- Only for the store GuildKeeper's own Recorder writes; a table handed in by a test or a copy keeps its own.
local function InForce(db, path, own)
	if db ~= CR.db or not (GK.Trim and GK.Trim.Lower) then return own end
	local pushed = GK.Trim.Pushed()[path]
	return GK.Trim.Lower(own, pushed)
end

--- Drops the oldest lines past the cap, in one pass (table.remove(t, 1) per line is O(n) each).
function CR.Compact(db)
	local lines, cap = db.lines, InForce(db, "chat.cap", db.settings.cap)
	local extra = #lines - cap
	if extra <= 0 then return 0 end
	local kept = {}
	for i = extra + 1, #lines do kept[#kept + 1] = lines[i] end
	db.lines = kept
	return extra
end

--- The trim options, applied: lines older than `days` days go (0 keeps them), then the oldest past the line limit.
--- Never in combat (it rebuilds the table); returns how many lines went, or nil when it did not run.
--- A line it cannot read has no time, so only the line limit can drop it.
function CR.Trim(db, now)
	if not db or InCombat() then return nil end
	local dropped = 0
	local days = InForce(db, "chat.days", db.settings.days or 0)
	if days > 0 then
		local cutoff = (now or time()) - days * 86400
		local kept = {}
		for _, line in ipairs(db.lines) do
			local t = type(line) == "string" and tonumber(line:match("^%d+\t(%d+)\t"))
			if t and t < cutoff then dropped = dropped + 1 else kept[#kept + 1] = line end
		end
		if dropped > 0 then db.lines = kept end
	end
	return dropped + CR.Compact(db)
end

--- "Clear now": every line goes; the switches, the characters and who they are stay. Returns how many went.
function CR.Clear(db)
	if not db then return 0 end
	local n = #db.lines
	db.lines = {}
	return n
end

--- One line as stored: seq, time, event (without CHAT_MSG_), character index, who, GUID, channel,
--- flags, text. Flags: "s" when the game hid the words or the sender from addons, "o" when the line
--- is his own words going out, "c" when the game marked the line censored, "x" when a detail field
--- (EncodeMeta) stands between the flags and the text. A line without "x" is exactly schema 1's.
function CR.Encode(seq, t, short, charIndex, who, guid, channel, flags, text, meta)
	-- one concatenation, not a table of nine or ten fields handed to table.concat (about 250 bytes of garbage a line)
	local sep = CR.SEP
	if meta and meta ~= "" then
		return seq .. sep .. t .. sep .. short .. sep .. charIndex .. sep .. Field(who) .. sep .. Field(guid) .. sep
			.. Field(channel) .. sep .. flags .. "x" .. sep .. Field(meta) .. sep .. (text or "")
	end
	return seq .. sep .. t .. sep .. short .. sep .. charIndex .. sep .. Field(who) .. sep .. Field(guid) .. sep
		.. Field(channel) .. sep .. flags .. sep .. (text or "")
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

-- The event's name without CHAT_MSG_, worked out once for each event (a gsub on every line made a string each time).
local SHORT = setmetatable({}, { __index = function(t, event)
	local short = event:gsub("^CHAT_MSG_", "")
	t[event] = short
	return short
end })

--- Whether a line from `event` is kept under the current settings: guild channels only, officer chat by its switch.
function CR.Keeps(db, event)
	if not (db and db.settings.record) then return false end
	local short = SHORT[event]
	if short == "OFFICER" then return db.settings.officer == true end
	return CR.GUILD[short] == true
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

--- `out` with one more "key=value" part (the value as EncodeMeta writes it), or `out` unchanged when it has none.
local function AddPart(out, key, v)
	v = MetaValue(v)
	if not v then return out end
	if out == "" then return key .. "=" .. v end
	return out .. ";" .. key .. "=" .. v
end

--- The detail field of one event, the same text as `CR.EncodeMeta(CR.Meta(x, channelName))` and nothing else: it
--- builds no table and no closure (that pair made about 450 bytes of garbage for every guild line; addon
--- performance round 21). Keys are written in CR.META_KEYS order, each only when the game lets an addon read its
--- value (secret values are tested before they are compared or truth-tested, as in CR.Meta).
function CR.MetaOf(x, channelName)
	if type(x) ~= "table" then return "" end
	local out = ""
	local f, n, l, t, i, p, z = x.specialFlags, x.channelIndex, x.lang, x.who2, x.lineID, x.bnSenderID, x.zoneChannelID
	local cbase = x.channelBaseName
	local mobile = x.isMobile
	-- the common line carries only a language and a line id: its other values are "", 0 or nil and give no detail
	if f ~= nil and not IsSecret(f) then out = AddPart(out, "f", f) end
	if n ~= nil and not IsSecret(n) then out = AddPart(out, "n", n) end
	if not IsSecret(cbase) and cbase ~= channelName and cbase ~= nil then out = AddPart(out, "cb", cbase) end
	if l ~= nil and not IsSecret(l) then out = AddPart(out, "l", l) end
	if t ~= nil and not IsSecret(t) then out = AddPart(out, "t", t) end
	if i ~= nil and not IsSecret(i) then out = AddPart(out, "i", i) end
	local bnId
	if p ~= nil and not IsSecret(p) then
		out = AddPart(out, "p", p)
		bnId = tonumber(p)
	end
	if bnId and bnId > 0 then
		local bn = rawget(_G, "C_BattleNet")
		if type(bn) == "table" and type(bn.GetAccountInfoByID) == "function" then
			local ok, info = pcall(bn.GetAccountInfoByID, bnId)
			if ok and type(info) == "table" then
				local tag = info.battleTag
				if tag ~= nil and not IsSecret(tag) then out = AddPart(out, "bt", tag) end
			end
		end
	end
	if not IsSecret(mobile) and mobile then out = AddPart(out, "m", 1) end
	if z ~= nil and not IsSecret(z) then out = AddPart(out, "z", z) end
	return out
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
	local short = SHORT[event]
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
	if not secret then okMeta, encoded = pcall(CR.MetaOf, x, channelName) end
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
	-- a tenth over the limit, the oldest go: outside combat only (the trim's rule); in combat it waits for the next line
	if #lines > db.settings.cap + math.floor(db.settings.cap / 10) and not InCombat() then CR.Compact(db) end
	-- a member's first guild message orders them among others who joined in the same hour (Census.JoinOrder)
	if short == "GUILD" and not secret and GK.Census and GK.Census.NoteSpoke then
		pcall(GK.Census.NoteSpoke, who, now)
		-- his own guild line: a welcome, whose time orders the people it names (Census.NoteWelcomeLine)
		if flags:find("o", 1, true) and GK.Census.NoteWelcomeLine then pcall(GK.Census.NoteWelcomeLine, text, now) end
	end
	if CR.OnLine then CR.OnLine(line) end
	return line
end

-- ---------------------------------------------------------------------------
-- Copying the old histories' guild lines in, once each
-- ---------------------------------------------------------------------------

--- Copies the guild lines of `old` (GuildKeeperChatDB or ChatRecorderDB as loaded) into `db` and returns how many
--- were added. `old` is NEVER changed: it is read through a copy of its fields, and the caller marks the copy in
--- db.adopted. Returns 0 for nothing to take (no table, no lines, or ChatRecorderDB already moved into
--- GuildKeeper_Chat's, whose lines are copied from there).
---
--- A merge: each old guild line re-encoded with its character mapped into this table's list, put in time order with
--- the lines already here. A line already here is skipped only when every field but the sequence number matches
--- (time, event, character, sender, GUID, channel, flags, words), and an old line is matched at most as many times
--- as it is here: two identical lines in one second in the old history are two lines and both come over.
function CR.Adopt(db, old)
	if type(old) ~= "table" or old.movedTo ~= nil or type(old.lines) ~= "table" or #old.lines == 0 then return 0 end
	local oldChars = type(old.chars) == "table" and old.chars or {}
	local oldInfo = type(old.charInfo) == "table" and old.charInfo or {}
	local oldPeople = type(old.people) == "table" and old.people or {}
	local function Key(r, name)
		-- the flags without schema 2's own marks (x detail, c censored, o from a GUID): an old line and the same
		-- line recorded since must still match
		return table.concat({ r.t, r.ev, name, r.who, r.guid, r.chan, (r.flags:gsub("[xco]", "")), r.text }, "\t")
	end
	local have, rows = {}, {}
	for _, line in ipairs(db.lines) do
		local r = CR.Decode(line)
		if r then
			local k = Key(r, db.chars[r.c] or "?")
			have[k] = (have[k] or 0) + 1
		end
		rows[#rows + 1] = { t = r and r.t or 0, line = line }
	end
	local added = 0
	for _, line in ipairs(old.lines) do
		local r = CR.Decode(line)
		-- guild lines only: the rest of the old history (whispers, trade, system lines) stays in the old file
		if r and CR.GUILD[r.ev] then
			local name = oldChars[r.c] or "?"
			local k = Key(r, name)
			if (have[k] or 0) > 0 then
				have[k] = have[k] - 1
			else
				local known = false
				for i = 1, #db.chars do if db.chars[i] == name then known = true break end end
				local c = CR.CharIndex(db, name)
				if not known and type(oldInfo[r.c]) == "string" and db.charInfo[c] == nil then db.charInfo[c] = oldInfo[r.c] end
				if r.guid ~= "" and db.people[r.guid] == nil and type(oldPeople[r.guid]) == "string" then
					db.people[r.guid] = oldPeople[r.guid]
					db.peopleCount = (db.peopleCount or 0) + 1
				end
				db.seq = db.seq + 1
				rows[#rows + 1] = { t = r.t, line = CR.Encode(db.seq, r.t, r.ev, c, r.who, r.guid, r.chan,
					(r.flags:gsub("x", "")), r.text, r.metaText) }
				added = added + 1
			end
		end
	end
	if added == 0 then return 0 end
	for i, row in ipairs(rows) do row.i = i end
	table.sort(rows, function(x, y)
		if x.t ~= y.t then return x.t < y.t end
		return x.i < y.i
	end)
	local lines = {}
	for i, row in ipairs(rows) do lines[i] = row.line end
	db.lines = lines
	-- the client's own logs: a history that had them on keeps them on (the plugin switched both on by default)
	local s = type(old.settings) == "table" and old.settings or {}
	if s.chatLog ~= false and next(db.adopted) == nil then db.settings.chatLog = true end
	if s.combatLog ~= false and next(db.adopted) == nil then db.settings.combatLog = true end
	if db.peopleCount and db.peopleCount > CR.PEOPLE_MAX + math.floor(CR.PEOPLE_MAX / 10) then CR.ForgetPeople(db) end
	return added
end

--- Copies every old history in CR.SOURCES not yet copied, and marks each in db.adopted. Returns the total added.
function CR.AdoptAll(db)
	local total = 0
	for _, source in ipairs(CR.SOURCES) do
		local old = rawget(_G, source)
		if db.adopted[source] == nil and type(old) == "table" and old.movedTo == nil
			and type(old.lines) == "table" and #old.lines > 0 then
			local added = CR.Adopt(db, old)
			db.adopted[source] = { at = GK.Now(), lines = added }
			total = total + added
		end
	end
	return total
end

-- ---------------------------------------------------------------------------
-- The client's logs
-- ---------------------------------------------------------------------------

--- Switches the client's logs to match the settings: from the settings page both ways; at login (`onlyOn`) only ON,
--- so a member who typed /chatlog themselves and never touched these switches keeps their log.
function CR.ApplyLogging(db, onlyOn)
	local chat, combat = rawget(_G, "LoggingChat"), rawget(_G, "LoggingCombat")
	if type(chat) == "function" and (db.settings.chatLog or not onlyOn) then chat(db.settings.chatLog and true or false) end
	if type(combat) == "function" and (db.settings.combatLog or not onlyOn) then
		combat(db.settings.combatLog and true or false)
	end
end

function CR.IsLogging()
	local chatFn, combatFn = rawget(_G, "LoggingChat"), rawget(_G, "LoggingCombat")
	local chat = type(chatFn) == "function" and chatFn() or false
	local combat = type(combatFn) == "function" and combatFn() or false
	return chat and true or false, combat and true or false
end

-- ---------------------------------------------------------------------------
-- Lifecycle: every GuildKeeper, from the store's start
-- ---------------------------------------------------------------------------

CR.registered = 0
CR.adopted = 0
CR.trimmed = 0
CR.handlers = {}   -- event -> the handler OnInit registered, for OnDisable

local function OnLogout()
	local n = CR.Trim(CR.db)
	if n then CR.trimmed = CR.trimmed + n end
end

--- Binds the store, copies the old histories in and starts listening. At OnInit every saved variable it reads is in
--- place: the store starts at GuildKeeper_GM's load, which loads after GuildKeeper_Chat and ChatRecorder (its
--- ## OptionalDeps), or at PLAYER_LOGIN, when every addon's saved variables are.
function Recorder:OnInit()
	local db = CR.LoadDB(rawget(_G, CR.SAVED))
	rawset(_G, CR.SAVED, db)   -- GuildKeeper's declared saved variable
	CR.db = db
	local added = CR.AdoptAll(db)
	if added > 0 then
		CR.adopted = added
		GK.Print(L["CHAT_ADOPTED"], GK.GroupDigits(added))
	end
	for _, event in ipairs(CR.EVENTS) do
		local name = event
		-- Each handler knows its own event: the dispatcher does not pass the name (LibBlades Events).
		-- The detail table is the handler's own and is refilled for each line: nothing keeps it after Record returns
		-- (a new table of nine fields for every line was about 400 bytes of garbage; addon performance round 21).
		local x = {}
		local fn = function(text, who, lang, channelName, who2, specialFlags, zoneChannelID, channelIndex,
				channelBaseName, _, lineID, guid, bnSenderID, isMobile)
			x.lang, x.who2, x.specialFlags, x.zoneChannelID = lang, who2, specialFlags, zoneChannelID
			x.channelIndex, x.channelBaseName, x.lineID = channelIndex, channelBaseName, lineID
			x.bnSenderID, x.isMobile = bnSenderID, isMobile
			CR.Record(CR.db, name, text, who, channelName, guid, nil, x)
		end
		if GK.OnIfPresent(name, fn) then
			CR.handlers[name] = fn
			CR.registered = CR.registered + 1
		end
	end
	GK.On("PLAYER_LOGOUT", OnLogout)
	CR.handlers.PLAYER_LOGOUT = OnLogout
	-- No _G.ChatRecorder: its API answers whisper questions (Conversation, Unanswered, Replied) and this history holds
	-- no whispers, so publishing it would empty GuildKeeper's whisper window instead of letting it keep the session's.
	GK.Settings.AddPage({ key = "chat", label = "OPT_SECTION_CHAT", module = "ChatFrame", order = 120 })
	if GK.Settings.AddOverview then
		GK.Settings.AddOverview({ order = 40, title = "OVERVIEW_CHAT_TITLE", body = "OVERVIEW_CHAT_BODY" })
	end
end

function Recorder:OnEnable()
	CR.charIndex = CR.CharIndex(CR.db, CR.PlayerName())
	local unitGUID = rawget(_G, "UnitGUID")
	CR.playerGUID = type(unitGUID) == "function" and unitGUID("player") or nil
	CR.DescribeChar(CR.db, CR.charIndex)
	CR.ApplyLogging(CR.db, true)
	local n = CR.Trim(CR.db)   -- the trim at login
	if n then CR.trimmed = CR.trimmed + n end
	CR.ScanSpoken()
end

--- Reads the kept guild lines for each member's first guild message (Census.ScanSpoken), 500 lines a frame from
--- a few seconds after login, so a long history never holds up a frame. Each login reads it all again: a trim
--- moves the lines, and the earliest of them only ever stays or gets earlier.
function CR.ScanSpoken()
	if not (GK.Census and GK.Census.ScanSpoken and CR.db) then return end
	local from = 1
	CR.spokenScanned = 0
	local function Step()
		if not CR.db then return end
		local nextFrom, changed = GK.Census.ScanSpoken(CR.db.lines, from, 500)
		CR.spokenScanned = CR.spokenScanned + (changed or 0)
		if nextFrom then
			from = nextFrom
			GK.After(0, Step)
		else
			CR.spokenDone = true
		end
	end
	GK.After(5, Step)
end

--- Takes back what OnInit registered. The store stays as it is.
function Recorder:OnDisable()
	for event, fn in pairs(CR.handlers) do GK.Off(event, fn) end
	CR.handlers, CR.registered = {}, 0
end

--- For /gk diag: what the recorder holds and does.
function CR.Status()
	local db = CR.db
	if not db then return nil end
	local bytes = 0
	for _, line in ipairs(db.lines) do bytes = bytes + #line + 4 end
	local people = 0
	for _ in pairs(db.people) do people = people + 1 end
	return { lines = #db.lines, cap = db.settings.cap, days = db.settings.days, chars = #db.chars, hidden = db.hidden,
		bytes = bytes, adopted = CR.adopted, record = db.settings.record == true, officer = db.settings.officer == true,
		events = CR.registered, people = people, schema = db.schema, trimmed = CR.trimmed }
end
