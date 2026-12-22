select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/RosterBar.lua" -- stamp
-- RosterBar.lua
-- Layer: UI. The Roster bar (3.1.0-build.6): the roster's own floating bar, beside the recruiting one (UI/Ticker.lua).
--
-- The guild lead, 2026-11-30: "i want 2 diff bars like this - one for recruiting, and one for the roster. ... a single
-- button to do the kicking and promoting." Design: docs/design/2026-11-30-guildkeeper-dual-bars-timed-exceptions-p2p.md,
-- sections 1 and 2. It replaces the floating Roster button of 3.1.0 (UI/RosterButton.lua) and the roster pill that
-- sat on the recruiting bar; it keeps that button's saved settings (ui.rosterButton: "auto" | "on" | "off", and
-- ui.rosterButtonPos), so a bar he switched off stays off.
--
--   [ Kick Bob · 32d (1 of 4)                      ][R]
--     armed: Kick 10 loaded, 4 more                       <- only while a macro run is armed (/gk arm)
--
-- THE ONE BUTTON. /gremove, /gpromote and /gdemote are secure commands (Roster/Macro.lua): addon code cannot run
-- them, a player's click on a secure button can. So the button is the pages' kind (UI/DemoteFrame.lua): a
-- SecureActionButtonTemplate running a one-line macro for ONE person, set out of combat. Before the click it says
-- who and what; the click acts once; the button then locks until the roster shows the change (or the wait runs out)
-- and waits the press gap. It works the pages' own lists (GK.Demote.promote, .list, .remove), so a person pressed
-- here is pressed there too, and the same checks hold: rank rights, never yourself or anyone above you, never
-- anyone on the kick exceptions (Policy.KickException, timed ones included), a helper only the guild lead's list.
--
-- THE ORDER, fixed: removals, then promotions, then demotions (kicking before promoting, per the guild lead
-- 2026-12-03). Within each: the people ticked on that page first (his own picks), then whom the rules propose, then
-- (removals) his kick list.
--
-- IN COMBAT THE BAR STAYS EXACTLY AS IT IS (the guild lead, 2026-12-06: "the roster bar doesn't need to change during
-- combat"): no combat text, no resize, nothing shown or hidden, no redraw. It keeps the last thing it showed. The
-- button simply does not respond: a secure attribute driver clears its action type for the whole of combat ("[combat]
-- nil; macro"; the client's resolveDriver turns "nil" into no value, and a secure click with no type performs
-- nothing), so a press can never run a command, and never the same one twice while the label cannot move. Any redraw
-- asked for in combat is held, and one redraw happens when combat ends (PLAYER_REGEN_ENABLED).

local _, GK = ...
local L = GK.L

local RosterBar = GK.NewModule("RosterBar", "roster")

local bar, action, openButton, status
local enabled = false
local busHandler, rosterHandler, regenHandler, combatHandler
-- One function for the whole session, so Config.Watch keeps it once however often the bar is switched off and on.
local function OnSettingWritten() if enabled then RosterBar.Sync() end end
local current = nil           -- what the button will do: { action, name, rec, index, total, label }
local stats = { refreshes = 0, presses = 0, settled = 0 }
local inCombat = false
local dragging = false
local heldInCombat = false     -- a redraw was asked for in combat; done once when combat ends
-- On Automatic the bar shows only while there is something to press or wait on (9 Dec 2026: an officer's screen
-- carried a "Roster clear" bar all evening). Hidden that way it still redraws on the same signals and comes back.
local autoHidden = false

local WIDTH_MIN, WIDTH_MAX, HEIGHT = 220, 560, 32
local CHROME_X = 44           -- 5 left + 3 gap + 26 R + 5 right + 5 spare
local CONFIRM_SECONDS = 8
RosterBar.CONFIRM_SECONDS = CONFIRM_SECONDS
--- Docked at the left edge below the recruiting bar (LEFT 20,120), with room for its totals line, so the two never
--- overlap (9 Dec 2026: both sat in the middle of an officer's screen).
RosterBar.DEFAULT_ANCHOR = { "LEFT", "LEFT", 20, 60 }

local BACKDROP_SPEC = {
	bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
	edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
	tile = true,
	tileSize = 16,
	edgeSize = 14,
	insets = { left = 3, right = 3, top = 3, bottom = 3 },
}

--- The three actions in the button's order, each with its capability and the page list it works.
local ORDER = {
	{ action = "kick",    capability = "kick",    list = function() return GK.Demote.remove end,  verb = "ROSTERBAR_KICK" },
	{ action = "promote", capability = "promote", list = function() return GK.Demote.promote end, verb = "ROSTERBAR_PROMOTE" },
	{ action = "demote",  capability = "demote",  list = function() return GK.Demote.list end,    verb = "ROSTERBAR_DEMOTE" },
}
RosterBar.ORDER = ORDER

local function MeasureText(fs)
	if not fs then return 0 end
	local w = fs.GetUnboundedStringWidth and fs:GetUnboundedStringWidth() or 0
	if w > 0 then return w end
	return fs.GetStringWidth and fs:GetStringWidth() or 0
end

-- ---------------------------------------------------------------------------
-- What the next click does
-- ---------------------------------------------------------------------------

--- The names the rules propose for `action`, from the ready counts' cached plan (never a pass of its own); on a
--- helper's GuildKeeper, the guild lead's list.
local function Proposed(act, plan)
	local his = GK.Demote.HisNames(act)
	if his then return his end
	local out = {}
	for _, entry in ipairs(plan and plan[act] or {}) do
		out[#out + 1] = GK.Demote.ShortName(entry.record.fullName or entry.record.name)
	end
	return out
end

--- The candidates for one action, in order: ticked first, then proposed, then (kick) marked; each once.
local function Candidates(spec, roster, byName, me, numRanks, plan)
	local list = spec.list()
	local names, seen = {}, {}
	local function Add(name)
		if type(name) ~= "string" or seen[name] then return end
		seen[name] = true
		local rec = byName[name]
		if rec and not list.Acted(name) and not list.unconfirmed[name] and list.Can(rec, me, numRanks) == true then
			names[#names + 1] = rec
		end
	end
	for _, name in ipairs(list.queue) do Add(name) end
	for _, name in ipairs(Proposed(spec.action, plan)) do Add(name) end
	if spec.action == "kick" then
		local queued = (GK.KickQueue and GK.KickQueue.RosterNames) and GK.KickQueue.RosterNames(roster)
			or GK.Demote.MarkedNames(roster)
		for _, name in ipairs(queued) do Add(name) end
	end
	return names
end

--- The new rank's name for a promotion or demotion of `rec`, or nil.
local function ToRank(act, rec)
	local index = act == "promote" and rec.rankIndex or rec.rankIndex + 2   -- GuildControlGetRankName is 1-based
	local name = GK.API.GuildControlGetRankName(index)
	return type(name) == "string" and name ~= "" and name or nil
end

--- The words for one candidate: "Kick Bob · 32d (2 of 4)", "Promote Alice -> Acolyte (1 of 3)".
local function Label(spec, rec, index, total)
	local who = rec.name
	if spec.action == "kick" then
		if rec.offlineDays then who = format(L["ROSTERBAR_OFFLINE"], who, GK.Demote.LastOnlineText(rec.offlineDays)) end
	else
		local to = ToRank(spec.action, rec)
		if to then who = format(L["ROSTERBAR_TO"], who, to) end
	end
	return format(L[spec.verb], who, index, total)
end

--- What the next click will do, from the roster as it is now: { action, name, rec, index, total, label, list },
--- or nil when nothing is ready (or this character may not act on anyone).
function RosterBar.Next(now)
	if not GK.API.IsInGuild() then return nil end
	-- the rules' plan is the ready counts' own (cached); with nothing ready, nothing ticked and nothing pressed
	-- waiting, the roster is not even read
	local counts, plan = GK.Roster.ReadyPlan(nil, now)
	local anyPicked = false
	for _, spec in ipairs(ORDER) do
		local list = spec.list()
		if GK.IsActive(spec.capability) and (#list.queue > 0 or list.Locked()) then anyPicked = true end
	end
	if (counts.total or 0) == 0 and not anyPicked then
		for _, spec in ipairs(ORDER) do spec.list().barDone = nil end
		return nil
	end
	local roster, me = GK.Demote.ReadRoster(now)
	if not me then return nil end
	local byName = {}
	for _, rec in ipairs(roster) do byName[rec.name] = rec end
	local numRanks = GK.Demote.NumRanks()
	for _, spec in ipairs(ORDER) do
		if GK.IsActive(spec.capability) then
			local list = spec.list()
			-- a press of this action is still waiting to be seen: the button stays on it, locked
			if list.Locked() then
				return { action = spec.action, name = list.pending.name, locked = true, list = list, spec = spec }
			end
			local names = Candidates(spec, roster, byName, me, numRanks, plan)
			if #names > 0 then
				local done = list.barDone or 0
				local rec = names[1]
				return {
					action = spec.action, name = rec.name, rec = rec, list = list, spec = spec,
					index = done + 1, total = done + #names,
					label = Label(spec, rec, done + 1, done + #names),
				}
			end
			list.barDone = nil
		end
	end
	return nil
end

--- The armed macro runs (/gk arm), as one line, or nil. They lived on the recruiting bar until 3.1.0-build.6.
function RosterBar.RunLine()
	local parts = {}
	for _, act in ipairs({ "kick", "promote", "demote" }) do
		local run = GK.Macro.Run(act)
		if run then
			parts[#parts + 1] = format(L["TICKER_ROSTER"], L["ACTION_" .. act:upper()],
				run.loaded and #run.loaded or 0, #run.pending - (run.loaded and #run.loaded or 0))
		end
	end
	if #parts == 0 then return nil end
	return table.concat(parts, "  ")
end

-- ---------------------------------------------------------------------------
-- Drawing
-- ---------------------------------------------------------------------------

local function SetAction(text, macro, on)
	if not action then return end
	action:SetText(text)
	if not GK.API.InCombatLockdown() then
		action:SetAttribute("macrotext", macro or "")
		action:SetEnabled(on == true)
	end
end

-- Reading the roster is not free in a big guild, and "changed" fires on every recruiting whisper: a redraw reuses
-- the last answer, like the ready counts (Roster.READY_TTL, 60 seconds), unless something it depends on changed (a
-- roster read, a press, a settle, the rules or the kick lists: RosterBar.Invalidate, called with the counts').
local CACHE_SECONDS = 60
RosterBar.ROSTER_GAP = 10   -- seconds: a roster update works the next click out again at most this often (0.15.2)
local cachedAt = nil
local stale = false   -- the roster changed since the next click was worked out
local cacheUntil = nil   -- the soonest end of a timed exception, when sooner than the cache's own minute

--- Forgets the cached next click, so the next redraw works it out again.
function RosterBar.Invalidate()
	cachedAt = nil
	stale = false
end

--- The roster changed (a name, a rank or a level): the cached next click is out of date, but is worked out again at
--- the next roster update at least ROSTER_GAP seconds after the last working-out, not at every one (round 2).
function RosterBar.MarkStale()
	stale = true
end

--- Works out the next click and draws the bar. Not in combat: then the bar keeps what it shows, and the redraw is
--- held for the end of combat.
function RosterBar.Refresh()
	if not bar or not (bar:IsShown() or autoHidden) then return end
	if GK.API.InCombatLockdown() or inCombat then
		heldInCombat = true
		return
	end
	heldInCombat = false
	local started = GK.ClockMs()
	stats.refreshes = stats.refreshes + 1
	local gapWait
	local clock = GK.Now()
	if not cachedAt or clock - cachedAt >= CACHE_SECONDS or clock < cachedAt or (cacheUntil and clock >= cacheUntil)
		or (current and current.list and current.list.Locked()) then
		current = RosterBar.Next()
		cachedAt = clock
		stale = false
		-- a timed exception ending sooner than the cache would ends it too: that person may be next for removal
		cacheUntil = nil
		for _, rec in ipairs(GK.Exceptions.Active(clock)) do
			if (rec.expiresAt or 0) > 0 then cacheUntil = rec.expiresAt break end
		end
	end
	if current and current.locked then
		SetAction(format(L["MEMBERS_WAITING_BUTTON"], current.name), "", false)
	elseif current then
		gapWait = current.list.GapLeft(GK.API.GetTime())
		if gapWait > 0 then
			SetAction(format(L["MEMBERS_NEXT_IN"], gapWait), "", false)
			GK.After(1, RosterBar.Refresh)
		else
			SetAction(current.label, current.list.MacroFor(current.name), true)
		end
	else
		SetAction(GK.API.IsInGuild() and L["ROSTERBAR_CLEAR"] or L["ROSTERBAR_NO_GUILD"], "", false)
	end

	-- the border says at a glance whether anything is ready
	if not RosterBar.skinnedBackdrop then
		if current and not current.locked then
			bar:SetBackdropColor(0.20, 0.15, 0.03, 0.94)
			bar:SetBackdropBorderColor(1.0, 0.82, 0.0, 1.0)
		else
			bar:SetBackdropColor(0.08, 0.08, 0.11, 0.90)
			bar:SetBackdropBorderColor(0.55, 0.55, 0.60, 0.95)
		end
	end

	local extra = 0
	local line = RosterBar.RunLine()
	if line then
		status:SetText(line)
		status:Show()
		extra = 14
	else
		status:Hide()
	end

	local fs = action.GetFontString and action:GetFontString()
	if fs then
		if fs.SetWordWrap then fs:SetWordWrap(false) end
		if fs.SetWidth then fs:SetWidth(0) end
	end
	local need = MeasureText(fs) + 28 + CHROME_X
	local lineNeed = status:IsShown() and (MeasureText(status) + 24) or 0
	local width = math.min(WIDTH_MAX, math.ceil(math.max(WIDTH_MIN, need, lineNeed)))
	bar:SetWidth(width)
	if fs and fs.SetWidth and need > WIDTH_MAX then fs:SetWidth(width - CHROME_X - 16) end
	bar:SetHeight(HEIGHT + extra)
	-- Automatic: up while there is someone on the button (ready, waiting for the roster, or in the press gap)
	if (GK.Config.Get("ui.rosterButton") or "auto") == "auto" and not current then
		autoHidden = true
		bar:Hide()
	else
		autoHidden = false
		bar:Show()
	end
	if GK.Diagnostics and GK.Diagnostics.Note then GK.Diagnostics.Note("rosterbar.refresh", GK.ClockMs() - started) end
end

-- ---------------------------------------------------------------------------
-- The press
-- ---------------------------------------------------------------------------

local function RequestRoster() GK.API.GuildRoster() end

--- After the secure click ran its macro: the person is pressed on the page's list, the button locks, and the roster
--- is asked for, so the change can be seen. Exposed for the suite (the secure macro itself is the client's).
function RosterBar.AfterPress()
	-- the click ran its macro only if the button had its action type then: in combat the attribute driver clears it,
	-- so a press then did nothing. A click that got in as combat started (before the driver ran) did run its command,
	-- so the person is marked pressed all the same (only the attribute writes wait, and SetAction guards those)
	local did = current
	if not did or did.locked or not did.rec then return false end
	if action and action:GetAttribute("type") ~= "macro" then return false end
	local started = GK.ClockMs()
	stats.presses = stats.presses + 1
	local list = did.list
	local sent = list.MacroFor(did.name)
	list.MarkPressed(did.rec, GK.API.GetTime())
	list.barDone = (list.barDone or 0) + 1
	cachedAt = nil
	RosterBar.Refresh()
	GK.Print(L["DEMOTE_SENT"], sent)
	local at = list.pending and list.pending.at
	GK.After(1, RequestRoster)
	GK.After(CONFIRM_SECONDS, function()
		if list.pending and list.pending.name == did.name and list.pending.at == at then
			list.MarkUnconfirmed(did.name)
			GK.Print(L["MEMBERS_UNCONFIRMED"], did.name)
			cachedAt = nil
			RosterBar.Refresh()
		end
	end)
	if GK.Diagnostics and GK.Diagnostics.Note then GK.Diagnostics.Note("rosterbar.press", GK.ClockMs() - started) end
	return true
end

--- On every roster read: settles what is pending on each list, says what was done, and redraws.
function RosterBar.Settle()
	local waiting = false
	for _, spec in ipairs(ORDER) do
		if GK.IsActive(spec.capability) and spec.list().Locked() then waiting = true end
	end
	-- nothing pressed is waiting to be seen: the roster is read only when the next click is worked out, and that
	-- at most once each RosterBar.ROSTER_GAP seconds (0.15.2). Working it out costs about 8 ms at 900 members, and
	-- the client sends roster updates all evening (a member changing zone is one): every one of them worked it out.
	if not waiting then
		local clock = GK.Now()
		if not cachedAt or clock < cachedAt or (stale and clock - cachedAt >= RosterBar.ROSTER_GAP) then cachedAt = nil end
		RosterBar.Refresh()
		return
	end
	cachedAt = nil
	local roster, _, complete = GK.Demote.ReadRoster()
	local byName = {}
	for _, rec in ipairs(roster) do byName[rec.name] = rec end
	for _, spec in ipairs(ORDER) do
		if GK.IsActive(spec.capability) then
			local list = spec.list()
			local name = list.pending and list.pending.name
			local result, rec = list.Settle(byName, complete)
			if result == "done" then
				stats.settled = stats.settled + 1
				if rec then GK.Print(L["DEMOTE_DONE"], rec.name, rec.rank) else GK.Print(L["REMOVE_DONE"], name or "?") end
			end
		end
	end
	cachedAt = nil
	RosterBar.Refresh()
end

-- ---------------------------------------------------------------------------
-- Construction
-- ---------------------------------------------------------------------------

local function FormatTooltip(tip)
	tip:AddLine(L["ROSTERBAR_TITLE"], 1, 0.82, 0)
	local counts = GK.Roster and GK.Roster.ReadyCounts and GK.Roster.ReadyCounts()
		or { promote = 0, demote = 0, kick = 0, total = 0, inGuild = false }
	local parts = {}
	for _, spec in ipairs(ORDER) do
		local n = GK.IsActive(spec.capability) and (counts[spec.action] or 0) or 0
		if n > 0 then parts[#parts + 1] = format(L["MINIMAP_ROSTER_READY"], L["ACTION_" .. spec.action:upper()], n) end
	end
	if #parts > 0 then
		tip:AddLine(table.concat(parts, " · "), 1, 0.82, 0)
	elseif counts.inGuild then
		tip:AddLine(L["MINIMAP_ROSTER_CLEAR"], 0.7, 0.7, 0.7)
	end
	tip:AddLine(L["ROSTERBAR_TIP"], 0.6, 0.6, 0.6, true)
end

local function OpenContextMenu(owner)
	local menu = rawget(_G, "MenuUtil")
	if not (menu and menu.CreateContextMenu) then
		if GK.RosterWindow then GK.RosterWindow.Toggle() end
		return false
	end
	local ok = pcall(menu.CreateContextMenu, owner, function(_, root)
		if root.CreateTitle then root:CreateTitle(L["ROSTERBAR_TITLE"]) end
		root:CreateButton(L["MENU_ROSTER_WINDOW"], function() if GK.RosterWindow then GK.RosterWindow.Open() end end)
		if GK.IsActive("kick") then
			root:CreateButton(L["OPT_SECTION_EXCEPTIONS"], function()
				if GK.RosterWindow then GK.RosterWindow.Open("exceptions") end
			end)
		end
		root:CreateButton(L["ROSTERBAR_HIDE"], function()
			GK.Config.Set("ui.rosterButton", "off")
			RosterBar.Sync()
		end)
	end)
	return ok == true
end

local function Build()
	if bar then return bar end
	bar = GK.CreateFrame("Frame", "GuildKeeperRosterBar", UIParent, "BackdropTemplate")
	bar:SetSize(WIDTH_MIN, HEIGHT)
	bar:SetMovable(true)
	bar:EnableMouse(true)
	bar:RegisterForDrag("LeftButton")
	bar:SetScript("OnDragStart", function(self)
		if not GK.API.InCombatLockdown() then
			self:StartMoving()
			dragging = true
		end
	end)
	bar:SetScript("OnDragStop", function(self)
		dragging = false
		if not GK.API.InCombatLockdown() then
			self:StopMovingOrSizing()
			if GK.RosterWindow then GK.RosterWindow.SavePosition(self, "ui.rosterButtonPos") end
		end
	end)
	bar:SetClampedToScreen(true)
	bar:SetBackdrop(BACKDROP_SPEC)
	bar:SetBackdropColor(0.08, 0.08, 0.11, 0.90)
	bar:SetBackdropBorderColor(0.55, 0.55, 0.60, 0.95)
	local a = RosterBar.DEFAULT_ANCHOR
	if not (GK.RosterWindow and GK.RosterWindow.RestorePosition(bar, "ui.rosterButtonPos", a[1], a[2], a[3], a[4])) then
		if not (bar.GetPoint and bar:GetPoint(1)) then bar:SetPoint(a[1], UIParent, a[2], a[3], a[4]) end
	end

	openButton = GK.CreateFrame("Button", nil, bar, "UIPanelButtonTemplate")
	openButton:SetSize(26, 22)
	openButton:SetPoint("TOPRIGHT", bar, "TOPRIGHT", -5, -5)
	openButton:SetText(L["ROSTERBAR_OPEN"])
	openButton:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	openButton:SetScript("OnClick", function(self, mouseButton)
		if mouseButton == "RightButton" then OpenContextMenu(self)
		elseif GK.RosterWindow then GK.RosterWindow.Toggle() end
	end)
	openButton:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_TOP")
		FormatTooltip(GameTooltip)
		GameTooltip:Show()
	end)
	openButton:SetScript("OnLeave", function() GameTooltip:Hide() end)

	-- the one secure button: last child, as the pages' is
	action = GK.CreateFrame("Button", "GuildKeeperRosterBarAction", bar, "UIPanelButtonTemplate, SecureActionButtonTemplate")
	action:SetPoint("TOPLEFT", bar, "TOPLEFT", 5, -5)
	action:SetPoint("TOPRIGHT", openButton, "TOPLEFT", -3, 0)
	action:SetHeight(22)
	if action.RegisterForClicks then action:RegisterForClicks("AnyUp") end
	action:SetAttribute("useOnKeyDown", false)
	action:SetAttribute("type", "macro")
	action:SetAttribute("macrotext", "")
	action:SetScript("PostClick", function(_, _, down)
		if down then return end
		RosterBar.AfterPress()
	end)
	action:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_TOP")
		GameTooltip:AddLine(current and current.label or L["ROSTERBAR_CLEAR"], 1, 1, 1)
		GameTooltip:AddLine(L["ROSTERBAR_ACTION_TIP"], 0.7, 0.7, 0.7, true)
		GameTooltip:Show()
	end)
	action:SetScript("OnLeave", function() GameTooltip:Hide() end)
	-- no action type for the whole of combat: the button stays where and as it is, and a press does nothing
	GK.RegisterAttributeDriver(action, "type", "[combat] nil; macro")
	-- a press on a page's button (or this one) empties this button's command in the same click: the two secure
	-- buttons work the same lists and must never both hold the same command
	for _, spec in ipairs(ORDER) do
		spec.list().Listen(function()
			cachedAt = nil
			if not GK.API.InCombatLockdown() then
				action:SetAttribute("macrotext", "")
				action:Disable()
			end
			if bar and bar:IsShown() then RosterBar.Refresh() end
		end)
	end

	status = bar:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	status:SetPoint("BOTTOM", bar, "BOTTOM", 0, 5)
	status:Hide()
	if GK.RosterMelloSkin and GK.RosterMelloSkin.Sync then GK.RosterMelloSkin.Sync() end
	return bar
end

-- ---------------------------------------------------------------------------
-- Visibility
-- ---------------------------------------------------------------------------

--- Whether the bar is to be shown for this character: the roster on, and ui.rosterButton not "off".
function RosterBar.EffectiveShown()
	if not GK.IsActive("roster") then return false end
	return (GK.Config.Get("ui.rosterButton") or "auto") ~= "off"
end

--- Builds, shows or hides the bar to match its setting. Not in combat (the bar holds a secure button).
function RosterBar.Sync()
	if GK.API.InCombatLockdown() then return false end
	if not RosterBar.EffectiveShown() then
		autoHidden = false
		if bar then bar:Hide() end
		return false
	end
	Build()
	bar:Show()
	RosterBar.Refresh()
	return true
end

--- Whether the bar is on screen now (Automatic hides it while the roster is clear).
function RosterBar.IsShown() return bar ~= nil and bar:IsShown() == true end

-- On: up on screen, or on Automatic and hidden only until someone is ready (9 Dec 2026).
function RosterBar.On() return bar ~= nil and (bar:IsShown() == true or autoHidden) end

--- Shows or hides the bar, keeping the choice (ui.rosterButton).
function RosterBar.Toggle()
	if GK.API.InCombatLockdown() then
		GK.Print(L["DEMOTE_NOT_IN_COMBAT"])
		return false
	end
	GK.Config.Set("ui.rosterButton", RosterBar.IsShown() and "off" or "on")
	return RosterBar.Sync()
end

--- What /gk diag says about the bar, or nil when it was never built.
function RosterBar.Status()
	if not bar then return nil end
	return { shown = bar:IsShown() == true, label = current and current.label or nil,
		refreshes = stats.refreshes, presses = stats.presses, settled = stats.settled, held = heldInCombat }
end

-- reach-audit: queried by unit tests, audit scripts, and optional styling.
function RosterBar.Widgets()
	if not bar then return nil end
	return { bar = bar, action = action, open = openButton, status = status }
end

-- ---------------------------------------------------------------------------
-- Lifecycle
-- ---------------------------------------------------------------------------

function RosterBar:OnEnable()
	if enabled then
		RosterBar.Sync()
		return
	end
	enabled = true
	-- every writer of ui.rosterButton (the panel, /gk set, /gk reset), not the panel's dropdown alone (round 2)
	GK.Config.Watch("ui.rosterButton", OnSettingWritten)
	busHandler = function() if bar and (bar:IsShown() or autoHidden) then RosterBar.Refresh() end end
	rosterHandler = function() if bar and (bar:IsShown() or autoHidden) then RosterBar.Settle() end end
	-- entering combat changes nothing on the bar; leaving it does the one redraw (Sync, which also catches a setting
	-- written in combat)
	combatHandler = function()
		inCombat = true
		-- The bar holds a secure button, so it cannot be stopped in the lockdown that follows this event: a drag ends here.
		if dragging and bar and not GK.API.InCombatLockdown() then
			dragging = false
			bar:StopMovingOrSizing()
			if GK.RosterWindow then GK.RosterWindow.SavePosition(bar, "ui.rosterButtonPos") end
		end
	end
	regenHandler = function()
		inCombat = false
		cachedAt = nil
		RosterBar.Sync()
	end
	GK.Bus.Subscribe("changed", busHandler)
	GK.On("GUILD_ROSTER_UPDATE", rosterHandler)
	GK.On("PLAYER_REGEN_DISABLED", combatHandler)
	GK.On("PLAYER_REGEN_ENABLED", regenHandler)
	RosterBar.Sync()
end

function RosterBar:OnDisable()
	enabled = false
	if busHandler then GK.Bus.Unsubscribe("changed", busHandler) end
	if rosterHandler then GK.Off("GUILD_ROSTER_UPDATE", rosterHandler) end
	if combatHandler then GK.Off("PLAYER_REGEN_DISABLED", combatHandler) end
	if regenHandler then GK.Off("PLAYER_REGEN_ENABLED", regenHandler) end
	busHandler, rosterHandler, combatHandler, regenHandler = nil, nil, nil, nil
	if bar and not GK.API.InCombatLockdown() then bar:Hide() end
end
