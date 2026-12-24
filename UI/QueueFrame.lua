select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/QueueFrame.lua" -- stamp
-- QueueFrame.lua
-- Layer: UI. Compact Candidate Queue & Reply Drawer ("Precise Path").
--
-- REQUIREMENTS §7.1 and §12.3: three paths over one queue -- Fast (one
-- button), Controlled (Scan / Act), and Precise (per-row actions in the
-- list, plus reading what an inbound candidate wrote and replying in context).
--
-- Built on Blizzard's native BasicFrameTemplateWithInset (gold/metal window
-- border, header bar, corner CloseButton, recessed Inset list well, and
-- UIPanelScrollBarTemplate when >8 candidates are waiting).
--
-- Every per-row action (Whisper, Invite, Reply, Skip) runs directly from its
-- button's hardware event. Inbound whisper questions (which Observer keeps off
-- the one-button Fast-Path queue so a blind press cannot invite someone who
-- only asked a question) surface here too so the officer can read and answer
-- them in context.

local _, GK = ...
local L = GK.L

local QueueFrame = GK.NewModule("QueueFrame", "recruiting")

local DEFAULT_WIDTH, MIN_WIDTH, MAX_WIDTH = 560, 460, 1100
local ROW_HEIGHT, DEFAULT_ROWS, MIN_ROWS, MAX_ROWS = 24, 8, 3, 24
-- 80 since 2.5.10: the switch strip (two switches and "Invite yeses") sits
-- under the tabs, 24 pixels, and the list starts below it. 104 since 3.1.0:
-- the strip is two lines of 24, the pace of whispering and inviting on the
-- first, what a click does (Msg, Watch, Info+Skip) on the second; one line
-- had no room left for the third tick at 460 pixels in German and Russian.
local STRIP_LINE = 24
local CHROME_TOP, CHROME_BOTTOM, BAR_HEIGHT = 80 + STRIP_LINE, 16, 46
local BODY_TOP = -76 - STRIP_LINE
local MIN_HEIGHT = CHROME_TOP + MIN_ROWS * ROW_HEIGHT + 10 + CHROME_BOTTOM
local MAX_HEIGHT = CHROME_TOP + MAX_ROWS * ROW_HEIGHT + 10 + CHROME_BOTTOM + BAR_HEIGHT

local TAB_ALL, TAB_ACCEPTED, TAB_QUESTIONS, TAB_OUTREACH =
	"all", "accepted", "questions", "outreach"
local TABS = {
	{ key = TAB_ALL,       label = "QUEUE_TAB_ALL" },
	{ key = TAB_ACCEPTED,  label = "QUEUE_TAB_ACCEPTED" },
	{ key = TAB_QUESTIONS, label = "QUEUE_TAB_QUESTIONS" },
	{ key = TAB_OUTREACH,  label = "QUEUE_TAB_OUTREACH" },
}
local VALID_TABS = {
	[TAB_ALL]       = true,
	[TAB_ACCEPTED]  = true,
	[TAB_QUESTIONS] = true,
	[TAB_OUTREACH]  = true,
}

local listView              -- the rows: GK.ListView (2.8.4)
local listShown = {}        -- what the list was last handed, so it gets data only on a change
local frame, tabBar, body, titleText, emptyText, slider, replyBar, inviteHint, replyWell, replyBox, replySend, replyInfo, replyCancel, resizeGrip
local tabButtons = {}
local tabActiveBars = {}
local dismissButton
local strip, gateCheck, yesCheck, yesButton   -- the switch strip (2.5.10)
local msgCheck                                -- Msg, as a tick (2.8.1)
local infoSkipCheck                           -- "Skip after Info" (3.1.0)

-- What /gk diag counts for the queue (3.1.0, diagnostics by default): Info written to the ledger, Info presses
-- refused because it had gone already, Info + Skip uses, Flyers written, and the slowest row model and refresh (ms).
local diag = { infoRecorded = 0, infoRefused = 0, infoSkips = 0, flyerRecorded = 0, infoUndelivered = 0,
	slowestModelMs = 0, slowestRefreshMs = 0 }

--- Milliseconds on the client's profiling clock, or nil outside the client.
local function ProfileNow()
	local clock = rawget(_G, "debugprofilestop")
	return type(clock) == "function" and clock() or nil
end
local rows = {}
local activeTab = TAB_ALL
local scrollTop = false      -- back to the top at the next draw (a tab change, 2.8.4)
local scrollToKey = nil      -- a row to bring into view at the next draw (2.8.4)
local replyTargetKey = nil
local barMode = nil
local inviteCommandValue = nil
local promptSeq = 0
local sizing = false
local rowLabelChromeX = 190
local questions = {}        -- array of inbound non-acceptance whisper entries
local questionByKey = {}    -- key -> question candidate
local CloseReplyBar, OpenReplyBar, AdvanceOrCloseReplyBar
local RefreshStrip
local CachedModel
local waitCheck             -- "Wait for the join" on the invite bar (2.7.0)
local nextInviteKey = nil   -- the row the next /ginvite is for (2.7.0)
local inviteBarClosed = false   -- closed by hand: an answer does not open it again
local waitTickSeq = 0
local OpenWaitingBar, AdvanceInvite
local sortState = { key = nil, desc = false, ageSeq = 0, ageTicking = false }

local VALID_SORTS = { status = true, age = true, name = true }

local function HeaderHeight()
	return (listView and listView.headerH) or 0
end

--- 75 -> "1:15".
local function Clock(seconds)
	seconds = math.max(0, math.floor(tonumber(seconds) or 0))
	return format("%d:%02d", math.floor(seconds / 60), seconds % 60)
end

-- The row marks of an invite and its answer (2.7.0, Pipeline/InviteFlow.lua).
local MARK_BADGE = {
	waiting  = "QUEUE_MARK_WAITING",
	declined = "QUEUE_MARK_DECLINED",
	guilded  = "QUEUE_MARK_GUILDED",
	offline  = "QUEUE_MARK_OFFLINE",
	refusing = "QUEUE_MARK_REFUSING",
	noanswer = "QUEUE_MARK_NOANSWER",
}

--- True while the saved replies are being put back after a reload.
local function Observer_restoring()
	return GK.Observer and GK.Observer.restoring == true
end

local function ClampInt(v, lo, hi, fallback)
	local n = tonumber(v)
	if not n then return fallback end
	n = math.floor(n + 0.5)
	if n < lo then return lo end
	if n > hi then return hi end
	return n
end

local function SavedWidth()
	return ClampInt(GK.Config.Get("ui.queueWidth"), MIN_WIDTH, MAX_WIDTH, DEFAULT_WIDTH)
end

local function SavedRows()
	return ClampInt(GK.Config.Get("ui.queueRows"), MIN_ROWS, MAX_ROWS, DEFAULT_ROWS)
end

-- ---------------------------------------------------------------------------
-- Pure projection
-- ---------------------------------------------------------------------------

local SOURCE_BADGE = {
	welcome     = "[WELCOME]",
	reply       = "[ACCEPTED]",
	chat        = "[CHAT]",
	guildfinder = "[APPLIED]",
	manual      = "[MANUAL]",
	who         = "[WHO]",
}

--- What the candidate wrote, when the source carries a message.
local function NoteFor(candidate)
	if not candidate then return nil end
	return candidate.reply or candidate.heardSaying or candidate.message
end

local function TabForCandidate(c)
	if not c then return TAB_OUTREACH end
	-- A no is no question and no lead (2.8.2): listed under All only.
	if c.saidNo then return "no" end
	if c.isQuestion then return TAB_QUESTIONS end
	if c.source == "reply" or c.source == "guildfinder" then
		return TAB_ACCEPTED
	end
	return TAB_OUTREACH
end

local function CandidateMatchesTab(c, tabKey)
	if not tabKey or tabKey == TAB_ALL then return true end
	return TabForCandidate(c) == tabKey
end

local function BuildCombinedList()
	local combined = {}
	local seen = {}
	for i = 1, #questions do
		local q = questions[i]
		if q.key and not seen[q.key] then
			combined[#combined + 1] = q
			seen[q.key] = true
		end
	end
	-- Everyone who answered first, then the rest, each in the queue's order
	-- (2.7.1). The guild lead, 2026-11-21: "their msg isnt back in the queue.
	-- it used to work that way." Since 2.5.15 a yes held for later ("On yes:
	-- invite next" off) sorts behind the whole queue, which is right for the
	-- big button and wrong for this list: Kalodyn's "alright, send me an
	-- invite" was row 23 of 23, under 22 /who rows. The hold still decides
	-- what the button presses (Pipeline/Queue.lua), not what he sees first.
	local queueItems = GK.Queue.All()
	for pass = 1, 2 do
		for i = 1, #queueItems do
			local c = queueItems[i]
			local answered = c.source == "reply"
			if (pass == 1) == answered and not (c.key and seen[c.key]) then
				combined[#combined + 1] = c
				if c.key then seen[c.key] = true end
			end
		end
	end
	return combined
end

local function LastMessageAt(c)
	if not c then return nil end
	local best = GK.WhisperWindow and GK.WhisperWindow.LastInboundAt and GK.WhisperWindow.LastInboundAt(c) or nil
	local function take(v)
		local t = tonumber(v)
		if t and (not best or t > best) then best = t end
	end
	take(c.replyAt)
	local entry = c.key and GK.Ledger and GK.Ledger.Get and GK.Ledger.Get(c.key) or nil
	if entry then
		take(entry.lastReplyAt)
		if c.source == "reply" or c.isQuestion or c.reply ~= nil or c.saidNo then
			take(entry.repliedAt)
		end
	end
	return best
end

-- reach-audit: queried by unit tests.
--- Formats elapsed seconds since a player's last message as two digits and a unit: 01s..59s, 01m..59m, 01h..23h, 01d+.
function QueueFrame.FormatAge(seconds)
	if seconds == nil then return "" end
	local s = math.max(0, math.floor(tonumber(seconds) or 0))
	if s < 60 then return format("%02ds", math.max(1, s)) end
	if s < 3600 then return format("%02dm", math.floor(s / 60)) end
	if s < 86400 then return format("%02dh", math.floor(s / 3600)) end
	return format("%02dd", math.floor(s / 86400))
end

local function CandidateBadge(c)
	local mark = c.invite
	local inviteState = mark and mark.state or nil
	local saidNo = c.saidNo == true
	local badge = (inviteState and MARK_BADGE[inviteState] and L[MARK_BADGE[inviteState]])
		or (saidNo and L["QUEUE_MARK_NO"])
		or (c.isQuestion and "[QUESTION]" or (SOURCE_BADGE[c.source] or "[WHO]"))
	local state = GK.QueueStates.Classify({
		watchMark = GK.WatchList and GK.WatchList.Mark(c.name, c.realm, c.guid) or "",
		inviteState = inviteState,
		saidNo = saidNo or nil,
		source = c.source or "who",
		forceInvite = c.forceInvite or nil,
		hasFollowUp = c.hasFollowUp or nil,
		isQuestion = c.isQuestion or nil,
		answered = c.answered or nil,
		infoSentAt = GK.Ledger.InfoSentAt(c),
		inbound = (c.inbound or c.source == "reply" or c.isQuestion == true) and true or false,
	})
	if state == "infoSent" then badge = L["QUEUE_MARK_INFO"] end
	return badge
end

local function SortFilteredList(list)
	local key, desc = sortState.key, sortState.desc
	if not key or #list <= 1 then return list end
	local copy, idx, val = {}, {}, {}
	local now = time()
	for i = 1, #list do
		local c = list[i]
		copy[i], idx[c] = c, i
		if key == "age" then
			local at = LastMessageAt(c)
			val[c] = at and math.max(0, now - at) or nil
		elseif key == "status" then
			val[c] = (CandidateBadge(c) or ""):lower()
		else
			val[c] = (c.name or ""):lower()
		end
	end
	table.sort(copy, function(a, b)
		local av, bv = val[a], val[b]
		if key == "age" then
			if av == nil and bv == nil then return idx[a] < idx[b] end
			if av == nil then return false end
			if bv == nil then return true end
		end
		if av ~= bv then
			if desc then return av > bv end
			return av < bv
		end
		return idx[a] < idx[b]
	end)
	return copy
end

-- reach-audit: queried by unit tests.
function QueueFrame.GetSort()
	return sortState.key, sortState.desc
end

-- reach-audit: queried by unit tests.
function QueueFrame.SetSort(key, desc)
	if key ~= nil and not VALID_SORTS[key] then return false end
	sortState.key = key
	sortState.desc = (key ~= nil and desc) and true or false
	if listView then listView:SetSort(sortState.key, sortState.desc) end
	scrollTop = true
	QueueFrame.Refresh()
	return true
end

local function BuildFilteredList(tabKey)
	local chosen = VALID_TABS[tabKey] and tabKey or activeTab
	local all = BuildCombinedList()
	if chosen == TAB_ALL then return SortFilteredList(all) end
	local out = {}
	for i = 1, #all do
		if CandidateMatchesTab(all[i], chosen) then
			out[#out + 1] = all[i]
		end
	end
	return SortFilteredList(out)
end

local function IsPendingReplyCandidate(c)
	if not c then return false end
	if c.saidNo then return false end   -- a no is not waiting for an answer (2.8.2)
	if c.isQuestion then return not c.answered end
	return c.hasFollowUp == true
end

local function PendingReplyList()
	local pending = {}
	local items = BuildCombinedList()
	for i = 1, #items do
		if IsPendingReplyCandidate(items[i]) then
			pending[#pending + 1] = items[i]
		end
	end
	return pending
end

--- Drops a [QUESTION] row.
---
--- `keepOpen` is for the one caller that is not resolving anything: a question
--- turning into an [ACCEPTED] row (Controller's onReply), where the lead moves
--- to the queue and stays open. Every other removal is the player dealing with
--- them, so the lead saved on the ledger closes and its words go (2.4.12).
local function RemoveQuestion(key, keepOpen)
	if not key or not questionByKey[key] then return false end
	questionByKey[key] = nil
	for i = #questions, 1, -1 do
		if questions[i].key == key then
			table.remove(questions, i)
		end
	end
	if not keepOpen then GK.Ledger.CloseReply(key) end
	return true
end

function QueueFrame.ClearQuestion(key)
	return RemoveQuestion(key, true)
end

--- The restored rows whose words were never saved -- the one-time backfill of
--- replies lost before 2.4.12. Counted rather than stored, so it is always
--- the current number.
local function UnsavedQuestionKeys()
	local keys, marker = {}, L["REPLY_TEXT_NOT_SAVED"]
	for i = 1, #questions do
		if questions[i].reply == marker then keys[#keys + 1] = questions[i].key end
	end
	return keys
end

function QueueFrame.UnsavedCount()
	return #UnsavedQuestionKeys()
end

--- Dismisses every restored row with no saved text, in one click. The first
--- 2.4.12 login restored 235 of them (the player, 2026-11-14: "something
--- messed up"), most already answered by hand in WIM; skipping them one at a
--- time is not a reasonable ask. Rows with a real reply are left alone.
function QueueFrame.DismissUnsaved()
	local keys = UnsavedQuestionKeys()
	for i = 1, #keys do
		if replyTargetKey == keys[i] then CloseReplyBar() end
		RemoveQuestion(keys[i])
	end
	if #keys > 0 then
		GK.Print(L["QUEUE_DISMISSED_RESTORED"], #keys)
		GK.Controller.Notify()
	end
	return #keys
end

function QueueFrame.PendingReplyCount()
	return #PendingReplyList()
end

function QueueFrame.TabCounts()
	local counts = { all = 0, accepted = 0, questions = 0, outreach = 0 }
	local items = BuildCombinedList()
	counts.all = #items
	for i = 1, #items do
		local bucket = TabForCandidate(items[i])
		counts[bucket] = (counts[bucket] or 0) + 1
	end
	return counts
end

function QueueFrame.GetTab()
	return activeTab
end

function QueueFrame.SetTab(tabKey)
	if type(tabKey) ~= "string" then return false end
	local norm = tabKey:lower()
	if not VALID_TABS[norm] then return false end
	if activeTab ~= norm then
		activeTab = norm
		scrollTop = true
	end
	QueueFrame.Refresh()
	return true
end

--- "14 min", "2 h 5 min", "40 s": how long ago, for a tooltip.
local function Ago(seconds)
	seconds = math.max(0, math.floor(tonumber(seconds) or 0))
	if seconds < 60 then return format(L["QUEUE_AGO_SECONDS"], seconds) end
	if seconds < 3600 then return format(L["QUEUE_AGO_MINUTES"], math.floor(seconds / 60)) end
	return format(L["QUEUE_AGO_HOURS"], math.floor(seconds / 3600), math.floor(seconds % 3600 / 60))
end

--- "Info already sent 14 min ago" (under a day) or "Info already sent on 2026-11-30" (3.1.0). `kind` "flyer" for
--- the Flyer.
local function InfoSentText(at, kind)
	local ago = time() - (tonumber(at) or time())
	local flyer = kind == "flyer"
	if ago < 86400 then
		return format(L[flyer and "QUEUE_FLYER_SENT_AGO" or "QUEUE_INFO_SENT_AGO"], Ago(ago))
	end
	return format(L[flyer and "QUEUE_FLYER_SENT_ON" or "QUEUE_INFO_SENT_ON"], date("%Y-%m-%d", at))
end

--- Whether Info (or, on a row marked No, the Flyer) may be pressed for `c` (3.1.0): not a welcome, the whisper
--- gate open, nothing still going out to them, and not sent to them before, in this guild, ever (the ledger
--- remembers it across a skip, a new whisper and a reload). The row and the Reply Bar both ask this.
--- @return boolean ok
--- @return number|nil sentAt -- when the one it would send went, if that is why not
local function InfoState(c)
	if not c or c.source == "welcome" then return false, nil end
	if GK.Actions.WhisperBusy() or GK.Actions.InfoInFlight(GK.Actions.InfoTarget(c)) then return false, nil end
	if c.saidNo then
		local at = GK.Ledger.InfoSentAt(c, "flyer")
		if at or c.flyerSent then return false, at end
		return true, nil
	end
	local at = GK.Ledger.InfoSentAt(c)
	if at then return false, at end
	return true, nil
end

local function RefreshModelClock(model, c)
	local lastMsgAt = LastMessageAt(c)
	local ageSeconds = lastMsgAt and math.max(0, time() - lastMsgAt) or nil
	model.lastMsgAt = lastMsgAt
	model.ageSeconds = ageSeconds
	model.age = QueueFrame.FormatAge(ageSeconds)
	if model.inviteState == "waiting" and c.invite then
		model.status = format(L["QUEUE_STATUS_WAITING"], Clock(time() - (c.invite.at or time())))
	end
	return model
end

--- The fields the row's state is read from, and the state (3.1.0, UI/QueueStates.lua): its tint and, for Info
--- sent, its badge. Apart from RowModel, which holds what the row's buttons may do.
local function StateFields(model, c, mark)
	model.inviteAt = mark and mark.at or nil
	model.inviteAttempts = mark and mark.attempts or nil
	model.infoSentAt = GK.Ledger.InfoSentAt(c)
	model.answered = c.answered or nil
	model.hasFollowUp = c.hasFollowUp or nil
	model.forceInvite = c.forceInvite or nil
	model.state = GK.QueueStates.Classify(model)
	if model.state == "infoSent" then model.badge = L["QUEUE_MARK_INFO"] end
	return RefreshModelClock(model, c)
end

--- The badge in front of a row: the invite's state, then No, then where the person came from.
local function Badge(c, inviteState)
	if inviteState and MARK_BADGE[inviteState] then return L[MARK_BADGE[inviteState]] end
	-- No (2.8.2): he marked them, or their reply was a no; Info is the flyer.
	if c.saidNo == true then return L["QUEUE_MARK_NO"] end
	if c.isQuestion then return "[QUESTION]" end
	return SOURCE_BADGE[c.source] or "[WHO]"
end

--- Whether the row may be whispered. Never a second cold recruitment template to someone who already whispered back;
--- the inline Reply box is for custom conversation. The whisper gate (2.5.7): Msg and Info grey out until the last
--- whisper is confirmed sent, and come back with the gate's notify.
local function MayWhisper(c, isInboundReply)
	if GK.Actions.WhisperBusy() or isInboundReply or (c.invite and c.invite.state) or c.saidNo == true then return false end
	if c.source == "welcome" then return true end
	local preview = GK.Actions.Preview(c)
	return (preview and preview.willWhisper) and true or false
end

--- One display row for one candidate.
local function RowModel(c)
	local note = NoteFor(c)
	-- An invite out, or its answer (2.7.0): the badge says which, a waiting
	-- row counts its time, and the row the next /ginvite is for is marked.
	local mark = c.invite
	local inviteState = mark and mark.state or nil
	local isInboundReply = (c.source == "reply" or c.isQuestion == true)
	local infoOk, infoBlockedAt = InfoState(c)
	-- Removed from, or lately left, the guild (2026-12-04, Data/Departures.lua). A welcome is someone in
	-- the guild again, so only marked, never held back.
	local departMark = GK.Departures and GK.Departures.Mark(c.name) or ""
	if departMark == L["DEPART_MARK_KICKED"] and c.source ~= "welcome" then infoOk = false end
	local model = {
		key        = c.key,
		name       = c.name or "?",
		fullName   = GK.TargetName(c.name, c.realm) or c.fullName or c.name or "?",
		level      = c.level,
		className  = c.className or c.classToken,
		source     = c.source or "who",
		isQuestion = c.isQuestion or nil,
		badge      = Badge(c, inviteState),
		saidNo     = c.saidNo == true or nil,
		inviteState = inviteState,
		isNext     = (nextInviteKey ~= nil and c.key == nextInviteKey and not inviteState) or nil,
		inbound    = (c.inbound or isInboundReply) and true or false,
		note       = note,
		canWhisper = MayWhisper(c, isInboundReply),
		-- Inv on every row but a welcome, whose person is already in the guild
		-- (2.5.17). The guild lead, 2026-11-20: "i still want my inv button
		-- back". Inv puts /ginvite in the copy bar on Forever, so it is his
		-- press in Blizzard's chat box whoever the row is; elsewhere, an invite
		-- through the game's own function, as before.
		-- And while the invite is out too (3.1.0; 2.7.0 took it away then): the guild lead, 2026-11-30, "i want
		-- the invite button to stay available in case i need to invite them again for whatever reason like it
		-- didn't go through". A press on an invited row re-arms the wait (Pipeline/InviteFlow.lua Rearm).
		-- And not for someone removed from the guild (2026-12-04, Data/Departures.lua): the row stays,
		-- marked [KICKED], with nothing to press that would ask them back.
		canInvite  = GK.InvitesOffered() and c.source ~= "welcome" and departMark ~= L["DEPART_MARK_KICKED"] or false,
		-- The guild description, for anyone who might ask what the guild is
		-- like. Not to a new member being welcomed: they already know. Not
		-- again while the parts of the last one are still going out to them,
		-- and (3.1.0) never twice: InfoState above. With No on it is the
		-- Flyer, sent once (2.8.2), remembered the same way.
		canInfo    = infoOk,
		infoBlockedAt = infoBlockedAt,
		-- The watch list (2.5.19): "[WATCH?]" on a near match (a listed
		-- surname, or one letter off a listed name). An exact match never gets
		-- this far. Watch adds the row's person to the list.
		watchMark  = GK.WatchList and GK.WatchList.Mark(c.name, c.realm, c.guid) or "",
		canWatch   = GK.WatchList ~= nil and c.source ~= "welcome",
		-- "[KICKED]" or "[LEFT]" (2026-12-04): quietly, on the row only.
		departMark = departMark,
		candidate  = c,
	}
	return StateFields(model, c, mark)
end

--- Snapshot of the queue (plus any pending inbound questions) as display rows
--- for `tabKey` (or the currently active tab when omitted).
--- Pure so the test suite can inspect the exact row models without driving
--- widget geometry.
function QueueFrame.Rows(tabKey)
	local items = BuildFilteredList(tabKey)
	local out = {}
	for i = 1, #items do
		out[#out + 1] = RowModel(items[i])
	end
	return out
end


-- ---------------------------------------------------------------------------
-- Per-row hardware-event actions
-- ---------------------------------------------------------------------------

local function FindCandidate(key, name, realm)
	if key and questionByKey[key] then return questionByKey[key] end
	local items = GK.Queue.All()
	if key then
		for i = 1, #items do
			if items[i].key == key then return items[i] end
		end
	end
	if name and name ~= "" then
		local targetNameKey = GK.Ledger.PlayerKey(nil, name, realm)
		local bareKey = (GK.IsForever and GK.IsForever()) and GK.Ledger.PlayerKey(nil, name, nil) or nil
		for i = 1, #questions do
			local q = questions[i]
			if (targetNameKey and GK.Ledger.PlayerKey(nil, q.name, q.realm) == targetNameKey)
				or (bareKey and GK.Ledger.PlayerKey(nil, q.name, nil) == bareKey) then
				return q
			end
		end
		for i = 1, #items do
			local c = items[i]
			if (targetNameKey and GK.Ledger.PlayerKey(nil, c.name, c.realm) == targetNameKey)
				or (bareKey and GK.Ledger.PlayerKey(nil, c.name, nil) == bareKey) then
				return c
			end
		end
	end
	return nil
end

--- Takes a row that is finished with off the queue and the questions, closes the Reply Bar if it was theirs, and
--- redraws.
local function RowDone(candidate)
	GK.Queue.Remove(candidate.key)
	RemoveQuestion(candidate.key)
	if replyTargetKey == candidate.key then CloseReplyBar() end
	GK.Controller.Notify()
end

--- Records a first contact made from a row: the contact history, the counts and what the search learns from.
local function RecordFirstContact(candidate, templateId)
	GK.Ledger.RecordContact(candidate, templateId)
	GK.Stats.RecordSent(templateId, candidate.source)
	if candidate.group then
		local weekday, hour = GK.RealmTimeBucket()
		GK.Learning.RecordContact(candidate.group, weekday, hour)
	end
end

--- Adds `n` (1 when not given) to one of the session's totals.
local function CountTotal(name, n)
	local totals = GK.Controller.Totals()
	totals[name] = (totals[name] or 0) + (n or 1)
end

--- Whether the row's person is in the guild already, by their contact record or the roster.
local function AlreadyMember(candidate, keyId, entry)
	if GK.Ledger.InGuild(entry) then return true end
	if not GK.Observer.IsGuildMember then return false end
	if GK.Observer.IsGuildMember(keyId) then return true end
	local nameKey = GK.Ledger.PlayerKey(nil, candidate.name, candidate.realm)
	return (nameKey and nameKey ~= keyId and GK.Observer.IsGuildMember(nameKey)) and true or false
end

--- On Forever the invite is the player's own /ginvite: puts it in the copy bar and says how to paste it.
local function InviteByCopy(candidate, key, fullName)
	local named = type(fullName) == "string" and fullName ~= "" and fullName ~= "?"
	if named then GK.Actions.NoteInviteAttempt() end
	if not named or not QueueFrame.PromptInvite(candidate.key or key) then
		return false, format(L["INVITE_FAILED"], candidate.name or "?")
	end
	local copyKey, pasteKey = GK.CopyPasteKeys()
	return true, format(L["INVITE_COPY_READY"], candidate.name or "?", copyKey, pasteKey)
end

--- Sends the recruiting whisper (or welcome) to a specific queued row.
--- MUST be called from a hardware event.
--- reach-audit: the row's Msg button is gone (2.8.1); kept for the tests of
--- the per-row send, which a click on the row then the big button now does.
function QueueFrame.WhisperRow(key)
	local candidate = FindCandidate(key)
	if not candidate then return false, L["QUEUE_EMPTY"] end
	if candidate.source == "reply" or candidate.isQuestion then
		return false, "already-replied"
	end
	GK.Controller.NoteActivity()

	if candidate.source == "welcome" then
		return GK.Controller.Act(candidate)
	end

	local guildKey = GK.Ledger.GuildKey()
	if not guildKey or not GK.Permissions.CanWhisper() then
		return false, GK.Permissions.Explain() or L["BTN_BLOCKED"]
	end

	local plan = GK.Actions.Plan(candidate)
	if plan.skip or not plan.whisper then
		if plan.skip then
			GK.Queue.Remove(candidate.key)
			RemoveQuestion(candidate.key)
			GK.Controller.Notify()
		end
		return false, plan.reason or "not-eligible"
	end

	-- The whisper gate: refused, never deferred (Pipeline/Actions.lua). After
	-- the plan, so someone who should not be whispered at all is still
	-- cleared from the queue while a whisper is out.
	if GK.Actions.WhisperBusy() then return false, L["WHISPER_GATE_WAIT"] end

	local template = GK.Templates.Choose(guildKey, true)
	if not template then return false, L["TPL_EMPTY"] end

	-- claimed the moment before it leaves, as a press is (Pipeline/Claims.lua)
	if GK.Claims and not GK.Claims.Contact(candidate) then
		GK.Queue.Remove(candidate.key)
		RemoveQuestion(candidate.key)
		GK.Controller.Notify()
		return false, "claimed"
	end

	local sent = GK.Actions.Whisper(candidate, template)
	if not sent then return false, "whisper-failed" end

	RecordFirstContact(candidate, template.id)
	CountTotal("whispers")
	RowDone(candidate)
	return true
end

--- Sends a guild invite to a specific queued row (or accepts a Guild Finder
--- applicant). MUST be called from a hardware event.
function QueueFrame.InviteRow(key)
	-- No row has an invite button on Forever (2.5.11); refused if called.
	if not GK.InvitesOffered() then return false end
	local candidate = FindCandidate(key)
	if not candidate then return false, L["QUEUE_EMPTY"] end
	GK.Controller.NoteActivity()

	-- Removed from the guild (2026-12-04, Data/Departures.lua): refused in words, the way back named.
	-- (called on its own line: "X and f()" keeps only f's first value, and the record is the second)
	local why, rec
	if GK.Departures then why, rec = GK.Departures.Blocks(candidate.name, nil, nil, "invite") end
	if why == "kicked" and rec then
		return false, format(L["DEPART_REFUSED"], rec.name, rec.at and date("%Y-%m-%d", rec.at) or "?", rec.name)
	end

	if candidate.source == "guildfinder" and candidate.clubFinderGUID and candidate.playerGUID then
		local ok, reason = GK.GuildFinder.Accept(candidate)
		if ok then CountTotal("invites") end
		return ok, reason
	end

	if not GK.Permissions.CanRespond() then
		return false, GK.Permissions.Explain() or L["STATE_NO_INVITE_PERMISSION"]
	end

	local keyId = candidate.key
		or GK.Ledger.ResolveKey(candidate.guid, candidate.name, candidate.realm)
	local entry = keyId and GK.Ledger.Get(keyId)
	if AlreadyMember(candidate, keyId, entry) then
		RowDone(candidate)
		return false, format(L["INVITE_ALREADY"], candidate.name or "?")
	end

	-- Inv again on a row already invited (3.1.0): the next invite seen for them is a new one.
	if candidate.invite then GK.InviteFlow.Rearm(candidate) end

	local fullName = GK.TargetName(candidate.name, candidate.realm) or candidate.fullName or candidate.name
	if GK.IsForever and GK.IsForever() then return InviteByCopy(candidate, key, fullName) end

	local invited = GK.Actions.Invite({
		name = candidate.name,
		realm = candidate.realm,
		fullName = fullName,
	})
	if not invited then
		return false, format(L["INVITE_FAILED"], candidate.name or "?")
	end

	if candidate.source ~= "reply" and not candidate.isQuestion and not entry then
		RecordFirstContact(candidate, nil)
	end

	if keyId then
		GK.Ledger.RecordOutcome(keyId, "invited")
	end
	CountTotal("invites")
	RowDone(candidate)
	return true
end

--- Sends a custom whisper reply to a queued candidate without consuming cold
--- leads from the queue; clears a pending inbound question once answered.
--- MUST be called from a hardware event.
function QueueFrame.ReplyTo(key, text)
	local candidate = FindCandidate(key)
	if not candidate then return false, L["QUEUE_EMPTY"] end
	if type(text) ~= "string" then return false, L["TPL_EMPTY"] end
	text = text:gsub("^%s+", ""):gsub("%s+$", "")
	if text == "" then return false, L["TPL_EMPTY"] end

	local target = GK.TargetName(candidate.name, candidate.realm) or candidate.fullName or candidate.name
	if not target then return false, L["INVITE_NO_NAME"] end

	-- NOT behind the whisper gate (2.5.7). A typed reply is a person typing,
	-- at a person's pace, which never comes near the server's limit; the gate
	-- is for presses that can come faster than the server confirms.
	GK.Controller.NoteActivity()
	local sent = GK.Actions.WhisperTyped(text, target)
	CountTotal("whispers", sent)
	local resolvedKey = candidate.key or key
	-- The row stays, whatever he sends (2.7.1): the guild lead, 2026-11-21,
	-- "i dont want the row to dissapear when i msg them with reply or in the
	-- window. it should persist until i hit skip or until the join." A
	-- [QUESTION] is marked answered (no longer waiting for him), as an
	-- [ACCEPTED] row's follow-up is; a new whisper from them opens it again.
	if candidate.isQuestion then
		candidate.answered = true
		GK.Ledger.NoteReplyAnswered(resolvedKey)
	else
		candidate.hasFollowUp = nil
	end
	GK.Ledger.NoteReplyFollowUp(resolvedKey, false)
	GK.Controller.Notify()
	return true
end

local function IndexInList(list, key)
	if not key then return 0 end
	for i = 1, #list do
		if list[i].key == key then return i end
	end
	return 0
end

--- Whispers the guild description (the Info message) to a queued candidate.
---
--- The Reply path's bookkeeping, not the Msg path's: a session whisper in the
--- totals as ReplyTo counts one, a waiting [QUESTION] marked answered and a
--- follow-up cleared -- and NO ledger contact, NO `sent`, and the candidate
--- stays in the queue (Actions.SendInfo says why).
---
--- Looked up by key, or by name and realm for `/gkeeper info <name>`.
--- MUST be called from a hardware event, like every per-row action.
---
--- @return boolean ok
--- @return number|string countOrReason -- whispers sent, or why not
--- @return boolean found -- false when nobody in the queue matched
function QueueFrame.SendInfo(key, name, realm, force)
	local candidate = FindCandidate(key, name, realm)
	if not candidate then return false, L["QUEUE_EMPTY"], false end
	-- Removed from the guild (2026-12-04, Data/Departures.lua): the guild's information is a recruiting whisper, so
	-- it is refused for them however it is asked for (the row's Info is greyed; /gkeeper info typed too).
	if candidate.source ~= "welcome" and GK.Departures then
		local why, rec = GK.Departures.Blocks(candidate.name, nil, nil, "info")
		if why == "kicked" and rec then
			return false, format(L["DEPART_REFUSED"], rec.name, rec.at and date("%Y-%m-%d", rec.at) or "?", rec.name), true
		end
	end
	-- Never twice (3.1.0): the button is greyed, and a press that gets here anyway is refused with when it went.
	-- `force` is `/gkeeper info <name>`, typed on purpose, which sends it again.
	-- Still going out is said as itself first (Actions.SendInfo), so it is checked there, before this.
	local inFlight = GK.Actions.InfoInFlight(GK.Actions.InfoTarget(candidate))
	local sentAt = not force and not inFlight and GK.Ledger.InfoSentAt(candidate) or nil
	if sentAt then
		diag.infoRefused = diag.infoRefused + 1
		return false, InfoSentText(sentAt), true
	end

	-- Sent from the open Reply Bar's own target: move on as Send does, since
	-- that row may be about to disappear.
	local resolvedKey = candidate.key or key
	local wasActiveReply = (barMode == "reply") and resolvedKey ~= nil
		and replyTargetKey == resolvedKey
	local beforeList = wasActiveReply and BuildCombinedList() or nil
	local beforePos = beforeList and IndexInList(beforeList, resolvedKey) or 0

	GK.Controller.NoteActivity()
	local ok, parts = GK.Actions.SendInfo(candidate)
	if not ok then return false, parts, true end
	if GK.Ledger.NoteInfoSent(candidate, "info") then diag.infoRecorded = diag.infoRecorded + 1 end

	local totals = GK.Controller.Totals()
	totals.whispers = (totals.whispers or 0) + 1
	-- The row stays, whatever he sends (2.7.1): the guild lead, 2026-11-21,
	-- "i dont want the row to dissapear when i msg them with reply or in the
	-- window. it should persist until i hit skip or until the join." A
	-- [QUESTION] is marked answered (no longer waiting for him), as an
	-- [ACCEPTED] row's follow-up is; a new whisper from them opens it again.
	if candidate.isQuestion then
		candidate.answered = true
		GK.Ledger.NoteReplyAnswered(resolvedKey)
	else
		candidate.hasFollowUp = nil
	end
	GK.Ledger.NoteReplyFollowUp(resolvedKey, false)
	GK.Controller.Notify()
	if wasActiveReply then
		AdvanceOrCloseReplyBar(beforeList, beforePos, resolvedKey)
	end
	return true, #parts, true
end

--- No, on or off (2.8.2). The guild lead, 2026-11-21: "there should be a no
--- button, and when clicked it toggles "on" indicating i've toggled the row to
--- no, and then the info changes to a ... flyer". The row stays (until Skip or
--- the join), reads [NO], the big button never pitches or invites it, and its
--- Info button sends the flyer instead.
function QueueFrame.SetNo(key, on)
	local c = FindCandidate(key)
	if not c then return false end
	c.saidNo = on and true or nil
	GK.Controller.Notify()
	return true
end

function QueueFrame.ToggleNo(key)
	local c = FindCandidate(key)
	if not c then return false end
	return QueueFrame.SetNo(key, not c.saidNo)
end

--- The flyer (2.8.2): `pipeline.flyerMessage`, {name} filled in, one whisper,
--- once, by his press. Sent as the Reply path sends (a person's pace, not the
--- whisper gate): the row stays, marked answered.
function QueueFrame.SendFlyer(key)
	local c = FindCandidate(key)
	if not c then return false, L["QUEUE_EMPTY"] end
	if c.flyerSent or GK.Ledger.InfoSentAt(c, "flyer") then return false, L["FLYER_ALREADY"] end
	local text = GK.Templates.Resolve(GK.Config.Get("pipeline.flyerMessage") or "", c)
	if type(text) ~= "string" or text:match("^%s*$") then return false, L["FLYER_EMPTY"] end
	local ok, reason = QueueFrame.ReplyTo(c.key or key, text)
	if not ok then return false, reason end
	c.flyerSent = true
	if GK.Ledger.NoteInfoSent(c, "flyer") then diag.flyerRecorded = diag.flyerRecorded + 1 end
	GK.Controller.Notify()
	return true
end

--- Adds a person to the watch list, and takes their row away when they have one (2.5.19). The reason is filled in
--- on the Watch list page.
function QueueFrame.WatchPerson(candidate)
	if not candidate or not GK.WatchList then return false end
	local entry, why = GK.WatchList.Add({
		names = { candidate.name },
		guid = candidate.guid or candidate.playerGUID,
		where = "game",
		reason = "",
	})
	if not entry then
		if why then GK.Warn(why) end
		return false
	end
	if candidate.key then
		if replyTargetKey == candidate.key then CloseReplyBar() end
		-- WatchList.Add has already taken them out of the queue; a question row is separate.
		RemoveQuestion(candidate.key)
	end
	GK.Print(format(L["WATCH_ADDED"], candidate.name or "?"))
	GK.Controller.Notify()
	if GK.WhisperWindow then GK.WhisperWindow.Refresh() end -- their Watch button, when it is open on them
	return true
end

--- The same for a row, by its key.
function QueueFrame.WatchRow(key)
	return QueueFrame.WatchPerson(FindCandidate(key))
end

--- Skips a specific queued candidate by key.
function QueueFrame.SkipRow(key)
	local candidate = FindCandidate(key)
	if not candidate then return false end
	local resolvedKey = candidate.key or key
	local wasActiveReply = (barMode == "reply") and (replyTargetKey == key or replyTargetKey == resolvedKey)
	local beforeList = wasActiveReply and BuildCombinedList() or nil
	local beforePos = beforeList and IndexInList(beforeList, resolvedKey) or 0
	if not wasActiveReply and (replyTargetKey == key or replyTargetKey == resolvedKey) then
		CloseReplyBar()
	end
	-- Skipping the row an invite is out for (2.7.0) moves on to the next.
	local droppedInvite = GK.InviteFlow.Drop(resolvedKey)
	local skipped
	if RemoveQuestion(resolvedKey) and not GK.Queue.Remove(resolvedKey) then
		GK.Controller.Notify()
		skipped = true
	else
		RemoveQuestion(resolvedKey)
		skipped = GK.Controller.Skip(candidate)
	end
	if wasActiveReply then
		AdvanceOrCloseReplyBar(beforeList, beforePos, resolvedKey)
	elseif droppedInvite then
		AdvanceInvite(resolvedKey)
	end
	return skipped
end

-- ---------------------------------------------------------------------------
-- Reply & Invite Copy bar & rendering
-- ---------------------------------------------------------------------------

local function BarExtraHeight()
	if not (replyBar and replyBar:IsShown()) then return 0 end
	return BAR_HEIGHT
end

local function FitButtonWidth(button, minWidth, pad)
	return GK.Widgets.FitButton(button, minWidth, pad or 12)
end

local MeasureFontString = GK.Widgets.TextWidth

local function CurrentFrameWidth()
	if sizing and frame and frame.GetWidth then
		local w = frame:GetWidth()
		if w and w > 0 then return w end
	end
	return SavedWidth()
end

local function SetFittedHint(fullText, hasQuote)
	if not inviteHint then return end
	local hintW = math.max(100, CurrentFrameWidth() - 34)
	if inviteHint.SetWidth then inviteHint:SetWidth(0) end
	inviteHint:SetText(fullText)
	local maxW = math.max(80, hintW - 4)
	local suffix = hasQuote and "...\"" or "..."
	local bodyText = hasQuote and fullText:sub(1, -2) or fullText
	while MeasureFontString(inviteHint) > maxW and #bodyText > 10 do
		bodyText = GK.Text.Cut(bodyText, #bodyText - 1)   -- one letter less
		inviteHint:SetText(bodyText .. suffix)
	end
	if inviteHint.SetWidth then inviteHint:SetWidth(hintW) end
end

local function SetReplyTargetHint()
	if not inviteHint or not replyTargetKey then return end
	local candidate = FindCandidate(replyTargetKey)
	local who = (candidate and candidate.name and candidate.name ~= "") and candidate.name or "?"
	local pending = PendingReplyList()
	local stepIdx = IndexInList(pending, replyTargetKey)
	local prefix
	if stepIdx > 0 then
		prefix = format(L["QUEUE_REPLY_STEP"], stepIdx, #pending, who)
	else
		prefix = format(L["QUEUE_REPLY_TO"], who)
	end
	local note = NoteFor(candidate)
	if note and note ~= "" then
		local cleanNote = note:gsub("[\r\n]+", " ")
		SetFittedHint(prefix .. ": \"" .. cleanNote .. "\"", true)
	else
		SetFittedHint(prefix, false)
	end
end

local function EnsureCandidateTabVisible(candidate)
	if not candidate then return end
	if not CandidateMatchesTab(candidate, activeTab) then
		activeTab = TabForCandidate(candidate)
		scrollTop = true
	end
end

--- Brings `key`'s row into view at the next draw, when it is not already.
local function ScrollKeyIntoView(key)
	scrollToKey = key
end

local function SetInviteReadyHint()
	if not inviteHint then return end
	local copyKey, pasteKey = GK.CopyPasteKeys()
	SetFittedHint(format(L["INVITE_COPY_HINT"], copyKey, pasteKey), false)
end

local function SetInviteCopiedHint()
	if not inviteHint then return end
	local _, pasteKey = GK.CopyPasteKeys()
	SetFittedHint(format(L["INVITE_COPIED_HINT"], pasteKey), false)
end

local function InviteBoxOnTextChanged(self, userInput)
	if barMode == "invite" and userInput and inviteCommandValue then
		self:SetText(inviteCommandValue)
		if self.HighlightText then self:HighlightText() end
	end
end

-- macOS AppKit suppresses NSEventTypeKeyUp while Command (⌘) is held down, so
-- an OnKeyUp handler never fires on Cmd+C (Guides/AddonDevelopment.md §1i).
-- Handling OnKeyDown and deferring ClearFocus() by 50ms lets CSimpleEditBox
-- copy the highlighted /ginvite command to NSPasteboard first, then releases
-- focus so the officer's very next Enter opens Blizzard's untainted chat box.
local function InviteBoxOnKeyDown(_, key)
	if barMode == "invite"
		and (key == "C" or key == "c")
		and (GK.API.IsMetaKeyDown() or GK.API.IsControlKeyDown()) then
		local seq = promptSeq
		GK.After(0.05, function()
			if barMode == "invite" and promptSeq == seq and replyBox then
				promptSeq = promptSeq + 1
				if replyBox.ClearFocus then replyBox:ClearFocus() end
				SetInviteCopiedHint()
			end
		end)
	end
end

local function ReplyBoxOnTabPressed()
	if barMode == "reply" then
		QueueFrame.StepReply(GK.API.IsShiftKeyDown() and -1 or 1)
	end
end

--- The wait switch on the invite bar (2.7.0), left of `anchor`.
local function PlaceWaitCheck(anchor)
	if not waitCheck then return end
	waitCheck:SetChecked(GK.InviteFlow.WaitsForJoin())
	local labelW = waitCheck.label and MeasureFontString(waitCheck.label) or 0
	waitCheck:ClearAllPoints()
	waitCheck:SetPoint("RIGHT", anchor, "LEFT", -(labelW + 8), 0)
	waitCheck:Show()
end

--- The hint while an invite is out (2.7.0): whom, how long, who is next.
local function SetWaitingHint()
	if not inviteHint then return end
	local waiting = FindCandidate(GK.InviteFlow.WaitingKey() or replyTargetKey)
	local nextC = nextInviteKey and FindCandidate(nextInviteKey) or nil
	local who = waiting and waiting.name or "?"
	local nextName = nextC and nextC.name or L["INVITE_NEXT_NONE"]
	local waited = Clock(GK.InviteFlow.WaitingFor() or 0)
	SetFittedHint(format(L["INVITE_WAITING_HINT"], who, waited,
		Clock(GK.InviteFlow.WaitSeconds()), nextName), false)
end

local function ConfigureBarWidgets(mode)
	if not replyBar then return end
	replyBar:SetHeight(BAR_HEIGHT - 4)
	inviteHint:Show()
	if mode == "waiting" then
		-- An invite is out (2.7.0). Nothing to copy: the box is empty and put
		-- away, so a stray paste cannot invite anyone twice. "Next now" brings
		-- the next /ginvite up without waiting.
		SetWaitingHint()
		replyInfo:Hide()
		replyWell:Hide()
		if replyBox then
			replyBox:SetScript("OnTextChanged", nil)
			replyBox:SetScript("OnKeyDown", nil)
			replyBox:SetScript("OnTabPressed", nil)
		end
		replySend:SetText(L["QUEUE_BTN_NEXT_NOW"])
		FitButtonWidth(replySend, 52, 14)
		replySend:SetEnabled(nextInviteKey ~= nil and FindCandidate(nextInviteKey) ~= nil)
		replySend:Show()
		replyCancel:ClearAllPoints()
		replyCancel:SetPoint("BOTTOMRIGHT", replyBar, "BOTTOMRIGHT", 0, 2)
		replySend:ClearAllPoints()
		replySend:SetPoint("RIGHT", replyCancel, "LEFT", -4, 0)
		PlaceWaitCheck(replySend)
	elseif mode == "invite" then
		SetInviteReadyHint()
		replySend:Hide()
		replyInfo:Hide()
		replyWell:Show()
		if replyBox then
			replyBox:SetScript("OnTextChanged", InviteBoxOnTextChanged)
			replyBox:SetScript("OnKeyDown", InviteBoxOnKeyDown)
			replyBox:SetScript("OnTabPressed", nil)
		end
		replyCancel:ClearAllPoints()
		replyCancel:SetPoint("BOTTOMRIGHT", replyBar, "BOTTOMRIGHT", 0, 2)
		PlaceWaitCheck(replyCancel)
		replyWell:ClearAllPoints()
		replyWell:SetPoint("BOTTOMLEFT", replyBar, "BOTTOMLEFT", 0, 2)
		replyWell:SetPoint("RIGHT", waitCheck or replyCancel, "LEFT", -6, 0)
	else
		SetReplyTargetHint()
		if waitCheck then waitCheck:Hide() end
		replyWell:Show()
		replySend:SetText(L["QUEUE_BTN_SEND"])
		FitButtonWidth(replySend, 52, 14)
		replySend:SetEnabled(true)
		replySend:Show()
		replyInfo:Show()
		if replyBox then
			replyBox:SetScript("OnTextChanged", nil)
			replyBox:SetScript("OnKeyDown", nil)
			replyBox:SetScript("OnTabPressed", ReplyBoxOnTabPressed)
		end
		replyCancel:ClearAllPoints()
		replyCancel:SetPoint("BOTTOMRIGHT", replyBar, "BOTTOMRIGHT", 0, 2)
		replySend:ClearAllPoints()
		replySend:SetPoint("RIGHT", replyCancel, "LEFT", -4, 0)
		replyInfo:ClearAllPoints()
		replyInfo:SetPoint("RIGHT", replySend, "LEFT", -4, 0)
		replyWell:ClearAllPoints()
		replyWell:SetPoint("BOTTOMLEFT", replyBar, "BOTTOMLEFT", 0, 2)
		replyWell:SetPoint("RIGHT", replyInfo, "LEFT", -6, 0)
	end
end

OpenReplyBar = function(key)
	local candidate = FindCandidate(key)
	if not candidate or not replyBar then return false end
	-- Reply again for the person being answered (Tab with one reply waiting, the row's button): what is typed stays
	local same = barMode == "reply" and replyBar:IsShown() and replyTargetKey == (candidate.key or key)
	promptSeq = promptSeq + 1
	barMode = "reply"
	inviteCommandValue = nil
	replyTargetKey = candidate.key or key
	EnsureCandidateTabVisible(candidate)
	ScrollKeyIntoView(replyTargetKey)
	ConfigureBarWidgets("reply")
	replyBar:Show()
	QueueFrame.Refresh()
	if not same then replyBox:SetText("") end
	if replyBox.SetFocus then replyBox:SetFocus() end
	return true
end

AdvanceOrCloseReplyBar = function(beforeList, beforePos, finishedKey)
	if beforeList and #beforeList > 0 then
		local n = #beforeList
		local startIdx = (beforePos and beforePos > 0) and beforePos or 0
		for step = 1, n do
			local idx = ((startIdx - 1 + step) % n) + 1
			local k = beforeList[idx].key
			if k and k ~= finishedKey then
				local live = FindCandidate(k)
				if live and IsPendingReplyCandidate(live) then
					OpenReplyBar(live.key or k)
					return
				end
			end
		end
	end
	local fallback = PendingReplyList()[1]
	if fallback and fallback.key ~= finishedKey then
		OpenReplyBar(fallback.key)
		return
	end
	CloseReplyBar()
end

local function SubmitActiveReply()
	if not replyTargetKey or barMode ~= "reply" or not replyBox then return false end
	local activeKey = replyTargetKey
	local beforeList = BuildCombinedList()
	local beforePos = IndexInList(beforeList, activeKey)
	local ok, reason = QueueFrame.ReplyTo(activeKey, replyBox:GetText())
	if not ok then
		if reason then GK.Warn(reason) end
		if replyBox.SetFocus then replyBox:SetFocus() end
		return false
	end
	AdvanceOrCloseReplyBar(beforeList, beforePos, activeKey)
	return true
end

--- Steps the active inline Reply Bar forward (`delta = 1`) or backward
--- (`delta = -1`) across waiting inbound replies (or across all queued rows if
--- no inbound replies are waiting).
function QueueFrame.StepReply(delta)
	local step = (tonumber(delta) or 1) < 0 and -1 or 1
	local pending = PendingReplyList()
	local pool = (#pending > 0 and (not replyTargetKey or IndexInList(pending, replyTargetKey) > 0))
		and pending
		or BuildFilteredList(activeTab)
	if #pool == 0 then pool = BuildCombinedList() end
	if #pool == 0 then return false end
	local cur = IndexInList(pool, replyTargetKey)
	local nextIdx
	if cur == 0 then
		nextIdx = (step < 0) and #pool or 1
	else
		nextIdx = ((cur - 1 + step) % #pool) + 1
	end
	return OpenReplyBar(pool[nextIdx].key)
end

--- Opens QueueFrame focused on the first waiting inbound reply (or steps to the
--- next waiting reply if already open in reply mode). When `text` is non-empty,
--- sends `text` directly to that waiting reply and advances if open.
function QueueFrame.OpenNextReply(text)
	local trimmed = type(text) == "string" and text:gsub("^%s+", ""):gsub("%s+$", "") or ""
	local replyAlreadyOpen = QueueFrame.IsShown()
		and replyBar and replyBar:IsShown()
		and barMode == "reply"
		and replyTargetKey ~= nil
		and FindCandidate(replyTargetKey) ~= nil

	if trimmed ~= "" then
		local targetKey = replyAlreadyOpen and replyTargetKey or (PendingReplyList()[1] and PendingReplyList()[1].key)
		if not targetKey then return false, L["REPLY_NONE_WAITING"] end
		local beforeList = BuildCombinedList()
		local beforePos = IndexInList(beforeList, targetKey)
		local ok, reason = QueueFrame.ReplyTo(targetKey, trimmed)
		if ok and replyAlreadyOpen then
			AdvanceOrCloseReplyBar(beforeList, beforePos, targetKey)
		end
		return ok, reason
	end

	if replyAlreadyOpen then
		return QueueFrame.StepReply(1)
	end

	local first = PendingReplyList()[1]
	if not first or not first.key then
		return false, L["REPLY_NONE_WAITING"]
	end
	if not QueueFrame.IsShown() then
		QueueFrame.Show()
	end
	return OpenReplyBar(first.key)
end

-- reach-audit: queried by unit tests and wow-sim verification.
function QueueFrame.ReplyTargetKey()
	if replyBar and replyBar:IsShown() and barMode == "reply" then
		return replyTargetKey
	end
	return nil
end

--- Opens QueueFrame with a pre-selected, read-only `/ginvite <Name>` command
--- ready to copy into Blizzard's untainted chat edit box on Forever
--- (Guides/AddonDevelopment.md §1i).
---
--- `quiet` (2.7.0): brought up by an answer rather than a press, so it leaves
--- the keyboard alone when he is typing in another box (his chat box, a
--- whisper); the command is selected the moment he clicks into it.
function QueueFrame.PromptInvite(key, quiet)
	if not QueueFrame.IsShown() then
		if not QueueFrame.Show() then return false end
	end
	local candidate = FindCandidate(key)
	if not candidate or not replyBar then return false end
	local fullName = GK.TargetName(candidate.name, candidate.realm) or candidate.fullName or candidate.name
	if type(fullName) ~= "string" or fullName == "" or fullName == "?" then
		return false
	end
	-- The /ginvite macro is pressed by hand and never passes through GK.API, so the watch list is asked
	-- here as well (3.0.0): a listed person gets no invite command, whatever the queue thought of them.
	if GK.WatchList.Refuses(fullName, candidate.guid) then
		GK.WatchList.Notice("send", fullName, nil, candidate.guid)
		return false
	end
	-- Removed from the guild (2026-12-04): no invite command either, and no alarm -- the row says why.
	if GK.Departures and GK.Departures.Blocks(fullName, nil, nil, "prompt") == "kicked" then return false end
	promptSeq = promptSeq + 1
	local seq = promptSeq
	barMode = "invite"
	inviteBarClosed = false
	replyTargetKey = candidate.key or key
	inviteCommandValue = GK.InviteCommandText(fullName)
	EnsureCandidateTabVisible(candidate)
	ScrollKeyIntoView(replyTargetKey)
	ConfigureBarWidgets("invite")
	replyBar:Show()
	QueueFrame.Refresh()
	replyBox:SetText("")
	replyBox:SetText(inviteCommandValue)
	if replyBox.SetCursorPosition then replyBox:SetCursorPosition(0) end
	local busy = quiet and GK.API.GetCurrentKeyBoardFocus()
	if busy and busy ~= replyBox then return true end
	if replyBox.SetFocus then replyBox:SetFocus() end
	if replyBox.HighlightText then replyBox:HighlightText() end
	GK.After(0, function()
		if barMode == "invite" and promptSeq == seq and replyBox
			and replyBox.HasFocus and replyBox:HasFocus()
			and replyBox.HighlightText then
			replyBox:HighlightText()
		end
	end)
	return true
end

-- reach-audit: queried by unit tests and wow-sim verification.
function QueueFrame.InviteCommand()
	if replyBar and replyBar:IsShown() and barMode == "invite" then
		return inviteCommandValue
	end
	return nil
end

-- ---------------------------------------------------------------------------
-- One invite at a time (2.7.0, Pipeline/InviteFlow.lua)
-- ---------------------------------------------------------------------------

local function Invitable(c, exceptKey)
	return c ~= nil and c.key ~= nil and c.key ~= exceptKey and c.invite == nil
		and c.source ~= "welcome" and not c.isQuestion
end

local function SaidYes(c)
	return c ~= nil and (c.source == "reply" or c.forceInvite == true)
end

--- The row the next /ginvite is for, after `afterKey`, following what he is
--- doing. After inviting someone who said yes: the next one who said yes, in
--- the order shown (from just after `afterKey`, round to the top), and nobody
--- when the yeses are done -- never a cold row he has not whispered. After
--- inviting a row that had not said yes (he is inviting cold rows): the next
--- such row below it. A row with an invite out or answered, a welcome and a
--- [QUESTION] are never next. Reads the tab he is on.
function QueueFrame.NextInviteKey(afterKey)
	local list = BuildFilteredList(activeTab)
	local at = IndexInList(list, afterKey)
	local done = FindCandidate(afterKey)
	local n = #list
	if done == nil or SaidYes(done) then
		for step = 1, n do
			local c = list[((at + step - 1) % n) + 1]
			if Invitable(c, afterKey) and SaidYes(c) then return c.key end
		end
		return nil
	end
	for i = at + 1, n do
		if Invitable(list[i], afterKey) and not SaidYes(list[i]) then return list[i].key end
	end
	return nil
end

-- reach-audit: queried by unit tests and wow-sim verification.
function QueueFrame.NextInvite()
	if nextInviteKey and not Invitable(FindCandidate(nextInviteKey)) then nextInviteKey = nil end
	return nextInviteKey
end

-- reach-audit: queried by unit tests and wow-sim verification.
function QueueFrame.BarMode()
	if replyBar and replyBar:IsShown() then return barMode end
	return nil
end

--- The bar while an invite is out: the hint counts the wait each second.
OpenWaitingBar = function(key)
	if not replyBar then return false end
	promptSeq = promptSeq + 1
	barMode = "waiting"
	inviteBarClosed = false
	inviteCommandValue = nil
	replyTargetKey = key
	if replyBox then
		replyBox:SetText("")
		if replyBox.ClearFocus then replyBox:ClearFocus() end
	end
	ConfigureBarWidgets("waiting")
	replyBar:Show()
	QueueFrame.Refresh()
	waitTickSeq = waitTickSeq + 1
	local seq = waitTickSeq
	local function Tick()
		if seq ~= waitTickSeq or barMode ~= "waiting" or not QueueFrame.IsShown() then return end
		QueueFrame.Refresh()
		GK.After(1, Tick)
	end
	GK.After(1, Tick)
	return true
end

--- After an answer (or a skip) for `doneKey`: the next /ginvite in the copy
--- box, or the bar closes when nobody is left.
AdvanceInvite = function(doneKey)
	if not QueueFrame.IsShown() then return false end
	if barMode == "reply" then return false end   -- he is typing a reply: leave it
	if inviteBarClosed then return false end      -- he closed the bar: only his next invite opens it
	local nk = QueueFrame.NextInvite() or QueueFrame.NextInviteKey(doneKey)
	nextInviteKey = nil
	if nk and QueueFrame.PromptInvite(nk, true) then return true end
	if barMode == "waiting" or (barMode == "invite" and replyTargetKey == doneKey) then CloseReplyBar() end
	return false
end

--- Pipeline/InviteFlow.lua: the invite went out.
local function OnInviteSent(key)
	nextInviteKey = QueueFrame.NextInviteKey(key)
	if not QueueFrame.IsShown() or barMode == "reply" then return end
	if GK.InviteFlow.WaitsForJoin() or not nextInviteKey then
		OpenWaitingBar(key)
	else
		local nk = nextInviteKey
		nextInviteKey = nil
		QueueFrame.PromptInvite(nk, true)
	end
end

--- Pipeline/InviteFlow.lua: an answer came (or the wait ran out).
local function OnInviteSettled(key, _, wasWaiting)
	if nextInviteKey == key then nextInviteKey = nil end
	if not wasWaiting then return end
	if GK.InviteFlow.WaitsForJoin() or barMode == "waiting" then
		AdvanceInvite(key)
	end
end

--- "Next now" on the waiting bar.
function QueueFrame.InviteNextNow()
	if barMode ~= "waiting" then return false end
	local nk = QueueFrame.NextInvite()
	if not nk then return false end
	nextInviteKey = nil
	return QueueFrame.PromptInvite(nk)
end

--- Cancel and Escape: the bar closes, and an answer to an invite still out does not bring it back.
local function DismissBar()
	if barMode == "waiting" or barMode == "invite" then inviteBarClosed = true end
	CloseReplyBar()
end

CloseReplyBar = function()
	promptSeq = promptSeq + 1
	replyTargetKey = nil
	barMode = nil
	inviteCommandValue = nil
	if not replyBar then return end
	replyBar:Hide()
	if inviteHint then inviteHint:Hide() end
	if waitCheck then waitCheck:Hide() end
	if replyWell then replyWell:Show() end
	if replyBox then
		replyBox:SetScript("OnTextChanged", nil)
		replyBox:SetScript("OnKeyDown", nil)
		replyBox:SetScript("OnTabPressed", nil)
	end
	replyBox:SetText("")
	if replyBox.ClearFocus then replyBox:ClearFocus() end
	QueueFrame.Refresh()
end

local function FormatRowLabel(item)
	local label = item.name
	if item.isNext then label = L["QUEUE_NEXT_TAG"] .. " " .. label end
	if item.watchMark and item.watchMark ~= "" then label = item.watchMark .. " " .. label end
	if item.departMark and item.departMark ~= "" then label = item.departMark .. " " .. label end
	if item.level and item.level > 0 then
		if item.className and item.className ~= "" then
			label = format("%s (%d %s)", label, item.level, tostring(item.className))
		else
			label = format("%s (%d)", label, item.level)
		end
	end
	-- The invite's wait before what they said (2.7.0), so it shows first.
	if item.status then label = label .. ", " .. item.status end
	if item.note and item.note ~= "" then
		local cleanNote = item.note:gsub("[\r\n]+", " ")
		label = label .. " — \"" .. cleanNote .. "\""
	end
	return label
end

--- A row's model, worked out once until the queue's state changes (2.8.4): a
--- wheel tick changes nothing, so a row scrolled back into view is not
--- previewed again. Every redraw of the window (QueueFrame.Refresh, on any
--- change) starts a new generation.
local modelGen, modelCache = 0, setmetatable({}, { __mode = "k" })
CachedModel = function(c)
	local hit = modelCache[c]
	if hit and hit.gen == modelGen then return hit.model end
	local started = ProfileNow()
	local model = RowModel(c)
	if started then diag.slowestModelMs = math.max(diag.slowestModelMs, ProfileNow() - started) end
	modelCache[c] = { gen = modelGen, model = model }
	return model
end

--- Paints one row from its candidate (2.8.4): called by the list for the rows
--- on screen only, on every draw, so a recycled frame shows its own person.
local function FillRow(row, c)
	local item = CachedModel(c)
	local index = row.entry and row.entry.index or 1
	local activeKey = (replyBar and replyBar:IsShown()) and replyTargetKey or nil
	row.key = item.key
	row.item = item
	if row.label.SetWidth then
		local rowW = (row.GetWidth and row:GetWidth() or 0)
		if rowW <= 0 then rowW = CurrentFrameWidth() - 10 - 6 - 24 end
		row.label:SetWidth(math.max(36, rowW - rowLabelChromeX))
	end
	row.label:SetText(FormatRowLabel(item))
	-- The row's state is its tint (3.1.0, UI/QueueStates.lua); the row the bar is on and the next to invite are
	-- chrome over it, so selecting a row never hides what it is.
	local r, g, b, a = GK.QueueStates.Tint(item.state, index)
	if r then
		row.stripe:SetColorTexture(r, g, b, a)
		row.stripe:Show()
	else
		row.stripe:Hide()
	end
	local active = activeKey ~= nil and item.key == activeKey
	local chrome = (active and GK.QueueStates.CHROME.active) or (item.isNext and GK.QueueStates.CHROME.next) or nil
	if chrome then
		row.edge:SetColorTexture(chrome.r, chrome.g, chrome.b, chrome.a)
		row.edge:Show()
	else
		row.edge:Hide()
	end
	local gold = GK.QueueStates.CHROME.active
	for _, line in ipairs({ row.selectTop, row.selectBottom }) do
		if active then
			line:SetColorTexture(gold.r, gold.g, gold.b, gold.a)
			line:Show()
		else
			line:Hide()
		end
	end
	if row.inviteButton then row.inviteButton:SetEnabled(item.canInvite == true) end
	row.infoButton:SetEnabled(item.canInfo == true)
	-- Info, or with No on the Flyer (2.8.2); No shown pressed when on.
	row.infoButton:SetText(item.saidNo and L["QUEUE_BTN_FLYER"] or L["QUEUE_BTN_INFO"])
	row.noButton.on = item.saidNo == true
	if row.noButton.SetButtonState then
		row.noButton:SetButtonState(item.saidNo and "PUSHED" or "NORMAL", item.saidNo and true or false)
	end
	if item.saidNo then row.noButton:LockHighlight() else row.noButton:UnlockHighlight() end
	row.noButton:SetEnabled(item.source ~= "welcome")
end

local function ApplyDraggedSize(w, h)
	local extra = BarExtraHeight()
	local clampedW = ClampInt(w, MIN_WIDTH, MAX_WIDTH, SavedWidth())
	local rawRows = ((tonumber(h) or MIN_HEIGHT) - CHROME_TOP - HeaderHeight() - CHROME_BOTTOM - extra - 10) / ROW_HEIGHT
	local clampedRows = ClampInt(rawRows, MIN_ROWS, MAX_ROWS, SavedRows())
	GK.Config.Set("ui.queueWidth", clampedW)
	GK.Config.Set("ui.queueRows", clampedRows)
	return clampedW, clampedRows
end

local function RefreshTabs(counts)
	if not tabBar or #tabButtons == 0 then return end
	local current = QueueFrame.GetTab()
	local x = 0
	local gap = 4
	for i = 1, #TABS do
		local spec = TABS[i]
		local btn = tabButtons[i]
		local bar = tabActiveBars[i]
		local n = counts[spec.key] or 0
		btn:SetText(format("%s (%d)", L[spec.label], n))
		local fs = btn.GetFontString and btn:GetFontString()
		local sw = fs and MeasureFontString(fs) or 0
		local w = math.max(52, math.ceil(sw + 14))
		btn:ClearAllPoints()
		btn:SetPoint("LEFT", tabBar, "LEFT", x, 0)
		btn:SetSize(w, 22)
		if fs and fs.SetTextColor then
			if spec.key == current then
				fs:SetTextColor(1.0, 0.82, 0.0)
			elseif n > 0 and (spec.key == TAB_ACCEPTED or spec.key == TAB_QUESTIONS) then
				fs:SetTextColor(1.0, 0.92, 0.55)
			else
				fs:SetTextColor(0.82, 0.82, 0.85)
			end
		end
		if bar then
			if spec.key == current then bar:Show() else bar:Hide() end
		end
		x = x + w + gap
	end
	if dismissButton then
		local n = QueueFrame.UnsavedCount()
		if n > 0 then
			dismissButton:SetText(format(L["QUEUE_DISMISS_RESTORED"], n))
			local fs = dismissButton.GetFontString and dismissButton:GetFontString()
			local sw = fs and MeasureFontString(fs) or 0
			dismissButton:SetSize(math.max(90, math.ceil(sw + 16)), 22)
			dismissButton:Show()
		else
			dismissButton:Hide()
		end
	end
end

--- The switch strip (2.5.10): the two modes he whispers in, where he
--- whispers, and the yeses waiting. His rule for this addon: a mode gets a
--- visible control on the page it affects. Both switches are the same
--- settings as the options panel's, read fresh on every draw.
---
--- "Invite yeses (N)" shows while the yeses are held (the second switch off)
--- and someone has said yes; pressed, it puts them at the front, so each
--- press of the big button invites the next one, in the order they said yes,
--- and it reads "Back to whispers" until the last is invited.
RefreshStrip = function()
	if not strip then return end
	gateCheck:SetChecked(GK.Config.Get("pipeline.whisperGate") and true or false)
	if msgCheck then msgCheck:SetChecked(QueueFrame.ClickToWhisper()) end
	if infoSkipCheck then infoSkipCheck:SetChecked(QueueFrame.InfoThenSkip()) end
	if not yesCheck then return end   -- Forever: no invite switch or button (2.5.11)
	local next = GK.Config.Get("pipeline.yesInviteNext") ~= false
	yesCheck:SetChecked(next)
	local yeses = GK.Queue.YesCount()
	if GK.Queue.InvitingYeses() then
		yesButton:SetText(L["QUEUE_YES_BACK"])
		yesButton:Show()
	elseif not next and yeses > 0 then
		yesButton:SetText(format(L["QUEUE_YES_INVITE"], yeses))
		yesButton:Show()
	else
		yesButton:Hide()
	end
	local fs = yesButton.GetFontString and yesButton:GetFontString()
	local sw = fs and fs.GetStringWidth and fs:GetStringWidth() or 0
	yesButton:SetWidth(math.max(110, math.ceil(sw + 18)))
end

-- The window's top-left corner is its one anchor, so a change of height moves
-- only the bottom edge and the title and buttons stay where they were. (A
-- CENTER anchor grows and shrinks about the middle, which moved the top.)
local function PinTop(save)
	if not frame then return end
	local point, rel, relPoint = frame:GetPoint(1)
	if point ~= "TOPLEFT" or relPoint ~= "TOPLEFT" or (rel ~= nil and rel ~= UIParent) then
		local left, top = frame:GetLeft(), frame:GetTop()
		if type(left) ~= "number" or type(top) ~= "number" then return end
		local fs = frame.GetEffectiveScale and frame:GetEffectiveScale() or 1
		local us = UIParent.GetEffectiveScale and UIParent:GetEffectiveScale() or 1
		local ratio = (fs and fs > 0) and (us / fs) or 1
		local uiTop = UIParent:GetTop() or 0
		frame:ClearAllPoints()
		frame:SetPoint("TOPLEFT", UIParent, "TOPLEFT", left, top - uiTop * ratio)
	end
	if save and GK.RosterWindow then GK.RosterWindow.SavePosition(frame, "ui.queuePosition") end
end
QueueFrame.PinTop = function(save) return PinTop(save) end

local function Refresh()
	if not frame or not frame:IsShown() then return end
	modelGen = modelGen + 1   -- something changed: models are worked out afresh

	local counts = QueueFrame.TabCounts()
	local visibleRows = SavedRows()
	local items = BuildFilteredList(activeTab)
	local count = #items
	if titleText then
		titleText:SetText(format("%s (%d)", L["QUEUE_TITLE"], counts.all))
	end
	RefreshTabs(counts)
	RefreshStrip()

	if count == 0 then
		if activeTab == TAB_ACCEPTED then
			emptyText:SetText(L["QUEUE_EMPTY_ACCEPTED"])
		elseif activeTab == TAB_QUESTIONS then
			emptyText:SetText(L["QUEUE_EMPTY_QUESTIONS"])
		else
			emptyText:SetText(L["QUEUE_EMPTY"])
		end
		emptyText:Show()
	else
		emptyText:Hide()
	end


	local headerH = HeaderHeight()
	local minShown = (count == 0) and 2 or 1
	local shown = (visibleRows ~= DEFAULT_ROWS) and visibleRows or math.min(math.max(minShown, count), visibleRows)
	local extra = BarExtraHeight()
	if not sizing then
		PinTop(false)
		frame:SetWidth(SavedWidth())
		local bodyHeight = headerH + shown * ROW_HEIGHT + 10
		frame:SetHeight(CHROME_TOP + bodyHeight + CHROME_BOTTOM + extra)
	end
	if frame.Inset and frame.Inset.ClearAllPoints then
		frame.Inset:ClearAllPoints()
		frame.Inset:SetPoint("TOPLEFT", frame, "TOPLEFT", 4, BODY_TOP)
		frame.Inset:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -6, 10 + extra)
	end

	-- The list (2.8.4): handed the rows only when they changed; otherwise the
	-- rows on screen are only repainted (the reply bar's row, the marks).
	local listH = shown * ROW_HEIGHT
	listView.frame:SetHeight(headerH + listH)
	if listView.body then listView.body:SetHeight(listH) end
	local same = #items == #listShown
	if same then
		for i = 1, #items do
			if items[i] ~= listShown[i] then same = false break end
		end
	end
	-- A new height lays the rows out again (the window was resized).
	if same and listView.laidOutH == listH then
		listView:Refresh()
	else
		listView.laidOutH = listH
		listShown = items
		listView:SetData(items)
	end
	if scrollTop then
		scrollTop = false
		listView:ScrollToIndex(1)
	end
	if scrollToKey then
		local idx = IndexInList(items, scrollToKey)
		scrollToKey = nil
		local onScreen = false
		for _, r in ipairs(listView:Rows()) do
			if r.entry and r.entry.index == idx then onScreen = true end
		end
		if idx > 0 and not onScreen then listView:ScrollToIndex(idx) end
	end
	if barMode == "reply" and replyTargetKey and replyBar and replyBar:IsShown() then
		SetReplyTargetHint()
		local target = FindCandidate(replyTargetKey)
		replyInfo:SetEnabled((InfoState(target)))
	elseif barMode == "waiting" and replyBar and replyBar:IsShown() then
		SetWaitingHint()
		replySend:SetEnabled(QueueFrame.NextInvite() ~= nil)
		if waitCheck then waitCheck:SetChecked(GK.InviteFlow.WaitsForJoin()) end
	elseif barMode == "invite" and replyBox
		and replyBox.HasFocus and replyBox:HasFocus()
		and replyBox.HighlightText then
		replyBox:HighlightText()
	end
end

--- The refresh, timed for /gk diag (3.1.0).
local function TimedRefresh()
	local started = ProfileNow()
	Refresh()
	if started then diag.slowestRefreshMs = math.max(diag.slowestRefreshMs, ProfileNow() - started) end
end

QueueFrame.Refresh = TimedRefresh

--- What /gk diag says about the queue (3.1.0): the counts above, how many rows are in each state and how many have
--- Info greyed because it went already, and the reply-reading and re-invite counts of this session.
function QueueFrame.DiagnosticCounts()
	local models = QueueFrame.Rows(TAB_ALL)
	local greyed = 0
	for i = 1, #models do
		if models[i].infoBlockedAt then greyed = greyed + 1 end
	end
	local out = {}
	for k, v in pairs(diag) do out[k] = v end
	out.rows = #models
	out.infoGreyed = greyed
	out.states = GK.QueueStates.Count(models)
	out.replies = GK.Observer and GK.Observer.counts or {}
	out.invites = GK.InviteFlow.counts
	return out
end

-- ---------------------------------------------------------------------------
-- Construction
-- ---------------------------------------------------------------------------

local function ShowRowTooltip(self)
	local item = self.item
	if not item or not GameTooltip then return end
	GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
	local header = format("%s %s", item.badge or "", item.name or "?")
	if item.level and item.level > 0 then
		if item.className and item.className ~= "" then
			header = format("%s (%d %s)", header, item.level, tostring(item.className))
		else
			header = format("%s (%d)", header, item.level)
		end
	end
	GameTooltip:AddLine(header, 1.0, 0.82, 0.0)
	local stateName, sr, sg, sb = GK.QueueStates.Name(item.state)
	if stateName then GameTooltip:AddLine(stateName, sr, sg, sb) end
	if item.infoSentAt then GameTooltip:AddLine(InfoSentText(item.infoSentAt), 0.6, 0.85, 0.85, true) end
	if item.note and item.note ~= "" then
		GameTooltip:AddLine(item.note, 1, 1, 1, true)
	end
	-- The last whispers both ways, from ChatRecorder (2.7.0).
	local lines = GK.WhisperWindow and GK.WhisperWindow.Lines(item.candidate, QueueFrame.HISTORY_LINES) or {}
	if #lines > 0 then
		GameTooltip:AddLine(" ")
		for i = 1, #lines do
			GameTooltip:AddLine(lines[i].text, lines[i].r, lines[i].g, lines[i].b, true)
		end
	end
	GameTooltip:AddLine(L["QUEUE_ROW_CLICK_TIP"], 0.6, 0.6, 0.6, true)
	GameTooltip:Show()
end

--- Whether a click on a row puts it under the big button (the Msg tick, 2.8.1).
function QueueFrame.ClickToWhisper()
	return GK.Config.Get("pipeline.clickToWhisper") ~= false
end

--- A plain click on a row (2.8.1): the whispers open, and with Msg ticked a row the big button can whisper goes
--- under it.
function QueueFrame.ClickRow(key)
	local c = FindCandidate(key)
	if not c then return false end
	if QueueFrame.ClickToWhisper() and RowModel(c).canWhisper then
		GK.Queue.Prefer(c.key or key)
		GK.Controller.Notify()
	end
	return QueueFrame.OpenWhispers(key)
end

--- A right-click on a row: a menu under the person's name with the watch list. The guild lead, 2026-12-23, of the
--- Watch tick that made every click do it: "this watch is a bad ux ... shouldnt it be a button?". Watch acts on one
--- person, so it is asked for on that person: here, and as a button in their whispers.
function QueueFrame.OpenRowMenu(owner, key)
	local c = FindCandidate(key)
	if not c then return false end
	local menu = rawget(_G, "MenuUtil")
	if not (menu and menu.CreateContextMenu) or not RowModel(c).canWatch then return QueueFrame.ClickRow(key) end
	if GameTooltip then GameTooltip:Hide() end
	local ok = pcall(menu.CreateContextMenu, owner, function(_, root)
		if root.CreateTitle then root:CreateTitle(c.name) end
		root:CreateButton(L["QUEUE_WATCH_ADD"], function() QueueFrame.WatchPerson(c) end)
	end)
	return ok == true
end

--- How many whispers a row's tooltip shows.
QueueFrame.HISTORY_LINES = 6

--- Opens the whisper window for a queued row (2.7.0).
function QueueFrame.OpenWhispers(key)
	local c = FindCandidate(key)
	if not c or not GK.WhisperWindow then return false end
	return GK.WhisperWindow.Open(c)
end

local function HideRowTooltip()
	if GameTooltip then GameTooltip:Hide() end
end

--- Opens the Info message editor (a page of the options panel), from the
--- Info button it feeds: a text the player sets gets a way in from the
--- surface that uses it, not only from the options tree.
--- Not in combat: the options panel is not something to open mid-fight.
function QueueFrame.OpenInfoEditor()
	if GK.API.InCombatLockdown() then
		GK.Warn(L["INFO_EDIT_COMBAT"])
		return false
	end
	if GK.Settings and GK.Settings.OpenTo and GK.Settings.OpenTo("templates:info") then
		return true
	end
	GK.Warn(L["OPT_UNAVAILABLE"])
	return false
end

--- One click on an Info button: left sends, right opens the editor.
local function InfoClick(key, mouseButton)
	if mouseButton == "RightButton" then return QueueFrame.OpenInfoEditor() end
	if not key then return false end
	local c = FindCandidate(key)
	local ok, reason
	if c and c.saidNo then
		ok, reason = QueueFrame.SendFlyer(key)
	else
		ok, reason = QueueFrame.SendInfo(key)
	end
	if not ok then
		if reason then GK.Warn(reason) end
		return false
	end
	-- "Skip after Info" (3.1.0): the row goes as Skip takes it, while the Info keeps going out. Not a row that said
	-- yes, an invited row or a welcome (review of 2026-11-30): those are what the Info is followed by an invite to,
	-- and skipping an invited row would stop its join being seen.
	local keep = { yes = true, yesAsked = true, invited = true, welcome = true }
	if QueueFrame.InfoThenSkip() and not (c and keep[GK.QueueStates.Classify(RowModel(c))]) then
		diag.infoSkips = diag.infoSkips + 1
		QueueFrame.SkipRow((c and c.key) or key)
	end
	return true
end

--- Whether Info on a row also skips it (the "Skip after Info" tick, 3.1.0).
function QueueFrame.InfoThenSkip()
	return GK.Config.Get("pipeline.infoThenSkip") == true
end

local function ShowInfoTooltip(self)
	if not GameTooltip then return end
	GameTooltip:SetOwner(self, "ANCHOR_TOP")
	GameTooltip:AddLine(L["QUEUE_INFO_TIP_TITLE"], 1.0, 0.82, 0.0)
	-- Greyed because it went already (3.1.0): when, first, and how to send it again on purpose.
	local key = self.keyOf and self.keyOf(self)
	local c = key and FindCandidate(key) or nil
	local _, sentAt = InfoState(c)
	if sentAt and c then
		GameTooltip:AddLine(InfoSentText(sentAt, c.saidNo and "flyer" or nil), 1.0, 0.55, 0.45, true)
		if not c.saidNo then
			GameTooltip:AddLine(format(L["QUEUE_INFO_SENT_AGAIN"], c.name or "?"), 0.7, 0.7, 0.7, true)
		end
	end
	GameTooltip:AddLine(L["QUEUE_INFO_TIP"], 1, 1, 1, true)
	GameTooltip:Show()
end

--- An Info button: the same template, fit-width and click wiring on a row
--- and on the Reply Bar.
local function MakeInfoButton(parent, minWidth, height, pad, keyOf)
	local btn = GK.CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
	btn:SetSize(minWidth, height)
	btn:SetText(L["QUEUE_BTN_INFO"])
	FitButtonWidth(btn, minWidth, pad)
	btn:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	btn.keyOf = keyOf
	btn:SetScript("OnClick", function(self, mouseButton)
		InfoClick(keyOf(self), mouseButton)
	end)
	btn:SetScript("OnEnter", ShowInfoTooltip)
	btn:SetScript("OnLeave", HideRowTooltip)
	return btn
end

--- The widgets of one row frame, made once by the list (2.8.4: GK.ListView,
--- which recycles the frames; FillRow paints one from its candidate).
local function BuildRowWidgets(row)
	row:SetHeight(ROW_HEIGHT)
	row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight")
	-- A click on the row (2.7.0) opens the whispers; Shift-click (2.8.1) puts
	-- the name in chat. Set by the list's build step, after these widgets.

	row.stripe = row:CreateTexture(nil, "BACKGROUND")
	row.stripe:SetAllPoints()
	row.stripe:Hide()

	-- Focus chrome (3.1.0): a bar at the left edge (the row the bar is on, gold; the next to invite, green) and,
	-- for the row the bar is on, a line along the top and the bottom. Over the state's tint, never instead of it.
	row.edge = row:CreateTexture(nil, "ARTWORK")
	row.edge:SetPoint("TOPLEFT", row, "TOPLEFT", 0, 0)
	row.edge:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 0, 0)
	row.edge:SetWidth(3)
	row.edge:Hide()
	row.selectTop = row:CreateTexture(nil, "ARTWORK")
	row.selectTop:SetPoint("TOPLEFT", row, "TOPLEFT", 0, 0)
	row.selectTop:SetPoint("TOPRIGHT", row, "TOPRIGHT", 0, 0)
	row.selectTop:SetHeight(1)
	row.selectTop:Hide()
	row.selectBottom = row:CreateTexture(nil, "ARTWORK")
	row.selectBottom:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 0, 0)
	row.selectBottom:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", 0, 0)
	row.selectBottom:SetHeight(1)
	row.selectBottom:Hide()

	local skipBtn = GK.CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
	skipBtn:SetSize(42, 20)
	skipBtn:SetText(L["QUEUE_BTN_SKIP"])
	FitButtonWidth(skipBtn, 42, 12)
	local skipW = skipBtn:GetWidth() or 42
	skipBtn:SetPoint("RIGHT", row, "RIGHT", -2, 0)
	skipBtn:SetScript("OnClick", function()
		if row.key then QueueFrame.SkipRow(row.key) end
	end)

	local replyBtn = GK.CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
	replyBtn:SetSize(46, 20)
	replyBtn:SetText(L["QUEUE_BTN_REPLY"])
	FitButtonWidth(replyBtn, 46, 12)
	local replyW = replyBtn:GetWidth() or 46
	local replyRight = -(2 + skipW + 2)
	replyBtn:SetPoint("RIGHT", row, "RIGHT", replyRight, 0)
	replyBtn:SetScript("OnClick", function()
		if row.key then OpenReplyBar(row.key) end
	end)

	-- Info sits beside Reply: both answer someone, neither is outreach.
	local infoBtn = MakeInfoButton(row, 40, 20, 12, function() return row.key end)
	-- Wide enough for "Flyer" too (2.8.2), so the button keeps its place.
	infoBtn:SetText(L["QUEUE_BTN_FLYER"])
	local flyerW = (infoBtn.GetFontString and infoBtn:GetFontString() and infoBtn:GetFontString():GetStringWidth() or 0) + 12
	infoBtn:SetText(L["QUEUE_BTN_INFO"])
	if flyerW > (infoBtn:GetWidth() or 0) then infoBtn:SetWidth(math.ceil(flyerW)) end
	local infoW = infoBtn:GetWidth() or 40
	local infoRight = replyRight - replyW - 2
	infoBtn:SetPoint("RIGHT", row, "RIGHT", infoRight, 0)

	-- No (2.8.2), beside the Info it changes: a toggle, shown pressed when on.
	local noBtn = GK.CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
	noBtn:SetSize(34, 20)
	noBtn:SetText(L["QUEUE_BTN_NO"])
	FitButtonWidth(noBtn, 34, 12)
	local noW = noBtn:GetWidth() or 34
	local noRight = infoRight - infoW - 2
	noBtn:SetPoint("RIGHT", row, "RIGHT", noRight, 0)
	noBtn:SetScript("OnClick", function()
		if row.key then QueueFrame.ToggleNo(row.key) end
	end)
	noBtn:SetScript("OnEnter", function(self)
		if not GameTooltip then return end
		GameTooltip:SetOwner(self, "ANCHOR_TOP")
		GameTooltip:AddLine(L["QUEUE_BTN_NO_TIP"], 1, 1, 1, true)
		GameTooltip:Show()
	end)
	noBtn:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)

	-- Inv: not on Forever (2.5.11, GK.InvitesOffered). There Msg sits
	-- straight beside Info, and a Guild Finder applicant is accepted with
	-- /gkeeper accept.
	local invBtn, invW, invRight = nil, 0, noRight - noW
	if GK.InvitesOffered() then
		invBtn = GK.CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
		invBtn:SetSize(42, 20)
		invBtn:SetText(L["QUEUE_BTN_INV"])
		FitButtonWidth(invBtn, 42, 12)
		invW = invBtn:GetWidth() or 42
		invRight = noRight - noW - 2
		invBtn:SetPoint("RIGHT", row, "RIGHT", invRight, 0)
		invBtn:SetScript("OnClick", function()
			if row.key then
				local ok, reason = QueueFrame.InviteRow(row.key)
				if not ok and reason then GK.Warn(reason) end
			end
		end)
		-- An invited row says so, and that a press invites again (3.1.0).
		invBtn:SetScript("OnEnter", function(self)
			if not GameTooltip then return end
			local item = row.item
			GameTooltip:SetOwner(self, "ANCHOR_TOP")
			GameTooltip:AddLine(L["QUEUE_BTN_INV"], 1.0, 0.82, 0.0)
			if item and item.inviteState == "waiting" then
				GameTooltip:AddLine(format(L["QUEUE_INV_AGAIN_TIP"], Clock(time() - (item.inviteAt or time())),
					item.inviteAttempts or 1), 1, 1, 1, true)
			elseif item and item.inviteState then
				GameTooltip:AddLine(format(L["QUEUE_INV_RETRY_TIP"], item.badge or ""), 1, 1, 1, true)
			else
				GameTooltip:AddLine(L["QUEUE_INV_TIP"], 1, 1, 1, true)
			end
			GameTooltip:Show()
		end)
		invBtn:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
	end

	-- No Msg button (2.8.1). The guild lead, 2026-11-21: "i dont need this row
	-- of buttons". The big button whispers the queue in order; to whisper one
	-- row out of order, click it (it goes under the big button: Queue.Prefer).
	local whispW, whispRight = 0, invRight - invW

	-- No Watch button (2.8.1): "these two in fact. make them check marks up
	-- above next to the other two". Since 2026-12-23 it is no tick either: the
	-- row's right-click menu (OpenRowMenu) and a button in the whispers.
	local watchW, watchRight = 0, whispRight - whispW

	row.statusText = row.cells and row.cells.status or nil
	row.ageText    = row.cells and row.cells.age or nil
	row.label      = (row.cells and row.cells.name)
		or row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	row.label:ClearAllPoints()
	row.label:SetPoint("LEFT", row, "LEFT", 144, 0)
	row.label:SetPoint("RIGHT", row, "RIGHT", watchRight - watchW - 6, 0)
	row.label:SetJustifyH("LEFT")
	row.label:SetWordWrap(false)
	rowLabelChromeX = 144 - (watchRight - watchW - 6)

	row.inviteButton  = invBtn
	row.replyButton   = replyBtn
	row.infoButton    = infoBtn
	row.noButton      = noBtn
	row.skipButton    = skipBtn
end

local function BuildQueueListView()
	-- The rows (2.8.4): GuildKeeper's one scrolling list (UI/ListView.lua),
	-- Blizzard's own ScrollBox on Forever, as the member pages since 2.8.3.
	-- The guild lead, 2026-11-21: "blizzards scroll in this is very smooth.
	-- mine in this is not." The queue moved a whole row per wheel tick and
	-- rebuilt its list each time; now the list scrolls by the pixel and is
	-- handed new data only when the people in it change.
	listView = GK.ListView.New(body, {
		columns = {
			{ key = "status", label = L["QUEUE_COL_STATUS"], x = 6,   w = 82,
			  text = function(c) return CachedModel(c).badge or "" end },
			{ key = "age",    label = L["QUEUE_COL_AGE"],    x = 92,  w = 48,
			  text = function(c) return CachedModel(c).age or "" end },
			{ key = "name",   label = L["DEMOTE_COL_NAME"],  x = 144, w = 72,
			  text = function(c) return FormatRowLabel(CachedModel(c)) end },
		},
		sort = {
			key = sortState.key,
			desc = sortState.desc,
			tip = L["SORT_TIP"],
			defaultDesc = function() return false end,
			onChange = function(key, desc)
				sortState.key, sortState.desc = key, desc and true or false
				scrollTop = true
				QueueFrame.Refresh()
			end,
		},
		rowHeight = ROW_HEIGHT,
		key = function(c) return c.key end,
		build = function(row)
			BuildRowWidgets(row)
			-- Our own click and tooltip, over the list's.
			row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
			row:SetScript("OnClick", function(self, mouseButton)
				if not self.key then return end
				if mouseButton == "RightButton" then QueueFrame.OpenRowMenu(self, self.key) return end
				if GK.API.IsShiftKeyDown() and self.item then
					GK.InsertNameInChat(self.item.fullName or self.item.name)
					return
				end
				QueueFrame.ClickRow(self.key)
			end)
			row:SetScript("OnEnter", ShowRowTooltip)
			row:SetScript("OnLeave", HideRowTooltip)
		end,
		fill = function(row, c) FillRow(row, c) end,
		clear = function(row) row.key, row.item = nil, nil end,
		onRowBuilt = function(row)
			if QueueFrame.rowSkin then pcall(QueueFrame.rowSkin, row) end
		end,
	})
	listView.frame:SetPoint("TOPLEFT", body, "TOPLEFT", 6, -4)
	-- The rows' own height: the body is 20 taller than its rows (4 above, 16 below).
	listView.frame:SetPoint("BOTTOMRIGHT", body, "BOTTOMRIGHT", -2, 16)
	rows = listView.pool or {}
	slider = listView.slider or listView.bar
	if frame.SetResizeBounds then
		local hh = HeaderHeight()
		frame:SetResizeBounds(MIN_WIDTH, MIN_HEIGHT + hh, MAX_WIDTH, MAX_HEIGHT + hh)
	end

	local emptyHost = listView.body or body
	emptyText = emptyHost:CreateFontString(nil, "OVERLAY", "GameFontDisable")
	emptyText:SetPoint("LEFT", emptyHost, "LEFT", 6, 0)
	emptyText:SetPoint("RIGHT", emptyHost, "RIGHT", -6, 0)
	emptyText:SetJustifyH("CENTER")
	emptyText:SetWordWrap(true)
	emptyText:SetText(L["QUEUE_EMPTY"])
end

local OnClosed

local function Build()
	if frame then return true end

	frame = GK.CreateFrame("Frame", "GuildKeeperQueueFrame", UIParent, "BasicFrameTemplateWithInset")
	frame:SetSize(SavedWidth(), CHROME_TOP + ROW_HEIGHT + 10 + CHROME_BOTTOM)
	-- Anchored by its top-left corner (see PinTop); the default puts it
	-- horizontally centred and a fifth of the way down the screen.
	local startX = ((UIParent:GetWidth() or 0) - SavedWidth()) / 2
	if not GK.RosterWindow or not GK.RosterWindow.RestorePosition(frame, "ui.queuePosition", "TOPLEFT", "TOPLEFT", startX, -(UIParent:GetHeight() or 0) * 0.2) then
		frame:ClearAllPoints()
		frame:SetPoint("TOPLEFT", UIParent, "TOPLEFT", startX, -(UIParent:GetHeight() or 0) * 0.2)
	end
	frame:SetFrameStrata("DIALOG")
	frame:SetToplevel(true)
	frame:SetMovable(true)
	if frame.SetResizable then frame:SetResizable(true) end
	if frame.SetResizeBounds then
		frame:SetResizeBounds(MIN_WIDTH, MIN_HEIGHT, MAX_WIDTH, MAX_HEIGHT)
	end
	frame:EnableMouse(true)
	frame:RegisterForDrag("LeftButton")
	frame:SetScript("OnDragStart", function(self)
		if not GK.API.InCombatLockdown() then self:StartMoving() end
	end)
	frame:SetScript("OnDragStop", function(self)
		-- in combat too: the window is not protected, and unstopped it would follow the cursor
		self:StopMovingOrSizing()
		PinTop(true)
	end)
	frame:HookScript("OnSizeChanged", function(_, w, h)
		if not sizing or GK.API.InCombatLockdown() then return end
		ApplyDraggedSize(w, h)
		Refresh()
	end)
	frame:SetClampedToScreen(true)
	frame:Hide()
	frame:SetScript("OnHide", function() OnClosed() end)
	GK.CloseOnEscape("GuildKeeperQueueFrame")

	titleText = frame.TitleText
		or (frame.TitleContainer and frame.TitleContainer.TitleText)
		or frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
	if not frame.TitleText and not (frame.TitleContainer and frame.TitleContainer.TitleText) then
		titleText:SetPoint("TOP", frame, "TOP", 0, -5)
	end
	titleText:SetText(L["QUEUE_TITLE"])

	if frame.CloseButton then
		frame.CloseButton:SetScript("OnClick", function() QueueFrame.Hide() end)
	end

	tabBar = CreateFrame("Frame", nil, frame)
	tabBar:SetHeight(24)
	tabBar:SetPoint("TOPLEFT", frame, "TOPLEFT", 6, -26)
	tabBar:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -6, -26)
	for i = 1, #TABS do
		local spec = TABS[i]
		local tabBtn = GK.CreateFrame("Button", nil, tabBar, "UIPanelButtonTemplate")
		tabBtn:SetSize(72, 22)
		tabBtn:SetText(format("%s (0)", L[spec.label]))
		tabBtn:SetScript("OnClick", function()
			QueueFrame.SetTab(spec.key)
		end)
		local activeBar = tabBtn:CreateTexture(nil, "OVERLAY")
		activeBar:SetHeight(2)
		activeBar:SetPoint("BOTTOMLEFT", tabBtn, "BOTTOMLEFT", 4, 1)
		activeBar:SetPoint("BOTTOMRIGHT", tabBtn, "BOTTOMRIGHT", -4, 1)
		activeBar:SetColorTexture(1.0, 0.82, 0.0, 0.95)
		if i ~= 1 then activeBar:Hide() end
		tabButtons[i] = tabBtn
		tabActiveBars[i] = activeBar
	end

	dismissButton = GK.CreateFrame("Button", nil, tabBar, "UIPanelButtonTemplate")
	dismissButton:SetSize(120, 22)
	dismissButton:SetPoint("RIGHT", tabBar, "RIGHT", 0, 0)
	dismissButton:SetScript("OnClick", function() QueueFrame.DismissUnsaved() end)
	dismissButton:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
		GameTooltip:SetText(self:GetText() or "")
		GameTooltip:AddLine(L["QUEUE_DISMISS_RESTORED_TIP"], 1, 1, 1, true)
		GameTooltip:Show()
	end)
	dismissButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
	dismissButton:Hide()

	-- The switch strip (2.5.10), under the tabs.
	strip = CreateFrame("Frame", nil, frame)
	strip:SetHeight(2 * STRIP_LINE)
	strip:SetPoint("TOPLEFT", frame, "TOPLEFT", 8, -50)
	strip:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -8, -50)

	local function Switch(anchor, labelKey, tipTitle, tipKey, path)
		local box = GK.CreateFrame("CheckButton", nil, strip, "UICheckButtonTemplate")
		box:SetSize(24, 24)
		if anchor == "second line" then
			box:SetPoint("TOPLEFT", strip, "TOPLEFT", 0, -STRIP_LINE)
		elseif anchor then
			box:SetPoint("LEFT", anchor.label, "RIGHT", 10, -1)
		else
			box:SetPoint("TOPLEFT", strip, "TOPLEFT", 0, 0)
		end
		box.label = box:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		box.label:SetPoint("LEFT", box, "RIGHT", 1, 1)
		box.label:SetWordWrap(false)
		box.label:SetText(L[labelKey])
		local width = box.label.GetStringWidth and box.label:GetStringWidth() or 0
		if box.SetHitRectInsets then box:SetHitRectInsets(0, -(width + 2), 0, 0) end
		box:SetScript("OnClick", function(self)
			local on = self:GetChecked() and true or false
			local ok, reason = GK.Config.Set(path, on)
			if not ok and reason then GK.Warn(reason) end
			GK.Controller.Notify()
		end)
		box:SetScript("OnEnter", function(self)
			GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
			GameTooltip:SetText(L[tipTitle])
			GameTooltip:AddLine(L[tipKey], 1, 1, 1, true)
			GameTooltip:Show()
		end)
		box:SetScript("OnLeave", function() GameTooltip:Hide() end)
		return box
	end
	gateCheck = Switch(nil, "QUEUE_GATE", "OPT_WHISPER_GATE", "OPT_WHISPER_GATE_TIP", "pipeline.whisperGate")
	-- "On yes: invite next" and "Invite yeses" are about inviting, so not on
	-- Forever (2.5.11, GK.InvitesOffered); the strip keeps the whisper gate.
	if GK.InvitesOffered() then
		yesCheck = Switch(gateCheck, "QUEUE_YES_NEXT", "OPT_YES_NEXT", "OPT_YES_NEXT_TIP", "pipeline.yesInviteNext")

		yesButton = GK.CreateFrame("Button", nil, strip, "UIPanelButtonTemplate")
		yesButton:SetSize(130, 20)
		yesButton:SetPoint("TOPRIGHT", strip, "TOPRIGHT", 0, -2)
		yesButton:SetScript("OnClick", function()
			GK.Queue.InviteYeses(not GK.Queue.InvitingYeses())
			GK.Controller.Notify()
		end)
		yesButton:SetScript("OnEnter", function(self)
			GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
			GameTooltip:SetText(self:GetText() or "")
			GameTooltip:AddLine(L["QUEUE_YES_INVITE_TIP"], 1, 1, 1, true)
			GameTooltip:Show()
		end)
		yesButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
		yesButton:Hide()
	end

	-- Msg (2.8.1), a row button he took off ("make them check marks up above
	-- next to the other two"), as a mode of a click on a row (on, saved): the
	-- row clicked goes under the big button, which then whispers it out of
	-- order, as the row's Msg did.
	msgCheck = Switch("second line", "QUEUE_BTN_MSG", "QUEUE_MSG_MODE", "QUEUE_MSG_MODE_TIP",
		"pipeline.clickToWhisper")
	-- "Skip after Info" (3.1.0, saved): his rule, a mode gets a visible control on the surface it affects.
	infoSkipCheck = Switch(msgCheck, "QUEUE_INFO_SKIP", "QUEUE_INFO_SKIP_MODE", "QUEUE_INFO_SKIP_MODE_TIP",
		"pipeline.infoThenSkip")

	body = frame.Inset
	if not body then
		body = CreateFrame("Frame", nil, frame)
		frame.Inset = body
	end
	if body.ClearAllPoints then body:ClearAllPoints() end
	body:SetPoint("TOPLEFT", frame, "TOPLEFT", 4, BODY_TOP)
	body:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -6, 10)

	BuildQueueListView()

	replyBar = CreateFrame("Frame", nil, frame)
	replyBar:SetHeight(BAR_HEIGHT - 4)
	replyBar:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 10, 6)
	replyBar:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -20, 6)
	replyBar:Hide()

	inviteHint = replyBar:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	inviteHint:SetPoint("TOPLEFT", replyBar, "TOPLEFT", 2, -1)
	inviteHint:SetPoint("TOPRIGHT", replyBar, "TOPRIGHT", -2, -1)
	inviteHint:SetJustifyH("LEFT")
	inviteHint:SetWordWrap(false)
	inviteHint:Hide()

	replyCancel = GK.CreateFrame("Button", nil, replyBar, "UIPanelButtonTemplate")
	replyCancel:SetSize(56, 22)
	replyCancel:SetPoint("BOTTOMRIGHT", replyBar, "BOTTOMRIGHT", 0, 2)
	replyCancel:SetText(L["RULES_CANCEL"])
	FitButtonWidth(replyCancel, 56, 14)
	replyCancel:SetScript("OnClick", DismissBar)

	-- "Wait for the join" (2.7.0): the same setting as the options panel's,
	-- on the bar it changes. His rule: a mode gets a visible control.
	waitCheck = GK.CreateFrame("CheckButton", nil, replyBar, "UICheckButtonTemplate")
	waitCheck:SetSize(22, 22)
	waitCheck.label = waitCheck:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	waitCheck.label:SetPoint("LEFT", waitCheck, "RIGHT", 1, 1)
	waitCheck.label:SetWordWrap(false)
	waitCheck.label:SetText(L["QUEUE_WAIT_JOIN"])
	local waitLabelW = waitCheck.label.GetStringWidth and waitCheck.label:GetStringWidth() or 0
	if waitCheck.SetHitRectInsets then waitCheck:SetHitRectInsets(0, -(waitLabelW + 2), 0, 0) end
	waitCheck:SetScript("OnClick", function(self)
		local on = self:GetChecked() and true or false
		local ok, reason = GK.Config.Set("pipeline.inviteWaitJoin", on)
		if not ok and reason then GK.Warn(reason) end
		-- Switched off while waiting: the next comes up now.
		if not on and barMode == "waiting" then QueueFrame.InviteNextNow() end
		GK.Controller.Notify()
	end)
	waitCheck:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_TOP")
		GameTooltip:SetText(L["QUEUE_WAIT_JOIN"])
		GameTooltip:AddLine(format(L["QUEUE_WAIT_JOIN_TIP"], Clock(GK.InviteFlow.WaitSeconds())), 1, 1, 1, true)
		GameTooltip:Show()
	end)
	waitCheck:SetScript("OnLeave", function() GameTooltip:Hide() end)
	waitCheck:Hide()

	replySend = GK.CreateFrame("Button", nil, replyBar, "UIPanelButtonTemplate")
	replySend:SetSize(52, 22)
	replySend:SetPoint("RIGHT", replyCancel, "LEFT", -4, 0)
	replySend:SetText(L["QUEUE_BTN_SEND"])
	FitButtonWidth(replySend, 52, 14)
	replySend:SetScript("OnClick", function()
		if barMode == "waiting" then
			QueueFrame.InviteNextNow()
			return
		end
		SubmitActiveReply()
	end)

	-- The guild description, to whoever the bar is replying to: "what's the
	-- guild like?" mostly arrives as exactly this kind of reply.
	replyInfo = MakeInfoButton(replyBar, 48, 22, 14, function() return replyTargetKey end)
	replyInfo:SetPoint("RIGHT", replySend, "LEFT", -4, 0)

	replyWell = GK.CreateFrame("Frame", nil, replyBar, "InsetFrameTemplate")
	replyWell:SetHeight(22)
	replyWell:SetPoint("BOTTOMLEFT", replyBar, "BOTTOMLEFT", 0, 2)
	replyWell:SetPoint("RIGHT", replyInfo, "LEFT", -6, 0)

	replyBox = CreateFrame("EditBox", nil, replyWell)
	replyBox:SetPoint("TOPLEFT", replyWell, "TOPLEFT", 6, -2)
	replyBox:SetPoint("BOTTOMRIGHT", replyWell, "BOTTOMRIGHT", -6, 2)
	if replyBox.SetFrameLevel and replyWell.GetFrameLevel then
		replyBox:SetFrameLevel((replyWell:GetFrameLevel() or 1) + 5)
	end
	replyBox:EnableMouse(true)
	replyBox:SetAutoFocus(false)
	replyBox:SetFontObject("ChatFontNormal")
	replyBox:SetMaxLetters(255)
	if replyBox.SetJustifyH then replyBox:SetJustifyH("LEFT") end
	-- Guides/AddonDevelopment.md §1i / Retail §1ex: NEVER pass HighlightText
	-- directly as a script callback, because OnTextChanged passes boolean
	-- `userInput` as `startPos` (which must be a number). Keep invite mode
	-- read-only + selected via InviteBoxOnTextChanged, and release focus on
	-- Cmd+C / Ctrl+C OnKeyDown (after 50ms) because macOS suppresses OnKeyUp
	-- while Command (⌘) is held down.
	replyBox:SetScript("OnEditFocusGained", function(self)
		if barMode == "invite" then
			SetInviteReadyHint()
			if self.HighlightText then self:HighlightText() end
		end
	end)
	replyBox:SetScript("OnEditFocusLost", function(self)
		if self.HighlightText then self:HighlightText(0, 0) end
	end)
	replyBox:SetScript("OnMouseUp", function(self)
		if barMode == "invite" then
			SetInviteReadyHint()
			if self.HighlightText then self:HighlightText() end
		end
	end)
	replyBox:SetScript("OnEnterPressed", function(self)
		if barMode == "invite" then
			promptSeq = promptSeq + 1
			if self.ClearFocus then self:ClearFocus() end
			SetInviteCopiedHint()
			return
		end
		SubmitActiveReply()
	end)
	replyBox:SetScript("OnEscapePressed", DismissBar)

	resizeGrip = CreateFrame("Button", nil, frame)
	resizeGrip:SetSize(16, 16)
	resizeGrip:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -2, 2)
	resizeGrip:SetFrameLevel((frame:GetFrameLevel() or 1) + 10)
	if resizeGrip.SetNormalTexture then
		resizeGrip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
	end
	if resizeGrip.SetHighlightTexture then
		resizeGrip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
	end
	if resizeGrip.SetPushedTexture then
		resizeGrip:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
	end
	resizeGrip:SetScript("OnMouseDown", function(_, mouseButton)
		if mouseButton == "LeftButton" and not GK.API.InCombatLockdown() and frame.StartSizing then
			sizing = true
			PinTop(false)
			frame:StartSizing("BOTTOMRIGHT")
		end
	end)
	resizeGrip:SetScript("OnMouseUp", function()
		if not sizing then return end
		sizing = false
		if frame.StopMovingOrSizing then frame:StopMovingOrSizing() end
		PinTop(true)
		ApplyDraggedSize(frame:GetWidth(), frame:GetHeight())
		Refresh()
	end)

	return true
end

-- ---------------------------------------------------------------------------
-- Visibility & Lifecycle
-- ---------------------------------------------------------------------------

local function StartAgeTicker()
	if sortState.ageTicking or not QueueFrame.IsShown() then return end
	sortState.ageSeq = sortState.ageSeq + 1
	sortState.ageTicking = true
	local seq = sortState.ageSeq
	local function Tick()
		if seq ~= sortState.ageSeq or not QueueFrame.IsShown() then
			if seq == sortState.ageSeq then sortState.ageTicking = false end
			return
		end
		for _, r in ipairs(listView and listView:Rows() or {}) do
			if r.rec then RefreshModelClock(CachedModel(r.rec), r.rec) end
		end
		if listView then listView:Refresh() end
		GK.After(1, Tick)
	end
	GK.After(1, Tick)
end

local function StopAgeTicker()
	sortState.ageSeq = sortState.ageSeq + 1
	sortState.ageTicking = false
end

function QueueFrame.OnInboundWhisper(sender)
	if not QueueFrame.IsShown() then return end
	if type(sender) ~= "string" or sender == "" or GK.API.IsSecret(sender) then return end
	local short = (GK.SplitFullName(sender) or sender):gsub("%-.*$", ""):lower()
	if short == "" then return end
	local all = BuildCombinedList()
	for i = 1, #all do
		local n = all[i].name
		if type(n) == "string" and (GK.SplitFullName(n) or n):gsub("%-.*$", ""):lower() == short then
			QueueFrame.Refresh()
			return
		end
	end
end

function QueueFrame.Show()
	Build()
	frame:Show()
	Refresh()
	StartAgeTicker()
	return true
end

--- What closing the window ends, whichever way it was closed: its X, a command, or Escape, for which the game hides
--- the frame itself. Hidden with the whole interface (Alt+Z), it is still open, and a reply being typed stays.
OnClosed = function()
	if frame:IsShown() then return end
	StopAgeTicker()
	if sizing then
		sizing = false
		if frame.StopMovingOrSizing then frame:StopMovingOrSizing() end
	end
	CloseReplyBar()
end

function QueueFrame.Hide()
	if not frame then return false end
	frame:Hide()
	return true
end

function QueueFrame.Toggle()
	Build()
	if QueueFrame.IsShown() then
		QueueFrame.Hide()
	else
		QueueFrame.Show()
	end
end

function QueueFrame.IsShown()
	return frame ~= nil and frame:IsShown()
end

--- Exposes constructed drawer widgets for optional MelloSkin dressing, or nil.
function QueueFrame.Widgets()
	if not frame then return nil end
	return {
		frame       = frame,
		titleText   = titleText,
		closeButton = frame.CloseButton,
		tabBar      = tabBar,
		tabButtons  = tabButtons,
		body        = body,
		-- The rows on screen, top to bottom (2.8.4: the list's; in the
		-- fallback its stable pool, as the fixed rows were).
		rows        = listView and (listView.pool or listView:Rows()) or rows,
		slider      = slider,
		list        = listView,
		headers     = listView and listView.headers or nil,
		sortHeaders = listView and listView.sortHeaders or nil,
		replyBar    = replyBar,
		inviteHint  = inviteHint,
		replyWell   = replyWell,
		replyBox    = replyBox,
		replySend   = replySend,
		replyInfo   = replyInfo,
		replyCancel = replyCancel,
		waitCheck   = waitCheck,
		resizeGrip  = resizeGrip,
		strip       = strip,
		gateCheck   = gateCheck,
		msgCheck    = msgCheck,
		infoSkipCheck = infoSkipCheck,
		yesCheck    = yesCheck,
		yesButton   = yesButton,
	}
end

function QueueFrame:OnEnable()
	activeTab = TAB_ALL
	sortState.key, sortState.desc = nil, false
	scrollTop = true
	Build()
	if listView then listView:SetSort(nil, false) end
	GK.Observer.findCandidate = FindCandidate
	GK.InviteFlow.onSent = OnInviteSent
	-- An Info that never reached them (they are offline) is not remembered as sent (3.1.0): a record of the last
	-- 15 seconds for that name is taken back (the server answers the first part at once), and one it replaced, if
	-- any, comes back.
	GK.Actions.onNotFound = function(who)
		local name, realm = GK.SplitFullName(who)
		local n = GK.Ledger.ForgetInfoSent({ name = name, realm = realm }, time() - 15)
		if n > 0 then
			diag.infoUndelivered = diag.infoUndelivered + n
			GK.Controller.Notify()
		end
	end
	GK.InviteFlow.onSettled = OnInviteSettled
	GK.Observer.onInviteConfirmed = function(confirmedKey)
		RemoveQuestion(confirmedKey)
		if replyTargetKey == confirmedKey and barMode == "invite" then
			CloseReplyBar()
		end
	end
	GK.Observer.onRefusal = function(refusedKey, entry, text)
		local wasActiveReply = (barMode == "reply") and (replyTargetKey == refusedKey)
		local beforeList = wasActiveReply and BuildCombinedList() or nil
		local beforePos = beforeList and IndexInList(beforeList, refusedKey) or 0
		-- 2.8.2: kept, marked No; a [NO] row if they had none.
		local row = FindCandidate(refusedKey)
		if not row and entry then
			row = {
				key = refusedKey, name = entry.name, realm = entry.realm,
				fullName = GK.TargetName(entry.name, entry.realm) or entry.name,
				level = entry.level,
				className = entry.className or (entry.class and GK.FormatCharacterName(entry.class)) or entry.class,
				source = entry.source, isQuestion = true, inbound = true,
			}
			questionByKey[refusedKey] = row
			questions[#questions + 1] = row
		end
		if row then
			row.saidNo = true
			if text then row.reply = text end
			row.replyAt = tonumber(entry and (entry.lastReplyAt or entry.repliedAt)) or time()
		end
		if wasActiveReply then
			-- words already typed are for this person: the bar never moves them to somebody else
			if (replyBox:GetText() or "") == "" then AdvanceOrCloseReplyBar(beforeList, beforePos, refusedKey) end
		elseif replyTargetKey == refusedKey then
			CloseReplyBar()
		end
	end
	GK.Observer.onQuestion = function(entry, key, text)
		if not key or not entry then return end
		local replyAt = tonumber(entry.lastReplyAt or entry.repliedAt) or time()
		local queuedItems = GK.Queue.All()
		for i = 1, #queuedItems do
			if queuedItems[i].key == key then
				queuedItems[i].reply = text
				queuedItems[i].replyAt = replyAt
				queuedItems[i].hasFollowUp = true
				GK.Controller.Notify()
				return
			end
		end
		local resolvedClass = entry.className
			or (entry.class and GK.FormatCharacterName(entry.class))
			or entry.class
		local item = questionByKey[key]
		if not item then
			item = {
				key = key,
				name = entry.name,
				realm = entry.realm,
				fullName = GK.TargetName(entry.name, entry.realm) or entry.name,
				level = entry.level,
				className = resolvedClass,
				source = entry.source,
				isQuestion = true,
				inbound = true,
				-- Restored after a reload already answered (2.8.1).
				answered = entry.replyAnswered and true or nil,
			}
			questionByKey[key] = item
			questions[#questions + 1] = item
		else
			item.className = item.className or resolvedClass
		end
		item.reply = text
		item.replyAt = replyAt
		if not Observer_restoring() then item.answered = nil end
		GK.Controller.Notify()
	end
	GK.On("PLAYER_REGEN_ENABLED", function()
		if sizing then
			sizing = false
			if frame and frame.StopMovingOrSizing then frame:StopMovingOrSizing() end
		end
	end)
	GK.Bus.Subscribe("changed", Refresh)
end
