## 0.15.0: kick exceptions set while the game is closed are applied when you log in

### New features

- **Kick exceptions can be set while the game is closed.** The guild master's own tool, gk-offline, can now queue a kick exception (a name, an end date and a reason), or the clearing of one, while World of Warcraft is not running. The next time you log in, GuildKeeper applies each one in the order queued, exactly as if you had typed /gkeeper keep yourself, and says each one in chat. If the part of GuildKeeper that keeps exceptions is not switched on yet, the queued changes wait and you are told once. Clearing an exception for somebody who has none does nothing and says so; it never adds one.
