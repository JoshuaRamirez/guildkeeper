## 0.17.0: large setups reach the guild, and quicker confirmations

### New features

- **Watch is a button on the person.** In the Candidate Queue, right-click a row, or press Watch in that person's whispers. A plain click only opens the whispers.
- **Escape closes more windows.** The Candidate Queue, a person's whispers and the "New in GuildKeeper" window. Words typed and not sent are kept.
- **Guild Records, Bank, is shorter.** With all tabs shown, each tab is one line with how much it holds, and a click opens it. The search box also finds what the bank holds now.
- **Up to 120,000 people can be remembered,** where it was 80,000. Older contacts are saved in a compact form.
- **Sync status says more.** Type /gkeeper sync status to see the size of each setup you push and how many records were confirmed in how many messages.

### Bug fixes

- **A large Welcomer setup never reached anybody.** With about 100 lines and as many retired ones it was too large to send. It now goes in parts, and a guildmate's GuildKeeper takes it only when all of it has arrived. Both sides need this version.
- **Confirming member numbers could take three quarters of an hour,** one message a second. Many are now confirmed in one message.
- **The Sync log named a guildmate for a setup that was too large to send.** It now names the setup, its size and the limit.
- **A pushed Recruiter setup emptied your list of retired welcome lines.** It leaves them alone now.
- **A helper's results no longer close a newer reply.** When somebody told a helper no and later asked you a question, that question was closed unseen.
- **The guild bank was not watched.** Its gold, its contents and its logs were never recorded on this game client. All of it is recorded from the next visit on.
- **The Kick Queue could queue the wrong member** when a name was typed with a reason after it.
- **Asking not to be kicked is read more exactly.** "Until after Christmas" counts; "24/7" is no longer read as a date.
- **Guild Finder applications that no longer wait were announced as new** at each login. Only those that wait for an answer are shown.
- **A /who of your own could be taken for GuildKeeper's,** so a lead was dropped as "not found". Such an answer is left alone.

### Known issues

- Guildmates on an older GuildKeeper do not receive a setup sent in parts, and their member numbers are still confirmed one at a time, until they update.
- Guild lead mode has been tested outside the game only. If a page is missing after /reload, tell an officer.
