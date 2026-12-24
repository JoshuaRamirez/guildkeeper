# Changelog

All notable changes to GuildKeeper and its plugins (GuildKeeper Recruiter, Kicker, Promoter and Chat) are recorded here.
Format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/);
versioning follows [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

The version is the CurseForge release tag's, never written by hand. Builds before a release carry a build number
(3.1.0-build.1 is a candidate for 3.1.0).

## [Unreleased]

### Added

- **GuildKeeper Bank, a new plugin: the guild bank's stock.** Keep lists of what the guild bank should hold, each item
  with how many and, if you want, the most one may cost. The Bank Stock page (`/gkeeper bank`, and a button on the
  auction house and the guild bank) shows what is short, counting what you have bought and not put in yet. At the
  auction house a Buy button says what the click costs, and nothing is bought without a click. What you spend is kept,
  and one click at the guild bank takes that gold back. Guild lead mode switches it on too.

### Fixed

- **People who wanted a guild were filed as having said no.** "I've never been in a guild", "I was in a guild but it
  died", "I want to be in a guild" and "tired of playing solo" now stay questions for you to answer. Nobody read as a
  no is heard again, so each of these was a person lost.
- **"Still waiting for an invite" from somebody who had said yes was taken for a no.** It counts as one only as a first
  answer, where it means another guild's invite.

## [0.18.0]

### Added

- **Roster rules know their ranks by name.** GuildKeeper saves the rank order with the rules. A rank added, removed,
  renamed or moved is recognised, the rules keep acting on the same named ranks, and the guild master is told once.
  A change that cannot be read for certain (two ranks that exchanged names, a removed rank) holds the rules it touches:
  they propose nobody until their rank is chosen again. The "this rank and above" settings, the ranks never removed,
  exception rules and the rank filters of the roster tabs follow as well.
- **A repair for rules written before this version.** When the guild's records show that the ranks changed after the
  rules were written, the Roster Rules page (and `/gkeeper rules ranks`) shows for each rule which rank it was written
  for and which one it would act on now. One press repairs them all; nobody is proposed before that. Rules already set
  right by hand are recognised when each names its ranks in its own title, and are not asked about.
  Where the records do not show the ranks before, each rule can be corrected on its own.
- **`/gkeeper sync status` and `/gk diag` say who has not taken a push, and why:** Take is off, refused, an error, an
  older version, a rule that waits for its rank, on its way, or not online since.

### Fixed

- **Adding a guild rank moved every roster rule one rank up.** A rule to remove inactive Familiars then proposed
  Neophytes, because rules held rank numbers only.
- **Settings pushed while an officer was offline did not arrive.** They waited behind thousands of shared contacts, prices
  and member numbers, at one message a second, and while any of those waited the settings were not compared at all. They
  now go ahead of them: seven settings arrive in about half a minute (measured on a simulated guild), where none had
  after an hour.
- **An officer who recruits never got the guild master's roster rules.** A GuildKeeper with contacts of its own refused
  them and reported them as taken. The guild master's roster rules are now taken; the officer's own come back when the
  push is withdrawn. Recruiting and welcoming setups are still refused.
- **An officer's GuildKeeper never uses roster rules sent by rank number.** Rules from a guild master on 0.17.0 or older
  wait, and the page says so. Rules sent by name are used only where the officer's client shows the same rank order.
- **Adding a guild rank was recorded as a change of rank for every member,** and dated. A rank that only gets another
  number is no longer a change. The false dates become "at least since", and the false lines leave the rank history.
- **Somebody removed with the kick macro could be recruited again until your next login.** The guild's event log, which
  blocks removed people from being whispered, is now read right after each kick batch.
- **A helper's results left out what the roster macros did.** Removals, promotions and demotions made with a macro are
  now in the results for the guild lead, and every rank change says which rank it was to.
- **"Joined: last 7 days" showed people who had joined long before.** A member shown as "before" a date was already in
  the guild when GuildKeeper first looked, so the filter no longer takes that date for the day they joined.
- **Promote, demote and kick macros: a later batch follows the roster.** Somebody who has left, or whose rank an officer
  changed by hand, since the run was planned is left out and named in chat. Such a member was promoted or demoted one
  step too far, and somebody gone from a kick batch made the rest of it count as refused.

## [0.17.0]

### Added

- **`/gkeeper sync status` says what the confirmations cost and how large each setup is.** How many records were asked
  about in how many messages, how many came from their writer first, and the bytes of each setup you push against the
  limit.
- **Escape also closes a person's whispers and the "New in GuildKeeper" window.** Words typed and not sent are kept, as
  with the X.
- **Watch is a button on the person, no longer a tick.** The tick in the Candidate Queue turned every later click into
  "put on the watch list". Now you right-click a row, or press Watch in that person's whispers. A plain click only
  opens the whispers.
- **Escape closes the Candidate Queue.** While you type in its reply bar, the first press closes the bar and the next
  one the window.
- **Guild Records, Bank:** with all tabs shown, each tab is one line with how much it holds, and a click opens it. The
  search box also finds what the bank holds now, and in which tab. Pointing at a line about an item shows the item.
- **Older contacts take far less room in the saved file.** People last contacted more than 60 days ago are saved in a
  compact form and are ordinary contacts again at login, so nobody is forgotten for lack of room: up to 120,000 people
  can be remembered, where it was 80,000.

### Fixed

- **A large setup never reached anybody.** A Welcomer setup with about 100 lines and as many retired ones was over the
  12,000 bytes that one record may hold, so guildmates never got it. A larger one (up to 60,000 bytes) now goes in parts, and a guildmate's
  GuildKeeper takes it only when every part has arrived. Both sides need this version; a guildmate on an older one keeps
  the last setup that fitted.
- **Confirming member numbers could take three quarters of an hour.** Each one was asked about in a message of its own,
  one a second. Many now go in one message, and those that their writer is already sending are not asked about: 444
  messages in 7 minutes for 2,820 numbers of one writer (measured on a simulated guild), where it was 5,640 in 46.
- **The Sync log blamed a guildmate for a setup that was too large to send.** It now names the setup, its size and the
  limit, once, and no guildmate.
- **A Recruiter setup emptied the list of retired welcome lines** of whoever took it.
- **A helper's results no longer close a newer reply.** When somebody told a helper no and later asked you a question,
  taking in the helper's results closed the question, and nobody saw it again. What the person said last now stands.
- `/gk help` says that `/gk` alone opens the options; it said "show or hide the window".
- **Kick Queue: the wrong member could be queued.** `/gk kq add Bob Smith inactive`, with a Bob in the guild and no Bob
  Smith, queued Bob for "Smith inactive". One name is now taken alone only when a reason clearly follows it.
- Kick Queue: Skip changed the day somebody was added to today, on the queue and in the log.
- A letter or whisper that asks not to be kicked is read more exactly: "until after Christmas", "after the new year"
  and "for a year" count; "my 6 month old", "once a year" and a raid's "10/10" no longer do.
- **A tooltip follows its line.** With the pointer resting on a line of Standings, the Watch List, Guild Records or the
  guild gold page, turning the mouse wheel put another person on the line while the tooltip still described the first.
- **Standings: a second click on a member's line closes it.** An opened line could only be replaced by opening another.
- **Settings pushed to a member:** a push taken by a GuildKeeper from before 9 December was remembered as the member's own
  choice, so withdrawing it changed nothing back. It now counts as taken over the defaults, as was intended.
- **A guild bank tab that answers slowly is asked for once more in the same visit.** Until now it was passed over, and its
  changes were noticed only at the next visit.
- **A setup that could not be applied no longer leaves helper mode on,** nor is it recorded as taken.
- **Records, Bank:** a tab's line lights up under the pointer, as other lines that can be clicked do.
- **"24/7" in a letter or whisper is no longer read as 24 July.** "I can't be on 24/7, away for 3 days" protected its
  writer for seven months. "The 1st time" is not a date either, and "no problem if you kick me" is not a request to stay.
- **"Wolf guild" is no longer taken for somebody looking for a guild.** The phrase "lf guild" was found inside it.
- **Kick macro in combat:** when a second person becomes protected during the same combat, chat now warns about them too.
- **A /who of your own, or of another addon, could be taken for GuildKeeper's.** When its answer arrived while GuildKeeper
  waited for one, a chat lead could be dropped as "not found", and a search recorded players it had not asked for. Such
  an answer is now left alone, and GuildKeeper waits for its own.
- **A Welcomer setup could leave one of the two guild-chat waits as it was.** The shortest and the longest wait limit
  each other, so a new pair was sometimes half refused. Both are taken now.
- **The recruiting button follows a change of rank at once.** When your right to invite came or went, the button kept
  its old words until something else happened.
- **An exception queued while the game was closed was logged as set when it was not**, if the person already had one and
  the new date could not be read.
- **The guild bank was not watched.** This game client announces the bank's opening in a way that GuildKeeper did not
  listen for, so its gold, what each tab holds and how that changes were never recorded, the bank's logs were only read
  when you opened them yourself, and the Records button never appeared. All of it is recorded from the next visit on.
- **Guild Finder applications that no longer wait were announced as new** at each login: people who had withdrawn, been
  declined or joined another guild. Only those that wait for an answer are shown now, a person who withdraws leaves the
  queue, and one who applies again is announced again.
- **Guild sync:** a damaged time stamp from a guildmate's GuildKeeper could give all your changes of the next minutes the
  same stamp, so a later one could lose to an earlier one. Such a stamp is refused now.
- **Lists on a client without the game's own scrolling list** could jump to another row when rows above were removed.
- **A bank log line could be recorded twice** when it was read again by a character of another level.
- **Guild bank, details of a visit:** taking the last item out of a tab is recorded in the same visit, where it waited for
  the next one; a balance of nothing is not recorded until the server has had time to send the real one; and a changed tab
  note is recorded even when only the note was known before.
- **The bank's item logs could be missed** at the first visit after logging in, when the game does not know the tabs yet,
  and for something done within ten seconds of the last look at the logs. Both are read in the same visit now.
- **Guild Records says what changed on a bank tab or for a rank in your language** ("may look into it (tab 3)"), where
  it showed internal English words.

## [0.16.5]

### Fixed

- **Sharing a very long list of removed members or kick exceptions** (more than about 4,000) sent every record outside the
  part being compared again, each time, and two lists could stay different. A guild that removes 165 people a week
  reaches that size in about half a year. Only what the other side lacks is sent now, and the lists become the same.
- **The game could pause for a moment when the guild's event log arrived.** Each name in it that is no longer in the
  guild was compared with every member, about 7 thousandths of a second a name in a guild of 2,500 records.
- **Guild Records:** scrolling no longer gathers every saved line again at each turn of the wheel; "... and N more" on
  Activity counts all the lines left out, where it stopped at a few; and a bank line is found by any word it shows, in
  your language too.
- **Who removed the last member to go could stay unknown** when several people came and went within five minutes: the
  guild's event log is now asked for again once the five minutes are over.

## [0.16.4]

### Added

- **Removed & Left has a search box.** Type part of a name, or of the officer who removed them, to narrow the list.
  The mouse wheel moves three rows at a time, and scrolling a long list no longer rebuilds all of it.

### Fixed

- **An applicant answered with /gkeeper accept or /gkeeper decline stayed in the queue,** so the next press could whisper
  someone who had just been declined. They leave the queue now.
- **"No player named ..." lines** that GuildKeeper's own hidden messages can cause are hidden on newer game clients too.
- **Recruiting searches:** two level ranges that were never searched counted as "searched, nobody there" once they were
  joined, and were left for last. The average that ranks the ranges is also read again after ranges split or join.
- **The Rules page's help text** was cut off at the bottom with the game's text size enlarged.
- **Long hints were cut off at the right edge** on the Removed & Left and Watch List pages, seen in German. They wrap now, and
  the Watch List's Save button is as wide as its longer label. The Helpers and Sync pages have the same change.

## [0.16.3]

### Fixed

- **The saved file could have grown until the game could no longer load it,** which would have lost every record in it.
  WoW cannot load a file with more than 262,143 different values, and a guild lead's had reached 209,000. The copies of
  the guild's shared records are now saved packed (about 75,000 values fewer), and at most 80,000 contacts are kept,
  even when the setting is higher. As before, the oldest people who may be asked again are forgotten first.

## [0.16.2]

### Fixed

- **A recruit who left while this computer was off stayed "in the guild" on their contact record.** Their whisper asking
  to come back was ignored in the first seconds of a session, the number of contacts in the guild was too high, and the
  retention figures did not count them. The contact records are now compared with the first complete roster of each
  session. On the guild lead's records: 1,121 counted as members, of whom 361 had left, and 23 departures not counted.
- **The retention figures counted almost nobody who stayed longer than a few days.** A contact record lost its join date
  when it was shortened, after about a week of recruiting, so a later departure was not counted. The dates now stay. Lost
  ones are given back once from the member list, and the total is raised to match (no figure is lowered; the figures for
  each template and source cannot be restored). On the guild lead's records: 316 departures counted became 1,373, and
  "left within a day" went from 66% of them to 16%. The number of contacts who joined was too low for the same reason.
- **A recruit who came back while this computer was off stayed marked as having left.** The same comparison corrects it.

## [0.16.1]

### Fixed

- **An open rule form kept old values** when an officer's settings changed or removed that rule, and Save wrote them back.
  An untouched form now follows the saved rule. Edits in progress are kept.
- **The watch list's "one letter off" warning counted bytes**, so it missed a name that differed in an accented or
  Cyrillic letter.
- **The records mixed up lines of the same hour.** The game dates its bank and guild logs by the hour, and lines of one
  hour were stored and listed in no fixed order. They now keep the log's own order, newest first. Lines recorded before
  this version stay in the order they were stored in.
- **Statistics rows with equal figures changed places** from one opening to the next. They are now listed by name or number.
- **A long mail lost its last letter** when it was shortened exactly after an accented or Cyrillic letter.
- **On the two days a year when daylight saving changes, midnight was an hour out:** the Demote page's "Today" filter and
  the whisper window's time stamps could count an hour of the wrong day.
- **"Back the 31st" was not understood** in a leave request written in a month without a 31st; "tomorrow" could be a day
  short on the day the clocks go back.
- **A rule line with a very long range of ranks** (`from 0-9999999999`) froze the game. Rank numbers are 0 to 9; anything
  else is refused, unless it is a rank's name.
- **The chat watch took other guilds' advertisements for people looking for a guild.** "LF guildies" and "looking for
  guild members" are now passed over.
- **A letter saying "I will be gone a few days" added no kick exception** unless it asked not to be kicked or used a word
  such as "vacation". In a letter, an absence of the writer's own with a stated time is now enough. After surgery the
  exception lasts at least two weeks, however soon the writer hopes to return.
- **The Gold ledger button covered the edge of an open letter.** It is now under the mailbox window.
- **One letter was recorded many times,** and a kick exception that it had asked for came back after it was removed by
  hand. The game repeats a letter's days left instead of counting them down, and each look seemed to show a new letter.
  The repeats already saved are joined once.
- **The guild and bank records listed many lines twice,** once with "?" for a name. The game can give a log line before
  it knows the name; the name is now filled in when it comes. The copies already saved are joined once.
- **The removal list stayed without the remover's name** when the game gave the removal before the name.
- **Many plain answers to a recruiting whisper were left as questions.** "Not at the moment", "im good for now" or "I
  respectfully decline" now count as a no, and "sorry I was afk, sure I will join" as a yes. Read against 1,198 saved
  first replies, 144 more are understood.
- **The chat watch missed most people looking for a guild,** because one word stood in between: "LF leveling guild",
  "looking for a casual guild", "any guilds need a tank?". It now finds them, and passes over people who want guild
  charter signatures. On the guild lead's archived channels: 42 right and none wrong, from 12 right and 6 wrong.

### Removed

- **`/gkeeper trialrank`.** It answered that promotions would now consider a rank, and changed nothing: the promotion rules
  have decided that since they were added. Use a rule's "from" ranks.

### Changed

- The gold ledger, the queue window and the leave requests shorten text with the one shared function (`Text.Cut`).
- One function works out calendar days (`GK.DayStart`) in place of three.
- The "what's new" test reads the versions from one table (`BACK` in `Tests/whatsnew.lua`); a release adds one row.
- The full test run takes about two minutes in place of five: its suites, the static analysis and the interface
  simulator run side by side (`Tests/run.sh`).

## [0.16.0]

### Added

- **Guild lead mode, a checkbox on the Interface page** (Options > AddOns > GuildKeeper > Interface). It switches on every feature (recruiting, welcoming, removing, promoting and demoting) and the guild lead's pages (the gold ledger, the guild records, the message of the day and the Discord claims) on every character of the account. Off by default; a change applies at the next `/reload`. With it off, none of those pages, commands or events exist, and a member sees no other change.
  - `Core/Core.lua`: capability `lead`. `Data/Lead.lua`: the setting `lead.on`, read when the store loads.
  - `Tests/lead.lua` (49 checks); 14 mutants.

### Fixed

- **What you had typed to somebody in the whisper window was lost** when the window closed or another person was opened.
  It is there again when you open that person.
- **After 300 people in one session, the whisper window heard nobody new.** The person heard longest ago now makes room.
- **Whispers of the same second could change places in the whisper window,** and the same words sent twice within a
  minute could show once.
- **Typing in one line of the Message of the Day could overwrite another**, after a Remove or a scroll, in the same way
  as the Info message below.
- **A level range or a waiting time that an officer pushed could arrive half,** when the new lowest value was above the
  old highest one. Both values are taken now, and both return when the push is withdrawn.
- **Joining or changing guild while playing left the sync with the last guild's records,** or without any, until the
  next `/reload`. It now starts with the new guild's own records at once.
- **Guild news that arrived during a fight** was missing from the guild records until the next news came.
- **Someone who joined through GuildKeeper, left, and whispered to come back** was ignored, and Inv answered that they
  were already in the guild. Their whisper now reaches the queue, and they can be invited again.
- **A welcome line being edited while an officer's settings arrived** could overwrite another welcome line. The editor now
  follows the line, and writes nothing when the line is gone.
- **A member whose rank change does not fit in one macro** was left out without a word. Chat now says so.
- **A character that two Discord members claim** no longer counts as claimed when one of the claims also names the
  character's game identifier.
- **Damaged numbers in a message from another player's GuildKeeper** are refused instead of causing an error.
- **`/gkeeper add` queued guards, vendors and other characters that are not players** when one was targeted or under the
  mouse. It now says that no player is targeted.
- **A round of the player search could end with a group never searched,** when the level bands changed, or another
  recruiter took over a group, while an answer was on its way.
- **The guild lead's lower limit for the chat history** was applied only at login and logout. It now also holds while you
  play.
- **Members were recorded as having left, and joining again,** when the game could not deliver the whole guild roster, for
  example at login or in a boss fight. An incomplete roster no longer counts anybody as gone or as a new recruit.
- **Recruiting learned the wrong hours.** A join is now credited to the hour in which you whispered the person, not to the
  hour in which they joined. A person who declines the invitation and then says no counts as one decline.
- **An error in boss fights** when the addon watched public channels for people who are looking for a guild.
- **A full contact history forgot people who had declined or joined**, so they could be whispered again. Those who may be
  asked again anyway are now forgotten first. A full history also no longer sorts itself and warns at every whisper.
- **The trim after login could remove a person you had just whispered**, when a fight had delayed it. Old replies that you
  had closed no longer keep a contact for ever.
- **A refused message of the day was reported as set** when the new message began with the words of the old one.
- **Automatic greetings that the game refused were lost after the first time.** Each one goes to the recruiting queue now.
- **A new member could be left without a guild-chat greeting** when two greetings went out together: the first one's own
  line was read as somebody else's greeting. A line for several people now also says the guild master's member numbers.
- **A press without a usable whisper template told the other recruiters that the person had been contacted.** Nothing is
  announced when nothing is sent.
- **Every whisper button could stay switched off** after the game refused a later line of a message in several lines.
- **A Promote, Demote or Kick macro stopped after its first batch** when that batch took effect during a fight. The next
  batch is loaded after the fight. A name that the server once refused also gets its second try in every run again.
- **The Info message stops** when the server says that the person is not online; every line used to bring an error.
- **People stayed in the recruiting queue after they had been removed from the guild or put on the watch list**, when
  two or more of them waited one behind the other. All of them leave the queue now.
- **An invite could wait for ever.** When a second invite went out before the first was answered, the first row went on
  counting and never read "no answer". Each row's wait now ends by itself.
- **A person another recruiter had contacted could stay in the queue** when the queue knew them by name without a realm,
  and a lead lost to another recruiter could still be announced as held.
- **Cancel on the invite bar did not hold.** With an invite still out, the answer to it opened the bar again with the next
  person. The bar now stays closed until the next invite.
- **A whisper that the game hides raised a Lua error** (chat is hidden during a boss fight, a keystone or a PvP match) in
  the check for requests not to be removed, in the reply tracker and in the watch list. Such a whisper is counted for
  `/gk diag` and left to the game's own chat.
- **The Roster bar stayed see-through** after a change to MelloUI's default skin, until its next redraw.
- **Picks on the Remove, Promote and Demote pages could vanish** when the game sent a roster that was still arriving. They
  are now checked only against a whole one.
- **"Tick the marked", "Tick the inactive" and "Tick the due" ticked people your rank cannot act on.** They and their counts
  now leave them out.
- **A date typed in the Joined filter could undo the choice pressed after it**, and Escape saved it. Neither happens now.
- **The Roster bar could stay on someone just unticked.** Ticks, Clear and Skip on the Remove, Promote and Demote pages did
  not reach the bar, which kept its last person for up to a minute. It now follows each change at once.
- **Saving an exception rule moved its end.** A rule that had ended started again for a day, and any other gained up to a
  day on every save. The end now stays unless days are typed, and an ended rule says that it has ended.
- **Tab or Reply again in the queue's reply box erased the text** when it stayed on the same person.
- **Escape in the "seconds between presses" box saved the number.** It now puts the old one back.
- **"People to remember" offered numbers it then refused.** The slider starts at the lowest number it can save.
- **The Roster bar's tooltip said "Roster clear" while it waited for a press to show.** It now says what the button says.
- **A rule could reach more people than its form showed.** A condition that was ticked but left empty was dropped when the
  rule was saved, and "Only these ranks" with no rank ticked became every rank. Save now refuses and says which is empty.
- **`/gkeeper keep <name> until Friday` took the member's protection away.** A date it could not read was left out, and the
  line became the bare toggle. It now refuses what it cannot read, a day that has passed and a day that does not exist.
- **"Extend" could shorten a kick exception.** A permanent one, or one with more time left than the chosen length, was cut
  to that length (30 days unless another was pressed). Clicking a person in the list now fills in the time they have
  left.
- **The Records page could jump down a new list.** After scrolling, another view, tab or search kept the scroll bar where
  it was. Each now starts at the top.
- **A kick exception for a main's alts also covered other people**, when the main's name was part of a longer accented or
  Cyrillic name in a note ("Ana" in "Anaïs").
- **Typing in one whisper of the Info message could overwrite another.** After Remove on an earlier whisper, or a scroll,
  the box with the cursor kept its old words but belonged to a different whisper. It now shows the one it holds.
- **Enter in an emptied "keep for" box on the Chat page deleted guild chat history.** The empty box was taken as the
  default of 7 days. It now changes nothing.
- **A reply could go to the wrong person.** When someone declined while you were typing to them, the box emptied and moved
  to the next person with the cursor still in it. Words already typed now stay with the person they are for.
- **The recruiting bar was missing for the whole session after a reload in combat**, and the queue and whisper windows
  forgot their places. They now appear at once and go to their saved places when the fight ends.
- **A chat lead was dropped as "not found" when the server did not answer the level check.** It now gets a second try.
- **The Sync log lost its selection before it could be copied**, and both sync pages were redrawn while closed.
- **`/gkeeper note` took only the first word of a two-word Cyrillic or accented name.**
- **The Data page discarded a number typed in one box when Enter was pressed in another**, and "Press again to clear" on
  the Chat page stayed after its ten seconds.
- **A long whisper in accented or Cyrillic letters was sent too long for one whisper.** The reply boxes count letters
  and the game counts bytes, so more than 127 Cyrillic letters did not fit, and the box was emptied all the same. The
  whisper window and the queue's reply box now send such a text as several whispers, cut between words.
- **A shortened text could end in half an accented letter**, drawn as a box: template names on the Stats page, the
  lists that `/gkeeper` prints and the sync log.
- **A helper's setup for one guild also limited their characters in another guild**, down to a guild master who could
  not remove or promote anyone, and whispers sent for the other guild were in the results. A setup now applies only in
  its own guild, and the results hold only that guild's acts.
- **Taking in a helper's older results could make someone whispered two days ago eligible again.** A later contact of
  your own, and its pitch, now stand.
- **Results from two characters of one helper counted every whisper twice.**
- **A new pitch took over the sends and joins of a deleted one** when the deleted one was the last in the list.
- **A second recruiter setup could leave the old lowest level in place** when the whole level range moved up.
- **Results for a level band cut by the search window were always discarded** (15-20 of a band 11-20).
- **A long kick exception reason could end in half an accented letter.**
- **The whisper window forgot where it was moved** at every reload. It now opens where it was left, as the queue and the
  Roster window do.

### Changed

- **The public chat watch has a switch and a box for its phrases** on the Searching page. It was on by default, and only
  typed commands could change it.
- **The three roster switches say what they do.** "Promote on tenure" and its companions switch on all your rules of that
  kind, so they are now "Use promote rules", "Use demote rules" and "Use remove rules". Their help no longer mentions a
  grace period that is not on the page.
- **GuildKeeper GM is part of GuildKeeper.** The private `GuildKeeper_GM` folder held the guild lead's pages; its 12 modules and the words of its 5 locale files are GuildKeeper's own, and the folder is a data-only stub that can be removed after one login.
  - Carried into `GuildKeeperDB` once: the guild lead setting, the Discord invite (`lead.discordInvite`), the guild's earlier wordings (`lead.wordings`, which GuildKeeper Whispers reads to recognise older messages), and the hand-written kick exceptions, which go into the exception list that is shared with the officers. A name that the list already holds, a removal included, is not written over, and an exception whose end has passed is not carried.
  - An install that has the folder but does not load it (unticked in the AddOns list) is told so at login.
  - The exact join times that `chat-archive` writes are `Data/JoinTimes.lua` of this folder, gitignored and in no zip; `Tests/cs/Checks/Package.cs` refuses a zip that holds the file or a name from it. MechaBot writes an empty placeholder while the file is absent.
  - A comment in `Pipeline/Welcome.lua` named two members; the packager's search for the names in `Data/JoinTimes.lua` found it, and the names are removed.
  - The About page describes the guild lead's pages too, so its paragraphs scroll (`UI/Settings.lua`); without that they ran past the page's lower edge in all five languages.
  - The refusals that named `Data/KickExceptions.lua` name `/gk unexempt` instead, which now takes those exceptions off.
  - A full restart of the game is needed: `/reload` does not load new files.
- **The AddOns list says which entries are not needed.** Two reports from the guild lead's own list (2026-12-20): Kicker was unticked while the Remove Members button still worked, and a retired entry looked like a live addon.
  - GuildKeeper Kicker, Promoter, Recruiter and Welcomer: the tooltip (`## Notes`) now says that Guild lead mode switches the feature on itself, so the entry can stay unticked with it on. Nothing about which features are on has changed.
  - The GuildKeeper Chat stub is titled "GuildKeeper Chat (moved into GuildKeeper)", as the other retired entries are.

## [0.15.31]

### Fixed

- **A rule from "All ranks" with a target rank moved people past it.** A promotion to rank 4 also promoted members at
  rank 4 and above, and a demotion to rank 5 also demoted members at rank 5 and below. Only members on the far side of
  the target rank are matched now.
- **A kick macro could still hold a member who had just been made a kick exception.** Any roster update between arming
  the macro and pressing it disconnected GuildKeeper from the macro; on a long list the next batch then never loaded
  and the removals were not recorded.
- **A kick exception for a name of 49 bytes** (two parts of 12 Cyrillic letters) was saved but did not protect.
- **"Skip this one" pressed while a promotion or demotion waited for the roster offered the same person again**, so a
  second press changed the rank twice. Skip now does nothing until the roster has answered (8 seconds at most).
- **Saving an edited rule switched it back on** when it had been unticked while its form was open.
- **A Lua error on the exceptions Rules tab** when a new rule ended in `off`; the rule could not be saved.
- **A window dragged or resized as a fight began stayed attached to the cursor**: the recruiting bar, the recruiting
  queue and the Roster bar.
- **The Remove Members page returned to Members after every fight.** It returns to the sub-tab that was open.

## [0.15.30]

### Fixed

- **A Lua error at the start of combat with the Roster window open** ("Invalid frame handle", the guild lead's report of 2026-12-22). The window hides itself in combat through the client's secure code, which refuses a window that is not protected, and the Roster window is protected only while it holds a Promote, Demote or Remove button. Without one, the error came up and the window stayed open.
  - `UI/RosterWindow.lua`: the window is hidden on `PLAYER_REGEN_DISABLED`, just before the lockdown, on every page, and reopens after combat as before; the secure snippet acts only on a protected window.
  - `Tests/run.lua` (5 checks; 2 failed before the fix).
  - What's new in five languages (`WN_GK_H_ROSTERCOMBAT`, `WN_GK_ROSTERCOMBAT`, `WN_GK_ROSTERCOMBAT_NOW`). Nothing else changes for a member.

## [0.15.29]

### Fixed

- **After a /who search that the server did not answer, the game kept sending /who results to the Who window** (task:guildkeeper-third-party-addon-compatibility). GuildKeeper switches `C_FriendList.SetWhoToUi` on before each of its searches and off when the answer arrives; the 8-second timeout did not switch it off, so it stayed on until the next answered search. During that time the player's own `/who` opened the Who window and printed nothing in chat, and LayerSwap, which uses the same flag for its own search, worked against a setting it did not choose.
  - `Sources/Who.lua`: the timeout of `Who.Query` and of `Who.Lookup` calls `SetWhoToUi(false)`.
  - `Tests/who-flag.lua` (12 checks; 2 failed before the fix).
  - What's new in five languages (`WN_GK_H_WHOFLAG`, `WN_GK_WHOFLAG`, `WN_GK_WHOFLAG_ADDONS`). Nothing else changes for a member.

### Added

- **A headless check of GuildKeeper beside other addons** (task:guildkeeper-third-party-addon-compatibility). `Tests/compat/run.sh <addons-root>` loads GuildKeeper, Chat, Kicker and Recruiter alone, with each addon found under the root, and with all of them, under LuaJIT with a sandbox and a tolerant fake client for the other addons' code. It records Lua errors, names written by two addons, shared hooks and chat filters, library versions, server queries, and time and memory per addon, and it compares GuildKeeper's behaviour probes with the run alone. Its `README.md` states what it cannot show (taint, secure frames, XML layout, the real cost of the other addons' code). The other addons' sources are never kept in this repository.

## [0.15.28]

### Added

- **The kick queue and the kick log** (task:wow-kick-queue; first released here). With the kick capability on (GuildKeeper Kicker), the Remove page of the Roster window has three tabs: Members, Kick Queue (N) and Kick Log (M).
  - `Roster/KickQueue.lua`: the queue of members waiting to be removed, first in, first out, in this guild's saved `kickMarks` (the list that Remove Members and the Roster button already use, so there is one list everywhere), each entry with who queued it, when and an optional reason of up to 160 bytes. A member kept by a kick exception is refused. The completed-kick log (`kickQueueLog`, the newest 200) records who was removed, by whom, when and why once the member has left the roster.
  - `UI/KickQueueFrame.lua`, `UI/DemoteFrame.lua`: the Kick Queue tab (name and reason boxes, Add, Remove, Skip, Remove gone, and the long secure button "Kick next", one `/gremove` per press, enabled for the first queued member that the player's rank may remove) and the Kick Log tab. "Add to kick queue" is on the right-click menu of a Members row and of a member in the game's Communities guild roster.
  - `UI/RosterCommands.lua`: `/gkeeper kickqueue` and `/gk kq` (`add`, `remove`, `list`, `log`, `clear`, or `<Name> -- reason`), offered only while the kick capability is on.
  - `Tests/kickqueue.lua`; what's new in five languages (`WN_GK_H_KICKQUEUE`, `WN_GK_KICKQUEUE`, `WN_GK_KICKQUEUE_ADD`, `WN_GK_KICKQUEUE_NEXT`).

### Fixed

- **A public install showed an "Error loading" message at login for `Data/WatchListSeed.lua` and `Data/DiscordClaimsSeed.lua`** (task:guildkeeper-kick-queue-seed-load-error). `GuildKeeper.toc` listed the seed files and no public zip holds them, so the client reported each listed file that was absent.
  - `Tests/cs/Checks/Package.cs`: `ShippedToc` removes the never-shipped seed files (those two and `Data/KickQueueSeed.lua`) from the `.toc` that a zip ships. Only the seeds are removed: any other listed file that is absent stays listed and fails the build.
  - `Tests/cs/Checks/InstalledCheck.cs`: the `installed-check` command reports every file that an installed GuildKeeper folder's `.toc` lists and the folder does not hold.
  - What's new in five languages (`WN_GK_H_SEEDLOAD`, `WN_GK_SEEDLOAD`). Nothing else changes for a member.

## [0.15.27]

### Fixed

- **Each roster update, the census sweep and the observer looked the client's roster calls up again for every one of 900 rows** (task:wow-addon-performance-rounds-personal, addon performance round 24). They are the two largest steady handlers every member runs.
  - `Roster/Census.lua` and `Tracking/Observer.lua`: `GetGuildRosterInfo`, `IsSecret` and `GetGuildRosterLastOnline` are taken once for the whole read, not looked up on `GK.API` for each row. A sweep made about 2,400 lookups and the observer 1,800; each now makes 8 and 3. Nothing else changed: the handler order is as it was (the observer first, so it still sees a join before the census absorbs it), and both still read every row.
  - Measured over the 900-member replay, no page open, three runs: census sweep 7.9 to 8.0 ms a minute -> 7.3 ms; observer 3.3 to 3.5 ms -> 2.6 ms.
  - `Tests/roster-read-load.lua` (6 checks): the lookup counts above (failed first on 0.15.26 at 2,405 and 1,801), and over 25 random guilds of 60 changes each (joins, departures, renames, rank, level and online changes, partial reads), in both handler orders and with only one of the two readers run, the census and the observer answer as a plain model of the roster says.

## [0.15.26]

### Fixed

- **The rules pass (the once-a-minute ready counts behind the Roster button's next click, and each refresh of an open Remove, Promote or Demote page) built about 1.4 KB of tables for every member in a guild with rules written** (task:wow-addon-performance-rounds-personal, addon performance round 23).
  - `Roster/Policy.lua`: `Policy.Evaluate` no longer makes a table for the order of the three actions (a module constant), for the held list (made only for the first action that cannot be judged), for each action's matches (the first match and the first later one that aims at a different rank are kept, which is all the contradiction check read) or for the nearest miss (four locals); `PassOnce` counts a verdict under its action without a one-item table. `Policy.RuleException` lists the exception rules in force once for the pass (`Roster/ExceptionRules.lua`: `R.SparesFrom`, `R.Spares` unchanged), where `R.Active` copied and sorted the saved rules for every member; with none in force nothing is remembered per member.
  - Measured over 900 members, one cold names-only pass, best of 15: five rules written 2.29 to 2.32 ms and 1,226 KB -> 1.70 to 1.79 ms and 467 KB; no rule written 1.35 to 1.42 ms and 751 KB -> 0.94 to 0.95 ms and 306 KB. An open Remove or Promote page's roster-update handler in the same replay: about 200 ms a minute, worst call 12 to 13 ms -> about 168 ms, worst 10 ms.
  - One difference by design: the list of exception rules in force is taken when the pass first asks, so a rule that ends during a pass (a fraction of a millisecond) no longer changes the answer part-way through.
  - `Tests/policy-lean-evaluate.lua` (5 checks): one `Active` call for a pass (652 before); the garbage of a pass at most four fifths of 0.15.25's; over 60 random guilds with random rules, switches, permissions, exemptions, kick exceptions and exception rules, both the names-only and the full pass answer exactly what 0.15.25's `Evaluate` and `PassOnce` (kept in the test) answered, field by field. `Tests/flood-probe.lua` takes `PROBE_RULES=1` (five rules written, as `states-probe.lua` does); `states-probe.lua` takes `PROBE_SITES=n`.

## [0.15.25]

### Fixed

- **The once-a-minute ready counts (the Roster button's next click and the counts on the roster pages) worked out a promotion text and a spared list for every member that nothing reads** (task:wow-addon-performance-rounds-personal, addon performance round 22).
  - `Roster/Roster.lua`: `Roster.ReadyCounts` asks `Policy.Pass` for the names-only pass (`namesOnly`, from 0.15.18), which leaves out each verdict's `promotion` text and the `spared` list. The counts, the cached plan's lists and standings,
    and the names the bar proposes are the same; `Roster.Standings` and the pages that show a promotion text or the spared members still ask for the full pass.
  - Measured with five rules written over 900 members, one cold `Roster.ReadyPlan`, best of 15: 3.54 to 3.63 ms -> 2.26 to 2.35 ms, 1,587 KB -> 1,227 KB of garbage. With no rule written the call is unchanged (there is no text or spared list to leave out).
  - `Tests/ready-counts-lean-load.lua` (4 checks): no promotion text and no spared list during the ready counts (900 and 900 before); over 40 random guilds with random rules, switches, permissions, exemptions and exceptions the counts and the plan's lists
    and standings equal those of a full pass.

## [0.15.24]

### Fixed

- **Every guild chat line made GuildKeeper build and discard about 1.4 KB of tables, closures and strings before it kept its 130-byte line** (task:wow-addon-performance-rounds-personal, addon performance round 21).
  - `Chat/Recorder.lua`: the event handler refills one table of its own for the event's arguments (was a new table of nine fields per line); `CR.MetaOf(x, channel)` writes the detail field
    directly, the same text as `CR.EncodeMeta(CR.Meta(x, channel))` with no table or closure (the line's `pcall` takes the function, not a new closure); `CR.Encode` joins its fields with one
    concatenation, not a table handed to `table.concat`; the event's short name is looked up, not worked out by `gsub` for each line; a detail value with no separator is used as it is.
    `CR.Meta` and `CR.EncodeMeta` are unchanged for callers that use them.
  - Measured with the handler called 300 times and the collector stopped: about 1,450 bytes a line -> about 200 (the stored line included); flood minute (300 guild lines): the handler 237 to 294 KB -> 80 KB.
    The time per line is about the same (about 4 microseconds in the replay).
  - `Tests/chat-record-garbage-load.lua` (9 checks): `MetaOf` equals `EncodeMeta(Meta)` over 1,119,744 argument sets (secret values, separators, three Battle.net answers); `Encode` equals the old
    form in 144 cases; a handler line equals the old line byte for byte and carries nothing of the line before it; under 600 bytes of garbage a line.

## [0.15.23]

### Fixed

- **Every whisper made GuildKeeper build a list of all 900 member names before it read the whisper** (task:wow-addon-performance-rounds-personal, addon performance round 20).
  The leave-request check (`Roster/LeaveRequests.lua`) needs the names only to find whom a whisper or letter asks to spare, and almost every whisper has no absence in it.
  - `Leave.Detect` takes `members` as a list or as a function and calls the function only after the text has passed the empty, joke and absence checks. `Leave.OnWhisper` and
    `Leave.FromLetter` pass `Leave.MemberNames` itself. A list still works as before.
  - Measured on the flood minute (900 members, 60 whispers): that handler 6.3 to 7.0 ms and 826 to 1,001 KB -> 0.34 to 0.39 ms and 5 to 18 KB; the minute's total allocation 3.7 to 4.0 MB -> 2.8 to 3.1 MB.
  - `Tests/whisper-lazy-members-load.lua` (5 checks): ordinary whispers read the list 0 times (was once each); a whisper with an absence reads it once; the list and the function give the
    same answer over 78 text, sender and source combinations; the same exception, end and reason as 0.15.22.

## [0.15.22]

### Fixed

- **Every login built all 18 pages of the settings panel, 436 frames, though a member opens one page a session or none** (task:wow-addon-performance-rounds-personal,
  addon performance round 19). The panel asked every module for its page when the addon enabled, which built each page's widgets.
  - `UI/Settings.lua`: the panel is given a plain host frame for each module page and the module is asked for its page the first time that host
    is shown; the page is hosted in it (it fills the host, shows and hides with it, and its own refresh on show runs as before), and the settings
    system's `OnRefresh`, `OnCommit` and `OnDefault` are forwarded to it. A page its module had built earlier is the same page. A page that raises when built is warned
    like a module. The 18 entries, their order and their keys are unchanged. The recruiting pools (Whispers, Welcomes, Info Message, Flyer) are still built at login.
  - `UI/RulesFrame.lua`, `UI/StatsFrame.lua`, `UI/BandsFrame.lua` and `GuildKeeper_GM/UI/ClaimsFrame.lua` no longer build their page when they enable
    (`StatsFrame.IsShown` answers false, not nil, with no page yet).
  - Measured on the replay (900 members): frames made at login 443 -> 136; the addon's enable step 9.5 to 11.4 ms -> 2.7 to 2.9 ms; the replay's Lua memory after
    enabling 15.7 MB -> 7.0 MB (most of it the test harness's fake frames, which are far larger than the client's). `Tests/settings-lazy-pages-load.lua` (15 checks).
  - `Tests/guildwatch-load.lua` holds the collector off for its measured minute: its figure moved from 1.0 to 3.1 ms with how much else was alive in the replay.

## [0.15.21]

### Fixed

- **Every guild roster update walked all 900 member records to number the members, though almost none needed a number** (task:wow-addon-performance-rounds-personal,
  addon performance round 18). `Census.Sweep` ended with `Census.NumberJoins`, which looks through every record for a member without a
  valid join number; only a new member can need one. It ran 30 times a minute with no page open, in the largest handler that every member runs.
  - `Roster/Census.lua`: the sweep reads each member's join number as it passes the record and calls the numbering only when it added a member,
    found a member without a valid number (or one above the count), is the first sweep of that census table, or finds a count that is not the one
    the last numbering left. The numbers, the count and the "joined" announcement are unchanged.
  - Measured on the replay (900 members, an update every 2 s, 60 s): the census sweep 9.6 to 10.1 ms a minute -> 8.4 ms; one sweep 0.32 ms ->
    0.26 to 0.27 ms. `Tests/number-joins-skip-load.lua` (6 checks) counts the numberings (30 -> 1 over 30 unchanged sweeps) and compares the numbers and
    the count with numbering after every sweep over 40 random guilds (1,000 sweeps, with numbers and the count made invalid).

## [0.15.20]

### Fixed

- **Every guild roster update built a new table of all 900 present names in the observer** (task:wow-addon-performance-rounds-personal,
  addon performance round 17). The observer reads the roster's names to find who joined and who left since the update before;
  each update built the table anew, 24 KB of garbage at 900 members, 0.72 MB a minute with an update every 2 s, in a handler that
  runs for every member with no page open.
  - `Tracking/Observer.lua`: the names are read into the table kept from two updates ago, emptied first, and the two swap places
    (`spare` and `roster`). A read that fails part-way costs one new table and nothing else. The comparison, the joins and
    departures it reports, `IsGuildMember` and the ledger calls are unchanged.
  - Measured on the replay (900 members, an update every 2 s, 60 s): the observer's roster handler 723 KB of garbage a minute ->
    25 KB (the first update's table), 4.2 to 4.3 ms -> 3.7 to 4.0 ms; one unchanged update allocates 24.1 KB -> under 2 KB.
    `Tests/observer-present-load.lua` (5 checks) counts the allocation and compares the observer's answers with the roster over 60
    random guilds (720 updates, 736 joins, 1,154 leaves).
  - Also added, not part of the release: `Tests/memory-probe.lua` (startup time and Lua memory at 900 members) and
    `Tests/flood-probe.lua` (a minute of other addons' messages, guild chat, whispers and combat flags).

## [0.15.19]

### Fixed

- **With the Promote page open, its "Next rank" column worked out each member's promotion rule up to three times** (task:wow-addon-performance-rounds-personal,
  addon performance round 16). `Demote.NextText` asked `Policy.Promotion` for the member's rule, asked again through
  `Policy.PromotionText` for a member who was due, and `UI/DemoteFrame.lua` asked a third time through `Policy.PromotionText` for
  the row's tooltip, together with a second `Census.Find`.
  - `Roster/Policy.lua`: `Policy.PromotionTextOf(p)` writes the words from a promotion already worked out;
    `Policy.PromotionText(record, context)` is unchanged in what it answers.
  - `Roster/Demote.lua` `Demote.NextText` works the rule out once, sets `rec.promotionFull` (the tooltip text; cleared when the
    member is not on the census) and builds the short text from the same answer. `UI/DemoteFrame.lua` no longer asks again.
  - Measured on the replay (900 members, five rules): the column's work for one redraw 2.9 to 3.1 ms -> 1.65 ms (best of five,
    twice each); `Policy.Promotion` calls for the page 1 per member instead of 2 or 3. `Tests/promotion-share-load.lua` (4 checks)
    compares the short text, the full text and the sort order with the old three-working-out code over 40 random guilds (2,400
    rows) and counts the calls; four mutants of the new code are each caught.
  - Left for the next round: `Evaluate` and `ExclusionReason` per member in the rules pass, `Demote.ReadRoster`'s sort and
    `Demote.Sort`'s second sort, `Demote.SetWhy`'s exception key for every member.

## [0.15.18]

### Fixed

- **With the Remove or Promote page open, every roster update ran the whole rules pass for 900 members with the work of a full summary: three to six settings read again for each member, a promotion text and a spared-members check that the page never shows** (task:wow-addon-performance-rounds-personal,
  addon performance round 15). The page asks for one list of names (`Demote.InactiveNames`, `Demote.DueNames`) through
  `Policy.Pass`; round 14 left the pass as the largest part of the handler (about 40 percent of its instructions in a guild
  with five rules written).
  - `Roster/Policy.lua` `Policy.Context` now samples the settings every verdict reads (`roster.promoteEnabled`,
    `roster.demoteEnabled`, `roster.kickEnabled`, `roster.keepTag`, `roster.scanOfficerNotes`) once, beside the permissions and
    rules it already sampled; `Evaluate`, `ExclusionReason` and `Spared` read that copy. A context built by hand without it
    reads each setting when asked, as before. `Config.Get` calls in a full pass over 900 members: 3,730 -> 5.
  - `Policy.Pass(guildKey, now, namesOnly)`: a third argument leaves out each verdict's `promotion` text and the `spared`
    list, which only the standings summary reads. `Demote.InactiveNames` and `Demote.ProposedNames` pass it. Every other
    caller gets the full answer.
  - Measured on the replay (900 members, five rules, a roster update every 2 s, one minute, three runs each): Remove page
    handler 262 to 265 ms -> 182 to 198 ms (worst call 14.6 to 17.2 ms -> 7.5 to 11.2 ms); Promote 295 to 305 ms -> 236 to 257 ms
    (worst call 17.4 to 21.5 ms, unchanged: the Next rank text decides it). One names-only pass: 4.3 ms -> 2.2 ms.
    `Tests/policy-pass-lean-load.lua` (9 checks) failed 6 of 9 on 0.15.17; every kept setting was changed in turn, and each
    change fails a check. A checksum of the full passes over 40 random guilds (random rules, switches, keep tags, permissions,
    exemptions and exceptions) is the same on 0.15.17 and now.
  - Left for the next round: the Promote page's Next rank text (`Demote.NextText` and `Policy.PromotionText` each work out
    `Policy.Promotion` again, three times a member), `Demote.ReadRoster`'s sort and `Demote.Sort`'s second sort.

## [0.15.17]

### Fixed

- **With the Remove or Promote page open, every roster update sorted all the current members again, about 9,000 comparisons, 0.7 to 1 ms and 160 KB of garbage a call at 900 members, though no join date or place had changed** (task:wow-addon-performance-rounds-personal,
  addon performance round 14). The page works out its removal or promotion list through `Policy.Pass`, which starts from
  `Census.Current`, and that filtered the census and sorted it with `Census.JoinsBefore` on every call. Round 13 left it as
  the largest single block in the handler's profile (about a ninth of its instructions).
  - `Roster/Census.lua` `Census.Current`: keeps its sorted list in memory, with what `Census.JoinsBefore` reads from each
    member (join time, whether the event log's place is a table and its read and position, first sighting, name), and
    returns a copy of it while one pass over the census finds all of that the same and the same number of current members.
    Any difference sorts again, so the list is the fresh one. The copy is the caller's to change. Nothing is saved to the
    saved data.
  - Measured on the replay (900 members, a roster update every 2 s, one minute, three runs each): Promote page handler
    194 to 198 ms -> 155 to 168 ms; Remove 203 to 235 ms -> 178 to 190 ms; Demote page unchanged (it does not run the
    rules). One unchanged read of 900 members: 0.35 ms -> 0.01 ms. `Tests/census-current-cache-load.lua` (16 checks) failed 2
    of 12 on 0.15.16 (the comparison count of nine reads and of a read after fields the order does not use changed).
  - Left for the next round: the rules pass itself (`Policy.Evaluate` reads three `roster.<action>Enabled` settings for every
    member, about a fifth of a pass), `Demote.ReadRoster`'s sort and `Demote.Sort`'s second sort of an already ordered list.

## [0.15.16]

### Fixed

- **With the Remove, Promote or Demote page open, every roster update worked out every member's place in the guild again, about 4 ms and 300 KB of garbage a call at 900 members, though nobody had joined or left** (task:wow-addon-performance-rounds-personal,
  addon performance round 13). The page's roster handler reads the roster through `Demote.ReadRoster`, and that asked
  `Census.JoinPlaces` for the "#" column: a hash for each member without a settled join time and two sorts, on every
  update. Round 12 had left this as the biggest part of the 7 to 11 ms an update that an open page still cost.
  - `Roster/Census.lua` `Census.JoinPlaces`: keeps its last answer in memory and uses it again while every input of
    `Census.JoinOrder` is the same: for each current member the name, join time, first sighting, grade, the event log's
    read and place, first guild message, welcome, and whether the clock has passed the event log's 30 days (the one place
    the time of the read matters). One pass over the members compares them; any difference works the places out again, so
    the answer is always the fresh one. Nothing is saved to the saved data. The tables returned are the kept ones: callers
    read them and do not write to them (all three do).
  - Measured on the replay (900 members, a roster update every 2 s, one minute, best of runs): Demote page handler
    207 to 218 ms -> 72 to 77 ms, worst call 8.8 to 9.6 -> 4.8 to 5.3 ms, 23 MB -> 14 MB of garbage; Promote 318 to 323 ->
    196 to 203 ms; Remove 353 to 355 -> 220 to 228 ms. One unchanged read of the join places: 4.4 ms -> 0.07 ms; the roster
    read 5.5 -> 1.1 ms. `Tests/join-places-cache-load.lua`
    (7 checks) failed 1 of 4 on 0.15.15 (the hash count) before the checks for each kind of change were added.
  - Left for the next round: `Demote.ReadRoster`'s own loop (about 1 ms), `Demote.InactiveNames` (a whole `Policy.Pass`,
    2.7 ms) and, on Promote, the Next rank text for every member.

## [0.15.15]

### Fixed

- **With the Remove, Promote or Demote page open, every roster update read the merged kick exceptions again for each member: 901 reads, 68 ms at worst, 73 MB of garbage a minute at 900 members** (task:wow-addon-performance-rounds-personal,
  addon performance round 12). The page's roster handler works its list out again at each update. `Demote.SetWhy`
  (the Remove page's Why column) and `Demote.MarkedNames` ask `Policy.KickException` about every member, and outside a
  rules pass each answer rebuilt the merged list from the kick-exceptions file, a helper's setup and the in-game store.
  The round 11 probe missed it because its guild had nothing to kick or promote and no page was open; this round
  varied the state (kick list picked, Roster, Standings, Exceptions, Remove, Promote and Demote pages open).
  - `Roster/Policy.lua`: `Policy.Batch(fn, ...)` builds the merged exceptions once for the whole call, nests inside a
    pass or another batch, and drops them when the outermost call ends, also on an error.
  - `UI/DemoteFrame.lua` `UI.Shown` and `Roster/Demote.lua` `Demote.MarkedNames` run inside a batch.
  - Measured on the replay (900 members, a roster update every 2 s, one minute, Remove page open, best of runs):
    the page's handler 1,139 ms -> 331 ms, worst call 68 ms -> 16 ms, 73.7 MB -> 19.8 MB of garbage, 901 builds of the
    merged list per update -> 1. `Tests/exceptions-batch-load.lua` (8 checks) failed 1 of 8 on 0.15.14.
  - Left for the next round: the Promote and Demote pages (about 7 to 10 ms a roster update: `Demote.ReadRoster`
    with `Census.JoinPlaces`, and the Next rank text for every member), and the Remove page's own 11 ms.

## [0.15.14]

### Fixed

- **Reading the join places compared every member with every other member whose join window overlapped, 404,550 comparisons and about 8 ms at 900 members** (task:wow-addon-performance-rounds-personal,
  addon performance round 11). `Census.JoinPlaces` (the roster's "#" column) asks `Census.ApproximatePlaces` which
  places are only approximate, and a member whose join date is a floor (grade `since`) has a window open to the past,
  so in a guild of such members every pair overlaps. The same call is made by `Demote.ReadRoster`, which the Roster
  bar runs once a minute for a member who removes or promotes (and by the Roster, Standings and Exceptions pages when
  they open): the largest single call the replay found, 8.8 to 9.8 ms against the 8 ms (half a frame) line.
  - `Roster/Census.lua`: a member already marked approximate needs no partner of its own, so the inner loop looks only
    at members not yet marked (a skip list of the next unmarked index). The set marked, and so every place and its
    grade ("exact", "welcome", "message", "random"), is the pairwise loop's.
  - `/gkeeper perf` prints how many roster updates the game sent in the time measured and the average gap (the fewest
    calls any roster handler had, because one line shared by three pages is charged three times).
  - Measured on the replay (900 members, all floors, best of five): `Census.JoinPlaces` 8.5 to 9.3 ms -> 1.6 to 1.8 ms;
    `Demote.ReadRoster` 9.2 to 9.8 ms -> 2.3 to 2.6 ms; pair tests 809,100 `joinLog` reads -> 1,798.
    `Tests/join-places-load.lua` (4 checks, and 60 random guilds against the old loop kept as the reference) failed 1
    of 4 on 0.15.13.
  - Left for the next round: the Observer's twin set of present names (24 KB a roster update) and the 710 KB that
    `Demote.ReadRoster` builds once a minute.

## [0.15.13]

### Fixed

- **Every roster update made the census build a table of every member's name, about 24 KB of garbage at 900 members** (task:wow-addon-performance-rounds-personal,
  addon performance round 10). `Census.Sweep` ran for each `GUILD_ROSTER_UPDATE`. Besides reading each row it built a
  table of the names present (to find who had left), counted the whole census twice with `pairs` (before and after, to
  say how many were new) and made a list for joiners that is nearly always empty. At an update every 2 s that is 1.4 MB
  of garbage a minute for the client to collect, which the replay's CPU time understates.
  - `Roster/Census.lua`: the names are kept between sweeps in one table per census table (a weak key), each stamped with
    the number of the sweep that saw it, so a member is present when the stamp is this sweep's. The table starts over
    when it holds twice what the census does (names trimmed away), so it cannot grow for ever. Joiners are counted as
    `Upsert` creates them, the first-look test is `next(members) == nil`, and the joiners list is made only when there is
    a joiner. What a sweep returns, which members it marks as left, the bus message for a joiner and every other use of
    the census are unchanged. `Census.SweepStateSize` reports the table's size for tests.
  - Measured on the replay (900 members): garbage a sweep 24.2 KB -> 0.1 to 0.3 KB; a sweep 61 to 72 microseconds ->
    36 to 39 microseconds (best of five runs of 100, three runs each); the census handler over the probe minute (30
    updates, one member signing in or out each time, nine runs against nine on a busy machine) best 1.70 ms -> 1.25 ms.
    `Tests/census-sweep-load.lua` (10 checks) failed 1 of its 10 on 0.15.12 (the garbage check).
  - Left for the next round: the Observer's twin set (24 KB a roster update) and the Roster bar's once-a-minute
    working-out (2 to 3.7 ms).

## [0.15.12]

### Fixed

- **A guild chat line from a sender spelled with a realm searched the whole roster, lower-casing every name** (task:wow-addon-performance-rounds-personal,
  addon performance round 9). `Census.Find` answers a name the census does not hold as written ("Member5-Normal"
  against "Member5") by looking for the earliest-joined current member of that short name. Round 3 took the sort out of
  that; what remained was the search itself: all 900 names lower-cased and compared, for every guild line (the chat
  recorder asks through `Census.NoteSpoke`), about 0.06 ms a line and 108,000 lower-casings for 120 lines.
  - `Roster/Census.lua`: an index from each lower-case short name to the members of that name, one for each census table
    (a weak key, so a replaced census takes its index with it), made when `Find` first needs it and dropped when `Upsert`
    adds a member. `Find` checks what it finds (the record is still in the census, its name still matches) and falls
    back to the search it replaced when the index is out of date, finds nobody, or finds only members who have left, so
    an answer of nobody is never the index's guess. Which member is returned (the earliest joined of that name, not
    left) is unchanged. `Census.ForgetIndex(members)` is for any code that adds a record by other means than `Upsert`
    (there is none in the addon; the round 3 test does).
  - Measured the same way: 120 guild lines from senders spelled with a realm, the recorder's handler 4.7 to 5.1 ms ->
    1.3 to 2.2 ms (five runs, best against best 4.7 -> 1.3); lower-casings in `Census.lua` 108,120 -> 240.
    `Tests/find-index-load.lua` (13 checks) failed 2 of its 13 on 0.15.11.
  - Left for the next round: the Census sweep's and the Observer's per-update set of present names (about 24 KB each a
    roster update at 900 members), and the Roster bar's once-a-minute working-out of its next click (about 2.5 ms).

## [0.15.11]

### Fixed

- **Three small scripts ran on every frame the game drew, and did nothing nearly all the time** (task:wow-addon-performance-rounds-personal,
  addon performance round 8). Rounds 1 to 7 timed events and timers, which a replay can time. A frame's `OnUpdate` script
  is different: the client calls it once for every frame it draws (60 to 144 times a second), before the script's first
  line runs. Three were installed for the whole session: `UI/Minimap.lua` (moves the button only while it is dragged),
  `UI/Pulse.lua` (counts a quarter of a second, then takes a step: the recruiting wait counter) and the roster tooltip's
  driver in `UI/StandingsFrame.lua` (looks at `GameTooltip`, which is hidden nearly all the time). A minute at 60 frames
  a second made 10,800 calls into the addon with nothing to do (their bodies alone 3.4 ms in LuaJIT's interpreter, the
  client's own cost of each call on top).
  - `UI/Minimap.lua`: `OnDragStart` installs the drag's script and `OnDragStop` removes it; no script at rest.
  - `UI/Pulse.lua`: the pulse is a timer that arms itself again every 0.25 s (`GK.After`), before it takes its step, so
    a raise inside the step cannot end it. The step, its notifications and the 0.25 s rhythm are the same; `/gkeeper perf`
    shows it as `Pulse step`.
  - `UI/StandingsFrame.lua`: the roster tooltip's driver frame is now a child of `GameTooltip`, so the client calls its
    script only while a tooltip is up (a child is shown only while its parent is). No hook on Blizzard's tooltip: the
    core's boundary rule `no-hook-outside-the-wrapper` allows none. The frame's own `OnShow` and `OnHide` clear what the
    step had seen, as it did itself when it found the tooltip hidden.
  - Measured the same way: OnUpdate calls in a minute at 60 frames a second 10,800 -> 0 (at 144 frames a second 25,920 ->
    0); the pulse's steps 240 -> about 240 (now a timer). `Tests/idle-frames-load.lua` (15 checks) failed 7 of its checks on
    0.15.9. `Tests/branch-gaps.lua`, `Tests/run.lua` and `Tests/whatsnew.lua` follow the new shape (a drag starts the
    script; the pulse is stepped by the clock).
  - Left for the next round: the Roster bar's once-a-minute working-out of its next click (about 2.5 ms) and the census
    sweep's per-update set of present names (about 24 KB of garbage a roster update at 900 members).

## [0.15.10]

### Fixed

- **The Candidate Queue window moved its title and buttons whenever rows were removed or added** (task:guildkeeper-queue-top-stays-put).
  The window grows and shrinks to fit its rows, and it was anchored at its centre, so a change of height moved the top
  edge up or down and the buttons with it.
  - `UI/QueueFrame.lua`: the window is anchored by its top-left corner (`PinTop`), before every change of height, at the
    end of a drag and when a resize starts or ends; only the bottom edge moves when the rows change.
  - The position is saved as `ui.queuePosition` (`Data/Config.lua`, `Core/Schema.lua`; a value of the same form the
    Roster window saves) and restored when the window is built, so a drag survives a reload. A window never dragged
    comes up horizontally centred, a fifth of the way down the screen.
  - `Tests/harness.lua` now has a `UIParent` (1920 x 1080) and frame edge readings (`GetLeft`, `GetTop`) for TOPLEFT
    and CENTER anchors; `Tests/run.lua` checks the top after removing rows, after adding rows, after a drag and after
    a reload (7 checks).

## [0.15.9]

### Fixed

- **Every guildmate's removals hello made GuildKeeper key the whole kick-exceptions list again** (task:wow-addon-performance-rounds-personal,
  addon performance round 6). Re-measured on 0.15.8 with the round 5 load (real hello frames, three kinds, sent back as
  if by 60 guildmates at three a second, over a 900-member roster with a roster update every 2 s; LuaJIT, interpreter
  only), the handler at `Core/Net.lua:625` was 10.5 to 19.9 ms a minute for 180 frames. Timing each part of a frame put
  the `K` subscriber (the removals' hello, `Core/ExceptionSync.lua` `OnHello`) at about 4.6 ms and the `W` subscriber
  at about 3.8 ms; the frame's own reading, `Share.Decode`, was only about 1.3 ms (round 5's guess that it was two
  fifths of a frame's cost was wrong). `OnHello` asks the store for its digest to compare one hash, and
  `Departures.Digest` also counts the removals that block now, which keys every name on the kick-exceptions list
  (`Departures.ExceptionIndex`, 17 names here) for each frame, and `OnHello` throws that count away.
  - `Data/Departures.lua`: `Departures.Digest(guildKey, hashOnly)`; with `hashOnly` it returns the count and the hash and
    leaves out the exceptions index and the blocking count. `Core/ExceptionSync.lua`: the live store's `Digest` passes
    the flag on, and `OnHello` and `Hello` (which send and compare only the count and the hash) ask for it. The hash,
    the count, what is sent and what is answered are the same; `/gk diag` still shows the blocking count.
  - Measured the same way: the name keys made in the minute 1,020 -> 0; the handler, best of six runs each, 10.5 ->
    8.2 ms a minute (middle of six, about 13.6 -> 9.5 ms; the machine was busy, so the spread is wide).
    `Tests/sync-load.lua` (29 checks) failed its new name-key count first on 0.15.8 (1,020).
  - Left for the next round: the `W` subscriber (the greeters' hello, `Pipeline/Welcome.lua`), about 3.8 ms for the same
    60 frames, and the guild index's rebuild after each roster update.

## [0.15.8]

### Fixed

- **Every guildmate's addon message made GuildKeeper work out the key of every member's name again** (task:wow-addon-performance-rounds-personal,
  addon performance round 5; the first measurement of `CHAT_MSG_ADDON`). A simulated load of real frames (the hello
  kinds H, K and W this core sends at login, sent back as if by 60 guildmates at three a second, over a 900-member roster
  with a roster update every 2 s; LuaJIT, interpreter only) charged 22.5 to 28.9 ms a minute to the handler at
  `Core/Net.lua:614` (180 frames). Each roster update marks the guild index stale, and the first frame after it rebuilt
  the index, which worked out `Net.NameKey` for all 900 names: three substitutions and a lower-casing each, about 84,000
  substitutions in the minute, for names that had not changed.
  - `Core/Net.lua`: `Net.NameKey` remembers its answer for each name (emptied past 4,096 names, so it cannot grow
    without bound). The answers are the same; the index is still rebuilt as often as before, now from remembered keys.
  - Measured the same way: the handler 22.5 to 28.9 ms -> 12.9 to 19.9 ms a minute over four runs each (the machine was
    busy, so the spread is wide; best against best, 22.5 -> 12.9 ms); substitutions in `Core/Net.lua` in the minute about
    86,700 -> 240. `Tests/sync-load.lua` (25 checks, in suites.txt) failed first on 0.15.7 (the substitution count and
    the rank-change check it was written with); it pins the key for realm, spacing, case, empty and non-string names,
    for a name seen twice and after thousands of others, and that the index still sees a rank change and a joiner.
  - Left for the next round: the rest of a frame's cost is reading it (`Core/Share.lua` `Read`, which takes a text one
    character at a time) and the rebuild's own 900 reads and tables.

## [0.15.7]

### Fixed

- **The watch list's roster check built and sorted every member each time** (task:wow-addon-performance-rounds-personal,
  addon performance round 4). `/gkeeper perf` over a replayed minute (a 900-member roster, a roster update every 2 s;
  LuaJIT, interpreter only) charged 7.2 ms to the timer at `Data/WatchList.lua:480`, 30 calls, the largest place in the
  core. Each call was `WatchList.CheckRoster`, which took `Census.Current()`, a list of every current member sorted in
  join order (about 9,000 comparisons), to visit names that were nearly all checked already against an unchanged list.
  - `Data/WatchList.lua`: `CheckRoster` reads the census's records directly, skips members who left, collects only the
    names that match the list, and puts those few in join order (`Census.JoinsBefore`, the order `Current` sorts by)
    before warning, so the warnings come in the order they did.
  - Measured the same way: the timer 7.2 ms -> 0.4 ms a minute (0.24 ms -> 0.014 ms a call); join-order comparisons in
    the minute 264,000 and more -> about 9,000 (the census's own once-a-minute work). `Tests/watchlist-load.lua` (7
    checks, in suites.txt) failed first on 0.15.6 (the comparing, and 10.1 ms against a 2 ms budget); five of its
    checks pin the answers: two listed members present are warned in join order, a member who left is not warned, a
    name already warned is not warned again, and a listed joiner is warned at the next check.

## [0.15.6]

### Fixed

- **Every guild chat line searched the whole roster for its speaker** (task:wow-addon-performance-rounds-personal, addon
  performance round 3). `/gkeeper perf` over a replayed minute (a 900-member roster, two guild lines a second; LuaJIT,
  interpreter only) charged 32.2 ms to the chat recorder's handler (`Chat/Recorder.lua`, shown as `Core/Core.lua:217`
  because `GK.OnIfPresent` registers it), 0.27 ms a line, the largest single place in the core. Nearly all of it was
  `Census.Find`, reached through `Census.NoteSpoke` for every line whose sender is spelled differently from the census
  key ("Name-Realm" against "Name"): it built the whole current list, sorted it in join order (1.17 million
  comparisons in the minute), and then scanned it for a lower-case name.
  - `Roster/Census.lua`: `Census.Find` makes one pass over the guild's records and keeps the earliest-joined current
    member of that name (`Census.JoinsBefore`, the order `Census.Current` sorts by), so the answer is the one it gave
    before and nothing is built or sorted.
  - Measured the same way: the handler 32.2 ms -> 5.8 ms a minute (0.048 ms a line); comparisons 1,172,040 -> 0.
    `Tests/guildchat-load.lua` (7 checks, in suites.txt) failed first on 0.15.5 (the comparing, and 44.0 ms against a
    12 ms budget); five of its checks pin the answers: any case, a sender with a realm, a member who left, and the
    earlier joined of two members of one name. Every other caller of `Census.Find` (the roster commands, the demote and
    leave lists, the policy) gets the same lighter lookup.
  - Left for the next round: the watch list timer (`Data/WatchList.lua`, 7.3 ms a minute), `GuildKeeper_GM`'s GuildWatch
    timer, then `Roster/Census.lua`'s roster handler and the Roster bar's, at about 3 ms a minute each.

## [0.15.5]

### Fixed

- **A roster update that changed nobody still worked the Roster bar's next click out again** (task:wow-addon-performance-rounds-personal,
  addon performance round 2). `/gkeeper perf` over a replayed minute (a 900-member roster, a roster update every 2 s;
  LuaJIT, interpreter only) charged 47.6 ms to the bar's roster handler (`UI/RosterBar.lua`), 30 workings-out of the next
  click in the minute, about 1.6 ms each at this size and about 8 ms in the live client. The cause was upstream of the bar:
  `Roster/Roster.lua` `SettleAll` dropped the cached ready counts and the bar's cached click on every roster read, which
  made the bar's own 10 s throttle (`ROSTER_GAP`) never apply, since the cache was always empty when the next update came.
  - `Roster/Roster.lua`: `SettleAll` compares the roster's names, ranks and levels with the last read (three arrays rewritten
    in place, no allocation) and drops the cache only when something differs, or while a macro run is armed.
    `InvalidateReadyCounts(true)` marks the bar stale instead of clearing it.
  - `UI/RosterBar.lua`: `MarkStale`; a stale bar works its next click out at the first roster update at least `ROSTER_GAP`
    seconds after the last working-out, an unchanged roster keeps it for the cache's own minute (`CACHE_SECONDS`), and any
    other invalidation (a press, a rule, a kick list) still redraws at once.
  - Measured the same way: the bar's handler 47.6 ms -> 1.5 ms a minute together with the roster module's own (30 calls
    each); workings-out of the next click 30 -> 1 a minute. `Tests/rosterbar-load.lua` (7 checks, in suites.txt) failed first
    on 0.15.4 (30 workings-out; a change inside the gap was not made to wait). A change of rank, a joiner and a leaver each
    still work it out again. Offline-day figures on the bar can now be up to a minute old, as the ready counts already were.
  - Left for the next round: the guild chat recorder's handler (`Core/Core.lua`, 0.29 ms a line), the watch list timer
    (`Data/WatchList.lua`, 7.3 ms a minute) and `GuildKeeper_GM`'s GuildWatch timer, then `Roster/Census.lua`.

## [0.15.4]

### Fixed

- **A roster update that changed nobody still re-keyed every member** (task:wow-addon-performance-rounds-personal, addon
  performance round 1). `/gkeeper perf` over a replayed minute (a 900-member roster, a roster update every 2 s, two
  guild lines a second; LuaJIT, interpreter only) put the observer's roster handler (`Tracking/Observer.lua`
  OnRosterUpdate) second among the core's costs: 43.7 ms of 151.9 ms in the minute, 1.46 ms a call, worst 2.28 ms. Every
  update split and keyed all 900 names again for the membership index (`IndexKeys`), although a roster that gains and
  loses nobody has the keys it had.
  - `Tracking/Observer.lua`: an update whose names are the previous update's (`SameNames`) returns before the join and
    departure diff and leaves the membership index as it is; when somebody did join or leave, `IndexKeys` works out a
    key only for a name it has not keyed yet (`keyOfName`, rebuilt from the roster each time, so it cannot grow).
  - Measured the same way: the handler 43.7 ms -> 2.4 ms a minute (1.46 ms -> 0.08 ms a call); the whole minute
    151.9 ms -> 96.5 ms (the second run of the probe; the run's noise is a few milliseconds). `Tests/roster-load.lua`
    (7 checks, in suites.txt) failed first on 0.15.3: 9,000 names split in ten unchanged updates, 903 for one joiner,
    79.5 ms for sixty updates.
  - Left for the next round: `UI/RosterBar.lua` Settle still works the next click out every 10 s (about 8 ms at 900
    members, 49 ms of the minute) and is now the costliest roster handler; CHAT_MSG_GUILD's recorder handler is 0.29 ms
    a line.

## [0.15.3]

### Added

- **Sortable Status and Age columns in the Candidate Queue**, and recruiter windows that hold their scroll as messages
  arrive (task:wow-recruiter-scroll-jump, merged on main before this release and shipped with it).

### Fixed

- **The auction house and flight paths still slowed the game** (task:guildkeeper-slowdown-ah-fp). A guildmate, 16 Dec,
  after 0.15.2: "ah and fp still cause slowdowns when he has it on". `Tests/crowd-load.lua` (12 checks, in
  suites.txt) replays a minute of each place (40 channel lines a second from strangers, a roster update every 2 s of
  900 members, system and guild lines, the loading screens of a flight) with 400 people on the watch list, and
  charges the time to the handler. In 0.15.2 a minute of auction house cost the core 1,064 ms of CPU (LuaJIT,
  interpreter only), and 653 ms of that was one handler: the watch list's chat handler, which matched the sender of
  every line of every channel against every listed name, every spelling and every one-letter neighbour, 0.24 ms a
  line. A flight cost 1,000 ms, 661 ms of it the same handler.
  - `Data/WatchList.lua` Match: the list is read once into an index (exact names, character ids, surnames, and
    each name with one letter left out, which finds every name one letter off, then checked with the same OneOff),
    and each answer is kept until the list changes (Add, Update, Merge, Remove and a sync write each drop it). The
    answers are the scan's. Measured as above: the same 2,400 lines cost 5 to 26 ms (the run's noise), and the whole
    auction-house minute 139 ms, of which the roster updates are 87 ms.
  - `Core/SyncCatalog.lua`: a watch entry written in by a guildmate's sync now says the list changed (the roster
    is checked against it again), and a removal drops the index. Before, only Add, Update and Merge did.
  - Measured and left as they are: each roster update still costs the core about 3 ms at 900 members
    (`UI/RosterBar.lua` 1.8 ms, `Tracking/Observer.lua` OnRosterUpdate 1.4 ms, which reads the roster twice), and
    the loading screens cost under 1 ms together. Not measured: guild sync traffic (CHAT_MSG_ADDON), which does not
    depend on the place.

## [0.15.2]

### Added

- **`/gkeeper perf`, a CPU meter** (task:guildkeeper-constant-cpu). The first `/gkeeper perf` starts it, the next prints
  the seconds measured, the milliseconds spent, the calls past one frame (16 ms) and the eight costliest places, each
  as the event or timer and the file and line it was registered from; `/gkeeper perf off` stops it. `Core/Core.lua`
  GK.Perf: GK.On wraps each handler once (a flag test when off; GK.Off finds the wrapper), GK.After wraps a timer only
  while the meter runs, and GK.PerfWrap times the Pulse's frame driver.

### Fixed

- **Steady load while the addon is on** (task:guildkeeper-constant-cpu). A guildmate, 11 Dec 21:22, of the stutter
  after 0.15.0: "the whole time its on". Measured as a member over a copy of the guild master's saved file with a
  900-member roster, a roster update every 2 s and chat every second (LuaJIT, interpreter only), the core alone spent
  733 ms of CPU a minute, worst call 14 ms; now 124 ms a minute, worst call 2.2 ms.
  - `Data/WatchList.lua`: a burst of roster updates queues one check (CheckRosterSoon), and the check compares a name
    against the list only when the list gained or changed an entry (Add, Update, Merge) or the name's guid is new; it
    compared every member against every listed name, about 9 ms at 900 members, once per update.
  - `UI/RosterBar.lua` Settle: with nothing pressed waiting, a roster update works the next click out again at most
    every RosterBar.ROSTER_GAP (10) seconds; every update did, about 8 ms at 900 members.
  - `Core/SyncCatalog.lua`: the scan after guildmates' records were written in (ScanTaken) runs at most once per topic
    each Sync.SCAN_GAP (15) seconds; it ran one second after every delivery. Sync.Touch still scans within a second.
  - `Core/Courier.lua` Snapshot: a topic's snapshot runs in a coroutine of its own and is handed `give(units)`, so a
    snapshot that takes it is spread over frames; `Pipeline/Claims.lua` contacts snapshot and Own give way every 100
    records. 30,000 contacts were copied in one frame, 65 to 160 ms.
  - `Tests/steady-load.lua` (25 checks, in suites.txt): failed first on main (10 checks for a burst, 400 compares of an
    unchanged roster, 9 scans for 30 deliveries, no sliced snapshot, no meter).

## [0.15.1]

### Fixed

- **Less work per frame for the shared sync's digests** (task:guildkeeper-cpu-spike). A guildmate on 0.15.0 reported
  CPU spikes and stutter (11 Dec 19:27). Every install carries the recruiters' shared contacts (`gk.contacts`, 31,340
  records in the guild master's file that night), and a topic's digest, which a guildmate's hello or catch-up page
  asks for, walked and bucketed every key of the topic again after any change, in one frame (a message handler is no
  job, so nothing gave way); a scan that stamped one record of mine also threw the whole digest away, so all 32
  buckets were hashed again. `Core/Courier.lua` Build now keeps each bucket's keys between builds and settles only the
  keys touched since (Dirty), against the replica as it is; a scan marks only the keys it stamped; the first build
  walks the topic in slices. Measured at 31,340 contacts (LuaJIT, interpreter only): an arrival then a digest 4.1 ms
  -> 0.8 ms; a contact of mine changed, scan and digest, 117 ms -> 75 ms. `Tests/digest-work.lua` (11 checks: work per
  change bounded by one bucket, the digest equal to one built from nothing after adds, changes and removals, the first
  build giving way). Not yet confirmed as the guildmate's whole cause; see the task.
- **The search button follows the level bands at once** (task:guildkeeper-search-button-follows-bands). Switching a
  custom band on or off (a row's box, All/None/On/Off, a pattern, Undo) restarted the sweep at the bottom but told
  nobody, so the Searching page said "Next: 25 - 25" while the bar's button still said "Search: Warrior 30-30" until
  the next search. The restart (`Scheduler` FollowBands) now asks every surface to redraw on the next frame, so the
  button and the next search change with the page. `Tests/run.lua`, "bands follow".

## [0.15.0]

### Added

- **Commands queued while the game is closed are applied at login** (task:guildkeeper-offline-tool). A new saved
  variable, `GuildKeeperInbox` (in `SavedVariables/GuildKeeper.lua` beside `GuildKeeperDB`), holds a `queue` the
  workspace's `gk-offline` tool (`Tools/cs/GkOffline`) writes while the game is closed, and a `log` of the last 50
  applied. `UI/Inbox.lua` applies each entry in order through the typed word's own handler
  (`SlashCommands.Run`), once the word is offered and the guild's rules exist (tried 5 s after login, every 10 s
  for five minutes, then on roster updates); an entry whose word is not switched on stays queued and is said once.
  Verbs: `keep` (`<name> until <date> because <text>`, which always sets; a bare name is refused because bare
  `/gkeeper keep` toggles) and `keep-clear` (clears a keep in force; when nobody is kept it says so and runs
  nothing, so it never turns a keep on). An unknown verb is refused, logged and dropped. One chat line per entry.
  `Tests/inbox.lua`.

## [0.14.0]

### Added

- **The guild master's seal: officers pass his settings on to members who never met him online** (crack 7 of the sync
  vault picture, task:guildkeeper-sync-seven-cracks). `Core/Seal.lua`: SHA-256 and RSA-1024 in plain Lua 5.1. His
  GuildKeeper makes a key and seals each push record (key, stamp, writer, whole value; `g` and `K` on the record);
  a relayed push of his is believed when the seal is good and the key is the one known for him (from him, else the
  first trusted relay). Altered: `forged`; unsealed while his key is known: `unsealed`; a second relayed key: both wait
  for him (`key-conflict`); his own key replaces a relayed one and undoes what it let in (`key-replaced`, naming the
  relayer). Board D: the Seal part and its wires. `Tests/seal.lua`, `Tests/seven-cracks.lua`.

### Changed

- **The what's-new picture is drawn by the UI simulator and is no longer kept in git** (task:wow-retention-clean).
  `Media/WhatsNewSync.tga` shows the Sync page drawn with Blizzard's UI textures and font, so keeping it in git
  would keep Blizzard art without limit (`Retail/Guides/ArtAssets.md` section 8). It is gitignored and stays on disk;
  `dotnet run --project Tests/cs/Checks -- whatsnew-picture` draws it (enUS, the clock fixed, the first eight Push and
  Take rows, a 512x256 32-bit TGA). `Tests/release.sh`, `Tests/package.sh` and `Forever/Publish/export.sh` draw it
  when it is absent, the package step refuses a zip while a texture the Lua names is missing, and `Tests/whatsnew.lua`
  reports an absent picture instead of failing. The shipped zip still holds the picture; nothing a player sees changes.

- **The wiring picture is drawn like the first wiring diagram again, still from the code** (task:guildkeeper-wiring-drawn-in-first-style).
  `Tests/boards-draw.py` now makes one sheet (`wiring.png`): a title and key, boards A to E as regions, and at the foot
  the direct calls still in the code (numbered as on the dashed wires) and the notes the table carries. Each board
  runs from the writer's install through the game's GKNet1 messages to a taker's install. A part that both sends and
  hears appears in each install with only the pins it uses there. A wire's connector gates are one yellow part
  inside the taker, and the checks made inside a part are one dashed yellow part. Only the picture changes; nothing
  a player runs does.

- **Boards D and E in the wiring table: all five boards of the diagram are in the code** (task:guildkeeper-sync-rewire-boards).
  D, the settings pushes, and E, the screens and diagnostics, have no wire from another player (the pushes arrive as
  courier records through board A's gates), so nothing a player runs changes. Their wires name the calls that carry
  them, and their conditions the code still holds inline (the Take box, the winner's rank, the guild master's own
  settings, pins, the setup-history check, the revert's still-the-pushed-value) are named checks on the wires
  (`opts.checks`): drawn dashed, each one's text checked at its place by `Tests/boards.lua`, which also fails unless
  the boards are A to E.

### Fixed

- **An edit that loses is logged** (crack 1): `overwritten` in the Sync log, with what it was (`spec.describe`) and
  whose later edit replaced it. Board A: Courier:lost -> SyncLog:lost.
- **Kick exceptions dated over a day ahead are refused** (crack 2), as removals are: `Exceptions.FUTURE_SLACK`, `future`.
- **A cleared kick is kept for good** (crack 3): it was dropped after a year, so an officer away longer brought the kick
  back. The rules' half (the courier's 60 days) was already held by the returner rule; the suite now pins it.
- **Shared contacts are dated by the realm's clock** (crack 4): `Claims.Skew`, kept in the saved file, moved only past
  five minutes' drift.
- **Same-rank pushers no longer flip takers** (crack 5): the push taken stays while it stands; else the earlier one.
- **A reinstalled helper's results are taken** (crack 6): each install named (`install`, `base`); counted per install.
## [0.13.0]

### Added

- **The "What's new" window pages through every version** (task:guildkeeper-whats-new-version-arrows). Notes may
  carry `history`, the earlier versions' notes (`Core/WhatsNew.lua`: `pages`, `Page`, `Turn`); the window
  (`UI/WhatsNewFrame.lua`) shows one version a page, titled with its version, with the spellbook's prev and next page
  arrows and "n of m" in the title bar, greyed at either end, its top edge kept still as pages change height. It opens
  on the newest; turning pages records nothing. GuildKeeper's 26 uploaded versions before 0.12.5 are
  `Data/ReleaseNotes.lua` `RN.History` (`WN_V*` keys, all five locales), and the 0.12.5 page is that
  window as it was, the Push and Take picture with it. `Tests/whatsnew.lua`: paging, ends, every uploaded version.

## [0.12.5]

### Changed

- **Board C moved: the recruiters' (R) and greeters' (W) claims are wired from the board table** (task:guildkeeper-sync-rewire-boards).
  Claims and Welcome send by their output pins (`Board.Out`) and hear through `Board.Connect`, through guild, protocol,
  rank (any guildmate; a greeter's claim is judged further by `Welcome.MayGreet` and `FreshClaim`) and combat
  (`Sync.Holding`, owners "claims" and "welcome", so stopping the courier keeps them). The guild and protocol gates gain
  the tag mode (`Net.TagContext`: fields `gu` and `pv`, one version of compatibility with untagged senders, logged
  `untagged-older`, refused once a sender has tagged); `Net.TagGate` is now those two gates. New: claims wait out
  combat (before, they were taken in combat). `Tests/boards.lua`: board C's wires, each gate in tag mode, held claims.

## [0.12.4]

### Changed

- **Board B moved: the kick exceptions' and removals' syncs are wired from the board table** (task:guildkeeper-sync-rewire-boards).
  `Core/SyncBoards.lua` board B holds ExceptionSync (H, S, D) and DepartureSync (K, J, X), one component built twice;
  each sends by its output pins (`Board.Out`) and hears through `Board.Connect`, every inbound wire through guild,
  protocol, rank, combat. A wire may name its own rank rule (`opts.rank`): the record wires D and X take only the
  trusted ranks (`ranks.trusted`), so the handlers' own guild, protocol and trust checks are gone. The combat holder
  (F4's `Sync.Holding`) is the last gate, so a message for another guild or protocol, or records from below the trusted
  ranks, are refused at once instead of held through combat. The rank gate with no rule is the pin itself (no cost).
  `Tests/boards.lua`: board B's six inbound wires, both record wires trusted-only, each sync's pins, refused and held
  records.

## [0.12.3]

### Changed

- **The sync's wiring boards: the code is the diagram, board A first** (the guild lead, 2026-12-09 23:38: "yes: fix
  the eight wiring faults, then rewire the sync board by board so the code is the diagram"). `Core/Board.lua` is the
  layer (components with named input and output pins, edge connectors for the game, GKNet1 and SavedVariables, gates
  on wires, nested boards); `Core/SyncBoards.lua` holds the boards. Board A, the courier, is moved: its five message
  kinds leave by its output pins (`Board.Out`) and arrive through `Board.Connect`, each inbound wire through the
  standard gates guild, protocol, rank, combat (`Board.INBOUND`). The live courier's combat holder moved from around
  the whole subscription to the last gate, so a message for another guild or protocol is dropped at once instead of
  held through combat first. A wire not yet on a connector names its call, and the suite checks that call is still in
  the code. The picture is drawn from the table (`Tests/boards-dump.lua`, `Tests/boards-draw.py`). Suite
  `Tests/boards.lua`: an inbound wire without the gates fails; each gate pin by pin; the courier's pins; the cost of
  the four gates measured (no allocation per message). Design: `Forever/docs/design/2026-12-10-guildkeeper-sync-boards.md`.
- **GuildKeeper.toc says the release's version** (it said 3.2.0, the plan's number); `Tests/whatsnew.lua` fails when
  it differs from `Forever/Publish/GuildKeeper/RELEASE`.

## [0.12.2]

### Changed

- **Level bands are each player's own; a fresh install has the standard bands** (the guild lead, 2026-12-09 23:20:
  "level bands shouldn't push but a standard default should exist. everything should be plug and play."). No push
  sends or applies `scan.bandMode`, `scan.manualBands` or `scan.bandPattern` (`Sync.LOCAL_SCAN`), not even the guild
  master's: `gk.scan` no longer lists `scan.bandMode`, and the recruiter setup push drops the three from its `scan`.
  A pusher before 0.12.2 that still sends them is ignored (taken, so not retried) and the sync log says `bands-local`
  with who sent it (the courier now passes the pusher to a feature's apply). A setup string pasted by hand still
  carries them. On load, `Groups.SettleBands` gives the file the standard bands once (`scan.bandsSettled`,
  add-only, no schema bump): one band per level from 1 to the level cap, all on, `bandMode` manual, pattern 1 / cap /
  1 (the guild lead's own layout on 9 Dec, every band on). A file with a band list of its own keeps it exactly, with
  its mode and pattern, unless that list is exactly what an applied recruiter-setup push carried. Suite
  `Tests/level-bands.lua`.

## [0.12.1]

### Fixed

The eight faults the sync's wiring diagram found (the guild lead, 9 Dec 2026 23:38: "yes: fix the eight wiring
faults, then rewire the sync board by board so the code is the diagram"), under the diagram's numbers. Each has
failing-first checks on the simulated wire in `Tests/wiring-faults.lua` (39 checks; 14 fail on 0.10.4's code).

- **F3, member numbers.** The guild master's numbers are the guild's: courier topic `gk.numbers` (trusted, taken
  only from rank 0, `Sync.NumbersTopic`), kept as `record.guildNumber`; `Census.GuildNumber` is what the greeting and
  the `{number}` token announce. Without one, the highest of his numbers plus the member's place by name among those
  who joined after it: the same on every computer. Chosen over a rule every client computes because his order uses
  clues only his computer has (his welcomes, first messages: 0.12.0).
- **F4, combat.** `ExceptionSync` and `DepartureSync` subscribe through `Sync.Holding(fn, owner)` and send at HELLO
  priority, which `Net.Hold` holds while busy. Stopping the courier keeps their held messages.
- **F5, greeters.** `Welcome.OnClaim` hears a claim, a "sent" mark or a turn number only from `Welcome.MayGreet`
  (rank within `welcomeOfficerRank`, or any rank while no such copy is online) and only about a fresh join
  (`Welcome.FreshClaim`: not one this copy took in over `Welcome.KEEP` ago, nor a census member of longer).
- **F6, pushed setups.** `RoleFeature.apply` refuses when `Share.MayTakeSetup` does (a refusal, logged).
- **F7, withdrawn pushes.** `Courier` keeps each pushed setting's own value and the pushed one (`state.own`); with
  no winner and the taken push withdrawn or its pusher no longer above, settings still holding the pushed value go
  back (`f.restore` to the default when there was none). An older install's take is adopted as over the defaults.
  An unknown roster undoes nothing.
- **F8, tags.** R and W carry `gu` (guild key) and `pv` (`Net.TAG_PROTOCOL`), set by `Net.Tag`, checked by
  `Net.TagGate`: wrong guild, other protocol, or untagged from a peer that tags, dropped (`untagged` is a new drop
  reason); untagged from an older install taken while `Net.ACCEPT_UNTAGGED` (this version only) and logged.
- **F9, one permission.** `Exceptions.CanEdit` takes the remove right and a rank within `roster.trustRank`.
- **F10, /gk diag.** `Diagnostics.SyncLines` reads `Net.Stats` itself; the kick-exception lines only when it runs.

## [0.11.0]

### Changed

- **The sync log is on from the first load** (the guild lead, 9 Dec 2026 23:00: "can the sync log turn on
  automatically", after a guildmate's install found bugs while its log was off). `SyncLog.live.keep` starts true;
  only `/gkeeper sync log off` or unticking Keep logging writes `GuildKeeperDB.syncLog.off = true`, which holds over
  every /reload until turned on again. A save from 0.8.1 to 0.10.0 wrote `keep = false` at every logout, touched or
  not, so it is read as on and the old field is dropped at the next logout.
- **The kept log is quiet in combat and inside a battleground or arena** (`log.quiet`, from PLAYER_REGEN_DISABLED,
  PLAYER_REGEN_ENABLED, PLAYER_ENTERING_WORLD and ZONE_CHANGED_NEW_AREA through `Sync.Busy`): no entries there, one
  field read per message. The page held open still logs.
- **Smaller ring**: `SyncLog.MAX` 500 to 300 entries in memory; the newest `SyncLog.SAVE` 100 are saved at logout,
  replacing the last slice (at most about 33 KB at the longest names and reasons, measured in Tests/synclog.lua).

## [0.10.4]

### Fixed

- **Only the guild master's push sets the trusted ranks** (the guild lead, 9 Dec 2026 23:19: "only the guild master
  pushes the trusted-rank setting"). `Sync.GM_ONLY` names `roster.trustRank`; a settings feature's `gmOnly(path, value)`
  guard leaves it out (`ConfigFeature` for `gk.roster`, `Sync.SetupWithoutGmOnly` for the roster, kicker and promoter
  setups, which carry the whole roster table). Below rank 0, `Courier.ScanSettings` sends the push without it; on
  taking, `Resolve` drops it from any winner that is not rank 0 (whatever the Take box and the sender's version),
  counts `gm-only` and writes a Sync log entry with the pusher's name, once per push. `RosterSetup.Apply` keeps this
  GuildKeeper's own `trustRank` when a setup arrives without one. The Sync page's roster rows say
  `SYNC_GM_ONLY` below rank 0.
- **The push wording says where settings go**: `SYNC_GM_PUSH_DEFAULT` "to every lower rank", not "to officers";
  `SYNC_PUSH_TOO_LARGE` no longer names officers. Five locales; the what's-new window's 0.10.4 line.

## [0.10.3]

### Fixed

- **A Knight's promote rule now proposes what the guild master's does** (the guild lead, 2026-12-09 22:59: "share
  join dates with Knights so their Promoter matches mine"). The census topic (`gk.census`, trust "trusted") was
  already carried to every rank; the Knight's copy refused the guild master's records in `Census.NoteJoin`, which
  took a date only of a strictly better grade, and both copies' dates were SINCE floors, the Knight's at its install
  day. `Census.Better` takes the better grade, or between two floors the earlier (an earlier floor is a stronger
  lower bound, so tenure never counts down); `NoteJoin`, the pending date claimed by `Upsert` and the topic's
  `better` use it. Who may write a join date is unchanged (roster.trustRank). `Sync.CensusTopic(guildKey)` builds the
  topic over any census; `Tests/joindates.lua` puts a guild master and a Knight on one simulated wire (fails first
  without the fix: 0 proposed, 12 held).

## [0.9.1]

### Fixed

- **The recruiting and Roster bars start at the left edge, and Automatic hides an idle Roster bar** (an officer's
  screen, 9 Dec 2026: both bars in the middle of the screen, the Roster bar saying "Roster clear"). The defaults were
  CENTER 0,-180 and CENTER 0,-230; now `Ticker.DEFAULT_POS` LEFT 20,120 and `RosterBar.DEFAULT_ANCHOR` LEFT 20,60. A
  saved place (`ui.tickerPos`, `ui.rosterButtonPos`) still wins. `ui.rosterButton` "auto" now hides the bar while
  `RosterBar.Next()` is nil and brings it back on the same redraw signals; "on" always shows it; `Toggle` reads what
  is on screen (`RosterBar.IsShown`).

- **A promote rule's preview says why it holds** (an officer's copy, 9 Dec 2026: "would propose 0, hold 730").
  `RulesFrame.HeldWhy` adds the commonest held reason with its count (`RULES_STATUS_HELD_WHY`). An `inGuildFor` that
  only meets a floored join date now says `RULE_TENURE_UNCERTAIN` (join date not known yet; the guild master's dates come by
  sync) for a promotion or demotion; a removal keeps `ROSTER_TENURE_UNCERTAIN`.

### Added

- **The Roster Rules page says where an officer's rules came from** (`RulesFrame.SourceLine`): taken from whom
  (`appliedFrom` of `gk.setup.roster`, `.kicker` or `.promoter`), held by an unticked Take box, or not arrived yet.
  Nothing for rank 0. Five locales; the what's-new window's 0.9.1 line.

## [Unreleased]

### Changed

- **Every member a plain join-order number; shared hours ordered by first guild message** (the guild lead, 9 Dec
  23:02: "for those known only to the hour set them in order of their known time to say something in the guild. for
  those who that doesn't slot randomize them. give everyone an index."). `Census.JoinOrder`, `Census.NoteSpoke`,
  `Census.ScanSpoken`, `Census.SeedFraction`; the hover's `PLACE_HOW_*` line. Then (9 Dec 23:04, "you can also
  actually read my welcomes - their timestamp provides a clue too!") his own guild lines are read as welcomes
  (`Census.NoteWelcomeLine`, `welcomedAt`), ahead of a first message. On his 8 Dec file: 859 exact, 7 by his
  welcome, 28 by first message, 84 at random of 978.

### Added

- **A "#" column: each member's place in the guild by join order** (the guild lead, 2026-12-09: "i want to see what
  number everyone is in the guild in the roster", then "is there any way to track the join order? if it's just date
  and not time"). First on Remove, Promote, Demote, Standings and Exceptions; sortable; kept when a filter hides
  others; the row's hover starts with `JoinTip`'s line. `Census.JoinWindow` gives each member's possible join window
  by grade, `Census.ApproximatePlaces` marks a place `~#n` when another window overlaps it and the event log does not
  order the two; `EventLog.Harvest` keeps the log's own order per read (`joinLog`). On his 8 Dec file: 428 of 978
  places exact, 550 approximate (mostly exact joins inside the hour of an hour-only event-log join). Exceptions sorts
  by every column.
- **The Welcomer: exactly one greeter, by turn, with confirm-and-handover** (the guild lead, 2026-12-09: "fix the
  Welcomer with confirm-and-handover; officers and above take turns round robin, lower ranks step in only when no
  officer is online"). The copies running the Welcomer agree who greets each join: the pool is the online copies
  greeting automatically, officers and above (`pipeline.welcomeOfficerRank`, rank index, 1 by default) when any is
  online, everyone otherwise, sorted by name; join number k goes to pool[k mod n]. The turn counter rides on every
  claim and "sent" (GK.Net kind "W", `t` = c, s, q, h, y), and a copy coming online says hello and is told it. The
  greeter claims (twice), greets, and confirms the whisper ("w") and the guild line ("g") separately (twice each).
  Backups in turn order wait the greeter's delay (carried on the claim) plus `Welcome.HANDOVER` (10 s) per place, ask
  ("q", twice), and with no answer send the missing part; a greeter still at work answers with its claim and puts them
  off (at most twice). So a greeter that reloads, logs off, or has a part switched off is covered. A greeting word in
  guild chat (or the greeter's own line) stands every copy's guild line down. A copy with no addon channel greets
  nobody (`no-channel`). Claim keys are name-realm, lowercased, the realm squeezed, a bare name taking this realm;
  Forever's spaced names keep their space. A pre-0.9.0 `{ n }` claim still wins the old way. `/gk diag` counts
  `not-my-turn`; `Welcome.Status()` adds `turn`, `peers`, `steppedIn`. Suite `Tests/parts.lua` "welcomer turns" (18
  checks: five copies on one wire, rotation, Neophyte fallback, 20% loss over eight joins, greeter reload, guild line
  off, back-off, latecomer, realm forms, no channel).

- **A sync log you can read in the game** (the guild lead, 2026-12-09 19:33: "i'd like to see some logs on the sync
  feature", "in the game i mean"; an officer's GuildKeeper said "0 guildmates seen with GuildKeeper" and nothing in the
  game said why). Options -> **Sync log** (or **Show log** on the Sync page, or `/gkeeper sync log`): every message the
  syncs sent, received, dropped, held or refused, with the guildmate, their GuildKeeper version, the kind (hello,
  catch-up, push, verify, claim W, claim R), the topic and the reason in plain words ("refused: not in guild", "dropped:
  peer version 0.8.0 speaks protocol 2, we speak 1: update to sync", "held: in combat or PvP", "throttled"). Filters by
  peer, topic and outcome; **Copy** selects the whole log for pasting. At the top, the guildmates heard: version, when,
  messages in and out, and **update to sync** when the two speak different sync protocols; `/gkeeper sync peers` prints
  it in chat. The newest 500 entries are kept, the newest 100 across a /reload. Entries are made only while the page is
  open or **Keep logging** is ticked (`/gkeeper sync log on`); off, nothing is built but the peer table's counts.
  `Core/SyncLog.lua`, `UI/SyncLogFrame.lua`; suite `Tests/synclog.lua`. A sync protocol mismatch is now its own drop
  reason ("protocol"), no longer "malformed".
- **Recruiters coordinate with no overlap** (the guild lead, 2026-12-09: "yes: share holds with late joiners, hold finder
  and manual entries, and split /who scans among online recruiters"; GuildKeeper 0.8.0, `Pipeline/Claims.lua`).
  *Holds for latecomers:* each recruiter's unexpired holds go through the courier as the topic `gk.holds` (owned by the
  holder, like `gk.contacts`; a removed one is remembered an hour), so someone logging in mid-evening learns them, and
  a hold learned late runs out when the original does. *Finder and manual entries:* `Claims.HELD` adds `guildfinder`
  and `manual` to the sources held when they enter the queue (a typed invite, `forceInvite`, never is); they are not
  dropped by another's claim, the press refuses them as "claimed". *The /who split:* a /who press says so on the
  addon channel (kind "R", `k = "s"`) at most once a minute (`Claims.SCAN_BEAT`); whoever said so within
  `Claims.SCAN_TTL` (150 s) is scanning, and a newcomer's beat is answered at once. Each unit of the sweep (a class
  while adaptive, a class and band when the bands are set by hand) goes to one recruiter by rendezvous hashing
  (`Claims.Owner`), so everyone computes the same split, a join or leave moves only that recruiter's share, and a lost
  beat can only cause overlap, never a gap. `Scheduler` walks `Claims.MyGroups(Groups.All())`. Suite
  `Tests/contacts.lua` section 6 (21 new checks), with the gain in unique players found per hour.

### Fixed

- **Shared recruiting contacts past their window now leave the saved file** (the guild lead, 2026-12-09 19:10: "yes:
  expire shared recruiting contacts past the 30-day window and report how much the file shrinks"). His saved file was
  18.4 MB, and about 13 MB of it was the 30,985 contacts recruiters share (the sync's copy of `gk.contacts`, and the
  ledger's own). A contact only stops a second whisper for its recontact window, so past it it cost load time and sync
  work for nothing. Now the sync drops every contact whose window has ended, with no removal record (every copy works
  out the same end from the contact itself): at each round (`Courier.Collect`, a job of the runner: in slices of at
  most `Sync.SLICE_UNITS`, never in combat or PvP), and at the scan when the recruiter's own list no longer has it. A
  contact carries its writer's window as `w` (days) when that is not the default 30, else this copy's window
  (`ledger.recontactDays`, the guild's when pushed) ends it. A guildmate on an older GuildKeeper cannot send one back:
  an expired contact, or a removal of one no longer held, is dropped (`expired`, a new drop reason, worded in the
  Sync log), and a removal of one not held is never asked for. A recruiter's board keeps, per person, the contact that
  ends last, and forgets an expired one without walking every saved contact again (`b.Forget`). The Sync page's "Sync
  now" and the collection's hold-back walk (`HoldBelow`) also go in slices. The Data page says how many went and when.
  GuildKeeper 0.10.2. Suite `Tests/contact-expiry.lua` (41 checks;
  `GK_LIVE_SV=<copy>` also runs his file: 30,985 contacts, none past its window on 9 Dec, all gone over 13 slices once
  the newest one's window has run). The first contacts (10 to 11 November) end on 10 to 11 December; measured on a
  copy of his file, about 13% of it goes by 15 December, 33% by 23 December and 47% by 8 January if no new contact is
  made. The ledger's own contacts still follow the Data page's contacts trim (90 days on his file).

- **The Roster Rules rank list drew over the rule editor** (an officer's stream, 2026-12-09). With a rule open and
  More conditions unfolded, the ladder's last rows (Familiar, its two rules, Any rank) sat on top of the editor's
  Action, Name and To rank fields. `UI.Layout` shrank the list when the fold opened but did not place its rows again;
  now a change of the list's height runs `Fit`, and the list clips its children (`SetClipsChildren`). The rank summary
  was right: the "rules" floating over the editor were the ladder's own rows under Familiar. Suite: `Tests/run.lua`,
  "overlap:" checks, at three page heights. GuildKeeper 0.8.2.
- **A roster rule needed a /reload before the Remove, Promote and Demote tabs counted it** (the guild lead,
  2026-12-09: "after rules are added u have to reload - for the roster rules - can that be real time").
  `Rules.Changed` only disarmed the action's macro; the pages (`UI/DemoteFrame.lua` `NewPage`) worked their lists out
  again on a roster read alone, and nothing asked the tabs to redraw unless a macro was armed. Now it publishes
  `"rules"` on the bus (the pages mark their lists stale and work them out again on the next frame when showing) and
  queues one `"changed"` redraw per frame however many rules changed. A setup taken in, pasted or pushed by sync
  (`Setup.Apply`) goes the same way through `Rules.Replaced`, so it also disarms a loaded macro, as a local edit does.
  Suite: `Tests/run.lua`, "live rules:" checks (add, edit, switch, delete, and the same by sync). GuildKeeper 0.8.2.
- **A click on a queue row opened the whisper window behind the queue** (the guild lead, 2026-12-09 19:02: "im
  clicking people but the chat isnt showing up", then "click a person should open their whisper in the addon"). Both
  are top-level windows in the DIALOG strata; the client raises the queue on the press, and `WhisperWindow.Open` only
  called `Show`, which does not raise. His screenshot showed the whisper window's X and hint just past the queue's
  edge. Now `Open` raises it. The harness's `Raise` records the order instead of doing nothing; suite
  `Tests/run.lua`, "whispers 0.10.1:" checks (All, Questions and Outreach tabs, and Shift-click). The Reply button is
  unchanged: it opens the reply bar in the queue. GuildKeeper 0.10.1.
- **The whisper window was empty and said "ChatRecorder is not running"** (the guild lead, 2026-12-09 20:13: "nothing
  is showing up", on a [QUESTION] row whose tooltip quoted the person). Since 2026-12-06 ChatRecorder is a stub and
  `Chat/Recorder.lua` keeps guild chat only, so `GK.ChatRecorder()` is nil and the window had only what was said while
  it was open. `WhisperWindow.History` now reads, saving no copy: BoL Whispers' store (`BoLWhispers.db.convs`, and
  `pitches` before they write back), ChatRecorder's API if an old one is published, every whisper of the session in
  memory (`heard`, 50 a person, 300 people), and the queue's own words (the row's `reply`, the ledger's `replyText` at
  `lastReplyAt`). The same words from two sources are shown once. `WHISPER_NO_RECORDER` is gone; `WHISPER_EMPTY` no
  longer names ChatRecorder. The other ChatRecorder, GoldLedger and GuildDemote names left are the one-time copies of
  their old saved data (`Chat/Recorder.lua` `CR.SOURCES`, `GuildKeeper_GM` `GoldLedger.lua`) and the reply recovery
  (`Observer.RecoverFromRecorder`, which does nothing without ChatRecorder's API). Checks "whispers 0.10.1:". GuildKeeper
  0.10.1.
- **"script ran too long" from the courier's scan, and no sync work in combat or PvP** (the guild lead, 2026-12-08
  20:49, in PvP: `Core/Share.lua:187: script ran too long`, from `Courier.Scan` -> `ValueHash` -> `Share.Checksum`;
  then "while i was pvping"). His saved file held 30,747 shared contacts (`gk.contacts`), and every scan encoded and
  hashed all of them in one frame (about 125 ms on the Mac, more in the client). Now: every scan, round and follow-up
  hello is a job of `Sync.NewRunner`, a coroutine resumed once a frame that gives way (`Courier` `o.breathe`) after 5 ms
  or 250 records (`Sync.SLICE_MS`, `Sync.SLICE_UNITS`); the digest a hello needs is built a bucket at a time, and built
  again if a write lands while it gave way. A scan that gives way leaves to the next scan any key a guildmate's record
  changed meanwhile (`c.scanning`), so an older snapshot never overwrites it or takes it for a removal. An unchanged
  value's hash comes from a per-session cache (`c.encoded`, `c.hashed`): a scan of unchanged data hashes nothing.
  `Share.Checksum` is the same Adler-32, three times faster (eight bytes a call, the remainder once per 5,552 bytes;
  `Share.ChecksumPlain` is the definition the suite checks it against). **None of it runs while `Sync.Busy`**: in
  combat (`InCombatLockdown`) or inside a battleground or an arena (`IsInInstance`, new binding). Jobs wait,
  guildmates' courier messages are held (up to 400) and taken in order after, and the transport holds hellos and
  catch-up pages (`Net.Hold`, priority HELLO and BULK; the urgent and the immediate still go). It goes on at
  `PLAYER_REGEN_ENABLED`, on leaving the instance, or at the next look (3 s). `/gk diag`'s sync status carries the
  slices. Suite `Tests/courier-slices.lua` (35 checks; `GK_LIVE_SV=<copy>` also scans the contacts of a copy of his
  file: 30,831 over 168 frames).

### Added

- **A letter or a whisper asking not to be kicked now adds the kick exception by itself** (the guild lead,
  2026-12-08, after two letters: "did this work in my addon are they added to an exclusion ... can u make sure
  everyone is on the exception list"). When a player's letter (GuildKeeper GM) or a whisper to you asks not to be
  kicked and says why (vacation, holiday, away, hospital, surgery, deployed, a work trip, out of town, no internet,
  won't be online, back on a date), every guild member it covers gets a timed kick exception in the in-game list,
  shared with officers like one added by hand: the sender, and anyone it names by full name ("Aldric Stone is my
  brother"); a letter asking only for someone else ("don't kick him") leaves the writer out. It lasts until a week
  after the return it states ("back on Dec 20", "12/20", "until Friday", "for about a week"), else 14 days, or 30
  when it says hospital or surgery. It never shortens one already there: a permanent line, or one that already lasts
  as long, on the hand-kept file or in game, is left alone. The reason says where it came from and the person's
  words. Chat says it once per request ("Kick exception from a letter by Mira Vale: Aldric Stone until
  2027-01-07."), never again on a later look at the mailbox or a reload. A joke does not count ("Don't kick me! I
  brought hot dogs": an ask with no absence), and guild chat is never read for this. Setting: Options > AddOns >
  GuildKeeper > Roster, "Exempt on request", on by default. **The trade-off:** reading a letter's
  words marks an unread letter as read, so GuildKeeper GM reads them only from letters you have already opened; an
  unread letter acts once you open it. A player's letter now keeps its words (at most 1,000 bytes, cleaned), and
  `/gk gold letters <word>` finds a word in them. Five locales. Suite `Tests/leave.lua`.
- **A "what's new" window after each update** (the guild lead, 2026-12-08, with a picture of a "New in ..." window: "i like
  this for my addons"). A dark panel with a gold title bar reading "New in <addon> <version>", a red close X, gold
  section headings, lines with their key words in gold, a small framed picture where the addon ships one
  (`Media/WhatsNewSync.tga`, the Sync page as the simulator draws it) and a red Got it. Shown once per version PER
  ACCOUNT (`GuildKeeperDB.whatsNew`, add-only, no schema bump): a first install records quietly, an upgrade shows it,
  Got it or the X records it. Never in combat: the login check (6 s after login) waits for `PLAYER_REGEN_ENABLED`,
  and a window a fight interrupts is put back and shown after it, not counted as seen. Several addons with new notes
  are queued, one window at a time with "1 of N". `/gk new [addon]` reopens. One implementation, `Core/WhatsNew.lua`
  (rules) and `UI/WhatsNewFrame.lua` (window), dressed under MelloUI by `UI/MelloSkin.lua`; any addon feeds it
  through `GuildKeeper.WhatsNew.Register(key, spec)` (README, "What's new window"). GuildKeeper's and its four plugins'
  notes for their current releases are `Data/ReleaseNotes.lua`, five locales. Suite `Tests/whatsnew.lua`, 18 mutants,
  the simulator walks the window for every installed addon in every language and under MelloUI.

### Changed

- **The kick exceptions say until when.** `/gk exceptions` and the Exceptions tab show the day each one ends
  ("until 2026-12-23, 14d left"; the tab's column is now Until, its tooltip has the time left and who added it on
  which day), the hand-kept file's lines with an end included.

### Fixed

- **A kick macro armed before someone became a kick exception still held their name.** `/gk arm kick` loads the
  removals into the GKeeper Kick macro; an exception that arrived while it was armed (a letter, a whisper, an
  officer's change, a rule switched on) did not take the person out, and a later batch of the same run did not ask
  again. Now the run asks again for every batch, and an exception arriving while the macro is loaded rewrites it
  without them and says so in chat; in combat, where a macro cannot be changed, chat says not to press it and it is
  rewritten when combat ends.

- **Trim options on everything GuildKeeper saves, and a Data page** (the guild lead, 2026-12-06: "i want trim options
  on all the data to be responsible for the other officers"). `Data/Trim.lua` lists every store with a size readout;
  four are trimmed by limits in `GuildKeeperDB.trim` (new, add-only): contacts by age (`contactsDays` 90, never inside
  `ledger.recontactDays` + 1, never a closed door: joined, declined, guilded or a waiting reply, which are shed to
  markers instead), members who left by age and count (`departedDays` 365, `departedMax` 1,500; current members never),
  Info and flyers sent (`infoDays` 180, still never past a year), and guild chat (the Chat page's own `days` and
  `cap`). Seven are named exempt with the reason: kicks and quits (already bounded, synced), kick exceptions, the watch
  list, current members, the courier's copies (removals kept 60 days), search learning, and the guild lead's gold, bank
  and guild records (already capped). Trims run 30 s after login in steps of 400 removals, at logout in one go, never
  in combat (a step waits); "Trim now" on the page. A guild lead's limits arrive by the courier's settings feature
  `gk.trim` or a setup string's `trim` section and are kept in `GuildKeeperDB.trimPushed` as ceilings
  (`Trim.Effective` = the lower of own and pushed, 0 = none); the Chat page's trim obeys them too. New page
  `UI/DataFrame.lua`, five locales; suite `Tests/trim.lua` (76 checks); the UI audit walks the page.

### Changed

- **Roster Rules uses the whole page** (the guild lead, 2026-12-08: "this waste of space is silly"). The ladder was six
  fixed rows with the bottom half of the page empty under it; it now runs down to the help text and buttons at the
  page's foot, as the Watch List and Templates lists do, and scrolls only when the ladder does not fit. Each rule's
  condition has the row's full width beside its name and wraps onto more lines instead of ending in "...". A rank no
  rule touches is a short row, its note small and grey beside the rank's name; its + stays. `UI/RulesFrame.lua`.
- **The guild master's settings go to officers without ticking each Push box** (the guild lead, 2026-12-06: "did the
  thing get setup to transfer my settings automatically?"). On the guild master's own copy every Push box is on until
  unticked; every other rank still pushes only what it ticks. The first round after the update prints "Your settings
  now go to officers automatically: /gk sync to choose." Each guildmate who takes a push acknowledges it, and the
  pusher's Sync page says when the push went out and who took it, or that it is too large to send (the recruiter's
  default message pools are). A push relayed by an officer is still held until the guild master is online. Five
  locales.
- **The Roster bar and the recruiting bar stay still in combat** (the guild lead, 2026-12-06: "the roster bar doesn't
  need to change during combat"). The Roster bar no longer shows a combat line, grows 14 px or hides its button: a
  secure attribute driver (`"[combat] nil; macro"`) clears the button's action type for the fight, so a press does
  nothing and `AfterPress` marks nobody; redraws asked for in combat are held and one is done on `PLAYER_REGEN_ENABLED`.
  The recruiting bar (`UI/Ticker.lua`) no longer collapses to its verb or hides its totals, reply and step buttons in
  combat; background redraws wait for the end of combat, a press of its own still redraws. `ROSTERBAR_COMBAT` is gone
  from every locale.

### Added

- **Guild chat is recorded by GuildKeeper itself, on by default, with trim options; GuildKeeper Chat is retired**
  (the guild lead, 2026-12-06: "i want to retire the sep addon, and i want the default to record gchat, but to have
  trim options"). The recorder (`Chat/Recorder.lua`) has no capability any more: every GuildKeeper records
  `CHAT_MSG_GUILD`, `_OFFICER`, `_GUILD_ACHIEVEMENT` and `_GUILD_DISCORD`, nothing else (whispers belong to BoL
  Whispers), into `GuildKeeperChat`, saved in `GuildKeeper.lua`. The Chat page (Options > AddOns > GuildKeeper > Chat,
  five locales): record guild chat, record officer chat (the game only fires officer chat for ranks that can read it),
  keep for N days (default 7, 0 = no day limit), at most N lines (default 10,000, 500 to 50,000), the client's chat and
  combat logs (off unless switched on; at login only ever switched ON, so a member's own `/chatlog` is not undone), and
  Clear now (two presses within ten seconds). Trims run at login and at `PLAYER_LOGOUT`, never in combat; a cut past a
  tenth over the limit while recording also waits for the end of combat. The old histories (`GuildKeeperChatDB`,
  `ChatRecorderDB`) are COPIED once each, guild lines only, merged by time with characters mapped and no line twice,
  and left exactly as they were (the GoldLedger pattern); the copy is marked in `GuildKeeperChat.adopted`.
  `GuildKeeper_Chat` and `ChatRecorder` are now stubs that only declare their saved variables and say at login they
  can be switched off. `_G.ChatRecorder` (the whisper API) is no longer published: the history holds no whispers, and a
  published API would empty the whisper window. Tests: `Tests/chat.lua` (108) and 15 new mutants, all killed.

- **Kick exceptions by rule: class, level, rank and more, for the whole guild** (the guild lead, 2026-12-06: "i want
  to be able to setup kick exceptions that are rule based such as class, level, rank, etc as global rules"). A rule is
  a set of conditions, all of which must hold: `class`, `level` (at least, at most, between), `rank` (a list, or at or
  above one), `note` (public note contains), `onote` (officer note contains), `online` (last online within N days),
  `zone`, `altof` (the listed mains, and anyone whose public or officer note names one as a whole word) and `joined`
  (joined within N days; a join date that is only a floor never counts as recent). Each has a name, a reason, on/off
  and an end. Profession is not a condition: the guild roster does not carry one on this client. A member matching a
  rule in force is a kick exception everywhere a name on the list is (`Policy.KickException`): never proposed, never
  ticked or marked on Remove, never blocked from re-invite (`Departures.ExceptionIndex`); the verdict, the Remove
  page's Why column and its tooltip name the rule. Set on Roster > Exceptions > **Rules** (a preview says "Spares 14
  members now" before Save) or `/gk exempt rule add|list|remove|on|off`. Guild-wide through the courier sync, topic
  `gk.exrules`, trust "trusted": only the Guild Master's and officers' writes are believed, the later stamp wins,
  a removal is a tombstone. `Roster/ExceptionRules.lua`. Tests: `Tests/exrules.lua` (108) and the courier suite's
  "exception rules" section (10).

- **Changing the level bands starts the search at the bottom, and you can move where the search is** (the guild lead,
  2026-12-06: "when i change the level bands it should start at the bottom. i should also be able to move where the
  cursor is at in the loop"). Any change to what is searched (a band added, deleted, switched on or off, Make bands,
  Undo, Copy auto layout, the min or max level, custom bands on or off, the search order, a pasted or pushed setup)
  starts a new sweep at the lowest band and the first class; it used to carry on from its old index in the reshaped
  list. Detected by a signature of those settings, so every way in counts (`Scheduler.FollowBands`). The Level bands
  page marks the band the sweep is on with an arrow and says "Next: 30 – 39" in its status line; **Search from here**
  starts the next search at the one selected band (class by class, on the current class); the recruiting bar's `<` and
  `>` move one band back or forward without a /who, and its second line names the next search while a candidate holds
  the button; `/gk from <level>` and `/gk restart`. Moving by hand clears what this sweep visited from the new place on
  and never resets the learned splits. Tests: `Tests/sweep.lua` (67).

- **Recruiters tell each other who they have whispered, so nobody is pitched twice**: every recruiter's GuildKeeper
  gets the same scan bands and the same Chat Watch, so the same "LF guild" line or `/who` page reached everyone and
  each copy, knowing only its own whispers, queued and pitched the same people. Now the moment a cold lead (a `/who`
  hit or a Chat Watch line) enters your queue, your GuildKeeper claims it on the guild's hidden addon channel, and
  every other recruiter's copy drops that person from its queue; when two claim at once the lower name keeps them, as
  with welcomes. The moment before a whisper or invite leaves, a second claim says they were contacted, and everyone
  else leaves them alone for the recontact window (30 days by default), matched by character id, Name-Realm and bare
  name like your own ledger. Helpers count as much as officers. Someone logging in later learns the evening's contacts
  through the guild sync (who, when and by whom; never the message). A reply or an applicant in your queue is yours to
  answer and is never taken away. Each claim fits one network frame and is said twice, so a lost message settles
  nothing on its own: on a simulated night with one frame in five lost, 600 people and three recruiters, every person
  was pitched exactly once. `/gk diag` has a line for it. Saved data gains `peerContacts` in each guild's record,
  add-only, pruned past the window.

- **People removed from the guild are never recruited again, and people who left wait 90 days, quietly**: GuildKeeper
  now reads removals and departures from the guild's event log (the person removed, never the officer who removed
  them), and files a removal the moment a press on Remove Members shows in the roster. Recruiting then leaves those
  people alone everywhere it could reach them: a `/who` or chat hit is not queued, anyone already queued is taken out,
  the plan offers no whisper and no invite, the queue window's Inv and Info are off for them, and the client's invite
  and Guild Finder accept are refused with one plain line naming the way back. Someone removed who whispers or applies
  is still shown, marked **[KICKED]**, with nothing to press that would ask them back; someone who left and answers is
  let in, marked **[LEFT]** (the cooldown is about approaching, not answering). No chat warning, no sound, and the watch
  list is untouched: that stays for people to watch out for. Settings under **History**: **Never recruit people removed
  from the guild** (on), **Keep removed people out for** (Permanent; up to 365 days), **After someone leaves, wait** (90
  days; 0 is off). A new page, **Removed & Left**, lists everyone with when and by whom, with **Unblock** on each row and
  **Keep out** for a name typed by hand; `/gk kicked`, `/gk kicked clear First Last` and `/gk kicked add First Last` do
  the same from chat. The removals travel to every helper: in every setup string (a helper's empty GuildKeeper learns
  them on import) and over the guild sync, which now also runs on an install that only recruits (its own messages; only
  the trusted ranks introduce, change or clear a removal, as for the kick exceptions). `/gk diag` has lines for it: what
  is kept and in force, what was filed from where, what was kept out where, the sync's rounds, and the event-log read's
  time among the slowest operations. Saved data gains `kicked` and `quits` in each guild's record, add-only (the schema
  version stays 37), checked and repaired at load. In every locale. Three new files: a full restart of the game, not
  `/reload`, is needed (task:guildkeeper-kick-exclusion).
- **The recruiting queue survives a `/reload` and a new login**: the people waiting in the queue (from `/who`, chat,
  the Guild Finder and the ones you added, `/gk invite` rows included) come back after a `/reload`, a logout or a
  quit, in the order they were in and with the row you had chosen still chosen. Each character in each guild has its
  own saved queue: an alt, or the same character in another guild, never gets someone else's. They come back once the
  guild roster has arrived, read again under today's rules: anyone who has joined, been invited, been whispered since,
  answered (their reply comes back as the reply, once) or gone onto the watch list is left out. Two new settings under
  **Recruiting**, beneath "Save waiting replies": **Keep the queue** (on) and **Keep queue rows for** (24 hours from
  when someone first came into the queue; all the way left keeps them until you act on them or skip them). Turning
  it off forgets the saved queue at the next login or logout. `/gk diag` has a line for it: what came back, what was
  left out and why, and the last save. Saved data gains a `savedQueues` table, add-only (the schema version stays 37, so
  reinstalling the release before still undoes it); a damaged one is repaired at load and never stops the login. In every locale. Needs `/reload`.
- **Options grouped by addon, and a Blades of Law About page**: in `Options > AddOns`, each plugin now has an entry of
  its own under its own name, holding the pages of what it switches on, and `GuildKeeper` keeps only its own pages and
  the ones its plugins share. With every plugin loaded: **GuildKeeper** (About, Roster, Interface, Roster Rules, Watch
  List, Helpers), **GuildKeeper Recruiter** (Recruiting, Searching, Tracking, Whispers, Info Message, Flyer, Results),
  **GuildKeeper Welcomer** (Welcomes), **GuildKeeper Chat** (Chat Recorder), and the guild lead's **GuildKeeper GM**
  (Guild MOTD, Gold Ledger, Discord Claims). A plugin that is not loaded has no entry, and Kicker and Promoter, whose
  pages are the shared roster's, have none either. Every way in (the minimap menu, `/gk` commands, the bars' buttons)
  still opens the same page. GuildKeeper's own entry is now its About page: the Blades of Law crest
  (`Media/BoLLogo.tga`), who made it, the version and which plugins are and are not loaded, and the guild's Discord
  invite in a box with a **Select / Copy** button (the game lets no addon write to the clipboard, so it selects the
  link and you press Cmd+C or Ctrl+C). The invite comes from GuildKeeper GM, so the published folders carry none and
  their About page shows the crest and credits only. Each plugin's entry opens on a short page of its own. The public
  folders' `.toc` author is now Blades of Law; GuildKeeper's icon in the AddOns list is the crest. The crest is a new file: a full
  restart of the game, not `/reload`, is needed for it to be found.
- **GuildKeeper Welcomer, a plugin of its own for welcoming (`3.1.0-build.7`)**: greeting the people who join (the
  whisper to each, the short guild-chat line for a few who join together, the rules and Discord after it, and the
  Welcomes page) is switched on by the new `GuildKeeper_Welcomer` folder instead of coming with Recruiter. Untick it and
  GuildKeeper greets nobody and shows no Welcomes page; recruiting carries on as before. With Recruiter it greets the
  people GuildKeeper recruited, exactly as before; on its own it greets everyone who joins, once each, and never
  someone on the watch list, someone who joined while you were offline, someone the roster shows offline, or more than
  five new people inside a minute (that is the roster catching up). When several officers run it, their GuildKeepers
  agree over the guild addon channel so each new member is greeted by one of them. A new "Welcomer" setup string
  carries the guild's welcome lines to a helper. With Recruiter but no Welcomer, the first recruit to join in a session
  says that greeting is the Welcomer's now. Your welcome lines and
  settings are kept where they were. GuildKeeper_GM switches it on with the rest. `/gk welcome` opens the page, the
  minimap menu has "Welcome messages", and `/gk diag` counts what was greeted, skipped and why. A new folder needs a full
  restart of the game, not `/reload`, to be found.

- **Two bars: a Recruiting bar and a Roster bar (`3.1.0-build.6`)**: the recruiting bar (`GuildKeeperTicker`) holds recruiting only, and keeps where you drag it. The roster has its own movable bar (`GuildKeeperRosterBar`) with **one button that does the promoting, demoting and kicking**, one person a click: before the click it says exactly what the click will do (`Promote Alice · Acolyte (1 of 3)`, `Kick Bob · 32d (2 of 4)`, or `Roster clear`), and after it the button waits until the roster shows the change. Promotions come first, then demotions, then removals; the people you ticked on a page come before the ones the rules propose. `R` opens the Roster window. A Recruiter-only install has no Roster bar, a Kicker- or Promoter-only install no recruiting bar, and GuildKeeper alone neither. The floating Roster button and the roster pill on the recruiting bar are gone (the bar keeps the button's setting, `Options > GuildKeeper > Roster > Roster bar`).
- **Timed kick exceptions**: add someone to the kick exceptions for 7, 14, 30, 60 or 90 days, any number of days, or for good, with a reason, from the Roster window's new **Exceptions** tab or `/gk exempt <name> <days|perm> [reason]`; extend it, take it off (`/gk unexempt <name>`), and see who is protected and for how long (`/gk exceptions`). It ends by itself. The hand-written `Data/KickExceptions.lua` still works beside it. Only a rank that can remove members can change them.
- **Guildmates share the exceptions**: GuildKeepers in the same guild keep the exceptions in step over the guild channel, the party or raid, and whispers (addon prefix `GKNet1`), with a catch-up round when someone logs in. Only records from the Guild Master and Officers are taken (`roster.trustRank`); anyone outside the guild is ignored; reasons go only to trusted ranks; and messages are throttled so a big catch-up never lags anyone. `/gk diag` shows the sync's traffic, drops, peers and timings, and the slowest operations.
- **Recruiting queue: a colour for every state, from one system.** Green is yes, red is no, blue is invited, and every
  other state has its own tint from those: a yes that then asked something (yellow-green), a question waiting for you
  (amber), Info sent and waiting on them (teal), you answered (dim amber), invite declined (rose), invite did not land
  (grey-blue), already in a guild (slate), joined and waiting for the welcome (violet), a watch-list near match
  (orange, the strongest), not whispered yet (the plain stripe). The row the Reply Bar is on gets a gold frame and the
  next to invite a green bar at its edge, drawn over the state's tint instead of replacing it, so selecting a row no
  longer hides what it is. Every state also has its badge, and the row's tooltip opens with the state's name in its
  colour. One classifier and one palette (`UI/QueueStates.lua`); the analysis is
  `docs/design/2026-11-30-recruiter-queue-color-taxonomy.md`.
- **Info is never sent to anyone twice.** Every Info (and every Flyer) is remembered in the saved ledger, per guild.
  If someone it went to whispers back later, after a skip or a reload, their Info is greyed on the row and on the Reply
  Bar, with when it went ("Info already sent 14 min ago"). Reply and Inv are untouched. `/gkeeper info <name>`, typed on
  purpose, still sends it again.
- **"Info+Skip" tick on the queue's strip** (off by default): with it on, Info on a row also skips that row, while the
  Info keeps going out. The strip is now two lines: whispering and inviting on the first, what a click does (Msg,
  Watch, Info+Skip) on the second.
- **`/gk diag`** has three queue lines: rows by state; replies read this session (yes, no, unclear, thank-yous,
  automatic, small talk, slowest); Info sent and remembered, presses refused, rows greyed, Info+Skip uses, Flyers,
  re-invite presses and re-invites seen, and the slowest row and refresh.

- **First-class floating Roster window (`3.1.0-build.5`)**: Promote, Demote, Remove, and Standings now live in a dedicated movable, combat-safe floating window (`GuildKeeperRosterFrame`) with capability-gated tabs, live ready counts, and smart default tab selection instead of living under Blizzard's Options sidebar (which now holds Roster settings and Roster Rules only).
- **Searching > "Search a full level by race and zone"** (`scan.splitFullLevels`, on by default; also
  `/gk set scan.splitFullLevels off`). When a single level comes back with the full 50 results, GuildKeeper asks it
  again one race at a time, and a race still full one zone at a time. Switch it off and a full level is asked once
  and the search moves on. Switching it off while a level is being split stops at once: no further race or zone
  search is sent, the level counts as searched, and its numbers on the Results page are not skewed. `/gk diag` says
  whether it is on.
- **1-click Roster entry points**: open the Roster window directly via `/gk roster` (and `/gk promote`, `/gk demote`, `/gk remove`, `/gk standings`), a live-count Roster button on the Recruiting ticker, a draggable floating Roster button (`Options > GuildKeeper > Roster > Roster button`, Auto/On/Off), the Minimap right-click menu and live tooltip (plus Minimap left-click when Recruiting is off), the `Open Roster` button in Roster settings, or the `GuildKeeper > Toggle Roster Window` keybinding — all strictly dormant when no roster plugin is installed.

### Changed

- **Inv stays on an invited row.** Press it again if the invite did not go through: on Forever the `/ginvite` box comes
  up again, and when the invite is seen the wait starts over and the try is counted ("Invited 0:42 ago (2 so far)").
- **Yes and no, read again from the guild lead's own replies (2026-11-26 to 30).** 44 polite declines that sat as
  questions ("thanks, but I'm ok for now", "spoken for", "just an alt", "not ready yet") are now read as no; 11 yeses
  that came after an apology or a sound ("sorry, was afk, sure invite me", "oh wow umm sure", "I'd be interested in that") are now
  read as yes; "I'm ok, thanks" is no longer read as yes, and "I'm not in a guild right now" no longer as no. Nothing unclear is
  read as yes: a reply with a question, a condition or a no-word in it stays a question. A thank-you later in a
  conversation no longer opens the row again as waiting for you.
- **The minimap button's right-click menu is in two sections**: **Windows** (the bar, the candidate queue, the
  Roster window) and, under a divider, **Options** (Messages, Results, Searching, All options), so it is clear which
  entries open a floating window and which open a page of Options > AddOns > GuildKeeper. `/gk diag` counts both.

### Fixed

- **A whisper the watch list refuses is no longer counted as sent**: the queue window's send reported it sent, wrote
  a contact to the ledger and added it to the stats although nothing went out (and held the whisper gate shut waiting
  for a confirmation that never came).
- **One watch-list warning per person, not one per place**: a listed person found by `/who`, then queued, then refused
  a whisper printed three red WATCH LIST lines with three raid-warning sounds, which read as three people. Now it is one
  line and one sound per listed person every ten minutes, wherever they turn up.

- **A pushed Roster, Kicker or Promoter setup no longer upsets a guild member still on Core 0.2.0**: 0.2.0 switched
  helper mode on for any of them it took (an officer then could not take a helper's results, and a pasted setup was no
  longer refused), and read a Roster push, which carries no kick, promote or demote lists and no kick exceptions, as
  empty lists, clearing a helper's lists and exceptions. These three setups are now pushed under names 0.2.0 does not
  take, so **members on 0.2.0 get no Roster, Kicker or Promoter pushes until they update**. A push from an officer
  still on 0.2.0 is taken as before, without its lists. The Recruiter and Welcomer setups are pushed as before.
- **No error when the game hides a chat line or a roster name (Patch 12.0 secret values)**: in an instance, the game can
  hand addons a guild-chat line or a whisper echo they may not read. The welcome's "someone already greeted them" watch
  and the follow-up's echo watch compared such a line and raised an error; they now skip it. A roster name the game hides
  is treated as not read yet, so it can never count as someone joining or leaving.
- **The minimap menu no longer lists Roster twice.** The Standings entry opened the same Roster window, on the
  same tab, as the Roster entry, so it is gone. Promote, Demote and Remove now appear under Roster only while
  someone is ready for them, with how many (for example "Promote (2)").
- **Roster Standings layout, scrolling, and controls**:
  - Group headers, empty notices, departed rows, and reused member rows now stay left-aligned instead of re-centering when styled.
  - Expanding a member near the bottom of the list now scrolls minimally so the inline detail drawer is immediately visible.
  - Widened Name, Rank, and auto-stretched Reason columns; search now matches the visible `Next (...)` promotion text on "No action" rows; departed rows and tooltips show `Left YYYY-MM-DD` and hide unknown `Level 0`; removed the extra leading indent on detail line 1; guarded "View rule" when the Rules page is absent; and allowed the armed macro summary to wrap cleanly above the column headers when multiple macros are loaded.
- **Promote, Demote, and Remove tables**: widened Join date columns and column spacing so `~YYYY-MM-DD` dates never lose the day digit at 125% Text Size.
- **Welcomes & Census join numbers**:
  - Previewing a welcome or follow-up template containing `{number}` is now strictly read-only and never assigns join numbers or mutates SavedVariables; empty guild buckets omit the health header cleanly instead of showing `next 1st`.
  - Hardened `Census.NumberJoins` against malformed, non-numeric, non-finite, or zero-timestamp records so it matches `JoinNumberHealth` without crashing, and grouped all numeric counts in `/gk diag`.
- **Localization**: corrected the Spanish (`esES`) `TPL_CENSUS_HEALTH_TIP` wording, synced `STANDINGS_ARM_HELP` with the actual Arm/Disarm button labels across German, Spanish, French, and Russian, and refined Russian floor wording and multi-action macro grammar.
- **Welcomes > Settings: "Skip if greeted" now greys out when "Wait before posting" is off**, and sits under it.
  With no wait the guild chat line goes at once, so nobody's greeting could be heard first and the switch did
  nothing. Its tooltip now also says that a skipped joiner is still counted and keeps their number, so guild chat
  will seem to skip that number.

## [3.1.0] - not yet released

**What you do.** Your own game already has every GuildKeeper folder linked, so after an update a `/reload` is enough.
A helper who installs a plugin for the first time restarts the game fully (a new folder is only found at start-up) and
ticks it in the AddOns list. **Giving a helper their part:** they install GuildKeeper and one plugin (Recruiter for
recruiting; Kicker for removing; Promoter for promoting and demoting). You open `/gk share`, press the button for their
job (**Recruiter setup**, **Kicker setup**, **Promoter setup**, or **Roster setup** for both), copy the string and send
it on Discord (it is too long for a whisper). They open `/gk share`, paste it and press **Import**. When they have done
some work, they press **My results** and send you that string; you paste it on your own Helpers page and press
**Import**, and your ledger takes in everyone they contacted, removed, promoted or demoted.

### Changed

- **One addon, GuildKeeper, with plugins.** GuildKeeper holds the code of every feature, and each feature is off
  until a plugin switches it on: **GuildKeeper Recruiter** (recruiting), **GuildKeeper Kicker** (the Remove page),
  **GuildKeeper Promoter** (the Promote and Demote pages) and **GuildKeeper Chat** (the chat recorder). They are
  grouped under GuildKeeper in the AddOns list, and their pages are under the one GuildKeeper entry in
  Options > AddOns. Kicker and Promoter both bring the Roster Rules and Standings pages, once.
- **BoL Core and BoL Recruiter are now GuildKeeper and GuildKeeper Recruiter.** The commands are `/gkeeper` and
  `/gk`; `/bol` still works. A setup string from your guild lead imports as before.

### Added

- **GuildKeeper Chat** replaces ChatRecorder: every chat line is kept in its own saved file and can be searched on
  the Chat Recorder page. New: **Keep guild and officer chat only**, and a **Guild only** box on the search. An
  existing ChatRecorder history is brought over once, the first time both are installed.
- **Helper setups per plugin**: a Kicker setup (the kick list) and a Promoter setup (the promote and demote lists),
  beside the Recruiter setup and the combined Roster setup.
- **/gk diag** says which features are on, which addon switched each on, how long they took to start and what they
  registered, and what the chat recorder holds.

### Removed

- The BoL Core and BoL Recruiter folders. Their saved settings from the 0.1.0 test builds are not carried over:
  paste your guild lead's setup string again.

### Fixed

- **The Chat Recorder page is laid out under its title.** Its intro ran up over the Options window's own title bar
  and search box, and the first two switches sat on the big "Chat Recorder" title. Every row now starts under the
  intro, however many lines the intro takes in your language, the switches no longer overlap each other, and the
  history list ends a little above the bottom edge. The simulator check now walks this page in all five languages
  and fails any page with something above its title's divider.

## [0.1.0] - 2026-11-27 (test builds only, as BoL Core and BoL Recruiter)

The first test builds for guild officers, as two addons: BoL Core (the shared core) and BoL Recruiter (recruiting).
