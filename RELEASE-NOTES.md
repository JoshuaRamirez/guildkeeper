## 0.15.28: a kick queue and a kick log, and no more Error loading messages at login

### New features

- **An officer can now keep a queue of members to remove and work through it one press at a time.** With GuildKeeper Kicker installed, the Remove page of the Roster window has two new tabs, Kick Queue and Kick Log. The queue lists the members waiting to be removed, first in, first out, each with who queued them, when and why. Type /gkeeper kickqueue (or /gk kq) to open it.
- **A name can be queued in three ways.** Type it in the box on the Kick Queue tab, with a reason if you wish, and press Add; right-click a row on the Members tab, or a member in the game's own guild roster, and choose Add to kick queue; or type /gk kq Name -- reason. A member kept by a kick exception cannot be queued. Anyone with the Kicker installed can queue names; only a rank that the guild allows to remove members can remove them.
- **One button removes the next member in the queue.** Each press of the long Kick next button removes one member: the first in the queue that your guild rank may remove. Skip moves the first name to the back, and Remove gone drops names that are no longer in the guild.
- **The Kick Log records each completed removal.** When a queued member has left the guild roster, the log records who was removed, by whom, when and why, newest first. /gk kq list and /gk kq log print the queue and the recent removals in chat.

### Bug fixes

- **At login the game could show an "Error loading" message for two GuildKeeper files, WatchListSeed.lua and DiscordClaimsSeed.lua.** The addon's file list named the two files and the download did not contain them. Now the file list no longer names them, so the messages no longer appear. Nothing else changes.

### Known issues

- If the game still slows down, type /gkeeper perf, play a few minutes, type it again and send what it prints to an officer.
