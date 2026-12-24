select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Pipeline/Permissions.lua" -- stamp
-- Permissions.lua
-- Layer: pipeline. What the player is currently allowed to do.
--
-- REQUIREMENTS §11b: every degraded state must name its cause rather than
-- look broken, and invite permission is checked AT LOGIN and again ON RANK
-- CHANGE rather than discovered on a failed invite. That ordering is the
-- whole point -- knowing in advance is what lets the button say "whisper"
-- instead of saying "invite" and then quietly failing.
--
-- Three states, and they are not a severity scale:
--
--   NO_GUILD      nothing to recruit for. Everything is disabled.
--   WHISPER_ONLY  can find and pitch, cannot invite. Still useful: names can
--                 be handed to an officer.
--   FULL          everything available.

local _, GK = ...
local L = GK.L

local Permissions = GK.NewModule("Permissions", "recruiting")

local NO_GUILD, WHISPER_ONLY, FULL = "NO_GUILD", "WHISPER_ONLY", "FULL"
Permissions.NO_GUILD = NO_GUILD
Permissions.WHISPER_ONLY = WHISPER_ONLY
Permissions.FULL = FULL

local state = nil

--- Recomputes from the client. Cheap enough to call on any event that could
--- plausibly have changed it.
function Permissions.Evaluate()
	if not GK.API.IsInGuild() then return NO_GUILD end
	if not GK.API.CanGuildInvite() then return WHISPER_ONLY end
	return FULL
end

function Permissions.State()
	return state or Permissions.Evaluate()
end

function Permissions.CanWhisper()
	return Permissions.State() ~= NO_GUILD
		and GK.Config.Get("pipeline.whisperEnabled")
end

--- Whether an invite may be sent to this candidate.
---
--- `inviteOnReply` is the reason this takes an argument. Someone who whispered
--- back has asked to be invited, and gating that behind the general
--- auto-invite toggle would mean a player running the safe whisper-only
--- default cannot invite the people who said yes -- which is the one case
--- where inviting is unambiguously wanted.
function Permissions.CanInvite(candidate)
	-- Never on Forever (2.5.11, Core/Compat.lua GK.InvitesOffered), whatever an
	-- older version saved for the invite settings.
	if not GK.InvitesOffered() then return false end
	if Permissions.State() ~= FULL then return false end
	-- "Send guild invites" is the one setting he had taken out on Forever
	-- (2.5.15): there it reads as off whatever an older version saved, so the
	-- big button never turns into an invite. Replies still get one below.
	if GK.Config.Get("pipeline.inviteEnabled") and GK.InviteSettingOffered() then return true end

	if candidate and candidate.source == "reply"
		and GK.Config.Get("pipeline.inviteOnReply") then
		return true
	end

	return false
end

--- Whether an applicant to the guild may be accepted or declined.
---
--- THE RANK, not the auto-invite setting. The reasoning is the one stated just
--- above for `inviteOnReply`, and it applies here more strongly: someone who
--- replied to a whisper has asked to be invited, and someone who filed a Guild
--- Finder application has asked more formally still. Gating that behind the
--- general auto-invite toggle meant a player on the safe default -- which is
--- the DEFAULT, invites off -- could never accept an applicant at all, and
--- `/gkeeper accept` simply reported a permission error forever.
---
--- Responding to a request is not the same act as approaching a stranger, and
--- the setting that governs the second should not govern the first.
function Permissions.CanAcceptApplicant()
	return Permissions.CanRespond()
end

--- Whether the player may act on somebody they have already decided about:
--- an applicant to accept, a name they typed themselves.
---
--- THE RANK AND NOTHING ELSE, for the reason set out just above. It is written
--- once and delegated to rather than repeated, because the two callers are the
--- same judgement -- and a rule stated twice is a rule that gets changed once.
function Permissions.CanRespond()
	return Permissions.State() == FULL
end

--- Why the addon is doing less than the player asked for, or nil when it
--- isn't. The UI shows this; it is not an error and should not read as one.
function Permissions.Explain()
	local current = Permissions.State()
	if current == NO_GUILD then return L["STATE_NO_GUILD"] end
	if current == WHISPER_ONLY and GK.InviteSettingOffered()
		and GK.Config.Get("pipeline.inviteEnabled") then
		return L["STATE_NO_INVITE_PERMISSION"]
	end
	return nil
end

--- Re-evaluates and announces only transitions.
---
--- Announcing the state itself would print on every roster update, which
--- during a recruiting session is constant. Only a change is news.
local function Refresh(announce)
	local previous = state
	state = Permissions.Evaluate()
	if previous == state then return end
	-- what the big button offers follows the rank at once, not at the next press or whisper
	if previous ~= nil then GK.Bus.Changed() end

	if not announce then return end

	if state == NO_GUILD then
		GK.Warn(L["STATE_NO_GUILD"])
	elseif not GK.InvitesOffered() then
		-- Forever (2.5.11): the rank's invite right is not news, because the
		-- addon offers no invite to gain or lose.
		return
	elseif state == WHISPER_ONLY and previous == FULL then
		GK.Warn(L["STATE_INVITE_PERMISSION_LOST"])
	elseif state == FULL and previous == WHISPER_ONLY then
		GK.Print(L["STATE_INVITE_PERMISSION_GAINED"])
	elseif state == WHISPER_ONLY and previous == nil then
		GK.Warn(L["STATE_NO_INVITE_PERMISSION"])
	end
end

Permissions.Refresh = Refresh

function Permissions:OnEnable()
	Refresh(true)

	-- Rank changes arrive as roster updates. GUILD_RANKS_UPDATE is the direct
	-- signal but does not fire in every case that matters, so both are
	-- watched and Refresh is cheap and idempotent.
	GK.On("GUILD_ROSTER_UPDATE", function() Refresh(true) end)
	GK.On("GUILD_RANKS_UPDATE", function() Refresh(true) end)
	GK.On("PLAYER_GUILD_UPDATE", function() Refresh(true) end)
end
