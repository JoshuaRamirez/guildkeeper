## 0.15.3: no more slowdown from GuildKeeper at the auction house and on flight paths

### New features

- **The Candidate Queue can be sorted by Status and by Age.** Click either column heading in the recruiter's Candidate Queue.

### Bug fixes

- **The recruiter windows jumped back to the top when a message arrived.** They now stay where you scrolled to.

- **The game slowed down at the auction house and on flight paths while GuildKeeper was on.** Every line spoken in the trade and general channels (tens a second at the auction house) was checked name by name against the list of removed people. Now the list is indexed and each name is checked once, so the same minute of auction house costs GuildKeeper a fraction of what it did.
- **A person added to the removed list by a guildmate's sync was not checked against the roster until the next restart.** Now the roster is checked again as soon as the entry arrives.

### Known issues

- If the game still slows down, type /gkeeper perf, play a few minutes, type it again and send what it prints to an officer.
