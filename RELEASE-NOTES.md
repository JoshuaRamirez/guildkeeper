## 0.12.5: recruiters' and greeters' claims pass the same four checks

### Changes

- **Recruiters' and greeters' claims now pass the same four checks as the rest of the guild sync.** Each one is checked, in this order, for your guild, your version and the sender's rank, and then it waits until combat, a battleground or an arena is over. Before, these claims were taken in the middle of combat. A greeter's claim is still judged by its rank and by how recently the newcomer joined. Claims from a guildmate on an older GuildKeeper, which carry no guild or version, are still taken for this version, and each is written in the Sync log.
