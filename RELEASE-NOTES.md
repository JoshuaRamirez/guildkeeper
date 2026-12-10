## 0.12.4: kick exceptions and removals pass the same four checks

### Changes

- **Kick exceptions and removals from other GuildKeepers now pass the same four checks as the rest of the guild sync.** Each message is checked, in this order, for your guild, your version and the sender's rank, and then it waits until combat, a battleground or an arena is over. A kick exception or removal sent by someone below the trusted ranks is now refused at once and written in the Sync log, instead of waiting out your combat first.
