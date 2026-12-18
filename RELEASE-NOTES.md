## 0.15.9: lighter removals hello in GuildKeeper

### Bug fixes

- **Each hello about removed members from a guildmate's GuildKeeper made GuildKeeper work out the key of every name on the kick-exceptions list again.** The hello is answered by comparing one number, but GuildKeeper also counted which removals block now, which needs a key for every name on the list, and then discarded that count. It now reads only the number the hello needs. In a test with a 900-member roster and three sync messages a second, the name keys worked out in a minute went from 1,020 to 0, and the share of the minute went from about 10.5 milliseconds at best to about 8.2.

### Known issues

- If the game still slows down, type /gkeeper perf, play a few minutes, type it again and send what it prints to an officer.
