select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/DemoteFrame.lua" -- stamp
-- DemoteFrame.lua
-- Layer: UI. Two pages of the options panel built by one function: "Demote
-- Members" (2.5.14; the GuildDemote window until then) and "Remove Members"
-- (2.5.16). Pick people, press once per person. The roster, the rules and the
-- queues are Roster/Demote.lua.
--
-- Each page has: search, Online only, a row of filters (2.8.3: rank, join
-- date, and Last online or Next rank), a tick per member (greyed with the
-- reason when this character cannot act on them), sortable columns, the one
-- secure button, Skip this one, Clear picks, Refresh. The list is
-- UI/ListView.lua: it scrolls by the pixel and only draws; the filter and
-- the sort run here, when the roster, a filter or the sort changes.
-- Clicking "Last online" sorts longest-offline first (the guild lead,
-- 2026-11-20: "this should show last online as a col, and show in number of
-- days/hours"); clicking it again goes back to rank order. The Remove page
-- adds "Tick the inactive (N)", the members the inactive check proposes
-- ("and i should have one for kicking"). Nothing is removed or demoted without
-- a press per person.

local _, GK = ...
local L = GK.L

local WIDTH, HEIGHT = 708, 558
local ROW_H = 20

-- The columns, in order, with their x offset in a row and their width
-- (2.5.18). Demote and Remove keep Last online and add Join date; Promote
-- has Join date in its place (the guild lead, 2026-11-21: "instead of last
-- online i need join date").
local COLUMNS = {
	-- "#" first on every page (2026-12-09): the member's place in the guild by join date, 1 the longest in
	-- the guild. The guild lead: "i want to see what number everyone is in the guild in the roster".
	full = {
		{ key = "place", label = "PLACE_HEADER", x = 26, w = 38 },
		{ key = "name", label = "DEMOTE_COL_NAME", x = 70, w = 140 },
		{ key = "rank", label = "DEMOTE_COL_RANK", x = 216, w = 104 },
		{ key = "level", label = "DEMOTE_COL_LEVEL", x = 326, w = 50 },
		{ key = "laston", label = "STANDINGS_COL_SEEN", x = 382, w = 116 },
		{ key = "joined", label = "JOIN_HEADER", x = 504, w = 156 },
	},
	-- And "Next rank" (2.6.0): due, or held and why ("hasn't said in Discord
	-- which character this is"), from the same rules the pass uses.
	promote = {
		{ key = "place", label = "PLACE_HEADER", x = 26, w = 38 },
		{ key = "name", label = "DEMOTE_COL_NAME", x = 70, w = 116 },
		{ key = "rank", label = "DEMOTE_COL_RANK", x = 192, w = 82 },
		{ key = "level", label = "DEMOTE_COL_LEVEL", x = 280, w = 50 },
		{ key = "joined", label = "JOIN_HEADER", x = 336, w = 142 },
		{ key = "next", label = "NEXT_HEADER", x = 484, w = 176 },
	},
	-- Remove (2.12.0): and "Why", marked by hand, inactive, or both.
	remove = {
		{ key = "place", label = "PLACE_HEADER", x = 26, w = 38 },
		{ key = "name", label = "DEMOTE_COL_NAME", x = 70, w = 114 },
		{ key = "rank", label = "DEMOTE_COL_RANK", x = 190, w = 84 },
		{ key = "level", label = "DEMOTE_COL_LEVEL", x = 280, w = 50 },
		{ key = "laston", label = "STANDINGS_COL_SEEN", x = 336, w = 86 },
		{ key = "joined", label = "JOIN_HEADER", x = 428, w = 118 },
		{ key = "why", label = "REMOVE_COL_WHY", x = 552, w = 108 },
	},
}

-- What each column shows for a member.
local CELL_TEXT = {
	place = function(rec) return GK.Demote.PlaceText(rec.joinPlace) end,
	name = function(rec) return rec.name end,
	rank = function(rec) return rec.rank end,
	level = function(rec) return tostring(rec.level) end,
	laston = function(rec) return GK.Demote.LastOnlineText(rec.offlineDays) end,
	joined = function(rec) return GK.Demote.JoinText(rec) end,
	next = function(rec) return rec.promotion or "" end,
	why = function(rec) return rec.whyText or "" end,
}

local function NameColor(rec)
	if rec.online then return 1, 1, 1 end
	return 0.55, 0.55, 0.55
end

local ITEM_H = 20
local DATE_W = 84

--- A button as wide as its words.
local function Fit(button, minWidth, pad)
	return GK.Widgets.FitButton(button, minWidth or 54, pad or 20)
end

local function Button(parent, text, width, template)
	local b = GK.CreateFrame("Button", nil, parent, template or "UIPanelButtonTemplate")
	b:SetSize(width, 22)
	b:SetText(text)
	return b
end

--- One page. `spec`: module, action, list (Roster/Demote.lua), page and
--- button names, the section key and locale keys for what differs.
local function NewPage(spec)
	local UI = GK.NewModule(spec.module, spec.capability)
	local frame, contentFrame, widgets
	local subTab, subTabTop = "members", -32
	local roster, me, byName = {}, nil, {}
	local filterText = ""
	-- The filters (2.8.3), kept per page in `spec.filterSetting`.
	local filter = GK.Demote.NewFilter()
	-- What the list holds is worked out again only when something it depends
	-- on changes (2.8.3): never on a scroll, a tick or the countdown.
	local dirty = true
	local shown, totalMembers = {}, 0
	local view
	local columns = COLUMNS[spec.columns or "full"]
	-- The sort, kept across reloads in `spec.sortSetting` ("laston:desc"),
	-- read when the page is built: the saved settings do not exist yet when
	-- this file loads.
	local sortKey, sortDesc = "rank", false
	local Update
	local list = spec.list
	local shownNames = {}
	local rosterHandler, regenHandler, rulesHandler, changedHandler
	local rulesRedrawQueued = false

	-- Clicking rows (2.5.20), the Level Bands way (UI/RowSelect.lua): the
	-- selection IS the picks, so selecting is ticking. A greyed member is
	-- never added, by a click or by a Shift range.
	local selection = {
		anchor = nil,
		Get = function(name) return list.IsQueued(name) ~= nil end,
		Set = function(name, on)
			local i = list.IsQueued(name)
			if on and not i then
				list.queue[#list.queue + 1] = name
			elseif not on and i then
				table.remove(list.queue, i)
			end
		end,
		Clear = function() for i = #list.queue, 1, -1 do list.queue[i] = nil end end,
		Count = function() return #list.queue end,
		Allowed = function(name)
			local rec = byName[name]
			return rec ~= nil and not list.Acted(name) and list.Can(rec, me, GK.Demote.NumRanks()) == true
		end,
	}

	--- One click on the `index`th member as shown (any sort, any filter).
	function UI.ClickShown(index, shift, toggle)
		local landed = GK.RowSelect.Click(selection, shownNames, index, shift, toggle)
		list.Picked()
		if Update then Update() end
		return landed
	end

	local function Visible(rec, now)
		if filterText ~= "" then
			local t = filterText:lower()
			if not (rec.name:lower():find(t, 1, true) or rec.rank:lower():find(t, 1, true)) then return false end
		end
		return GK.Demote.Matches(rec, filter, now)
	end

	--- The members the list shows, in order: filtered and sorted afresh.
	function UI.Shown()
		return GK.Policy.Batch(UI.ShownOnce)
	end

	function UI.ShownOnce()
		local out = {}
		local now = GK.Now()
		-- One context for the whole list, so every "Next rank" is judged
		-- against the same moment (and can be sorted and filtered on).
		local context = columns[#columns].key == "next" and GK.Policy.Context() or nil
		-- Remove (2.12.0): why each member is there, worked out once for the list.
		local inactive, marks
		if spec.action == "kick" then
			UI.inactiveNames = GK.Demote.InactiveNames(now)
			inactive = {}
			for _, name in ipairs(UI.inactiveNames) do inactive[name] = true end
			marks = GK.Demote.Marks() or {}
		end
		for _, rec in ipairs(roster) do
			if inactive then GK.Demote.SetWhy(rec, inactive, marks) end
			if context then
				-- sets rec.promotionFull as well, from the same working-out of the rule
				rec.promotion = GK.Demote.NextText(rec, context)
			end
			if Visible(rec, now) then out[#out + 1] = rec end
		end
		GK.Demote.Sort(out, sortKey, sortDesc)
		return out
	end

	--- Marks the list for working out again, and redraws.
	local function Changed()
		dirty = true
		if view then view:ScrollToIndex(1) end
		if Update then Update() end
	end

	--- The filter as it stands, kept for next time.
	local function SaveFilter()
		GK.Config.Set(spec.filterSetting, GK.Demote.FormatFilter(filter))
	end


	--- The button's macro and words. Not in combat: a secure button's
	--- attributes cannot change then; it catches up when combat ends.
	local function SetButton()
		local head = list.Head()
		if GK.API.InCombatLockdown() then
			widgets.status:SetText(L["DEMOTE_IN_COMBAT"])
			return
		end
		-- LOCKED while a press waits for the roster (2.5.20): no command on the
		-- button and the button off, so a second fast press runs nothing.
		if list.Locked() then
			widgets.act:SetAttribute("macrotext", "")
			widgets.act:SetText(format(L["MEMBERS_WAITING_BUTTON"], list.pending.name))
			widgets.act:Disable()
			return
		end
		-- And the gap between presses, counted down on the button, so a
		-- quick run of rank changes does not lag everyone online.
		local left = list.GapLeft(GK.API.GetTime())
		if head and left > 0 then
			widgets.act:SetAttribute("macrotext", "")
			widgets.act:SetText(format(L["MEMBERS_NEXT_IN"], left))
			widgets.act:Disable()
			if not widgets.counting then
				widgets.counting = true
				GK.After(1, function()
					widgets.counting = false
					if frame and frame:IsVisible() then Update() end
				end)
			end
			return
		end
		widgets.act:SetAttribute("macrotext", list.MacroFor(head))
		if head then
			widgets.act:SetText(format(L[spec.button], head, #list.queue))
			widgets.act:Enable()
		else
			widgets.act:SetText(L[spec.buttonNone])
			widgets.act:Disable()
		end
	end

	--- Those of `names` this character may act on now, for the tick buttons: ticking someone above your rank put a
	--- command on the button that the server refuses, and the count promised people the page would not tick.
	local function Able(names)
		local out, numRanks = {}, GK.Demote.NumRanks()
		for _, name in ipairs(names) do
			if byName[name] and list.Can(byName[name], me, numRanks) == true then out[#out + 1] = name end
		end
		return out
	end

	--- Works out the list again: filter, sort, the tick buttons' counts. Only
	--- when the roster, a filter or the sort changed.
	local function Recompute()
		dirty = false
		shown = UI.Shown()
		totalMembers = #roster
		shownNames = {}
		for k = 1, #shown do shownNames[k] = shown[k].name end
		view:SetData(shown)
		if widgets.tickInactive then
			local inactive = Able(UI.inactiveNames or GK.Demote.InactiveNames())
			widgets.tickInactive.names = inactive
			widgets.tickInactive:SetText(format(L["REMOVE_TICK_INACTIVE"], #inactive))
			widgets.tickInactive:SetEnabled(#inactive > 0)
			Fit(widgets.tickInactive, 120)
		end
		if widgets.tickMarked then
			local marked = Able(GK.Demote.MarkedNames(roster))
			widgets.tickMarked.names = marked
			widgets.tickMarked:SetText(format(L["REMOVE_TICK_MARKED"], #marked))
			widgets.tickMarked:SetEnabled(#marked > 0)
			Fit(widgets.tickMarked, 120)
		end
		if widgets.tickDue then
			local names, hasRules = GK.Demote.DueNames()
			local due = Able(names)
			widgets.tickDue.names = due
			widgets.tickDue.hasRules = hasRules
			widgets.tickDue:SetText(hasRules and format(L["PROMOTE_TICK_DUE"], #due) or L["PROMOTE_NO_RULES"])
			widgets.tickDue:SetEnabled(#due > 0)
			Fit(widgets.tickDue, 110)
		end
		UI.LabelFilters()
	end
	UI.recomputes = 0

	Update = function()
		if not frame or not frame:IsVisible() then return end
		if UI.RefreshSubTabs then UI.RefreshSubTabs() end
		if spec.action == "kick" and subTab ~= "members" then
			if GK.KickQueueFrame and GK.KickQueueFrame.Refresh then GK.KickQueueFrame.Refresh() end
			return
		end
		if dirty then
			Recompute()
			UI.recomputes = UI.recomputes + 1
		end
		view:Refresh()
		widgets.rows = view:Rows()
		SetButton()
		widgets.ticked:SetText(format(L["DEMOTE_TICKED"], #list.queue))
		if not GK.API.InCombatLockdown() then
			if list.pending then
				widgets.status:SetText(format(L[spec.waiting], list.pending.name))
			elseif #list.queue > 0 then
				widgets.status:SetText(L[spec.eachPress])
			-- Whether this character may act at all: on someone of a middle
			-- rank, below them and above the lowest (2.8.3: rank 99 of 100 was
			-- the lowest, which nobody can demote, so Demote always said no).
			elseif not list.Can({ name = "", rankIndex = 98 }, me or { name = "?", rankIndex = 0 }, 100) then
				widgets.status:SetText(L[spec.noRight])
			else
				widgets.status:SetText(format(L[spec.shown], #shown, totalMembers))
			end
		end
	end


	function UI.Reload()
		local complete
		roster, me, complete = GK.Demote.ReadRoster()
		byName = {}
		for _, rec in ipairs(roster) do byName[rec.name] = rec end
		local name = list.pending and list.pending.name
		-- only from a whole read: a roster still arriving would take every pick away
		if complete and me then list.Prune(byName, me, GK.Demote.NumRanks()) end
		dirty = true
		local result, rec = list.Settle(byName, complete)
		if result == "done" then
			if rec then GK.Print(L["DEMOTE_DONE"], rec.name, rec.rank)
			else GK.Print(L["REMOVE_DONE"], name or "?") end
		end
		Update()
		if GK.RosterWindow and GK.RosterWindow.RefreshTabs then GK.RosterWindow.RefreshTabs() end
	end

	-- ------------------------------------------------------------- kick list
	-- Remove Members only (2.12.0). Mark puts the typed name, or when the box
	-- is empty everyone ticked, on the kick list; Unmark takes them off.

	--- The names Mark or Unmark acts on, or nil and a warning already printed.
	local function MarkTargets(typed, needRoster)
		typed = (typed or ""):gsub("^%s+", ""):gsub("%s+$", "")
		if typed ~= "" then
			local rec = GK.Demote.FindInRoster(roster, typed)
			if rec then return { rec.name } end
			if needRoster then GK.Warn(L["KICKLIST_NOT_IN_GUILD"], typed) return nil end
			return { typed }
		end
		if #list.queue == 0 then GK.Warn(L["KICKLIST_NOTHING"]) return nil end
		local out = {}
		for i, n in ipairs(list.queue) do out[i] = n end
		return out
	end

	local function MarkDone()
		if widgets and widgets.markName then
			widgets.markName:SetText("")
			widgets.markReason:SetText("")
			widgets.markName:ClearFocus()
			widgets.markReason:ClearFocus()
		end
		dirty = true
		if Update then Update() end
		if GK.RosterWindow and GK.RosterWindow.RefreshTabs then GK.RosterWindow.RefreshTabs() end
	end

	--- Marks the typed name, or everyone ticked; returns how many were marked
	--- or had their reason changed.
	function UI.Mark(typed, reason)
		local names = MarkTargets(typed, true)
		if not names then return 0 end
		local done = 0
		for _, n in ipairs(names) do
			local ok, result, exception = GK.Demote.Mark(n, reason)
			if ok then
				done = done + 1
				if #names == 1 then
					GK.Print(L[result == "updated" and "KICKLIST_UPDATED" or "KICKLIST_MARKED"], n)
				end
			elseif result == "exception" then
				GK.Warn(L["KICKLIST_REFUSED_EXCEPTION"], n, GK.Policy.KickExceptionText(exception))
			elseif result == "noguild" then
				GK.Warn(L["DEMOTE_NO_GUILD"])
				break
			end
		end
		if #names > 1 then GK.Print(L["KICKLIST_MARKED_N"], done) end
		MarkDone()
		return done
	end

	--- Takes the typed name, or everyone ticked, off the kick list; returns
	--- how many were on it.
	function UI.Unmark(typed)
		local names = MarkTargets(typed, false)
		if not names then return 0 end
		local done = 0
		for _, n in ipairs(names) do
			if GK.Demote.Unmark(n) then done = done + 1
			elseif #names == 1 then GK.Warn(L["KICKLIST_NOT_MARKED"], n) end
		end
		if #names == 1 and done == 1 then GK.Print(L["KICKLIST_UNMARKED"], names[1]) end
		if #names > 1 then GK.Print(L["KICKLIST_UNMARKED_N"], done) end
		MarkDone()
		return done
	end

	-- --------------------------------------------------------------- filters
	-- One row of buttons under the search box (2.8.3); each opens a short
	-- list of choices under it. Rank takes any number; the others one.
	local popups, openPopup = {}, nil

	local function ClosePopup()
		if openPopup then openPopup:Hide() end
		openPopup = nil
	end

	--- The guild's ranks with how many members hold each: { index, name, count }.
	local function RankChoices()
		local counts, names = {}, {}
		for _, rec in ipairs(roster) do
			counts[rec.rankIndex] = (counts[rec.rankIndex] or 0) + 1
			names[rec.rankIndex] = names[rec.rankIndex] or rec.rank
		end
		local out = {}
		for i = 0, GK.Demote.NumRanks() - 1 do
			local name = GK.API.GuildControlGetRankName and GK.API.GuildControlGetRankName(i + 1) or nil
			name = (type(name) == "string" and name ~= "") and name or names[i]
			if name then out[#out + 1] = { index = i, name = name, count = counts[i] or 0 } end
		end
		return out
	end

	local function JoinedText(key)
		if key == "range" then
			local from = filter.from ~= "" and filter.from or "..."
			local to = filter.to ~= "" and filter.to or "..."
			return format(L["FILTER_RANGE"], from, to)
		end
		return L["FILTER_JOINED_" .. key:upper()]
	end

	--- Fits and wraps the top tick buttons and filter row inside the 620px canvas (100% and 125%).
	local function LayoutFilters()
		local w = widgets and widgets.filters
		if not (w and widgets.search) then return end
		local maxRight = WIDTH - 14
		local anchorUnder = widgets.search
		local anchorXOffset = -6

		local onlineW = 0
		if widgets.online and widgets.online.label then
			local lw = widgets.online.label.GetStringWidth and widgets.online.label:GetStringWidth() or 0
			onlineW = 12 + 24 + 4 + math.ceil(lw)
		end
		local searchRowRight = 20 + (widgets.search:GetWidth() or 176) + onlineW

		local hostPane = contentFrame or frame
		if widgets.tickInactive and widgets.tickMarked then
			local wIn = Fit(widgets.tickInactive, 100, 18)
			local wMk = Fit(widgets.tickMarked, 100, 18)
			widgets.tickInactive:ClearAllPoints()
			widgets.tickMarked:ClearAllPoints()
			if searchRowRight + 8 + wMk + 6 + wIn <= maxRight then
				widgets.tickInactive:SetPoint("TOPRIGHT", hostPane, "TOPRIGHT", -14, 0)
				widgets.tickInactive:SetPoint("TOP", widgets.search, "TOP", 0, 1)
				widgets.tickMarked:SetPoint("RIGHT", widgets.tickInactive, "LEFT", -6, 0)
			else
				widgets.tickMarked:SetPoint("TOPLEFT", widgets.search, "BOTTOMLEFT", -6, -6)
				widgets.tickInactive:SetPoint("LEFT", widgets.tickMarked, "RIGHT", 6, 0)
				anchorUnder = widgets.tickMarked
				anchorXOffset = 0
			end
		elseif widgets.tickDue then
			local wDue = Fit(widgets.tickDue, 110, 18)
			widgets.tickDue:ClearAllPoints()
			if searchRowRight + 8 + wDue <= maxRight then
				widgets.tickDue:SetPoint("TOPRIGHT", hostPane, "TOPRIGHT", -14, 0)
				widgets.tickDue:SetPoint("TOP", widgets.search, "TOP", 0, 1)
			else
				widgets.tickDue:SetPoint("TOPLEFT", widgets.search, "BOTTOMLEFT", -6, -6)
				anchorUnder = widgets.tickDue
				anchorXOffset = 0
			end
		end

		local rowX = 14
		local rowLead = nil
		local prev = nil
		for i, b in ipairs(w.order) do
			local bw = Fit(b, 54, 18)
			b:ClearAllPoints()
			if i == 1 then
				b:SetPoint("TOPLEFT", anchorUnder, "BOTTOMLEFT", anchorXOffset, -8)
				rowLead = b
				rowX = 14 + bw
			elseif rowX + 6 + bw > maxRight then
				b:SetPoint("TOPLEFT", rowLead, "BOTTOMLEFT", 0, -4)
				rowLead = b
				rowX = 14 + bw
			else
				b:SetPoint("LEFT", prev, "RIGHT", 6, 0)
				rowX = rowX + 6 + bw
			end
			prev = b
		end
		widgets.filterBottom = rowLead or w.order[1]
		if view and view.frame and widgets.filterBottom then
			view.frame:ClearAllPoints()
			view.frame:SetPoint("TOPLEFT", widgets.filterBottom, "BOTTOMLEFT", -6, -8)
			view.frame:SetPoint("RIGHT", hostPane, "RIGHT", -12, 0)
			view.frame:SetPoint("BOTTOM", widgets.listBottom, "TOP", 0, 8)
		end
	end

	--- The words on each filter button, from the filter as it stands.
	function UI.LabelFilters()
		local w = widgets and widgets.filters
		if not w then return end
		local ranks, only = 0, nil
		for idx, on in pairs(filter.ranks) do if on then ranks, only = ranks + 1, idx end end
		local rankText = L["FILTER_ALL"]
		if ranks == 1 then
			rankText = tostring(only)
			for _, r in ipairs(RankChoices()) do if r.index == only then rankText = r.name end end
		elseif ranks > 1 then
			rankText = format(L["FILTER_RANKS_N"], ranks)
		end
		w.rank:SetText(format(L["FILTER_RANK"], rankText))
		w.joined:SetText(format(L["FILTER_JOINED"], JoinedText(filter.joined)))
		if w.laston then w.laston:SetText(format(L["FILTER_OFFLINE"], L["FILTER_OFFLINE_" .. filter.laston:upper()])) end
		if w.next then w.next:SetText(format(L["FILTER_NEXT"], L["FILTER_NEXT_" .. filter.next:upper()])) end
		if w.why then w.why:SetText(format(L["FILTER_WHY"], L["FILTER_WHY_" .. filter.why:upper()])) end
		LayoutFilters()
		w.reset:SetEnabled(GK.Demote.FilterActive(filter))
	end

	--- A popup's choices drawn again: which are on.
	local function DrawPopup(pop)
		local items = pop.Items()
		for i, item in ipairs(items) do
			local c = pop.checks[i]
			if not c then
				c = GK.CreateFrame("CheckButton", nil, pop, "UICheckButtonTemplate")
				c:SetSize(20, 20)
				c:SetPoint("TOPLEFT", pop, "TOPLEFT", 6, -6 - (i - 1) * ITEM_H)
				c.label = GK.Style.Text(pop, "BODY")
				c.label:SetPoint("LEFT", c, "RIGHT", 2, 0)
				c.label:SetJustifyH("LEFT")
				pop.checks[i] = c
			end
			c.key = item.key
			c.label:SetText(item.text)
			c:SetChecked(item.on and true or false)
			c:SetScript("OnClick", function()
				pop.Pick(item.key)
				-- the date boxes first: closing takes the cursor out of one, and that saves what it holds
				if pop.range then
					pop.range.from:SetText(filter.from)
					pop.range.to:SetText(filter.to)
				end
				SaveFilter()
				if not pop.multi then ClosePopup() else DrawPopup(pop) end
				Changed()
			end)
			c:Show()
			c.label:Show()
		end
		for i = #items + 1, #pop.checks do
			pop.checks[i]:Hide()
			pop.checks[i].label:Hide()
		end
		local width = 120
		for i = 1, #items do
			local lw = pop.checks[i].label.GetStringWidth and pop.checks[i].label:GetStringWidth() or 0
			width = math.max(width, math.ceil(lw) + 40)
		end
		local height = 12 + #items * ITEM_H
		if pop.range then
			pop.range:ClearAllPoints()
			pop.range:SetPoint("TOPLEFT", pop, "TOPLEFT", 10, -8 - #items * ITEM_H)
			pop.range.from:SetText(filter.from)
			pop.range.to:SetText(filter.to)
			width = math.max(width, pop.range.width)
			height = height + 26
		end
		pop:SetSize(width, height)
	end

	--- The two date boxes under the Joined choices: a range of days.
	local function RangeBoxes(pop)
		local holder = GK.CreateFrame("Frame", nil, pop)
		holder:SetSize(10, 22)
		local function Box(labelKey, anchor, field)
			local label = GK.Style.Text(holder, "LABEL")
			label:SetText(L[labelKey])
			if anchor then label:SetPoint("LEFT", anchor, "RIGHT", 10, 0) else label:SetPoint("LEFT", holder, "LEFT", 0, 0) end
			local box = GK.CreateFrame("EditBox", nil, holder, "InputBoxTemplate")
			box:SetSize(DATE_W, 20)
			box:SetPoint("LEFT", label, "RIGHT", 8, 0)
			box:SetAutoFocus(false)
			-- The list's own small type, so a whole date fits.
			if box.SetFontObject then GK.Style.Apply(box, "HINT", "tip") end
			if box.SetTextInsets then box:SetTextInsets(2, 2, 0, 0) end
			box:SetMaxLetters(10)
			local function Commit(self)
				local day = GK.Demote.FilterDay(self:GetText())
				self:SetText(day)
				-- leaving a box unchanged is not a new filter, which would send the list back to its top
				if day == filter[field] then return end
				filter[field] = day
				if filter.from ~= "" or filter.to ~= "" then
					filter.joined = "range"
				elseif filter.joined == "range" then
					filter.joined = "any"
				end
				SaveFilter()
				DrawPopup(pop)
				Changed()
			end
			box:SetScript("OnEnterPressed", function(self) Commit(self); self:ClearFocus() end)
			box:SetScript("OnEditFocusLost", Commit)
			-- Escape leaves the filter as it was
			box:SetScript("OnEscapePressed", function(self)
				self:SetText(filter[field])
				self:ClearFocus()
			end)
			box:SetScript("OnEnter", function(self)
				GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
				GameTooltip:AddLine(L["FILTER_DATE_TIP"], 1, 1, 1, true)
				GameTooltip:Show()
			end)
			box:SetScript("OnLeave", function() GameTooltip:Hide() end)
			return label, box
		end
		local fromLabel, from = Box("FILTER_FROM", nil, "from")
		local toLabel, to = Box("FILTER_TO", from, "to")
		holder.from, holder.to = from, to
		local lw = (fromLabel.GetStringWidth and fromLabel:GetStringWidth() or 30)
			+ (toLabel.GetStringWidth and toLabel:GetStringWidth() or 20)
		holder.width = math.ceil(lw) + 2 * DATE_W + 2 * 8 + 10 + 28
		return holder
	end

	--- A popup for one filter button.
	local function Popup(owner, name, items, pick, multi, withRange)
		local hostPane = contentFrame or frame
		local pop = GK.CreateFrame("Frame", spec.pageName .. "Filter" .. name, hostPane)
		pop:SetFrameStrata("DIALOG")
		-- Above the list's rows, whatever level the list gave them.
		pop:SetFrameLevel(hostPane:GetFrameLevel() + 100)
		if pop.SetToplevel then pop:SetToplevel(true) end
		pop:SetPoint("TOPLEFT", owner, "BOTTOMLEFT", 0, -2)
		local bg = pop:CreateTexture(nil, "BACKGROUND")
		bg:SetAllPoints(pop)
		bg:SetColorTexture(0.05, 0.05, 0.06, 1)
		local edge = pop:CreateTexture(nil, "BORDER")
		edge:SetPoint("TOPLEFT", pop, "TOPLEFT", 0, 0)
		edge:SetPoint("TOPRIGHT", pop, "TOPRIGHT", 0, 0)
		edge:SetHeight(1)
		edge:SetColorTexture(0.6, 0.5, 0.2, 1)
		pop.checks, pop.Items, pop.Pick, pop.multi, pop.owner = {}, items, pick, multi, owner
		if withRange then pop.range = RangeBoxes(pop) end
		pop:Hide()
		popups[name] = pop
		owner:SetScript("OnClick", function()
			if openPopup == pop then ClosePopup() return end
			ClosePopup()
			DrawPopup(pop)
			pop:Show()
			openPopup = pop
		end)
		return pop
	end

	--- Opens one filter's choices (the simulator's pictures; a click does it in play).
	function UI.OpenFilter(name)
		local pop = popups[name]
		if not pop then return false end
		if openPopup ~= pop then pop.owner:GetScript("OnClick")(pop.owner) end
		return openPopup == pop
	end

	UI.CloseFilters = ClosePopup

	function UI.Filter() return filter end

	--- Sets the filter from its kept form (tests; the settings on a build).
	function UI.SetFilter(text)
		filter = GK.Demote.ParseFilter(text)
		if widgets and widgets.online then widgets.online:SetChecked(filter.online) end
		GK.Config.Set(spec.filterSetting, GK.Demote.FormatFilter(filter))
		Changed()
		return filter
	end

	function UI.BuildFilters(parent, search)
		local w = { order = {} }
		local function FilterButton(key, tipKey)
			local b = Button(parent, "", 120)
			b:SetScript("OnEnter", function(self)
				GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
				GameTooltip:AddLine(L[tipKey], 1, 1, 1, true)
				GameTooltip:Show()
			end)
			b:SetScript("OnLeave", function() GameTooltip:Hide() end)
			local prev = w.order[#w.order]
			if prev then b:SetPoint("LEFT", prev, "RIGHT", 6, 0)
			else b:SetPoint("TOPLEFT", search, "BOTTOMLEFT", -6, -8) end
			w[key] = b
			w.order[#w.order + 1] = b
			return b
		end

		Popup(FilterButton("rank", "FILTER_RANK_TIP"), "Rank", function()
			local items = { { key = "all", text = L["FILTER_ALL"], on = next(filter.ranks) == nil } }
			for _, r in ipairs(RankChoices()) do
				items[#items + 1] = { key = r.index, text = format(L["FILTER_RANK_ITEM"], r.name, r.count),
					on = filter.ranks[r.index] == true }
			end
			return items
		end, function(key)
			if key == "all" then filter.ranks = {}
			else filter.ranks[key] = not filter.ranks[key] or nil end
		end, true)

		Popup(FilterButton("joined", "FILTER_JOINED_TIP"), "Joined", function()
			local items = {}
			for _, key in ipairs(GK.Demote.JOINED) do
				if key ~= "range" then
					items[#items + 1] = { key = key, text = JoinedText(key), on = filter.joined == key }
				end
			end
			return items
		end, function(key)
			filter.joined, filter.from, filter.to = key, "", ""
		end, false, true)

		if spec.action == "promote" then
			Popup(FilterButton("next", "FILTER_NEXT_TIP"), "Next", function()
				local items = {}
				for _, key in ipairs(GK.Demote.NEXT) do
					items[#items + 1] = { key = key, text = L["FILTER_NEXT_" .. key:upper()], on = filter.next == key }
				end
				return items
			end, function(key) filter.next = key end, false)
		else
			Popup(FilterButton("laston", "FILTER_OFFLINE_TIP"), "Offline", function()
				local items = {}
				for _, key in ipairs(GK.Demote.LASTON) do
					items[#items + 1] = { key = key, text = L["FILTER_OFFLINE_" .. key:upper()], on = filter.laston == key }
				end
				return items
			end, function(key) filter.laston = key end, false)
		end

		-- Remove (2.12.0): marked by hand, proposed as inactive, or either.
		if spec.action == "kick" then
			Popup(FilterButton("why", "FILTER_WHY_TIP"), "Why", function()
				local items = {}
				for _, key in ipairs(GK.Demote.WHY) do
					items[#items + 1] = { key = key, text = L["FILTER_WHY_" .. key:upper()], on = filter.why == key }
				end
				return items
			end, function(key) filter.why = key end, false)
		end

		local reset = Button(parent, L["FILTER_RESET"], 80)
		reset:SetPoint("LEFT", w.order[#w.order], "RIGHT", 6, 0)
		reset:SetScript("OnClick", function()
			ClosePopup()
			filter = GK.Demote.NewFilter()
			if widgets.online then widgets.online:SetChecked(false) end
			SaveFilter()
			Changed()
		end)
		w.reset = reset
		w.order[#w.order + 1] = reset
		widgets.filters = w
		widgets.filterRow = w.order[1]
		widgets.popups = popups
		UI.LabelFilters()
	end

	local function RequestRoster() GK.API.GuildRoster() end

	local SUB_TAB_ORDER = { "members", "queue", "log" }

	local function EnsureSubPanes()
		if spec.action ~= "kick" or not (frame and widgets) then return end
		if not (widgets.queuePane and widgets.logPane) and GK.KickQueueFrame and GK.KickQueueFrame.Attach then
			local qp, lp = GK.KickQueueFrame.Attach(frame, subTabTop)
			widgets.queuePane, widgets.logPane = qp, lp
		end
	end

	if spec.action == "kick" then
		function UI.RefreshSubTabs()
			if not (widgets and widgets.subTabs) then return end
			local qCount = GK.KickQueue and GK.KickQueue.Count and GK.KickQueue.Count() or 0
			local lCount = GK.KickQueue and GK.KickQueue.LogCount and GK.KickQueue.LogCount() or 0
			local labels = {
				members = L["KQ_TAB_MEMBERS"],
				queue = format(L["KQ_TAB_QUEUE"], qCount),
				log = format(L["KQ_TAB_LOG"], lCount),
			}
			for _, key in ipairs(SUB_TAB_ORDER) do
				local b = widgets.subTabs[key]
				if b then
					b:SetText(labels[key])
					Fit(b, 80, 24)
					if key == subTab then b:LockHighlight() else b:UnlockHighlight() end
				end
			end
		end

		function UI.SelectSubTab(tabKey)
			local want = (tabKey == "queue" or tabKey == "log") and tabKey or "members"
			if GK.API.InCombatLockdown() and want ~= subTab then
				GK.Print(L["DEMOTE_NOT_IN_COMBAT"])
				return subTab
			end
			subTab = want
			ClosePopup()
			if not frame then return subTab end
			EnsureSubPanes()
			if widgets.membersPane then widgets.membersPane:SetShown(subTab == "members") end
			if widgets.queuePane then widgets.queuePane:SetShown(subTab == "queue") end
			if widgets.logPane then widgets.logPane:SetShown(subTab == "log") end
			UI.RefreshSubTabs()
			if subTab == "members" then
				Update()
			elseif GK.KickQueueFrame and GK.KickQueueFrame.Refresh then
				GK.KickQueueFrame.Refresh()
			end
			return subTab
		end

		function UI.SubTab()
			return subTab
		end
	end

	local function Build(parent)
		local host = parent or (GK.RosterWindow and GK.RosterWindow.PaneHost and GK.RosterWindow.PaneHost()) or nil
		frame = GK.CreateFrame("Frame", spec.pageName, host)
		frame:SetSize(WIDTH, HEIGHT)
		if host then
			frame:SetPoint("TOPLEFT", host, "TOPLEFT", 0, 0)
			frame:SetPoint("BOTTOMRIGHT", host, "BOTTOMRIGHT", 0, 0)
		end
		frame.contentTop = -8
		frame:Hide()
		widgets = { frame = frame, rows = {} }
		contentFrame = frame

		if spec.action == "kick" then
			local tabH = GK.Style.LinesHeight(1, "LABEL", 22)
			subTabTop = -(6 + tabH + 4)
			widgets.subTabs = {}
			local prevTab
			for _, key in ipairs(SUB_TAB_ORDER) do
				local b = Button(frame, "", 80)
				b:SetHeight(tabH)
				local fs = b.GetFontString and b:GetFontString()
				if fs then GK.Style.Apply(fs, "LABEL") end
				b.key = key
				if prevTab then
					b:SetPoint("LEFT", prevTab, "RIGHT", 4, 0)
				else
					b:SetPoint("TOPLEFT", frame, "TOPLEFT", 14, -6)
				end
				b:SetScript("OnClick", function() UI.SelectSubTab(key) end)
				widgets.subTabs[key] = b
				prevTab = b
			end
			local mp = GK.CreateFrame("Frame", nil, frame)
			mp:SetSize(WIDTH, HEIGHT + subTabTop)
			mp:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, subTabTop)
			mp:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
			mp.contentTop = -6
			widgets.membersPane = mp
			contentFrame = mp
		end

		sortKey, sortDesc = GK.Demote.ParseSort(GK.Config.Get(spec.sortSetting))
		filter = GK.Demote.ParseFilter(GK.Config.Get(spec.filterSetting))

		local intro = GK.Style.Text(contentFrame, "BODY")
		intro:SetPoint("TOPLEFT", contentFrame, "TOPLEFT", 14, contentFrame.contentTop)
		intro:SetWidth(WIDTH - 28)
		intro:SetWordWrap(true)
		intro:SetText(L[spec.intro])
		widgets.intro = intro

		local search = GK.CreateFrame("EditBox", spec.pageName .. "Search", contentFrame, "InputBoxTemplate")
		search:SetSize(176, 20)   -- 200 until the option labels took the standard size (core 3.0.1)
		search:SetPoint("TOPLEFT", intro, "BOTTOMLEFT", 6, -10)
		search:SetAutoFocus(false)
		search.hint = GK.Style.Text(search, "HINT", L["DEMOTE_SEARCH"], "muted", "ARTWORK")
		search.hint:SetPoint("LEFT", search, "LEFT", 2, 0)
		search:SetScript("OnTextChanged", function(self)
			filterText = self:GetText() or ""
			self.hint:SetShown(filterText == "")
			Changed()
		end)
		search:SetScript("OnEscapePressed", search.ClearFocus)
		widgets.search = search

		local online = GK.CreateFrame("CheckButton", nil, contentFrame, "UICheckButtonTemplate")
		online:SetSize(24, 24)
		online:SetPoint("LEFT", search, "RIGHT", 12, 0)
		online.label = GK.Style.Text(online, "LABEL", nil, nil, "ARTWORK")
		online.label:SetPoint("LEFT", online, "RIGHT", 0, 1)
		online.label:SetText(L["DEMOTE_ONLINE_ONLY"])
		online:SetChecked(filter.online)
		online:SetScript("OnClick", function(self)
			filter.online = self:GetChecked() and true or false
			SaveFilter()
			Changed()
		end)
		widgets.online = online

		UI.BuildFilters(contentFrame, search)

		if spec.action == "kick" then
			local tick = Button(contentFrame, format(L["REMOVE_TICK_INACTIVE"], 0), 170)
			tick:SetPoint("TOPRIGHT", contentFrame, "TOPRIGHT", -14, 0)
			tick:SetPoint("TOP", search, "TOP", 0, 1)
			tick.names = {}
			tick:SetScript("OnClick", function(self)
				local added = list.TickAll(self.names or {})
				GK.Print(L["REMOVE_TICKED_INACTIVE"], added)
				Update()
			end)
			tick:SetScript("OnEnter", function(self)
				GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
				GameTooltip:AddLine(L["REMOVE_TICK_INACTIVE_TIP"], 1, 1, 1, true)
				GameTooltip:Show()
			end)
			tick:SetScript("OnLeave", function() GameTooltip:Hide() end)
			widgets.tickInactive = tick

			-- 2.12.0: everyone on the kick list, beside the inactive.
			local marked = Button(contentFrame, format(L["REMOVE_TICK_MARKED"], 0), 150)
			marked:SetPoint("RIGHT", tick, "LEFT", -6, 0)
			marked.names = {}
			marked:SetScript("OnClick", function(self)
				local added = list.TickAll(self.names or {})
				GK.Print(L["REMOVE_TICKED_MARKED"], added)
				Update()
			end)
			marked:SetScript("OnEnter", function(self)
				GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
				GameTooltip:AddLine(L["REMOVE_TICK_MARKED_TIP"], 1, 1, 1, true)
				GameTooltip:Show()
			end)
			marked:SetScript("OnLeave", function() GameTooltip:Hide() end)
			widgets.tickMarked = marked
		end

		if spec.action == "promote" then
			local tick = Button(contentFrame, format(L["PROMOTE_TICK_DUE"], 0), 170)
			tick:SetPoint("TOPRIGHT", contentFrame, "TOPRIGHT", -14, 0)
			tick:SetPoint("TOP", search, "TOP", 0, 1)
			tick.names = {}
			tick:SetScript("OnClick", function(self)
				local added = list.TickAll(self.names or {})
				GK.Print(L["PROMOTE_TICKED_DUE"], added)
				Update()
			end)
			tick:SetScript("OnEnter", function(self)
				GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
				GameTooltip:AddLine(L[self.hasRules and "PROMOTE_TICK_DUE_TIP" or "PROMOTE_NO_RULES_TIP"], 1, 1, 1, true)
				GameTooltip:Show()
			end)
			tick:SetScript("OnLeave", function() GameTooltip:Hide() end)
			widgets.tickDue = tick
		end


		local skip = Button(contentFrame, L["DEMOTE_SKIP"], 80)
		Fit(skip, 72, 18)
		skip:SetPoint("BOTTOMLEFT", contentFrame, "BOTTOMLEFT", 14, 12)
		skip:SetScript("OnClick", function() list.Skip(); Update() end)
		widgets.skip = skip
		local clear = Button(contentFrame, L["DEMOTE_CLEAR"], 80)
		Fit(clear, 72, 18)
		clear:SetPoint("LEFT", skip, "RIGHT", 6, 0)
		clear:SetScript("OnClick", function() list.Clear(); Update() end)
		widgets.clear = clear
		local refresh = Button(contentFrame, L["DEMOTE_REFRESH"], 80)
		Fit(refresh, 72, 18)
		refresh:SetPoint("BOTTOMRIGHT", contentFrame, "BOTTOMRIGHT", -14, 12)
		refresh:SetScript("OnClick", RequestRoster)
		widgets.refresh = refresh

		-- Seconds between presses (2.5.20), one setting for all three pages.
		local gap = GK.CreateFrame("EditBox", spec.pageName .. "Gap", contentFrame, "InputBoxTemplate")
		gap:SetSize(28, 20)
		gap:SetPoint("BOTTOMRIGHT", refresh, "BOTTOMLEFT", -10, 1)
		gap:SetAutoFocus(false)
		gap:SetNumeric(true)
		gap:SetMaxLetters(2)
		gap.label = GK.Style.Text(contentFrame, "HINT", L["MEMBERS_GAP_LABEL"], "tip", "OVERLAY")
		gap.label:SetPoint("RIGHT", gap, "LEFT", -6, 0)
		gap.label:SetPoint("LEFT", clear, "RIGHT", 8, 0)
		gap.label:SetJustifyH("RIGHT")
		if gap.label.SetWordWrap then gap.label:SetWordWrap(true) end
		local function Commit(self)
			local n = tonumber(self:GetText())
			if n then GK.Config.Set("roster.pressGapSeconds", math.max(1, math.min(10, math.floor(n)))) end
			self:SetText(tostring(GK.Config.Get("roster.pressGapSeconds") or 2))
			self:ClearFocus()
		end
		gap:SetScript("OnEnterPressed", Commit)
		gap:SetScript("OnEditFocusLost", Commit)
		-- Escape leaves the setting as it was: losing the keyboard is what saves the box, so it is put back first
		gap:SetScript("OnEscapePressed", function(self)
			self:SetText(tostring(GK.Config.Get("roster.pressGapSeconds") or 2))
			self:ClearFocus()
		end)
		gap:SetScript("OnEnter", function(self)
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			GameTooltip:AddLine(L["MEMBERS_GAP_TIP"], 1, 1, 1, true)
			GameTooltip:Show()
		end)
		gap:SetScript("OnLeave", function() GameTooltip:Hide() end)
		widgets.gap = gap

		local act = GK.CreateFrame("Button", spec.buttonName, contentFrame,
			"UIPanelButtonTemplate, SecureActionButtonTemplate")
		act:SetSize(WIDTH - 28, 26)
		act:SetPoint("BOTTOM", contentFrame, "BOTTOM", 0, 42)
		if act.RegisterForClicks then act:RegisterForClicks("AnyUp") end
		act:SetAttribute("useOnKeyDown", false)
		act:SetAttribute("type", "macro")
		act:SetAttribute("macrotext", "")
		act:SetScript("PostClick", function(_, _, down)
			if down then return end
			local head = list.Head()
			if not head or list.Locked() then return end
			local sent = list.MacroFor(head)
			list.MarkPressed(byName[head] or { name = head, rankIndex = 0 }, GK.API.GetTime())
			-- Lock at once, in this same click: the next press must find no
			-- command and a disabled button, whatever the roster is doing.
			SetButton()
			widgets.status:SetText(format(L["DEMOTE_SENT"], sent))
			list.Follow(Update, function() widgets.status:SetText(format(L[spec.noChange], head)) end)
		end)
		widgets.act = act
		widgets.demote = act   -- the 2.5.14 name, kept for the demote page
		-- a press from the Roster bar on this list (3.1.0-build.6): this button's command goes in the same click
		list.Listen(function()
			if GK.API.InCombatLockdown() then return end
			act:SetAttribute("macrotext", "")
			act:Disable()
			if Update then Update() end
		end)

		local status = GK.Style.Text(contentFrame, "HINT")
		status:SetPoint("BOTTOMLEFT", act, "TOPLEFT", 2, 8)
		status:SetWidth(WIDTH - 150)
		status:SetJustifyH("LEFT")
		status:SetWordWrap(true)
		widgets.status = status

		local ticked = GK.Style.Text(contentFrame, "LABEL")
		ticked:SetPoint("BOTTOMRIGHT", act, "TOPRIGHT", -2, 8)
		ticked:SetJustifyH("RIGHT")
		widgets.ticked = ticked

		-- The kick list's own row (2.12.0), above the status line: a name (or
		-- the ticked rows), an optional reason, Mark and Unmark.
		local listBottom = status
		if spec.action == "kick" then
			local row = GK.CreateFrame("Frame", nil, contentFrame)
			row:SetSize(WIDTH - 28, 22)
			row:SetPoint("BOTTOMLEFT", status, "TOPLEFT", -2, 8)
			local label = GK.Style.Text(row, "LABEL", L["KICKLIST_LABEL"])
			label:SetPoint("LEFT", row, "LEFT", 0, 0)
			local mark = Button(row, L["KICKLIST_MARK"], 60)
			local markW = Fit(mark, 54, 18)
			local unmark = Button(row, L["KICKLIST_UNMARK"], 70)
			local unmarkW = Fit(unmark, 54, 18)
			local labelW = math.ceil(label.GetStringWidth and label:GetStringWidth() or 60)
			local avail = math.max(180, (WIDTH - 28) - labelW - markW - unmarkW - 38)
			local nameW = math.max(84, math.floor(avail * 0.45))
			local reasonW = math.max(84, avail - nameW)
			local function Box(name, width, hintKey, anchor)
				local box = GK.CreateFrame("EditBox", spec.pageName .. name, row, "InputBoxTemplate")
				box:SetSize(width, 20)
				box:SetPoint("LEFT", anchor, "RIGHT", 12, 0)
				box:SetAutoFocus(false)
				box:SetMaxLetters(80)
				box.hint = GK.Style.Text(box, "HINT", L[hintKey], "muted", "ARTWORK")
				box.hint:SetPoint("LEFT", box, "LEFT", 2, 0)
				box.hint:SetPoint("RIGHT", box, "RIGHT", -2, 0)
				if box.hint.SetWordWrap then box.hint:SetWordWrap(false) end
				box:SetScript("OnTextChanged", function(self) self.hint:SetShown((self:GetText() or "") == "") end)
				box:SetScript("OnEscapePressed", box.ClearFocus)
				return box
			end
			local name = Box("MarkName", nameW, "KICKLIST_NAME_HINT", label)
			local reason = Box("MarkReason", reasonW, "KICKLIST_REASON_HINT", name)
			local nameNeed = math.ceil((name.hint.GetStringWidth and name.hint:GetStringWidth() or 0) + 10)
			local reasonNeed = math.ceil((reason.hint.GetStringWidth and reason.hint:GetStringWidth() or 0) + 10)
			if nameNeed > nameW then
				nameW = math.max(84, math.min(avail - math.max(84, reasonNeed), nameNeed))
				reasonW = math.max(84, avail - nameW)
				name:SetWidth(nameW)
				reason:SetWidth(reasonW)
			end
			mark:SetPoint("LEFT", reason, "RIGHT", 8, 0)
			unmark:SetPoint("LEFT", mark, "RIGHT", 6, 0)
			local function Tip(button, key)
				button:SetScript("OnEnter", function(self)
					GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
					GameTooltip:AddLine(L[key], 1, 1, 1, true)
					GameTooltip:Show()
				end)
				button:SetScript("OnLeave", function() GameTooltip:Hide() end)
			end
			Tip(mark, "KICKLIST_MARK_TIP")
			Tip(unmark, "KICKLIST_UNMARK_TIP")
			mark:SetScript("OnClick", function() UI.Mark(name:GetText(), reason:GetText()) end)
			unmark:SetScript("OnClick", function() UI.Unmark(name:GetText()) end)
			name:SetScript("OnEnterPressed", function() UI.Mark(name:GetText(), reason:GetText()) end)
			reason:SetScript("OnEnterPressed", function() UI.Mark(name:GetText(), reason:GetText()) end)
			widgets.kickRow, widgets.markName, widgets.markReason = row, name, reason
			widgets.mark, widgets.unmark = mark, unmark
			listBottom = row
		end
		widgets.listBottom = listBottom

		-- The list (UI/ListView.lua). Every column header is a button (2.5.18,
		-- "all of these should be sortable"): a click sorts by it, a second
		-- click reverses, the arrow marks it, and the choice is kept.
		local cols = {}
		for _, col in ipairs(columns) do
			cols[#cols + 1] = { key = col.key, label = L[col.label], x = col.x, w = col.w,
				font = GK.Style.ROLES[(col.key == "rank" or col.key == "place") and "LABEL" or "BODY"].font,
				text = CELL_TEXT[col.key], color = col.key == "name" and NameColor or nil }
		end
		local warnC = GK.Style.TINTS.warn
		local demoteC = GK.Style.TINTS.demote
		local goldC = GK.Style.TINTS.gold
		view = GK.ListView.New(contentFrame, {
			columns = cols,
			rowHeight = GK.Style.LinesHeight(1, "BODY", ROW_H),
			tick = {
				get = function(rec) return list.IsQueued(rec.name) ~= nil end,
				onClick = function(_, index) UI.ClickShown(index, false, true) end,
			},
			why = function(rec)
				local ok, why = list.Can(rec, me, GK.Demote.NumRanks())
				return (not ok) and why or nil
			end,
			tooltip = function(rec, why)
				local lines = {}
				-- Their number in the guild, as the game's own roster shows it on hover: "#207, joined 18 Nov".
				local placeLine, how
				if GK.JoinTip then placeLine, how = GK.JoinTip.For(rec.full or rec.name) end
				if placeLine then lines[#lines + 1] = { placeLine, 1, 0.82, 0 } end
				if how then lines[#lines + 1] = { L["PLACE_HOW_" .. how:upper()], 0.7, 0.7, 0.7 } end
				if why then lines[#lines + 1] = { format(L[spec.cant], L[why]), warnC[1], warnC[2], warnC[3] } end
				-- Remove (2.12.0): why they are on the list.
				if rec.marked then lines[#lines + 1] = { GK.Demote.MarkText(rec.marked), demoteC[1], demoteC[2], demoteC[3] } end
				if rec.inactive then lines[#lines + 1] = { L["KICKLIST_TIP_INACTIVE"], goldC[1], goldC[2], goldC[3] } end
				-- which exception keeps them (3.2.1): the rule's name and reason, or the list's line
				if rec.spared then lines[#lines + 1] = { GK.Policy.KickExceptionText(rec.spared), 0.5, 0.75, 1 } end
				-- The whole reason: the column cuts a long one short.
				if rec.promotionFull then lines[#lines + 1] = { rec.promotionFull, 1, 1, 1 } end
				return lines
			end,
			onClick = function(rec, index, mouseButton)
				if spec.action == "kick" and mouseButton == "RightButton"
					and not list.IsQueued(rec.name)
					and GK.KickQueueFrame and GK.KickQueueFrame.OpenRowMenu then
					GK.KickQueueFrame.OpenRowMenu(contentFrame, rec.name, function(who)
						if UI.SelectSubTab then UI.SelectSubTab("queue") end
						if GK.KickQueueFrame.Prefill then GK.KickQueueFrame.Prefill(who) end
					end)
					return
				end
				local shift, ctrl = GK.RowSelect.Modifiers(mouseButton)
				UI.ClickShown(index, shift, ctrl)
			end,
			sort = {
				key = sortKey, desc = sortDesc, tip = L["SORT_TIP"],
				defaultDesc = GK.Demote.DefaultDescending,
				onChange = function(key, desc)
					sortKey, sortDesc = key, desc
					GK.Config.Set(spec.sortSetting, sortKey .. ":" .. (sortDesc and "desc" or "asc"))
					Changed()
				end,
			},
			build = function(row)
				row:SetWidth(WIDTH - 48)
				row.nameText, row.rankText, row.levelText = row.cells.name, row.cells.rank, row.cells.level
				row.lastText, row.joinText, row.nextText = row.cells.laston, row.cells.joined, row.cells.next
			end,
			fill = function(row, rec)
				if list.unconfirmed[rec.name] then
					row.nameText:SetText(format(L["MEMBERS_UNCONFIRMED_ROW"], rec.name))
				end
				row.promotion = rec.promotionFull
			end,
		})
		LayoutFilters()
		widgets.list = view
		widgets.listArea = view.body
		widgets.slider = view.slider
		widgets.headers = view.headers
		widgets.sortHeaders = view.sortHeaders
		widgets.lastHeader = view.sortHeaders.laston   -- the 2.5.16 name
		widgets.rows = {}

		if spec.action == "kick" then
			EnsureSubPanes()
			UI.SelectSubTab(subTab)
		end

		frame:SetScript("OnHide", ClosePopup)
		frame:SetScript("OnShow", function()
			widgets.gap:SetText(tostring(GK.Config.Get("roster.pressGapSeconds") or 2))
			UI.Reload()
			if UI.RefreshSubTabs then UI.RefreshSubTabs() end
			RequestRoster()
		end)
	end

	function UI.Page(parent)
		if not frame then Build(parent) end
		return frame
	end

	function UI.Widgets()
		UI.Page()
		return widgets
	end

	-- From outside (another page changed the rules, a test): the list is
	-- worked out again. The page's own redraws (a scroll, a tick, the
	-- countdown) never do that.
	UI.Update = function()
		dirty = true
		if Update then Update() end
	end

	--- Whether the list is sorted longest-offline first.
	function UI.SortedByOffline() return sortKey == "laston" and sortDesc end

	--- The key a Shift-click extends from.
	function UI.Anchor() return selection.anchor end

	--- The sort: column key and whether it is descending.
	function UI.SortedBy() return sortKey, sortDesc end

	--- Opens the page. Not in combat, and not outside a guild.
	function UI.Show()
		if GK.API.InCombatLockdown() then GK.Print(L["DEMOTE_NOT_IN_COMBAT"]) return false end
		if not GK.API.IsInGuild() then GK.Print(L["DEMOTE_NO_GUILD"]) return false end
		return GK.RosterWindow and GK.RosterWindow.Open and GK.RosterWindow.Open(spec.key) or false
	end

	function UI:OnEnable()
		if rosterHandler then return end
		rosterHandler = function() if frame and frame:IsVisible() then UI.Reload() end end
		regenHandler = function() if frame and frame:IsVisible() then UI.Reload() end end
		GK.On("GUILD_ROSTER_UPDATE", rosterHandler)
		GK.On("PLAYER_REGEN_ENABLED", regenHandler)
		-- A rule written, edited, deleted or switched, here or by a guildmate's sync (9 Dec 2026, "can that be real
		-- time"): the list is worked out again on the next frame, once however many rules changed in this one. A page
		-- not showing only marks it; it reads the roster afresh when it is opened anyway.
		rulesHandler = function()
			dirty = true
			if rulesRedrawQueued or not (frame and frame:IsVisible()) then return end
			rulesRedrawQueued = true
			GK.After(0, function()
				rulesRedrawQueued = false
				if Update then Update() end
			end)
		end
		GK.Bus.Subscribe("rules", rulesHandler)
		if spec.action == "kick" then
			changedHandler = function()
				dirty = true
				if frame and frame:IsVisible() then Update() end
			end
			GK.Bus.Subscribe("changed", changedHandler)
		end
	end

	function UI:OnDisable()
		if rosterHandler then
			GK.Off("GUILD_ROSTER_UPDATE", rosterHandler)
			rosterHandler = nil
		end
		if rulesHandler then
			GK.Bus.Unsubscribe("rules", rulesHandler)
			rulesHandler = nil
		end
		if changedHandler then
			GK.Bus.Unsubscribe("changed", changedHandler)
			changedHandler = nil
		end
		if regenHandler then
			GK.Off("PLAYER_REGEN_ENABLED", regenHandler)
			regenHandler = nil
		end
		ClosePopup()
	end

	return UI
end

NewPage({
	module = "DemoteFrame", capability = "demote", action = "demote", key = "demote", list = GK.Demote.list,
	pageName = "GuildKeeperDemote", buttonName = "GuildKeeperDemoteButton",
	intro = "DEMOTE_INTRO", cant = "DEMOTE_CANT", button = "DEMOTE_BUTTON",
	buttonNone = "DEMOTE_BUTTON_NONE", waiting = "DEMOTE_WAITING", eachPress = "DEMOTE_EACH_PRESS",
	noRight = "DEMOTE_NO_RIGHT", shown = "DEMOTE_SHOWN", noChange = "DEMOTE_NO_CHANGE",
	sortSetting = "ui.sortDemote", filterSetting = "ui.filterDemote",
})

NewPage({
	module = "RemoveFrame", capability = "kick", action = "kick", key = "remove", list = GK.Demote.remove,
	pageName = "GuildKeeperRemove", buttonName = "GuildKeeperRemoveButton", columns = "remove",
	intro = "REMOVE_INTRO", cant = "REMOVE_CANT", button = "REMOVE_BUTTON",
	buttonNone = "REMOVE_BUTTON_NONE", waiting = "REMOVE_WAITING", eachPress = "REMOVE_EACH_PRESS",
	noRight = "REMOVE_NO_RIGHT", shown = "REMOVE_SHOWN", noChange = "REMOVE_NO_CHANGE",
	sortSetting = "ui.sortRemove", filterSetting = "ui.filterRemove",
})

-- 2.5.18. The guild lead, 2026-11-21: "i need a promotions part to that".
NewPage({
	module = "PromoteFrame", capability = "promote", action = "promote", key = "promote", list = GK.Demote.promote,
	pageName = "GuildKeeperPromote", buttonName = "GuildKeeperPromoteButton", columns = "promote",
	intro = "PROMOTE_INTRO", cant = "PROMOTE_CANT", button = "PROMOTE_BUTTON",
	buttonNone = "PROMOTE_BUTTON_NONE", waiting = "PROMOTE_WAITING", eachPress = "PROMOTE_EACH_PRESS",
	noRight = "PROMOTE_NO_RIGHT", shown = "PROMOTE_SHOWN", noChange = "PROMOTE_NO_CHANGE",
	sortSetting = "ui.sortPromote", filterSetting = "ui.filterPromote",
})
