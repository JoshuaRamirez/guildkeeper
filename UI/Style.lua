select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/Style.lua" -- stamp
-- Style.lua
-- Layer: UI. The one taxonomy of text every page of the panel draws with (core 3.0.1).
--
-- The guild lead, 2026-11-27: "the fonts on this all are all so inconsistent. i like the font size on the
-- tracking page. can you come up with a taxonomy of style for all this and make it consistent". So every
-- page's text takes one of the roles below, and each role is one of the client's own font objects, the ones
-- the game's Tracking page (a vertical settings page) is drawn with. Font objects, never a size in pixels:
-- the client's Text Size accessibility setting (100% to 150%) rescales its font objects, so text drawn from
-- them grows with it and text given a fixed size would not.
--
--   PAGE_TITLE      GameFontHighlightHuge   white   the page's name at its top, over the game's divider
--   SECTION_HEADER  GameFontHighlightLarge  white   a heading inside a page ("Is it working?")
--   LABEL           GameFontNormal          gold    a control's or field's name
--   BODY            GameFontHighlight       white   intro text, list rows, values, units, option text
--   INPUT           ChatFontNormal          white   text typed into a box
--   HINT            GameFontHighlightSmall  blue    live previews and counters ("196 / 255 bytes")
--                                           grey    with the "tip" tint: secondary notes only
--   MUTED           GameFontDisable         grey    empty lists, retired rows
--   WARN            GameFontNormal          coral   a gap in the bands, a refusal
--
-- Defines functions only; nothing here runs until a page asks for it.

local ADDON, GK = ...

local Style = {}
GK.Style = Style

--- The roles: each a font object and, where the role is not the font object's own colour, a colour.
Style.ROLES = {
	PAGE_TITLE     = { font = "GameFontHighlightHuge" },
	SECTION_HEADER = { font = "GameFontHighlightLarge" },
	LABEL          = { font = "GameFontNormal" },
	BODY           = { font = "GameFontHighlight" },
	INPUT          = { font = "ChatFontNormal" },
	HINT           = { font = "GameFontHighlightSmall", color = { 0.6, 0.85, 1.0 } },
	MUTED          = { font = "GameFontDisable" },
	WARN           = { font = "GameFontNormal", color = { 1.0, 0.45, 0.45 } },
}

--- Tints a role may be drawn in instead of its own colour. HINT's "tip" is the grey of a secondary note.
Style.TINTS = {
	tip     = { 0.7, 0.7, 0.7 },
	preview = { 0.6, 0.85, 1.0 },
	warn    = { 1.0, 0.45, 0.45 },
	promote = { 0.35, 0.90, 0.45 },
	demote  = { 1.0, 0.72, 0.25 },
	remove  = { 1.0, 0.45, 0.45 },
	unread  = { 1.0, 0.82, 0.0 },
	gold    = { 1.0, 0.82, 0.0 },
	muted   = { 0.55, 0.55, 0.55 },
}

--- A `|cffRRGGBB` colour prefix for `tintName` in `Style.TINTS`, or "" when unknown.
function Style.Hex(tintName)
	local c = tintName and Style.TINTS[tintName]
	if not c then return "" end
	local r = math.max(0, math.min(255, math.floor((c[1] or 0) * 255 + 0.5)))
	local g = math.max(0, math.min(255, math.floor((c[2] or 0) * 255 + 0.5)))
	local b = math.max(0, math.min(255, math.floor((c[3] or 0) * 255 + 0.5)))
	return format("|cff%02x%02x%02x", r, g, b)
end

Style.DISCLOSURE_ATLAS_CLOSED = "uitools-icon-chevron-right"
Style.DISCLOSURE_ATLAS_OPEN   = "uitools-icon-chevron-down"
Style.DISCLOSURE_TEX_CLOSED   = "Interface\\Buttons\\UI-PlusButton-Up"
Style.DISCLOSURE_TEX_OPEN     = "Interface\\Buttons\\UI-MinusButton-Up"

--- Draws a disclosure chevron on `tex`, probing C_Texture for both Forever 16001 chevron atlases
--- and falling back to universal classic plus/minus textures when either is unavailable.
function Style.SetDisclosure(tex, collapsed)
	if not tex then return false end
	local textures = rawget(_G, "C_Texture")
	local getInfo = textures and textures.GetAtlasInfo
	if getInfo and tex.SetAtlas
		and getInfo(Style.DISCLOSURE_ATLAS_CLOSED)
		and getInfo(Style.DISCLOSURE_ATLAS_OPEN) then
		tex:SetAtlas(collapsed and Style.DISCLOSURE_ATLAS_CLOSED or Style.DISCLOSURE_ATLAS_OPEN)
		return true
	end
	if tex.SetTexture then
		tex:SetTexture(collapsed and Style.DISCLOSURE_TEX_CLOSED or Style.DISCLOSURE_TEX_OPEN)
	end
	return false
end

--- The colour a disabled control's label is drawn in (the client's GRAY_FONT_COLOR).
Style.DISABLED = { 0.5, 0.5, 0.5 }

--- The game's settings header (SettingsListTemplate's Header): the title at 7, -22 from the canvas's top
--- left and the divider 50 down. Content starts CONTENT_GAP under the divider.
Style.TITLE_X = 7
Style.TITLE_Y = 22
Style.RULE_Y = 50
Style.CONTENT_GAP = 12
Style.DIVIDER_ATLAS = "Options_HorizontalDivider"
--- How far a child control sits in from the switch that governs it (Welcomes -> Settings).
Style.INDENT = 20

--- The colour a role draws in: its tint, else its own colour, else its font object's.
local function Colour(role, tint)
	local t = tint and Style.TINTS[tint]
	if t then return t end
	if role.color then return role.color end
	local object = rawget(_G, role.font)
	if object and object.GetTextColor then
		local r, g, b = object:GetTextColor()
		if r then return { r, g, b } end
	end
	return nil
end

--- Draws `fs` (a FontString, or an EditBox's text) in `roleName` ("LABEL"), optionally `tint`ed ("tip").
--- An unknown role is left alone: a typo costs a font, never the page.
function Style.Apply(fs, roleName, tint)
	local role = Style.ROLES[roleName]
	if not (fs and role) then return fs end
	if fs.SetFontObject then
		local align = fs.GetJustifyH and fs:GetJustifyH()
		local object = rawget(_G, role.font)
		fs:SetFontObject(object or role.font)
		if align and fs.SetJustifyH then fs:SetJustifyH(align) end
	end
	local c = Colour(role, tint)
	if c and fs.SetTextColor then fs:SetTextColor(c[1], c[2], c[3]) end
	fs.styleRole, fs.styleTint = roleName, tint
	return fs
end

--- A new FontString on `parent` in `roleName`, holding `text` when given; left-justified.
function Style.Text(parent, roleName, text, tint, layer)
	local role = Style.ROLES[roleName] or Style.ROLES.BODY
	local fs = parent:CreateFontString(nil, layer or "OVERLAY", role.font)
	Style.Apply(fs, Style.ROLES[roleName] and roleName or "BODY", tint)
	if fs.SetJustifyH then fs:SetJustifyH("LEFT") end
	if text then fs:SetText(text) end
	return fs
end

--- An in-page section heading (SECTION_HEADER), as the game's Tracking page heads "Contact History".
function Style.SectionHeader(parent, text)
	local fs = Style.Text(parent, "SECTION_HEADER", text)
	if fs.SetWordWrap then fs:SetWordWrap(false) end
	return fs
end

--- Greys a control's label out while the control is disabled, and back to its role when enabled.
function Style.SetLabelEnabled(fs, enabled)
	if not fs then return end
	if enabled then
		Style.Apply(fs, fs.styleRole or "LABEL", fs.styleTint)
	elseif fs.SetTextColor then
		fs:SetTextColor(Style.DISABLED[1], Style.DISABLED[2], Style.DISABLED[3])
	end
end

--- The height a box needs for `lines` lines of `roleName`'s font as the client draws it now, at least `least`:
--- a box sized for two lines at 100% clips them at a larger text size, so boxes are measured, not declared.
function Style.LinesHeight(lines, roleName, least)
	local role = Style.ROLES[roleName] or Style.ROLES.BODY
	local object = rawget(_G, role.font)
	local size = 0
	if object and object.GetFont then
		local _, s = object:GetFont()
		size = tonumber(s) or 0
	end
	return math.max(least or 0, math.ceil(lines * size * 1.15 + 6))
end

--- The game's divider under a title: its atlas at its own height where the client has it, else a thin line.
function Style.Rule(parent)
	local rule = parent:CreateTexture(nil, "ARTWORK")
	local textures = rawget(_G, "C_Texture")
	local info = textures and textures.GetAtlasInfo and textures.GetAtlasInfo(Style.DIVIDER_ATLAS)
	if info and rule.SetAtlas then
		rule:SetAtlas(Style.DIVIDER_ATLAS)
		rule:SetHeight(math.max(1, info.height or 2))
	else
		if rule.SetColorTexture then rule:SetColorTexture(1.0, 0.82, 0.0, 0.3) end
		rule:SetHeight(1)
	end
	return rule
end

--- Gives a wrapped text the width of `frame` less `margin` on each side, now and whenever the frame's size changes.
--- For a text that hangs below another by its TOPLEFT: a RIGHT point on the frame as well ties the text's middle to the
--- frame's, and the text was drawn as one line cut off at the edge (seen in German, 2026-12-22).
--- The page's size is followed by one child frame of its own (`frame.sizer`), so no script of the page is hooked.
function Style.FillWidth(fs, frame, margin)
	local texts = frame.fillTexts
	if not texts then
		texts = {}
		local sizer = CreateFrame("Frame", nil, frame)
		sizer:SetAllPoints(frame)
		sizer:SetScript("OnSizeChanged", function()
			for text, less in pairs(texts) do text:SetWidth(math.max(1, (frame:GetWidth() or 0) - less)) end
		end)
		frame.sizer, frame.fillTexts = sizer, texts
	end
	texts[fs] = 2 * margin
	fs:SetWidth(math.max(1, (frame:GetWidth() or 0) - 2 * margin))
end

--- Heads a settings canvas page as the game heads its own: `title` in PAGE_TITLE at 7, -22, the divider
--- under it. Returns the y offset (negative) at which the page's content starts, so a page anchors its first
--- row there. The divider moves down when a larger text size makes the title taller than the game's header
--- allows for, so the two never overlap.
function Style.PageHeader(frame, title)
	local fs = Style.Text(frame, "PAGE_TITLE", title or "", nil, "ARTWORK")
	if fs.SetWordWrap then fs:SetWordWrap(false) end
	fs:SetPoint("TOPLEFT", frame, "TOPLEFT", Style.TITLE_X, -Style.TITLE_Y)
	fs:SetPoint("RIGHT", frame, "RIGHT", -Style.TITLE_X, 0)
	local h = fs.GetStringHeight and fs:GetStringHeight() or 0
	local ruleY = math.max(Style.RULE_Y, math.ceil(Style.TITLE_Y + (tonumber(h) or 0) + 6))
	local rule = Style.Rule(frame)
	rule:SetPoint("TOPLEFT", frame, "TOPLEFT", Style.TITLE_X, -ruleY)
	rule:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -Style.TITLE_X, -ruleY)
	frame.pageTitle, frame.pageRule = fs, rule
	frame.contentTop = -(ruleY + Style.CONTENT_GAP)
	return frame.contentTop
end
