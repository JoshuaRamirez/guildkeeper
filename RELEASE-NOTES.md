## 0.15.13: the guild census leaves less behind at each roster update in GuildKeeper

### Bug fixes

- **Each time the game sent the guild roster, GuildKeeper built a new list of every member's name only to see who had left.** For a guild of 900 members that was about 24 KB of rubbish at every roster update, which the game then had to clear away, a little more than a megabyte a minute when the roster updates every two seconds. The list is now kept between updates, so almost nothing is left behind, and the census reads the roster in about 40 percent less time.

### Known issues

- If the game still slows down, type /gkeeper perf, play a few minutes, type it again and send what it prints to an officer.
