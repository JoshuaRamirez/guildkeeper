select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Pipeline/Actions.lua" -- stamp
-- Actions.lua
-- Layer: pipeline. What one press actually does to one candidate.
--
-- Both calls below are restricted (Guides/AddonDevelopment.md §1b, §1d), so
-- Process() MUST be reached from a hardware event. The saving grace, observed
-- from a working addon and recorded as [O] in the guides, is that the gate is
-- PER EVENT rather than per call: several protected calls execute inside one
-- hardware-event frame. That is the difference between a usable tool and an
-- unusable one, and it is why one press can whisper a candidate and then
-- invite them.
--
-- Nothing here is deferred, retried on a timer, or queued for later. A
-- deferred call has left the hardware-event frame and will simply be refused,
-- silently, which would present as "the addon sometimes does nothing".
-- (The one exception is below, in Info and the welcome's follow-up: the later
-- parts of a WHISPER or GUILD message go out on a timer, which is allowed
-- because neither channel needs a hardware event.)

local _, GK = ...
local L = GK.L

-- "messages" (2026-11-30): sending in order is shared by recruiting and welcoming (GuildKeeper_Welcomer).
local Actions = GK.NewModule("Actions", "messages")

-- ---------------------------------------------------------------------------
-- The whisper gate: one whisper at a time (2.5.7)
-- ---------------------------------------------------------------------------
-- The guild lead, 2026-11-18: "i want to prevent hitting the blizzard rate
-- limits - can u update the whisper to only let me hit whisper once the prior
-- whisper has been sent"; and then "make that a configurable on off setting".
--
-- Blizzard throttles chat on the server and tells the addon nothing, so the
-- only limit GuildKeeper can keep is its own: after a whisper goes out, the
-- next one waits until that one is CONFIRMED sent. Confirmed means, whichever
-- comes first:
--
--   * the server's echo of it, CHAT_MSG_WHISPER_INFORM, matched on the text
--     (the target comes back with or without its realm, the text is ours byte
--     for byte; the same rule the Info parts already pace on);
--   * the server's "No player named '%s' is currently playing."
--     (ERR_CHAT_PLAYER_NOT_FOUND_S, CHAT_MSG_SYSTEM) for that same person: a
--     whisper to someone offline never echoes, and this is what comes instead;
--   * `pipeline.whisperGateWait` seconds (5 by default), so a whisper the
--     server answers with neither can never leave the buttons dead.
--
-- WHAT IT DOES TO A PRESS. Only disables. Controller.Describe reports the big
-- button as "Sending..." and not ready, the row's Msg and Info buttons and the
-- Reply Send button are disabled, and a press that reaches a send anyway (a
-- keybind, a slash command) is refused with a line saying why. Nothing pressed
-- is ever deferred to a timer: a recruiting press stays inside its own
-- hardware-event frame (this file's header), the gate just says "not yet".
--
-- WHAT IT DOES TO THE AUTOMATIC WHISPERS. The welcome whispers (and any other
-- multi-part send, Actions.SendInOrder) take turns: a whisper flight that
-- would start while the gate is shut waits in line and starts when it opens,
-- so five people joining at once are five welcomes one after another, not ten
-- whispers in the same second. Those were on timers already; whispers need no
-- hardware event (Guides/AddonDevelopment.md §1am).
--
-- OFF (`pipeline.whisperGate` false), everything is exactly as in 2.5.6.

--- The whisper awaiting confirmation: { text, target, serial }, or nil.
local gate = nil
local gateSerial = 0
--- Whisper flights waiting their turn behind the gate, oldest first.
local held = {}
--- "No player named '(.-)' is currently playing." from the client's string.
local notFoundPattern = nil

local inFlight = {}   -- multi-part sends, by lower-cased target; see below

function Actions.WhisperGateOn()
	return GK.Config.Get("pipeline.whisperGate") and true or false
end

--- The longest the gate waits for a confirmation, in seconds.
function Actions.WhisperGateWait()
	return GK.Config.Get("pipeline.whisperGateWait") or 5
end

--- True while a whisper flight (not one waiting in line) is going out.
local function WhisperFlightActive()
	for _, flight in pairs(inFlight) do
		if flight.channel == "WHISPER" and not flight.held then return true end
	end
	return false
end

--- True while the gate is shut: a whisper is awaiting confirmation, a
--- multi-part whisper is still going out, or whispers are waiting their turn.
--- Always false with the gate switched off.
function Actions.WhisperBusy()
	if not Actions.WhisperGateOn() then return false end
	return gate ~= nil or WhisperFlightActive() or #held > 0
end

--- What the gate is waiting on, for `/gkeeper diag` and the UI simulator:
--- the unconfirmed whisper's text and target (nil when none), whether a
--- multi-part whisper is still going out, and how many wait in line.
--- @return table { text, target, sending, waiting }
function Actions.WhisperGateState()
	return {
		text = gate and gate.text or nil,
		target = gate and gate.target or nil,
		sending = WhisperFlightActive(),
		waiting = #held,
	}
end

local SendPart          -- forward: the gate starts held flights with it
local StartNextHeld

--- Opens the gate on a confirmation (or the timeout), lets the next waiting
--- whisper go, and redraws the buttons.
local function OpenGate(why)
	if not gate then return end
	gate = nil
	GK.Debug("whisper gate open: %s", why)
	StartNextHeld()
	GK.Controller.Notify()
end

--- Starts the whispers waiting in line, as many as the gate allows: one with
--- the gate on, all of them once it has been switched off.
StartNextHeld = function()
	while #held > 0 do
		if Actions.WhisperGateOn() and (gate ~= nil or WhisperFlightActive()) then return end
		local flight = table.remove(held, 1)
		flight.held = nil
		if inFlight[flight.key] == flight then
			-- A refusal drops that flight (SendPart) and the line moves on: an
			-- automatic whisper has nobody to tell but the log.
			local ok, err = pcall(SendPart, flight, 1)
			if not ok then GK.Debug("a waiting whisper was refused: %s", tostring(err)) end
		end
	end
end

--- Every whisper GuildKeeper sends goes out through here, so every one of
--- them shuts the gate behind it. Raises, like SendChatMessage, when the
--- client refuses it; a refused whisper shuts nothing.
local function SendWhisper(text, target)
	GK.API.SendChatMessage(text, "WHISPER", nil, target)
	if not Actions.WhisperGateOn() then
		gate = nil
		return
	end
	gateSerial = gateSerial + 1
	local serial = gateSerial
	gate = { text = text, target = target, serial = serial }
	GK.After(Actions.WhisperGateWait(), function()
		if gate and gate.serial == serial then OpenGate("timeout") end
	end)
end

Actions.SendWhisper = SendWhisper

--- The bare, lower-cased name of a target ("Ana-Blackrock" and "ana" are one).
local function BareName(target)
	if type(target) ~= "string" then return nil end
	return (target:match("^([^-]+)") or target):lower()
end

--- The server's "no such player online": opens the gate when it names the
--- person the waiting whisper went to.
local function OnSystem(message)
	if not notFoundPattern or type(message) ~= "string" then return end
	if GK.API.IsSecret and GK.API.IsSecret(message) then return end
	local who = message:match(notFoundPattern)
	if not who then return end
	-- Told to the queue window (3.1.0), so an Info that never reached them is not remembered as sent.
	if Actions.onNotFound then Actions.onNotFound(who) end
	-- The rest of a message in parts is not sent to somebody who is not there: each part brought the same error line.
	local dropped = false
	for key, flight in pairs(inFlight) do
		if flight.channel == "WHISPER" and not flight.held and BareName(flight.target) == BareName(who) then
			inFlight[key] = nil
			dropped = true
		end
	end
	if gate and BareName(who) == BareName(gate.target) then
		OpenGate("not-found")
	elseif dropped then
		StartNextHeld()
		GK.Controller.Notify()
	end
end

--- Extension point, nil by default: called with the name in the server's "no such player online" (3.1.0,
--- UI/QueueFrame.lua sets it).
Actions.onNotFound = nil

-- ---------------------------------------------------------------------------
-- Primitives
-- ---------------------------------------------------------------------------

--- Whispers one candidate with a resolved template.
--- @return boolean sent, string|nil text
local function Whisper(candidate, template)
	local text = GK.Templates.Resolve(template.text, candidate)
	if text == "" then return false, nil end

	local target = candidate.fullName or candidate.name
	if not target or target == "" then return false, nil end

	-- The watch list's last word (Data/WatchList.lua Guard) refuses the whisper inside the client call, which returns
	-- nothing either way: asked here first, so a refused whisper is not reported sent, counted in the stats or written
	-- to the ledger as a contact (2026-12-06), and does not shut the whisper gate on a confirmation that never comes.
	local WatchList = GK.WatchList
	if WatchList and WatchList.Refuses and (WatchList.Refuses(target, candidate.guid)
		or WatchList.Refuses(candidate.name, candidate.guid)) then
		WatchList.Notice("send", target, nil, candidate.guid)
		return false, nil
	end

	-- SendChatMessage returns nothing useful; Compat returns nil on a refused
	-- protected call, which is indistinguishable from a normal return. So
	-- success here means "the call did not error", not "the server delivered
	-- it". Nothing downstream should claim more than that.
	SendWhisper(text, target)
	return true, text
end

--- When an invite was last attempted, so an error arriving just after one can
--- be attributed to it rather than to whatever else the player was doing.
local lastInviteAt = 0

function Actions.InvitedRecently(within)
	local now = GK.API.GetTime() or 0
	return (now - lastInviteAt) <= (within or 3)
end

--- Stamps that a guild invite attempt was initiated or confirmed so
--- UI_ERROR_MESSAGE attribution in Tracking/Observer.lua stays armed.
function Actions.NoteInviteAttempt()
	lastInviteAt = GK.API.GetTime() or 0
end

--- Invites one candidate to the guild.
local function Invite(candidate)
	local target = candidate.fullName or candidate.name
	if not target or target == "" then return false end
	-- Classic / Forever 1.60.1 marks C_GuildInfo.Invite strictly Blizzard-UI-only
	-- (#protected + DisallowFromMacro in C++): calling it from addon Lua pops
	-- ADDON_ACTION_FORBIDDEN and calling /ginvite from a SecureActionButtonTemplate
	-- macro pops MACRO_ACTION_FORBIDDEN (Guides/AddonDevelopment.md §1i). Forever
	-- invites use QueueFrame's pre-selected /ginvite copy bar + ERR_GUILD_INVITE_S.
	if GK.IsForever and GK.IsForever() then
		return false
	end
	lastInviteAt = GK.API.GetTime() or 0
	GK.API.GuildInvite(target)

	-- Whether the server accepted it is NOT knowable here: the call returns
	-- nothing and a refusal arrives later, as a red error message. G-7 asks how
	-- many consecutive invites land before they stop, and 804 of them could not
	-- answer it, because every outcome the ledger records requires the
	-- recipient to act (§1at). What the server says is the only evidence about
	-- the server. Tracking/Observer.lua listens for it.
	return true
end

Actions.Whisper = Whisper
Actions.Invite = Invite

--- Invites one player by name, because the player typed the name.
---
--- THE DELIBERATE PATH, and the counterweight to the reply rule in
--- Tracking/Observer.lua. Once an ambiguous reply stopped arming the button,
--- there had to be a way to invite the person who wrote "sure, what times do
--- you raid?" -- otherwise the fix would have removed the only route to the
--- one outcome the whole pipeline exists to reach.
---
--- It answers to the RANK alone, not to `inviteEnabled`. That setting governs
--- whether the addon may invite people IT chose; this is the player choosing,
--- by hand, one name at a time, and `Pipeline/Permissions.lua` already carries
--- the argument for why the two are not the same act.
---
--- MUST be called from a hardware event, like every other invite.
---
--- @return boolean ok, string|nil message
function Actions.InviteNamed(input)
	-- where the client offers no guild invites (GK.InvitesOffered), nothing is sent
	if not GK.InvitesOffered() then return false, nil end
	if type(input) ~= "string" then return false, L["INVITE_USAGE"] end

	local raw = input:gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " ")

	-- A hyphenated "Name-Realm" cannot have spaces in its realm; a bare name
	-- may be one word or a Forever two-part "FirstName Surname"
	-- (Guides/AddonDevelopment.md §1).
	if not GK.IsValidCharacterName(raw) then return false, L["INVITE_USAGE"] end

	local name, realm = GK.SplitFullName(raw)
	if not name or name == "" then return false, L["INVITE_USAGE"] end
	name = GK.FormatCharacterName(name) or name

	local key = GK.Ledger.ResolveKey(nil, name, realm)
	if not key then return false, L["INVITE_USAGE"] end

	if not GK.Permissions.CanRespond() then
		return false, GK.Permissions.Explain() or L["STATE_NO_INVITE_PERMISSION"]
	end

	local entry = GK.Ledger.Get(key)
	local member = GK.Observer.IsGuildMember and GK.Observer.IsGuildMember(key)
	if GK.Ledger.InGuild(entry) or member then
		return false, format(L["INVITE_ALREADY"], name)
	end

	-- Removed from the guild (2026-12-04): typing the name is not enough; clearing it is the way back.
	-- (called on its own line: "X and f()" keeps only f's first value, and the record is the second)
	local why, rec
	if GK.Departures then why, rec = GK.Departures.Blocks(name, nil, nil, "invite") end
	if why == "kicked" and rec then
		return false, format(L["DEPART_REFUSED"], rec.name, rec.at and date("%Y-%m-%d", rec.at) or "?", rec.name)
	end

	local fullName = GK.TargetName(name, realm)
	if GK.IsForever and GK.IsForever() then
		Actions.NoteInviteAttempt()
		GK.Queue.Interrupt({
			key = key,
			name = name,
			realm = realm,
			fullName = fullName,
			source = "manual",
			inbound = true,
			forceInvite = true,
		})
		GK.Controller.Notify()
		if GK.QueueFrame and GK.QueueFrame.PromptInvite then
			GK.QueueFrame.PromptInvite(key)
		end
		local copyKey, pasteKey = GK.CopyPasteKeys()
		return true, format(L["INVITE_COPY_READY"], name, copyKey, pasteKey)
	end

	local candidate = {
		name = name,
		realm = realm,
		fullName = fullName,
	}
	if not Invite(candidate) then
		return false, format(L["INVITE_FAILED"], name)
	end

	-- Out of the queue whether or not they were in it. Leaving them there would
	-- put the same person back under the next press, and the press would spend a
	-- second invite learning what the first one already asked.
	GK.Queue.Remove(key)
	GK.Ledger.RecordOutcome(key, "invited")
	GK.Controller.Notify()

	return true, format(L["INVITE_SENT"], name)
end

-- ---------------------------------------------------------------------------
-- The guild description (Info)
-- ---------------------------------------------------------------------------

--- The Info message as the whispers it goes to `candidate` as, in order,
--- tokens resolved: one whisper to a line since 2.5.9, a blank line skipped.
---
--- A line that comes out over one whisper all the same -- written into the
--- saved file by hand, or a token longer than Templates.WORST_BYTES allows --
--- is split at sentences as 2.5.8 split the whole text, rather than handed to
--- a server that would cut it off.
function Actions.InfoParts(candidate)
	local parts = {}
	local lines = GK.Templates.Lines(GK.Config.Get("pipeline.infoMessage"))
	for i = 1, #lines do
		local resolved = GK.Templates.Resolve(lines[i], candidate or {})
		if #resolved > GK.CHAT_LIMIT then
			local pieces = GK.SplitChat(resolved, GK.CHAT_LIMIT)
			for j = 1, #pieces do parts[#parts + 1] = pieces[j] end
		elseif resolved ~= "" then
			parts[#parts + 1] = resolved
		end
	end
	return parts
end

--- The Info message as it would go to `candidate`, as one line of text.
function Actions.InfoText(candidate)
	return table.concat(Actions.InfoParts(candidate), " ")
end

-- Multi-part sends in flight (`inFlight`, declared with the gate above), by
-- lower-cased target. One per person: a second Info to someone still
-- receiving the first would interleave the two. A flight with `held` set is
-- waiting its turn behind the whisper gate and has sent nothing yet.

--- Pacing between parts. At least INFO_GAP seconds after the previous part,
--- and after the client has echoed it back (CHAT_MSG_WHISPER_INFORM) -- or,
--- if no echo comes, INFO_ECHO_WAIT seconds after it was sent.
---
--- WHY NOT ALL AT ONCE. The player pasted this text into a whisper on
--- 2026-11-14; the client split it in two, sent both in the same second, and
--- WIM showed the SECOND part above the FIRST (Guides/AddonDevelopment.md §1l).
--- Two whispers sent together are not delivered in order, so each part waits
--- for the one before it to be confirmed sent.
Actions.INFO_GAP = 1.0
Actions.INFO_ECHO_WAIT = 3.0

--- The one guild-chat flight. A name cannot contain "#", so this can never
--- collide with a whisper target's key.
local GUILD_KEY = "#guild"

local function FlightKey(target)
	return type(target) == "string" and target:lower() or nil
end

--- True while a multi-part Info is still going out to `target`.
function Actions.InfoInFlight(target)
	local key = FlightKey(target)
	return key ~= nil and inFlight[key] ~= nil
end

--- The address an Info to `candidate` goes to, or nil.
function Actions.InfoTarget(candidate)
	if type(candidate) ~= "table" then return nil end
	local target = GK.TargetName(candidate.name, candidate.realm)
		or candidate.fullName or candidate.name
	if type(target) ~= "string" or target == "" or target == "?" then return nil end
	return target
end

--- Sends part `index` of `flight` and arms the wait for the next one. Each
--- part is sent once: a late timer or a second echo finds `flight.index`
--- already past it and does nothing.
SendPart = function(flight, index)
	if inFlight[flight.key] ~= flight or flight.index >= index then return end
	flight.index = index
	flight.echoed, flight.gapDone = false, false
	-- A raise drops the flight before it propagates: the rest must not go out
	-- after a part the client refused (a welcome's follow-up never without the
	-- welcome), and a flight left in the table would block that person for
	-- the session. Callers that care about a refusal (Pipeline/Welcome.lua)
	-- pcall the send, exactly as they did before it was sequenced.
	local ok, err
	if flight.channel == "WHISPER" then
		ok, err = pcall(SendWhisper, flight.parts[index], flight.target)
	else
		ok, err = pcall(GK.API.SendChatMessage, flight.parts[index], flight.channel,
			nil, flight.target)
	end
	if not ok then
		inFlight[flight.key] = nil
		if index == 1 then error(err, 0) end
		-- A later part goes out on a timer or an echo, where nobody catches it: the rest is dropped, and the whispers
		-- waiting behind this one still go (they were left waiting for ever, with every whisper button off).
		GK.Debug("part %d of a message was refused: %s", index, tostring(err))
		StartNextHeld()
		GK.Controller.Notify()
		return
	end

	if index >= #flight.parts then
		inFlight[flight.key] = nil
		-- The last part is out. With the gate on, the next whisper in line
		-- waits for this part's confirmation (SendWhisper shut the gate);
		-- with it off, nothing should still be waiting, and nothing is left.
		StartNextHeld()
		GK.Controller.Notify()
		return
	end

	GK.After(Actions.INFO_GAP, function()
		if flight.index ~= index then return end
		flight.gapDone = true
		if flight.echoed then
			SendPart(flight, index + 1)
		else
			-- No echo yet: wait a little longer, then go anyway. A whisper the
			-- server refused (player offline) never echoes, and the rest must
			-- not hang on it.
			GK.After(Actions.INFO_ECHO_WAIT - Actions.INFO_GAP, function()
				SendPart(flight, index + 1)
			end)
		end
	end)
end

--- The client's echo of a message we sent: CHAT_MSG_WHISPER_INFORM for a
--- whisper, CHAT_MSG_GUILD (our own line coming back) for guild chat. Matched
--- on the TEXT, because the target comes back as "Name-Realm" or bare
--- depending on the client, while the text is ours byte for byte.
---
--- A whisper's echo also opens the gate when it is the whisper the gate is
--- waiting on. The flights are served first, and the gate is judged against
--- the whisper it was waiting on BEFORE them: a flight that sends its next
--- part here shuts the gate again on that part, and that part's echo has not
--- come yet.
local hiddenEchoes = 0

--- How many of our own lines came back hidden by the game (Patch 12.0 secret values) and were let go.
function Actions.HiddenEchoes()
	return hiddenEchoes
end

local function OnEcho(channel, text)
	-- A secret text (Patch 12.0) is dropped before it is compared: == on one raises. Its part then goes on after
	-- INFO_ECHO_WAIT, as one the server never echoed does.
	if GK.API.IsSecret(text) then
		hiddenEchoes = hiddenEchoes + 1
		return
	end
	if type(text) ~= "string" then return end
	local waiting = channel == "WHISPER" and gate or nil
	for _, flight in pairs(inFlight) do
		if flight.channel == channel and not flight.held
			and flight.parts[flight.index] == text and not flight.echoed then
			flight.echoed = true
			if flight.gapDone then SendPart(flight, flight.index + 1) end
			break
		end
	end
	if waiting and gate == waiting and waiting.text == text then OpenGate("echo") end
end

function Actions:OnEnable()
	gate, held = nil, {}
	notFoundPattern = GK.GlobalStringPattern("ERR_CHAT_PLAYER_NOT_FOUND_S")
	if not notFoundPattern then
		-- Named, not silent: without it a whisper to someone offline holds
		-- the buttons for the whole wait instead of opening at once.
		GK.Debug("ERR_CHAT_PLAYER_NOT_FOUND_S unavailable; the whisper gate waits out offline players")
	end
	GK.On("CHAT_MSG_WHISPER_INFORM", function(text) OnEcho("WHISPER", text) end)
	GK.On("CHAT_MSG_GUILD", function(text) OnEcho("GUILD", text) end)
	GK.On("CHAT_MSG_SYSTEM", OnSystem)
end

--- Sends `parts` on one channel, one after another, each waiting for the one
--- before it as the Info message's parts do (INFO_GAP above). The first goes
--- now, unless something is already going out on that same channel to that
--- same person (or to guild chat): then they queue BEHIND it, so nothing
--- overtakes a message already under way.
---
--- Raises when the client refuses the first part, like SendChatMessage itself.
---
--- @param channel "WHISPER"|"GUILD"
--- @param target string|nil the whisper's recipient; ignored for GUILD
--- @param parts string[]
--- @return boolean sent the first part went, or is queued behind the last send
function Actions.SendInOrder(channel, target, parts)
	if type(parts) ~= "table" or #parts == 0 then return false end
	local key
	if channel == "GUILD" then
		key, target = GUILD_KEY, nil
	else
		channel = "WHISPER"
		if type(target) ~= "string" or target == "" then return false end
		key = target:lower()   -- FlightKey's rule, on a target already known to be a string
	end

	local flight = inFlight[key]
	if flight then
		for i = 1, #parts do flight.parts[#flight.parts + 1] = parts[i] end
		return true
	end

	local copy = {}
	for i = 1, #parts do copy[i] = parts[i] end
	flight = { key = key, channel = channel, target = target, parts = copy, index = 0 }

	-- The whisper gate (top of this file): a whisper that would start while
	-- another is still unconfirmed waits its turn, and goes when the gate
	-- opens. Its first part's refusal can then no longer reach the caller;
	-- StartNextHeld logs it and drops that flight alone. Asked BEFORE this
	-- flight is entered, or it would find itself going out and wait on itself.
	local wait = channel == "WHISPER" and Actions.WhisperBusy()
	inFlight[key] = flight
	if wait then
		flight.held = true
		held[#held + 1] = flight
		return true
	end

	SendPart(flight, 1)
	return true
end

--- Whispers the guild description to one player, one whisper for each of its
--- lines (Actions.InfoParts, 2.5.9; until then one text split into as many
--- whispers of at most 255 bytes as it needed). The first goes now; each
--- one after waits for the one before it (INFO_GAP above), so they arrive in
--- order. A timer is fine here: a whisper needs no hardware event
--- (Guides/AddonDevelopment.md §1am), unlike the invite this file's header is
--- about.
---
--- ANSWERING, NOT OUTREACH. Someone who asked "what's the guild like?" is
--- getting an answer, the same act as the Reply box, so this deliberately
--- records no ledger contact, no template send and no `sent` in the stats,
--- and leaves the queue alone: counting it would inflate the send count with a
--- message that pitched nobody, and removing the row would take away the
--- Invite the answer is usually followed by.
---
--- @return boolean ok
--- @return string[]|string partsOrReason -- every part (the first sent, the rest scheduled), or why not
function Actions.SendInfo(candidate)
	if type(candidate) ~= "table" then return false, L["QUEUE_EMPTY"] end
	local target = Actions.InfoTarget(candidate)
	if not target then return false, L["INFO_NO_NAME"] end
	if Actions.InfoInFlight(target) then return false, L["INFO_IN_FLIGHT"] end

	local parts = Actions.InfoParts(candidate)
	if #parts == 0 then return false, L["INFO_EMPTY"] end
	-- A press, so refused rather than put in line: the button was greyed.
	if Actions.WhisperBusy() then return false, L["WHISPER_GATE_WAIT"] end

	Actions.SendInOrder("WHISPER", target, parts)
	return true, parts
end

--- `/gkeeper info <name>`: the Info message to one player by name.
---
--- Same name parsing as InviteNamed -- one word, a Forever two-part
--- "FirstName Surname", or "Name-Realm" (Guides/AddonDevelopment.md §2). A
--- player in the queue goes through the queue's own Info path, so a waiting
--- [QUESTION] is marked answered exactly as the button would mark it; anyone
--- else is simply whispered.
---
--- @return boolean ok, string message
function Actions.InfoNamed(input)
	if type(input) ~= "string" then return false, L["INFO_USAGE"] end
	local raw = input:gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " ")
	if raw == "" or not GK.IsValidCharacterName(raw) then return false, L["INFO_USAGE"] end

	local name, realm = GK.SplitFullName(raw)
	if not name or name == "" then return false, L["INFO_USAGE"] end
	name = GK.FormatCharacterName(name) or name

	if GK.QueueFrame and GK.QueueFrame.SendInfo then
		-- Typed on purpose, so it goes even to someone Info already went to (3.1.0: the button is greyed then).
		local ok, result, found = GK.QueueFrame.SendInfo(nil, name, realm, true)
		if found then
			if not ok then return false, result end
			return true, format(L["INFO_SENT"], name, result)
		end
	end

	local ok, parts = Actions.SendInfo({ name = name, realm = realm })
	if not ok or type(parts) ~= "table" then return false, tostring(parts) end
	-- Remembered (3.1.0), so if they whisper back the queue's Info is greyed for them.
	GK.Ledger.NoteInfoSent({ name = name, realm = realm }, "info")
	GK.Controller.NoteActivity()
	return true, format(L["INFO_SENT"], name, #parts)
end

-- ---------------------------------------------------------------------------
-- The welcome's follow-up
-- ---------------------------------------------------------------------------

--- The second welcome message as it would go with a greeting about `subject`,
--- tokens resolved exactly as the greeting's own are. "" when it is off.
function Actions.FollowupText(subject)
	return GK.Templates.Resolve(GK.Config.Get("pipeline.welcomeFollowup"), subject or {})
end

--- Everything one channel's greeting sends, in order: the welcome line, then,
--- ON THE WHISPER ONLY, the follow-up (split by GK.SplitChat if it is longer
--- than one line). No welcome line, no follow-up: an empty list.
---
--- WHISPER ONLY, because the follow-up is for the new member. The guild lead,
--- 2026-11-16: "i asked you to include rules and discord info in a second
--- whisper to people that gets sent after the existing initial welcome
--- whisper. but it got put in the guild welcome message". 2.4.13 sent it on
--- every welcome channel, so with both on, guild chat got the rules too. Guild
--- chat now carries the welcome line alone, and with whispers off there is no
--- follow-up at all.
--- @param channel string "WHISPER" | "GUILD"
--- @return string[]
function Actions.WelcomeParts(line, subject, channel)
	if type(line) ~= "string" or line == "" then return {} end
	local parts = { line }
	if channel ~= "WHISPER" then return parts end
	for _, part in ipairs(GK.SplitChat(Actions.FollowupText(subject), GK.CHAT_LIMIT)) do
		parts[#parts + 1] = part
	end
	return parts
end

-- ---------------------------------------------------------------------------
-- The composite
-- ---------------------------------------------------------------------------

--- Greets someone who has just joined.
---
--- Separate from Process because it is a different act: no invite, no ledger
--- contact, no template statistics. Counting a greeting as outreach would
--- inflate every conversion rate with messages sent to people who had already
--- converted.
--- Greets a new member on every configured channel.
---
--- Both channels from ONE press. The hardware-event gate is per event rather
--- than per call (Guides/AddonDevelopment.md §1b), which is the same property
--- that lets a single press whisper and invite -- so "both" costs the player
--- nothing extra.
---
--- Each channel draws from its own pool, because the two messages address
--- different people: a whisper talks to the new member, a guild line talks to
--- everyone else about them.
---
--- THEN THE FOLLOW-UP, after the whisper only (`pipeline.welcomeFollowup`, the
--- guild's rules and Discord by default; never in guild chat, see
--- WelcomeParts). The guild lead, 2026-11-15: "when i tell people welcome for
--- joining, making it 2 messages. the first is the random thing, and the
--- second are the guild rules and the discord link".
--- Paced like the Info message's parts, because two lines sent in the same
--- frame have arrived in the wrong order before
--- (Forever/Guides/AddonDevelopment.md §1l).
---
--- @return boolean sent
--- @return string? shown
local function Welcome(candidate)
	local sent, shown = false, nil

	for _, channel in ipairs(GK.Templates.WelcomeChannels()) do
		-- Guild chat takes the same wait as an automatic welcome (2.5.2): a
		-- short line, 5 to 20 seconds on, skipped if a guildmate greets first
		-- (Pipeline/Welcome.lua). The press only puts them in it.
		if channel == "GUILD" then
			if GK.Welcome.QueueGuild(candidate) then sent = true end
		else
			local text = GK.Templates.ChooseWelcome(channel)
			local resolved = text and GK.Templates.Resolve(text, candidate) or ""

			if resolved ~= "" and Actions.SendInOrder(channel,
				candidate.fullName or candidate.name,
				Actions.WelcomeParts(resolved, candidate, channel)) then
				sent = true
				-- The whisper is what gets reported back, since it is the
				-- message addressed to the person the button named.
				shown = resolved
			end
		end
	end

	return sent, shown
end

Actions.Welcome = Welcome

--- Processes one candidate completely: whisper, then invite, per the
--- configured pipeline and the player's actual permissions.
---
--- MUST be called from a hardware event.
---
--- Returns a result table rather than throwing or printing. §7.3 requires the
--- click loop to absorb failures and keep its rhythm, and it can only do that
--- if a failure is a value it can fold into a counter rather than an event it
--- has to handle.
---
--- @return table result -- { whispered, invited, template, text, skipped, reason }
function Actions.Process(candidate)
	local result = { whispered = false, invited = false }

	-- The watch list (2.5.19): never whispered, welcomed or invited by
	-- GuildKeeper, even if they were queued before they were listed.
	if candidate and GK.WatchList
		and GK.WatchList.Listed(candidate.name, candidate.realm, candidate.guid) then
		GK.WatchList.Notice("queue", candidate.name, candidate.realm, candidate.guid)
		result.skipped = true
		result.reason = "watch-listed"
		return result
	end

	-- A queued welcome is handled entirely here and goes no further: it must
	-- not be whispered a recruitment pitch, invited to a guild it just joined,
	-- or recorded as a fresh contact.
	if candidate and candidate.source == "welcome" then
		-- Greeting is GuildKeeper_Welcomer's (2026-11-30): with it off nothing is greeted, a press included.
		if not GK.IsActive("welcoming") then
			result.skipped = true
			result.reason = "welcome-off"
			return result
		end
		local sent, text = Welcome(candidate)
		result.welcomed = sent
		result.text = text
		if not sent then result.reason = "welcome-failed" end
		return result
	end

	if not candidate then
		result.skipped = true
		result.reason = "no-candidate"
		return result
	end

	local guildKey = GK.Ledger.GuildKey()
	if not guildKey then
		result.skipped = true
		result.reason = "no-guild"
		return result
	end

	-- Someone who replied has already had the pitch — that is why they
	-- replied. Sending it again is not outreach, it is repeating yourself at a
	-- person who answered you, and it was reaching real players: the live
	-- ledger showed sends exceeding contacts by exactly the number of
	-- repliers.
	--
	-- A reply earns an INVITE, not a second pitch. If the player wants a
	-- conversation they can type one; the addon should not talk over them.
	local plan = Actions.Plan(candidate)
	local isReply = plan.isReply

	if plan.skip then
		result.skipped = true
		result.reason = plan.reason
		return result
	end

	-- Never act on a lead whose level still has to be checked. Controller.Act
	-- runs the lookup first; this is the guard for any other caller.
	if plan.lookup then
		result.needsLevel = true
		return result
	end

	local wantsWhisper, wantsInvite = plan.whisper, plan.invite

	-- Asked before the claim: a press with nothing to say told every other recruiter they had been contacted.
	if wantsWhisper and not GK.Templates.Choose(guildKey, false) then
		result.skipped = true
		result.reason = "no-template"
		return result
	end

	-- Claimed the moment before it leaves (2026-12-06, Pipeline/Claims.lua): every other recruiter's copy marks them
	-- contacted. A reply is already ours; an invite the player typed is said but never refused.
	if not isReply and (wantsWhisper or wantsInvite) and GK.Claims then
		local ok, why, by = GK.Claims.Contact(candidate, candidate.forceInvite)
		if not ok then
			result.skipped = true
			result.reason = "claimed"
			result.claimedBy = by
			result.claimedHow = why
			return result
		end
	end

	local template

	if wantsWhisper then
		template = GK.Templates.Choose(guildKey, true)
		local sent, text = Whisper(candidate, template)
		result.whispered = sent
		result.template = template
		result.text = text
		if not sent then
			result.reason = "whisper-failed"
		end
	end

	-- Deliberately NOT conditional on the whisper succeeding. If the whisper
	-- was refused, the invite is the more valuable of the two actions and the
	-- press should still buy it.
	if wantsInvite then
		if GK.IsForever and GK.IsForever() then
			result.pendingInvite = true
			Actions.NoteInviteAttempt()
		else
			result.invited = Invite(candidate)
			if not result.invited and not result.reason then
				result.reason = "invite-failed"
			end
		end
	end

	-- One ledger write covering both actions. Recording the whisper and the
	-- invite separately would double-count the contact and corrupt every
	-- conversion rate downstream.
	local key = GK.Ledger.ResolveKey(candidate.guid, candidate.name, candidate.realm)

	-- Acting on a reply is not outreach. They were already contacted, already
	-- counted, and already attributed to a template -- so recording it again
	-- would inflate the send count with a message that pitched nobody and
	-- dilute every conversion rate the stats view exists to report.
	if isReply or (candidate.forceInvite and key and GK.Ledger.Get(key) ~= nil) then
		if key and result.invited then
			GK.Ledger.RecordOutcome(key, "invited")
		end
		return result
	end

	if result.whispered or result.invited then
		local entry = GK.Ledger.RecordContact(
			candidate, template and template.id or nil)

		if entry and key and result.invited then
			GK.Ledger.RecordOutcome(key, "invited")
		end

		if candidate.group then
			local weekday, hour = GK.RealmTimeBucket()
			GK.Learning.RecordContact(candidate.group, weekday, hour)
		end

		-- One "sent" per press, attributed to the template and the source that
		-- produced the candidate. Counted here rather than inside Whisper so
		-- that a press which only invited still registers as outreach.
		GK.Stats.RecordSent(template and template.id or nil, candidate.source)
	end

	return result
end

--- What the next press would do, without doing it.
---
--- Required by §7.2: the button announces its action before it is pressed,
--- which matters most here because whisper and invite fire together and
--- cannot be undone.
--- What a press on this candidate would do. THE decision, not a description
--- of one.
---
--- Preview and Process both call this, and that is the point rather than
--- tidiness. They used to decide independently: the reply rule was added to
--- Process and not to Preview, so the button read "Whisper + invite" while the
--- press only invited. The label promised a message that was never sent, and
--- nothing could catch it because the two agreed everywhere except the case
--- that had just changed.
---
--- @return table { whisper, invite, skip, reason }
function Actions.Plan(candidate)
	if not candidate then return { skip = true, reason = "no-candidate" } end

	-- Someone who replied has already had the pitch -- that is why they
	-- replied. Sending it again is not outreach, it is repeating yourself at a
	-- person who answered you.
	local isReply = (candidate.source == "reply")

	-- ...and someone who replied to say no has answered the question the
	-- pitch asked. Inviting them anyway is the addon ignoring the only clear
	-- signal it will ever get.
	--
	-- Read from the LEDGER, not from a field on the candidate. The first
	-- version tested `candidate.refused`, which nothing in the running addon
	-- ever set -- so the guard passed its test, by virtue of the test setting
	-- the flag itself, and did nothing in production. The ledger is where the
	-- refusal is actually recorded and it survives a relog.
	local key = candidate.key
		or GK.Ledger.ResolveKey(candidate.guid, candidate.name, candidate.realm)
	local nameKey = GK.Ledger.PlayerKey(nil, candidate.name, candidate.realm)
	local entry = key and GK.Ledger.Get(key)
	if (entry and entry.refused) or candidate.refused then
		return { skip = true, reason = "refused" }
	end

	-- Nobody already in the guild, from any source.
	--
	-- `Ledger.IsEligible` has said "joined" all along, but only the queue asks
	-- it, and inbound leads are admitted past it on purpose -- eligibility
	-- governs who to approach, not who to answer. That exemption was right and
	-- was also the hole: a member who whispered came in as a lead, and nothing
	-- between the queue and the invite asked again.
	--
	-- So it is asked HERE, where every source meets, rather than by narrowing
	-- the exemption. Membership is not an eligibility rule that inbound gets to
	-- skip; it is a fact about whether the action makes any sense.
	local member = GK.Observer and GK.Observer.IsGuildMember
		and (GK.Observer.IsGuildMember(key)
			or (nameKey and nameKey ~= key and GK.Observer.IsGuildMember(nameKey)))
	if GK.Ledger.InGuild(entry) or member then
		return { skip = true, reason = "already-in-guild" }
	end

	-- Removed from the guild (2026-12-04, Data/Departures.lua): no whisper and no invite, from any source,
	-- a forced invite included -- the way back is clearing them (/gkeeper kicked clear <name>), which is the
	-- officer's explicit say-so. Quiet: the row says [KICKED], nothing is printed. Someone who LEFT is
	-- governed by eligibility below: not approached cold, still answered and invited when they ask. A
	-- welcome is not recruiting (they are in the guild again; Process greets them before any plan).
	if candidate.source ~= "welcome" and GK.Departures and GK.Departures.Blocks(candidate.name) == "kicked" then
		return { skip = true, reason = "kicked" }
	end

	-- Held to the level bands (chat and Guild Finder only). Checked here as
	-- well as on arrival, because the bands can change while a lead waits.
	-- A level nobody knows yet is looked up by name before anything is sent;
	-- see Controller.Act.
	if GK.Groups.BANDED_SOURCES[candidate.source] then
		local level = candidate.level or (entry and entry.level)
		local allowed = GK.Groups.LevelAllowed(level)
		if allowed == false then
			return { skip = true, reason = "outside-bands" }
		elseif allowed == nil and GK.Groups.RestrictsLevels() then
			return { lookup = true }
		end
	end

	-- Forever offers no invite (2.5.11), so a forced invite there means nothing.
	if candidate.forceInvite and GK.InvitesOffered() then
		if not GK.Permissions.CanRespond() then
			return { skip = true, reason = "nothing-enabled" }
		end
		return { whisper = false, invite = true, isReply = isReply }
	end

	local eligible, eligReason = true, nil
	if key then
		eligible, eligReason = GK.Ledger.IsEligible(key)
	end

	local whisper = GK.Permissions.CanWhisper() and not isReply
	local invite = GK.Permissions.CanInvite(candidate)

	if not isReply and not eligible then
		if eligReason == "declined" or eligReason == "guilded" then
			return { skip = true, reason = eligReason }
		end
		if candidate.source == "guildfinder" and invite then
			return { whisper = false, invite = true, isReply = false }
		end
		return { skip = true, reason = eligReason or "already-contacted" }
	end

	if isReply and not invite then
		-- Nothing useful to do without invite rights: whispering again is the
		-- one thing that must not happen, so say so rather than doing it.
		return { skip = true, reason = "reply-needs-invite" }
	end

	if not whisper and not invite then
		return { skip = true, reason = "nothing-enabled" }
	end

	return { whisper = whisper, invite = invite, isReply = isReply }
end

--- Sends a line someone typed as whispers that each fit. The boxes count letters and the client counts bytes,
--- so 255 accented or Cyrillic letters are two whispers and not one cut short (2026-12-22). Not behind the gate:
--- a person typing never comes near the server's limit. MUST be called from a hardware event.
--- @return number  how many whispers went out
function Actions.WhisperTyped(text, target)
	local parts = GK.SplitChat(text, GK.CHAT_LIMIT)
	for i = 1, #parts do GK.API.SendChatMessage(parts[i], "WHISPER", nil, target) end
	return #parts
end

--- True when a press on `candidate` would whisper someone: a welcome with
--- the whisper channel on, or a candidate the plan whispers. What the whisper
--- gate holds back; an invite-only press is never held.
--- @param preview table|nil Actions.Preview(candidate), when already made
function Actions.WouldWhisper(candidate, preview)
	if type(candidate) ~= "table" then return false end
	if candidate.source == "welcome" then
		for _, channel in ipairs(GK.Templates.WelcomeChannels()) do
			if channel == "WHISPER" then return true end
		end
		return false
	end
	preview = preview or Actions.Preview(candidate)
	return (preview and preview.willWhisper) and true or false
end

function Actions.Preview(candidate)
	if not candidate then return nil end

	local plan = Actions.Plan(candidate)
	local guildKey = GK.Ledger.GuildKey()
	local template = plan.whisper and GK.Templates.Choose(guildKey, false) or nil

	return {
		candidate = candidate,
		plan = plan,
		willWhisper = plan.whisper and template ~= nil or false,
		willInvite = plan.invite or false,
		willSkip = plan.skip or false,
		willLookup = plan.lookup or false,
		skipReason = plan.reason,
		template = template,
		text = template and GK.Templates.Resolve(template.text, candidate) or nil,
	}
end
