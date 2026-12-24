select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/ListView.lua" -- stamp
-- ListView.lua
-- Layer: UI. The one scrolling list (2.8.3), for every page that shows many
-- rows: Promote, Demote and Remove Members now; Roster Standings and the
-- Candidate Queue later; the suite lifts it into the core as it is.
--
-- The guild lead, 2026-11-21: "blizzards scroll in this is very smooth. mine
-- in this is not." Blizzard's Guild & Communities roster is a ScrollBox: a
-- linear view over a data provider, rows recycled, scrolling by the pixel
-- with its own easing. Ours stepped a whole row per wheel tick and, on every
-- tick, filtered, sorted and judged all ~978 members again.
--
-- So: the client's ScrollBox when it has one (GK.ScrollBoxKit, Core/Compat.lua;
-- Forever does), else recycled rows moved by the pixel. Either way the list
-- only DRAWS here. Filtering and sorting belong to the caller and happen when
-- the data, a filter or the sort changes (SetData), never on a scroll.
--
-- It knows nothing of the options panel or of any one page: the parent is any
-- frame, and everything a page differs in is an option.
--
--   local view = GK.ListView.New(parent, {
--     columns = { { key, label = "<text>", x, w, font, text = fn(rec), color = fn(rec) -> r, g, b,
--                   sortable = true }, ... },
--     rowHeight = 20,
--     key     = fn(rec) -> id,   -- optional: keeps the top visible row in place when rows arrive above it
--     tick    = { get = fn(rec) -> bool, onClick = fn(rec, index) },   -- a tick box per row
--     why     = fn(rec) -> reason or nil,   -- a reason greys the row; shown in its tooltip
--     tooltip = fn(rec) -> { { text, r, g, b }, ... } or nil,
--     onClick = fn(rec, index, mouseButton),
--     sort    = { key, desc, defaultDesc = fn(key) -> bool, onChange = fn(key, desc), tip = "<text>" },
--     build   = fn(row),        -- once per row frame: the page's own widgets on it
--     fill    = fn(row, rec),   -- on every draw of that row, after the columns
--     clear   = fn(row),        -- a row put away (fallback): forget the page's fields (2.8.4)
--     kit     = <a ScrollBoxKit>, -- tests only: a stand-in for the client's
--   })
--   view.frame            the list's frame (headers and rows); anchor it.
--   view.kind             "scrollbox" or "fallback": which list this client got.
--   view:SetData(records) the rows, in order, filtered and sorted by the caller.
--   view:Refresh()        redraws the rows on screen (ticks, greying); no data work.
--   view:Rows()           the row frames on screen, top to bottom.
--   view:Count()          how many records it holds.
--   view:ScrollToIndex(i) brings record i into view.
--   view:SetSort(key, desc) marks the sorted column.
--   view.headers, view.sortHeaders   the column header buttons.
--   view.wheelTarget      the frame that takes the mouse wheel.
--   view.pool             the fallback's row frames, top to bottom (2.8.4: stable, for tests).
--
-- 2.8.4 (the Candidate Queue on it): no header strip when there are no
-- columns; fallback rows span the list's width and only rows in view are
-- drawn; `opts.onRowBuilt(row)` after `build`, for a skin.

local ADDON, GK = ...

local ListView = {}
GK.ListView = ListView

local HEADER_H = 16
local GREY_ALPHA = 0.45
-- The fallback's wheel step, in rows: what a ScrollBox moves per tick.
local WHEEL_ROWS = 2

--- A new list on `parent`. See the top of this file for `opts`.
function ListView.New(parent, opts)
	opts = opts or {}
	local rowH = opts.rowHeight or 20
	local columns = opts.columns or {}
	local keyFn = type(opts.key) == "function" and opts.key or nil
	local view = { entries = {}, kind = nil }

	local frame = GK.CreateFrame("Frame", nil, parent)
	view.frame = frame

	function view:Count() return #self.entries end

	-- ---------------------------------------------------------------- headers
	view.headers, view.sortHeaders = {}, {}
	local sort = opts.sort
	view.sortKey, view.sortDesc = sort and sort.key, sort and sort.desc or false

	function view:SetSort(key, desc)
		self.sortKey, self.sortDesc = key, desc and true or false
		for k, h in pairs(self.sortHeaders) do
			local arrow = k == self.sortKey and (self.sortDesc and " v" or " ^") or ""
			h:SetText(h.labelText .. arrow)
		end
	end

	local headerBtnH = GK.Style.LinesHeight(1, "HINT", HEADER_H)
	for _, col in ipairs(columns) do
		---@type table
		local h = GK.CreateFrame("Button", nil, frame)
		h:SetPoint("TOPLEFT", frame, "TOPLEFT", col.x - 6, 0)
		h:SetSize(col.w, headerBtnH)
		local label = GK.Style.Text(h, "HINT", col.label or "", "gold", "OVERLAY")
		label:SetPoint("TOPLEFT", h, "TOPLEFT", 2, -2)
		label:SetPoint("RIGHT", h, "RIGHT", -2, 0)
		label:SetJustifyH("LEFT")
		label:SetWordWrap(false)
		h.label, h.labelText, h.sortKey = label, col.label or "", col.key
		function h:SetText(text) self.label:SetText(text) end
		function h:GetText() return self.label:GetText() end
		if sort and col.sortable ~= false then
			h:SetScript("OnClick", function()
				local key = col.key
				local desc
				if view.sortKey == key then
					desc = not view.sortDesc
				else
					desc = sort.defaultDesc and sort.defaultDesc(key) or false
				end
				view:SetSort(key, desc)
				if sort.onChange then sort.onChange(key, view.sortDesc) end
			end)
			if sort.tip then
				h:SetScript("OnEnter", function(self)
					GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
					GameTooltip:AddLine(sort.tip, 1, 1, 1, true)
					GameTooltip:Show()
				end)
				h:SetScript("OnLeave", function() GameTooltip:Hide() end)
			end
			view.sortHeaders[col.key] = h
		end
		view.headers[#view.headers + 1] = h
	end
	if sort then view:SetSort(view.sortKey, view.sortDesc) end

	local body = GK.CreateFrame("Frame", nil, frame)
	-- No columns, no header strip (2.8.4: the queue's rows carry their own words).
	local headerH = (#columns == 0) and 0 or (headerBtnH + 4)
	body:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -headerH)
	body:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
	view.body = body
	view.headerH = headerH

	-- ------------------------------------------------------------------- rows
	local function Text(row, font, x, width)
		local fs = row:CreateFontString(nil, "ARTWORK", font)
		fs:SetPoint("LEFT", row, "LEFT", x, 0)
		fs:SetWidth(width)
		fs:SetJustifyH("LEFT")
		fs:SetWordWrap(false)
		return fs
	end

	--- The widgets of one row frame, made once, whichever list made the frame.
	local function Build(row)
		if row.cells then return end
		row:SetHeight(rowH)
		row.cells = {}
		if opts.tick then
			row.check = GK.CreateFrame("CheckButton", nil, row, "UICheckButtonTemplate")
			row.check:SetSize(20, 20)
			row.check:SetPoint("LEFT", row, "LEFT", 2, 0)
			row.check:SetScript("OnClick", function()
				local e = row.entry
				if not e then return end
				opts.tick.onClick(e.rec, e.index)
			end)
		end
		for _, col in ipairs(columns) do
			row.cells[col.key] = Text(row, col.font or "GameFontHighlightSmall", col.x, col.w)
		end
		if row.RegisterForClicks then row:RegisterForClicks("LeftButtonUp", "RightButtonUp") end
		row:SetScript("OnClick", function(_, mouseButton)
			local e = row.entry
			if e and opts.onClick then opts.onClick(e.rec, e.index, mouseButton) end
		end)
		row:SetScript("OnEnter", function()
			local e = row.entry
			local lines = e and opts.tooltip and opts.tooltip(e.rec, row.why)
			if lines and #lines > 0 then
				GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
				for _, l in ipairs(lines) do GameTooltip:AddLine(l[1], l[2] or 1, l[3] or 1, l[4] or 1, true) end
				GameTooltip:Show()
			end
		end)
		row:SetScript("OnLeave", function() GameTooltip:Hide() end)
		if opts.build then opts.build(row) end
		if opts.onRowBuilt then opts.onRowBuilt(row) end
	end

	--- Draws one row from its entry: every call re-reads the record, because
	--- a recycled frame last showed somebody else.
	local function Fill(row, entry)
		row.entry, row.rec = entry, entry and entry.rec
		if not entry then return end
		local rec = entry.rec
		for _, col in ipairs(columns) do
			local cell = row.cells[col.key]
			cell:SetText(col.text and col.text(rec) or "")
			if col.color then cell:SetTextColor(col.color(rec)) end
		end
		local why = opts.why and opts.why(rec) or nil
		row.why, row.ok = why, why == nil
		if row.check then
			local ticked = opts.tick.get(rec) and true or false
			row.check:SetChecked(ticked)
			row.check:SetEnabled(row.ok or ticked)
		end
		row:SetAlpha(row.ok and 1 or GREY_ALPHA)
		if opts.fill then opts.fill(row, rec) end
	end

	--- Keeps the top visible row in place when records are added or removed above a scrolled view.
	local function AnchoredOffset(oldEntries, newEntries, oldPx)
		if not keyFn or oldPx <= 0 or #newEntries == 0 then return nil end
		local first = math.min(#oldEntries, math.floor(oldPx / rowH) + 1)
		local newAt = {}
		for i = 1, #newEntries do
			local k = keyFn(newEntries[i].rec)
			if k ~= nil then newAt[k] = i end
		end
		local prevOld, prevNew
		for i = first - 1, 1, -1 do
			local at = newAt[keyFn(oldEntries[i].rec)]
			if at then prevOld, prevNew = i, at break end
		end
		local firstNew = newAt[keyFn(oldEntries[first].rec)]
		if firstNew and (not prevNew or firstNew > prevNew) then
			return oldPx + (firstNew - first) * rowH
		end
		return prevNew and (oldPx + (prevNew - prevOld) * rowH) or 0
	end

	-- ------------------------------------------------- the client's ScrollBox
	local kit = opts.kit
	if kit == nil then kit = GK.ScrollBoxKit() end
	local box, bar
	if kit then
		local okBox, b = pcall(GK.CreateFrame, "Frame", nil, body, "WowScrollBoxList")
		local okBar, s = pcall(GK.CreateFrame, "EventFrame", nil, body, "MinimalScrollBar")
		if okBox and okBar and b and s then box, bar = b, s end
	end

	if box then
		view.kind = "scrollbox"
		box:SetPoint("TOPLEFT", body, "TOPLEFT", 0, 0)
		box:SetPoint("BOTTOMRIGHT", body, "BOTTOMRIGHT", -16, 0)
		bar:SetPoint("TOPLEFT", box, "TOPRIGHT", 6, 0)
		bar:SetPoint("BOTTOMLEFT", box, "BOTTOMRIGHT", 6, 0)
		local linear = kit.CreateView()
		if linear.SetElementExtent then linear:SetElementExtent(rowH) end
		linear:SetElementFactory(function(factory)
			factory("Button", function(row, entry)
				Build(row)
				Fill(row, entry)
			end)
		end)
		kit.Init(box, bar, linear)
		-- No bar with nothing to scroll (2.8.4).
		if kit.ManageBar then pcall(kit.ManageBar, box, bar) end
		view.box, view.bar, view.wheelTarget = box, bar, box

		function view:SetData(records)
			local oldEntries = self.entries
			local oldPx = keyFn and box.GetDerivedScrollOffset and box:GetDerivedScrollOffset() or 0
			local entries = {}
			for i = 1, #(records or {}) do entries[i] = { rec = records[i], index = i } end
			self.entries = entries
			box:SetDataProvider(kit.CreateDataProvider(entries), kit.retain)
			local targetPx = AnchoredOffset(oldEntries, entries, oldPx)
			if targetPx and box.GetDerivedScrollRange and box.SetScrollPercentage then
				local range = box:GetDerivedScrollRange()
				box:SetScrollPercentage(range > 0 and math.max(0, math.min(1, targetPx / range)) or 0, kit.noInterp)
			end
		end

		function view:Refresh()
			if box.ForEachFrame then box:ForEachFrame(function(row, entry) Fill(row, entry) end) end
		end

		function view:Rows()
			local out = {}
			if box.ForEachFrame then
				box:ForEachFrame(function(row) if row.entry then out[#out + 1] = row end end)
			end
			table.sort(out, function(a, b) return a.entry.index < b.entry.index end)
			return out
		end

		function view:ScrollToIndex(i)
			if box.ScrollToElementDataIndex then box:ScrollToElementDataIndex(i) end
		end
		return view
	end

	-- ----------------------------------------------------------- the fallback
	-- Recycled rows moved by the pixel inside a clipped frame: a scroll moves
	-- the rows and redraws the few on screen, nothing else.
	view.kind = "fallback"
	if body.SetClipsChildren then body:SetClipsChildren(true) end
	local pool, pos = {}, 0
	view.pool = pool

	local slider = GK.CreateFrame("Slider", nil, body, "UIPanelScrollBarTemplate")
	slider:SetPoint("TOPRIGHT", body, "TOPRIGHT", -2, -16)
	slider:SetPoint("BOTTOMRIGHT", body, "BOTTOMRIGHT", -2, 16)
	slider:SetMinMaxValues(0, 0)
	slider:SetValueStep(1)
	slider:SetValue(0)
	view.slider = slider

	local function Height()
		local h = body:GetHeight() or 0
		return h > 0 and h or rowH * 16
	end

	local function Row(i)
		if pool[i] then return pool[i] end
		---@type table
		local row = GK.CreateFrame("Button", nil, body)
		row:SetWidth(math.max(1, (body:GetWidth() or 0) > 0 and body:GetWidth() - 22 or 560))
		Build(row)
		pool[i] = row
		return row
	end

	--- Places and draws the rows the window shows at `pos`.
	local function Layout()
		local entries = view.entries
		local first = math.floor(pos / rowH) + 1
		local shift = pos - (first - 1) * rowH
		local fit = math.ceil(Height() / rowH) + 1
		local height = Height()
		for i = 1, math.max(fit, #pool) do
			-- Only rows that show any part of themselves (2.8.4).
			local top = (i - 1) * rowH - shift
			local entry = i <= fit and top < height and entries[first + i - 1] or nil
			if entry then
				local row = Row(i)
				row:ClearAllPoints()
				row:SetPoint("TOPLEFT", body, "TOPLEFT", 0, -top)
				-- The list's width, whatever it is now (2.8.4).
				row:SetPoint("TOPRIGHT", body, "TOPRIGHT", -22, -top)
				Fill(row, entry)
				row:Show()
			elseif pool[i] then
				pool[i].entry, pool[i].rec = nil, nil
				-- The page's own fields too (2.8.4), so a hidden row names nobody.
				if opts.clear then opts.clear(pool[i]) end
				pool[i]:Hide()
			end
		end
		GK.Widgets.RenewTip(pool)
	end

	local function Range() return math.max(0, #view.entries * rowH - Height()) end

	local function ScrollTo(px)
		px = math.max(0, math.min(Range(), math.floor(px + 0.5)))
		if px == pos then return end
		pos = px
		Layout()
	end

	slider:SetScript("OnValueChanged", function(_, value) ScrollTo(value) end)
	body:EnableMouseWheel(true)
	body:SetScript("OnMouseWheel", function(_, delta)
		slider:SetValue(math.max(0, math.min(Range(), pos - delta * rowH * WHEEL_ROWS)))
		ScrollTo(pos - delta * rowH * WHEEL_ROWS)
	end)

	--- Fits the bar to the rows there are and shows them from `px`. The place is set after the bar: a shorter range
	--- moves the bar's own value, and the bar then scrolls the list to where the old value was cut off.
	local function Settle(px)
		local range = Range()
		px = math.max(0, math.min(range, px))
		slider:SetMinMaxValues(0, range)
		slider:SetShown(range > 0)
		slider:SetValue(px)
		pos = px
		Layout()
	end
	body:SetScript("OnSizeChanged", function() Settle(pos) end)
	view.wheelTarget = body

	function view:SetData(records)
		local oldEntries = self.entries
		local entries = {}
		for i = 1, #(records or {}) do entries[i] = { rec = records[i], index = i } end
		self.entries = entries
		Settle(math.floor((AnchoredOffset(oldEntries, entries, pos) or pos) + 0.5))
	end

	function view:Refresh()
		for _, row in ipairs(pool) do
			if row.entry then Fill(row, row.entry) end
		end
	end

	function view:Rows()
		local out = {}
		for _, row in ipairs(pool) do
			if row.entry and row:IsShown() then out[#out + 1] = row end
		end
		return out
	end

	function view:ScrollToIndex(i)
		local px = ((i or 1) - 1) * rowH
		slider:SetValue(math.max(0, math.min(Range(), px)))
		ScrollTo(px)
	end

	return view
end

