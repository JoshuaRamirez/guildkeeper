select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/SyncLogFrame.lua" -- stamp
-- SyncLogFrame.lua
-- Layer: UI. The Sync log page (9 Dec 2026): what the sync sent, heard and dropped, and why, in the game. The guild
-- lead, 19:33: "i'd like to see some logs on the sync feature", "in the game i mean".
--
-- Top to bottom: the "Keep logging" box (the log is made only while it is ticked or this page is open), the peer
-- table (each guildmate whose GuildKeeper was heard: version, when, messages in and out, and "update to sync" when the
-- two speak different protocols), three filters (peer, topic, outcome), then the log itself in a box whose text can be
-- selected; Copy selects all of it for pasting. Everything it reads is Core/SyncLog.lua's.

local _, GK = ...
local L = GK.L

local UI = GK.NewModule("SyncLogFrame")

local WIDTH, HEIGHT = 620, 610
local CHECK_SIZE = 24
local PEER_LINES = 6   -- peer rows shown at the top; the rest are counted

local frame, widgets

local function Width(fs)
	return fs and fs.GetStringWidth and tonumber(fs:GetStringWidth()) or 0
end

local function Button(parent, label, onClick)
	local b = GK.CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
	b:SetHeight(22)
	b:SetText(label)
	local fs = b.GetFontString and b:GetFontString()
	b:SetWidth(math.max(80, math.ceil(Width(fs) + 22)))
	b:SetScript("OnClick", onClick)
	return b
end

local function Log() return GK.SyncLog.live end

--- The peer table's lines as the page shows them: PEER_LINES rows, then how many more.
function UI.PeerText()
	local lines = GK.SyncLog.PeerLines(Log())
	if #lines > PEER_LINES then
		local more = #lines - PEER_LINES
		for i = #lines, PEER_LINES + 1, -1 do lines[i] = nil end
		lines[#lines + 1] = string.format(L["SYNCLOG_PEERS_MORE"], more)
	end
	return table.concat(lines, "\n")
end

--- The filters as typed: peer, topic, outcome (lower case, trimmed).
function UI.Filters()
	if not widgets then return "", "", "" end
	local function Read(box)
		local text = box and box.GetText and box:GetText() or ""
		return (GK.Text.Lower(text):gsub("^%s+", ""):gsub("%s+$", ""))
	end
	return Read(widgets.peer), Read(widgets.topic), Read(widgets.outcome)
end

--- Redraws the page: the box, the peer table, the log through the filters and the count.
function UI.Refresh()
	if not widgets then return end
	local log = Log()
	widgets.keep:SetChecked(log.keep)
	widgets.peers:SetText(UI.PeerText())
	local text, shown = GK.SyncLog.Text(log, UI.Filters())
	widgets.box:SetText(text ~= "" and text or L["SYNCLOG_EMPTY"])
	widgets.count:SetText(string.format(L["SYNCLOG_COUNT"], shown, log.count, GK.SyncLog.MAX))
	if widgets.scroll.UpdateScrollChildRect then widgets.scroll:UpdateScrollChildRect() end
end

--- Selects the whole log in its box, ready to copy.
function UI.Copy()
	if not widgets then return end
	UI.Refresh()
	widgets.box:SetFocus()
	widgets.box:HighlightText()
	widgets.result:SetText(string.format(L["SYNCLOG_COPY_HINT"], (GK.CopyPasteKeys())))
end

local function FilterBox(parent, labelKey, x, anchor)
	local label = GK.Style.Text(parent, "LABEL", L[labelKey], nil, "ARTWORK")
	label:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", x, -8)
	local box = GK.CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
	GK.Style.Apply(box, "INPUT")
	box:SetAutoFocus(false)
	box:SetSize(130, 22)
	box:SetPoint("TOPLEFT", label, "BOTTOMLEFT", 4, -2)
	box:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
	box:SetScript("OnEnterPressed", function(self) self:ClearFocus() UI.Refresh() end)
	box:SetScript("OnTextChanged", function() UI.Refresh() end)
	return box, label
end

local function Build()
	frame = GK.CanvasPage("GuildKeeperSyncLog", WIDTH, HEIGHT, L["OPT_SECTION_SYNCLOG"])
	widgets = { frame = frame }

	local intro = GK.Style.Text(frame, "BODY", nil, nil, "ARTWORK")
	intro:SetPoint("TOPLEFT", frame, "TOPLEFT", 14, frame.contentTop)
	intro:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -14, frame.contentTop)
	intro:SetJustifyH("LEFT")
	if intro.SetWordWrap then intro:SetWordWrap(true) end
	intro:SetText(L["SYNCLOG_INTRO"])
	widgets.intro = intro

	local keep = GK.CreateFrame("CheckButton", nil, frame, "UICheckButtonTemplate")
	keep:SetSize(CHECK_SIZE, CHECK_SIZE)
	keep:SetPoint("TOPLEFT", intro, "BOTTOMLEFT", -4, -6)
	local keepText = keep.Text
	if keepText then GK.Style.Apply(keepText, "LABEL") else keepText = GK.Style.Text(keep, "LABEL", nil, nil, "ARTWORK") end
	keepText:ClearAllPoints()
	keepText:SetPoint("LEFT", keep, "RIGHT", 2, 0)
	keepText:SetText(L["SYNCLOG_KEEP"])
	keep.label = keepText
	keep:SetScript("OnClick", function(self) GK.SyncLog.SetKeep(self:GetChecked() and true or false) UI.Refresh() end)
	widgets.keep = keep

	local peersHead = GK.Style.Text(frame, "LABEL", L["SYNCLOG_PEERS"], nil, "ARTWORK")
	peersHead:SetPoint("TOPLEFT", keep, "BOTTOMLEFT", 4, -6)
	widgets.peersHead = peersHead
	local peers = GK.Style.Text(frame, "HINT", nil, "tip", "ARTWORK")
	peers:SetPoint("TOPLEFT", peersHead, "BOTTOMLEFT", 0, -2)
	peers:SetPoint("RIGHT", frame, "RIGHT", -14, 0)
	peers:SetJustifyH("LEFT")
	peers:SetJustifyV("TOP")
	peers:SetHeight(14 * (PEER_LINES + 1))
	widgets.peers = peers

	widgets.peer, widgets.peerLabel = FilterBox(frame, "SYNCLOG_F_PEER", 0, peers)
	widgets.topic, widgets.topicLabel = FilterBox(frame, "SYNCLOG_F_TOPIC", 150, peers)
	widgets.outcome, widgets.outcomeLabel = FilterBox(frame, "SYNCLOG_F_OUTCOME", 300, peers)

	local copy = Button(frame, L["SYNCLOG_COPY"], function() UI.Copy() end)
	copy:SetPoint("LEFT", widgets.outcome, "RIGHT", 12, 0)
	widgets.copy = copy

	local count = GK.Style.Text(frame, "HINT", nil, nil, "ARTWORK")
	count:SetPoint("TOPLEFT", widgets.peer, "BOTTOMLEFT", -4, -6)
	count:SetPoint("RIGHT", frame, "RIGHT", -14, 0)
	count:SetJustifyH("LEFT")
	widgets.count = count

	local boxFrame = GK.CreateFrame("Frame", nil, frame, "InsetFrameTemplate")
	boxFrame:SetPoint("TOPLEFT", count, "BOTTOMLEFT", 0, -4)
	boxFrame:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -14, 40)
	if boxFrame.SetClipsChildren then boxFrame:SetClipsChildren(true) end
	widgets.boxFrame = boxFrame

	local scroll = GK.CreateFrame("ScrollFrame", nil, boxFrame, "UIPanelScrollFrameTemplate")
	scroll:SetPoint("TOPLEFT", boxFrame, "TOPLEFT", 8, -8)
	scroll:SetPoint("BOTTOMRIGHT", boxFrame, "BOTTOMRIGHT", -26, 8)
	widgets.scroll = scroll

	local box = CreateFrame("EditBox", nil, scroll)
	box:SetSize(WIDTH - 28 - 34, 100)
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
	widgets.box = box

	local clear = Button(frame, L["SYNCLOG_CLEAR"], function() Log().Clear() UI.Refresh() end)
	clear:SetPoint("TOPLEFT", boxFrame, "BOTTOMLEFT", 0, -8)
	widgets.clear = clear

	local result = GK.Style.Text(frame, "HINT", nil, "tip", "ARTWORK")
	result:SetPoint("LEFT", clear, "RIGHT", 10, 0)
	result:SetPoint("RIGHT", frame, "RIGHT", -14, 0)
	result:SetJustifyH("LEFT")
	widgets.result = result

	-- open: the log is made while the page is shown, and redrawn as the sync changes
	frame:SetScript("OnShow", function() GK.SyncLog.SetViewing(true) UI.Refresh() end)
	frame:SetScript("OnHide", function() GK.SyncLog.SetViewing(false) end)
	-- not while the cursor is in the box: new text drops the selection he is about to copy
	GK.Bus.Subscribe("changed", function() if frame:IsVisible() and not widgets.box:HasFocus() then UI.Refresh() end end)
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
	return GK.Settings.OpenTo("synclog")
end

local contributed = false

function UI:OnInit()
	if contributed then return end
	contributed = true
	GK.Settings.AddPage({ key = "synclog", label = "OPT_SECTION_SYNCLOG", module = "SyncLogFrame", order = 126 })
end
