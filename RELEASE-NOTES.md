## 0.15.1: less work for GuildKeeper's guild sync, and the search button follows your level bands

### Bug fixes

- **GuildKeeper's guild sync did more work than it needed to each time a guildmate's update arrived.** With the guild's shared recruiting contacts now in the tens of thousands, every new contact made your GuildKeeper sort through all of them again in a single frame, which could show as a hitch. Now it only looks at what changed.
- **The search button lagged behind the level bands.** After switching a level band on or off, the Searching page showed the new next search while the bar's button still showed the old one until the next search. Now the button changes at once.
