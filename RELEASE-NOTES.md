## 0.15.25: the once-a-minute check of who is ready costs GuildKeeper less

### Bug fixes

- **Once a minute GuildKeeper works out who is ready to be promoted, demoted or removed, and for every member it also worked out a promotion text and a list of members spared by the kick exceptions that nothing on that path shows.** It now works out only what is used. In testing with five rules written and 900 members, that call fell from about 3.6 ms to about 2.3 ms and from about 1.6 MB to about 1.2 MB of short-lived waste. The counts, the names on the roster pages and the Roster button's next click are the same; with no rule written the call costs what it did.

### Known issues

- If the game still slows down, type /gkeeper perf, play a few minutes, type it again and send what it prints to an officer.
