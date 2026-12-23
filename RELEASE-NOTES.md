## 0.16.0: more than 60 faults corrected, and a guild lead mode

### New features

- **Guild lead mode.** One box under Options > AddOns > GuildKeeper > Interface switches on every feature (recruiting, welcoming, removing, promoting and demoting) and the guild lead's pages (the gold ledger, the guild records, the message of the day and the Discord claims) for the whole account. It is off until you tick it, and applies at the next /reload.
- **The public chat watch has a switch and a box for its phrases** on the Searching page. Until now only typed commands could change it.

### Bug fixes

**Whispers and replies**

- **A reply could go to the wrong person.** When someone declined while you were typing to them, the box moved on to the next person. Your words now stay with the person they are for.
- **Words you had typed and not sent were lost** when the whisper window closed or another person was opened. They are there when you open that person again.
- **Long whispers in Cyrillic or accented letters did not fit and were lost.** They now go out as several whispers, cut between words.
- **After 300 people in one session, the whisper window showed nothing from anyone new.** It now does.
- **The whisper window could show whispers of the same second in the wrong order,** and the same words sent twice only once.
- **Tab or Reply again in the queue's reply box erased the text** when it stayed on the same person.
- **The whisper window forgot where it was moved** at every reload.
- **The Info message went on after the game had said that the person is not online,** with an error for every line. It now stops.
- **Every whisper button could stay switched off** after the game refused a later line of a long message.

**Recruiting**

- **Someone who joined, left and whispered to come back was ignored.** Their whisper now reaches the queue, and they can be invited again.
- **People stayed in the queue after they had been removed from the guild or put on the watch list.** They now leave it.
- **People who had declined or joined could be whispered again** when the contact history was full.
- **A person you had just whispered could be forgotten** by the clean-up after login.
- **A person whom another recruiter had contacted could stay in your queue,** and a press without a usable template told other recruiters that the person had been contacted.
- **An invite could wait for ever** when a second one went out before the first was answered.
- **Cancel on the invite bar did not hold** while an invite was still out.
- **A round of the player search could leave a group unsearched** when the level bands changed during a search.
- **A person found in chat was dropped as "not found"** when the server did not answer the level check. There is now a second try.
- **The best hours for recruiting were learned from the time of joining.** They now come from the time of your whisper.
- **/gkeeper add queued guards, vendors and other characters that are not players.**
- **/gkeeper note took only the first word of a two-word Cyrillic or accented name.**
- **The recruiting bar was missing for the whole session after a reload in combat.**
- **Results from a recruiting helper were counted twice, discarded or credited to the wrong pitch** in several cases, and a setup for one guild also limited the helper's characters in another guild.

**Greetings**

- **Automatic greetings that the game refused were lost.** Each one now goes to the recruiting queue.
- **A new member could be left without a greeting in guild chat** when two greetings went out together.
- **A welcome line being edited could overwrite another one** when an officer's settings arrived. The same happened between lines of the Info message and of the message of the day.

**Removing, promoting and demoting**

- **A rule could reach more people than its form showed.** A condition that was ticked and left empty was dropped when the rule was saved. Save now refuses and says which one is empty.
- **"Extend" could shorten a kick exception,** and saving an exception rule moved its end.
- **/gkeeper keep with a date it could not read removed the protection.** It now refuses the line.
- **A kick exception for a main's alts could also cover other people** whose accented or Cyrillic name contained the main's name.
- **Ticks could vanish while the roster was still arriving,** and "Tick the marked", "Tick the inactive" and "Tick the due" ticked people your rank cannot act on.
- **A Promote, Demote or Kick macro stopped after its first batch** when that batch took effect during a fight.
- **A member whose rank change does not fit in one macro was left out without a word.** Chat now says so.
- **The Roster bar could stay on someone just unticked,** stay see-through under MelloUI, or show the wrong tooltip.
- **A date typed in the Joined filter could undo the choice pressed after it.**

**Guild records, chat and sync**

- **Members were recorded as having left and joined again** when the game sent an incomplete roster.
- **Guild news that arrived during a fight was missing from the guild records.**
- **Joining or changing guild while playing left the sync with the last guild's records** until the next /reload.
- **A level range or a waiting time sent by an officer could arrive half.**
- **Enter in an emptied "keep for" box deleted guild chat history.** It now changes nothing.
- **The guild lead's lower limit for the chat history applied only at login and logout.**
- **A refused message of the day was reported as set** when it began like the old one.
- **A character that two Discord members claim could count as claimed.**
- **Hidden whispers and hidden channel messages caused Lua errors** during boss fights, keystones and PvP matches.
- **Damaged numbers from another player's GuildKeeper caused an error.**
- **The Data page, the Sync log, the Records page and two number boxes** lost an entry, a selection or their place in several cases.
- **Shortened texts could end in half an accented letter,** drawn as a box.

### Known issues

- Guild lead mode has been tested outside the game only. If a page is missing after /reload, tell an officer.
- If the game still slows down, type /gkeeper perf, play a few minutes, type it again and send what it prints to an officer.
