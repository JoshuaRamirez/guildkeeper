## 0.10.3: officers below the trusted ranks take the guild master's join dates, so their promote rules match the guild master's

### Bug fixes

- **An officer's promote rule held everyone while the guild master's identical rule promoted.** On an officer's newer install (a Knight, below the ranks that may write join dates), a rule such as "10 days in guild" read "would propose 0, hold 730: join date not known yet", while the same rule on the guild master's GuildKeeper proposed members. The guild master's join dates did reach the officer, but the officer's copy kept its own "in the guild since I installed" dates instead. Now the earlier of two such dates wins, so after the next sync the officer's rule proposes the same members as the guild master's. Nothing to do but update and /reload; the Sync log page shows the join dates arriving. Officers below the trusted ranks still cannot change anyone's join date.
