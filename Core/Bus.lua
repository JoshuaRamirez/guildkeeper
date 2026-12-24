select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Core/Bus.lua" -- stamp
-- Bus.lua
-- Layer: infrastructure. The suite's one message bus: a part tells the others something happened by
-- publishing a TOPIC, and any part that cares subscribes to it. The publisher does not know who listens
-- and a subscriber does not know who publishes, so the core never has to name a part that may be absent
-- (suite plan 1.3.3; design section 3).
--
-- THE WRITTEN LIST OF TOPICS. Every topic the core itself publishes is listed in Bus.TOPICS below, with what
-- it carries. A topic a member publishes for its own parts is its own business and needs no line here;
-- nothing in the core may publish a topic that is not listed (Tests/members.lua holds the list to that).
--
-- Moved here from two private lists: UI/Controller.lua's list of redraw surfaces (Controller.Subscribe and
-- Controller.Notify stay as aliases of the "changed" topic) and Core/Members.lua's private topic registry
-- (Members.Subscribe, Unsubscribe and Publish now front this bus).

local ADDON, GK = ...
local L = GK.L

local Bus = {}
GK.Bus = Bus

--- The core's topics: name -> { carries = what the arguments are, once = true when a listener that raises
--- is reported only the first time (a surface redrawn on a timer would say it every second) }.
Bus.TOPICS = {
	changed = { carries = "nothing: some state a surface shows changed, redraw", once = true },
	module = { carries = "member name, on: a member was switched on (true) or off (false)" },
	joined = { carries = "full name, time, grade: the census saw a person for the first time (grade is known when GuildKeeper invited them, observed otherwise)" },
	listing = { carries = "entry: a person was just put on the watch list (the new entry), so a part that queues people can drop them" },
	exceptions = { carries = "record, source: a timed kick exception was added, changed or removed (source \"local\" when made on this GuildKeeper, \"net\" when a guildmate's came in), so the sync can send it on (3.1.0-build.6)" },
	sync = { carries = "what, id: the courier sync's catalog grew (\"topic\" or \"feature\", Core/SyncCatalog.lua), so the Sync screen redraws its rows (3.2.0)" },
	departures = { carries = "record, source: a removal was filed, changed or cleared (source \"local\" when made on this GuildKeeper, \"share\" or \"net\" when it came from a setup or a guildmate), or a departure was filed or forgotten (record or nil, source \"quit\"), so the queue can drop the person and the sync send it on (2026-12-04, Data/Departures.lua)" },
	bankline = { carries = "record: a line of the guild bank's logs (a deposit, a withdrawal, a move) was recorded for the first time (2026-12-23, Tracking/GoldLedger.lua), so the stock lists know what has arrived" },
	helped = { carries = "act, name, helper: a guild helper's results taken in on the guild lead's GuildKeeper (removed, promoted, demoted), so the part that keeps the lists can follow (3.0.0)" },
}

local listeners = {}      -- topic -> list of functions, in subscription order
local reported = {}       -- function -> true once its raise was said (topics with `once`)

--- Adds `fn` to a topic's listeners and returns it. A topic that is not a non-empty string, or a listener
--- that is not a function, is refused (returns nil).
function Bus.Subscribe(topic, fn)
	if type(topic) ~= "string" or topic == "" or type(fn) ~= "function" then return nil end
	local list = listeners[topic]
	if not list then list = {}; listeners[topic] = list end
	list[#list + 1] = fn
	return fn
end

--- Removes a listener from a topic (every copy of it).
function Bus.Unsubscribe(topic, fn)
	local list = listeners[topic]
	if not list then return end
	for i = #list, 1, -1 do
		if list[i] == fn then table.remove(list, i) end
	end
end

--- Calls every listener of a topic, in order, each under pcall, over a copy of the list (a listener added
--- while publishing waits for the next publish). A listener that raises is said and the others still run.
function Bus.Publish(topic, ...)
	local list = listeners[topic]
	if not list then return end
	local snapshot = {}
	for i = 1, #list do snapshot[i] = list[i] end
	local once = Bus.TOPICS[topic] and Bus.TOPICS[topic].once
	for i = 1, #snapshot do
		local fn = snapshot[i]
		local ok, err = pcall(fn, ...)
		if not ok then
			if not once then
				GK.Warn(L["ERR_HANDLER"], tostring(topic), tostring(err))
			elseif not reported[fn] then
				-- said once per listener, not swallowed: a surface that stops redrawing looks exactly like
				-- one that is out of sync, and it is said once because "changed" can fire every second
				reported[fn] = true
				GK.Warn(L["ERR_SURFACE"], tostring(err))
			end
		end
	end
end

--- Tells every surface to redraw: the `changed` topic. What the core and the members call instead of
--- Recruiting's Controller.Notify, so a redraw does not depend on Recruiting being installed (3.0.0).
function Bus.Changed()
	Bus.Publish("changed")
end

--- How many listeners a topic has (for tests and the suite page).
function Bus.Count(topic)
	local list = listeners[topic]
	return list and #list or 0
end

--- Whether the core lists this topic.
function Bus.Known(topic)
	return Bus.TOPICS[topic] ~= nil
end
