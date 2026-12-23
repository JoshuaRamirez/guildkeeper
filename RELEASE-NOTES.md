## 0.16.5: long shared lists and smoother pages

### Bug fixes

- **Sharing a very long list of removed members or kick exceptions** (more than about 4,000) sent every other record again each time, and two officers' lists could stay different. Only what the other side lacks is sent now, and the lists become the same.
- **The game could pause for a moment when the guild's event log arrived** in a guild with a long member history.
- **Guild Records** scrolls without gathering every saved line again. "... and N more" on Activity counts all the lines left out, and a bank line is found by any word it shows, in your language too.
- **Who removed the last member to go could stay unknown** when several people came and went within five minutes.

### Known issues

- Guild lead mode has been tested outside the game only. If a page is missing after /reload, tell an officer.
- If the game still slows down, type /gkeeper perf, play a few minutes, type it again and send what it prints to an officer.
