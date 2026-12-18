## 0.15.23: whispers cost GuildKeeper less

### Bug fixes

- **Every time somebody whispered you, GuildKeeper first built a list of all 900 member names, though almost no whisper asks not to be kicked.** That was about 16 KB of waste and 0.1 ms for each whisper in testing, which came to about 1 MB and 7 ms in a minute with a whisper every second. The whisper is now read first, and the list is built only when it talks about an absence, so the same minute costs about a twentieth as much. Requests not to be kicked are recognised as before.

### Known issues

- If the game still slows down, type /gkeeper perf, play a few minutes, type it again and send what it prints to an officer.
