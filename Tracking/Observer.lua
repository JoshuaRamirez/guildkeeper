select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Tracking/Observer.lua" -- stamp
-- Observer.lua
-- Layer: tracking. Notices what happened, without getting in anyone's way.
--
-- Three things are watched, and each has a constraint attached:
--
--   REPLIES     CHAT_MSG_WHISPER, observed ONLY. REQUIREMENTS §8.1 is explicit
--               that this feature is additive: no message filter, no
--               suppression, no re-routing, no replacing a chat frame method.
--               With GuildKeeper loaded, Blizzard's chat and every other
--               messaging addon must behave exactly as they would without it.
--
--   JOINS       the guild roster, diffed. There is no "someone accepted your
--               invite" event, so a conversion is inferred from a name
--               appearing on the roster that the ledger says was contacted.
--
--   DECLINES    the client's own system message, matched against the global
--               string so it works on every locale. Whether the decline was
--               AUTOMATIC is inferred from latency -- see below.

local _, GK = ...
local L = GK.L

local Observer = GK.NewModule("Observer", "recruiting")

-- ---------------------------------------------------------------------------
-- Replies
-- ---------------------------------------------------------------------------

-- ---------------------------------------------------------------------------
-- Refusals
-- ---------------------------------------------------------------------------
-- REQUIREMENTS §8 says replies are not parsed, and that decision was right for COUNTING:
-- keyword sentiment is wrong often enough to corrupt the comparison the
-- tracking exists to make.
--
-- It was wrong for ACTING. Not parsing at all meant "No thanks." arrived, was
-- filed as a reply, and put the player under a button offering to invite them
-- -- the addon ignoring the only unambiguous signal it will ever receive.
--
-- So: the narrowest possible reading, and only to decide whether to offer an
-- invite. A reply is still a reply and still counts as one.
--
-- The asymmetry that sets the threshold: a missed refusal costs an invite to
-- someone who said no, which is rude but recoverable. A false positive drops
-- someone who wanted in, which is invisible and permanent. So the list is
-- short, matched whole rather than as substrings, and only against a message
-- short enough to be nothing BUT a refusal -- "no thanks" inside a paragraph
-- is a sentence fragment, not an answer.
local REFUSALS = {
	"no", "no thanks", "no thank you", "no ty", "no thx", "no thx u", "no thnk you",
	"nty", "nty ty", "nty ty though", "nty ty tho", "nop", "nop ty", "nope", "nope ty",
	"not interested", "sry not interested", "sorry not interested",
	"i'm good", "no i'm good", "nah i'm good",
	"i'm ok", "i am ok", "i'm okay", "i am okay", "i'm alright", "i am alright",
	"all set", "i'm all set", "i am all set",
	"good for now", "i'm good for now", "i am good for now",
	"already in a guild", "i'm in a guild", "have a guild", "have one",
	"not at the moment", "not atm", "not agtm", "not right now", "not rn",
	"not yet", "not yet i'm good",
	"in a guild", "sorry in a guild",
	"sorry i'm in a guild",
	"sorry already in a guild",
	"no thanks i'm good",
	"no ty i'm good",
	"sorry no thanks", "sorry no ty",
	"thanks i'm good",
	"thx i'm good",
	"no thanks though", "no thank you though", "no thanks anyways",
	"pass", "i'll pass",
	"i'll have to pass",
	"gonna pass", "i'm gonna pass",
	"nah", "sorry not atm", "sorry not at the moment",
	"no thanks good luck", "no thanks gl", "no ty gl",
	"negative", "negative ty", "negative ty tho", "naur",
	-- 2.5.13, from his queue and his own reply history (2026-11-20).
	"nah dude", "nah ty", "nah thanks", "nope thanks", "i have a guild", "i already have a guild",
	"not at this time", "thanks but no", "thanks but no thanks",
}

-- Short standalone declines stay under 32 chars; polite multi-clause declines
-- ("No thanks, I appreciate the offer though!") are bounded at 180 chars.
local REFUSAL_MAX_LENGTH = 32
local REFUSAL_CLAUSE_MAX_LENGTH = 180

local CONTRACTION_PAIRS = {
	{ " i m ", " im " },
	{ " i ll ", " ill " },
	{ " i d ", " id " },
	{ " don t ", " dont " },
	{ " can t ", " cant " },
	{ " won t ", " wont " },
	{ " let s ", " lets " },
	{ " friend s ", " friends " },
	-- 2.5.17: "this isn't my main", "what's the plan".
	{ " isn t ", " isnt " }, { " doesn t ", " doesnt " }, { " didn t ", " didnt " },
	{ " wouldn t ", " wouldnt " }, { " haven t ", " havent " }, { " i ve ", " ive " },
	{ " that s ", " thats " }, { " what s ", " whats " },
}

--- Strips punctuation, normalises common split contractions ("I'm" / "im"), and
--- collapses spacing, so "No, thanks!" reads as the same answer as "no thanks".
---
--- BOTH SIDES OF EVERY COMPARISON GO THROUGH THIS, and that is not tidiness.
--- The lists below are written the way a person types, apostrophes and all,
--- and running both sides through `Normalise` guarantees every spelling reaches
--- the same canonical form.
-- Stretched and run-together words, as people type them (2.5.13). The guild
-- lead's queue, 2026-11-20: "nahhhh dude i dont like the name" and "sure ,
-- thankyou" both landed as [QUESTION]. Each word is matched whole after
-- punctuation is gone, so "nahhhh" becomes "nah", "yesss" "yes", "sooo" is
-- left alone (it is not listed), and "thankyou" becomes "thank you".
local STRETCHED = {
	{ "^n+a+h+$", "nah" }, { "^n+o+p+e*$", "nope" }, { "^n+o+o+$", "no" },
	{ "^y+e+s+$", "yes" }, { "^y+e+a+h+$", "yeah" }, { "^y+e+a+$", "yea" },
	{ "^y+u+p+$", "yup" }, { "^y+e+p+$", "yep" }, { "^s+u+r+e+$", "sure" },
	{ "^o+k+$", "ok" }, { "^o+k+a+y+$", "okay" },
	{ "^thankyou+$", "thank you" }, { "^thanku+$", "thank you" }, { "^thnx$", "thanks" },
	{ "^thanx$", "thanks" }, { "^tyty$", "ty" }, { "^tyy+$", "ty" },
}

local function Unstretch(word)
	for i = 1, #STRETCHED do
		local rule = STRETCHED[i]
		if word:find(rule[1]) then return rule[2] end
	end
	return word
end

local function Normalise(text)
	local s = text:lower()
		:gsub("\226\128\153", "'")
		:gsub("\226\128[\147-\157]", " ")
		:gsub("[%p]", " ")
		:gsub("%s+", " ")
		:gsub("^%s+", ""):gsub("%s+$", "")
	if s == "" then return "" end
	s = s:gsub("%S+", Unstretch)
	local padded = " " .. s .. " "
	for i = 1, #CONTRACTION_PAIRS do
		local pair = CONTRACTION_PAIRS[i]
		padded = padded:gsub(pair[1], pair[2])
	end
	return (padded:gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", ""))
end

Observer.Normalise = Normalise

--- A set of normalised phrases, built once at load.
local function PhraseSet(list)
	local set = {}
	for i = 1, #list do set[Normalise(list[i])] = true end
	return set
end

local REFUSAL_SET = PhraseSet(REFUSALS)

-- Phrases that veto multi-word refusal matching because the speaker is either
-- declining a sub-activity ("no thanks to raiding, I'd join for social") or
-- reversing into a yes ("no thanks I mean yes actually").
local REFUSAL_VETO = {
	"no thanks to ", " yes ", " yeah ", " yea ", " yep ", " yup ",
	" i mean ", " would join ", " id join ", " love to join ", " down to join ",
	" happy to join ", " want an invite ", " send invite ", " send an invite ",
	-- 2.5.17: a yes inside the message wins over a no phrase ("i'm not in a
	-- guild so why not", "you can send me an inv but this is just an alt").
	" why not", " send me an inv", " wouldnt mind", " ok with that", " okay with that",
	-- 3.1.0 (the guild lead's replies of 2026-11-26..30, re-read on 2026-11-30): "I am not in a guild right now" answers
	-- the pitch's own words and is no refusal, and "im good with that" / "im ok with joining" are yeses.
	" good with ", " good to go ", " good to join ", " ok with ", " okay with ", " ok to join ",
	-- An explicit ask for the invite ("im good, invite me"), never "is going to invite me" (to theirs).
	" good invite me", " ok invite me", " okay invite me", " you can invite me", " sure invite me",
	" please invite me", " pls invite me", " invite me please", " invite me pls", " sure but ok", " sure but okay", " really but ok", " really but okay",
}

-- "I am not in a guild right now" answers the pitch's own words, and is no refusal: it is taken out of the message before the
-- refusal clauses are looked for, so " in a guild " does not find it, while a no beside it still does
-- ("not in a guild and not interested", "nah, not in a guild and happy that way").
-- Round 77, the same for words that only tell of a guild that was, is not, or is wished for ("ive never been in a guild",
-- "i was in a guild but it died", "id like to be in a guild"), of solo play somebody is tired of, and of a dungeon
-- they are about to join. Whoever is read as saying no is never heard again, so these stay questions.
local REFUSAL_CLAUSE_IGNORE = {
	" not in a guild ", " not currently in a guild ", " not currently in one ", " not currently guilded ",
	" been in a guild ", " was in a guild ", " time in a guild ", " get in a guild ",
	" like to be in a guild ", " love to be in a guild ", " nice to be in a guild ", " looking to be in a guild ",
	" i want to be in a guild ", " dont have a guild ", " not have a guild ",
	" tired of playing solo ", " tired of just playing solo ", " dont want to keep playing solo ",
	" about to join a dungeon ", " about to join a raid ", " about to join a group ", " about to join a party ",
}

-- The same wishes, denied: a no, so it is looked for before anything is taken out.
local REFUSAL_NOT_WISHED = {
	" not looking to be in a guild ", " dont like to be in a guild ", " not like to be in a guild ",
	" wouldnt like to be in a guild ", " not love to be in a guild ",
}

-- "waiting for an invite" as the first answer to a pitch means another guild's. From somebody who has answered before,
-- or was invited, it means this one's: a yes who asked where the invite was used to be filed as a no (round 77).
local REFUSAL_FIRST_ONLY = { [" waiting on an invite"] = true, [" waiting for an invite"] = true }

-- A no that opens with a yes-word and turns (3.1.0): "yeah no thanks", "yea nah". Checked before the
-- vetoes, which would otherwise read the "yeah" and let it through as a question.
local REFUSAL_TURN_LEADS = { "yeah no ", "yea no ", "ya no ", "yeah nah", "yea nah", "ya nah" }

-- A no at the end that outranks everything before it, vetoes included (second review, 2026-11-30): "you can
-- invite me but no thanks".
local REFUSAL_HARD_CLAUSES = { " but no thanks", " but no thank you", " but nty", " but no ty" }

-- And a message that starts with a yes is not read as a no (2.5.17): "sure,
-- ive been playing solo so far".
local REFUSAL_VETO_LEADS = { "sure ", "yes ", "yeah ", "yea ", "yep ", "yup ", "ok ", "okay ", "k " }

local REFUSAL_PREFIXES = {
	"no thanks ", "no thank you ", "no ty ", "no thx ", "no thnk you ", "nty ", "nop ty ", "nope ty ",
	"oh no ty ", "oh no thanks ", "sorry no thanks ", "sorry no thank you ", "sorry no ty ", "sry no ty ",
	"no but thank", "no im good", "nah im good", "im good ty", "im good thx", "im good thanks",
	"im good tho", "im good though", "im good but ", "im good gl", "im good for now", "i am good for now",
	"good for now ", "im ok ty", "im ok thx", "im ok thanks", "im ok for now", "im ok on my own",
	"im okay ty", "im okay thx", "im okay thanks", "im okay for now", "im okay on my own",
	"i am ok ", "i am okay ", "i am alright ",
	"im alright ", "all set ", "im all set", "i am all set",
	"not right now ", "not at the moment ", "not atm ", "not agtm ", "no not at the moment",
	"not yet im ", "not quite yet ", "negative ty", "negative thx", "negative thanks",
	-- 2.5.13: a no that starts the message ("nahhhh dude i dont like the name").
	"nah ", "nope ", "i have a guild ", "i already have a guild", "not at this time",
	-- 2.5.17: "no but ty", "na", "not yet but thank you", "thanks friend but no".
	"no but ", "not yet ", "not now ", "this isnt my main", "noty",
	-- 3.1.0, the shapes of his replies of 2026-11-26..30 that sat under [QUESTION] (made-up words): "im
	-- good man, thanks anyway", "Thank you, no.", "not thank you, its an alt", "not really, no", "mabe later
	-- on", "Not ready to commit just now", "pass, ty tho". ("im good with that", "im good, invite me": vetoed.)
	"im good ", "i am good ", "thank you no", "thanks no ", "not thank you", "not thanks",
	"not particularly", "not really", "maybe later", "mabe later", "not ready ", "pass thanks", "pass ty", "pass thx",
	-- (Kept out of REFUSALS on purpose: Tests/fuzz.lua draws from that list,
	-- and a longer list moves every later seeded draw.)
}

local REFUSAL_CLAUSES = {
	" not interested", " no thank you", " no thanks", " but no ty", " but no thx",
	" will decline", " however decline", " decline for now", " ill pass", " have to pass", " gonna pass",
	" not looking for a guild", " not looking for guild", " not looking atm", " not looking right now",
	" not looking for anything", " not currently looking", " not currectly looking", " am not looking for a guild",
	" not a guild person", " holding off on joining", " solo to 60", " flying solo for now",
	" waiting till end game", " not gonna commit to a guild", " dont think im ready to join a guild",
	" just a bank alt", " more like a bank", " im recruiting for ", " recruiting for my ", " im a gm of ",
	" but not atm", " but not at the moment", " but not right now", " im ok on my own",
	" but im all set", " but i am all set", " but im all good", " but i am all good", " but im good",
	" im just chilling now", " have one but thank", " waiting on a friend", " waiting on some friends",
	" guild signed", " so no ",
	" in a guild ", " have a guild already", " we have a guild", " got my own guild", " my own guild",
	" signed the charter", " waiting on the charter", " forming a guild", " making a guild", " make a guild",
	" starting a guild", " start one soon", " signatures for mine", " signatures for my",
	" join a friends guild", " join a friend guild", " join my friends guild", " joining a friends guild",
	" join my husbands", " buddy has a guild", " have a guild to join", " planning on a guild",
	" planning on a diff", " plans to join up with some friends",
	-- 2.5.13, from his queue and his reply history (2026-11-20).
	" dont like the name", " i have a guild", " already have a guild", " main is guilded",
	" guilding up with", " not at this time", " thanks but no", " at least not now",
	" cannot in good conscience join", " cant join any guild",
	-- 2.5.17, from the 76 rows his queue called [QUESTION] (2026-11-20).
	-- The guild lead's screenshot: "sorry John I'm unsure if I'm staying in the
	-- game. But thanks", "I appreciate you whispering me first ^^ - but this is
	-- just an occasional alt", "let me think about that".
	" but no ", " but no at this time", " no at this time", " noty ",
	" not really looking", " not looking to join", " not too interested in guild", " not interested in guild",
	" occasional alt", " an alt character", " this is an alt", " this isnt my main", " is not my main",
	" my main is in", " main is in another guild", " playing an alt", " on this alt", " just an alt",
	" just playing solo", " just soloing", " soloing for now", " solo for now", " playing solo",
	" stay independant", " stay independent", " keeping it casual",
	" join my brothers guild", " join my sisters guild", " join my friends guild", " joing my friends guild",
	" my husbans guild", " my husbands guild", " my wifes guild", " form a guild", " form a guid",
	" waiting on one to start", " already spoken for", " have a guild im",
	" dont play much", " dont really play much", " do not play nearly enough", " dont play nearly enough",
	" first time player", " unsure if im staying", " not sure if im staying", " not sure im staying",
	" would not be a good guildmate", " wouldnt be a good guildmate", " wont let me join a guild",
	" not now ", " not yet but", " im ok right now", " im good thank", " i am good thank", " i am not but",
	" still getting a feel", " feeling the game out", " maybe later", " may join at a later date",
	" until i get back", " keep you in mind", " keep it in mind", " ill consider it", " ill think about it",
	" let me think about", " mark down the name", " not right now",
	" na ", " sorry no", " husban s guild", " iin my ", " to be in my ", " but i appreciate the offer",
	" on my own but", " ill look into",
	-- 3.1.0: the 47 declines of 2026-11-26..30 that were left as [QUESTION], by kind, each kind as the
	-- words people used (docs/design/2026-11-30-recruiter-queue-color-taxonomy.md §7 has the counts).
	-- Thanks, then a turn: "thanks for the offer, but im okay for now", "thanks, but I am good here".
	" im ok ", " i am ok ", " im okay ", " i am okay ", " but i am good", " but thats alright", " but thats ok",
	" for now im good", " ok for now", " okay for now", " ok for the moment", " okay for the moment",
	" will pass", " hold off", " not ready ", " not joining any guild", " not joining a guild",
	" will not be joining", " wont be joining", " dont wish to", " decline your", " decline the offer",
	" not intrested", " not intersted", " mabe later", " thank you no ", " thanks no ", " go away",
	-- Spoken for: another guild, a friend's, their main's, one of their own being made.
	" spoken for", " mains guild", " main s guild", " friends guild", " a charter together",
	" going to invite me", " is inviting me", " planning to be a part of", " creating one with",
	" decided to join a guild", " about to join a ", " got a group but",
	-- Solo, or an alt that does not need one.
	" enjoying solo", " going solo", " running solo", " rolling solo", " solo everything", " going guildless",
	" go guildless", " just a alt", " crafting alt", " bank character", " just on an alt",
	" not on much", " dont play very often",
	-- And a no beside "not in a guild", which is cut out before these are matched (second review, 2026-11-30).
	" nty ", " dont want one", " dont want a guild", " happy solo",
	-- 22 December 2026: 1,198 first replies in the guild lead's saved whispers, read against what the lists said.
	-- 141 plain refusals were left as [QUESTION]; these are their words, by kind. Not now:
	" not at this moment", " not at the moment", " not at moment", " not looking at this", " not looking at the moment", " not looking just now",
	" not currently", " not for now", " not for the moment", " not today", " not yet looking", " not lf guild",
	" not right noe", " npt right now", " mot right now", " no for now", " not quite ready", " not committing", " maybe some other time",
	-- Fine as they are:
	" im good for now", " im good at the moment", " im good though", " i am good though", " im good tho ",
	" i good at the moment", " good atm thank", " am good now thank", " all good at the moment", " all good thank", " all good bro",
	" all good king thank", " but im alright", " no im alright", " i am fine for now", " currently all set", " am all set",
	-- Declined, politely:
	" i decline", " respectfully decline", " must decline", " have to decline", " to pass for now", " going to pass",
	" pass for now", " pass but", " no sorry", " no but thank", " no not for", " no its ok", " no i am fine", " i dont think so", " a no from me",
	" no tks", " no yhx", " no thc", " no thaks", " no tahnk", " no thnak", " no thank ya", " no bujt", " nothank",
	" please dont whisper", " stop spamming",
	-- Alone:
	" more of a solo player", " pretty much a solo player", " solo player but thank", " prefer to play solo", " going to play solo", " only play alone", " doing solo play", " chilling solo",
	" enjoying the solo", " im a lone wolf", " lone wolf at the moment", " going alone for now", " staying guildless", " remain guildless", " out of a guild for now",
	" not a guild player", " not really a guild person", " playing on my own for now",
	-- Waiting for theirs, or making it:
	" waiting for my friend", " waiting for my budd", " waiting for my brother", " waiting for my sister",
	" waiting for my wife", " waiting for my husband", " waiting for my previous guild", " waiting for my old guild", " waiting on friends to get", " waiting on other fr", " waiting on an invite", " waiting for an invite",
	" waiting for a friend to", " waiting until level", " holding off", " joining my budd", " joining my friend", " joining my brother", " joining my sister",
	" joining my son", " joining my sosns guild", " joining my alt", " joining my main", " joining up with my budd", " joining up with my friend",
	" to join my brother", " to join my sister", " to join my friend", " to join my budd", " would join my friend", " joining a guild with", " starting my own", " start my own", " to start a guild", " starting one",
	" working on starting", " create a guild soon", " create my own", " standing up our", " restarting my old guild",
	" already accepted another", " have committed already", " have a guild invite", " got one lined up", " i have one thank", " ive got one",
	-- No joining, or thinking about it:
	" not joining any", " not going to join", " going to join a guild right now", " dont want to join a guild",
	" not to join any guild", " think on it", " ill think abou", " no plan for a guild", " dont need one",
}

-- Defined with the end-of-message clauses below; the hard refusal clauses use it too.
local EndsWith

--- `later`: they have answered before, or have been invited (REFUSAL_FIRST_ONLY).
local function MatchesRefusal(text, cleaned, later)
	if cleaned == "" or #cleaned > REFUSAL_CLAUSE_MAX_LENGTH then return false end
	if #cleaned <= REFUSAL_MAX_LENGTH and REFUSAL_SET[cleaned] then return true end
	if text:find("?", 1, true) then return false end
	if REFUSAL_SET[cleaned] then return true end
	for i = 1, #REFUSAL_TURN_LEADS do
		local p = REFUSAL_TURN_LEADS[i]
		if (cleaned .. " "):sub(1, #p) == p then return true end
	end

	local padded = " " .. cleaned .. " "
	-- Only as the message's last words (third review): "yes please, but no thanks needed" and "sure but no
	-- thanks to raiding" are yeses.
	for i = 1, #REFUSAL_HARD_CLAUSES do
		if EndsWith(cleaned, REFUSAL_HARD_CLAUSES[i]) then return true end
	end
	for i = 1, #REFUSAL_VETO do
		if padded:find(REFUSAL_VETO[i], 1, true) then return false end
	end
	for i = 1, #REFUSAL_VETO_LEADS do
		local lead = REFUSAL_VETO_LEADS[i]
		if (cleaned .. " "):sub(1, #lead) == lead then return false end
	end
	for i = 1, #REFUSAL_PREFIXES do
		local p = REFUSAL_PREFIXES[i]
		if cleaned:sub(1, #p) == p then return true end
	end
	for i = 1, #REFUSAL_NOT_WISHED do
		if padded:find(REFUSAL_NOT_WISHED[i], 1, true) then return true end
	end
	for i = 1, #REFUSAL_CLAUSE_IGNORE do
		local cut = REFUSAL_CLAUSE_IGNORE[i]
		local at = padded:find(cut, 1, true)
		while at do
			padded = padded:sub(1, at) .. padded:sub(at + #cut)
			at = padded:find(cut, 1, true)
		end
	end
	for i = 1, #REFUSAL_CLAUSES do
		local clause = REFUSAL_CLAUSES[i]
		if padded:find(clause, 1, true) and not (later and REFUSAL_FIRST_ONLY[clause]) then return true end
	end
	return false
end

--- Whether a reply is unambiguously a refusal. `later`: it is not their first word to this guild (AnsweredBefore).
function Observer.IsRefusal(text, later)
	if type(text) ~= "string" then return false end
	if not GK.Config.Get("tracking.detectRefusals") then return false end
	return MatchesRefusal(text, Normalise(text), later)
end

Observer.REFUSALS = REFUSALS
Observer.REFUSAL_MAX_LENGTH = REFUSAL_MAX_LENGTH
Observer.REFUSAL_CLAUSE_MAX_LENGTH = REFUSAL_CLAUSE_MAX_LENGTH

-- ---------------------------------------------------------------------------
-- Acceptances
-- ---------------------------------------------------------------------------
-- A REPLY IS NOT CONSENT, and reading it as one is what this section exists to
-- undo. An invite is armed only by a message that unambiguously accepts —
-- either a short affirmative made entirely of acceptance + conversational
-- filler vocabulary ("sure!", "hell yea", "send invite", "count me in buddy",
-- "sure why not") or a non-interrogative sentence with zero negation/condition
-- tokens that explicitly asks to join ("Hello John, I would love to",
-- "why not john, ill give it a whirl"). Everything else stays a [QUESTION].
local STRONG = {
	yes = true, yess = true, yesss = true, yea = true, yeah = true, yah = true,
	yep = true, yup = true, y = true, aye = true,
	sure = true, ok = true, okay = true, kk = true, k = true,
	invite = true, inv = true, join = true, deal = true,
	absolutely = true, definitely = true, gladly = true, fs = true,
	ya = true, ye = true, yeh = true, yas = true,   -- 2.5.13
}

local FILLER = {
	please = true, pls = true, plz = true, thanks = true, thx = true,
	ty = true, tyvm = true, tysm = true, thank = true, you = true,
	me = true, up = true, sign = true, sounds = true, sound = true,
	good = true, great = true, nice = true, cool = true, awesome = true, sweet = true,
	love = true, would = true, to = true, thing = true,
	lets = true, let = true, go = true, ["in"] = true, im = true, i = true, am = true,
	id = true, ill = true, will = true, m = true, d = true, ll = true, s = true,
	that = true, works = true, hi = true, hey = true, hello = true, yo = true,
	hiya = true, there = true, man = true, bro = true, brother = true,
	bud = true, buddy = true, mate = true, boss = true, dude = true, sir = true,
	send = true, shoot = true, toss = true, hit = true, with = true,
	an = true, a = true, the = true, it = true, my = true, way = true,
	over = true, er = true, ["do"] = true, give = true, shot = true, whirl = true,
	try = true, ["for"] = true, of = true, course = true, hell = true, heck = true,
	count = true, down = true, indeed = true, bet = true,
	can = true, may = true, get = true,
	boy = true, lol = true, haha = true, omg = true,   -- 2.5.13 ("Boy do I!!!!")
}

local ACCEPT_IDIOMS = {
	" send it ", " send er ", " send over ", " count me in ", " sign me up ",
	" im in ", " i am in ", " im down ", " i am down ", " lets do it ", " lets go ",
	" id love to ", " i would love to ", " would love to ", " give it a shot ",
	" give it a whirl ", " give it a try ", " why not ", " for sure ", " of course ",
	" ofc ", " indeed i do ",
	" boy do i ", " sounds good ", " yes please ", " invite me ", " hell yes ", " hell yeah ",
}

-- A YES THAT LEADS (2.5.13). "sure i dont have a guild. as long as its not an
-- ad guild" and "sure! sorry, i was afk" begin with the answer and then go on;
-- the word lists above vetoed them on "dont" and "sorry" and filed both as
-- questions. A message whose first word (after a greeting) is one of these,
-- not itself asked ("sure?"), is a yes with something after it: the invite is
-- offered and the whole text stays on the row. A no anywhere in it still wins
-- (refusals are checked first), and a put-off ("later", "maybe") does not
-- count as yes.
local LEAD_YES = {
	sure = true, yes = true, yeah = true, yea = true, yep = true, yup = true,
	ok = true, okay = true, absolutely = true, definitely = true, ofc = true,
	ya = true, yeh = true, ye = true, kk = true,
}
-- 3.1.0: "oh wow umm sure" -- a sound made before the answer, not the answer.
local LEAD_GREETING = {
	hey = true, hi = true, hello = true, oh = true, ah = true, um = true, yo = true, well = true,
	wow = true, umm = true, ummm = true, uh = true, hmm = true,
}
-- 3.1.0: "Sounds good! was away, please try again" leads with its yes as two words.
local LEAD_SOUNDS = { good = true, great = true }
local LEAD_PUT_OFF = {
	later = true, maybe = true, tomorrow = true, soon = true, eventually = true, idk = true,
	-- 3.1.0 (second review): "sure, in a few days", "yeah tmrw", "sure brb", "sure after i finish this",
	-- "sounds good unless you raid".
	tmrw = true, tmr = true, ["2morrow"] = true, l8r = true, tonite = true, tonight = true, brb = true,
	weekend = true, after = true, afterwards = true, unless = true,
}
-- Times said in more than one word: " in a few", " in a bit", " in 5" (any number).
local LEAD_PUT_OFF_TIMES = {
	" in a few", " in a bit", " some other time", " another day",
	-- fourth review: "sure in an hour", "sure, give me an hour", "sure, in a day or two", "sure next week".
	" an hour", " in a day", " next week", " next month",
}
-- "in 3 days", "in 2 hrs": a number with a unit that is not now ("in 2 min", "in 1 sec" are now).
local LEAD_PUT_OFF_COUNTS = { " in %d+ days? ", " in %d+ hrs? ", " in %d+ hours? ", " in %d+ weeks? ", " in like %d+ days? ",
	" in like %d+ hours? ", " in %d+h ", " in %d+ h ",
	-- ten minutes or more is later ("sure in 20 mins"); "in 2 min" is now.
	" in [1-9]%d+ mins? ", " in [1-9]%d+ minutes? ", " in [1-9]%d+min ", " in like [1-9]%d+ mins? " }
-- A no-word anywhere after a leading yes leaves it a question (third review: "sure, nty").
local LEAD_REFUSAL_WORDS = { " nty ", " no thanks ", " no thank you ", " no ty ", " no thx " }
-- 3.1.0: "okay, let me ask my partner first" opens with a yes-word and then puts it off.
local LEAD_PUT_OFF_PHRASES = {
	" let me ask", " let me think", " let me check", " let me talk", " let me get back", " ask him", " ask her",
	" ask my ", " think about", " get back to you",
}
local LEAD_NOT_YES = { ["not"] = true, no = true, know = true, right = true }
local LEAD_YES_MAX_LENGTH = 180

--- Whether a reply opens with a plain yes (see LEAD_YES above).
local function LeadsWithYes(text, cleaned)
	if #cleaned > LEAD_YES_MAX_LENGTH then return false end
	local words = {}
	for word in cleaned:gmatch("%S+") do words[#words + 1] = word end
	local first = 1
	while words[first] and LEAD_GREETING[words[first]] do first = first + 1 end
	local span = 1
	if words[first] == "sounds" and LEAD_SOUNDS[words[first + 1] or ""] then span = 2 end
	if not words[first] or not (LEAD_YES[words[first]] or span == 2) then return false end
	-- "Absolutely not", "yeah no", "yeah right", "ya know, ...": not a yes. From
	-- his reply history, the two wrong calls the first draft made.
	if LEAD_NOT_YES[words[first + span] or ""] then return false end
	local padded = " " .. cleaned .. " "
	-- "sounds good but im staying solo": the two-word lead is a manner of speaking unless nothing turns it.
	if span == 2 and padded:find(" but ", 1, true) then return false end
	-- And not when it laughs ("sounds great lol", third review): it may be said in fun.
	if span == 2 and (padded:find(" lol ", 1, true) or padded:find(" haha ", 1, true) or padded:find(" lmao ", 1, true)
		or padded:find(" jk ", 1, true) or padded:find(" xd ", 1, true)) then
		return false
	end
	for i = 1, #LEAD_PUT_OFF_PHRASES do
		if padded:find(LEAD_PUT_OFF_PHRASES[i], 1, true) then return false end
	end
	for i = 1, #LEAD_PUT_OFF_TIMES do
		if padded:find(LEAD_PUT_OFF_TIMES[i], 1, true) then return false end
	end
	for i = 1, #LEAD_PUT_OFF_COUNTS do
		if padded:find(LEAD_PUT_OFF_COUNTS[i]) then return false end
	end
	for i = 1, #LEAD_REFUSAL_WORDS do
		if padded:find(LEAD_REFUSAL_WORDS[i], 1, true) then return false end
	end
	for i = first + span, #words do
		if LEAD_PUT_OFF[words[i]] then return false end
		if words[i] == "not" and (words[i + 1] == "now" or words[i + 1] == "yet") then return false end
	end
	-- The yes itself is not a question: "sure?" or "yes? what for" asks back.
	-- And in a message that asks something, the yes must stand apart from it:
	-- "sure, what times do you raid?" is an answer with a question after it;
	-- "okay who is this?" or "okay hardcore up?" is a manner of speaking.
	local asks = text:find("?", 1, true) ~= nil
	local runsIntoQuestion = asks
		and not (words[first + span] == "why" and words[first + span + 1] == "not")   -- "sure why not?"
	local raw = text:lower():gsub("\226\128\153", "'")
	local lead = words[first + span - 1]
	local at = raw:find(lead, 1, true)
	while at do
		local after = raw:sub(at + #lead):match("^[%s%p]*")
		local before = at == 1 or raw:sub(at - 1, at - 1):find("[^%a]")
		if before then
			if after:find("?", 1, true) then return false end
			if runsIntoQuestion and not after:find("[,%.!;:]") then return false end
			return true
		end
		at = raw:find(lead, at + 1, true)
	end
	return not runsIntoQuestion
end

-- AUTOMATIC REPLIES (2.5.13). In 3,266 first replies in his whisper history
-- (WIM, 2026-11-20) no other addon ever answered for anyone: no text came back
-- word for word from different people. The automatic ones say so themselves:
-- "auto message", "sorry friend, i am a bot.", "just a bot farming gold".
-- Those are neither a question nor an answer, so they are not left waiting.
local AUTOMATIC = {
	" auto message ", " automatic message ", " auto reply ", " autoreply ", " automated message ",
	" auto response ", " i am a bot ", " im a bot ", " just a bot ", " this is a bot ",
}
local AUTOMATIC_MAX_LENGTH = 60

-- SMALL TALK (2.5.17). A whole message that answers nothing: a goodbye, a
-- you're-welcome, one letter, a key held down. From the guild lead's queue,
-- 2026-11-20, where each sat under [QUESTION]: "yw", "take it easy", "sounds
-- yummy enjoy!", "have a great day", "wwwwwwwww", "a", "r". Like an automatic
-- reply, the row goes and one chat line says why.
local SMALL_TALK = {
	"yw", "np", "lol", "lmao", "haha", "ha", "hah", "hehe", "xd",
	"take it easy", "take care", "have fun", "enjoy", "sounds yummy enjoy", "you too", "you too bud",
	"u too", "same to you", "have a good day", "have a great day", "have a good evening",
	"have a great evening", "have a good night", "good night", "gn", "gl", "good luck", "cya", "bye",
	"reload", "p", "o7", "o",
}
local SMALL_TALK_SET

--- Whether a reply is small talk: answers neither yes, no, nor a question.
function Observer.IsSmallTalk(text)
	if type(text) ~= "string" or text:find("?", 1, true) then return false end
	local cleaned = Normalise(text)
	if cleaned == "" then return true end
	SMALL_TALK_SET = SMALL_TALK_SET or PhraseSet(SMALL_TALK)
	if SMALL_TALK_SET[cleaned] then return true end
	local letters = cleaned:gsub("%s", "")
	-- One stray letter, but not "k" or "y", which mean yes.
	if #letters <= 1 and letters ~= "k" and letters ~= "y" then return true end
	-- One key held down: "wwwwwwwww".
	if #letters >= 4 and letters == letters:sub(1, 1):rep(#letters) then return true end
	return false
end

-- AN ACKNOWLEDGMENT (3.1.0). Later in a conversation, "ty", "thanks so much", "understood, ty", "oh gotcha",
-- "will do, thx": a thank-you for his answer, not a new question for him. 16 of the 69 later whispers of
-- 2026-11-26..30 were this and each one opened the row again as waiting for him. Only ever asked about a
-- whisper AFTER the first (OnWhisper): as a first answer to a pitch, a bare "ty" is too unclear to drop.
local ACK_CORE = {
	ty = true, tyty = true, thanks = true, thank = true, thx = true, tysm = true, tyvm = true,
	gotcha = true, understood = true, great = true, cool = true, awesome = true, perfect = true,
}
local ACK_VOCAB = {
	you = true, too = true, u = true, ah = true, oh = true, ok = true, okay = true, will = true, ["do"] = true,
	bro = true, man = true, dude = true, bud = true, ["for"] = true, asking = true, so = true, nice = true,
	much = true, again = true, appreciate = true, it = true, very = true, sounds = true, ["and"] = true,
}
local ACK_MAX_LENGTH = 40

--- Whether a later whisper only thanks or acknowledges (see ACK_CORE above).
function Observer.IsAcknowledgment(text)
	if type(text) ~= "string" or text:find("?", 1, true) then return false end
	local cleaned = Normalise(text)
	if cleaned == "" or #cleaned > ACK_MAX_LENGTH then return false end
	local core = false
	for word in cleaned:gmatch("%S+") do
		if ACK_CORE[word] then core = true
		elseif not ACK_VOCAB[word] then return false end
	end
	return core
end

--- Whether a reply says it is automatic (another addon, or a bot).
function Observer.IsAutomatic(text)
	if type(text) ~= "string" then return false end
	local cleaned = Normalise(text)
	if cleaned == "" or #cleaned > AUTOMATIC_MAX_LENGTH then return false end
	local padded = " " .. cleaned .. " "
	for i = 1, #AUTOMATIC do
		if padded:find(AUTOMATIC[i], 1, true) then return true end
	end
	return false
end

local ACCEPT_VETO = {
	no = true, dont = true, cant = true, wont = true, never = true,
	nah = true, nope = true, nop = true, nty = true, pass = true, decline = true,
	sorry = true, sry = true, but = true, ["if"] = true, maybe = true,
	idk = true, unsure = true, wait = true, waiting = true, holding = true,
	later = true, soon = true, already = true, charter = true,
	-- 3.1.0 (review): a yes put off or with a condition is not one yet ("be glad to join next week").
	tomorrow = true, tonight = true, after = true, once = true, ["until"] = true, next = true, guess = true,
	probably = true, only = true, eventually = true,
	jk = true,   -- "sounds good jk" (fourth review): said in fun
	what = true, who = true, when = true, where = true, how = true, which = true,
}

local ACCEPT_CLAUSES = {
	" i would love to ", " id love to ", " would love to join ", " love to join ",
	" ill join ", " i will join ", " count me in ", " sign me up ",
	" send me an invite ", " send an invite ", " send invite ",
	" shoot me an invite ", " shoot me an inv ",
	" ill give it a whirl ", " ill give it a shot ", " ill give it a try ",
	" happy to join ",
	-- 2.5.17: "Hey there, sure that would be great. Thank you." and "nice
	-- thankl you for the invit and yes please", both left as [QUESTION].
	" sure that would be great ", " that would be great ", " yes please ", " sounds good ",
	" sure thing ", " id like that ", " yes i would ",
}

-- THE 3.1.0 YESES END THE MESSAGE (second review, 2026-11-30). His replies of 2026-11-26..30 that sat under
-- [QUESTION] and then joined said these last: "im interested, thanks", "i would like to join please", "why not, hook me
-- up then". A word list of put-offs cannot hold every way of saying "later" ("this weekend", "in 5", "tmrw",
-- "as long as its casual"), so these count only when nothing but a polite tail (POLITE_TAIL) follows them.
local END_CLAUSES = {
	-- First person only (fourth review): "would like to join" matched with anyone at all as its subject.
	" i am interested", " im interested", " id be interested", " i would be interested",
	" i would like to join", " id like to join", " ill be glad to", " i will be glad to",
	" hook me up",
	" i would like to join up", " send it over",   -- 22 December 2026
	-- Not " sounds great" (fifth review): "your guild sounds great" is a remark, not a yes. A message that opens
	-- with it ("sounds great, thanks!") is a yes through the lead (LeadsWithYes).
}
local POLITE_TAIL = {
	please = true, pls = true, plz = true, thanks = true, thank = true, you = true, thx = true, ty = true,
	tyvm = true, tysm = true, now = true, ["then"] = true, man = true, bro = true, dude = true, buddy = true,
	mate = true, sir = true, that = true, it = true, enter = true, join = true,
	guild = true, the = true, ["in"] = true, your = true, yours = true, me = true, too = true, again = true,
}

--- Whether `phrase` is in `cleaned` with nothing after its last appearance but POLITE_TAIL words.
EndsWith = function(cleaned, phrase)
	local padded = " " .. cleaned .. " "
	local last, at = nil, padded:find(phrase, 1, true)
	while at do
		last = at
		at = padded:find(phrase, at + 1, true)
	end
	if not last then return false end
	-- His own name said after it is polite too ("why not, hook me up <his first name>"): the words of the
	-- player's character name, as the {recruiter} token reads it (Core/Text.lua).
	local me = GK.API and GK.API.UnitName and GK.API.UnitName("player")
	local mine = {}
	if type(me) == "string" and not (GK.API.IsSecret and GK.API.IsSecret(me)) then
		for part in me:lower():gmatch("%a+") do mine[part] = true end
	end
	for word in padded:sub(last + #phrase):gmatch("%S+") do
		if not (POLITE_TAIL[word] or mine[word]) then return false end
	end
	return true
end

-- A YES THAT COMES LAST (3.1.0). "sorry, missed your whisper, sure invite me", "was busy questing
-- all day, but sure ill take an invite", "sorry, long night, sure you can invite me": an
-- apology or a story, then the yes. The veto words above ("sorry", "but") file these as questions. Each of
-- these asks for the invite in so many words, so it is a yes -- unless the message asks something ("?"),
-- is a refusal (checked first), or carries a no-word anywhere ("dont invite me", "you cant invite me").
local ACCEPT_LATE_MAX_LENGTH = 140
local LATE_YES = {
	" sure invite me", " sure you can invite me", " you can invite me", " sure ill take",
	" ill take an invite", " ill take invite", " please try again", " try again please",
	" sure i will join", " sure ill join", " i will accept your invite", " i will accept your guild invite",   -- 22 December 2026
}
local LATE_YES_NEGATION = {
	no = true, ["not"] = true, dont = true, never = true, cant = true, wont = true, nah = true, nope = true, nty = true,
	-- A put-off or a condition (review of 2026-11-30): "please try again tomorrow", "you can invite me once i hit
	-- 60", "ill take an invite when im on my main", "i guess you can invite me but i will probably leave".
	later = true, tomorrow = true, tonight = true, maybe = true, after = true, when = true, once = true, ["if"] = true,
	["until"] = true, soon = true, guess = true, probably = true, only = true, bit = true, hour = true,
	minute = true, minutes = true, week = true, next = true, eventually = true, idk = true, wait = true,
	-- third review: said before the phrase ("i wouldnt say im interested", "this weekend id like to join").
	wouldnt = true, doubt = true, nobody = true, hardly = true, weekend = true, few = true, days = true, jk = true,
	tmrw = true, tmr = true, ["2morrow"] = true, l8r = true, tonite = true,
}

-- Someone else said before an end clause (third review): "my friend would like to join", "he would like to join".
-- The yes is theirs, not the whisperer's, and the invite would go to the wrong character.
-- Not a list of people (one word short, always: the fourth review found "my buddy", "my hunter", "my guild",
-- "we"), but the words that make the yes someone else's or more than one person's: any possessive, any other
-- subject. "my friend and i would like to join", "we would like to join" stay questions: the invite is not for this
-- character alone.
local THIRD_PARTY = {
	my = true, our = true, his = true, her = true, their = true, we = true, us = true, them = true,
	he = true, she = true, they = true, someone = true, somebody = true, nobody = true, both = true,
	guy = true, mine = true,
}

--- Whether a message that ends with a yes phrase says nothing against it anywhere: no no-word, put-off or
--- condition (LATE_YES_NEGATION), and (for the end clauses) nobody else named.
local function NothingAgainst(cleaned, checkThirdParty)
	local prev
	for word in cleaned:gmatch("%S+") do
		if LATE_YES_NEGATION[word] and not (word == "not" and prev == "why") then return false end
		if checkThirdParty and THIRD_PARTY[word] then return false end
		prev = word
	end
	return true
end

local function LateYes(text, cleaned)
	if text:find("?", 1, true) or #cleaned > ACCEPT_LATE_MAX_LENGTH then return false end
	local hit = false
	for i = 1, #LATE_YES do
		if EndsWith(cleaned, LATE_YES[i]) then hit = true break end
	end
	if not hit then return false end
	-- Whose word it is, too (fifth review): "my friend says you can invite me" passes on someone else's say-so.
	return NothingAgainst(cleaned, true)
end

local ACCEPTANCE_MAX_LENGTH = 32
local ACCEPTANCE_CLAUSE_MAX_LENGTH = 96

--- Whether a reply is unambiguously an acceptance.
---
--- Checked AFTER `IsRefusal`, never before, so any overlap with polite filler
--- ("im good", "no thanks") is excluded up front.
function Observer.IsAcceptance(text)
	if type(text) ~= "string" then return false end

	local cleaned = Normalise(text)
	if cleaned == "" then return false end
	if MatchesRefusal(text, cleaned) then return false end
	-- A yes that leads is a yes, whatever follows it, a question included
	-- (2.5.13): the invite is offered and the words stay on the row.
	if LeadsWithYes(text, cleaned) then return true end
	if LateYes(text, cleaned) then return true end
	if text:find("?", 1, true) then return false end
	if #cleaned > ACCEPTANCE_CLAUSE_MAX_LENGTH then return false end

	local words = {}
	for word in cleaned:gmatch("%S+") do
		words[#words + 1] = word
	end
	for i = 1, #words do
		local w = words[i]
		if ACCEPT_VETO[w] then return false end
		if w == "not" and words[i - 1] ~= "why" then return false end
	end

	local padded = " " .. cleaned .. " "
	if #cleaned <= ACCEPTANCE_MAX_LENGTH then
		local strong = false
		local allVocab = true
		for i = 1, #words do
			local w = words[i]
			if STRONG[w] then
				strong = true
			elseif not FILLER[w] then
				local whyNot = (w == "why" and words[i + 1] == "not")
					or (w == "not" and words[i - 1] == "why")
				if not whyNot then
					allVocab = false
					break
				end
			end
		end
		if not strong then
			for i = 1, #ACCEPT_IDIOMS do
				if padded:find(ACCEPT_IDIOMS[i], 1, true) then
					strong = true
					break
				end
			end
		end
		if strong and allVocab then return true end
	end

	for i = 1, #ACCEPT_CLAUSES do
		if padded:find(ACCEPT_CLAUSES[i], 1, true) then
			return true
		end
	end
	for i = 1, #END_CLAUSES do
		if EndsWith(cleaned, END_CLAUSES[i]) then return NothingAgainst(cleaned, true) end
	end
	return false
end

Observer.ACCEPTANCE_MAX_LENGTH = ACCEPTANCE_MAX_LENGTH
Observer.ACCEPTANCE_CLAUSE_MAX_LENGTH = ACCEPTANCE_CLAUSE_MAX_LENGTH

--- How the replies of this session were read (3.1.0, /gk diag): automatic, smallTalk, refused, accepted, question,
--- acknowledged, and the slowest single reading in milliseconds.
Observer.counts = { automatic = 0, smallTalk = 0, refused = 0, accepted = 0, question = 0, acknowledged = 0, slowestMs = 0 }

local function Count(kind, started)
	Observer.counts[kind] = (Observer.counts[kind] or 0) + 1
	local clock = rawget(_G, "debugprofilestop")
	if started and type(clock) == "function" then
		local ms = clock() - started
		if ms > Observer.counts.slowestMs then Observer.counts.slowestMs = ms end
	end
end

local function ClockNow()
	local clock = rawget(_G, "debugprofilestop")
	return type(clock) == "function" and clock() or nil
end

--- Whispers the client hid (OnSystemMessage below says when): nothing in them can be read or compared, so they are
--- counted and left to the game's own chat.
local unreadableWhispers = 0

--- Files a no: `outcome` "refused" (in words) or "declined" (the invite dialog). One person's no counts once in the
--- statistics, however many ways they say it.
local function RecordNo(key, entry, outcome, now)
	local before = entry.declined
	GK.Ledger.RecordOutcome(key, outcome, now)
	if not before then GK.Stats.RecordDecline(entry.templateId, entry.source) end
end

--- Whether a reply written at `at` came after an earlier one, or after an invite.
local function AnsweredBefore(entry, at)
	return entry.invited == true or (type(entry.repliedAt) == "number" and at > entry.repliedAt)
end

local function OnWhisper(text, sender)
	if GK.API.IsSecret(text) or GK.API.IsSecret(sender) then
		unreadableWhispers = unreadableWhispers + 1
		return
	end
	if not sender or sender == "" then return end
	local started = ClockNow()

	local name, realm = GK.SplitFullName(sender)

	local key = GK.Ledger.ResolveKey(nil, name, realm)
	if not key then return end

	local entry = GK.Ledger.Get(key)
	if not entry then return end          -- not someone we contacted
	if entry.refused then return end      -- already declined in words

	-- A GUILDMATE IS NOT A RECRUIT. The ledger keeps everyone it ever pitched,
	-- including the ones who joined, so a member whispering about the raid time
	-- landed here months later, was filed as a reply to a pitch they had already
	-- accepted, and was put under a button offering to invite them to the guild
	-- they were standing in.
	--
	-- Two sources, because neither alone is enough. `joined` is only set when
	-- the addon watched the roster change, so anybody who joined while it was
	-- reloading is missing from it; the live roster covers those but is nil for
	-- the first seconds of a session, before the first roster arrives.
	-- Somebody who has left since is a recruit again: they may be asking to come back.
	if GK.Ledger.InGuild(entry) or Observer.IsGuildMember(key) then
		-- And whatever was still waiting from before they joined is not.
		GK.Ledger.CloseReply(key)
		return
	end

	-- AN AUTOMATIC REPLY IS NOT AN ANSWER (2.5.13): "auto message", "i am a
	-- bot". Not counted as a reply, not left waiting as a question; the row
	-- goes, and one chat line says why, so a wrong call can be seen.
	if Observer.IsAutomatic(text) then
		Count("automatic", started)
		GK.Ledger.CloseReply(key)
		GK.Queue.Remove(key)
		GK.Print(format(L["REPLY_AUTOMATIC"], entry.name or "?", text))
		GK.Controller.Notify()
		return
	end

	-- SMALL TALK IS NOT A QUESTION (2.5.17): "yw", "take it easy",
	-- "wwwwwwwww". The row goes with one chat line, as above; but a yes that
	-- is waiting stays, so a "thanks" after "sure" keeps the invite offered.
	--
	-- 2.7.1: small talk never takes away a row he can see. The guild lead,
	-- 2026-11-21: a row "should persist until i hit skip or until the join";
	-- a "lol ok" in the middle of a conversation in the whisper window is not
	-- him dealing with them. It only keeps a new [QUESTION] row from opening.
	if Observer.IsSmallTalk(text) and not (entry.replyState == "open" and entry.replyKind == "accepted") then
		Count("smallTalk", started)
		local row = Observer.findCandidate and Observer.findCandidate(key, name, realm) or nil
		if (row and row.source ~= "welcome") or GK.Queue.Contains(key) then
			GK.Controller.Notify()
			return
		end
		GK.Ledger.CloseReply(key)
		GK.Print(format(L["REPLY_SMALL_TALK"], entry.name or "?", text))
		GK.Controller.Notify()
		return
	end

	-- A conversation is counted as ONE reply in Stats regardless of how many
	-- messages pass back and forth, while follow-up whispers still flow to
	-- QueueFrame so a second question or a post-answer "yes invite me" is never
	-- dropped on the floor.
	local firstReply = not entry.replied
	if firstReply then
		GK.Ledger.RecordOutcome(key, "replied")
		GK.Stats.RecordReply(entry.templateId, entry.source)
	end

	-- A refusal is still a reply and is still counted as one: they read the
	-- pitch and answered it, which is exactly what a reply rate measures. What
	-- changes is what happens next.
	if Observer.IsRefusal(text, not firstReply or entry.invited == true) then
		Count("refused", started)
		RecordNo(key, entry, "refused")
		-- 2.8.2: the row stays, with No on, so the flyer is one press away
		-- (the guild lead: "since you said no here is my flyer"); the queue
		-- window makes a [NO] row for someone it had no row for. The big
		-- button never acts on a row marked No.
		if Observer.onRefusal then
			Observer.onRefusal(key, entry, text)
		else
			GK.Queue.Remove(key)
		end

		-- Said out loud, because a silent drop is indistinguishable from a
		-- missed reply -- and if the match was wrong, this line is the only
		-- way anyone would ever find out.
		GK.Print(format(L[GK.InviteWording("REPLY_REFUSED")], entry.name or "?"))
		GK.Controller.Notify()
		return
	end

	if firstReply and GK.Config.Get("ui.soundOnReply") then
		GK.API.PlaySound(GK.SOUND_REPLY)
	end

	-- §5.0: an inbound lead interrupts. The UI layer decides how to show it;
	-- this module only announces that it happened.
	--
	-- ONLY AN ACCEPTANCE GETS THIS. An interrupt puts its subject under the very
	-- next press, and the next press invites -- so handing an interrupt to
	-- somebody who has not said yes is the same act as inviting them, one click
	-- removed, and the click is one the player was already going to make.
	--
	-- Either way the lead is written to the ledger FIRST (2.4.12), before the
	-- queue hears of it: the queue is not saved, and a /reload between this
	-- whisper and the player's answer used to delete the row for good.
	if Observer.IsAcceptance(text) then
		Count("accepted", started)
		GK.Ledger.OpenReply(key, "accepted", text)
		if Observer.onReply then
			Observer.onReply(entry, key, text)
		end
		return
	end

	-- Everything else: counted as a reply, said out loud once, and surfaced in
	-- QueueFrame as [QUESTION] without arming the 1-button invite queue.
	--
	-- Someone already queued as [ACCEPTED] who then asks something stays
	-- accepted -- the queue keeps their row and flags the question -- so the
	-- saved lead does the same.
	-- A thank-you after his answer (3.1.0) leaves the row as it was: counted, nothing re-opened.
	if not firstReply and Observer.IsAcknowledgment(text) then
		Count("acknowledged", started)
		GK.Controller.Notify()
		return
	end

	Count("question", started)
	local stillAccepted = entry.replyState == "open" and entry.replyKind == "accepted"
		and GK.Queue.Contains(key)
	GK.Ledger.OpenReply(key, stillAccepted and "accepted" or "question", text)
	if stillAccepted then GK.Ledger.NoteReplyFollowUp(key, true) end
	local who = entry.name or "?"
	if Observer.onQuestion then Observer.onQuestion(entry, key, text) end
	if firstReply then
		GK.Print(format(L[GK.InviteWording("REPLY_UNCLEAR")], who, who))
	end
end

-- ---------------------------------------------------------------------------
-- Declines
-- ---------------------------------------------------------------------------
-- A decline is a person clicking "decline" on the invite dialog. On Forever a
-- guild invite is never refused automatically, so every decline is a human
-- one and there is no instant/automatic split to measure. (The auto-decline
-- detection that used to live here was removed on 2026-11-14; see
-- REQUIREMENTS.md, "Deferred", for the branch that keeps it.)

local declinePattern
local declineAllPattern       -- "%s is declining all guild invitations." (2.7.0)
local joinedPattern           -- "%s has joined the guild." (2.7.0)
local alreadyGuildedPattern
local invitedPattern
local alreadyInvitedPattern
local notFoundPatterns = {}   -- the invitee is offline (2.5.10)
local OnYesOffline            -- defined below, beside OnAlreadyGuilded

local function ResolveTracked(name, realm)
	local key = GK.Ledger.ResolveKey(nil, name, realm)
	local entry = key and GK.Ledger.Get(key) or nil
	local cand = Observer.findCandidate and Observer.findCandidate(key, name, realm) or nil
	if not entry and cand and cand.key then
		key = cand.key
		entry = GK.Ledger.Get(key)
	end
	return key, entry, cand
end

local function ClearConfirmedCandidate(key, cand)
	if key then GK.Queue.Remove(key) end
	if cand and cand.key and cand.key ~= key then
		GK.Queue.Remove(cand.key)
	end
	if Observer.onInviteConfirmed then
		Observer.onInviteConfirmed(key)
		if cand and cand.key and cand.key ~= key then
			Observer.onInviteConfirmed(cand.key)
		end
	end
end

--- Whether this candidate is a row he sees in the queue window: a queued row
--- or a [QUESTION] row (which the window keeps on its own), never a welcome.
--- Since 2.7.1 a [QUESTION] row is one too: a row stays until he skips it or
--- they join, so an invite to someone who asked a question marks that row.
local function QueuedRow(cand)
	return cand ~= nil and cand.key ~= nil and cand.source ~= "welcome"
		and (cand.isQuestion == true or GK.Queue.Contains(cand.key))
end
Observer.QueuedRow = QueuedRow

--- One invite gone out to `name`, however it was learned: the ledger, the
--- statistics and the totals, once per person.
---
--- A queued row then STAYS (2.7.0), marked waiting, until the answer comes
--- (Pipeline/InviteFlow.lua): the guild lead invites the queue one at a time
--- and wanted to see whom he is waiting on. Anyone else -- a [QUESTION] row,
--- someone invited from elsewhere -- is cleared, as before.
--- @return boolean whether the person is one GuildKeeper tracks
local function ConfirmInvite(name, realm)
	local key, entry, cand = ResolveTracked(name, realm)
	if not key or (not entry and not cand) then
		return false
	end
	GK.Actions.NoteInviteAttempt()
	if not (entry and entry.invited) then
		if not entry and cand and cand.source ~= "reply" and not cand.isQuestion then
			entry = GK.Ledger.RecordContact(cand, nil)
			GK.Stats.RecordSent(nil, cand.source)
			if cand.group then
				local weekday, hour = GK.RealmTimeBucket()
				GK.Learning.RecordContact(cand.group, weekday, hour)
			end
		end
		if entry then
			GK.Ledger.RecordOutcome(key, "invited")
		end
		local t = GK.Controller.Totals()
		t.invites = (t.invites or 0) + 1
	end
	if QueuedRow(cand) then
		GK.InviteFlow.Sent(cand)
	else
		ClearConfirmedCandidate(key, cand)
	end
	GK.Controller.Notify()
	return true
end

--- His own /ginvite, seen as it is made (2.7.0).
---
--- hooksecurefunc(C_GuildInfo, "Invite", ...) runs this AFTER the game's own
--- call, which has already gone out untainted from Blizzard's chat box; it only
--- reads the name. The slash command's handler looks the function up at the
--- moment it runs (Blizzard_ChatFrameBase/Shared/SlashCommands.lua, "GUILD_INVITE":
--- `C_GuildInfo.Invite(msg)`), so the hook sees every /ginvite, and the guild
--- window's own invite too. Why not the system line: Forever never delivered it
--- (Pipeline/InviteFlow.lua, top).
function Observer.OnInviteCommand(target)
	if type(target) ~= "string" or target == "" then return false end
	if GK.API.IsSecret(target) then return false end
	local name, realm = GK.SplitFullName(target)
	return ConfirmInvite(name, realm)
end

--- Server confirmation that a guild invite was sent (`ERR_GUILD_INVITE_S`) or
--- refused because a guild invite is already pending (`ERR_ALREADY_INVITED_TO_GUILD_S`).
---
--- On Forever 1.60.1, `C_GuildInfo.Invite` is strictly Blizzard-UI-only
--- (`#protected` + `DisallowFromMacro`, Guides/AddonDevelopment.md §1i), so the
--- officer copies `/ginvite <Name>` from QueueFrame and sends it in Blizzard's
--- untainted chat edit box. Since 2.7.0 the invite is seen first by
--- Observer.OnInviteCommand; this line, where a client sends it, says the same.
--- Unrelated manual `/ginvite`s to friends never seen in Ledger or Queue are
--- ignored so GuildKeeper never inflates outreach or conversion counts.
local function OnInvitedToGuild(message)
	if invitedPattern then
		local who = message:match(invitedPattern)
		if who then
			local name, realm = GK.SplitFullName(who)
			ConfirmInvite(name, realm)
			return true
		end
	end

	if alreadyInvitedPattern then
		local who = message:match(alreadyInvitedPattern)
		if who then
			local name, realm = GK.SplitFullName(who)
			local key, entry, cand = ResolveTracked(name, realm)
			if not key or (not entry and not cand) then
				return true
			end
			GK.Actions.NoteInviteAttempt()
			-- An invite is out to them: a queued row waits for its answer.
			if QueuedRow(cand) then
				GK.InviteFlow.Sent(cand)
			else
				ClearConfirmedCandidate(key, cand)
			end
			GK.Controller.Notify()
			return true
		end
	end

	return false
end

--- The server refusing an invite because the player is already in a guild.
---
--- This is the ONLY first-hand evidence of guild membership the client gets.
--- /who reported them unguilded when they were scanned; nothing rechecks
--- between the scan and the press, and at the level cap during recruiting
--- hours that gap is exactly where every other recruiter is working. The
--- invite that produced this message cannot be un-spent -- but the second one
--- can, and so can the whisper that would have gone with it.
---
--- Deliberately NOT a decline. A decline is a person saying no to this guild;
--- this is stale data. Filing it as a decline would blame a template for a
--- refusal it never caused and drag down its measured conversion rate.
local function OnAlreadyGuilded(message)
	if not alreadyGuildedPattern then return false end

	local who = message:match(alreadyGuildedPattern)
	if not who then return false end

	local name, realm = GK.SplitFullName(who)
	local key, _, cand = ResolveTracked(name, realm)
	if not key then return false end

	GK.Ledger.RecordOutcome(key, "guilded")

	-- Someone who said yes and has joined another guild since: said, because
	-- a yes that silently vanishes from the list reads as a lost one (2.5.10).
	if cand and cand.source == "reply" then
		GK.Print(L["YES_SKIPPED_GUILDED"], cand.name or name or "?")
	end

	-- Out of the running. A queued row with an invite out (2.7.0) stays,
	-- marked "already in a guild", so the answer is seen rather than the row
	-- vanishing; the big button skips a marked row, so no press is spent
	-- learning it twice. Anyone else leaves the queue, as before.
	if QueuedRow(cand) then
		GK.InviteFlow.Settle(cand, GK.InviteFlow.GUILDED)
	else
		ClearConfirmedCandidate(key, cand)
	end

	GK.Controller.Notify()
	return true
end

--- The server saying the person an invite went to is not online (2.5.10).
---
--- Only for someone who said yes and whose invite command is up: they
--- are skipped -- out of the queue for this session, so the next press moves
--- on to the next yes -- and the line says so. Their saved yes is left open,
--- so they come back after a reload, as any waiting reply does, while it is
--- inside the restore window. Anyone else is not this module's business.
---
--- Which line the server sends for /ginvite to someone offline is not settled
--- on Forever (Guides/AddonDevelopment.md §1s, G-F13), so both the guild
--- system's "not found" and the chat one are read; a client with neither
--- simply never skips, and the invite command waits as it did before.
OnYesOffline = function(message)
	for i = 1, #notFoundPatterns do
		local who = message:match(notFoundPatterns[i])
		if who then
			local name, realm = GK.SplitFullName(who)
			local key, _, cand = ResolveTracked(name, realm)
			-- An invite out to a queued row (2.7.0): the row says so and stays.
			local mark = cand and cand.invite
			if key and QueuedRow(cand) and mark and mark.state == GK.InviteFlow.WAITING then
				GK.InviteFlow.Settle(cand, GK.InviteFlow.OFFLINE)
				GK.Controller.Notify()
				return true
			end
			-- Only with their invite command up (`forceInvite`, set by the press
			-- that offered it): the chat line also answers a plain whisper.
			-- 2.7.1: the row stays, marked offline, instead of leaving for the
			-- session; the big button skips a marked row all the same.
			if key and cand and cand.source == "reply" and cand.forceInvite then
				if QueuedRow(cand) then GK.InviteFlow.Settle(cand, GK.InviteFlow.OFFLINE) end
				if Observer.onInviteConfirmed then Observer.onInviteConfirmed(cand.key or key) end
				GK.Print(L["YES_SKIPPED_OFFLINE"], cand.name or name or "?")
				GK.Controller.Notify()
				return true
			end
			return false
		end
	end
	return false
end

--- A system line, which may be one the client will not let us read.
---
--- Chat text arrives SECRET during a keystone, a PvP match or a boss fight, and
--- `type()` still calls it a string, so the only safe test is `IsSecret`. Without
--- it the first `message:match` raises and the client reports GuildKeeper as
--- broken to the player (observed in a dungeon, 2026-09-16).
---
--- Returning early is a real loss, not just a quiet one: an invite refused
--- because somebody is already guilded, or a decline, announced during a
--- lockdown is never seen, so the ledger keeps a player it should have dropped.
--- That is counted rather than swallowed, so "nobody declined" and "we could not
--- read what the server said" stay tellable apart.
local unreadableSystem = 0

local function OnSystemMessage(message)
	if not message then return end
	if GK.API.IsSecret(message) then
		unreadableSystem = unreadableSystem + 1
		return
	end

	if OnInvitedToGuild(message) then return end
	if OnAlreadyGuilded(message) then return end
	if OnYesOffline(message) then return end
	if Observer.OnJoinedLine(message) then return end

	local state = GK.InviteFlow.DECLINED
	local who = declinePattern and message:match(declinePattern) or nil
	if not who and declineAllPattern then
		who = message:match(declineAllPattern)
		state = GK.InviteFlow.REFUSING
	end
	if not who then return end

	local name, realm = GK.SplitFullName(who)

	-- The row an invite is out for shows the answer (2.7.0), and the next
	-- invite comes up.
	local key, entry, cand = ResolveTracked(name, realm)
	if QueuedRow(cand) then
		GK.InviteFlow.Settle(cand, state)
		GK.Controller.Notify()
	end

	if not key or not entry then return end

	RecordNo(key, entry, "declined")
end

-- ---------------------------------------------------------------------------
-- Joins and departures
-- ---------------------------------------------------------------------------

local roster = nil       -- nil means no baseline yet
local memberKeys = nil   -- nil means no roster has been read at all
local readWhole = false  -- a complete roster has been read this session

-- The roster's names are read into the table kept from two updates ago, emptied first, and the two swap places
-- (addon performance round 17): a table of 900 names built anew each update was 24 KB of garbage a roster update.
-- `spare` is nil while a read is in flight, so an error part-way costs one new table and nothing else.
local spare = {}

--- The names on the roster now, and whether every row could be read. A row that is still on its way, or that the
--- client hides (a boss fight), says nothing about the person in it.
local function ReadRoster()
	local members = spare or {}
	spare = nil
	for name in pairs(members) do members[name] = nil end
	local api = GK.API
	local read, isSecret = api.GetGuildRosterInfo, api.IsSecret
	local total = api.GetNumGuildMembers() or 0
	local whole = total > 0
	for i = 1, total do
		local name = read(i)
		-- A secret name (Patch 12.0) is dropped before it is tested: it is a row not yet read, never a join.
		if name and not isSecret(name) and name ~= "" then members[name] = true else whole = false end
	end
	return members, whole
end

--- Whether somebody new to this session's roster was a member already: the first reads were incomplete, and the
--- census has known them for longer than a moment. Without this, half a roster at login makes joiners of the rest.
local function WasMember(name)
	local record = GK.Census.Get(name)
	return record ~= nil and not record.left and (record.firstSeen or 0) < GK.Now() - 60
end

--- Someone who has joined the guild leaves the queue (2.7.0): their row, a
--- [QUESTION] row, and the invite waiting on them. A welcome row is left
--- alone: it is FOR someone who has joined. Returns whether a row went.
---
--- Only the queue: the join itself (the ledger's "joined", the statistics, the
--- welcome and its join number) is still counted once, from the roster below,
--- so the system line and the roster cannot count one join twice.
function Observer.TakeJoinerOffQueue(name, realm)
	local key, _, cand = ResolveTracked(name, realm)
	if not cand or cand.source == "welcome" then return false end
	local rowKey = cand.key or key
	if QueuedRow(cand) then GK.InviteFlow.Settle(cand, GK.InviteFlow.JOINED) end
	if rowKey then GK.Queue.Remove(rowKey) end
	if key and key ~= rowKey then GK.Queue.Remove(key) end
	if Observer.onInviteConfirmed then Observer.onInviteConfirmed(rowKey) end
	GK.Controller.Notify()
	return true
end

--- "%s has joined the guild." (2.7.0): seen in his chat on Forever (ChatRecorder
--- keeps fourteen of them from 2026-11-21) and arrives before the roster does.
function Observer.OnJoinedLine(message)
	local who = joinedPattern and message:match(joinedPattern) or nil
	if not who then return false end
	local name, realm = GK.SplitFullName(who)
	Observer.TakeJoinerOffQueue(name, realm)
	return true
end

local function KeyForRosterName(fullName)
	local name, realm = GK.SplitFullName(fullName)
	return GK.Ledger.PlayerKey(nil, name, realm)
end

--- The roster, re-keyed the way the ledger keys people.
---
--- A SECOND INDEX RATHER THAN A REPLACEMENT. The diff above has to run on the
--- roster's own strings, because that is what it compares between updates; the
--- membership question has to be asked in ledger keys, because that is what a
--- whisper resolves to. Same rows, two key spaces, and collapsing them would
--- break whichever caller lost.
local keyOfName = {}   -- roster name -> ledger key, for the names on the roster read last (nil: no key)

local function IndexKeys(members)
	local keys, known = {}, {}
	for name in pairs(members) do
		local key = keyOfName[name]
		if key == nil then key = KeyForRosterName(name) or false end
		known[name] = key
		if key then keys[key] = true end
	end
	keyOfName = known
	return keys
end

--- Whether `current` and `previous` hold the same names (the same count, and each of one in the other).
local function SameNames(current, previous)
	local n = 0
	for name in pairs(current) do
		if not previous[name] then return false end
		n = n + 1
	end
	for _ in pairs(previous) do n = n - 1 end
	return n == 0
end

--- Whether this key belongs to somebody currently on the guild roster.
---
--- THREE-VALUED, like `Roster/Policy.lua`'s `Reaches` and for the same reason:
--- nil is "no roster has been read yet", which is not the same answer as "not
--- a member" and must not be allowed to read as one. A caller that wants to
--- act on absence has to decide what to do about not knowing.
function Observer.IsGuildMember(key)
	if not memberKeys then return nil end
	return memberKeys[key] == true
end

--- Gives the recruits whose dates were shed before round 36 the dates that the member list has for them, once per
--- guild. Only an exact date, and only after the contact: a member recorded so as not to be whispered is no recruit.
local function RestoreDates(entries)
	for _, entry in pairs(entries) do
		if entry.joined and not entry.joinedAt then
			local record = GK.Census.Get(GK.TargetName(entry.name, entry.realm) or entry.name)
			if record and record.tenureFrom == GK.Census.KNOWN and (entry.lastContact or math.huge) <= record.joinedAt then
				entry.joinedAt = record.joinedAt
				if record.left then entry.left, entry.leftAt = true, record.leftAt end
			end
		end
	end
end

--- How long each recruit stayed who has left again, in seconds.
local function Stays(entries)
	local stays = {}
	for _, entry in pairs(entries) do
		if entry.joinedAt and entry.leftAt and entry.leftAt > entry.joinedAt then
			stays[#stays + 1] = entry.leftAt - entry.joinedAt
		end
	end
	return stays
end

local reconciled = false   -- the contact records have been compared with a complete roster this session

--- Who joined or left while this computer was off (round 35). The comparison below sees only what changes while it
--- watches, so a recruit who left overnight stayed "in the guild" on their contact record: a whisper asking to come
--- back was passed over in the first seconds of a session, and the retention figures never counted them. Once a
--- session, at the first complete roster.
local function Reconcile(keys)
	local bucket = GK.Ledger.Bucket(GK.Ledger.GuildKey())
	if reconciled or not bucket then return end
	reconciled = true
	local now = time()
	local restore = not bucket.datesRestored
	if restore then RestoreDates(bucket.entries) end
	for key, entry in pairs(bucket.entries) do
		if entry.joined then
			-- either list is enough to say that they are here: a key needs the realm's name, which can be late at login
			local record = GK.Census.Get(GK.TargetName(entry.name, entry.realm) or entry.name)
			if keys[key] or (record and not record.left) then
				if entry.left then entry.left, entry.backAt = nil, now end
			elseif not entry.left then
				local at = GK.Ledger.LoggedDeparture(entry) or record and record.left and record.leftAt or nil
				local first = entry.leftAt == nil
				entry.left = true
				-- without a date nothing more is known than that they are gone
				if at then
					entry.leftAt = at
					if first and entry.joinedAt and at > entry.joinedAt and GK.Config.Get("tracking.retentionEnabled") then
						GK.Stats.RecordDeparture(entry.joinedAt, at, entry.templateId, entry.source)
					end
				end
			end
		end
	end
	if restore then
		bucket.datesRestored = true
		if GK.Config.Get("tracking.retentionEnabled") then GK.Stats.RestoreRetention(Stays(bucket.entries)) end
	end
end

local function OnRosterUpdate()
	local current, whole = ReadRoster()
	local wholeBefore = readWhole

	-- The first roster of a session is a baseline, not a change. Treating it
	-- as one would credit GuildKeeper with converting the entire guild on every
	-- login.
	--
	-- And an EMPTY first roster is not a baseline at all. GUILD_ROSTER_UPDATE
	-- fires at login before the roster data has actually arrived, reporting
	-- zero members; accepting that as the baseline would make every real
	-- member look like a new join on the following update. Wait for a roster
	-- with somebody in it.
	if roster == nil then
		if next(current) == nil then spare = current return end
		roster = current
		readWhole = whole
		memberKeys = IndexKeys(current)
		if whole then Reconcile(memberKeys) end
		-- The first moment both halves of "is this lead still open" can be
		-- answered: the ledger has been loaded since ADDON_LOADED, and only
		-- now is there a roster to rule out the people who joined meanwhile.
		-- The saved queue first (2026-12-02, Pipeline/Queue.lua): a reply then
		-- promotes its own row rather than adding a second one.
		Observer.RestoreQueue()
		Observer.RestoreReplies()
		return
	end
	-- The guild's name can arrive after its first roster (a login quirk): the
	-- saved queue and the waiting replies are asked for again until they have
	-- been put back. Free once they have.
	if whole and not reconciled then Reconcile(IndexKeys(current)) end
	Observer.RestoreQueue()
	Observer.RestoreReplies()

	-- An incomplete read shows who is there, never who has gone: the names it lacks are carried over. It used to file
	-- each of them as having left, and as arriving again at the next read.
	if whole then readWhole = true else for name in pairs(roster) do current[name] = true end end

	-- Nobody joined and nobody left (most updates: a member changing zone sends one): the diff below finds nothing
	-- and the keys are the ones already held, so neither is worked out again (addon performance round 1; 900
	-- members: 1.46 ms an update to 0.4 ms).
	if SameNames(current, roster) then
		spare = roster
		roster = current
		return
	end

	local now = time()

	for name in pairs(current) do
		if not roster[name] then
			-- Off the queue whoever they are (2.7.0); counted below only if ours.
			Observer.TakeJoinerOffQueue(GK.SplitFullName(name))
			local key = KeyForRosterName(name)
			local entry = key and GK.Ledger.Get(key)
			-- somebody who had left is back
			if entry and entry.joined then entry.left, entry.backAt = nil, now end
			-- Only counts if we actually contacted them. Someone an officer
			-- recruited by hand is a join, but not one of ours, and claiming
			-- it would inflate every conversion rate in the addon.
			if entry and not entry.joined and (wholeBefore or not WasMember(name)) then
				GK.Ledger.RecordOutcome(key, "joined")
				GK.Stats.RecordJoin(entry.templateId, entry.source)

				if entry.group then
					-- Attributed to the bucket the CONTACT happened in, not
					-- the join: the question being learned is when it is worth
					-- whispering people.
					local weekday, hour = GK.RealmTimeBucket(entry.lastContact)
					GK.Learning.RecordJoin(entry.group, weekday, hour)
				end

				-- Extension point, nil by default. Nothing in the addon assigns
				-- it: the greeting is handed to the batcher below, and the
				-- statistics are recorded above. Marked as deliberate for the
				-- reason in §1as -- an unassigned callback is indistinguishable
				-- from a branch that was meant to do something and does not.
				-- A join GuildKeeper caused is the only exact join date there will ever be, so the census
				-- takes it as known. Roster set this through onJoin until 3.0.0; the census is the core's, so
				-- Recruiting records it itself and works with Roster absent.
				GK.Census.NoteJoin(GK.TargetName(entry.name, entry.realm) or entry.name, GK.Now(), GK.Census.KNOWN)
				if Observer.onJoin then Observer.onJoin(entry, key) end

				-- Handed to the batcher, which greets by timer and folds a
				-- burst of joins into one guild-chat line.
				--
				-- This used to queue for the next press, on the belief that
				-- SendChatMessage needs a hardware event. It does -- for SAY,
				-- YELL and CHANNEL, outdoors, since 8.2.5. WHISPER and GUILD
				-- carry no such requirement (Guides §1am), and the batcher
				-- falls back to the queue if a send is refused anyway.
				-- Only while welcoming is on (GuildKeeper_Welcomer, 2026-11-30): without it nobody is greeted, and
				-- the first recruit to join in a session says so once, so an update that dropped the greeting is
				-- not silent.
				if not GK.IsActive("welcoming") and GK.Config.Get("pipeline.welcomeEnabled") and not Observer.saidNoWelcomer then
					Observer.saidNoWelcomer = true
					GK.Print(L["WELCOME_NEEDS_WELCOMER"], entry.name or "?")
				end
				if GK.IsActive("welcoming") and GK.Config.Get("pipeline.welcomeEnabled") then
					GK.Welcome.FromObserver({
						key = key,
						name = entry.name,
						realm = entry.realm,
						fullName = GK.TargetName(entry.name, entry.realm) or entry.name,
						-- The roster's own string: the census path's key for the same person (2026-12-02), so the
						-- Welcomer greets them once, by whichever path reached them first.
						rosterName = name,
						level = entry.level,
						source = "welcome",
					})
				end
			end
		end
	end

	for name in pairs(roster) do
		if not current[name] then
			local key = KeyForRosterName(name)
			local entry = key and GK.Ledger.Get(key)
			if entry and entry.joined and not entry.left then
				local first = entry.leftAt == nil   -- one join, one departure, however often they come and go
				GK.Ledger.RecordOutcome(key, "left", now)
				if first and GK.Config.Get("tracking.retentionEnabled") then
					GK.Stats.RecordDeparture(entry.joinedAt, now, entry.templateId, entry.source)
				end
			end
		end
	end

	spare = roster
	roster = current
	memberKeys = IndexKeys(current)
end

--- How many system lines the client would not let us read. Nothing acts on this;
--- it exists so an unexplained gap in the ledger can be attributed rather than
--- guessed at, which is the whole reason the early return counts instead of
--- simply returning.
function Observer.UnreadableSystemMessages()
	return unreadableSystem
end

function Observer.UnreadableWhispers()
	return unreadableWhispers
end

Observer.OnRosterUpdate = OnRosterUpdate

-- ---------------------------------------------------------------------------
-- Restoring waiting replies (2.4.12)
-- ---------------------------------------------------------------------------
-- The queue was not saved before 2026-12-02, on purpose: a cold /who hit from
-- yesterday is stale. A reply is not. Somebody who whispered back and has not been answered is
-- still waiting whether or not the UI was reloaded, and the player was being
-- told to /reload to clear WIM's slowdown (Forever/Guides/AddonDevelopment.md
-- §1k), so every reload deleted every open [QUESTION] and [ACCEPTED] row (§1m).
--
-- So reply leads come back, from the ledger, each as the row it was, and
-- only inside `pipeline.restoreReplyHours`. The rest of the queue has its own
-- save since 2026-12-02 (Pipeline/Queue.lua, Queue.Restore, run just before this),
-- which never carries a reply row.

local restoredThisSession = false

--- The saved queue put back (2026-12-02, Pipeline/Queue.lua), guarded: a fault
--- in it must not cost the session its waiting replies.
function Observer.RestoreQueue()
	local ok, restored = pcall(GK.Queue.Restore)
	if not ok then
		GK.Debug("saved queue: %s", tostring(restored))
	elseif restored > 0 and GK.Controller then
		GK.Controller.Notify()
	end
end

--- Whether a ledger entry belongs to somebody on the roster read this session.
local function OnRoster(key, entry)
	if Observer.IsGuildMember(key) then return true end
	local nameKey = GK.Ledger.PlayerKey(nil, entry.name, entry.realm)
	if nameKey and nameKey ~= key and Observer.IsGuildMember(nameKey) then return true end
	local bareKey = GK.Ledger.PlayerKey(nil, entry.name, nil)
	return bareKey ~= nil and bareKey ~= key and bareKey ~= nameKey
		and Observer.IsGuildMember(bareKey) == true
end

--- The queue rebuilt from ChatRecorder (2.6.1), beside the saved replies.
---
--- A reply that never reached its ledger entry (the reload came first, or it
--- arrived after he dealt with an earlier one) is still in ChatRecorder. Anyone
--- whose last whisper with him is theirs, inside the window, comes back like a
--- saved reply, when GuildKeeper contacted them, nothing has since resolved
--- them, and he has not closed their reply since that message. A reply closed
--- before 2.6.1 has no close time; it was dealt with, and stays closed.
---
--- @return number recovered
function Observer.RecoverFromRecorder(bucket, open, now, window)
	local api = GK.ChatRecorder()
	if not api or type(api.Unanswered) ~= "function" then return 0 end
	local listed = {}
	for i = 1, #open do listed[open[i].key] = true end
	-- ChatRecorder gives names as the chat event did, with or without the
	-- realm; each is matched to its ledger entry by the entry's own name.
	local keyByName = {}
	for key, entry in pairs(bucket.entries) do
		if type(entry) == "table" and type(entry.name) == "string" then keyByName[entry.name:lower()] = key end
	end
	local recovered = 0
	for _, last in ipairs(api.Unanswered(now - window) or {}) do
		local at, who = tonumber(last.t), type(last.who) == "string" and last.who or ""
		local short = GK.SplitFullName(who) or who
		local key = keyByName[short:lower()]
		local entry = key and bucket.entries[key]
		local closedAfter = type(entry) == "table" and entry.replyState == "closed"
			and (entry.replyClosedAt == nil or entry.replyClosedAt >= at)
		if at and type(entry) == "table" and not listed[key] and entry.replyState ~= "open" and not closedAfter
			and not GK.Ledger.Settled(entry)
			and not OnRoster(key, entry) then
			local words = type(last.text) == "string" and last.text or ""
			if words ~= "" and not Observer.IsAutomatic(words) and not Observer.IsSmallTalk(words)
				and not Observer.IsRefusal(words, AnsweredBefore(entry, at)) then
				local kind = Observer.IsAcceptance(words) and "accepted" or "question"
				GK.Ledger.OpenReply(key, kind, words, at)
				open[#open + 1] = { key = key, entry = entry, at = at }
				listed[key] = true
				recovered = recovered + 1
			end
		end
	end
	return recovered
end

--- Puts the open reply leads back in the queue, once per session.
---
--- Closes, rather than restores, a lead that is resolved after all (joined,
--- on the roster, invited, refused, declined, already guilded) or older than
--- the window -- which is also what drops their words. With the setting off,
--- nothing is restored and in-window leads are left as they are, so switching
--- it back on before they expire still brings them back.
---
--- Oldest first, the order the queue had them in: it is first in, first out
--- within a kind (Pipeline/Queue.lua), and the restored list should read the
--- way it did before the reload.
---
--- @return number restored
function Observer.RestoreReplies(now)
	if restoredThisSession then return 0 end

	-- No guild name yet (it can come after the first roster): asked again at
	-- the next roster rather than given up for the session (2026-12-02).
	local guildKey = GK.Ledger.GuildKey()
	local bucket = guildKey and GK.Ledger.Bucket(guildKey)
	if not bucket then return 0 end
	restoredThisSession = true

	now = now or time()
	local enabled = GK.Config.Get("pipeline.restoreReplies")
	local window = (GK.Config.Get("pipeline.restoreReplyHours") or 48) * 3600

	local open = {}
	for key, entry in pairs(bucket.entries) do
		-- A waiting question is read again under today's rules (2.5.13), so a
		-- "sure , thankyou" saved as [QUESTION] by 2.5.12 comes back a yes, a
		-- "nahhhh dude i dont like the name" a no, and an "auto message" not at all.
		if type(entry) == "table" and entry.replyState == "open" and entry.replyKind == "question"
			and type(entry.replyText) == "string" and not entry.refused then
			local words = entry.replyText
			if Observer.IsAutomatic(words) or Observer.IsSmallTalk(words) then
				GK.Ledger.CloseReply(key)
			elseif Observer.IsRefusal(words, AnsweredBefore(entry, entry.lastReplyAt or 0)) then
				RecordNo(key, entry, "refused", now)
				GK.Ledger.CloseReply(key)
			elseif Observer.IsAcceptance(words) then
				entry.replyKind = "accepted"
			end
		end
		if type(entry) == "table" and entry.replyState == "open" then
			local at = entry.lastReplyAt or entry.repliedAt
			if GK.Ledger.Settled(entry)
				or OnRoster(key, entry)
				or type(at) ~= "number" or now - at > window then
				GK.Ledger.CloseReply(key)
			elseif enabled or (entry.replyKind == "accepted" and GK.InvitesOffered()
				and GK.Config.Get("pipeline.yesInviteNext") == false) then
				-- A yes waiting to be invited later is kept for the reload even
				-- with "Keep waiting replies" off (2.5.10): holding it was the
				-- point, and the window still applies.
				open[#open + 1] = { key = key, entry = entry, at = at }
			end
		end
	end

	if enabled then Observer.RecoverFromRecorder(bucket, open, now, window) end

	table.sort(open, function(a, b)
		if a.at ~= b.at then return a.at < b.at end
		return tostring(a.key) < tostring(b.key)
	end)

	local restored = 0
	Observer.restoring = true   -- Controller.Lead says nothing per restored yes
	for i = 1, #open do
		local key, entry = open[i].key, open[i].entry
		local text = entry.replyText or L["REPLY_TEXT_NOT_SAVED"]
		if entry.replyKind == "accepted" then
			if Observer.onReply then
				Observer.onReply(entry, key, text)
				restored = restored + 1
				-- Their question after the yes, flagged as waiting again.
				if entry.replyFollowUp and Observer.onQuestion then
					Observer.onQuestion(entry, key, text)
				end
			end
		elseif Observer.onQuestion then
			Observer.onQuestion(entry, key, text)
			restored = restored + 1
		end
	end

	Observer.restoring = false
	if restored == 1 then
		GK.Print(L["REPLIES_RESTORED_ONE"])
	elseif restored > 1 then
		GK.Print(L["REPLIES_RESTORED"], restored)
	end
	return restored
end

-- ---------------------------------------------------------------------------
-- Presence
-- ---------------------------------------------------------------------------

--- Marks a contacted player as having still been online afterwards, which
--- REQUIREMENTS §9's presence-aware re-contact rule reads as "saw it and did not answer".
function Observer.NoteStillOnline(key)
	local entry = GK.Ledger.Get(key)
	if entry and not entry.replied then
		GK.Ledger.RecordOutcome(key, "seenOnline")
	end
end

-- ---------------------------------------------------------------------------
-- Lifecycle
-- ---------------------------------------------------------------------------

GK.SOUND_REPLY = 3175  -- SOUNDKIT.TELL_MESSAGE

--- Records what the server said when an invite failed.
---
--- The instrument G-7 needs. It asks how many consecutive invites land before
--- they stop, and no amount of outcome data can answer that: a person ignoring
--- a popup is indistinguishable from one who never saw it (§1at). A refusal
--- from the server is different -- it is the server speaking.
---
--- Records by GLOBAL STRING NAME, not by the text. The text is localized, and a
--- record keyed on it becomes unreadable to the same client after a language
--- change (§1r). It also does not decide in advance which errors matter: a list
--- of interesting ERR_ names is the kind of table that is wrong a patch later,
--- so this records whatever arrives within a few seconds of an invite and lets
--- the counts say which ones are real.
---
--- NOT EVERYTHING IN THE WINDOW (2026-12-05). The three seconds after an invite also catch whatever else the player
--- was doing: inviting from the queue mid-fight filed ERR_BADATTACKFACING, ERR_ATTACK_STUNNED and
--- ERR_SPELL_FAILED_TOTEMS as invite errors in the guild lead's own file. So a recognised error is counted only when
--- its name is one an invite can produce (a guild, invite, player-lookup, faction, ignore or throttle refusal); one
--- with no matching global string is still counted, since that is the case no list could foresee.
local INVITE_ERROR_WORDS = { "GUILD", "INVITE", "NOT_FOUND", "THROTTLE", "FACTION", "IGNORING", "ALREADY_IN" }

--- Whether an error's global-string name (or "UNRECOGNISED") can come from a guild invite. Diag reads it too, so a
--- count saved before this rule is not shown as an invite error.
function Observer.IsInviteError(name)
	if type(name) ~= "string" then return false end
	if name == "UNRECOGNISED" then return true end
	for _, word in ipairs(INVITE_ERROR_WORDS) do
		if name:find(word, 1, true) then return true end
	end
	return false
end

local function OnUIError(_, message)
	if not GK.Actions.InvitedRecently() then return end

	local db = GK.db
	if not db or not db.tracking then return end

	local name = GK.ErrorStringName(message) or "UNRECOGNISED"
	if not Observer.IsInviteError(name) then return end
	db.tracking.inviteErrors = db.tracking.inviteErrors or {}
	db.tracking.inviteErrors[name] = (db.tracking.inviteErrors[name] or 0) + 1
	GK.Debug("invite error: %s", name)
end

function Observer:OnEnable()
	declinePattern = GK.GlobalStringPattern("ERR_GUILD_DECLINE_S")
	declineAllPattern = GK.GlobalStringPattern("ERR_GUILD_DECLINE_AUTO_S")
	joinedPattern = GK.GlobalStringPattern("ERR_GUILD_JOIN_S")
	invitedPattern = GK.GlobalStringPattern("ERR_GUILD_INVITE_S")
	alreadyInvitedPattern = GK.GlobalStringPattern("ERR_ALREADY_INVITED_TO_GUILD_S")

	-- "%s is already in a guild." Absent globals degrade to not learning,
	-- never to an error: the addon keeps working and simply keeps spending the
	-- occasional wasted invite it spends today.
	alreadyGuildedPattern = GK.GlobalStringPattern("ERR_ALREADY_IN_GUILD_S")
	notFoundPatterns = {}
	for _, global in ipairs({ "ERR_GUILD_PLAYER_NOT_FOUND_S", "ERR_CHAT_PLAYER_NOT_FOUND_S" }) do
		local pattern = GK.GlobalStringPattern(global)
		if pattern then notFoundPatterns[#notFoundPatterns + 1] = pattern end
	end
	if not alreadyGuildedPattern then
		GK.Debug("ERR_ALREADY_IN_GUILD_S unavailable; stale-guild learning is off")
	end
	if not declinePattern then
		-- Named rather than silently degraded: without this the decline
		-- count reports zero forever, which reads as "nobody declines"
		-- rather than "this is not being measured".
		GK.Debug("ERR_GUILD_DECLINE_S unavailable; decline tracking is off")
	end

	-- Plain listeners. No ChatFrame_AddMessageEventFilter anywhere in this
	-- file, by requirement: §8.1 is a hard constraint, not a preference.
	GK.On("UI_ERROR_MESSAGE", OnUIError)
	GK.On("CHAT_MSG_WHISPER", OnWhisper)
	GK.On("CHAT_MSG_SYSTEM", OnSystemMessage)
	GK.On("GUILD_ROSTER_UPDATE", OnRosterUpdate)

	Observer.InstallInviteHook()
end

--- His /ginvite, seen as he sends it (2.7.0): a post-hook, after the game's
--- own call, reading only the name. Absent (no C_GuildInfo.Invite) degrades
--- to the system lines alone. Once per session.
local inviteHooked = false
function Observer.InstallInviteHook()
	if inviteHooked then return false end
	local guildInfo = rawget(_G, "C_GuildInfo")
	if type(guildInfo) ~= "table" or type(guildInfo.Invite) ~= "function" then return false end
	inviteHooked = true
	GK.API.hooksecurefunc(guildInfo, "Invite", function(target) Observer.OnInviteCommand(target) end)
	return true
end
