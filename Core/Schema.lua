select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Core/Schema.lua" -- stamp
-- Schema.lua
-- Layer: infrastructure. Shape of the saved data, its version, and its repair.
--
-- REQUIREMENTS §11b.1 asks for three things that are usually conflated:
--
--   * versioned schema with forward migrations, so an upgrade is a migration
--     rather than a repair;
--   * non-destructive repair, fixing the smallest broken unit and never
--     silently discarding user data;
--   * saying what was repaired and what, if anything, was lost.
--
-- The distinction that makes this tractable: a *migration* is a known change
-- between two known versions and can be written precisely. A *repair* is
-- recovery from data that should not exist at all -- a truncated write, a
-- botched hand-edit -- and can only ever be best-effort.

local ADDON, GK = ...
local L = GK.L

local Schema = {}
GK.Schema = Schema

--- Deep copy. Blizzard ships an equivalent, but depending on a Blizzard global
--- by name is how an addon breaks on a patch; the library's is owned (2.5.0,
--- Lib.Store.Copy, shared with the other addons).
local Copy = GK.Lib.Store.Copy

Schema.Copy = Copy

--- Bumped whenever the saved shape changes in a way older data cannot satisfy.
--- A new key with a default is NOT a schema change: repair fills it in.
Schema.VERSION = 37

-- ---------------------------------------------------------------------------
-- Defaults
-- ---------------------------------------------------------------------------
-- This table is the schema. Repair walks it, so a leaf's default also declares
-- its expected type -- there is no second place to keep in sync.
--
-- Defaults are permissive and immediately useful, per P2. They are not
-- cautious placeholders.

Schema.DEFAULTS = {
	schemaVersion = Schema.VERSION,
	addonVersion  = "0.0.0",
	debug         = false,

	-- THE RESTART PROOF'S RECORD (2.9.0, suite plan 1.2.9), written by Core/Init.lua at login and
	-- only recorded: nothing reads it to decide anything until 2.10.0. `loginAt` is the wall clock
	-- of the login that wrote the file (0 = never), `loadedManifest` the stamped files that actually
	-- ran (GK.Loaded), and `tocProbe` what the first moment after login saw: whether it was a
	-- /reload, how many files the baked manifest names, how many ran, and which required ones did
	-- not. It answers whether the client re-reads the .toc file list on /reload. Add-only: a new key
	-- with a default is filled by repair, and no existing data is migrated.
	meta = {
		loginAt = 0,
		loadedManifest = {},
		tocProbe = { at = 0, reload = false, baked = 0, ran = 0, missing = {} },
	},

	-- Pipeline. Whisper everyone by default; inviting is one obvious toggle.
	pipeline = {
		whisperEnabled = true,
		-- One whisper at a time (2.5.7): the next waits until the last is
		-- confirmed sent, or the player is reported offline, or this many
		-- seconds pass (1 to 30). On by default; the guild lead, 2026-11-18:
		-- "i want to prevent hitting the blizzard rate limits", then "make
		-- that a configurable on off setting". Pipeline/Actions.lua, top.
		whisperGate     = true,
		whisperGateWait = 5,
		-- When someone says yes, invite them next (2.5.10). On is how it always
		-- was: the yes goes to the front of the queue and the big button
		-- becomes Invite. Off keeps the button whispering the queue; the yeses
		-- wait behind it, counted on the queue window, until he presses
		-- "Invite them" or the rest of the queue is done. The guild lead,
		-- 2026-11-19: "it interrupts my whispers when someone says sure, and i
		-- might want to keep hispering the queue and wait until i'm done to
		-- invite those who said yes". Pipeline/Queue.lua, Rank.
		yesInviteNext   = true,
		-- One invite at a time (2.7.0). The guild lead, 2026-11-21: "I want to
		-- send them one at a time ... can it detect when I've invited it via
		-- the console and highlight the next one?" The next row is marked at
		-- once; the next /ginvite comes up in the copy box when this one is
		-- answered (joined, declined, ...) or after this many seconds. Off: it
		-- comes up as soon as this one is sent. Pipeline/InviteFlow.lua.
		inviteWaitJoin    = true,
		-- The Msg tick (2.8.1): a click on a row puts it under the big button,
		-- which then whispers it out of order (what the row's Msg button did).
		clickToWhisper    = true,
		-- The "Skip after Info" tick (3.1.0): Info on a row also skips it, once the Info is under way.
		infoThenSkip      = false,
		inviteWaitSeconds = 120,
		inviteEnabled  = false,
		inviteOnReply  = true,
		-- Rotation lives under pipeline, not under `templates`, because
		-- `templates` is the pool itself -- an array -- and hanging a scalar
		-- setting off it would make the shape ambiguous to repair.
		templateRotation = "sequential",
		-- Greeting a new member cannot be automatic: SendChatMessage needs a
		-- hardware event, and a roster update is not one. So a join becomes a
		-- queued action the player confirms with the same press as everything
		-- else, rather than a promise the client would refuse to keep.
		welcomeEnabled = true,
		-- TWO INDEPENDENT SWITCHES, not one three-valued choice.
		--
		-- This was `welcomeChannel`, a string of WHISPER / GUILD / BOTH. That
		-- shape encodes "at least one is on" into the type, which sounds like a
		-- useful invariant and is actually the problem: the two channels are
		-- independent -- the whisper talks TO them, the guild line talks to
		-- everyone else ABOUT them, and they are different messages doing
		-- different jobs (Pipeline/Templates.lua) -- so the control for them is
		-- two checkboxes, and a dropdown of three combinations was a worse
		-- rendering of the same information. Asked for directly.
		--
		-- Both default true for the reason the BOTH default had: whisper-only
		-- was right when a greeting cost a click and saying both cost two. It is
		-- automatic now and costs nothing.
		--
		-- Both off is ALLOWED and is not guarded by an invariant. It means the
		-- same thing as welcomeEnabled = false, and refusing it would make the
		-- second checkbox impossible to untick without touching the first.
		welcomeWhisper = true,
		welcomeGuild   = true,

		-- How the guild-chat line goes (2.5.5), one switch per feature. The
		-- guild lead, 2026-11-16: "can i get something that will just do the
		-- basic welcome? No random thing. ... one at a time? all the other
		-- features can be disabled". The defaults ARE that basic welcome: the
		-- one fixed line below, one person at a time. Random lines and one line
		-- for several joins are there to switch back on; the pools and retired
		-- lines are kept for them.
		welcomeGuildRandom = false,
		welcomeGuildWait   = true,
		welcomeGuildSkip   = true,
		welcomeGuildGroup  = false,
		welcomeGuildLine   = "Welcome, {name}, the {number} person to join {guild}!",
		-- The rest of the guild-chat line's numbers and words, settings since
		-- 2.5.6 (the guild lead, 2026-11-17: "make all that configurable in
		-- addon settings?"). The defaults are what 2.5.5 had built in, so
		-- nothing changes until he moves one.
		--   the wait, shortest and longest, in whole seconds (0 to 120);
		welcomeGuildWaitMin = 5,
		welcomeGuildWaitMax = 20,
		--   what counts as someone else greeting them, comma-separated; a word
		--   matches on its own ("hi" is not "this"), "*" at the end matches
		--   inside other words too, and the joiner's name always counts;
		welcomeGuildGreetings = "welcome*, hi, hello, o/",
		--   and how long, in minutes, someone greeted in guild chat is not
		--   greeted there again (0 to 60).
		welcomeGuildGreetedFor = 5,

		-- Sent by a timer rather than by the next press. The hardware-event
		-- requirement on SendChatMessage covers SAY, YELL and CHANNEL only
		-- (Guides/AddonDevelopment.md §1am); WHISPER and GUILD are free.
		welcomeAuto    = true,
		-- Seconds to wait after the LAST join before greeting, so a burst of
		-- acceptances becomes one announcement rather than four.
		welcomeDelay   = 10,
		-- Who greets when several GuildKeepers run the Welcomer (2026-12-09): ranks at this index and above (0 is the
		-- guild master, 1 the rank under them) take turns; a lower rank greets only when none of them is online
		-- with the Welcomer. Pipeline/Welcome.lua, "ONE GREETER, BY TURN".
		welcomeOfficerRank = 1,

		-- The guild description the queue's Info button and `/gkeeper info`
		-- whisper to someone who asked what the guild is like. The player's own
		-- text, verbatim (2026-11-14), and English in every locale for that
		-- reason. Longer than one whisper on purpose: GK.SplitChat sends it as
		-- several. A new key with a default, so repair fills it into existing
		-- saved data and no migration is needed. Edited on the Info message
		-- page (UI/TemplatesFrame.lua).
		--
		-- 2.4.14 (v25): says what the guild now is -- two guilds of one name and
		-- one crowd, on retail and on Forever, and coming soon to Mists of
		-- Pandaria Classic (the guild lead, 2026-11-16: "i want the thing to say
		-- things about the two guild nature and that we're coming soon to mop").
		-- "Soon", never a date: none was given. Still three whole-sentence
		-- whispers (192, 236 and 114 bytes).
		--
		-- 2.5.9 (v32): ONE WHISPER TO A LINE, each line its own box on the Info
		-- message page and each box capped at one whisper (the guild lead,
		-- 2026-11-19: "this should support multi line template setup that
		-- doesn't allow me to type more than one message will fit"). Stored
		-- as one string with line breaks rather than a list, because repair
		-- (Lib.Store.Reconcile) walks a list default index by index and would
		-- fill this list's third line into a saved description of two. The
		-- three lines are the three whispers 2.5.8 split the same words into.
		infoMessage = "{guild} is a friendly, social guild. We're respectful, mature and active, we help each "
			.. "other out, and casual players are welcome. Ask me anything about us.",

		-- The flyer (2.8.2): what the queue's Flyer button whispers to someone
		-- marked No. The guild lead, 2026-11-21: "well since you said no here
		-- is my flyer ... and it ends in ty, glhf". From his own Info text of
		-- that day (warm, social, raiding, 900+ active, casual welcome); one
		-- whisper, 248 bytes with the longest name.
		flyerMessage = "No worries, {name}! If you ever change your mind, {guild} is a friendly, social guild "
			.. "and you're always welcome. Whisper me anytime.",

		-- The second welcome message (2.4.13): sent after every greeting, on the
		-- same channel, once the greeting has gone (Pipeline/Actions.lua,
		-- Actions.SendInOrder). The guild lead, 2026-11-15: "the first is the
		-- random thing, and the second are the guild rules and the discord
		-- link". The five rules are the guild's own (Forever/CHARACTER.md,
		-- Retail/GuildHall/voice/10-guild.md) and the invite is the one in its
		-- public message of the day. English in every locale, like the Info
		-- message: it is the guild's text, not the addon's. "" turns it off.
		-- Edited on the Welcome messages page (UI/TemplatesFrame.lua).
		--
		-- 2.4.14 (v25): one sentence more, between the rules and the Discord,
		-- for the two guilds and Mists of Pandaria Classic. It goes HERE, and in
		-- the Info message, rather than in the cold hellos: a new member has
		-- just said yes and is reading what the guild is, while a stranger
		-- deciding whether to reply is best served by the short hellos whose
		-- reply rates were measured (2026-11-15). 223 bytes: still one whisper.
		welcomeFollowup = "Our rules: be respectful, be kind, be active and have fun. Ask in guild chat if you "
			.. "need anything.",

		-- Waiting replies survive a /reload (2.4.12). The queue itself is not
		-- saved (Pipeline/Queue.lua), so until this an open [QUESTION] or
		-- [ACCEPTED] row was lost on every reload. Hours, not days: a reply is
		-- worth answering tonight or tomorrow, and a week-old "what's the guild
		-- like?" is the cold lead the queue deliberately forgets. On by default
		-- with its own checkbox and slider on the options page, beside "Prioritise
		-- people who reply" (UI/Settings.lua).
		restoreReplies    = true,
		restoreReplyHours = 48,

		-- The rest of the queue survives a /reload and a new login too
		-- (2026-12-02, Pipeline/Queue.lua, "The saved queue"). The guild lead:
		-- "Persist the working queue across /reload & logins ... with an
		-- optional toggle and optional TTL". On, because he asked for it.
		-- 24 hours: a /reload, a logout for the night and the next day's
		-- session all keep it, and a week-old /who hit (likely offline,
		-- likely guilded by now) does not come back. 0 keeps a row until he
		-- acts on it or skips it.
		persistQueue      = true,
		persistQueueHours = 24,
	},

	-- Scan. Default is to find everyone.
	scan = {
		minLevel        = 1,
		-- 0 means "follow the client's level cap". A pinned number here was a
		-- bug once already: the cap moves every expansion, and a stale one
		-- silently hides the band where most players are.
		maxLevel        = 0,
		unguildedOnly   = true,
		resultCap       = 50,
		-- How far under the result cap a merged pair must sit before two
		-- ranges are rejoined. Below 1.0 by necessity: merging the moment a
		-- pair merely fits would re-create the state that caused the split and
		-- thrash forever, spending a click each way.
		mergeHeadroom   = 1.0,
		-- DISCOVERED level ranges, per class. Seeded as one range covering
		-- everything and split whenever a query comes back at the result cap,
		-- so the partition converges on the realm's actual population instead
		-- of a layout guessed in advance.
		-- "adaptive" or "manual". Adaptive is the default because it needs no
		-- setup and adapts to a realm that fills up on a Friday night; manual
		-- is for an operator who knows their realm and would rather say so.
		bandMode = "adaptive",
		-- The order the class x level-band grid is searched in. "class" goes
		-- up through every band of one class before the next class (the only
		-- order there was until 2026-11-14); "level" goes across every class
		-- in one level band before the next band. The player: "in the
		-- brackets i want to be able to invite horizontally."
		order = "class",
		-- Whether a single level still full at the result cap is asked again
		-- one race at a time, and a race still full one zone at a time
		-- (Scheduler.lua, "Draining"). On by default: it is the only way to see
		-- everyone on a crowded level. Off, a full single level is one query and
		-- the sweep moves on. The guild lead, 2026-11-30: "now the searching
		-- uses zone and stuff inside a level and i want that optional. an
		-- option i can turn on and off." A box on the Searching page.
		splitFullLevels = true,
		-- Used only in manual mode. Empty means "fall back to one range
		-- covering everything" rather than "search nothing" -- an empty list is
		-- much more likely to be a half-finished edit than an instruction to
		-- stop.
		manualBands = {},
		-- The pattern Make bands last used (2.5.8): from, to, and how many
		-- levels each band holds. 0 for `from` is the search window's bottom
		-- and 0 for `to` the level cap, so the first offer follows both.
		bandPattern = { from = 0, to = 0, every = 5 },
		-- Whether the standard level bands have been offered to this file (2026-12-09, Groups.SettleBands). The
		-- guild lead, 9 Dec: "level bands shouldn't push but a standard default should exist. everything should be
		-- plug and play." False on a fresh install and on every older file (Reconcile fills it), so the first load
		-- gives anyone without a band list of their own the standard bands (one per level, 1 to the cap, all on,
		-- Use level bands ticked), then sets it: an edit after that is the player's own and is never put back.
		-- Add-only, no version bump: the release before keeps an unknown key and still loads the file.
		bandsSettled = false,
		partitions = {},
		-- Evidence about the server, not a setting: whether `totalNumWhos`
		-- reports a true total or is capped alongside `numWhos` (D-5/G-13).
		-- Persisted because the decisive observation is rare and a session is
		-- short. Filled by ordinary queries; nothing has to be run to collect
		-- it.
		whoTotals = { filledCap = 0, totalExceeded = 0, highestTotal = 0,
		              totalDiffered = 0 },
	},

	-- Scheduler. §5.4.
	--
	-- `enabled` is GONE. It chose between weighted selection and a plain sweep,
	-- and selection is a plain rotation now, so the toggle had one position.
	-- Everything below still governs the MEASUREMENTS the Results panel reports
	-- -- they are recorded and shown, and no longer choose. See Scheduler.lua.
	scheduler = {
		freshYieldWindow   = 10,
		conversionPriorA   = 1.0,
		conversionPriorB   = 19.0,
		yieldRecovery      = 0.5,
		timeBucketsEnabled = true,
		shrinkageStrength  = 20.0,
	},

	-- Ledger. REQUIREMENTS §9. Cap is deliberately high.
	ledger = {
		-- Two thresholds, not one. detailEntries is where the *story* starts
		-- being shed; maxEntries is where *identity* does. Separate numbers
		-- because they are separate losses -- see Data/Ledger.lua.
		detailEntries     = 5000,
		maxEntries        = 50000,
		recontactDays     = 30,
		recontactEnabled  = true,
		presenceAware     = true,
		-- People removed from the guild and people who left it (2026-12-04, Data/Departures.lua). The guild
		-- lead, 2026-12-04: "take all recommendations": a removed person is never approached again by
		-- Recruiting (kickBlockDays 0 is for good; a number lets the block end), and someone who left is not
		-- approached for quitCooldownDays (0 is off). Add-only: new keys with defaults, filled by repair, so the
		-- schema version is unchanged and the release before still loads the file.
		kickBlock         = true,
		kickBlockDays     = 0,
		quitCooldownDays  = 90,
	},

	-- Tracking. REQUIREMENTS §8.
	tracking = {
		retentionEnabled  = true,
		-- Recognise a flat "no thanks" and stop offering to invite them. The
		-- only place this addon reads what anybody wrote, and it reads it to
		-- decide whether to act rather than to score anything.
		detectRefusals    = true,
		-- Where "left quickly" ends and "settled in" begins. Days, and
		-- fractional on purpose: a guild that cares about the first evening can
		-- set 0.25 without a separate unit.
		retention_day     = 1,
		retention_week    = 7,
		retention_month   = 30,

		-- What the server said when an invite failed, counted by global-string
		-- NAME so the record survives a language change. Empty is the expected
		-- state; anything in here is the answer to G-7.
		inviteErrors      = {},
	},

	-- Roster management. Tenure, inactivity, and the three rank actions.
	--
	-- ALL THREE DEFAULT OFF, and that is a deliberate departure from P2, which
	-- asks for defaults that are permissive and immediately useful rather than
	-- cautious placeholders. P2 is about who gets SPOKEN TO. A wrong whisper
	-- costs somebody four seconds. These settings decide who gets REMOVED FROM
	-- A GUILD, which cannot be undone by the person who did it, and on the day
	-- the feature ships every member of an established guild carries a `since`
	-- floor rather than a join date (Roster/Census.lua). A permissive default
	-- here would arm a kick list against dates the addon had just invented.
	--
	-- The thresholds are useful the moment they are switched on; the switch is
	-- what the operator has to reach for.
	roster = {
		promoteEnabled          = false,
		promoteAfterDays        = 30,
		-- Promotion needs the member to be ACTIVE as well as long-serving. A
		-- rule on tenure alone promotes the people who left.
		promoteActiveWithinDays = 14,

		demoteEnabled           = false,
		demoteAfterDays         = 60,

		kickEnabled             = false,
		kickAfterDays           = 120,
		-- Nobody is removed inside their first month, whatever else is true.
		-- The recruit who joined last week and has not logged in since is
		-- exactly the person a fresh census knows least about.
		kickGraceDays           = 30,
		-- 0 is no ceiling. A level cap here reads as "prune the abandoned
		-- alts, leave the mains" and is off by default because a guild that
		-- recruits levellers would silently protect nobody.
		kickMaxLevel            = 0,
		-- Seconds between two presses on Promote, Demote and Remove Members
		-- (2.5.20). The guild lead, 2026-11-21: "doing too fast lagged some
		-- other people out": each rank change goes to every member online.
		pressGapSeconds         = 2,
		-- Whose kick exceptions a guildmate's GuildKeeper takes (3.1.0-build.6, Core/ExceptionSync.lua): ranks 0 to this
		-- index (0 = Guild Master, 1 = the rank below). Add-only; the schema version is unchanged.
		trustRank               = 1,

		-- A note tag that exempts its bearer from everything. Seeded with a
		-- word rather than left empty: an empty tag matches nothing, and an
		-- operator who has not discovered this setting yet still has a way to
		-- protect somebody that they might plausibly guess.
		keepTag                 = "keep",
		scanOfficerNotes        = true,
		-- A letter or a whisper to this character asking not to be kicked (away, vacation, hospital) adds a timed
		-- kick exception for each guild member it names (2026-12-08, Roster/LeaveRequests.lua). Add-only; the schema
		-- version is unchanged.
		leaveRequests           = true,
	},

	-- Interface. Every surface individually toggleable, per P1.
	ui = {
		-- The member lists' sorts (2.5.18, "all of these should be sortable").
		sortDemote     = "rank:asc",
		sortRemove     = "rank:asc",
		sortPromote    = "rank:asc",
		-- The member pages' filters (2.8.3); none to start.
		filterDemote   = "",
		filterRemove   = "",
		filterPromote  = "",
		sortStandings  = "",
		minimapButton  = true,
		ticker         = true,
		tickerNext     = true,
		tickerTotals   = false,
		soundOnReply   = false,
		minimapAngle   = 200,
		queueWidth     = 560,
		queueRows      = 8,
		-- Where the queue window was dragged: "TOPLEFT,TOPLEFT,x,y", "" for its default place.
		queuePosition  = "",
		-- The whisper window's text size, + and - (2.8.1); 0 is the game's own.
		whisperFontSize = 0,
		-- Floating Roster window position & optional toggle button (3.1.0, add-only scalars).
		rosterPosition  = "",
		rosterButton    = "auto",
		rosterButtonPos = "",
		-- Where the recruiting bar was dragged (3.1.0-build.6); "" is its old place, the middle a little below centre.
		tickerPos       = "",
		-- where the whisper window was dragged, "POINT,RELPOINT,X,Y" (22 Dec 2026)
		whisperPos      = "",
	},

	-- The guild lead setting (2026-12-21, Data/Lead.lua): `on` switches on capability "lead" when the store loads (every
	-- feature and the guild lead's pages), account-wide, from the Interface page. `discordInvite` is the guild's invite
	-- for the About page and the MOTD's {discord}; `wordings` the guild's earlier texts that the retired GuildKeeper_GM
	-- set on the schema; `moved` when each of those was carried from that folder (0: never), the kick exceptions per
	-- guild. Add-only, no version bump: an older release keeps the unknown key.
	lead = {
		on = false,
		discordInvite = "",
		wordings = {},
		moved = { lead = 0, invite = 0, wordings = 0, exceptions = {} },
	},

	-- The guild's message of the day, changed once a day (2.5.12,
	-- Roster/Motd.lua). The guild lead, 2026-11-20: "i need a motd that will
	-- update every day somehow". ON since 2.5.14: his standing decision, 2026-11-20
	-- 19:09, "it can be fully automatic nothing needed from me"; the switch is on its page. One message to
	-- a line, as the Info message keeps one whisper to a line (a list default
	-- would be refilled entry by entry by repair). The starter lines are in the
	-- guild's voice, from his own Info message (2026-11-20).
	motd = {
		enabled = true,
		order   = "sequential",
		discord = "",
		lines   = "Welcome to the guild! Be respectful, be kind and have fun.\n"
			.. "Happy {weekday}! {members} of us in the guild and {joined} new this week. Say hi to the new faces in guild chat.\n"
			.. "Need a group, a hand with a quest or a crafter? Ask in guild chat, we like helping each other.\n"
			.. "{weekday}, {date}. Raiders and casual players are both at home here.",
	},

	-- The gold given for the guild bank's first tab (2.5.14, Tracking/GoldLedger.lua;
	-- the GoldLedger addon's GoldLedgerDB until then, copied in by Core/Init.lua).
	-- Account-wide, as GoldLedger kept it. The goal starts at the 100g reported on
	-- the Forever beta, marked unconfirmed, until the guild bank says otherwise.
	goldLedger = {
		entries  = {},
		nextId   = 1,
		seenMail = {},
		goal     = { copper = 1000000, ["source"] = "reported" },
		-- Every letter seen in the mailbox, gold or not (2.10.0): sender,
		-- subject, when first seen. Add-only; the schema version is unchanged.
		letters  = {},
		-- Every deposit the guild bank's logs show, gold and items (2.11.0):
		-- who, what, about when. Add-only; the schema version is unchanged.
		bankDeposits = {},
	},

	-- Per-guild data lives under its own key so §9.1's partitioning is
	-- structural rather than a convention that has to be remembered.
	guilds = {},

	-- The recruiting queue as it was at the last logout (2026-12-02). Add-only, like
	-- meta above: a new key with a default, so the schema version is unchanged and the
	-- release before still loads the file (it keeps unknown keys). Its shape is checked at
	-- every load (Schema.RepairSavedQueues):
	-- savedQueues[guildKey][characterKey] = { savedAt, rows = { ... }, preferred }.
	-- Not in the guild's bucket: the bucket is the guild's shared record, and a
	-- queue is one character's working set (Pipeline/Queue.lua, "The saved queue").
	savedQueues = {},

	-- The courier sync (3.2.0, Core/SyncCatalog.lua). Add-only like savedQueues: { prefs = the Sync screen's boxes,
	-- guilds = { [guildKey] = { topics, clock, applied } } }, its shape checked where it is read (Sync.Saved).
	courier = {},

	-- The sync log (2026-12-09, Core/SyncLog.lua). Add-only like courier: { keep = the "Keep logging" box, tail = the
	-- newest entries at logout }, its shape checked where it is read (SyncLog.Load).
	syncLog = {},

	-- Trim options (2026-12-06, Data/Trim.lua and the Data page). Add-only like savedQueues. Each is days or entries,
	-- 0 for no limit. Contacts are never trimmed inside the recontact window nor when their door is closed; the
	-- guild's chat has its own two (GuildKeeperChat.settings). trimPushed holds the guild lead's recommended limits
	-- (a push or a setup string), each a ceiling over the person's own; trimLast says what the last trim removed.
	trim = {
		contactsDays = 90,
		departedDays = 365,
		departedMax  = 1500,
		infoDays     = 180,
	},
	trimPushed = {},

	-- The "what's new" window (2026-12-08, Core/WhatsNew.lua). Add-only like courier: addon folder -> the version whose
	-- notes this account has seen (Got it or the X). Per account, so each update is shown once, not once per character.
	whatsNew = {},

	-- Shared across guilds, per §9.1: templates are a pool with optional
	-- tagging, and scheduler learning is one realm-wide pool.
	templates = {},
	stats = {},

	-- Seeded once, not defaulted. A user who deletes every template means it;
	-- refilling the pool from defaults on the next login would be the addon
	-- overruling them.
	templatesSeeded = false,
	welcomeTemplates = {},
	welcomeSeeded = false,

	-- Greetings switched off but kept: never sent, shown greyed under their
	-- pool on the Welcome messages page, and ticked back on from there. By
	-- channel ("GUILD", "GROUP"). The guild lead, 2026-11-16, about the old
	-- guild-chat lines: "keep the old stuff too I guess, at least in notes, but
	-- disabled? I don't want to lose them" (2.5.2, v26).
	welcomeRetired = {},

	-- Chat monitoring. Keywords are language-specific and cannot be derived
	-- from any API, so they seed in enUS and are user-editable.
	chatWatchEnabled = true,
	chatKeywords = {},
	chatKeywordsSeeded = false,
	templateRotationCursor = 0,
	schedulerState = {},
}

-- ---------------------------------------------------------------------------
-- Migrations
-- ---------------------------------------------------------------------------
-- Keyed by the version being migrated FROM. Each returns the data one version
-- newer. Absent entries are an error rather than a silent skip.

--- Pool field -> the flag that makes Templates:OnInit refill it.
---
--- Both have to go together: clearing the pool alone leaves it empty, because
--- seeding is tracked by a flag rather than by emptiness on purpose -- someone
--- who deletes every greeting means it.
local FLAG_FOR = {
	welcomeTemplates      = "welcomeSeeded",
	welcomeGuildTemplates = "welcomeGuildSeeded",
	welcomeGroupTemplates = "welcomeGroupSeeded",
}

--- v13 -> v14's wording map: every seed text v13 shipped that v14 rewords,
--- keyed by the old text, by pool. Module-level so the tests can check that it
--- lands on exactly the current seeds; see the migration for the rules.
local REWORDED_V14 = {
	templates = {
		["Hey {name}, we're recruiting for {guild} — friendly guild, active most nights. Interested?"] =
			"Hey {name}, I'm recruiting for {guild}. It's a casual, social guild and nothing is required of you. Want an invite?",
		["Hi {name}! {guild} is looking for more people to run stuff with. Want an invite?"] =
			"Hi {name}, you're not in a guild, right? {guild} has room if you want one. No raid schedule, no attendance.",
		["Hey {name}, saw you're unguilded — {guild} has room if you're looking. No pressure either way."] =
			"{name}, saw you don't have a guild. {guild} is a chill social one, happy to send an invite if you want it.",
		["Hi {name}, {guild} is recruiting and we'd be happy to have you. Let me know if you want in."] =
			"Hey {name}. If you're after a guild, {guild} is pretty laid back. You'd get the guild perks and nobody tracks your hours. Want in?",
		["Hey {name}, I'm {recruiter} from {guild}. We're looking for a few more people — interested?"] =
			"Hi {name}, {recruiter} here from {guild}. We're a casual guild, and end game stuff is opt in. Want an invite?",
		["Hi {name} — {guild} here. Relaxed group, no attendance requirements. Want an invite?"] =
			"Hey {name}, looking for a guild? {guild} is social first, with no requirements. Saying no is fine too.",
		["Hey {name}, if you're after a guild, {guild} has space. Happy to answer questions first."] =
			"{name}, quick question. Would you want an invite to {guild}? Casual and low key.",
		["Hi {name}! We run things most evenings in {guild} and could use more. Want in?"] =
			"Hi {name}. Not sure if you're looking, but {guild} has space. Alts are welcome too.",
		["Hey {name}, no sales pitch — {guild} is a decent group looking for more. Yes or no is fine."] =
			"Hey {name}, {guild} is a relaxed guild, no schedule and no spreadsheet. Want an invite? A no is fine.",
		["Hi {name}, {guild} is recruiting. If it's not for you no worries at all, just thought I'd ask."] =
			"Hi {name}, figured I'd ask. Want an invite to {guild}? It's a casual guild for people who'd rather not play alone.",
	},
	welcomeTemplates = {
		["Welcome to {guild}, {name}! I'm {recruiter}, the one who invited you, so I'm your person for anything confusing."] =
			"Welcome to {guild}, {name}. I'm {recruiter}, I sent the invite, so ask me about anything that doesn't make sense.",
		["Glad you're here, {name}. Easiest way in: say hi in guild chat. That's all it takes."] =
			"Glad you're here, {name}. Easiest way in is a hello in guild chat.",
		["Welcome aboard, {name}! No attendance, no requirements, nothing to sign up for. Just play."] =
			"Welcome, {name}. No attendance, no requirements, nothing to sign up for. Just play.",
		["Hey {name}, welcome to {guild}. If you ever want a group for something, ask in guild chat, someone usually bites."] =
			"Hey {name}, welcome to {guild}. If you want a group for something, ask in guild chat and see who's around.",
		["{name}! Good to have you. Ask me anything, even the obvious stuff, everyone here was new once."] =
			"{name}, good to have you. Ask me anything, even the obvious stuff. Everyone here was new once.",
		["Welcome, {name}. I'm {recruiter}. If guild chat is quiet, whisper me instead, I'd rather you asked than wondered."] =
			"Welcome, {name}. I'm {recruiter}. If guild chat is quiet, whisper me instead. I'd rather you asked.",
		["Welcome to {guild}, {name}. One thing that helps: say hello, so people can put a name to you."] =
			"Welcome to {guild}, {name}. When you get a sec, say hello in chat so people can put a name to you.",
		["Hey {name}, you're in. Nothing you need to do right now, but guild chat is the place when you want company."] =
			"Hey {name}, you're in. Nothing you need to do right now. Guild chat is there when you want company.",
		["Welcome {name}! We were genuinely looking for more people, so your timing is good."] =
			"Welcome {name}. Thanks for taking the invite.",
		["Glad to have you, {name}. Whisper {recruiter}, that's me, if you need anything at all."] =
			"Glad to have you, {name}. If something's confusing, whisper me. I'm {recruiter}.",
		["{name}, welcome. I'm {recruiter} and I read guild chat most evenings, so shout there and I'll see it."] =
			"{name}, welcome. I'm {recruiter}. Ask in guild chat and if I'm on, I'll see it.",
		["Hi {name}. You've got a guild now. Anything you can't find, ask me first and I'll point you at it."] =
			"Hi {name}, you've got a guild now. If you can't find something, ask me and I'll point you at it.",
		["Welcome in, {name}. I'm {recruiter}. Consider this the whisper you can reply to with any question at all."] =
			"Welcome in, {name}. I'm {recruiter}. You can reply to this with any question, however small.",
		["{name}, I'm the one who sent the invite. If something here doesn't make sense, that's on me to explain."] =
			"{name}, I'm the one who sent the invite. If anything here doesn't make sense, ask me.",
		["Hey {name}, {recruiter} here. I'd rather answer a dumb question than have you quietly wonder about it."] =
			"Hey {name}, {recruiter} here. Dumb questions are fine. I'd rather answer one than have you guess.",
		["Welcome, {name}. There's no officer rota, it's mostly just me, so I'm the address for everything."] =
			"Welcome, {name}. If you're not sure who to ask about something, ask me.",
		["{name}, you're in {guild} now. I'm {recruiter} and I'm around most nights if you want anything."] =
			"{name}, you're in {guild} now. I'm {recruiter}. Questions can come straight to me.",
		["Hi {name}, this is {recruiter}, the person behind the invite. Say the word if you need a hand."] =
			"Hi {name}, this is {recruiter}, the one behind the invite. Say the word if you want a hand with something.",
		["Welcome {name}. Easiest thing you can do today: type hello in guild chat. People will answer."] =
			"Welcome {name}. Easiest thing to do today is type hello in guild chat. People answer.",
		["{name}, one small thing and you're properly in: say hi in guild chat so people know you arrived."] =
			"{name}, one small thing. Say hi in guild chat at some point so people know you're here.",
		["Hey {name}, welcome. Guild chat is the whole thing here. Drop a hello in when you get a second."] =
			"Hey {name}, welcome. Guild chat is where most of it happens. Drop a hello in when you get a second.",
		["Welcome to {guild}, {name}. Nobody knows you yet, which one hello in guild chat fixes entirely."] =
			"Welcome to {guild}, {name}. Nobody knows you yet, and one hello in chat fixes that.",
		["{name}, good to have you. Say hello in chat and someone will say it back, that's how it works here."] =
			"{name}, good to have you. Say hello in chat and someone will say it back.",
		["Hi {name}! First move is easy: a hello in guild chat. Everything else can wait."] =
			"Hi {name}. First thing, if you want one, is a hello in guild chat. Everything else can wait.",
		["Welcome {name}. If you want this to feel like a guild rather than a tag, say something in chat tonight."] =
			"Welcome {name}. It starts to feel like a guild once you've said something in chat, even just hi.",
		["{name}, the only thing I'd ask is a hello in guild chat at some point. Nothing else."] =
			"{name}, the only thing I'd ask is a hello in guild chat at some point. That's it.",
		["Hey {name}, welcome aboard. One hello in chat and you'll stop being a name on a list."] =
			"Hey {name}, welcome. One hello in chat and you're more than a name on the roster.",
		["Welcome {name}! Fair warning, we ask nothing of anybody. Turn up when you turn up."] =
			"Welcome {name}. We don't ask much of anybody. Log in when you log in.",
		["Hi {name}, this guild asks very little of anybody. That's deliberate."] =
			"Hi {name}, this guild asks very little of anybody, and that's on purpose.",
		["Hey {name}, nobody is going to check on your item level. Play whatever, whenever."] =
			"Hey {name}, nobody here is going to check your item level. Play whatever you like.",
		["{name}, welcome. You owe this guild nothing, which is the best thing about it."] =
			"{name}, welcome. You don't owe the guild anything. Play the way you like.",
		["Welcome aboard {name}. There's no attendance here. Come and go as you like."] =
			"Welcome {name}. No attendance here, come and go as you like.",
		["Hi {name}! No pressure of any kind here. There's nothing to keep up with."] =
			"Hi {name}. No pressure here, there's nothing to keep up with.",
		["{name}, welcome in. Quiet weeks are fine. Loud weeks are fine. Both happen."] =
			"{name}, welcome in. Quiet weeks are fine, busy weeks are fine.",
		["Welcome {name}. If you want a group for something, just ask in chat, there's usually someone."] =
			"Welcome {name}. If you want a group for something, ask in chat and see who's on.",
		["Hey {name}, if you ever need a body for a dungeon, guild chat is the place. People say yes."] =
			"Hey {name}, if you need one more for a dungeon, try guild chat before the finder.",
		["{name}, welcome. Next time you want company for anything, ask in chat rather than the finder."] =
			"{name}, welcome. Next time you want company for something, ask in guild chat.",
		["Hi {name}! Anything you'd rather not run alone, put it in guild chat and see who's about."] =
			"Hi {name}. Anything you'd rather not run alone, put it in guild chat and see who's around.",
		["Welcome, {name}. The point of this place is not queueing solo. Ask when you want company."] =
			"Welcome, {name}. The point of a guild is not having to queue solo, so ask when you want people.",
		["{name}, good to have you. Delves, dungeons, whatever, ask in chat and somebody usually bites."] =
			"{name}, good to have you. Delves, dungeons, whatever, ask in chat and someone might come along.",
		["Welcome to {guild}, {name}. If you're ever short one for something, we're the short one."] =
			"Welcome to {guild}, {name}. If you're ever one short for something, ask us.",
		["Hey {name}, welcome. Don't run stuff alone out of politeness, just ask."] =
			"Hey {name}, welcome. Don't run stuff alone to be polite, just ask.",
		["{name}, welcome aboard. Ask for a group any time. Worst case nobody's on."] =
			"{name}, welcome. Ask for a group any time. Worst case nobody's on.",
		["Hi {name}, glad you joined. Shout in chat when you want people for something."] =
			"Hi {name}, glad you joined. Ask in chat when you want people for something.",
		["{name}, welcome aboard. Glad you're here."] =
			"{name}, welcome. Glad you're here.",
		["Hey {name}! Welcome in."] =
			"Hey {name}, welcome in.",
		["Welcome to {guild}, {name}. Pleased to have you."] =
			"Welcome to {guild}, {name}. Glad to have you.",
		["Glad to have you, {name}. Welcome to {guild}."] =
			"Glad you said yes, {name}. Welcome to {guild}.",
		["Welcome {name}, nice to have you with us."] =
			"Welcome {name}, nice to have you.",
		["Hi {name}, welcome aboard. Good to have another one."] =
			"Hi {name}, welcome. Good to have one more.",
		["{name}! Welcome. Make yourself at home."] =
			"{name}, welcome. Make yourself at home.",
		["{name}, welcome along."] =
			"Hi {name}, welcome to the guild.",
		["Welcome {name}! Say hi in chat when you're on, people talk back."] =
			"Welcome {name}. Say hi in chat when you're on, people talk back.",
		["Hey {name}, welcome. Fair warning, guild chat gets silly sometimes."] =
			"Hey {name}, welcome. Guild chat can get a little silly, just so you know.",
		["{name}, welcome to {guild}. We're friendly and slightly disorganised, in that order."] =
			"{name}, welcome to {guild}. It's a pretty easygoing bunch.",
		["Hi {name}! Welcome aboard. The people here are the good part."] =
			"Hi {name}, welcome. Hope you like it here.",
		["Welcome {name}. The one rule that matters: be polite in guild chat."] =
			"Welcome {name}. The guild rules are short: be respectful, be mature, be active, be nice.",
		["{name}, welcome. You are now contractually obliged to say hi. That's the only clause."] =
			"{name}, welcome. A hi in chat is all anyone expects.",
		["Hey {name}, welcome in. If it's quiet it's because everyone's in a delve, not because we're dead."] =
			"Hey {name}, welcome in. If chat's quiet, people are probably just busy playing.",
		["Welcome to {guild}, {name}! Low expectations, decent people. It works."] =
			"Welcome to {guild}, {name}. It's a social guild, nothing more serious than that for now.",
		["{name}, welcome. The MOTD has the Discord link if you want it."] =
			"{name}, welcome. There's a guild Discord too, ask me for the link if you want it.",
		["Hi {name}, welcome aboard. Apologies in advance for guild chat."] =
			"Hi {name}, welcome. Chat's casual, jump in whenever.",
		["{name}, welcome to {guild}. It's a social guild first, which means chat matters more than parses."] =
			"{name}, welcome to {guild}. It's a social guild first, so chat matters more than parses.",
		["Welcome {name}. Quick orientation: people here are mostly leveling, so you're not behind anyone."] =
			"Welcome {name}. Lots of people here are still leveling, so you're not behind anyone.",
		["Hey {name}, welcome in. Most of us are still working up to 90, so no rush on anything."] =
			"Hey {name}, welcome in. No rush on anything here, level at your own pace.",
		["Hi {name}! Worth knowing: this is a casual guild that actually means it, not one that says it."] =
			"Hi {name}, welcome. Casual here really does mean casual.",
		["{name}, welcome. We're mid-sized and growing, so there are always new people to run into."] =
			"{name}, welcome. Lots of people here are new too, so don't worry about not knowing anyone.",
		["Welcome to {guild}, {name}. Nobody here cares what you play. Genuinely nobody."] =
			"Welcome to {guild}, {name}. Play whatever class or spec you like, nobody minds.",
		["{name}, welcome aboard. The short version: be decent, the rest sorts itself."] =
			"{name}, welcome. Short version: be decent and the rest takes care of itself.",
		["Hey {name}, welcome. This is a guild for people who'd rather not play alone. That's the whole pitch."] =
			"Hey {name}, welcome. This is a guild for people who'd rather not play alone.",
		["Welcome {name}. To be upfront, there's no serious raid team yet, if that's something you're after."] =
			"Welcome {name}. To be upfront, there's no serious raid team yet, if that's what you're after.",
		["Hi {name}, welcome in. We do dungeons, delves and a lot of talking."] =
			"Hi {name}, welcome. Some people here do end game content, but it's all opt in.",
		["{name}, welcome. Lurking is completely fine, plenty here do."] =
			"{name}, welcome. Lurking is fine, plenty of people do.",
		["Welcome {name}. No need to be chatty, but the door's open if you ever are."] =
			"Welcome {name}. You don't have to be chatty, but you're welcome to be.",
		["Hey {name}, welcome aboard. Read chat, ignore chat, join in, all equally fine."] =
			"Hey {name}, welcome. Read chat, ignore chat, join in, all fine.",
		["Hi {name}! Some people here talk constantly and some never do. Both are welcome."] =
			"Hi {name}. Some people here talk a lot and some never do. Both are fine.",
		["{name}, welcome in. You don't have to perform being social. Just exist here."] =
			"{name}, welcome in. No need to be social if you don't feel like it.",
		["Welcome to {guild}, {name}. If you'd rather just have the perks and the odd group, that's a valid way to be in a guild."] =
			"Welcome to {guild}, {name}. If you mostly want the perks and the odd group, that's a fine way to be in a guild.",
		["Hey {name}, welcome. Nobody will chase you for being quiet."] =
			"Hey {name}, welcome. Nobody's going to chase you for being quiet.",
		["{name}, welcome aboard. What are you playing at the moment?"] =
			"{name}, welcome. What are you playing at the moment?",
		["Hi {name}! Welcome in. Anything you're working on right now?"] =
			"Hi {name}, welcome in. Working on anything right now?",
		["Welcome {name}. Are you playing with anyone, or mostly solo?"] =
			"Welcome {name}. Do you usually play with friends, or mostly solo?",
		["Hey {name}, welcome to {guild}. Is this your main or a fresh start?"] =
			"Hey {name}, welcome to {guild}. Is this your main or a new character?",
		["{name}, glad you're here. Been playing long, or coming back after a while?"] =
			"{name}, glad you're here. Have you played long, or are you coming back after a break?",
		["Hi {name}, welcome aboard. What do you actually enjoy doing in game?"] =
			"Hi {name}, welcome. What do you like doing most in game?",
		["{name}, welcome in. Anything you'd like a guild to help with?"] =
			"{name}, welcome in. Anything you'd want a guild to help with?",
		["Welcome {name}! Are you an evenings person or on at strange hours like me?"] =
			"Welcome {name}. When do you usually get to play?",
		["Hey {name}, welcome. What's the plan, leveling, gearing, or just pottering?"] =
			"Hey {name}, welcome. What's the plan, leveling, gearing, or just poking around?",
		["{name}, welcome to {guild}. Anything you need right now, or are you sorted?"] =
			"{name}, welcome to {guild}. Need anything right now, or are you all set?",
		["{name}, welcome. If you want an invite for an alt later, just ask me."] =
			"{name}, welcome. You can bring your alts in too, just ask me for an invite.",
	},
	welcomeGuildTemplates = {
		["Welcome {name} to {guild}! Say hi, everyone."] =
			"{name} just joined {guild}. Say hi if you're on.",
		["{name} just joined us, someone say hello so {name} knows we're here."] =
			"Someone say hello to {name}, just joined us.",
		["Please welcome {name} to the guild!"] =
			"Please welcome {name} to the guild.",
		["New face: {name} has joined {guild}. Welcome!"] =
			"New member in {guild}: {name}. Welcome.",
		["Everyone say hello to {name}, who just joined us."] =
			"Everyone say hello to {name}, who just joined.",
		["{name} is one of us now, welcome aboard!"] =
			"{name} is in the guild now. Welcome aboard.",
		["Give {name} a warm welcome, just joined {guild}."] =
			"{name} just joined {guild}, say hi if you see this.",
		["{name} just walked in. Say hi!"] =
			"{name} just got here. Say hi.",
		["Welcome {name}! Somebody grab {name} for a run sometime."] =
			"Welcome {name}. If you're grouping up later, {name} might want in.",
		["{name} has joined {guild}. Make some noise, everyone."] =
			"{name} has joined {guild}. A few hellos would be nice.",
		["{name} just joined. Two people say hi and we'll have done our job."] =
			"{name} just joined. A couple of hellos goes a long way.",
		["Welcome {name}! Who's around to say hello?"] =
			"Welcome {name}. Who's around to say hello?",
		["{name} is new here. Anyone on, throw {name} a hello."] =
			"{name} is new here. If you're on, say hi to {name}.",
		["{name} joined a minute ago. Don't let {name} arrive to silence."] =
			"{name} joined a minute ago. Anyone on, say hello.",
		["Welcome aboard {name}! Everyone, say hi."] =
			"Welcome aboard, {name}. Everyone, say hi.",
		["New member: {name}. Hellos in chat please."] =
			"New member: {name}. Hellos in chat, please.",
		["{name}'s in. Everyone say something."] =
			"{name}'s in. Say hi, folks.",
		["Welcome {name}. Who wants to be the first friendly face?"] =
			"Welcome {name}. Who's saying hi first?",
		["Welcome to {guild}, {name}! Anyone about to say a proper hello?"] =
			"Welcome to {guild}, {name}. Anyone around to say hello?",
		["{name} is here. Say hello and make it look like we're alive."] =
			"{name} is here now. A hello from anyone online would be good.",
		["{name} joined {guild} today. Let's not be a quiet guild about it."] =
			"{name} joined {guild} today. Say hi when you see this.",
		["Welcome {name}! Say hi if you're on."] =
			"Welcome {name}. Say hi if you're on.",
		["{name} is new. One hello each, it's not much."] =
			"{name} is new. A quick hello from each of you would be nice.",
		["Everybody, {name} just joined. Make it feel like it."] =
			"Everybody, {name} just joined. Make {name} feel welcome.",
		["{name} has arrived. Welcome {name} in."] =
			"{name} is here. Welcome in, {name}.",
		["{name} just joined. Anyone running something, take {name} along."] =
			"{name} just joined. If you're running something, take {name} along.",
		["Welcome {name}! If you're doing dungeons tonight, there's a new person right here."] =
			"Welcome {name}. If you're doing dungeons today, there's a new person right here.",
		["New member {name}. Anyone got a group going with a spot in it?"] =
			"New member {name}. Anyone have a group going with a spot open?",
		["Welcome {name} to {guild}. Whoever's queueing next, grab {name}."] =
			"Welcome {name} to {guild}. Whoever's queueing next, ask {name} along.",
		["{name} just joined us. Who's up for showing {name} a delve?"] =
			"{name} just joined us. Anyone up for showing {name} a delve?",
		["Welcome aboard {name}! Someone drag {name} into a dungeon this week."] =
			"Welcome aboard, {name}. Somebody take {name} into a dungeon this week.",
		["{name} joined {guild}. First person to group with {name} wins something imaginary."] =
			"{name} joined {guild}. Anyone grouping up soon, ask {name}.",
		["New face {name}. If you need one more for anything, there's your one more."] =
			"New member {name}. If you're one short for something, ask.",
		["Welcome {name}! Anybody got a question {name} could answer, or the other way round?"] =
			"Welcome {name}. If {name} asks something in chat, jump in.",
		["{name} just joined. If {name} is leveling and you know the zones, help out."] =
			"{name} just joined. If {name} asks about leveling, help out if you can.",
		["{name} is new. Anyone who's been here a while, introduce yourself."] =
			"{name} is new. If you've been here a while, say hi and introduce yourself.",
		["{name} joined today. Veterans, this is your moment to seem wise."] =
			"{name} joined today. Anyone who's been around a while, say hello.",
		["Welcome {name}! If you remember being new here, say something."] =
			"Welcome {name}. You all remember being new, so say hi.",
		["New member {name}. Anyone who knows the game well, take this one."] =
			"New member {name}. If {name} has questions, the experienced folks here can help.",
		["{name} has joined us. Questions to the room, not just to me."] =
			"{name} has joined us. {name}, ask questions in here, not just to me.",
		["Please welcome {name}, newest of {guild}."] =
			"Please welcome {name}, the newest in {guild}.",
		["{name} just joined and has excellent taste in guilds, obviously."] =
			"{name} just joined. Say hi when you get a chance.",
		["Welcome {name}! Quick, everyone look busy and friendly."] =
			"Welcome {name}. Hello from me, and hopefully a few more of you.",
		["{name} has joined. Standard procedure: say hi, then argue about specs."] =
			"{name} has joined. Say hi, and maybe ask what {name} plays.",
		["New member {name}. Be on your best behaviour for roughly one minute."] =
			"New member {name}. Give {name} a friendly hello.",
		["Welcome {name}! You've arrived at a guild that mostly talks. Sorry in advance."] =
			"Welcome {name}. Chat's pretty casual here, jump in any time.",
		["{name} joined {guild}. That's another one who can't escape now."] =
			"{name} joined {guild}. Glad to have another one.",
		["Say hi to {name}, who has just made a very reasonable decision."] =
			"Say hi to {name}, who just joined.",
		["{name} is new here. Please don't scare {name} off in the first hour."] =
			"{name} is new here. Say hi, and keep it friendly.",
		["Welcome {name}! Glad to have you, truly."] =
			"Welcome {name}. Glad you're here.",
		["{name} joined us. We are now measurably better."] =
			"{name} joined us. Good to have you, {name}.",
		["Welcome {name}, straight into the deep end of absolutely nothing."] =
			"Welcome {name}. No pressure, just say hi when you're settled.",
		["{name} has joined. Roll call for anyone online."] =
			"{name} has joined. Anyone online, say hi.",
		["Welcome {name} to {guild}! What are you playing?"] =
			"Welcome {name} to {guild}. What are you playing?",
		["{name} just joined. Anyone share a class with {name}?"] =
			"{name} just joined. Anyone else play the same class as {name}?",
		["New member {name}. Someone ask {name} something."] =
			"New member {name}. Someone ask {name} how it's going.",
		["Welcome {name}! Tell us what you're working on."] =
			"Welcome {name}. What are you working on at the moment?",
		["{name} joined today. What's everyone else up to, {name} may as well know."] =
			"{name} joined today. What's everyone up to? {name} may as well know.",
		["Say hi to {name} and say what you're doing, it's more useful than hello."] =
			"Say hi to {name}, and say what you're doing. It's more useful than hello.",
		["Welcome {name}! Anybody else leveling right now? Company's better."] =
			"Welcome {name}. Anyone else leveling right now?",
		["{name} is new. Who's on right now and what for?"] =
			"{name} is new. Who's on right now, and doing what?",
		["Welcome aboard {name}. Anyone doing anything that needs a hand?"] =
			"Welcome aboard, {name}. Anyone doing something that needs a hand?",
		["{name} has joined {guild}. What should {name} know that I always forget to say?"] =
			"{name} has joined {guild}. What should {name} know that I always forget to mention?",
		["Welcome {name}! Best advice anyone's got, in one line?"] =
			"Welcome {name}. Best tip anyone has, in one line?",
		["{name} just joined. Someone tell {name} the good delve."] =
			"{name} just joined. Someone tell {name} which delve is worth doing.",
		["{name} joined {guild} today, our newest member. Welcome!"] =
			"{name} joined {guild} today. Welcome to our newest member.",
		["Welcome {name}! That's us a little bigger than yesterday."] =
			"Welcome {name}. One more in the guild today.",
		["{name} is in. We're up another one."] =
			"{name} is in. That's one more.",
		["Welcome {name}, joining a guild that's grown a lot this month."] =
			"Welcome {name}. You're not the only new one, so you're in good company.",
		["{name} has joined us. Plenty of new people about lately, so you're in good company."] =
			"{name} has joined us. Plenty of other new people here too, so ask around.",
		["Welcome {name}! Another one who won't be running things alone."] =
			"Welcome {name}. One more person to group with.",
		["{name} just joined. That's a lot of us now."] =
			"{name} just joined. Say hi if you've got a second.",
		["Welcome {name}, the newest name on a list that keeps getting longer."] =
			"Welcome {name}, newest on the roster.",
		["{name} is here. Good week for the guild."] =
			"{name} is here. Welcome.",
		["Welcome {name}! Say hi, and someone mention we're friendlier than we look."] =
			"Welcome {name}. Say hi, everyone, and make {name} feel at home.",

		-- SHIPPED BEFORE 2026-10-08, and still in the live guild pool: the pronoun fix
		-- reworded the seeds and had no migration, so 28 of these were never replaced.
		-- Long-bracket strings on purpose: Tests/pronoun-check.py reads quoted strings,
		-- and these are matched in order to be REMOVED. None of them is ever sent.
		[ [[{name} just joined us, someone say hello so they know we're here.]] ] =
			"Someone say hello to {name}, just joined us.",
		[ [[Welcome {name}! Somebody grab them for a run sometime.]] ] =
			"Welcome {name}. If you're grouping up later, {name} might want in.",
		[ [[{name} is new here. Anyone on, throw them a hello.]] ] =
			"{name} is new here. If you're on, say hi to {name}.",
		[ [[{name} joined a minute ago. Don't let them arrive to silence.]] ] =
			"{name} joined a minute ago. Anyone on, say hello.",
		[ [[Welcome to {guild}, {name}! Anyone about to greet them properly?]] ] =
			"Welcome to {guild}, {name}. Anyone around to say hello?",
		[ [[New arrival: {name}. Somebody welcome them.]] ] =
			"New arrival: {name}. Somebody say welcome.",
		[ [[Everybody, {name} just joined. Make them feel it.]] ] =
			"Everybody, {name} just joined. Make {name} feel welcome.",
		[ [[{name} has arrived. Welcome them in.]] ] =
			"{name} is here. Welcome in, {name}.",
		[ [[{name} just joined. Anyone running something, take them along.]] ] =
			"{name} just joined. If you're running something, take {name} along.",
		[ [[{name} joined today. Somebody invite them to something.]] ] =
			"{name} joined today. Somebody invite {name} to something.",
		[ [[New member {name}. Anyone got a group going they can jump into?]] ] =
			"New member {name}. Anyone have a group going with a spot open?",
		[ [[Welcome {name} to {guild}. Whoever's queueing next, grab them.]] ] =
			"Welcome {name} to {guild}. Whoever's queueing next, ask {name} along.",
		[ [[{name} just joined us. Who's up for showing them a delve?]] ] =
			"{name} just joined us. Anyone up for showing {name} a delve?",
		[ [[Welcome aboard {name}! Someone drag them into a dungeon this week.]] ] =
			"Welcome aboard, {name}. Somebody take {name} into a dungeon this week.",
		[ [[{name} joined {guild}. First person to group with them wins something imaginary.]] ] =
			"{name} joined {guild}. Anyone grouping up soon, ask {name}.",
		[ [[Welcome {name}! Anybody got questions they can answer, or the other way round?]] ] =
			"Welcome {name}. If {name} asks something in chat, jump in.",
		[ [[{name} just joined. If they're leveling and you know the zones, help them out.]] ] =
			"{name} just joined. If {name} asks about leveling, help out if you can.",
		[ [[Welcome {name} to the guild. If they ask anything, please answer, I'm not always on.]] ] =
			"Welcome {name} to the guild. If {name} asks anything, please answer, I'm not always on.",
		[ [[{name} is new here. Please don't scare them off in the first hour.]] ] =
			"{name} is new here. Say hi, and keep it friendly.",
		[ [[{name} just joined. Anyone share a class with them?]] ] =
			"{name} just joined. Anyone else play the same class as {name}?",
		[ [[New member {name}. Someone ask them something.]] ] =
			"New member {name}. Someone ask {name} how it's going.",
		[ [[{name} joined today. What's everyone else up to, they may as well know.]] ] =
			"{name} joined today. What's everyone up to? {name} may as well know.",
		[ [[Say hi to {name} and tell them what you're doing, it's more useful than hello.]] ] =
			"Say hi to {name}, and say what you're doing. It's more useful than hello.",
		[ [[Welcome aboard {name}. Anyone doing anything they need a hand with?]] ] =
			"Welcome aboard, {name}. Anyone doing something that needs a hand?",
		[ [[{name} has joined {guild}. What should they know that I always forget to say?]] ] =
			"{name} has joined {guild}. What should {name} know that I always forget to mention?",
		[ [[{name} just joined. Someone tell them the good delve.]] ] =
			"{name} just joined. Someone tell {name} which delve is worth doing.",
		[ [[Welcome {name}! Say hi, and someone tell them we're friendlier than we look.]] ] =
			"Welcome {name}. Say hi, everyone, and make {name} feel at home.",
		[ [[{name} has joined the guild. Make them welcome.]] ] =
			"{name} has joined the guild. Make {name} welcome.",
	},
	welcomeGroupTemplates = {
		["Welcome {names} to {guild}!"] =
			"Welcome to {guild}, {names}.",
		["Say hi to {names}, all just joined us."] =
			"Say hi to {names}, they all just joined.",
		["{names} have joined {guild}. Welcome, all of you!"] =
			"{names} have joined {guild}. Welcome, all of you.",
		["Please welcome our {count} newest members: {names}!"] =
			"Please welcome our {count} newest members: {names}.",
		["Busy day, {names} all joined us. Welcome!"] =
			"{names} all joined today. Welcome.",
		["{count} new faces today: {names}. Welcome aboard, everyone."] =
			"{count} new people today: {names}. Welcome aboard.",
		["Big welcome to {names}, glad to have you all."] =
			"Welcome {names}, glad to have you all.",
		["{names} are with us now. Say hi, everyone!"] =
			"{names} are with us now. Say hi, everyone.",
		["We picked up {count} new members today: {names}. Welcome!"] =
			"We picked up {count} new members today: {names}. Welcome.",
		["{count} at once: {names}. Welcome, all of you."] =
			"{count} joined at once: {names}. Welcome.",
		["Welcome {names}! That's {count} in one go."] =
			"Welcome {names}. That's {count} at once.",
		["{names} just joined. {count} hellos needed, please."] =
			"{names} just joined, {count} of them. Say hi if you're on.",
		["Good haul today: {names}. Welcome to {guild}."] =
			"New today: {names}. Welcome to {guild}.",
		["Welcome aboard {names}. All {count} of you."] =
			"Welcome aboard, {names}. All {count} of you.",
		["{names} all joined within the hour. Welcome!"] =
			"{names} all joined just now. Welcome.",
		["That's {count} new members: {names}. Make some room."] =
			"That's {count} new members: {names}. Welcome in.",
		["{names} have arrived. Welcome, the lot of you."] =
			"{names} have arrived. Welcome, everyone.",
		["Busy one today. {names} are all new. Say hello."] =
			"{names} are all new. Say hello.",
		["Welcome {names} to {guild}! Someone say hi to each of them, not just the first one."] =
			"Welcome {names} to {guild}. Say hi to each of them, not just the first one.",
		["{names} just joined. {count} people, so {count} hellos if you're feeling generous."] =
			"{names} just joined. That's {count} people to say hi to.",
		["Say hello to {names}. Try to get all the names in, they're all new."] =
			"Say hello to {names}. All new, so try to get everyone's name in.",
		["{count} joined today: {names}. Nobody gets skipped."] =
			"{count} joined today: {names}. Say hi to all of them.",
		["Welcome {names}! Greet whichever one you recognise least."] =
			"Welcome {names}. A hello for each would be nice.",
		["{names} are new. If you're on, pick one and say hi properly."] =
			"{names} are new. If you're on, say hi to one of them.",
		["{names} have joined us. {count} new people is a lot to arrive into silence."] =
			"{names} have joined us. {count} new people, so a few hellos would be good.",
		["Say hi to {names}, all new today. Make it look busy in here."] =
			"Say hi to {names}, all new today.",
		["{count} newcomers: {names}. Chat, do your thing."] =
			"{count} newcomers: {names}. Anyone on, say hi.",
		["Welcome {names}! That's {count} more bodies for dungeons."] =
			"Welcome {names}. That's {count} more people for dungeons.",
		["{names} are new. If you need a group tonight, the guild just got bigger."] =
			"{names} are new. If you need a group, there are more of us now.",
		["{count} new members today: {names}. Somebody form a group out of this."] =
			"{count} new members today: {names}. Anyone want to get a group going with them?",
		["Welcome {names}! Good time to get a dungeon group going."] =
			"Welcome {names}. Anyone want to start a dungeon group?",
		["{names} have joined. Whoever's queueing, there's no excuse to go alone."] =
			"{names} have joined. If you're queueing, ask them first.",
		["Welcome {names} to {guild}. Take one each into something."] =
			"Welcome {names} to {guild}. If you're running something, bring one along.",
		["{count} joined: {names}. Someone start a group."] =
			"{count} joined: {names}. Someone could start a group.",
		["{names} are in. Somebody organise something, we clearly have the numbers."] =
			"{names} are in. If anyone's organizing something, there are new people to ask.",
		["Welcome {names}!"] =
			"Welcome, {names}.",
		["{count} people joined at once and I'm not complaining. Welcome {names}!"] =
			"{count} people joined at once. Welcome {names}.",
		["{names} all turned up together. Suspicious. Welcome anyway."] =
			"{names} all joined together. Welcome, all of you.",
		["Welcome {names}! The guild grew by {count} while I was making tea."] =
			"Welcome {names}. The guild grew by {count} just now.",
		["{names} have joined. That's {count} more people to blame things on."] =
			"{names} have joined. That's {count} more people in chat.",
		["{count} at once: {names}. Somebody's been recruiting."] =
			"{count} at once: {names}. Welcome in.",
		["Welcome {names}! Chat's about to get louder and that's the point."] =
			"Welcome {names}. Say hi in chat whenever you like.",
		["{names} just joined. We are officially a crowd now."] =
			"{names} just joined. Welcome.",
		["Welcome to {guild}, {names}. {count} new and not one of you has to do anything."] =
			"Welcome to {guild}, {names}. That's {count} of you, and none of you have to do anything.",
		["{names} are in. Welcome, all of you!"] =
			"{names} are in. Welcome, all.",
		["{count} new members: {names}. Please form an orderly hello."] =
			"{count} new members: {names}. Say hi.",
		["Welcome {names} to {guild}! What's everyone playing?"] =
			"Welcome {names} to {guild}. What's everyone playing?",
		["{count} new today: {names}. Anyone sharing a class with one of them?"] =
			"{count} new today: {names}. Anyone play the same class as one of them?",
		["Welcome {names}! Tell us what you're all working on."] =
			"Welcome {names}. What are you all working on?",
		["Welcome {names}! Who else is on right now?"] =
			"Welcome {names}. Who else is on right now?",
		["Welcome {names}! Best tip anyone has, one line each."] =
			"Welcome {names}. Anyone have a good tip for them?",
		["{names} are here. Somebody tell them the good delve."] =
			"{names} are here. Someone tell them which delves are worth it.",
		["{count} people joined today: {names}. Good day for the guild."] =
			"{count} people joined today: {names}. Welcome.",
		["{names} have joined us. We keep growing, which is nice."] =
			"{names} have joined us. Glad to have you.",
		["Welcome {names}! Another {count} who won't be playing alone."] =
			"Welcome {names}. That's {count} more people to group with.",
		["{names} joined within an hour of each other. Welcome, all of you."] =
			"{names} joined at about the same time. Welcome, all of you.",
		["Welcome {names}. That's a good week's worth in one go."] =
			"Welcome {names}. That's a lot of new people at once.",
		["{names} are our newest. Plenty of new faces lately, so you're in company."] =
			"{names} are our newest. You're not the only new ones, so you're in good company.",
		["Welcome {names}! The guild's a lot bigger than it was a month ago."] =
			"Welcome {names}. Glad you're all here.",
		["Welcome {names}, glad to have the lot of you."] =
			"Welcome {names}, glad to have all of you.",
		["{count} new members just landed: {names}."] =
			"{count} new members just joined: {names}.",
		["{names} have joined the guild. Hellos please."] =
			"{names} have joined the guild. Hellos, please.",
		["Welcome in, {names}. Chat's yours."] =
			"Welcome in, {names}. Jump into chat whenever.",
		["{names} are new here. Be nice."] =
			"{names} are new here. Say hi.",
		["Welcome {names}! Good to have you all."] =
			"Welcome {names}. Good to have you all.",
		["{names} just arrived. Make room."] =
			"{names} just arrived. Welcome.",
		["{count} new: {names}. Everyone say something."] =
			"{count} new: {names}. Everyone say hi.",
		["Welcome {names} to {guild}. All of you at once, which is the good way."] =
			"Welcome {names} to {guild}. All of you at once.",
		["{count} newcomers today: {names}. Welcome!"] =
			"{count} newcomers today: {names}. Welcome.",
		["Welcome {names}! {count} at a time is a good problem."] =
			"Welcome {names}. {count} new people in one go.",
	},
}

Schema.REWORDED_V14 = REWORDED_V14

--- v14 -> v15's wording map, the warmth pass: every seed text v14 shipped that
--- v15 rewords, keyed by the v14 text. Same shape and rules as REWORDED_V14.
local REWORDED_V15 = {
	templates = {
		["Hey {name}, I'm recruiting for {guild}. It's a casual, social guild and nothing is required of you. Want an invite?"] =
			"Hey {name}, I'm recruiting for {guild}, a casual, social guild. We'd love to have you. Want an invite?",
		["Hi {name}, you're not in a guild, right? {guild} has room if you want one. No raid schedule, no attendance."] =
			"Hi {name}! Looks like you're between guilds. {guild} has room and it's a friendly, easygoing bunch. Want to join us?",
		["{name}, saw you don't have a guild. {guild} is a chill social one, happy to send an invite if you want it."] =
			"{name}, saw you don't have a guild yet. {guild} is a chill social one and you'd be welcome. Can I send an invite?",
		["Hey {name}. If you're after a guild, {guild} is pretty laid back. You'd get the guild perks and nobody tracks your hours. Want in?"] =
			"Hey {name}. If you're looking for a guild, {guild} is pretty laid back and you'd get the guild perks too. Want to come along?",
		["Hi {name}, {recruiter} here from {guild}. We're a casual guild, and end game stuff is opt in. Want an invite?"] =
			"Hi {name}, {recruiter} here from {guild}. We're a casual guild and end game stuff is opt in. Would you like an invite?",
		["Hey {name}, looking for a guild? {guild} is social first, with no requirements. Saying no is fine too."] =
			"Hey {name}, looking for a guild? {guild} is social first and happy to have new people. No worries if not.",
		["{name}, quick question. Would you want an invite to {guild}? Casual and low key."] =
			"{name}, quick question. Would you like an invite to {guild}? It's casual and friendly.",
		["Hi {name}. Not sure if you're looking, but {guild} has space. Alts are welcome too."] =
			"Hi {name}. Not sure if you're looking, but {guild} has space and your alts are welcome too.",
		["Hey {name}, {guild} is a relaxed guild, no schedule and no spreadsheet. Want an invite? A no is fine."] =
			"Hey {name}, {guild} is a relaxed guild with no schedule or spreadsheet, just people playing. Want to join? No worries if not.",
	},
	welcomeTemplates = {
		["Welcome to {guild}, {name}. I'm {recruiter}, I sent the invite, so ask me about anything that doesn't make sense."] =
			"Welcome to {guild}, {name}! I'm {recruiter}, the one who sent the invite. Whisper me any time something doesn't make sense.",
		["Glad you're here, {name}. Easiest way in is a hello in guild chat."] =
			"Glad you're here, {name}. Say hi in guild chat whenever you like, people are friendly.",
		["Welcome, {name}. No attendance, no requirements, nothing to sign up for. Just play."] =
			"Welcome, {name}! No attendance or signups here, just play and enjoy it.",
		["Hey {name}, welcome to {guild}. If you want a group for something, ask in guild chat and see who's around."] =
			"Hey {name}, welcome to {guild}. Whenever you'd like a group for something, ask in guild chat and see who's around.",
		["Welcome, {name}. I'm {recruiter}. If guild chat is quiet, whisper me instead. I'd rather you asked."] =
			"Welcome, {name}. I'm {recruiter}. If guild chat is quiet, whisper me instead. I'm happy to help.",
		["Welcome to {guild}, {name}. When you get a sec, say hello in chat so people can put a name to you."] =
			"Welcome to {guild}, {name}. Say hello in chat when you get a sec, people will be glad to meet you.",
		["Hey {name}, you're in. Nothing you need to do right now. Guild chat is there when you want company."] =
			"Hey {name}, you're in! Settle in at your own pace, and guild chat is there whenever you want company.",
		["Welcome {name}. Thanks for taking the invite."] =
			"Welcome {name}. Thanks for taking the invite, really glad you did.",
		["Glad to have you, {name}. If something's confusing, whisper me. I'm {recruiter}."] =
			"Glad to have you, {name}! If something's confusing, whisper me. I'm {recruiter}.",
		["{name}, welcome. I'm {recruiter}. Ask in guild chat and if I'm on, I'll see it."] =
			"{name}, welcome! I'm {recruiter}. Ask anything in guild chat and if I'm on, I'll jump in.",
		["Hi {name}, you've got a guild now. If you can't find something, ask me and I'll point you at it."] =
			"Hi {name}, welcome to the guild! If you can't find something, ask me and I'll point you to it.",
		["Welcome in, {name}. I'm {recruiter}. You can reply to this with any question, however small."] =
			"Welcome in, {name}. I'm {recruiter}, and you can reply to this with any question at all.",
		["{name}, I'm the one who sent the invite. If anything here doesn't make sense, ask me."] =
			"{name}, I'm the one who sent the invite, so welcome! If anything here is confusing, I'm happy to help.",
		["Hey {name}, {recruiter} here. Dumb questions are fine. I'd rather answer one than have you guess."] =
			"Hey {name}, {recruiter} here. No question is too small, I'm always happy to answer.",
		["Welcome, {name}. If you're not sure who to ask about something, ask me."] =
			"Welcome, {name}! If you're ever not sure who to ask about something, ask me.",
		["{name}, you're in {guild} now. I'm {recruiter}. Questions can come straight to me."] =
			"{name}, you're in {guild} now, welcome! I'm {recruiter}, so send questions my way any time.",
		["Hi {name}, this is {recruiter}, the one behind the invite. Say the word if you want a hand with something."] =
			"Hi {name}, this is {recruiter}, the one behind the invite. Glad you're here, and say the word if you'd like a hand.",
		["Welcome {name}. Easiest thing to do today is type hello in guild chat. People answer."] =
			"Welcome {name}! A hello in guild chat is a nice way to start, people will say it back.",
		["{name}, one small thing. Say hi in guild chat at some point so people know you're here."] =
			"{name}, welcome! Say hi in guild chat sometime so people know you've arrived.",
		["Hey {name}, welcome. Guild chat is where most of it happens. Drop a hello in when you get a second."] =
			"Hey {name}, welcome. Guild chat is where everyone hangs out, come say hello when you get a second.",
		["Welcome to {guild}, {name}. Nobody knows you yet, and one hello in chat fixes that."] =
			"Welcome to {guild}, {name}! Drop a hello in chat and you'll start getting to know people.",
		["Hi {name}. First thing, if you want one, is a hello in guild chat. Everything else can wait."] =
			"Hi {name}, welcome! A hello in guild chat is a good first step, everything else can come later.",
		["Welcome {name}. It starts to feel like a guild once you've said something in chat, even just hi."] =
			"Welcome {name}. Guild chat is where it starts to feel like home, even a quick hi helps.",
		["{name}, the only thing I'd ask is a hello in guild chat at some point. That's it."] =
			"{name}, welcome! We'd love to hear a hello in guild chat whenever you're around.",
		["Hey {name}, welcome. One hello in chat and you're more than a name on the roster."] =
			"Hey {name}, welcome! Come say hello in chat, we'd like to get to know you.",
		["Welcome, {name}. Say hi when you're next on, people here answer."] =
			"Welcome, {name}. Say hi when you're next on, people here are friendly.",
		["{name}, nothing is required of you here. No signups, no attendance, no logs. Play how you want."] =
			"{name}, welcome! There are no signups or attendance here, so play however you enjoy most.",
		["Welcome {name}. We don't ask much of anybody. Log in when you log in."] =
			"Welcome {name}! Play whenever it suits you, the guild will be here.",
		["Hi {name}, this guild asks very little of anybody, and that's on purpose."] =
			"Hi {name}, welcome. This is a laid back guild on purpose, so just enjoy yourself.",
		["Hey {name}, nobody here is going to check your item level. Play whatever you like."] =
			"Hey {name}, welcome! Nobody here checks item levels, so play whatever you enjoy.",
		["{name}, welcome. You don't owe the guild anything. Play the way you like."] =
			"{name}, welcome. Play the way you like, we're just glad you're here.",
		["Welcome {name}. No attendance here, come and go as you like."] =
			"Welcome {name}! Come and go as you like, you're always welcome.",
		["Hi {name}. No pressure here, there's nothing to keep up with."] =
			"Hi {name}, welcome. It's relaxed here, so take things at your own pace.",
		["{name}, welcome in. Quiet weeks are fine, busy weeks are fine."] =
			"{name}, welcome in. Busy week or quiet week, it's good to have you around.",
		["Welcome {name}. If you want a group for something, ask in chat and see who's on."] =
			"Welcome {name}! Any time you'd like a group, ask in chat and see who's on.",
		["Hey {name}, if you need one more for a dungeon, try guild chat before the finder."] =
			"Hey {name}, welcome. Next time you need one more for a dungeon, try guild chat first.",
		["{name}, welcome. Next time you want company for something, ask in guild chat."] =
			"{name}, welcome. Whenever you'd like company for something, guild chat is a good place to ask.",
		["Welcome, {name}. The point of a guild is not having to queue solo, so ask when you want people."] =
			"Welcome, {name}. Half the fun of a guild is not queueing solo, so ask whenever you'd like company.",
		["Welcome to {guild}, {name}. If you're ever one short for something, ask us."] =
			"Welcome to {guild}, {name}! If you're ever one short for something, we'd be glad to help.",
		["Hey {name}, welcome. Don't run stuff alone to be polite, just ask."] =
			"Hey {name}, welcome. You never have to run stuff alone here, just ask.",
		["{name}, welcome. Ask for a group any time. Worst case nobody's on."] =
			"{name}, welcome! Ask for a group any time, you might be surprised who joins.",
		["Hi {name}, glad you joined. Ask in chat when you want people for something."] =
			"Hi {name}, glad you joined! Ask in chat whenever you'd like people for something.",
		["Welcome {name}. Good to have you."] =
			"Welcome {name}! Good to have you.",
		["Hey {name}, welcome in."] =
			"Hey {name}, welcome in! Glad you're with us.",
		["Welcome to {guild}, {name}. Glad to have you."] =
			"Welcome to {guild}, {name}! Glad to have you.",
		["{name}, you're in. Welcome."] =
			"{name}, you're in. Welcome, it's great to have you.",
		["Hi {name}, welcome. Good to have one more."] =
			"Hi {name}, welcome! Really glad you joined.",
		["Hey {name}, welcome to {guild}. Settle in."] =
			"Hey {name}, welcome to {guild}. Settle in and make yourself comfortable.",
		["Welcome {name}. Say hi in chat when you're on, people talk back."] =
			"Welcome {name}! Say hi in chat when you're on, people like meeting new folks.",
		["Hey {name}, welcome. Guild chat can get a little silly, just so you know."] =
			"Hey {name}, welcome! Guild chat can get a little silly, in a good way.",
		["{name}, welcome to {guild}. It's a pretty easygoing bunch."] =
			"{name}, welcome to {guild}. It's an easygoing bunch, you'll fit right in.",
		["Hi {name}, welcome. Hope you like it here."] =
			"Hi {name}, welcome! Hope you enjoy it here.",
		["Welcome {name}. The guild rules are short: be respectful, be mature, be active, be nice."] =
			"Welcome {name}! Our four rules are friendly ones: be respectful, be mature, be active, be nice.",
		["{name}, welcome. A hi in chat is all anyone expects."] =
			"{name}, welcome! Say hi in chat whenever you like.",
		["Hey {name}, welcome in. If chat's quiet, people are probably just busy playing."] =
			"Hey {name}, welcome in! If chat's quiet, people are probably just busy playing, so say hi anyway.",
		["Welcome to {guild}, {name}. It's a social guild, nothing more serious than that for now."] =
			"Welcome to {guild}, {name}. It's a social guild for now, mostly people enjoying the game together.",
		["{name}, welcome. There's a guild Discord too, ask me for the link if you want it."] =
			"{name}, welcome! There's a guild Discord too, I'm happy to send you the link.",
		["Hi {name}, welcome. Chat's casual, jump in whenever."] =
			"Hi {name}, welcome. Chat's casual, jump in whenever you like.",
		["Welcome {name}. Lots of people here are still leveling, so you're not behind anyone."] =
			"Welcome {name}. Lots of people here are still leveling, so you're in good company.",
		["Hi {name}, welcome. Casual here really does mean casual."] =
			"Hi {name}, welcome! Casual here really does mean casual, so relax and enjoy it.",
		["{name}, welcome. Lots of people here are new too, so don't worry about not knowing anyone."] =
			"{name}, welcome. Lots of people here are new too, so you won't be the only new face.",
		["Welcome to {guild}, {name}. Play whatever class or spec you like, nobody minds."] =
			"Welcome to {guild}, {name}. Play whatever class or spec you enjoy, all are welcome.",
		["{name}, welcome. Short version: be decent and the rest takes care of itself."] =
			"{name}, welcome! Hope you find some good people to play with here.",
		["Hey {name}, welcome. This is a guild for people who'd rather not play alone."] =
			"Hey {name}, welcome! This is a guild for people who'd rather not play alone, so you're in the right place.",
		["Welcome {name}. To be upfront, there's no serious raid team yet, if that's what you're after."] =
			"Welcome {name}. Just so you know, there's no serious raid team yet, but there are good people to play with.",
		["Hi {name}, welcome. Some people here do end game content, but it's all opt in."] =
			"Hi {name}, welcome! Some people here do end game content, and you're welcome to join in whenever.",
		["{name}, welcome. Lurking is fine, plenty of people do."] =
			"{name}, welcome. Chat as much or as little as you like, it's all good.",
		["Welcome {name}. You don't have to be chatty, but you're welcome to be."] =
			"Welcome {name}. Quiet or chatty, you're welcome either way.",
		["Hey {name}, welcome. Read chat, ignore chat, join in, all fine."] =
			"Hey {name}, welcome! Jump into chat whenever you feel like it.",
		["Hi {name}. Some people here talk a lot and some never do. Both are fine."] =
			"Hi {name}, welcome. Some people here talk a lot and some are quiet, and everyone's welcome.",
		["{name}, welcome in. No need to be social if you don't feel like it."] =
			"{name}, welcome in. Be as social as you feel like, it's a relaxed place.",
		["Welcome to {guild}, {name}. If you mostly want the perks and the odd group, that's a fine way to be in a guild."] =
			"Welcome to {guild}, {name}. Enjoy the perks, join a group now and then, whatever suits you.",
		["Hey {name}, welcome. Nobody's going to chase you for being quiet."] =
			"Hey {name}, welcome. Quiet days are totally fine, say hi whenever you're up for it.",
		["{name}, welcome. What are you playing at the moment?"] =
			"{name}, welcome! What are you playing at the moment?",
		["Hi {name}, welcome in. Working on anything right now?"] =
			"Hi {name}, welcome in. Working on anything fun right now?",
		["Welcome {name}. Do you usually play with friends, or mostly solo?"] =
			"Welcome {name}! Do you usually play with friends, or mostly solo?",
		["Hey {name}, welcome to {guild}. Is this your main or a new character?"] =
			"Hey {name}, welcome to {guild}! Is this your main or a new character?",
		["Hi {name}, welcome. What do you like doing most in game?"] =
			"Hi {name}, welcome! What do you like doing most in game?",
		["{name}, welcome in. Anything you'd want a guild to help with?"] =
			"{name}, welcome in. Anything we can help you with?",
		["Welcome {name}. When do you usually get to play?"] =
			"Welcome {name}, glad you're here. When do you usually get to play?",
		["{name}, welcome. You can bring your alts in too, just ask me for an invite."] =
			"{name}, welcome! Your alts are welcome too, just whisper me for invites.",
	},
	welcomeGuildTemplates = {
		["{name} just joined {guild}. Say hi if you're on."] =
			"{name} just joined {guild}! Come say hi.",
		["Someone say hello to {name}, just joined us."] =
			"{name} just joined us, say hello everyone.",
		["Please welcome {name} to the guild."] =
			"Please welcome {name} to the guild!",
		["New member in {guild}: {name}. Welcome."] =
			"New member in {guild}: {name}. Welcome, glad you're here.",
		["{name} is in the guild now. Welcome aboard."] =
			"{name} is in the guild now. Welcome aboard!",
		["{name} just joined {guild}, say hi if you see this."] =
			"{name} just joined {guild}. Say hi when you see this, folks.",
		["{name} just got here. Say hi."] =
			"{name} just got here. Say hi, everyone!",
		["Welcome {name}. If you're grouping up later, {name} might want in."] =
			"Welcome {name}! If anyone's grouping up later, invite {name} along.",
		["{name} has joined {guild}. A few hellos would be nice."] =
			"{name} has joined {guild}. Let's give {name} a few hellos.",
		["{name} just joined. A couple of hellos goes a long way."] =
			"{name} just joined. Say hello and help {name} feel at home.",
		["Welcome {name}. Who's around to say hello?"] =
			"Welcome {name}! Who's around to say hello?",
		["{name} is new here. If you're on, say hi to {name}."] =
			"{name} is new here. Say hi to {name} if you're around.",
		["Say hi to {name}, everyone. New today."] =
			"Say hi to {name}, everyone. New today!",
		["{name} joined a minute ago. Anyone on, say hello."] =
			"{name} joined a minute ago. Come say hello.",
		["Welcome aboard, {name}. Everyone, say hi."] =
			"Welcome aboard, {name}! Everyone, say hi.",
		["New member: {name}. Hellos in chat, please."] =
			"New member: {name}. Let's hear some hellos.",
		["{name}'s in. Say hi, folks."] =
			"{name}'s in! Say hi, folks.",
		["Welcome {name}. Who's saying hi first?"] =
			"Welcome {name}! Who wants to say hi first?",
		["{name} just joined {guild}. Go on, say hi."] =
			"{name} just joined {guild}. Give {name} a warm hello.",
		["{name} has joined us. If you're online, one word is plenty."] =
			"{name} has joined us. Even a quick hello means a lot.",
		["Welcome to {guild}, {name}. Anyone around to say hello?"] =
			"Welcome to {guild}, {name}! Anyone around to say hello?",
		["{name} is here now. A hello from anyone online would be good."] =
			"{name} is here now. Everyone online, say hello!",
		["New arrival: {name}. Somebody say welcome."] =
			"New arrival: {name}. Welcome, {name}!",
		["Hi to {name}, who just joined. Everyone else, your turn."] =
			"Hi to {name}, who just joined. Everyone, come say hi too.",
		["{name} joined {guild} today. Say hi when you see this."] =
			"{name} joined {guild} today. Glad to have you, {name}.",
		["Welcome {name}. Say hi if you're on."] =
			"Welcome {name}! Hope everyone gets a chance to say hi.",
		["{name} is new. A quick hello from each of you would be nice."] =
			"{name} is new. Let's all say a quick hello.",
		["{name} is here. Welcome in, {name}."] =
			"{name} is here. Welcome in, {name}!",
		["{name} just joined. If you're running something, take {name} along."] =
			"{name} just joined. If you're running something, it'd be great to bring {name} along.",
		["Welcome {name}. If you're doing dungeons today, there's a new person right here."] =
			"Welcome {name}! Anyone doing dungeons today, there's a new friend right here.",
		["{name} joined today. Somebody invite {name} to something."] =
			"{name} joined today. Would anyone like to invite {name} to something?",
		["New member {name}. Anyone have a group going with a spot open?"] =
			"New member {name}! Anyone have a group going with room for one more?",
		["Welcome {name} to {guild}. Whoever's queueing next, ask {name} along."] =
			"Welcome {name} to {guild}. Whoever's queueing next, invite {name} along.",
		["Welcome aboard, {name}. Somebody take {name} into a dungeon this week."] =
			"Welcome aboard, {name}! Would someone like to take {name} into a dungeon this week?",
		["{name} joined {guild}. Anyone grouping up soon, ask {name}."] =
			"{name} joined {guild}! If you're grouping up soon, see if {name} wants to come.",
		["New member {name}. If you're one short for something, ask."] =
			"New member {name}. Next time you're one short for something, there's a new face to invite.",
		["Welcome {name}. If {name} asks something in chat, jump in."] =
			"Welcome {name}! If {name} has questions, I know you'll all help out.",
		["{name} just joined. If {name} asks about leveling, help out if you can."] =
			"{name} just joined. Leveling tips for {name} are always welcome.",
		["Welcome {name} to the guild. If {name} asks anything, please answer, I'm not always on."] =
			"Welcome {name} to the guild! If {name} asks anything while I'm off, please help out.",
		["{name} is new. If you've been here a while, say hi and introduce yourself."] =
			"{name} is new. If you've been here a while, come say hi and introduce yourself.",
		["{name} joined today. Anyone who's been around a while, say hello."] =
			"{name} joined today. Old hands, come say hello.",
		["Welcome {name}. You all remember being new, so say hi."] =
			"Welcome {name}! We all remember being new, so let's say hi.",
		["New member {name}. If {name} has questions, the experienced folks here can help."] =
			"New member {name}. If {name} has questions, I'm sure the experienced folks here will help.",
		["{name} has joined us. {name}, ask questions in here, not just to me."] =
			"{name} has joined us! {name}, feel welcome to ask questions in here too.",
		["Welcome {name}."] =
			"Welcome {name}!",
		["{name} just joined {guild}."] =
			"{name} just joined {guild}. Welcome!",
		["New member: {name}. Welcome."] =
			"New member: {name}. Welcome aboard!",
		["Welcome to the guild, {name}."] =
			"Welcome to the guild, {name}!",
		["{name} joined us today."] =
			"{name} joined us today, welcome!",
		["Say hello to {name}."] =
			"Say hello to {name}, everyone.",
		["{name} has joined {guild}. Welcome."] =
			"{name} has joined {guild}. Welcome, {name}!",
		["Newest member: {name}."] =
			"Newest member: {name}. Glad you're here!",
		["{name} is with us now."] =
			"{name} is with us now. Welcome!",
		["Welcome {name}. Hello from me, and hopefully a few more of you."] =
			"Welcome {name}! Hello from me, and hopefully from everyone else too.",
		["{name} has joined. Say hi, and maybe ask what {name} plays."] =
			"{name} has joined! Say hi, and maybe ask what {name} likes to play.",
		["Welcome {name}. Chat's pretty casual here, jump in any time."] =
			"Welcome {name}! Chat's pretty casual here, jump in any time.",
		["{name} joined {guild}. Glad to have another one."] =
			"{name} joined {guild}. Really glad to have you, {name}.",
		["{name} is new here. Say hi, and keep it friendly."] =
			"{name} is new here. Let's give {name} a friendly welcome.",
		["Welcome {name}. Glad you're here."] =
			"Welcome {name}! Glad you're here.",
		["Welcome {name}. No pressure, just say hi when you're settled."] =
			"Welcome {name}! Say hi whenever you're settled in.",
		["{name} has joined. Anyone online, say hi."] =
			"{name} has joined. Everyone online, come say hi.",
		["Welcome {name} to {guild}. What are you playing?"] =
			"Welcome {name} to {guild}! What are you playing?",
		["New member {name}. Someone ask {name} how it's going."] =
			"New member {name}. How's your day going, {name}?",
		["Welcome {name}. What are you working on at the moment?"] =
			"Welcome {name}! What are you working on at the moment?",
		["{name} joined today. What's everyone up to? {name} may as well know."] =
			"{name} joined today. What's everyone up to? Fill {name} in.",
		["Say hi to {name}, and say what you're doing. It's more useful than hello."] =
			"Say hi to {name}, and share what you're up to.",
		["Welcome {name}. Anyone else leveling right now?"] =
			"Welcome {name}! Anyone else leveling right now?",
		["{name} is new. Who's on right now, and doing what?"] =
			"{name} is new. Who's on right now, and what are you up to?",
		["Welcome {name}. Best tip anyone has, in one line?"] =
			"Welcome {name}! Anyone have a good tip to share?",
		["{name} just joined. Someone tell {name} which delve is worth doing."] =
			"{name} just joined. Anyone want to tell {name} which delve is worth doing?",
		["Welcome {name}. One more in the guild today."] =
			"Welcome {name}! Glad to have one more in the guild today.",
		["{name} is in. That's one more."] =
			"{name} is in. Great to have you!",
		["{name} has joined us. Plenty of other new people here too, so ask around."] =
			"{name} has joined us. There are plenty of other new people here too, so you'll fit right in.",
		["Welcome {name}. One more person to group with."] =
			"Welcome {name}! One more friend to group with.",
		["Welcome {name}, newest on the roster."] =
			"Welcome {name}, newest on the roster. Glad you're here.",
		["{name} is here. Welcome."] =
			"{name} is here. Welcome, {name}, glad you joined!",
		["{name} joined a moment ago. Hellos, please."] =
			"{name} joined a moment ago. Hellos all around!",
	},
	welcomeGroupTemplates = {
		["Welcome to {guild}, {names}."] =
			"Welcome to {guild}, {names}!",
		["{names} have joined {guild}. Welcome, all of you."] =
			"{names} have joined {guild}. Welcome, all of you!",
		["Please welcome our {count} newest members: {names}."] =
			"Please welcome our {count} newest members: {names}!",
		["{names} all joined today. Welcome."] =
			"{names} all joined today. Welcome, glad you're here.",
		["{count} new people today: {names}. Welcome aboard."] =
			"{count} new people today: {names}. Welcome aboard!",
		["We picked up {count} new members today: {names}. Welcome."] =
			"We picked up {count} new members today: {names}. Welcome!",
		["{count} joined at once: {names}. Welcome."] =
			"{count} joined at once: {names}. Welcome, everyone!",
		["Welcome {names}. That's {count} at once."] =
			"Welcome {names}! That's {count} new people at once, great to see.",
		["{names} just joined, {count} of them. Say hi if you're on."] =
			"{names} just joined, {count} of them. Come say hi!",
		["{names} all joined just now. Welcome."] =
			"{names} all joined just now. Welcome in!",
		["{names} are all new. Say hello."] =
			"{names} are all new. Come say hello!",
		["Welcome {names} to {guild}. Say hi to each of them, not just the first one."] =
			"Welcome {names} to {guild}! Say hi to each of them if you can.",
		["{names} just joined. That's {count} people to say hi to."] =
			"{names} just joined. That's {count} new people to meet.",
		["Say hello to {names}. All new, so try to get everyone's name in."] =
			"Say hello to {names}. All new, so give everyone a wave.",
		["{count} joined today: {names}. Say hi to all of them."] =
			"{count} joined today: {names}. Say hi to all of them!",
		["Welcome {names}. A hello for each would be nice."] =
			"Welcome {names}! Let's give each of them a hello.",
		["{names} are new. If you're on, say hi to one of them."] =
			"{names} are new. Come say hi to them.",
		["Welcome to {guild}, {names}. Everyone else, your turn."] =
			"Welcome to {guild}, {names}. Everyone, come say hi.",
		["{names} have joined us. {count} new people, so a few hellos would be good."] =
			"{names} have joined us. {count} new people, so let's hear some hellos.",
		["{count} newcomers: {names}. Anyone on, say hi."] =
			"{count} newcomers: {names}. Come say hi, everyone.",
		["{names} just joined. Anyone running something, take them along."] =
			"{names} just joined. If you're running something, bring them along.",
		["Welcome {names}. That's {count} more people for dungeons."] =
			"Welcome {names}! That's {count} more friends for dungeons.",
		["{names} are new. If you need a group, there are more of us now."] =
			"{names} are new. More people to group with, which is great.",
		["Welcome {names}. Anyone want to start a dungeon group?"] =
			"Welcome {names}! Anyone want to start a dungeon group?",
		["{names} have joined. If you're queueing, ask them first."] =
			"{names} have joined. If you're queueing, see if they'd like to come.",
		["Welcome {names} to {guild}. If you're running something, bring one along."] =
			"Welcome {names} to {guild}! Anyone running something, there are new friends to bring along.",
		["{count} joined: {names}. Someone could start a group."] =
			"{count} joined: {names}. Maybe a good excuse to start a group?",
		["{names} are in. If anyone's organizing something, there are new people to ask."] =
			"{names} are in. If anyone's organizing something, there are new people to invite.",
		["Welcome, {names}."] =
			"Welcome, {names}! Glad you're here.",
		["{names} have joined {guild}."] =
			"{names} have joined {guild}. Welcome!",
		["New members: {names}."] =
			"New members: {names}. Welcome aboard!",
		["{names} are with us. Welcome."] =
			"{names} are with us. Welcome, everyone!",
		["{count} new: {names}."] =
			"{count} new: {names}. Welcome in.",
		["Say hello to {names}."] =
			"Say hello to {names}, everyone.",
		["{names} joined today. Welcome."] =
			"{names} joined today. Welcome, all!",
		["Our newest: {names}."] =
			"Our newest: {names}. Glad to have you.",
		["Joining today: {names}."] =
			"Joining today: {names}. Welcome!",
		["{count} people joined at once. Welcome {names}."] =
			"{count} people joined at once. Welcome, {names}!",
		["Welcome {names}. The guild grew by {count} just now."] =
			"Welcome {names}! The guild just grew by {count}.",
		["{names} have joined. That's {count} more people in chat."] =
			"{names} have joined. That's {count} more friendly faces in chat.",
		["{count} at once: {names}. Welcome in."] =
			"{count} at once: {names}. Welcome, glad you're all here.",
		["{names} just joined. Welcome."] =
			"{names} just joined. Welcome, everyone, great to have you.",
		["Welcome to {guild}, {names}. That's {count} of you, and none of you have to do anything."] =
			"Welcome to {guild}, {names}. That's {count} of you, so settle in and enjoy it.",
		["{names} are in. Welcome, all."] =
			"{names} are in. Welcome, all!",
		["{count} new members: {names}. Say hi."] =
			"{count} new members: {names}. Let's say hi!",
		["Welcome {names}. What are you all working on?"] =
			"Welcome {names}! What are you all working on?",
		["{names} are new. Someone ask them something better than hello."] =
			"{names} are new. Say hello and ask what they're playing.",
		["{names} have joined {guild}. What should they know?"] =
			"{names} have joined {guild}. What should they know? Tips welcome.",
		["{names} are here. Someone tell them which delves are worth it."] =
			"{names} are here. Anyone want to share which delves are worth it?",
		["{count} people joined today: {names}. Welcome."] =
			"{count} people joined today: {names}. Welcome, everyone.",
		["Welcome {names}. That's {count} more people to group with."] =
			"Welcome {names}! That's {count} more people to group with.",
		["Welcome {names}. That's a lot of new people at once."] =
			"Welcome {names}! Great to see so many new people at once.",
		["{count} new members just joined: {names}."] =
			"{count} new members just joined: {names}. Welcome!",
		["{names} have joined the guild. Hellos, please."] =
			"{names} have joined the guild. Hellos all around!",
		["{names} are new here. Say hi."] =
			"{names} are new here. Say hi and make them feel at home.",
		["Welcome {names}. Good to have you all."] =
			"Welcome {names}! Good to have you all.",
		["{names} just arrived. Welcome."] =
			"{names} just arrived. Welcome in, everyone!",
		["Welcome {names} to {guild}. All of you at once."] =
			"Welcome {names} to {guild}. Great to have you all at once.",
		["{count} newcomers today: {names}. Welcome."] =
			"{count} newcomers today: {names}. Welcome!",
		["Welcome {names}. {count} new people in one go."] =
			"Welcome {names}! {count} new people in one go, great to have you.",
	},
}

Schema.REWORDED_V15 = REWORDED_V15

--- v15 -> v16's wording map, the raid pass: every seed text v15 shipped that
--- v16 rewords, keyed by the v15 text. Same shape and rules as REWORDED_V14.
local REWORDED_V16 = {
	templates = {
		["Hey {name}, I'm recruiting for {guild}, a casual, social guild. We'd love to have you. Want an invite?"] =
			"Hey {name}, I'm recruiting for {guild}, a casual, social guild that's starting raids soon. We'd love to have you. Want an invite?",
		["Hey {name}. If you're looking for a guild, {guild} is pretty laid back and you'd get the guild perks too. Want to come along?"] =
			"Hey {name}. If you're looking for a guild, {guild} is pretty laid back, and we're starting opt in raids if that's your thing. Want to come along?",
		["Hi {name}, {recruiter} here from {guild}. We're a casual guild and end game stuff is opt in. Would you like an invite?"] =
			"Hi {name}, {recruiter} here from {guild}. We're a casual guild, and we're starting raids too, opt in for anyone interested. Would you like an invite?",
		["Hey {name}, {guild} is a relaxed guild with no schedule or spreadsheet, just people playing. Want to join? No worries if not."] =
			"Hey {name}, {guild} is a relaxed guild, no spreadsheets, just people playing. We're starting raids too, totally optional. Want to join?",
	},
	welcomeTemplates = {
		["Welcome, {name}! No attendance or signups here, just play and enjoy it."] =
			"Welcome, {name}! Play however you like here. We're starting raids too, come along if you're interested.",
		["{name}, welcome! There are no signups or attendance here, so play however you enjoy most."] =
			"{name}, welcome! We're starting raids, all opt in, so play however you enjoy most.",
		["{name}, no raid schedule, no attendance, no spreadsheet. If that sounds good, you're in the right place."] =
			"{name}, raids are opt in and nobody keeps a spreadsheet on you. If that sounds good, you're in the right place.",
		["Welcome to {guild}, {name}. There's nothing to opt into. Just be here."] =
			"Welcome to {guild}, {name}. Raids are opt in, so join in when you like or just be here.",
		["Welcome to {guild}, {name}. It's a social guild for now, mostly people enjoying the game together."] =
			"Welcome to {guild}, {name}. It's a social guild first, and raids are starting for anyone who'd like to join.",
		["Welcome {name}. Just so you know, there's no serious raid team yet, but there are good people to play with."] =
			"Welcome {name}! We're starting raids soon, come along if you're interested.",
		["Hi {name}, welcome! Some people here do end game content, and you're welcome to join in whenever."] =
			"Hi {name}, welcome! We're getting raids going, and you're welcome to join whenever you like.",
		["Welcome to {guild}, {name}. Enjoy the perks, join a group now and then, whatever suits you."] =
			"Welcome to {guild}, {name}. Enjoy the perks, join a group or a raid now and then, whatever suits you.",
		["Hi {name}, welcome! What do you like doing most in game?"] =
			"Hi {name}, welcome! What do you like doing most in game? Raids are starting too, if that's your thing.",
		["{name}, good to have you. Delves, dungeons, whatever, ask in chat and someone might come along."] =
			"{name}, good to have you. Quests, dungeons, whatever, ask in chat and someone might come along.",
	},
	welcomeGuildTemplates = {
		["Welcome {name}! Chat's pretty casual here, jump in any time."] =
			"Welcome {name}! Chat's pretty casual, and raids are opt in, so jump in wherever you like.",
		["{name} has joined {guild}. What should {name} know that I always forget to mention?"] =
			"{name} has joined {guild}. {name}, raids are starting soon and are opt in, in case nobody mentioned it.",
		["Welcome {name}! One more friend to group with."] =
			"Welcome {name}! One more friend for dungeons, and for raids if {name} is interested.",
		["{name} just joined us. Anyone up for showing {name} a delve?"] =
			"{name} just joined us. Anyone up for running a dungeon with {name}?",
		["{name} just joined. Anyone want to tell {name} which delve is worth doing?"] =
			"{name} just joined. Anyone want to tell {name} which dungeon is worth running?",
	},
	welcomeGroupTemplates = {
		["Welcome {names}! That's {count} more friends for dungeons."] =
			"Welcome {names}! That's {count} more friends for dungeons, and raids too if they'd like.",
		["{names} are new. More people to group with, which is great."] =
			"{names} are new. More people for groups, and for the raids we're starting if they're interested.",
		["Welcome {names}. Say hi in chat whenever you like."] =
			"Welcome {names}. Say hi in chat whenever you like, and ask about the raids if you're curious.",
		["{names} are here. Anyone want to share which delves are worth it?"] =
			"{names} are here. Anyone want to share which dungeons are worth running?",
	},
}

Schema.REWORDED_V16 = REWORDED_V16

--- v16 -> v17's wording map, the brand-new Forever guild scrub: every seed text
--- v16 shipped that v17 rewords, keyed by the v16 text. Strips raid promises,
--- guild-type/culture labels, invented rules, roster/veteran assumptions, and
--- Retail anachronisms while keeping "alts are welcome" and "guild Discord".
local REWORDED_V17 = {
	templates = {
		["Hey {name}, I'm recruiting for {guild}, a casual, social guild that's starting raids soon. We'd love to have you. Want an invite?"] =
			"Hey {name}, I'm recruiting for {guild} and we'd love to have you. Want an invite?",
		["Hi {name}! Looks like you're between guilds. {guild} has room and it's a friendly, easygoing bunch. Want to join us?"] =
			"Hi {name}! Saw you're unguilded. {guild} has room and we'd be glad to have you. Want to join us?",
		["{name}, saw you don't have a guild yet. {guild} is a chill social one and you'd be welcome. Can I send an invite?"] =
			"{name}, saw you don't have a guild yet. You'd be very welcome in {guild}. Can I send an invite?",
		["Hey {name}. If you're looking for a guild, {guild} is pretty laid back, and we're starting opt in raids if that's your thing. Want to come along?"] =
			"Hey {name}. If you're looking for a guild, {guild} has a spot open for you. Want to come along?",
		["Hi {name}, {recruiter} here from {guild}. We're a casual guild, and we're starting raids too, opt in for anyone interested. Would you like an invite?"] =
			"Hi {name}, {recruiter} here from {guild}. We're inviting new folks and would be glad to have you. Would you like an invite?",
		["Hey {name}, looking for a guild? {guild} is social first and happy to have new people. No worries if not."] =
			"Hey {name}, looking for a guild? {guild} is happy to have new people. No worries if not.",
		["{name}, quick question. Would you like an invite to {guild}? It's casual and friendly."] =
			"{name}, quick question. Would you like an invite to {guild}? No rush if you're busy.",
		["Hey {name}, {guild} is a relaxed guild, no spreadsheets, just people playing. We're starting raids too, totally optional. Want to join?"] =
			"Hey {name}, {guild} is open if you'd like a home and some company while you play. Want to join?",
		["Hi {name}, figured I'd ask. Want an invite to {guild}? It's a casual guild for people who'd rather not play alone."] =
			"Hi {name}, figured I'd ask. Want an invite to {guild}? Always room for a friendly face.",
	},
	welcomeTemplates = {
		["Welcome, {name}! Play however you like here. We're starting raids too, come along if you're interested."] =
			"Welcome, {name}! Play however you like here, we're really glad you joined.",
		["{name}, welcome! We're starting raids, all opt in, so play however you enjoy most."] =
			"{name}, welcome! Make yourself comfortable and play however you enjoy most.",
		["Hi {name}, welcome. This is a laid back guild on purpose, so just enjoy yourself."] =
			"Hi {name}, welcome. Make yourself right at home and enjoy the game.",
		["{name}, raids are opt in and nobody keeps a spreadsheet on you. If that sounds good, you're in the right place."] =
			"{name}, welcome aboard! Take your time settling in, we're happy to have you here.",
		["Welcome to {guild}, {name}. Raids are opt in, so join in when you like or just be here."] =
			"Welcome to {guild}, {name}. Join in whenever you like, or just enjoy having company around.",
		["Hey {name}, welcome! Nobody here checks item levels, so play whatever you enjoy."] =
			"Hey {name}, welcome! Play whatever you enjoy, we're glad to have you with us.",
		["Hi {name}, welcome. It's relaxed here, so take things at your own pace."] =
			"Hi {name}, welcome. Take things at your own pace, glad to have you with us.",
		["Welcome, {name}. Half the fun of a guild is not queueing solo, so ask whenever you'd like company."] =
			"Welcome, {name}. Half the fun of a guild is not running everything solo, so ask whenever you'd like company.",
		["Hey {name}, welcome. You never have to run stuff alone here, just ask."] =
			"Hey {name}, welcome. Whenever you want company for a quest or a run, just ask in chat.",
		["Hey {name}, welcome! Guild chat can get a little silly, in a good way."] =
			"Hey {name}, welcome! Say hello in guild chat whenever you feel like jumping in.",
		["{name}, welcome to {guild}. It's an easygoing bunch, you'll fit right in."] =
			"{name}, welcome to {guild}. Really glad you joined us, make yourself at home.",
		["Welcome {name}! Our four rules are friendly ones: be respectful, be mature, be active, be nice."] =
			"Welcome {name}! Glad you're with us, whisper me any time you need a hand.",
		["Welcome to {guild}, {name}. It's a social guild first, and raids are starting for anyone who'd like to join."] =
			"Welcome to {guild}, {name}. Glad you took the invite, hope you have a great time here.",
		["Hi {name}, welcome. Chat's casual, jump in whenever you like."] =
			"Hi {name}, welcome. Guild chat is always open, jump in whenever you like.",
		["{name}, welcome to {guild}. It's a social guild first, so chat matters more than parses."] =
			"{name}, welcome to {guild}. Jump into chat whenever you'd like some company.",
		["Welcome {name}. Lots of people here are still leveling, so you're in good company."] =
			"Welcome {name}. Wherever your adventures take you today, glad to have you with us.",
		["Hey {name}, welcome in. No rush on anything here, level at your own pace."] =
			"Hey {name}, welcome in. Take your time getting settled, glad you're here.",
		["Hi {name}, welcome! Casual here really does mean casual, so relax and enjoy it."] =
			"Hi {name}, welcome! Really happy to have you with us, enjoy your time here.",
		["{name}, welcome. Lots of people here are new too, so you won't be the only new face."] =
			"{name}, welcome. Glad to have a new friendly face with us today.",
		["Hey {name}, welcome! This is a guild for people who'd rather not play alone, so you're in the right place."] =
			"Hey {name}, welcome! Having good company makes the world better, glad you're here.",
		["Welcome {name}! We're starting raids soon, come along if you're interested."] =
			"Welcome {name}! Glad you joined us today, say hello whenever you get a moment.",
		["Hi {name}, welcome! We're getting raids going, and you're welcome to join whenever you like."] =
			"Hi {name}, welcome! Whenever people are grouping up, you're welcome to join in.",
		["Hi {name}, welcome. Some people here talk a lot and some are quiet, and everyone's welcome."] =
			"Hi {name}, welcome. Whether you feel like chatting or just playing quietly, glad you're here.",
		["{name}, welcome in. Be as social as you feel like, it's a relaxed place."] =
			"{name}, welcome in. Jump into conversation whenever you feel like it, glad to have you.",
		["Welcome to {guild}, {name}. Enjoy the perks, join a group or a raid now and then, whatever suits you."] =
			"Welcome to {guild}, {name}. Join a group now and then or do your own thing, whatever suits you.",
		["Welcome, {name}. Anything you're hoping to get done this patch?"] =
			"Welcome, {name}. Anything fun you're hoping to work on this week?",
		["Hi {name}, welcome! What do you like doing most in game? Raids are starting too, if that's your thing."] =
			"Hi {name}, welcome! What do you enjoy doing most in game?",
	},
	welcomeGuildTemplates = {
		["Welcome {name} to {guild}. Whoever's queueing next, invite {name} along."] =
			"Welcome {name} to {guild}. Whoever's heading into a dungeon next, invite {name} along.",
		["{name} just joined. Leveling tips for {name} are always welcome."] =
			"{name} just joined. Friendly tips for {name} are always welcome.",
		["{name} is new. If you've been here a while, come say hi and introduce yourself."] =
			"{name} is new here. Come say hi and introduce yourself when you get a moment.",
		["{name} joined today. Old hands, come say hello."] =
			"{name} joined today. If you're free, come say hello.",
		["New member {name}. If {name} has questions, I'm sure the experienced folks here will help."] =
			"New member {name}. If {name} has questions, jump in and lend a hand.",
		["Welcome {name}! Chat's pretty casual, and raids are opt in, so jump in wherever you like."] =
			"Welcome {name}! Guild chat is open, so jump in wherever you like.",
		["Welcome {name}! Anyone else leveling right now?"] =
			"Welcome {name}! Anyone out questing or running dungeons right now?",
		["{name} has joined {guild}. {name}, raids are starting soon and are opt in, in case nobody mentioned it."] =
			"{name} has joined {guild}. Glad to have you here, {name}, make yourself at home.",
		["Welcome {name}. You're not the only new one, so you're in good company."] =
			"Welcome {name}. Really glad to have you with us, hope you enjoy it here.",
		["{name} has joined us. There are plenty of other new people here too, so you'll fit right in."] =
			"{name} has joined us. Come say hello when you get a moment, everyone.",
		["Welcome {name}! One more friend for dungeons, and for raids if {name} is interested."] =
			"Welcome {name}! One more friend for quests and dungeons, glad you're here.",
	},
	welcomeGroupTemplates = {
		["Welcome {names}! That's {count} more friends for dungeons, and raids too if they'd like."] =
			"Welcome {names}! That's {count} more friends for quests and dungeons.",
		["{names} are new. More people for groups, and for the raids we're starting if they're interested."] =
			"{names} are new. More friends around for quests and dungeon groups.",
		["{names} have joined. If you're queueing, see if they'd like to come."] =
			"{names} have joined. If you're putting a group together, see if they'd like to come.",
		["Welcome {names}. Say hi in chat whenever you like, and ask about the raids if you're curious."] =
			"Welcome {names}. Say hi in guild chat whenever you like, glad to have you here.",
		["{names} are our newest. You're not the only new ones, so you're in good company."] =
			"{names} are our newest. Make yourselves at home, glad to have you all here.",
	},
}

Schema.REWORDED_V17 = REWORDED_V17

--- v18 -> v19's wording map: strips stranger-style self-introductions
--- ("I'm {recruiter}", "this is {recruiter}, the one behind the invite",
--- "{recruiter} here", "I'm the one who sent the invite") from shipped pitches
--- and welcome whispers. Every whisper already carries the sender's name in
--- the chat header, and on Forever a recruit has just been whispered and
--- invited in the same conversation seconds earlier.
local REWORDED_V19 = {
	templates = {
		["Hi {name}, {recruiter} here from {guild}. We're inviting new folks and would be glad to have you. Would you like an invite?"] =
			"Hi {name}, we're inviting new folks to {guild} and would be glad to have you. Would you like an invite?",
	},
	welcomeTemplates = {
		["Welcome to {guild}, {name}! I'm {recruiter}, the one who sent the invite. Whisper me any time something doesn't make sense."] =
			"Welcome to {guild}, {name}! Whisper me any time something doesn't make sense.",
		["Welcome, {name}. I'm {recruiter}. If guild chat is quiet, whisper me instead. I'm happy to help."] =
			"Welcome, {name}. If guild chat is quiet, whisper me instead. I'm happy to help.",
		["Glad to have you, {name}! If something's confusing, whisper me. I'm {recruiter}."] =
			"Glad to have you, {name}! If something's confusing, whisper me any time.",
		["{name}, welcome! I'm {recruiter}. Ask anything in guild chat and if I'm on, I'll jump in."] =
			"{name}, welcome! Ask anything in guild chat and if I'm on, I'll jump in.",
		["Welcome in, {name}. I'm {recruiter}, and you can reply to this with any question at all."] =
			"Welcome in, {name}. You can reply to this whisper with any question at all.",
		["{name}, I'm the one who sent the invite, so welcome! If anything here is confusing, I'm happy to help."] =
			"{name}, welcome in! If anything here is confusing, I'm happy to help.",
		["Hey {name}, {recruiter} here. No question is too small, I'm always happy to answer."] =
			"Hey {name}, welcome! No question is too small, I'm always happy to answer.",
		["{name}, you're in {guild} now, welcome! I'm {recruiter}, so send questions my way any time."] =
			"{name}, you're in {guild} now, welcome! Send questions my way any time.",
		["Hi {name}, this is {recruiter}, the one behind the invite. Glad you're here, and say the word if you'd like a hand."] =
			"Hi {name}, glad you're here! Say the word any time if you'd like a hand.",
	},
}

Schema.REWORDED_V19 = REWORDED_V19

--- v19 -> v20's wording map: no questions in any welcome (the guild lead,
--- 2026-11-12). Every shipped welcome whisper, guild-chat welcome and group
--- welcome that asked the newcomer or the room something is rewritten as a
--- statement, keeping its tokens. Same shape and rules as REWORDED_V14.
local REWORDED_V20 = {
	welcomeTemplates = {
		["{name}, welcome! What are you playing at the moment?"] =
			"{name}, welcome! Hope you're enjoying whatever you're playing at the moment.",
		["Hi {name}, welcome in. Working on anything fun right now?"] =
			"Hi {name}, welcome in. Hope whatever you're working on right now is going well.",
		["Welcome {name}! Do you usually play with friends, or mostly solo?"] =
			"Welcome {name}! Solo or with friends, you'll fit right in here.",
		["Hey {name}, welcome to {guild}! Is this your main or a new character?"] =
			"Hey {name}, welcome to {guild}! Main or new character, glad to have you.",
		["{name}, glad you're here. Have you played long, or are you coming back after a break?"] =
			"{name}, glad you're here. New to the game or back after a break, you're welcome either way.",
		["Welcome, {name}. Anything fun you're hoping to work on this week?"] =
			"Welcome, {name}. Hope you get to do something fun this week.",
		["Hi {name}, welcome! What do you enjoy doing most in game?"] =
			"Hi {name}, welcome! Hope you get plenty of time for the parts of the game you enjoy most.",
		["{name}, welcome in. Anything we can help you with?"] =
			"{name}, welcome in. Whisper me whenever you'd like a hand with something.",
		["Welcome {name}, glad you're here. When do you usually get to play?"] =
			"Welcome {name}, glad you're here. Whenever you get to play, it's good to have you around.",
		["Hey {name}, welcome. What's the plan, leveling, gearing, or just poking around?"] =
			"Hey {name}, welcome. Leveling, gearing or just poking around, enjoy it.",
		["{name}, welcome to {guild}. Need anything right now, or are you all set?"] =
			"{name}, welcome to {guild}. If you need anything right now, just whisper me.",
		["Hi {name}, glad you joined. Is this the character you play most?"] =
			"Hi {name}, glad you joined. Whichever character you play most, it's good to have you.",
	},
	welcomeGuildTemplates = {
		["Welcome {name}! Who's around to say hello?"] =
			"Welcome {name}! Say hello if you're around, everyone.",
		["Welcome {name}! Who wants to say hi first?"] =
			"Welcome {name}! Hellos from anyone who sees this.",
		["Welcome to {guild}, {name}! Anyone around to say hello?"] =
			"Welcome to {guild}, {name}! Anyone around, come say hello.",
		["{name} joined today. Would anyone like to invite {name} to something?"] =
			"{name} joined today. Invite {name} along next time you're doing something.",
		["New member {name}! Anyone have a group going with room for one more?"] =
			"New member {name}! If your group has room for one more, there's someone to invite.",
		["{name} just joined us. Anyone up for running a dungeon with {name}?"] =
			"{name} just joined us. Bring {name} on your next dungeon run if there's room.",
		["{name} is new here. Anyone free for a run later?"] =
			"{name} is new here. If you're free for a run later, bring {name} along.",
		["Welcome aboard, {name}! Would someone like to take {name} into a dungeon this week?"] =
			"Welcome aboard, {name}! It'd be great if someone took {name} into a dungeon this week.",
		["Welcome {name} to {guild}! What are you playing?"] =
			"Welcome {name} to {guild}! Good to have you here.",
		["{name} just joined. Anyone else play the same class as {name}?"] =
			"{name} just joined. If you play the same class as {name}, say hi.",
		["New member {name}. How's your day going, {name}?"] =
			"New member {name}. Hope your day's going well, {name}.",
		["Welcome {name}! What are you working on at the moment?"] =
			"Welcome {name}! Hope whatever you're working on is going well.",
		["{name} joined today. What's everyone up to? Fill {name} in."] =
			"{name} joined today. Say hi and fill {name} in on what you're up to.",
		["Welcome {name}! Anyone out questing or running dungeons right now?"] =
			"Welcome {name}! If you're out questing or running dungeons, {name} might like to come.",
		["{name} is new. Who's on right now, and what are you up to?"] =
			"{name} is new. Everyone on right now, say hi and share what you're up to.",
		["Welcome aboard, {name}. Anyone doing something that needs a hand?"] =
			"Welcome aboard, {name}. If you're doing something that could use a hand, invite {name} along.",
		["Welcome {name}! Anyone have a good tip to share?"] =
			"Welcome {name}! If you have a good tip, share it with {name}.",
		["{name} just joined. Anyone want to tell {name} which dungeon is worth running?"] =
			"{name} just joined. Tell {name} which dungeon is worth running if you have a favorite.",
		["{name} has joined! Say hi, and maybe ask what {name} likes to play."] =
			"{name} has joined! Say hi and make {name} feel at home.",
	},
	welcomeGroupTemplates = {
		["{count} new members today: {names}. Anyone want to get a group going with them?"] =
			"{count} new members today: {names}. A group with them would be a great welcome.",
		["Welcome {names}! Anyone want to start a dungeon group?"] =
			"Welcome {names}! A dungeon group would be a fun way to meet them.",
		["New today: {names}. Anyone up for showing them around?"] =
			"New today: {names}. Show them around if you have a moment.",
		["{count} joined: {names}. Maybe a good excuse to start a group?"] =
			"{count} joined: {names}. Sounds like a good excuse to start a group.",
		["Welcome {names} to {guild}. What's everyone playing?"] =
			"Welcome {names} to {guild}. Say hi and share what you're playing.",
		["{count} new today: {names}. Anyone play the same class as one of them?"] =
			"{count} new today: {names}. If you play the same class as one of them, say hi.",
		["Welcome {names}! What are you all working on?"] =
			"Welcome {names}! Hope you're all enjoying what you're working on.",
		["Welcome {names}. Who else is on right now?"] =
			"Welcome {names}. Everyone on right now, come say hi.",
		["{count} joined: {names}. What's everyone doing this week?"] =
			"{count} joined: {names}. Share what you're up to this week so they can join in.",
		["{names} have joined {guild}. What should they know? Tips welcome."] =
			"{names} have joined {guild}. Tips for them are welcome.",
		["Welcome {names}. Anyone have a good tip for them?"] =
			"Welcome {names}. If you have a good tip, pass it on to them.",
		["{names} are here. Anyone want to share which dungeons are worth running?"] =
			"{names} are here. Share which dungeons are worth running if you have a favorite.",
		["{names} are new. Say hello and ask what they're playing."] =
			"{names} are new. Say hello and help them feel at home.",
	},
}

Schema.REWORDED_V20 = REWORDED_V20

--- Rewrites stored seeds in place from an old-text -> new-text map, by pool.
--- The rules are v13 -> v14's, below: exact matches only, same slot, a pitch
--- keeps its id, nothing the player wrote is touched, no flag is cleared.
local function Reword(db, REWORDED)
	local pitches = db.templates
	if type(pitches) == "table" then
		local present = {}
		for i = 1, #pitches do
			if type(pitches[i]) == "table" then present[pitches[i].text] = true end
		end
		for i = 1, #pitches do
			local template = pitches[i]
			local rewrite = type(template) == "table"
				and REWORDED.templates and REWORDED.templates[template.text]
			if rewrite and not present[rewrite] then
				present[template.text] = nil
				template.text = rewrite
				present[rewrite] = true
			end
		end
	end

	for field, map in pairs(REWORDED) do
		if field ~= "templates" and type(db[field]) == "table" then
			local pool, kept, present = db[field], {}, {}
			for i = 1, #pool do present[pool[i]] = true end
			for i = 1, #pool do
				local text = pool[i]
				local rewrite = map[text]
				if rewrite == nil then
					kept[#kept + 1] = text
				elseif not present[rewrite] then
					kept[#kept + 1] = rewrite
					present[rewrite] = true
				end
			end
			db[field] = kept
		end
	end

	return db
end

--- v36 -> v37's wording map (2.12.0): two seeds that claimed something about
--- the person they cannot know. The guild lead, 2026-11-25, with a recruit's
--- reply "you havent seen my face how do you know it's friendly": "i get this
--- too much". Keyed by the text v36 shipped.
local REWORDED_V37 = {
	templates = {
		["Hi {name}, figured I'd ask. Want an invite to {guild}? Always room for a friendly face."] =
			"Hi {name}, figured I'd ask. Want an invite to {guild}? We'd be glad to have you.",
	},
	welcomeTemplates = {
		["{name}, welcome. Glad to have a new friendly face with us today."] =
			"{name}, welcome. Glad to have you with us today.",
	},
}

Schema.REWORDED_V37 = REWORDED_V37

--- v25 -> v26's retired guild-chat lines: every guild-chat and group greeting
--- v25 shipped that v26 no longer ships, in the order they shipped. Literal, so
--- the migration stays pinned to what v25 shipped whatever the seeds become.
--- "Welcome aboard, {name}." is not here: it ships in both, so it stays active.
--- The same lines are in docs/retired-guild-welcomes.md, outside the game.
Schema.RETIRED_V26 = {
	welcomeGuildTemplates = {
		"{name} just joined {guild}! Come say hi.",
		"{name} just joined us, say hello everyone.",
		"Please welcome {name} to the guild!",
		"New member in {guild}: {name}. Welcome, glad you're here.",
		"Everyone say hello to {name}, who just joined.",
		"{name} is in the guild now. Welcome aboard!",
		"{name} just joined {guild}. Say hi when you see this, folks.",
		"{name} just got here. Say hi, everyone!",
		"Welcome {name}! If anyone's grouping up later, invite {name} along.",
		"{name} has joined {guild}. Let's give {name} a few hellos.",
		"{name} just joined. Say hello and help {name} feel at home.",
		"Welcome {name}! Say hello if you're around, everyone.",
		"{name} is new here. Say hi to {name} if you're around.",
		"Say hi to {name}, everyone. New today!",
		"{name} joined a minute ago. Come say hello.",
		"Welcome aboard, {name}! Everyone, say hi.",
		"New member: {name}. Let's hear some hellos.",
		"{name}'s in! Say hi, folks.",
		"Welcome {name}! Hellos from anyone who sees this.",
		"{name} just joined {guild}. Give {name} a warm hello.",
		"{name} has joined us. Even a quick hello means a lot.",
		"Welcome to {guild}, {name}! Anyone around, come say hello.",
		"{name} is here now. Everyone online, say hello!",
		"New arrival: {name}. Welcome, {name}!",
		"Hi to {name}, who just joined. Everyone, come say hi too.",
		"{name} joined {guild} today. Glad to have you, {name}.",
		"Welcome {name}! Hope everyone gets a chance to say hi.",
		"{name} is new. Let's all say a quick hello.",
		"Everybody, {name} just joined. Make {name} feel welcome.",
		"{name} is here. Welcome in, {name}!",
		"{name} just joined. If you're running something, it'd be great to bring {name} along.",
		"Welcome {name}! Anyone doing dungeons today, there's a new friend right here.",
		"{name} joined today. Invite {name} along next time you're doing something.",
		"New member {name}! If your group has room for one more, there's someone to invite.",
		"Welcome {name} to {guild}. Whoever's heading into a dungeon next, invite {name} along.",
		"{name} just joined us. Bring {name} on your next dungeon run if there's room.",
		"{name} is new here. If you're free for a run later, bring {name} along.",
		"Welcome aboard, {name}! It'd be great if someone took {name} into a dungeon this week.",
		"{name} joined {guild}! If you're grouping up soon, see if {name} wants to come.",
		"New member {name}. Next time you're one short for something, there's a new face to invite.",
		"Welcome {name}! If {name} has questions, I know you'll all help out.",
		"{name} just joined. Friendly tips for {name} are always welcome.",
		"Welcome {name} to the guild! If {name} asks anything while I'm off, please help out.",
		"{name} is new here. Come say hi and introduce yourself when you get a moment.",
		"{name} joined today. If you're free, come say hello.",
		"Welcome {name}! We all remember being new, so let's say hi.",
		"New member {name}. If {name} has questions, jump in and lend a hand.",
		"{name} has joined us! {name}, feel welcome to ask questions in here too.",
		"Welcome {name}!",
		"{name} just joined {guild}. Welcome!",
		"New member: {name}. Welcome aboard!",
		"{name} is in. Welcome aboard.",
		"Welcome to the guild, {name}!",
		"{name} joined us today, welcome!",
		"Say hello to {name}, everyone.",
		"{name} has joined {guild}. Welcome, {name}!",
		"Newest member: {name}. Glad you're here!",
		"Please welcome {name}, the newest in {guild}.",
		"{name} is with us now. Welcome!",
		"{name} just joined. Say hi when you get a chance.",
		"Welcome {name}! Hello from me, and hopefully from everyone else too.",
		"{name} has joined! Say hi and make {name} feel at home.",
		"New member {name}. Give {name} a friendly hello.",
		"Welcome {name}! Guild chat is open, so jump in wherever you like.",
		"{name} joined {guild}. Really glad to have you, {name}.",
		"Say hi to {name}, who just joined.",
		"{name} is new here. Let's give {name} a friendly welcome.",
		"Welcome {name}! Glad you're here.",
		"{name} joined us. Good to have you, {name}.",
		"Welcome {name}! Say hi whenever you're settled in.",
		"{name} has joined. Everyone online, come say hi.",
		"Welcome {name} to {guild}! Good to have you here.",
		"{name} just joined. If you play the same class as {name}, say hi.",
		"New member {name}. Hope your day's going well, {name}.",
		"Welcome {name}! Hope whatever you're working on is going well.",
		"{name} joined today. Say hi and fill {name} in on what you're up to.",
		"Say hi to {name}, and share what you're up to.",
		"Welcome {name}! If you're out questing or running dungeons, {name} might like to come.",
		"{name} is new. Everyone on right now, say hi and share what you're up to.",
		"Welcome aboard, {name}. If you're doing something that could use a hand, invite {name} along.",
		"{name} has joined {guild}. Glad to have you here, {name}, make yourself at home.",
		"Welcome {name}! If you have a good tip, share it with {name}.",
		"{name} just joined. Tell {name} which dungeon is worth running if you have a favorite.",
		"{name} joined {guild} today. Welcome to our newest member.",
		"Welcome {name}! Glad to have one more in the guild today.",
		"{name} is in. Great to have you!",
		"New face in {guild}: {name}. Welcome aboard.",
		"Welcome {name}. Really glad to have you with us, hope you enjoy it here.",
		"{name} has joined us. Come say hello when you get a moment, everyone.",
		"Welcome {name}! One more friend for quests and dungeons, glad you're here.",
		"{name} just joined. Say hi if you've got a second.",
		"Welcome {name}, newest on the roster. Glad you're here.",
		"{name} is here. Welcome, {name}, glad you joined!",
		"Welcome {name}. Say hi, everyone, and make {name} feel at home.",
		"{name} joined a moment ago. Hellos all around!",
		"Everyone, {name}. {name}, everyone.",
		"Welcome {name} to {guild}, glad to have you.",
		"{name} has joined the guild. Make {name} welcome.",
		"Say hi to our newest, {name}.",
	},
	welcomeGroupTemplates = {
		"Welcome to {guild}, {names}!",
		"Say hi to {names}, they all just joined.",
		"{names} have joined {guild}. Welcome, all of you!",
		"Please welcome our {count} newest members: {names}!",
		"{names} all joined today. Welcome, glad you're here.",
		"{count} new people today: {names}. Welcome aboard!",
		"Everyone say hello to {names}, who just joined {guild}.",
		"Welcome {names}, glad to have you all.",
		"{names} are with us now. Say hi, everyone.",
		"We picked up {count} new members today: {names}. Welcome!",
		"{count} joined at once: {names}. Welcome, everyone!",
		"Welcome {names}! That's {count} new people at once, great to see.",
		"{names} just joined, {count} of them. Come say hi!",
		"New today: {names}. Welcome to {guild}.",
		"{count} new people: {names}. Everyone say hi.",
		"Welcome aboard, {names}. All {count} of you.",
		"{names} all joined just now. Welcome in!",
		"That's {count} new members: {names}. Welcome in.",
		"{names} have arrived. Welcome, everyone.",
		"{names} are all new. Come say hello!",
		"Welcome {names} to {guild}! Say hi to each of them if you can.",
		"{names} just joined. That's {count} new people to meet.",
		"Say hello to {names}. All new, so give everyone a wave.",
		"{count} joined today: {names}. Say hi to all of them!",
		"Welcome {names}! Let's give each of them a hello.",
		"{names} are new. Come say hi to them.",
		"Welcome to {guild}, {names}. Everyone, come say hi.",
		"{names} have joined us. {count} new people, so let's hear some hellos.",
		"Say hi to {names}, all new today.",
		"{count} newcomers: {names}. Come say hi, everyone.",
		"{names} just joined. If you're running something, bring them along.",
		"Welcome {names}! That's {count} more friends for quests and dungeons.",
		"{names} are new. More friends around for quests and dungeon groups.",
		"{count} new members today: {names}. A group with them would be a great welcome.",
		"Welcome {names}! A dungeon group would be a fun way to meet them.",
		"{names} have joined. If you're putting a group together, see if they'd like to come.",
		"New today: {names}. Show them around if you have a moment.",
		"Welcome {names} to {guild}! Anyone running something, there are new friends to bring along.",
		"{count} joined: {names}. Sounds like a good excuse to start a group.",
		"{names} are in. If anyone's organizing something, there are new people to invite.",
		"Welcome, {names}! Glad you're here.",
		"{names} have joined {guild}. Welcome!",
		"New members: {names}. Welcome aboard!",
		"{names} are with us. Welcome, everyone!",
		"{count} new: {names}. Welcome in.",
		"Welcome aboard, {names}.",
		"Say hello to {names}, everyone.",
		"{names} joined today. Welcome, all!",
		"Our newest: {names}. Glad to have you.",
		"{names}, welcome to {guild}.",
		"Joining today: {names}. Welcome!",
		"Welcome {names}, all {count} of you.",
		"{count} people joined at once. Welcome, {names}!",
		"{names} all joined together. Welcome, all of you.",
		"Welcome {names}! The guild just grew by {count}.",
		"{names} have joined. That's {count} more friendly faces in chat.",
		"{count} at once: {names}. Welcome, glad you're all here.",
		"Welcome {names}. Say hi in guild chat whenever you like, glad to have you here.",
		"{names} just joined. Welcome, everyone, great to have you.",
		"Welcome to {guild}, {names}. That's {count} of you, so settle in and enjoy it.",
		"{names} are in. Welcome, all!",
		"{count} new members: {names}. Let's say hi!",
		"Welcome {names} to {guild}. Say hi and share what you're playing.",
		"{names} just joined. Say hi and tell them what you're up to.",
		"{count} new today: {names}. If you play the same class as one of them, say hi.",
		"Welcome {names}! Hope you're all enjoying what you're working on.",
		"{names} are new. Say hello and help them feel at home.",
		"Welcome {names}. Everyone on right now, come say hi.",
		"{count} joined: {names}. Share what you're up to this week so they can join in.",
		"{names} have joined {guild}. Tips for them are welcome.",
		"Welcome {names}. If you have a good tip, pass it on to them.",
		"{names} are here. Share which dungeons are worth running if you have a favorite.",
		"Welcome {names}, all new to {guild} today.",
		"{count} people joined today: {names}. Welcome, everyone.",
		"{names} have joined us. Glad to have you.",
		"Welcome {names}! That's {count} more people to group with.",
		"{names} joined at about the same time. Welcome, all of you.",
		"{count} more in {guild}: {names}. Say hi.",
		"Welcome {names}! Great to see so many new people at once.",
		"{names} are our newest. Make yourselves at home, glad to have you all here.",
		"Welcome {names}. Glad you're all here.",
		"{count} new arrivals: {names}. Make them welcome.",
		"{names} joined together. Welcome to {guild}, all of you.",
		"Everyone, this is {names}. {names}, this is everyone.",
		"Welcome {names}, glad to have all of you.",
		"{count} new members just joined: {names}. Welcome!",
		"Say hi to {names}, our {count} newest.",
		"{names} have joined the guild. Hellos all around!",
		"Welcome in, {names}. Jump into chat whenever.",
		"{names} just joined us. Welcome aboard, all of you.",
		"{count} joined: {names}. Welcome to {guild}.",
		"{names} are new here. Say hi and make them feel at home.",
		"Welcome {names}! Good to have you all.",
		"{names} just arrived. Welcome in, everyone!",
		"{count} new: {names}. Everyone say hi.",
		"Welcome {names} to {guild}. Great to have you all at once.",
		"{names} have joined. Say hi to whichever one you see first.",
		"{count} newcomers today: {names}. Welcome!",
		"{names} are with us now. Glad to have you all.",
		"Welcome {names}! {count} new people in one go, great to have you.",
	},
}

Schema.MIGRATIONS = {
	--- v1 -> v2: the level cap stops being a stored number.
	---
	--- v1 pinned scan.maxLevel at 80 and the config rule refused more, so the
	--- addon could not reach the levels where most of the population sits.
	--- Anyone still carrying the old default is moved to auto; a genuinely
	--- customised value is left alone, because it was a choice.
	[1] = function(db)
		if db.scan and db.scan.maxLevel == 80 then
			db.scan.maxLevel = 0
		end
		return db
	end,

	--- v2 -> v3: hand-tuned bands give way to a discovered partition.
	---
	--- The old `bands` list and the old group keys are dropped rather than
	--- translated. A fixed band cannot be mapped onto a discovered one without
	--- inventing a correspondence -- 71-80 straddles two of them -- and
	--- inventing one would poison the very statistics the split machinery now
	--- carries across properly.
	[2] = function(db)
		if db.scan then db.scan.bands = nil end
		db.scan = db.scan or {}
		db.scan.partitions = {}
		if db.schedulerState then
			db.schedulerState.groups = {}
			db.schedulerState.current = {}
			db.schedulerState.seen = {}
			db.schedulerState.seenCount = 0
		end
		return db
	end,

	--- v3 -> v4: drop `levelBandSize`, which stopped controlling anything when
	--- bands became discovered rather than configured.
	---
	--- Dead settings are not harmless. An invariant still enforced it against
	--- the level range -- `levelBandSize <= maxLevel - minLevel + 1` -- so with
	--- the default 10 still sitting in the file, setting an explicit window
	--- narrower than ten levels was REFUSED, citing a band size that divided
	--- nothing. Someone asking to search 85-90 was told their band was too
	--- wide for a band that no longer existed.
	[3] = function(db)
		if db.scan then db.scan.levelBandSize = nil end
		return db
	end,

	--- v4 -> v5: the queue goes back to first in, first out.
	---
	--- `newestFirst` and `highestLevelFirst` reordered people who had already
	--- been shown to the operator, so the list stopped matching the order they
	--- arrived in. Both came from wanting the SEARCH to favour high levels,
	--- which is a statement about which query to send rather than about who to
	--- act on once found; the scheduler already does that, by learning.
	---
	--- The whole `queue` table goes, since these were all of it.
	[4] = function(db)
		db.queue = nil
		return db
	end,
	--- v5 -> v6: put a split range back together as soon as it fits again.
	---
	--- The merge ceiling is `resultCap * mergeHeadroom`, and a headroom of 0.5
	--- meant two halves had to return fewer than 25 rows BETWEEN them before
	--- they rejoined -- while the split that separated them happened at 50. A
	--- range therefore stayed split long after 1-90 would have fitted: live
	--- data had paladin at 47.7 rows across its two halves and druid at 49.3,
	--- both comfortably under the cap, both still being queried twice.
	---
	--- 1.0 makes the two tests the same predicate on the same quantity: split
	--- when a query actually returns the cap, merge when the halves predict
	--- less than it. The anti-thrash guard is not this ratio -- it is the
	--- direct one, that a range whose last query truncated is not quiet.
	---
	--- Only moved for anyone still on the old default. A hand-set value was a
	--- choice, as in the v1 migration.
	[5] = function(db)
		if db.scan and db.scan.mergeHeadroom == 0.5 then
			db.scan.mergeHeadroom = 1.0
		end
		return db
	end,

	--- v6 -> v7: greetings are sent automatically, and in batches.
	---
	--- Nothing to convert -- both settings are new and Reconcile fills them
	--- from the defaults. The version bump exists so the change is dated, and
	--- so a database written by v7 is refused by a v6 client rather than
	--- silently losing the fields.
	[6] = function(db)
		-- Greetings are automatic and batched from here on. Both new settings
		-- are filled from the defaults by Reconcile; the version bump exists so
		-- the change is dated and so a v7 database is refused by a v6 client
		-- rather than silently losing them.
		--
		return db
	end,

	--- v7 -> v8: the welcome goes to both channels by default.
	---
	--- A SEPARATE VERSION, and that is the point. This change was first written
	--- into the v6 -> v7 migration above, which had already run on the live
	--- database -- so it would never have executed there. **A migration is a
	--- one-shot keyed to a version number; amending one after it has shipped
	--- reaches nobody who already passed it**, silently, because the code looks
	--- exactly as though it does the work.
	---
	--- Moves anyone still on the old default, and leaves a chosen value alone:
	--- the same rule as v1, and "WHISPER" is indistinguishable from never having
	--- touched the setting, because it WAS the default.
	[7] = function(db)
		if db.pipeline and db.pipeline.welcomeChannel == "WHISPER" then
			db.pipeline.welcomeChannel = "BOTH"
		end
		return db
	end,

	--- v8 -> v9: the welcome channel becomes two independent switches.
	---
	--- Derived from the old string rather than defaulted, so a player who had
	--- deliberately chosen GUILD-only keeps it. A missing or unrecognised value
	--- falls through to both-on, which is the new default and matches what v8
	--- had just set anyway.
	---
	--- `welcomeChannel` is NOT deleted. Reconcile keeps unrecognised keys on
	--- purpose -- they may belong to a newer version the player downgraded from
	--- -- and the same courtesy applies going forward: leaving it costs one dead
	--- string and makes this migration re-runnable against a restored backup.
	[8] = function(db)
		local pipeline = db.pipeline
		if type(pipeline) ~= "table" then return db end

		local channel = pipeline.welcomeChannel
		if channel == "WHISPER" or channel == "GUILD" or channel == "BOTH" then
			pipeline.welcomeWhisper = (channel ~= "GUILD")
			pipeline.welcomeGuild   = (channel ~= "WHISPER")
		end
		return db
	end,

	--- v9 -> v10: wider and warmer greeting pools.
	---
	--- ONLY IF UNTOUCHED. The seeds are compared line for line against exactly
	--- what v9 shipped, and a pool that differs by so much as one edited word is
	--- left completely alone. Same rule as v1's level cap and v8's channel: a
	--- value indistinguishable from the default is treated as never having been
	--- chosen, and anything else is someone's writing.
	---
	--- Recorded here rather than read from Templates.lua, and that is the point
	--- of a migration: it has to compare against what the PREVIOUS version
	--- shipped, and that list no longer exists anywhere else once Templates.lua
	--- moves on. A migration that reads the current defaults compares the new
	--- seeds against themselves and never matches.
	[9] = function(db)
		local FLAG = FLAG_FOR

		local WAS = {
			welcomeTemplates = {
				"Welcome to {guild}, {name}! Shout if you need anything.",
				"Glad to have you with us {name} — make yourself at home.",
				"Welcome aboard {name}! Ask away if you have questions.",
			},
			welcomeGuildTemplates = {
				"Welcome {name} to {guild}!",
				"Say hi to {name}, just joined us.",
				"{name} has joined {guild} — welcome!",
			},
			welcomeGroupTemplates = {
				"Welcome {names} to {guild}!",
				"Say hi to {names}, all just joined us.",
				"{names} have joined {guild} — welcome, all of you!",
			},
		}

		-- THE PITCH POOL IS TOPPED UP, NOT REPLACED, and the asymmetry is the
		-- point. Greetings are plain strings with no history, so replacing them
		-- costs nothing. Recruitment templates carry ids, and every recorded
		-- send, reply and join is filed under an id -- clearing the pool would
		-- orphan exactly the conversion data the templates exist to produce.
		--
		-- So this clears only the FLAG. Templates:OnInit reseeds skipping any
		-- text already present, which appends the new pitches and leaves the
		-- original four with their ids and their statistics intact.
		local WAS_PITCH = {
			"Hey {name}, we're recruiting for {guild} — friendly guild, active most nights. Interested?",
			"Hi {name}! {guild} is looking for more people to run stuff with. Want an invite?",
			"Hey {name}, saw you're unguilded — {guild} has room if you're looking. No pressure either way.",
			"Hi {name}, {guild} is recruiting and we'd be happy to have you. Let me know if you want in.",
		}

		local pitches = db.templates
		local pitchUntouched = type(pitches) == "table" and #pitches == #WAS_PITCH
		if pitchUntouched then
			for i = 1, #WAS_PITCH do
				local template = pitches[i]
				if type(template) ~= "table" or template.text ~= WAS_PITCH[i] then
					pitchUntouched = false
					break
				end
			end
		end
		if pitchUntouched then db.templatesSeeded = nil end

		for field, shipped in pairs(WAS) do
			local pool = db[field]
			local untouched = type(pool) == "table" and #pool == #shipped
			if untouched then
				for i = 1, #shipped do
					if pool[i] ~= shipped[i] then untouched = false break end
				end
			end

			-- Cleared rather than refilled here. Templates:OnInit reseeds an
			-- unflagged pool from the CURRENT seeds, so this stays correct when
			-- the wording changes again -- restating the new text here would
			-- make this the second place it lives, and the two would drift.
			if untouched then
				db[field] = nil
				db[FLAG[field]] = nil
			end
		end

		return db
	end,

	--- v10 -> v11: widen a greeting pool the player has only PARTLY changed.
	---
	--- v9 -> v10 asked the question per POOL -- is this byte-identical to what
	--- shipped? -- and left all of it alone otherwise. Safe, and too coarse. The
	--- live database proved it: one greeting edited, "Shout if you need
	--- anything" to "Let me know if you need anything", made the whole pool count
	--- as the player's writing, so none of the nine new greetings arrived. They
	--- ended with ten pitches, ten guild lines, ten group lines and THREE
	--- whispers -- the one pool they had cared enough to touch was the one that
	--- stayed small.
	---
	--- The right granularity is per ENTRY. A line the player wrote is theirs; a
	--- line still exactly as shipped is not, and superseding it is what new
	--- wording is for:
	---
	---   * an entry matching a SUPERSEDED seed is dropped -- it is a default and
	---     it has been replaced
	---   * everything else is kept, untouched, in the order it was in
	---   * every current seed not already present is appended, by OnInit
	---
	--- AN EMPTY POOL STAYS EMPTY. Templates.lua flags seeding rather than driving
	--- it from emptiness for a stated reason -- "a user who deletes every
	--- template means it" -- and that has to hold here, or this migration becomes
	--- the thing that overrules them.
	[10] = function(db)
		local SUPERSEDED = {
			welcomeTemplates = {
				["Welcome to {guild}, {name}! Shout if you need anything."] = true,
				["Glad to have you with us {name} — make yourself at home."] = true,
				["Welcome aboard {name}! Ask away if you have questions."] = true,
			},
			welcomeGuildTemplates = {
				["Welcome {name} to {guild}!"] = true,
				["Say hi to {name}, just joined us."] = true,
				["{name} has joined {guild} — welcome!"] = true,
			},
			welcomeGroupTemplates = {
				["Welcome {names} to {guild}!"] = true,
				["Say hi to {names}, all just joined us."] = true,
				["{names} have joined {guild} — welcome, all of you!"] = true,
			},
		}

		for field, dead in pairs(SUPERSEDED) do
			local pool = db[field]
			if type(pool) == "table" and #pool > 0 then
				local kept = {}
				for i = 1, #pool do
					if not dead[pool[i]] then kept[#kept + 1] = pool[i] end
				end
				db[field] = kept

				-- Clearing the FLAG is what makes Templates:OnInit append the
				-- current seeds, skipping any already present. The seeds stay in
				-- one place that way, so this remains correct when they change
				-- again.
				db[FLAG_FOR[field]] = nil
			end
		end

		return db
	end,


	--- v11 -> v12: a hundred greetings in each pool, and the em dash goes.
	---
	--- Ten per pool, rotated in order, meant the eleventh person to join heard
	--- what the first one heard. In a guild that took 79 members in four days
	--- that is the same evening, and guild chat showed it: the same two lines
	--- over and over within the hour. The seeds are now a hundred each.
	---
	--- Eleven shipped lines are dropped here rather than kept, because each has
	--- been reworded rather than replaced -- an em dash, which is the single
	--- clearest tell that a message was drafted rather than typed, swapped for a
	--- comma. Keeping both would leave the giveaway in rotation next to its own
	--- fix.
	---
	--- Same granularity as v10, and for the same reason: an entry the player
	--- wrote is theirs and is untouched. Clearing the flag is what makes
	--- Templates:OnInit append the current seeds, and Seed() skips what is
	--- already there, so this is safe to run against a database that somehow
	--- already holds them.
	[11] = function(db)
		local SUPERSEDED = {
			welcomeTemplates = {
				["Welcome to {guild}, {name}! I'm {recruiter} — I'm the one who invited you, so I'm your person for anything confusing."] = true,
				["Hey {name}, welcome to {guild}. If you ever want a group for something, ask in guild chat — someone usually bites."] = true,
				["{name}! Good to have you. Ask me anything, even the obvious stuff — everyone here was new once."] = true,
				["Welcome, {name}. I'm {recruiter}. If guild chat is quiet, whisper me instead — I'd rather you asked than wondered."] = true,
				["Hey {name}, you're in. Nothing you need to do right now — but guild chat is the place when you want company."] = true,
				["Glad to have you, {name}. Whisper {recruiter} — that's me — if you need anything at all."] = true,
			},
			welcomeGuildTemplates = {
				["{name} just joined us — someone say hello so {name} knows we're here."] = true,
				["{name} is one of us now — welcome aboard!"] = true,
			},
			welcomeGroupTemplates = {
				["Say hi to {names} — all just joined us."] = true,
				["Busy day — {names} all joined us. Welcome!"] = true,
				["Big welcome to {names} — glad to have you all."] = true,
			},
		}

		for field, dead in pairs(SUPERSEDED) do
			local pool = db[field]
			if type(pool) == "table" and #pool > 0 then
				local kept = {}
				for i = 1, #pool do
					if not dead[pool[i]] then kept[#kept + 1] = pool[i] end
				end
				db[field] = kept
				db[FLAG_FOR[field]] = nil
			end
		end

		return db
	end,

	--- v12 -> v13: greetings that did not make sense to the person reading them.
	---
	--- Every greeting goes to somebody the player whispered cold and invited
	--- (Tracking/Observer.lua only greets a join the ledger contacted). So
	--- "What brought you looking for a guild?" asks a question the player
	--- already knows the answer to: they did not come looking, we found them.
	--- The same pass took out what was never true or could not be known when the
	--- line is sent -- "we don't track anything about anybody" (GuildHall does),
	--- a guild bank "disgrace" and "four rules" nobody wrote, "tonight" and "still
	--- awake" for a join at 9am,
	--- and "most of a group" for a batch of two. Thirty lines, reworded one
	--- for one, so each pool stays at a hundred.
	---
	--- Same shape as v11: only the exact shipped text is dropped, so anything the
	--- player wrote or edited is theirs and untouched, and clearing the flag is
	--- what makes Templates:OnInit append the reworded seeds.
	[12] = function(db)
		local SUPERSEDED = {
			welcomeTemplates = {
				["Welcome {name}. What brought you looking for a guild?"] = true,
				["{name}, welcome in. Anything you want from a guild that you didn't get from the last one?"] = true,
				["Welcome {name}. If you came for a serious raid team, I'd be honest, that's not us yet."] = true,
				["Welcome aboard {name}. We don't track anything about anybody. Come and go as you like."] = true,
				["Hi {name}, you've joined the least demanding guild on Blackrock. That's deliberate."] = true,
				["Hi {name}! No pressure of any kind here, and I mean that structurally, there's nothing to be under pressure about."] = true,
				["Welcome {name}! You've joined on a good week, people are actually talking."] = true,
				["Hey {name}, welcome. Fair warning, guild chat gets silly after about ten at night."] = true,
				["Hi {name}! Welcome aboard. The guild bank is a disgrace but the people are fine."] = true,
				["Welcome {name}. I'd say read the rules but there are four and all four are obvious."] = true,
				["{name}, welcome. I promise the guild is more alive than the MOTD suggests."] = true,
				["Hi {name}, glad you joined. What's the character you'd rather be on?"] = true,
				["Glad you came, {name}. Welcome to {guild}."] = true,
			},
			welcomeGuildTemplates = {
				["Welcome aboard {name}! Someone beat me to saying hi."] = true,
				["{name} just joined and is leveling. Anyone running that content, take {name} along."] = true,
				["{name} just joined. If you know the leveling zones better than me, that's most of you, help {name} out."] = true,
				["Welcome {name}! The guild bank remains a disgrace, but you're very welcome."] = true,
				["{name} has joined. Roll call for anyone still awake."] = true,
				["{name} joined today. What's everyone else up to tonight, {name} may as well know."] = true,
				["{name} is new. Who's on tonight and what for?"] = true,
				["New member {name}. Somebody who actually knows the game, take this one."] = true,
			},
			welcomeGroupTemplates = {
				["Busy evening. {names} are all new. Say hello."] = true,
				["{count} newcomers tonight: {names}. Welcome!"] = true,
				["Welcome {names}. That's a good week's worth in one evening."] = true,
				["{names} just joined and most are leveling. Anyone running that content, take them along."] = true,
				["Welcome {names}! Plenty of you now for a five man."] = true,
				["{count} joined: {names}. That's most of a group right there."] = true,
				["Welcome {names}! Who else is on tonight?"] = true,
				["{names} are in. The guild bank is still a disgrace. Welcome!"] = true,
				["{names} are with us now. Glad you all found us."] = true,
			},
		}

		for field, dead in pairs(SUPERSEDED) do
			local pool = db[field]
			if type(pool) == "table" and #pool > 0 then
				local kept = {}
				for i = 1, #pool do
					if not dead[pool[i]] then kept[#kept + 1] = pool[i] end
				end
				db[field] = kept
				db[FLAG_FOR[field]] = nil
			end
		end

		return db
	end,

	--- v13 -> v14: the shipped words rewritten, in place, where they are still
	--- exactly as shipped.
	---
	--- The guild lead, 2026-10-29: "also i have some addon that sends messages
	--- for me, it's got a bunch of messages it uses, i'd like those improved.
	--- something seems cheesy and lame about a lot of them". 245 of the 310
	--- seeds were reworded; the other 65 were already plain and are unchanged.
	---
	--- THE LIVE POOL IS THIS FILE'S DATA, NOT Templates.lua. Seeds are copied
	--- into SavedVariables once, so a reworded seed reaches nobody who already
	--- has the old one -- the 2026-10-08 pronoun fix proved it, leaving 28 "them"
	--- lines in the live guild pool three weeks after the seeds stopped saying
	--- them. Those 28 are recognised here as well.
	---
	--- IN PLACE, AND THE FLAGS ARE LEFT ALONE, unlike v10 to v13. Each old text
	--- maps to exactly one new one, so it can take its predecessor's slot:
	---
	---   * a stored entry whose text is EXACTLY an old seed becomes its rewrite,
	---     in the same position
	---   * a PITCH keeps its id, and an id is what every recorded send, reply and
	---     join is filed under (Tracking/Stats.lua), so its history carries over
	---     to the new words -- the stats view shows the discontinuity
	---   * anything else -- a line the player wrote or edited by so much as a
	---     character -- is theirs and is not touched
	---   * a seed the player DELETED stays deleted: no flag is cleared, so
	---     Templates:OnInit appends nothing
	---   * if the rewrite is somehow already in the pool, a greeting's old copy
	---     is dropped rather than doubled, and a pitch's old copy is left alone,
	---     because dropping a pitch would orphan its history
	---
	--- Literal on both sides, on purpose: a migration is pinned to what v13
	--- shipped and what v14 ships. A later rewording is the next migration's
	--- job, and reading the CURRENT seeds here would make this one silently
	--- change meaning the day they move.
	[13] = function(db)
		return Reword(db, REWORDED_V14)
	end,

	--- v14 -> v15: the warmth pass.
	---
	--- The guild lead, 2026-10-29 16:12, about "{name}, welcome. A hi in chat is
	--- all anyone expects.": "\"is all anyone expects\" - seems kinda harsh".
	--- The v14 rewrite took the cheese out and overcorrected into terms and
	--- conditions -- "nothing is required of you", "worst case nobody's on",
	--- "ask {name}" -- so 227 seeds are reworded again to read as invitations.
	---
	--- Same rules as v13 -> v14, through the same Reword: a stored message is
	--- replaced only when it is exactly the v14 text, in its own slot. A v13
	--- database runs both in sequence, so it lands on v15 too. Ids are kept, so
	--- recorded stats follow the words.
	[14] = function(db)
		return Reword(db, REWORDED_V15)
	end,

	--- v15 -> v16: the guild raids now, and joining is a choice.
	---
	--- The guild lead, 2026-10-29 16:20: "we are going to start raiding, but
	--- it's opt in." Lines that said there were no signups, no attendance, no
	--- raid team or "nothing to opt into" now contradict that, and a few lines
	--- in each pool mention the raids as an invitation. Nothing claims a night,
	--- a schedule, a difficulty or progression, because none is established.
	--- 19 seeds reworded. Same rules as before, through the same Reword.
	[15] = function(db)
		return Reword(db, REWORDED_V16)
	end,

	--- v16 -> v17: warm and completely fact-free for a brand-new Forever guild.
	---
	--- Strips every raid promise, culture/guild-type label, invented rule,
	--- roster/veteran assumption, and Retail anachronism across all four pools,
	--- keeping only the two explicit facts confirmed ("alts are welcome" and
	--- "guild Discord"). 52 seeds reworded in place through Reword, preserving
	--- pitch ids, conversion statistics, deletions, and player-edited lines.
	[16] = function(db)
		return Reword(db, REWORDED_V17)
	end,

	--- v17 -> v18: replace false-positive "guild recruiting" seed keyword with
	--- "guilds recruiting" (deduped) so other guilds' recruitment advertisements
	--- ("<Guild> casual guild recruiting!") stop queueing their own recruiters.
	[17] = function(db)
		local list = db.chatKeywords
		if type(list) == "table" and #list > 0 then
			local out = {}
			local seen = {}
			for i = 1, #list do
				local item = list[i]
				if type(item) == "string" then
					local norm = item:lower():gsub("^%s+", ""):gsub("%s+$", "")
					if norm == "guild recruiting" then
						item = "guilds recruiting"
						norm = "guilds recruiting"
					end
					if norm ~= "" and not seen[norm] then
						seen[norm] = true
						out[#out + 1] = item
					end
				end
			end
			db.chatKeywords = out
		end
		return db
	end,

	--- v18 -> v19: strip stranger-style self-introductions ("I'm {recruiter}",
	--- "this is {recruiter}, the one behind the invite", "I'm the one who sent
	--- the invite") from shipped pitches and welcome whispers in place, keeping
	--- pitch ids, conversion statistics, deletions, and player-edited lines.
	[18] = function(db)
		return Reword(db, REWORDED_V19)
	end,

	--- v19 -> v20: no questions in any welcome. Rewrites the shipped welcome
	--- lines that asked something as statements, in place, leaving anything
	--- the player wrote or deleted exactly as it was.
	[19] = function(db)
		return Reword(db, REWORDED_V20)
	end,

	--- v20 -> v21: auto-decline detection removed.
	---
	--- The player, 2026-11-14: "declined instantly is not needed in forever -
	--- guild invites aren't automatic." The instant/automatic decline split is
	--- gone, so the fields that only it wrote are dropped rather than kept
	--- inert: Reconcile keeps unrecognised keys on purpose (they may belong to
	--- a newer build), so without this they would sit in GuildKeeperDB forever.
	---
	--- Dropped: `autoDeclined` and `declineLatency` on every ledger entry, the
	--- `autoDeclines` counter in every stats bucket, the `stats.declineLatency`
	--- histogram and the `tracking.autoDeclineWindow` setting. An entry that
	--- was auto-declined was ALSO stamped `declined` / `declinedAt`, and every
	--- auto-decline was also counted in `declines`, so nothing a plain decline
	--- relies on is lost and the player stays ineligible exactly as before.
	[20] = function(db)
		if type(db.guilds) == "table" then
			for _, bucket in pairs(db.guilds) do
				if type(bucket) == "table" and type(bucket.entries) == "table" then
					for _, entry in pairs(bucket.entries) do
						if type(entry) == "table" then
							entry.autoDeclined = nil
							entry.declineLatency = nil
						end
					end
				end
			end
		end

		local stats = db.stats
		if type(stats) == "table" then
			stats.declineLatency = nil
			if type(stats.total) == "table" then stats.total.autoDeclines = nil end
			for _, collection in ipairs({ "templates", "sources" }) do
				if type(stats[collection]) == "table" then
					for _, counts in pairs(stats[collection]) do
						if type(counts) == "table" then counts.autoDeclines = nil end
					end
				end
			end
		end

		if type(db.tracking) == "table" then
			db.tracking.autoDeclineWindow = nil
		end

		return db
	end,

	--- v21 -> v22: bring back the replies lost to tonight's reloads.
	---
	--- 2.4.12 saves a waiting reply on its ledger entry (`replyState` and
	--- friends, Data/Ledger.lua). Entries written before it carry `replied`
	--- and nothing else, so a reply that was still open when the player
	--- reloaded is indistinguishable from one that was answered -- and on
	--- 2026-11-14 that was 461 entries, among them Knott Shur's "What is your
	--- guild all about?" (Forever/Guides/AddonDevelopment.md §1m).
	---
	--- So, ONCE: every entry that replied, inside the restore window,
	--- with no invite, join, refusal, decline or "already in a guild" since,
	--- is marked open as a [QUESTION] -- the safe kind, which never arms an
	--- invite. Their words were never saved; the row says so (REPLY_TEXT_NOT_SAVED)
	--- rather than inventing any. The login after this puts them back
	--- (Observer.RestoreReplies), which still drops anyone now on the roster.
	---
	--- A demoted (marker) entry needs no test of its own: demotion drops
	--- `repliedAt`, so it never passes the window check. Mutation testing
	--- showed a tier check here was unreachable, so it is not written.
	---
	--- Exactly once because it is a migration: an entry closed after this is
	--- `closed`, and nothing marks it open again but a new whisper.
	[21] = function(db)
		local hours = 48
		local saved = type(db.pipeline) == "table" and db.pipeline.restoreReplyHours or nil
		if type(saved) == "number" and saved >= 1 and saved <= 168 then hours = saved end
		local now = time()
		if type(db.guilds) == "table" then
			for _, bucket in pairs(db.guilds) do
				if type(bucket) == "table" and type(bucket.entries) == "table" then
					for _, entry in pairs(bucket.entries) do
						if type(entry) == "table" and entry.replied == true
							and entry.replyState == nil
							and not (entry.invited or entry.joined or entry.refused
								or entry.declined or entry.guilded)
							and type(entry.repliedAt) == "number"
							and now - entry.repliedAt <= hours * 3600 then
							entry.replyState = "open"
							entry.replyKind = "question"
							entry.lastReplyAt = entry.repliedAt
						end
					end
				end
			end
		end
		return db
	end,

	--- v22 -> v23: the Info message says "Over 400 people" (the player,
	--- 2026-11-14: "update the info thing to say over 400 people have joined").
	--- Repair had already written the 2.4.11 default into saved data, so a new
	--- default alone would never reach anyone. Replaced ONLY when the saved text
	--- is still exactly the old default; an edited message is the player's own.
	[22] = function(db)
		local p = db.pipeline
		local old = Schema.OLD_TEXTS_V22   -- the guild's own texts (GuildKeeper/Data/GuildLines.lua); absent without GuildKeeper
		if old and type(p) == "table" and p.infoMessage == old.infoMessage then
			p.infoMessage = old.becomes
		end
		return db
	end,

	--- v23 -> v24: the welcome's follow-up message (2.4.13).
	---
	--- Repair would fill the default in on its own; this is written out so
	--- the one rule that matters is stated and tested where it happens: the
	--- default goes in ONLY where the setting is absent. An empty string is
	--- the player having turned it off, and a string of their own is theirs,
	--- so both are left exactly as they are.
	[23] = function(db)
		local p = db.pipeline
		if type(p) == "table" and p.welcomeFollowup == nil then
			p.welcomeFollowup = Schema.DEFAULTS.pipeline.welcomeFollowup
		end
		return db
	end,

	--- v24 -> v25: the Info message and the welcome's follow-up say what the
	--- guild now is (2.4.14): two guilds of one name, on retail and Forever,
	--- and coming soon to Mists of Pandaria Classic.
	---
	--- Repair had already written the old defaults into saved data, so new
	--- defaults alone would reach nobody (the v22 -> v23 lesson). Each text is
	--- replaced ONLY when it is still exactly what shipped before; an empty
	--- follow-up is the player having turned it off, and an edited text is
	--- theirs, so both are left as they are. The OLD texts are written out
	--- here rather than read from anywhere, because the defaults have moved on.
	[24] = function(db)
		local p = db.pipeline
		-- the guild's own texts (GuildKeeper/Data/GuildLines.lua); without GuildKeeper no saved text can be one
		if type(p) ~= "table" or not Schema.OLD_TEXTS_V24 then return db end
		if p.infoMessage == Schema.OLD_TEXTS_V24.infoMessage then
			-- The one-text form; v31 -> v32 below makes it lines. (The default
			-- itself is lines since 2.5.9, which this step must not write.)
			p.infoMessage = Schema.INFO_TEXT_V31
		end
		if p.welcomeFollowup == Schema.OLD_TEXTS_V24.welcomeFollowup then
			p.welcomeFollowup = Schema.DEFAULTS.pipeline.welcomeFollowup
		end
		return db
	end,

	--- v25 -> v26: short guild-chat greetings, and the old ones retired, not
	--- deleted.
	---
	--- The guild lead, 2026-11-16, approving shorter guild-chat lines: "ok make
	--- fixes as above. But I like using sentences correctly. so ~80% of them can
	--- have proper capitalization and periods or w/e", then: "but keep the old
	--- stuff too I guess, at least in notes, but disabled? I don't want to lose
	--- them".
	---
	--- Each guild-chat or group greeting still EXACTLY as v25 shipped it moves,
	--- in its pool's order, to `welcomeRetired[channel]`: kept, never sent, and
	--- one tick away from active on the Welcome messages page. A line the player
	--- wrote or edited is theirs and stays active. Clearing the pool's flag makes
	--- Templates:OnInit append the new seeds (Seed skips any already present).
	--- A pool the player emptied stays empty and unseeded, as in v11: an empty
	--- pool means "do not greet here". The cursors are dropped because the
	--- pools they pointed into have changed.
	[25] = function(db)
		local retired = type(db.welcomeRetired) == "table" and db.welcomeRetired or {}
		local CHANNEL = { welcomeGuildTemplates = "GUILD", welcomeGroupTemplates = "GROUP" }
		for field, channel in pairs(CHANNEL) do
			local pool = db[field]
			if type(pool) == "table" and #pool > 0 then
				local shipped = {}
				for _, text in ipairs(Schema.RETIRED_V26[field]) do shipped[text] = true end
				local kept = {}
				local gone = type(retired[channel]) == "table" and retired[channel] or {}
				for i = 1, #pool do
					if shipped[pool[i]] then gone[#gone + 1] = pool[i] else kept[#kept + 1] = pool[i] end
				end
				db[field] = kept
				retired[channel] = gone
				db[FLAG_FOR[field]] = nil
			end
		end
		db.welcomeRetired = retired
		if type(db.welcomeCursors) == "table" then
			db.welcomeCursors.GUILD, db.welcomeCursors.GROUP = nil, nil
		end
		return db
	end,

	--- v26 -> v27: the Info message says "Over 500 people" (the guild lead,
	--- 2026-11-16: "we are now over 500 people, so update the info thing").
	--- Same rule as v22 -> v23: replaced ONLY when the saved text is still
	--- exactly the 2.4.14 default; an edited message is the player's own.
	[26] = function(db)
		local p = db.pipeline
		local old = Schema.OLD_TEXTS_V26   -- the guild's own texts (GuildKeeper/Data/GuildLines.lua); absent without GuildKeeper
		if old and type(p) == "table" and p.infoMessage == old.infoMessage then
			p.infoMessage = old.becomes
		end
		return db
	end,

	--- v27 -> v28: the basic guild-chat welcome (2.5.5). The guild lead,
	--- 2026-11-16: "can i get something that will just do the basic welcome? No
	--- random thing. Welcome to \"[name]\" - one at a time?". Turns HIS saved
	--- settings to it: one fixed line, one person at a time. The wait and the
	--- skip are left on (repair fills them), each switchable. Nothing is
	--- removed: the line pools and retired lines stay for random to use again.
	[27] = function(db)
		if type(db.pipeline) ~= "table" then db.pipeline = {} end
		db.pipeline.welcomeGuildRandom = false
		db.pipeline.welcomeGuildGroup = false
		return db
	end,

	--- v28 -> v29: the guild-chat line's wait, greeting words and protection
	--- time become settings (2.5.6). New keys only, filled by repair with the
	--- values 2.5.5 had built in; a key that is somehow already there and of
	--- the right type is his and is kept. Written out so the version moves
	--- and the rule is stated where it happens.
	[28] = function(db)
		if type(db.pipeline) ~= "table" then return db end
		local defaults = Schema.DEFAULTS.pipeline
		for _, key in ipairs({ "welcomeGuildWaitMin", "welcomeGuildWaitMax",
			"welcomeGuildGreetings", "welcomeGuildGreetedFor" }) do
			if type(db.pipeline[key]) ~= type(defaults[key]) then
				db.pipeline[key] = defaults[key]
			end
		end
		return db
	end,

	--- v29 -> v30: the whisper gate (2.5.7). Two new keys, on and 5 seconds.
	--- Same rule as v28 -> v29: a key already there and of the right type is
	--- his and is kept; anything else gets the default, so a 2.5.6 save comes
	--- up with the gate ON, which is what he asked for.
	[29] = function(db)
		if type(db.pipeline) ~= "table" then return db end
		local p, wanted = db.pipeline, Schema.DEFAULTS.pipeline
		for _, key in ipairs({ "whisperGate", "whisperGateWait" }) do
			if type(p[key]) ~= type(wanted[key]) then p[key] = wanted[key] end
		end
		return db
	end,

	--- v30 -> v31: the band pattern (2.5.8). One new table under `scan`, the
	--- pattern Make bands remembers. A pattern already there with three
	--- numbers is kept; anything else becomes the default (window bottom to
	--- cap, 5 levels each). The band list itself is not touched.
	[30] = function(db)
		if type(db.scan) ~= "table" then return db end
		local bp = db.scan.bandPattern
		local good = type(bp) == "table" and type(bp.from) == "number"
			and type(bp.to) == "number" and type(bp.every) == "number"
		if not good then db.scan.bandPattern = { from = 0, to = 0, every = 5 } end
		return db
	end,

	--- v31 -> v32: the Info message becomes one whisper to a line (2.5.9).
	--- The saved text is cut exactly where 2.5.8 cut it when sending -- runs
	--- of spaces and line breaks made one space, as Templates.Resolve did,
	--- then GK.Templates.SplitToFit, which for text without tokens is
	--- GK.SplitChat at 255 bytes -- so what he has today becomes the same
	--- whispers it sends today, each now its own box. A part with tokens that
	--- could take it over one whisper is cut once more. A blank text stays
	--- blank; anything not a string is left for repair to replace.
	[31] = function(db)
		local p = db.pipeline
		if type(p) ~= "table" or type(p.infoMessage) ~= "string" then return db end
		local flat = p.infoMessage:gsub("%s+", " ")
		local parts = GK.Text.SplitToFit(flat)
		p.infoMessage = table.concat(parts, "\n")
		return db
	end,

	--- v32 -> v33: "When someone says yes, invite them next" (2.5.10), on.
	--- Same rule as v28 and v29: a key already there and of the right type is
	--- his and is kept; anything else gets the default, so a 2.5.9 save
	--- behaves exactly as before until he turns it off.
	[32] = function(db)
		if type(db.pipeline) ~= "table" then return db end
		if type(db.pipeline.yesInviteNext) ~= "boolean" then
			db.pipeline.yesInviteNext = Schema.DEFAULTS.pipeline.yesInviteNext
		end
		return db
	end,

	--- v33 -> v34: the daily message of the day on (2.5.14). 2.5.12 shipped it
	--- off; his standing decision, 2026-11-20 19:09: "it can be fully automatic
	--- nothing needed from me". A 2.5.12 save holding `false` holds the old
	--- default, not a choice (2.5.12 shipped that same evening, before he had
	--- played on it), so it is turned on once; from here his switch is his.
	[33] = function(db)
		if type(db.motd) == "table" and db.motd.enabled == false then
			db.motd.enabled = true
		end
		return db
	end,

	--- v34 -> v35: the guild-chat welcome says which person to join they are
	--- (2.5.17). The guild lead, 2026-11-20: "can my invites say the number of
	--- the guildie when they join?". His fixed line was still the shipped
	--- "Welcome, {name}!", the line every joiner gets with random lines off and
	--- the only one with no number of its own in it, so it takes {number}. A
	--- line he wrote himself is his and is left alone.
	[34] = function(db)
		if type(db.pipeline) == "table" and db.pipeline.welcomeGuildLine == "Welcome, {name}!" then
			db.pipeline.welcomeGuildLine = Schema.DEFAULTS.pipeline.welcomeGuildLine
		end
		return db
	end,

	--- v35 -> v36: the Forever rank ladder (2.6.0). The guild lead, 2026-11-21,
	--- dictated his ladder (Forever/GUILD-RANKS.md). The guild that holds his
	--- own "Remove Familiars" rule is marked to have the ladder installed; the
	--- install itself waits for the roster, because only the client knows
	--- which index each rank name has (Rules.InstallLadder, run from
	--- Rules:OnEnable). Nothing else is touched: a guild without that rule is
	--- offered the ladder on its Roster Rules page and decides there.
	[35] = function(db)
		if type(db.guilds) ~= "table" then return db end
		for _, bucket in pairs(db.guilds) do
			---@type table?
			local rules = type(bucket) == "table" and bucket.rules or nil
			if type(rules) == "table" and type(rules.list) == "table" and rules.ladder == nil then
				for _, rule in ipairs(rules.list) do
					if type(rule) == "table" and rule.action == "kick" and rule.name == "Remove Familiars" then
						rules.ladderPending = "forever-2026-11-21"
						break
					end
				end
			end
		end
		return db
	end,

	--- v36 -> v37 (2.12.0): the recruiting whisper "Always room for a friendly
	--- face." and the welcome "Glad to have a new friendly face" reworded in
	--- place (REWORDED_V37), only where the stored text is still exactly what
	--- shipped: an edited line, a deleted one, ids and statistics are kept.
	[36] = function(db)
		return Reword(db, REWORDED_V37)
	end,

}

--- Takes out what cannot be a saved queue (2026-12-02): a guild that is not a
--- table, a character whose save is not a table or has no row list, and a row
--- that is not a table. Rows that are tables are kept for Queue.Restore, which
--- reads each one again under today's rules and counts the damaged ones. Never
--- raises, whatever the file holds.
--- @return number removed
function Schema.RepairSavedQueues(db)
	if type(db) ~= "table" then return 0 end
	if type(db.savedQueues) ~= "table" then
		local had = db.savedQueues ~= nil
		db.savedQueues = {}
		return had and 1 or 0
	end
	local removed = 0
	local pipeline = type(db.pipeline) == "table" and db.pipeline or {}
	local hours = tonumber(pipeline.persistQueueHours) or 24
	local now = time()
	for guildKey, guild in pairs(db.savedQueues) do
		if type(guildKey) ~= "string" or type(guild) ~= "table" then
			db.savedQueues[guildKey] = nil
			removed = removed + 1
		else
			for charKey, saved in pairs(guild) do
				if type(charKey) ~= "string" or type(saved) ~= "table" or type(saved.rows) ~= "table" then
					guild[charKey] = nil
					removed = removed + 1
				elseif type(saved.savedAt) == "number" and hours > 0 and now - saved.savedAt > hours * 3600 then
					-- Every row in it is past the window (none is newer than the save): an alt or an
					-- old guild never logged into again is not kept for ever. Not counted as a loss.
					guild[charKey] = nil
				else
					for i, row in pairs(saved.rows) do
						if type(row) ~= "table" then
							saved.rows[i] = nil
							removed = removed + 1
						end
					end
				end
			end
			if next(guild) == nil then db.savedQueues[guildKey] = nil end
		end
	end
	return removed
end

--- Checks every guild's removal and departure lists (2026-12-04, Data/Departures.lua): `kicked` and `quits` live
--- in the guild's bucket, which the defaults cannot describe (guilds is keyed by guild), so Reconcile never looks
--- inside them. A list that is not a table, a record that does not validate or sits under the wrong key, and a
--- departure with no readable time are taken out and counted; departures too old to block anyone are dropped
--- uncounted. NO VERSION BUMP: the two lists are new keys made on first write, so there is nothing older to migrate,
--- and a bump would make the release before refuse the file (CONFIG_FROM_FUTURE) for nothing. Never raises.
--- @return number removed
function Schema.RepairDepartures(db)
	if type(db) ~= "table" or type(db.guilds) ~= "table" then return 0 end
	local departures = GK.Departures
	if not (departures and departures.RepairBucket) then return 0 end
	local removed = 0
	for _, bucket in pairs(db.guilds) do
		local ok, n = pcall(departures.RepairBucket, bucket)
		if ok and type(n) == "number" then removed = removed + n end
	end
	return removed
end

-- ---------------------------------------------------------------------------
-- Repair
-- ---------------------------------------------------------------------------

--- Recursively reconciles `saved` against `defaults` (Lib.Store.Reconcile).
---
--- Repairs the smallest broken unit: a leaf of the wrong type is replaced and
--- counted, while its siblings and its parent survive. Unrecognised keys are
--- KEPT rather than pruned -- they may belong to a newer version the user
--- downgraded from, and discarding them would be exactly the silent data loss
--- the requirement forbids. An absent key is filled and counted as a fill,
--- never as a loss.
---
--- @return table repaired, number lossCount, number filledCount
local Reconcile = GK.Lib.Store.Reconcile

Schema.Reconcile = Reconcile

--- The defaults the CORE repairs against: Schema.DEFAULTS less the paths owned by the members
--- registered when this runs (plan 1.2.8). A member repairs its own part at its own start, against
--- its own defaults, so the core must not also fill or replace it: a part whose member is registered
--- is left exactly as it is for that member to read, and a part whose member is NOT registered (not
--- installed, unticked, or not loaded yet) keeps being filled here as it always was. With no member
--- registered this is Schema.DEFAULTS itself, so the addon with no member folder repairs exactly as 2.8.5.
function Schema.CoreDefaults()
	local owned = GK.Members and GK.Members.OwnedPaths() or {}
	if #owned == 0 then return Schema.DEFAULTS end
	local defaults = Copy(Schema.DEFAULTS)
	for _, path in ipairs(owned) do
		local node, keys = defaults, {}
		for key in path:gmatch("[^.]+") do keys[#keys + 1] = key end
		for i = 1, #keys - 1 do
			node = type(node) == "table" and node[keys[i]] or nil
		end
		if type(node) == "table" and #keys > 0 then node[keys[#keys]] = nil end
	end
	return defaults
end

-- ---------------------------------------------------------------------------
-- Load
-- ---------------------------------------------------------------------------

--- Brings the saved variables table to the current schema, migrating and
--- repairing as needed, and reports what happened.
---
--- @param saved table|nil the raw SavedVariables table, possibly nil or damaged
--- @return table|nil db -- ready to use, or nil when the data is from a future version
function Schema.Load(saved)
	local defaults = Schema.CoreDefaults()
	if type(saved) ~= "table" or next(saved) == nil then
		local db = Copy(defaults)
		db.schemaVersion = Schema.VERSION
		db.addonVersion = GK.version
		return db
	end

	-- Forward migrations, one version at a time (Lib.Store.Migrate). Data
	-- from a NEWER GuildKeeper comes back nil and is not touched: migrating
	-- backwards is guesswork, and a user who downgrades briefly should not lose
	-- a year of ledger to it.
	--
	-- ON A COPY (2.8.0). The library stamps the current version on the table it
	-- migrates even when a step raises or is missing, and a step that raises
	-- part-way has already written into that table. Run on the saved table
	-- itself, one failed step therefore lost every later step for good: the
	-- table said "current" and no later login ran them (the suite's data
	-- review reproduced 13 steps lost on a version-22 file, and steps 28 to 35
	-- lost on a restamped copy of the guild lead's own file). So the walk runs
	-- on a deep copy, and the copy is used only when every step succeeded. A
	-- failed walk returns nil like newer data: the addon stays inert, the
	-- saved table is exactly as it was, logout writes it back unchanged, and
	-- the next login on a fixed build runs the steps again.
	--
	-- Unversioned data (no schemaVersion: from before versions existed) has no
	-- step to run and is repaired below, as before.
	local addonVersion = saved.addonVersion
	-- A version that is there but is not a number is damage, not "unversioned": read as
	-- 0 it would skip every step below and be repaired as if it predated versions.
	if saved.schemaVersion ~= nil and tonumber(saved.schemaVersion) == nil then
		GK.Warn(L["CONFIG_MIGRATION_FAILED"], 0, 0, Schema.VERSION)
		return nil
	end
	local found = tonumber(saved.schemaVersion) or 0
	if found > Schema.VERSION then
		GK.Warn(L["CONFIG_FROM_FUTURE"], tostring(addonVersion or "?"), tostring(GK.version))
		return nil
	end
	local db, reached = saved, found
	if found > 0 and found < Schema.VERSION then
		local migrated, _, upTo = GK.Lib.Store.Migrate(GK.Ledger.UnpackSaved(Copy(saved)), Schema.MIGRATIONS, Schema.VERSION)
		if not migrated or upTo < Schema.VERSION then
			GK.Warn(L["CONFIG_MIGRATION_FAILED"], found, upTo or found, Schema.VERSION)
			return nil
		end
		db, reached = migrated, upTo
	end
	if reached > found then
		GK.Print(L["CONFIG_MIGRATED"], found, reached)
	end

	GK.Ledger.UnpackSaved(db)   -- before the repair, and only once the data is known to be ours to use
	local repaired, losses, fills = Reconcile(db, defaults)
	if type(repaired.ui) == "table" then
		if type(repaired.ui.queueWidth) == "number" then
			repaired.ui.queueWidth = math.max(460, math.min(1100, math.floor(repaired.ui.queueWidth + 0.5)))
		end
		if type(repaired.ui.queueRows) == "number" then
			repaired.ui.queueRows = math.max(3, math.min(24, math.floor(repaired.ui.queueRows + 0.5)))
		end
	end
	losses = losses + Schema.RepairSavedQueues(repaired)
	losses = losses + Schema.RepairDepartures(repaired)
	repaired.schemaVersion = Schema.VERSION
	repaired.addonVersion = GK.version

	if losses > 0 then
		GK.Warn(L["CONFIG_REPAIRED_LOSS"], losses)
	elseif fills > 0 then
		GK.Debug(L["CONFIG_REPAIRED"])
	end

	return repaired
end
