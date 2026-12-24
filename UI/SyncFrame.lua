select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/SyncFrame.lua" -- stamp
-- SyncFrame.lua
-- Layer: UI. The Sync page (3.2.0): what the courier sync (Core/Courier.lua, Core/SyncCatalog.lua) shares with
-- guildmates, one checkbox per thing. The guild lead, 2026-12-04: "higher ranks push settings to lower ranks if that
-- checkbox is checked for that addons feature in a screen full of those types of checkboxes of settings to sync, like
-- a sync screen", and "i cant clutter peoples stuff up".
--
-- So the page says plainly what goes where and lets each player choose: a Sync box per dataset (on by default), and
-- per settings feature a Push box (on by default for the guild master, off for every other rank until they tick it;
-- the line under it says when it went out and who took it) and a Take box (on: a push from a
-- higher rank is taken; a lower rank can never change anything here). The rows are made from the catalog, grouped by
-- addon, and remade when an addon registers more (the bus topic "sync"). Everything the boxes switch is in
-- Core/SyncCatalog.lua; this page only shows and passes the ticks.

local _, GK = ...
local L = GK.L

local UI = GK.NewModule("SyncFrame")

local WIDTH, HEIGHT = 620, 610
local CHECK_SIZE = 24
local SCROLL_LEFT, SCROLL_RIGHT, SCROLL_Y = 8, 26, 8
local BODY_WIDTH = WIDTH - 28 - SCROLL_LEFT - SCROLL_RIGHT
local FOOT_HEIGHT = 64        -- the Carry box and the Sync now button, under the list
local ROW_GAP = 6

local frame, widgets

local function Text(parent, role, tint)
	local fs = GK.Style.Text(parent, role or "BODY", nil, tint)
	fs:SetWordWrap(true)
	if fs.SetJustifyH then fs:SetJustifyH("LEFT") end
	return fs
end

local function Width(fs)
	return fs and fs.GetStringWidth and tonumber(fs:GetStringWidth()) or 0
end

local function Height(fs, fallback)
	local h = fs and fs.GetStringHeight and tonumber(fs:GetStringHeight()) or 0
	return h > 0 and h or (fallback or 12)
end

local function Tip(widget, title, body)
	widget:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetText(title)
		GameTooltip:AddLine(body, 1, 1, 1, true)
		GameTooltip:Show()
	end)
	widget:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

--- A checkbox with its word beside it (the UICheckButtonTemplate pattern of UI/ChatFrame.lua): `set(on)` on a click.
local function Checkbox(parent, label, tip, set)
	local b = GK.CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
	b:SetSize(CHECK_SIZE, CHECK_SIZE)
	local text = b.Text
	if text then
		GK.Style.Apply(text, "LABEL")
	else
		text = GK.Style.Text(b, "LABEL", nil, nil, "ARTWORK")
	end
	text:ClearAllPoints()
	text:SetPoint("LEFT", b, "RIGHT", 2, 0)
	text:SetText(label)
	b.label = text
	if b.SetHitRectInsets then b:SetHitRectInsets(0, -(Width(text) + 4), 0, 0) end
	b:SetScript("OnClick", function(self) set(self:GetChecked() and true or false) end)
	if tip then Tip(b, label, tip) end
	return b
end

-- ---------------------------------------------------------------------------
-- What the page says
-- ---------------------------------------------------------------------------

--- My rank, as the roster gives it: "Officer (1)", or nil when the roster does not know me yet.
function UI.RankText()
	local me = GK.Share and GK.Share.Me and GK.Share.Me()
	local m = me and GK.Net and GK.Net.Member and GK.Net.Member(me)
	if not m then return nil end
	return format(L["SYNC_RANK"], tostring(m.rankName or "?"), tonumber(m.rankIndex) or -1)
end

--- The records here over every registered dataset.
function UI.RecordCount()
	local n = 0
	for _, spec in ipairs(GK.Sync.catalog.Topics()) do
		if spec.kind == "data" then n = n + GK.Sync.Count(spec.id) end
	end
	return n
end

--- The page's status lines (also what /gkeeper sync status prints): my rank, then whether the sync runs.
function UI.StatusLines()
	local lines = { UI.RankText() or L["SYNC_RANK_UNKNOWN"] }
	local status = GK.Sync.Status()
	if not status then
		lines[2] = format(L["SYNC_STATUS_OFF"], GK.Diagnostics.CourierWhyOff())
		return lines
	end
	local c = status.courier
	local peers = 0
	for _ in pairs(c.peers or {}) do peers = peers + 1 end
	lines[2] = format(L["SYNC_STATUS_ON"], peers, UI.RecordCount(), c.pending or 0, c.relays or 0)
	lines[3] = UI.AsksLine(c.asks)
	return lines
end

--- What the confirmations cost this session: the records asked about and the messages it took, those that came from
--- their writer first, and what was answered for others. Nil before there were any.
function UI.AsksLine(a)
	if not a or a.records + a.spared + a.answered == 0 then return nil end
	return format(L["SYNC_ASKS"], a.records, a.frames, a.records / math.max(1, a.sent), a.spared, a.answered, a.answers)
end

--- The size of each setup I push against the limit, for /gkeeper sync status, or nil when I push none.
function UI.SetupSizes()
	local live = GK.Sync.Live()
	local parts = {}
	for _, spec in ipairs(GK.Sync.catalog.Features()) do
		local size = spec.group == "setup" and live and live.sizes and live.sizes[spec.id]
		if size then parts[#parts + 1] = format(L["SYNC_SETUP_SIZE"], GK.Sync.Title(spec), size) end
	end
	if #parts == 0 then return nil end
	return format(L["SYNC_SETUP_SIZES"], GK.Courier.SETUP_MAX, table.concat(parts, "; "))
end

--- A data row's second line: its records and how many guildmates have it, and who may see it.
function UI.DataDetail(spec)
	local parts = { format(L["SYNC_DATA_DETAIL"], GK.Sync.Count(spec.id), GK.Sync.PeersWith(spec.id)) }
	if spec.trust == "trusted" then parts[#parts + 1] = L["SYNC_OFFICERS_ONLY"] end
	if spec.private then parts[#parts + 1] = L["SYNC_PRIVATE"] end
	return table.concat(parts, ", ")
end

UI.PUSH_NAMES = 3   -- names a push's line lists before it only counts

--- What became of my push of a feature: when it went out and who took it, or nil when I have none out.
function UI.PushLine(spec)
	local report = GK.Sync.PushReport and GK.Sync.PushReport(spec.id)
	if not report then return nil end
	if report.tooLarge then return format(L["SYNC_PUSH_TOO_LARGE"], report.tooLarge, GK.Courier.SETUP_MAX) end
	local when = report.at and date("%Y-%m-%d %H:%M", report.at) or "?"
	if report.took == 0 then return format(L["SYNC_PUSHED_NONE"], when) end
	local names = {}
	for i = 1, math.min(#report.names, UI.PUSH_NAMES) do names[i] = report.names[i] end
	local list = table.concat(names, ", ")
	if #report.names > UI.PUSH_NAMES then list = format(L["SYNC_PUSHED_MORE"], list, #report.names - UI.PUSH_NAMES) end
	return format(L["SYNC_PUSHED_TOOK"], when, report.took, list)
end

--- Per setting I push: who has taken it, and who has not and why, for /gkeeper sync status and /gk diag.
function UI.PushLines()
	local lines = {}
	for _, spec in ipairs(GK.Sync.catalog.Features()) do
		local report = GK.Sync.PushReport and GK.Sync.PushReport(spec.id)
		if report then
			lines[#lines + 1] = GK.Sync.Title(spec) .. ": " .. UI.PushLine(spec)
			local by, order = {}, {}
			for _, e in ipairs(report.others or {}) do
				if not by[e.why] then
					by[e.why] = {}
					order[#order + 1] = e.why
				end
				table.insert(by[e.why], e.name)
			end
			table.sort(order)
			for _, why in ipairs(order) do
				local text = rawget(L, "SYNC_NOT_" .. why:upper()) or L["SYNC_NOT_REFUSED"]
				lines[#lines + 1] = "   " .. format(text, table.concat(by[why], ", "))
			end
		end
	end
	return lines
end

--- A settings row's second line: what became of my push, then who its settings were last taken from, or that a
--- push waits on the Take box.
function UI.FeatureDetail(spec)
	local live = GK.Sync.Live()
	if not live then return "" end
	local parts = {}
	parts[#parts + 1] = UI.PushLine(spec)
	-- below the guild master, a feature holding the trusted ranks says whose they are: a push from here leaves them
	-- out, and a push from anyone but the guild master is not taken for them (9 Dec 2026, Core/SyncCatalog.lua GM_ONLY)
	if spec.gmOnlyNote and live.MyRank and live.MyRank() ~= 0 then parts[#parts + 1] = L["SYNC_GM_ONLY"] end
	local from = live.state and live.state.appliedFrom and live.state.appliedFrom[spec.id]
	local held = not GK.Sync.TakeOn(spec.id) and live.Winner and live.Winner(spec.id)
	if held then
		parts[#parts + 1] = format(L["SYNC_HELD"], tostring(held.o))
	elseif from then
		parts[#parts + 1] = format(L["SYNC_TAKEN_FROM"], tostring(from))
	end
	return table.concat(parts, " ")
end

--- The rows, from the catalog: per addon (GuildKeeper first, then in the order they joined) a header, its datasets
--- and its settings features. { kind = "addon" | "data" | "feature", key, addon, spec }.
function UI.Rows()
	local addons, byAddon = {}, {}
	local function Group(name)
		local g = byAddon[name]
		if not g then
			g = { data = {}, features = {} }
			byAddon[name] = g
			if name == "GuildKeeper" then table.insert(addons, 1, name) else addons[#addons + 1] = name end
		end
		return g
	end
	for _, spec in ipairs(GK.Sync.catalog.Topics()) do
		if spec.kind == "data" then table.insert(Group(spec.addon).data, spec) end
	end
	for _, spec in ipairs(GK.Sync.catalog.Features()) do table.insert(Group(spec.addon).features, spec) end
	local rows = {}
	for _, name in ipairs(addons) do
		rows[#rows + 1] = { kind = "addon", key = "addon:" .. name, addon = name }
		for _, spec in ipairs(byAddon[name].data) do
			rows[#rows + 1] = { kind = "data", key = "data:" .. spec.id, addon = name, spec = spec }
		end
		for _, spec in ipairs(byAddon[name].features) do
			rows[#rows + 1] = { kind = "feature", key = "feature:" .. spec.id, addon = name, spec = spec }
		end
	end
	return rows
end

-- ---------------------------------------------------------------------------
-- The rows' widgets: made once per row key, placed again on every redraw
-- ---------------------------------------------------------------------------

local function MakeRow(row)
	local body = widgets.body
	local w = { kind = row.kind }
	if row.kind == "addon" then
		w.title = Text(body, "LABEL")
		return w
	end
	local id = row.spec.id
	if row.kind == "data" then
		w.sync = Checkbox(body, L["SYNC_BOX_SYNC"], L["SYNC_TIP_SYNC"], function(on) GK.Sync.SetData(id, on) end)
	else
		w.push = Checkbox(body, L["SYNC_BOX_PUSH"], L["SYNC_TIP_PUSH"], function(on) GK.Sync.SetPush(id, on) end)
		w.take = Checkbox(body, L["SYNC_BOX_TAKE"], L["SYNC_TIP_TAKE"], function(on) GK.Sync.SetTake(id, on) end)
	end
	w.title = Text(body, "BODY")
	w.detail = Text(body, "HINT", "tip")
	return w
end

local function Place(fs, x, y, width)
	fs:ClearAllPoints()
	fs:SetPoint("TOPLEFT", widgets.body, "TOPLEFT", x, -y)
	fs:SetWidth(width)
end

--- Where the titles start: after the Push and Take boxes and their words (the Sync box sits in the same column).
local function TitleX()
	local pushW, takeW, syncW = 40, 40, 40
	for _, w in pairs(widgets.rows) do
		if w.push then pushW, takeW = math.max(pushW, Width(w.push.label)), math.max(takeW, Width(w.take.label)) end
		if w.sync then syncW = math.max(syncW, Width(w.sync.label)) end
	end
	local featureX = 4 + CHECK_SIZE + 2 + pushW + 10 + CHECK_SIZE + 2 + takeW + 12
	return math.max(featureX, 4 + CHECK_SIZE + 2 + syncW + 12), 4 + CHECK_SIZE + 2 + pushW + 10
end

--- Remakes the list: one row per registered dataset and settings feature, the boxes as the switches stand.
function UI.Layout()
	if not widgets then return end
	local rows = UI.Rows()
	local seen = {}
	for _, row in ipairs(rows) do
		if not widgets.rows[row.key] then widgets.rows[row.key] = MakeRow(row) end
	end
	local titleX, takeX = TitleX()
	local titleW = BODY_WIDTH - titleX
	local y = 0
	for _, row in ipairs(rows) do
		local w = widgets.rows[row.key]
		seen[row.key] = true
		if row.kind == "addon" then
			Place(w.title, 0, y + (y > 0 and 4 or 0), BODY_WIDTH)
			w.title:SetText(row.addon)
			w.title:Show()
			y = y + (y > 0 and 4 or 0) + Height(w.title, 14) + ROW_GAP
		else
			local box = w.sync or w.push
			box:ClearAllPoints()
			box:SetPoint("TOPLEFT", widgets.body, "TOPLEFT", 4, -y)
			box:Show()
			if w.take then
				w.take:ClearAllPoints()
				w.take:SetPoint("TOPLEFT", widgets.body, "TOPLEFT", takeX, -y)
				w.take:Show()
				w.push:SetChecked(GK.Sync.PushOn(row.spec.id))
				w.take:SetChecked(GK.Sync.TakeOn(row.spec.id))
			else
				w.sync:SetChecked(GK.Sync.DataOn(row.spec.id))
			end
			Place(w.title, titleX, y + 4, titleW)
			w.title:SetText(GK.Sync.Title(row.spec))
			w.title:Show()
			local detail = row.kind == "data" and UI.DataDetail(row.spec) or UI.FeatureDetail(row.spec)
			w.detail:ClearAllPoints()
			w.detail:SetPoint("TOPLEFT", w.title, "BOTTOMLEFT", 0, -2)
			w.detail:SetWidth(titleW)
			w.detail:SetText(detail)
			w.detail:SetShown(detail ~= "")
			local textH = 4 + Height(w.title, 12) + (detail ~= "" and (2 + Height(w.detail, 10)) or 0)
			y = y + math.max(CHECK_SIZE, textH) + ROW_GAP
		end
		w.row = row
	end
	for key, w in pairs(widgets.rows) do
		if not seen[key] then
			for _, part in ipairs({ "sync", "push", "take", "title", "detail" }) do
				if w[part] then w[part]:Hide() end
			end
		end
	end
	widgets.order = rows
	widgets.body:SetHeight(math.max(10, y))
	if widgets.scroll.UpdateScrollChildRect then widgets.scroll:UpdateScrollChildRect() end
end

function UI.Refresh()
	if not widgets then return end
	local lines = UI.StatusLines()
	widgets.status:SetText(table.concat(lines, "\n"))
	-- as tall as its lines (one per fact, wrapped in German or Russian): the list below starts after the last
	widgets.status:SetHeight(Height(widgets.status))
	widgets.carry:SetChecked(GK.Sync.CarryOn())
	UI.Layout()
end

--- Sends now what a periodic round would: removals forgotten, changes stamped, pushes taken, a hello to the guild.
function UI.SyncNow()
	local live = GK.Sync.Live()
	if not live then
		if widgets then widgets.result:SetText(L["SYNC_NOW_OFF"]) end
		return false
	end
	-- a job of the runner, as a periodic round is (2026-12-09): the collection now also expires shared contacts by the
	-- thousand, so it goes in slices and waits out combat or PvP like every other courier job
	local function Now()
		if GK.Sync.Live() ~= live then return end
		live.Collect()
		live.Scan()
		live.ResolveSettings()
		live.Hello("GUILD")
		if widgets then UI.Refresh() end
	end
	if GK.Sync.Runner then GK.Sync.Runner().Add(Now, "sync-now") else Now() end
	if widgets then
		widgets.result:SetText(L["SYNC_NOW_DONE"])
		UI.Refresh()
	end
	return true
end

local function Build()
	frame = GK.CanvasPage("GuildKeeperSync", WIDTH, HEIGHT, L["OPT_SECTION_SYNC"])
	widgets = { frame = frame, rows = {} }

	local intro = Text(frame)
	intro:SetPoint("TOPLEFT", frame, "TOPLEFT", 14, frame.contentTop)
	intro:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -14, frame.contentTop)
	intro:SetText(L["SYNC_INTRO"])
	widgets.intro = intro

	local status = Text(frame, "HINT")
	status:SetPoint("TOPLEFT", intro, "BOTTOMLEFT", 0, -8)
	GK.Style.FillWidth(status, frame, 14)
	widgets.status = status

	-- the list fills what is left between the status lines and the foot
	local boxFrame = GK.CreateFrame("Frame", nil, frame, "InsetFrameTemplate")
	boxFrame:SetPoint("TOPLEFT", status, "BOTTOMLEFT", 0, -8)
	boxFrame:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -14, FOOT_HEIGHT)
	if boxFrame.SetClipsChildren then boxFrame:SetClipsChildren(true) end
	widgets.boxFrame = boxFrame

	local scroll = GK.CreateFrame("ScrollFrame", nil, boxFrame, "UIPanelScrollFrameTemplate")
	scroll:SetPoint("TOPLEFT", boxFrame, "TOPLEFT", SCROLL_LEFT, -SCROLL_Y)
	scroll:SetPoint("BOTTOMRIGHT", boxFrame, "BOTTOMRIGHT", -SCROLL_RIGHT, SCROLL_Y)
	widgets.scroll = scroll

	local body = CreateFrame("Frame", nil, scroll)
	body:SetSize(BODY_WIDTH, 10)
	scroll:SetScrollChild(body)
	widgets.body = body

	local carry = Checkbox(frame, L["SYNC_CARRY"], L["SYNC_CARRY_TIP"], function(on) GK.Sync.SetCarry(on) end)
	carry:SetPoint("TOPLEFT", boxFrame, "BOTTOMLEFT", 0, -6)
	widgets.carry = carry

	local now = GK.CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
	now:SetSize(110, 22)
	now:SetText(L["SYNC_NOW"])
	local fs = now.GetFontString and now:GetFontString()
	now:SetWidth(math.max(110, math.ceil(Width(fs) + 16)))
	now:SetPoint("TOPLEFT", carry, "BOTTOMLEFT", 0, -4)
	now:SetScript("OnClick", function() UI.SyncNow() end)
	widgets.now = now

	-- the sync log (2026-12-09): what was sent, heard and dropped, and why
	local showLog = GK.CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
	showLog:SetSize(110, 22)
	showLog:SetText(L["SYNCLOG_SHOW"])
	local logFs = showLog.GetFontString and showLog:GetFontString()
	showLog:SetWidth(math.max(110, math.ceil(Width(logFs) + 16)))
	showLog:SetPoint("LEFT", now, "RIGHT", 8, 0)
	showLog:SetScript("OnClick", function() if GK.SyncLogFrame then GK.SyncLogFrame.Show() end end)
	widgets.showLog = showLog

	local result = Text(frame, "HINT", "tip")
	result:SetPoint("LEFT", showLog, "RIGHT", 10, 0)
	result:SetPoint("RIGHT", frame, "RIGHT", -14, 0)
	widgets.result = result

	-- an addon that registers after the page was built gets its rows at once; other changes redraw a shown page
	GK.Bus.Subscribe("sync", function() UI.Refresh() end)
	GK.Bus.Subscribe("changed", function() if frame:IsVisible() then UI.Refresh() end end)   -- IsShown stays true in a closed panel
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
	return GK.Settings.OpenTo("sync")
end

-- The words: /gkeeper sync opens the page; sync status prints whether the sync runs and its counts.
local function Words()
	GK.SlashCommands.Register("sync", L["CMD_HELP_SYNC"], function(rest)
		local word = (rest or ""):lower():match("^%s*(%a+)")
		if word == "status" then
			for _, line in ipairs(UI.StatusLines()) do GK.Print(line) end
			local sizes = UI.SetupSizes()
			if sizes then GK.Print(sizes) end
			for _, line in ipairs(UI.PushLines()) do GK.Print("%s", line) end
			return
		end
		-- the sync log (2026-12-09): /gkeeper sync log opens it (log on / log off: the Keep logging box);
		-- /gkeeper sync peers prints the peer table
		if word == "log" then
			local switch = (rest or ""):lower():match("^%s*log%s+(%a+)")
			if switch == "on" or switch == "off" then
				GK.SyncLog.SetKeep(switch == "on")
				GK.Print(L[switch == "on" and "SYNCLOG_KEEP_ON" or "SYNCLOG_KEEP_OFF"])
				return
			end
			GK.SyncLogFrame.Show()
			return
		end
		if word == "peers" then
			GK.Print(L["SYNCLOG_PEERS"])
			for _, line in ipairs(GK.SyncLog.PeerLines(GK.SyncLog.live)) do GK.Print("  %s", line) end
			return
		end
		if word == "pin" or word == "unpin" then
			-- /gkeeper sync pin <feature> <setting>: that one setting is never overwritten by a push here
			local fid, path = (rest or ""):match("^%s*%a+%s+(%S+)%s+(%S+)")
			if not (fid and path and GK.Sync.catalog.Feature(fid)) then
				GK.Print(L["SYNC_PIN_USAGE"])
				return
			end
			GK.Sync.SetPin(fid, path, word == "pin")
			GK.Print(string.format(L[word == "pin" and "SYNC_PINNED" or "SYNC_UNPINNED"], path, fid))
			return
		end
		UI.Show()
	end)
end

local contributed = false

function UI:OnInit()
	if contributed then return end
	contributed = true
	GK.Settings.AddPage({ key = "sync", label = "OPT_SECTION_SYNC", module = "SyncFrame", order = 125 })
	Words()
end
