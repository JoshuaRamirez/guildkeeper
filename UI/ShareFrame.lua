select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/ShareFrame.lua" -- stamp
-- ShareFrame.lua
-- Layer: UI. The Helpers page (3.0.0): setups and results as strings, made and taken here.
--
-- On the guild lead's GuildKeeper: a button per role this install has (Recruiter setup, Roster setup)
-- puts that setup's string in the box, selected, for Ctrl+C, and a helper's results string pasted into
-- the box goes into his ledger with Import. On a helper's GuildKeeper: their setup string is pasted and
-- imported here, and My results puts their results in the box for him.
--
-- The page also says, plainly, what this character's guild rank may do (the permission check), and
-- whether this is a helper's GuildKeeper and for whom. Everything is in Core/Share.lua and
-- Core/Helper.lua; this page only shows and passes text.

local _, GK = ...
local L = GK.L

local UI = GK.NewModule("ShareFrame")

local WIDTH, HEIGHT = 620, 610
local BOX_HEIGHT = 150
local BOX_WIDTH = WIDTH - 28
local SCROLL_LEFT, SCROLL_RIGHT, SCROLL_Y = 8, 26, 8

local frame, widgets

local function Button(parent, text, width)
	local b = GK.CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
	b:SetSize(width, 22)
	b:SetText(text)
	local fs = b.GetFontString and b:GetFontString()
	local sw = fs and fs.GetStringWidth and fs:GetStringWidth() or 0
	b:SetWidth(math.max(width, math.ceil(sw + 16)))
	return b
end

local function Text(parent, role, tint)
	local fs = GK.Style.Text(parent, role or "BODY", nil, tint)
	fs:SetWordWrap(true)
	return fs
end

--- The line saying whose GuildKeeper this is.
function UI.ModeText()
	local Helper = GK.Helper
	if not (Helper and Helper.Active()) then return L["SHARE_MODE_OWN"] end
	local s = GK.db and GK.db.helper or {}
	local roles = {}
	for key in pairs(s.roles or {}) do
		local role = GK.Share.Role(key)
		roles[#roles + 1] = role and L[role.title] or key
	end
	table.sort(roles)
	return format(L["SHARE_MODE_HELPER"], tostring(s.lead or "?"),
		#roles > 0 and table.concat(roles, ", ") or L["SHARE_MODE_NO_ROLE"],
		Helper.CountsText(Helper.Counts()))
end

--- One line per helper whose results this GuildKeeper has taken, newest first.
function UI.HelperLines()
	local list = {}
	for name, rec in pairs(GK.Helper and GK.Helper.Helpers() or {}) do
		if type(rec) == "table" then list[#list + 1] = { name = name, rec = rec } end
	end
	table.sort(list, function(a, b)
		local x, y = tonumber(a.rec.at) or 0, tonumber(b.rec.at) or 0
		if x ~= y then return x > y end
		return a.name < b.name
	end)
	local out = {}
	for _, h in ipairs(list) do
		out[#out + 1] = format(L["SHARE_HELPER_LINE"], h.name, GK.Helper.CountsText(h.rec.counts or {}),
			date("%d %b %H:%M", tonumber(h.rec.at) or 0))
	end
	return out
end

--- Puts text in the box, selected, ready to copy.
local function Offer(text, said)
	if not widgets then return end
	widgets.box:SetText(text or "")
	if widgets.scroll and widgets.scroll.SetVerticalScroll then
		widgets.scroll:SetVerticalScroll(0)
	end
	if widgets.box.SetCursorPosition then widgets.box:SetCursorPosition(0) end
	widgets.box:SetFocus()
	widgets.box:HighlightText()
	widgets.result:SetText(said or "")
end

--- Makes a role's setup string and offers it. Returns the string, or nil and why.
function UI.Export(key)
	local text, why = GK.Share.Export(key)
	if text then
		Offer(text, format(L["SHARE_EXPORTED"], #text, (GK.CopyPasteKeys())))
	elseif widgets then
		widgets.result:SetText(why or "")
	end
	return text, why
end

--- Makes this helper's results string and offers it.
function UI.ExportResults()
	local text, why = GK.Helper.ExportResults()
	if text then
		Offer(text, format(L["SHARE_EXPORTED"], #text, (GK.CopyPasteKeys())))
	elseif widgets then
		widgets.result:SetText(why or "")
	end
	return text, why
end

--- Takes in whatever was pasted in the box (or `text`). Returns ok and the lines said.
function UI.Import(text)
	text = text or (widgets and widgets.box:GetText()) or ""
	local ok, lines = GK.Share.Import(text)
	if widgets then
		widgets.result:SetText(table.concat(lines or {}, "\n"))
		if ok then
			widgets.box:SetText("")
			if widgets.scroll and widgets.scroll.SetVerticalScroll then
				widgets.scroll:SetVerticalScroll(0)
			end
		end
	end
	UI.Refresh()
	return ok, lines
end

function UI.Refresh()
	if not widgets then return end
	if widgets.scroll and widgets.box then
		local sw = widgets.scroll:GetWidth()
		if type(sw) == "number" and sw > 0 then widgets.box:SetWidth(sw) end
	end
	widgets.mode:SetText(UI.ModeText())
	widgets.rights:SetText(GK.Share.RightsText())
	local helpers = UI.HelperLines()
	widgets.helpers:SetText(#helpers > 0 and (L["SHARE_HELPERS_HEADER"] .. "\n" .. table.concat(helpers, "\n")) or "")
	if widgets.results then widgets.results:SetShown(GK.Helper.Active()) end
end

local function Build()
	frame = GK.CanvasPage("GuildKeeperShare", WIDTH, HEIGHT, L["OPT_SECTION_SHARE"])
	widgets = { frame = frame, roles = {} }

	local intro = Text(frame)
	intro:SetPoint("TOPLEFT", frame, "TOPLEFT", 14, frame.contentTop)
	intro:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -14, frame.contentTop)
	intro:SetText(L["SHARE_INTRO"])
	widgets.intro = intro

	local mode = Text(frame, "LABEL")
	mode:SetPoint("TOPLEFT", intro, "BOTTOMLEFT", 0, -10)
	mode:SetPoint("RIGHT", frame, "RIGHT", -14, 0)
	widgets.mode = mode

	local rights = Text(frame, "HINT")
	rights:SetPoint("TOPLEFT", mode, "BOTTOMLEFT", 0, -6)
	rights:SetPoint("RIGHT", frame, "RIGHT", -14, 0)
	widgets.rights = rights

	-- one button per role this install has, then the helper's own results
	-- three to a row (the fat core, 2026-11-28: an install with Kicker and Promoter has four roles and the results)
	local PER_ROW = 3
	local anchor, rowStart, x = rights, nil, 0
	local function Place(b)
		if x == 0 then
			b:SetPoint("TOPLEFT", rights, "BOTTOMLEFT", 0, -12)
			rowStart = b
		elseif x % PER_ROW == 0 then
			b:SetPoint("TOPLEFT", rowStart, "BOTTOMLEFT", 0, -6)
			rowStart = b
		else
			b:SetPoint("LEFT", anchor, "RIGHT", 8, 0)
		end
		anchor, x = b, x + 1
	end
	for _, role in ipairs(GK.Share.Roles()) do
		local b = Button(frame, format(L["SHARE_EXPORT_ROLE"], L[role.title] or role.key), 150)
		Place(b)
		b:SetScript("OnClick", function() UI.Export(role.key) end)
		widgets.roles[role.key] = b
	end
	local results = Button(frame, L["SHARE_EXPORT_RESULTS"], 150)
	Place(results)
	results:SetScript("OnClick", function() UI.ExportResults() end)
	widgets.results = results

	local boxLabel = Text(frame, "LABEL")
	boxLabel:SetPoint("TOPLEFT", rowStart, "BOTTOMLEFT", 0, -10)
	boxLabel:SetText(format(L["SHARE_BOX_LABEL"], GK.CopyPasteKeys()))
	widgets.boxLabel = boxLabel

	local boxFrame = GK.CreateFrame("Frame", nil, frame, "InsetFrameTemplate")
	boxFrame:SetSize(BOX_WIDTH, BOX_HEIGHT)
	boxFrame:SetPoint("TOPLEFT", boxLabel, "BOTTOMLEFT", 0, -6)
	boxFrame:SetPoint("RIGHT", frame, "RIGHT", -14, 0)
	if boxFrame.SetClipsChildren then boxFrame:SetClipsChildren(true) end
	widgets.boxFrame = boxFrame

	local innerWidth = BOX_WIDTH - SCROLL_LEFT - SCROLL_RIGHT
	local innerHeight = BOX_HEIGHT - SCROLL_Y * 2
	local scroll = GK.CreateFrame("ScrollFrame", nil, boxFrame, "UIPanelScrollFrameTemplate")
	scroll:SetSize(innerWidth, innerHeight)
	scroll:SetPoint("TOPLEFT", boxFrame, "TOPLEFT", SCROLL_LEFT, -SCROLL_Y)
	scroll:SetPoint("BOTTOMRIGHT", boxFrame, "BOTTOMRIGHT", -SCROLL_RIGHT, SCROLL_Y)
	widgets.scroll = scroll

	local box = CreateFrame("EditBox", nil, scroll)
	box:SetSize(innerWidth, innerHeight)
	box:SetMultiLine(true)
	box:SetMaxLetters(0)
	box:SetAutoFocus(false)
	GK.Style.Apply(box, "INPUT")
	if box.SetJustifyH then box:SetJustifyH("LEFT") end
	box:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
	box:SetScript("OnTextChanged", function()
		if scroll.UpdateScrollChildRect then scroll:UpdateScrollChildRect() end
	end)
	scroll:SetScrollChild(box)
	scroll:SetScript("OnSizeChanged", function(_, width)
		if type(width) == "number" and width > 0 then box:SetWidth(width) end
	end)
	local function FocusBox() box:SetFocus() end
	boxFrame:EnableMouse(true)
	boxFrame:SetScript("OnMouseDown", FocusBox)
	scroll:EnableMouse(true)
	scroll:SetScript("OnMouseDown", FocusBox)
	widgets.box = box

	local import = Button(frame, L["SHARE_IMPORT"], 110)
	import:SetPoint("TOPLEFT", boxFrame, "BOTTOMLEFT", 0, -10)
	import:SetScript("OnClick", function() UI.Import() end)
	widgets.import = import

	local clear = Button(frame, L["SHARE_CLEAR"], 80)
	clear:SetPoint("LEFT", import, "RIGHT", 8, 0)
	clear:SetScript("OnClick", function()
		box:SetText("")
		if scroll.SetVerticalScroll then scroll:SetVerticalScroll(0) end
		widgets.result:SetText("")
	end)
	widgets.clear = clear

	local result = Text(frame)
	result:SetPoint("TOPLEFT", import, "BOTTOMLEFT", 0, -10)
	result:SetPoint("RIGHT", frame, "RIGHT", -14, 0)
	widgets.result = result

	local helpers = Text(frame, "HINT", "tip")
	helpers:SetPoint("TOPLEFT", result, "BOTTOMLEFT", 0, -12)
	helpers:SetPoint("RIGHT", frame, "RIGHT", -14, 0)
	widgets.helpers = helpers

	-- read when the page is shown, not when the panel is built at login: the rank's rights are the game's
	-- answer now, and a page nobody opens asks the game nothing
	frame:SetScript("OnShow", UI.Refresh)
end

function UI.Page()
	if not frame then Build() end
	return frame
end

function UI.Widgets()
	UI.Page()
	UI.Refresh()
	return widgets
end

function UI.Show()
	return GK.Settings.OpenTo("share")
end

-- The words: /gkeeper share opens the page; export <role> and export results make a string and open the
-- page with it; import opens the page to paste into; helper says or switches helper mode; helpers lists
-- the helpers whose results were taken in.
local function Words()
	local Register = GK.SlashCommands.Register
	Register("share", L["CMD_HELP_SHARE"], function() UI.Show() end)
	Register("import", L["CMD_HELP_IMPORT"], function() UI.Show() end)
	Register("export", L["CMD_HELP_EXPORT"], function(rest)
		local key = (rest or ""):lower():match("^%s*(%a+)")
		if not key then
			local names = {}
			for _, role in ipairs(GK.Share.Roles()) do names[#names + 1] = role.key end
			names[#names + 1] = "results"
			GK.Print(format(L["SHARE_EXPORT_USAGE"], table.concat(names, ", ")))
			return
		end
		UI.Show()
		local _, why
		if key == "results" then _, why = UI.ExportResults() else _, why = UI.Export(key) end
		if why then GK.Warn(why) end
	end)
	Register("helper", L["CMD_HELP_HELPER"], function(rest)
		local word = (rest or ""):lower():match("^%s*(%a+)")
		if word == "on" then GK.Helper.On() elseif word == "off" then GK.Helper.Off() end
		GK.Print(UI.ModeText())
		GK.Print(GK.Share.RightsText())
	end)
	Register("helpers", L["CMD_HELP_HELPERS"], function()
		local lines = UI.HelperLines()
		if #lines == 0 then GK.Print(L["SHARE_NO_HELPERS"]) return end
		for _, line in ipairs(lines) do GK.Print(line) end
	end)
end

local contributed = false

function UI:OnInit()
	if contributed then return end
	contributed = true
	GK.Settings.AddPage({ key = "share", label = "OPT_SECTION_SHARE", module = "ShareFrame", order = 120 })
	Words()
end
