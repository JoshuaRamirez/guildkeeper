## 0.15.19: the Promote page takes less time at each roster update in GuildKeeper

### Bug fixes

- **With the Promote page open, every guild roster update made GuildKeeper work out each member's next promotion rule up to three times.** The "Next rank" column worked it out for the short text, again for a member who was due, and the page worked it out a third time for the full text shown when you hover over the row. It now works the rule out once for each member and uses the result for both texts, so that part of the redraw takes about 40 percent less time (about 3 ms to 1.7 ms in testing), with the same words.

### Known issues

- The Promote and Remove pages still take several milliseconds at each roster update in a guild of 900 members; further work is planned.
- If the game still slows down, type /gkeeper perf, play a few minutes, type it again and send what it prints to an officer.
