select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/RecruitingCommands.lua" -- stamp
-- RecruitingCommands.lua
-- Layer: UI. Recruiting's slash words under /gkeeper, contributed to the core's dispatcher (3.0.0).
-- They were in UI/SlashCommands.lua until 3.0.0; the core keeps the dispatcher and its own words, so
-- /gkeeper works with this part absent and lists only what is installed.

local _, GK = ...
local L = GK.L
local Register = GK.SlashCommands.Register

local Contribution = GK.NewModule("RecruitingCommands", "recruiting")
local contributed = false

--- Adds this part's words, sections and pages to the core's hosts, once (a second boot in the
--- same session must not list them twice).
function Contribution:OnInit()
	if contributed then return end
	contributed = true

	Register("go", L["CMD_HELP_GO"], function()
		local ok, reason = GK.Controller.Press()
		if not ok and reason then GK.Warn(reason) end
	end)

	Register("scan", L["CMD_HELP_SCAN"], function()
		local ok, reason = GK.Controller.Scan()
		if not ok and reason then GK.Warn(reason) end
	end)

	Register("skip", L["CMD_HELP_SKIP"], function()
		if not GK.Controller.Skip() then GK.Warn(L["QUEUE_EMPTY"]) end
	end)

	Register("next", L["CMD_HELP_NEXT"], function()
		GK.Print(GK.Controller.Describe().label or "")
	end)

	-- The sweep's place (2026-12-06): "i should also be able to move where the cursor is at in the loop".
	Register("from", L["CMD_HELP_FROM"], function(rest)
		local group, reason = GK.Scheduler.MoveToLevel(rest)
		if group then GK.Print(format(L["SWEEP_MOVED"], GK.Groups.Label(group))) else GK.Warn(reason) end
	end)

	Register("restart", L["CMD_HELP_RESTART"], function()
		local group = GK.Scheduler.MoveToStart()
		if group then GK.Print(format(L["SWEEP_RESTARTED"], GK.Groups.Label(group))) else GK.Warn(L["BTN_NO_GROUPS"]) end
	end)

	Register("bands", L["CMD_HELP_BANDS"], function()
		if GK.BandsFrame.Show() then return end

		GK.Print(GK.Groups.IsAdaptive() and L["BAND_MODE_ADAPTIVE_ON"]
			or L["BAND_MODE_MANUAL_ON"])
		for _, band in ipairs(GK.Groups.ManualBands(true)) do
			GK.Print(format("  %d-%d%s", band.low, band.high, band.off and (" (" .. L["BAND_OFF"] .. ")") or ""))
		end
	end)

	Register("templates", L["CMD_HELP_TEMPLATES"], function()
		if GK.TemplatesFrame.Show() then return end

		-- Printing is the fallback for a player who turned the window off.
		for _, template in ipairs(GK.Templates.All()) do
			local stat = GK.Stats.Template(template.id)
			GK.Print(format("  [%d]%s %d/%d  %s", template.id,
				template.enabled == false and " (off)" or "",
				stat and stat.joins or 0, stat and stat.sent or 0,
				GK.Text.Cut(template.text or "", 60)))
		end
	end)

	Register("stats", L["CMD_HELP_STATS"], function()
		-- The window says strictly more, including which numbers are too thin to
		-- act on. Printing is the fallback for a player who turned the UI off, not
		-- the primary answer.
		if GK.StatsFrame.Show() then return end

		local total = GK.Stats.Total()
		GK.Print(format(L["TOTALS"], total.sent, total.replies, total.joins, GK.Queue.Count()))

		local rows = GK.Stats.Templates()
		for i = 1, math.min(5, #rows) do
			local row = rows[i]
			GK.Print(format("  %d/%d  %s", row.joins, row.sent, GK.Text.Cut(row.text or "", 50)))
		end
	end)

	Register("add", L["CMD_HELP_ADD"], function(rest)
		if rest == "" then
			local ok, message = GK.Manual.AddTarget()
			if ok then GK.Print(message) else GK.Warn(message) end
			return
		end

		-- On Forever, a single two-part character name ("FirstName Surname")
		-- contains one space; treat it as a single name unless commas/semicolons
		-- or 3+ tokens indicate a pasted list.
		if rest:find("[,;]") or (rest:find("%s") and not GK.IsValidCharacterName(rest)) then
			local added, skipped = GK.Manual.AddList(rest)
			GK.Print(format(L["CMD_ADDED_LIST"], added, skipped))
		else
			local ok, message = GK.Manual.Queue(rest)
			if ok then GK.Print(message) else GK.Warn(message) end
		end
	end)

	local QUEUE_TAB_ALIASES = {
		all       = "all",
		accepted  = "accepted",
		accept    = "accepted",
		questions = "questions",
		question  = "questions",
		outreach  = "outreach",
	}

	Register("queue", L["CMD_HELP_QUEUE"], function(rest)
		local sub = type(rest) == "string" and rest:match("^%s*(%S+)%s*$") or nil
		if not sub or sub == "" then
			GK.QueueFrame.Toggle()
			return
		end
		if sub:lower() == "dismiss" then
			GK.QueueFrame.DismissUnsaved()
			return
		end
		local tab = QUEUE_TAB_ALIASES[sub:lower()]
		if not tab or not GK.QueueFrame.SetTab(tab) then
			GK.Warn(L["CMD_UNKNOWN_HEADER"])
			return
		end
		GK.QueueFrame.Show()
	end)

	Register("reply", L["CMD_HELP_REPLY"], function(rest)
		local ok, reason = GK.QueueFrame.OpenNextReply(rest)
		if not ok and reason then GK.Warn(reason) end
	end)

	Register("applicants", L["CMD_HELP_APPLICANTS"], function()
		GK.GuildFinder.Refresh()
		local list = GK.GuildFinder.Applicants()

		if #list == 0 then
			GK.Print(L["GF_NONE"])
			GK.GuildFinder.Request()
			return
		end

		GK.Print(format(L["GF_HEADER"], #list))
		for i = 1, #list do
			local applicant = list[i]
			GK.Print(format("  %s (%s %s)", applicant.name,
				tostring(applicant.level or "?"), applicant.className or ""))
			-- What they wrote is the whole reason this source is worth having.
			if applicant.message and applicant.message ~= "" then
				GK.Print("    |cff888888" .. applicant.message .. "|r")
			end
		end
	end)

	Register("keyword", L["CMD_HELP_KEYWORD"], function(rest)
		-- Not optional polish. Keywords ship in English and cannot be derived from
		-- any API, so without this a non-English player has no way to make chat
		-- monitoring work at all.
		local action, phrase = rest:match("^(%S+)%s*(.*)$")
		action = (action or ""):lower()

		if action == "add" and phrase ~= "" then
			if GK.ChatWatch.AddKeyword(phrase) then
				GK.Print(format(L["KEYWORD_ADDED"], phrase))
			else
				GK.Warn(format(L["KEYWORD_EXISTS"], phrase))
			end
		elseif action == "remove" and phrase ~= "" then
			if GK.ChatWatch.RemoveKeyword(phrase) then
				GK.Print(format(L["KEYWORD_REMOVED"], phrase))
			else
				GK.Warn(format(L["KEYWORD_MISSING"], phrase))
			end
		else
			local list = GK.ChatWatch.Keywords()
			GK.Print(format(L["KEYWORD_HEADER"], #list))
			for i = 1, #list do
				GK.Print("  " .. list[i])
			end
			GK.Print(L["KEYWORD_USAGE"])
		end
	end)

	local function ParseNoteArgs(rest)
		if not rest or rest == "" then return nil, "" end
		local explicitName, explicitText = rest:match("^(.-)%s+%-%-%s*(.*)$")
		if explicitName and explicitName ~= "" then
			return explicitName, explicitText or ""
		end
		local w1, w2, tail = rest:match("^(%S+)%s+(%S+)%s*(.*)$")
		if w1 and w2 and GK.IsForever() and not w1:find("-", 1, true) and not w2:find("-", 1, true) then
			local twoWord = GK.FormatCharacterName(w1 .. " " .. w2)
			local oneWord = GK.FormatCharacterName(w1)
			local normRealm = GK.API.GetNormalizedRealmName()
			local twoKey = GK.Ledger.PlayerKey(nil, twoWord, normRealm)
			local oneKey = GK.Ledger.PlayerKey(nil, oneWord, normRealm)
			if (twoKey and GK.Ledger.Get(twoKey))
				or GK.Census.Find(twoWord)
				or (twoKey and GK.Ledger.GetNote(twoKey))
				-- a capital in any alphabet: a letter past ASCII that has a small form
				or ((w2:match("^[A-Z]") or (w2:byte(1) >= 128 and w2:lower() ~= w2)) and GK.IsValidCharacterName(twoWord)
					and not (oneKey and GK.Ledger.Get(oneKey))) then
				return twoWord, tail or ""
			end
		end
		return rest:match("^(%S+)%s*(.*)$")
	end

	Register("note", L["CMD_HELP_NOTE"], function(rest)
		-- Addon-local notes, per REQUIREMENTS §10. Officer notes are closed to addons, so this
		-- is the only annotation available and it needs a way in.
		local name, text = ParseNoteArgs(rest)
		if not name then
			GK.Warn(L["NOTE_USAGE"])
			return
		end

		-- Through SplitFullName like every other place a name becomes a key
		-- (Guides/AddonDevelopment.md §1ax).
		local parsed, realm = GK.SplitFullName(name)
		parsed = GK.FormatCharacterName(parsed) or (parsed:sub(1, 1):upper() .. parsed:sub(2))

		local key = GK.Ledger.PlayerKey(nil, parsed, realm)
		if not key then
			GK.Warn(L["NOTE_USAGE"])
			return
		end
		name = parsed

		if text == "" then
			local existing = GK.Ledger.GetNote(key)
			GK.Print(existing and format(L["NOTE_SHOW"], name, existing)
				or format(L["NOTE_NONE"], name))
		else
			GK.Ledger.SetNote(key, text)
			GK.Print(format(L["NOTE_SET"], name))
		end
	end)

	--- Responds to a Guild Finder applicant by name.
	---
	--- The respond path needs a hardware event, and a slash command is one. NAMED
	--- rather than indexed, because an index shifts under you when the list
	--- refreshes between reading it and typing.
	---
	--- Shared by accept and decline, which is how the asymmetry that prompted it
	--- gets fixed rather than merely balanced: two copies of this loop would be two
	--- places for the next lookup rule to drift (§1aw).
	local function Respond(rest, accept, announce)
		GK.GuildFinder.Refresh()
		local list = GK.GuildFinder.Applicants()
		local target = ((rest or ""):gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " ")):lower()

		for i = 1, #list do
			if list[i].name:lower() == target then
				-- A PLAIN BRANCH, not `accept and Accept(...) or Decline(...)`.
				--
				-- That idiom is wrong twice over here, and the second way is
				-- dangerous. Accept returns FALSE plus a reason when it refuses --
				-- no guild, wrong rank -- and `false or Decline(...)` then goes on
				-- to DECLINE the applicant. A refused acceptance would silently
				-- perform the opposite, irreversible action.
				--
				-- It also drops `reason`, because and/or keeps only the first
				-- return value, so the warning below would have printed nothing.
				-- Caught by driving both commands through the dispatcher: every
				-- response came back accept=false, including the accept.
				local ok, reason
				if accept then
					ok, reason = GK.GuildFinder.Accept(list[i])
				else
					ok, reason = GK.GuildFinder.Decline(list[i])
				end
				if ok then GK.Print(format(L[announce], list[i].name))
				else GK.Warn(reason) end
				return
			end
		end
		GK.Warn(L["GF_NO_APPLICANT"])
	end

	--- Invites one named player.
	---
	--- A slash command IS a hardware event, which is the whole reason this can
	--- exist at all: the invite goes out on the keypress that submits the line,
	--- not on a timer afterwards. Not on Forever (2.5.11, GK.InvitesOffered):
	--- there it is neither run nor listed in the help.
	Register("invite", L["CMD_HELP_INVITE"], function(rest)
		local ok, message = GK.Actions.InviteNamed(rest)
		if ok then GK.Print(message) else GK.Warn(message) end
	end, function() return GK.InvitesOffered() end)

	--- Whispers the guild description (the Info message) to one named player --
	--- the keyboard twin of the queue's Info button. Bare, it says how to use it.
	Register("info", L["CMD_HELP_INFO"], function(rest)
		local ok, message = GK.Actions.InfoNamed(rest)
		if ok then GK.Print(message) else GK.Warn(message) end
	end)

	Register("accept", L["CMD_HELP_ACCEPT"], function(rest)
		Respond(rest, true, "GF_ACCEPTED")
	end)

	-- The other half. Accept shipped without it, so an applicant the player did not
	-- want could be surfaced, considered and then only ignored -- and
	-- GuildFinder.Decline sat fully implemented with no way to reach it. Found by
	-- Tests/reach-audit.py, which reports a function the suite calls and production
	-- does not.
	Register("decline", L["CMD_HELP_DECLINE"], function(rest)
		Respond(rest, false, "GF_DECLINED")
	end)

	Register("mouseover", L["CMD_HELP_MOUSEOVER"], function()
		local ok, message = GK.Manual.AddMouseover()
		if ok then GK.Print(message) else GK.Warn(message) end
	end)

	Register("ticker", L["CMD_HELP_TICKER"], function()
		GK.Ticker.Toggle()
	end)

	-- Recruiting's lines in /gkeeper diag (3.0.0: contributed, so the core's diag works without it).
	GK.SlashCommands.AddDiagnostic(function()
		local action = GK.Controller.Describe()
		GK.Print(format("  next: %s", tostring(action.label)))
		GK.Print(format("  kind=%s ready=%s waiting=%s",
			tostring(action.kind), tostring(action.ready),
			tostring(GK.Controller.IsWaiting())))
		GK.Print(format("  who: cooldown=%.1fs busy=%s",
			GK.Who.CooldownRemaining(), tostring(GK.Who.IsBusy())))
		GK.Print(format("  surfaces subscribed: %d", GK.Controller.ListenerCount()))
		GK.Print(format("  groups=%d classes=%d queue=%d",
			#GK.Groups.All(), #GK.GetClassList(), GK.Queue.Count()))
		GK.Print(format("  permission=%s guild=%s",
			tostring(GK.Permissions.State()), tostring(GK.Ledger.GuildKey())))

		-- The partition, in full. Six classes stayed split across four sweep
		-- rollovers and there was no way to see that from in-game -- the shape had
		-- to be read out of saved variables to establish that the reset was not
		-- running. A line of output is cheaper than that every time.
		local shape, split = {}, 0
		for _, group in ipairs(GK.Groups.All()) do
			shape[group.classToken] = (shape[group.classToken] or 0) + 1
		end
		for _, ranges in pairs(shape) do
			if ranges > 1 then split = split + 1 end
		end
		GK.Print(format("  bands=%s split=%d/%d classes, full levels by race and zone=%s",
			GK.Groups.IsAdaptive() and "automatic" or "manual", split, #GK.GetClassList(),
			GK.Scheduler.SplitsFullLevels() and "on" or "off"))
		if split > 0 then
			local named = {}
			for _, group in ipairs(GK.Groups.All()) do
				if (shape[group.classToken] or 0) > 1 then
					named[#named + 1] = GK.Groups.Label(group)
				end
			end
			GK.Print("  split: " .. table.concat(named, ", "))
		end

		-- Greeting is automatic and therefore invisible until it happens. Saying
		-- how many went out, and how many are waiting on the batch timer, is the
		-- difference between "it is not working" and "it has not fired yet".
		-- Only with GuildKeeper_Welcomer on (2026-11-30): without it nothing is greeted, so nothing is said.
		if GK.IsActive("welcoming") then
			GK.Print(format("  " .. L["TOTALS_WELCOMED"] .. ", %d waiting",
				GK.Controller.Totals().welcomes or 0, GK.Welcome.Pending()))
		end

		-- Empty is the expected state and is worth saying so, because an empty
		-- line reads as "not implemented" and a stated zero reads as a measurement.
		local errors, total = {}, 0
		for name, count in pairs(GK.db.tracking.inviteErrors or {}) do
			-- a combat error saved by an earlier build is not an invite error (Observer.IsInviteError)
			if GK.Observer.IsInviteError(name) then
				errors[#errors + 1] = name .. "=" .. count
				total = total + count
			end
		end
		table.sort(errors)
		GK.Print(format("  invite errors: %s",
			total > 0 and table.concat(errors, " ") or "none seen"))
		GK.Print(format("  unreadable system messages: %d", GK.Observer.UnreadableSystemMessages()))
		GK.Print(format("  unreadable whispers: %d", GK.Observer.UnreadableWhispers()))

		local progress = GK.Scheduler.Progress()
		GK.Print(format("  sweep %d, %d/%d groups seen, %d saturated",
			progress.cycles, progress.seen, progress.total, progress.saturated or 0))
		GK.Print(format("  this sweep: %d splits, %d seen through, %d narrowed, %d saturated, %d unseen, %d slices waiting",
			progress.splits or 0, progress.drained or 0, progress.narrowed or 0,
			progress.saturatedLeaves or 0, progress.unseen or 0, progress.pendingSlices or 0))
		if progress.last then
			local last = progress.last
			GK.Print(format("  last sweep: %d queries, %d splits, %d seen through, %d narrowed, %d saturated, %d unseen",
				last.queries, last.splits, last.drained, last.narrowed, last.saturated, last.unseen))
		end

		-- G-13, answered from ordinary use rather than from an experiment. One
		-- total above the cap proves the total is real; silence across many
		-- cap-filling results is only evidence, so both are shown and the verdict
		-- is never stated more strongly than the numbers behind it.
		local verdict, evidence = GK.Who.TotalSignal()
		GK.Print(format("  totalNumWhos: %s (highest=%d, over-cap=%d, differed=%d, full sets=%d)",
			verdict, evidence.highestTotal or 0, evidence.totalExceeded or 0,
			evidence.totalDiffered or 0, evidence.filledCap or 0))

		-- G-12: whether the server honours the combined filter. Unknown until a
		-- race-narrowed query actually returns rows.
		local v = GK.Who.FilterVerdict()
		local function state(x) return x == nil and "?" or tostring(x) end
		GK.Print(format("  /who filter honoured: level=%s class=%s race=%s",
			state(v.level), state(v.class), state(v.race)))
	end)
end
