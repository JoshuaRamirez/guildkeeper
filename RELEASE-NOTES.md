## 0.7.0: a whisper asking not to be kicked adds the kick exception by itself

### New features

- **A whisper asking not to be kicked adds a kick exception by itself.** When someone whispers you (with a rank that can remove members and Kicker installed) that they will be away and asks not to be kicked, for example "on vacation, back on Dec 20, please don't kick me", they and any guild member they name by full name go on the kick exceptions until a week after the day they give, else for 14 days (30 if they say hospital or surgery). An exception already longer, or permanent, is left as it is. Chat says it once: "Kick exception from a whisper by Bob: Bob until 2026-12-28." A joke such as "Don't kick me! I brought hot dogs" does not count, and guild chat is never read for this. Switch it off in Options > AddOns > GuildKeeper > Roster, "Exempt on request".
- **The kick exceptions say until when.** `/gk exceptions` and the Exceptions tab show the day each one ends, with the time left and the reason, including the lines in the exceptions file that have an end.

### Bug fixes

- **A kick macro loaded before someone became a kick exception still held their name.** After `/gk arm kick`, an exception added while the macro was loaded did not take that person out of it. Now the macro is written again without them and chat says so; in combat, where a macro can't be changed, chat says not to press it until combat ends, and it is rewritten then.
