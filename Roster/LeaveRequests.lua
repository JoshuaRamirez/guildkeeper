select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Roster/LeaveRequests.lua" -- stamp
-- LeaveRequests.lua
-- Layer: roster. A letter or a whisper asking not to be kicked becomes a timed kick exception (2026-12-08).
--
-- The guild lead, 2026-12-08, after two letters ("To boot or not to boot": a week's vacation, maybe no internet,
-- "Please do not boot us"; and "Aldric Stone is my brother ... in the hospital, please don't kick him <3"): "did this
-- work in my addon are they added to an exclusion ... can u make sure everyone is on the exception list". Nothing
-- acted on such a letter: the gold ledger recorded its sender and subject only (Tracking/GoldLedger.lua, LETTERS).
--
-- WHAT COUNTS. Leave.Detect is pure: it reads a letter (subject and body) or a whisper and says whether it asks not to
-- be kicked. It needs an ASK ("don't kick", "do not boot us", "not to be removed", "keep my spot") together with an
-- ABSENCE (vacation, holiday, away, hospital, surgery, deployed, work trip, out of town, no internet, won't be online,
-- back on <date>), or a strong absence with a stated time ("out of town for a week") and no ask. An ask alone is
-- not enough, because that is how a joke reads ("Don't kick me! I brought hot dogs"). Guild chat is never read here:
-- only letters (the gold ledger, Guild lead mode) and whispers to this character.
--
-- WHO IT COVERS. The sender, and every guild member the text names by full name ("Aldric Stone is my brother",
-- "Mira Vale and Tobin Ash"). When the text names others and asks for them ("don't kick him") and not for
-- the writer, the writer is left out: a sister asking for her brother is not going anywhere herself.
--
-- HOW LONG. A week after the return it states (a date: "back on Dec 20", "12/20", "until Friday"; or a time: "for
-- about a week"); else 14 days from when it arrived, 30 when it says hospital or surgery. Never shorter than what the
-- member already has: a permanent exception, or one that already lasts as long (within a day), on the hand-kept file
-- or in game, is left exactly as it is, and nothing is said. An exception rule does not count, because a rule can be
-- switched off. The exception goes through the in-game store (Core/Exceptions.lua), so it reaches the officers'
-- GuildKeepers like one added by hand, with the source and the person's words as its reason.
--
-- SAID ONCE. One line in chat per request that added or extended anything. A letter is checked once (the ledger
-- marks it); a whisper said again adds nothing new (the end it asks for is already there), so it says nothing.
--
-- Behind roster.leaveRequests (on by default), and only where kicking is switched on (Kicker, Guild lead mode).

local _, GK = ...
local L = GK.L

local Leave = GK.NewModule("LeaveRequests", "kick")

local DAY = 86400
Leave.DAY = DAY
--- Days after a stated return the exception still holds.
Leave.AFTER_RETURN_DAYS = 7
--- Days when no return is stated, and when the text says hospital or surgery.
Leave.DEFAULT_DAYS = 14
Leave.MEDICAL_DAYS = 30
--- A stated return further away than this is not believed (a typo, a year).
Leave.MAX_AHEAD_DAYS = 365
--- Two numbers with a slash and nothing before them that makes them a date ("10/10 guild", "cleared 9/10"): a date only
--- this near.
Leave.BARE_AHEAD_DAYS = 60
--- Confidence: an ask with an absence; no ask, but a stated time with a strong absence, or in a letter with any absence
--- of the writer's own ("im gonna be gone a few days"): nobody pays postage to say "brb" (a member's letter, 2026-12-22).
Leave.HIGH, Leave.MEDIUM = 0.9, 0.6
--- At most this much of one message is read.
Leave.TEXT_MAX = 2000

-- ---------------------------------------------------------------------------
-- Words
-- ---------------------------------------------------------------------------

local KICK = {
	kick = true, kicked = true, kicking = true, boot = true, booted = true, booting = true, remove = true,
	removed = true, gkick = true, prune = true, pruned = true, uninvite = true, uninvited = true,
}
local NEGATION = {
	["don't"] = true, dont = true, ["do'nt"] = true, dnt = true, ["not"] = true, never = true, no = true,
	["won't"] = true, ["shouldn't"] = true,
}
-- After a negation these make it consent, not an ask: "no problem if you kick me", "no worries, kick me", "I don't mind
-- being kicked", "not a problem".
local AT_EASE = {
	problem = true, problems = true, prob = true, probs = true, worry = true, worries = true, issue = true, issues = true,
	mind = true, biggie = true, ["matter"] = true,
}
local SELF_OBJECT = { me = true, us = true, myself = true, ourselves = true, my = true, our = true }
local OTHER_OBJECT = { him = true, her = true, them = true, his = true, their = true }
local FIRST_PERSON = {
	i = true, ["i'm"] = true, im = true, ["i'll"] = true, ill = true, ["i've"] = true, ive = true, ["i'd"] = true,
	me = true, we = true, ["we're"] = true, ["we'll"] = true, us = true, our = true, myself = true,
}
local KEEP_PHRASES = { "keep me in", "keep my spot", "save my spot", "hold my spot", "keep us in", "keep our spot" }
local JOKES = { "just kidding", "jk", "j/k", "kidding" }

-- An absence the text names. `medical` makes the default 30 days.
local STRONG = {
	"vacation", "vacationing", "holiday", "holidays", "hospital", "hospitalized", "hospitalised", "surgery", "surgey", "surgury", "icu",
	"deployed", "deployment", "work trip", "business trip", "out of town", "out of the country", "no internet",
	"without internet", "no wifi", "no wi-fi", "won't be online", "wont be online", "will not be online",
	"won't be on", "wont be on", "will not be on", "can't log in", "cant log in", "can't log on", "won't be able to log",
	"traveling", "travelling", "military", "honeymoon", "funeral", "family emergency", "moving house",
}
local MEDICAL = {
	hospital = true, hospitalized = true, hospitalised = true, surgery = true, surgey = true, surgury = true,
	icu = true,
}
local WEAK = {
	"away", "gone", "offline", "be off", "been off", "be back", "back on", "back in", "back by", "back around",
	"come back", "return", "returning", "taking a break", "a break", "afk", "not online", "not be on", "busy",
	"for a while", "out for",
}

local MONTHS = {
	jan = 1, january = 1, feb = 2, february = 2, mar = 3, march = 3, apr = 4, april = 4, may = 5, jun = 6, june = 6,
	jul = 7, july = 7, aug = 8, august = 8, sep = 9, sept = 9, september = 9, oct = 10, october = 10, nov = 11,
	november = 11, dec = 12, december = 12,
}
local WEEKDAYS = { sunday = 1, monday = 2, tuesday = 3, wednesday = 4, thursday = 5, friday = 6, saturday = 7 }
local COUNTS = {
	a = 1, an = 1, one = 1, two = 2, three = 3, four = 4, five = 5, six = 6, seven = 7, eight = 8, nine = 9, ten = 10,
	couple = 2, few = 3, several = 4,
}
local UNITS = {
	day = 1, days = 1, week = 7, weeks = 7, wk = 7, wks = 7, month = 30, months = 30, fortnight = 14,
	year = 365, years = 365,
}
-- "my 6 month old", "once a year": a time, and none anybody is gone for.
local AGE = { old = true, olds = true, yo = true }
local HOW_OFTEN = { once = true, twice = true, times = true }
-- A word before "6/15" that makes it a date however far off, and one before "christmas" that makes it a return.
local DATE_LEAD = {
	on = true, ["until"] = true, till = true, til = true, by = true, after = true, before = true, from = true, to = true,
	through = true, thru = true, back = true, ["return"] = true, returning = true, around = true, about = true,
	between = true, ["and"] = true,
}
local HOLIDAY_LEAD = {
	["until"] = true, till = true, til = true, by = true, after = true, through = true, thru = true, over = true,
	["for"] = true, past = true, around = true,
}
local HOLIDAYS = {
	{ "christmas", 12, 25 }, { "xmas", 12, 25 }, { "new year", 1, 1 }, { "new years", 1, 1 }, { "new year's", 1, 1 },
}
local ORDINAL = { [""] = true, st = true, nd = true, rd = true, th = true }

-- ---------------------------------------------------------------------------
-- Reading text
-- ---------------------------------------------------------------------------

local function Trim(text)
	return (text:gsub("^%s+", ""):gsub("%s+$", ""))
end

--- The text as read: curly apostrophes straight, no chat escapes, one space between words, lower case, and at most
--- TEXT_MAX bytes.
local function Normal(text)
	text = GK.Text.Cut(tostring(text or ""), Leave.TEXT_MAX)
	text = text:gsub("\226\128\152", "'"):gsub("\226\128\153", "'"):gsub("|", " "):gsub("%s+", " ")
	return Trim(text):lower()
end
Leave.Normal = Normal

local function IsWordByte(b)
	return b ~= nil and (b >= 128 or (b >= 48 and b <= 57) or (b >= 65 and b <= 90) or (b >= 97 and b <= 122)
		or b == 39)
end

--- Where `needle` stands in `hay` as whole words (nothing word-like either side), from `init`; nil when nowhere.
local function FindWord(hay, needle, init)
	local at = init or 1
	while true do
		local s, e = hay:find(needle, at, true)
		if not s then return nil end
		if not IsWordByte(hay:byte(s - 1)) and not IsWordByte(hay:byte(e + 1)) then return s, e end
		at = s + 1
	end
end
Leave.FindWord = FindWord

local function AnyWord(hay, list)
	for _, word in ipairs(list) do
		if FindWord(hay, word) then return word end
	end
	return nil
end

local function Tokens(text)
	local out = {}
	for word in text:gmatch("[%w']+") do out[#out + 1] = word end
	return out
end

--- Whether the word at `i` denies what follows ("don't", "not"), and is not the start of "no problem", "not a problem".
local function Negates(words, i)
	if not NEGATION[words[i]] then return false end
	local after = words[i + 1]
	if after == "a" or after == "an" or after == "really" then after = words[i + 2] end
	return not AT_EASE[after or ""]
end

--- The ask: "don't kick", "do not boot us", "not to be removed", "keep my spot". Returns true and "self" | "other" |
--- nil (whom it asks for, when the words after the verb say: "me"/"us", or "him"/"her"/a name in `others`).
function Leave.Ask(text, others)
	local words = Tokens(text)
	local asked, object = false, nil
	for i, word in ipairs(words) do
		if KICK[word] then
			local negated = false
			for j = math.max(1, i - 4), i - 1 do
				if Negates(words, j) then negated = true end
			end
			if negated then
				asked = true
				local after = words[i + 1]
				if after and SELF_OBJECT[after] then
					object = object or "self"
				elseif after and (OTHER_OBJECT[after] or (others and others[after])) then
					object = object or "other"
				end
			end
		end
	end
	for _, phrase in ipairs(KEEP_PHRASES) do
		if text:find(phrase, 1, true) then
			asked = true
			object = object or "self"
		end
	end
	return asked, object
end

--- The absence the text names: the strongest cue ("vacation"), or a weak one ("away"), and whether it is medical.
--- Returns strong, weak, medical.
function Leave.Absence(text)
	local strong = AnyWord(text, STRONG)
	local weak = AnyWord(text, WEAK)
	local medical = false
	for word in pairs(MEDICAL) do
		if FindWord(text, word) then medical = true end
	end
	return strong, weak, medical
end

-- ---------------------------------------------------------------------------
-- The return
-- ---------------------------------------------------------------------------

--- The end of a calendar day (the next day's start), or nil when it is no real date.
local function EndOfDay(year, month, day)
	if not (month and day) or month < 1 or month > 12 or day < 1 or day > 31 then return nil end
	local t = time({ year = year, month = month, day = day, hour = 12 })
	local check = date("*t", t)
	if check.month ~= month or check.day ~= day then return nil end   -- 31 Feb and the like
	return GK.DayStart(t, 1)
end

--- A month and day with no year: this year's, or next year's when this year's is more than a week gone.
local function NearestYear(month, day, base)
	local year = date("*t", base).year
	local t = EndOfDay(year, month, day)
	if t and t < base - 7 * DAY then t = EndOfDay(year + 1, month, day) end
	return t
end

--- Whether the clause before `s` says the time is already past ("been off for a few days", "a week ago").
local function PastTense(text, s, e)
	local before = text:sub(1, s - 1)
	local clause = before:match("[^%.!%?,;]*$") or before
	if FindWord(clause, "been") or FindWord(clause, "was") or FindWord(clause, "were") or FindWord(clause, "had")
		or FindWord(clause, "last") or FindWord(clause, "past") or FindWord(clause, "since") then
		return true
	end
	return text:sub(e + 1, e + 5):match("^%s*ago") ~= nil
end

--- 12/20, 12/20/26, 12/20/2026: each date like these goes to `Add`.
local function SlashDates(text, base, Add)
	-- Month first, as the client's English; a first number over 12 is a day. "24/7" is
	-- "all the time", and was read as 24 July: an exception of seven months for somebody away three days (2026-12-23)
	for s, a, b, y in text:gmatch("()%f[%d](%d%d?)/(%d%d?)/?(%d*)") do
		local m, d = tonumber(a), tonumber(b)
		if m > 12 and d <= 12 then m, d = d, m end
		local year = tonumber(y)
		if year and year < 100 then year = 2000 + year end
		if year then
			Add(EndOfDay(year, m, d))
		elseif not (a == "24" and b == "7") then
			local t, before = NearestYear(m, d, base), text:sub(1, s - 1)
			local led = DATE_LEAD[before:match("(%a+)%s+$") or ""] or before:find("%d%s*%-%s*$")
			if t and (led or t <= base + Leave.BARE_AHEAD_DAYS * DAY) then Add(t) end
		end
	end
end

--- Until christmas, after the new year.
local function HolidayDates(text, base, Add)
	-- not "merry christmas"
	for _, holiday in ipairs(HOLIDAYS) do
		local s, e = FindWord(text, holiday[1])
		while s do
			local before = text:sub(1, s - 1):gsub("%f[%a]the%s+$", "")
			if HOLIDAY_LEAD[before:match("(%a+)%s+$") or ""] then Add(NearestYear(holiday[2], holiday[3], base)) end
			s, e = FindWord(text, holiday[1], e + 1)
		end
	end
end

--- Every calendar date the text names, as the end of that day, from `base` (for the year and the weekday).
local function DatesIn(text, base)
	local dates = {}
	local function Add(t) if t then dates[#dates + 1] = t end end
	-- 2026-12-20
	for y, m, d in text:gmatch("(%d%d%d%d)%-(%d%d?)%-(%d%d?)") do
		Add(EndOfDay(tonumber(y), tonumber(m), tonumber(d)))
	end
	SlashDates(text, base, Add)
	-- Dec 20, December 20th
	for word, d, suffix in text:gmatch("(%a+)%.?%s+(%d%d?)(%a*)") do
		if MONTHS[word] and ORDINAL[suffix] then Add(NearestYear(MONTHS[word], tonumber(d), base)) end
	end
	-- 20 Dec, 20th of December
	for d, suffix, word in text:gmatch("%f[%d](%d%d?)(%a*)%s+o?f?%s*(%a+)") do
		if MONTHS[word] and ORDINAL[suffix] then Add(NearestYear(MONTHS[word], tonumber(d), base)) end
	end
	-- the 20th: the next one there is (this month's unless it is past; "the 31st" skips a month without one); not "the 1st time"
	for d, suffix, e in text:gmatch("the%s+(%d%d?)(%a%a)%f[%A]()") do
		if ORDINAL[suffix] and suffix ~= "" and not text:find("^%s+time%f[%A]", e) then
			local now = date("*t", base)
			for later = 0, 2 do
				local month = now.month + later
				local t = EndOfDay(now.year + (month > 12 and 1 or 0), month > 12 and month - 12 or month, tonumber(d))
				if t and t >= base then Add(t) break end
			end
		end
	end
	-- back on Monday, until Friday
	for lead, day in text:gmatch("(%a+)%s+(%a+day)") do
		local target = WEEKDAYS[day]
		if target and (lead == "on" or lead == "until" or lead == "till" or lead == "til" or lead == "by"
			or lead == "back" or lead == "after" or lead == "next" or lead == "return" or lead == "returning") then
			local wday = date("*t", base).wday
			local ahead = (target - wday) % 7
			if ahead == 0 then ahead = 7 end
			Add(GK.DayStart(base, ahead + 1))
		end
	end
	HolidayDates(text, base, Add)
	if FindWord(text, "tomorrow") then Add(GK.DayStart(base, 2)) end
	if text:find("next week", 1, true) then Add(base + 7 * DAY) end
	if text:find("next month", 1, true) then Add(base + 30 * DAY) end
	return dates
end

--- The longest time the text says it will be gone, in days ("for a week", "about 10 days", "a 10-day trip",
--- "2wks", "a couple of weeks", "a fortnight"), never one already past ("been off for a few days", "a week ago").
local function LongestIn(text)
	local toks = {}
	for s, word, e in text:gmatch("()([%w']+)()") do toks[#toks + 1] = { s = s, e = e - 1, w = word } end
	local longest
	for i, tok in ipairs(toks) do
		local n, j = tonumber(tok.w) or COUNTS[tok.w], i + 1
		local unit
		local joinedN, joinedUnit = tok.w:match("^(%d+)(%a+)$")
		if joinedN then
			n, unit, j = tonumber(joinedN) or 0, joinedUnit, i
		else
			local nxt = toks[j] and toks[j].w
			if (tok.w == "a" or tok.w == "an") and nxt and COUNTS[nxt] and COUNTS[nxt] > 1 then
				n, j = COUNTS[nxt], j + 1
				nxt = toks[j] and toks[j].w
			end
			if nxt == "of" then j = j + 1; nxt = toks[j] and toks[j].w end
			unit = nxt
		end
		local days = n and unit and UNITS[unit] and n * UNITS[unit]
		-- more than a year is no absence ("I am 45 years old, gone for a week"), and must not hide the one beside it
		local other = days and (days > Leave.MAX_AHEAD_DAYS or AGE[toks[j + 1] and toks[j + 1].w or ""]
			or HOW_OFTEN[toks[i - 1] and toks[i - 1].w or ""])
		if days and days > 0 and not other and not PastTense(text, tok.s, toks[j].e) and (not longest or days > longest) then
			longest = days
		end
	end
	return longest
end

--- The return the text states, from `base` (when it arrived), as a time (the end of that day for a date), or nil.
--- Dates win over durations; the latest of each is taken ("leaving the 12th, back the 20th").
function Leave.ParseReturn(text, base)
	local best
	for _, t in ipairs(DatesIn(text, base)) do
		if t >= base - DAY and t <= base + Leave.MAX_AHEAD_DAYS * DAY and (not best or t > best) then best = t end
	end
	if best then return best, "date" end

	local longest = LongestIn(text)
	if longest then return base + longest * DAY, "duration" end
	return nil
end

-- ---------------------------------------------------------------------------
-- Who
-- ---------------------------------------------------------------------------

local function Short(name)
	if type(name) ~= "string" then return nil end
	name = Trim(name):gsub("%-[^%-]*$", "")
	return name ~= "" and name or nil
end
Leave.Short = Short

--- The guild members `original` names: a full name ("Aldric Stone") in any case, a one-word name only as written
--- and at least four letters long. `members` is a list of names; `skip` a set of lower-case names to leave out.
function Leave.NamesIn(original, members, skip)
	local lower = original:lower()
	local out, seen = {}, {}
	for _, raw in ipairs(members or {}) do
		local name = Short(raw) or ""
		local key = name:lower()
		if key ~= "" and not seen[key] and not (skip and skip[key]) then
			local found
			if name:find(" ", 1, true) then
				found = FindWord(lower, key)
			elseif #name >= 4 then
				found = FindWord(original, name)
			end
			if found then
				seen[key] = true
				out[#out + 1] = name
			end
		end
	end
	return out
end

-- ---------------------------------------------------------------------------
-- The words kept with the exception
-- ---------------------------------------------------------------------------

--- The parts of the text that carry the request: the clauses with the absence, then the one with the ask, as written.
local function Quote(original)
	local clauses = {}
	for part in (original:gsub("[\r\n]+", ". ")):gmatch("[^%.!%?,;]+") do
		part = Trim(part)
		if part ~= "" then clauses[#clauses + 1] = part end
	end
	local chosen, have = {}, {}
	local function Take(test)
		for i, part in ipairs(clauses) do
			if not have[i] and test(part:lower()) then
				have[i] = true
				chosen[#chosen + 1] = i
				return
			end
		end
	end
	Take(function(p) return AnyWord(p, STRONG) ~= nil end)
	Take(function(p) return (Leave.Ask(p)) end)
	if #chosen == 0 then Take(function(p) return AnyWord(p, WEAK) ~= nil end) end
	table.sort(chosen)
	local out = {}
	for _, i in ipairs(chosen) do
		local part = clauses[i]
		-- a long clause starts three words before its absence, so the reason keeps "on vacation", "in the hospital"
		local cue = #part > 40 and AnyWord(part:lower(), STRONG)
		local at = cue and FindWord(part:lower(), cue)
		if at then
			local before = part:sub(1, at - 1)
			local kept = before:match("(%S+%s+%S+%s+%S+%s+)$") or before:match("(%S+%s+%S+%s+)$")
				or before:match("(%S+%s+)$") or ""
			part = kept .. part:sub(at)
		end
		out[#out + 1] = part
	end
	return table.concat(out, ", ")
end

--- `words` after `prefix`, cut at a word to fit Exceptions.REASON_MAX, with "..." when cut.
local function Fit(prefix, words)
	local max = GK.Exceptions and GK.Exceptions.REASON_MAX or 80
	local text = prefix .. words
	if #text <= max then return text end
	local room = max - #prefix - 3
	local cut = GK.Text.Cut(words, math.max(0, room))
	cut = cut:match("^(.*%S)%s+%S*$") or cut
	return prefix .. cut .. "..."
end
Leave.Fit = Fit

-- ---------------------------------------------------------------------------
-- Detect: pure
-- ---------------------------------------------------------------------------

--- Whether a letter or a whisper asks not to be kicked. `input`:
---   text     the whisper, or the letter's body
---   subject  the letter's subject (optional)
---   sender   who sent it ("Name" or "Name-Realm")
---   at       when it arrived (the end is counted from here)
---   members  the guild's member names, to find the ones it names: a list, or a function that returns one (called only
---            when the text has an absence in it, which most whispers do not)
---   self     this character's name (never covered)
---   via      "letter" | "whisper"
--- Returns nil and why ("empty", "joke", "no ask", "no absence") or a request: { names, sender, via, at, returnAt
--- (nil when none is stated), returnHow ("date" | "duration"), endsAt, medical, confidence, words }.
function Leave.Detect(input)
	if type(input) ~= "table" then return nil, "empty" end
	local original = tostring(input.text or "")
	if input.subject and input.subject ~= "" then original = tostring(input.subject) .. ". " .. original end
	original = GK.Text.Cut(original, Leave.TEXT_MAX):gsub("|", " ")
	local text = Normal(original)
	if text == "" then return nil, "empty" end
	if AnyWord(text, JOKES) then return nil, "joke" end
	local at = tonumber(input.at) or GK.Now()

	local strong, weak, medical = Leave.Absence(text)
	if not (strong or weak) then return nil, "no absence" end
	local returnAt, how = Leave.ParseReturn(text, at)
	local sender = Short(input.sender)
	local me = Short(input.self)
	local skip = {}
	if me then skip[me:lower()] = true end
	local members = input.members
	if type(members) == "function" then members = members() end   -- read only now: most whispers never get this far
	local named = Leave.NamesIn(original, members, skip)
	local othersFirst = {}
	for _, name in ipairs(named) do
		if not (sender and name:lower() == sender:lower()) then
			othersFirst[(name:match("^(%S+)") or name):lower()] = true
		end
	end
	local asked, object = Leave.Ask(text, othersFirst)

	local firstPerson = false
	for _, word in ipairs(Tokens(text)) do
		if FIRST_PERSON[word] then firstPerson = true break end
	end

	local confidence
	if asked then
		confidence = Leave.HIGH
	elseif returnAt and (strong or (input.via == "letter" and firstPerson)) then
		confidence = Leave.MEDIUM
	else
		return nil, asked and "no absence" or "no ask"
	end

	-- whom: the named members, and the sender unless the text asks for the others only
	local names, seen = {}, {}
	local function Cover(name)
		local key = name and name:lower()
		if key and not seen[key] and not skip[key] then
			seen[key] = true
			names[#names + 1] = name
		end
	end
	local others = 0
	for _, name in ipairs(named) do
		if not (sender and name:lower() == sender:lower()) then others = others + 1 end
	end
	local senderNamed = false
	for _, name in ipairs(named) do
		if sender and name:lower() == sender:lower() then senderNamed = true end
	end
	local includeSender = others == 0 or senderNamed or object == "self"
		or (object == nil and firstPerson)
	if includeSender then Cover(sender) end
	for _, name in ipairs(named) do Cover(name) end
	if #names == 0 then return nil, "nobody" end

	local endsAt
	if returnAt then
		endsAt = returnAt + Leave.AFTER_RETURN_DAYS * DAY
		-- "a few days" after surgery is a hope: no less than an absence with no return stated
		if medical then endsAt = math.max(endsAt, at + Leave.DEFAULT_DAYS * DAY) end
	else
		endsAt = at + (medical and Leave.MEDICAL_DAYS or Leave.DEFAULT_DAYS) * DAY
	end
	return {
		names = names, sender = sender, via = input.via == "letter" and "letter" or "whisper", at = at,
		returnAt = returnAt, returnHow = how, endsAt = endsAt, medical = medical, confidence = confidence,
		words = Quote(input.text and tostring(input.text) ~= "" and GK.Text.Cut(tostring(input.text), Leave.TEXT_MAX):gsub("|", " ")
			or original),
	}
end

-- ---------------------------------------------------------------------------
-- Apply: the in-game store
-- ---------------------------------------------------------------------------

--- Whether letters and whispers add exceptions here: the setting, and kicking switched on.
function Leave.Enabled()
	return GK.IsActive("kick") and GK.Config.Get("roster.leaveRequests") == true
end

--- The end of the exception a member has now, from the file, a setup or the in-game store: a time, 0 for permanent,
--- or nil for none. An exception rule does not count (it can be switched off).
function Leave.CurrentEnd(name, now)
	local best
	local entry = GK.Policy and GK.Policy.KickException and GK.Policy.KickException(name)
	if entry and entry.origin ~= "rule" then best = entry.expiresAt or 0 end
	local rec = GK.Exceptions.Find(name, now)
	if rec then
		if (rec.expiresAt or 0) == 0 or best == 0 then
			best = 0
		else
			best = math.max(best or 0, rec.expiresAt)
		end
	end
	return best
end

--- The reason kept with the exception: the source, who sent it and their words, within REASON_MAX.
function Leave.Reason(req)
	local prefix = format(L[req.via == "letter" and "LEAVE_REASON_LETTER" or "LEAVE_REASON_WHISPER"],
		req.sender or "?", "")
	return Fit(prefix, req.words or "")
end

--- Adds or extends the exception of every guild member a request covers, never shortening one. Says one line in chat
--- when anything changed (unless `opts.quiet`). Returns the records added or extended (possibly none).
function Leave.Apply(req, opts)
	opts = opts or {}
	if type(req) ~= "table" then return {} end
	local now = opts.now or GK.Now()
	local done = {}
	if req.endsAt <= now then return done end
	local reason = Leave.Reason(req)
	for _, name in ipairs(req.names or {}) do
		local member = GK.Census and GK.Census.Find and GK.Census.Find(name)
		if member then
			local current = Leave.CurrentEnd(member.name, now)
			-- never shorter, and not for less than a day more (a whisper said twice adds nothing)
			if not (current == 0 or (current and current >= req.endsAt - DAY)) then
				local ok, _, rec = GK.Exceptions.Put(member.name, nil, reason, { expiresAt = req.endsAt, now = now })
				if ok then done[#done + 1] = rec end
			end
		end
	end
	if #done > 0 and not opts.quiet then
		local parts = {}
		for _, rec in ipairs(done) do
			parts[#parts + 1] = format(L["LEAVE_PERSON"], rec.name, GK.Exceptions.EndDate(rec))
		end
		GK.Print(format(L[req.via == "letter" and "LEAVE_ADDED_LETTER" or "LEAVE_ADDED_WHISPER"],
			req.sender or "?", table.concat(parts, ", ")))
	end
	return done
end

--- The guild's member names now (short), for Detect.
function Leave.MemberNames()
	local out = {}
	for _, rec in ipairs(GK.Census and GK.Census.Current and GK.Census.Current() or {}) do
		if rec.name then out[#out + 1] = rec.name end
	end
	return out
end

local function Me()
	return GK.API.UnitName and GK.API.UnitName("player") or nil
end

--- A letter as the gold ledger keeps it ({ from, subject, body, seen }): checked and applied. Returns the
--- request (nil when it is none) and the records added. Nothing at all when the setting is off.
function Leave.FromLetter(letter)
	if not Leave.Enabled() or type(letter) ~= "table" then return nil, {} end
	local req = Leave.Detect({ text = letter.body, subject = letter.subject, sender = letter.from, at = letter.seen,
		members = Leave.MemberNames, self = Me(), via = "letter" })
	if not req then return nil, {} end
	return req, Leave.Apply(req)
end

--- CHAT_MSG_WHISPER: a whisper to this character. Returns the request and the records added, as FromLetter.
function Leave.OnWhisper(text, sender)
	if not Leave.Enabled() or type(text) ~= "string" or type(sender) ~= "string" then return nil, {} end
	-- a whisper the client hides (Patch 12.0) still says it is a string, and reading it raises
	if GK.API.IsSecret(text) or GK.API.IsSecret(sender) then return nil, {} end
	local req = Leave.Detect({ text = text, sender = sender, at = GK.Now(), members = Leave.MemberNames,
		self = Me(), via = "whisper" })
	if not req then return nil, {} end
	return req, Leave.Apply(req)
end

local function Heard(text, sender) Leave.OnWhisper(text, sender) end

function Leave:OnEnable()
	GK.On("CHAT_MSG_WHISPER", Heard)
end

function Leave:OnDisable()
	GK.Off("CHAT_MSG_WHISPER", Heard)
end
