select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Sources/GuildFinder.lua" -- stamp
-- GuildFinder.lua
-- Layer: source. People who applied to the guild.
--
-- The inverse of every other source: these players came to us. That makes
-- them the highest-intent leads the addon will ever see, and it also makes
-- them the easiest to waste -- they sit in a Blizzard panel nobody opens and
-- go stale.
--
-- The API split was verified before this file was written, and it is the same
-- one as everywhere else (Guides/AddonDevelopment.md §1e):
--
--   OPEN        RequestApplicantList, ReturnClubApplicantList,
--               ReturnPendingClubApplicantList -- read freely
--   RESTRICTED  RespondToApplicant -- accept or decline
--
-- So surfacing applicants is unconditionally safe. Responding is routed
-- through a button press like every other write in this addon, and reports
-- its own failure rather than appearing to have worked. G-10 records that
-- HasRestrictions marks both "hardware-event gated" and "closed outright"
-- elsewhere in the same documentation, and nothing distinguishes them short
-- of a live click.

local _, GK = ...
local L = GK.L

local Finder = GK.NewModule("GuildFinder", "recruiting")

local seen = {}
local applicants = {}

-- ---------------------------------------------------------------------------
-- Identity
-- ---------------------------------------------------------------------------

local function GuildClubId()
	local id = GK.API.GetGuildClubId()
	return id
end

local function RequestType()
	-- Enum table rather than a literal, so a renumbering in a future patch
	-- does not silently request the wrong list.
	local enum = _G.Enum and _G.Enum.ClubFinderRequestType
	return enum and enum.Guild or 1
end

--- Whether an application still waits for an answer. The client's list keeps the others too, each with its status
--- (Enum.PlayerClubRequestStatus: approved, declined, joined, joined another, canceled), and its own window writes that
--- beside the name (ClubFinderApplicantList.lua). A client that gives no status: waiting.
local function IsWaiting(status)
	local enum = _G.Enum and _G.Enum.PlayerClubRequestStatus
	return status == nil or status == (enum and enum.None or 0) or status == (enum and enum.Pending or 1)
end

-- ---------------------------------------------------------------------------
-- Reading
-- ---------------------------------------------------------------------------

--- Converts one ClubFinderApplicantInfo into a candidate.
local function ToCandidate(info)
	if type(info) ~= "table" or not info.name or info.name == "" then return nil end

	local name, realm = GK.SplitFullName(info.name)

	-- classID is a numeric class index; the token is what gets persisted and
	-- the localized name is display only, exactly as in Scheduler/Groups.lua.
	local classToken, className
	if info.classID then
		className, classToken = GK.API.GetClassInfo(info.classID)
	end

	return {
		name = name,
		realm = realm,
		fullName = GK.TargetName(name, realm) or info.name,
		guid = info.playerGUID,
		level = info.level,
		classToken = classToken,
		className = className,
		itemLevel = info.ilvl,
		-- What they actually wrote. This is the context a cold /who hit never
		-- has, and it is what makes a personal reply possible instead of a
		-- template.
		message = info.message,
		clubFinderGUID = info.clubFinderGUID,
		playerGUID = info.playerGUID,
		source = "guildfinder",
	}
end

--- An application that no longer waits (withdrawn, answered elsewhere, joined another guild): its row leaves the queue,
--- unless the person is there for another reason, and a later application of theirs is announced again.
local function Settle(candidate)
	local id = candidate.playerGUID or candidate.fullName
	if id then seen[id] = nil end
	local key = GK.Ledger.ResolveKey(candidate.guid, candidate.name, candidate.realm)
	local row = key and GK.Queue.Get(key)
	if row and row.source == "guildfinder" then return GK.Queue.Remove(key) end
	return false
end

--- Reads the applicant list and surfaces anyone new.
---
--- Reading is free, so this may be called on any event without weighing the
--- cost. Only genuinely new applicants become leads: re-announcing the same
--- person on every list refresh would make the interrupt worthless.
function Finder.Refresh()
	local clubId = GuildClubId()
	if not clubId then return 0 end

	local list = GK.API.ReturnClubApplicantList(clubId)
	if type(list) ~= "table" then return 0 end

	applicants = {}
	local fresh, settled = 0, false

	for i = 1, #list do
		local candidate = ToCandidate(list[i])
		if candidate and not IsWaiting(list[i].requestStatus) then
			settled = Settle(candidate) or settled
		elseif candidate then
			applicants[#applicants + 1] = candidate

			local id = candidate.playerGUID or candidate.fullName
			if id and not seen[id] then
				seen[id] = true
				fresh = fresh + 1
				GK.Controller.Lead(candidate)
			end
		end
	end
	if settled then GK.Controller.Notify() end

	return fresh
end

--- The current applicant list, for the UI.
function Finder.Applicants()
	return applicants
end

--- Asks the server for a fresh list. Unrestricted, but it is a server round
--- trip rather than a local read, so it is not called on every redraw.
function Finder.Request()
	if not GuildClubId() then return false end
	GK.API.RequestApplicantList(RequestType())
	return true
end

-- ---------------------------------------------------------------------------
-- Responding
-- ---------------------------------------------------------------------------

--- Accepts or declines an applicant.
---
--- MUST be called from a hardware event -- RespondToApplicant carries
--- HasRestrictions. Returns false plus a reason when it cannot even be
--- attempted, so the UI can say why rather than appearing to have acted.
function Finder.Respond(candidate, accept)
	if not candidate then return false, L["GF_NO_APPLICANT"] end
	if not candidate.clubFinderGUID or not candidate.playerGUID then
		return false, L["GF_STALE"]
	end

	-- The rank, not the auto-invite setting: they applied, and accepting an
	-- application is not the act that toggle governs. See CanAcceptApplicant.
	if accept and not GK.Permissions.CanAcceptApplicant() then
		return false, L["STATE_NO_INVITE_PERMISSION"]
	end

	-- Removed from the guild (2026-12-04, Data/Departures.lua): refused here, in words, with the row kept, rather than
	-- reaching the last-word guard on the client's call and being reported as done.
	if accept and GK.Departures then
		local why, rec = GK.Departures.Blocks(candidate.fullName or candidate.name, nil, nil, "accept")
		if why == "kicked" and rec then
			return false, format(L["DEPART_REFUSED"], rec.name, rec.at and date("%Y-%m-%d", rec.at) or "?", rec.name)
		end
	end

	GK.API.RespondToApplicant(
		candidate.clubFinderGUID,
		candidate.playerGUID,
		accept and true or false,
		RequestType(),
		candidate.fullName or candidate.name,
		false,   -- forceAccept: never. Overriding the guild's own settings is
		         -- not something an addon should do on the player's behalf.
		false)   -- reported

	-- Consumed from the queue either way. Whether the server honoured the call
	-- is not observable here (G-10), and leaving the applicant queued would
	-- block every later press if it did not.
	-- The key is looked up when the record has none: the typed commands read the list again, and that new record of
	-- a queued applicant never went through the queue, so a declined person used to stay in it.
	local key = candidate.key or GK.Ledger.ResolveKey(candidate.guid, candidate.name, candidate.realm)
	if key then GK.Queue.Remove(key) end

	local id = candidate.playerGUID or candidate.fullName
	if id then seen[id] = true end

	-- Notify, NOT onChanged. That field is a compatibility hook for an external
	-- consumer and nothing sets it, so this line did nothing at all -- a Guild Finder response
	-- left every surface showing the state from before it. It is the exact bug
	-- the listener list replaced a single callback to fix, surviving at the two
	-- call sites that were never converted.
	GK.Controller.Notify()
	return true
end

function Finder.Accept(candidate)
	return Finder.Respond(candidate, true)
end

function Finder.Decline(candidate)
	return Finder.Respond(candidate, false)
end

-- ---------------------------------------------------------------------------
-- Lifecycle
-- ---------------------------------------------------------------------------

function Finder:OnEnable()
	if not GK.API.GetGuildClubId then return end

	local function OnUpdate()
		Finder.Refresh()
	end

	GK.On("CLUB_FINDER_RECRUITS_UPDATED", OnUpdate)
	GK.On("CLUB_FINDER_RECRUIT_LIST_CHANGED", OnUpdate)
	GK.On("CLUB_FINDER_APPLICATIONS_UPDATED", OnUpdate)

	-- Ask once at login. Applicants accumulate while the player is offline,
	-- and the whole point of this source is that they are currently going
	-- unnoticed in a panel nobody opens.
	GK.After(6, function()
		Finder.Request()
	end)
end
