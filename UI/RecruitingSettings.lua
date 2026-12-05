select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/RecruitingSettings.lua" -- stamp
-- RecruitingSettings.lua
-- Layer: UI. Recruiting's sections of the GuildKeeper settings panel, contributed to the core's panel (3.0.0).
-- They were in UI/Settings.lua until 3.0.0; the core builds the panel from what is installed.

local _, GK = ...
local L = GK.L
local Panel = GK.Settings
local Bind, BindChoice = Panel.Bind, Panel.BindChoice

local Contribution = GK.NewModule("RecruitingSettings", "recruiting")
local contributed = false

--- Adds this part's words, sections and pages to the core's hosts, once (a second boot in the
--- same session must not list them twice).
function Contribution:OnInit()
	if contributed then return end
	contributed = true

	-- ---------------------------------------------------------------------------
	-- Layout
	-- ---------------------------------------------------------------------------
	-- WHAT IS DELIBERATELY NOT HERE, so its absence reads as a decision rather
	-- than an oversight the next audit has to re-derive. Everything below is still
	-- settable through `/gkeeper config`; none of it is locked.
	--
	--   scheduler.freshYieldWindow, conversionPriorA/B,
	--   yieldRecovery, shrinkageStrength   the ranking algorithm's constants. A
	--                                      panel cannot explain a Beta prior in a
	--                                      tooltip, and a player who moves one
	--                                      without understanding it degrades the
	--                                      addon in a way they cannot diagnose.
	--   scan.mergeHeadroom                 the hysteresis that stops the partition
	--                                      thrashing. Same argument.
	--   scan.resultCap                     the server's limit, not a preference.
	--                                      Exposed only so a future server change
	--                                      does not need a patch.
	--   ledger.detailEntries               the secondary threshold. maxEntries is
	--                                      the one with a consequence worth
	--                                      stating, and two sliders that must stay
	--                                      ordered is a worse control than one.
	--   scheduler.timeBucketsEnabled       left on by default (true) and hidden
	--                                      rather than keeping a one-checkbox
	--                                      Priority & Learning section in the
	--                                      sidebar; still settable via /bol set.
	--   ui.minimapAngle                    set by dragging the button.
	--
	-- The line is: a setting whose consequence can be stated in a sentence belongs
	-- in the panel. One that needs a paragraph about shrinkage belongs behind the
	-- slash command.

	--- THE RECRUITING SECTION (core 3.0.1). These were the panel's first page until the guild lead found it,
	--- 2026-11-27: "when i click the main settings header i see this screen i didnt realize exists. can you
	--- make this screen information only - and whatever these settings are need their own tab". So the first
	--- page is the overview, and its switches are this section, at the top of the sidebar, in two parts as
	--- the game's own Tracking page is laid out. "Greet new members" went to Welcomes -> Settings, over the
	--- switches it governs.
	---
	--- A row that only means something while a switch above it is on is nested under it and greyed out with
	--- it (Panel.DependsOn): the guild lead, "it seems like if this is unchecked the other ones should be
	--- disabled".
	local function BuildRecruiting(category)
		local Check, Slider, DependsOn = Panel.Check, Panel.Slider, Panel.DependsOn
		local function Seconds(value) return format(L["OPT_SECONDS"], value) end

		Panel.AddHeader(category, L["OPT_HEADER_WHISPERING"])

		local whisper = Check(category, "pipeline.whisperEnabled", "OPT_WHISPER")

		-- The whisper gate (2.5.7), directly under the whisper switch, with its
		-- wait beside it. The guild lead, 2026-11-18: "make that a configurable on
		-- off setting"; and his standing rule for this addon, a mode he can turn
		-- on or off is a box on the page it affects, never only a slash command.
		local gate = Check(category, "pipeline.whisperGate", "OPT_WHISPER_GATE")
		DependsOn(gate, whisper, { "pipeline.whisperEnabled" })
		DependsOn(Slider(category, "pipeline.whisperGateWait", "OPT_WHISPER_GATE_WAIT", 1, 30, 1, Seconds),
			gate, { "pipeline.whisperEnabled", "pipeline.whisperGate" })
		DependsOn(BindChoice(category, "pipeline.templateRotation",
			L["OPT_ROTATION"], L["OPT_ROTATION_TIP"], "OPT_ROTATION"), whisper, { "pipeline.whisperEnabled" })

		-- The invite settings (2.5.15: back on Forever, but for "Send guild
		-- invites" below, GK.InviteSettingOffered).
		local invites = GK.InvitesOffered()
		if invites or GK.InviteSettingOffered() then
			Panel.AddHeader(category, L["OPT_HEADER_INVITES"])
		end

		-- When someone says yes (2.5.10): invite them next, or keep whispering and
		-- invite the ready ones afterwards. Also on the queue window, where he whispers.
		if invites then
			Check(category, "pipeline.yesInviteNext", "OPT_YES_NEXT")

			-- One invite at a time (2.7.0): the next /ginvite waits for this one's
			-- answer, at most the wait. Also a switch on the queue's invite bar.
			local waitJoin = Check(category, "pipeline.inviteWaitJoin", "OPT_INVITE_WAIT_JOIN")
			DependsOn(Slider(category, "pipeline.inviteWaitSeconds", "OPT_INVITE_WAIT_SECONDS", 15, 600, 15, Seconds),
				waitJoin, { "pipeline.inviteWaitJoin" })
		end

		-- The one toggle the requirements single out as needing to be obvious
		-- rather than buried: enabling automatic invites (REQUIREMENTS §6). The
		-- only invite control not on Forever (2.5.15, GK.InviteSettingOffered):
		-- the one he asked to have taken out.
		if GK.InviteSettingOffered() then
			Check(category, "pipeline.inviteEnabled", "OPT_INVITE")
		end

		-- Its label says "prioritise", but all it ever governed was inviting
		-- someone who replied (Permissions.CanInvite): a reply goes to the front
		-- with or without it. So not on Forever either.
		if invites then
			Check(category, "pipeline.inviteOnReply", "OPT_INVITE_ON_REPLY")
		end

		-- Directly under the reply switch, because it is about the same rows: a
		-- reply still waiting survives a /reload (2.4.12). On by default, and
		-- still a visible control rather than a slash-command setting -- the
		-- player's rule is that a mode which changes what the queue shows is
		-- switched where it can be seen. The window sits right beneath its switch.
		local restore = Check(category, "pipeline.restoreReplies", "OPT_RESTORE_REPLIES")
		DependsOn(Slider(category, "pipeline.restoreReplyHours", "OPT_RESTORE_HOURS", 1, 168, 1, function(value)
			if value == 1 then return L["OPT_ONE_HOUR"] end
			return format(L["OPT_HOURS"], value)
		end), restore, { "pipeline.restoreReplies" })

		-- The rest of the queue (2026-12-02), under the replies: the same
		-- question about other rows, and the window beneath its switch. 0 is
		-- "until you act on them".
		local keep = Check(category, "pipeline.persistQueue", "OPT_PERSIST_QUEUE")
		DependsOn(Slider(category, "pipeline.persistQueueHours", "OPT_PERSIST_HOURS", 0, 168, 1, function(value)
			if value == 0 then return L["OPT_PERSIST_FOREVER"] end
			if value == 1 then return L["OPT_ONE_HOUR"] end
			return format(L["OPT_HOURS"], value)
		end), keep, { "pipeline.persistQueue" })
	end

	--- The guild-chat wait box's label (2.5.6). It carried the wait's shortest and longest seconds ("Wait 5 to
	--- 20s") until core 3.0.1: the guild lead, 2026-11-27, "this has values hard coded in the description? nah,
	--- right? fix that?" -- the two numbers are the boxes indented under it, so the label is the words alone.
	--- Welcome behavior controls live on the Welcomes page's Settings tab (UI/TemplatesFrame.lua), and search
	--- range / level band controls live on the unified Searching page (UI/BandsFrame.lua).
	function Panel.WaitLabel()
		return L["OPT_WELCOME_GUILD_WAIT"]
	end

	--- Where "left quickly" ends and "settled in" begins.
	---
	--- The edges move; the number of them does not. Each bucket has a written
	--- meaning and a locale string, so a variable count would mean generated
	--- labels nobody composed. What actually differs between guilds is where the
	--- lines fall -- a raiding guild cares about the first week, a levelling guild
	--- about the first month.
	local function BuildTracking(category)
		local Settings = _G.Settings

		local refusals = Bind(category, "tracking.detectRefusals", Settings.VarType.Boolean,
			L["OPT_DETECT_REFUSALS"], L[GK.InviteWording("OPT_DETECT_REFUSALS_TIP")])
		if refusals then
			Settings.CreateCheckbox(category, refusals, L[GK.InviteWording("OPT_DETECT_REFUSALS_TIP")])
		end

		-- The switch over the three edges it governs (core 3.0.1): off, nobody's stay is measured, so the
		-- edges are greyed out under it rather than sitting live above it.
		local retention = Panel.Check(category, "tracking.retentionEnabled", "OPT_RETENTION")

		local edges = {
			{ path = "tracking.retention_day",   key = "OPT_RETENTION_DAY",   low = 0.25, high = 14 },
			{ path = "tracking.retention_week",  key = "OPT_RETENTION_WEEK",  low = 1,    high = 60 },
			{ path = "tracking.retention_month", key = "OPT_RETENTION_MONTH", low = 2,    high = 180 },
		}

		for i = 1, #edges do
			local edge = edges[i]
			Panel.DependsOn(Panel.Slider(category, edge.path, edge.key, edge.low, edge.high, 0.25,
				function(value) return GK.StatsView.Window(value) end), retention, { "tracking.retentionEnabled" })
		end
	end

	-- Listed under GuildKeeper Recruiter's own entry in the AddOns list (2026-12-01, Panel.OwnerOf).
	Panel.AddSection(5, "OPT_SECTION_RECRUITING", BuildRecruiting, { capability = "recruiting" })
	if Panel.AddOverview then
		-- With welcoming listed under the same entry (GuildKeeper_GM switches both on, and neither plugin is loaded),
		-- this paragraph speaks for both (the welcomes and their page are in it, and /gk welcome is listed). With
		-- GuildKeeper Welcomer loaded, welcoming has its own entry and paragraph (2026-12-01).
		Panel.AddOverview({ order = 10, title = "OVERVIEW_RECRUITING_TITLE", capability = "recruiting",
			body = function()
				return (GK.IsActive("welcoming") and Panel.SameOwner("recruiting", "welcoming"))
					and "OVERVIEW_RECRUITING_BODY" or "OVERVIEW_RECRUITING_BODY_ONLY"
			end,
			commands = { "ticker", "queue", "templates", "welcome", "bands", "stats" } })
	end
	Panel.AddSection(40, "OPT_SECTION_TRACKING", BuildTracking, {
		group = "tracking",
		subOrder = 10,
		header = "OPT_HEADER_RETENTION",
		capability = "recruiting",
	})

	-- The message pools' pages are contributed by UI/TemplatesFrame.lua itself since 2026-11-30: they are shared
	-- with welcoming (GuildKeeper_Welcomer), and only the ones whose feature is on are built.
	Panel.AddPage({ key = "results", label = "OPT_SECTION_RESULTS", module = "StatsFrame", order = 10,
		capability = "recruiting" })
	Panel.AddPage({ key = "bands", aliases = { "searching" }, label = "OPT_SECTION_SEARCH",
		module = "BandsFrame", order = 20, sectionOrder = 20, capability = "recruiting" })

	-- The minimap button's Recruiting entries, tooltip lines and left click (the search bar), contributed to the
	-- core's button (3.0.0); they were written into UI/Minimap.lua until then.
	local Minimap_ = GK.Minimap
	if Minimap_ and Minimap_.AddMenu then
		-- Windows: the bar and the queue float over the world. Options: Messages, Results and Searching are
		-- pages of the options panel (Panel.OpenTo), so they are listed under Options (2026-11-30).
		Minimap_.AddMenu(L["MENU_TICKER"], function() GK.Ticker.Toggle() end, 10, "recruiting.ticker", "windows")
		Minimap_.AddMenu(L["MENU_QUEUE"], function() GK.QueueFrame.Toggle() end, 11, "recruiting.queue", "windows")
		Minimap_.AddMenu(L["MENU_TEMPLATES"], function() GK.TemplatesFrame.Show() end, 12, "recruiting.templates",
			"options")
		Minimap_.AddMenu(L["MENU_RESULTS"], function() GK.StatsFrame.Show() end, 13, "recruiting.results", "options")
		Minimap_.AddMenu(L["MENU_BANDS"], function() GK.BandsFrame.Show() end, 14, "recruiting.bands", "options")
		-- The bar, not the options. Left-click is the frequent press, and what someone wants frequently is the
		-- thing that searches; the panel is a place you visit once and then leave alone.
		Minimap_.SetLeftClick(function() GK.Ticker.Toggle() end)
		Minimap_.AddTooltip(function(tooltip)
			tooltip:AddLine(GK.Controller.Describe().label or "", 1, 1, 1)
			local session = GK.Stats.Session()
			tooltip:AddLine(format(L["TOTALS"],
				GK.Controller.Totals().whispers, session.replies or 0,
				session.joins or 0, GK.Queue.Count()), 0.7, 0.7, 0.7)
		end, "recruiting.summary")
	end
end
