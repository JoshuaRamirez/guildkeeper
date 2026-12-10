## 0.8.1: a sync log you can read in the game

### New features

- **A Sync log page shows what the guild sync is doing, and why.** In Options > AddOns > GuildKeeper > Sync log, or by typing /gkeeper sync log, you see every message your GuildKeeper sent to guildmates, heard from them, dropped or held, with the guildmate's name, their GuildKeeper version and the reason in plain words: for example "refused: not in guild" or "peer version 0.8.0 speaks protocol 2, we speak 1: update to sync". Filter it by guildmate, topic or outcome, and press Copy to select it all for pasting to your guild master.
- **See which guildmates' GuildKeepers you can hear.** The top of the Sync log lists each guildmate heard, their version, when they were last heard and how many messages went each way, and says "update to sync" when the two of you need the same version. /gkeeper sync peers prints the same list in chat.
- **Keep logging across a reload.** The log records while its page is open. Tick Keep logging, or type /gkeeper sync log on, to record all the time; the newest 100 lines are kept over a /reload.
