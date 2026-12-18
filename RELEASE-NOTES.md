## 0.15.4: lighter guild roster updates in GuildKeeper

### Bug fixes

- **GuildKeeper did needless work every time the guild roster updated.** In a big guild the game sends a roster update every few seconds all evening (a member changing zone is enough), and each time GuildKeeper worked out the key of every member again, hundreds of them, although nobody had joined or left. It now does that only when somebody joined or left. In a test with a 900-member roster, the part of the update that does this went from 1.5 milliseconds an update to 0.08 milliseconds, and 43.7 milliseconds of a minute to 2.4.

### Known issues

- If the game still slows down, type /gkeeper perf, play a few minutes, type it again and send what it prints to an officer.
