## 0.15.24: guild chat lines cost GuildKeeper less to record

### Bug fixes

- **Every guild chat line GuildKeeper recorded made about 1.4 KB of short-lived waste in memory, though the line it keeps is about 130 bytes.** For each line it built and threw away several small lists (the line's details, the message to the recorder and the pieces of the saved line). It now builds the saved line directly, so a line makes about a fifth of the waste, and a busy minute of 300 lines in testing allocates about 80 KB instead of about 440 KB. The same lines are saved, with the same details and the same trimming.

### Known issues

- If the game still slows down, type /gkeeper perf, play a few minutes, type it again and send what it prints to an officer.
