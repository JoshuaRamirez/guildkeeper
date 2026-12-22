select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/Ticker.lua" -- stamp
-- Ticker.lua
-- Layer: UI. The always-visible bar.
--
-- REQUIREMENTS §12.1: an always-visible bar has to earn a permanent slot on
-- screen, so its content CHANGES WITH CONTEXT rather than being one fixed
-- layout.
--
--   button plus what it will do next
--   inbound lead   modified chrome, unmissable at a glance
--
-- COMBAT CHANGES NOTHING ON IT (2026-12-06, with the Roster bar: "the roster bar doesn't need to change during
-- combat"). It used to collapse to a verb in combat and grow back after, so the bar jumped twice a pull. Now entering
-- and leaving combat leave its size, place, text and buttons as they were; a redraw asked for in combat (a whisper
-- arriving, the queue changing) is held, and one redraw happens when combat ends. Its buttons are not secure and
-- still work in combat, so a press of its own (the action button, < and >) still redraws at once, as does the bar being
-- shown: the label must keep saying what the next press does.
--
-- Every element is individually toggleable; what varies above is the default.
--
-- THE RECRUITING BAR ONLY (3.1.0-build.6). The roster's pill and its armed-run line moved to their own bar, UI/RosterBar.lua
-- (the guild lead, 2026-11-30: "i want 2 diff bars like this - one for recruiting, and one for the roster"). This bar
-- holds recruiting and nothing else, so a Recruiter-only install is exactly what it was, and it keeps where it was
-- dragged (ui.tickerPos).

local _, GK = ...
local L = GK.L

local Ticker = GK.NewModule("Ticker", "recruiting")

local bar, button, replyButton, queueButton, totals, backButton, forwardButton
local inCombat = false

local WIDTH_FULL, WIDTH_COMPACT, WIDTH_MAX, HEIGHT = 320, 148, 560, 32
local BUTTON_PAD_X = 28 -- 14px internal horizontal padding on each side
local BAR_CHROME_X = 39 -- 5 left + 3 gap + 26 queueButton + 5 right
local LINE_PAD_X   = 24 -- 12px horizontal margin on each side for the totals line
local CLAMP_TRIM_X = 16 -- inner guard when truncating an over-WIDTH_MAX button label
local STEP_W       = 20 -- the < and > buttons that move the sweep's place (2026-12-06)

local BACKDROP_SPEC = {
	bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
	edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
	tile = true,
	tileSize = 16,
	edgeSize = 14,
	insets = { left = 3, right = 3, top = 3, bottom = 3 },
}

-- ---------------------------------------------------------------------------
-- Appearance
-- ---------------------------------------------------------------------------

---@param fs WoWFontString|nil
---@return number
local function MeasureText(fs)
	if not fs then return 0 end
	local w = fs.GetUnboundedStringWidth and fs:GetUnboundedStringWidth() or 0
	if w > 0 then return w end
	return fs.GetStringWidth and fs:GetStringWidth() or 0
end

--- Draws the bar. In combat only his own doing (`pressed` true: a press on the bar, or the bar being shown) redraws;
--- anything else is held for the end of combat.
local function Refresh(pressed)
	if not bar or not bar:IsShown() then return end
	if inCombat and pressed ~= true then return end

	local action = GK.Controller.Describe()
	local pendingReplies = GK.QueueFrame and GK.QueueFrame.PendingReplyCount
		and GK.QueueFrame.PendingReplyCount() or 0
	local inbound = GK.Queue.InboundCount() > 0 or pendingReplies > 0

	-- The label names the target, because §7.2 requires the button to
	-- announce what it will do before it does it -- and this bar is now the
	-- only place that press happens, so it is the only place that promise can
	-- be kept. ui.tickerNext off collapses it to a verb, in and out of combat.
	local wantsNext = GK.Config.Get("ui.tickerNext")

	if wantsNext then
		button:SetText(action.label or "")
	else
		button:SetText(L["TICKER_COMPACT"])
	end

	button:SetEnabled(
		action.kind ~= GK.Controller.BLOCKED and action.ready ~= false)

	-- Native Blizzard tooltip border: crisp gold border on inbound lead,
	-- standard metallic slate border otherwise (unless MelloSkin owns the
	-- backdrop in modern/oldschool mode).
	if not Ticker.skinnedBackdrop then
		if inbound then
			bar:SetBackdropColor(0.20, 0.15, 0.03, 0.94)
			bar:SetBackdropBorderColor(1.0, 0.82, 0.0, 1.0)
		else
			bar:SetBackdropColor(0.08, 0.08, 0.11, 0.90)
			bar:SetBackdropBorderColor(0.55, 0.55, 0.60, 0.95)
		end
	end

	-- The line under the button: the session totals, and where the sweep is (2026-12-06, "Next: Warrior 30-34").
	local extra = 0
	local place = GK.Scheduler and GK.Scheduler.Place() or nil
	local parts = {}
	if GK.Config.Get("ui.tickerTotals") then
		local session = GK.Stats.Session()
		parts[#parts + 1] = format(L["TICKER_TOTALS"], GK.Controller.Totals().whispers, session.joins or 0)
	end
	-- Said only when the button does not already say it: a search on the button names the same group.
	-- With the button switched to its compact verb (ui.tickerNext off) the bar stays compact and says neither.
	local buttonSaysIt = action.kind == GK.Controller.SCAN
	if place and wantsNext and not buttonSaysIt then parts[#parts + 1] = format(L["SWEEP_NEXT"], GK.Groups.Label(place)) end
	if #parts > 0 then
		totals:SetText(table.concat(parts, " · "))
		totals:Show()
		extra = extra + 14
	else
		totals:Hide()
	end

	local replyExtraX = 0
	if replyButton then
		if pendingReplies > 0 then
			replyButton:SetText(format(L["TICKER_REPLY_COUNT"], pendingReplies))
			local rfs = replyButton.GetFontString and replyButton:GetFontString()
			local replyW = math.max(36, math.ceil(MeasureText(rfs) + 14))
			replyButton:SetWidth(replyW)
			replyButton:ClearAllPoints()
			replyButton:SetPoint("TOPRIGHT", queueButton, "TOPLEFT", -3, 0)
			replyButton:Show()
			replyExtraX = replyW + 3
		else
			replyButton:Hide()
		end
	end

	-- Back and forward one band, left of the reply and queue buttons; out of combat, with a sweep to move.
	local stepExtraX = 0
	if backButton and forwardButton then
		if place then
			forwardButton:ClearAllPoints()
			forwardButton:SetPoint("TOPRIGHT", bar, "TOPRIGHT", -(34 + replyExtraX), -5)
			backButton:ClearAllPoints()
			backButton:SetPoint("TOPRIGHT", forwardButton, "TOPLEFT", -2, 0)
			backButton:Show()
			forwardButton:Show()
			stepExtraX = 2 * STEP_W + 5
		else
			backButton:Hide()
			forwardButton:Hide()
		end
	end
	button:ClearAllPoints()
	button:SetPoint("TOPLEFT", bar, "TOPLEFT", 5, -5)
	button:SetPoint("TOPRIGHT", bar, "TOPRIGHT", -(34 + replyExtraX + stepExtraX), -5)

	local chromeX = BAR_CHROME_X + replyExtraX + stepExtraX
	local baseW = wantsNext and WIDTH_FULL or WIDTH_COMPACT
	local bfs = button.GetFontString and button:GetFontString()
	if bfs then
		if bfs.SetWordWrap then bfs:SetWordWrap(false) end
		if bfs.SetWidth then bfs:SetWidth(0) end
	end
	local btnNeed = MeasureText(bfs) + BUTTON_PAD_X + chromeX
	local totalsNeed = totals:IsShown() and (MeasureText(totals) + LINE_PAD_X) or 0
	local targetW = math.min(WIDTH_MAX, math.ceil(math.max(baseW, btnNeed, totalsNeed)))
	bar:SetWidth(targetW)
	if bfs and bfs.SetWidth then
		if btnNeed > WIDTH_MAX then
			bfs:SetWidth(targetW - chromeX - CLAMP_TRIM_X)
		else
			bfs:SetWidth(0)
		end
	end
	bar:SetHeight(HEIGHT + extra)
end

Ticker.Refresh = Refresh

-- ---------------------------------------------------------------------------
-- Construction
-- ---------------------------------------------------------------------------

-- Where the bar was dragged (3.1.0-build.6), "POINT,RELPOINT,X,Y" in ui.tickerPos. Undragged, it starts docked at the
-- left edge (9 Dec 2026: an officer's screen had it in the middle, where it sat before), the Roster bar below it.
local DEFAULT_POS = { "LEFT", "LEFT", 20, 120 }
Ticker.DEFAULT_POS = DEFAULT_POS
local ANCHORS = { TOPLEFT = true, TOP = true, TOPRIGHT = true, LEFT = true, CENTER = true, RIGHT = true,
	BOTTOMLEFT = true, BOTTOM = true, BOTTOMRIGHT = true }

local function Finite(v) return type(v) == "number" and v == v and math.abs(v) <= 10000 end

--- Puts the bar where ui.tickerPos says, or at its default.
function Ticker.RestorePosition()
	if not bar or GK.API.InCombatLockdown() then return false end
	local raw = GK.Config.Get("ui.tickerPos")
	local p, rp, x, y
	if type(raw) == "string" then p, rp, x, y = raw:match("^(%u+),(%u+),(-?%d+),(-?%d+)$") end
	x, y = tonumber(x), tonumber(y)
	bar:ClearAllPoints()
	if ANCHORS[p] and ANCHORS[rp] and Finite(x) and Finite(y) then
		bar:SetPoint(p, UIParent, rp, x, y)
		return true
	end
	bar:SetPoint(DEFAULT_POS[1], UIParent, DEFAULT_POS[2], DEFAULT_POS[3], DEFAULT_POS[4])
	return false
end

--- Keeps where the bar is now in ui.tickerPos.
function Ticker.SavePosition()
	if not bar then return false end
	local p, _, rp, x, y = bar:GetPoint(1)
	if not (ANCHORS[p] and ANCHORS[rp] and Finite(x) and Finite(y)) then return false end
	return GK.Config.Set("ui.tickerPos", format("%s,%s,%d,%d", p, rp, math.floor(x + 0.5), math.floor(y + 0.5))) == true
end

local function Build()
	bar = GK.CreateFrame("Frame", "GuildKeeperTicker", UIParent, "BackdropTemplate")
	bar:SetSize(WIDTH_FULL, HEIGHT)
	Ticker.RestorePosition()
	bar:SetMovable(true)
	bar:EnableMouse(true)
	bar:RegisterForDrag("LeftButton")
	bar:SetScript("OnDragStart", function(self)
		if not GK.API.InCombatLockdown() then self:StartMoving() end
	end)
	bar:SetScript("OnDragStop", function(self)
		-- in combat too: the bar is not protected, and unstopped it would follow the cursor
		self:StopMovingOrSizing()
		Ticker.SavePosition()
	end)
	bar:SetClampedToScreen(true)
	bar:SetBackdrop(BACKDROP_SPEC)
	bar:SetBackdropColor(0.08, 0.08, 0.11, 0.90)
	bar:SetBackdropBorderColor(0.55, 0.55, 0.60, 0.95)

	queueButton = GK.CreateFrame("Button", nil, bar, "UIPanelButtonTemplate")
	queueButton:SetSize(26, 22)
	queueButton:SetPoint("TOPRIGHT", bar, "TOPRIGHT", -5, -5)
	queueButton:SetText("Q")
	queueButton:SetScript("OnClick", function()
		if GK.QueueFrame then GK.QueueFrame.Toggle() end
	end)

	replyButton = GK.CreateFrame("Button", nil, bar, "UIPanelButtonTemplate")
	replyButton:SetSize(36, 22)
	replyButton:SetPoint("TOPRIGHT", queueButton, "TOPLEFT", -3, 0)
	replyButton:SetText(format(L["TICKER_REPLY_COUNT"], 1))
	replyButton:SetScript("OnClick", function()
		local ok, reason = GK.QueueFrame.OpenNextReply()
		if not ok and reason then GK.Warn(reason) end
	end)
	replyButton:Hide()

	-- Move the sweep's place one band back or forward (2026-12-06). No /who: the next press searches there.
	local function StepButton(text, dir, title)
		local b = GK.CreateFrame("Button", nil, bar, "UIPanelButtonTemplate")
		b:SetSize(STEP_W, 22)
		b:SetText(text)
		b:SetScript("OnClick", function()
			GK.Scheduler.Step(dir)
			Refresh(true)
		end)
		b:SetScript("OnEnter", function(self)
			GameTooltip:SetOwner(self, "ANCHOR_TOP")
			GameTooltip:SetText(title)
			GameTooltip:AddLine(L["TICKER_STEP_TIP"], 1, 1, 1, true)
			GameTooltip:Show()
		end)
		b:SetScript("OnLeave", function() GameTooltip:Hide() end)
		b:Hide()
		return b
	end
	backButton = StepButton("<", -1, L["TICKER_BACK"])
	forwardButton = StepButton(">", 1, L["TICKER_FORWARD"])

	button = GK.CreateFrame("Button", nil, bar, "UIPanelButtonTemplate")
	button:SetPoint("TOPLEFT", bar, "TOPLEFT", 5, -5)
	button:SetPoint("TOPRIGHT", bar, "TOPRIGHT", -34, -5)
	button:SetHeight(22)
	button:SetScript("OnClick", function()
		local ok, reason = GK.Controller.Press()
		if not ok and reason then GK.Warn(reason) end
		Refresh(true)
	end)

	totals = bar:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	totals:SetPoint("BOTTOM", bar, "BOTTOM", 0, 5)
	totals:Hide()
end

-- ---------------------------------------------------------------------------
-- Visibility
-- ---------------------------------------------------------------------------

-- Built and listening the first time it is wanted (round 2, 2026-12-05): at login when ui.ticker is on, otherwise
-- when the switch is ticked or the minimap opens it. It was built at login or never, so with the switch off at login
-- the minimap's left click and its entry did nothing, and the switch itself did nothing until a /reload.
local wired = false
local function Wire()
	if wired then return end
	wired = true
	Build()
	inCombat = GK.API.InCombatLockdown() and true or false
	-- entering combat changes nothing on the bar; leaving it does the one redraw
	GK.On("PLAYER_REGEN_DISABLED", function() inCombat = true end)
	GK.On("PLAYER_REGEN_ENABLED", function()
		inCombat = false
		Refresh()
	end)
	GK.Bus.Subscribe("changed", function() Refresh() end)
	-- MelloUI's dressing, where it is on, for a bar built after login
	if GK.MelloSkin and GK.MelloSkin.Sync then pcall(GK.MelloSkin.Sync) end
end

function Ticker.Toggle()
	if not bar then
		Wire()
		bar:Show()
		Refresh(true)
		return
	end
	if bar:IsShown() then bar:Hide() else bar:Show() Refresh(true) end
end

--- Shows or hides the bar to match ui.ticker, building it the first time it is switched on.
function Ticker.Apply()
	if not GK.Config.Get("ui.ticker") then
		if bar then bar:Hide() end
		return false
	end
	Wire()
	bar:Show()
	Refresh(true)
	return true
end

--- Exposes constructed bar widgets for optional MelloSkin dressing, or nil.
function Ticker.Widgets()
	if not bar then return nil end
	return {
		bar          = bar,
		button       = button,
		replyButton  = replyButton,
		queueButton  = queueButton,
		totals       = totals,
		back         = backButton,
		forward      = forwardButton,
	}
end

-- ---------------------------------------------------------------------------
-- Lifecycle
-- ---------------------------------------------------------------------------

function Ticker:OnEnable()
	GK.Config.Watch("ui.ticker", Ticker.Apply)
	if not GK.Config.Get("ui.ticker") then return end

	Wire()

	Refresh(true)
end
