select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Data/Config.lua" -- stamp
-- Config.lua
-- Layer: data. The settings store, and the rules that keep it valid.
--
-- REQUIREMENTS §11b.1 asks that invalid configuration be *prevented at the
-- point of entry* rather than detected afterwards. That is why validation
-- lives here and not in the Settings panel: a rule enforced only by the UI is
-- a rule that a slash command, a migration, or a second UI can walk straight
-- past. The store refuses bad values; the UI merely reports the refusal.
--
-- Two kinds of rule, and the difference matters:
--
--   * A RULE constrains one value on its own -- a level is an integer from 1
--     to 80. Checkable the instant it is typed.
--   * An INVARIANT constrains the config as a whole -- the minimum level
--     cannot exceed the maximum, and at least one source must be enabled.
--     Only checkable against a complete candidate state, which is why writes
--     are trialled before they are committed.

local ADDON, GK = ...
local L = GK.L

local Config = GK.NewModule("Config")

-- ---------------------------------------------------------------------------
-- Path access
-- ---------------------------------------------------------------------------

local function Split(path)
	local parts = {}
	for segment in path:gmatch("[^.]+") do
		parts[#parts + 1] = segment
	end
	return parts
end

local function GetIn(root, parts)
	local node = root
	for i = 1, #parts do
		if type(node) ~= "table" then return nil end
		node = node[parts[i]]
	end
	return node
end

local function SetIn(root, parts, value)
	local node = root
	for i = 1, #parts - 1 do
		local key = parts[i]
		if type(node[key]) ~= "table" then node[key] = {} end
		node = node[key]
	end
	node[parts[#parts]] = value
end

-- ---------------------------------------------------------------------------
-- Rules
-- ---------------------------------------------------------------------------
-- Only paths listed here are writable through Set. An unlisted path is
-- refused rather than silently accepted, so a typo in a slash command cannot
-- quietly create a setting that nothing reads.

Config.RULES = {
	["debug"] = { type = "boolean" },

	["pipeline.whisperEnabled"] = { type = "boolean" },
	-- The whisper gate (2.5.7). At least a second, so a confirmation that is
	-- merely slow is not overtaken; at most 30, so a whisper the server never
	-- answers cannot hold the buttons for long.
	["pipeline.whisperGate"]     = { type = "boolean" },
	["pipeline.whisperGateWait"] = { type = "number", integer = true, min = 1, max = 30 },
	-- When someone says yes: invite them next (on, as before 2.5.10) or keep
	-- whispering the queue and invite the yeses afterwards (off).
	["pipeline.yesInviteNext"]   = { type = "boolean" },
	-- One invite at a time (2.7.0, Pipeline/InviteFlow.lua): the next /ginvite
	-- waits for this one's answer, at most this many seconds.
	["pipeline.inviteWaitJoin"]    = { type = "boolean" },
	-- The Msg tick on the queue's strip (2.8.1): a row clicked goes under the big button.
	["pipeline.clickToWhisper"]    = { type = "boolean" },
	-- The "Skip after Info" tick on the queue's strip (3.1.0): Info on a row then skips it.
	["pipeline.infoThenSkip"]      = { type = "boolean" },
	["pipeline.inviteWaitSeconds"] = { type = "number", integer = true, min = 15, max = 600 },
	["pipeline.inviteEnabled"]  = { type = "boolean" },
	["pipeline.inviteOnReply"]  = { type = "boolean" },
	["pipeline.templateRotation"] = { type = "string", oneOf = { "random", "sequential" } },
	["pipeline.welcomeEnabled"] = { type = "boolean" },
	["pipeline.welcomeAuto"]   = { type = "boolean" },
	["pipeline.welcomeDelay"]  = { type = "number", min = 1, max = 60, integer = true },
	-- The lowest rank index (0 = guild master) that takes turns greeting while online (2026-12-09).
	["pipeline.welcomeOfficerRank"] = { type = "number", min = 0, max = 9, integer = true },
	-- Two independent booleans, not one three-valued string. Both off is a
	-- legal state and deliberately has no invariant: it means the same thing as
	-- welcomeEnabled off, and forbidding it would make the second box
	-- impossible to untick. See Core/Schema.lua.
	["pipeline.welcomeWhisper"] = { type = "boolean" },
	["pipeline.welcomeGuild"]   = { type = "boolean" },
	-- The guild-chat line's switches and its fixed line (2.5.5). Empty fixed
	-- line is legal: no guild-chat line while Random is off. 200 bytes leaves
	-- room for a long name in one chat line; the box's 100-letter cap is
	-- under it in either unit.
	["pipeline.welcomeGuildRandom"] = { type = "boolean" },
	["pipeline.welcomeGuildWait"]   = { type = "boolean" },
	["pipeline.welcomeGuildSkip"]   = { type = "boolean" },
	["pipeline.welcomeGuildGroup"]  = { type = "boolean" },
	["pipeline.welcomeGuildLine"]   = { type = "string", maxBytes = 200 },
	-- The rest of the guild-chat line's settings (2.5.6). Two minutes is the
	-- longest wait that still reads as a welcome; an hour is the longest
	-- protection worth having, and 0 turns it off.
	["pipeline.welcomeGuildWaitMin"]    = { type = "number", integer = true, min = 0, max = 120 },
	["pipeline.welcomeGuildWaitMax"]    = { type = "number", integer = true, min = 0, max = 120 },
	["pipeline.welcomeGuildGreetings"]  = { type = "string", maxBytes = 300 },
	["pipeline.welcomeGuildGreetedFor"] = { type = "number", integer = true, min = 0, max = 60 },
	-- The Info button's guild description, ONE WHISPER TO A LINE since 2.5.9
	-- (the guild lead, 2026-11-19: "this should support multi line template
	-- setup that doesn't allow me to type more than one message will fit").
	-- Each line must fit one whisper whatever its tokens become
	-- (GK.Templates.WhisperBytes), and there are at most 24 lines: the most
	-- whispers a 2.5.8 description of 3,000 bytes can have been migrated into
	-- (Core/Schema.lua, v31 -> v32), so no migrated text is refused its next
	-- edit. The byte cap is what 24 full lines and their line breaks take.
	["pipeline.infoMessage"]    = { type = "string", whisperLines = 24, maxBytes = 24 * 255 + 23 },
	-- The flyer to someone who said no (2.8.2): one whisper.
	["pipeline.flyerMessage"]   = { type = "string", whisperLines = 1, maxBytes = 255 },
	-- The second welcome message, sent after every greeting. Empty is legal
	-- and means off. 1,000 bytes is four chat lines at the worst; the editor's
	-- 250-letter cap stays under it in either unit.
	["pipeline.welcomeFollowup"] = { type = "string", maxBytes = 1000 },
	-- Waiting replies put back after a /reload (2.4.12), and for how long.
	-- A week at most: past that a reply is a cold lead (Pipeline/Queue.lua).
	["pipeline.restoreReplies"]    = { type = "boolean" },
	["pipeline.restoreReplyHours"] = { type = "number", integer = true, min = 1, max = 168 },
	-- The rest of the queue kept too (2026-12-02), and for how long: 0 is
	-- until acted on or skipped, otherwise up to a week (Pipeline/Queue.lua).
	["pipeline.persistQueue"]      = { type = "boolean" },
	["pipeline.persistQueueHours"] = { type = "number", integer = true, min = 0, max = 168 },

	-- Ceilings are generous rather than exact. A rule pinned to the current
	-- cap has to be edited every expansion, and forgetting to is invisible:
	-- it just stops finding the players who matter. 0 on maxLevel means auto.
	["scan.minLevel"]      = { type = "number", integer = true, min = 1, max = 200 },
	["scan.maxLevel"]      = { type = "number", integer = true, min = 0, max = 200 },
	["tracking.retention_day"]   = { type = "number", min = 0.25, max = 365 },
	["tracking.retention_week"]  = { type = "number", min = 0.25, max = 365 },
	["tracking.retention_month"] = { type = "number", min = 0.25, max = 365 },
	-- How the level range is divided up. "adaptive" discovers the bands by
	-- halving whatever comes back full; "manual" uses exactly the bands the
	-- player set and never touches them.
	["tracking.detectRefusals"] = { type = "boolean" },
	["scan.bandMode"] = { type = "string", oneOf = { "adaptive", "manual" } },
	["scan.order"] = { type = "string", oneOf = { "class", "level" } },
	["scan.unguildedOnly"] = { type = "boolean" },
	["scan.splitFullLevels"] = { type = "boolean" },
	["scan.resultCap"]     = { type = "number", integer = true, min = 1, max = 200 },
	["scan.mergeHeadroom"] = { type = "number", min = 0.05, max = 1.0 },

	["scheduler.freshYieldWindow"]   = { type = "number", integer = true, min = 1, max = 100 },
	["scheduler.conversionPriorA"]   = { type = "number", min = 0.01, max = 100 },
	["scheduler.conversionPriorB"]   = { type = "number", min = 0.01, max = 1000 },
	["scheduler.yieldRecovery"]      = { type = "number", min = 0, max = 10 },
	["scheduler.timeBucketsEnabled"] = { type = "boolean" },
	["scheduler.shrinkageStrength"]  = { type = "number", min = 0, max = 1000 },

	["trim.contactsDays"]       = { type = "number", integer = true, min = 0, max = 3650 },
	["trim.departedDays"]       = { type = "number", integer = true, min = 0, max = 3650 },
	["trim.departedMax"]        = { type = "number", integer = true, min = 0, max = 100000 },
	["trim.infoDays"]           = { type = "number", integer = true, min = 0, max = 365 },
	["ledger.detailEntries"]    = { type = "number", integer = true, min = 50, max = 500000 },
	["ledger.maxEntries"]       = { type = "number", integer = true, min = 100, max = 500000 },
	["ledger.recontactDays"]    = { type = "number", integer = true, min = 1, max = 3650 },
	["ledger.recontactEnabled"] = { type = "boolean" },
	["ledger.presenceAware"]    = { type = "boolean" },
	-- Removed and departed people (2026-12-04, Data/Departures.lua): 0 days is a block for good / no cooldown.
	["ledger.kickBlock"]        = { type = "boolean" },
	["ledger.kickBlockDays"]    = { type = "number", integer = true, min = 0, max = 365 },
	["ledger.quitCooldownDays"] = { type = "number", integer = true, min = 0, max = 365 },

	["chatWatchEnabled"]  = { type = "boolean" },

	["tracking.retentionEnabled"]  = { type = "boolean" },

	-- Roster management. Ceilings are generous for the same reason the scan
	-- ceilings are: a bound pinned to today's plausible value has to be edited
	-- later and nobody remembers to.
	["roster.promoteEnabled"]          = { type = "boolean" },
	["roster.promoteAfterDays"]        = { type = "number", min = 0, max = 3650 },
	["roster.promoteActiveWithinDays"] = { type = "number", min = 0, max = 3650 },
	["roster.demoteEnabled"]           = { type = "boolean" },
	["roster.demoteAfterDays"]         = { type = "number", min = 1, max = 3650 },
	["roster.kickEnabled"]             = { type = "boolean" },
	["roster.kickAfterDays"]           = { type = "number", min = 1, max = 3650 },
	["roster.kickGraceDays"]           = { type = "number", min = 0, max = 3650 },
	["roster.kickMaxLevel"]            = { type = "number", integer = true, min = 0, max = 200 },
	["roster.pressGapSeconds"]         = { type = "number", integer = true, min = 1, max = 10 },
	-- Whose kick exceptions are taken from guildmates (3.1.0-build.6): rank index 0 (Guild Master) to this one.
	["roster.trustRank"]               = { type = "number", integer = true, min = 0, max = 9 },
	["roster.keepTag"]                 = { type = "string" },
	["roster.scanOfficerNotes"]        = { type = "boolean" },
	["roster.leaveRequests"]           = { type = "boolean" },

	-- The message of the day (2.5.12, Roster/Motd.lua). One message to a
	-- line, each fitting the message whatever its placeholders become
	-- (GK.Motd.Bytes), at most 24 lines. The Discord text is what {discord}
	-- puts in; that it leaves every line fitting is an invariant below.
	["motd.enabled"] = { type = "boolean" },
	["motd.order"]   = { type = "string", oneOf = { "sequential", "random" } },
	["motd.lines"]   = { type = "string", motdLines = 24, maxBytes = 24 * 255 + 23 },
	["motd.discord"] = { type = "string", maxBytes = 120 },
	-- The guild lead setting (2026-12-21, Data/Lead.lua): applied when the store next loads (a /reload).
	["lead.on"] = { type = "boolean" },
	["lead.discordInvite"] = { type = "string", maxBytes = 120 },

	["ui.minimapButton"] = { type = "boolean" },
	-- How each member list is sorted (2.5.18), "column:asc|desc"; empty on
	-- Roster Standings is the plan's own order.
	["ui.sortDemote"]    = { type = "string", maxBytes = 16 },
	["ui.sortRemove"]    = { type = "string", maxBytes = 16 },
	["ui.sortPromote"]   = { type = "string", maxBytes = 16 },
	-- The member pages' filters (2.8.3): "r=5,6;j=7d;l=14d;o=1", "" for none.
	["ui.filterDemote"]  = { type = "string", maxBytes = 80 },
	["ui.filterRemove"]  = { type = "string", maxBytes = 80 },
	["ui.filterPromote"] = { type = "string", maxBytes = 80 },
	["ui.sortStandings"] = { type = "string", maxBytes = 16 },
	["ui.ticker"]        = { type = "boolean" },
	["ui.tickerNext"]    = { type = "boolean" },
	["ui.tickerTotals"]  = { type = "boolean" },
	["ui.soundOnReply"]  = { type = "boolean" },
	["ui.minimapAngle"]  = { type = "number", min = -360, max = 360 },
	["ui.queueWidth"]    = { type = "number", integer = true, min = 460, max = 1100 },
	["ui.queuePosition"] = { type = "string", maxBytes = 64 },
	["ui.queueRows"]     = { type = "number", integer = true, min = 3, max = 24 },
	-- The whisper window's text size (2.8.1): 8 to 24, 0 = the game's own.
	["ui.whisperFontSize"] = { type = "number", integer = true, min = 0, max = 24 },
	-- Floating Roster window position & optional movable Roster button (3.1.0).
	["ui.rosterPosition"]  = { type = "string", maxBytes = 64 },
	["ui.rosterButton"]    = { type = "string", oneOf = { "auto", "on", "off" } },
	["ui.rosterButtonPos"] = { type = "string", maxBytes = 64 },
	-- The recruiting bar's place (3.1.0-build.6), as the Roster window's: "POINT,RELPOINT,X,Y", "" for the default.
	["ui.tickerPos"]       = { type = "string", maxBytes = 64 },
	["ui.whisperPos"]      = { type = "string", maxBytes = 64 },
}

--- Checks one value against its own rule. Returns true, or false plus a
--- localized reason the UI can show next to the offending control.
function Config.CheckRule(path, value)
	local rule = Config.RULES[path]
	if not rule then
		return false, format(L["CFG_UNKNOWN"], path)
	end

	-- "nan" typed for a number reads as one that is neither under a limit nor over it
	if type(value) ~= rule.type or value ~= value then
		return false, format(L["CFG_WRONG_TYPE"], rule.type, type(value))
	end

	if rule.oneOf then
		local allowed = false
		for i = 1, #rule.oneOf do
			if value == rule.oneOf[i] then allowed = true break end
		end
		if not allowed then
			return false, format(L["CFG_NOT_ALLOWED"], table.concat(rule.oneOf, ", "))
		end
	end

	-- One whisper to a line (the Info message, 2.5.9). Whether a line fits is
	-- the Templates module's rule, so the boxes and this check count alike.
	-- Before the byte cap, so a 25th line is refused as a 25th line.
	if rule.whisperLines and type(value) == "string" then
		local lines = GK.Text.Lines(value)
		if #lines > rule.whisperLines then
			return false, format(L["CFG_TOO_MANY_WHISPERS"], rule.whisperLines)
		end
		for i = 1, #lines do
			if not GK.Text.FitsWhisper(lines[i]) then
				return false, format(L["CFG_WHISPER_TOO_LONG"], i,
					GK.Text.WhisperBytes(lines[i]), GK.CHAT_LIMIT)
			end
		end
	end

	-- One message of the day to a line (2.5.12), counted by the Motd module's
	-- own rule, so the boxes and this check agree. The message of the day is the guild lead's (capability "lead"):
	-- without it nothing sets these lines.
	if rule.motdLines and type(value) == "string" and GK.IsActive("lead") then
		local lines = GK.Motd.Lines(value)
		if #lines > rule.motdLines then
			return false, format(L["CFG_TOO_MANY_MOTDS"], rule.motdLines)
		end
		local over = GK.Motd.FirstTooLong(lines)
		if over then
			return false, format(L["CFG_MOTD_TOO_LONG"], over,
				GK.Motd.Bytes(lines[over]), GK.Motd.LIMIT)
		end
	end

	if rule.maxBytes and type(value) == "string" and #value > rule.maxBytes then
		return false, format(L["CFG_TOO_LONG"], rule.maxBytes)
	end

	if rule.type == "number" then
		if rule.integer and value ~= math.floor(value) then
			return false, L["CFG_NOT_INTEGER"]
		end
		if rule.min and value < rule.min then
			return false, format(L["CFG_TOO_SMALL"], rule.min)
		end
		if rule.max and value > rule.max then
			return false, format(L["CFG_TOO_LARGE"], rule.max)
		end
	end

	return true
end

-- ---------------------------------------------------------------------------
-- Invariants
-- ---------------------------------------------------------------------------
-- These are the self-inflicted dead ends: a config that is individually valid
-- everywhere and collectively useless. REQUIREMENTS §11b.1 requires they be
-- unreachable, not merely diagnosed.

Config.INVARIANTS = {
	{
		paths = { "scan.minLevel", "scan.maxLevel" },
		check = function(db)
			-- 0 is auto, which is always >= any minimum.
			if db.scan.maxLevel == 0 then return true end
			return db.scan.minLevel <= db.scan.maxLevel
		end,
		reason = "CFG_INV_LEVEL_RANGE",
	},
	{
		paths = { "pipeline.whisperEnabled", "pipeline.inviteEnabled" },
		check = function(db)
			-- With neither enabled the addon can find people and do nothing
			-- with them, which looks broken and is not a state worth reaching.
			-- On Forever only the whisper counts: no invite is sent there
			-- (2.5.11), whatever an older version saved.
			return db.pipeline.whisperEnabled
				or (db.pipeline.inviteEnabled and GK.InvitesOffered())
		end,
		reason = "CFG_INV_NO_ACTION",
		forever = true,   -- the reason mentions inviting: see GK.InviteWording
	},
	{
		-- Buckets are read in order and the first match wins, so out-of-order
		-- edges do not error -- they quietly starve a bucket. With week below
		-- day, nothing can ever land in "week", and the view would show a
		-- category that is structurally empty rather than genuinely empty.
		paths = { "tracking.retention_day", "tracking.retention_week",
		          "tracking.retention_month" },
		check = function(db)
			return db.tracking.retention_day < db.tracking.retention_week
				and db.tracking.retention_week < db.tracking.retention_month
		end,
		reason = "CFG_INV_RETENTION_ORDER",
	},
	{
		-- Kick must not undercut demote. Roster/Policy.lua tests kick FIRST,
		-- because the ordinary shape of a guild policy is "demote at thirty
		-- days, remove at ninety" and testing demote first would mean nobody
		-- was ever removed. That precedence is only safe while the kick
		-- threshold is the higher of the two: invert them and the demote branch
		-- becomes structurally unreachable -- every member who qualifies for it
		-- has already been swept into the kick list on the way past.
		--
		-- The same failure as the retention buckets above, with a worse
		-- consequence. A starved bucket there shows an empty category; here it
		-- silently upgrades every demotion into a removal.
		paths = { "roster.demoteAfterDays", "roster.kickAfterDays" },
		check = function(db)
			return db.roster.kickAfterDays >= db.roster.demoteAfterDays
		end,
		reason = "CFG_INV_KICK_ORDER",
	},
	{
		-- The guild-chat wait (2.5.6): the longest is never below the
		-- shortest, or the random pick has no range to come from.
		paths = { "pipeline.welcomeGuildWaitMin", "pipeline.welcomeGuildWaitMax" },
		check = function(db)
			return db.pipeline.welcomeGuildWaitMin <= db.pipeline.welcomeGuildWaitMax
		end,
		reason = "CFG_INV_GUILD_WAIT",
	},
	{
		-- The Discord text goes into every {discord}, so a longer one must
		-- still leave each message of the day fitting (2.5.12).
		paths = { "motd.discord", "motd.lines" },
		check = function(db)
			if not GK.IsActive("lead") then return true end   -- the guild lead's page; without it the lines are not used
			local lines = GK.Motd.Lines(db.motd.lines)
			return GK.Motd.FirstTooLong(lines, db.motd.discord) == nil
		end,
		reason = "CFG_INV_MOTD_DISCORD",
	},
	{
		paths = { "ledger.detailEntries", "ledger.maxEntries" },
		check = function(db)
			-- If detail were kept past the point identity is deleted, the cap
			-- would delete full records outright and the tiering would be a
			-- fiction.
			return db.ledger.detailEntries <= db.ledger.maxEntries
		end,
		reason = "CFG_INV_DETAIL_CAP",
	},
}

--- A check that RAISES is a fault in the check, not a contradiction in the settings
--- (2.8.0). Said once per session per check, and never answered by refusing a write or
--- resetting anything: in the suite's data review a check that raised (its module's code
--- absent) deleted the guild lead's MOTD lines at load and then refused every later
--- setting, whatever it was.
local raisedSaid = {}
local function ReportRaised(invariant, err)
	local key = invariant.reason or tostring(invariant)
	if raisedSaid[key] then return end
	raisedSaid[key] = true
	GK.Warn(L["CFG_INV_CHECK_FAILED"], tostring(invariant.reason), tostring(err))
end

--- Runs every invariant against a candidate state. A check that raises is reported and
--- passes; only a check that answers "no" refuses. `already` (optional) is a set of checks
--- that failed BEFORE the write being judged: a write is refused only for breaking a check
--- that held, so one check stuck failing (a path with no default to reset to) cannot block
--- every unrelated setting (2.9.0; round 6 of the suite's review).
local function CheckInvariants(candidate, already)
	for i = 1, #Config.INVARIANTS do
		local invariant = Config.INVARIANTS[i]
		local ok, result = pcall(invariant.check, candidate)
		if not ok then
			ReportRaised(invariant, result)
		elseif not result and not (already and already[invariant]) then
			return false, L[invariant.forever and GK.InviteWording(invariant.reason) or invariant.reason]
		end
	end
	return true
end

--- The checks that fail on `candidate` as it stands.
local function FailingInvariants(candidate)
	local out = {}
	for i = 1, #Config.INVARIANTS do
		local invariant = Config.INVARIANTS[i]
		local ok, result = pcall(invariant.check, candidate)
		if ok and not result then out[invariant] = true end
	end
	return out
end

Config.CheckInvariants = CheckInvariants

-- ---------------------------------------------------------------------------
-- Read and write
-- ---------------------------------------------------------------------------

--- The live settings table. Set during OnInit, once the schema has loaded.
Config.db = nil

-- path -> { fn ... }, Config.Watch's
local watched = {}

--- Reads a setting. Returns the default when the store is not yet live, so
--- callers never have to guard against load order.
-- Split once per path. Get is read from every row of every redraw -- the
-- template preview alone reads the rotation mode per row -- and splitting the
-- string afresh each time was the largest single cost in a QueueFrame redraw
-- (Tests/bench.lua, 2026-11-14). The set of paths is the schema's, so this
-- stays small. Read-only: GetIn never writes to `parts`.
local splitCache = {}

function Config.Get(path)
	local parts = splitCache[path]
	if not parts then
		parts = Split(path)
		splitCache[path] = parts
	end
	local value = Config.db and GetIn(Config.db, parts)
	if value ~= nil then return value end
	return GetIn(GK.Schema.DEFAULTS, parts)
end

--- Writes a setting, refusing anything that breaks a rule or an invariant.
---
--- Invariants need a complete state to judge, so the value is written, judged
--- and put back when one breaks. Nothing else runs in between: watchers are
--- told only after the write is accepted.
---
--- @return boolean ok
--- @return string? reason -- localized and suitable for display
function Config.Set(path, value)
	local ok, reason = Config.CheckRule(path, value)
	if not ok then return false, reason end

	if not Config.db then return false, L["CFG_NOT_READY"] end

	local parts = Split(path)
	local previous = GetIn(Config.db, parts)
	if previous == value then return true end

	local already = FailingInvariants(Config.db)
	SetIn(Config.db, parts, value)

	local valid, invariantReason = CheckInvariants(Config.db, already)
	if not valid then
		SetIn(Config.db, parts, previous)
		return false, invariantReason
	end

	if path:sub(1, 7) == "roster." and GK.Roster and GK.Roster.InvalidateReadyCounts then
		GK.Roster.InvalidateReadyCounts()
	end

	-- An EXTENSION POINT, nil by default and assigned by nothing in the addon.
	-- Said out loud because an unassigned callback reads exactly like a dead
	-- branch, and three of those were found in one pass (§1as): the guard makes
	-- the absence look intentional whether it is or not, so the ones that ARE
	-- intentional have to say so.
	if Config.onChanged then Config.onChanged(path, value, previous) end
	-- A setting something on screen follows (the minimap button, the Roster bar): told after every write, whoever
	-- wrote it -- the panel, /gk set, /gk reset -- so the panel and the command cannot disagree about what it does.
	local watchers = watched[path]
	if watchers then
		for i = 1, #watchers do
			local okRun, err = pcall(watchers[i], value, previous)
			if not okRun then GK.Debug("config watcher for %s raised: %s", path, tostring(err)) end
		end
	end
	return true
end

--- Writes several settings, `{ [path] = value }`, each through Config.Set. One refused is tried again once others are
--- in: two that limit each other (a shortest and a longest wait) are each checked against the other's present value,
--- so 30-60 over 5-20 is refused or taken by which comes first. Ends when a pass writes nothing more.
--- @return integer written
--- @return table refused the paths refused, sorted
function Config.SetMany(values)
	local again, written = {}, 0
	for path in pairs(values) do again[#again + 1] = path end
	table.sort(again)
	local before
	repeat
		before = written
		local refused = {}
		for _, path in ipairs(again) do
			if Config.Set(path, values[path]) then written = written + 1 else refused[#refused + 1] = path end
		end
		again = refused
	until #again == 0 or written == before
	return written, again
end

--- Runs `fn(value, previous)` after every write that changes `path`, from any writer (round 2, 2026-12-05). The
--- minimap button's switch was followed only at login, and the Roster bar's only from the panel's dropdown, so
--- unticking one or typing /gk set left what was on screen as it was until a /reload. Once per `fn`.
function Config.Watch(path, fn)
	if type(path) ~= "string" or type(fn) ~= "function" then return end
	local list = watched[path]
	if not list then list = {}; watched[path] = list end
	for i = 1, #list do if list[i] == fn then return end end
	list[#list + 1] = fn
end

--- Restores one setting to its shipped default. Refused, as any write is, when the default breaks a check against
--- another setting's present value (the longest wait's default is under a shortest wait raised past it).
function Config.Reset(path)
	local default = GetIn(GK.Schema.DEFAULTS, Split(path))
	if default == nil then return false, format(L["CFG_UNKNOWN"], path) end
	return Config.Set(path, default)
end

-- ---------------------------------------------------------------------------
-- Lifecycle
-- ---------------------------------------------------------------------------

function Config:OnInit(db)
	Config.db = db

	-- Repair fixes types and fills gaps but knows nothing about invariants,
	-- so a hand-edited file can arrive individually valid and collectively
	-- impossible. Reset the smallest set that restores consistency rather
	-- than resetting the whole config, per §11b.1's non-destructive rule.
	--
	-- 2.8.0: only a check that answers "no" resets, and it resets only paths that have a
	-- default to go back to. A check that raises is reported (CheckInvariants) and resets
	-- nothing, and a path with no default is left as it is: writing nil there deleted the
	-- guild lead's MOTD lines in the suite's data review, and a missing default means
	-- "this build does not own that setting", never "empty it".
	local valid = CheckInvariants(db)
	if not valid then
		local reset = 0
		for i = 1, #Config.INVARIANTS do
			local invariant = Config.INVARIANTS[i]
			local ok, result = pcall(invariant.check, db)
			if ok and not result then
				for j = 1, #invariant.paths do
					local parts = Split(invariant.paths[j])
					local default = GetIn(GK.Schema.DEFAULTS, parts)
					if default ~= nil then
						SetIn(db, parts, GK.Schema.Copy(default))
						reset = reset + 1
					end
				end
			end
		end
		if reset > 0 then GK.Warn(L["CFG_INV_REPAIRED"]) end
		-- A check still failing after the reset (nothing it names has a default) is said, once.
		for invariant in pairs(FailingInvariants(db)) do
			GK.Warn(L["CFG_INV_STILL_FAILING"], tostring(invariant.reason))
		end
	end
end
