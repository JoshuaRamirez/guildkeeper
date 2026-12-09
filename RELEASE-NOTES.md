## 0.5.2: no more "script ran too long" from the sync, and no sync work in combat or PvP

### Bug fixes

- **The game stopped GuildKeeper with "script ran too long", even mid-fight.** An officer who had whispered tens of thousands of recruits saw the error from Core/Share.lua while playing, because GuildKeeper compared every shared contact with the guild's copy in a single moment. That work is now done a little at a time, a few milliseconds per frame, and contacts that have not changed are not checked again.
- **Guild sync no longer works while you are fighting.** In combat, in a battleground or in an arena, GuildKeeper's sync now waits: it checks nothing, sends no catch-up messages, and holds what guildmates send. It carries on by itself when combat ends or when you leave the battleground or arena.
