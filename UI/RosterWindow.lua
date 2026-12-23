select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/RosterWindow.lua" -- stamp
-- RosterWindow.lua
-- Layer: UI. First-class floating Roster window hosting Remove, Promote, Demote, Standings, and Exceptions.
--
-- Fixed 720x620 BasicFrameTemplateWithInset frame (708x558 inner Inset body) at HIGH strata with
-- SetToplevel(true), lazy construction on first open, capability-gated top tabs with live ready
-- counts from GK.Roster.ReadyCounts(), NaN-safe saved position in ui.rosterPosition, and a separate
-- SecureHandlerStateTemplate combat driver so Escape-to-close is safe around SecureActionButtonTemplate
-- buttons during combat lockdown.

local _, GK = ...
local L = GK.L

local RosterWindow = GK.NewModule("RosterWindow", "roster")

local OUTER_W, OUTER_H = 720, 620
local BODY_W = OUTER_W - 12

local ANCHOR_POINTS = {
	TOPLEFT = true, TOP = true, TOPRIGHT = true,
	LEFT = true, CENTER = true, RIGHT = true,
	BOTTOMLEFT = true, BOTTOM = true, BOTTOMRIGHT = true,
}

local TABS = {
	{ key = "remove",    capability = "kick",    module = "RemoveFrame",    label = "OPT_SECTION_REMOVE",    countKey = "kick",    tint = "remove" },
	{ key = "promote",   capability = "promote", module = "PromoteFrame",   label = "OPT_SECTION_PROMOTE",   countKey = "promote", tint = "promote" },
	{ key = "demote",    capability = "demote",  module = "DemoteFrame",    label = "OPT_SECTION_DEMOTE",    countKey = "demote",  tint = "demote" },
	{ key = "standings", capability = "roster",  module = "StandingsFrame", label = "OPT_SECTION_STANDINGS", countKey = nil,       tint = "gold" },
	-- the timed kick exceptions (3.1.0-build.6, UI/ExceptionsFrame.lua)
	{ key = "exceptions", capability = "kick",   module = "ExceptionsFrame", label = "OPT_SECTION_EXCEPTIONS", countKey = nil,     tint = "gold" },
}

local TAB_ALIASES = {
	promote   = "promote",
	demote    = "demote",
	remove    = "remove",
	kick      = "remove",
	kickqueue = "remove",
	kq        = "remove",
	kicklog   = "remove",
	standings = "standings",
	exceptions = "exceptions",
	exempt    = "exceptions",
}

local REMOVE_SUBTABS = {
	remove    = "members",
	kick      = "members",
	kickqueue = "queue",
	kq        = "queue",
	kicklog   = "log",
}

local frame, body, titleText, tabBar, driver
local tabButtons, tabButtonList, tabActiveBars = {}, {}, {}
local mountedPanes = {}
local activeTab = nil
local wasOpen = false
local combatHidden = false
local escapeRegistered = false
local driverRegistered = false
local enabled = false
local busHandler, rosterHandler, regenHandler, combatStartHandler

-- ---------------------------------------------------------------------------
-- Position persistence (shared with UI/RosterBar.lua)
-- ---------------------------------------------------------------------------

local function IsFiniteNumber(v)
	return type(v) == "number" and v == v and math.abs(v) ~= math.huge and math.abs(v) <= 10000
end

-- Windows first built during a fight: { path, point, relPoint, x, y } by window, put in their saved place when it ends.
local waiting = {}
local waitsForPeace = false

local function PlaceWaiting()
	local list = waiting
	waiting = {}
	for target, a in pairs(list) do RosterWindow.RestorePosition(target, a[1], a[2], a[3], a[4], a[5]) end
end

--- In combat: a window with no place yet is drawn at its default (one without an anchor is not drawn at all), and goes
--- to its saved place once the fight is over.
local function PlaceLater(target, ...)
	local _, point, relPoint, x, y = ...
	local protected = target.IsProtected and target:IsProtected()
	if not protected and not target:GetPoint(1) then target:SetPoint(point, UIParent, relPoint, x, y) end
	waiting[target] = { ... }
	if waitsForPeace then return end
	waitsForPeace = true
	GK.On("PLAYER_REGEN_ENABLED", PlaceWaiting)
end

--- Saves `target`'s anchor point as a validated scalar string in `settingPath`.
function RosterWindow.SavePosition(target, settingPath)
	if not (target and target.GetPoint and type(settingPath) == "string") then return false end
	local point, _, relPoint, x, y = target:GetPoint(1)
	if not (ANCHOR_POINTS[point] and ANCHOR_POINTS[relPoint]) then return false end
	if not (IsFiniteNumber(x) and IsFiniteNumber(y)) then return false end
	waiting[target] = nil   -- moved by hand since: that place stands
	local encoded = format("%s,%s,%d,%d", point, relPoint, math.floor(x + 0.5), math.floor(y + 0.5))
	return GK.Config.Set(settingPath, encoded) == true
end

--- Restores `target`'s anchor point from `settingPath`, falling back to default on empty/invalid.
function RosterWindow.RestorePosition(target, settingPath, defaultPoint, defaultRelPoint, defaultX, defaultY)
	if not target then return false end
	if GK.API.InCombatLockdown() then
		PlaceLater(target, settingPath, defaultPoint, defaultRelPoint, defaultX, defaultY)
		return false
	end
	if target.SetClampedToScreen then target:SetClampedToScreen(true) end
	local raw = GK.Config.Get(settingPath)
	local p, rp, sx, sy
	if type(raw) == "string" and raw ~= "" then
		p, rp, sx, sy = raw:match("^(%u+),(%u+),(-?%d+),(-?%d+)$")
	end
	local x, y = tonumber(sx), tonumber(sy)
	target:ClearAllPoints()
	if ANCHOR_POINTS[p] and ANCHOR_POINTS[rp] and IsFiniteNumber(x) and IsFiniteNumber(y) then
		target:SetPoint(p, UIParent, rp, x, y)
		return true
	end
	target:SetPoint(defaultPoint, UIParent, defaultRelPoint, defaultX, defaultY)
	return false
end

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------

local MeasureText = GK.Widgets.TextWidth

local function SpecFor(tabKey)
	for i = 1, #TABS do
		if TABS[i].key == tabKey then return TABS[i] end
	end
	return nil
end

local function NormalizeTab(tab)
	if tab == nil then return nil end
	if type(tab) ~= "string" then return false end
	local trimmed = tab:gsub("^%s+", ""):gsub("%s+$", ""):lower()
	if trimmed == "" then return nil end
	return TAB_ALIASES[trimmed] or false
end

local function RemoveSubTabFor(tab)
	if type(tab) ~= "string" then return nil end
	local trimmed = tab:gsub("^%s+", ""):gsub("%s+$", ""):lower()
	return REMOVE_SUBTABS[trimmed]
end

local function AnySecureActive()
	return GK.IsActive("promote") or GK.IsActive("demote") or GK.IsActive("kick")
end

local function CloseAllFilterPopups()
	for _, modName in ipairs({ "PromoteFrame", "DemoteFrame", "RemoveFrame" }) do
		local mod = GK[modName]
		if mod and mod.CloseFilters then mod.CloseFilters() end
	end
end

local function PickDefaultTab()
	local counts = GK.Roster and GK.Roster.ReadyCounts and GK.Roster.ReadyCounts()
		or { promote = 0, demote = 0, kick = 0 }
	if GK.IsActive("kick") and (counts.kick or 0) > 0 then return "remove" end
	if GK.IsActive("promote") and (counts.promote or 0) > 0 then return "promote" end
	if GK.IsActive("demote") and (counts.demote or 0) > 0 then return "demote" end
	if GK.IsActive("roster") then return "standings" end
	for i = 1, #TABS do
		if GK.IsActive(TABS[i].capability) then return TABS[i].key end
	end
	return nil
end

local function RefreshActivePane()
	local spec = activeTab and SpecFor(activeTab)
	local mod = spec and GK[spec.module]
	if not mod then return end
	if mod.Refresh then
		mod.Refresh()
	elseif mod.Reload then
		mod.Reload()
	elseif mod.Update then
		mod.Update()
	end
end

-- ---------------------------------------------------------------------------
-- Construction & tabs
-- ---------------------------------------------------------------------------

local function EnsureTabs()
	if not tabBar then return false end
	local created = false
	local tabH = GK.Style.LinesHeight(1, "LABEL", 24)
	for i = 1, #TABS do
		local spec = TABS[i]
		if GK.IsActive(spec.capability) and not tabButtons[spec.key] then
			---@type table
			local b = GK.CreateFrame("Button", nil, tabBar, "UIPanelButtonTemplate")
			b:SetSize(72, tabH)
			b:SetText(L[spec.label])
			local fs = b.GetFontString and b:GetFontString()
			if fs then GK.Style.Apply(fs, "LABEL") end
			local bar = b:CreateTexture(nil, "OVERLAY")
			bar:SetPoint("BOTTOMLEFT", b, "BOTTOMLEFT", 4, 1)
			bar:SetPoint("BOTTOMRIGHT", b, "BOTTOMRIGHT", -4, 1)
			bar:SetHeight(2)
			local gold = GK.Style.TINTS.gold
			if bar.SetColorTexture then bar:SetColorTexture(gold[1], gold[2], gold[3], 0.95) end
			bar:Hide()
			b:SetScript("OnClick", function() RosterWindow.SelectTab(spec.key) end)
			tabButtons[spec.key] = b
			tabActiveBars[spec.key] = bar
			tabButtonList[#tabButtonList + 1] = b
			created = true
		end
	end
	if created and GK.RosterMelloSkin and GK.RosterMelloSkin.Sync then
		GK.RosterMelloSkin.Sync()
	end
	return created
end

local function FormatTabLabel(spec, counts)
	if not spec.countKey then return L[spec.label] end
	local n = counts and counts[spec.countKey] or 0
	if n > 0 then
		local tint = (activeTab == spec.key) and "gold" or spec.tint
		return format("%s %s(%d)|r", L[spec.label], GK.Style.Hex(tint), n)
	end
	return format("%s (0)", L[spec.label])
end

function RosterWindow.RefreshTabs()
	if not frame then return end
	EnsureTabs()
	local counts = GK.Roster and GK.Roster.ReadyCounts and GK.Roster.ReadyCounts()
		or { promote = 0, demote = 0, kick = 0, total = 0 }
	local tabH = GK.Style.LinesHeight(1, "LABEL", 24)
	tabBar:SetHeight(tabH)
	if body then
		body:SetHeight(OUTER_H - (26 + tabH + 6) - 6)
	end
	local prev = nil
	for i = 1, #TABS do
		local spec = TABS[i]
		local b = tabButtons[spec.key]
		if b then
			if GK.IsActive(spec.capability) then
				b:SetText(FormatTabLabel(spec, counts))
				local fs = b.GetFontString and b:GetFontString()
				if fs then
					if fs.SetWordWrap then fs:SetWordWrap(false) end
					if fs.SetWidth then fs:SetWidth(0) end
				end
				local bw = math.max(64, math.ceil(MeasureText(fs) + 22))
				b:SetSize(bw, tabH)
				b:ClearAllPoints()
				if prev then
					b:SetPoint("LEFT", prev, "RIGHT", 6, 0)
				else
					b:SetPoint("TOPLEFT", tabBar, "TOPLEFT", 0, 0)
				end
				b:Show()
				if tabActiveBars[spec.key] then
					tabActiveBars[spec.key]:SetShown(activeTab == spec.key)
				end
				prev = b
			else
				b:Hide()
				if tabActiveBars[spec.key] then tabActiveBars[spec.key]:Hide() end
			end
		end
	end
end

-- The window counts as protected only while it holds a secure button (the Promote, Demote and Remove pages). In combat
-- the client refuses every handle method but IsProtected on a frame that is not protected ("Invalid frame handle"), so
-- the snippet asks first; OnCombatStart hides the window in both cases, just before the lockdown.
local function SetupCombatDriver(targetFrame)
	if not driver then
		driver = GK.CreateFrame("Frame", "GuildKeeperRosterCombatDriver", UIParent, "SecureHandlerStateTemplate")
		driver:SetSize(1, 1)
		driver:Hide()
		if driver.SetFrameRef and driver.SetAttribute then
			driver:SetFrameRef("roster", targetFrame)
			driver:SetAttribute("_onstate-combat", [[
				if newstate == "hide" then
					local f = self:GetFrameRef("roster")
					if f and f:IsProtected() and f:IsShown() then f:Hide() end
				end
			]])
		end
	end
	driverRegistered = GK.RegisterStateDriver(driver, "combat", "[combat] hide; show")
	if driverRegistered or not AnySecureActive() then
		escapeRegistered = GK.CloseOnEscape("GuildKeeperRosterFrame")
	else
		escapeRegistered = false
	end
end

local function Build()
	if frame then return frame end
	if not GK.IsActive("roster") then return nil end

	---@type table
	local f = GK.CreateFrame("Frame", "GuildKeeperRosterFrame", UIParent, "BasicFrameTemplateWithInset")
	frame = f
	f:SetSize(OUTER_W, OUTER_H)
	f:SetFrameStrata("HIGH")
	if f.SetToplevel then f:SetToplevel(true) end
	f:SetClampedToScreen(true)
	f:SetMovable(true)
	f:EnableMouse(true)
	f:RegisterForDrag("LeftButton")
	f:SetScript("OnDragStart", function(self)
		if not GK.API.InCombatLockdown() then self:StartMoving() end
	end)
	f:SetScript("OnDragStop", function(self)
		if not GK.API.InCombatLockdown() then
			self:StopMovingOrSizing()
			RosterWindow.SavePosition(self, "ui.rosterPosition")
		end
	end)
	RosterWindow.RestorePosition(f, "ui.rosterPosition", "CENTER", "CENTER", 0, 20)

	titleText = f.TitleText or (f.TitleContainer and f.TitleContainer.TitleText)
	if not titleText then
		titleText = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
		titleText:SetPoint("TOP", f, "TOP", 0, -5)
	end
	GK.Style.Apply(titleText, "LABEL")
	titleText:SetText(L["ROSTER_WINDOW_TITLE"])

	if f.CloseButton then
		f.CloseButton:SetScript("OnClick", function() RosterWindow.Close() end)
	end

	local tabH = GK.Style.LinesHeight(1, "LABEL", 24)
	tabBar = GK.CreateFrame("Frame", nil, f)
	tabBar:SetPoint("TOPLEFT", f, "TOPLEFT", 8, -26)
	tabBar:SetPoint("TOPRIGHT", f, "TOPRIGHT", -8, -26)
	tabBar:SetHeight(tabH)

	body = f.Inset
	if not body then
		body = GK.CreateFrame("Frame", nil, f)
		f.Inset = body
	end
	body:ClearAllPoints()
	body:SetPoint("TOPLEFT", tabBar, "BOTTOMLEFT", -2, -6)
	body:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -6, 6)
	body:SetSize(BODY_W, OUTER_H - (26 + tabH + 6) - 6)

	f:SetScript("OnHide", function()
		CloseAllFilterPopups()
		if GK.API.InCombatLockdown() and wasOpen then
			combatHidden = true
		else
			wasOpen = false
			combatHidden = false
		end
	end)

	f:Hide()
	SetupCombatDriver(f)
	EnsureTabs()
	if GK.RosterMelloSkin and GK.RosterMelloSkin.Sync then
		GK.RosterMelloSkin.Sync()
	end
	return f
end

-- ---------------------------------------------------------------------------
-- Public API
-- ---------------------------------------------------------------------------

function RosterWindow.PaneHost()
	if not GK.IsActive("roster") then return nil end
	if not frame then Build() end
	return body
end

--- `keepSub`: the Remove page stays on the sub-tab it was on.
function RosterWindow.SelectTab(tab, keepSub)
	if not GK.IsActive("roster") then return false end
	if GK.API.InCombatLockdown() then
		GK.Print(L["DEMOTE_NOT_IN_COMBAT"])
		return false
	end
	local sub = not keepSub and RemoveSubTabFor(tab) or nil
	local norm = NormalizeTab(tab)
	if norm == false then
		GK.Warn(format(L["ROSTER_TAB_UNKNOWN"], tostring(tab)))
		return false
	end
	norm = norm or PickDefaultTab()
	if not norm then return false end
	local spec = SpecFor(norm)
	if not spec then return false end
	if not GK.IsActive(spec.capability) then
		GK.Warn(format(L["ROSTER_TAB_INACTIVE"], L[spec.label]))
		return false
	end
	if not Build() then return false end

	CloseAllFilterPopups()
	for key, pane in pairs(mountedPanes) do
		if key ~= norm and pane and pane.Hide then pane:Hide() end
	end

	local mod = GK[spec.module]
	if not (mod and mod.Page) then return false end
	local pane = mountedPanes[norm]
	if not pane then
		pane = mod.Page(body)
		mountedPanes[norm] = pane
	end
	activeTab = norm
	if pane then
		local alreadyShown = pane.IsShown and pane:IsShown() or false
		pane:ClearAllPoints()
		pane:SetPoint("TOPLEFT", body, "TOPLEFT", 0, 0)
		pane:SetPoint("BOTTOMRIGHT", body, "BOTTOMRIGHT", 0, 0)
		if norm == "remove" and sub and mod.SelectSubTab then
			mod.SelectSubTab(sub)
		end
		pane:Show()
		if alreadyShown and frame:IsShown() then
			RefreshActivePane()
		end
	end
	RosterWindow.RefreshTabs()
	return true
end

function RosterWindow.Open(tab, keepSub)
	if not GK.IsActive("roster") then return false end
	if GK.API.InCombatLockdown() then
		GK.Print(L["DEMOTE_NOT_IN_COMBAT"])
		return false
	end
	local norm = NormalizeTab(tab)
	if norm == false then
		GK.Warn(format(L["ROSTER_TAB_UNKNOWN"], tostring(tab)))
		return false
	end
	if norm then
		local spec = SpecFor(norm)
		if not spec or not GK.IsActive(spec.capability) then
			GK.Warn(format(L["ROSTER_TAB_INACTIVE"], spec and L[spec.label] or tostring(norm)))
			return false
		end
	else
		local cur = activeTab and SpecFor(activeTab)
		if frame and frame:IsShown() and cur and GK.IsActive(cur.capability) then
			norm = activeTab
		else
			norm = PickDefaultTab()
		end
	end
	if not norm then return false end
	if not Build() then return false end

	wasOpen = true
	combatHidden = false

	local wasFrameShown = frame:IsShown()
	if not wasFrameShown then
		-- Ensure mounted panes are hidden before showing the outer window so frame:Show()
		-- never fires stale child OnShow handlers and SelectTab's pane:Show() runs OnShow once.
		for _, pane in pairs(mountedPanes) do
			if pane and pane.Hide then pane:Hide() end
		end
	end
	frame:Show()
	if frame.Raise then frame:Raise() end
	local sub = RemoveSubTabFor(tab)
	return RosterWindow.SelectTab(sub and tab or norm, keepSub)
end

RosterWindow.Show = RosterWindow.Open

function RosterWindow.Close()
	if GK.API.InCombatLockdown() then
		GK.Print(L["DEMOTE_NOT_IN_COMBAT"])
		return false
	end
	wasOpen = false
	combatHidden = false
	CloseAllFilterPopups()
	if frame and frame:IsShown() then frame:Hide() end
	return true
end

RosterWindow.Hide = RosterWindow.Close

function RosterWindow.Toggle(tab)
	if not GK.IsActive("roster") then return false end
	if GK.API.InCombatLockdown() then
		GK.Print(L["DEMOTE_NOT_IN_COMBAT"])
		return false
	end
	local norm = NormalizeTab(tab)
	if norm == false then
		GK.Warn(format(L["ROSTER_TAB_UNKNOWN"], tostring(tab)))
		return false
	end
	local sub = RemoveSubTabFor(tab)
	local sameSub = not sub or not (GK.RemoveFrame and GK.RemoveFrame.SubTab) or GK.RemoveFrame.SubTab() == sub
	if frame and frame:IsShown() and (norm == nil or (norm == activeTab and sameSub)) then
		return RosterWindow.Close()
	end
	return RosterWindow.Open(sub and tab or norm)
end

function RosterWindow.ActiveTab()
	return activeTab
end

function RosterWindow.IsShown()
	return frame ~= nil and frame:IsShown() == true
end

-- reach-audit: inspected by RosterMelloSkin, audit.lua, and unit tests.
function RosterWindow.Widgets()
	if not frame then return nil end
	return {
		frame            = frame,
		body             = body,
		titleText        = titleText,
		tabBar           = tabBar,
		tabButtons       = tabButtons,
		tabButtonList    = tabButtonList,
		tabActiveBars    = tabActiveBars,
		driver           = driver,
		escapeRegistered = escapeRegistered,
		driverRegistered = driverRegistered,
	}
end

-- reach-audit: test reset helper for unit suites.
function RosterWindow.ResetForTest()
	wasOpen = false
	combatHidden = false
	activeTab = nil
	CloseAllFilterPopups()
	if frame and frame:IsShown() and not GK.API.InCombatLockdown() then frame:Hide() end
end

-- ---------------------------------------------------------------------------
-- Lifecycle
-- ---------------------------------------------------------------------------

local function OnChanged()
	if frame and frame:IsShown() then
		RosterWindow.RefreshTabs()
	end
end

-- PLAYER_REGEN_DISABLED comes just before the lockdown, while any window may still be hidden. OnHide takes a hide
-- outside the lockdown for the player's own close, so the window is marked for reopening after it.
local function OnCombatStart()
	if not (frame and frame:IsShown()) or GK.API.InCombatLockdown() then return end
	frame:Hide()
	wasOpen = true
	combatHidden = true
end

local function OnCombatEnd()
	if enabled and frame and driver and not driverRegistered then
		driverRegistered = GK.RegisterStateDriver(driver, "combat", "[combat] hide; show")
	end
	if combatHidden then
		local tab = activeTab
		combatHidden = false
		RosterWindow.Open(tab, true)
		return
	end
	if frame and frame:IsShown() then
		RosterWindow.RefreshTabs()
	end
end

function RosterWindow:OnEnable()
	if enabled then
		if frame and driver and not driverRegistered and not GK.API.InCombatLockdown() then
			driverRegistered = GK.RegisterStateDriver(driver, "combat", "[combat] hide; show")
		end
		return
	end
	enabled = true
	busHandler = OnChanged
	rosterHandler = OnChanged
	regenHandler = OnCombatEnd
	combatStartHandler = OnCombatStart
	GK.Bus.Subscribe("changed", busHandler)
	GK.On("GUILD_ROSTER_UPDATE", rosterHandler)
	GK.On("PLAYER_REGEN_ENABLED", regenHandler)
	GK.On("PLAYER_REGEN_DISABLED", combatStartHandler)
	if frame and driver and not driverRegistered and not GK.API.InCombatLockdown() then
		driverRegistered = GK.RegisterStateDriver(driver, "combat", "[combat] hide; show")
	end
end

function RosterWindow:OnDisable()
	enabled = false
	if busHandler then
		GK.Bus.Unsubscribe("changed", busHandler)
		busHandler = nil
	end
	if rosterHandler then
		GK.Off("GUILD_ROSTER_UPDATE", rosterHandler)
		rosterHandler = nil
	end
	if regenHandler then
		GK.Off("PLAYER_REGEN_ENABLED", regenHandler)
		regenHandler = nil
	end
	if combatStartHandler then
		GK.Off("PLAYER_REGEN_DISABLED", combatStartHandler)
		combatStartHandler = nil
	end
	if driver and not GK.API.InCombatLockdown() then
		GK.UnregisterStateDriver(driver, "combat")
		driverRegistered = false
	end
	CloseAllFilterPopups()
	wasOpen = false
	combatHidden = false
	if frame and frame:IsShown() and not GK.API.InCombatLockdown() then
		frame:Hide()
	end
end
