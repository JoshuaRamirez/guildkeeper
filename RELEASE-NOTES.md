## 0.15.21: guild roster updates do less work noting new members in GuildKeeper

### Bug fixes

- **Every time the game sent the guild roster, GuildKeeper went through all 900 member records to look for a member without a join number, and found none almost every time.** Only a new member needs a number, and the work ran about 30 times a minute for every member, whether or not any GuildKeeper page is open. It now numbers only when somebody is new or has no valid number, so the step that records the roster takes about a sixth less time (0.32 ms to 0.27 ms a roster update, 9.6 to 10.1 ms a minute to 8.4 ms in testing), with the same join numbers.

### Known issues

- If the game still slows down, type /gkeeper perf, play a few minutes, type it again and send what it prints to an officer.
