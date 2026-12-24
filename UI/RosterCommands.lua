select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/RosterCommands.lua" -- stamp
-- RosterCommands.lua
-- Layer: UI. Roster's slash words under /gkeeper, contributed to the core's dispatcher (3.0.0).
-- They were in UI/SlashCommands.lua until 3.0.0; the core keeps the dispatcher and its own words, so
-- /gkeeper works with this part absent and lists only what is installed.

local _, GK = ...
local L = GK.L
local Register = GK.SlashCommands.Register

local Contribution = GK.NewModule("RosterCommands", "roster")
-- What the suite reaches of the commands (3.1.0-build.6).
local Commands = Contribution
local contributed = false

local KQ_REMOVE_VERBS = { remove = true, del = true, unqueue = true, unmark = true }

local function PrintKickQueue()
	local state = GK.KickQueue.Inspect()
	local rows = state.rows
	GK.Print(format(L["KQ_CHAT_HEADER"], #rows))
	if #rows == 0 then
		GK.Print(L["KQ_CHAT_EMPTY"])
		return
	end
	for _, row in ipairs(rows) do
		local census = GK.Census and GK.Census.Find and GK.Census.Find(row.name) or nil
		local inGuild = row.inGuild or (census ~= nil and not census.left)
		local reason = (row.reason and row.reason ~= "") and row.reason or L["KQ_NO_REASON"]
		GK.Print(format(L["KQ_CHAT_LINE"],
			row.pos, row.name, reason, row.by or "?", row.added or "?",
			inGuild and L["EXCEPTIONS_IN_GUILD"] or L["EXCEPTIONS_NOT_IN_GUILD"]))
	end
end

local function PrintKickLog()
	local entries = GK.KickQueue.Log()
	GK.Print(format(L["KQ_LOG_CHAT_HEADER"], #entries))
	if #entries == 0 then
		GK.Print(L["KQ_LOG_EMPTY"])
		return
	end
	for i = 1, math.min(20, #entries) do
		local entry = entries[i]
		local when = type(entry.at) == "number" and date("%Y-%m-%d %H:%M", entry.at) or "?"
		local reason = (entry.reason and entry.reason ~= "") and entry.reason or L["KQ_NO_REASON"]
		GK.Print(format(L["KQ_LOG_CHAT_LINE"], when, entry.name or "?", entry.by or "?", reason))
	end
end

local function AddToKickQueue(tail)
	local name, reason = GK.KickQueue.ParseAdd(tail)
	if not name or name == "" then
		GK.Warn(L["KQ_USAGE"])
		return false
	end
	local ok, what, extra = GK.KickQueue.Add(name, reason)
	if ok then
		if what == "updated" then
			GK.Print(format(L["KICKLIST_UPDATED"], extra.name))
		elseif extra.reason then
			GK.Print(format(L["KQ_QUEUED_REASON"], extra.name, extra.reason))
		else
			GK.Print(format(L["KQ_QUEUED"], extra.name))
		end
		return true
	end
	if what == "exception" then
		GK.Warn(format(L["KICKLIST_REFUSED_EXCEPTION"], name, GK.Policy.KickExceptionText(extra)))
	elseif what == "noguild" then
		GK.Warn(L["DEMOTE_NO_GUILD"])
	else
		GK.Warn(L["KQ_USAGE"])
	end
	return false
end

local function RunKickQueue(rest)
	local trimmed = (rest or ""):gsub("^%s+", ""):gsub("%s+$", "")
	if trimmed == "" then
		if not (GK.KickQueueFrame and GK.KickQueueFrame.Show and GK.KickQueueFrame.Show()) then
			PrintKickQueue()
		end
		return
	end
	local first, after = trimmed:match("^(%S+)%s*(.*)$")
	local verb = (first or ""):lower()
	local arg = (after or ""):gsub("^%s+", ""):gsub("%s+$", "")
	if verb == "list" and arg == "" then
		PrintKickQueue()
	elseif verb == "log" and arg == "" then
		PrintKickLog()
	elseif verb == "clear" and arg == "" then
		local count = GK.KickQueue.Clear()
		GK.Print(format(L["KQ_CLEARED"], count))
	elseif verb == "help" and arg == "" then
		GK.Print(L["KQ_USAGE"])
	elseif KQ_REMOVE_VERBS[verb] then
		if arg == "" then
			GK.Warn(L["KQ_USAGE"])
			return
		end
		local ok, old = GK.KickQueue.Remove(arg)
		if ok then
			GK.Print(format(L["KICKLIST_UNMARKED"], (old and old.name) or arg))
		else
			GK.Warn(format(L["KICKLIST_NOT_MARKED"], arg))
		end
	elseif verb == "add" then
		AddToKickQueue(arg)
	else
		AddToKickQueue(trimmed)
	end
end
Commands.KickQueue = RunKickQueue

--- Adds this part's words, sections and pages to the core's hosts, once (a second boot in the
--- same session must not list them twice).
function Contribution:OnInit()
	if contributed then return end
	contributed = true

	-- The pages of the addons folded in (2.5.14): GuildDemote's and GoldLedger's.
	-- Their own commands (/demoter, /gdm, /gold, /goldledger) are set up below.
	-- Each page's word is offered only while its capability is on (GuildKeeper_Kicker / _Promoter / _GM).
	local function While(capability) return function() return GK.IsActive(capability) end end

	Register("roster", L["CMD_HELP_ROSTER"], function(rest)
		local arg = (rest or ""):gsub("^%s+", ""):gsub("%s+$", "")
		if arg == "" then
			GK.RosterWindow.Toggle()
		else
			GK.RosterWindow.Open(arg)
		end
	end)

	Register("demoter", L["CMD_HELP_DEMOTER"], function()
		GK.DemoteFrame.Show()
	end, While("demote"))

	-- The Remove Members page (2.5.16): one secure /gremove press per person.
	Register("remover", L["CMD_HELP_REMOVER"], function()
		GK.RemoveFrame.Show()
	end, While("kick"))

	Register("kickqueue", L["CMD_HELP_KICKQUEUE"], RunKickQueue, While("kick"))
	Register("kq", L["CMD_HELP_KQ"], RunKickQueue, While("kick"))

	-- The Promote Members page (2.5.18): one secure /gpromote press per person.
	Register("promoter", L["CMD_HELP_PROMOTER"], function()
		GK.PromoteFrame.Show()
	end, While("promote"))

	-- ---------------------------------------------------------------------------
	-- Roster management
	-- ---------------------------------------------------------------------------
	-- Every one of these reads or arms. None of them acts: the three rank actions
	-- are secure slash commands that addon code cannot reach, so what `arm` does is
	-- fill a macro and what the player does is press it (Roster/Macro.lua).

	--- How long somebody has been offline, phrased for a line of chat.
	local function Presence(record)
		if record.isOnline then return L["ROSTER_ONLINE"] end
		local days = GK.Census.OfflineDays(record)
		return format(L["ROSTER_OFFLINE_DAYS"], math.floor(days or 0))
	end

	Register("members", L["CMD_HELP_MEMBERS"], function(rest)
		local members = GK.Census.Current()
		if #members == 0 then
			GK.Warn(L["ROSTER_NO_CENSUS"])
			return
		end

		-- Longest-serving first, which is the reverse of Census.Current's ascending
		-- join date. Sorted there for the policy, which walks oldest-first; read
		-- here by a person, who wants the founders at the top.
		local limit = tonumber(rest) or 20
		local shown = 0
		for i = 1, #members do
			local record = members[i]
			GK.Print(format(L["ROSTER_MEMBER_LINE"],
				record.name or "?",
				record.rankName or "",
				GK.Roster.TenureText(record),
				Presence(record)))
			shown = shown + 1
			if shown >= limit then break end
		end

		local counts, total = GK.Roster.GradeCounts()
		GK.Print(format(L["ROSTER_GRADES"],
			counts.known, counts.logged, counts.observed, counts.since))
		if shown < total then
			GK.Print(format("|cff888888%d / %d|r", shown, total))
		end
	end)

	-- Said after every write to the rule set, because a conflict the operator has
	-- not gone looking for is exactly the one that will surprise them.
	local function WarnConflicts()
		local clashes = GK.Rules.Conflicts()
		if #clashes > 0 then
			GK.Warn(format(L["RULE_CONFLICTS_FOUND"], #clashes))
			for i = 1, #clashes do
				GK.Warn(format("  %s vs %s", clashes[i].a.name, clashes[i].b.name))
			end
		end
	end

	local function ListRules()
		local list = GK.Rules.All()
		if not list then GK.Warn(L["ROSTER_NO_GUILD"]) return end
		if #list == 0 then GK.Print(L["RULE_LIST_EMPTY"]) return end

		for i = 1, #list do
			local rule = list[i]
			GK.Print(format(L["RULE_LINE"], rule.id,
				rule.enabled == false and L["RULE_DISABLED"] or rule.action,
				rule.name, GK.Rules.Describe(rule)))
		end

		WarnConflicts()
	end

	local function ToggleRule(arg, on)
		local id = tonumber(arg)
		local ok, why = GK.Rules.SetEnabled(id, on)
		if not ok then GK.Warn(tostring(why)) return end
		GK.Print(format(L["RULE_TOGGLED"], id, on and L["RULE_ON"] or L["RULE_OFF"]))
	end

	-- What each word after /gkeeper rules does with the rest of the line.
	local RULE_VERBS = {}

	RULE_VERBS[""] = ListRules
	RULE_VERBS.on = function(arg) ToggleRule(arg, true) end
	RULE_VERBS.off = function(arg) ToggleRule(arg, false) end

	--- /gkeeper rules ranks: the offer to repair the rules' ranks, as the Roster Rules page shows it; fix or keep answers.
	function RULE_VERBS.ranks(arg)
		local word = (arg or ""):lower():match("^(%S*)")
		if word == "fix" then
			local offer = GK.RankOrder.Offer()
			local n, why = GK.RankOrder.Repair()
			if n == false then GK.Warn(tostring(why)) return end
			if offer and not offer.sure then GK.Print(L["RANKS_HELD_ALL"]) else GK.Print(L["RANKS_REPAIRED"], n) end
			return
		elseif word == "keep" then
			local ok, why = GK.RankOrder.Keep()
			GK[ok and "Print" or "Warn"](ok and L["RANKS_KEPT"] or tostring(why))
			return
		end
		local offer = GK.RankOrder.Offer()
		if not offer then GK.Print(L["RANKS_NOTHING"]) return end
		GK.Print(L[offer.sure and "RANKS_OFFER" or "RANKS_OFFER_UNSURE"])
		for _, line in ipairs(offer.lines) do
			GK.Print(format(L[line.was and "RANKS_LINE" or "RANKS_LINE_UNSURE"], line.name, line.was or line.now, line.now))
		end
		GK.Print(L["RANKS_COMMANDS"])
	end

	function RULE_VERBS.defaults()
		local made, why = GK.Rules.Defaults()
		if not made then GK.Warn(tostring(why)) return end
		GK.Print(format(L["RULE_DEFAULTS_MADE"], #made))
		ListRules()
	end

	function RULE_VERBS.remove(arg)
		local id = tonumber(arg)
		local ok, why = GK.Rules.Remove(id)
		if not ok then GK.Warn(tostring(why)) return end
		GK.Print(format(L["RULE_REMOVED"], id))
	end

	function RULE_VERBS.conflicts()
		-- Findable from the rule set alone, before anybody is evaluated, so a
		-- contradiction can be seen while the rules are being written rather
		-- than after they quietly misfire on somebody.
		local clashes = GK.Rules.Conflicts()
		if #clashes == 0 then GK.Print(L["RULE_NO_CONFLICTS"]) return end
		GK.Print(format(L["RULE_CONFLICTS_FOUND"], #clashes))
		for i = 1, #clashes do
			GK.Print(format("  |cffff6060%s|r vs |cffff6060%s|r",
				clashes[i].a.name, clashes[i].b.name))
		end
	end

	function RULE_VERBS.add(arg)
		-- One line of the grammar, parsed then validated as a rule, so the
		-- operator hears one reason at a time in the order they would fix
		-- them. `import` is the same verb under the name the export prints.
		local rule, why = GK.RuleGrammar.Parse(arg, GK.RuleGrammar.RankLookup())
		if not rule then GK.Warn(tostring(why)) return end
		local added, refused = GK.Rules.Add(rule)
		if not added then GK.Warn(tostring(refused)) return end
		GK.Print(format(L["RULE_ADDED"], added.id, added.name, GK.Rules.Describe(added)))
		WarnConflicts()
	end
	RULE_VERBS.import = RULE_VERBS.add

	function RULE_VERBS.set(arg)
		local id, tail = arg:match("^(%d+)%s*(.*)$")
		id = tonumber(id)
		if not id or tail == "" then GK.Warn(L["RULE_SET_USAGE"]) return end
		-- The edit starts from the rule's own note criteria (round 2, 2026-12-05), so "officer" alone widens them
		-- and "emptynote" keeps the officer reading: Apply reads both off the table it is writing into, and an
		-- empty one made "officer" a no-op the chat still called an update.
		local changes = {}
		local existing = GK.Rules.Get(id)
		if existing then
			for _, key in ipairs({ "requireText", "ignoreText" }) do
				if type(existing[key]) == "table" then changes[key] = GK.Schema.Copy(existing[key]) end
			end
		end
		local ok, why = GK.RuleGrammar.Apply(changes,
			GK.RuleGrammar.Tokens(tail), 1, GK.RuleGrammar.RankLookup())
		if not ok then GK.Warn(tostring(why)) return end
		local updated, refused = GK.Rules.Update(id, changes)
		if not updated then GK.Warn(tostring(refused)) return end
		GK.Print(format(L["RULE_UPDATED"], updated.id, updated.name,
			GK.Rules.Describe(updated)))
		WarnConflicts()
	end

	function RULE_VERBS.try(arg)
		-- The dry run: what this line would do to the roster as it is now,
		-- without saving anything. Accepts a full line or a rule number.
		local rule, why
		local id = tonumber(arg)
		if id then
			rule = GK.Rules.Get(id)
			why = L["RULE_NOT_FOUND"]
		else
			rule, why = GK.RuleGrammar.Parse(arg, GK.RuleGrammar.RankLookup())
		end
		if not rule then GK.Warn(tostring(why)) return end
		local trial, refused = GK.Policy.Trial(rule)
		if not trial then GK.Warn(tostring(refused)) return end
		GK.Print(format(L["RULE_TRIAL"], rule.name,
			#trial.proposed, #trial.held, #trial.excluded, trial.missed))
		for i = 1, math.min(#trial.proposed, 15) do
			GK.Print("  " .. (trial.proposed[i].record.name or "?"))
		end
		for i = 1, math.min(#trial.held, 5) do
			GK.Print(format("  |cff888888%s — %s|r",
				trial.held[i].record.name or "?", trial.held[i].reason))
		end
	end

	function RULE_VERBS.export()
		-- Lines the `add` verb reads back. Rank indexes rather than names,
		-- and the guild named first, because a rule set means nothing in
		-- another guild and the operator importing it should see whose it was.
		local list = GK.Rules.All()
		if not list then GK.Warn(L["ROSTER_NO_GUILD"]) return end
		if #list == 0 then GK.Print(L["RULE_LIST_EMPTY"]) return end
		GK.Print(format(L["RULE_EXPORT_HEADER"], tostring(GK.API.GetGuildInfo("player")), #list))
		for i = 1, #list do
			GK.Print("/gkeeper rules add " .. GK.RuleGrammar.Render(list[i]))
		end
	end

	function RULE_VERBS.edit()
		local opened, why = GK.Settings.OpenTo("rules")
		if not opened and why ~= "combat" then GK.Warn(L["RULE_NO_PAGE"]) end
	end

	Register("rules", L["CMD_HELP_RULES"], function(rest)
		local verb, arg = rest:match("^(%S*)%s*(.*)$")
		local run = RULE_VERBS[(verb or ""):lower()]
		if not run then GK.Warn(L["RULE_USAGE"]) return end
		run(arg)
	end)

	--- One member's line in a standings list: name, rank, and the reason.
	local function StandingLine(entry)
		local record, verdict = entry.record, entry.verdict
		return format(L["STANDING_LINE"], record.name or "?", record.rankName or "",
			L["STANDING_" .. verdict.standing:upper()], verdict.reason or "")
	end

	-- The kick-exceptions file as the game read it (2.9.3): every line, and
	-- whether that person is in the guild now. The file is the only place to
	-- add or take off a name; this shows it. A word after /gk plan rather than a
	-- command of its own: the slash list only shrinks (Tests/boundary-allowlist.txt).
	-- Since 3.1.0-build.6 also the ones added in game (Core/Exceptions.lua), each with its time left.
	local function ShowExceptions()
		local list = GK.Policy.KickExceptions()
		GK.Print(format(L["EXCEPTIONS_HEADER"], #list))
		local now = GK.Now()
		for _, entry in ipairs(list) do
			local member = GK.Census and GK.Census.Find and GK.Census.Find(entry.name)
			-- who, until when (the day, then the time left) and why, the file's timed lines included (2026-12-08)
			local left = entry.expiresAt and GK.Exceptions.UntilText(entry, now) or L["EXEMPT_PERMANENT"]
			GK.Print(format(L["EXCEPTIONS_LINE"], entry.name, entry.added or "?",
				entry.reason or L["EXCEPTIONS_NO_REASON"],
				(member and not member.left) and L["EXCEPTIONS_IN_GUILD"] or L["EXCEPTIONS_NOT_IN_GUILD"], left))
		end
		if #list == 0 then GK.Print(L["EXCEPTIONS_EMPTY"]) end
	end

	-- THE TIMED EXCEPTIONS (3.1.0-build.6). "/gk exempt Ann Lee 30 asked in whisper": a Forever name has spaces, so the
	-- first word that is a duration (a number of days, or "perm") ends the name, and the rest is the reason.
	local function ParseExempt(rest)
		local words = {}
		for word in (rest or ""):gmatch("%S+") do words[#words + 1] = word end
		for i = 2, #words do
			local days = GK.Exceptions.ParseDays(words[i])
			if days then
				return table.concat(words, " ", 1, i - 1), days, table.concat(words, " ", i + 1)
			end
		end
		return nil
	end
	Commands.ParseExempt = ParseExempt

	-- THE EXCEPTION RULES (3.2.1, Roster/ExceptionRules.lua): "/gk exempt rule add "Raiders" rank >=Veteran level 60",
	-- list, remove, on, off. A word after "rule" that is none of these falls through to a person named Rule.
	local RULE_WORDS = { add = true, list = true, remove = true, on = true, off = true }

	--- `"Name" rest` or `Name` -> name, rest.
	local function RuleName(text)
		text = (text or ""):gsub("^%s+", "")
		local quoted, rest = text:match('^"([^"]*)"%s*(.*)$')
		if quoted then return quoted, rest end
		return text:gsub("%s+$", ""), ""
	end

	local function Said(text)
		local note = GK.Exceptions.LocalOnlyNote()
		GK.Print(note and (text .. " " .. note) or text)
	end

	local function ExemptRule(word, rest)
		local Rules = GK.ExceptionRules
		if word == "list" then
			local now = GK.Now()
			local all = Rules.All()
			GK.Print(format(L["EXRULE_LIST_HEADER"], #all))
			for _, rule in ipairs(all) do
				local state = Rules.IsLive(rule, now) and L["EXRULE_ON"] or (rule.on == false and L["EXRULE_OFF"] or L["EXEMPT_ENDED"])
				GK.Print(format(L["EXRULE_LIST_LINE"], rule.name, state, Rules.Render(rule.when, true),
					Rules.Preview(rule, nil, now).spares, Rules.EndsText(rule, now),
					rule.reason and (" -- " .. rule.reason) or ""))
			end
			if #all == 0 then GK.Print(L["EXRULE_LIST_EMPTY"]) end
			return
		end
		local name, tail = RuleName(rest)
		if name == "" then GK.Warn(L["EXRULE_USAGE"]) return end
		if word == "add" then
			local parsed, why = Rules.Parse(tail, GK.RuleGrammar.RankLookup())
			if not parsed then GK.Warn(why) return end
			local ok, what, rule = Rules.Put({ name = name, when = parsed.when, reason = parsed.reason, on = parsed.on,
				ends = parsed.ends > 0 and GK.Now() + parsed.ends * GK.Exceptions.DAY or 0 })
			if not ok then GK.Warn(what) return end
			Said(format(L["EXRULE_SAVED"], rule.name, Rules.Preview(rule).spares))
		elseif word == "remove" then
			local ok, rule = Rules.Remove(name)
			if not ok then GK.Warn(rule) return end
			Said(format(L["EXRULE_REMOVED"], rule.name))
		else
			local ok, what, rule = Rules.SetOn(name, word == "on")
			if not ok then GK.Warn(what) return end
			Said(format(L[rule.on and "EXRULE_SWITCHED_ON" or "EXRULE_SWITCHED_OFF"], rule.name))
		end
	end
	Commands.ExemptRule = ExemptRule

	Register("exempt", L["CMD_HELP_EXEMPT"], function(rest)
		local first, after = (rest or ""):match("^%s*(%S+)%s*(.*)$")
		if first and first:lower() == "rule" then
			local word, tail = (after or ""):match("^(%S+)%s*(.*)$")
			word = word and word:lower()
			if word and RULE_WORDS[word] then return ExemptRule(word, tail) end
			if not word then GK.Warn(L["EXRULE_USAGE"]) return end
		end
		local name, days, reason = ParseExempt(rest)
		if not name then GK.Warn(L["EXEMPT_USAGE"]) return end
		local ok, what, rec = GK.Exceptions.Put(name, days, reason)
		if not ok then GK.Warn(what) return end
		GK.Print(format(L[what == "updated" and "EXEMPT_EXTENDED" or "EXEMPT_ADDED"], rec.name,
			GK.Exceptions.LeftText(rec, GK.Now())) .. (GK.Exceptions.LocalOnlyNote() and (" " .. GK.Exceptions.LocalOnlyNote()) or ""))
	end, While("kick"))

	Register("unexempt", L["CMD_HELP_UNEXEMPT"], function(rest)
		local name = (rest or ""):gsub("^%s+", ""):gsub("%s+$", "")
		if name == "" then GK.Warn(L["EXEMPT_USAGE"]) return end
		local ok, rec = GK.Exceptions.Remove(name)
		if not ok then GK.Warn(rec) return end
		GK.Print(format(L["EXEMPT_REMOVED"], rec.name)
			.. (GK.Exceptions.LocalOnlyNote() and (" " .. GK.Exceptions.LocalOnlyNote()) or ""))
	end, While("kick"))

	Register("exceptions", L["CMD_HELP_EXCEPTIONS"], function()
		ShowExceptions()
	end, While("kick"))

	-- The kick list (2.12.0): everyone he marked by hand on Remove Members, with
	-- who marked them, when and why. Marking is done on that page; this lists it.
	local function ShowMarked()
		local list = GK.Demote.MarkedList()
		GK.Print(format(L["KICKLIST_HEADER"], #list))
		for _, entry in ipairs(list) do
			local member = GK.Census and GK.Census.Find and GK.Census.Find(entry.name)
			GK.Print(format(L["KICKLIST_LINE"], entry.name, entry.by or "?",
				type(entry.at) == "number" and date("%Y-%m-%d", entry.at) or "?",
				entry.reason or L["EXCEPTIONS_NO_REASON"],
				(member and not member.left) and L["EXCEPTIONS_IN_GUILD"] or L["EXCEPTIONS_NOT_IN_GUILD"]))
		end
		if #list == 0 then GK.Print(L["KICKLIST_EMPTY"]) end
	end

	-- The standings view in chat: counts per action per standing, and the
	-- sentence explaining any empty list. With an action, the lists themselves.
	-- USE-CASES.md UC-C1, UC-C3, UC-C4.
	Register("plan", L["CMD_HELP_PLAN"], function(rest)
		local action = (rest or ""):match("^(%S*)"):lower()
		local plan = GK.Roster.Standings()
		if not plan or not plan.context or not plan.context.rules then
			GK.Warn(L["ROSTER_NO_GUILD"])
			return
		end
		local P = GK.Policy

		if action == "exceptions" then ShowExceptions() return end
		if action == "marked" then ShowMarked() return end
		if action ~= "" then
			if not GK.Macro.SPEC[action] then GK.Warn(L["ROSTER_NEEDS_ARGUMENT"]) return end
			if not GK.Roster.Allowed(action) then GK.Warn(format(L["ROSTER_ACTION_OFF"], action)) return end
			local shown = 0
			for _, standing in ipairs({ P.ACTING, P.PROPOSED, P.HELD, P.EXCLUDED }) do
				for _, entry in ipairs(plan.standings[standing]) do
					-- A member held for several actions is listed under each, as
					-- the counts already file them (2.5.16).
					local held = false
					for _, a in ipairs(entry.verdict.heldFor or {}) do
						if a == action then held = true end
					end
					if (entry.verdict.forAction == action or held) and shown < 40 then
						GK.Print(StandingLine(entry))
						shown = shown + 1
					end
				end
			end
			local cause = plan.emptyCause[action]
			if cause then GK.Print(format(L["EMPTY_BECAUSE"], action, cause)) end
			return
		end

		GK.Print(format(L["ROSTER_PLAN"],
			#plan[P.PROMOTE], #plan[P.DEMOTE], #plan[P.KICK], #plan.standings[P.HELD]))
		for _, act in ipairs({ P.PROMOTE, P.DEMOTE, P.KICK }) do
			local c = plan.counts[act]
			GK.Print(format(L["PLAN_ACTION_LINE"], act,
				c[P.ACTING] or 0, c[P.PROPOSED] or 0, c[P.HELD] or 0, c[P.EXCLUDED] or 0))
			local cause = plan.emptyCause[act]
			if cause then GK.Print("    |cff888888" .. cause .. "|r") end
		end
		if plan.gated > 0 then
			GK.Print(format(L["STANDING_RANK_GATE"], plan.gated))
		end
		-- Whom the kick-exceptions file kept off the removal list (2.9.3).
		for _, kept in ipairs(plan.spared or {}) do
			GK.Print(format(L["PLAN_SPARED_LINE"], kept.record.name or "?", kept.rule.name or "?",
				GK.Policy.KickExceptionText(kept.exception)))
		end
	end)


	Register("arm", L["CMD_HELP_ARM"], function(rest)
		local action = rest:match("^(%S+)") or ""
		action = action:lower()
		if not GK.Macro.SPEC[action] then
			GK.Warn(L["ROSTER_NEEDS_ARGUMENT"])
			return
		end

		local ok, count, left, total = GK.Roster.Arm(action)
		if not ok then
			GK.Warn(tostring(count))
			return
		end

		GK.Print(format(L["ROSTER_ARMED"], count, total, GK.Macro.SPEC[action].macroName))
		if left and left > 0 then
			GK.Print(format(L["ROSTER_NEXT_BATCH"], count, left))
		end
	end)

	Register("disarm", L["CMD_HELP_DISARM"], function(rest)
		local action = (rest:match("^(%S+)") or ""):lower()
		if not GK.Macro.SPEC[action] then
			GK.Warn(L["ROSTER_NEEDS_ARGUMENT"])
			return
		end
		local _, waiting = GK.Roster.Disarm(action)
		-- in combat the cancel has said the macro waits; "cleared" would not be true yet
		if waiting ~= "waiting" then GK.Print(format(L["ROSTER_DISARMED"], action)) end
	end)

	--- `keep <name>` alone toggles. With `for 30d`, `until 2026-12-31` or
	--- `because <text>` it sets, carrying the reason and the expiry into the
	--- exemption -- sparing somebody from a policy is a policy decision, and one
	--- with no record is how the ledger and the rules diverge (USE-CASES.md UC-A6).
	--- The clearing form stays a bare toggle: the opposite command would be
	--- `unkeep`, and a pair of commands that differ by three letters is a pair an
	--- operator gets wrong at speed, on the list that decides who is safe from a
	--- kick.
	--- "2026-12-31" -> that day's noon, or nil for a day that does not exist or has passed.
	local function KeepUntil(y, m, d)
		y, m, d = tonumber(y), tonumber(m), tonumber(d)
		local at = time({ year = y, month = m, day = d, hour = 12 })
		-- the clock turns 31 February into 3 March: only a date that comes back as typed is one
		if not at or date("%Y-%m-%d", at) ~= format("%04d-%02d-%02d", y, m, d) or at <= GK.Now() then return nil end
		return at
	end

	--- Anything after the name that cannot be read is refused: left out, the line would be the bare toggle, and
	--- "keep Ann until Friday" would take Ann's protection away.
	local function ParseKeep(rest)
		rest = (rest or ""):gsub("^%s+", ""):gsub("%s+$", "")
		local last = rest:match("%s(%S+)$")
		if rest == "" or last == "for" or last == "until" or last == "because" then return nil end
		local detail, given = {}, false
		local tail = rest
		local becauseAt = tail:find("%s+because%s+")
		if becauseAt then
			local because = tail:sub(becauseAt):match("^%s+because%s+(.+)$")
			if because then
				detail.reason = because:gsub("%s+$", "")
				tail = tail:sub(1, becauseAt - 1)
				given = true
			end
		end
		local forAt = tail:find("%s+for%s+")
		local untilAt = tail:find("%s+until%s+")
		local cutAt = (forAt and untilAt) and math.min(forAt, untilAt) or (forAt or untilAt)
		local who = (cutAt and tail:sub(1, cutAt - 1) or tail):gsub("%s+$", "")
		local mods = cutAt and tail:sub(cutAt) or ""
		if who == "" then return nil end

		local span = mods:match("%s+for%s+(%S+)")
		if span then
			local parsed = GK.RuleGrammar.Span(span)
			if not parsed then return nil, format(L["RULE_GRAMMAR_BAD_SPAN"], span) end
			detail["until"] = GK.Now() + GK.Rules.Days(parsed) * 24 * 3600
			given = true
		end
		local y, m, d = mods:match("%s+until%s+(%d%d%d%d)%-(%d%d)%-(%d%d)%f[%s%z]")
		if y then
			detail["until"] = KeepUntil(y, m, d)
			if not detail["until"] then return nil end
			given = true
		end
		local unread = mods:gsub("%s+for%s+%S+", "", 1):gsub("%s+until%s+%d%d%d%d%-%d%d%-%d%d%f[%s%z]", "", 1)
		if unread:find("%S") then return nil end
		return who, nil, detail, given
	end

	Register("keep", L["CMD_HELP_KEEP"], function(rest)
		local who, bad, detail, given = ParseKeep(rest)
		if bad then GK.Warn(bad) return end
		if not who or not detail then
			GK.Warn(L["KEEP_USAGE"])
			return
		end

		local rules = GK.Policy.Rules()
		if not rules then
			GK.Warn(L["ROSTER_NO_GUILD"])
			return
		end

		local short = GK.SplitFullName(who)
		local already = GK.Policy.Exemption(rules, short)
		if already and not given then
			GK.Policy.SetExempt("names", who, false)
			GK.Print(format(L["ROSTER_KEEP_CLEARED"], short))
			return
		end

		GK.Policy.SetExempt("names", who, true, nil, detail)
		local line = format(L["ROSTER_KEEP_SET"], short)
		if detail.reason then line = line .. " " .. format(L["ROSTER_EXEMPT_NAME_WHY"], detail.reason) end
		if detail["until"] then
			line = line .. " " .. format(L["ROSTER_EXEMPT_UNTIL"], date("%Y-%m-%d", detail["until"]))
		end
		GK.Print(line)
	end)

	Register("standings", L["CMD_HELP_STANDINGS"], function()
		GK.StandingsFrame.Show()
	end)

	-- "Why is this person (not) on the list?" -- one member's standing and the
	-- engine's own reason for it. USE-CASES.md UC-C2.
	Register("why", L["CMD_HELP_WHY"], function(rest)
		local name = (rest or ""):gsub("^%s+", ""):gsub("%s+$", "")
		local record, verdict = GK.Policy.Why(name)
		if not record then GK.Warn(tostring(verdict)) return end
		GK.Print(StandingLine({ record = record, verdict = verdict }))
		GK.Print("  " .. format(L["WHY_DETAIL"], record.rankName or "?",
			GK.Roster.TenureText(record), Presence(record)))
		local history = record.history or {}
		for i = math.max(1, #history - 4), #history do
			local act = history[i]
			GK.Print(format(L["WHY_HISTORY"], date("%Y-%m-%d", act.at), act.action,
				act.cause == "hand" and L["ROSTER_BY_HAND"] or (act.cause or "?")))
		end
	end)

	-- The deliberate act: one member, because the operator said so, through the
	-- same gate, macro and settlement as a rule. USE-CASES.md UC-D5.
	-- Bare (no name): opens that action's tab in the floating Roster window.
	local ACTION_FRAME = { promote = "PromoteFrame", demote = "DemoteFrame", kick = "RemoveFrame" }
	for _, action in ipairs({ "promote", "demote", "kick" }) do
		Register(action, L["CMD_HELP_" .. action:upper()], function(rest)
			local trimmed = (rest or ""):gsub("^%s+", ""):gsub("%s+$", "")
			if trimmed == "" then
				local mod = GK[ACTION_FRAME[action]]
				if mod and mod.Show then mod.Show() end
				return
			end
			local ok, message = GK.Roster.ArmNamed(action, trimmed)
			if not ok then GK.Warn(tostring(message)) return end
			GK.Print(format(L["ROSTER_ARMED_ONE"], action, message,
				GK.Macro.SPEC[action].macroName))
		end, While(action))
	end

	Register("remove", L["CMD_HELP_REMOVE"], function(rest)
		local trimmed = (rest or ""):gsub("^%s+", ""):gsub("%s+$", "")
		if trimmed == "" then
			GK.RemoveFrame.Show()
			return
		end
		local ok, message = GK.Roster.ArmNamed("kick", trimmed)
		if not ok then GK.Warn(tostring(message)) return end
		GK.Print(format(L["ROSTER_ARMED_ONE"], "kick", message,
			GK.Macro.SPEC.kick.macroName))
	end, While("kick"))
end

-- /demoter and /gdm (GuildDemote's own commands, kept since it moved in): Demote's, so they exist only while
-- demote is on. They were GuildKeeper's (UI/KeeperCommands.lua) until the fat core, 2026-11-28.
local DemoteWords = GK.NewModule("DemoteWords", "demote")

function DemoteWords:OnEnable()
	SLASH_GUILDKEEPER_DEMOTER1 = "/demoter"
	SLASH_GUILDKEEPER_DEMOTER2 = "/gdm"
	SlashCmdList["GUILDKEEPER_DEMOTER"] = function()
		if not GK.SlashCommands.Run("demoter") then GK.Warn(GK.L["PART_NOT_INSTALLED"], "demoter") end
	end
end

function DemoteWords:OnDisable()
	SlashCmdList["GUILDKEEPER_DEMOTER"] = nil
end
