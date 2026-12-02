select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/RowSelect.lua" -- stamp
-- RowSelect.lua
-- Layer: UI. Selecting rows with the mouse the way a file list does, shared by
-- every list that has it: Level Bands (2.5.8) and, since 2.5.20, Promote,
-- Demote and Remove Members. The guild lead, 2026-11-21: "i want the shift
-- click ctrl click command click functionality in these 3 screens like i did
-- on some other screen".
--
--   click              selects that one row alone; clicking it again, when it
--                      is the only one selected, clears it
--   Shift-click        selects every row from the last click to this one, in
--                      the order the rows are shown (so any sort works)
--   Ctrl- or Cmd-click adds or removes that one row (a right-click too,
--                      because a Mac may report Ctrl-click as one)
--   Shift with Ctrl/Cmd adds the range to what is already selected
--
-- A row the list says may not be selected (a greyed member) is never added,
-- by a click or by a range; one already selected can still be removed.
--
-- The list keeps its own selection; this file only decides what a click does
-- to it, through four functions the list hands over in `state`:
--   state.Get(key) -> bool, state.Set(key, on), state.Clear(), state.Count()
-- and optionally state.Allowed(key) -> bool. `state.anchor` is the key the
-- next Shift-click extends from.

local ADDON, GK = ...

local RowSelect = GK.NewModule("RowSelect")

--- Applies one click on row `index` of `keys` (the keys in the order shown).
--- @return boolean whether the click landed on a row
function RowSelect.Click(state, keys, index, shift, toggle)
	local key = keys[index]
	if key == nil then return false end
	local allowed = state.Allowed or function(_) return true end

	local from
	if shift and state.anchor ~= nil then
		for i = 1, #keys do
			if keys[i] == state.anchor then from = i end
		end
	end

	if from then
		if not toggle then state.Clear() end
		for i = math.min(from, index), math.max(from, index) do
			if allowed(keys[i]) then state.Set(keys[i], true) end
		end
	elseif toggle then
		if state.Get(key) then
			state.Set(key, false)
		elseif allowed(key) then
			state.Set(key, true)
		end
		state.anchor = key
	else
		local only = state.Get(key) and state.Count() == 1
		state.Clear()
		if not only and allowed(key) then state.Set(key, true) end
		state.anchor = key
	end
	return true
end

--- The modifier keys and button of a click, as RowSelect.Click takes them.
function RowSelect.Modifiers(mouseButton)
	local toggle = GK.API.IsControlKeyDown() or GK.API.IsMetaKeyDown() or mouseButton == "RightButton"
	return GK.API.IsShiftKeyDown() and true or false, toggle and true or false
end
