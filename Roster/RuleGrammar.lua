select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Roster/RuleGrammar.lua" -- stamp
-- RuleGrammar.lua
-- Layer: roster. A rule as one line of text, and back.
--
-- A RULE IS A SENTENCE, and this is its written form:
--
--   promote "Trials to members" from 5 to 4 atrank 14d active 30d
--   kick "Long inactive" inactive 90d inguild 14d levels 1-80
--   demote "Lapsed" from 1,2,3 to 4 inactive 60d skipnote "on leave"
--   promote "Neophyte to Acolyte" from 5 to 4 inguild 10d discord claimed
--   promote "Adept to Knight" from 3 to 2 inguild 3m discord claimed levels 60 website-later addons-later 10d
--
-- One grammar serves four jobs, which is the reason it exists at all rather
-- than a form per job: the slash command parses it (USE-CASES.md UC-A2), the
-- editor page shows and parses it, `rules set` parses a fragment of it as an
-- edit, and `rules export` renders it -- so a rule set travels between
-- characters as lines of the same text an operator would have typed
-- (UC-A7). A frame laid over a grammar can be replaced; a grammar reverse
-- engineered from a frame cannot.
--
-- PURE. Nothing here reads the client except the optional rank-name lookup
-- handed in by the caller, so every production can be asserted headless.
-- Validation of the RESULT -- a promotion that does not go up, a kick with a
-- target -- is Roster/Rules.lua's, and is not repeated here: this file decides
-- whether the text is well formed, that one decides whether the rule is.

local _, GK = ...
local L = GK.L

local Grammar = GK.NewModule("RuleGrammar", "roster")

local UNIT_SUFFIX = { d = "day", w = "week", m = "month", y = "year" }
local SUFFIX_OF = { day = "d", week = "w", month = "m", year = "y" }

-- ---------------------------------------------------------------------------
-- Tokens
-- ---------------------------------------------------------------------------

--- Splits on whitespace, keeping a double-quoted run as one token without its
--- quotes. An unterminated quote runs to the end of the line, which is the
--- forgiving reading and the one an operator mid-typing wants.
function Grammar.Tokens(text)
	local out = {}
	local i, n = 1, #text
	while i <= n do
		local c = text:sub(i, i)
		if c:match("%s") then
			i = i + 1
		elseif c == '"' then
			local close = text:find('"', i + 1, true)
			local stop = close or (n + 1)
			out[#out + 1] = { text = text:sub(i + 1, stop - 1), quoted = true }
			i = stop + 1
		else
			local stop = text:find("%s", i) or (n + 1)
			out[#out + 1] = { text = text:sub(i, stop - 1), quoted = false }
			i = stop
		end
	end
	return out
end

-- ---------------------------------------------------------------------------
-- Pieces
-- ---------------------------------------------------------------------------

--- "14d", "2w", "3m", "1y", or a bare number of days.
function Grammar.Span(text)
	if type(text) ~= "string" then return nil end
	local value, suffix = text:match("^(%d+)([dwmy]?)$")
	if not value then return nil end
	return { value = tonumber(value), unit = UNIT_SUFFIX[suffix ~= "" and suffix or "d"] }
end

--- The highest rank number: a guild has at most ten ranks, 0 to 9. A higher one is refused, for no member has it, and
--- a range typed too long ("0-9999999999") would hold the game up while it was counted through.
Grammar.RANK_MAX = 9

--- One rank, as an index or a name. Names resolve through `lookup(name)`,
--- which the caller supplies from the client's rank list; without one, only
--- indexes are accepted.
function Grammar.Rank(text, lookup)
	if type(text) ~= "string" then return nil end
	local index = tonumber(text)
	if index and index >= 0 and index <= Grammar.RANK_MAX and index == math.floor(index) then return index end
	if lookup then return lookup(text) end
	return nil
end

--- "4,5", "4-6", "5", or names joined by commas.
function Grammar.Ranks(text, lookup)
	if type(text) ~= "string" or text == "" then return nil end
	local set = {}
	for piece in text:gmatch("[^,]+") do
		local lo, hi = piece:match("^(%d+)%-(%d+)$")
		if lo then
			lo, hi = tonumber(lo), tonumber(hi)
			if lo > hi or hi > Grammar.RANK_MAX then return nil end
			for r = lo, hi do set[r] = true end
		else
			local index = Grammar.Rank(piece, lookup)
			if not index then return nil end
			set[index] = true
		end
	end
	return set
end

--- "1-80" or "60".
function Grammar.Levels(text)
	if type(text) ~= "string" then return nil end
	local lo, hi = text:match("^(%d+)%-(%d+)$")
	if not lo then lo = text:match("^(%d+)$"); hi = lo end
	if not lo then return nil end
	lo, hi = tonumber(lo), tonumber(hi)
	if lo > hi then return nil end
	return { min = lo, max = hi }
end

--- ">=5", "<=6", "=7", or a bare standing meaning ">=".
function Grammar.Rep(text)
	if type(text) ~= "string" then return nil end
	local op, value = text:match("^([<>=]=?)(%d+)$")
	if not op then value = text:match("^(%d+)$"); op = ">=" end
	if not value then return nil end
	if op == "==" then op = "=" end
	if op ~= ">=" and op ~= "<=" and op ~= "=" then return nil end
	return { op = op, standing = tonumber(value) }
end

-- ---------------------------------------------------------------------------
-- Parsing
-- ---------------------------------------------------------------------------

-- Keywords that take one argument, and the field each writes.
local ARG = {
	from = "ranks", to = "toRank", atrank = "atRankFor", inguild = "inGuildFor",
	inactive = "inactiveFor", active = "activeWithin", levels = "levels",
	rep = "rep", note = "requireText", skipnote = "ignoreText",
	-- 2.6.0: how long they have used the guild addons; "addons-later" writes
	-- the requirement switched off until the addons exist.
	addons = "addonsFor", ["addons-later"] = "addonsFor",
}

-- Keywords that stand alone.
local FLAG = { emptynote = true, officer = true, off = true, on = true,
	-- 2.6.0: in the guild's Discord; has said there which character this is;
	-- registered on the guild website ("website-later": switched off until
	-- the site exists).
	discord = true, claimed = true, website = true, ["website-later"] = true }

-- "noX" clears field X; used by `rules set`.
local CLEARS = {
	nofrom = "ranks", noto = "toRank", noatrank = "atRankFor",
	noinguild = "inGuildFor", noinactive = "inactiveFor", noactive = "activeWithin",
	nolevels = "levels", norep = "rep", nonote = "requireText", noskipnote = "ignoreText",
	nodiscord = "inDiscord", noclaimed = "claimed", nowebsite = "website", noaddons = "addonsFor",
}

local ACTIONS = { promote = true, demote = true, kick = true }

local function Fail(key, ...)
	return nil, select("#", ...) > 0 and format(L[key], ...) or L[key]
end

--- Parses a whole rule line: action, quoted name, then criteria.
---
--- Returns a rule table ready for Rules.Add, or nil plus a reason. `lookup`
--- resolves rank names. The rule is NOT validated as a rule here; Rules.Check
--- does that, so a caller sees one reason at a time, in the order an operator
--- would fix them: the text first, then the policy.
function Grammar.Parse(text, lookup)
	local tokens = Grammar.Tokens(text or "")
	if #tokens == 0 then return Fail("RULE_GRAMMAR_USAGE") end

	local action = tokens[1].text:lower()
	if not ACTIONS[action] then return Fail("RULE_UNKNOWN_ACTION") end

	local nameToken = tokens[2]
	if not nameToken or not nameToken.quoted or nameToken.text == "" then
		return Fail("RULE_GRAMMAR_NEEDS_QUOTED_NAME")
	end

	local rule = { action = action, name = nameToken.text }
	local ok, why = Grammar.Apply(rule, tokens, 3, lookup)
	if not ok then return nil, why end
	return rule
end

--- Parses criteria tokens onto an existing rule table, from `start`.
---
--- Shared by Parse and by `rules set`, where the rule already exists and the
--- tokens are an edit. A clearing keyword writes Rules.CLEAR so Update can
--- tell "unset this" from "leave it alone".
function Grammar.Apply(rule, tokens, start, lookup)
	local i = start or 1
	while i <= #tokens do
		local word = tokens[i].text:lower()
		if tokens[i].quoted then
			return Fail("RULE_GRAMMAR_UNKNOWN", tokens[i].text)
		elseif CLEARS[word] then
			rule[CLEARS[word]] = GK.Rules.CLEAR
			i = i + 1
		elseif FLAG[word] then
			if word == "emptynote" then
				rule.requireText = { text = "-", emptyOnly = true,
				                     officer = rule.requireText and rule.requireText.officer }
			elseif word == "officer" then
				rule.notesOfficer = true
			elseif word == "off" then
				rule.enabled = false
			elseif word == "on" then
				rule.enabled = true
			elseif word == "discord" then
				rule.inDiscord = true
			elseif word == "claimed" then
				rule.claimed = true
			else
				rule.website = { live = word == "website" }
			end
			i = i + 1
		elseif ARG[word] then
			local arg = tokens[i + 1]
			if not arg then return Fail("RULE_GRAMMAR_NEEDS_VALUE", word) end
			local field = ARG[word]
			local value
			if field == "ranks" then
				value = Grammar.Ranks(arg.text, lookup)
				if not value then return Fail("RULE_GRAMMAR_BAD_RANKS", arg.text) end
			elseif field == "toRank" then
				value = Grammar.Rank(arg.text, lookup)
				if not value then return Fail("RULE_GRAMMAR_BAD_RANK", arg.text) end
			elseif field == "levels" then
				value = Grammar.Levels(arg.text)
				if not value then return Fail("RULE_GRAMMAR_BAD_LEVELS", arg.text) end
			elseif field == "rep" then
				value = Grammar.Rep(arg.text)
				if not value then return Fail("RULE_GRAMMAR_BAD_REP", arg.text) end
			elseif field == "requireText" or field == "ignoreText" then
				if arg.text == "" then return Fail("RULE_GRAMMAR_NEEDS_VALUE", word) end
				value = { text = arg.text }
			elseif field == "addonsFor" then
				value = Grammar.Span(arg.text)
				if not value then return Fail("RULE_GRAMMAR_BAD_SPAN", arg.text) end
				value.live = word == "addons"
			else
				value = Grammar.Span(arg.text)
				if not value then return Fail("RULE_GRAMMAR_BAD_SPAN", arg.text) end
			end
			rule[field] = value
			i = i + 2
		else
			return Fail("RULE_GRAMMAR_UNKNOWN", tokens[i].text)
		end
	end

	-- `officer` widens both note criteria to the officer note. Applied after
	-- the walk so it does not matter which side of `note` it was typed on.
	if rule.notesOfficer then
		rule.notesOfficer = nil
		-- nothing to widen: refused rather than a silent no-op called an update (round 2 review)
		if type(rule.requireText) ~= "table" and type(rule.ignoreText) ~= "table" then
			return Fail("RULE_GRAMMAR_OFFICER_NO_NOTE")
		end
		if type(rule.requireText) == "table" then rule.requireText.officer = true end
		if type(rule.ignoreText) == "table" then rule.ignoreText.officer = true end
	end
	return true
end

-- ---------------------------------------------------------------------------
-- Rendering
-- ---------------------------------------------------------------------------

local function Quote(text)
	return '"' .. tostring(text):gsub('"', "'") .. '"'
end

local function SpanText(span)
	if type(span) ~= "table" or type(span.value) ~= "number" then return nil end
	return tostring(span.value) .. (SUFFIX_OF[span.unit or "day"] or "d")
end

--- The canonical line for a rule: what Parse would read back into the same
--- rule. Rank INDEXES, never names, because the line is also the export
--- format and a name is only meaningful in the guild that has it -- an index
--- is at least visibly a number that means nothing elsewhere.
function Grammar.Render(rule)
	local parts = { rule.action, Quote(rule.name) }
	if rule.ranks and next(rule.ranks) then
		local list = {}
		for index in pairs(rule.ranks) do list[#list + 1] = index end
		table.sort(list)
		parts[#parts + 1] = "from " .. table.concat(list, ",")
	end
	if rule.toRank then parts[#parts + 1] = "to " .. rule.toRank end
	local function span(word, value)
		local text = SpanText(value)
		if text then parts[#parts + 1] = word .. " " .. text end
	end
	span("atrank", rule.atRankFor)
	span("inguild", rule.inGuildFor)
	span("inactive", rule.inactiveFor)
	span("active", rule.activeWithin)
	if rule.levels then
		parts[#parts + 1] = "levels " .. rule.levels.min .. "-" .. rule.levels.max
	end
	if rule.rep then
		parts[#parts + 1] = "rep " .. (rule.rep.op or ">=") .. (rule.rep.standing or 0)
	end
	local officer = false
	if rule.requireText and rule.requireText.emptyOnly then
		parts[#parts + 1] = "emptynote"
		officer = officer or rule.requireText.officer
	elseif rule.requireText and rule.requireText.text and rule.requireText.text ~= "" then
		parts[#parts + 1] = "note " .. Quote(rule.requireText.text)
		officer = officer or rule.requireText.officer
	end
	if rule.ignoreText and rule.ignoreText.text and rule.ignoreText.text ~= "" then
		parts[#parts + 1] = "skipnote " .. Quote(rule.ignoreText.text)
		officer = officer or rule.ignoreText.officer
	end
	if officer then parts[#parts + 1] = "officer" end
	if rule.inDiscord then parts[#parts + 1] = "discord" end
	if rule.claimed then parts[#parts + 1] = "claimed" end
	if rule.website then parts[#parts + 1] = rule.website.live and "website" or "website-later" end
	local addons = SpanText(rule.addonsFor)
	if addons then
		parts[#parts + 1] = (rule.addonsFor.live and "addons " or "addons-later ") .. addons
	end
	if rule.enabled == false then parts[#parts + 1] = "off" end
	return table.concat(parts, " ")
end

--- A rank-name resolver over the client's rank list, for callers that have
--- one. Case-insensitive; returns the 0-based index the roster uses.
function Grammar.RankLookup()
	local count = GK.API.GuildControlGetNumRanks() or 0
	return function(name)
		local wanted = (name or ""):lower()
		for i = 1, count do
			local rankName = GK.API.GuildControlGetRankName(i)
			if rankName and rankName:lower() == wanted then return i - 1 end
		end
		return nil
	end
end
