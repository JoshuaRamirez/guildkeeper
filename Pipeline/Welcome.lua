select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Pipeline/Welcome.lua" -- stamp
-- Welcome.lua
-- Layer: pipeline. Greeting people who just joined, in batches.
--
-- A roster update is not a hardware event, and the original design queued the
-- greeting for the next press because of it. That was WRONG, and the correction
-- is what this file exists for: the hardware-event requirement on
-- SendChatMessage covers "SAY", "YELL" and "CHANNEL" only, and only outdoors,
-- since patch 8.2.5. WHISPER and GUILD carry no such requirement
-- (Guides/AddonDevelopment.md §1am). A welcome can therefore be sent by a
-- timer, which is what makes it feel like a person rather than a queue item.
--
-- BATCHED, because guild invites arrive in bursts. Four people accepting within
-- a few seconds produces four near-identical guild-chat lines, which is exactly
-- what marks an addon out. One line naming all four is what a person writes.
--
-- The whisper is NOT batched. It is addressed to one person, and the only thing
-- it has to be is personal.
--
-- GUILD CHAT WAITS, AND STEPS ASIDE (2.5.2). The guild-chat line is short now,
-- the way a guildmate types it, and a guildmate does not type it the instant
-- someone joins. So it goes 5 to 20 seconds after the first join (random; 20 to 90 in 2.5.2),
-- everyone who joins inside that wait shares ONE group line, and if anyone in
-- guild chat says welcome, hi, hello, o/ or a joiner's name during the wait, our
-- line is not sent at all: they have been greeted, and a second greeting from
-- us is the one that looks automated. The whispers keep their own timing.
--
-- ITS OWN PLUGIN (2026-11-30). Greeting is the capability "welcoming", switched on by GuildKeeper_Welcomer (and
-- the guild lead setting, Data/Lead.lua); it was part of recruiting until then. With GuildKeeper_Recruiter on too, the
-- Observer hands over the people GuildKeeper recruited. Everyone else the census sees join is greeted too (the
-- bus's "joined", once per person ever), whoever invited them (2026-12-02). A greeting that waits for a press needs
-- Recruiter's queue. Design:
-- Forever/Docs/GuildKeeper-Welcomer-Thin-Client-Design-2026-11-30.md.

local _, GK = ...
local L = GK.L

local Welcome = GK.NewModule("Welcome", "welcoming")

local pending = {}
local scheduled = false
local failed = false

-- The guild-chat waits. Each is { people = {...}, heard = bool }: one per
-- person, or one shared by everyone who joins during it when grouping is on
-- (`open` is that shared one). `heard` is set when someone else in guild chat
-- greets them meanwhile. `saidLines` holds our own lines, so their echo is not
-- taken for someone else's hello. `recent` is who was greeted in guild chat,
-- and when, so one person is not greeted there twice (2.5.5).
local waits = {}
local open = nil
local saidLines = {}       -- text -> { n = times out, at = when }
local recent = {}

-- ---------------------------------------------------------------------------
-- Diagnostics (2026-11-30, his standing rule: diagnostics by default)
-- ---------------------------------------------------------------------------

--- Why a joiner was not greeted, in the order /gk diag lists them.
Welcome.SKIP_REASONS = { "off", "already", "heard", "empty", "refused", "no-queue", "watch-listed", "away", "offline",
	"burst", "claimed", "recruit-path", "no-channel", "not-my-turn" }

-- Since login: joins heard (and from where), whispers and guild lines sent, skips by reason, secret guild-chat lines
-- dropped (`hidden`), the slowest send, and the parts of a welcome this copy sent in another's place (`steppedIn`).
-- Started afresh at OnEnable (ResetCounts).
local counts = { heard = 0, fromObserver = 0, fromCensus = 0, whispered = 0, guildLines = 0, skipped = {}, slowestMs = 0,
	hidden = 0, steppedIn = 0 }
local function ResetCounts()
	counts = { heard = 0, fromObserver = 0, fromCensus = 0, whispered = 0, guildLines = 0, skipped = {}, slowestMs = 0,
		hidden = 0, steppedIn = 0 }
end

local function Skip(reason, n)
	counts.skipped[reason] = (counts.skipped[reason] or 0) + (n or 1)
end

--- With recruiting on, a greeting counts on the recruiting totals too (the bar's "Welcomed N").
local function CountWelcomes(n)
	if GK.IsActive("recruiting") and GK.Controller and GK.Controller.CountWelcomes then GK.Controller.CountWelcomes(n) end
end

--- Hands someone to the press-driven queue: Recruiter's. Without it there is no queue, so they are not greeted,
--- and that is said once per session. Returns true when the queue took them.
local saidNoQueue = false
local function Lead(candidate)
	if GK.IsActive("recruiting") and GK.Controller and GK.Controller.Lead then
		GK.Controller.Lead(candidate)
		return true
	end
	Skip("no-queue")
	if not saidNoQueue then
		saidNoQueue = true
		GK.Warn(L["WELCOME_NO_QUEUE"])
	end
	return false
end


--- The guild-chat wait, in whole seconds: a random pick from the shortest to
--- the longest, inclusive (`pipeline.welcomeGuildWaitMin`/`Max`, 5 and 20 by
--- default). The guild lead, 2026-11-16 (2.5.3): "make 5 - 20 seconds"; and
--- 2026-11-17 (2.5.6): "make all that configurable in addon settings?".
function Welcome.WaitRange()
	return GK.Config.Get("pipeline.welcomeGuildWaitMin") or 5,
		GK.Config.Get("pipeline.welcomeGuildWaitMax") or 20
end

--- How long someone greeted in guild chat is not greeted there again, in
--- seconds (`pipeline.welcomeGuildGreetedFor`, in minutes, 5 by default; 0 is
--- never). Long enough to cover a queued welcome pressed after the line went.
function Welcome.GreetedFor()
	return (GK.Config.Get("pipeline.welcomeGuildGreetedFor") or 5) * 60
end

--- The words that count as someone else greeting a joiner, from
--- `pipeline.welcomeGuildGreetings`: comma-separated, trimmed, lowercased.
--- A word of letters matches only on its own ("hi" is not "this" or "high");
--- one ending in "*" also matches inside other words ("welcome*" counts
--- "welcomes"); anything else ("o/") matches wherever it appears.
function Welcome.GreetingWords()
	local out = {}
	for raw in (GK.Config.Get("pipeline.welcomeGuildGreetings") or ""):gmatch("[^,]+") do
		local word = raw:match("^%s*(.-)%s*$"):lower()
		if word ~= "" then out[#out + 1] = word end
	end
	return out
end

--- The guild-chat switches (2.5.5), each its own setting on the Settings page
--- beside "Announce in guild chat". The guild lead, 2026-11-16: "can i get
--- something that will just do the basic welcome? No random thing. ... one at
--- a time? all the other features can be disabled - supported by config in
--- the ui". Random and Group off is his basic welcome: one fixed line, one
--- person at a time.
local function Switch(name)
	return GK.Config.Get("pipeline.welcomeGuild" .. name) and true or false
end

-- ---------------------------------------------------------------------------
-- Sending
-- ---------------------------------------------------------------------------

--- Sends one message.
---
--- @return boolean sent      the client accepted it
--- @return boolean attempted there was something to send in the first place
---
--- TWO ANSWERS, because "nothing was said" has two causes and they need
--- opposite handling. A refusal means the client blocked us and the batch must
--- fall back to the press-driven queue. An empty pool means the player deleted
--- their greetings, and there is nothing to fall back TO -- a queued item with
--- no template to resolve is just as silent, one press later.
---
--- Collapsing them told a player who had cleared their welcome templates that
--- "this build will not let GuildKeeper greet new members", latched automatic
--- greeting off for the session, and queued a greeting that could never send.
--- Every part of that was wrong, and the client had accepted everything.
---
--- pcall'd rather than assumed: the channel rules this rests on are read out of
--- documentation, not out of a running client (§1am).
---
--- The follow-up (the guild's rules and Discord by default,
--- `pipeline.welcomeFollowup`) goes after a WHISPERED line only, to the same
--- person, paced so it cannot arrive first (Actions.SendInOrder). Guild chat
--- gets the welcome line alone (Actions.WelcomeParts). A refused line takes
--- its follow-up with it.
local function Say(text, channel, target, subject)
	if not text or text == "" then return false, false end
	local started = GK.ClockMs()
	local ok, sent = pcall(GK.Actions.SendInOrder, channel, target,
		GK.Actions.WelcomeParts(text, subject, channel))
	local ms = GK.ClockMs() - started
	if ms > counts.slowestMs then counts.slowestMs = ms end
	if GK.Diagnostics and GK.Diagnostics.Note then GK.Diagnostics.Note("welcome.send", ms) end
	return (ok and sent) and true or false, true
end

--- The guild-chat line for a batch: one name or a list of them.
---
--- RANDOM (`pipeline.welcomeGuildRandom`) picks from the guild-chat pools on
--- the Welcome messages page. OFF, it is the one fixed line
--- (`pipeline.welcomeGuildLine`, "Welcome, {name}!" by default) every time; a
--- batch of several then names them all in {name}, so the fixed line never
--- turns into "Welcome, all!". An empty fixed line sends nothing.
--- The census number of someone joining; the census is read once more if it
--- has not numbered them yet (it reads the same roster update after us).
local function NumberOf(c)
	local census = GK.Census
	if not census or not c then return nil end
	local name = c.fullName or c.name
	-- F3: the guild's number (the guild master's, Census.GuildNumber), the same on every greeter's copy
	local n = c.joinNumber or census.GuildNumber(name)
	if not n and census.Sweep then
		census.Sweep()
		n = census.GuildNumber(name)
	end
	return n
end
Welcome.NumberOf = NumberOf

local function AnnounceToGuild(batch)
	local group = #batch > 1
	-- In number order (2.7.1), so "Ana and Bo, the 1258th and 1259th" never
	-- reads "the 1259th and 1258th". Someone without a number keeps their place.
	if group then
		local sorted, all = {}, true
		for i = 1, #batch do
			sorted[i] = batch[i]
			if not NumberOf(batch[i]) then all = false end
		end
		if all then
			table.sort(sorted, function(a, b) return NumberOf(a) < NumberOf(b) end)
			batch = sorted
		end
	end
	local names = {}
	for i = 1, #batch do names[i] = batch[i].name or batch[i].fullName end

	-- Resolved against the FIRST joiner for the singular tokens, plus the list
	-- for the plural one. A group line that says {name} still names somebody
	-- rather than collapsing to nothing.
	local subject = {}
	for key, value in pairs(batch[1]) do subject[key] = value end
	subject.names = GK.Templates.NameList(names)
	subject.count = #batch
	-- {number} for a batch is everyone's, in the same order as the names
	-- ("Ana and Bo, the 1258th and 1259th"), never one number for two people
	-- (2.5.17). Resolve takes a ready string as it is.
	if group and GK.Census then
		local numbers = {}
		for i = 1, #batch do
			local n = NumberOf(batch[i])   -- the guild's number, as a line for one person says it
			if not n then numbers = nil break end
			numbers[i] = GK.Templates.Ordinal(n)
		end
		-- Not NameList: it cuts at a hyphen for realms, and "1258-й" has one.
		if numbers and #numbers > 1 then
			local last = table.remove(numbers)
			subject.numberText = format(L["NAME_LIST_AND"], table.concat(numbers, L["NAME_LIST_SEP"]), last)
		end
	end

	local text
	if Switch("Random") then
		text = GK.Templates.ChooseWelcome(group and "GROUP" or "GUILD")
	else
		text = GK.Config.Get("pipeline.welcomeGuildLine")
		if group then subject.name = subject.names end

	end
	if type(text) ~= "string" or text:match("^%s*$") then return false, false end

	local line = GK.Templates.Resolve(text, subject)
	local out = saidLines[line] or { n = 0 }
	out.n, out.at = out.n + 1, GK.API.GetTime() or 0
	saidLines[line] = out
	return Say(line, "GUILD", nil, subject)
end

--- Whispers each joiner individually.
local function WhisperEach(batch)
	local sent, attempted = false, false
	for i = 1, #batch do
		local text = GK.Templates.ChooseWelcome("WHISPER")
		local resolved = text and GK.Templates.Resolve(text, batch[i])
		if resolved and resolved ~= "" then
			local target = batch[i].fullName or batch[i].name
			local ok, tried = Say(resolved, "WHISPER", target, batch[i])
			if ok then counts.whispered = counts.whispered + 1 end
			sent = sent or ok
			attempted = attempted or tried
		end
	end
	return sent, attempted
end

--- Hands the batch back to the press-driven queue.
---
--- Used when the client refuses an automatic send. Nothing is dropped: the
--- greeting becomes what it used to be, an item waiting for the next click.
local function FallBackToQueue(batch)
	Skip("refused", #batch)
	-- said once a session; every batch is queued, or the people of the second one would be greeted by nobody
	if not failed then
		failed = true
		GK.Warn(L["WELCOME_AUTO_BLOCKED"])
	end

	for i = 1, #batch do
		Lead(batch[i])
	end
end

local function WhisperOn()
	return GK.Config.Get("pipeline.welcomeWhisper") and true or false
end

--- The whispers, after the join window (`pipeline.welcomeDelay`).
local LostClaim   -- below, with the turns: true when another GuildKeeper greets this person (this part of it)
local Report      -- below: tells the guild's other GuildKeepers that a part of a welcome went out

--- `list` without the people another GuildKeeper is greeting, for `part` ("w" the whisper, "g" the guild line;
--- counted "claimed").
local function Unclaimed(list, part)
	local out = {}
	for i = 1, #list do
		if LostClaim(list[i], part) then Skip("claimed") else out[#out + 1] = list[i] end
	end
	return out
end

local function Flush()
	scheduled = false
	local batch = Unclaimed(pending, "w")
	pending = {}
	if #batch == 0 then return end

	local said, attempted = WhisperEach(batch)
	if said then Report(batch, "w") end

	-- Counted here, because this is now where greeting happens. The counter
	-- lived only on the press-driven path, so once greetings became automatic
	-- it recorded the exception rather than the rule -- it would have stayed at
	-- zero through a whole evening of the addon greeting people correctly.
	if said then CountWelcomes(#batch) end

	-- Only a REFUSAL falls back. Having nothing to say is not a refusal, and
	-- treating it as one blames the client for an empty template pool.
	if attempted and not said then FallBackToQueue(batch) end
	if not attempted then Skip("empty", #batch) end
end

-- ---------------------------------------------------------------------------
-- Guild chat: the wait
-- ---------------------------------------------------------------------------

--- True when `text` greets anyone in `batch`: one of the greeting words
--- (Welcome.GreetingWords), or a joiner's name, which always counts.
function Welcome.IsGreeting(text, batch)
	if type(text) ~= "string" then return false end
	local lower = text:lower()
	for _, word in ipairs(Welcome.GreetingWords()) do
		local stem = word:match("^(.-)%*$")
		if stem then
			if stem ~= "" and lower:find(stem, 1, true) then return true end
		elseif word:match("^%a+$") then
			if lower:find("%f[%a]" .. word .. "%f[%A]") then return true end
		elseif lower:find(word, 1, true) then
			return true
		end
	end
	for i = 1, #(batch or {}) do
		local name = batch[i].name or batch[i].fullName
		name = type(name) == "string" and name:match("^[^-]+") or nil
		if name and name ~= "" and lower:find(name:lower(), 1, true) then return true end
	end
	return false
end

--- Who a candidate is, for "already in this batch": the ledger key, else the
--- lowercased full name, else the name.
local function Who(candidate)
	if candidate.key then return candidate.key end
	local name = candidate.fullName or candidate.name
	return type(name) == "string" and name:lower() or nil
end

--- True when `batch` already holds this person.
local function Holds(batch, candidate)
	local who = Who(candidate)
	if not who then return false end
	for i = 1, #batch do
		if Who(batch[i]) == who then return true end
	end
	return false
end

--- True when this person is waiting for a guild-chat line, or had one (or
--- was greeted by someone else) within Welcome.GreetedFor() seconds.
local function AlreadyGreeted(candidate)
	for _, w in ipairs(waits) do
		if Holds(w.people, candidate) then return true end
	end
	local who = Who(candidate)
	local at = who and recent[who]
	return at ~= nil and (GK.API.GetTime() or 0) - at < Welcome.GreetedFor()
end

local HeardForTurns   -- below, with the turns: a guild-chat line that greets someone another copy is welcoming

--- True when a guild-chat line is one of ours coming back, each line once. Several can be out at the same moment
--- (PostInOrder), and the first one's echo used to read as somebody else greeting the people still waiting.
local ECHO_WITHIN = 30   -- seconds; a line whose echo never came is forgotten after this
local function OwnEcho(text)
	local out = saidLines[text]
	if not out then return false end
	out.n = out.n - 1
	if out.n <= 0 then saidLines[text] = nil end
	return (GK.API.GetTime() or 0) - out.at <= ECHO_WITHIN
end

--- A guild-chat line while we wait: someone else's greeting marks the wait it
--- greets. Whether that stands us down is the Skip switch, read at the end.
local function HeardInGuild(text)
	-- A secret text (Patch 12.0) is dropped before it is compared or lowered: either raises on one.
	if text == nil then return end
	if GK.API.IsSecret(text) then
		counts.hidden = counts.hidden + 1
		return
	end
	if OwnEcho(text) then return end
	for _, w in ipairs(waits) do
		if Welcome.IsGreeting(text, w.people) then w.heard = true end
	end
	HeardForTurns(text)
end

--- A wait is over: one line for the people in it, unless someone else greeted
--- them meanwhile and the Skip switch is on.
local function PostGuild(w)
	-- Once (2.7.1): an earlier number may post a wait before its own timer.
	if w.posted then return end
	w.posted = true
	for i = #waits, 1, -1 do
		if waits[i] == w then table.remove(waits, i) end
	end
	if open == w then open = nil end

	local batch = Unclaimed(w.people, "g")
	local now = GK.API.GetTime() or 0
	for i = 1, #batch do
		local who = Who(batch[i])
		if who then recent[who] = now end
	end
	if #batch == 0 then return end
	if w.heard and Switch("Skip") then
		Skip("heard", #batch)
		Report(batch, "g")   -- they were greeted in guild chat: nobody steps in to greet them there again
		return
	end

	local said, attempted = AnnounceToGuild(batch)
	if said then
		counts.guildLines = counts.guildLines + 1
		Report(batch, "g")
	end
	-- With whispers on, the whisper path counted these people already.
	if said and not WhisperOn() then CountWelcomes(#batch) end
	if attempted and not said and not WhisperOn() then FallBackToQueue(batch) end
end

-- ---------------------------------------------------------------------------
-- Numbers in order (2.7.1)
-- ---------------------------------------------------------------------------
-- Guild chat, 2026-11-21 17:11: "Welcome, <one>, the 1,368th person"
-- at :13, then "Welcome, <another>, the 1,367th person" at :15. A
-- member: "wait, did the number go down?". The guild lead: "hmm.. that's a
-- bug." Each joiner waits a random 5 to 20 seconds on their own, and the
-- number is the census's, given in the order the roster showed them; so the
-- later number's shorter wait could post first. Now, when a wait runs out,
-- every other waiting welcome with a lower number goes first, in order: the
-- numbers posted only ever go up, and each is still the census's own, given
-- once and never reused or skipped.


--- The lowest number in a wait (a shared wait has several people).
local function WaitNumber(w)
	local best
	for _, c in ipairs(w.people) do
		local n = NumberOf(c)
		if n and (not best or n < best) then best = n end
	end
	return best
end

--- A wait has run out: it posts, after every waiting one with a lower number.
local function PostInOrder(w)
	if w.posted then return end
	local n = WaitNumber(w)
	if not n then
		PostGuild(w)
		return
	end
	local due = {}
	for _, x in ipairs(waits) do
		if x ~= w and not x.posted then
			local xn = WaitNumber(x)
			if xn and xn < n then due[#due + 1] = { w = x, n = xn } end
		end
	end
	due[#due + 1] = { w = w, n = n }
	table.sort(due, function(a, b) return a.n < b.n end)
	for _, d in ipairs(due) do PostGuild(d.w) end
end
Welcome.PostInOrder = PostInOrder

--- Puts someone in line for a guild-chat welcome.
---
--- ONCE PER PERSON (2.5.5). The guild lead, 2026-11-16: "is it using plurals on
--- a single - (the welcome in guild chat)". Two entries make a batch a group,
--- and one person could be two entries: a refused automatic whisper hands the
--- joiner back to the queue (FallBackToQueue), and pressing it inside the wait
--- queued them again, so one new member got "Welcome, all!". Someone already
--- waiting, or greeted in guild chat in the last Welcome.GreetedFor() seconds, is not
--- queued again.
---
--- WAIT (`pipeline.welcomeGuildWait`): 5 to 20 seconds, random; off, the line
--- goes at once. GROUP (`pipeline.welcomeGuildGroup`): everyone who joins
--- during a wait shares it and one line; off, each person has their own wait
--- and their own line. A shared wait runs from its FIRST join and is not
--- restarted by later ones, so no line is later than the longest wait after a join.
--- @return boolean queued
function Welcome.QueueGuild(candidate)
	if not candidate then return false end
	if AlreadyGreeted(candidate) then
		Skip("already")
		return true
	end

	local grouping = Switch("Group") and Switch("Wait")
	if grouping and open then
		open.people[#open.people + 1] = candidate
		return true
	end

	local w = { people = { candidate }, heard = false }
	if not Switch("Wait") then
		PostGuild(w)
		return true
	end
	waits[#waits + 1] = w
	if grouping then open = w end
	local shortest, longest = Welcome.WaitRange()
	GK.After(math.random(shortest, longest), function() PostInOrder(w) end)
	return true
end

--- How many joiners are waiting for a guild-chat line. For tests.
function Welcome.GuildPending()
	local n = 0
	for _, w in ipairs(waits) do n = n + #w.people end
	return n
end

-- ---------------------------------------------------------------------------
-- Collecting
-- ---------------------------------------------------------------------------

--- Records someone who just joined, and arms the batch timer.
---
--- The window RESTARTS on each join rather than running from the first, which
--- is what makes it a debounce: a steady trickle of acceptances is one
--- announcement, not one per person plus a partial batch at the end.
---
--- Bounded, because a debounce that always restarts never fires. After
--- MAX_WAIT the batch goes out regardless.
local MAX_WAIT = 60

function Welcome.Note(candidate)
	if not candidate then return false end
	counts.heard = counts.heard + 1

	if not GK.Config.Get("pipeline.welcomeEnabled") then
		Skip("off")
		return false
	end

	-- The watch list (2.5.19): never whispered, welcomed or invited by GuildKeeper. The queue's path checked it
	-- (Actions.Process); the automatic one must too, now that it greets people nobody queued (2026-11-30).
	local WatchList = GK.WatchList
	if WatchList and WatchList.Listed(candidate.name, candidate.realm, candidate.guid) then
		WatchList.Notice("welcome", candidate.name, candidate.realm, candidate.guid)
		Skip("watch-listed")
		return false
	end

	-- Not automatic: the old behaviour, one queued item per joiner (Recruiter's queue; Lead says when there is none).
	if not GK.Config.Get("pipeline.welcomeAuto") then
		Lead(candidate)
		return false
	end

	if GK.Config.Get("pipeline.welcomeGuild") then Welcome.QueueGuild(candidate) end
	if not WhisperOn() then return true end

	-- Once per person here too (2.5.5): a second note of someone already
	-- waiting would whisper them twice.
	if Holds(pending, candidate) then
		Skip("already")
		return true
	end
	pending[#pending + 1] = candidate
	pending.firstAt = pending.firstAt or GK.API.GetTime()

	local window = GK.Config.Get("pipeline.welcomeDelay")
	local waited = (GK.API.GetTime() or 0) - (pending.firstAt or 0)
	if waited >= MAX_WAIT then
		Flush()
		return true
	end

	-- One timer at a time. Re-arming on every join would fire once per join,
	-- which is the behaviour being removed.
	if not scheduled then
		scheduled = true
		GK.After(window, Flush)
	end
	return true
end

--- How many joiners are waiting. For tests and for `/gkeeper diag`.
function Welcome.Pending()
	return #pending
end

--- Sends the batch now, without waiting for the timer.
---
--- EXPOSED FOR TESTS, and saying so is the point. The real path is the local
--- `Flush`, reached from GK.After -- a headless run has no timer, so a test that
--- could not force the batch could only ever check that a greeting was QUEUED,
--- never that it went out.
---
--- Tests/reach-audit.py reports this as called only by the suite, which is
--- correct and expected. A wrapper like this and an accidentally-orphaned
--- function look identical from outside; the difference is a sentence, and this
--- is it. Pulse.Tick and Groups.Parse carry the same note for the same reason.
function Welcome.Flush()
	Flush()
end

-- ---------------------------------------------------------------------------
-- Every join, whoever invited them (2026-11-30; 2026-12-02)
-- ---------------------------------------------------------------------------
-- The census tells the bus "joined" once for each person it ever sees join (never on its first look at a guild,
-- never for a rejoin, never again after a reload). Everyone it tells of is greeted, with recruiting on or off.
--
-- ONE PATH PER PERSON (2026-12-02). Until then, with recruiting on this path dropped its whole batch and left
-- greeting to the Observer, which hands over only the people GuildKeeper itself contacted; anyone another officer
-- invited, or who came in through the guild finder, was greeted by nobody. The guild lead, 2026-12-02: "the welcomes
-- / whispers should go out to anyone who joins the guild whether or not i invited them". Now each person is TAKEN
-- by the first path that reaches them (`taken`, keyed like a claim): the Observer's hand-over for a recruit, which
-- comes first because the census tells "joined" a frame after the roster update both read; this path for everyone
-- else. The second path to reach someone stands aside ("recruit-path" here, "already" on the Observer's), so nobody
-- is greeted twice and nobody is skipped because somebody else was. The guards below are this path's, which the
-- recruit path never needed:
--
-- AWAY. The census keeps its members across sessions, so its first read after login tells everyone who joined while
-- you were away, perhaps days ago. That read is this session's baseline, as the Observer's first roster is: nobody
-- it tells of is greeted ("away").
--
-- OFFLINE. Accepting an invite takes being online. Someone the roster shows offline is not a join that just happened
-- (a renamed member, a roster catching up); they are not greeted ("offline").
--
-- BURST. More than Welcome.BURST people new within Welcome.BURST_WINDOW seconds is the census catching up -- a first
-- read that came back short, a roster half-loaded -- not that many people accepting at once, and greeting them would
-- greet long-standing members as new. They are skipped ("burst") and it is said once a time.
--
-- ONE GREETER, BY TURN, WITH A HAND-OVER (2026-12-09). The guild lead, 9 Dec: "fix the Welcomer with
-- confirm-and-handover; officers and above take turns round robin, lower ranks step in only when no officer is
-- online". Every GuildKeeper running the Welcomer sees the same join, and exactly one of them greets it:
--
-- WHO. The pool is the guild's online GuildKeepers that greet automatically (this one, and each guildmate whose copy
-- said so on the addon channel, GK.Net kind "W"). Officers and above (`pipeline.welcomeOfficerRank`, a rank index,
-- 1 by default: the guild master and the rank under them) are the pool; lower ranks are it only when none of those is
-- online. The pool is sorted by name, and the TURN counter picks who greets: join number k goes to pool[k mod n], and
-- every copy counts the same joins, so every copy picks the same greeter. The counter rides on every claim and
-- "sent", and a copy that comes online says hello and is told it (a guildmate's reply, "y"), so a latecomer learns it.
--
-- CONFIRM AND HAND-OVER. The greeter claims the person ("c", sent twice), greets, and says "sent" for each part ("s",
-- "w" the whisper, "g" the guild line; twice too). Everyone else is a backup in turn order: the first waits the
-- greeter's own delay (carried on the claim) plus Welcome.HANDOVER seconds, the next HANDOVER more, and so on. A
-- backup whose time comes with that part not confirmed asks ("q") and waits Welcome.QUERY_WINDOW; any copy that heard
-- "sent" answers it, and a greeter still waiting to send answers with its claim, which puts the backup off again.
-- With no answer the backup sends that part itself and says "sent". So a greeter that reloads or leaves mid-welcome
-- is covered, and a greeter with its guild line (or whisper) switched off leaves that part to the next copy that has
-- it on. A greeting in guild chat during the wait (the greeting words, or the greeter's own line) counts as the guild
-- line sent, for the backups as for the greeter.
--
-- NO SILENT GREETERS. A copy without the addon channel greets nobody ("no-channel"): it could not claim, so it would
-- greet alongside the copy whose turn it was. Names are matched as name-realm, lowercased, the realm without spaces,
-- apostrophes or hyphens, and a bare name takes this realm ("Newbie", "Newbie-Black Rock", "newbie-blackrock" are
-- one person). A GuildKeeper from before 2026-12-09 claims with { n } alone; its claim still wins the old way.
--
-- AWAY, OFFLINE, BURST: see above. A greeting a press sends (`pipeline.welcomeAuto` off) is a person's, not a
-- turn's: it goes to that copy's queue as before.

Welcome.BURST = 5
Welcome.BURST_WINDOW = 60
Welcome.CLAIM_KIND = "W"
Welcome.HANDOVER = 10        -- seconds between one copy's chance to step in and the next one's
Welcome.QUERY_WINDOW = 3     -- seconds a copy about to step in waits for an answer to "was it sent?"
Welcome.RESEND = 1           -- seconds before a claim, a "sent" or a hello goes out the second time
Welcome.MAX_PUT_OFF = 2      -- times a greeter still at work may put a backup off
Welcome.KEEP = 600           -- seconds a join's record is kept

local arriving = {}
local arrivingArmed = false
local sweeps = 0            -- complete roster reads this session (the first is the baseline)
local arrivals = {}         -- times of the joins taken in, for the burst window
local greets = {}           -- claim key -> the join's record (Entry)
local peers = {}            -- name key -> true: a guildmate's GuildKeeper that greets automatically
local turn = 0              -- the next join's turn number, the same on every copy
local taken = {}            -- claim key -> "recruit" | "census": which path greets them this session
local netOn = false
local saidHello = false

local function RealmKey(realm)
	if type(realm) ~= "string" then return "" end
	return (realm:gsub("[%s'%-]", "")):lower()
end

--- One person's key on every copy: "name-realm", lowercased, the realm squeezed; a bare name takes this realm.
local function ClaimKey(fullName)
	if type(fullName) ~= "string" then return nil end
	-- a Forever name may hold a space ("Tarin Oak"): the name is everything before the first hyphen
	local name, realm = fullName:match("^%s*([^%-]+)%-?(.-)%s*$")
	name = name and name:match("^(.-)%s*$")
	if not name or name == "" then return nil end
	if realm == "" then
		local ok, home = pcall(GK.API.GetNormalizedRealmName)
		realm = ok and home or ""
	end
	realm = RealmKey(realm)
	return name:lower() .. (realm ~= "" and ("-" .. realm) or "")
end
Welcome.ClaimKey = ClaimKey

local function MyKey()
	local me = GK.Share and GK.Share.Me and GK.Share.Me() or GK.API.UnitName("player")
	return GK.Net.NameKey(me) or "?"
end

--- True when this copy greets automatically and can say so: what puts it in the pool.
local function Automatic()
	return netOn and GK.Config.Get("pipeline.welcomeEnabled") and GK.Config.Get("pipeline.welcomeAuto") and true or false
end

--- The pool, sorted: this copy and the guildmates' copies greeting automatically, online, officers and above when
--- any is online, everyone otherwise.
function Welcome.Pool()
	local me = MyKey()
	local cut = tonumber(GK.Config.Get("pipeline.welcomeOfficerRank")) or 1
	local all, officers, seen = {}, {}, {}
	local function Add(key, self)
		if seen[key] then return end
		seen[key] = true
		local m = GK.Net.Member(key)
		if not self and not (m and m.online) then return end
		all[#all + 1] = key
		if m and tonumber(m.rankIndex) and m.rankIndex <= cut then officers[#officers + 1] = key end
	end
	if Automatic() then Add(me, true) end
	for key in pairs(peers) do Add(key, false) end
	local pool = #officers > 0 and officers or all
	table.sort(pool)
	return pool
end

--- F5: whether a guildmate's copy may greet now, so its claims, "sent" marks and turn numbers are heard: a guildmate
--- at or above the officer rank (`pipeline.welcomeOfficerRank`), or any guildmate while no copy at that rank is in
--- the pool (the same rule Welcome.Pool picks greeters by).
function Welcome.MayGreet(by)
	local m = GK.Net.Member(by)
	-- not in the roster read here: the transport already refuses a sender outside the guild (Net "non-guild"), so
	-- this is a roster not read yet, and its claim is heard as before
	if not m then return true end
	local cut = tonumber(GK.Config.Get("pipeline.welcomeOfficerRank")) or 1
	local rank = tonumber(m.rankIndex)
	if rank and rank <= cut then return true end
	local me = MyKey()
	if Automatic() then
		local mine = GK.Net.Member(me)
		if mine and tonumber(mine.rankIndex) and mine.rankIndex <= cut then return false end
	end
	for key in pairs(peers) do
		if key ~= by then
			local p = GK.Net.Member(key)
			if p and p.online and tonumber(p.rankIndex) and p.rankIndex <= cut then return false end
		end
	end
	return true
end

--- F5: whether a claim about `key` can be about someone who just joined. Not when this copy took their join in
--- longer ago than Welcome.KEEP, nor when the census has them in the guild since longer ago than that: a claim about
--- a long-standing member (a replay, or a forgery) is not heard. A claim this copy cannot judge (its roster update not
--- here yet) is heard, so a real greeter's claim is never lost to timing.
function Welcome.FreshClaim(key)
	local e = greets[key]
	local now = GK.API.GetTime() or 0
	if e and e.started then return now - (e.at or now) < Welcome.KEEP end
	local census = GK.Census
	local rec = census and census.Find and census.Find(key)
	if type(rec) == "table" and not rec.left then
		local joined = tonumber(rec.joinedAt) or tonumber(rec.firstSeen)
		local server = GK.Now and GK.Now() or nil
		if joined and server and server - joined > Welcome.KEEP then return false end
	end
	return true
end

--- The turn order for join number k: the greeter first, then the backups.
local function Order(pool, k)
	local out, n = {}, #pool
	for i = 0, n - 1 do out[i + 1] = pool[((k + i) % n) + 1] end
	return out
end

--- Whose claim stands when two copies both thought it their turn: the higher turn (it had heard more), then the
--- lower name.
local function Beats(k1, by1, k2, by2)
	k1, k2 = tonumber(k1) or -1, tonumber(k2) or -1
	if k1 ~= k2 then return k1 > k2 end
	return tostring(by1) < tostring(by2)
end

local function Entry(key)
	local e = greets[key]
	if not e then
		e = { key = key, done = {}, heard = false, at = GK.API.GetTime() or 0 }
		greets[key] = e
	end
	return e
end

-- what the greeters send, by their output pin on board C (Core/SyncBoards.lua), built once
local out
local function Out()
	if not out then
		out = GK.Board.Out(GK.Board.Get("C"), "Welcome", { Net = {
			W = function(payload, channel, target, prio)
				return GK.Net.Send(Welcome.CLAIM_KIND, payload, channel, target, prio)
			end,
		} })
	end
	return out
end

local function Tell(payload, twice)
	if not netOn then return end
	GK.Net.Tag(payload)   -- F8: the guild and the tag protocol, checked on arrival (board C's guild and protocol gates)
	pcall(Out().W, payload, "GUILD", nil, GK.Net.PRIORITY.URGENT)
	if twice then
		GK.After(Welcome.RESEND, function()
			if netOn then pcall(Out().W, payload, "GUILD", nil, GK.Net.PRIORITY.URGENT) end
		end)
	end
end

local function Delays()
	local _, longest = Welcome.WaitRange()
	return GK.Config.Get("pipeline.welcomeDelay") or 10, Switch("Wait") and longest or 0
end

local function ClaimPayload(e)
	local d, g = Delays()
	return { t = "c", n = e.key, k = e.k, d = d, g = g }
end

LostClaim = function(candidate, part)
	local e = candidate and candidate.claimKey and greets[candidate.claimKey]
	if not e then return false end
	if e.legacy or e.yielded then return true end
	local by = part and e.done[part]
	return by ~= nil and by ~= "me"
end

Report = function(list, part)
	for _, c in ipairs(list) do
		local e = c.claimKey and greets[c.claimKey]
		if e and not e.done[part] then
			e.done[part] = "me"
			Tell({ t = "s", m = e.key, p = part, k = e.k }, true)
		end
	end
end

HeardForTurns = function(text)
	local now = GK.API.GetTime() or 0
	for _, e in pairs(greets) do
		if e.candidate and not e.done.g and not e.heard and now - e.at < Welcome.KEEP
			and Welcome.IsGreeting(text, { e.candidate }) then
			e.heard = true
		end
	end
end

--- True when Welcome.Note would greet this person at all: greeting is on and they are not on the watch list. A
--- person this client will not greet is not claimed, so a guildmate's GuildKeeper is not told to stand aside for a
--- greeting that never comes (the review of 2026-12-02). Note still counts the skip and gives the warning.
local function WillGreet(candidate)
	if not GK.Config.Get("pipeline.welcomeEnabled") then return false end
	local WatchList = GK.WatchList
	return not (WatchList and WatchList.Listed(candidate.name, candidate.realm, candidate.guid))
end

local StepIn

--- When this copy's chance at `part` comes, as a backup in place `pos`: the greeter's delay (from its claim, else
--- this copy's own) plus HANDOVER for each place before it.
local function DueAt(e, part, pos)
	local d, g = Delays()
	local wait = part == "w" and (tonumber(e.d) or d) or (tonumber(e.g) or g)
	return e.at + wait + Welcome.HANDOVER * pos
end

local function Backup(e, pos)
	e.pos = pos
	for _, part in ipairs({ "w", "g" }) do
		GK.After(math.max(0, DueAt(e, part, pos) - (GK.API.GetTime() or 0)), function() StepIn(e, part, 0) end)
	end
end

--- Sends `part` of a welcome in the greeter's place.
local function TakeOver(e, part)
	local c = e.candidate
	counts.steppedIn = counts.steppedIn + 1
	if part == "w" then
		local said, attempted = WhisperEach({ c })
		if said then
			CountWelcomes(1)
			Report({ c }, "w")
		elseif not attempted then
			Skip("empty")
		end
		return
	end
	local who = Who(c)
	local now = GK.API.GetTime() or 0
	if who and recent[who] and now - recent[who] < Welcome.GreetedFor() then
		Skip("already")
		return
	end
	if who then recent[who] = now end
	local said = AnnounceToGuild({ c })
	if said then
		counts.guildLines = counts.guildLines + 1
		if not WhisperOn() then CountWelcomes(1) end
		Report({ c }, "g")
	end
end

--- A backup's chance at `part`: unless it was confirmed, ask, wait for an answer, then send it.
StepIn = function(e, part, putOff)
	if e.done[part] or e.legacy or not Automatic() then return end
	local c = e.candidate
	if not c or not WillGreet(c) then return end
	if part == "w" and not WhisperOn() then return end
	if part == "g" and not GK.Config.Get("pipeline.welcomeGuild") then return end
	-- the greeter's delay may have come on its claim after this was timed
	local now = GK.API.GetTime() or 0
	local due = DueAt(e, part, e.pos or 1)
	if due > now + 0.5 then
		GK.After(due - now, function() StepIn(e, part, putOff) end)
		return
	end
	if part == "g" and e.heard and Switch("Skip") then
		e.done.g = "heard"
		Skip("heard")
		return
	end
	local asked = now
	Tell({ t = "q", m = e.key, p = part }, true)
	GK.After(Welcome.QUERY_WINDOW, function()
		if e.done[part] or e.legacy or not Automatic() then return end
		if e.busy and e.busy >= asked and putOff < Welcome.MAX_PUT_OFF then
			-- the greeter is still at it: its turn a while longer
			GK.After(Welcome.HANDOVER, function() StepIn(e, part, putOff + 1) end)
			return
		end
		if part == "g" and e.heard and Switch("Skip") then
			e.done.g = "heard"
			Skip("heard")
			return
		end
		TakeOver(e, part)
	end)
end

--- Decides who greets someone who just joined. True when it is this copy: it has claimed them, and Note greets.
local function Coordinate(candidate)
	if not netOn then
		Skip("no-channel")
		return false
	end
	-- a greeting a press sends is the presser's own; it is queued as before (Note -> Lead)
	if not GK.Config.Get("pipeline.welcomeAuto") then return true end
	local e = Entry(candidate.claimKey)
	if e.legacy then
		Skip("claimed")
		return false
	end
	if e.started then
		Skip("already")
		return false
	end
	e.started, e.candidate, e.at = true, candidate, GK.API.GetTime() or 0
	if not e.k then e.k = turn end
	turn = math.max(turn, e.k + 1)
	local order = Order(Welcome.Pool(), e.k)
	local me, pos = MyKey(), nil
	for i, key in ipairs(order) do
		if key == me then pos = i - 1 end
	end
	if pos == nil then
		Skip("not-my-turn")   -- a lower rank while an officer is online: not even a backup
		return false
	end
	if pos == 0 then
		if (e.done.w and e.done.g) or (e.claimBy and Beats(e.claimK, e.claimBy, e.k, me)) then
			e.yielded = true
			Backup(e, math.max(1, #order - 1))
			Skip("claimed")
			return false
		end
		e.mine = true
		e.queued = { w = WhisperOn(), g = GK.Config.Get("pipeline.welcomeGuild") and true or false }
		Tell(ClaimPayload(e), true)
		return true
	end
	Backup(e, pos)
	Skip("not-my-turn")
	return false
end

--- A guildmate's message on the Welcomer's channel (GK.Net "W"). From a GuildKeeper of before 2026-12-09, a claim is
--- { n } alone: the first claim wins, two at once go to the lower name. Since then, `t` says what it is: "c" a claim
--- { n, k, d, g }, "s" a part sent { m, p, k }, "q" a backup asking whether a part was sent { m, p }, "h" a hello
--- { k, on } and "y" the answer to one.
local function OnClaim(payload, sender)
	if type(payload) ~= "table" then return end
	local by = GK.Net.NameKey(sender)
	if not by then return end
	local t = payload.t
	if t == "h" or t == "y" then
		peers[by] = payload.on == true or nil
		-- F5: a turn number counts only from a copy that may greet now
		if tonumber(payload.k) and Welcome.MayGreet(by) then turn = math.max(turn, payload.k) end
		if t == "h" then Tell({ t = "y", k = turn, on = Automatic() }) end
		return
	end
	local key = ClaimKey(payload.n or payload.m)
	if not key then return end
	-- F5 (the sync wiring diagram, 9 Dec 2026): claims, "sent" marks and turn numbers were believed from any
	-- guildmate, so anyone could mark a greeting done or out-claim the greeter. Now only a copy that may greet now
	-- (Welcome.MayGreet: its rank is in the pool) and only about someone who just joined (Welcome.FreshClaim) is
	-- heard. A question ("q") is still answered from anyone: answering it sends nothing the asker can misuse.
	-- (The guild is checked before this, on the tag: board C's guild and protocol gates.)
	if t ~= "q" then
		if not Welcome.MayGreet(by) then return false, "not-greeter" end
		if not Welcome.FreshClaim(key) then return false, "stale-claim" end
	end
	local e = Entry(key)
	if t == nil then
		if e.mine then
			if by < MyKey() then e.legacy = by end
		elseif not e.legacy then
			e.legacy = by
		end
		return
	end
	peers[by] = true
	local k = tonumber(payload.k)
	if k then
		turn = math.max(turn, k + 1)
		if not e.k then e.k = k end
	end
	if t == "c" then
		e.busy = GK.API.GetTime() or 0
		if tonumber(payload.d) then e.d = payload.d end
		if tonumber(payload.g) then e.g = payload.g end
		if not e.claimBy or Beats(k, by, e.claimK, e.claimBy) then e.claimBy, e.claimK = by, k end
		if e.mine and not e.yielded and Beats(k, by, e.k, MyKey()) then
			-- two copies thought it their turn; theirs stands
			e.yielded = true
			Skip("claimed")
			if e.candidate then Backup(e, math.max(1, (e.pos or 0) + 1)) end
		end
	elseif t == "s" then
		local part = payload.p
		if part == "w" or part == "g" then
			if not e.done[part] then e.done[part] = by end
		end
	elseif t == "q" then
		-- a question comes twice; it is answered (twice) once a window, so a lost answer is not the double greeting
		local part = payload.p
		local now = GK.API.GetTime() or 0
		e.answered = e.answered or {}
		if e.answered[part] and now - e.answered[part] < Welcome.QUERY_WINDOW then return end
		if e.done[part] then
			e.answered[part] = now
			Tell({ t = "s", m = key, p = part, k = e.k }, true)
		elseif e.mine and not e.yielded and e.queued and e.queued[part] then
			e.answered[part] = now
			Tell(ClaimPayload(e), true)
		end
	end
end

Welcome.OnClaim = OnClaim   -- what GK.Net calls; named for the suite, which has no addon channel

local function FromCensus(fullName)
	if type(fullName) ~= "string" or fullName == "" then return nil end
	local record = GK.Census and GK.Census.Get and GK.Census.Get(fullName)
	local name, realm = GK.SplitFullName(fullName)
	return {
		name = name,
		realm = realm,
		fullName = fullName,
		level = record and record.level or nil,
		online = record == nil or record.isOnline ~= false,
		source = "welcome",
		claimKey = ClaimKey(fullName),
	}
end

local function TakeArrivals()
	arrivingArmed = false
	local batch = {}
	for _, fullName in ipairs(arriving) do
		-- One at a time (2026-12-02): only someone the Observer already handed over is left to it.
		if taken[ClaimKey(fullName)] == "recruit" then Skip("recruit-path") else batch[#batch + 1] = fullName end
	end
	arriving = {}
	if #batch == 0 then return end
	-- in one order on every copy, so every copy numbers the same joins the same turns
	table.sort(batch, function(a, b) return (ClaimKey(a) or a) < (ClaimKey(b) or b) end)
	local now = GK.API.GetTime() or 0
	local kept = {}
	for _, at in ipairs(arrivals) do
		if now - at < Welcome.BURST_WINDOW then kept[#kept + 1] = at end
	end
	arrivals = kept
	for _ = 1, #batch do arrivals[#arrivals + 1] = now end
	if #arrivals > Welcome.BURST then
		Skip("burst", #batch)
		GK.Warn(L["WELCOME_BURST"], #arrivals)
		return
	end
	for _, fullName in ipairs(batch) do
		local candidate = FromCensus(fullName)
		if candidate then
			counts.fromCensus = counts.fromCensus + 1
			if not candidate.online then
				Skip("offline")
			elseif not WillGreet(candidate) then
				Welcome.Note(candidate)   -- counts why it is not greeted
			elseif Coordinate(candidate) then
				taken[candidate.claimKey] = "census"
				Welcome.Note(candidate)
			end
		end
	end
end

--- The bus's "joined": one person the census has just seen join. Collected for one frame (the joins of one read
--- arrive together); TakeArrivals leaves to the Observer only the people it has already handed over. The joins of this session's
--- first read are the ones that happened while you were away.
function Welcome.OnJoined(fullName)
	if type(fullName) ~= "string" then return end
	if sweeps <= 1 then
		Skip("away")
		return
	end
	arriving[#arriving + 1] = fullName
	if not arrivingArmed then
		arrivingArmed = true
		if not GK.After(0, TakeArrivals) then TakeArrivals() end
	end
end

--- Says on the addon channel that this copy is here (and whether it greets automatically), so the others count it in
--- the pool and tell it the turn. Once a session, at the first roster read that holds anybody.
local function Hello()
	if saidHello or not netOn then return end
	saidHello = true
	Tell({ t = "h", k = turn, on = Automatic() }, true)
end
Welcome.Hello = Hello

--- A roster read: counted when it held anybody (the census ignores an empty one, as the Observer does).
local function OnRoster()
	if (GK.API.GetNumGuildMembers() or 0) > 0 then
		sweeps = sweeps + 1
		Hello()
	end
end

--- The Observer's hand-over: someone GuildKeeper recruited has joined (recruiting on). Taken for this path, so
--- the census's "joined" for the same person a frame later stands aside; coordinated like the census path's, so a
--- guildmate's GuildKeeper greeting the same join is one greeter, not two. `rosterName` is the roster's own string.
function Welcome.FromObserver(candidate)
	if not candidate then return false end
	counts.fromObserver = counts.fromObserver + 1
	local key = ClaimKey(candidate.rosterName or candidate.fullName)
	if key then
		if taken[key] then
			Skip("already")
			return false
		end
		-- Taken even when a guildmate has them, so the census path does not count the same person "claimed" twice.
		taken[key] = "recruit"
		candidate.claimKey = key
		if WillGreet(candidate) and not Coordinate(candidate) then return false end
	end
	return Welcome.Note(candidate)
end

--- What /gk diag says about greeting: counts since login, skips by reason, what is waiting, the slowest send, and
--- the turns: the next turn number, the guildmates' copies in the pool, the parts sent in another's place.
function Welcome.Status()
	local skipped = {}
	for _, reason in ipairs(Welcome.SKIP_REASONS) do skipped[reason] = counts.skipped[reason] or 0 end
	local claimsHeard, peerCount = 0, 0
	for _, e in pairs(greets) do
		if e.claimBy or e.legacy then claimsHeard = claimsHeard + 1 end
	end
	for _ in pairs(peers) do peerCount = peerCount + 1 end
	return {
		heard = counts.heard, fromObserver = counts.fromObserver, fromCensus = counts.fromCensus,
		whispered = counts.whispered, guildLines = counts.guildLines, skipped = skipped,
		pendingWhispers = #pending, pendingGuild = Welcome.GuildPending(), slowestMs = counts.slowestMs,
		hidden = counts.hidden, claimsHeard = claimsHeard, coordinated = netOn,
		turn = turn, peers = peerCount, steppedIn = counts.steppedIn,
	}
end

function Welcome:OnEnable()
	pending, scheduled, failed = {}, false, false
	waits, open, saidLines, recent = {}, nil, {}, {}
	arriving, arrivingArmed, saidNoQueue = {}, false, false
	sweeps, arrivals, greets, peers, taken = 0, {}, {}, {}, {}
	turn, saidHello = 0, false
	ResetCounts()
	GK.On("CHAT_MSG_GUILD", HeardInGuild)
	GK.On("GUILD_ROSTER_UPDATE", OnRoster)   -- after the census's own, which registered first
	GK.Bus.Unsubscribe("joined", Welcome.OnJoined)   -- once, however many times this phase runs
	GK.Bus.Subscribe("joined", Welcome.OnJoined)
	-- The turns, recruiting on or off (2026-12-02): every officer's census path sees every join, so the copies agree
	-- who greets before anyone does (Core/Net.lua: dormant until a feature uses it).
	if not netOn and GK.Net and GK.Net.Subscribe then
		-- connected from board C: through guild and protocol (the tag), rank (any guildmate here: a greeter's claim is
		-- judged by its rank in OnClaim, MayGreet), combat (held while busy)
		local ctx = setmetatable({ hold = function(fn) return GK.Sync.Holding(fn, "welcome") end },
			{ __index = GK.Net.TagContext() })
		local subscribed = false
		GK.Board.Connect(GK.Board.Get("C"), "Welcome", { onClaim = OnClaim }, ctx,
			function(kind, fn) subscribed = GK.Net.Subscribe(kind, fn) == true end)
		netOn = subscribed
	end
end
