## 0.8.2: roster rules take effect at once, and the rule editor is readable again

### Bug fixes

- **A new or changed roster rule needed a /reload before it counted.** After you added, edited, switched off or deleted a rule in Options > AddOns > GuildKeeper > Roster Rules, the Remove, Promote and Demote tabs, their counts and their lists still showed the old rules until you typed /reload. Rules set by your guild master and received by sync were the same. Now every change shows in the tabs straight away, without a reload.
- **The rank list was drawn over the rule editor.** On the Roster Rules page, opening a rule and then "More conditions" left the bottom of the rank list (the last ranks, their rules and "Any rank") drawn on top of the editor's Action, Name and To rank fields, so neither could be read. Now the rank list keeps to its own box above the editor and scrolls when it does not fit.
