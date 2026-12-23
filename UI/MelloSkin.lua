select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/MelloSkin.lua" -- stamp
-- MelloSkin.lua
-- Layer: UI. Optional Gilded Slate bridge for MelloUI (## OptionalDeps: MelloUI).
--
-- Zero-cost no-op when MelloUI is not loaded. When MelloUI is present, dresses
-- GuildKeeper's two floating surfaces (GuildKeeperTicker and GuildKeeperQueueFrame)
-- in Gilded Slate (`modern` / `oldschool`), registers Edit Layout movers, reacts
-- live to inbound recruitment leads and palette switches, and restores native
-- Blizzard chrome cleanly whenever MelloUI switches to its `"default"` skin.
--
-- SettingsPanel canvas pages stay in native Blizzard chrome because MelloUI keeps
-- SettingsPanel native and already handles fonts, tooltips, and minimap capture.

local _, GK = ...

local MelloSkin = GK.NewModule("MelloSkin", "recruiting")

local active = false
local tickerSkin = nil
local queueSkin = nil

-- Exact MelloUI.Palettes.gildedSlate.roles fallback tuples (#1D2026, #14161A,
-- #383D47, #A8873A, #E0B53A) when a minimal environment omits Look.Palette.
local fallbackPalette = {
	mainWindow   = { 0.114, 0.125, 0.149 },
	innerPanel   = { 0.078, 0.086, 0.102 },
	border       = { 0.220, 0.239, 0.278 },
	trim         = { 0.659, 0.529, 0.227 },
	selectedTrim = { 0.878, 0.710, 0.227 },
}

local SHADE_SPEC = {
	colour   = "innerPanel",
	alpha    = 0.6,
	feather  = 18,
	featherY = 18,
	layer    = "BACKGROUND",
	sublevel = -8,
}

local FRAME_CHROME_KEYS = {
	"NineSlice", "Bg", "TitleBg", "TopTileStreaks", "InsetBg",
}

local WELL_CHROME_KEYS = {
	"NineSlice", "Bg",
	"InsetBorderTop", "InsetBorderBottom", "InsetBorderLeft", "InsetBorderRight",
	"InsetBorderTopLeft", "InsetBorderTopRight", "InsetBorderBottomLeft", "InsetBorderBottomRight",
}

-- ---------------------------------------------------------------------------
-- Safe MelloUI boundary
-- ---------------------------------------------------------------------------

local function GetMello()
	local mello = _G.MelloUI
	if type(mello) ~= "table" then return nil end
	return mello
end

local function SafeCall(fn, ...)
	if type(fn) ~= "function" then return false, nil end
	return pcall(fn, ...)
end

local function IsDefaultSkin(mello)
	local skin = type(mello.Skin) == "table" and mello.Skin or nil
	if not skin then return false end
	local ok, val = SafeCall(skin.IsDefault)
	return ok and val == true or false
end

local function ResolveColor(mello, role)
	local pal = nil
	local look = type(mello.Look) == "table" and mello.Look or nil
	if look then
		local ok, res = SafeCall(look.Palette)
		if ok and type(res) == "table" then pal = res end
	end
	if not pal and type(mello.Palette) == "table" then
		pal = mello.Palette
	end
	local c = pal and pal[role]
	if type(c) == "table" and type(c[1]) == "number"
		and type(c[2]) == "number" and type(c[3]) == "number" then
		return c[1], c[2], c[3]
	end
	local fb = fallbackPalette[role] or fallbackPalette.border
	return fb[1], fb[2], fb[3]
end

local function PaintFill(mello, tex, role, alpha)
	local a = alpha or 1
	local r, g, b = ResolveColor(mello, role)
	tex:SetColorTexture(r, g, b, a)
	local widgets = type(mello.Widgets) == "table" and mello.Widgets or nil
	if widgets then
		SafeCall(widgets.Paint, tex, role, "fill", a)
	end
end

local function BuildEdges(parent, sublevel)
	local sub = sublevel or 2
	local out = {
		parent:CreateTexture(nil, "BORDER", nil, sub),
		parent:CreateTexture(nil, "BORDER", nil, sub),
		parent:CreateTexture(nil, "BORDER", nil, sub),
		parent:CreateTexture(nil, "BORDER", nil, sub),
	}
	out[1]:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, 0)
	out[1]:SetPoint("BOTTOMRIGHT", parent, "TOPRIGHT", 0, -1)
	out[2]:SetPoint("TOPLEFT", parent, "BOTTOMLEFT", 0, 1)
	out[2]:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", 0, 0)
	out[3]:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, 0)
	out[3]:SetPoint("BOTTOMRIGHT", parent, "BOTTOMLEFT", 1, 0)
	out[4]:SetPoint("TOPLEFT", parent, "TOPRIGHT", -1, 0)
	out[4]:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", 0, 0)
	return out
end

local function PaintEdges(mello, edges, role, alpha)
	for i = 1, 4 do
		PaintFill(mello, edges[i], role, alpha)
	end
end

local function SetEdgesShown(edges, shown)
	for i = 1, 4 do
		edges[i]:SetShown(shown)
	end
end

local function CollectNativeRegions(target, keys, into)
	if type(target) ~= "table" then return end
	for i = 1, #keys do
		local reg = rawget(target, keys[i])
		if type(reg) == "table" and reg.Show and reg.Hide then
			into[#into + 1] = reg
		end
	end
end

local function BuildWell(parent)
	local fill = parent:CreateTexture(nil, "BACKGROUND", nil, -7)
	fill:SetPoint("TOPLEFT", parent, "TOPLEFT", 1, -1)
	fill:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", -1, 1)
	return {
		fill = fill,
		edges = BuildEdges(parent, 2),
	}
end

local function ApplyWell(mello, well, shown)
	if not well then return end
	if shown then
		PaintFill(mello, well.fill, "innerPanel", 1)
		PaintEdges(mello, well.edges, "border", 1)
	end
	well.fill:SetShown(shown)
	SetEdgesShown(well.edges, shown)
end

local function AttachRimAndShade(mello, frame, kind)
	local rims = type(mello.Rims) == "table" and mello.Rims or nil
	if rims then
		SafeCall(rims.Add, rims, frame, { area = "windows", kind = kind, ownDefault = true })
		SafeCall(rims.OwnEdge, rims, frame)
	end
	local shade = type(mello.Shade) == "table" and mello.Shade or nil
	if shade then
		local ok, band = SafeCall(shade.Band, shade, frame, SHADE_SPEC)
		if ok and type(band) == "table" then
			SafeCall(band.Anchor, band, frame)
			return band
		elseif type(shade.Add) == "function" then
			SafeCall(shade.Add, shade, frame, "windows")
		end
	end
	return nil
end

local function AttachMover(mello, frame, opts)
	local origStart = frame:GetScript("OnDragStart")
	local origStop = frame:GetScript("OnDragStop")
	frame:SetScript("OnDragStart", nil)
	frame:SetScript("OnDragStop", nil)
	local ok, entry = SafeCall(mello.RegisterMover, mello, frame, frame, opts)
	local melloStart = frame:GetScript("OnDragStart")
	if not ok or not entry or not melloStart then
		frame:SetScript("OnDragStart", origStart)
		frame:SetScript("OnDragStop", origStop)
		return
	end
	local melloStop = frame:GetScript("OnDragStop")
	frame:SetScript("OnDragStart", function(self, ...)
		if not GK.API.InCombatLockdown() then melloStart(self, ...) end
	end)
	frame:SetScript("OnDragStop", function(self, ...)
		if not GK.API.InCombatLockdown() then
			if melloStop then melloStop(self, ...) end
		elseif not self:IsProtected() then
			self:StopMovingOrSizing() -- unstopped it would follow the cursor; a protected frame was stopped as combat began
		end
	end)
end

-- ---------------------------------------------------------------------------
-- Surface dressing: GuildKeeperTicker & GuildKeeperQueueFrame
-- ---------------------------------------------------------------------------

local function EnsureTicker(mello)
	local tw = GK.Ticker and GK.Ticker.Widgets and GK.Ticker.Widgets()
	if not tw or not tw.bar then return nil end
	local widgets = type(mello.Widgets) == "table" and mello.Widgets or nil
	if tickerSkin and tickerSkin.bar == tw.bar then return tickerSkin end

	if widgets then
		SafeCall(widgets.FlatButton, tw.button, true)
		SafeCall(widgets.FlatButton, tw.replyButton, true)
		SafeCall(widgets.FlatButton, tw.queueButton, false)
	end

	local fill = tw.bar:CreateTexture(nil, "BACKGROUND", nil, -7)
	fill:SetPoint("TOPLEFT", tw.bar, "TOPLEFT", 1, -1)
	fill:SetPoint("BOTTOMRIGHT", tw.bar, "BOTTOMRIGHT", -1, 1)
	local edges = BuildEdges(tw.bar, 2)
	local shade = AttachRimAndShade(mello, tw.bar, "tooltip")

	AttachMover(mello, tw.bar, {
		key       = "GuildKeeperTicker",
		label     = (GK.brand or "GuildKeeper") .. " Ticker",   -- shown in MelloUI's layout list: GuildKeeper, or BoL Recruiter alone
		plainDrag = "always",
		category  = "bars",
	})

	tickerSkin = {
		bar          = tw.bar,
		fill         = fill,
		edges        = edges,
		shade        = shade,
	}
	return tickerSkin
end

local function ApplyTicker(mello, isDefault)
	local ts = EnsureTicker(mello)
	if not ts then return end

	local pendingReplies = GK.QueueFrame and GK.QueueFrame.PendingReplyCount
		and GK.QueueFrame.PendingReplyCount() or 0
	local inbound = (GK.Queue and GK.Queue.InboundCount and GK.Queue.InboundCount() > 0)
		or pendingReplies > 0
	if not isDefault then
		GK.Ticker.skinnedBackdrop = true
		ts.bar:SetBackdropColor(0, 0, 0, 0)
		ts.bar:SetBackdropBorderColor(0, 0, 0, 0)
		PaintFill(mello, ts.fill, "mainWindow", 0.96)
		PaintEdges(mello, ts.edges, inbound and "selectedTrim" or "border", 1)
		ts.fill:Show()
		SetEdgesShown(ts.edges, true)
		if ts.shade then SafeCall(ts.shade.SetShown, ts.shade, true) end
	else
		GK.Ticker.skinnedBackdrop = false
		ts.fill:Hide()
		SetEdgesShown(ts.edges, false)
		if ts.shade then SafeCall(ts.shade.SetShown, ts.shade, false) end
		GK.Widgets.PaintBar(ts.bar, inbound)
	end
	if GK.Ticker and GK.Ticker.Refresh then GK.Ticker.Refresh() end
end

local function EnsureQueueFrame(mello)
	local qw = GK.QueueFrame and GK.QueueFrame.Widgets and GK.QueueFrame.Widgets()
	if not qw or not qw.frame then return nil end
	if queueSkin and queueSkin.frame == qw.frame then return queueSkin end

	local widgets = type(mello.Widgets) == "table" and mello.Widgets or nil
	if widgets then
		for _, tabBtn in ipairs(qw.tabButtons or {}) do
			SafeCall(widgets.FlatButton, tabBtn, false)
		end
		-- The queue's rows are built as the list needs them (2.8.4: a
		-- scrolling list that recycles rows): the ones there now, and each
		-- one built later through the queue's row hook.
		local function SkinRow(row)
			SafeCall(widgets.FlatButton, row.inviteButton, true)
			SafeCall(widgets.FlatButton, row.noButton, false)
			SafeCall(widgets.FlatButton, row.replyButton, false)
			SafeCall(widgets.FlatButton, row.infoButton, false)
			SafeCall(widgets.FlatButton, row.skipButton, false)
		end
		for _, row in ipairs(qw.rows or {}) do SkinRow(row) end
		GK.QueueFrame.rowSkin = SkinRow
		SafeCall(widgets.FlatButton, qw.replySend, true)
		SafeCall(widgets.FlatButton, qw.replyInfo, false)
		SafeCall(widgets.FlatButton, qw.replyCancel, false)
	end

	local fill = qw.frame:CreateTexture(nil, "BACKGROUND", nil, -8)
	fill:SetPoint("TOPLEFT", qw.frame, "TOPLEFT", 1, -1)
	fill:SetPoint("BOTTOMRIGHT", qw.frame, "BOTTOMRIGHT", -1, 1)
	local edges = BuildEdges(qw.frame, 2)

	local divider = qw.frame:CreateTexture(nil, "ARTWORK", nil, 1)
	divider:SetHeight(1)
	divider:SetPoint("TOPLEFT", qw.frame, "TOPLEFT", 1, -24)
	divider:SetPoint("TOPRIGHT", qw.frame, "TOPRIGHT", -1, -24)

	local bodyWell = qw.body and BuildWell(qw.body) or nil
	local replyWell = qw.replyWell and BuildWell(qw.replyWell) or nil
	local shade = AttachRimAndShade(mello, qw.frame, "window")

	local nativeRegions = {}
	CollectNativeRegions(qw.frame, FRAME_CHROME_KEYS, nativeRegions)
	CollectNativeRegions(qw.body, WELL_CHROME_KEYS, nativeRegions)
	CollectNativeRegions(qw.replyWell, WELL_CHROME_KEYS, nativeRegions)

	AttachMover(mello, qw.frame, {
		key       = "GuildKeeperQueue",
		label     = (GK.brand or "GuildKeeper") .. " Queue",
		plainDrag = "always",
		category  = "windows",
	})

	queueSkin = {
		frame         = qw.frame,
		titleText     = qw.titleText,
		fill          = fill,
		edges         = edges,
		divider       = divider,
		bodyWell      = bodyWell,
		replyWell     = replyWell,
		shade         = shade,
		nativeRegions = nativeRegions,
	}
	return queueSkin
end

local function ApplyQueueFrame(mello, isDefault)
	local qs = EnsureQueueFrame(mello)
	if not qs then return end

	for i = 1, #qs.nativeRegions do
		qs.nativeRegions[i]:SetShown(isDefault)
	end

	local modern = not isDefault
	if modern then
		PaintFill(mello, qs.fill, "mainWindow", 0.97)
		PaintEdges(mello, qs.edges, "border", 1)
		PaintFill(mello, qs.divider, "trim", 0.55)
		local widgets = type(mello.Widgets) == "table" and mello.Widgets or nil
		if widgets then SafeCall(widgets.Hairline, qs.divider) end
		if qs.titleText and qs.titleText.SetTextColor then
			local r, g, b = ResolveColor(mello, "selectedTrim")
			qs.titleText:SetTextColor(r, g, b, 1)
		end
	elseif qs.titleText and qs.titleText.SetTextColor then
		qs.titleText:SetTextColor(1.0, 0.82, 0.0, 1)
	end

	qs.fill:SetShown(modern)
	SetEdgesShown(qs.edges, modern)
	qs.divider:SetShown(modern)
	ApplyWell(mello, qs.bodyWell, modern)
	ApplyWell(mello, qs.replyWell, modern)
	if qs.shade then SafeCall(qs.shade.SetShown, qs.shade, modern) end
end

-- ---------------------------------------------------------------------------
-- Public surface & lifecycle
-- ---------------------------------------------------------------------------

-- reach-audit: queried by tests and live MelloUI co-simulation.
function MelloSkin.IsActive()
	return active and GetMello() ~= nil
end

function MelloSkin.Sync()
	local mello = MelloSkin.IsActive() and GetMello() or nil
	if not mello then return false end
	local isDefault = IsDefaultSkin(mello)
	ApplyTicker(mello, isDefault)
	ApplyQueueFrame(mello, isDefault)
	return true
end

function MelloSkin:OnEnable()
	local mello = GetMello()
	if not mello then
		active = false
		return
	end
	active = true
	MelloSkin.Sync()

	local refresh = function() MelloSkin.Sync() end
	SafeCall(mello.On, mello, "skin", refresh, "GuildKeeper")   -- MelloUI's key for this listener (an identity only; kept so a reload replaces, never doubles, it)
	SafeCall(mello.On, mello, "palette", refresh, "GuildKeeper")   -- MelloUI's key for this listener (an identity only; kept so a reload replaces, never doubles, it)
	SafeCall(mello.On, mello, "fonts", refresh, "GuildKeeper")   -- MelloUI's key for this listener (an identity only; kept so a reload replaces, never doubles, it)
	GK.Bus.Subscribe("changed", refresh)
end

-- ---------------------------------------------------------------------------
-- Sibling Roster surface skinning (capability "roster" — never wakes recruiting)
-- ---------------------------------------------------------------------------

local RosterMelloSkin = GK.NewModule("RosterMelloSkin", "roster")

local rosterActive = false
local rosterSkin = nil
local rosterBusHandler = nil

local function SkinRosterTabs(widgets, tabButtonList, skinnedTabs)
	if not widgets then return end
	for _, tabBtn in ipairs(tabButtonList or {}) do
		if not skinnedTabs[tabBtn] then
			SafeCall(widgets.FlatButton, tabBtn, false)
			skinnedTabs[tabBtn] = true
		end
	end
end

local function EnsureRosterFrame(mello)
	local rw = GK.RosterWindow and GK.RosterWindow.Widgets and GK.RosterWindow.Widgets()
	if not rw or not rw.frame then return nil end
	local widgets = type(mello.Widgets) == "table" and mello.Widgets or nil
	if rosterSkin and rosterSkin.frame == rw.frame then
		SkinRosterTabs(widgets, rw.tabButtonList, rosterSkin.skinnedTabs)
		return rosterSkin
	end

	local skinnedTabs = {}
	-- Skin ONLY non-secure top tab buttons; NEVER touch SecureActionButtonTemplate buttons.
	SkinRosterTabs(widgets, rw.tabButtonList, skinnedTabs)

	local fill = rw.frame:CreateTexture(nil, "BACKGROUND", nil, -8)
	fill:SetPoint("TOPLEFT", rw.frame, "TOPLEFT", 1, -1)
	fill:SetPoint("BOTTOMRIGHT", rw.frame, "BOTTOMRIGHT", -1, 1)
	local edges = BuildEdges(rw.frame, 2)

	local divider = rw.frame:CreateTexture(nil, "ARTWORK", nil, 1)
	divider:SetHeight(1)
	divider:SetPoint("TOPLEFT", rw.frame, "TOPLEFT", 1, -24)
	divider:SetPoint("TOPRIGHT", rw.frame, "TOPRIGHT", -1, -24)

	local bodyWell = rw.body and BuildWell(rw.body) or nil
	local shade = AttachRimAndShade(mello, rw.frame, "window")

	local nativeRegions = {}
	CollectNativeRegions(rw.frame, FRAME_CHROME_KEYS, nativeRegions)
	CollectNativeRegions(rw.body, WELL_CHROME_KEYS, nativeRegions)

	AttachMover(mello, rw.frame, {
		key       = "GuildKeeperRoster",
		label     = (GK.brand or "GuildKeeper") .. " Roster",
		plainDrag = "always",
		category  = "windows",
	})

	rosterSkin = {
		frame         = rw.frame,
		titleText     = rw.titleText,
		fill          = fill,
		edges         = edges,
		divider       = divider,
		bodyWell      = bodyWell,
		shade         = shade,
		nativeRegions = nativeRegions,
		skinnedTabs   = skinnedTabs,
	}
	return rosterSkin
end

local function ApplyRosterFrame(mello, isDefault)
	local rs = EnsureRosterFrame(mello)
	if not rs then return end

	for i = 1, #rs.nativeRegions do
		rs.nativeRegions[i]:SetShown(isDefault)
	end

	local modern = not isDefault
	if modern then
		PaintFill(mello, rs.fill, "mainWindow", 0.97)
		PaintEdges(mello, rs.edges, "border", 1)
		PaintFill(mello, rs.divider, "trim", 0.55)
		local widgets = type(mello.Widgets) == "table" and mello.Widgets or nil
		if widgets then SafeCall(widgets.Hairline, rs.divider) end
		if rs.titleText and rs.titleText.SetTextColor then
			local r, g, b = ResolveColor(mello, "selectedTrim")
			rs.titleText:SetTextColor(r, g, b, 1)
		end
	elseif rs.titleText and rs.titleText.SetTextColor then
		rs.titleText:SetTextColor(1.0, 0.82, 0.0, 1)
	end

	rs.fill:SetShown(modern)
	SetEdgesShown(rs.edges, modern)
	rs.divider:SetShown(modern)
	ApplyWell(mello, rs.bodyWell, modern)
	if rs.shade then SafeCall(rs.shade.SetShown, rs.shade, modern) end
end

-- The Roster bar (3.1.0-build.6): dressed as the recruiting bar is. Its R button is flattened; its action button is a
-- SecureActionButtonTemplate and is NEVER touched.
local rosterBarSkin = nil

local function EnsureRosterBar(mello)
	local bw = GK.RosterBar and GK.RosterBar.Widgets and GK.RosterBar.Widgets()
	if not bw or not bw.bar then return nil end
	if rosterBarSkin and rosterBarSkin.bar == bw.bar then return rosterBarSkin end
	local widgets = type(mello.Widgets) == "table" and mello.Widgets or nil
	if widgets then SafeCall(widgets.FlatButton, bw.open, false) end
	local fill = bw.bar:CreateTexture(nil, "BACKGROUND", nil, -7)
	fill:SetPoint("TOPLEFT", bw.bar, "TOPLEFT", 1, -1)
	fill:SetPoint("BOTTOMRIGHT", bw.bar, "BOTTOMRIGHT", -1, 1)
	local edges = BuildEdges(bw.bar, 2)
	local shade = AttachRimAndShade(mello, bw.bar, "tooltip")
	AttachMover(mello, bw.bar, {
		key       = "GuildKeeperRosterBar",
		label     = (GK.brand or "GuildKeeper") .. " Roster bar",
		plainDrag = "always",
		category  = "bars",
	})
	rosterBarSkin = { bar = bw.bar, fill = fill, edges = edges, shade = shade }
	return rosterBarSkin
end

local function ApplyRosterBar(mello, isDefault)
	local bs = EnsureRosterBar(mello)
	if not bs then return end
	local modern = not isDefault
	GK.RosterBar.skinnedBackdrop = modern
	if modern then
		bs.bar:SetBackdropColor(0, 0, 0, 0)
		bs.bar:SetBackdropBorderColor(0, 0, 0, 0)
		PaintFill(mello, bs.fill, "mainWindow", 0.96)
		PaintEdges(mello, bs.edges, "border", 1)
	else
		-- its own colours again now: the bar repaints itself only at its next redraw, and was see-through until then
		GK.Widgets.PaintBar(bs.bar, GK.RosterBar.Ready())
	end
	bs.fill:SetShown(modern)
	SetEdgesShown(bs.edges, modern)
	if bs.shade then SafeCall(bs.shade.SetShown, bs.shade, modern) end
end

-- reach-audit: queried by tests and live MelloUI co-simulation.
function RosterMelloSkin.IsActive()
	return rosterActive and GetMello() ~= nil
end

function RosterMelloSkin.Sync()
	local mello = RosterMelloSkin.IsActive() and GetMello() or nil
	if not mello then return false end
	ApplyRosterFrame(mello, IsDefaultSkin(mello))
	ApplyRosterBar(mello, IsDefaultSkin(mello))
	return true
end

function RosterMelloSkin:OnEnable()
	local mello = GetMello()
	if not mello then
		rosterActive = false
		return
	end
	rosterActive = true
	RosterMelloSkin.Sync()

	local refresh = function() RosterMelloSkin.Sync() end
	SafeCall(mello.On, mello, "skin", refresh, "GuildKeeperRoster")
	SafeCall(mello.On, mello, "palette", refresh, "GuildKeeperRoster")
	SafeCall(mello.On, mello, "fonts", refresh, "GuildKeeperRoster")
	if not rosterBusHandler then
		rosterBusHandler = refresh
		GK.Bus.Subscribe("changed", rosterBusHandler)
	end
end

function RosterMelloSkin:OnDisable()
	rosterActive = false
	if rosterBusHandler then
		GK.Bus.Unsubscribe("changed", rosterBusHandler)
		rosterBusHandler = nil
	end
	local mello = GetMello()
	if mello and type(mello.Off) == "function" then
		SafeCall(mello.Off, mello, "skin", "GuildKeeperRoster")
		SafeCall(mello.Off, mello, "palette", "GuildKeeperRoster")
		SafeCall(mello.Off, mello, "fonts", "GuildKeeperRoster")
	end
	if rosterSkin and mello then
		ApplyRosterFrame(mello, true)
	end
	if rosterBarSkin and mello then ApplyRosterBar(mello, true) end
end

-- ---------------------------------------------------------------------------
-- The What's new window (2026-12-08, UI/WhatsNewFrame.lua): every install's, no capability
-- ---------------------------------------------------------------------------
-- Dressed each time it is shown, since it is shown once a session at most: Gilded Slate's panel and border in
-- place of its own dark fill and gold edge, the title bar in the inner panel's colour with the title in the selected trim's gold,
-- the line under it and the picture's frame in trim. No rim or shade band: on a window this size the simulator drew
-- MelloUI's feathered band as a gold ring across the whole window. The X and the red Got it stay the game's own: the red button
-- is the picture's. Under MelloUI's "default" skin (or without MelloUI) the window keeps its own colours.

local whatsNewSkin = nil

local function EnsureWhatsNew(wn)
	if whatsNewSkin and whatsNewSkin.frame == wn.frame then return whatsNewSkin end
	local fill = wn.frame:CreateTexture(nil, "BACKGROUND", nil, -7)
	fill:SetPoint("TOPLEFT", wn.frame, "TOPLEFT", 1, -1)
	fill:SetPoint("BOTTOMRIGHT", wn.frame, "BOTTOMRIGHT", -1, 1)
	whatsNewSkin = {
		frame = wn.frame,
		fill = fill,
		edges = BuildEdges(wn.frame, 2),
	}
	return whatsNewSkin
end

--- Dresses the What's new window for MelloUI; true when it is now in Gilded Slate, false when it keeps its own look.
function GK.WhatsNewMello(wn)
	if type(wn) ~= "table" or not wn.frame then return false end
	local mello = GetMello()
	if not mello then return false end
	local ws = EnsureWhatsNew(wn)
	local modern = not IsDefaultSkin(mello)
	local own = GK.WhatsNewFrame
	if modern then
		wn.frame:SetBackdropBorderColor(0, 0, 0, 0)
		PaintFill(mello, ws.fill, "mainWindow", 1)
		PaintEdges(mello, ws.edges, "border", 1)
		PaintFill(mello, wn.bar, "innerPanel", 1)
		PaintFill(mello, wn.rule, "trim", 0.75)
		-- the picture's frame takes the colour only: MelloUI's own paint over it tinted the picture inside it
		local tr, tg, tb = ResolveColor(mello, "trim")
		for _, edge in ipairs(wn.pictureEdges) do edge:SetColorTexture(tr, tg, tb, 1) end
		local r, g, b = ResolveColor(mello, "selectedTrim")
		wn.title:SetTextColor(r, g, b, 1)
	elseif own then
		wn.frame:SetBackdropBorderColor(own.EDGE[1], own.EDGE[2], own.EDGE[3], own.EDGE[4])
		wn.bar:SetColorTexture(own.BAR[1], own.BAR[2], own.BAR[3], own.BAR[4])
		wn.rule:SetColorTexture(own.RULE[1], own.RULE[2], own.RULE[3], own.RULE[4])
		for _, edge in ipairs(wn.pictureEdges) do edge:SetColorTexture(own.FRAME[1], own.FRAME[2], own.FRAME[3], own.FRAME[4]) end
		GK.Style.Apply(wn.title, "SECTION_HEADER", "gold")
	end
	ws.fill:SetShown(modern)
	if wn.fill then wn.fill:SetShown(not modern) end
	SetEdgesShown(ws.edges, modern)
	ws.modern = modern
	return modern
end
