-- Locales.lua
-- Layer: infrastructure. The string table and its lookup rules.
-- Loaded before everything, including Core.lua, which uses it for error text.

local ADDON, GK = ...

-- ---------------------------------------------------------------------------
-- The table
-- ---------------------------------------------------------------------------
-- A missing key returns the key itself rather than nil. A UI showing
-- "BTN_SCAN" is ugly; a UI erroring on a concatenation with nil is broken, and
-- the difference matters most in exactly the locales the author cannot test.

local L = setmetatable({}, {
	__index = function(self, key)
		rawset(self, key, key)
		return key
	end,
})

GK.L = L

-- ---------------------------------------------------------------------------
-- Registration
-- ---------------------------------------------------------------------------

local CLIENT = GetLocale()

--- Which locales were machine-translated and have not had a native pass.
--- Recorded rather than hidden: community translators need to know which
--- strings are unreviewed, and REQUIREMENTS §13.1 requires it be visible.
GK.machineTranslatedLocales = {}

--- Applies a locale table.
---
--- `enUS` is always applied and forms the base, so a key absent from a
--- translation falls back to English rather than to its own name. Every other
--- locale is applied only when it matches the client, and overwrites the base.
---
--- @param code string locale code, e.g. "deDE"
--- @param machineTranslated boolean true when no native speaker has reviewed it
--- @param strings table key -> translated string
function GK.RegisterLocale(code, machineTranslated, strings)
	if code ~= "enUS" and code ~= CLIENT then return end

	if machineTranslated then
		GK.machineTranslatedLocales[code] = true
	end

	for key, value in pairs(strings) do
		-- Empty strings are how translation platforms represent "not yet
		-- translated". Treating them as translations would blank the UI.
		if type(value) == "string" and value ~= "" then
			rawset(L, key, value)
		end
	end
end

--- True when the running client's interface strings have not been reviewed by
--- a native speaker. The Settings panel surfaces this with an invitation to
--- contribute corrections.
function GK.IsLocaleUnreviewed()
	return GK.machineTranslatedLocales[CLIENT] == true
end

GK.clientLocale = CLIENT
