select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/StatsFrame.lua" -- stamp
-- StatsFrame.lua
-- Layer: UI. The window that draws what StatsView decided.
--
-- SEPARATE from anything on the recruiting path, and that is a deliberate
-- trade. §7.1 wants a fast path: one large button in a fixed position that the
-- player's hand returns to hundreds of times a session, which is now the ticker
-- bar. Putting review numbers next to it would tax the grind to serve the
-- review. Reviewing is something you do between sessions; grinding is what you
-- do during one -- so this lives in the options panel, where you already are
-- when you are not recruiting.
--
-- The pool-over-a-slider pattern is used here rather than ScrollBox because
-- ScrollBox is the modern API and also the one most likely to be restructured.
-- A fixed pool of rows over a plain slider is older, duller and stable. (The
-- pattern was first written in the main window, which no longer exists.)
--
-- No judgements live here. Which rows exist, in what order, and whether a rate
-- has enough sample behind it to be worth printing are all StatsView's, and
-- are asserted without a client.

local _, GK = ...
local L = GK.L

local UI = GK.NewModule("StatsFrame", "recruiting")

-- Standard-size text needs a taller line than the Small variants did, and the
-- settings canvas is wider than the window this used to be.
-- A line holds a SECTION_HEADER (GameFontHighlightLarge) as well as a BODY row (GK.Style), with room for a
-- 125%+ text size. How many lines show is measured from the list's height, never declared: the page has the
-- game's title over it now, and a fixed count drew rows under the list's bottom edge.
local LINE_HEIGHT = 24
local MAX_LINES = 30
local FALLBACK_LINES = 18
local WIDTH, HEIGHT = 620, 560

local frame, list, lines, slider
local offset = 0
local visibleLines = FALLBACK_LINES

local Style = GK.Style

-- ---------------------------------------------------------------------------
-- Lines
-- ---------------------------------------------------------------------------

local function CreateLine(parent, index)
	local line = CreateFrame("Frame", nil, parent)
	line:SetHeight(LINE_HEIGHT)
	line:SetPoint("TOPLEFT", parent, "TOPLEFT", 8, -(6 + (index - 1) * LINE_HEIGHT))
	line:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -24, -(6 + (index - 1) * LINE_HEIGHT))

	line.left = Style.Text(line, "BODY")
	line.left:SetPoint("LEFT", line, "LEFT", 0, 0)
	line.left:SetJustifyH("LEFT")

	line.right = Style.Text(line, "BODY")
	line.right:SetPoint("RIGHT", line, "RIGHT", 0, 0)
	line.right:SetJustifyH("RIGHT")

	-- The label yields to the value rather than overlapping it. A truncated
	-- template is still recognisable; a count with a word through it is not.
	line.left:SetPoint("RIGHT", line.right, "LEFT", -8, 0)
	line.left:SetWordWrap(false)

	return line
end

local function Paint(line, row)
	if not row then
		line:Hide()
		return
	end

	line:Show()

	if row.kind == GK.StatsView.BLANK then
		line.left:SetText("")
		line.right:SetText("")
		return
	end

	-- The roles (GK.Style): a heading as the Tracking page heads its sections, a note (an empty state) muted,
	-- a row in BODY, and a row for something that no longer exists muted.
	if row.kind == GK.StatsView.HEADER then
		Style.Apply(line.left, "SECTION_HEADER")
		line.left:SetText(row.text or "")
		line.right:SetText("")
		return
	end

	if row.kind == GK.StatsView.NOTE then
		Style.Apply(line.left, "MUTED")
		line.left:SetText(row.text or "")
		line.right:SetText("")
		return
	end

	local role = row.dim and "MUTED" or "BODY"
	Style.Apply(line.left, role)
	Style.Apply(line.right, role)
	line.left:SetText(row.left or "")
	line.right:SetText(row.right or "")
end

-- ---------------------------------------------------------------------------
-- Refresh
-- ---------------------------------------------------------------------------

local rendered = {}

--- How many lines fit the list as it is drawn now; the fallback where nothing can be measured.
local function Fit()
	local h = list and list.GetHeight and list:GetHeight() or 0
	if type(h) ~= "number" or h < LINE_HEIGHT * 2 then return FALLBACK_LINES end
	return math.max(1, math.min(MAX_LINES, math.floor((h - 12) / LINE_HEIGHT)))
end

local function UpdateLines()
	for i = 1, MAX_LINES do
		if i <= visibleLines then Paint(lines[i], rendered[i + offset]) else lines[i]:Hide() end
	end
end

local function Visible()
	-- IsVisible, not IsShown. This page lives inside the settings panel, and
	-- closing the panel hides the PANEL: the page keeps IsShown() true, so an
	-- IsShown guard rebuilt the whole stats view (a pass over every ledger
	-- entry) on every Notify for the rest of the session once the page had been
	-- opened once. OnShow still fires when the panel brings it back.
	return frame ~= nil and frame:IsVisible() == true
end

--- Fits the rows already computed to the list as it is now. All that a new size needs: the figures are the same.
local function Lay()
	if not Visible() then return end
	visibleLines = Fit()

	local overflow = math.max(0, #rendered - visibleLines)
	slider:SetMinMaxValues(0, overflow)
	if offset > overflow then offset = overflow end
	slider:SetValue(offset)
	if overflow > 0 then slider:Show() else slider:Hide() end

	UpdateLines()
end

local function Refresh()
	if not Visible() then return end
	rendered = GK.StatsView.Rows()
	Lay()
end

UI.Refresh = Refresh

-- ---------------------------------------------------------------------------
-- Construction
-- ---------------------------------------------------------------------------

local function Build()
	frame = GK.CanvasPage("GuildKeeperStatsFrame", WIDTH, HEIGHT, L["OPT_SECTION_RESULTS"])

	list = GK.CreateFrame("Frame", nil, frame, "InsetFrameTemplate")
	list:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, frame.contentTop)
	list:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -10, 14)

	lines = {}
	for i = 1, MAX_LINES do
		lines[i] = CreateLine(list, i)
	end

	slider = GK.CreateFrame("Slider", nil, list, "UIPanelScrollBarTemplate")
	-- The template's own OnValueChanged calls GetParent():SetVerticalScroll, which only a ScrollFrame has.
	slider:SetScript("OnValueChanged", nil)
	slider:SetPoint("TOPRIGHT", list, "TOPRIGHT", -3, -18)
	slider:SetPoint("BOTTOMRIGHT", list, "BOTTOMRIGHT", -3, 18)
	slider:SetMinMaxValues(0, 0)
	slider:SetValueStep(1)
	slider:SetObeyStepOnDrag(true)
	slider:SetValue(0)
	slider:SetScript("OnValueChanged", function(_, value)
		offset = math.floor(value + 0.5)
		UpdateLines()
	end)

	list:EnableMouseWheel(true)
	list:SetScript("OnMouseWheel", function(_, delta)
		slider:SetValue(slider:GetValue() - delta)
	end)

	frame:SetScript("OnShow", Refresh)
	frame:SetScript("OnSizeChanged", Lay)
end

-- ---------------------------------------------------------------------------
-- Visibility
-- ---------------------------------------------------------------------------

--- The frame the settings panel hosts, built on first ask.
---
--- Built here rather than in OnEnable because the panel registers pages during
--- ITS OnEnable, and module phase order is the .toc's business, not a thing to
--- depend on: whichever runs first, the page exists when it is asked for.
function UI.Page()
	if not frame then Build() end
	return frame
end

--- Brings this page up in the settings panel.
---
--- It is not a window any more, so there is nothing to toggle: opening the
--- panel to a page that is already open is the same page. Kept under the old
--- names because the minimap button, the slash commands and the buttons in the
--- other sections all say "show me this", and none of them should have to know
--- where it now lives.
function UI.Show()
	return GK.Settings.OpenTo("results")
end

UI.Toggle = UI.Show

function UI.IsShown()
	return frame ~= nil and frame:IsShown() == true
end

-- ---------------------------------------------------------------------------
-- Lifecycle
-- ---------------------------------------------------------------------------

function UI:OnEnable()
	-- Not gated on a setting any more. These are pages of the options panel,
	-- and a page that exists only when a checkbox is ticked is a page nobody
	-- can find in order to untick it. The gate was `ui.mainWindow`, which went
	-- away with the window it named.

	-- The page is built when the panel first shows it (round 19), not at login.

	-- Subscribed, but the refresh is cheap only because it returns immediately
	-- when hidden. A stats window left open during a grind should stay live --
	-- that is half of what "is recruiting working at all" means.
	GK.Bus.Subscribe("changed", Refresh)
end
