select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Sources/ChatWatch.lua" -- stamp
-- ChatWatch.lua
-- Layer: source. Watches public channels for people asking for a guild.
--
-- The highest-intent cold source there is: someone who types "lf guild" has
-- announced the exact thing being offered. REQUIREMENTS §5.0 gives them the
-- interrupt treatment -- the next press handles them while they are still
-- looking, because a lead like this goes stale in minutes.
--
-- Keywords are inherently language-specific and there is no API to derive
-- them, so they ship in enUS and are user-editable. That is a real limitation
-- rather than an oversight: a German player must add their own phrases, and
-- the settings text says so.

local _, GK = ...
local L = GK.L

local ChatWatch = GK.NewModule("ChatWatch", "recruiting")

local db

-- Shipped defaults. Lowercase; matching is case-insensitive.
local SEED_KEYWORDS = {
	"lf guild", "lfguild", "looking for guild", "lfg guild",
	"need a guild", "any guilds recruiting", "guilds recruiting",
}

-- Channels worth watching, by their locale-independent event. Say and Yell are
-- deliberately excluded: they are proximity chat, and a keyword there is
-- usually conversation rather than a request.
-- CHAT_MSG_CHANNEL only. An earlier draft also registered
-- CHAT_MSG_GUILD_RECRUITMENT, which was assumed rather than verified --
-- Guild Finder channel traffic arrives through CHAT_MSG_CHANNEL like any
-- other channel, and registering a name the client does not know raises.
-- GK.On now survives that, but guessing at event names is not a habit worth
-- keeping just because the guard exists.
local EVENTS = {
	"CHAT_MSG_CHANNEL",
}

-- ---------------------------------------------------------------------------
-- Keywords
-- ---------------------------------------------------------------------------

function ChatWatch.Keywords()
	return db.chatKeywords
end

--- The stored form of a keyword: lowercased and trimmed.
---
--- ONE function, because add and remove were doing it differently. Add trimmed
--- and remove did not, so a keyword typed with a trailing space -- which the
--- slash command's `(.*)` capture passes through unchanged -- was stored
--- trimmed and then could not be removed by typing the same thing again. The
--- player sees it in the list and is told there is no such keyword.
---
--- Two sides of a lookup that normalise separately will eventually normalise
--- differently. This is the only place either of them does it.
--- **[O] G-18 is settled, and the answer is yes.** `/gkeeper diag` on the live
--- client at 12.1.0 reports `case folding beyond ASCII: true`, so matching here
--- really is case-insensitive for Cyrillic and accented Latin: a keyword
--- "гильдия" does match a message shouting "ГИЛЬДИЯ". No fold table is needed
--- and none should be added.
---
--- **THE TEST HARNESS DISAGREES WITH THE CLIENT ON THIS**, which is the part
--- worth carrying. string.lower calls C tolower and is locale dependent; under
--- LuaJIT on macOS it leaves both alphabets untouched, so the same expression
--- answers false there and true in the game.
---
--- The consequence is a trap in the obvious direction: someone reads this code,
--- runs it headlessly, sees "ГИЛЬДИЯ" fail to match, and adds a hand-written
--- fold table the client does not need -- fixing the harness by changing the
--- addon. Guides/AddonDevelopment.md §1be.
local function Normalise(text)
	if type(text) ~= "string" then return nil end
	text = text:lower():gsub("^%s+", ""):gsub("%s+$", "")
	if text == "" then return nil end
	return text
end

ChatWatch.Normalise = Normalise

function ChatWatch.AddKeyword(text)
	text = Normalise(text)
	if not text then return false end
	for i = 1, #db.chatKeywords do
		if db.chatKeywords[i] == text then return false end
	end
	db.chatKeywords[#db.chatKeywords + 1] = text
	return true
end

function ChatWatch.RemoveKeyword(text)
	text = Normalise(text)
	if not text then return false end
	for i = 1, #db.chatKeywords do
		if db.chatKeywords[i] == text then
			table.remove(db.chatKeywords, i)
			return true
		end
	end
	return false
end

--- The keywords as the Searching page's box shows them, and taking them from it: one line, separated by commas.
--- Each is stored as AddKeyword stores it, and a repeat is kept once.
function ChatWatch.KeywordText()
	return table.concat(db.chatKeywords, ", ")
end

function ChatWatch.SetKeywordText(text)
	local before = db.chatKeywords
	db.chatKeywords = {}
	for phrase in tostring(text or ""):gmatch("[^,]+") do ChatWatch.AddKeyword(phrase) end
	return table.concat(before, ",") ~= table.concat(db.chatKeywords, ",")
end

--- Whether a message asks for a guild.
---
--- Plain substring matching, not Lua patterns. A user-supplied keyword
--- containing a magic character -- "guild?" is the obvious one -- would either
--- error or match the wrong thing if treated as a pattern, and the person
--- typing it has no reason to know that.
function ChatWatch.Matches(message)
	if type(message) ~= "string" then return false end
	local lowered = message:lower()
	for i = 1, #db.chatKeywords do
		if lowered:find(db.chatKeywords[i], 1, true) then
			return true, db.chatKeywords[i]
		end
	end
	return false
end

-- ---------------------------------------------------------------------------
-- Throttle
-- ---------------------------------------------------------------------------
-- One person spamming a channel must not fill the queue with themselves, and
-- Queue.Add already dedupes -- but a chatty channel can still produce enough
-- churn to be worth damping at the source.

local recent = {}
local REPEAT_WINDOW = 300

local function SeenRecently(sender)
	local now = GK.API.GetTime()
	local last = recent[sender]
	if last and (now - last) < REPEAT_WINDOW then return true end
	recent[sender] = now
	return false
end

-- ---------------------------------------------------------------------------
-- Handling
-- ---------------------------------------------------------------------------

local function OnChannelMessage(message, sender)
	if not GK.Config.Get("chatWatchEnabled") then return end
	-- Hidden during a boss fight, a keystone or a match (Tracking/Observer.lua, OnSystemMessage): comparing it raises.
	if GK.API.IsSecret(message) or GK.API.IsSecret(sender) then return end
	if not sender or sender == "" then return end
	if not ChatWatch.Matches(message) then return end
	if SeenRecently(sender) then return end

	-- The player's own message must not queue the player.
	local me = GK.API.UnitName("player")
	if me and (sender == me or sender:match("^([^-]+)") == me) then return end

	local name, realm = GK.SplitFullName(sender)

	GK.Controller.Lead({
		name = name,
		realm = realm,
		fullName = GK.TargetName(name, realm) or sender,
		source = "chat",
		heardSaying = message,
	})
end

-- ---------------------------------------------------------------------------
-- Lifecycle
-- ---------------------------------------------------------------------------

function ChatWatch:OnInit(saved)
	db = saved
	db.chatKeywords = db.chatKeywords or {}

	if not db.chatKeywordsSeeded then
		for i = 1, #SEED_KEYWORDS do
			db.chatKeywords[#db.chatKeywords + 1] = SEED_KEYWORDS[i]
		end
		db.chatKeywordsSeeded = true
	end
end

function ChatWatch:OnEnable()
	for i = 1, #EVENTS do
		GK.On(EVENTS[i], OnChannelMessage)
	end
end
