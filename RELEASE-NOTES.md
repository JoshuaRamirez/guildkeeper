## 0.16.1: replies, guild records and letters read correctly

### Bug fixes

**Recruiting**

- **Many plain answers to a recruiting whisper were left as questions.** "Not at the moment" and "im good for now" now count as a no, and "sorry I was afk, sure I will join" as a yes.
- **The chat watch missed most people looking for a guild** when one word stood in between, as in "LF leveling guild" or "looking for a casual guild". It now finds them.
- **The chat watch took other guilds' advertisements, and requests for charter signatures, for people looking for a guild.** It now passes over them.

**Guild records and the gold ledger**

- **The guild and bank records listed many lines twice,** once with "?" for a name. Each event is now listed once, and the name is filled in when the game gives it. Copies already saved are joined the first time you log in.
- **Lines of the same hour stood in no fixed order.** They now keep the order of the game's own log, newest first.
- **The removal list stayed without the name of the person who removed the member** when the game gave the name late.
- **The Gold ledger button covered the edge of an open letter.** It is now under the mailbox window.

**Letters and kick exceptions**

- **One letter was recorded many times,** and a kick exception that it had asked for came back after you removed it.
- **A letter saying "I will be gone a few days" added no kick exception.** It now does. After surgery the exception lasts at least two weeks.
- **"Back the 31st" was not understood** in a month that has no 31st.

**Rules, watch list and pages**

- **An open rule form kept old values** when an officer changed or removed that rule, and Save wrote them back.
- **A rule with a very long range of ranks froze the game.** Rank numbers other than 0 to 9 are now refused.
- **The watch list's "one letter off" warning missed names** that differ in an accented or Cyrillic letter.
- **Statistics rows with equal figures changed places** each time the page was opened.
- **Midnight was an hour out on the two days a year when the clocks change,** on the Demote page's "Today" filter and in the whisper window.
- **A shortened mail could lose its last letter** after an accented or Cyrillic letter.

### Removed

- **/gkeeper trialrank.** It changed nothing. The promotion rules' "from" ranks decide which ranks are considered.

### Known issues

- Guild lead mode has been tested outside the game only. If a page is missing after /reload, tell an officer.
- If the game still slows down, type /gkeeper perf, play a few minutes, type it again and send what it prints to an officer.
