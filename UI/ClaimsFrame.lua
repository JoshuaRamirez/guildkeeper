select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/ClaimsFrame.lua" -- stamp
-- ClaimsFrame.lua
-- Layer: UI. "Discord claims" (2.6.0): every member of the roster, and
-- whether somebody in the guild's Discord has said this character is theirs.
--
-- The guild lead, 2026-11-21: promotion to Acolyte needs "they have said who
-- their char is in the discord". This is the page to nudge people from:
-- the members who have not, first, then the ones whose Discord account has
-- left the server, then everybody claimed, with who claimed them and whether
-- as a main or an alt. The file's age is on the page, so an old file is seen
-- as old (Data/DiscordClaims.lua).

-- The guild lead's (capability "lead", 2026-12-21; a file of GuildKeeper_GM until then): its module is dormant, and
-- registers nothing, unless the lead setting is on (Data/Lead.lua).
local ADDON, GK = ...
local L = GK.L

local UI = GK.NewModule("ClaimsFrame", "lead")

local WIDTH, HEIGHT = 620, 560
local ROW_H = 22    -- a BODY row (GK.Style), with room for a 125%+ text size
local ROWS = 17

local frame, summary, rows, slider
local offset = 0
local shown = {}

local ORDER = { unclaimed = 0, left = 1, claimed = 2 }

--- The rows the page shows, in order: { name, rank, state, text }.
function UI.Rows(guildKey)
	local out = {}
	local s = GK.DiscordClaims.Summary(guildKey)
	for _, row in ipairs(s.rows) do
		local claim, record = row.claim, row.record
		local state, text
		if not claim then
			state, text = "unclaimed", L["CLAIMS_ROW_NONE"]
		elseif claim.inServer == false then
			state, text = "left", format(L["CLAIMS_ROW_LEFT"], claim.discordName or "?")
		else
			state = "claimed"
			text = format(claim.kind == "alt" and L["CLAIMS_ROW_ALT"] or L["CLAIMS_ROW_MAIN"], claim.discordName or "?")
		end
		out[#out + 1] = { name = record.fullName or record.name or "?", rank = record.rankName or "",
		                  rankIndex = record.rankIndex or 0, state = state, text = text }
	end
	table.sort(out, function(a, b)
		if ORDER[a.state] ~= ORDER[b.state] then return ORDER[a.state] < ORDER[b.state] end
		if a.rankIndex ~= b.rankIndex then return a.rankIndex > b.rankIndex end
		return a.name < b.name
	end)
	return out
end

local COLOUR = { unclaimed = { 1, 0.55, 0.3 }, left = { 0.75, 0.75, 0.75 }, claimed = { 0.6, 0.85, 1 } }

local function Paint()
	if not frame then return end
	summary:SetText(GK.DiscordClaims.Line())
	local overflow = math.max(0, #shown - ROWS)
	if offset > overflow then offset = overflow end
	slider:SetMinMaxValues(0, overflow)
	slider:SetShown(overflow > 0)
	for i = 1, ROWS do
		local r, item = rows[i], shown[offset + i]
		if item then
			r.name:SetText(item.name)
			r.rank:SetText(item.rank)
			r.state:SetText(item.text)
			r.state:SetTextColor(unpack(COLOUR[item.state]))
			r:Show()
		else
			r:Hide()
		end
	end
end

function UI.Update()
	if not frame or not frame:IsVisible() then return end
	shown = UI.Rows()
	Paint()
end

local function Build()
	frame = GK.CanvasPage("GuildKeeperClaimsFrame", WIDTH, HEIGHT, L["OPT_SECTION_CLAIMS"])

	local intro = GK.Style.Text(frame, "BODY", L["CLAIMS_INTRO"])
	intro:SetPoint("TOPLEFT", frame, "TOPLEFT", 14, frame.contentTop)
	intro:SetWidth(WIDTH - 28)

	summary = GK.Style.Text(frame, "LABEL")
	summary:SetPoint("TOPLEFT", intro, "BOTTOMLEFT", 0, -8)
	summary:SetWidth(WIDTH - 28)
	summary:SetJustifyH("LEFT")

	local area = CreateFrame("Frame", nil, frame)
	area:SetPoint("TOPLEFT", summary, "BOTTOMLEFT", 0, -10)
	area:SetSize(WIDTH - 40, ROWS * ROW_H)

	rows = {}
	for i = 1, ROWS do
		---@type table
		local r = CreateFrame("Frame", nil, area)
		r:SetSize(WIDTH - 60, ROW_H)
		r:SetPoint("TOPLEFT", area, "TOPLEFT", 0, -(i - 1) * ROW_H)
		local function Cell(x, w, role)
			local fs = GK.Style.Text(r, role, nil, nil, "ARTWORK")
			fs:SetPoint("LEFT", r, "LEFT", x, 0)
			fs:SetWidth(w)
			fs:SetWordWrap(false)
			return fs
		end
		r.name = Cell(0, 170, "BODY")
		r.rank = Cell(174, 96, "LABEL")
		r.state = Cell(274, 290, "BODY")
		rows[i] = r
	end

	slider = GK.CreateFrame("Slider", nil, area, "UIPanelScrollBarTemplate")
	slider:SetScript("OnValueChanged", nil)
	slider:SetPoint("TOPRIGHT", area, "TOPRIGHT", 16, -16)
	slider:SetPoint("BOTTOMRIGHT", area, "BOTTOMRIGHT", 16, 16)
	slider:SetMinMaxValues(0, 0)
	slider:SetValueStep(1)
	slider:SetObeyStepOnDrag(true)
	slider:SetValue(0)
	slider:SetScript("OnValueChanged", function(_, value)
		offset = math.floor(value + 0.5)
		Paint()
	end)
	area:EnableMouseWheel(true)
	area:SetScript("OnMouseWheel", function(_, delta) slider:SetValue(slider:GetValue() - delta) end)

	frame:SetScript("OnShow", UI.Update)
end

function UI.Page()
	if not frame then Build() end
	return frame
end

function UI.Show()
	return GK.Settings.OpenTo("claims")
end

function UI:OnEnable()
	-- The page is built when the panel first shows it (round 19), not at login.
	GK.On("GUILD_ROSTER_UPDATE", function() UI.Update() end)
end
