select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Core/Share.lua" -- stamp
-- Share.lua
-- Layer: infrastructure. Setups and results carried between GuildKeepers as one string (3.0.0).
--
-- The guild lead, 2026-11-27: "i want something so i can give someone something to paste and the
-- configuration is overwritten/imported. stuff that'll work for them to use." Guild helpers run the
-- core and one part (BoL_Recruiter, or GuildKeeper_Roster on GuildKeeper). He exports a role's setup as one
-- string and gives it to a helper; the helper pastes it and that role's settings are replaced. A helper
-- exports what they did the same way, and his GuildKeeper takes it in (Core/Helper.lua).
--
-- WHAT A STRING IS. `!GK1!<kind>!<data>!<check>`: the format number, the kind (a role's key such as
-- "recruiter" or "roster", or "results"), the data in base64, and an Adler-32 checksum of kind and data
-- in eight hex digits. The data is a table written in a small format of its own -- length-prefixed
-- strings, numbers, true and false, tables -- read back by a parser that only builds tables. Nothing in a
-- pasted string is ever run as code.
--
-- WHAT A SETUP CARRIES. Only what the role needs: the part that owns a role says what it collects. Every
-- setup also carries the watch list, names and character ids only (no reason, no evidence, no Discord
-- names), so a helper never contacts anyone he removed for cause; re-importing refreshes it, removals
-- included. And (2026-12-04) the guild's removals (Data/Departures.lua): name, when, by whom, cleared. His ledger, census, chat, gold and notes never leave his GuildKeeper.
--
-- WHAT IS REFUSED, in words: a string that is not one of these, one from a newer GuildKeeper, a damaged
-- one, one for another guild, one for a part that is not installed, and a setup pasted into a GuildKeeper
-- that has its own history (his own install, say) unless helper mode was switched on there first.
--
-- The core names no part: roles are contributed with Share.AddRole by the part that owns their data.

local _, GK = ...
local L = GK.L

local Share = GK.NewModule("Share")

Share.FORMAT = 1            -- the string's format number; a higher one is refused, by name
Share.MAX_DEPTH = 24        -- tables nested deeper than this are refused (a string, not an attack surface)
Share.MAX_LENGTH = 2000000  -- characters; a paste longer than this is refused before any work

-- ---------------------------------------------------------------------------
-- The data format
-- ---------------------------------------------------------------------------
-- s<length>:<bytes>   a string (any bytes; the length says where it ends)
-- n<number>;          a number, written with %.17g so it reads back exactly
-- T / F               true / false
-- {<key><value>...}   a table, keys in a fixed order so a table writes the same string every time

local function SortedKeys(t)
	local keys = {}
	for k in pairs(t) do
		if type(k) == "string" or type(k) == "number" then keys[#keys + 1] = k end
	end
	table.sort(keys, function(a, b)
		if type(a) ~= type(b) then return type(a) == "number" end
		return a < b
	end)
	return keys
end

local function Write(value, out, depth)
	local kind = type(value)
	if kind == "string" then
		out[#out + 1] = "s" .. #value .. ":" .. value
	elseif kind == "number" then
		if value ~= value or value == math.huge or value == -math.huge then return false end
		out[#out + 1] = "n" .. format("%.17g", value) .. ";"
	elseif kind == "boolean" then
		out[#out + 1] = value and "T" or "F"
	elseif kind == "table" then
		if depth >= Share.MAX_DEPTH then return false end
		out[#out + 1] = "{"
		for _, k in ipairs(SortedKeys(value)) do
			local v = value[k]
			local t = type(v)
			if t == "string" or t == "number" or t == "boolean" or t == "table" then
				if not Write(k, out, depth + 1) or not Write(v, out, depth + 1) then return false end
			end
		end
		out[#out + 1] = "}"
	else
		return false
	end
	return true
end

--- The value as a string of the data format, or nil when it holds something the format cannot carry
--- (a function, a cycle deeper than the limit, a number that is not finite).
function Share.Encode(value)
	local out = {}
	if not Write(value, out, 0) then return nil end
	return table.concat(out)
end

--- Reads one value at `i`; returns it and the position after it, or nil.
local function Read(text, i, depth)
	local c = text:sub(i, i)
	if c == "s" then
		local colon = text:find(":", i + 1, true)
		if not colon then return nil end
		local len = tonumber(text:sub(i + 1, colon - 1))
		if not len or len < 0 or len % 1 ~= 0 or colon + len > #text then return nil end
		return text:sub(colon + 1, colon + len), colon + len + 1
	elseif c == "n" then
		local semi = text:find(";", i + 1, true)
		if not semi then return nil end
		local n = tonumber(text:sub(i + 1, semi - 1))
		-- never written (Write), so never read: "nan" from another player's GuildKeeper would raise as a table key
		if not n or n ~= n or n == math.huge or n == -math.huge then return nil end
		return n, semi + 1
	elseif c == "T" then
		return true, i + 1
	elseif c == "F" then
		return false, i + 1
	elseif c == "{" then
		if depth >= Share.MAX_DEPTH then return nil end
		local t = {}
		i = i + 1
		while text:sub(i, i) ~= "}" do
			if i > #text then return nil end
			local k, after = Read(text, i, depth + 1)
			if type(k) ~= "string" and type(k) ~= "number" then return nil end
			local v, nextAt = Read(text, after, depth + 1)
			if v == nil or not nextAt then return nil end
			rawset(t, k, v)
			i = nextAt
		end
		return t, i + 1
	end
	return nil
end

--- The value a string of the data format holds, or nil when the string is not exactly one value.
function Share.Decode(text)
	if type(text) ~= "string" or text == "" then return nil end
	local value, after = Read(text, 1, 0)
	if value == nil or after ~= #text + 1 then return nil end
	return value
end

-- ---------------------------------------------------------------------------
-- Base64 and the checksum, in plain arithmetic (no bit library is assumed)
-- ---------------------------------------------------------------------------

local ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local INDEX = {}
for i = 1, #ALPHABET do INDEX[ALPHABET:sub(i, i)] = i - 1 end

function Share.ToBase64(bytes)
	local out = {}
	for i = 1, #bytes, 3 do
		local a, b, c = bytes:byte(i, i + 2)
		local n = a * 65536 + (b or 0) * 256 + (c or 0)
		local c1, c2 = math.floor(n / 262144) % 64, math.floor(n / 4096) % 64
		local c3, c4 = math.floor(n / 64) % 64, n % 64
		out[#out + 1] = ALPHABET:sub(c1 + 1, c1 + 1) .. ALPHABET:sub(c2 + 1, c2 + 1)
			.. (b and ALPHABET:sub(c3 + 1, c3 + 1) or "=") .. (c and ALPHABET:sub(c4 + 1, c4 + 1) or "=")
	end
	return table.concat(out)
end

--- The bytes of a base64 text, or nil when it is not base64. Spaces and line breaks a paste picked up
--- are ignored.
function Share.FromBase64(text)
	text = text:gsub("%s", "")
	if #text % 4 ~= 0 then return nil end
	local out = {}
	for i = 1, #text, 4 do
		local q = text:sub(i, i + 3)
		local pad = q:match("=*$")
		if #pad > 2 or (pad ~= "" and i + 3 < #text) then return nil end
		local n = 0
		for j = 1, 4 - #pad do
			local v = INDEX[q:sub(j, j)]
			if not v then return nil end
			n = n * 64 + v
		end
		for _ = 1, #pad do n = n * 64 end
		local a, b, c = math.floor(n / 65536) % 256, math.floor(n / 256) % 256, n % 256
		out[#out + 1] = string.char(a)
		if #pad < 2 then out[#out + 1] = string.char(b) end
		if #pad < 1 then out[#out + 1] = string.char(c) end
	end
	return table.concat(out)
end

--- Adler-32 of a string, as eight hex digits, one byte at a time: the definition, kept so the suite can prove the fast
--- one below gives the same digits for every string.
function Share.ChecksumPlain(bytes)
	local a, b = 1, 0
	for i = 1, #bytes do
		a = (a + bytes:byte(i)) % 65521
		b = (b + a) % 65521
	end
	return format("%08x", b * 65536 + a)
end

-- 3.2.1 (2026-12-08, "script ran too long" in the courier's scan): the same Adler-32, about five times faster. Eight
-- bytes are read per call and the remainder is taken once every block of up to 5,552 bytes (zlib's NMAX) instead of
-- twice per byte. Exact: between remainders a stays under 65,521 + 5,552 * 255 and b under 2^34, far inside a
-- double's 2^53, and Adler's sums are the same whether the remainder is taken per byte or per block.
local NMAX = 5552
local byte = string.byte

--- Adler-32 of a string, as eight hex digits.
function Share.Checksum(bytes)
	local a, b = 1, 0
	local n, i = #bytes, 1
	while i <= n do
		local stop = math.min(n, i + NMAX - 1)
		local last8 = stop - 7
		while i <= last8 do
			local c1, c2, c3, c4, c5, c6, c7, c8 = byte(bytes, i, i + 7)
			a = a + c1; b = b + a
			a = a + c2; b = b + a
			a = a + c3; b = b + a
			a = a + c4; b = b + a
			a = a + c5; b = b + a
			a = a + c6; b = b + a
			a = a + c7; b = b + a
			a = a + c8; b = b + a
			i = i + 8
		end
		while i <= stop do
			a = a + byte(bytes, i); b = b + a
			i = i + 1
		end
		a, b = a % 65521, b % 65521
	end
	return format("%08x", b * 65536 + a)
end

-- ---------------------------------------------------------------------------
-- The envelope
-- ---------------------------------------------------------------------------

--- `!GK1!<kind>!<data>!<check>` for a table of data. Nil when the data cannot be written.
function Share.Pack(kind, data)
	if type(kind) ~= "string" or not kind:match("^[a-z]+$") then return nil end
	local bytes = Share.Encode(data)
	if not bytes then return nil end
	local body = Share.ToBase64(bytes)
	return "!GK" .. Share.FORMAT .. "!" .. kind .. "!" .. body .. "!" .. Share.Checksum(kind .. "!" .. bytes)
end

--- The kind and data of a pasted string, or nil and the reason in words.
function Share.Unpack(text)
	if type(text) ~= "string" then return nil, L["SHARE_NOT_OURS"] end
	if #text > Share.MAX_LENGTH then return nil, L["SHARE_TOO_LONG"] end
	text = text:gsub("^%s+", ""):gsub("%s+$", "")
	local version, kind, body, check = text:match("^!GK(%d+)!([a-z]+)!([%w%+/=%s]+)!(%x%x%x%x%x%x%x%x)$")
	if not version then
		if text:match("^!GK%d+!") then return nil, L["SHARE_DAMAGED"] end
		return nil, L["SHARE_NOT_OURS"]
	end
	if tonumber(version) > Share.FORMAT then return nil, format(L["SHARE_NEWER"], tonumber(version)) end
	local bytes = Share.FromBase64(body)
	if not bytes or Share.Checksum(kind .. "!" .. bytes) ~= check:lower() then return nil, L["SHARE_DAMAGED"] end
	local data = Share.Decode(bytes)
	if type(data) ~= "table" then return nil, L["SHARE_DAMAGED"] end
	return kind, data
end

-- ---------------------------------------------------------------------------
-- Who may do what (the permission check)
-- ---------------------------------------------------------------------------

--- What this character's guild rank lets it do, as the game says now.
function Share.Rights()
	return {
		invite = GK.API.CanGuildInvite() == true,
		remove = GK.API.CanGuildRemove() == true,
		promote = GK.API.CanGuildPromote() == true,
		demote = GK.API.CanGuildDemote() == true,
	}
end

local RIGHT_WORDS = { invite = "SHARE_RIGHT_INVITE", remove = "SHARE_RIGHT_REMOVE", promote = "SHARE_RIGHT_PROMOTE", demote = "SHARE_RIGHT_DEMOTE" }
local RIGHT_ORDER = { "invite", "remove", "promote", "demote" }

--- One line saying what this character's rank may and may not do: "Your rank can invite and remove;
--- it cannot promote or demote."
function Share.RightsText(rights)
	rights = rights or Share.Rights()
	local can, cannot = {}, {}
	for _, key in ipairs(RIGHT_ORDER) do
		local list = rights[key] and can or cannot
		list[#list + 1] = L[RIGHT_WORDS[key]]
	end
	if #cannot == 0 then return format(L["SHARE_RIGHTS_ALL"], GK.Text.NameList(can)) end
	if #can == 0 then return format(L["SHARE_RIGHTS_NONE"], GK.Text.NameList(cannot)) end
	return format(L["SHARE_RIGHTS_SOME"], GK.Text.NameList(can), GK.Text.NameList(cannot))
end

-- ---------------------------------------------------------------------------
-- Roles, contributed by the parts that own their data
-- ---------------------------------------------------------------------------

local roles, order = {}, {}

--- Adds a role a setup can be made for. `role`:
---   key       the kind in the string ("recruiter", "roster"): lowercase letters
---   title     a locale key: the button and the summary say it
---   needs     the rights the role's work takes ({ "invite" }, { "remove", "promote", "demote" })
---   collect   function(db) -> the role's data, from this GuildKeeper's settings
---   apply     function(db, data) -> lines saying what was replaced
---   lists     optional function(data) -> lines saying what the setup holds, for the summary
--- False when the key is taken or wrong.
function Share.AddRole(role)
	if type(role) ~= "table" or type(role.key) ~= "string" or not role.key:match("^[a-z]+$")
		or role.key == "results" or roles[role.key] or type(role.collect) ~= "function"
		or type(role.apply) ~= "function" then
		return false
	end
	roles[role.key] = role
	order[#order + 1] = role.key
	return true
end

--- The roles installed here, in the order they were added.
function Share.Roles()
	local out = {}
	for i, key in ipairs(order) do out[i] = roles[key] end
	return out
end

function Share.Role(key) return roles[key] end

-- ---------------------------------------------------------------------------
-- The watch list section of every setup (the core's own data)
-- ---------------------------------------------------------------------------

local function List(value)
	if type(value) == "table" then return value end
	if type(value) == "string" and value ~= "" then return { value } end
	return {}
end

--- The watch list as a setup carries it: every entry's id, character names, character ids, when it last
--- changed and whether it was taken off. Nothing else (no reason, evidence or Discord names).
function Share.WatchSection(db)
	local out = {}
	local entries = type(db.watchList) == "table" and type(db.watchList.entries) == "table" and db.watchList.entries or {}
	for id, entry in pairs(entries) do
		if type(entry) == "table" and type(id) == "string" then
			local names = {}
			for _, n in ipairs(List(entry.names)) do if type(n) == "string" then names[#names + 1] = n end end
			local guids = {}
			for _, g in ipairs(List(entry.guids)) do if type(g) == "string" then guids[#guids + 1] = g end end
			out[#out + 1] = { id = id, names = names, guids = guids, updatedAt = tonumber(entry.updatedAt) or 0,
				removed = entry.removed == true or nil }
		end
	end
	table.sort(out, function(a, b) return a.id < b.id end)
	return out
end

--- Takes a setup's watch list in: the newer copy of each entry wins (WatchList.Merge), so a person he took
--- off comes off here too. Returns how many entries changed and how many are listed now.
function Share.TakeWatch(section)
	local incoming = {}
	for _, e in ipairs(type(section) == "table" and section or {}) do
		if type(e) == "table" and type(e.id) == "string" then
			incoming[#incoming + 1] = {
				id = e.id, names = List(e.names), guids = List(e.guids), updatedAt = tonumber(e.updatedAt) or 0,
				removed = e.removed == true or nil, addedBy = "lead", reason = "", where = "lead",
				evidence = L["SHARE_WATCH_EVIDENCE"],
			}
		end
	end
	local changed = GK.WatchList.Merge(incoming)
	GK.Bus.Changed()
	return changed, GK.WatchList.Count()
end

-- ---------------------------------------------------------------------------
-- Export and import
-- ---------------------------------------------------------------------------

local function Me()
	local name, realm = GK.API.UnitName("player")
	return GK.TargetName(name, realm) or name or "?"
end
Share.Me = Me

--- A role's setup as a string, or nil and why.
function Share.Export(key)
	local role = roles[key]
	if not role then return nil, L["SHARE_NO_ROLE"] end
	local db = GK.db
	if not db then return nil, L["CFG_NOT_READY"] end
	local guild = GK.Ledger.GuildKey()
	if not guild then return nil, L["SHARE_NO_GUILD"] end
	local ok, data = pcall(role.collect, db)
	if not ok or type(data) ~= "table" then return nil, format(L["SHARE_COLLECT_FAILED"], tostring(data)) end
	local text = Share.Pack(key, {
		format = Share.FORMAT, guild = guild, from = Me(), at = GK.Now(), addon = GK.version,
		role = data, watch = Share.WatchSection(db),
		-- the removals (2026-12-04, Data/Departures.lua): names, when, version, cleared -- so a helper whose
		-- ledger is empty never asks anyone back whom the guild removed
		kicked = GK.Departures and GK.Departures.ShareSection(guild) or nil,
		-- the trim limits recommended (2026-12-06, Data/Trim.lua): taken as ceilings, never as the helper's own
		trim = GK.Trim and GK.Trim.Recommended() or nil,
	})
	if not text then return nil, L["SHARE_COLLECT_FAILED"]:format("?") end
	return text
end

--- Whether this GuildKeeper may take a setup in: a helper's (helper mode on), or one with no history of
--- its own in this guild. His own GuildKeeper, with years of contacts, refuses, so a setup pasted there by
--- mistake cannot replace his settings.
function Share.MayTakeSetup(db)
	if GK.Helper and GK.Helper.Active() then return true end
	local bucket = GK.Ledger.Bucket(GK.Ledger.GuildKey())
	local contacts = bucket and tonumber(bucket.count) or 0
	if contacts > 0 then return false, format(L["SHARE_HAS_HISTORY"], contacts) end
	return db ~= nil
end

--- Takes a pasted string in. Returns true and the lines saying what changed, or false and the reason.
function Share.Import(text)
	local db = GK.db
	if not db then return false, { L["CFG_NOT_READY"] } end
	local kind, payload = Share.Unpack(text)
	if not kind then return false, { payload } end
	local guild = GK.Ledger.GuildKey()
	if not guild then return false, { L["SHARE_NO_GUILD"] } end
	if type(payload.guild) ~= "string" or payload.guild ~= guild then
		return false, { format(L["SHARE_OTHER_GUILD"], tostring(payload.guild), guild) }
	end
	if kind == "results" then
		if not GK.Helper then return false, { L["SHARE_NO_ROLE"] } end
		return GK.Helper.TakeResults(payload)
	end
	local role = roles[kind]
	if not role then return false, { format(L["SHARE_PART_MISSING"], kind) } end
	local may, why = Share.MayTakeSetup(db)
	if not may then return false, { why } end
	-- Begun first: what a role applies (its lists, its exceptions' time) is kept in the state Begin prepares.
	local before = GK.Helper and GK.Helper.Keep()
	if GK.Helper then GK.Helper.Begin(kind, payload) end
	local ok, lines = pcall(role.apply, db, type(payload.role) == "table" and payload.role or {})
	if not ok and GK.Helper then GK.Helper.Restore(before) end
	if not ok then return false, { format(L["SHARE_APPLY_FAILED"], tostring(lines)) } end
	local out = { format(L["SHARE_IMPORTED"], L[role.title] or kind, tostring(payload.from)) }
	for _, line in ipairs(type(lines) == "table" and lines or {}) do out[#out + 1] = line end
	local changed, listed = Share.TakeWatch(payload.watch)
	out[#out + 1] = format(L["SHARE_WATCH_TAKEN"], listed, changed)
	-- a setup from before 2026-12-04 has no removals: nothing is said about them
	if type(payload.kicked) == "table" and GK.Departures then
		local kickChanged, kickBlocked = GK.Departures.TakeShare(payload.kicked, guild)
		out[#out + 1] = format(L["SHARE_KICKED_TAKEN"], kickBlocked, kickChanged)
	end
	-- a setup from before 2026-12-06 has no trim limits: nothing is said about them
	if type(payload.trim) == "table" and GK.Trim then
		out[#out + 1] = format(L["SHARE_TRIM_TAKEN"], GK.Trim.TakeRecommended(payload.trim, payload.from))
	end
	-- the permission check: the rights the role's work takes, said plainly when this rank lacks one
	local rights = Share.Rights()
	for _, need in ipairs(role.needs or {}) do
		if not rights[need] then out[#out + 1] = format(L["SHARE_RIGHT_MISSING"], L[RIGHT_WORDS[need]] or need) end
	end
	GK.Bus.Changed()
	return true, out
end
