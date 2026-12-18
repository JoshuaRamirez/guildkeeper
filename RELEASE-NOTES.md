## 0.15.27: reading the guild roster takes GuildKeeper less time

### Bug fixes

- **Every few seconds the game says the guild roster changed, and GuildKeeper reads every member's row twice, once to keep its member list and once to see who joined or left. For each of the 900 rows it looked the game's reading functions up again, two to four times a row.** It now looks them up once per reading. In testing with 900 members the two readings together took about 9.9 ms a minute instead of about 11.3 ms. The member list, the joins and departures and the records are the same.

### Known issues

- If the game still slows down, type /gkeeper perf, play a few minutes, type it again and send what it prints to an officer.
