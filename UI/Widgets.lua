select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/Widgets.lua" -- stamp
-- Widgets.lua
-- Layer: UI. The widgets more than one page shares. Moved here from UI/TemplatesFrame.lua in 2.10.0 (suite
-- plan 1.3.2) unchanged: TemplatesFrame keeps `UI.OneLineBox` as an alias of the same function, and
-- the message-of-the-day page and the whisper pages now reach it here. Loaded before every page, and
-- defining functions only: nothing here runs until a page builds a box.

local ADDON, GK = ...
local L = GK.L

local Widgets = {}
GK.Widgets = Widgets

-- ---------------------------------------------------------------------------
-- How wide words are, and a button as wide as its words
-- ---------------------------------------------------------------------------

--- The width of a font string's words, uncut: what they need, where the client can say it, else what they take up now.
--- 0 with no font string.
---@param fs WoWFontString|nil
---@return number
function Widgets.TextWidth(fs)
	if not fs then return 0 end
	local w = fs.GetUnboundedStringWidth and fs:GetUnboundedStringWidth() or 0
	if w > 0 then return w end
	return fs.GetStringWidth and fs:GetStringWidth() or 0
end

--- Makes a button as wide as its words and `pad`, never under `minWidth`. Returns the width.
function Widgets.FitButton(button, minWidth, pad)
	local fs = button.GetFontString and button:GetFontString()
	local width = math.max(minWidth, math.ceil(Widgets.TextWidth(fs) + pad))
	button:SetWidth(width)
	return width
end

--- The fill and border of a bar on the screen (the recruiting bar and the Roster bar): gold when something is ready
--- for a press, slate when nothing is.
function Widgets.PaintBar(bar, ready)
	if ready then
		bar:SetBackdropColor(0.20, 0.15, 0.03, 0.94)
		bar:SetBackdropBorderColor(1.0, 0.82, 0.0, 1.0)
	else
		bar:SetBackdropColor(0.08, 0.08, 0.11, 0.90)
		bar:SetBackdropBorderColor(0.55, 0.55, 0.60, 0.95)
	end
end

--- After a list has redrawn its rows: an open tooltip that belongs to one of them says what that row shows now, or
--- goes. The pointer has not left the row, so the game says nothing, and the tooltip went on about the person or
--- the line that was there before (2026-12-23).
function Widgets.RenewTip(rows)
	local tip = GameTooltip
	if not (tip and tip.IsOwned and tip:IsShown()) then return end
	for _, row in ipairs(rows) do
		if tip:IsOwned(row) then
			tip:Hide()
			local enter = row:IsShown() and row:GetScript("OnEnter")
			if enter then enter(row) end
			return
		end
	end
end

--- Gives a row of a scrolled list of boxes the line `index`. A box with the cursor in it is never redrawn, so one that
--- now belongs to another line loses the cursor first: its old words would be written over that line at the next key.
function Widgets.HoldLine(row, index)
	if row.index ~= index and row.editor:HasFocus() then row.editor:ClearFocus() end
	row.index = index
end

--- Takes the cursor out of every box, before lines are removed or moved.
function Widgets.LeaveBoxes(rows)
	for _, row in ipairs(rows) do row.editor:ClearFocus() end
end

-- ---------------------------------------------------------------------------
-- A box that holds one whisper (2.5.9)
-- ---------------------------------------------------------------------------

-- How a whisper box counts: the default measure below.
local WHISPER = {
	bytes = function(text) return GK.Text.WhisperBytes(text) end,
	refuse = function(text, old) return GK.Text.RefuseTooLong(text, old) end,
}

--- Makes `editor` refuse any text that would not fit one whisper, and keeps
--- `counter` saying how full it is ("187 / 255"). The guild lead, 2026-11-19:
--- "this should support multi line template setup that doesn't allow me to
--- type more than one message will fit".
---
--- TWO LAYERS, because only one of them is certain:
---   1. The client's own cap. EditBox:SetMaxBytes is in the Forever client's
---      API documentation (Guides/AddonDevelopment.md §1r), so the box itself
---      stops taking keys at the cap. It caps the box's OWN bytes, so it is
---      set to what the tokens leave room for, again on every change, and one
---      over, in case the client counts the string's terminator in it.
---   2. Refusal here. A change that would take the text over one whisper
---      (Templates.WhisperBytes, {name} at its longest) is put back: the box
---      returns to the text it had and the cursor to where it was. A text
---      already over -- saved by hand, or from before 2.5.9 -- may still be
---      shortened, never lengthened (Templates.RefuseTooLong).
--- A line break is a space: one whisper is one line, and Enter leaves the box.
---
--- @param editor table the EditBox
--- @param counter table|nil a FontString for "187 / 255"
--- @param counterFormat string the locale format for it, (bytes, limit[, nameBytes])
--- @param onText fun(text: string) every text the box accepts from typing
--- @param measure table|nil another box's counting (2.5.12, the message of the
---   day): `bytes(text)`, `limit`, `refuse(text, old)`; a whisper's by default
--- @return table cap  cap.Set(text) puts a saved text in without it counting as typing
function Widgets.OneLineBox(editor, counter, counterFormat, onText, measure)
	measure = measure or WHISPER
	local cap = { good = "", bytes = 0 }
	local setting = false

	local function Show(text)
		local limit = measure.limit or GK.CHAT_LIMIT
		local bytes = measure.bytes(text)
		cap.bytes = bytes
		if counter then
			counter:SetText(format(counterFormat, bytes, limit, GK.Text.WORST_BYTES.name))
			if bytes > limit then
				counter:SetTextColor(1.0, 0.35, 0.35)
			elseif bytes > limit - 25 then
				counter:SetTextColor(1.0, 0.82, 0.2)
			else
				counter:SetTextColor(0.6, 0.85, 1.0)
			end
		end
		if editor.SetMaxBytes then
			local room = limit - (bytes - #text)
			editor:SetMaxBytes(math.max(#text, room) + 1)
		end
	end
	cap.Show = function() Show(cap.good) end

	--- Puts `text` in the box as the box's own. The client cap is lifted
	--- first (0 is no limit): left at the last line's cap, a client that
	--- enforces it on SetText could cut a longer saved line, and the next
	--- keystroke would save the cut. Show then sets the cap for this text.
	local function Put(text)
		if editor.SetMaxBytes then editor:SetMaxBytes(0) end
		setting = true
		editor:SetText(text)
		setting = false
	end

	function cap.Set(text)
		text = type(text) == "string" and text or ""
		cap.good = text
		Put(text)
		Show(text)
	end

	editor:SetScript("OnTextChanged", function(self)
		if setting then return end
		local typed = self:GetText() or ""
		local text = typed:gsub("[\r\n]+", " ")
		local refused = measure.refuse(text, cap.good) ~= nil
		if refused then text = cap.good end
		if text ~= typed then
			local cursor = self.GetCursorPosition and self:GetCursorPosition()
			Put(text)
			if cursor then
				self:SetCursorPosition(math.max(0, math.min(#text, cursor - (#typed - #text))))
			end
		end
		Show(text)
		if refused then return end
		cap.good = text
		onText(text)
	end)
	editor:SetScript("OnEnterPressed", editor.ClearFocus)

	return cap
end
