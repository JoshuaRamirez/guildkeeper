select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/WhatsNewFrame.lua" -- stamp
-- WhatsNewFrame.lua
-- Layer: UI. The "what's new" window (2026-12-08), drawn after the guild lead's picture: a dark panel, a gold title
-- bar reading "New in <Addon> <version>", a red close X, gold section headings, bullets with their key words in
-- gold, a small framed picture where the addon ships one, and a red Got it button. The rules of when it shows are
-- Core/WhatsNew.lua's; under MelloUI it is dressed by UI/MelloSkin.lua (GK.WhatsNewMello).
--
-- Every version, one page each (2026-12-10): where an addon's notes carry earlier versions, the title bar has the
-- game's own back and forward page arrows (the spellbook's) and "3 of 27" between them; the title names the version on
-- the page. The window keeps its top edge where it is as a page changes height, so the arrows stay under the pointer.
--
-- Measured, not declared: each heading and bullet wraps at the window's width and the next one starts under it, so
-- a longer language makes the window taller rather than cutting a line short (the simulator walks it in all five).

local _, GK = ...
local L = GK.L

local UI = {}
GK.WhatsNewFrame = UI

UI.WIDTH    = 460   -- the window
UI.PAD      = 18    -- inside its edges
UI.TITLE_H  = 30    -- the gold title bar
UI.BUTTON_W = 132   -- Got it
UI.BUTTON_H = 26
UI.BULLET_X = 16    -- a bullet's text starts this far in from its dot
UI.MAX_H    = 700   -- never taller than a small screen
UI.ARROW    = 26    -- the page arrows, square
UI.PAGE_W   = 56    -- "27 of 27" between them

--- The game's own page arrows (the spellbook's), so they look native.
UI.PREV = { up = "Interface\\Buttons\\UI-SpellbookIcon-PrevPage-Up", down = "Interface\\Buttons\\UI-SpellbookIcon-PrevPage-Down",
	disabled = "Interface\\Buttons\\UI-SpellbookIcon-PrevPage-Disabled" }
UI.NEXT = { up = "Interface\\Buttons\\UI-SpellbookIcon-NextPage-Up", down = "Interface\\Buttons\\UI-SpellbookIcon-NextPage-Down",
	disabled = "Interface\\Buttons\\UI-SpellbookIcon-NextPage-Disabled" }
UI.HILITE = "Interface\\Buttons\\UI-Common-MouseHilight"

UI.BACKDROP = {
	edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
	tile = false,
	edgeSize = 14,
	insets = { left = 3, right = 3, top = 3, bottom = 3 },
}
UI.PANEL  = { 0.050, 0.050, 0.062, 1 }      -- the dark panel, opaque
UI.EDGE   = { 0.78, 0.63, 0.24, 1 }         -- its gold edge
UI.BAR    = { 0.32, 0.23, 0.05, 0.95 }      -- the title bar
UI.RULE   = { 1.0, 0.82, 0.0, 0.55 }        -- the line under the bar
UI.FRAME  = { 0.62, 0.50, 0.20, 1 }         -- the picture's frame

---@type any
local f = nil
---@type any
local w = nil
local headings, bullets, dots = {}, {}, {}

--- The height a wrapped text takes now; an estimate where the client cannot say (the suite's stand-ins).
local function TextHeight(fs, width)
	local h = fs.GetStringHeight and fs:GetStringHeight()
	if type(h) == "number" and h > 0 then return h end
	local text = fs.GetText and fs:GetText() or ""
	local perLine = math.max(1, math.floor(width / 6.5))
	return 14 * math.max(1, math.ceil(#text / perLine))
end

local function Pooled(pool, make)
	return function(i)
		if not pool[i] then pool[i] = make() end
		return pool[i]
	end
end

--- A page arrow: the game's textures, greyed by the client itself when disabled.
local function Arrow(parent, textures, step)
	local b = GK.CreateFrame("Button", nil, parent)
	b:SetSize(UI.ARROW, UI.ARROW)
	b:SetNormalTexture(textures.up)
	b:SetPushedTexture(textures.down)
	b:SetDisabledTexture(textures.disabled)
	b:SetHighlightTexture(UI.HILITE, "ADD")
	b:SetScript("OnClick", function() GK.WhatsNew.Turn(step) end)
	b.textures = textures
	return b
end

local puttingAway = false -- GuildKeeper hides the window itself: not the player's Escape

local function Build()
	if f then return end
	f = GK.CreateFrame("Frame", "GuildKeeperWhatsNew", UIParent, "BackdropTemplate")
	f:SetSize(UI.WIDTH, 240)
	f:SetPoint("CENTER", UIParent, "CENTER", 0, 90)
	f:SetFrameStrata("FULLSCREEN_DIALOG")   -- over other addons' bars and windows, as the game's own notices are
	f:SetToplevel(true)
	f:SetMovable(true)
	f:SetClampedToScreen(true)
	f:EnableMouse(true)
	f:RegisterForDrag("LeftButton")
	f:SetScript("OnDragStart", function(self) self:StartMoving() end)
	f:SetScript("OnDragStop", function(self) self:StopMovingOrSizing() end)
	if f.SetBackdrop then
		f:SetBackdrop(UI.BACKDROP)
		f:SetBackdropBorderColor(UI.EDGE[1], UI.EDGE[2], UI.EDGE[3], UI.EDGE[4])
	end
	f:Hide()
	-- Escape is the X. The game hides the frame itself, so the notes are dismissed a moment later (the next addon's
	-- may come up then). Put away by GuildKeeper (combat), or hidden with the whole interface, they are not dismissed.
	f:SetScript("OnHide", function(self)
		if puttingAway or self:IsShown() then return end
		GK.After(0, function() GK.WhatsNew.Dismiss("close") end)
	end)
	GK.CloseOnEscape("GuildKeeperWhatsNew")

	-- The dark panel: a fill of its own under the gold edge, opaque enough that nothing behind shows through.
	local fill = f:CreateTexture(nil, "BACKGROUND", nil, -6)
	fill:SetPoint("TOPLEFT", f, "TOPLEFT", 3, -3)
	fill:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -3, 3)
	fill:SetColorTexture(UI.PANEL[1], UI.PANEL[2], UI.PANEL[3], UI.PANEL[4])

	local bar = f:CreateTexture(nil, "BORDER")
	bar:SetPoint("TOPLEFT", f, "TOPLEFT", 4, -4)
	bar:SetPoint("TOPRIGHT", f, "TOPRIGHT", -4, -4)
	bar:SetHeight(UI.TITLE_H)
	bar:SetColorTexture(UI.BAR[1], UI.BAR[2], UI.BAR[3], UI.BAR[4])

	local rule = f:CreateTexture(nil, "ARTWORK")
	rule:SetPoint("TOPLEFT", bar, "BOTTOMLEFT", 0, 0)
	rule:SetPoint("TOPRIGHT", bar, "BOTTOMRIGHT", 0, 0)
	rule:SetHeight(1)
	rule:SetColorTexture(UI.RULE[1], UI.RULE[2], UI.RULE[3], UI.RULE[4])

	local close = GK.CreateFrame("Button", nil, f, "UIPanelCloseButton")
	close:SetSize(28, 28)
	close:SetPoint("RIGHT", bar, "RIGHT", 2, 0)
	close:SetScript("OnClick", function() GK.WhatsNew.Dismiss("close") end)

	-- Back (older) and forward (newer), "3 of 27" between them, right of the title and left of the X.
	local nextPage = Arrow(f, UI.NEXT, 1)
	nextPage:SetPoint("RIGHT", close, "LEFT", 0, 0)
	local page = GK.Style.Text(f, "HINT", nil, "tip")
	page:SetWordWrap(false)
	page:SetJustifyH("CENTER")
	page:SetWidth(UI.PAGE_W)
	page:SetPoint("RIGHT", nextPage, "LEFT", 0, 0)
	local prevPage = Arrow(f, UI.PREV, -1)
	prevPage:SetPoint("RIGHT", page, "LEFT", 0, 0)

	local title = GK.Style.Text(f, "SECTION_HEADER", nil, "gold")
	title:SetWordWrap(false)
	title:SetPoint("LEFT", bar, "LEFT", UI.PAD - 4, 0)
	title:SetPoint("RIGHT", close, "LEFT", -4, 0)

	local body = GK.CreateFrame("Frame", nil, f)
	body:SetPoint("TOPLEFT", f, "TOPLEFT", UI.PAD, -(4 + UI.TITLE_H + UI.PAD - 4))
	body:SetPoint("TOPRIGHT", f, "TOPRIGHT", -UI.PAD, -(4 + UI.TITLE_H + UI.PAD - 4))
	body:SetHeight(100)

	-- The picture: a thin gold frame around the texture, centred under its section's bullets.
	-- Four 2 px edges, nothing behind the picture itself.
	local pictureFrame = GK.CreateFrame("Frame", nil, body)
	local pictureEdges = {}
	for i, spec in ipairs({ { "TOPLEFT", "TOPRIGHT", 0, -2 }, { "BOTTOMLEFT", "BOTTOMRIGHT", 0, 2 },
		{ "TOPLEFT", "BOTTOMLEFT", 2, 0 }, { "TOPRIGHT", "BOTTOMRIGHT", -2, 0 } }) do
		local edge = pictureFrame:CreateTexture(nil, "BORDER")
		edge:SetPoint(spec[1], pictureFrame, spec[1], 0, 0)
		if i <= 2 then
			edge:SetPoint(spec[2], pictureFrame, spec[2], 0, 0)
			edge:SetHeight(2)
		else
			edge:SetPoint(spec[2], pictureFrame, spec[2], 0, 0)
			edge:SetWidth(2)
		end
		edge:SetColorTexture(UI.FRAME[1], UI.FRAME[2], UI.FRAME[3], UI.FRAME[4])
		pictureEdges[i] = edge
	end
	local picture = pictureFrame:CreateTexture(nil, "ARTWORK")
	picture:SetPoint("TOPLEFT", pictureFrame, "TOPLEFT", 2, -2)
	picture:SetPoint("BOTTOMRIGHT", pictureFrame, "BOTTOMRIGHT", -2, 2)
	pictureFrame:Hide()

	local gotIt = GK.CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
	gotIt:SetSize(UI.BUTTON_W, UI.BUTTON_H)
	gotIt:SetPoint("BOTTOM", f, "BOTTOM", 0, UI.PAD - 2)
	gotIt:SetText(L["WN_GOT_IT"])
	gotIt:SetScript("OnClick", function() GK.WhatsNew.Dismiss("gotit") end)

	-- "1 of 3", left of the button, only when more than one addon has notes this time.
	local counter = GK.Style.Text(f, "HINT", nil, "tip")
	counter:SetWordWrap(false)
	counter:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", UI.PAD, UI.PAD + 5)
	counter:SetPoint("RIGHT", gotIt, "LEFT", -8, 0)

	w = {
		frame = f, fill = fill, bar = bar, rule = rule, close = close, title = title, body = body, gotIt = gotIt,
		counter = counter, prevPage = prevPage, nextPage = nextPage, page = page, pictureFrame = pictureFrame, picture = picture, pictureEdges = pictureEdges,
		headings = headings, bullets = bullets, dots = dots,
	}
	UI.heading = Pooled(headings, function()
		local fs = GK.Style.Text(body, "LABEL")
		fs:SetWordWrap(true)
		return fs
	end)
	UI.bullet = Pooled(bullets, function()
		local fs = GK.Style.Text(body, "BODY")
		fs:SetWordWrap(true)
		return fs
	end)
	UI.dot = Pooled(dots, function()
		local t = body:CreateTexture(nil, "ARTWORK")
		t:SetSize(5, 5)
		t:SetColorTexture(1.0, 0.82, 0.0, 1)
		return t
	end)
end

--- The window's parts, for MelloSkin and the tests; nil before it is first shown.
function UI.Widgets()
	return w
end

--- Lays `spec` out top to bottom and sizes the window to it. Returns the window's height.
function UI.Layout(spec)
	if not (f and w) then return 0 end
	local width = UI.WIDTH - 2 * UI.PAD
	for _, fs in ipairs(headings) do fs:Hide() end
	for _, fs in ipairs(bullets) do fs:Hide() end
	for _, t in ipairs(dots) do t:Hide() end
	w.pictureFrame:Hide()

	local y, nh, nb = 0, 0, 0
	for s, section in ipairs(spec.sections) do
		if s > 1 then y = y + 10 end
		if section.heading then
			nh = nh + 1
			local fs = UI.heading(nh)
			fs:ClearAllPoints()
			fs:SetPoint("TOPLEFT", w.body, "TOPLEFT", 0, -y)
			fs:SetWidth(width)
			fs:SetText(section.heading)
			fs:Show()
			y = y + TextHeight(fs, width) + 6
		end
		for _, item in ipairs(section.items) do
			nb = nb + 1
			local fs, dot = UI.bullet(nb), UI.dot(nb)
			fs:ClearAllPoints()
			fs:SetPoint("TOPLEFT", w.body, "TOPLEFT", UI.BULLET_X, -y)
			fs:SetWidth(width - UI.BULLET_X)
			fs:SetText(GK.WhatsNew.Mark(item))
			fs:Show()
			dot:ClearAllPoints()
			dot:SetPoint("TOPLEFT", w.body, "TOPLEFT", 4, -(y + 5))
			dot:Show()
			y = y + TextHeight(fs, width - UI.BULLET_X) + 5
		end
		local pic = section.picture
		if pic and not w.pictureFrame:IsShown() then
			w.pictureFrame:ClearAllPoints()
			w.pictureFrame:SetSize(pic.width + 4, pic.height + 4)
			w.pictureFrame:SetPoint("TOP", w.body, "TOP", 0, -(y + 4))
			w.picture:SetTexture(pic.texture)
			w.pictureFrame:Show()
			y = y + pic.height + 4 + 10
		end
	end
	y = math.ceil(y)
	w.body:SetHeight(math.max(1, y))
	local height = 4 + UI.TITLE_H + (UI.PAD - 4) + y + UI.PAD + UI.BUTTON_H + (UI.PAD - 2)
	height = math.min(UI.MAX_H, height)
	f:SetHeight(height)
	return height
end

--- Puts `spec` on screen at `page` (its newest when not given): "New in <name> <version>" for that page's version,
--- its sections, the page arrows and "page of pages" when it has more than one, and "n of total" when total > 1.
function UI.Show(spec, position, total, page)
	if type(spec) ~= "table" then return false end
	Build()
	if not (f and w) then return false end
	local pages = type(spec.pages) == "table" and #spec.pages > 0 and spec.pages or { spec }
	page = math.max(1, math.min(#pages, tonumber(page) or #pages))
	local shown = pages[page]
	w.title:SetText(format(L["WN_TITLE"], spec.name, shown.version))
	local paged = #pages > 1
	w.prevPage:SetShown(paged)
	w.nextPage:SetShown(paged)
	w.page:SetShown(paged)
	w.prevPage:SetEnabled(page > 1)
	w.nextPage:SetEnabled(page < #pages)
	w.page:SetText(paged and format(L["WN_COUNT"], page, #pages) or "")
	w.title:ClearAllPoints()
	w.title:SetPoint("LEFT", w.bar, "LEFT", UI.PAD - 4, 0)
	w.title:SetPoint("RIGHT", paged and w.prevPage or w.close, "LEFT", -4, 0)
	if (total or 0) > 1 then
		w.counter:SetText(format(L["WN_COUNT"], position or 1, total))
		w.counter:Show()
	else
		w.counter:SetText("")
		w.counter:Hide()
	end
	-- a page turned on a window already up keeps its top edge where it is, so the arrows stay under the pointer
	local top, left = f.GetTop and f:GetTop(), f.GetLeft and f:GetLeft()
	if f:IsShown() and type(top) == "number" and type(left) == "number" then
		f:ClearAllPoints()
		f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left, top)
	end
	f:Show()
	UI.Layout(shown)
	if GK.WhatsNewMello then GK.WhatsNewMello(w) end
	return true
end

--- Takes the window away (nothing is recorded here: Core/WhatsNew.lua decides what a close means).
function UI.Hide()
	if not f then return end
	puttingAway = true
	f:Hide()
	puttingAway = false
end

--- Whether the window is on screen.
function UI.IsShown()
	return f ~= nil and f:IsShown()
end
