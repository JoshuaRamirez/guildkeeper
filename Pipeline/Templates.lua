select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Pipeline/Templates.lua" -- stamp
-- Templates.lua
-- Layer: pipeline. The pool of whisper texts, and how one is chosen.
--
-- ONE SHARED POOL, with optional per-guild tagging (REQUIREMENTS §9.1). Not
-- per-guild copies: the guild name is an interpolated token, so a good pitch
-- is a good pitch anywhere, and copies would diverge the moment one was
-- improved. A template may carry guild tags when its content only makes sense
-- for one guild; an untagged template is universal.
--
-- Templates ship in enUS ONLY, even though the interface ships in five
-- languages (§13.1). A wrong interface string is seen by one user and is
-- trivially fixed. A wrong whisper template is sent to strangers, publicly,
-- representing the user's guild, in a language neither its author nor the
-- user can verify. Those are not the same risk and are not treated the same.

local _, GK = ...
local L = GK.L

-- "messages" (2026-11-30): the greeting pools are welcoming's and the pitches recruiting's; either brings this.
local Templates = GK.NewModule("Templates", "messages")

local db

-- ---------------------------------------------------------------------------
-- Text rules (moved to Core/Text.lua in 2.10.0; every name stays here as an alias)
-- ---------------------------------------------------------------------------
local Text = GK.Text
Templates.TOKENS = Text.TOKENS
Templates.WORST_BYTES = Text.WORST_BYTES
Templates.Ordinal = Text.Ordinal
Templates.NameList = Text.NameList
Templates.Resolve = Text.Resolve
Templates.WhisperBytes = Text.WhisperBytes
Templates.FitsWhisper = Text.FitsWhisper
Templates.SplitToFit = Text.SplitToFit
Templates.RefuseTooLong = Text.RefuseTooLong
Templates.Lines = Text.Lines


-- ---------------------------------------------------------------------------
-- The pool
-- ---------------------------------------------------------------------------

--- The four pools, and the reasoning is vetted rather than felt.
---
--- Guides/AddonDevelopment.md §1ba carries the derivation and the citations.
--- The short version, because whoever edits these next needs the criteria and
--- not just the output:
---
--- **Bauer et al. (2007)**, a meta-analysis over 70 samples and 12,279
--- newcomers, finds newcomer adjustment mediated by exactly three things --
--- ROLE CLARITY, SELF-EFFICACY and SOCIAL ACCEPTANCE -- which in turn predict
--- intention to remain and actual turnover. Those are the three levers a
--- greeting has, so every greeting below pulls at least one.
---
--- **Morgan & Halfaker (2018)** ran a controlled experiment on Wikipedia: new
--- editors sent a personalised welcome signed by a real named editor were
--- retained at a higher rate, and most never used the space they were invited
--- to -- so the effect is substantially the INVITATION ITSELF. A greeting works
--- on someone who never replies, which is the case this addon is mostly in.
---
--- **Beenen et al. (2004)** found contribution rises with SPECIFIC goals and
--- with reminders of one's UNIQUENESS, against the diffusion that social
--- loafing predicts. So "say hi in guild chat" beats "get involved", and naming
--- every person in a group beats "and 3 others".
---
--- **[G] None of this is measured HERE.** The addon tracks conversion for
--- recruitment templates and deliberately tracks nothing for greetings -- they
--- go to people who already joined, so there is no outcome to attribute. The
--- findings are real; the application of them is reasoned. A user who rewrites
--- all forty lines is not doing anything wrong.
---
--- TOKENS THAT CAN BE EMPTY ARE AVOIDED. Resolve substitutes "" for a token it
--- cannot fill and then collapses whitespace, which repairs "a level  hunter"
--- but not "our newest !". {class}, {level}, {race} and {zone} are absent for
--- some joins, so none appears where punctuation depends on it. {count} is used
--- only in the group pool, where it is always at least two.

--- Recruitment whispers. A COLD APPROACH, which is a different problem from a
--- greeting: the reader owes nothing and the default is to ignore it.
---
--- A name, a reason, and an ask small enough to answer with one word. Several
--- make refusal explicitly free -- a request that costs nothing to decline is
--- cheaper to consider, and the alternative reads as pressure from someone with
--- no standing to apply it. None of these are marketing copy: a whisper that
--- reads as a person typing beats one that reads as an advertisement, and every
--- one is expected to be replaced by the user's own words.
local SEED = {
	-- THE FIRST FOUR ARE IN THE POSITIONS THAT SHIPPED THROUGH v9. The v9 -> v10
	-- migration keeps its own copy of their old wording, and v13 -> v14
	-- (Core/Schema.lua) rewrites a stored pitch in place, keeping its id, only
	-- when its text is still exactly what shipped. So rewording ANY seed here is
	-- a schema change, not a wording change: it needs a migration of its own, or
	-- nobody who already has the old words ever sees the new ones.
	--
	-- Rewritten 2026-10-29, at the guild lead's request: "something seems cheesy
	-- and lame about a lot of them". Scrubbed again 2026-11-11 (v17) for a
	-- brand-new Forever guild: warm and completely fact-free, with zero claims
	-- about raids, schedules, rules, guild labels, roster veterans, or Retail
	-- mechanics, keeping only "alts are welcome" and "guild Discord".
	"Hey {name}, I'm recruiting for {guild} and we'd love to have you. Want an invite?",
	"Hi {name}! Saw you're unguilded. {guild} has room and we'd be glad to have you. Want to join us?",
	"{name}, saw you don't have a guild yet. You'd be very welcome in {guild}. Can I send an invite?",
	"Hey {name}. If you're looking for a guild, {guild} has a spot open for you. Want to come along?",

	"Hi {name}, we're inviting new folks to {guild} and would be glad to have you. Would you like an invite?",
	"Hey {name}, looking for a guild? {guild} is happy to have new people. No worries if not.",
	"{name}, quick question. Would you like an invite to {guild}? No rush if you're busy.",
	"Hi {name}. Not sure if you're looking, but {guild} has space and your alts are welcome too.",
	"Hey {name}, {guild} is open if you'd like a home and some company while you play. Want to join?",
	-- v37 (2.12.0): was "Always room for a friendly face." The guild lead,
	-- 2026-11-25, of a reply "you havent seen my face how do you know it's
	-- friendly": "i get this too much". No line claims what it cannot know
	-- about the person it is sent to.
	"Hi {name}, figured I'd ask. Want an invite to {guild}? We'd be glad to have you.",
}

--- The whisper greeting. Addressed TO the new member.
---
--- Balanced across the three levers, so the mix is visible rather than
--- accidental:
---   role clarity      -- what happens next, or what they could do
---   self-efficacy     -- the first action is small and explicitly safe
---   social acceptance -- named, and welcomed personally
---
--- Never self-introduces by name or as "the one behind the invite" (v19): in
--- WoW the sender's name is already on the whisper header, and every greeted
--- recruit has just been whispered and invited in the same thread, so "whisper
--- me" / "ask me" already names a single person without re-introducing yourself
--- like a stranger mid-conversation.
--- NO QUESTIONS (v20, 2026-11-12, at the guild lead's request): "i dont want
--- any questions in my welcome whispers or messages". Not in this pool, not in
--- the guild-chat pool, not in the group pool -- no "What are you playing?",
--- no "Who's around to say hello?". Tests/run.lua's Judge refuses a "?" in any
--- welcome. Invitations to ask ("whisper me any time") are not questions and
--- stay.
local WELCOME_SEED = {
	"Welcome to {guild}, {name}! Whisper me any time something doesn't make sense.",
	"Glad you're here, {name}. Say hi in guild chat whenever you like, people are friendly.",
	"Welcome, {name}! Play however you like here, we're really glad you joined.",
	"Hey {name}, welcome to {guild}. Whenever you'd like a group for something, ask in guild chat and see who's around.",
	"{name}, good to have you. Ask me anything, even the obvious stuff. Everyone here was new once.",
	"Welcome, {name}. If guild chat is quiet, whisper me instead. I'm happy to help.",
	"Welcome to {guild}, {name}. Say hello in chat when you get a sec, people will be glad to meet you.",
	"Hey {name}, you're in! Settle in at your own pace, and guild chat is there whenever you want company.",
	"Welcome {name}. Thanks for taking the invite, really glad you did.",
	"Glad to have you, {name}! If something's confusing, whisper me any time.",
	"{name}, welcome! Ask anything in guild chat and if I'm on, I'll jump in.",
	"Hi {name}, welcome to the guild! If you can't find something, ask me and I'll point you to it.",
	"Welcome in, {name}. You can reply to this whisper with any question at all.",
	"{name}, welcome in! If anything here is confusing, I'm happy to help.",
	"Hey {name}, welcome! No question is too small, I'm always happy to answer.",
	"Welcome, {name}! If you're ever not sure who to ask about something, ask me.",
	"{name}, you're in {guild} now, welcome! Send questions my way any time.",
	"Hi {name}, glad you're here! Say the word any time if you'd like a hand.",
	"Welcome {name}! A hello in guild chat is a nice way to start, people will say it back.",
	"{name}, welcome! Say hi in guild chat sometime so people know you've arrived.",
	"Hey {name}, welcome. Guild chat is where everyone hangs out, come say hello when you get a second.",
	"Welcome to {guild}, {name}! Drop a hello in chat and you'll start getting to know people.",
	"{name}, good to have you. Say hello in chat and someone will say it back.",
	"Hi {name}, welcome! A hello in guild chat is a good first step, everything else can come later.",
	"Welcome {name}. Guild chat is where it starts to feel like home, even a quick hi helps.",
	"{name}, welcome! We'd love to hear a hello in guild chat whenever you're around.",
	"Hey {name}, welcome! Come say hello in chat, we'd like to get to know you.",
	"Welcome, {name}. Say hi when you're next on, people here are friendly.",
	"{name}, welcome! Make yourself comfortable and play however you enjoy most.",
	"Welcome {name}! Play whenever it suits you, the guild will be here.",
	"Hi {name}, welcome. Make yourself right at home and enjoy the game.",
	"{name}, welcome aboard! Take your time settling in, we're happy to have you here.",
	"Welcome to {guild}, {name}. Join in whenever you like, or just enjoy having company around.",
	"Hey {name}, welcome! Play whatever you enjoy, we're glad to have you with us.",
	"{name}, welcome. Play the way you like, we're just glad you're here.",
	"Welcome {name}! Come and go as you like, you're always welcome.",
	"Hi {name}, welcome. Take things at your own pace, glad to have you with us.",
	"{name}, welcome in. Busy week or quiet week, it's good to have you around.",
	"Welcome {name}! Any time you'd like a group, ask in chat and see who's on.",
	"Hey {name}, welcome. Next time you need one more for a dungeon, try guild chat first.",
	"{name}, welcome. Whenever you'd like company for something, guild chat is a good place to ask.",
	"Hi {name}. Anything you'd rather not run alone, put it in guild chat and see who's around.",
	"Welcome, {name}. Half the fun of a guild is not running everything solo, so ask whenever you'd like company.",
	"{name}, good to have you. Quests, dungeons, whatever, ask in chat and someone might come along.",
	"Welcome to {guild}, {name}! If you're ever one short for something, we'd be glad to help.",
	"Hey {name}, welcome. Whenever you want company for a quest or a run, just ask in chat.",
	"{name}, welcome! Ask for a group any time, you might be surprised who joins.",
	"Hi {name}, glad you joined! Ask in chat whenever you'd like people for something.",
	"Welcome {name}! Good to have you.",
	"{name}, welcome. Glad you're here.",
	"Hey {name}, welcome in! Glad you're with us.",
	"Welcome to {guild}, {name}! Glad to have you.",
	"{name}, you're in. Welcome, it's great to have you.",
	"Glad you said yes, {name}. Welcome to {guild}.",
	"Welcome {name}, nice to have you.",
	"Hi {name}, welcome! Really glad you joined.",
	"{name}, welcome. Make yourself at home.",
	"Welcome in, {name}. Glad it worked out.",
	"Hey {name}, welcome to {guild}. Settle in and make yourself comfortable.",
	"Hi {name}, welcome to the guild.",
	"Welcome {name}! Say hi in chat when you're on, people like meeting new folks.",
	"Hey {name}, welcome! Say hello in guild chat whenever you feel like jumping in.",
	"{name}, welcome to {guild}. Really glad you joined us, make yourself at home.",
	"Hi {name}, welcome! Hope you enjoy it here.",
	"Welcome {name}! Glad you're with us, whisper me any time you need a hand.",
	"{name}, welcome! Say hi in chat whenever you like.",
	"Hey {name}, welcome in! If chat's quiet, people are probably just busy playing, so say hi anyway.",
	"Welcome to {guild}, {name}. Glad you took the invite, hope you have a great time here.",
	"{name}, welcome! There's a guild Discord too, I'm happy to send you the link.",
	"Hi {name}, welcome. Guild chat is always open, jump in whenever you like.",
	"{name}, welcome to {guild}. Jump into chat whenever you'd like some company.",
	"Welcome {name}. Wherever your adventures take you today, glad to have you with us.",
	"Hey {name}, welcome in. Take your time getting settled, glad you're here.",
	"Hi {name}, welcome! Really happy to have you with us, enjoy your time here.",
	-- v37 (2.12.0): was "a new friendly face", the same unknowable claim.
	"{name}, welcome. Glad to have you with us today.",
	"Welcome to {guild}, {name}. Play whatever class or spec you enjoy, all are welcome.",
	"{name}, welcome! Hope you find some good people to play with here.",
	"Hey {name}, welcome! Having good company makes the world better, glad you're here.",
	"Welcome {name}! Glad you joined us today, say hello whenever you get a moment.",
	"Hi {name}, welcome! Whenever people are grouping up, you're welcome to join in.",
	"{name}, welcome. Chat as much or as little as you like, it's all good.",
	"Welcome {name}. Quiet or chatty, you're welcome either way.",
	"Hey {name}, welcome! Jump into chat whenever you feel like it.",
	"Hi {name}, welcome. Whether you feel like chatting or just playing quietly, glad you're here.",
	"{name}, welcome in. Jump into conversation whenever you feel like it, glad to have you.",
	"Welcome to {guild}, {name}. Join a group now and then or do your own thing, whatever suits you.",
	"Hey {name}, welcome. Quiet days are totally fine, say hi whenever you're up for it.",
	"{name}, welcome! Hope you're enjoying whatever you're playing at the moment.",
	"Hi {name}, welcome in. Hope whatever you're working on right now is going well.",
	"Welcome {name}! Solo or with friends, you'll fit right in here.",
	"Hey {name}, welcome to {guild}! Main or new character, glad to have you.",
	"{name}, glad you're here. New to the game or back after a break, you're welcome either way.",
	"Welcome, {name}. Hope you get to do something fun this week.",
	"Hi {name}, welcome! Hope you get plenty of time for the parts of the game you enjoy most.",
	"{name}, welcome in. Whisper me whenever you'd like a hand with something.",
	"Welcome {name}, glad you're here. Whenever you get to play, it's good to have you around.",
	"Hey {name}, welcome. Leveling, gearing or just poking around, enjoy it.",
	"{name}, welcome to {guild}. If you need anything right now, just whisper me.",
	"Hi {name}, glad you joined. Whichever character you play most, it's good to have you.",
	"{name}, welcome! Your alts are welcome too, just whisper me for invites.",
}

--- The guild-chat greeting. Addressed to the ROOM, about the new member.
---
--- SHORT, and the way a guildmate types it (2.5.2). The guild lead approved
--- short lines, "But I like using sentences correctly. so ~80% of them can have
--- proper capitalization and periods or w/e": these ten are his list, word for
--- word, two of them lowercase on purpose. The hundred longer lines that shipped
--- before are retired, not deleted (Core/Schema.lua RETIRED_V26,
--- docs/retired-guild-welcomes.md), and one tick on the Welcome messages page
--- brings any of them back.
---
--- Posted 5 to 20 seconds after the join, and not at all if a guildmate has
--- greeted them first (Pipeline/Welcome.lua): a short line is what a person
--- types, and a person does not type it the instant someone joins.
local WELCOME_GUILD_SEED = {
	"Welcome, {name}!",
	"Welcome!",
	"Hey {name}, welcome.",
	"Welcome aboard, {name}.",
	"o/ {name}",
	"Welcome in!",
	"Welcome, {name} :)",
	"Heya {name}, welcome to the guild.",
	"welcome welcome",
	"Hi {name}! Welcome.",
}

--- The group greeting, for several joins inside one wait: one line for all of
--- them, as a guildmate would say it (2.5.2, the guild lead's list). The
--- earlier lines named everyone ({names}); they are retired with the rest and
--- can be ticked back on.
local WELCOME_GROUP_SEED = {
	"Welcome, all!",
	"Welcome, everyone :)",
	"hey all, welcome",
}

-- Two pools, because the two audiences are different people.
--
-- A whisper is addressed to the new member: "shout if you need anything". A
-- guild-chat line is addressed to everyone else: "welcome X, they're joining
-- for the raids". Sending the same words to both makes one of them read
-- oddly, and sending to both is exactly when that shows.
--
-- GROUP is guild chat again, for the case where several people join close
-- together. Announcing each of them on their own line is four lines of near
-- identical text; one line naming all of them is what a person would write.
-- It is a separate pool rather than a variant of the guild line because the
-- wording differs in more than the name -- "welcome X" against "welcome X, Y
-- and Z" is a different sentence, not a substitution.
local WELCOME_POOLS = {
	WHISPER = "welcomeTemplates",
	GUILD   = "welcomeGuildTemplates",
	GROUP   = "welcomeGroupTemplates",
}

Templates.WELCOME_POOLS = WELCOME_POOLS

--- The shipped seeds, by pool, for the tests that judge the words themselves
--- (length after expansion, tokens, punctuation) and for the migration test
--- that checks Core/Schema.lua rewrites to exactly these. Read-only by intent.
Templates.SEEDS = {
	PITCH   = SEED,
	WHISPER = WELCOME_SEED,
	GUILD   = WELCOME_GUILD_SEED,
	GROUP   = WELCOME_GROUP_SEED,
}

--- The welcome pool for a channel. Defaults to the whisper pool, so an
--- unrecognised channel greets someone rather than staying silent.
function Templates.Welcome(channel)
	local field = WELCOME_POOLS[channel or "WHISPER"] or WELCOME_POOLS.WHISPER
	db[field] = db[field] or {}
	return db[field]
end

--- Picks a welcome message for one channel.
---
--- Rotates sequentially so a run of joins does not greet everyone
--- identically, and each pool keeps its OWN cursor -- a shared one would
--- advance twice per join in "both" mode and skip every other line in each.
---
--- GUILD CHAT IS RANDOM, NEVER THE SAME LINE TWICE IN A ROW (2.5.2). Ten short
--- lines in a fixed order make "o/ {name}" every fifth join, which reads as a
--- bot. The last line said in guild chat is remembered across both guild pools,
--- since both are said in the same room; a one-line pool can only repeat.
function Templates.ChooseWelcome(channel)
	channel = channel or "WHISPER"
	local pool = Templates.Welcome(channel)
	if #pool == 0 then return nil end

	if channel == "GUILD" or channel == "GROUP" then
		local last = db.welcomeLastGuild
		local choices = {}
		for i = 1, #pool do
			if pool[i] ~= last then choices[#choices + 1] = pool[i] end
		end
		if #choices == 0 then choices = pool end
		local text = choices[math.random(#choices)]
		db.welcomeLastGuild = text
		return text
	end

	db.welcomeCursors = db.welcomeCursors or {}
	local cursor = (db.welcomeCursors[channel] or 0) % #pool + 1
	db.welcomeCursors[channel] = cursor
	return pool[cursor]
end

--- The retired lines of one channel's pool: kept, never sent (2.5.2).
function Templates.Retired(channel)
	db.welcomeRetired = type(db.welcomeRetired) == "table" and db.welcomeRetired or {}
	local key = WELCOME_POOLS[channel] and channel or "WHISPER"
	db.welcomeRetired[key] = db.welcomeRetired[key] or {}
	return db.welcomeRetired[key]
end

--- Turns a retired line back on: out of the retired list, onto the end of the
--- pool, where the next choice can pick it.
function Templates.RestoreWelcome(channel, index)
	local retired = Templates.Retired(channel)
	local text = retired[index]
	if not text then return false end
	table.remove(retired, index)
	local pool = Templates.Welcome(channel)
	pool[#pool + 1] = text
	return true
end

--- Switches a line off without losing it: out of the pool, onto the end of the
--- retired list. The untick on the Welcome messages page.
function Templates.RetireWelcome(channel, index)
	local pool = Templates.Welcome(channel)
	local text = pool[index]
	if not text then return false end
	table.remove(pool, index)
	local retired = Templates.Retired(channel)
	retired[#retired + 1] = text
	if db.welcomeCursors then db.welcomeCursors[channel] = 0 end
	return true
end

--- Adds a greeting to one channel's pool.
function Templates.AddWelcome(channel, text)
	if type(text) ~= "string" or text:match("^%s*$") then
		return false, L["TPL_EMPTY"]
	end
	local pool = Templates.Welcome(channel)
	pool[#pool + 1] = text
	return true
end

--- Rewrites a greeting in place.
function Templates.SetWelcome(channel, index, text)
	if type(text) ~= "string" or text:match("^%s*$") then
		return false, L["TPL_EMPTY"]
	end
	local pool = Templates.Welcome(channel)
	if not pool[index] then return false, L["TPL_MISSING"] end
	local tooLong = Templates.RefuseTooLong(text, pool[index])
	if tooLong then return false, tooLong end
	pool[index] = text
	return true
end

--- Removes a greeting.
---
--- Removing the last one is allowed, unlike disabling the last recruitment
--- template: an empty greeting pool means "do not greet on this channel",
--- which is a coherent thing to want. An empty PITCH pool would mean every
--- press silently invites without whispering, which is not.
function Templates.RemoveWelcome(channel, index)
	local pool = Templates.Welcome(channel)
	if not pool[index] then return false end
	table.remove(pool, index)

	-- The cursor may now point past the end. Left alone it would skip a
	-- greeting on the next join.
	if db.welcomeCursors then db.welcomeCursors[channel] = 0 end
	return true
end

--- Every channel a welcome should be sent on, given the setting.
function Templates.WelcomeChannels()
	local channels = {}
	-- Whisper first, so the person being greeted hears it before the guild does.
	if GK.Config.Get("pipeline.welcomeWhisper") then channels[#channels + 1] = "WHISPER" end
	if GK.Config.Get("pipeline.welcomeGuild") then channels[#channels + 1] = "GUILD" end
	return channels
end

-- The template the next press will use, decided once and held.
--
-- Not persisted: a decision made before a logout is meaningless after one, and
-- the pool may have changed. Module-local so it dies with the session.
--
-- Declared HERE and not beside Templates.Choose, which is its main reader,
-- because ClearPending below writes it and Lua resolves a name against the
-- locals visible at that point in the file. Declared after ClearPending, the
-- clear assigned a GLOBAL and the function did nothing at all -- the second
-- instance of that mistake in this addon, and the one a snapshot of _G could
-- not see, since assigning nil stores no key. See Guides/AddonDevelopment.md
-- §1u.
local pending

--- Discards the held decision, so the next peek chooses again.
---
--- Every mutation of the pool must call this. The preview and the press are
--- required to agree (§7.2), and they agree by DECIDING ONCE and holding it --
--- so a pool that changes underneath a held decision has to invalidate it, or
--- the window shows wording that is no longer going to be sent.
---
--- It existed already and nothing called it: each mutator assigned `pending =
--- nil` itself. Seven copies of an invariant is six chances to add an eighth
--- mutator and forget.
function Templates.ClearPending()
	pending = nil
end

local function NextId()
	local highest = 0
	for i = 1, #db.templates do
		local id = tonumber(db.templates[i].id) or 0
		if id > highest then highest = id end
	end
	-- a deleted pitch keeps its counts (Tracking/Stats.lua), so its id is never given to another
	for id in pairs(type(db.stats) == "table" and type(db.stats.templates) == "table" and db.stats.templates or {}) do
		highest = math.max(highest, tonumber(id) or 0)
	end
	return highest + 1
end

--- Adds a template. `guilds` is an optional array of guild keys; empty or
--- absent means universal.
function Templates.Add(text, guilds)
	if type(text) ~= "string" or text:match("^%s*$") then
		return nil, L["TPL_EMPTY"]
	end

	local template = {
		id = NextId(),
		text = text,
		guilds = guilds or {},
		enabled = true,
	}
	db.templates[#db.templates + 1] = template
	Templates.ClearPending()
	return template
end

function Templates.Remove(id)
	for i = 1, #db.templates do
		if db.templates[i].id == id then
			table.remove(db.templates, i)
			Templates.ClearPending()
			return true
		end
	end
	return false
end

--- Rewrites a template's text in place, keeping its id.
---
--- In place, deliberately: the id is what every recorded send, reply and join
--- is filed under. Delete-and-re-add would silently orphan the history of the
--- pitch being edited, which is the history the player is editing it because
--- of.
---
--- A fixed typo is the same pitch; a rewrite is a different one. The addon
--- cannot tell those apart, and guessing would either destroy real evidence or
--- credit a new pitch with an old one's results. Keeping the id is the choice
--- that loses nothing, and the stats view already shows sends beside joins so
--- a rewrite is visible as a discontinuity rather than hidden.
function Templates.SetText(id, text)
	if type(text) ~= "string" or text:match("^%s*$") then
		return false, L["TPL_EMPTY"]
	end

	local template = Templates.Get(id)
	if not template then return false, L["TPL_MISSING"] end
	local tooLong = Templates.RefuseTooLong(text, template.text)
	if tooLong then return false, tooLong end

	template.text = text
	Templates.ClearPending()   -- a peek may be showing the old wording
	return true
end

--- Enables or disables a template without deleting it.
---
--- Refuses to disable the last enabled one. Whispering would not fail loudly;
--- Choose would return nil and every press would quietly do nothing but
--- invite, which reads as a broken addon rather than as a setting.
function Templates.SetEnabled(id, on)
	local template = Templates.Get(id)
	if not template then return false, L["TPL_MISSING"] end

	if not on then
		local remaining = 0
		for i = 1, #db.templates do
			local other = db.templates[i]
			if other.id ~= id and other.enabled ~= false then
				remaining = remaining + 1
			end
		end
		if remaining == 0 then return false, L[GK.InviteWording("TPL_LAST_ENABLED")] end
	end

	template.enabled = on and true or false
	Templates.ClearPending()
	return true
end

function Templates.Get(id)
	for i = 1, #db.templates do
		if db.templates[i].id == id then return db.templates[i] end
	end
	return nil
end

function Templates.All()
	return db.templates
end

-- ---------------------------------------------------------------------------
-- Selection
-- ---------------------------------------------------------------------------

--- Templates usable for the current guild: enabled, and either untagged or
--- tagged for this guild.
function Templates.Eligible(guildKey)
	guildKey = guildKey or GK.Ledger.GuildKey()
	local eligible = {}

	for i = 1, #db.templates do
		local template = db.templates[i]
		if template.enabled ~= false then
			local tags = template.guilds
			if not tags or #tags == 0 then
				eligible[#eligible + 1] = template
			elseif guildKey then
				for j = 1, #tags do
					if tags[j] == guildKey then
						eligible[#eligible + 1] = template
						break
					end
				end
			end
		end
	end

	return eligible
end


--- Chooses the template for the next whisper.
---
--- `advance = false` peeks; `advance = true` commits. **Both return the same
--- template**, and that is the entire point rather than an implementation
--- detail: §7.2 has the button announce what it will do, and the preview is
--- how a pitch gets checked before it reaches two hundred strangers.
---
--- An earlier version decided at commit time in random mode, so the peek
--- returned the first template and the press sent a random one. The preview
--- was showing text that was never going to be sent.
---
--- The fix is to decide once. Whichever mode is active picks the next template
--- the first time anybody asks, and holds it until a press consumes it.
---
--- Sequential rotation keeps a persisted cursor, so a template is not
--- over-used simply because the player logged out and back in. The cursor is
--- modular over the *eligible* set, so disabling a template shifts the
--- rotation rather than leaving a gap that silently skips a turn.
function Templates.Choose(guildKey, advance)
	local eligible = Templates.Eligible(guildKey)
	if #eligible == 0 then
		pending = nil
		return nil
	end

	-- Honour an existing decision, but only if it is still eligible. A
	-- template deleted or disabled between the peek and the press must not be
	-- sent, and must not be reported as sent either.
	local chosen
	if pending then
		for i = 1, #eligible do
			if eligible[i].id == pending then
				chosen = eligible[i]
				break
			end
		end
	end

	if not chosen then
		local mode = GK.Config.Get("pipeline.templateRotation")
		if mode == "random" then
			chosen = eligible[math.random(#eligible)]
		else
			chosen = eligible[(db.templateRotationCursor % #eligible) + 1]
		end
		pending = chosen.id
	end

	if advance then
		-- Consumed. The next peek decides afresh.
		pending = nil
		if GK.Config.Get("pipeline.templateRotation") ~= "random" then
			db.templateRotationCursor = (db.templateRotationCursor + 1) % #eligible
		end
	end

	return chosen
end

-- ---------------------------------------------------------------------------
-- Lifecycle
-- ---------------------------------------------------------------------------

function Templates:OnInit(saved)
	db = saved
	db.templates = db.templates or {}
	db.templateRotationCursor = db.templateRotationCursor or 0

	-- Seeded once, tracked by a flag rather than by emptiness. A user who
	-- deletes every template means it, and refilling the pool on their next
	-- login would be the addon overruling them.
	--
	-- SEEDING SKIPS WHAT IS ALREADY THERE, which is what makes a top-up possible.
	-- A migration that widens this pool clears only the FLAG, never the pool, so
	-- the templates already present keep their ids -- and an id is what every
	-- recorded send, reply and join is filed under. Clearing and reseeding would
	-- orphan the history of the pitches being widened, which is the history that
	-- makes the widening worth judging.
	if not db.templatesSeeded then
		local present = {}
		for i = 1, #db.templates do present[db.templates[i].text] = true end
		for i = 1, #SEED do
			if not present[SEED[i]] then Templates.Add(SEED[i]) end
		end
		db.templatesSeeded = true
	end

	--- Seeds one greeting pool, SKIPPING anything already in it.
	---
	--- The skip is what makes seeding idempotent, and therefore what makes a
	--- migration able to widen a pool by clearing its flag. Without it, clearing
	--- the flag on a pool that already holds the current seeds appends a second
	--- copy of every one -- which is exactly what happened when the v10 -> v11
	--- top-up ran against a database that had already taken the v10 widening:
	--- ten guild greetings became twenty.
	---
	--- The pitch pool had this check and the greeting pools did not, which is the
	--- asymmetry that let it through: the migration was tested against the pool
	--- that skipped duplicates and assumed the others behaved the same.
	local function Seed(pool, seeds, flagged)
		if flagged then return true end

		local present = {}
		for i = 1, #pool do present[pool[i]] = true end
		for i = 1, #seeds do
			if not present[seeds[i]] then pool[#pool + 1] = seeds[i] end
		end
		return true
	end

	db.welcomeTemplates = db.welcomeTemplates or {}
	db.welcomeGuildTemplates = db.welcomeGuildTemplates or {}
	db.welcomeGroupTemplates = db.welcomeGroupTemplates or {}

	-- Seeded separately, so someone upgrading gets a new pool filled without
	-- their existing greetings in another being touched or duplicated.
	db.welcomeSeeded = Seed(db.welcomeTemplates, WELCOME_SEED, db.welcomeSeeded)
	db.welcomeGuildSeeded =
		Seed(db.welcomeGuildTemplates, WELCOME_GUILD_SEED, db.welcomeGuildSeeded)
	db.welcomeGroupSeeded =
		Seed(db.welcomeGroupTemplates, WELCOME_GROUP_SEED, db.welcomeGroupSeeded)
end
