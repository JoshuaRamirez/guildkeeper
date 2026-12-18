select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/StandingsFrame.lua" -- stamp
-- StandingsFrame.lua
-- Layer: UI. Every member's standing against the policy, and why.
--
-- Read-only, and a page of the options panel beside Results, for the reason
-- Results is: reviewing is between-session work (REQUIREMENTS §12). It draws
-- the table Roster.Standings() computes and decides nothing itself.
--
-- It is the page that replaces a competitor's "queued actions" panel, and the
-- difference is the whole design (Guides/AddonEcosystem.md §2a.1): that panel
-- shows the positives and cannot say why it is empty. This one shows every
-- member in one of five standings with the engine's own reason on the row,
-- counts per action across the top, the rank gate said once under the list,
-- and, for an empty group, the sentence that says why (USE-CASES.md UC-C1,
-- UC-C3, UC-C4, UC-F1, UC-F2).

local _, GK = ...
local L = GK.L

local UI = GK.NewModule("StandingsFrame", "roster")

local WIDTH, HEIGHT = 708, 558
local VISIBLE_ROWS = 13

local frame, list, rows, slider, gate, armHelp, searchBox, armButton, disarmButton, armedStatus
local actionButtons, standingButtons, filterButtons, colHeaderFrames, reasonHeader
local lastPlan
local offset = 0
local rendered = {}
local filter = { standing = nil, action = nil, search = "" }
-- The sort within each group (2.5.18): nil keeps the plan's order.
local sortKey, sortDesc
-- "#" first (2026-12-09): the member's place in the guild by join date (Census.JoinPlaces).
local SORTS = { "place", "name", "rank", "level", "laston", "joined" }
local SORT_LABELS = { place = "PLACE_HEADER", name = "DEMOTE_COL_NAME", rank = "DEMOTE_COL_RANK", level = "DEMOTE_COL_LEVEL",
	laston = "STANDINGS_COL_SEEN", joined = "JOIN_HEADER" }
local COLUMNS = {
	place  = { x = 18,  w = 36 },
	name   = { x = 58,  w = 110 },
	rank   = { x = 174, w = 82 },
	level  = { x = 262, w = 44 },
	laston = { x = 312, w = 76 },
	joined = { x = 394, w = 86 },
	reason = { x = 486, w = 168 },
}
-- Every current member's place by join order, worked out once per list (UI.Rows): fullName -> place,
local places = {}
local collapsed = {}
local expanded = nil
local scrollToExpanded = false
local syncingSlider = false
local refreshHandler = nil

local ACTIONS = { "kick", "promote", "demote" }
local ACTION_LABEL_KEYS = { promote = "OPT_SECTION_PROMOTE", demote = "OPT_SECTION_DEMOTE", kick = "OPT_SECTION_REMOVE" }
local ACTION_OPEN_KEYS = { promote = "STANDINGS_BTN_OPEN_PROMOTE", demote = "STANDINGS_BTN_OPEN_DEMOTE", kick = "STANDINGS_BTN_OPEN_REMOVE" }
local ACTION_MODULES = { promote = "PromoteFrame", demote = "DemoteFrame", kick = "RemoveFrame" }
local ACTION_TINTS = { promote = "promote", demote = "demote", kick = "remove" }
local STANDING_TINTS = { acting = "promote", proposed = "gold", held = "demote", excluded = "preview", quiet = "tip", departed = "muted" }
local DEPARTED = "departed"
UI.DEPARTED = DEPARTED

local function MatchesSearch(name, rankName, reason, query, extra)
	if not query or query == "" then return true end
	local q = query:lower()
	if (name or ""):lower():find(q, 1, true) then return true end
	if (rankName or ""):lower():find(q, 1, true) then return true end
	if (reason or ""):lower():find(q, 1, true) then return true end
	if extra and extra:lower():find(q, 1, true) then return true end
	return false
end

local function CompactJoinText(record)
	if not record or not record.joinedAt then return "" end
	local day = date("%Y-%m-%d", record.joinedAt)
	local grade = record.tenureFrom
	if GK.Census and grade == GK.Census.SINCE then return "<" .. day end
	if GK.Census and grade == GK.Census.OBSERVED then return "~" .. day end
	return day
end

local function ResolveAction(standing, verdict, P)
	if standing == P.QUIET then
		return verdict.promotion and "promote" or nil
	end
	if verdict.forAction then return verdict.forAction end
	if verdict.heldFor then
		for _, a in ipairs(ACTIONS) do
			if verdict.heldFor[a] then return a end
		end
	end
	return nil
end

-- ---------------------------------------------------------------------------
-- What the page shows -- pure
-- ---------------------------------------------------------------------------

--- The rows for the current filters, from a standings table.
---
--- Grouped by standing in the order an operator wants them -- acting,
--- proposed, held, excluded, quiet -- with a header per group and, where a
--- group is empty under an action filter, the sentence saying why.
-- A group sorted by one column (2.5.18, "all of these should be sortable"),
-- by Roster/Demote.lua's sort so the member pages and this one agree; a copy,
-- the plan's own order stays as it is.
local function SortGroup(group, key, descending, now)
	local shims = {}
	for i = 1, #group do
		local r = group[i].record
		shims[i] = { entry = group[i], name = r.name or "", rankIndex = r.rankIndex, level = r.level,
			offlineDays = r.isOnline and 0 or GK.Census.OfflineDays(r, now), joinedAt = r.joinedAt,
			joinPlace = places[r.fullName] }
	end
	GK.Demote.Sort(shims, key, descending)
	local out = {}
	for i = 1, #shims do out[i] = shims[i].entry end
	return out
end

--- The watch-list mark for a census record, with a trailing space, or "".
function UI.WatchMark(record)
	if not GK.WatchList or not record then return "" end
	local mark = GK.WatchList.Mark(record.name, record.realm, record.guid)
	return mark ~= "" and (mark .. " ") or ""
end

--- True when the record is on the watch list exactly (a maybe can still be added).
function UI.Watched(record)
	if not GK.WatchList or not record then return nil end
	return GK.WatchList.Listed(record.name, record.realm, record.guid) and true or nil
end

--- Puts a roster or departed member on the watch list (2.5.19). The reason is
--- filled in on the Watch list page.
function UI.WatchMember(name, guid)
	if not GK.WatchList or not name or name == "" then return false end
	local entry, why = GK.WatchList.Add({ names = { name }, guid = guid, where = "game", reason = "" })
	if not entry then
		if why then GK.Warn(why) end
		return false
	end
	GK.Print(format(L["WATCH_ADDED"], name))
	UI.Refresh()
	return true
end

local function EntryApplies(verdict, standing, actionFilter, P)
	if not actionFilter then return true end
	if verdict.forAction == actionFilter then return true end
	if verdict.heldFor and verdict.heldFor[actionFilter] then return true end
	return not verdict.forAction and standing == P.EXCLUDED
end

local function MemberDetailItem(record, verdict, days, kept, watched, isSelf, rowAction, joinedFull)
	local offline = record.isOnline and L["ROSTER_ONLINE"]
		or format(L["ROSTER_OFFLINE_DAYS"], math.floor(days or 0))
	local extra = verdict.promotion and ("\n" .. verdict.promotion) or ""
	return {
		kind = "detail",
		name = record.name,
		guid = record.guid,
		text = format(L["WHY_DETAIL"], record.rankName or "?", GK.Roster.TenureText(record), offline),
		reason = (verdict.reason or "") .. extra,
		ruleId = verdict.rule and verdict.rule.id or nil,
		kept = kept,
		watched = watched,
		isSelf = isSelf,
		forAction = rowAction,
		joinedFullText = joinedFull,
	}
end

local function AppendDepartedRows(out, departed, standingFilter, query)
	local isCollapsed = collapsed[DEPARTED] == true
	local shown = 0
	out[#out + 1] = {
		kind = "header",
		standing = DEPARTED,
		collapsed = isCollapsed or nil,
		text = L["STANDINGS_DEPARTED"],
	}
	local headerAt = #out
	for i = 1, #departed do
		local rec = departed[i]
		local leftDate = rec.leftAt and date("%Y-%m-%d", rec.leftAt) or ""
		local reason = leftDate ~= "" and format(L["STANDINGS_DEPARTED_LEFT"], leftDate) or ""
		if MatchesSearch(rec.name, rec.rankName, reason, query) then
			shown = shown + 1
			if not isCollapsed then
				local mark = UI.WatchMark(rec)
				local watched = UI.Watched(rec)
				local joinedCompact = CompactJoinText(rec)
				local joinedFull = GK.Demote.JoinText({ joinedAt = rec.joinedAt, joinGrade = rec.tenureFrom })
				out[#out + 1] = {
					kind = "member",
					departed = true,
					text = mark .. format(L["STANDINGS_ROW"], rec.name or "?", rec.rankName or ""),
					guid = rec.guid,
					watched = watched,
					watchMark = mark,
					level = rec.level or 0,
					rankName = rec.rankName or "",
					lastOnlineText = "-",
					joinedText = joinedCompact,
					joinedFullText = joinedFull,
					isSelf = false,
					reason = reason,
					name = rec.name,
					standing = DEPARTED,
				}
				if expanded and expanded == rec.name then
					out[#out + 1] = {
						kind = "detail",
						departed = true,
						name = rec.name,
						guid = rec.guid,
						text = format(L["STANDINGS_DEPARTED_DETAIL"], rec.rankName or "?",
							GK.Roster.TenureText(rec), leftDate ~= "" and leftDate or "?"),
						reason = "",
						watched = watched,
						isSelf = false,
						standing = DEPARTED,
					}
				end
			end
		end
	end
	if shown == 0 then
		if standingFilter == DEPARTED then
			if not isCollapsed then
				out[#out + 1] = {
					kind = "empty",
					text = format(L["STANDINGS_EMPTY"], L["STANDINGS_DEPARTED"]),
				}
			end
			out[headerAt].count = 0
		else
			out[headerAt] = nil
		end
	else
		out[headerAt].count = shown
	end
end

local function MemberMeta(record, now, rules, selfName)
	local days = record.isOnline and 0 or GK.Census.OfflineDays(record, now)
	local lastOnline = GK.Demote.LastOnlineText(days)
	local joinedFull = GK.Demote.JoinText({ joinedAt = record.joinedAt, joinGrade = record.tenureFrom })
	local joinedCompact = CompactJoinText(record)
	local mark = UI.WatchMark(record)
	local watched = UI.Watched(record)
	local isSelf = (selfName ~= nil and record.name == selfName) or false
	local kept = rules and GK.Policy.Exemption(rules, record.name) ~= nil or false
	return days, lastOnline, joinedFull, joinedCompact, mark, watched, isSelf, kept
end

local function BuildMemberRow(rec, verdict, standing, now, rules, selfName, hexPreview, hexTip, P)
	local days, lastOnlineText, joinedFull, joinedCompact, mark, watched, isSelf, kept =
		MemberMeta(rec, now, rules, selfName)
	local rowAction = ResolveAction(standing, verdict, P)
	local memberRow = {
		kind = "member",
		text = mark .. format(L["STANDINGS_ROW"], rec.name or "?", rec.rankName or "")
			.. "  " .. hexPreview .. lastOnlineText .. "|r  " .. hexTip .. joinedFull .. "|r",
		guid = rec.guid,
		fullName = rec.fullName,
		joinPlace = places[rec.fullName],
		watched = watched,
		offlineDays = days,
		level = rec.level or 0,
		rankName = rec.rankName or "",
		lastOnlineText = lastOnlineText,
		joinedText = joinedCompact,
		joinedFullText = joinedFull,
		forAction = rowAction,
		isSelf = isSelf,
		kept = kept,
		watchMark = mark,
		-- Quiet means no action is near; where their next
		-- promotion stands is then the useful line (2.6.0).
		reason = (standing == P.QUIET and verdict.promotion) or verdict.reason or "",
		name = rec.name,
		standing = standing,
		ruleId = verdict.rule and verdict.rule.id or nil,
	}
	local detailRow
	if expanded and expanded == rec.name then
		detailRow = MemberDetailItem(rec, verdict, days, kept, watched, isSelf, rowAction, joinedFull)
	end
	return memberRow, detailRow
end

local function AppendStandingRows(out, plan, standing, standingFilter, actionFilter, query, hexPreview, hexTip)
	local P = GK.Policy
	local group = plan.standings[standing] or {}
	if sortKey then group = SortGroup(group, sortKey, sortDesc, plan.context.now) end
	local isCollapsed = collapsed[standing] == true
	local shown = 0
	out[#out + 1] = {
		kind = "header",
		standing = standing,
		collapsed = isCollapsed or nil,
		text = L["STANDING_" .. standing:upper()],
	}
	local headerAt = #out
	local rules = plan.context.rules
	local selfName = plan.context.selfName
	for i = 1, #group do
		local entry = group[i]
		local verdict = entry.verdict
		local visibleReason = (standing == P.QUIET and verdict.promotion) or verdict.reason or ""
		if EntryApplies(verdict, standing, actionFilter, P)
			and MatchesSearch(entry.record.name, entry.record.rankName, visibleReason, query, verdict.reason) then
			shown = shown + 1
			if not isCollapsed then
				local memberRow, detailRow = BuildMemberRow(
					entry.record, verdict, standing, plan.context.now, rules, selfName, hexPreview, hexTip, P)
				out[#out + 1] = memberRow
				if detailRow then out[#out + 1] = detailRow end
			end
		end
	end
	if shown == 0 then
		-- Under an action filter, PROPOSED being empty has a specific
		-- cause -- action off, no permission, no rules -- and EmptyCause
		-- distinguishes all of them from "everybody was checked and nobody
		-- qualified". The other groups have no such ambiguity.
		local cause
		if actionFilter and standing == P.PROPOSED and plan.emptyCause then
			cause = plan.emptyCause[actionFilter]
		end
		if standingFilter == standing or cause then
			if not isCollapsed then
				out[#out + 1] = { kind = "empty",
					text = cause or format(L["STANDINGS_EMPTY"], L["STANDING_" .. standing:upper()]) }
			end
			out[headerAt].count = 0
		else
			out[headerAt] = nil
		end
	else
		out[headerAt].count = shown
	end
end

function UI.Rows(plan, standingFilter, actionFilter, searchText)
	local out = {}
	if not plan or not plan.context or not plan.context.rules then
		out[1] = { kind = "empty", text = L["ROSTER_NO_GUILD"] }
		return out
	end
	if (plan.members or 0) == 0 then
		out[1] = { kind = "empty", text = L["ROSTER_NO_CENSUS"] }
		return out
	end

	places = GK.Census and GK.Census.JoinPlaces and GK.Census.JoinPlaces() or {}
	local query = searchText ~= nil and searchText or filter.search
	local hexPreview = GK.Style.Hex("preview")
	local hexTip = GK.Style.Hex("tip")
	for _, standing in ipairs(GK.Policy.STANDINGS) do
		if not standingFilter or standingFilter == standing then
			AppendStandingRows(out, plan, standing, standingFilter, actionFilter, query, hexPreview, hexTip)
		end
	end

	local departed = GK.Census and GK.Census.Departed and GK.Census.Departed() or {}
	if standingFilter == DEPARTED or (not standingFilter and not actionFilter and #departed > 0) then
		AppendDepartedRows(out, departed, standingFilter, query)
	end

	if #out == 0 and query and query ~= "" then
		out[1] = { kind = "empty", text = L["STANDINGS_SEARCH_EMPTY"] }
	end

	return out
end

--- One line per action with its four counts, the action coloured by whether
--- the operator's rank may take it.
function UI.CountLines(plan)
	local lines = {}
	if not plan or not plan.counts then return lines end
	local P = GK.Policy
	local context = plan.context or {}
	local can = { promote = context.canPromote, demote = context.canDemote, kick = context.canRemove }
	local hexCan = GK.Style.Hex("promote")
	local hexCannot = GK.Style.Hex("muted")
	for _, action in ipairs(ACTIONS) do
		local c = plan.counts[action] or {}
		lines[#lines + 1] = format(L["STANDINGS_COUNT_LINE"],
			(can[action] and hexCan or hexCannot) .. L["ACTION_" .. action:upper()] .. "|r",
			c[P.ACTING] or 0, c[P.PROPOSED] or 0, c[P.HELD] or 0, c[P.EXCLUDED] or 0)
	end
	return lines
end

--- Live armed macro summary text and semantic tint name.
function UI.ArmedStatusText()
	local active = {}
	for _, action in ipairs(ACTIONS) do
		local run = GK.Macro and GK.Macro.Run and GK.Macro.Run(action)
		if run then
			local loaded = run.loaded and #run.loaded or 0
			local total = run.pending and #run.pending or loaded
			active[#active + 1] = { action = action, loaded = loaded, total = total }
		end
	end
	if #active == 0 then return L["STANDINGS_ARMED_NONE"], "muted" end
	if #active == 1 then
		local a = active[1]
		local spec = GK.Macro.SPEC[a.action]
		local macroName = spec and spec.macroName or a.action
		if a.total > a.loaded then
			return format(L["STANDINGS_ARMED_WAITING"], macroName, a.loaded, a.total), ACTION_TINTS[a.action]
		end
		return format(L["STANDINGS_ARMED_STATUS"], macroName, a.loaded), ACTION_TINTS[a.action]
	end
	local parts = {}
	for i = 1, #active do
		local a = active[i]
		local countStr = a.total > a.loaded and format("%d/%d", a.loaded, a.total) or tostring(a.loaded)
		parts[i] = format("%s (%s)", L[ACTION_LABEL_KEYS[a.action]], countStr)
	end
	return format(L["STANDINGS_ARMED_MULTI"], table.concat(parts, " · ")), "gold"
end

function UI.SetFilter(standing, action)
	filter.standing, filter.action = standing, action
	offset = 0
	UI.Refresh()
end

function UI.Filter() return filter.standing, filter.action end

local function LabelSorts()
	for key, b in pairs(UI.sortButtons or {}) do
		b:SetText(L[SORT_LABELS[key]] .. (key == sortKey and (sortDesc and " v" or " ^") or ""))
	end
end

--- Sorts each group by `key` (nil: the plan's order), kept across reloads.
function UI.SetSort(key, descending)
	if key and not GK.Demote.SORT_KEYS[key] then key = nil end
	sortKey, sortDesc = key, key and (descending and true or false) or false
	GK.Config.Set("ui.sortStandings", key and (key .. ":" .. (sortDesc and "desc" or "asc")) or "")
	offset = 0
	LabelSorts()
	UI.Refresh()
	return sortKey, sortDesc
end

--- A sort button's click: by that column, or reversed if it already is.
function UI.ClickSort(key)
	if sortKey == key then return UI.SetSort(key, not sortDesc) end
	return UI.SetSort(key, GK.Demote.DefaultDescending(key))
end

function UI.SortedBy() return sortKey, sortDesc end

--- Longest offline first within each group, or back to the usual order (2.5.16).
function UI.SetSortByOffline(on)
	UI.SetSort(on and "laston" or nil, true)
	return sortKey == "laston"
end

function UI.SetSearch(text)
	filter.search = text or ""
	offset = 0
	if searchBox and searchBox:GetText() ~= filter.search then
		searchBox:SetText(filter.search)
	end
	UI.Refresh()
end

-- Test-only, and known to reach-audit as such.
function UI.Search() return filter.search end

function UI.ToggleCollapse(standing)
	if not standing then return false end
	collapsed[standing] = not collapsed[standing] or nil
	UI.Refresh()
	return collapsed[standing] == true
end

-- Test-only, and known to reach-audit as such.
function UI.IsCollapsed(standing) return collapsed[standing] == true end

function UI.ToggleExpand(name)
	if not name then
		expanded = nil
		scrollToExpanded = false
	else
		expanded = (expanded == name) and nil or name
		scrollToExpanded = expanded ~= nil
	end
	UI.Refresh()
	return expanded
end

-- Test-only, and known to reach-audit as such.
function UI.Expanded() return expanded end

function UI.KeepMember(name, reason)
	if not name or name == "" then return false end
	local rules = GK.Policy.Rules()
	if not rules then return false end
	local short = GK.SplitFullName(name)
	local already = GK.Policy.Exemption(rules, short)
	if already and not reason then
		GK.Policy.SetExempt("names", name, false)
	else
		GK.Policy.SetExempt("names", name, true, nil, reason and { reason = reason } or nil)
	end
	if GK.RosterWindow and GK.RosterWindow.RefreshTabs then GK.RosterWindow.RefreshTabs() end
	UI.Refresh()
	return true
end

function UI.OpenRule(ruleId)
	if not ruleId or not (GK.RulesFrame and GK.RulesFrame.Show) then return false end
	GK.RulesFrame.Show()
	if GK.RulesFrame.Select then return GK.RulesFrame.Select(ruleId) end
	return true
end

function UI.OpenActionPage(action)
	if not action or not GK.IsActive(action) then return false end
	local tab = action == "kick" and "remove" or action
	if GK.RosterWindow and GK.RosterWindow.Open then
		return GK.RosterWindow.Open(tab)
	end
	local mod = ACTION_MODULES[action] and GK[ACTION_MODULES[action]]
	if mod and mod.Show then return mod.Show() end
	return false
end

function UI.ArmAction(action)
	local act = action or filter.action
	if not act then
		GK.Warn(L["STANDINGS_ARM_PICK_ACTION"])
		return false, L["STANDINGS_ARM_PICK_ACTION"]
	end
	local ok, count, left, total = GK.Roster.Arm(act)
	if not ok and count then
		GK.Warn(tostring(count))
	end
	UI.Refresh()
	return ok, count, left, total
end

function UI.DisarmAction(action)
	local act = action or filter.action
	if act then
		local ok, state = GK.Roster.Disarm(act)
		UI.Refresh()
		return ok, state
	end
	local anyOk, anyWaiting = false, nil
	for _, a in ipairs(ACTIONS) do
		if GK.Macro and GK.Macro.Run and GK.Macro.Run(a) then
			local ok, state = GK.Roster.Disarm(a)
			if ok then anyOk = true end
			if state == "waiting" then anyWaiting = "waiting" end
		end
	end
	UI.Refresh()
	return anyOk, anyWaiting
end

-- ---------------------------------------------------------------------------
-- Layout & button helpers
-- ---------------------------------------------------------------------------

local function FitButtonWidth(button, minWidth, pad)
	local fs = button.GetFontString and button:GetFontString()
	local sw = fs and fs.GetStringWidth and fs:GetStringWidth() or 0
	local width = math.max(minWidth, math.ceil(sw + (pad or 18)))
	button:SetWidth(width)
	return width
end

local function SetPillActive(button, active)
	if button.accent then button.accent:SetShown(active) end
	if button.activeFill then button.activeFill:SetShown(active) end
	local fs = button.GetFontString and button:GetFontString()
	if fs then
		GK.Style.Apply(fs, "HINT", active and (button.tint or "gold") or "tip")
	end
end

local function OpenContextMenu(row)
	local item = row.item
	if not item then return false end
	local actions = {}
	if item.ruleId and GK.RulesFrame and GK.RulesFrame.Show then
		actions[#actions + 1] = { L["STANDINGS_BTN_VIEW_RULE"], function() UI.OpenRule(item.ruleId) end }
	end
	if not item.departed and not item.isSelf then
		local label = item.kept and L["STANDINGS_BTN_UNEXEMPT"] or L["STANDINGS_BTN_EXEMPT"]
		actions[#actions + 1] = { label, function() UI.KeepMember(item.name) end }
	end
	if GK.WatchList and not item.watched and not item.isSelf then
		actions[#actions + 1] = { L["STANDINGS_BTN_WATCH"], function() UI.WatchMember(item.name, item.guid) end }
	end
	if item.forAction and GK.IsActive(item.forAction) and ACTION_OPEN_KEYS[item.forAction] then
		actions[#actions + 1] = { L[ACTION_OPEN_KEYS[item.forAction]], function() UI.OpenActionPage(item.forAction) end }
	end
	local menuUtil = rawget(_G, "MenuUtil")
	if #actions > 0 and menuUtil and menuUtil.CreateContextMenu then
		local ok = pcall(menuUtil.CreateContextMenu, row, function(_, root)
			if root.CreateTitle then root:CreateTitle(item.name or "") end
			for i = 1, #actions do
				root:CreateButton(actions[i][1], actions[i][2])
			end
		end)
		if ok then return true end
	end
	UI.ToggleExpand(item.name)
	return false
end

local function ShowMemberTooltip(row)
	local item = row.item
	if not (item and item.kind == "member") then return end
	GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
	GameTooltip:SetText(item.name or "")
	local meta = item.rankName or ""
	if item.level and item.level > 0 then
		local lvl = format("%s %d", L["DEMOTE_COL_LEVEL"], item.level)
		meta = meta ~= "" and (meta .. " · " .. lvl) or lvl
	end
	if meta ~= "" then
		GameTooltip:AddLine(meta, 1, 1, 1)
	end
	-- Their number in the guild (2026-12-09), the line the game's own roster shows on hover.
	if not item.departed and GK.JoinTip then
		local placeLine, how = GK.JoinTip.For(item.fullName or item.name)
		if placeLine then GameTooltip:AddLine(placeLine, 1, 0.82, 0) end
		if how then GameTooltip:AddLine(L["PLACE_HOW_" .. how:upper()], 0.7, 0.7, 0.7, true) end
	end
	if item.lastOnlineText and item.lastOnlineText ~= "" and item.lastOnlineText ~= "-" then
		local p = GK.Style.TINTS.preview
		GameTooltip:AddLine(L["LASTON_HEADER"] .. ": " .. item.lastOnlineText, p[1], p[2], p[3])
	end
	if item.joinedFullText and item.joinedFullText ~= "" then
		local t = GK.Style.TINTS.tip
		GameTooltip:AddLine(L["JOIN_HEADER"] .. ": " .. item.joinedFullText, t[1], t[2], t[3])
	end
	if item.reason and item.reason ~= "" then
		GameTooltip:AddLine(item.reason, 1, 1, 1, true)
	end
	GameTooltip:Show()
end

-- ---------------------------------------------------------------------------
-- Rows
-- ---------------------------------------------------------------------------

local function MakeDrawerButton(parent, onClick)
	local b = GK.CreateFrame("Button", nil, parent, "UIMenuButtonStretchTemplate")
	b:SetHeight(GK.Style.LinesHeight(1, "HINT", 20))
	local fs = b.GetFontString and b:GetFontString()
	if fs then GK.Style.Apply(fs, "HINT", "gold") end
	b:SetScript("OnClick", onClick)
	b:Hide()
	return b
end

local function CreateRow(parent)
	---@type table
	local row = CreateFrame("Button", nil, parent)
	row:SetWidth(WIDTH - 50)
	row:SetHeight(GK.Style.LinesHeight(1, "BODY", 24))
	if row.RegisterForClicks then row:RegisterForClicks("LeftButtonUp", "RightButtonUp") end
	row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight")
	row:SetScript("OnClick", function(self, mouseButton)
		if self.itemKind == "header" and self.standing then
			UI.ToggleCollapse(self.standing)
		elseif self.itemKind == "member" and self.memberName then
			if mouseButton == "RightButton" then
				OpenContextMenu(self)
			else
				UI.ToggleExpand(self.memberName)
			end
		end
	end)
	row:SetScript("OnEnter", ShowMemberTooltip)
	row:SetScript("OnLeave", function() GameTooltip:Hide() end)

	row.drawerBg = row:CreateTexture(nil, "BACKGROUND")
	row.drawerBg:SetAllPoints(row)
	if row.drawerBg.SetColorTexture then row.drawerBg:SetColorTexture(0.08, 0.08, 0.11, 0.85) end
	row.drawerBg:Hide()

	row.headerLine = row:CreateTexture(nil, "ARTWORK")
	row.headerLine:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 2, 0)
	row.headerLine:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", -2, 0)
	row.headerLine:SetHeight(1)
	if row.headerLine.SetColorTexture then
		local g = GK.Style.TINTS.gold
		row.headerLine:SetColorTexture(g[1], g[2], g[3], 0.25)
	end
	row.headerLine:Hide()

	row.icon = row:CreateTexture(nil, "ARTWORK")
	row.icon:SetSize(12, 12)
	row.icon:SetPoint("LEFT", row, "LEFT", 2, 0)
	row.icon:Hide()

	row.left = GK.Style.Text(row, "BODY")
	row.left:SetPoint("LEFT", row, "LEFT", 18, 0)
	row.left:SetPoint("RIGHT", row, "RIGHT", -4, 0)
	row.left:SetJustifyH("LEFT")
	row.left:SetWordWrap(false)

	local function Cell(role, tint, col)
		local fs = GK.Style.Text(row, role, "", tint)
		fs:SetPoint("LEFT", row, "LEFT", col.x, 0)
		fs:SetWidth(col.w)
		fs:SetJustifyH("LEFT")
		fs:SetWordWrap(false)
		fs:Hide()
		return fs
	end
	row.colPlace  = Cell("LABEL", nil, COLUMNS.place)
	row.colName   = Cell("BODY", nil, COLUMNS.name)
	row.colRank   = Cell("LABEL", nil, COLUMNS.rank)
	row.colLevel  = Cell("BODY", nil, COLUMNS.level)
	row.colSeen   = Cell("HINT", "preview", COLUMNS.laston)
	row.colJoined = Cell("HINT", "tip", COLUMNS.joined)
	row.colReason = GK.Style.Text(row, "HINT", "", "tip")
	row.colReason:SetPoint("LEFT", row, "LEFT", COLUMNS.reason.x, 0)
	row.colReason:SetPoint("RIGHT", row, "RIGHT", -4, 0)
	row.colReason:SetJustifyH("LEFT")
	row.colReason:SetWordWrap(false)
	row.colReason:Hide()
	row.cells = { row.colPlace, row.colName, row.colRank, row.colLevel, row.colSeen, row.colJoined, row.colReason }

	row.detailText = GK.Style.Text(row, "HINT", "", "tip")
	row.detailText:SetPoint("TOPLEFT", row, "TOPLEFT", 22, -4)
	row.detailText:SetPoint("TOPRIGHT", row, "TOPRIGHT", -22, -4)
	row.detailText:SetJustifyH("LEFT")
	if row.detailText.SetWordWrap then row.detailText:SetWordWrap(true) end
	row.detailText:Hide()

	row.btnRule = MakeDrawerButton(row, function(self)
		local p = self:GetParent()
		if p and p.ruleId then UI.OpenRule(p.ruleId) end
	end)
	row.btnExempt = MakeDrawerButton(row, function(self)
		local p = self:GetParent()
		if p and p.memberName then UI.KeepMember(p.memberName) end
	end)
	row.btnWatch = MakeDrawerButton(row, function(self)
		local p = self:GetParent()
		if p and p.memberName then UI.WatchMember(p.memberName, p.memberGuid) end
	end)
	row.btnOpen = MakeDrawerButton(row, function(self)
		local p = self:GetParent()
		if p and p.forAction then UI.OpenActionPage(p.forAction) end
	end)
	row.drawerButtons = { row.btnRule, row.btnExempt, row.btnWatch, row.btnOpen }

	return row
end

local function HideRowParts(row)
	row.drawerBg:Hide()
	row.headerLine:Hide()
	row.icon:Hide()
	row.left:Hide()
	row.detailText:Hide()
	for i = 1, #row.cells do row.cells[i]:Hide() end
	for i = 1, #row.drawerButtons do row.drawerButtons[i]:Hide() end
end

local function PaintMember(row, item)
	row.icon:SetSize(12, 12)
	GK.Style.SetDisclosure(row.icon, expanded ~= item.name)
	row.icon:Show()

	local nameRole = item.departed and "MUTED" or "BODY"
	GK.Style.Apply(row.colName, nameRole)
	row.colPlace:SetText(item.departed and "" or GK.Demote.PlaceText(item.joinPlace))
	row.colName:SetText((item.watchMark or "") .. (item.name or "?"))
	row.colRank:SetText(item.rankName or "")
	row.colLevel:SetText(item.level and item.level > 0 and tostring(item.level) or "")
	row.colSeen:SetText(item.lastOnlineText or "")
	row.colJoined:SetText(item.joinedText or "")

	local reasonText = item.reason or ""
	local P = GK.Policy
	if (item.standing == P.PROPOSED or item.standing == P.ACTING)
		and item.forAction and ACTION_TINTS[item.forAction] then
		local badge = GK.Style.Hex(ACTION_TINTS[item.forAction])
			.. "[" .. L[ACTION_LABEL_KEYS[item.forAction]] .. "]|r"
		reasonText = reasonText ~= "" and (badge .. " " .. reasonText) or badge
	end
	row.colReason:SetText(reasonText)
	for i = 1, #row.cells do row.cells[i]:Show() end
	return GK.Style.LinesHeight(1, "BODY", 24)
end

local function DetailBodyText(item)
	local fullText = item.text or ""
	if item.reason and item.reason ~= "" then
		fullText = fullText .. "\n" .. item.reason
	end
	return fullText
end

local function MeasureDetailTextHeight(fs, fullText)
	local _, newlines = fullText:gsub("\n", "\n")
	local measuredH = 0
	if fs then
		fs:SetText(fullText)
		measuredH = fs.GetStringHeight and fs:GetStringHeight() or 0
	end
	return math.max(GK.Style.LinesHeight(newlines + 1, "HINT", 16), math.ceil(measuredH))
end

local function OpenActionButtonLabel(action)
	local base = L[ACTION_OPEN_KEYS[action]]
	local counts = GK.Roster and GK.Roster.ReadyCounts and GK.Roster.ReadyCounts()
	local n = counts and counts[action] or 0
	if n > 0 then return format("%s (%d)", base, n) end
	return base
end

local function CollectDrawerButtons(row, item)
	local shownBtns = {}
	if item.ruleId and GK.RulesFrame and GK.RulesFrame.Show then
		row.btnRule:SetText(L["STANDINGS_BTN_VIEW_RULE"])
		shownBtns[#shownBtns + 1] = row.btnRule
	end
	if not item.departed and not item.isSelf then
		row.btnExempt:SetText(item.kept and L["STANDINGS_BTN_UNEXEMPT"] or L["STANDINGS_BTN_EXEMPT"])
		shownBtns[#shownBtns + 1] = row.btnExempt
	end
	if GK.WatchList and not item.watched and not item.isSelf then
		row.btnWatch:SetText(L["STANDINGS_BTN_WATCH"])
		shownBtns[#shownBtns + 1] = row.btnWatch
	end
	if item.forAction and GK.IsActive(item.forAction) and ACTION_OPEN_KEYS[item.forAction] then
		row.btnOpen:SetText(OpenActionButtonLabel(item.forAction))
		shownBtns[#shownBtns + 1] = row.btnOpen
	end
	return shownBtns
end

local function LayoutDrawerButtons(row, shownBtns, textH, apply)
	if #shownBtns == 0 then return 0, 0 end
	local btnH = GK.Style.LinesHeight(1, "HINT", 20)
	local rowW = row and row.GetWidth and row:GetWidth() or 0
	local maxRowRight = (rowW > 100 and rowW or (WIDTH - 50)) - 14
	local bx = 22
	local btnY = -(6 + textH + 4)
	local btnRows = 1
	for i = 1, #shownBtns do
		local b = shownBtns[i]
		local bw = FitButtonWidth(b, 52, 18)
		if bx > 22 and (bx + bw) > maxRowRight then
			bx = 22
			btnY = btnY - (btnH + 4)
			btnRows = btnRows + 1
		end
		if apply then
			b:SetHeight(btnH)
			b:ClearAllPoints()
			b:SetPoint("TOPLEFT", row, "TOPLEFT", bx, btnY)
			b:Show()
		end
		bx = bx + bw + 6
	end
	return btnRows, btnH
end

local function DetailHasButtons(item)
	return (item.ruleId ~= nil and GK.RulesFrame ~= nil and GK.RulesFrame.Show ~= nil)
		or (not item.departed and not item.isSelf)
		or (GK.WatchList and not item.watched and not item.isSelf)
		or (item.forAction ~= nil and GK.IsActive(item.forAction) and ACTION_OPEN_KEYS[item.forAction] ~= nil)
end

local function ItemHeight(item)
	if item.kind ~= "detail" then
		return GK.Style.LinesHeight(1, "BODY", 24)
	end
	local probeRow = rows and rows[1]
	local probe = probeRow and probeRow.detailText
	local textH = MeasureDetailTextHeight(probe, DetailBodyText(item))
	if not DetailHasButtons(item) then
		return 6 + textH + 6
	end
	if probeRow then
		local shownBtns = CollectDrawerButtons(probeRow, item)
		local btnRows, btnH = LayoutDrawerButtons(probeRow, shownBtns, textH, false)
		if btnRows > 0 then
			return 6 + textH + 4 + (btnRows * btnH) + ((btnRows - 1) * 4) + 6
		end
	end
	return 6 + textH + 4 + GK.Style.LinesHeight(1, "HINT", 20) + 6
end

local function ComputeOverflow(items, listHeight, poolSize)
	local n = #items
	if n == 0 then return 0 end
	local availH = (listHeight or 320) - 8
	local used = 0
	local fitCount = 0
	for j = n, 1, -1 do
		local h = ItemHeight(items[j])
		if fitCount > 0 and (used + h) > availH then
			break
		end
		used = used + h
		fitCount = fitCount + 1
		if poolSize and fitCount >= poolSize then
			break
		end
	end
	return math.max(0, n - fitCount)
end

local function EnsureExpandedOffset(items, targetName, curOffset, overflow, listHeight, poolSize)
	if not targetName then return curOffset end
	local memberIdx, detailIdx
	for i = 1, #items do
		if items[i].kind == "member" and items[i].name == targetName then
			memberIdx = i
			if items[i + 1] and items[i + 1].kind == "detail" and items[i + 1].name == targetName then
				detailIdx = i + 1
			end
			break
		end
	end
	if not memberIdx or not detailIdx then return curOffset end
	local availH = (listHeight or 320) - 8
	local off = math.max(0, math.min(curOffset, overflow))
	if memberIdx <= off then
		off = math.min(overflow, memberIdx - 1)
	end
	local function fits(startOff)
		if poolSize and (detailIdx - startOff) > poolSize then return false end
		local used = 0
		for k = startOff + 1, detailIdx do
			used = used + ItemHeight(items[k])
			if used > availH then return false end
		end
		return true
	end
	while off < overflow and (off + 1) < memberIdx and not fits(off) do
		off = off + 1
	end
	return off
end

local function PaintDetail(row, item)
	row.drawerBg:Show()
	local textH = MeasureDetailTextHeight(row.detailText, DetailBodyText(item))
	row.detailText:Show()

	local shownBtns = CollectDrawerButtons(row, item)
	local btnRows, btnH = LayoutDrawerButtons(row, shownBtns, textH, true)
	if btnRows == 0 then
		return 6 + textH + 6
	end
	return 6 + textH + 4 + (btnRows * btnH) + ((btnRows - 1) * 4) + 6
end

local function Paint(row, item)
	HideRowParts(row)
	row.item = item
	row.itemKind = item.kind
	row.standing = item.standing
	row.memberName = item.name
	row.memberGuid = item.guid
	row.ruleId = item.ruleId
	row.forAction = item.forAction

	if item.kind == "header" then
		row.icon:SetSize(14, 14)
		GK.Style.SetDisclosure(row.icon, item.collapsed == true)
		row.icon:Show()
		row.headerLine:Show()
		GK.Style.Apply(row.left, "LABEL")
		row.left:ClearAllPoints()
		row.left:SetPoint("LEFT", row, "LEFT", 20, 0)
		row.left:SetPoint("RIGHT", row, "RIGHT", -4, 0)
		local label = item.count and format("%s (%d)", item.text, item.count) or item.text
		row.left:SetText(label)
		row.left:Show()
		return GK.Style.LinesHeight(1, "BODY", 24)
	elseif item.kind == "empty" then
		GK.Style.Apply(row.left, "MUTED")
		row.left:ClearAllPoints()
		row.left:SetPoint("LEFT", row, "LEFT", 22, 0)
		row.left:SetPoint("RIGHT", row, "RIGHT", -4, 0)
		row.left:SetText(item.text or "")
		row.left:Show()
		return GK.Style.LinesHeight(1, "BODY", 24)
	elseif item.kind == "detail" then
		return PaintDetail(row, item)
	else
		return PaintMember(row, item)
	end
end

local function UpdateRows()
	local y = 4
	local maxH = (list and list:GetHeight() or 320) - 4
	local shown = 0
	local full = false
	for i = 1, #rows do
		local row = rows[i]
		local item = not full and rendered[i + offset] or nil
		if not item then
			row.item = nil
			row.itemKind = nil
			row.memberName = nil
			row:Hide()
		else
			local h = Paint(row, item)
			if shown > 0 and (y + h) > maxH then
				full = true
				row.item = nil
				row.itemKind = nil
				row.memberName = nil
				row:Hide()
			else
				row:ClearAllPoints()
				row:SetPoint("TOPLEFT", list, "TOPLEFT", 6, -y)
				row:SetPoint("TOPRIGHT", list, "TOPRIGHT", -24, -y)
				row:SetHeight(h)
				row:Show()
				y = y + h
				shown = shown + 1
			end
		end
	end
end

local function LayoutHeader(plan)
	local top = frame.contentTop or 0
	local pillH = GK.Style.LinesHeight(1, "HINT", 20)
	local searchH = GK.Style.LinesHeight(1, "INPUT", 20)
	local btnH = GK.Style.LinesHeight(1, "BODY", 22)
	local colH = GK.Style.LinesHeight(1, "HINT", 18)
	local P = GK.Policy

	searchBox:SetHeight(searchH)

	-- Row 1: capability-gated action pills (left) + SearchBoxTemplate (right)
	local searchLeft = WIDTH - 14 - 156 - 8
	local rowX, rowY = 14, top
	for _, b in ipairs(actionButtons) do
		if b.clears then
			b:SetText(L["STANDINGS_FILTER_ALL"])
			b:Show()
		elseif GK.IsActive(b.action) then
			local c = plan and plan.counts and plan.counts[b.action] or {}
			local total = (c[P.ACTING] or 0) + (c[P.PROPOSED] or 0)
			b:SetText(format("%s (%d)", L[ACTION_LABEL_KEYS[b.action]], total))
			b:Show()
		else
			b:Hide()
		end
		if b:IsShown() then
			b:SetHeight(pillH)
			local w = FitButtonWidth(b, 36, 18)
			local limit = (rowY == top) and searchLeft or (WIDTH - 14)
			if rowX > 14 and (rowX + 4 + w) > limit then
				rowX = 14
				rowY = rowY - ((rowY == top) and math.max(pillH, searchH) or pillH) - 4
			end
			b:ClearAllPoints()
			b:SetPoint("TOPLEFT", frame, "TOPLEFT", rowX, rowY)
			rowX = rowX + w + 4
		end
	end

	-- Row 2: standing filter pills with wrap guard
	local row1Bottom = (rowY == top) and (top - math.max(pillH, searchH)) or (rowY - pillH)
	local stY = row1Bottom - 6
	rowX = 14
	for _, b in ipairs(standingButtons) do
		b:SetHeight(pillH)
		local w = FitButtonWidth(b, 44, 18)
		if rowX > 14 and (rowX + 4 + w) > (WIDTH - 14) then
			rowX = 14
			stY = stY - pillH - 4
		end
		b:ClearAllPoints()
		b:SetPoint("TOPLEFT", frame, "TOPLEFT", rowX, stY)
		rowX = rowX + w + 4
	end

	-- Row 3: live armed status pill + Arm / Disarm buttons
	local row3Y = stY - pillH - 6
	disarmButton:ClearAllPoints()
	disarmButton:SetHeight(btnH)
	local disarmW = FitButtonWidth(disarmButton, 68, 18)
	disarmButton:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -14, row3Y)

	armButton:ClearAllPoints()
	armButton:SetHeight(btnH)
	local armW = FitButtonWidth(armButton, 74, 18)
	armButton:SetPoint("RIGHT", disarmButton, "LEFT", -6, 0)

	local statusW = math.max(120, WIDTH - 14 - 14 - disarmW - 6 - armW - 10)
	local oneLineH = GK.Style.LinesHeight(1, "HINT", 14)
	armedStatus:ClearAllPoints()
	armedStatus:SetWidth(statusW)
	if armedStatus.SetHeight then armedStatus:SetHeight(0) end
	local measuredH = armedStatus.GetStringHeight and math.ceil(armedStatus:GetStringHeight()) or 0
	local statusH = math.max(oneLineH, measuredH > 0 and (measuredH + 2) or oneLineH)
	local statusOffset = (measuredH <= oneLineH) and math.max(2, math.floor((btnH - oneLineH) / 2) + 2) or 2
	armedStatus:SetPoint("TOPLEFT", frame, "TOPLEFT", 14, row3Y - statusOffset)
	armedStatus:SetPoint("TOPRIGHT", armButton, "TOPLEFT", -10, -statusOffset)
	if armedStatus.SetHeight then armedStatus:SetHeight(statusH) end

	-- Aligned column header strip
	local row3H = math.max(btnH, statusOffset + statusH)
	local colY = row3Y - row3H - 6
	for _, key in ipairs(SORTS) do
		local b = UI.sortButtons[key]
		local col = COLUMNS[key]
		b:ClearAllPoints()
		b:SetSize(col.w, colH)
		b:SetPoint("TOPLEFT", frame, "TOPLEFT", 16 + col.x - 2, colY)
	end
	reasonHeader:ClearAllPoints()
	reasonHeader:SetPoint("TOPLEFT", frame, "TOPLEFT", 16 + COLUMNS.reason.x, colY - 2)
	reasonHeader:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -38, colY - 2)

	local listTopY = colY - colH - 2
	local hasGate = plan and plan.gated and plan.gated > 0
	if hasGate then
		gate:SetText(format(L["STANDING_RANK_GATE"], plan.gated))
		gate:Show()
	else
		gate:SetText("")
		gate:Hide()
	end

	armHelp:ClearAllPoints()
	armHelp:SetWidth(WIDTH - 28)
	armHelp:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 14, 10)
	armHelp:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -14, 10)
	local armHelpH = math.max(GK.Style.LinesHeight(2, "HINT", 28),
		math.ceil(armHelp.GetStringHeight and armHelp:GetStringHeight() or 0))

	gate:ClearAllPoints()
	gate:SetWidth(WIDTH - 28)
	gate:SetPoint("BOTTOMLEFT", armHelp, "TOPLEFT", 0, 4)
	gate:SetPoint("BOTTOMRIGHT", armHelp, "TOPRIGHT", 0, 4)
	local gateH = hasGate and math.max(GK.Style.LinesHeight(1, "MUTED", 18),
		math.ceil(gate.GetStringHeight and gate:GetStringHeight() or 0)) or 0

	local footerH = 10 + armHelpH + (hasGate and (4 + gateH) or 0) + 6
	local paneH = frame.GetHeight and frame:GetHeight() or 0
	if paneH < 200 then paneH = HEIGHT end
	local availListH = math.max(180, math.floor(paneH + listTopY - footerH))

	list:ClearAllPoints()
	list:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, listTopY)
	list:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -10, listTopY)
	if hasGate then
		list:SetPoint("BOTTOMLEFT", gate, "TOPLEFT", -4, 6)
		list:SetPoint("BOTTOMRIGHT", gate, "TOPRIGHT", 4, 6)
	else
		list:SetPoint("BOTTOMLEFT", armHelp, "TOPLEFT", -4, 6)
		list:SetPoint("BOTTOMRIGHT", armHelp, "TOPRIGHT", 4, 6)
	end
	list:SetHeight(availListH)
end

local function UpdateArmControls(plan)
	local P = GK.Policy
	local statusText, statusTint = UI.ArmedStatusText()
	GK.Style.Apply(armedStatus, "HINT", statusTint)
	armedStatus:SetText(statusText)

	local inCombat = GK.API.InCombatLockdown and GK.API.InCombatLockdown() or false
	if filter.action == nil then
		armButton:SetText(L["STANDINGS_ARM"])
		armButton:SetEnabled(false)
	else
		local proposed = plan and plan.counts and plan.counts[filter.action]
			and plan.counts[filter.action][P.PROPOSED] or 0
		armButton:SetText(format(L["STANDINGS_ARM_ACTION"], L[ACTION_LABEL_KEYS[filter.action]], proposed))
		armButton:SetEnabled(GK.IsActive(filter.action) and proposed > 0 and not inCombat)
	end

	local canDisarm = false
	if filter.action then
		canDisarm = GK.Macro and GK.Macro.Run and GK.Macro.Run(filter.action) ~= nil
	else
		for _, a in ipairs(ACTIONS) do
			if GK.Macro and GK.Macro.Run and GK.Macro.Run(a) then canDisarm = true break end
		end
	end
	disarmButton:SetEnabled(canDisarm)
end

local function Refresh()
	if not frame or not frame:IsVisible() then return end
	if filter.action and not GK.IsActive(filter.action) then filter.action = nil end
	local plan = GK.Roster.Standings()
	lastPlan = plan
	rendered = UI.Rows(plan, filter.standing, filter.action)

	UpdateArmControls(plan)
	LayoutHeader(plan)

	for _, button in ipairs(filterButtons) do
		local on
		if button.clears then
			on = filter.standing == nil and filter.action == nil
		elseif button.standing then
			on = button.standing == filter.standing
		else
			on = button.action == filter.action
		end
		button:SetEnabled(true)
		SetPillActive(button, on)
	end

	local overflow = ComputeOverflow(rendered, list:GetHeight(), #rows)
	if scrollToExpanded then
		scrollToExpanded = false
		offset = EnsureExpandedOffset(rendered, expanded, offset, overflow, list:GetHeight(), #rows)
	end
	if offset > overflow then offset = overflow end
	syncingSlider = true
	slider:SetMinMaxValues(0, overflow)
	slider:SetValue(offset)
	syncingSlider = false
	if overflow > 0 then slider:Show() else slider:Hide() end
	UpdateRows()
end

UI.Refresh = Refresh

-- ---------------------------------------------------------------------------
-- Construction
-- ---------------------------------------------------------------------------

local function Build(parent)
	local baseH = GK.Style.LinesHeight(1, "BODY", 24)
	local initialListHeight = VISIBLE_ROWS * baseH + 8
	local host = parent or (GK.RosterWindow and GK.RosterWindow.PaneHost and GK.RosterWindow.PaneHost()) or nil
	frame = GK.CreateFrame("Frame", "GuildKeeperStandingsFrame", host)
	frame:SetSize(WIDTH, HEIGHT)
	if host then
		frame:SetPoint("TOPLEFT", host, "TOPLEFT", 0, 0)
		frame:SetPoint("BOTTOMRIGHT", host, "BOTTOMRIGHT", 0, 0)
	end
	frame.contentTop = -8
	frame:Hide()
	local top = frame.contentTop or -8

	searchBox = GK.CreateFrame("EditBox", nil, frame, "SearchBoxTemplate")
	searchBox:SetSize(156, GK.Style.LinesHeight(1, "INPUT", 20))
	searchBox:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -14, top)
	searchBox:SetAutoFocus(false)
	searchBox:HookScript("OnEscapePressed", searchBox.ClearFocus)
	searchBox:HookScript("OnEnterPressed", searchBox.ClearFocus)
	searchBox:HookScript("OnTextChanged", function(self)
		local text = self:GetText() or ""
		if filter.search ~= text then
			UI.SetSearch(text)
		end
	end)
	frame.searchBox = searchBox

	disarmButton = GK.CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
	disarmButton:SetSize(74, 22)
	disarmButton:SetText(L["STANDINGS_DISARM"])
	disarmButton:SetScript("OnClick", function() UI.DisarmAction() end)
	frame.disarmButton = disarmButton

	armButton = GK.CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
	armButton:SetSize(74, 22)
	armButton:SetText(L["STANDINGS_ARM"])
	if armButton.SetMotionScriptsWhileDisabled then armButton:SetMotionScriptsWhileDisabled(true) end
	armButton:SetScript("OnClick", function() UI.ArmAction() end)
	armButton:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		local tip
		if GK.API.InCombatLockdown and GK.API.InCombatLockdown() then
			tip = L["STANDINGS_ARM_COMBAT"]
		elseif filter.action == nil then
			tip = L["STANDINGS_ARM_PICK_ACTION"]
		else
			tip = L["STANDINGS_ARM_TIP"]
		end
		GameTooltip:AddLine(tip, 1, 1, 1, true)
		GameTooltip:Show()
	end)
	armButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
	frame.armButton = armButton

	armedStatus = GK.Style.Text(frame, "HINT", L["STANDINGS_ARMED_NONE"], "muted")
	armedStatus:SetJustifyH("LEFT")
	if armedStatus.SetWordWrap then armedStatus:SetWordWrap(true) end
	frame.armedStatus = armedStatus

	-- Filter pills: toggleable lit pills (never disabled for active selection).
	actionButtons, standingButtons, filterButtons = {}, {}, {}
	local function MakeFilter(text, standing, action, clears, tint)
		---@type table
		local button = GK.CreateFrame("Button", nil, frame, "UIMenuButtonStretchTemplate")
		button:SetSize(48, 20)
		button:SetText(text)
		local fs = button.GetFontString and button:GetFontString()
		if fs then GK.Style.Apply(fs, "HINT", "tip") end
		local c = GK.Style.TINTS[tint or "gold"] or GK.Style.TINTS.gold
		local fill = button:CreateTexture(nil, "BACKGROUND")
		fill:SetAllPoints(button)
		if fill.SetColorTexture then fill:SetColorTexture(c[1], c[2], c[3], 0.14) end
		fill:Hide()
		local accent = button:CreateTexture(nil, "OVERLAY")
		accent:SetPoint("BOTTOMLEFT", button, "BOTTOMLEFT", 2, 1)
		accent:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", -2, 1)
		accent:SetHeight(2)
		if accent.SetColorTexture then accent:SetColorTexture(c[1], c[2], c[3], 0.95) end
		accent:Hide()
		button.activeFill, button.accent, button.tint = fill, accent, tint or "gold"
		button.standing, button.action, button.clears = standing, action, clears
		button:SetScript("OnClick", function(self)
			if self.clears then UI.SetFilter(nil, nil) return end
			-- A standing pill keeps the action filter, and re-clicking clears its own dimension.
			if self.standing ~= nil then
				if filter.standing == self.standing then UI.SetFilter(nil, filter.action) return end
				UI.SetFilter(self.standing, filter.action)
			else
				if filter.action == self.action then UI.SetFilter(filter.standing, nil) return end
				UI.SetFilter(filter.standing, self.action)
			end
		end)
		filterButtons[#filterButtons + 1] = button
		return button
	end

	local allBtn = MakeFilter(L["STANDINGS_FILTER_ALL"], nil, nil, true, "gold")
	allBtn:SetScript("OnEnter", function(self)
		local lines = UI.CountLines(lastPlan or GK.Roster.Standings())
		if #lines == 0 then return end
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetText(L["OPT_SECTION_STANDINGS"])
		for i = 1, #lines do GameTooltip:AddLine(lines[i], 1, 1, 1) end
		GameTooltip:Show()
	end)
	allBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)
	actionButtons[#actionButtons + 1] = allBtn

	for _, action in ipairs(ACTIONS) do
		local btn = MakeFilter(format("%s (0)", L[ACTION_LABEL_KEYS[action]]), nil, action, false, ACTION_TINTS[action])
		actionButtons[#actionButtons + 1] = btn
	end
	for _, standing in ipairs(GK.Policy.STANDINGS) do
		local btn = MakeFilter(L["STANDING_" .. standing:upper()], standing, nil, false, STANDING_TINTS[standing])
		standingButtons[#standingButtons + 1] = btn
	end
	standingButtons[#standingButtons + 1] = MakeFilter(L["STANDINGS_DEPARTED"], DEPARTED, nil, false, STANDING_TINTS.departed)
	frame.actionButtons = actionButtons
	frame.standingButtons = standingButtons

	-- Sortable column header buttons aligned over the row columns.
	local saved = GK.Config.Get("ui.sortStandings")
	if type(saved) == "string" and saved ~= "" then sortKey, sortDesc = GK.Demote.ParseSort(saved) end
	UI.sortButtons = {}
	colHeaderFrames = {}
	for _, key in ipairs(SORTS) do
		---@type table
		local b = GK.CreateFrame("Button", nil, frame)
		b:SetSize(COLUMNS[key].w, 18)
		b:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight")
		local label = GK.Style.Text(b, "HINT", L[SORT_LABELS[key]], "gold", "OVERLAY")
		label:SetPoint("LEFT", b, "LEFT", 2, 0)
		label:SetPoint("RIGHT", b, "RIGHT", -2, 0)
		label:SetJustifyH("LEFT")
		label:SetWordWrap(false)
		b.label = label
		function b:SetText(text) self.label:SetText(text) end
		function b:GetText() return self.label:GetText() end
		b:SetScript("OnClick", function() UI.ClickSort(key) end)
		b:SetScript("OnEnter", function(self)
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			GameTooltip:AddLine(L["SORT_TIP"], 1, 1, 1, true)
			GameTooltip:Show()
		end)
		b:SetScript("OnLeave", function() GameTooltip:Hide() end)
		UI.sortButtons[key] = b
		colHeaderFrames[#colHeaderFrames + 1] = b
	end
	UI.sortButton = UI.sortButtons.laston   -- the 2.5.16 name
	reasonHeader = GK.Style.Text(frame, "HINT", L["STANDINGS_COL_REASON"], "gold", "OVERLAY")
	reasonHeader:SetJustifyH("LEFT")
	reasonHeader:SetWordWrap(false)

	list = GK.CreateFrame("Frame", nil, frame, "InsetFrameTemplate")
	list:SetHeight(initialListHeight)
	frame.list = list

	rows = {}
	for i = 1, VISIBLE_ROWS + 3 do rows[i] = CreateRow(list) end
	frame.rows = rows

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
		if syncingSlider then return end
		offset = math.floor(value + 0.5)
		UpdateRows()
	end)
	frame.slider = slider
	list:EnableMouseWheel(true)
	list:SetScript("OnMouseWheel", function(_, delta)
		slider:SetValue(slider:GetValue() - delta)
	end)

	-- The rank gate, said once, where the list is.
	gate = GK.Style.Text(frame, "MUTED")
	gate:SetPoint("TOPLEFT", list, "BOTTOMLEFT", 4, -6)
	gate:SetPoint("TOPRIGHT", list, "BOTTOMRIGHT", -4, -6)
	gate:SetJustifyH("LEFT")
	if gate.SetWordWrap then gate:SetWordWrap(true) end
	gate:Hide()
	frame.gate = gate

	-- WHAT ARM DOES, on the page (2.5.16). Stacked cleanly below gate when gate is shown.
	armHelp = GK.Style.Text(frame, "HINT", L["STANDINGS_ARM_HELP"], "tip")
	armHelp:SetWidth(WIDTH - 28)
	armHelp:SetJustifyH("LEFT")
	armHelp:SetWordWrap(true)
	armHelp:SetPoint("TOPLEFT", list, "BOTTOMLEFT", 4, -6)
	UI.armHelp = armHelp
	frame.armHelp = armHelp

	LabelSorts()
	LayoutHeader(nil)
	frame:SetScript("OnShow", Refresh)
end

-- ---------------------------------------------------------------------------
-- Visibility and lifecycle
-- ---------------------------------------------------------------------------

function UI.Page(parent)
	if not frame then Build(parent) end
	return frame
end

function UI.Show()
	if GK.RosterWindow and GK.RosterWindow.Open then
		return GK.RosterWindow.Open("standings")
	end
	return false
end

function UI:OnEnable()
	if refreshHandler then return end
	refreshHandler = Refresh
	GK.Bus.Subscribe("changed", refreshHandler)
end

function UI:OnDisable()
	if refreshHandler then
		GK.Bus.Unsubscribe("changed", refreshHandler)
		refreshHandler = nil
	end
end

-- ---------------------------------------------------------------------------
-- Join places on the game's tooltip (2.9.2)
-- ---------------------------------------------------------------------------
--
-- In this file rather than one of its own because a new file in the .toc takes a full restart of the
-- game, and this release is meant to need only a /reload. It sits with the Standings page because both
-- show what the census knows about a member's time in the guild.
-- A guild member's place in join order, on the game's own tooltip (2.9.2).
--
-- The guild lead, 2026-11-23, yes to: "show each member's join number in the game, in a tooltip (not the
-- public notes), like '#123, joined 11 Nov', kept up to date as people join and leave". The number is
-- Census.JoinPlace: the place among the people in the guild NOW, in join order, so it is worked out on
-- every tooltip and never stored.
--
-- WHERE IT SHOWS. Hovering a member in the Guild & Communities roster, and hovering a guild member in
-- the world (their unit tooltip). Both are the one GameTooltip, so one watcher serves both.
--
-- WHY A WATCHER AND NOT A HOOK. GuildKeeper's own boundary rule (no-hook-outside-the-wrapper) allows no
-- new hooksecurefunc or HookScript on Blizzard's frames outside the core's wrapper, and the wrapper is for
-- members, which this is not. So this file owns one frame of its own and, while the tooltip is up, looks
-- at who it is about: a roster entry (its GetMemberInfo, or the old roster's guildIndex) or a unit. It
-- adds its one line when the tooltip does not already carry it, and adds it again when the game rebuilds
-- the tooltip. It changes nothing of Blizzard's, so it cannot taint the roster's own buttons.
--
-- WHAT IT CANNOT SEE. A member the census has never read (GuildKeeper reads the roster on login and on
-- every roster update, so only a join in the last moments), and anyone outside his own guild. Neither
-- gets a line, never a wrong one.

local JoinTip = GK.NewModule("JoinTip", "roster")

-- Enum.ClubType.Guild. Written out because the type stubs carry no Enum.ClubType.
local CLUB_GUILD = 2

local driver
local seen = { owner = nil, name = nil, count = -1 }

--- "11 Nov", with the year only when it is not this year's. The day without a leading zero.
local function Day(at, now)
	local day = tostring(tonumber(date("%d", at))) .. " " .. date("%b", at)
	if date("%Y", at) ~= date("%Y", now or GK.Now()) then day = day .. " " .. date("%Y", at) end
	return day
end

--- The tooltip line for a place and a census record: "#12, joined 11 Nov". A floor (already in the
--- guild when GuildKeeper first looked) reads "joined before 10 Nov", one bracketed between two roster
--- reads "joined ~11 Nov", as the Promote and Demote pages show them.
function JoinTip.Text(place, record, now)
	if type(place) ~= "number" or type(record) ~= "table" then return nil end
	local at = record.joinedAt or record.firstSeen
	if type(at) ~= "number" then return format(L["JOIN_TIP_NO_DATE"], place) end
	local day = Day(at, now)
	if record.tenureFrom == GK.Census.SINCE then day = format(L["JOIN_BEFORE"], day)
	elseif record.tenureFrom == GK.Census.OBSERVED then day = format(L["JOIN_ABOUT"], day) end
	return format(L["JOIN_TIP"], place, day)
end

--- The line for a member by name, or nil when they are not a current member.
function JoinTip.For(name, now)
	if type(name) ~= "string" or name == "" then return nil end
	local place, record, how = GK.Census.JoinPlace(name, nil, now)
	if not place then return nil end
	return JoinTip.Text(place, record, now), how
end

--- Who a tooltip owner stands for: a Guild & Communities roster entry, an old roster button, or nil.
function JoinTip.OwnerName(owner)
	if type(owner) ~= "table" then return nil end
	if type(owner.GetMemberInfo) == "function" then
		local ok, info = pcall(owner.GetMemberInfo, owner)
		if not ok or type(info) ~= "table" or type(info.name) ~= "string" then return nil end
		-- A community that is not the guild may hold someone of the same name; only the guild's
		-- roster counts. Older clients leave clubType out: then a guild rank says it is the guild.
		if info.clubType ~= nil and info.clubType ~= CLUB_GUILD then return nil end
		if info.clubType == nil and info.guildRank == nil and info.guildRankOrder == nil then return nil end
		return info.name
	end
	if type(owner.guildIndex) == "number" then
		local name = GK.API.GetGuildRosterInfo(owner.guildIndex)
		return name
	end
	return nil
end

--- True for a value addon code may not hand to the client: a SECRET value. In
--- some places (combat, restricted tooltips) the client gives the tooltip a
--- secret unit, and UnitIsInMyGuild raises on it from addon code: "Secret values
--- are only allowed during untainted execution for this argument" (2026-11-24,
--- many times a second in chat). issecretvalue and canaccessvalue are used
--- where the client has them; where it has neither, nothing is secret.
function JoinTip.Unreadable(v)
	if GK.API.IsSecret and GK.API.IsSecret(v) then return true end
	local canAccess = _G.canaccessvalue
	if type(canAccess) == "function" then
		local ok, yes = pcall(canAccess, v)
		if not ok or not yes then return true end
	end
	return false
end

--- Who the tooltip is about: a guild member's unit first, else its owner. A
--- secret unit is not known: no line, and nothing is asked of the client.
local function Subject(tip)
	if type(tip.GetUnit) == "function" then
		local _, unit = tip:GetUnit()
		if unit ~= nil and JoinTip.Unreadable(unit) then return nil end
		if unit then
			if GK.API.UnitIsInMyGuild and not GK.API.UnitIsInMyGuild(unit) then return nil end
			-- GK.API.UnitName joins Forever's (first, surname) into the census's "First Surname".
			local name = GK.API.UnitName(unit)
			if name ~= nil and JoinTip.Unreadable(name) then return nil end
			return name
		end
	end
	return JoinTip.OwnerName(tip:GetOwner())
end

--- Whether the tooltip already shows `text` on one of its lines.
local function Carries(tip, text)
	local base = tip.GetName and tip:GetName()
	if not base then return false end
	for i = 1, tip:NumLines() do
		local region = _G[base .. "TextLeft" .. i]
		if region and region:GetText() == text then return true end
	end
	return false
end

--- One look at the tooltip: adds the line when it is about a current member and does not carry it.
--- Returns the text added, or nil. Cheap when nothing changed: the owner, the subject and the line
--- count are compared first, and a tooltip the game has not touched is left alone.
function JoinTip.Step(tip)
	tip = tip or GameTooltip
	if not tip or not tip:IsShown() then
		seen.owner, seen.name, seen.count = nil, nil, -1
		return nil
	end
	local owner, count = tip:GetOwner(), tip:NumLines()
	local name = Subject(tip)
	if owner == seen.owner and name == seen.name and count == seen.count then return nil end
	seen.owner, seen.name, seen.count = owner, name, count
	local text = JoinTip.For(name)
	if not text or Carries(tip, text) then return nil end
	tip:AddLine(text, 0.6, 0.8, 1)
	tip:Show()
	seen.count = tip:NumLines()
	return text
end

function JoinTip.Reset()
	seen.owner, seen.name, seen.count = nil, nil, -1
end

local function TipStep() JoinTip.Step(GameTooltip) end

function JoinTip:OnEnable()
	GK.BindAPI("UnitIsInMyGuild", { "UnitIsInMyGuild" }, function() return true end)
	-- A CHILD OF THE GAME TOOLTIP (0.15.10): the client calls a frame's OnUpdate script for every frame it draws, but
	-- only while the frame is shown, and a child is shown only while its parent is. So the look at the tooltip runs
	-- while one is up and costs nothing the rest of the time. No hook on Blizzard's tooltip is needed (see the
	-- rule above). Showing and hiding the tooltip is what clears what was seen, as the step did when it found the tooltip hidden.
	if not driver then driver = CreateFrame("Frame", nil, GameTooltip) end
	JoinTip.Reset()
	driver:SetScript("OnShow", JoinTip.Reset)
	driver:SetScript("OnHide", JoinTip.Reset)
	driver:SetScript("OnUpdate", TipStep)
end

function JoinTip:OnDisable()
	if driver then
		driver:SetScript("OnUpdate", nil)
		driver:SetScript("OnShow", nil)
		driver:SetScript("OnHide", nil)
	end
	JoinTip.Reset()
end
