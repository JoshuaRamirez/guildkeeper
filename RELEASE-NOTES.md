## 0.15.15: the Remove, Promote and Demote pages do much less work at each roster update in GuildKeeper

### Bug fixes

- **With the Remove page open, every guild roster update made GuildKeeper read the kick exceptions again for each of the 900 members.** The page works its list out again at each roster update, and for each member it asked whether that member is on the kick exceptions. Each answer re-read the exceptions from their file, the roster setup and the saved list, so a guild of 900 members meant 900 reads of the same lists at every update, one call paused the game for about 70 milliseconds in testing, and about 70 MB of rubbish was left for the game to clear in a minute. The lists are now read once for the whole page, so the same redraw takes about a third of the time and leaves about a quarter of the rubbish. The same saving applies to "Tick the marked".

### Known issues

- The Promote and Demote pages still take several milliseconds at each roster update in a guild of 900 members; further work is planned.
- If the game still slows down, type /gkeeper perf, play a few minutes, type it again and send what it prints to an officer.
