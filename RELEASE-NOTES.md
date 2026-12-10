## 0.12.2: level bands work on a fresh install, and stay your own

### Changes

- **Level bands work the moment GuildKeeper is installed.** A new install used to search the whole level range as one block until someone set up bands. Now it comes with a standard set: one band for each level, from 1 to the level cap, every band switched on and "Use level bands" ticked, so the search goes level by level with no commands and nothing pushed to it. Options > AddOns > GuildKeeper > Searching shows them, ready to change.
- **Your level bands are your own.** A settings push, the guild master's included, no longer changes anyone's level bands, their "Use level bands" box or their Make bands pattern. If you have set up bands of your own, they are kept exactly as they are. If you never did, you get the standard set once. A guildmate on an older GuildKeeper may still send bands in a push; yours are left alone, and the Sync log page says it ignored them and from whom.

### Also in this release

This release also carries 0.12.1, which has not reached CurseForge on its own:

#### Bug fixes

- **Two greeters could announce different numbers for the same newcomer.** Each GuildKeeper counted the joins it had seen itself, so a greeter who installed later counted differently. Now every greeter announces the guild master's number. While the guild master is offline, greeters work it out from the shared roster the same way, and switch to his number once his GuildKeeper has counted the newcomer.
- **Taking back a pushed setting did not give anyone their own back.** When a guild master or officer unticked Push, or was demoted below you, the settings you had taken from them stayed. Now each one goes back to what you had before, or to the standard setting if you never set it. A setting you changed yourself after taking the push stays as you set it.
- **The kick exception and removal sync kept working in combat.** It now waits until combat, a battleground or an arena is over, like the rest of the guild sync.
- **A guildmate of any rank could take over a greeting.** Any GuildKeeper's message could claim a newcomer or mark a greeting done. Now, while an officer's GuildKeeper is online, only officers' messages count, and only about someone who has just joined.
- **Recruiters' and greeters' messages did not say which guild they were for.** They now carry the guild and a version, and messages for another guild or another version are dropped and written in the Sync log. Messages from guildmates on an older GuildKeeper are still taken for this version, and each is written in the Sync log.
- **A pushed recruiter or greeter setup could replace the settings of a GuildKeeper with years of its own contacts.** A pasted setup was already refused there; a pushed one now is too.
- **An officer outside the trusted ranks could edit kick exceptions and rules that never reached anyone else.** Editing them now needs both the right to remove members and a trusted rank, so every change reaches the guild.
- **/gk diag hid the guild sync's dropped messages when the Kicker and Promoter were off.** It now shows them whatever is switched on.
