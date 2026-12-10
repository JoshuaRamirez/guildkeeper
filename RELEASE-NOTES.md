## 0.12.3: every guild sync message passes the same four checks

### Changes

- **One set of checks for every message from another GuildKeeper.** Whatever another player's GuildKeeper sends the guild sync now passes the same four checks, in the same order: that it is for your guild, that it speaks your version, that the sender's rank may say it, and then it waits until combat, a battleground or an arena is over. Before, a message meant for another guild or another version waited out your combat first and was only dropped afterwards; now it is dropped at once and written in the Sync log.
- **The add-on's own file now says the release's version.** It said 3.2.0, an old internal number, on copies run straight from the source; it now says the same version as the release.

