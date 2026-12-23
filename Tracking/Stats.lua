select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Tracking/Stats.lua" -- stamp
-- Stats.lua
-- Layer: tracking. The counters behind the stats view.
--
-- REQUIREMENTS §8 fixes two definitions and they are deliberately crude:
--
--   REPLY       any whisper back from someone GuildKeeper contacted.
--   CONVERSION  that person joins the guild.
--
-- No parsing of what anyone said. That was an explicit decision, and it is the
-- right one: keyword classification is wrong often enough that it would
-- quietly corrupt the very comparison the tracking exists to produce, and a
-- corrupted comparison is worse than none because it is trusted.
--
-- Counters are GLOBAL rather than per guild, matching the scheduler (§9.1).
-- Templates are a shared pool with the guild name interpolated, so "does this
-- pitch work" is a question about the pitch rather than about the guild it
-- named that day.

local _, GK = ...
local L = GK.L

local Stats = GK.NewModule("Stats", "recruiting")

local db

-- Session counters. Not persisted: §7.2 wants live running totals for the
-- current sitting, and a lifetime figure answers a different question.
local session

local function Blank()
	return { sent = 0, replies = 0, joins = 0, declines = 0 }
end

local function Bucket(collection, key)
	if not db or key == nil then return nil end
	key = tostring(key)
	local bucket = db.stats[collection]
	if not bucket then
		bucket = {}
		db.stats[collection] = bucket
	end
	if not bucket[key] then bucket[key] = Blank() end
	return bucket[key]
end

-- ---------------------------------------------------------------------------
-- Recording
-- ---------------------------------------------------------------------------

local function Bump(templateId, source, field, amount)
	amount = amount or 1

	local template = Bucket("templates", templateId)
	if template then template[field] = (template[field] or 0) + amount end

	local sourceBucket = Bucket("sources", source)
	if sourceBucket then sourceBucket[field] = (sourceBucket[field] or 0) + amount end

	db.stats.total[field] = (db.stats.total[field] or 0) + amount
	session[field] = (session[field] or 0) + amount
end

Stats.Bump = Bump

function Stats.RecordSent(templateId, source)
	Bump(templateId, source, "sent")
end

function Stats.RecordReply(templateId, source)
	Bump(templateId, source, "replies")
end

function Stats.RecordJoin(templateId, source)
	Bump(templateId, source, "joins")
end

--- Records a decline: an invite dialog refused, or a "no thanks" in a whisper.
function Stats.RecordDecline(templateId, source)
	Bump(templateId, source, "declines")
end

-- ---------------------------------------------------------------------------
-- Retention
-- ---------------------------------------------------------------------------
-- REQUIREMENTS §8: did a recruit stay a week, a month, or vanish in three days? Bucketed
-- rather than averaged, because the distribution is what matters -- a mean
-- tenure hides the difference between "everyone stays a month" and "half leave
-- immediately and half stay a year".

-- The EDGES are configurable; the number of them is not.
--
-- Three thresholds and an overflow, because each bucket has a locale string
-- and a meaning ("left within a day"), and a variable count would mean either
-- generated labels nobody wrote or a fixed vocabulary pretending to be
-- flexible. What differs between guilds is where the lines fall -- a raiding
-- guild cares about the first week, a levelling guild about the first month --
-- and that is what moves.
local RETENTION_KEYS = { "day", "week", "month" }

Stats.RETENTION_KEYS = RETENTION_KEYS

--- The retention buckets in ascending order, edges taken from config.
---
--- Rebuilt on read rather than cached: the edges can change between two calls
--- and a cached array would keep filing departures against the old lines while
--- the view drew the new ones.
function Stats.RetentionBuckets()
	local buckets = {}
	for i = 1, #RETENTION_KEYS do
		local key = RETENTION_KEYS[i]
		buckets[i] = { key = key, days = GK.Config.Get("tracking.retention_" .. key) }
	end
	buckets[#buckets + 1] = { key = "long", days = math.huge }
	return buckets
end

--- The bucket a stay of this many seconds falls in.
local function RetentionKey(seconds)
	local days = seconds / 86400
	local buckets = Stats.RetentionBuckets()
	for i = 1, #buckets do
		if days < buckets[i].days then return buckets[i].key end
	end
	return buckets[#buckets].key
end

--- Raises the retention total to what the kept dates say; `stays` is a list of seconds. For the departures that were
--- never counted (round 36). A figure is never lowered: people whose dates are gone were counted too.
function Stats.RestoreRetention(stays)
	local found = {}
	for i = 1, #stays do
		local key = RetentionKey(stays[i])
		found[key] = (found[key] or 0) + 1
	end
	local kept = db.stats.retention
	for key, n in pairs(found) do kept[key] = math.max(kept[key] or 0, n) end
end

function Stats.RecordDeparture(joinedAt, leftAt, templateId, source)
	if not joinedAt or not leftAt then return end
	local key = RetentionKey(leftAt - joinedAt)
	db.stats.retention[key] = (db.stats.retention[key] or 0) + 1
	local template = Bucket("templates", templateId)
	if template then
		template.retention = template.retention or {}
		template.retention[key] = (template.retention[key] or 0) + 1
	end
	local sourceBucket = Bucket("sources", source)
	if sourceBucket then
		sourceBucket.retention = sourceBucket.retention or {}
		sourceBucket.retention[key] = (sourceBucket.retention[key] or 0) + 1
	end
	return key
end

-- ---------------------------------------------------------------------------
-- Reading
-- ---------------------------------------------------------------------------

--- Derived rates for one counter set.
---
--- Sample size travels with the rates and is not optional. A template with one
--- send and one join has a 100% conversion rate and means nothing, and a
--- leaderboard that showed the rate without the count would put it top.
local function Derive(counts)
	local sent = counts.sent or 0
	return {
		sent = sent,
		replies = counts.replies or 0,
		joins = counts.joins or 0,
		declines = counts.declines or 0,
		retention = counts.retention,
		replyRate = sent > 0 and (counts.replies or 0) / sent or 0,
		joinRate = sent > 0 and (counts.joins or 0) / sent or 0,
	}
end

Stats.Derive = Derive

function Stats.Template(id)
	local counts = db.stats.templates[tostring(id)]
	return counts and Derive(counts) or nil
end

--- The template leaderboard: which pitch to retire.
---
--- Sorted by joins rather than by join rate, so a template with three sends
--- cannot outrank one with three hundred. The rate is reported alongside for
--- judgement; the ordering does not pretend a tiny sample is informative.
function Stats.Templates()
	local rows = {}
	for id, counts in pairs(db.stats.templates or {}) do
		local template = GK.Templates.Get(tonumber(id))
		local row = Derive(counts)
		row.id = tonumber(id)
		row.text = template and template.text or L["TPL_DELETED"]
		row.exists = template ~= nil
		rows[#rows + 1] = row
	end
	table.sort(rows, function(a, b)
		if a.joins ~= b.joins then return a.joins > b.joins end
		if a.sent ~= b.sent then return a.sent > b.sent end
		return (a.id or 0) < (b.id or 0)
	end)
	return rows
end

function Stats.Sources()
	local rows = {}
	for name, counts in pairs(db.stats.sources or {}) do
		local row = Derive(counts)
		row.source = name
		rows[#rows + 1] = row
	end
	table.sort(rows, function(a, b)
		if a.joins ~= b.joins then return a.joins > b.joins end
		if a.sent ~= b.sent then return a.sent > b.sent end
		return a.source < b.source
	end)
	return rows
end

function Stats.Total()
	return Derive(db.stats.total)
end

function Stats.Session()
	return Derive(session)
end

function Stats.Retention()
	return db.stats.retention
end

-- ---------------------------------------------------------------------------
-- Lifecycle
-- ---------------------------------------------------------------------------

function Stats:OnInit(saved)
	db = saved
	db.stats = db.stats or {}
	db.stats.templates = db.stats.templates or {}
	db.stats.sources = db.stats.sources or {}
	db.stats.retention = db.stats.retention or {}
	db.stats.total = db.stats.total or Blank()
	session = Blank()
end
