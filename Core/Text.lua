select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Core/Text.lua" -- stamp
-- Text.lua
-- Layer: infrastructure. The text rules every part of the suite shares: the {token} table and how a
-- text is resolved against a candidate, names as a sentence, ordinals, and how many bytes a whisper can
-- be once its tokens are resolved (so a box can refuse a text that will not fit before it is sent).
--
-- Moved here from Pipeline/Templates.lua in 2.10.0 (suite plan 1.3.1), unchanged: Templates keeps every
-- name as an alias of the function or table here, so a caller that has not moved still works and a
-- test that holds the old name holds the same object. Calls into the game and into other modules are
-- made at call time (GK.API, GK.Census), so this file needs nothing loaded before it.

local ADDON, GK = ...
local L = GK.L

local Text = {}
GK.Text = Text

-- ---------------------------------------------------------------------------
-- Tokens
-- ---------------------------------------------------------------------------
-- Resolvers are looked up rather than branched through, so adding a token is
-- one line here and needs no change to the substitution code.

local TOKENS = {
	name      = function(c) return c.name end,
	level     = function(c) return c.level and tostring(c.level) end,
	class     = function(c) return c.className end,
	race      = function(c) return c.race end,
	zone      = function(c) return c.zone end,
	guild     = function() return (GK.API.GetGuildInfo("player")) end,
	recruiter = function() return (GK.API.UnitName("player")) end,

	-- For the group welcome. Everyone in the batch, named the way a person
	-- would say them out loud: no realms, comma-separated, "and" before the
	-- last. Falls back to the single name so a group template used on one
	-- person still reads correctly.
	names     = function(c) return c.names or c.name end,
	count     = function(c) return c.count and tostring(c.count) end,

	-- Which person to join the guild this is, as an ordinal: "the 1258th"
	-- (2.5.17). The guild lead, 2026-11-20: "can my invites say the number of
	-- the guildie when they join?". From the census (Roster/Census.lua
	-- NumberJoins); for someone it has not numbered yet, such as a preview's
	-- stand-in, the number the next joiner will get.
	number    = function(c)
		if c.numberText then return c.numberText end
		local census = GK.Census
		if not census then return nil end
		-- F3: the guild master's number, the same on every computer (Census.GuildNumber)
		local n = c.joinNumber or (census.GuildNumber and census.GuildNumber(c.fullName or c.name))
		if not n and census.JoinNumberHealth then
			local health = census.JoinNumberHealth()
			n = health and health.nextNumber or nil
		end
		return n and Text.Ordinal(n)
	end,
	-- How many are in the guild now.
	members   = function()
		local n = GK.API.GetNumGuildMembers()
		return (type(n) == "number" and n > 0) and tostring(n) or nil
	end,
}

--- 1 -> "1st", 12 -> "12th", 22 -> "22nd" in English; "1er"/"2e", "2.",
--- "2.º", "2-й" in the other four. Four locale formats by last digit, with
--- 11 to 13 taking the plain one, and a fifth for exactly 1 (French "1er",
--- where 21 is "21e").
function Text.Ordinal(n)
	n = math.floor(tonumber(n) or 0)
	local key
	if n == 1 then
		key = "ORDINAL_FIRST"
	else
		local teen = n % 100 >= 11 and n % 100 <= 13
		local last = n % 10
		key = (not teen and last >= 1 and last <= 3) and ("ORDINAL_" .. last) or "ORDINAL_N"
	end
	-- The thousands grouped (2.5.18). The guild lead, 2026-11-21, of "the
	-- 1297th person to join": "hmm i need commas in that number".
	return format(L[key], GK.GroupDigits(n))
end

Text.TOKENS = TOKENS

--- Names as a sentence: "Ana", "Ana and Bo", "Ana, Bo and Cy".
---
--- REALMS ARE STRIPPED. A guild-chat line naming "Ana-Blackrock" reads as a
--- database row; everyone in the guild is on the same realm anyway, so the
--- suffix carries nothing and costs the sentence.
---
--- The separator and the final conjunction are locale strings, because the
--- rule differs by language and hardcoding ", " and " and " would produce
--- something no translator could fix.
function Text.NameList(names)
	local clean = {}
	for i = 1, #names do
		local name = tostring(names[i] or "")
		name = name:match("^([^-]+)") or name
		if name ~= "" then clean[#clean + 1] = name end
	end

	if #clean == 0 then return "" end
	if #clean == 1 then return clean[1] end

	local last = table.remove(clean)
	return format(L["NAME_LIST_AND"], table.concat(clean, L["NAME_LIST_SEP"]), last)
end

--- Substitutes {tokens} in a template against a candidate.
---
--- An unresolved token collapses to an empty string rather than being left
--- visible. A stranger receiving "Hi {name}" learns that they are being
--- processed by a script, which is the one thing a recruitment whisper most
--- needs to avoid.
function Text.Resolve(text, candidate)
	if type(text) ~= "string" then return "" end
	candidate = candidate or {}

	local resolved = text:gsub("{(%w+)}", function(token)
		local resolver = TOKENS[token:lower()]
		if not resolver then return "" end
		local ok, value = pcall(resolver, candidate)
		if not ok or value == nil then return "" end
		return tostring(value)
	end)

	-- Collapse whitespace left behind by an empty substitution, so a missing
	-- level does not produce "a level  hunter".
	resolved = resolved:gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
	return resolved
end

-- ---------------------------------------------------------------------------
-- One whisper's worth (2.5.9)
-- ---------------------------------------------------------------------------

--- `text` in at most `max` bytes, never ending inside a letter: an accented letter is two bytes or more, and half of
--- one is drawn as a box. The one place text is shortened by bytes (2026-12-22; the ledger's replies, the leave
--- reasons, the stats page, the sync log and the printed lists each had their own cut, or none).
function Text.Cut(text, max)
	if #text <= max then return text end
	while max > 0 do
		local after = text:byte(max + 1)
		if after < 0x80 or after >= 0xC0 then break end
		max = max - 1
	end
	return text:sub(1, max)
end

--- `text` without the spaces around it; "" for anything that is not text.
function Text.Trim(text)
	if type(text) ~= "string" then return "" end
	return (text:gsub("^%s+", ""):gsub("%s+$", ""))
end

--- Text safe to keep and to send: no control characters, no "|" (the chat escape), one space between words, at most
--- `max` bytes and never half a letter. Names, reasons and rules are all cleaned here before they are kept or sent.
function Text.Clean(text, max)
	text = Text.Trim(text):gsub("[%c|]", " "):gsub("%s+", " ")
	return Text.Trim(Text.Cut(text, max))
end

--- `text` in lower case, for comparing. The live client's string.lower already does this for every alphabet
--- (`/gkeeper diag`: "case folding beyond ASCII: true", Sources/ChatWatch.lua); other Luas change ASCII only, and the
--- suites run there. This gives the same answer in both: also Latin-1 (U+00C0..U+00DE but the multiplication sign) and
--- Cyrillic (U+0410..U+042F, and U+0401).
function Text.Lower(text)
	text = text:lower()
	if not text:find("[\195\208]") then return text end
	text = text:gsub("\195([\128-\150\152-\158])", function(c) return "\195" .. string.char(c:byte() + 32) end)
	text = text:gsub("\208([\144-\175])", function(c)
		local b = c:byte()
		if b < 160 then return "\208" .. string.char(b + 32) end
		return "\209" .. string.char(b - 32)
	end)
	text = text:gsub("\208\129", "\209\145")
	return text
end

--- The most bytes each token can become, so a box can refuse a text that
--- might not fit one whisper BEFORE it is sent to anyone. The guild lead,
--- 2026-11-19: "this should support multi line template setup that doesn't
--- allow me to type more than one message will fit".
---
--- {name} is the one that matters: a Forever name is two parts of at most 12
--- letters with a space between (Guides/AddonDevelopment.md §1f), and an
--- accented or Cyrillic letter is two bytes, so 12*2 + 1 + 12*2 = 49. {guild}
--- is at most 24 letters. The rest are generous guesses for localised words
--- (a class, a race, a zone) and numbers. {names} has no cap in code; 120 is
--- two long two-part names and a few short ones. A token not listed here
--- resolves to nothing (Resolve above) and costs nothing.
Text.WORST_BYTES = {
	name = 49, recruiter = 49, guild = 48, names = 120,
	class = 30, race = 30, zone = 80, level = 3, count = 3,
	-- "1234567th", or Cyrillic "-й" at two bytes; members up to 99999.
	-- "1,234,567th"; a two-byte separator or the Cyrillic "-й" stays inside 16.
	number = 16, members = 5,
}

--- The most bytes `text` can be once its tokens are resolved: its own bytes,
--- each known token's text taken out and its worst case put in. This is the
--- number the boxes count against GK.CHAT_LIMIT ("187 / 255").
function Text.WhisperBytes(text)
	if type(text) ~= "string" then return 0 end
	local bytes = #text
	for token in text:gmatch("{(%w+)}") do
		-- An unknown token resolves to nothing (Resolve above), so it costs 0.
		bytes = bytes - (#token + 2) + (Text.WORST_BYTES[token:lower()] or 0)
	end
	return bytes
end

--- True when `text` fits one whisper whatever its tokens become.
function Text.FitsWhisper(text)
	return Text.WhisperBytes(text) <= GK.CHAT_LIMIT
end

--- `text` as whispers that each fit FitsWhisper, cut where GK.SplitChat cuts.
---
--- For text without tokens this is exactly GK.SplitChat(text, 255), which is
--- what the 2.5.8 Info message sent, so a migrated description keeps its
--- whispers. A part whose tokens could push it over is cut again, shorter by
--- what its tokens could add.
function Text.SplitToFit(text)
	local out = {}
	local function Add(part, depth)
		local over = Text.WhisperBytes(part) - GK.CHAT_LIMIT
		if over <= 0 or depth > 8 then
			out[#out + 1] = part
			return
		end
		local pieces = GK.SplitChat(part, #part - over)
		for i = 1, #pieces do Add(pieces[i], depth + 1) end
	end
	local parts = GK.SplitChat(text, GK.CHAT_LIMIT)
	for i = 1, #parts do Add(parts[i], 0) end
	return out
end

--- Why `text` may not replace `old`, or nil when it may. A text over one
--- whisper is refused unless it is no longer than what it replaces: a line
--- saved over the limit (by hand, or before 2.5.9) can still be shortened
--- one keystroke at a time, but never made longer.
function Text.RefuseTooLong(text, old)
	local bytes = Text.WhisperBytes(text)
	if bytes <= GK.CHAT_LIMIT or bytes <= Text.WhisperBytes(old) then return nil end
	return format(L["TPL_TOO_LONG"], bytes, GK.CHAT_LIMIT, Text.WORST_BYTES.name)
end

--- A text kept one whisper to a line (the Info message since 2.5.9) as its
--- lines, in order, blank ones included: a box he has just added and not yet
--- typed in is still a box. "\r" is dropped, so a file edited on Windows
--- reads the same.
function Text.Lines(text)
	local lines = {}
	if type(text) ~= "string" then return lines end
	text = text:gsub("\r", "")
	for line in (text .. "\n"):gmatch("([^\n]*)\n") do lines[#lines + 1] = line end
	return lines
end
