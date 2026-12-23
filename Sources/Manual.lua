select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Sources/Manual.lua" -- stamp
-- Manual.lua
-- Layer: source. Names the player supplies directly.
--
-- Target, mouseover, or a pasted list. The least clever source and the one
-- most likely to be used when it matters -- someone recommended a player, or
-- a name came up in conversation.
--
-- Manual entries deliberately bypass the unguilded filter. The player looked
-- at this person and decided; second-guessing that would be the addon
-- overruling a human who has more context than it does.

local _, GK = ...
local L = GK.L

local Manual = GK.NewModule("Manual", "recruiting")

local function Queue(name, realm)
	if not name or name == "" then return false, L["MANUAL_NO_NAME"] end

	name = name:gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " ")

	-- Guarded on the hyphen rather than handed straight to SplitFullName,
	-- because this is the one caller with a realm ARGUMENT: AddTarget passes
	-- what UnitName gave it, and an embedded realm must win over that while a
	-- bare name must not overwrite it.
	if name:find("-", 1, true) then
		name, realm = GK.SplitFullName(name)
	end

	-- Normalised even when it came from the caller. A pasted realm is spaced the
	-- way a human types it -- "Thornbridge-Twisting Nether" against a /who hit on the
	-- same player gave "Twisting Nether" and "TwistingNether", which is two
	-- ledger entries for one person, so the recontact guard never fired between
	-- them. It also addressed the whisper with the spaced form, which is not the
	-- form whispers are addressed in at all.
	realm = GK.NormalizeRealm(realm) or GK.API.GetNormalizedRealmName()

	-- Capitalised the way the client expects, so a lowercase paste still
	-- addresses the whisper correctly (including two-part Forever names).
	name = GK.FormatCharacterName(name) or name

	local candidate = {
		name = name,
		realm = realm,
		fullName = GK.TargetName(name, realm),
		source = "manual",
	}

	-- Queue.Add returns the EXISTING entry on a duplicate, which is truthy, so
	-- the reason has to be consulted rather than just the first return value.
	-- Checking truthiness alone reported "added" for someone already queued.
	local queued, reason = GK.Queue.Add(candidate)
	if not queued or reason then
		if reason == "already-queued" then
			return false, format(L["MANUAL_QUEUED"], name)
		elseif reason == "not-eligible" then
			return false, format(L["MANUAL_ALREADY"], name)
		end
		return false, L["MANUAL_NO_NAME"]
	end

	-- Notify, NOT onChanged. That field is a compatibility hook for an external
	-- consumer and nothing sets it, so this line did nothing at all -- a manual add
	-- left every surface showing the state from before it. It is the exact bug
	-- the listener list replaced a single callback to fix, surviving at the two
	-- call sites that were never converted.
	GK.Controller.Notify()
	return true, format(L["MANUAL_ADDED"], name)
end

Manual.Queue = Queue

--- Adds the player that `unit` is. A guard or a boss has a name too, and used to be queued like anybody else.
local function AddUnit(unit)
	if not GK.API.UnitIsPlayer(unit) then return false, L["MANUAL_NO_TARGET"] end
	local name, realm = GK.API.UnitName(unit)
	if not name then return false, L["MANUAL_NO_TARGET"] end
	return Queue(name, realm)
end

--- Adds whoever the player currently has targeted.
function Manual.AddTarget()
	return AddUnit("target")
end

--- Adds whoever the cursor is over.
function Manual.AddMouseover()
	return AddUnit("mouseover")
end

--- Adds a whole pasted list. Split on commas, semicolons, tabs and newlines
--- first so Forever two-part names ("John Thornbridge, Frieren") stay whole;
--- falls back to whitespace tokens when a chunk holds three or more words.
function Manual.AddList(text)
	if type(text) ~= "string" then return 0 end

	local added, skipped = 0, 0
	for chunk in text:gmatch("[^,;\n\r\t]+") do
		local trimmed = chunk:gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " ")
		if trimmed ~= "" then
			if GK.IsValidCharacterName(trimmed) then
				local ok = Queue(trimmed)
				if ok then added = added + 1 else skipped = skipped + 1 end
			else
				for token in trimmed:gmatch("%S+") do
					local ok = Queue(token)
					if ok then added = added + 1 else skipped = skipped + 1 end
				end
			end
		end
	end

	return added, skipped
end
