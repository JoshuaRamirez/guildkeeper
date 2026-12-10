## 0.12.0: everyone gets a plain number in the guild; joins in the same hour ordered by your welcome or their first guild message

### New features

- **One plain number for every member.** The # column on the Remove, Promote, Demote, Standings and Exceptions tabs no longer marks any place with "~". Every member has a single number in the order they joined, #1 being the longest in the guild.
- **Joins known only to the hour are put in order.** The guild event log only says which hour some people joined. Those people are now ordered by the time you welcomed them in guild chat, which comes moments after they join, or failing that by the first time each said something in guild chat. Anyone with neither is placed at random among them. The random place is the same every time, so numbers don't change when you reload.
- **The hover says how each number was set:** by the member's join time, by your welcome, by their first message in guild chat, or at random.
- **GuildKeeper remembers when you welcomed each member and each member's first guild message,** from the guild chat it already records and from every new line.

### Also in this release

This release also carries 0.11.0 (and the 0.10.4 it carried), which did not reach CurseForge on its own:

#### New features

- **The Sync log is on from the start.** It used to record only after you typed `/gk sync log on` and reloaded, so the first time the guild sync went wrong nothing was written down. Now it records from your first login after updating. If something about the sync looks wrong, open it with `/gk sync log`, press **Copy**, and paste it to your guild master. It keeps only the latest 300 lines (the newest 100 are kept over a /reload), and it pauses in combat, battlegrounds and arenas. If you would rather not have it, `/gk sync log off` turns it off and it stays off.

#### Also in this release

This release also carries 0.10.4, which did not reach CurseForge on its own:

#### Bug fixes

- **An officer's pushed settings could change who is trusted.** The guild sync lets every rank push settings down to the ranks below it, and those settings included the trusted ranks: the ranks whose join dates, watch list and kick marks the rest of the guild believes. An officer's push could therefore widen that circle for everyone below them. Now only the guild master's push sets the trusted ranks. An officer's push leaves them out, a push from anyone else that still carries them (an older GuildKeeper) has them dropped, and the drop shows in the Sync log with the sender's name. On the Sync page, below the guild master, the Roster rows say "Trusted ranks: set by the guild master."
- **The guild master was told settings go "to officers".** They go to every lower rank, and the message now says so. The "too large to push" line no longer says to give officers a setup string.
