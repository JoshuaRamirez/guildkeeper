select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/WhisperWindow.lua" -- stamp
-- WhisperWindow.lua
-- Layer: UI. The whispers with one person, and a box to answer in (2.7.0).
--
-- The guild lead, 2026-11-21: "when i click them can it show my whispers? wim
-- does that when i click their name in chat? i often lose some whispers
-- occassionally because there are too many, but the queue holds their name,
-- but sometimes typing it out is cumbersome and slow, so i'd like to click on
-- it and have it show me a whisper history, and i'd like to have a mini im
-- window there thats just slim and functional for temporary back and forth."
--
-- WHERE THE WHISPERS COME FROM (2026-12-09, 0.10.1). Until then: ChatRecorder,
-- and only ChatRecorder (his decision of 2026-11-21: GuildKeeper reads
-- conversations, keeps no copy of its own and imports nothing from WIM). Since
-- 2026-12-06 ChatRecorder is a stub and GuildKeeper's recorder keeps guild chat
-- only, so the window said "ChatRecorder is not running" over a row whose
-- tooltip quoted the person (the guild lead, 9 Dec 20:13: "nothing is showing
-- up"). Now it reads, still saving no copy:
--   * BoL Whispers' store (BoLWhispers.db: the conversation, and his pitch
--     before they wrote back), the whisper addon that took ChatRecorder's place;
--   * ChatRecorder's API, when an old one is still published;
--   * every whisper this session, in and out, in memory (never saved);
--   * the queue's own words: the row's reply and the ledger's saved reply, so a
--     row with text never opens on an empty window.
-- Both directions, oldest first, with the time; the same words from two
-- sources are shown once.
--
-- One window, for one person at a time: a click on another row turns it to
-- that person. Small, movable, closed with its X or Escape (the first press
-- leaves the box, when the cursor is in it).
--
-- 2.7.1. The guild lead, 2026-11-21, of this window: "plus an minus buttons, and
-- selectable messages supporting copy, with select all and none buttons on top
-- left with the +/- buttons to their right."
--   * All, None, then + and - at the top left. + and - change the text size,
--     saved (`ui.whisperFontSize`, 8 to 24; 0 is the game's own size).
--   * A click on a whisper selects it, as on his member pages (UI/RowSelect.lua):
--     click one alone, Shift-click a range, Ctrl/Cmd-click (or right-click)
--     adds or removes one.
--   * Copying. The game lets no addon write to the clipboard, so the selected
--     whispers are put, selected, in the box at the bottom, the way the queue's
--     /ginvite copy box works, and the line at the top says to press Ctrl/Cmd+C.
--     None (or Escape) gives the box back for typing.

local _, GK = ...
local L = GK.L

local WhisperWindow = GK.NewModule("WhisperWindow", "recruiting")

local WIDTH, HEIGHT = 440, 290
local STRIP_TOP = -26      -- All, None, +, - under the title (2.7.1)
local LINE_HEIGHT, LINES = 15, 12
WhisperWindow.LINES = LINES
WhisperWindow.KEEP = 200   -- how many whispers back the window reads

local frame, titleText, body, inputWell, input, sendButton, emptyText
local allButton, noneButton, biggerButton, smallerButton, watchButton, hintText, copyBox, copyLabel
local lineButtons = {}
local selected = {}        -- whisper id -> true (2.7.1)
local selection = {}       -- the RowSelect state over `selected`
local copyValue = nil      -- what the copy box holds while whispers are selected
local copySeq = 0
local basePath, baseSize, baseFlags   -- the lines' own font, before + and -
local measure              -- a hidden string, to find where a name sits on its line
local titleButton          -- the name in the title, shift-click to put it in chat

WhisperWindow.FONT_MIN, WhisperWindow.FONT_MAX = 8, 24
local target = nil         -- { key, name, realm, fullName }
local scroll = 0           -- lines scrolled up from the newest
local scrollAnchorId = nil -- bottom-most drawn whisper while scrolled up, so incoming lines leave the view put
local heard = {}           -- this session's whispers, per person (lower-case short name): { t, dir, text }
local HEARD_PER_PERSON, HEARD_PEOPLE = 50, 300
local heardCount = 0
local drafts = {}          -- what was typed to someone and not sent, by lower-case name

local THEIRS = { 1.0, 0.5, 1.0 }
local MINE   = { 0.6, 0.8, 1.0 }

local function Lower(s) return type(s) == "string" and s:lower() or "" end

--- The names ChatRecorder may have kept this person under: as the chat event
--- gave it, with or without the realm.
local function NamesFor(who)
	local out, seen = {}, {}
	local function add(n)
		if type(n) == "string" and n ~= "" and n ~= "?" and not seen[Lower(n)] then
			seen[Lower(n)] = true
			out[#out + 1] = n
		end
	end
	add(who.fullName)
	add(who.name)
	if who.name and who.realm and who.realm ~= "" then add(who.name .. "-" .. who.realm) end
	add(GK.TargetName(who.name, who.realm))
	return out
end

--- The whispers with `who` (a candidate, or a name), oldest first:
--- { t, dir = "in" | "out", text }, at most `limit` (the newest).
--- Empty without ChatRecorder.
--- The short name, lower case, that keys a person here and in BoL Whispers.
local function ShortKey(n)
	if type(n) ~= "string" or n == "" or GK.API.IsSecret(n) then return nil end
	local short = GK.SplitFullName(n) or n
	short = (type(short) == "string" and short or n):gsub("%-.*$", ""):gsub("%s+", " ")
	return short ~= "" and short:lower() or nil
end

--- BoL Whispers' lines for a person: the conversation, else the pitch kept apart until they write back.
local function FromBoLWhispers(who, add)
	local bw = rawget(_G, "BoLWhispers")
	local db = type(bw) == "table" and bw.db
	if type(db) ~= "table" or db.newer then return end
	local seenKey = {}
	for _, n in ipairs(NamesFor(who)) do
		local key = ShortKey(n)
		if key and not seenKey[key] then
			seenKey[key] = true
			for _, from in ipairs({ "convs", "pitches" }) do
				local store = db[from]
				local c = type(store) == "table" and store[key]
				if type(c) == "table" and type(c.lines) == "table" then
					for i = 1, #c.lines do
						local t, dir, text = tostring(c.lines[i]):match("^(%d+)\t([io])\t(.*)$")
						if t then add(tonumber(t), dir == "o" and "out" or "in", text, from) end
					end
				end
			end
		end
	end
end

--- ChatRecorder's API, when an old one is still published.
local function FromRecorder(who, limit, add)
	local api = GK.ChatRecorder()
	if not api or type(api.Conversation) ~= "function" then return end
	for _, n in ipairs(NamesFor(who)) do
		local ok, list = pcall(api.Conversation, n, nil, limit)
		if ok and type(list) == "table" then
			for i = 1, #list do add(list[i].t, list[i].dir, list[i].text, "recorder") end
		end
	end
end

--- The queue's own words: the row's reply, else the ledger's saved one, at the time the ledger has for it.
local function FromQueue(who, add)
	local entry = who.key and GK.Ledger and GK.Ledger.Get and GK.Ledger.Get(who.key) or nil
	entry = type(entry) == "table" and entry or {}
	local text = (type(who.reply) == "string" and who.reply ~= "" and who.reply) or entry.replyText
	if type(text) ~= "string" or text == "" then return end
	add(tonumber(entry.lastReplyAt) or tonumber(who.replyAt) or time(), "in", text, "queue")
end

function WhisperWindow.History(who, limit)
	if type(who) == "string" then who = { name = who } end
	if type(who) ~= "table" then return {} end
	local all, seen, said = {}, {}, {}
	-- `loose`: this session's lines and the queue's words, which a store (BoL Whispers, ChatRecorder) has too when
	-- it is running: dropped when a store has the same words the same way, else shown, the session's first.
	local loose = {}
	local function add(t, dir, text, source)
		t = tonumber(t)
		if not t or type(text) ~= "string" or text == "" or GK.API.IsSecret(text) then return end
		dir = dir == "out" and "out" or "in"
		local id = tostring(t) .. "\0" .. dir .. "\0" .. text
		if seen[id] then return end
		if source == "session" or source == "queue" then
			loose[#loose + 1] = { t = t, dir = dir, text = text, queue = source == "queue" }
			return
		end
		-- The same words the same way within a minute are one whisper when two sources heard them; from one source
		-- they are two ("ok", and "ok" again).
		local near = said[dir .. "\0" .. text]
		if near and near.source ~= source and math.abs(near.t - t) <= 60 then return end
		seen[id], said[dir .. "\0" .. text] = true, { t = t, source = source }
		all[#all + 1] = { t = t, dir = dir, text = text, order = #all }
	end
	FromBoLWhispers(who, add)
	FromRecorder(who, limit, add)
	for _, n in ipairs(NamesFor(who)) do
		local key = ShortKey(n)
		for _, m in ipairs(key and heard[key] or {}) do add(m.t, m.dir, m.text, "session") end
	end
	FromQueue(who, add)
	local stored = {}
	for k in pairs(said) do stored[k] = true end
	for _, m in ipairs(loose) do
		-- The queue's words, whose time may be a guess, go when anything above has them.
		local k = m.dir .. "\0" .. m.text
		if not stored[k] and not (m.queue and said[k]) then add(m.t, m.dir, m.text, "loose") end
	end
	-- Whispers of one second stay in the order they were heard (a long one goes out as two).
	table.sort(all, function(a, b)
		if a.t ~= b.t then return a.t < b.t end
		return a.order < b.order
	end)
	limit = tonumber(limit)
	if limit and #all > limit then
		local newest = {}
		for i = #all - limit + 1, #all do newest[#newest + 1] = all[i] end
		all = newest
	end
	return all
end

-- reach-audit: queried by QueueFrame and unit tests.
--- The timestamp of the newest inbound whisper from `who` to this character, or nil when they have sent none.
function WhisperWindow.LastInboundAt(who)
	if type(who) == "string" then who = { name = who } end
	if type(who) ~= "table" then return nil end
	local names = NamesFor(who)
	local best, seenKey = nil, {}
	for _, n in ipairs(names) do
		local key = ShortKey(n)
		if key and not seenKey[key] then
			seenKey[key] = true
			local list = heard[key]
			for i = #(list or {}), 1, -1 do
				if list[i].dir == "in" then
					local t = tonumber(list[i].t)
					if t and (not best or t > best) then best = t end
					break
				end
			end
		end
	end
	local bw = rawget(_G, "BoLWhispers")
	local db = type(bw) == "table" and bw.db
	if type(db) == "table" and not db.newer and type(db.convs) == "table" then
		for key in pairs(seenKey) do
			local c = db.convs[key]
			if type(c) == "table" and type(c.lines) == "table" then
				for i = #c.lines, 1, -1 do
					local ts = tostring(c.lines[i]):match("^(%d+)\ti\t")
					local t = ts and tonumber(ts)
					if t then
						if not best or t > best then best = t end
						break
					end
				end
			end
		end
	end
	local api = GK.ChatRecorder()
	if api and type(api.Conversation) == "function" then
		for _, n in ipairs(names) do
			local ok, list = pcall(api.Conversation, n, nil, WhisperWindow.KEEP)
			if ok and type(list) == "table" then
				for i = #list, 1, -1 do
					local m = list[i]
					if type(m) == "table" and m.dir == "in" then
						local t = tonumber(m.t)
						if t and (not best or t > best) then best = t end
						break
					end
				end
			end
		end
	end
	return best
end

--- "20:41", or "11/20 20:41" before today.
local function Stamp(t, now)
	now = now or time()
	if t >= GK.DayStart(now) then return date("%H:%M", t) end
	return date("%m/%d %H:%M", t)
end

--- The whispers ready to draw: "20:41 Ana: sure" in their colour, "20:40
--- You: ..." in his, oldest first.
function WhisperWindow.Lines(who, limit)
	if type(who) == "string" then who = { name = who } end
	local out = {}
	if type(who) ~= "table" then return out end
	local list = WhisperWindow.History(who, limit)
	local name = who.name or "?"
	for i = 1, #list do
		local m = list[i]
		local mine = m.dir == "out"
		local c = mine and MINE or THEIRS
		out[#out + 1] = {
			-- Who spoke, for a shift-click on the name (2.8.1); "You" is not one.
			speaker = (not mine) and name or nil,
			prefix = Stamp(m.t) .. " ",
			id = tostring(m.t) .. "|" .. m.dir .. "|" .. m.text,
			text = format("%s %s: %s", Stamp(m.t), mine and L["WHISPER_YOU"] or name,
				(m.text:gsub("[\r\n]+", " "))),
			r = c[1], g = c[2], b = c[3],
		}
	end
	return out
end

-- ---------------------------------------------------------------------------
-- Drawing
-- ---------------------------------------------------------------------------

local function CurrentLines()
	if not target then return {} end
	return WhisperWindow.Lines(target, WhisperWindow.KEEP)
end

--- The speaker's name on a drawn whisper is a button of its own (2.8.1), over
--- where the name sits on the line's first row: hover lights it, a shift-click
--- puts the name in his chat, any other click is the line's.
function WhisperWindow.PlaceName(b, item, h)
	local nb = b.nameButton
	if not item.speaker then
		nb.name = nil
		nb:Hide()
		return
	end
	local x, w = 0, 0
	if measure then
		WhisperWindow.ApplyFont(measure)
		measure:SetText(item.prefix or "")
		x = measure.GetStringWidth and measure:GetStringWidth() or 0
		measure:SetText(item.speaker)
		w = measure.GetStringWidth and measure:GetStringWidth() or 0
	end
	local size = WhisperWindow.FontSize()
	local row = (size > 0 and size or (baseSize or 12)) + 4
	nb:ClearAllPoints()
	nb:SetPoint("TOPLEFT", b, "TOPLEFT", x, 0)
	nb:SetSize(math.max(8, w), math.min(h or row, row))
	nb.name = item.speaker
	nb:Show()
end

--- Draws the newest whispers at the bottom, each wrapped to as many lines as
--- it needs, and as many as fit going up; the wheel goes back through older ones.
function WhisperWindow.Refresh()
	if not frame or not frame:IsShown() or not target then return end
	titleButton:SetText(format(L["WHISPER_TITLE"], target.name or "?"))
	local tfs = titleButton.GetFontString and titleButton:GetFontString()
	local tw = tfs and tfs.GetStringWidth and tfs:GetStringWidth() or 0
	titleButton:SetWidth(math.max(60, math.min(WIDTH - 60, tw + 28)))
	if tfs and tfs.ClearAllPoints then
		tfs:ClearAllPoints()
		tfs:SetPoint("CENTER", titleButton, "CENTER", 0, 0)
		if tfs.SetWidth then tfs:SetWidth(math.ceil(tw) + 2) end
	end
	-- Watch: for a person who can go on the watch list and is not on it.
	watchButton:SetEnabled(GK.WatchList ~= nil and target.source ~= "welcome"
		and not GK.WatchList.Listed(target.name, target.realm, target.guid))
	local lines = CurrentLines()
	if scrollAnchorId then
		for i = #lines, 1, -1 do
			if lines[i].id == scrollAnchorId then scroll = #lines - i break end
		end
	end
	local maxScroll = math.max(0, #lines - 1)
	if scroll > maxScroll then scroll = maxScroll end
	if scroll < 0 then scroll = 0 end
	scrollAnchorId = scroll > 0 and lines[#lines - scroll].id or nil
	local avail = body.GetHeight and body:GetHeight() or 0
	if avail <= 0 then avail = LINES * LINE_HEIGHT + 8 end
	local textWidth = math.max(100, (body.GetWidth and body:GetWidth() or 0) - 12)
	if textWidth <= 100 then textWidth = WIDTH - 22 end
	local y, idx, used = 4, #lines - scroll, 0
	for i = 1, LINES do
		local b = lineButtons[i]
		local item = lines[idx]
		local placed = false
		if item then
			WhisperWindow.ApplyFont(b.text)
			b.text:SetWidth(textWidth)
			b.text:SetText(item.text)
			b.text:SetTextColor(item.r, item.g, item.b)
			local measured = b.text.GetStringHeight and b.text:GetStringHeight() or 0
			local h = math.max(LINE_HEIGHT, math.ceil(measured))
			if used == 0 or y + h <= avail - 4 then
				b:ClearAllPoints()
				b:SetPoint("BOTTOMLEFT", body, "BOTTOMLEFT", 6, y)
				b:SetPoint("BOTTOMRIGHT", body, "BOTTOMRIGHT", -6, y)
				b:SetHeight(h)
				b.full = item.text
				b.id = item.id
				WhisperWindow.PlaceName(b, item, h)
				if selected[item.id] then b.sel:Show() else b.sel:Hide() end
				b:Show()
				y, idx, used, placed = y + h, idx - 1, used + 1, true
			end
		end
		if not placed then
			b.full = nil
			b.id = nil
			b.nameButton.name = nil
			b.nameButton:Hide()
			b:Hide()
			idx = 0
		end
	end
	if #lines == 0 then
		emptyText:SetText(format(L["WHISPER_EMPTY"], target.name or "?"))
		emptyText:Show()
	else
		emptyText:Hide()
	end
end

-- reach-audit: queried by unit tests and wow-sim verification.
--- The texts drawn now, oldest first.
function WhisperWindow.ShownTexts()
	local out = {}
	for i = LINES, 1, -1 do
		local b = lineButtons[i]
		if b and b:IsShown() then out[#out + 1] = b.text:GetText() end
	end
	return out
end

-- ---------------------------------------------------------------------------
-- Text size (2.7.1)
-- ---------------------------------------------------------------------------

--- The saved text size, or 0 for the game's own.
function WhisperWindow.FontSize()
	local v = tonumber(GK.Config.Get("ui.whisperFontSize")) or 0
	if v < WhisperWindow.FONT_MIN then return 0 end
	return math.min(math.floor(v), WhisperWindow.FONT_MAX)
end

--- The lines' font at the saved size (nothing to do at the game's own size).
function WhisperWindow.ApplyFont(fs)
	local size = WhisperWindow.FontSize()
	if size > 0 and basePath and fs and fs.SetFont then fs:SetFont(basePath, size, baseFlags) end
end

--- + (1) and - (-1): one point bigger or smaller, saved.
--- @return number the size now
function WhisperWindow.ChangeFontSize(delta)
	local now = WhisperWindow.FontSize()
	if now == 0 then now = math.floor((baseSize or 12) + 0.5) end
	local size = math.max(WhisperWindow.FONT_MIN, math.min(WhisperWindow.FONT_MAX, now + (delta or 0)))
	local ok, reason = GK.Config.Set("ui.whisperFontSize", size)
	if not ok and reason then GK.Warn(reason) end
	WhisperWindow.Refresh()
	return size
end

-- ---------------------------------------------------------------------------
-- Selecting and copying (2.7.1)
-- ---------------------------------------------------------------------------

selection.Get = function(id) return selected[id] == true end
selection.Set = function(id, on) selected[id] = on and true or nil end
selection.Clear = function() selected = {} end
selection.Count = function()
	local n = 0
	for _ in pairs(selected) do n = n + 1 end
	return n
end

--- The selected whispers as they are drawn, oldest first, one per line.
function WhisperWindow.SelectedText()
	local out = {}
	for _, item in ipairs(CurrentLines()) do
		if selected[item.id] then out[#out + 1] = item.text end
	end
	return table.concat(out, "\n")
end

-- reach-audit: queried by unit tests and wow-sim verification.
function WhisperWindow.SelectedCount()
	local n = 0
	for _, item in ipairs(CurrentLines()) do
		if selected[item.id] then n = n + 1 end
	end
	return n
end

local function SetHint(text)
	if hintText then hintText:SetText(text or "") end
end

--- The copy box while whispers are selected; the send box when none are.
local function UpdateCopy()
	if not frame then return end
	local n = WhisperWindow.SelectedCount()
	copySeq = copySeq + 1
	if n == 0 then
		copyValue = nil
		if copyBox then
			copyBox:SetText("")
			copyBox:ClearFocus()
			copyBox:Hide()
		end
		if copyLabel then copyLabel:Hide() end
		input:Show()
		sendButton:SetEnabled(true)
		SetHint(L["WHISPER_SELECT_HINT"])
		return
	end
	copyValue = WhisperWindow.SelectedText()
	input:ClearFocus()
	input:Hide()
	sendButton:SetEnabled(false)
	copyBox:Show()
	copyLabel:SetText(format(L["WHISPER_COPY_READY"], n))
	copyLabel:Show()
	copyBox:SetText(copyValue)
	if copyBox.SetCursorPosition then copyBox:SetCursorPosition(0) end
	copyBox:SetFocus()
	if copyBox.HighlightText then copyBox:HighlightText() end
	local copyKey = GK.CopyPasteKeys()
	SetHint(format(L["WHISPER_COPY_HINT"], n, copyKey))
end

--- A click on a drawn whisper: the click rules of his member pages.
function WhisperWindow.ClickLine(id, shift, toggle)
	if not id then return false end
	local keys, index = {}, nil
	for i, item in ipairs(CurrentLines()) do
		keys[i] = item.id
		if item.id == id then index = i end
	end
	if not index then return false end
	local landed = GK.RowSelect.Click(selection, keys, index, shift, toggle)
	UpdateCopy()
	WhisperWindow.Refresh()
	return landed
end

function WhisperWindow.SelectAll()
	for _, item in ipairs(CurrentLines()) do selected[item.id] = true end
	UpdateCopy()
	WhisperWindow.Refresh()
	return WhisperWindow.SelectedCount()
end

function WhisperWindow.SelectNone()
	selected = {}
	selection.anchor = nil
	UpdateCopy()
	WhisperWindow.Refresh()
	if input and input.SetFocus and frame and frame:IsShown() then input:SetFocus() end
	return true
end

-- reach-audit: queried by unit tests and wow-sim verification.
function WhisperWindow.CopyText()
	if copyBox and copyBox:IsShown() then return copyValue end
	return nil
end

local function Send()
	if not target or not input then return false end
	local text = (input:GetText() or ""):gsub("^%s+", ""):gsub("%s+$", "")
	if text == "" then return false end
	-- A queued row: the queue's own reply, which also marks a question answered.
	local ok = target.key and GK.QueueFrame and GK.QueueFrame.ReplyTo(target.key, text)
	if not ok then
		local to = GK.TargetName(target.name, target.realm) or target.fullName or target.name
		if not to then return false end
		GK.Actions.WhisperTyped(text, to)
	end
	input:SetText("")
	return true
end
WhisperWindow.Send = Send

--- Keeps one whisper of this session, in memory: at most HEARD_PER_PERSON a person, HEARD_PEOPLE people.
--- Makes room for somebody new: the person heard longest ago goes. Without it, a session that had whispered 300
--- people heard nobody after them.
local function ForgetQuietest()
	local quietest, at
	for key, list in pairs(heard) do
		local t = list[#list].t
		if not at or t < at then quietest, at = key, t end
	end
	heard[quietest] = nil
	heardCount = heardCount - 1
end

local function Hear(event, text, sender)
	if type(text) ~= "string" or GK.API.IsSecret(text) or GK.API.IsSecret(sender) then return end
	local key = ShortKey(sender)
	if not key then return end
	local list = heard[key]
	if not list then
		if heardCount >= HEARD_PEOPLE then ForgetQuietest() end
		list = {}
		heard[key] = list
		heardCount = heardCount + 1
	end
	list[#list + 1] = { t = time(), dir = event == "CHAT_MSG_WHISPER_INFORM" and "out" or "in", text = text }
	if #list > HEARD_PER_PERSON then table.remove(list, 1) end
end

-- A whisper either way: kept for the session, and the window drawn again a moment later.
local function OnWhisperEvent(event, text, sender)
	Hear(event, text, sender)
	if event == "CHAT_MSG_WHISPER" and GK.QueueFrame and GK.QueueFrame.OnInboundWhisper then
		GK.QueueFrame.OnInboundWhisper(sender)
	end
	if not target or not frame or not frame:IsShown() then return end
	if GK.API.IsSecret(sender) then return end
	local short = GK.SplitFullName(type(sender) == "string" and sender or "") or sender
	local mine = Lower(short)
	local match = false
	for _, n in ipairs(NamesFor(target)) do
		if Lower(n) == mine or Lower(GK.SplitFullName(n) or n) == mine then match = true end
	end
	if not match then return end
	GK.After(0.1, WhisperWindow.Refresh)
end

-- ---------------------------------------------------------------------------
-- Construction
-- ---------------------------------------------------------------------------

local POSITION = "ui.whisperPos"

--- The end of a drag, by the frame or by its title: where it was left is where it opens next time.
local function StopDrag()
	frame:StopMovingOrSizing()
	GK.RosterWindow.SavePosition(frame, POSITION)
end

local OnClosed

local function Build()
	if frame then return end
	frame = GK.CreateFrame("Frame", "GuildKeeperWhisperWindow", UIParent, "BasicFrameTemplateWithInset")
	frame:SetSize(WIDTH, HEIGHT)
	GK.RosterWindow.RestorePosition(frame, POSITION, "CENTER", "CENTER", 300, 60)
	frame:SetFrameStrata("DIALOG")
	frame:SetToplevel(true)
	frame:SetMovable(true)
	frame:SetClampedToScreen(true)
	frame:EnableMouse(true)
	frame:RegisterForDrag("LeftButton")
	frame:SetScript("OnDragStart", function(self) self:StartMoving() end)
	frame:SetScript("OnDragStop", StopDrag)
	frame:Hide()
	frame:SetScript("OnHide", function() OnClosed() end)
	GK.CloseOnEscape("GuildKeeperWhisperWindow")

	titleText = frame.TitleText
		or (frame.TitleContainer and frame.TitleContainer.TitleText)
		or frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
	if not frame.TitleText and not (frame.TitleContainer and frame.TitleContainer.TitleText) then
		titleText:SetPoint("TOP", frame, "TOP", 0, -5)
	end
	if frame.CloseButton then
		frame.CloseButton:SetScript("OnClick", function() WhisperWindow.Close() end)
	end

	body = frame.Inset
	if not body then
		body = CreateFrame("Frame", nil, frame)
		frame.Inset = body
	end
	if body.ClearAllPoints then body:ClearAllPoints() end
	body:SetPoint("TOPLEFT", frame, "TOPLEFT", 4, STRIP_TOP - 26)
	body:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -6, 38)
	body:EnableMouseWheel(true)
	body:SetScript("OnMouseWheel", function(_, delta)
		scroll = scroll + ((delta or 0) > 0 and 1 or -1)
		scrollAnchorId = nil
		WhisperWindow.Refresh()
	end)

	-- All, None, then + and - (2.7.1), at the top left; the hint to their right.
	local function StripButton(text, width, anchor, onClick, tip)
		local btn = GK.CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
		btn:SetSize(width, 22)
		btn:SetText(text)
		local bfs = btn.GetFontString and btn:GetFontString()
		local bw = bfs and bfs.GetStringWidth and bfs:GetStringWidth() or 0
		btn:SetWidth(math.max(width, math.ceil(bw + 14)))
		if anchor then
			btn:SetPoint("LEFT", anchor, "RIGHT", 4, 0)
		else
			btn:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, STRIP_TOP)
		end
		btn:SetScript("OnClick", onClick)
		if tip then
			btn:SetScript("OnEnter", function(self)
				GameTooltip:SetOwner(self, "ANCHOR_TOP")
				GameTooltip:AddLine(tip(), 1, 1, 1, true)
				GameTooltip:Show()
			end)
			btn:SetScript("OnLeave", function() GameTooltip:Hide() end)
		end
		return btn
	end
	local function SizeTip()
		local size = WhisperWindow.FontSize()
		return format(L["WHISPER_SIZE_TIP"], size > 0 and size or math.floor((baseSize or 12) + 0.5))
	end
	allButton = StripButton(L["WHISPER_ALL"], 40, nil, function() WhisperWindow.SelectAll() end)
	noneButton = StripButton(L["WHISPER_NONE"], 40, allButton, function() WhisperWindow.SelectNone() end)
	biggerButton = StripButton("+", 24, noneButton, function() WhisperWindow.ChangeFontSize(1) end, SizeTip)
	smallerButton = StripButton("-", 24, biggerButton, function() WhisperWindow.ChangeFontSize(-1) end, SizeTip)
	-- Watch, on the other side: it is about the person, not about the lines.
	watchButton = StripButton(L["QUEUE_BTN_WATCH"], 56, nil, function()
		if target and GK.QueueFrame then GK.QueueFrame.WatchPerson(target) end
	end, function()
		if target and GK.WatchList and GK.WatchList.Listed(target.name, target.realm, target.guid) then
			return format(L["WATCH_ALREADY"], target.name)
		end
		return L["QUEUE_WATCH_TIP"]
	end)
	watchButton:ClearAllPoints()
	watchButton:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -10, STRIP_TOP)
	if watchButton.SetMotionScriptsWhileDisabled then watchButton:SetMotionScriptsWhileDisabled(true) end
	-- Two short lines at most, inside the window in every language.
	hintText = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	hintText:SetPoint("LEFT", smallerButton, "RIGHT", 8, 0)
	local stripUsed = 10 + allButton:GetWidth() + 4 + noneButton:GetWidth() + 4
		+ biggerButton:GetWidth() + 4 + smallerButton:GetWidth() + 8 + watchButton:GetWidth() + 6
	hintText:SetWidth(math.max(80, WIDTH - stripUsed - 12))
	hintText:SetHeight(24)
	hintText:SetJustifyH("LEFT")
	if hintText.SetJustifyV then hintText:SetJustifyV("MIDDLE") end
	hintText:SetWordWrap(true)
	if hintText.SetMaxLines then hintText:SetMaxLines(2) end
	hintText:SetText(L["WHISPER_SELECT_HINT"])

	for i = 1, LINES do
		---@type table
		local b = CreateFrame("Button", nil, body)
		b:SetHeight(LINE_HEIGHT)
		-- Selected (2.7.1): a gold band behind the text.
		b.sel = b:CreateTexture(nil, "BACKGROUND")
		b.sel:SetAllPoints()
		b.sel:SetColorTexture(1.0, 0.82, 0.0, 0.25)
		b.sel:Hide()
		b:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight")
		if b.RegisterForClicks then b:RegisterForClicks("LeftButtonUp", "RightButtonUp") end
		b:SetScript("OnClick", function(self, mouseButton)
			local shift, toggle = GK.RowSelect.Modifiers(mouseButton)
			WhisperWindow.ClickLine(self.id, shift, toggle)
		end)
		b.text = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		b.text:SetPoint("BOTTOMLEFT", b, "BOTTOMLEFT", 0, 0)
		b.text:SetJustifyH("LEFT")
		if b.text.SetJustifyV then b.text:SetJustifyV("BOTTOM") end
		b.text:SetWordWrap(true)
		if i == 1 and b.text.GetFont then basePath, baseSize, baseFlags = b.text:GetFont() end
		-- The whole whisper on hover too.
		b:SetScript("OnEnter", function(self)
			if not self.full or not GameTooltip then return end
			GameTooltip:SetOwner(self, "ANCHOR_TOP")
			GameTooltip:AddLine(self.full, 1, 1, 1, true)
			GameTooltip:Show()
		end)
		b:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)

		-- The speaker's name (2.8.1): shift-click puts it in his chat; any other
		-- click selects, as on the rest of the line.
		local nb = CreateFrame("Button", nil, b)
		nb:SetSize(8, LINE_HEIGHT)
		nb:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight")
		if nb.RegisterForClicks then nb:RegisterForClicks("LeftButtonUp", "RightButtonUp") end
		nb:SetScript("OnClick", function(self, mouseButton)
			if GK.API.IsShiftKeyDown() and self.name then
				GK.InsertNameInChat(self.name)
				return
			end
			local shift, toggle = GK.RowSelect.Modifiers(mouseButton)
			WhisperWindow.ClickLine(b.id, shift, toggle)
		end)
		nb:SetScript("OnEnter", function(self)
			if not GameTooltip or not self.name then return end
			GameTooltip:SetOwner(self, "ANCHOR_TOP")
			GameTooltip:AddLine(self.name, 1.0, 0.82, 0.0)
			GameTooltip:AddLine(L["NAME_SHIFT_TIP"], 1, 1, 1, true)
			GameTooltip:Show()
		end)
		nb:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
		nb:Hide()
		b.nameButton = nb
		b:Hide()
		lineButtons[i] = b
	end

	measure = body:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	measure:SetWordWrap(false)
	measure:Hide()

	-- The name in the title (2.8.1): shift-click puts it in his chat; a drag
	-- still moves the window.
	-- The button draws the title itself, so nothing lies under it.
	titleButton = CreateFrame("Button", nil, frame)
	titleButton:SetPoint("TOP", frame, "TOP", 0, -2)
	titleButton:SetSize(200, 18)
	titleButton:SetNormalFontObject("GameFontNormal")
	titleText:SetText("")
	titleText:Hide()
	titleButton:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight")
	titleButton:RegisterForDrag("LeftButton")
	titleButton:SetScript("OnDragStart", function() frame:StartMoving() end)
	titleButton:SetScript("OnDragStop", StopDrag)
	titleButton:SetScript("OnClick", function()
		if GK.API.IsShiftKeyDown() and target then GK.InsertNameInChat(target.name) end
	end)
	titleButton:SetScript("OnEnter", function(self)
		if not GameTooltip or not target then return end
		GameTooltip:SetOwner(self, "ANCHOR_TOP")
		GameTooltip:AddLine(target.name or "?", 1.0, 0.82, 0.0)
		GameTooltip:AddLine(L["NAME_SHIFT_TIP"], 1, 1, 1, true)
		GameTooltip:Show()
	end)
	titleButton:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)

	emptyText = body:CreateFontString(nil, "OVERLAY", "GameFontDisable")
	emptyText:SetPoint("LEFT", body, "LEFT", 12, 0)
	emptyText:SetPoint("RIGHT", body, "RIGHT", -12, 0)
	emptyText:SetJustifyH("CENTER")
	emptyText:SetWordWrap(true)
	emptyText:SetWidth(WIDTH - 40)   -- wraps inside the window in every language

	sendButton = GK.CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
	sendButton:SetSize(56, 22)
	sendButton:SetText(L["QUEUE_BTN_SEND"])
	local fs = sendButton.GetFontString and sendButton:GetFontString()
	local sw = fs and fs.GetStringWidth and fs:GetStringWidth() or 0
	sendButton:SetWidth(math.max(56, math.ceil(sw + 14)))
	sendButton:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -10, 10)
	sendButton:SetScript("OnClick", function() Send() end)

	inputWell = GK.CreateFrame("Frame", nil, frame, "InsetFrameTemplate")
	inputWell:SetHeight(22)
	inputWell:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 10, 10)
	inputWell:SetPoint("RIGHT", sendButton, "LEFT", -6, 0)

	input = CreateFrame("EditBox", nil, inputWell)
	input:SetPoint("TOPLEFT", inputWell, "TOPLEFT", 6, -2)
	input:SetPoint("BOTTOMRIGHT", inputWell, "BOTTOMRIGHT", -6, 2)
	if input.SetFrameLevel and inputWell.GetFrameLevel then
		input:SetFrameLevel((inputWell:GetFrameLevel() or 1) + 5)
	end
	input:EnableMouse(true)
	input:SetAutoFocus(false)
	input:SetFontObject("ChatFontNormal")
	input:SetMaxLetters(255)
	if input.SetJustifyH then input:SetJustifyH("LEFT") end
	input:SetScript("OnEnterPressed", function() Send() end)
	input:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)

	-- The copy box (2.7.1): in the same place, while whispers are selected.
	-- Read-only and selected, as the queue's /ginvite copy box is.
	copyBox = CreateFrame("EditBox", nil, inputWell)
	copyBox:SetPoint("TOPLEFT", inputWell, "TOPLEFT", 6, -2)
	copyBox:SetPoint("BOTTOMRIGHT", inputWell, "BOTTOMRIGHT", -6, 2)
	if copyBox.SetFrameLevel and inputWell.GetFrameLevel then
		copyBox:SetFrameLevel((inputWell:GetFrameLevel() or 1) + 6)
	end
	copyBox:EnableMouse(true)
	copyBox:SetAutoFocus(false)
	copyBox:SetFontObject("ChatFontNormal")
	copyBox:SetMultiLine(true)
	-- Drawn invisible (2.8.1): several lines do not fit the one-line well, and
	-- the selected whispers are already lit in the window. It still holds the
	-- text, focused and selected, which is all Cmd/Ctrl+C needs; the line
	-- below says what is in it.
	copyBox:SetAlpha(0)
	copyLabel = inputWell:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	copyLabel:SetPoint("LEFT", inputWell, "LEFT", 8, 0)
	copyLabel:SetPoint("RIGHT", inputWell, "RIGHT", -8, 0)
	copyLabel:SetJustifyH("LEFT")
	copyLabel:SetWordWrap(false)
	copyLabel:Hide()
	if copyBox.SetJustifyH then copyBox:SetJustifyH("LEFT") end
	copyBox:SetScript("OnTextChanged", function(self, userInput)
		if userInput and copyValue then
			self:SetText(copyValue)
			if self.HighlightText then self:HighlightText() end
		end
	end)
	copyBox:SetScript("OnEditFocusGained", function(self)
		if self.HighlightText then self:HighlightText() end
	end)
	copyBox:SetScript("OnMouseUp", function(self)
		if self.HighlightText then self:HighlightText() end
	end)
	-- Cmd/Ctrl+C: the client copies on the key; the line then says so
	-- (OnKeyDown, never OnKeyUp, which a Mac never sends with Cmd held:
	-- UI/QueueFrame.lua InviteBoxOnKeyDown).
	copyBox:SetScript("OnKeyDown", function(_, key)
		if (key == "C" or key == "c") and (GK.API.IsMetaKeyDown() or GK.API.IsControlKeyDown()) then
			local seq = copySeq
			GK.After(0.05, function()
				if seq ~= copySeq or not copyValue then return end
				local _, pasteKey = GK.CopyPasteKeys()
				SetHint(format(L["WHISPER_COPIED_HINT"], pasteKey))
			end)
		end
	end)
	copyBox:SetScript("OnEscapePressed", function() WhisperWindow.SelectNone() end)
	copyBox:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
	copyBox:Hide()
end

-- ---------------------------------------------------------------------------
-- Opening and closing
-- ---------------------------------------------------------------------------

--- Keeps what is typed and not sent for the person it is meant for, so it is there when they are opened again.
local function KeepDraft()
	if not target or not input then return end
	local text = input:GetText() or ""
	drafts[Lower(target.name)] = text:find("%S") and text or nil
end

--- Opens the window on one person (a queue candidate: key, name, realm).
function WhisperWindow.Open(who)
	if type(who) ~= "table" or type(who.name) ~= "string" or who.name == "" then return false end
	Build()
	local same = target and Lower(target.name) == Lower(who.name)
	if not same then KeepDraft() end
	target = { key = who.key, name = who.name, realm = who.realm, fullName = who.fullName, reply = who.reply,
		guid = who.guid or who.playerGUID, source = who.source }
	if not same then
		scroll = 0
		scrollAnchorId = nil
		selected = {}
		selection.anchor = nil
		if input then input:SetText(drafts[Lower(who.name)] or "") end
	end
	frame:Show()
	-- In front (0.10.1): the queue is a top-level window in the same strata, and the client raised it on the very
	-- press that opened this; Show does not raise. The guild lead, 9 Dec: "im clicking people but the chat isnt
	-- showing up" -- it had opened behind the queue.
	if frame.Raise then frame:Raise() end
	UpdateCopy()
	WhisperWindow.Refresh()
	if input and input.SetFocus then input:SetFocus() end
	return true
end

--- What closing ends, whichever way it was closed: the X, or Escape, for which the game hides the frame itself.
--- Hidden with the whole interface (Alt+Z) it is still open, and stays as it is.
OnClosed = function()
	if frame:IsShown() then return end
	KeepDraft()
	if input and input.ClearFocus then input:ClearFocus() end
	target = nil
	scroll = 0
	scrollAnchorId = nil
	selected = {}
	selection.anchor = nil
	copyValue = nil
	if copyBox then copyBox:Hide() end
	if copyLabel then copyLabel:Hide() end
end

function WhisperWindow.Close()
	if not frame then return false end
	frame:Hide()
	return true
end

function WhisperWindow.IsShown()
	return frame ~= nil and frame:IsShown()
end

-- reach-audit: queried by unit tests and wow-sim verification.
function WhisperWindow.Target()
	return target and target.name or nil
end

-- reach-audit: queried by unit tests and wow-sim verification.
function WhisperWindow.Widgets()
	if not frame then return nil end
	return { frame = frame, titleText = titleText, body = body, lines = lineButtons,
		input = input, inputWell = inputWell, send = sendButton, empty = emptyText,
		all = allButton, none = noneButton, bigger = biggerButton, smaller = smallerButton,
		watch = watchButton,
		hint = hintText, copy = copyBox, copyLabel = copyLabel, title = titleButton }
end

function WhisperWindow:OnEnable()
	GK.On("CHAT_MSG_WHISPER", function(text, sender) OnWhisperEvent("CHAT_MSG_WHISPER", text, sender) end)
	GK.On("CHAT_MSG_WHISPER_INFORM", function(text, sender) OnWhisperEvent("CHAT_MSG_WHISPER_INFORM", text, sender) end)
end
