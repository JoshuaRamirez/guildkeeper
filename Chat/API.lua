select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Chat/API.lua" -- stamp
-- API.lua
-- Layer: the chat recorder. ChatRecorder's API, version 1, agreed with GuildKeeper on 2026-11-21. NOT PUBLISHED since
-- 2026-12-06: the recorder keeps guild chat only, so Conversation, Unanswered and Replied (whisper questions) would
-- answer nothing, and a published API makes GuildKeeper's whisper window read it instead of the session's whispers.
-- The Chat page's search (UI/ChatFrame.lua) is the one caller, through GK.Recorder.API.
--
--   ChatRecorder.API.version                       1
--   ChatRecorder.API.Conversation(name[, since[, limit]])
--       whispers with that person, oldest first: { t, dir = "in" | "out", who, text, ch }.
--       `limit` keeps the newest N, still oldest first.
--   ChatRecorder.API.Unanswered(since)
--       everyone whose LAST whisper with him is theirs ("in") at or after `since`, oldest first:
--       { who, t, text }. One call for a whole rebuild, instead of Conversation per person.
--   ChatRecorder.API.Replied(name)
--       first, last, count of whispers they sent after one of his, or nil: the recent buffer merged
--       with GuildKeeperChatDB.export.replied, which the Mac tool rebuilds from the permanent archive.
--   ChatRecorder.API.Search{ person, channel, text, since, limit, guild }
--       any line, newest first: { t, ev, who, chan, text, char, secret, out }. `guild` (2026-11-28) keeps
--       only guild and officer chat (Recorder.GUILD).
--
-- Read-only: every answer is a fresh table, so a caller cannot change what is kept. Names are compared
-- as the chat event gives them, ignoring case. A line the game hid from addons has no name or words and
-- is never returned as a whisper.

local _, GK = ...
local CR = GK.Recorder

local API = { version = 1 }
CR.API = API

local WHISPER_IN = { WHISPER = true, BN_WHISPER = true }
local WHISPER_OUT = { WHISPER_INFORM = true, BN_WHISPER_INFORM = true }

-- Decoded lines, built once and extended as lines arrive. Rebuilt when the buffer is compacted
-- (a new table) or replaced (a test, or a reload).
local cache = { lines = nil, n = 0, rows = {} }

local function rows()
	local db = CR.db
	if not db then return {} end
	local lines = db.lines
	if cache.lines ~= lines or cache.n > #lines then
		cache.lines, cache.n, cache.rows = lines, 0, {}
	end
	for i = cache.n + 1, #lines do
		local r = CR.Decode(lines[i])
		if r then cache.rows[#cache.rows + 1] = r end
	end
	cache.n = #lines
	return cache.rows
end
API._rows = rows

local function lower(s) return type(s) == "string" and GK.Text.Lower(s) or "" end

local function copyWhisper(r)
	return { t = r.t, dir = WHISPER_OUT[r.ev] and "out" or "in", who = r.who, text = r.text, ch = r.ev }
end

local function isWhisper(r)
	return (WHISPER_IN[r.ev] or WHISPER_OUT[r.ev]) and not r.secret and r.who ~= ""
end

function API.Conversation(name, since, limit)
	local want = lower(name)
	if want == "" then return {} end
	since = tonumber(since) or 0
	local out = {}
	local all = rows()
	for i = 1, #all do
		local r = all[i]
		if r.t >= since and isWhisper(r) and lower(r.who) == want then out[#out + 1] = copyWhisper(r) end
	end
	limit = tonumber(limit)
	if limit and limit >= 0 and #out > limit then
		local newest = {}
		for i = #out - limit + 1, #out do newest[#newest + 1] = out[i] end
		out = newest
	end
	return out
end

function API.Unanswered(since)
	since = tonumber(since) or 0
	local last, order = {}, {}
	local all = rows()
	for i = 1, #all do
		local r = all[i]
		if isWhisper(r) then
			local key = lower(r.who)
			if not last[key] then order[#order + 1] = key end
			last[key] = r
		end
	end
	local out = {}
	for i = 1, #order do
		local r = last[order[i]]
		if WHISPER_IN[r.ev] and r.t >= since then out[#out + 1] = { who = r.who, t = r.t, text = r.text } end
	end
	table.sort(out, function(a, b) return a.t < b.t end)
	return out
end

--- The times of their whispers that came after one of his, in the buffer, oldest first.
local function bufferReplies(want)
	local times, spoke = {}, false
	local all = rows()
	for i = 1, #all do
		local r = all[i]
		if isWhisper(r) and lower(r.who) == want then
			if WHISPER_OUT[r.ev] then
				spoke = true
			elseif spoke then
				times[#times + 1] = r.t
			end
		end
	end
	return times
end

--- The archive's { first, last, count } for this person, from the tool's export, or nil.
local function archived(name, want)
	local export = CR.db and CR.db.export
	local replied = type(export) == "table" and export.replied
	if type(replied) ~= "table" then return nil end
	local hit = replied[name]
	if hit == nil then
		for key, v in pairs(replied) do
			if lower(key) == want then hit = v break end
		end
	end
	return type(hit) == "table" and hit or nil
end

function API.Replied(name)
	local want = lower(name)
	if want == "" then return nil end
	local times = bufferReplies(want)
	local first, lastAt, count = times[1], times[#times], #times
	local hit = archived(name, want)
	if hit then
		-- The archive holds everything up to when it was built, which may include buffer lines: the
		-- earliest first, the latest last, and the archive's count plus the buffer's replies after it.
		local aFirst, aLast, aCount = tonumber(hit[1]), tonumber(hit[2]), tonumber(hit[3]) or 0
		local builtAt = tonumber(CR.db.export.builtAt) or aLast or 0
		local newer = 0
		for i = 1, #times do
			if times[i] > builtAt then newer = newer + 1 end
		end
		if aFirst and (not first or aFirst < first) then first = aFirst end
		if aLast and (not lastAt or aLast > lastAt) then lastAt = aLast end
		count = aCount + newer
	end
	if not first then return nil end
	return first, lastAt, count
end

function API.Search(q)
	q = type(q) == "table" and q or {}
	local person, channel, text = lower(q.person), lower(q.channel), lower(q.text)
	local guild = q.guild == true
	local since = tonumber(q.since) or 0
	local limit = tonumber(q.limit) or 200
	local out, matched = {}, 0
	local all = rows()
	local chars = CR.db and CR.db.chars or {}
	for i = #all, 1, -1 do
		local r = all[i]
		if r.t >= since
			and (person == "" or lower(r.who):find(person, 1, true))
			and (channel == "" or lower(r.ev):find(channel, 1, true) or lower(r.chan):find(channel, 1, true))
			and (text == "" or lower(r.text):find(text, 1, true))
			and (not guild or CR.GUILD[r.ev]) then
			matched = matched + 1
			if #out < limit then
				out[#out + 1] = {
					t = r.t, ev = r.ev, who = r.who, chan = r.chan, text = r.text,
					char = chars[r.c], secret = r.secret, out = r.out,
				}
			end
		end
	end
	-- The second return is how many lines matched in all, so a page can say how many it did not show.
	return out, matched
end
