select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/KickQueueFrame.lua" -- stamp
-- KickQueueFrame.lua
-- Layer: UI. The Kick Queue and Kick Log sub-tabs mounted inside Remove Members (`GuildKeeperRemove`),
-- plus row and Blizzard Communities guild-roster right-click menus (task:wow-kick-queue).

local _, GK = ...
local L = GK.L

local UI = GK.NewModule("KickQueueFrame", "kick")

local WIDTH = 708
local ROW_H = 20
UI.CONFIRM_SECONDS = 8

local qWidgets, lWidgets
local queueView, logView
local currentState = nil
local selectedName = nil
local enabled = false
local modifyMenuRegistered = false
local busHandler, rosterHandler, regenHandler

local QUEUE_COLUMNS = {
	{ key = "pos",    label = "PLACE_HEADER",      x = 8,   w = 34,  role = "LABEL" },
	{ key = "name",   label = "DEMOTE_COL_NAME",   x = 46,  w = 134, role = "BODY" },
	{ key = "rank",   label = "DEMOTE_COL_RANK",   x = 184, w = 94,  role = "LABEL" },
	{ key = "by",     label = "EXEMPT_COL_BY",     x = 282, w = 110, role = "BODY" },
	{ key = "added",  label = "EXEMPT_COL_ADDED",  x = 396, w = 94,  role = "BODY" },
	{ key = "reason", label = "EXEMPT_COL_REASON", x = 494, w = 166, role = "BODY" },
}

local LOG_COLUMNS = {
	{ key = "when",   label = "KQ_LOG_COL_WHEN",   x = 8,   w = 124, role = "LABEL" },
	{ key = "name",   label = "KQ_LOG_COL_MEMBER", x = 136, w = 140, role = "BODY" },
	{ key = "by",     label = "KQ_LOG_COL_BY",     x = 280, w = 120, role = "BODY" },
	{ key = "reason", label = "EXEMPT_COL_REASON", x = 404, w = 256, role = "BODY" },
}

local function Fit(button, minWidth, pad)
	local fs = button.GetFontString and button:GetFontString()
	local w = fs and fs.GetUnboundedStringWidth and fs:GetUnboundedStringWidth() or 0
	if w <= 0 then w = fs and fs.GetStringWidth and fs:GetStringWidth() or 0 end
	local width = math.max(minWidth or 54, math.ceil(w + (pad or 22)))
	button:SetWidth(width)
	return width
end

local function Button(parent, text, width)
	local b = GK.CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
	b:SetSize(width or 80, GK.Style.LinesHeight(1, "LABEL", 22))
	b:SetText(text)
	local fs = b.GetFontString and b:GetFontString()
	if fs then GK.Style.Apply(fs, "LABEL") end
	return b
end

local function Box(name, parent, width, hintKey)
	local box = GK.CreateFrame("EditBox", name, parent, "InputBoxTemplate")
	box:SetSize(width, 20)
	box:SetAutoFocus(false)
	box:SetMaxLetters(GK.KickQueue.REASON_MAX)
	box.hint = GK.Style.Text(box, "HINT", L[hintKey], "muted", "ARTWORK")
	box.hint:SetPoint("LEFT", box, "LEFT", 2, 0)
	box.hint:SetPoint("RIGHT", box, "RIGHT", -2, 0)
	if box.hint.SetWordWrap then box.hint:SetWordWrap(false) end
	box:SetScript("OnTextChanged", function(self)
		self.hint:SetShown((self:GetText() or "") == "")
	end)
	box:SetScript("OnEscapePressed", box.ClearFocus)
	return box
end

local function AddTip(widget, key)
	widget:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:AddLine(L[key], 1, 1, 1, true)
		GameTooltip:Show()
	end)
	widget:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

local function QueueNameColor(row)
	if not row.inGuild then return 0.55, 0.55, 0.55 end
	if row.online then return 1, 1, 1 end
	return 0.80, 0.80, 0.80
end

local function QueueCellText(key)
	if key == "pos" then
		return function(r) return "#" .. tostring(r.pos) end
	elseif key == "name" then
		return function(r)
			if r.unconfirmed then return format(L["MEMBERS_UNCONFIRMED_ROW"], r.name) end
			return r.name
		end
	end
	return function(r) return r[key] or "" end
end

local function QueueRowTooltip(row, why)
	local lines = {
		{ format(L["KQ_TIP_HEAD"], row.pos or 0, row.name or "?"), 1, 0.82, 0 },
		{ format(L["KQ_TIP_RANK"], row.rank or "?"), 1, 1, 1 },
	}
	local qKey = row.source == "outside" and "KQ_TIP_OUTSIDE" or "KQ_TIP_QUEUED"
	lines[#lines + 1] = { format(L[qKey], row.by or "?", row.added or "?"), 0.75, 0.75, 0.75 }
	if row.reason and row.reason ~= "" then
		lines[#lines + 1] = { format(L["KICKLIST_TIP_REASON"], row.reason), 1, 1, 1 }
	end
	local code = why or row.cantWhy
	if code and L[code] then
		local warnC = GK.Style.TINTS.warn
		lines[#lines + 1] = { format(L["REMOVE_CANT"], L[code]), warnC[1], warnC[2], warnC[3] }
	end
	return lines
end

local function LogRowTooltip(rec)
	local lines = {
		{ rec.name or "?", 1, 0.82, 0 },
		{ format(L["KQ_LOG_TIP_KICKED"], rec.by or "?", rec.when or "?"), 1, 1, 1 },
	}
	if rec.queuedBy or rec.queuedAt then
		local qDay = type(rec.queuedAt) == "number" and date("%Y-%m-%d", rec.queuedAt) or "?"
		local qKey = rec.source == "outside" and "KQ_LOG_TIP_QUEUED_OUTSIDE" or "KQ_LOG_TIP_QUEUED"
		lines[#lines + 1] = { format(L[qKey], rec.queuedBy or "?", qDay), 0.75, 0.75, 0.75 }
	end
	local reasonText = (rec.reason and rec.reason ~= "") and rec.reason or L["KQ_NO_REASON"]
	lines[#lines + 1] = { format(L["KICKLIST_TIP_REASON"], reasonText), 0.85, 0.85, 0.85 }
	return lines
end

local function RequestRoster()
	GK.API.GuildRoster()
end

-- ---------------------------------------------------------------------------
-- Context menus (in-addon rows + Blizzard Communities guild roster)
-- ---------------------------------------------------------------------------

function UI.MenuAdd(memberName, reason)
	local ok, what, extra = GK.KickQueue.Add(memberName, reason)
	if ok then
		local display = (extra and extra.name) or memberName
		GK.Print(format(L[what == "updated" and "KICKLIST_UPDATED" or "KICKLIST_MARKED"], display))
	elseif what == "exception" then
		GK.Warn(L["KICKLIST_REFUSED_EXCEPTION"], memberName, GK.Policy.KickExceptionText(extra))
	elseif what == "noguild" then
		GK.Warn(L["DEMOTE_NO_GUILD"])
	end
	UI.Refresh()
	if GK.RemoveFrame and GK.RemoveFrame.Update then GK.RemoveFrame.Update() end
	return ok, what, extra
end

function UI.MenuRemove(memberName)
	local ok, old = GK.KickQueue.Remove(memberName)
	if ok then
		GK.Print(format(L["KICKLIST_UNMARKED"], (old and old.name) or memberName))
	else
		GK.Warn(L["KICKLIST_NOT_MARKED"], memberName)
	end
	UI.Refresh()
	if GK.RemoveFrame and GK.RemoveFrame.Update then GK.RemoveFrame.Update() end
	return ok, old
end

--- Opens the kick-queue right-click menu for `memberName`.
function UI.OpenRowMenu(owner, memberName, onWithReason)
	if type(memberName) ~= "string" or memberName == "" then return false end
	local menu = _G.MenuUtil
	if not (menu and menu.CreateContextMenu) then return false end
	local existing = GK.KickQueue.Get(memberName)
	local ok = pcall(menu.CreateContextMenu, owner, function(_, root)
		if root.CreateTitle then root:CreateTitle(memberName) end
		if existing then
			root:CreateButton(L["KQ_MENU_REMOVE"], function()
				UI.MenuRemove(memberName)
			end)
		else
			root:CreateButton(L["KQ_MENU_ADD"], function()
				UI.MenuAdd(memberName)
			end)
			if type(onWithReason) == "function" then
				root:CreateButton(L["KQ_MENU_ADD_REASON"], function()
					onWithReason(memberName)
				end)
			end
		end
	end)
	return ok == true
end

local function ResolveBlizzardMember(contextData)
	if type(contextData) ~= "table" then return nil end
	local rawName = contextData.name
	if (type(rawName) ~= "string" or rawName == "") and type(contextData.clubMemberInfo) == "table" then
		rawName = contextData.clubMemberInfo.name
	end
	if type(rawName) ~= "string" or rawName == "" then return nil end
	if GK.API.IsSecret and GK.API.IsSecret(rawName) then return nil end
	if not GK.API.IsInGuild() then return nil end
	local whoKey = GK.Policy.ExceptionKey(rawName)
	local meKey = GK.Policy.ExceptionKey(GK.API.UnitName("player"))
	if not whoKey or (meKey and whoKey == meKey) then return nil end
	local roster = GK.Demote.ReadRoster()
	local rec = GK.Demote.FindInRoster(roster, rawName)
	local census = not rec and GK.Census and GK.Census.Find and GK.Census.Find(rawName) or nil
	if not rec and not (census and not census.left) then return nil end
	return (rec and rec.name) or (census and census.name) or GK.Demote.ShortName(rawName)
end

local function OnModifyCommunitiesMenu(_, rootDescription, contextData)
	if not enabled or not GK.IsActive("kick") then return end
	if not (rootDescription and rootDescription.CreateButton) then return end
	local memberName = ResolveBlizzardMember(contextData)
	if not memberName then return end
	if rootDescription.CreateDivider then pcall(rootDescription.CreateDivider, rootDescription) end
	if GK.KickQueue.Get(memberName) then
		rootDescription:CreateButton(L["KQ_BLIZZ_MENU_REMOVE"], function()
			UI.MenuRemove(memberName)
		end)
	else
		rootDescription:CreateButton(L["KQ_BLIZZ_MENU_ADD"], function()
			UI.MenuAdd(memberName)
		end)
	end
end

-- ---------------------------------------------------------------------------
-- Queue actions & secure button state
-- ---------------------------------------------------------------------------

local function ClearInputs()
	if not qWidgets then return end
	qWidgets.name:SetText("")
	qWidgets.reason:SetText("")
	qWidgets.name.hint:SetShown(true)
	qWidgets.reason.hint:SetShown(true)
	qWidgets.name:ClearFocus()
	qWidgets.reason:ClearFocus()
end

function UI.Prefill(memberName)
	if GK.RemoveFrame and GK.RemoveFrame.Page then GK.RemoveFrame.Page() end
	if not qWidgets then return false end
	local clean = tostring(memberName or ""):gsub("^%s+", ""):gsub("%s+$", "")
	selectedName = clean ~= "" and clean or nil
	qWidgets.name:SetText(clean)
	qWidgets.name.hint:SetShown(clean == "")
	if qWidgets.reason.SetFocus then pcall(qWidgets.reason.SetFocus, qWidgets.reason) end
	return clean ~= ""
end

function UI.AddFromInputs()
	if not qWidgets then return false, "unbuilt" end
	local rawName = (qWidgets.name:GetText() or ""):gsub("^%s+", ""):gsub("%s+$", "")
	local rawReason = (qWidgets.reason:GetText() or ""):gsub("^%s+", ""):gsub("%s+$", "")
	if rawName == "" then
		GK.Warn(L["KQ_USAGE"])
		return false, "empty"
	end
	local name, reason = rawName, rawReason
	if reason == "" then
		local parsedName, parsedReason = GK.KickQueue.ParseAdd(rawName)
		if parsedName then name, reason = parsedName, parsedReason end
	end
	local ok, what, extra = GK.KickQueue.Add(name, reason)
	if not ok then
		if what == "exception" then
			GK.Warn(L["KICKLIST_REFUSED_EXCEPTION"], name, GK.Policy.KickExceptionText(extra))
		elseif what == "noguild" then
			GK.Warn(L["DEMOTE_NO_GUILD"])
		else
			GK.Warn(L["KQ_USAGE"])
		end
		return false, what
	end
	selectedName = nil
	ClearInputs()
	if what == "updated" then
		GK.Print(format(L["KICKLIST_UPDATED"], extra.name))
	elseif extra.reason then
		GK.Print(format(L["KQ_QUEUED_REASON"], extra.name, extra.reason))
	else
		GK.Print(format(L["KQ_QUEUED"], extra.name))
	end
	UI.Refresh()
	if GK.RemoveFrame and GK.RemoveFrame.RefreshSubTabs then GK.RemoveFrame.RefreshSubTabs() end
	return true, what, extra
end

function UI.RemoveFromInputs()
	if not qWidgets then return false end
	local name = (qWidgets.name:GetText() or ""):gsub("^%s+", ""):gsub("%s+$", "")
	if name == "" and selectedName then name = selectedName end
	if name == "" then
		GK.Warn(L["KQ_USAGE"])
		return false
	end
	local ok, old = GK.KickQueue.Remove(name)
	if not ok then
		GK.Warn(L["KICKLIST_NOT_MARKED"], name)
		return false
	end
	selectedName = nil
	qWidgets.name:SetText("")
	qWidgets.name.hint:SetShown(true)
	qWidgets.name:ClearFocus()
	GK.Print(format(L["KICKLIST_UNMARKED"], (old and old.name) or name))
	UI.Refresh()
	if GK.RemoveFrame and GK.RemoveFrame.RefreshSubTabs then GK.RemoveFrame.RefreshSubTabs() end
	return true, old
end

function UI.SkipNext()
	local ok, who = GK.KickQueue.Skip()
	UI.Refresh()
	return ok, who
end

function UI.CleanGone()
	local dropped, why = GK.KickQueue.RemoveGone()
	if why == "incomplete" then
		GK.Warn(L["KQ_CLEAN_INCOMPLETE"])
		return 0, why
	end
	GK.Print(format(L["KQ_CLEANED_GONE"], dropped))
	UI.Refresh()
	if GK.RemoveFrame and GK.RemoveFrame.RefreshSubTabs then GK.RemoveFrame.RefreshSubTabs() end
	return dropped
end

local function SetQueueButton(state)
	if not (qWidgets and qWidgets.act) then return end
	local list = GK.Demote.remove
	if GK.API.InCombatLockdown() then
		qWidgets.status:SetText(L["DEMOTE_IN_COMBAT"])
		return
	end
	local act = qWidgets.act
	if list.Locked() then
		act:SetAttribute("macrotext", "")
		act:SetText(format(L["MEMBERS_WAITING_BUTTON"], list.pending.name))
		act:Disable()
		return
	end
	local nextTarget = state.nextTarget
	local gapLeft = list.GapLeft(GK.API.GetTime())
	if nextTarget and gapLeft > 0 then
		act:SetAttribute("macrotext", "")
		act:SetText(format(L["MEMBERS_NEXT_IN"], gapLeft))
		act:Disable()
		if not qWidgets.counting then
			qWidgets.counting = true
			GK.After(1, function()
				qWidgets.counting = false
				if qWidgets and qWidgets.pane and qWidgets.pane:IsVisible() then UI.RefreshQueue() end
			end)
		end
		return
	end
	if nextTarget then
		act:SetAttribute("macrotext", list.MacroFor(nextTarget.name))
		act:SetText(format(L["KQ_KICK_NEXT"], nextTarget.name, state.readyCount))
		act:Enable()
	else
		act:SetAttribute("macrotext", "")
		act:SetText(L[#state.rows == 0 and "KQ_BUTTON_EMPTY" or "KQ_BUTTON_NONE_READY"])
		act:Disable()
	end
end

local function SetQueueStatus(state)
	if not qWidgets then return end
	qWidgets.summary:SetText(format(L["KQ_SUMMARY"], #state.rows, state.readyCount))
	if GK.API.InCombatLockdown() then return end
	local list = GK.Demote.remove
	if list.pending then
		qWidgets.status:SetText(format(L["REMOVE_WAITING"], list.pending.name))
	elseif not GK.API.CanGuildRemove() then
		qWidgets.status:SetText(L["REMOVE_NO_RIGHT"])
	elseif #state.rows == 0 then
		qWidgets.status:SetText(L["KQ_STATUS_EMPTY"])
	elseif state.readyCount > 0 then
		qWidgets.status:SetText(L["KQ_STATUS_EACH"])
	else
		qWidgets.status:SetText(L["KQ_STATUS_NONE_READY"])
	end
end

function UI.AfterPress()
	local list = GK.Demote.remove
	if not currentState then currentState = GK.KickQueue.Inspect() end
	local target = currentState and currentState.nextTarget
	if not target or not target.rec or list.Locked() then return false end
	local head = target.name
	local sent = list.MacroFor(head)
	list.MarkPressed(target.rec, GK.API.GetTime())
	UI.RefreshQueue()
	if qWidgets and qWidgets.status then
		qWidgets.status:SetText(format(L["DEMOTE_SENT"], sent))
	end
	GK.Print(format(L["DEMOTE_SENT"], sent))
	local at = list.pending and list.pending.at
	GK.After(1, RequestRoster)
	GK.After(4, function()
		if list.pending and list.pending.name == head and list.pending.at == at then
			if qWidgets and qWidgets.status then
				qWidgets.status:SetText(format(L["REMOVE_NO_CHANGE"], head))
			end
			RequestRoster()
		end
	end)
	GK.After(UI.CONFIRM_SECONDS, function()
		if list.pending and list.pending.name == head and list.pending.at == at then
			list.MarkUnconfirmed(head)
			GK.Print(L["MEMBERS_UNCONFIRMED"], head)
			UI.RefreshQueue()
		end
	end)
	return true
end

local function SyncRows(dst, src)
	for i = #dst, 1, -1 do dst[i] = nil end
	for i = 1, #(src or {}) do dst[i] = src[i] end
	return dst
end

function UI.RefreshQueue()
	if not (qWidgets and queueView) then return nil end
	local state = GK.KickQueue.Inspect()
	currentState = state
	queueView:SetData(state.rows)
	SyncRows(qWidgets.rows, queueView:Rows())
	qWidgets.skip:SetEnabled(#state.rows > 1)
	qWidgets.cleanGone:SetEnabled(state.goneCount > 0)
	SetQueueButton(state)
	SetQueueStatus(state)
	return state
end

function UI.LogRows()
	local out = {}
	for _, entry in ipairs(GK.KickQueue.Log()) do
		out[#out + 1] = {
			when = type(entry.at) == "number" and date("%Y-%m-%d %H:%M", entry.at) or "?",
			name = entry.name or "?",
			by = entry.by or "?",
			reason = entry.reason or "",
			at = entry.at,
			queuedBy = entry.queuedBy,
			queuedAt = entry.queuedAt,
			source = entry.source,
		}
	end
	return out
end

function UI.RefreshLog()
	if not (lWidgets and logView) then return nil end
	local rows = UI.LogRows()
	logView:SetData(rows)
	SyncRows(lWidgets.rows, logView:Rows())
	if #rows == 0 then
		lWidgets.status:SetText(L["KQ_LOG_EMPTY"])
	else
		lWidgets.status:SetText(format(L["KQ_LOG_COUNT"], #rows))
	end
	return rows
end

function UI.Refresh()
	if qWidgets then UI.RefreshQueue() end
	if lWidgets then UI.RefreshLog() end
	if GK.RemoveFrame and GK.RemoveFrame.RefreshSubTabs then GK.RemoveFrame.RefreshSubTabs() end
end
UI.Update = UI.Refresh

function UI.Settle()
	local list = GK.Demote.remove
	if list and list.Locked() then
		local roster, _, complete = GK.Demote.ReadRoster()
		local byName = {}
		for _, rec in ipairs(roster) do byName[rec.name] = rec end
		local pendingName = list.pending and list.pending.name
		local result = list.Settle(byName, complete)
		if result == "done" then
			GK.Print(L["REMOVE_DONE"], pendingName or "?")
		end
	end
	if (qWidgets and qWidgets.pane and qWidgets.pane:IsVisible())
		or (lWidgets and lWidgets.pane and lWidgets.pane:IsVisible()) then
		UI.Refresh()
	end
end

-- ---------------------------------------------------------------------------
-- Pane builders (mounted inside `GuildKeeperRemove`)
-- ---------------------------------------------------------------------------

function UI.BuildQueuePane(root, topOffset)
	if qWidgets and qWidgets.pane then return qWidgets.pane end
	local pane = GK.CreateFrame("Frame", nil, root)
	pane:SetPoint("TOPLEFT", root, "TOPLEFT", 0, topOffset or -32)
	pane:SetPoint("BOTTOMRIGHT", root, "BOTTOMRIGHT", 0, 0)
	pane:Hide()

	local intro = GK.Style.Text(pane, "HINT", L["KQ_INTRO"])
	intro:SetPoint("TOPLEFT", pane, "TOPLEFT", 14, -6)
	intro:SetWidth(WIDTH - 28)
	intro:SetJustifyH("LEFT")
	intro:SetWordWrap(true)

	local inputRow = GK.CreateFrame("Frame", nil, pane)
	inputRow:SetSize(WIDTH - 28, GK.Style.LinesHeight(1, "LABEL", 24))
	inputRow:SetPoint("TOPLEFT", intro, "BOTTOMLEFT", 0, -10)

	local add = Button(inputRow, L["KQ_ADD"], 68)
	local addW = Fit(add, 64, 22)
	local remove = Button(inputRow, L["KQ_REMOVE"], 80)
	local removeW = Fit(remove, 72, 22)

	local avail = math.max(192, (WIDTH - 28) - addW - removeW - 32)
	local nameW = math.max(96, math.floor(avail * 0.42))
	local reasonW = math.max(96, avail - nameW)
	local nameBox = Box("GuildKeeperKickQueueName", inputRow, nameW, "KQ_NAME_HINT")
	local reasonBox = Box("GuildKeeperKickQueueReason", inputRow, reasonW, "KQ_REASON_HINT")
	local nameNeed = math.ceil((nameBox.hint.GetStringWidth and nameBox.hint:GetStringWidth() or 0) + 10)
	local reasonNeed = math.ceil((reasonBox.hint.GetStringWidth and reasonBox.hint:GetStringWidth() or 0) + 10)
	if nameNeed > nameW then
		nameW = math.max(96, math.min(avail - math.max(96, reasonNeed), nameNeed))
		reasonW = math.max(96, avail - nameW)
		nameBox:SetWidth(nameW)
		reasonBox:SetWidth(reasonW)
	end
	nameBox:SetPoint("LEFT", inputRow, "LEFT", 6, 0)
	reasonBox:SetPoint("LEFT", nameBox, "RIGHT", 12, 0)
	add:SetPoint("LEFT", reasonBox, "RIGHT", 8, 0)
	remove:SetPoint("LEFT", add, "RIGHT", 6, 0)

	add:SetScript("OnClick", function() UI.AddFromInputs() end)
	remove:SetScript("OnClick", function() UI.RemoveFromInputs() end)
	nameBox:SetScript("OnEnterPressed", function() UI.AddFromInputs() end)
	reasonBox:SetScript("OnEnterPressed", function() UI.AddFromInputs() end)

	local skip = Button(pane, L["KQ_SKIP"], 80)
	Fit(skip, 72, 20)
	skip:SetPoint("BOTTOMLEFT", pane, "BOTTOMLEFT", 14, 10)
	skip:SetScript("OnClick", function() UI.SkipNext() end)
	AddTip(skip, "KQ_SKIP_TIP")

	local cleanGone = Button(pane, L["KQ_CLEAN_GONE"], 110)
	Fit(cleanGone, 96, 20)
	cleanGone:SetPoint("LEFT", skip, "RIGHT", 6, 0)
	cleanGone:SetScript("OnClick", function() UI.CleanGone() end)
	AddTip(cleanGone, "KQ_CLEAN_GONE_TIP")

	local refresh = Button(pane, L["DEMOTE_REFRESH"], 80)
	Fit(refresh, 72, 20)
	refresh:SetPoint("BOTTOMRIGHT", pane, "BOTTOMRIGHT", -14, 10)
	refresh:SetScript("OnClick", RequestRoster)

	local act = GK.CreateFrame("Button", "GuildKeeperKickQueueButton", pane,
		"UIPanelButtonTemplate, SecureActionButtonTemplate")
	act:SetSize(WIDTH - 28, 26)
	act:SetPoint("BOTTOM", pane, "BOTTOM", 0, 40)
	if act.RegisterForClicks then act:RegisterForClicks("AnyUp") end
	act:SetAttribute("useOnKeyDown", false)
	act:SetAttribute("type", "macro")
	act:SetAttribute("macrotext", "")
	act:SetScript("PostClick", function(_, _, down)
		if down then return end
		UI.AfterPress()
	end)

	GK.Demote.remove.Listen(function()
		if not GK.API.InCombatLockdown() then
			act:SetAttribute("macrotext", "")
			act:Disable()
		end
		if pane:IsVisible() then UI.RefreshQueue() end
	end)

	local summary = GK.Style.Text(pane, "LABEL")
	summary:SetPoint("BOTTOMRIGHT", act, "TOPRIGHT", -2, 8)
	summary:SetJustifyH("RIGHT")
	if summary.SetWordWrap then summary:SetWordWrap(false) end

	local status = GK.Style.Text(pane, "HINT")
	status:SetPoint("BOTTOMLEFT", act, "TOPLEFT", 2, 8)
	status:SetPoint("RIGHT", summary, "LEFT", -8, 0)
	status:SetJustifyH("LEFT")
	status:SetWordWrap(true)

	local cols = {}
	for _, col in ipairs(QUEUE_COLUMNS) do
		cols[#cols + 1] = {
			key = col.key,
			label = L[col.label],
			x = col.x,
			w = col.w,
			font = GK.Style.ROLES[col.role].font,
			text = QueueCellText(col.key),
			color = col.key == "name" and QueueNameColor or nil,
		}
	end
	queueView = GK.ListView.New(pane, {
		columns = cols,
		rowHeight = GK.Style.LinesHeight(1, "BODY", ROW_H),
		why = function(row)
			return (not row.canKick) and (row.cantWhy or "KQ_WHY_NOT_IN_GUILD") or nil
		end,
		tooltip = QueueRowTooltip,
		onClick = function(row, _, mouseButton)
			if mouseButton == "RightButton" then
				UI.OpenRowMenu(pane, row.name)
				return
			end
			selectedName = row.name
			nameBox:SetText(row.name)
			nameBox.hint:SetShown(false)
		end,
		build = function(row) row:SetWidth(WIDTH - 48) end,
	})
	queueView.frame:SetPoint("TOPLEFT", inputRow, "BOTTOMLEFT", 0, -10)
	queueView.frame:SetPoint("RIGHT", pane, "RIGHT", -12, 0)
	queueView.frame:SetPoint("BOTTOM", status, "TOP", 0, 8)

	qWidgets = {
		pane = pane,
		intro = intro,
		inputRow = inputRow,
		name = nameBox,
		reason = reasonBox,
		add = add,
		remove = remove,
		list = queueView,
		rows = {},
		status = status,
		summary = summary,
		act = act,
		skip = skip,
		cleanGone = cleanGone,
		refresh = refresh,
	}
	pane:SetScript("OnShow", function() UI.RefreshQueue() end)
	return pane
end

function UI.BuildLogPane(root, topOffset)
	if lWidgets and lWidgets.pane then return lWidgets.pane end
	local pane = GK.CreateFrame("Frame", nil, root)
	pane:SetPoint("TOPLEFT", root, "TOPLEFT", 0, topOffset or -32)
	pane:SetPoint("BOTTOMRIGHT", root, "BOTTOMRIGHT", 0, 0)
	pane:Hide()

	local intro = GK.Style.Text(pane, "HINT", L["KQ_LOG_INTRO"])
	intro:SetPoint("TOPLEFT", pane, "TOPLEFT", 14, -6)
	intro:SetWidth(WIDTH - 28)
	intro:SetJustifyH("LEFT")
	intro:SetWordWrap(true)

	local status = GK.Style.Text(pane, "HINT")
	status:SetPoint("BOTTOMLEFT", pane, "BOTTOMLEFT", 14, 12)
	status:SetPoint("RIGHT", pane, "RIGHT", -14, 0)
	status:SetJustifyH("LEFT")
	status:SetWordWrap(true)

	local cols = {}
	for _, col in ipairs(LOG_COLUMNS) do
		cols[#cols + 1] = {
			key = col.key,
			label = L[col.label],
			x = col.x,
			w = col.w,
			font = GK.Style.ROLES[col.role].font,
			text = function(r) return r[col.key] or "" end,
		}
	end
	logView = GK.ListView.New(pane, {
		columns = cols,
		rowHeight = GK.Style.LinesHeight(1, "BODY", ROW_H),
		tooltip = LogRowTooltip,
		build = function(row) row:SetWidth(WIDTH - 48) end,
	})
	logView.frame:SetPoint("TOPLEFT", intro, "BOTTOMLEFT", 0, -10)
	logView.frame:SetPoint("RIGHT", pane, "RIGHT", -12, 0)
	logView.frame:SetPoint("BOTTOM", status, "TOP", 0, 8)

	lWidgets = {
		pane = pane,
		intro = intro,
		list = logView,
		rows = {},
		status = status,
	}
	pane:SetScript("OnShow", function() UI.RefreshLog() end)
	return pane
end

function UI.Attach(root, topOffset)
	return UI.BuildQueuePane(root, topOffset), UI.BuildLogPane(root, topOffset)
end

-- reach-audit: queried by unit tests and layout audits.
function UI.Widgets()
	if not qWidgets and GK.RemoveFrame and GK.RemoveFrame.Page then
		GK.RemoveFrame.Page()
	end
	if not qWidgets then return nil end
	return {
		queue = qWidgets,
		log = lWidgets,
		pane = qWidgets.pane,
		logPane = lWidgets and lWidgets.pane,
		name = qWidgets.name,
		reason = qWidgets.reason,
		add = qWidgets.add,
		remove = qWidgets.remove,
		list = qWidgets.list,
		rows = qWidgets.rows,
		status = qWidgets.status,
		summary = qWidgets.summary,
		act = qWidgets.act,
		skip = qWidgets.skip,
		cleanGone = qWidgets.cleanGone,
		refresh = qWidgets.refresh,
		logList = lWidgets and lWidgets.list,
		logRows = lWidgets and lWidgets.rows,
		logStatus = lWidgets and lWidgets.status,
	}
end

function UI.Selected()
	return selectedName
end

--- Opens the Roster window on Remove > Kick Queue.
function UI.Show()
	if GK.API.InCombatLockdown() then
		GK.Print(L["DEMOTE_NOT_IN_COMBAT"])
		return false
	end
	if not GK.API.IsInGuild() then
		GK.Print(L["DEMOTE_NO_GUILD"])
		return false
	end
	return GK.RosterWindow and GK.RosterWindow.Open and GK.RosterWindow.Open("kickqueue") or false
end

--- Opens the Roster window on Remove > Kick Log.
function UI.ShowLog()
	if GK.API.InCombatLockdown() then
		GK.Print(L["DEMOTE_NOT_IN_COMBAT"])
		return false
	end
	if not GK.API.IsInGuild() then
		GK.Print(L["DEMOTE_NO_GUILD"])
		return false
	end
	return GK.RosterWindow and GK.RosterWindow.Open and GK.RosterWindow.Open("kicklog") or false
end

-- ---------------------------------------------------------------------------
-- Lifecycle
-- ---------------------------------------------------------------------------

function UI:OnEnable()
	enabled = true
	if not modifyMenuRegistered and GK.API and GK.API.ModifyMenu then
		modifyMenuRegistered = true
		GK.API.ModifyMenu("MENU_UNIT_COMMUNITIES_WOW_MEMBER", OnModifyCommunitiesMenu)
	end
	if not busHandler then
		busHandler = function()
			if (qWidgets and qWidgets.pane and qWidgets.pane:IsVisible())
				or (lWidgets and lWidgets.pane and lWidgets.pane:IsVisible()) then
				UI.Refresh()
			end
		end
		GK.Bus.Subscribe("changed", busHandler)
	end
	if not rosterHandler then
		rosterHandler = function() UI.Settle() end
		GK.On("GUILD_ROSTER_UPDATE", rosterHandler)
	end
	if not regenHandler then
		regenHandler = function()
			if qWidgets and qWidgets.pane and qWidgets.pane:IsVisible() then UI.RefreshQueue() end
		end
		GK.On("PLAYER_REGEN_ENABLED", regenHandler)
	end
end

function UI:OnDisable()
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
end
