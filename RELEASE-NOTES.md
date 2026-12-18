## 0.15.16: the Remove, Promote and Demote pages work faster at each roster update in GuildKeeper

### Bug fixes

- **With the Remove, Promote or Demote page open, every guild roster update made GuildKeeper work out every member's place in the guild again.** The "#" column is each member's number in join order; for each update GuildKeeper worked all 900 out from scratch, about 4 milliseconds and 300 KB of rubbish each time in testing, although nobody had joined or left. It now keeps the numbers and works them out again only when a join date, a grade, a first message, the event log's order or the list of members changes, so the same page redraw takes about a third to a half of the time and gives the same numbers.

### Known issues

- The Promote and Demote pages still take a few milliseconds at each roster update in a guild of 900 members; further work is planned.
- If the game still slows down, type /gkeeper perf, play a few minutes, type it again and send what it prints to an officer.
