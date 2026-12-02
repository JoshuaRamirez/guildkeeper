--[[ LibBlades-1.0 -- the shared standard library of the Blades of Law addons.

WHY IT EXISTS. Ten addons, on three clients, each wrote its own copy of the same dozen helpers:
splitting "Name-Realm", printing with a coloured tag, a one-frame event dispatcher, a C_Timer
wrapper, saved-variable defaults, the 255-byte chat limit. The copies disagreed. GuildCourier's
realm key dropped apostrophes; GuildHallAttendance keyed realms with their spaces; GuildKeeper's
timer ran a delayed call IMMEDIATELY when C_Timer was missing, which GuildPrune had already found
to be wrong and fixed in its own copy only. One copy, tested once, ends that (Libs/README.md has
the table of what each piece replaces).

HOW IT LOADS. Embedded, the Ace3 way: each addon carries a copy under Libs/ and lists LibStub and
this file in its .toc before its own files. LibStub keeps ONE instance per session and the newest
MINOR wins, so two addons carrying different copies agree on one implementation. The rules that
makes necessary, kept below:
  * MINOR is a whole number, raised by one on every change (LibStub reads only the first run of
    digits, so "1.10" would read as 1).
  * The library table is upgraded IN PLACE: every section is `lib.X = lib.X or {}` and then its
    functions are (re)assigned, so an older copy that loaded first is replaced function by function.
  * Nothing here holds per-addon state. Anything stateful (a dispatcher, a logger) is an object a
    caller makes with New and owns.
  * Nothing here creates a frame, registers an event or reads a client global at LOAD. Every client
    global is read when a function is called, so a test can change the client under it and a
    missing API is found where it is used rather than at login.

WHICH CLIENT. Flavor.Get() is the ONE place that decides retail, Forever or Mists of Pandaria
Classic. Its sources are in Libs/README.md; the per-client facts it relies on are graded in that
client's own SOURCES.md, never borrowed across.
]]

local MAJOR, MINOR = "LibBlades-1.0", 1

local LibStub = _G.LibStub
assert(LibStub, MAJOR .. " needs LibStub loaded before it (list Libs/LibStub/LibStub.lua first in the .toc)")

---@class LibBlades
local lib = LibStub:NewLibrary(MAJOR, MINOR)
if not lib then return end -- an equal or newer copy is already loaded

-- ---------------------------------------------------------------------------
-- Text
-- ---------------------------------------------------------------------------

---@class LibBladesText
local Text = lib.Text or {}
lib.Text = Text

--- Leading and trailing whitespace removed. Anything that is not a string becomes "".
---@param s any
---@return string
function Text.Trim(s)
	if type(s) ~= "string" then return "" end
	return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

--- Trimmed, with every run of whitespace inside turned into one space.
---@param s any
---@return string
function Text.Squash(s)
	return (Text.Trim(s):gsub("%s+", " "))
end

--- How many keys a table has (pairs, not #). Zero for anything that is not a table.
---@param t any
---@return integer
function Text.CountKeys(t)
	local n = 0
	if type(t) ~= "table" then return n end
	for _ in pairs(t) do n = n + 1 end
	return n
end

-- ---------------------------------------------------------------------------
-- Flavor: which client this is
-- ---------------------------------------------------------------------------

---@class LibBladesFlavor
local Flavor = lib.Flavor or {}
lib.Flavor = Flavor

Flavor.RETAIL = "retail"
Flavor.FOREVER = "forever"
Flavor.MISTS = "mists"
Flavor.CLASSIC = "classic"
Flavor.UNKNOWN = "unknown"

-- WOW_PROJECT_ID values, used when the client does not define the constant's NAME. 1, 2 and 19
-- are Blizzard's own (Blizzard_FrameXMLBase/Mists/Constants.lua); 18 (WOW_PROJECT_CAMELOT,
-- Forever) is set by the client rather than by Lua and is taken from DBM and the wiki.
local PROJECT_MAINLINE, PROJECT_CLASSIC, PROJECT_CAMELOT, PROJECT_MISTS = 1, 2, 18, 19

--- The client's interface number (`select(4, GetBuildInfo())`), or nil when it cannot be read.
---@return integer|nil
function Flavor.Interface()
	local getBuildInfo = _G.GetBuildInfo
	if type(getBuildInfo) ~= "function" then return nil end
	local _, _, _, toc = getBuildInfo()
	return tonumber(toc)
end

--- Whether the client's project id is the one the named constant holds (or `fallback`, where the
--- client does not define that name).
local function IsProject(id, constant, fallback)
	return id ~= nil and id == (_G[constant] or fallback)
end

--- Whether an interface number is known and in [low, high).
local function Within(toc, low, high)
	return toc ~= nil and toc >= low and toc < high
end

local function RegionalNamesOn()
	local regionalNames = _G.RegionalUniqueNamesEnabled
	return type(regionalNames) == "function" and regionalNames() and true or false
end

--- Which client this is: "retail", "forever", "mists", "classic" or "unknown".
---
--- In order, and the order matters:
---   1. WOW_PROJECT_ID says Forever (18).
---   2. The interface number is 16000-19999: Forever. Builds before 1.60.1 reported project 1
---      (retail), so the id alone would call them retail.
---   3. Project 19 or an interface in 50000-59999: Mists of Pandaria Classic.
---   4. Project 1 or an interface of 100000 and up: retail. Before the name switch below, so a
---      retail client is never read as Forever whatever that switch says.
---   5. RegionalUniqueNamesEnabled() is true: Forever (GuildKeeper's first signal, kept for a
---      client that reports neither an id nor a build).
---   6. Project 2 or an interface below 16000: Classic Era.
---
--- Computed on every call, not cached: a few global reads, and a test can change the client.
---@return string
function Flavor.Get()
	local id, toc = _G.WOW_PROJECT_ID, Flavor.Interface()
	if IsProject(id, "WOW_PROJECT_CAMELOT", PROJECT_CAMELOT) or Within(toc, 16000, 20000) then
		return Flavor.FOREVER
	end
	if IsProject(id, "WOW_PROJECT_MISTS_CLASSIC", PROJECT_MISTS) or Within(toc, 50000, 60000) then
		return Flavor.MISTS
	end
	if IsProject(id, "WOW_PROJECT_MAINLINE", PROJECT_MAINLINE) or Within(toc, 100000, math.huge) then
		return Flavor.RETAIL
	end
	if RegionalNamesOn() then return Flavor.FOREVER end
	if IsProject(id, "WOW_PROJECT_CLASSIC", PROJECT_CLASSIC) or Within(toc, -math.huge, 16000) then
		return Flavor.CLASSIC
	end
	return Flavor.UNKNOWN
end

---@return boolean
function Flavor.IsForever() return Flavor.Get() == Flavor.FOREVER end
---@return boolean
function Flavor.IsRetail() return Flavor.Get() == Flavor.RETAIL end
---@return boolean
function Flavor.IsMists() return Flavor.Get() == Flavor.MISTS end

-- ---------------------------------------------------------------------------
-- Names: characters, realms and Forever's rulesets
-- ---------------------------------------------------------------------------

---@class LibBladesNames
local Names = lib.Names or {}
lib.Names = Names

-- Forever has no realms; GetRealmName() answers "Forever" and a character belongs to a RULESET
-- (Forever/Guides/AddonDevelopment.md §1g). A "realm" that is one of these is a ruleset.
local RULESETS = {
	Normal = true, PvP = true, Roleplay = true, RoleplayPvP = true,
	["Roleplay PvP"] = true, Hardcore = true, Forever = true,
}
-- The ones that name a specific ruleset ("Forever" names the client, not a ruleset).
local SPECIFIC_RULESETS = {
	Normal = true, PvP = true, Roleplay = true, RoleplayPvP = true, Hardcore = true,
}

---@param realm any
---@return boolean
function Names.IsRuleset(realm)
	return type(realm) == "string" and RULESETS[realm] == true
end

--- A realm the way the client addresses whispers and mail: spaces, hyphens and periods removed,
--- APOSTROPHES KEPT ("Twilight's Hammer" -> "Twilight'sHammer"; Retail/Guides/AddonDevelopment.md
--- §1ax). nil for anything empty.
---@param realm any
---@return string|nil
function Names.NormalizeRealm(realm)
	if type(realm) ~= "string" or realm == "" then return nil end
	realm = realm:gsub("[%s%-%.]", "")
	if realm == "" then return nil end
	return realm
end

local function CapitaliseSegment(seg)
	local first, rest = seg:match("^([%z\1-\127\194-\244][\128-\191]*)(.*)$")
	if not first then return seg end
	return first:upper() .. rest:lower()
end

--- Each word and hyphen segment capitalised ("john thornbridge" -> "John Thornbridge"), without
--- splitting a multibyte character; whitespace squashed. nil for anything empty.
---@param name any
---@return string|nil
function Names.Format(name)
	if type(name) ~= "string" then return nil end
	name = Text.Squash(name)
	if name == "" then return nil end
	local words = {}
	for word in name:gmatch("%S+") do
		local parts = {}
		for seg in word:gmatch("[^%-]+") do
			parts[#parts + 1] = CapitaliseSegment(seg)
		end
		words[#words + 1] = table.concat(parts, "-")
	end
	return table.concat(words, " ")
end

local function Choose(value, default)
	if value == nil then return default() end
	return value
end

--- Whether `name` has the shape of a character name: one word, "Name-Realm" with no spaces, or on
--- Forever two words ("John Thornbridge"; Forever/Guides/AddonDevelopment.md §1f). Never three.
---@param name any
---@param forever? boolean defaults to Flavor.IsForever()
---@return boolean
function Names.IsValid(name, forever)
	if type(name) ~= "string" then return false end
	local trimmed = Text.Squash(name)
	if trimmed == "" then return false end
	if trimmed:find("-", 1, true) then
		return not trimmed:find("%s")
	end
	if not trimmed:find("%s") then return true end
	local _, second = trimmed:match("^(%S+)%s+(%S+)$")
	if not second then return false end
	return Choose(forever, Flavor.IsForever) == true
end

--- The string to address a whisper, an invite or a macro line to. On Forever, a ruleset "realm"
--- or a two-part name, the name alone: Forever addresses players by name and never by
--- "Name-Ruleset" (§1g). Elsewhere "Name-Realm" when a realm is given.
---@param name any
---@param realm? string
---@param forever? boolean defaults to Flavor.IsForever()
---@return string|nil
function Names.Target(name, realm, forever)
	if type(name) ~= "string" or name == "" then return nil end
	if not realm or realm == "" then return name end
	if Choose(forever, Flavor.IsForever) or Names.IsRuleset(realm) or name:find("%s") then
		return name
	end
	return name .. "-" .. realm
end

local function Resolve(value)
	if type(value) == "function" then return value() end
	return value
end

--- "Name-Realm" split into the name and the NORMALISED realm. A bare one- or two-part name gets
--- `home` (the player's own normalised realm, or on Forever the ruleset). On Forever a suffix that
--- is not a specific ruleset is replaced by `home` too. `home` may be a function, called only when
--- it is needed. Returns nil, nil for anything empty.
---@param full any
---@param home? string|fun():string|nil
---@param forever? boolean defaults to Flavor.IsForever()
---@return string|nil name
---@return string|nil realm
function Names.Split(full, home, forever)
	if type(full) ~= "string" or full == "" then return nil, nil end
	full = Text.Squash(full)
	if full == "" then return nil, nil end

	local name, realm = full:match("^([^-]+)-(.+)$")
	if name then
		name = Text.Trim(name)
		local norm = Names.NormalizeRealm(realm)
		if Choose(forever, Flavor.IsForever) and not SPECIFIC_RULESETS[norm] then
			norm = Resolve(home) or norm
		end
		return name, norm
	end
	return full, Resolve(home)
end

--- The name without any "-Realm" suffix; nil for anything empty.
---@param full any
---@return string|nil
function Names.Short(full)
	if type(full) ~= "string" then return nil end
	local short = Text.Trim((full:gsub("%-.*$", "")))
	if short == "" then return nil end
	return short
end

--- A lookup key for a character: "name-realm" lowercased, the realm normalised. A bare name is
--- keyed on `home`, so "Kuhl" and "Kuhl-Blackrock" are one key on Blackrock. nil for nothing.
---@param full any
---@param home? string|fun():string|nil
---@return string|nil
function Names.Key(full, home)
	local name, realm = Names.Split(full, home, false)
	if not name then return nil end
	if realm then return (name .. "-" .. realm):lower() end
	return name:lower()
end

-- ---------------------------------------------------------------------------
-- Chat: the 255-byte limit, splitting, secrets and lockdown
-- ---------------------------------------------------------------------------

---@class LibBladesChat
local Chat = lib.Chat or {}
lib.Chat = Chat

--- The most one chat message carries, in BYTES: the unit the client counts and the unit Lua's `#`
--- and string.sub work in (Retail/Guides/AddonDevelopment.md §1ea; Forever's §1l).
Chat.LIMIT = 255

---@param b integer|nil
---@return boolean
function Chat.IsContinuationByte(b)
	return b ~= nil and b >= 0x80 and b < 0xC0
end

--- At most `limit` bytes of `text`, never cutting inside a UTF-8 character.
---@param text any
---@param limit? integer defaults to Chat.LIMIT
---@return string
function Chat.Truncate(text, limit)
	if type(text) ~= "string" then return "" end
	limit = tonumber(limit) or Chat.LIMIT
	if #text <= limit then return text end
	local k = limit
	while k > 0 and Chat.IsContinuationByte(text:byte(k + 1)) do
		k = k - 1
	end
	return text:sub(1, k)
end

--- `text` as messages of at most `limit` bytes (default 255), in order. Where it cuts, best first:
---   1. after the last sentence (". ", "! ", "? ", optionally closed by a quote or bracket) that
---      fits, if that keeps at least half the limit -- so a message does not end mid-thought;
---   2. at the last space that fits;
---   3. only inside one unbroken run longer than the limit (a URL): at the last whole UTF-8
---      character that fits.
--- The space at a cut is dropped, so table.concat(parts, " ") gives back single-spaced input;
--- the ends are trimmed. Blank input gives an empty list. Pure: testable byte for byte.
---@param text any
---@param limit? integer
---@return string[]
function Chat.Split(text, limit)
	limit = tonumber(limit) or Chat.LIMIT
	if limit < 4 then limit = 4 end
	local parts = {}
	if type(text) ~= "string" then return parts end
	local rest = Text.Trim(text)

	while #rest > limit do
		local lastSpace, lastSentence = nil, nil
		-- A space AT limit + 1 is a valid cut too: the part before it is exactly `limit` bytes.
		for s = 2, limit + 1 do
			if rest:byte(s) == 32 then
				lastSpace = s
				if s - 1 >= limit / 2
					and rest:sub(1, s - 1):match("[%.!?][\"')%]]*$") then
					lastSentence = s
				end
			end
		end

		local cut = lastSentence or lastSpace
		local part, after
		if cut then
			part = rest:sub(1, cut - 1):gsub("%s+$", "")
			after = rest:sub(cut + 1)
		else
			local k = limit
			while k > 1 and Chat.IsContinuationByte(rest:byte(k + 1)) do
				k = k - 1
			end
			part = rest:sub(1, k)
			after = rest:sub(k + 1)
		end

		if part ~= "" then parts[#parts + 1] = part end
		rest = after:gsub("^%s+", "")
	end

	if rest ~= "" then parts[#parts + 1] = rest end
	return parts
end

--- True for a value the client will not let addon code read. In a keystone, a rated match or an
--- encounter the client hands addons SECRET chat values, and type() still says "string"
--- (GuildKeeper, 2026-09-16; Retail/Guides/AddonDevelopment.md §5). issecretvalue arrived in 12.0.0;
--- where it is absent nothing is secret.
---@param v any
---@return boolean
function Chat.IsSecret(v)
	local isSecret = _G.issecretvalue
	return type(isSecret) == "function" and isSecret(v) and true or false
end

--- True while the client refuses addon chat (an encounter or a rated match). False where the
--- client has no such call.
---@return boolean
function Chat.InLockdown()
	local chatInfo = _G.C_ChatInfo
	local lockdown = type(chatInfo) == "table" and chatInfo.InChatMessagingLockdown
	if type(lockdown) ~= "function" then return false end
	return lockdown() == true
end

-- ---------------------------------------------------------------------------
-- Store: saved variables -- defaults, repair and migrations
-- ---------------------------------------------------------------------------

---@class LibBladesStore
local Store = lib.Store or {}
lib.Store = Store

--- A deep copy of a table (anything else is returned as it is).
---@generic T
---@param source T
---@return T
function Store.Copy(source)
	if type(source) ~= "table" then return source end
	local out = {}
	for key, value in pairs(source) do
		out[key] = Store.Copy(value)
	end
	return out
end

--- `saved` reconciled against `defaults`, in place where it is a table.
---
--- Repairs the smallest broken unit: an ABSENT key is filled from its default (a fill, not a
--- loss); a key of the WRONG TYPE is replaced and counted as a loss; a table default recurses.
--- Keys the defaults do not know are KEPT: they may belong to a newer version the player
--- downgraded from, and dropping them is silent data loss. Defaults are copied, never shared.
---@param saved any
---@param defaults table
---@return table repaired
---@return integer losses
---@return integer fills
function Store.Reconcile(saved, defaults)
	local losses, fills = 0, 0
	if type(saved) ~= "table" then
		return Store.Copy(defaults), 1, 0
	end
	for key, default in pairs(defaults) do
		local value = saved[key]
		if value == nil then
			saved[key] = Store.Copy(default)
			fills = fills + 1
		elseif type(default) == "table" then
			local repaired, subLosses, subFills = Store.Reconcile(value, default)
			saved[key] = repaired
			losses, fills = losses + subLosses, fills + subFills
		elseif type(value) ~= type(default) then
			saved[key] = default
			losses = losses + 1
		end
	end
	return saved, losses, fills
end

--- Runs `migrations[v]` (v -> v + 1) from the saved version up to `current`, one step at a time.
---
--- The saved version is `db[versionKey]` (default "schemaVersion"); absent or unreadable counts
--- as 0. Data from a NEWER version is not touched at all and nil is returned with the version
--- found: migrating backwards is guesswork, and a player who downgrades for a day should not lose
--- a year of data to it. A missing step, or a step that raises, stops the walk where it is; the
--- caller repairs from there. The version key is set to `current` either way.
---@param db table
---@param migrations table<integer, fun(db: table): table>
---@param current integer
---@param versionKey? string
---@return table|nil db nil when the data is from a future version
---@return integer found the version the data was saved at
---@return integer reached the last version a migration reached (== found when none ran)
function Store.Migrate(db, migrations, current, versionKey)
	versionKey = versionKey or "schemaVersion"
	local found = tonumber(db[versionKey]) or 0
	if found > current then return nil, found, found end
	local from = found
	while from < current do
		local step = migrations[from]
		if not step then break end
		local ok, result = pcall(step, db)
		if not ok or type(result) ~= "table" then break end
		db = result
		from = from + 1
	end
	db[versionKey] = current
	return db, found, from
end

-- ---------------------------------------------------------------------------
-- Events: one frame per addon, handlers by event name
-- ---------------------------------------------------------------------------

---@class LibBladesEvents
local Events = lib.Events or {}
lib.Events = Events

---@class LibBladesDispatcher
---@field frame table the event frame
---@field handlers table<string, function[]>
---@field passEvent boolean
---@field onError fun(event: string, err: string)|nil
---@field onMissing fun(event: string)|nil
local Dispatcher = lib.Dispatcher or {}
lib.Dispatcher = Dispatcher
Dispatcher.__index = Dispatcher

--- Runs every handler for `event`. ITERATES A COPY: a handler may unregister itself (or another)
--- from inside itself, and removing from the list being walked skips the handler after it --
--- GuildPrune lost a roster callback that way. A handler that raises is reported through onError
--- and the rest still run.
---@param event string
function Dispatcher:Dispatch(event, ...)
	local list = self.handlers[event]
	if not list then return end
	local snapshot = {}
	for i = 1, #list do snapshot[i] = list[i] end
	for i = 1, #snapshot do
		local ok, err
		if self.passEvent then
			ok, err = pcall(snapshot[i], event, ...)
		else
			ok, err = pcall(snapshot[i], ...)
		end
		if not ok and self.onError then self.onError(event, tostring(err)) end
	end
end

--- Registers `fn` for `event`; several may share an event and run in registration order.
--- RegisterEvent RAISES on an event the client does not have, and an event can vanish in a
--- patch, so it is guarded: the addon loses one signal, onMissing says which, and false is
--- returned. Returns true otherwise.
---@param event string
---@param fn function
---@return boolean
function Dispatcher:On(event, fn)
	local list = self.handlers[event]
	if not list then
		local ok = pcall(self.frame.RegisterEvent, self.frame, event)
		if not ok then
			if self.onMissing then self.onMissing(event) end
			return false
		end
		list = {}
		self.handlers[event] = list
	end
	list[#list + 1] = fn
	return true
end

--- Removes `fn` from `event`. The frame stops listening when the last handler goes.
---@param event string
---@param fn function
function Dispatcher:Off(event, fn)
	local list = self.handlers[event]
	if not list then return end
	for i = #list, 1, -1 do
		if list[i] == fn then table.remove(list, i) end
	end
	if #list == 0 then
		self.handlers[event] = nil
		pcall(self.frame.UnregisterEvent, self.frame, event)
	end
end

---@class LibBladesDispatcherOptions
---@field name? string
---@field passEvent? boolean
---@field onError? fun(event: string, err: string)
---@field onMissing? fun(event: string)

--- A new dispatcher with its own frame.
---   name       the frame's global name (optional)
---   passEvent  handlers receive (event, ...) rather than (...)
---   onError    function(event, err) for a handler that raised
---   onMissing  function(event) for an event the client refused to register
---@param opts? LibBladesDispatcherOptions
---@return LibBladesDispatcher
function Events.New(opts)
	opts = opts or {}
	local d = setmetatable({
		handlers = {},
		passEvent = opts.passEvent == true,
		onError = opts.onError,
		onMissing = opts.onMissing,
	}, Dispatcher)
	d.frame = _G.CreateFrame("Frame", opts.name)
	d.frame:SetScript("OnEvent", function(_, event, ...) d:Dispatch(event, ...) end)
	return d
end

-- ---------------------------------------------------------------------------
-- Timer
-- ---------------------------------------------------------------------------

---@class LibBladesTimer
local Timer = lib.Timer or {}
lib.Timer = Timer

--- Runs `fn` after `delay` seconds and returns true. A MISSING C_Timer IS REFUSED, never fallen
--- back from by calling `fn` now: that inverts every caller -- a timeout fires before the thing it
--- waits for, a verification runs before the act -- which is what GuildPrune found and fixed
--- (Retail/Addons/GuildPrune/Core.lua, 2026-09). Returns false and schedules nothing instead.
---@param delay number
---@param fn function
---@return boolean scheduled
function Timer.After(delay, fn)
	local timer = _G.C_Timer
	if type(timer) == "table" and type(timer.After) == "function" then
		timer.After(delay, fn)
		return true
	end
	return false
end

-- ---------------------------------------------------------------------------
-- Slash commands
-- ---------------------------------------------------------------------------

---@class LibBladesSlash
local Slash = lib.Slash or {}
lib.Slash = Slash

--- A slash command's text as its verb, LOWERCASED, and the rest, trimmed with its case KEPT --
--- the rest is often a character name or a message, and lowercasing it (as two addons did) turns
--- "John Thornbridge" into a name the client cannot find.
---@param msg any
---@return string verb
---@return string rest
function Slash.Split(msg)
	local verb, rest = Text.Trim(msg):match("^(%S*)%s*(.-)$")
	return (verb or ""):lower(), rest or ""
end

-- ---------------------------------------------------------------------------
-- Log: a coloured, tagged line in the chat frame
-- ---------------------------------------------------------------------------

---@class LibBladesLog
local Log = lib.Log or {}
lib.Log = Log

local function Body(fmt, ...)
	if select("#", ...) > 0 then return string.format(fmt, ...) end
	return fmt
end

local function DefaultOutput(line)
	local frame = _G.DEFAULT_CHAT_FRAME
	if frame and frame.AddMessage then frame:AddMessage(line) end
end

---@class LibBladesLogger
---@field Print fun(fmt: any, ...: any)
---@field Warn fun(fmt: any, ...: any)
---@field Debug fun(fmt: any, ...: any)
---@field prefix string

---@class LibBladesLogOptions
---@field tag string
---@field color? string
---@field debug? fun(): boolean
---@field output? fun(line: string)

--- A logger for one addon. `opts.tag` is the addon's name; `opts.color` its six-digit hex colour;
--- `opts.debug` a function answering whether debug lines are on (read on every call);
--- `opts.output` where a line goes (default the default chat frame, skipped when it is absent).
--- Print(fmt, ...) formats only when arguments follow, so a "%" in a plain message is safe.
---@param opts LibBladesLogOptions
---@return LibBladesLogger
function Log.New(opts)
	local prefix = "|cff" .. (opts.color or "ffd100") .. opts.tag .. "|r: "
	local output = opts.output or DefaultOutput
	local debug = opts.debug
	local logger = { prefix = prefix }
	function logger.Print(fmt, ...)
		output(prefix .. tostring(Body(fmt, ...)))
	end
	function logger.Warn(fmt, ...)
		output(prefix .. "|cffff6060" .. tostring(Body(fmt, ...)) .. "|r")
	end
	function logger.Debug(fmt, ...)
		if not (debug and debug()) then return end
		output(prefix .. "|cff888888[dbg]|r " .. tostring(Body(fmt, ...)))
	end
	return logger
end

-- ---------------------------------------------------------------------------
-- Addon metadata and client API lookup
-- ---------------------------------------------------------------------------

---@class LibBladesAddon
local Addon = lib.Addon or {}
lib.Addon = Addon

--- A .toc field (`## Version:` and so on) for `addon`, or nil. C_AddOns.GetAddOnMetadata first
--- (the global was removed from retail); it RAISES for an addon the client does not know, where
--- the old global answered nil, so it is guarded.
---@param addon string
---@param field string
---@return string|nil
function Addon.Metadata(addon, field)
	local addOns = _G.C_AddOns
	local get = type(addOns) == "table" and addOns.GetAddOnMetadata or _G.GetAddOnMetadata
	if type(get) ~= "function" then return nil end
	local ok, value = pcall(get, addon, field)
	if ok then return value end
	return nil
end

--- The function at a dotted path ("C_GuildInfo.Invite") in the global table, or nil when any link
--- is absent or the end is not a function: what a removed or renamed API looks like.
---@param path string
---@return function|nil
function Addon.Resolve(path)
	local node = _G
	for segment in path:gmatch("[^.]+") do
		if type(node) ~= "table" then return nil end
		node = node[segment]
	end
	if type(node) == "function" then return node end
	return nil
end

lib.MINOR = MINOR
