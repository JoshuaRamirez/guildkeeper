## 0.15.11: lighter work on every drawn frame in GuildKeeper

### Bug fixes

- **Three small GuildKeeper checks ran on every frame the game drew, although they had nothing to do almost all the time.** They were the minimap button's drag check, the roster tooltip's look at the game tooltip, and the recruiting wait counter. The game called into GuildKeeper about ten thousand times a minute at 60 frames a second, and more at higher frame rates. The drag check now runs only while you drag the button, the tooltip check only while a tooltip is showing, and the wait counter four times a second.

### Known issues

- If the game still slows down, type /gkeeper perf, play a few minutes, type it again and send what it prints to an officer.
