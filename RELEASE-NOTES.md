## 0.14.0: the guild master's settings reach every member, and seven sync gaps closed

### New features

- **Officers now pass the guild master's settings on to every member.** Before, a member only got the guild master's settings after being online at the same time as him. Now his GuildKeeper seals each setting it sends, and any officer passes it on unchanged, so a member who logs in while he is away still gets his settings. A sealed setting that was changed on the way, or a setting in his name without his seal, is refused and written in the Sync log. Only the guild master's own settings can set the trusted ranks, as before.

### Bug fixes

- **An officer's edit to the watch list or kick marks could vanish silently.** When two officers edited the same entry while not online together, the earlier edit was replaced by the later one when they met, and neither was told. Now the officer whose edit was replaced finds a line in the Sync log saying what their edit was and whose later edit replaced it.
- **A kick exception dated in the future could not be changed.** An exception stamped by a computer whose clock ran ahead beat every later edit until that date came. Now an exception dated more than a day ahead is refused and written in the Sync log, as removals already were.
- **A cleared kick could come back a year later.** A clear was forgotten after a year, so an officer returning after longer than that brought the old kick back to everyone. Now a clear is kept for good.
- **Recruiting contacts from a computer with a slow clock arrived already expired.** Shared contacts were dated by the sender's own computer clock, so a clock running days behind made guildmates treat recent contacts as old. Now shared contacts are dated by the realm's clock.
- **Members switched back and forth between two officers' settings.** When two officers of the same rank both pushed settings, each new edit from either one took every member over. Now a member keeps the push they took first until that officer withdraws it, and a higher rank's push still wins.
- **A reinstalled helper's results were ignored.** After a helper reinstalled GuildKeeper, pasting their results string into the guild master's GuildKeeper said there was nothing new. Now a reinstalled helper is recognised, their count starts over, and the guild master is told it was a reinstall.

### Known issues

- **A member who never met the guild master online learns his key from the first officer who passes it on.** If that officer passed on a false key, the member takes the false settings until a second officer passes on the real key, or until the member and the guild master are online together. Either way the false settings are then undone and the Sync log names the officer who passed on the false key.
