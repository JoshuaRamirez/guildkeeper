## 0.15.7: lighter watch list check in GuildKeeper

### Bug fixes

- **GuildKeeper built and sorted a list of every member each time it checked the watch list against the roster.** The check runs after each guild roster update, and in a big guild it made GuildKeeper put hundreds of members in order just to look at names it had nearly all checked already. It now reads the roster directly and puts in order only the few people who match. In a test with a 900-member roster and a roster update every two seconds, this check's share of a minute went from 7.2 milliseconds to 0.4 milliseconds.

### Known issues

- If the game still slows down, type /gkeeper perf, play a few minutes, type it again and send what it prints to an officer.
