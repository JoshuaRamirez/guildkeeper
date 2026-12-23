select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/StatsView.lua" -- stamp
-- StatsView.lua
-- Layer: UI logic. Turns the tracking counters into rows a person can read.
--
-- Separated from the frame for the same reason Controller is: this is where
-- the judgements live, and judgements should be testable without a client.
-- The frame below it only draws what this returns.
--
-- REQUIREMENTS §8 named four questions the stats view exists to answer, and
-- the sections here map to them one for one:
--
--   Which template should I retire?      -> Templates
--   Where should I spend my clicks?      -> Sources
--   Is recruiting working at all?        -> Session and lifetime totals
--   Who did I talk to, and what happened? -> Ledger summary
--
-- The hard part is not gathering the numbers. It is refusing to present a
-- number as an answer when the sample cannot support one.

local _, GK = ...
local L = GK.L

local StatsView = GK.NewModule("StatsView", "recruiting")

-- Below this many sends, a rate is noise. Four templates at 21 sends each with
-- 2/1/0/2 joins is not a ranking -- it is the same template four times as far
-- as the evidence goes. Showing "9.5% vs 0%" there would invite the player to
-- retire a pitch for no reason.
local MEANINGFUL_SAMPLE = 40

StatsView.MEANINGFUL_SAMPLE = MEANINGFUL_SAMPLE

local HEADER, ROW, NOTE, BLANK = "header", "row", "note", "blank"

local function pct(x)
	return format("%.1f%%", (x or 0) * 100)
end

--- A retention edge, in words. Days below one read as hours, because "0.25
--- days" is a number the reader has to convert and "6 hours" is not.
function StatsView.Window(days)
	if days == nil or days == math.huge then return "" end
	if days < 1 then return format(L["RET_HOURS"], math.floor(days * 24 + 0.5)) end
	if days == 1 then return L["RET_ONE_DAY"] end
	-- %g rather than %d: 1.5 days is legal and must not print as 1.
	return format(L["RET_DAYS"], format("%g", days))
end

--- Whether a comparison between these counters can carry any weight yet.
function StatsView.IsMeaningful(sent)
	return (sent or 0) >= MEANINGFUL_SAMPLE
end

-- ---------------------------------------------------------------------------
-- Sections
-- ---------------------------------------------------------------------------

local function Overview(rows)
	local total = GK.Stats.Total()
	local session = GK.Stats.Session()

	rows[#rows + 1] = { kind = HEADER, text = L["STATS_WORKING"] }

	rows[#rows + 1] = { kind = ROW,
		left = L["STATS_SESSION"],
		right = format(L["STATS_TRIPLE"], session.sent, session.replies, session.joins) }

	rows[#rows + 1] = { kind = ROW,
		left = L["STATS_LIFETIME"],
		right = format(L["STATS_TRIPLE"], total.sent, total.replies, total.joins) }

	if total.sent > 0 then
		rows[#rows + 1] = { kind = ROW,
			left = L["STATS_JOIN_RATE"],
			right = StatsView.IsMeaningful(total.sent)
				and pct(total.joinRate)
				or format(L["STATS_TOO_EARLY"], total.sent) }
	end

	rows[#rows + 1] = { kind = BLANK }
end

local function Templates(rows)
	rows[#rows + 1] = { kind = HEADER, text = L["STATS_TEMPLATES"] }

	local list = GK.Stats.Templates()
	if #list == 0 then
		rows[#rows + 1] = { kind = NOTE, text = L["STATS_NONE_YET"] }
		rows[#rows + 1] = { kind = BLANK }
		return
	end

	local comparable = false
	for i = 1, #list do
		if StatsView.IsMeaningful(list[i].sent) then comparable = true end
	end

	for i = 1, math.min(#list, 8) do
		local row = list[i]
		local text = (row.text or ""):gsub("%s+", " ")
		if #text > 46 then text = GK.Text.Cut(text, 43) .. "..." end

		rows[#rows + 1] = { kind = ROW,
			left = text,
			-- Joins over sends, always together. A rate without its sample size
			-- is the single easiest way to mislead someone with real data.
			right = format("%d/%d", row.joins, row.sent),
			dim = not row.exists }
	end

	-- The ranking is by joins, but saying so is not enough: the player still
	-- has to be told when the ordering means nothing yet, or they will read one
	-- into it anyway.
	rows[#rows + 1] = { kind = NOTE,
		text = comparable and L["STATS_TEMPLATE_NOTE"]
			or format(L["STATS_TEMPLATE_EARLY"], MEANINGFUL_SAMPLE) }
	rows[#rows + 1] = { kind = BLANK }
end

--- The display name for a source.
---
--- `L` answers an unknown key with the key itself, so the obvious
--- `L[key] or source` fallback is dead code -- a source added later without a
--- string would print "SRC_FOO" at the player. Compare and fall back properly.
local function SourceLabel(source)
	local key = "SRC_" .. string.upper(source or "")
	local text = L[key]
	if text == key then return source or "" end
	return text
end

local function Sources(rows)
	local list = GK.Stats.Sources()
	if #list == 0 then return end

	rows[#rows + 1] = { kind = HEADER, text = L["STATS_SOURCES"] }
	for i = 1, #list do
		local row = list[i]
		rows[#rows + 1] = { kind = ROW,
			left = SourceLabel(row.source),
			right = format("%d/%d", row.joins, row.sent),
			-- Dimmed when this build can no longer produce the source, the same
			-- way a deleted template is. This heading asks where to spend the
			-- next click, and a channel that no longer exists is not an answer
			-- to it -- but the counts are real history and are not hidden.
			dim = not GK.IsLiveSource(row.source) }
	end
	rows[#rows + 1] = { kind = BLANK }
end

--- Which classes and level bands are actually worth the clicks.
---
--- The measurements existed from the first release and were never shown. They
--- fed the weighted scheduler, so the answer was acted on and never reported --
--- and when the weighting was removed on request, the recording was left with
--- no reader at all. Surfacing it is what makes keeping it a decision rather
--- than a leftover.
---
--- Two numbers per group, and both carry their sample size for the reason every
--- other table here does. YIELD is fresh candidates per query -- how much a
--- press buys. CONVERSION is what fraction of the people contacted joined --
--- whether they were worth buying. A group can be high on one and low on the
--- other, and that difference is the whole reason to show both: plenty of
--- strangers, none of them interested, is a different problem from few
--- strangers who all say yes.
local function Groups(rows)
	local list = GK.Scheduler.GroupReport()
	if #list == 0 then return end

	-- A group nothing has ever queried has no measurement, only a prior. Listing
	-- a dozen identical optimistic estimates would read as data.
	local measured = {}
	for i = 1, #list do
		if (list[i].queries or 0) > 0 then measured[#measured + 1] = list[i] end
	end
	if #measured == 0 then return end

	rows[#rows + 1] = { kind = HEADER, text = L["STATS_GROUPS"] }

	local comparable = false
	for i = 1, #measured do
		if StatsView.IsMeaningful(measured[i].contacts) then comparable = true end
	end

	for i = 1, math.min(#measured, 8) do
		local row = measured[i]
		rows[#rows + 1] = { kind = ROW,
			left = row.label,
			-- Yield, then joins over contacts. The rate never appears without
			-- the count it came from.
			right = format(L["STATS_GROUP_VALUE"], row.yield, row.joins, row.contacts) }
	end

	rows[#rows + 1] = { kind = NOTE,
		text = comparable and L["STATS_GROUP_NOTE"]
			or format(L["STATS_GROUP_EARLY"], MEANINGFUL_SAMPLE) }
	rows[#rows + 1] = { kind = BLANK }
end

local function Retention(rows)
	local buckets = GK.Stats.Retention()
	local total = 0
	for _, n in pairs(buckets or {}) do total = total + n end
	if total == 0 then return end

	rows[#rows + 1] = { kind = HEADER, text = L["STATS_RETENTION"] }
	for _, bucket in ipairs(GK.Stats.RetentionBuckets()) do
		local n = buckets[bucket.key] or 0
		if n > 0 then
			rows[#rows + 1] = { kind = ROW,
				-- The edge is named in the label because the edge MOVES now.
				-- "Left within a day" beside a threshold the player set to
				-- three would be the view quietly lying about its own axis.
				left = format(L["RETENTION_" .. string.upper(bucket.key)],
					StatsView.Window(bucket.days)),
				right = tostring(n) }
		end
	end
	rows[#rows + 1] = { kind = BLANK }
end

local function Contacts(rows)
	local summary = GK.Ledger.Summary()
	if not summary then return end

	rows[#rows + 1] = { kind = HEADER, text = L["STATS_CONTACTS"] }
	rows[#rows + 1] = { kind = ROW, left = L["STATS_KNOWN"],
		right = tostring(summary.total) }
	rows[#rows + 1] = { kind = ROW, left = L["STATS_INVITED"],
		right = tostring(summary.invited) }
	rows[#rows + 1] = { kind = ROW, left = L["STATS_JOINED"],
		right = tostring(summary.joined) }
	if summary.left > 0 then
		rows[#rows + 1] = { kind = ROW, left = L["STATS_LEFT"],
			right = tostring(summary.left) }
	end

	-- Sweep position belongs here rather than in the header: it answers "where
	-- should I spend my clicks" more directly than any rate does.
	local progress = GK.Scheduler.Progress()
	rows[#rows + 1] = { kind = ROW,
		left = L["STATS_SWEEP"],
		right = format(L["STATS_SWEEP_VALUE"], progress.cycles,
			math.floor(progress.fraction * 100)) }

	-- What the splitting did (2026-11-28): the last finished sweep's ranges
	-- split, slices seen through and slices still too crowded, so "until there
	-- are no more left" is something Results can show rather than assert.
	local drained = progress.last
	if drained and (drained.splits + drained.drained + drained.saturated) > 0 then
		rows[#rows + 1] = { kind = ROW,
			left = L["STATS_DRAIN"],
			right = format(L["STATS_DRAIN_VALUE"], drained.splits, drained.drained, drained.saturated) }
	end

	-- Reported next to the coverage figure, because it is the caveat ON that
	-- figure. A group that filled the result cap was visited but not seen
	-- through, and "100% covered" beside a silent count of saturated groups
	-- would be the most misleading pair of numbers in the addon.
	if (progress.saturated or 0) > 0 then
		rows[#rows + 1] = { kind = ROW,
			left = L["STATS_SATURATED"],
			right = tostring(progress.saturated) }
		rows[#rows + 1] = { kind = NOTE, text = L["STATS_SATURATED_NOTE"] }
	end
end

-- ---------------------------------------------------------------------------
-- Assembly
-- ---------------------------------------------------------------------------

--- Every row the stats view should draw, in order.
---
--- Returns plain data rather than touching widgets, so what the player is told
--- can be asserted without a running client.
function StatsView.Rows()
	local rows = {}
	Overview(rows)
	Templates(rows)
	Sources(rows)
	Groups(rows)
	Retention(rows)
	Contacts(rows)
	return rows
end

StatsView.HEADER, StatsView.ROW = HEADER, ROW
StatsView.NOTE, StatsView.BLANK = NOTE, BLANK
