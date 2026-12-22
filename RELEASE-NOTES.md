## 0.15.30: the Roster window closes for a fight without a Lua error

### Bug fixes

- **When a fight started with the Roster window open, the game could show the Lua error "Invalid frame handle" and the window stayed open.** This happened when the window held no Promote, Demote or Remove button. Now the window closes when a fight starts and comes back when it ends, on every page. Nothing else changes.

### Known issues

- If the game still slows down, type /gkeeper perf, play a few minutes, type it again and send what it prints to an officer.
