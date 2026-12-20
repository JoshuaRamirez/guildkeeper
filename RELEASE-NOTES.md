## 0.15.29: your own /who prints in chat again after a GuildKeeper search that got no answer

### Bug fixes

- **After a GuildKeeper player search that the server did not answer, your own /who opened the Who window and printed nothing in chat.** GuildKeeper tells the game to send /who results to the Who window while one of its searches runs, and it did not switch that setting off when no answer came. The setting stayed on until the next GuildKeeper search that the server answered. During that time another addon that uses /who, such as LayerSwap, also ran its own search with that setting on. Now GuildKeeper switches the setting off when a search gets no answer. Nothing else changes.

### Known issues

- If the game still slows down, type /gkeeper perf, play a few minutes, type it again and send what it prints to an officer.
