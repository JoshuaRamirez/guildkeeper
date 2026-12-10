## 0.9.0: one officer greets each new member, taking turns, and someone always does

### Bug fixes

- **Each new member is greeted once, by one officer, and the officers take turns.** When several officers run GuildKeeper Welcomer, their copies now agree among themselves who greets each person who joins: officers and above take turns in name order, one join each, so the welcomes are shared instead of always coming from the same person. Members of lower ranks who run the Welcomer greet only when no officer with it is online. The officer rank is the one under the guild master by default; you can change it with `/gk set pipeline.welcomeOfficerRank <rank number>` (0 is the guild master).
- **If the officer whose turn it is can't greet, the next one does.** The greeter tells the others when the whisper and the guild-chat welcome have gone out. If that word doesn't come (they reloaded, logged off, or have the guild-chat welcome switched off), the next officer in turn sends what is missing, usually within about 10 to 30 seconds. If someone in guild chat has already said welcome, nobody adds another guild-chat line.

### Bug fixes

- **A new member could be whispered twice, or not at all.** Before, the first officer to claim a new member greeted them; a claim that arrived late gave a double welcome, an officer who reloaded right after claiming left the member unwelcomed, and the same person written two ways (with and without the realm) counted as two people. All three are fixed.
- **A copy that can't talk to the others no longer greets on its own.** Without the hidden addon channel, a copy could not tell the others it was greeting, so it greeted alongside them. It now leaves greeting to the officers whose copies can coordinate.
