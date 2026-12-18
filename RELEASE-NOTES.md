## 0.15.17: the Remove and Promote pages take less time at each roster update in GuildKeeper

### Bug fixes

- **With the Remove or Promote page open, every guild roster update made GuildKeeper put all the current members in join order again.** The page checks its list against the rules at each update, and that started by sorting all 900 members, about 9,000 comparisons and roughly 1 millisecond and 160 KB of rubbish each time in testing, although no join date or place had changed. It now keeps the order and sorts again only when a join date, a first sighting, the event log's place, a name or the list of members changes, so the same page redraw takes about a sixth less time and gives the same list.

### Known issues

- The Remove and Promote pages still take several milliseconds at each roster update in a guild of 900 members, mostly for checking the rules against every member; further work is planned.
- If the game still slows down, type /gkeeper perf, play a few minutes, type it again and send what it prints to an officer.
