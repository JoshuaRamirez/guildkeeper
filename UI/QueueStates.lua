select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/QueueStates.lua" -- stamp
-- QueueStates.lua
-- Layer: UI. What state a recruiting queue row is in, and its colour: the one source of truth (3.1.0).
--
-- The guild lead, 2026-11-30: "the color coding could use a use case analysis and design taxonomy to understand what
-- everything should be. i'd expect a green tilted tint for yes red for no, and diff colors for diff states based on
-- that, blue for invited". The analysis, the palette and the precedence are
-- docs/design/2026-11-30-recruiter-queue-color-taxonomy.md; this file is them, as code. The queue window asks
-- Classify for a row's state and paints the row from PALETTE and CHROME; it holds no colour of its own.
--
-- A STATE IS A FILL; FOCUS IS CHROME. Until 3.1.0 the Reply Bar's row was a gold fill and the next-to-invite row a
-- green one, so selecting a row hid what it was, and "next" wore the colour a yes needed. Now a row has exactly one
-- state (the tint, and the badge that says it in words) and up to two marks of focus drawn on top of it.

local _, GK = ...

local QueueStates = {}
GK.QueueStates = QueueStates

-- The states, in precedence order: the first that applies is the row's state (the design note, section 5).
QueueStates.ORDER = {
	"watch", "invited", "no", "declined", "missed", "unreachable", "welcome",
	"yesAsked", "yes", "question", "infoSent", "answered", "cold",
}

-- Each state's tint (r, g, b, a) and the locale key of its name, shown first in the row's tooltip (the design note, section 4).
QueueStates.PALETTE = {
	watch       = { r = 1.00, g = 0.45, b = 0.00, a = 0.26, name = "QUEUE_STATE_WATCH" },
	invited     = { r = 0.30, g = 0.60, b = 1.00, a = 0.24, name = "QUEUE_STATE_INVITED" },
	no          = { r = 0.95, g = 0.20, b = 0.20, a = 0.22, name = "QUEUE_STATE_NO" },
	declined    = { r = 0.85, g = 0.25, b = 0.50, a = 0.18, name = "QUEUE_STATE_DECLINED" },
	missed      = { r = 0.45, g = 0.55, b = 0.75, a = 0.18, name = "QUEUE_STATE_MISSED" },
	unreachable = { r = 0.55, g = 0.55, b = 0.60, a = 0.14, name = "QUEUE_STATE_UNREACHABLE" },
	welcome     = { r = 0.65, g = 0.45, b = 1.00, a = 0.20, name = "QUEUE_STATE_WELCOME" },
	yesAsked    = { r = 0.60, g = 0.90, b = 0.20, a = 0.22, name = "QUEUE_STATE_YES_ASKED" },
	yes         = { r = 0.20, g = 0.85, b = 0.40, a = 0.22, name = "QUEUE_STATE_YES" },
	question    = { r = 1.00, g = 0.75, b = 0.10, a = 0.20, name = "QUEUE_STATE_QUESTION" },
	infoSent    = { r = 0.15, g = 0.80, b = 0.80, a = 0.18, name = "QUEUE_STATE_INFO_SENT" },
	answered    = { r = 1.00, g = 0.75, b = 0.10, a = 0.10, name = "QUEUE_STATE_ANSWERED" },
	-- Cold rows keep the zebra stripe: alternate rows only (ZEBRA), none on the others.
	cold        = { r = 1.00, g = 1.00, b = 1.00, a = 0.04, name = "QUEUE_STATE_COLD", zebra = true },
}

-- The marks of focus, drawn over the state (the design note, section 3, F1 and F2).
QueueStates.CHROME = {
	active = { r = 1.00, g = 0.82, b = 0.00, a = 0.95 },   -- the row the Reply Bar or the invite box is on
	next   = { r = 0.30, g = 1.00, b = 0.40, a = 0.95 },   -- the row the next /ginvite is for
}

-- Invite marks (Pipeline/InviteFlow.lua) and the state each one is.
local MARK_STATE = {
	waiting = "invited", declined = "declined", refusing = "declined",
	offline = "missed", noanswer = "missed", guilded = "unreachable",
}

--- The state of one row. `m` is the queue window's row model (UI/QueueFrame.lua RowModel): `watchMark`,
--- `inviteState`, `saidNo`, `source`, `isQuestion`, `answered`, `hasFollowUp`, `infoSentAt`, `inbound`.
function QueueStates.Classify(m)
	if type(m) ~= "table" then return "cold" end
	if m.watchMark and m.watchMark ~= "" then return "watch" end
	local fromMark = m.inviteState and MARK_STATE[m.inviteState]
	if fromMark == "invited" then return "invited" end
	if m.saidNo then return "no" end
	if fromMark then return fromMark end
	if m.source == "welcome" then return "welcome" end
	if m.source == "reply" or m.source == "guildfinder" or m.forceInvite then
		return m.hasFollowUp and "yesAsked" or "yes"
	end
	if m.isQuestion and not m.answered then return "question" end
	if m.infoSentAt then return "infoSent" end
	if m.isQuestion or m.inbound then return "answered" end
	return "cold"
end

--- The tint for `state` on the row at list position `index`: r, g, b, a, or nil for none (a cold row's odd line).
function QueueStates.Tint(state, index)
	local p = QueueStates.PALETTE[state] or QueueStates.PALETTE.cold
	if p.zebra and (tonumber(index) or 1) % 2 ~= 0 then return nil end
	return p.r, p.g, p.b, p.a
end

--- The state's name, in its own colour, for the first line of the row's tooltip.
function QueueStates.Name(state)
	local p = QueueStates.PALETTE[state] or QueueStates.PALETTE.cold
	return GK.L[p.name], p.r, p.g, p.b
end

--- How many rows of `models` are in each state, for /gk diag: { [state] = n }, every state present.
function QueueStates.Count(models)
	local counts = {}
	for i = 1, #QueueStates.ORDER do counts[QueueStates.ORDER[i]] = 0 end
	for i = 1, #(models or {}) do
		local s = models[i].state or QueueStates.Classify(models[i])
		counts[s] = (counts[s] or 0) + 1
	end
	return counts
end
