## 0.15.2: no more steady stutter from GuildKeeper, and /gkeeper perf to measure it

### New features

- **You can measure what GuildKeeper costs your game.** Type /gkeeper perf, play as you were for a few minutes, then type /gkeeper perf again: it prints how much time GuildKeeper spent and where. Send those lines to an officer if the game still stutters. /gkeeper perf off stops it.

### Bug fixes

- **GuildKeeper made the game stutter the whole time it was on.** In a big guild the game tells every addon about changes to the guild roster all evening, and each time GuildKeeper checked every member against the list of removed people again, and worked out the roster bar again. On a 900-member guild that was a few milliseconds every time, and a burst of updates did it over and over. Now it checks only names it has not checked before, once per burst, and the roster bar at most every ten seconds.
- **The shared contacts could hold up a single frame for a tenth of a second.** When a guildmate's recruiting contacts arrived, GuildKeeper went through all the shared contacts again a second later, every time, and copied them in one go. Now it does that at most every fifteen seconds and spreads the copy over many frames.
