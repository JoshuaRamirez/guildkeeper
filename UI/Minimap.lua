select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/Minimap.lua" -- stamp
-- Minimap.lua
-- Layer: UI. The minimap button.
--
-- Hand-rolled on Blizzard widgets rather than LibDBIcon, because external
-- data integrations were deferred (REQUIREMENTS §12) and this is the one
-- piece of LibDBIcon actually needed today. The seam for a broker feed is the
-- ticker's existing Refresh path, so adding LDB later means adding a file
-- rather than rewriting one.
--
-- Position is stored as an angle rather than a screen coordinate: the minimap
-- moves and resizes with UI scale, and a saved x/y would drift off it.

local ADDON, GK = ...
local L = GK.L

local Minimap_ = GK.NewModule("Minimap")

local button
local DEFAULT_RADIUS = 80

-- WHAT THE PARTS ADD (3.0.0). Recruiting and Roster add their menu entries, tooltip lines and
-- left click here; with neither active the menu holds Options and a left click opens them, so the
-- core names no feature.
local menuItems, tooltipLines = {}, {}
local menuSeq = 0
local leftClick, leftClickPriority, leftClickHint = nil, -math.huge, "MINIMAP_HINT"

local function SortMenu()
	table.sort(menuItems, function(a, b)
		if a.order ~= b.order then return a.order < b.order end
		return a.seq < b.seq
	end)
end

-- THE MENU'S TWO SECTIONS (2026-11-30). The guild lead: "roster and standings are dupes. some are options, some
-- are not, is the a category we put in there?" So every entry says which it is: a WINDOW floats over the world
-- (the bar, the queue, the Roster window) and an OPTIONS entry opens a page of Options > AddOns (GuildKeeper or a plugin's own entry)
-- (Messages, Results, Searching). Each section is listed under its own heading, windows first, with a divider
-- between them; "All options" closes the Options section.
Minimap_.SECTIONS = { "windows", "options" }
local SECTION_TITLE = { windows = "MENU_SECTION_WINDOWS", options = "MENU_SECTION_OPTIONS" }

--- Adds a right-click menu entry: `label` is text or a function returning text (an empty string hides the entry
--- for that opening), `fn` runs on click. Optional `order` (default 11) sorts deterministically; optional `key`
--- deduplicates re-registration; optional `section` is "windows" (the default) or "options".
function Minimap_.AddMenu(label, fn, order, key, section)
	if type(fn) ~= "function" then return end
	if type(label) ~= "string" and type(label) ~= "function" then return end
	local slot = tonumber(order) or 11
	local where = SECTION_TITLE[section] and section or "windows"
	if key ~= nil then
		for i = 1, #menuItems do
			if menuItems[i].key == key then
				menuItems[i].label = label
				menuItems[i].fn = fn
				menuItems[i].order = slot
				menuItems[i].section = where
				SortMenu()
				return
			end
		end
	end
	menuSeq = menuSeq + 1
	menuItems[#menuItems + 1] = { label = label, fn = fn, order = slot, key = key, seq = menuSeq, section = where }
	SortMenu()
end

--- The entries a menu opened now would show, by section, in order: { windows = { {text, fn}... }, options = ... }.
--- "All options" is the last Options entry, always.
function Minimap_.Sections()
	local out = { windows = {}, options = {} }
	for _, item in ipairs(menuItems) do
		local text = type(item.label) == "function" and item.label() or item.label
		if type(text) == "string" and text ~= "" then
			local list = out[item.section]
			list[#list + 1] = { text = text, fn = item.fn, key = item.key }
		end
	end
	out.options[#out.options + 1] = { text = L["MENU_OPTIONS"], fn = function() GK.Settings.Open() end,
		key = "core.options" }
	return out
end

--- Adds tooltip lines: `fn(tooltip)` adds them, between the title and the hint.
--- Optional `key` deduplicates re-registration.
function Minimap_.AddTooltip(fn, key)
	if type(fn) ~= "function" then return end
	if key ~= nil then
		for i = 1, #tooltipLines do
			if tooltipLines[i].key == key then
				tooltipLines[i].fn = fn
				return
			end
		end
	end
	tooltipLines[#tooltipLines + 1] = { fn = fn, key = key }
end

--- What the features added here, for /gk diag: menu entries, tooltip lines, and whether a left click is set.
function Minimap_.Counts()
	local windows, options = 0, 0
	for _, item in ipairs(menuItems) do
		if item.section == "options" then options = options + 1 else windows = windows + 1 end
	end
	return { menu = #menuItems, tooltip = #tooltipLines, leftClick = leftClick ~= nil,
		windows = windows, options = options + 1 }   -- + "All options", which the core adds itself
end

--- Sets what a left click does; higher numeric `opts.priority` wins regardless of load order.
function Minimap_.SetLeftClick(fn, opts)
	if type(fn) ~= "function" then return end
	local priority = type(opts) == "table" and tonumber(opts.priority) or 20
	local hint = type(opts) == "table" and type(opts.hint) == "string" and opts.hint or "MINIMAP_HINT"
	if not leftClick or priority > leftClickPriority then
		leftClick = fn
		leftClickPriority = priority
		leftClickHint = hint
	end
end

--- The right-click menu.
---
--- MenuUtil is the current system; EasyMenu and the UIDropDownMenu templates
--- were removed in 11.0.0. Guarded all the same, because a button whose right
--- click raises is worse than one whose right click does nothing -- and the
--- fallback is not nothing, it is the options panel, which is where most of
--- these entries lead anyway.
local function OpenMenu(owner)
	local menu = _G.MenuUtil
	if not menu or not menu.CreateContextMenu then
		GK.Settings.Open()
		return
	end

	-- CreateDivider is guarded: it is in the current MenuUtil, but a client whose menu lacks it loses only the
	-- rule, never the headings or the entries.
	local ok = pcall(menu.CreateContextMenu, owner, function(_, root)
		root:CreateTitle(L["ADDON_NAME"])
		local sections = Minimap_.Sections()
		local first = true
		for _, name in ipairs(Minimap_.SECTIONS) do
			local entries = sections[name]
			if #entries > 0 then
				if not first and root.CreateDivider then root:CreateDivider() end
				first = false
				root:CreateTitle(L[SECTION_TITLE[name]])
				for _, entry in ipairs(entries) do root:CreateButton(entry.text, entry.fn) end
			end
		end
	end)
	if not ok then GK.Settings.Open() end
end

local function Radius()
	local w = Minimap and Minimap.GetWidth and Minimap:GetWidth()
	local h = Minimap and Minimap.GetHeight and Minimap:GetHeight()
	if type(w) == "number" and w > 0 and type(h) == "number" and h > 0 then
		return (w / 2) + 5, (h / 2) + 5
	end
	return DEFAULT_RADIUS, DEFAULT_RADIUS
end

local function Reposition(angle)
	if not button then return end
	local radians = math.rad(angle)
	local rx, ry = Radius()
	if button.ClearAllPoints then button:ClearAllPoints() end
	button:SetPoint("CENTER", Minimap, "CENTER",
		math.cos(radians) * rx, math.sin(radians) * ry)
end

local function Build()
	button = CreateFrame("Button", "GuildKeeperMinimapButton", Minimap)
	---@type any
	local btn = button
	button:SetSize(31, 31)
	button:SetFrameStrata("MEDIUM")
	if btn.SetFixedFrameStrata then btn:SetFixedFrameStrata(true) end
	button:SetFrameLevel(8)
	if btn.SetFixedFrameLevel then btn:SetFixedFrameLevel(true) end
	button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	button:RegisterForDrag("LeftButton")
	button:SetMovable(true)

	-- THE EMBLEM IS CENTRED ON THE RING'S HOLE, not placed the LibDBIcon way. LibDBIcon puts a 17x17 square
	-- icon at TOPLEFT (7, -6) because a square Blizzard icon's corners run out under the ring and hide the
	-- offset. A round emblem has no corners: at 17x17 it sat up and left of centre with a dark crescent on
	-- the bottom and right (Blades of Law's live screenshots, docs/reference/bol-minimap-icon/, 2026-11-28).
	-- Measured from those screenshots by fitting circles to the ring's inner edge and the disc's edge: on
	-- Classic/Forever the 53x53 MiniMap-TrackingBorder's hole is centred at (16, -15) from the button's top
	-- left and is about 24 units across to the bright gold, so a 23-unit disc meets the ring's inner bevel.
	-- Mainline's 50x50 ring is centred on the button, and its hole is 50/53 of that size.
	local projectId = rawget(_G, "WOW_PROJECT_ID")
	local mainline = projectId ~= nil and projectId == rawget(_G, "WOW_PROJECT_MAINLINE")
	local iconPoint = mainline and "CENTER" or "TOPLEFT"
	local iconX = mainline and 0 or 16
	local iconY = mainline and 0 or -15
	local iconSize = mainline and 21 or 23

	-- the dark backing sits behind the emblem on the same centre, a little larger, so no sliver of the
	-- minimap shows between the disc and the ring
	local background = button:CreateTexture(nil, "BACKGROUND")
	background:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
	background:SetSize(iconSize + 2, iconSize + 2)
	background:SetPoint("CENTER", button, iconPoint, iconX, iconY)
	btn.background = background

	local icon = button:CreateTexture(nil, "ARTWORK")
	icon:SetSize(iconSize, iconSize)
	icon:SetPoint("CENTER", button, iconPoint, iconX, iconY)
	-- BoL's own emblem (Media/MinimapIcon.tga, 64x64 uncompressed 32-bit): crossed gold swords on royal blue,
	-- drawn to its gold rim so the round mask meets the rim. Shown whole: the 0.05..0.95 crop was for
	-- Blizzard icons' square borders, and this art has none.
	icon:SetTexture("Interface\\AddOns\\GuildKeeper\\Media\\MinimapIcon")
	icon:SetTexCoord(0, 1, 0, 1)
	---@type any
	local iconAny = icon
	if btn.CreateMaskTexture and iconAny.AddMaskTexture then
		local ok, mask = pcall(btn.CreateMaskTexture, button)
		if ok and mask then
			mask:SetTexture("Interface\\CharacterFrame\\TempPortraitAlphaMask",
				"CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
			mask:SetAllPoints(icon)
			pcall(iconAny.AddMaskTexture, icon, mask)
			btn.iconMask = mask
		end
	end
	btn.icon = icon

	local border = button:CreateTexture(nil, "OVERLAY")
	border:SetSize(mainline and 50 or 53, mainline and 50 or 53)
	border:SetPoint("TOPLEFT", button, "TOPLEFT", 0, 0)
	border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
	btn.border = border

	button:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight", "ADD")

	local function SetPressed(pressed)
		if icon.ClearAllPoints then icon:ClearAllPoints() end
		-- the press is a one-pixel nudge; the emblem is never cropped
		if pressed then
			icon:SetPoint("CENTER", button, iconPoint, iconX + 1, iconY - 1)
		else
			icon:SetPoint("CENTER", button, iconPoint, iconX, iconY)
		end
	end

	button:SetScript("OnMouseDown", function() SetPressed(true) end)
	button:SetScript("OnMouseUp", function() SetPressed(false) end)

	button:SetScript("OnClick", function(self, mouseButton)
		if mouseButton == "RightButton" then
			OpenMenu(self)
		else
			-- The bar, not the options. Left-click is the frequent press, and
			-- what someone wants frequently is the thing that searches; the
			-- panel is a place you visit once and then leave alone.
			if leftClick then leftClick() else GK.Settings.Open() end
		end
	end)

	-- Everything reachable from the button, in one list.
	-- Dragging around the minimap edge. Tracked live rather than on release so
	-- the button follows the cursor instead of snapping at the end.
	local DragStep   -- the drag's OnUpdate, defined below
	button:SetScript("OnDragStart", function()
		button.dragging = true
		SetPressed(true)
		button:SetScript("OnUpdate", DragStep)
	end)
	button:SetScript("OnDragStop", function()
		button.dragging = false
		button:SetScript("OnUpdate", nil)
		SetPressed(false)

		-- THROUGH THE STORE, not straight into the table. Data/Config.lua's
		-- opening paragraph is the reason: a rule enforced only by the writer is
		-- a rule every other writer walks past, and this was the writer walking
		-- past it. The angle is bounded by the rule now rather than by trusting
		-- the arithmetic above to stay bounded.
		-- DELIBERATELY REDUNDANT with the guard in OnUpdate, and worth the
		-- duplication here specifically: this value is PERSISTED. An error
		-- while dragging costs a session; a NaN in saved variables costs every
		-- future login, because the button repositions itself nowhere and the
		-- only repair is editing the file by hand.
		--
		-- The consequence for mutation testing is stated so nobody chases it:
		-- neutering EITHER guard alone leaves a surviving mutant, because the
		-- other one still holds. That is redundancy, not a coverage gap
		-- (§1bc). The tests assert the OUTCOME -- no NaN is ever saved -- which
		-- is the property worth having and the one that survives either guard
		-- being rewritten.
		local angle = button.angle
		if type(angle) == "number" and angle == angle then
			GK.Config.Set("ui.minimapAngle", angle)
		end
	end)

	-- Installed by OnDragStart and removed by OnDragStop (0.15.10): an OnUpdate script is called for every frame the
	-- game draws, and this one has work only while the button is dragged.
	DragStep = function()
		if not button.dragging then return end

		local mx, my = Minimap:GetCenter()
		local cx, cy = GetCursorPosition()
		local scale = Minimap:GetEffectiveScale()

		-- GUARDED, and an OnUpdate is where this matters most: it runs every
		-- frame and nothing pcalls it, so one bad value is not one error, it is
		-- an error per frame for as long as the button is held.
		--
		-- GetCenter returns NOTHING for a frame that is not positioned -- during
		-- a loading screen, or with the minimap hidden by another addon -- and
		-- `cy / scale - my` on nil raises. A zero scale is the other one, and it
		-- is worse than an error: the division yields inf, atan2 yields NaN, and
		-- the NaN is what gets SAVED. The button then reposts itself nowhere on
		-- every future login, and the only repair is editing saved variables.
		if not (mx and my and cx and cy and scale) or scale == 0 then return end

		local angle = math.deg(math.atan2(cy / scale - my, cx / scale - mx))
		if angle ~= angle then return end        -- NaN, belt and braces

		button.angle = angle
		Reposition(angle)
	end

	button:SetScript("OnEnter", function()
		GameTooltip:SetOwner(button, "ANCHOR_LEFT")
		GameTooltip:AddLine(L["ADDON_NAME"])   -- GuildKeeper, or BoL Recruiter alone (GK.SetBrand)
		for _, entry in ipairs(tooltipLines) do pcall(entry.fn, GameTooltip) end

		local hintKey = (leftClick and leftClickHint) or "MINIMAP_HINT"
		GameTooltip:AddLine(L[hintKey], 0.5, 0.5, 0.5)
		GameTooltip:Show()
	end)
	button:SetScript("OnLeave", function()
		if not button.dragging then SetPressed(false) end
		GameTooltip:Hide()
	end)

	button.angle = GK.Config.Get("ui.minimapAngle") or 200
	Reposition(button.angle)
end

--- Builds, shows or hides the button to match ui.minimapButton (round 2, 2026-12-05: the switch was read only at
--- login, so unticking it left the button there until a /reload). Not a secure frame: safe in combat.
function Minimap_.Apply()
	if not GK.Config.Get("ui.minimapButton") then
		if button then button:Hide() end
		return false
	end
	if not Minimap then return false end
	if not button then Build() end
	button:Show()
	return true
end

function Minimap_:OnEnable()
	GK.Config.Watch("ui.minimapButton", Minimap_.Apply)
	if not GK.Config.Get("ui.minimapButton") then return end
	if not Minimap then return end
	Build()
end
