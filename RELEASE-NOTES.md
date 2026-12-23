## 0.16.3: a saved file the game can always load

### Bug fixes

- **The saved file could have grown until the game could no longer load it,** which would have lost your contacts, members and history. The game cannot load a file with more than about 262,000 different values, and in a guild that recruits heavily it had reached 209,000. The copies of your guild's shared records now take far less of that room.
- **At most 80,000 contacts are kept, even when your setting is higher,** so the file stays below that size. When the limit is reached, the oldest people who may be whispered again anyway are forgotten first.

### Known issues

- Guild lead mode has been tested outside the game only. If a page is missing after /reload, tell an officer.
- If the game still slows down, type /gkeeper perf, play a few minutes, type it again and send what it prints to an officer.
