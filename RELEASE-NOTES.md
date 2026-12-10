## 0.9.1: the recruiting and Roster bars start at the left edge, and the Roster Rules page says where your rules came from

### Bug fixes

- **The Roster Rules page says where your rules came from.** An officer's page now has one line under the ladder: the rules were taken from the guild master (and from whom), they are waiting because Take is off for them on the Sync page, or they have not arrived yet (they come while you and the guild master are both online; `/gk diag` shows what the sync has taken). The guild master's own page is unchanged.

### Bug fixes

- **The recruiting and Roster bars sat in the middle of the screen.** On a new install both bars started in the middle of the screen, over the game. Now they start at the left edge, the Roster bar under the recruiting bar. If you dragged them somewhere, they stay there.
- **A promote rule held everyone with no reason given.** On an officer's newer install, a rule such as "10 days in guild" read "would propose 0, hold 730" and the reason, where shown, spoke of removing. GuildKeeper only knows join dates from when it first saw each member, unless the guild master's dates arrive by sync. Now the rule's preview says why it holds, for example "hold 730 (730: join date not known yet: ...the guild master's join dates come by sync)", and a promotion's hold no longer talks about removing.
- **The Roster bar stayed up saying "Roster clear" with nothing to do.** On Automatic (Options > AddOns > GuildKeeper > Roster, "Roster bar") it was always shown. Now it shows only when someone is ready to promote, demote or remove, and goes away when they are done. "Always show" keeps it up as before; Hidden still hides it.
