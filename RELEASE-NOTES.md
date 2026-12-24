## 0.18.0: roster rules stay with their ranks, and pushed settings arrive

### New features

- **Roster rules know their ranks by name.** Add, remove, rename or move a guild rank and your rules keep acting on the same named ranks. If a change can't be read for certain, the rule is held and proposes nobody until you choose its rank.
- **Repair older rules with one press.** If your guild's ranks changed after your rules were written, the Roster Rules page shows which rank each rule was written for and which one it would act on now. Nobody is proposed until you decide. Rules you have already set right are not asked about.
- **See who has not taken your settings, and why.** Type /gkeeper sync status.

### Bug fixes

- **Adding a guild rank moved every roster rule one rank up,** so a rule to remove one rank proposed the rank above it. Rules now follow the rank they name.
- **Settings pushed while an officer was offline did not arrive.** They waited behind thousands of other records. They now arrive soon after both are online.
- **An officer who recruits never got the guild master's roster rules.** They are taken now. The officer's own rules come back when the push is withdrawn.
- **Adding a guild rank was recorded as a change of rank for every member.** It no longer is, and the false dates are marked as uncertain.
- **Somebody removed with the kick macro could be recruited again** until your next login. They are blocked right after the batch now.
- **"Joined: last 7 days" showed people who had joined long before.**
- **Promote, demote and kick macros follow the roster.** Somebody who has left, or whose rank was changed by hand since the run was planned, is left out and named in chat.

### Known issues

- Every officer needs this version to use the guild master's roster rules. Rules from a guild master on an older version wait, and an officer on an older version gets none.
- After a repair, dates of rank changes from before the repair are "at least since" and may be later than the real date.
