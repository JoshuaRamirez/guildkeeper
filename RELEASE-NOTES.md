## 0.5.0: the guild master's settings go to officers automatically

### New features

- **A guild master's settings now reach officers without ticking anything.** On the guild master's own copy, every Push box on the Sync page (Options > AddOns > GuildKeeper > Sync) starts ticked, so recruiting, searching, welcoming, roster, remove, promote, demote, message of the day, trim limits and the role setups go to every lower rank whose Take box is ticked. Untick a box to keep that one to yourself. Every other rank still pushes only what it ticks. The first time the guild master logs in after the update, chat says: "Your settings now go to officers automatically: /gk sync to choose."
- **The Sync page says what happened to each push.** Under each setting you push, a line says when it was last sent and who took it, for example "Pushed 2026-12-07 01:30; taken by 2: Bob, Mira." A guildmate's copy tells yours when it takes a push.

### Known issues

- **An officer who logs in while the guild master is offline gets the guild master's settings only once the guild master is online.** Another officer can carry them, but they are held until the guild master confirms them, so nobody can pass off their own settings as the guild master's.
- **The recruiter's message pools are too large to push** (about 12,300 bytes; a push may be at most 12,000). The Sync page says so on that row. Give officers a setup string for them instead, as before.
- **A push never carries name lists.** The remove, promote and demote lists, kick exceptions, and helper mode still go by setup string only.
