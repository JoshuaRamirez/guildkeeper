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

-- What makes "lf guild" something else when it comes next: "lf guildies", "looking for guild members", "need a
-- guildmate" (another guild's recruiter), "lf guild sigs", "need a guild charter signed" (its founder). English, as the
-- shipped keywords are.
local OFFERS = { "ies", "ie", "mate", "member", "sig", "charter" }
local OFFER_WORDS = { run = true, runs = true, group = true, bank = true, vendor = true, name = true, tabard = true }

--- Whether the text after a keyword, from `at`, turns it from asking for a guild into something else.
local function IsOffer(text, at)
	local rest = text:sub(at):gsub("^[%s%-]+", "")
	for i = 1, #OFFERS do
		if rest:sub(1, #OFFERS[i]) == OFFERS[i] then return true end
	end
	return OFFER_WORDS[rest:match("^%a+") or ""] == true
end

-- WORDS IN BETWEEN (2026-12-22). In the guild lead's archived channels, 330 different lines with "guild" in them, the
-- phrases found 12 people asking for one and missed about 30, who said what kind: "lf leveling guild", "looking for a
-- casual guild", "lf a guild". So "<phrase> guild" also matches with a few describing words before "guild", in a short
-- line that is not itself an advertisement: those name their guild in brackets, ask "looking for a fun guild?" of the
-- reader, or look for people ("lf healers for our guild").
local DESCRIBED_MAX_LENGTH = 120
local DESCRIBED_MAX_WORDS = 5
local NOT_DESCRIBING = {
	["to"] = true, ["for"] = true, ["in"] = true, our = true, my = true, more = true, new = true, with = true, who = true,
	members = true, people = true, players = true, player = true, someone = true, anyone = true, signatures = true,
	["from"] = true, of = true, the = true, this = true, that = true, your = true, his = true, her = true, their = true,
}
local ANY_GUILD_WANTS = { "^recruiting", "^needs? ", "^looking for ", "^lf ", "^taking ", "^accepting " }

--- Whether a line reads as somebody's advertisement: a guild's name in brackets, or words said to the reader.
local function IsAdvert(lowered)
	return lowered:find("[<>%[%]{}]") ~= nil or lowered:find("recruiting", 1, true) ~= nil
		or lowered:find("you are looking", 1, true) ~= nil or lowered:find("youre looking", 1, true) ~= nil
		or lowered:find("you're looking", 1, true) ~= nil or lowered:find("are looking for", 1, true) ~= nil
		or lowered:find("join us", 1, true) ~= nil
end

--- Whether the words between a phrase and "guild" say what kind of guild.
local function Describes(words)
	if words:find("[%d%.!%?:;]") then return false end
	local n = 0
	for word in words:gmatch("%S+") do
		n = n + 1
		if NOT_DESCRIBING[word] then return false end
	end
	return n > 0 and n <= DESCRIBED_MAX_WORDS
end

--- "lf leveling guild" for the keyword "lf guild".
local function MatchesDescribed(lowered, keyword)
	local head = keyword:match("^(.-) guild$")
	-- "lfg" is mostly a dungeon group: "lfg deadmines, guild run"
	if not head or head == "lfg" or #lowered > DESCRIBED_MAX_LENGTH or lowered:find("?", 1, true) or IsAdvert(lowered) then
		return false
	end
	local article = head:match(" (an?)$")
	if article then head = head:sub(1, -#article - 2) end
	local s, e = lowered:find(head, 1, true)
	while s do
		if (s == 1 or not lowered:sub(s - 1, s - 1):find("%w")) and lowered:sub(e + 1, e + 1) == " " then
			local g, h = lowered:find("%f[%w]guild", e + 1)
			if g then
				local words = lowered:sub(e + 2, g - 1)
				-- "need a guild" keeps its article: "need tank, guild run" asks for no guild
				if (not article or words:find("^an? ")) and Describes(words) and not IsOffer(lowered, h + 1)
					and lowered:sub(h + 1, h + 1) ~= "s" then
					return true
				end
			end
		end
		s, e = lowered:find(head, e + 1, true)
	end
	return false
end

--- "any casual guilds looking for members?" and "any guild need a tank" for the keyword "any guilds recruiting".
local function MatchesAnyGuild(lowered, keyword)
	if keyword ~= "any guilds recruiting" or #lowered > DESCRIBED_MAX_LENGTH then return false end
	local words, rest = lowered:match("%f[%w]any (.-)guilds? (.+)$")
	if not words or lowered:find("[<>%[%]{}]") or not (words == "" or Describes(words)) then return false end
	for i = 1, #ANY_GUILD_WANTS do
		if rest:find(ANY_GUILD_WANTS[i]) then return true end
	end
	return false
end

--- Whether a phrase starts inside another word: "lf guild" in "wolf guild". Only for a phrase of several words: a
--- single word of the player's own ("gilde") may be meant to be found inside a longer one ("Raidgilde").
local function StartsInsideWord(lowered, keyword, s)
	return s > 1 and keyword:find("^%w+%s") ~= nil and lowered:find("^%w", s - 1) ~= nil
end

--- Whether a message asks for a guild.
---
--- A phrase that ends in "guild" is passed over where the next word makes it an advertisement (IsOffer): the recruiter
--- of another guild was put in the queue as somebody looking for one (2026-12-22). Describing words may stand
--- before "guild" (MatchesDescribed).
---
--- Plain substring matching, not Lua patterns. A user-supplied keyword
--- containing a magic character -- "guild?" is the obvious one -- would either
--- error or match the wrong thing if treated as a pattern, and the person
--- typing it has no reason to know that.
function ChatWatch.Matches(message)
	if type(message) ~= "string" then return false end
	local lowered = message:lower()
	for i = 1, #db.chatKeywords do
		local keyword = db.chatKeywords[i]
		local s, e = lowered:find(keyword, 1, true)
		while s do
			if not StartsInsideWord(lowered, keyword, s)
				and not (keyword:sub(-5) == "guild" and IsOffer(lowered, e + 1)) then
				return true, keyword
			end
			s, e = lowered:find(keyword, e + 1, true)
		end
		if MatchesDescribed(lowered, keyword) or MatchesAnyGuild(lowered, keyword) then return true, keyword end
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
