# GuildKeeper 2.0 (World of Warcraft: Forever)

Finds unguilded players, whispers them, and tracks which pitch actually converts — plus full roster management, rules, and standings.

GuildKeeper 2.0 is the **World of Warcraft: Forever** (`_forever_`, Interface `16001`) port of GuildKeeper. It natively supports Forever's two-part character names (`FirstName Surname`), ruleset partitioning (`Normal`, `PvP`, `Roleplay`, `Roleplay PvP`, `Hardcore`) on a single mega-realm, deeper 1–60 `/who` bisection and classic zone narrowing, the compact Candidate Queue & Reply Drawer, and the 2.0 Roster Rules & Standings UI.

## The one thing worth understanding

Blizzard gates every outward action behind a hardware event. Sending a `/who`,
sending a whisper, and sending a guild invite each require a real click or
keypress — no addon can do them on a timer, and any addon that claims otherwise
is not doing what it says. On Forever the client lets no addon send a guild invite
at all, so an invite is yours: the Inv button puts `/ginvite <name>` in a copy bar,
you paste it into chat and press Enter, and GuildKeeper records the invite from the
game's own confirmation line.

So GuildKeeper does not try to reduce your clicks. It makes each one worth more.
Everything it does between your presses — planning which query to run next,
detecting when a result set was silently truncated, filtering out players you have
already contacted, ordering who to approach — is free, and that is where all of its
value lives.

## What it does

- **Finds people.** Sweeps `/who` across the realm, slicing queries so results are
  never silently truncated, and remembering its position across sessions.
- **Prioritises intelligently.** Rather than walking a flat list of query
  combinations, it weights them by how well they have actually performed, by time
  of day, while guaranteeing nothing is ever starved out entirely.
- **Whispers from templates.** A pool of templates with token substitution, used in
  order or at random, each one measured.
- **Tracks what worked.** Replies, joins, declines and retention, broken down
  by template and by source, so a pitch that does not work becomes visible.
- **Changes the guild message of the day, every day.** From lines you write, in order or at
  random, with the date, member count and Discord filled in, once a day at the first login
  of a character who may change it (2.5.12; the Message of the Day page).
- **Demotes, and keeps the bank's gold ledger.** The Demote Members page (was GuildDemote) and the
  Gold Ledger page and window (was GoldLedger), folded in with 2.5.14.
- **Stays out of the way.** Inbound leads — a reply, a Trade-chat request, a Guild
  Finder applicant — interrupt your sweep so the next press handles them.

## Requirements

- World of Warcraft: Forever (`_forever_`, Interface `16001` / 1.60.1 or later)
- A guild, and ideally a rank that can invite. Without invite permission GuildKeeper
  still finds and whispers candidates so you can hand names to an officer.
- **Optional:** [`MelloUI`](../../MelloUI) (`## OptionalDeps: MelloUI`). Standalone,
  GuildKeeper uses 100% native Blizzard chrome; when `MelloUI` is installed, its
  Ticker bar and Candidate Queue drawer automatically adopt `MelloUI`'s Gilded Slate
  palette, Edit Layout movers, and live `Modern <-> Default` skin switching.

## Upgrading from GuildCrier

**Rename the saved-variables file as well, or your data will not come across.**

WoW names that file after the addon *folder*, not after the variables in it:
`WTF/Account/<ACCOUNT>/SavedVariables/GuildCrier.lua`. Renaming the addon orphans it —
the client looks for `GuildKeeper.lua`, does not find it, and starts you empty. Nothing
warns you, and the old file stays on disk looking intact.

```
cd "World of Warcraft/_forever_/WTF/Account/<ACCOUNT>/SavedVariables"
cp GuildCrier.lua GuildKeeper.lua
```

Copy rather than move, so the original stays as a fallback. On the next login GuildKeeper
adopts the data, drops the old variable, and prints one line naming it.

**If instead you see "Starting a new database", stop and do not log out.** The copy did
not happen, and logging out writes an empty database over the slot. The old file is still
there; copy it and reload.

What comes across: settings, every ledger entry, your edited templates, and the join
dates. The join dates are the reason this matters — they cannot be rebuilt, because the
client does not report when anybody joined (`Roster/Census.lua`). A reset re-grades every
member as "in the guild at least since today".

## Installing

**One addon with plugins (3.1.0, the fat core).** `GuildKeeper` holds the code of every feature: the guild's roster
facts, the watch list, the settings panel, setup strings, recruiting, the roster rules and standings, the Remove,
Promote and Demote pages, and the chat recorder. Each feature is **off until a plugin switches it on**:
`GuildKeeper_Recruiter` (recruiting), `GuildKeeper_Welcomer` (greeting the people who join and the Welcomes page;
everyone who joins, whoever invited them; with Recruiter its recruits are greeted once, through Recruiter), `GuildKeeper_Kicker` (the Remove page), `GuildKeeper_Bank` (the Bank Stock page: what the guild bank should hold, buying what is short, and the gold the bank owes for it), `GuildKeeper_Promoter` (the Promote and
Demote pages; Kicker and Promoter both bring Roster Rules and Standings, once) and `GuildKeeper_Chat` (the chat
recorder, in its own saved file). **Guild lead mode**, a checkbox on GuildKeeper's Interface page (off by default, for
the whole account, applied at the next `/reload`), switches on every feature but chat, and also the guild lead's own pages:
the gold ledger, the guild records, the message of the day and the Discord claims. With it the guild lead needs no
plugin. Until 2026-12-21 those were a separate private folder, `GuildKeeper_GM`, which is now a stub that hands its
data to GuildKeeper once (`Data/Lead.lua`) and can then be removed. Every folder is grouped under GuildKeeper in
the AddOns list, and every page is under the one GuildKeeper entry in Options > AddOns. The commands are `/gkeeper` and
`/gk` (`/bol` still works). A guild helper installs GuildKeeper and the plugins for their job. A new folder is only seen
after a full restart of the game, and may need ticking in the AddOns list on each character. Design:
[`docs/design/2026-11-28-guildkeeper-fat-core-thin-shells.md`](../../../docs/design/2026-11-28-guildkeeper-fat-core-thin-shells.md).

### Guild helpers

The guild lead gives each helper a setup string for their part, from the **Helpers** page
(`/gkeeper share`): **Recruiter setup** carries his whisper lines and their rotation, every recruiting
switch, who is searched for and who may be whispered again; **Kicker setup** and **Promoter setup** carry the
rank ladder and rules and his list of who to remove, or who to promote and demote; **Roster setup** carries all three. Both carry the watch list, names only. The
helper pastes it on their own Helpers page and presses **Import**: their settings are replaced with his,
and their GuildKeeper is a helper's from then on. It starts with none of his history and builds its own
view from the live roster; the Remove, Promote and Demote pages work from his lists alone (he decides,
they press, one press per person); nobody on the watch list is ever whispered or invited, whatever is
installed. The page says plainly what the helper's guild rank may do. **My results** makes a string of
everything the helper did; the lead pastes it on his Helpers page and his ledger takes it in, so nobody
is contacted twice. The strings are long: send them on Discord, not in a whisper.

Copy or symlink the folders into `World of Warcraft/_forever_/Interface/AddOns/` (each folder by its own
name), or install the release zips: `Tests/package.sh` builds one zip per public folder (GuildKeeper and its four
public plugins; never the guild lead's GuildKeeper_GM stub), for CurseForge.

## Using it

It works out of the box. There is no setup step — it ships with whisper
templates that fill in your guild name and the recruit's name automatically, so
the first press does something useful.

**The button is the whole interface**, and that is meant literally: a small bar
with one button on it is the only thing GuildKeeper puts on your screen.
Everything else — the messages it sends, what it has found, which levels it
searches — is a page in the game's own options panel, where configuration
belongs.

The button tells you what it is about to do before you press it, and does the
next useful thing: searching when it has nobody queued, whispering when it does.
Press it repeatedly. That is the loop.

It **whispers but does not invite** — reaching out costs the recipient nothing,
and an unsolicited guild invite is more intrusive. On Forever there is no *Send
guild invites* setting (since 2.5.11): you invite the people who said yes with each
row's **Inv** button and the copy bar, or **Invite yeses** to go through them in order.

**One invite at a time (2.7.0).** When you send the `/ginvite` in chat, GuildKeeper
sees it: the row reads **[INVITED]** and counts the wait, the next person who said
yes is marked **[NEXT]**, and their `/ginvite` comes up in the copy bar when this one
joins, declines or can't be invited, or after two minutes ("Wait for the join", a
switch on the bar; off, the next comes up at once). Someone who joins leaves the
queue. A decline, "already in a guild", "offline" or "no answer" stays on the row.
**Click a row** for the whispers with that person (from GuildKeeper Chat) and a small
window to answer in; select lines there to copy them, and + and - for the text size.
**Shift-click a name** (on a row or in the window) to put it in the chat you are typing.
A row stays until you Skip it or they join, whatever you send them (2.8.1). The **Msg**
tick makes the row you click the big button's next. To put somebody on the watch list, right-click
the row, or press **Watch** in that person's whispers.
**No** on a row (2.8.2) marks someone who said no: the row reads [NO], the big button passes it,
and its Info button becomes **Flyer**, a one-whisper "take my flyer anyway" you write on the Flyer page.

### Commands

| Command | What it does |
|---|---|
| `/gkeeper` | open the options panel |
| `/gkeeper go` | do the next thing |
| `/gkeeper scan` | search for more candidates |
| `/gkeeper skip` | skip whoever is next |
| `/gkeeper next` | say what the next press will do |
| `/gkeeper ticker` | show or hide the bar |
| `/gkeeper queue [tab]` | toggle the candidate queue drawer, or open on `all`, `accepted`, `questions`, or `outreach` |
| `/gkeeper reply [text]` | open the queue drawer on the next waiting reply (or send `text` to them) |
| `/gkeeper add [name]` | add a name, a pasted list, or your target |
| `/gkeeper mouseover` | add whoever is under your cursor |
| `/gkeeper invite <name>` | invite one player, by name, because you decided to |
| `/gkeeper info <name>` | whisper one player the guild description (the Info message; long text goes as several whispers) |
| `/gkeeper applicants` | list Guild Finder applicants and what they wrote |
| `/gkeeper accept <name>` | accept an applicant |
| `/gkeeper decline <name>` | decline an applicant |
| `/gkeeper keyword` | list, add or remove chat keywords |
| `/gkeeper note <name> [text]` | read or write a private note |
| `/gkeeper templates` | open the message editor |
| `/gkeeper welcome` | open the Welcomes page: the greetings and when they go (GuildKeeper Welcomer) |
| `/gkeeper bands` | open the level bands page |
| `/gkeeper from <level>` | start the next search at the band holding that level (class by class, on the class it is on) |
| `/gkeeper restart` | start the search over from the lowest band |
| `/gkeeper stats` | open the results page |
| `/gkeeper members [n]` | list members by how long they have been in the guild |
| `/gkeeper rules` | list the promotion, demotion and kick rules |
| `/gkeeper rules defaults` | install a starting ladder derived from your rank list |
| `/gkeeper rules on\|off\|remove <n>` | enable, disable or delete one rule |
| `/gkeeper rules conflicts` | show rules that would send one member two ways |
| `/gkeeper rules add <line>` | write a rule as one line: `promote "Trials" from 5 to 4 atrank 14d active 30d` |
| `/gkeeper rules set <n> <criteria>` | change one rule; `noatrank`, `nolevels` and so on clear a criterion |
| `/gkeeper rules try <line or n>` | dry-run a rule against the roster without saving it |
| `/gkeeper rules export` | print every rule as a line the other character can paste |
| `/gkeeper rules edit` | open the rules page |
| `/gkeeper plan [action]` | counts per action and standing, and why a list is empty; with an action, the names |
| `/gkeeper plan exceptions` | the kick exceptions: the file (`Data/KickExceptions.lua`) and the ones added in game, each name, date added, reason, whether in the guild and until when |
| `/gkeeper exempt <name> <days\|perm> [reason]` | add someone to the kick exceptions for a number of days (or for good), or change the time of someone already on them; guildmates' GuildKeepers receive it (3.1.0-build.6) |
| `/gkeeper unexempt <name>` | take someone off the in-game kick exceptions (3.1.0-build.6) |
| `/gkeeper exempt rule add "<name>" <conditions> [reason "text"] [ends 30d] [off]` | a kick exception by rule, guild-wide: everyone matching all of `class mage,warrior`, `level 50-60` (or `>=50`, `<=20`), `rank Officer,Veteran` (or `>=Veteran`), `note "text"`, `onote "text"`, `online 14d`, `zone "name"`, `altof "Main,Other"`, `joined 14d` is never removed (3.2.1) |
| `/gkeeper exempt rule list` / `remove <name>` / `on <name>` / `off <name>` | list the exception rules with what each spares now; delete one; switch one on or off |
| `/gkeeper exceptions` | list the kick exceptions: who, until which day and how long is left, and why (3.1.0-build.6; the end date since 2026-12-08) |
| `/gkeeper plan marked` | the kick list: everyone marked by hand on Remove Members, who marked them, when, the reason, and whether in the guild (2.12.0) |
| `/gkeeper why <name>` | one member's standing and the reason for it |
| `/gkeeper roster [tab]` | toggle the floating Roster window, or open on `promote`, `demote`, `remove`, `standings` or `exceptions` |
| `/gkeeper standings` | open the floating Roster window on the Standings tab |
| `/gkeeper motd [now]` | open the guild message of the day page; `now` sets today's message |
| `/gkeeper demoter` (also `/demoter`, `/gdm`) | open the Roster window on Demote: pick members, demote each one rank per press (was GuildDemote) |
| `/gkeeper watch [First Last]` | open the Watch list page, or put someone on it: people removed for cause, never queued, whispered or invited, and warned about when they turn up (2.5.19) |
| `/gkeeper sync [status]` | open the Sync page: which data syncs with guildmates and which settings you push to lower ranks or take from higher ranks, one checkbox each; `status` prints the courier sync's counts (3.2.0) |
| `/gkeeper kicked [clear\|add First Last]` | open the Removed & Left page (or list it): people removed from the guild, never recruited again, and people who left, not approached for 90 days, all kept out quietly; `clear` lets recruiting approach one again, `add` keeps one out by hand (2026-12-04) |
| `/gkeeper promoter` | open the Roster window on Promote: pick members, promote each one rank with one press; "Tick the due" picks who your promote rules propose |
| `/gkeeper remover` | open the Roster window on Remove: pick members, remove each with one press; "Tick the inactive" picks who the inactive check proposes; the Kick list row marks people by hand (a name, or the ticked rows) and "Tick the marked" picks them (2.12.0) |
| `/gkeeper kickqueue [add\|remove\|list\|log\|clear] [First Last -- reason]` (also `/gkeeper kq`) | open the Kick Queue tab on Remove (or list it in combat): queue or remove members in FIFO order with reasons, inspect completed kicks, or work the queue one click per kick |
| `/gkeeper bank` | open the guild bank's stock: the lists, what is short, buying it at the auction house, and the gold the bank owes you (GuildKeeper Bank) |
| `/gkeeper gold` (also `/gold`, `/goldledger`) | open the gold ledger for the guild bank tab (was GoldLedger) |
| `/gkeeper gold letters [name or word]` (also `/gold letters`) | every letter your mailbox has shown, gold or not: the day first seen, sender, subject and what came with it, newest first (2.10.0) |
| `/gkeeper gold bank [name or item]` (also `/gold bank`) | every deposit into the guild bank its logs have shown, gold and items: about when, who, and how much or what, newest first (2.11.0) |
| `/gkeeper arm <promote\|demote\|kick>` | load that action's macro |
| `/gkeeper disarm <action>` | empty that macro |
| `/gkeeper promote [name]` | open Promote in the Roster window, or arm promoting one named member by one rank |
| `/gkeeper demote [name]` | open Demote in the Roster window, or arm demoting one named member by one rank |
| `/gkeeper kick [name]` | open Remove in the Roster window, or arm removing one named member |
| `/gkeeper remove [name]` | open Remove in the Roster window, or arm removing one named member |
| `/gkeeper keep <name> [for 30d] [until YYYY-MM-DD] [because <reason>]` | exempt a member from every roster rule, with a reason and an expiry; bare, it toggles |
| `/gkeeper new [addon]` | show again what is new in this update, for every installed addon or one (`recruiter`, `welcomer`, `kicker`, `promoter`, `core`) |
| `/gkeeper diag` | print everything a bug report needs, in one paste |
| `/gkeeper perf` | measure what GuildKeeper spends of the CPU: type it, play a few minutes, type it again and send what it prints (`/gkeeper perf off` stops it) |
| `/gkeeper config` | open the options panel |
| `/gkeeper set <name> <value>` | change one setting directly |
| `/gkeeper reset <setting>` | restore a setting to its default |
| `/gkeeper share` | open the Helpers page: setup strings for helpers, and helpers' results (3.0.0) |
| `/gkeeper export <recruiter\|roster\|results>` | make that string and open the Helpers page with it selected to copy (3.0.0) |
| `/gkeeper import` | open the Helpers page to paste a setup or results string (3.0.0) |
| `/gkeeper helper [on\|off]` | say whether this is a helper's GuildKeeper and what this rank may do; `on` or `off` switches helper mode (3.0.0) |
| `/gkeeper helpers` | the helpers whose results this GuildKeeper has taken in, with what each did (3.0.0) |

### What's new window

After an update, the first login shows a window with what changed in GuildKeeper and in each GuildKeeper plugin you
have installed, one at a time. **Got it** or the X puts it away; it is not shown again for that version on any of your
characters (the record is account-wide, `GuildKeeperDB.whatsNew`). It never opens in combat. `/gk new` shows every
installed addon's notes again, `/gk new recruiter` (or welcomer, kicker, promoter, core) one addon's.

**Any other addon can use the same window** (GuildKeeper Whispers, which names GuildKeeper in `## Dependencies` since
its 0.4.0, when its folder changed from `BoL_Whispers` to `GuildKeeper_Whispers`; Auction Deals, BoL Calendar and
GuildPolls, which list it in `## OptionalDeps`; either way it loads after GuildKeeper). At file load:

```lua
local GK = rawget(_G, "GuildKeeper")
if GK and GK.WhatsNew then
	GK.WhatsNew.Register("GuildKeeper_Whispers", {
		name = "GuildKeeper Whispers",   -- the title reads "New in GuildKeeper Whispers 0.4.0"
		version = "0.4.0",               -- the release these notes describe; a new version shows them again
		fresh = GuildKeeperWhispersDB == nil,   -- this addon's own first install: record quietly, show nothing
		sections = {
			{ heading = "Whispers", items = { "**Shift-click** a name to whisper them." } },
		},
	})
end
```

`**word**` is drawn in gold. A section may add `picture = { texture = "Interface\\AddOns\\GuildKeeper_Whispers\\Media\\Shot",
width = 384, height = 192 }`, a texture the addon ships (a power-of-two TGA); anything outside `Interface\AddOns\` is
refused. The addon's own slash command can reopen its notes with `GK.WhatsNew.Open("GuildKeeper_Whispers")`. Without
GuildKeeper the window does not appear.

GuildKeeper's own picture, `Media/WhatsNewSync.tga` (the Sync page's Push and Take rows), is **not in git**: it is
drawn with Blizzard's UI textures and font, and the workspace keeps no Blizzard art in git
(`Retail/Guides/ArtAssets.md` section 8). It is gitignored, stays on disk, and is drawn by the UI simulator:
`dotnet run --project Tests/cs/Checks -- whatsnew-picture` (add `--if-missing` to keep a picture already drawn).
`Tests/release.sh`, `Tests/package.sh` and `Forever/Publish/export.sh` draw it when it is absent, and the package
step refuses to build a zip without it. On a fresh checkout `Tests/whatsnew.lua` notes that the picture is not drawn
and names the command, rather than failing.

### If you do not play in English

Two things need your attention, and the addon will not work properly without
them:

- **Chat keywords are English.** They cannot be derived from the game, so add
  your own with `/gkeeper keyword add <phrase>` or chat monitoring will never
  match anything.
- **The interface translation is machine-generated** and has not been reviewed
  by a native speaker. Corrections are genuinely welcome.

Default whisper templates are English only, on purpose. A machine-translated
recruitment pitch is sent to strangers, publicly, representing your guild, in a
language nobody involved can check. Write your own instead — the settings panel
is the right place.

## What it does not do

- **It cannot recruit for you while you are away.** Blizzard gates searching,
  whispering and inviting behind a real keypress or click. Any addon claiming
  otherwise is not doing what it says.
- **It only offers players who are not already in a guild.** Poaching is
  planned as an option and is not built.
- **It does not touch your chat.** Replies are observed, never intercepted —
  Blizzard's chat and any other messaging addon behave exactly as they would
  without GuildKeeper installed.
- **It writes no guild notes.** Blizzard closed that to addons, so notes taken
  with `/gkeeper note` are stored locally and are visible only to you.

## Localization

Ships in English, German, French, Spanish and Russian. **The non-English
translations are machine-generated and have not been reviewed by native speakers** —
they are marked as such in the source, and corrections are genuinely welcome.

Default whisper templates ship in English only. A machine-translated recruitment
pitch is sent to strangers, publicly, representing your guild, in a language neither
its author nor you can verify — so those wait for a native pass rather than shipping
on a guess.

## Contributing

The test suite runs offline, with no game client:

    ./Tests/run.sh                                # 1,956 Lua checks + pronoun, static & UI-sim gates
    luajit -joff Tests/bench.lua [session [N]]    # per-event cost under a realistic load (not a test; prints timings)
    dotnet run --project Tests/cs/Checks -- static-check --self-test     # zero-suppression selene, luacheck, LuaLS & bytecode GGET/GSET
    dotnet run --project Tests/cs/Checks -- coverage-check               # 96.8% LuaJIT bytecode executable-line ratchet
    dotnet run --project Tests/cs/Checks -- ui-sim-check --all-locales   # 1,155 live Blizzard-UI + MelloUI simulator checks
    dotnet run --project Tests/cs/Mutate -- mutate                       # 227/227 sandboxed behavioural mutation sweep
    dotnet run --project Tests/cs/Mutate -- config-mutants               # 27/27 boolean schema default mutation sweep

The checks and sweeps are C# since 2026-11-15 (`Tests/cs/Checks` also runs `pronoun-check`,
`field-audit`, `reach-audit` and `guard-check`; their own tests are `dotnet test Tests/cs.Tests/Checks`
and `Tests/cs.Tests/Mutate`). The Python originals (`Tests/<name>.py`) were retired on 2026-11-16 and
are in git history; `mutate` kept their lock and ledger format, so a ledger they left can still be resumed.

The last two are the unusual part. A passing suite proves the tests ran; it
does not prove they would have noticed if the code were wrong. `mutate.py`
breaks one behaviour at a time and checks that something fails. A mutant that
survives means either a missing test or code nothing needs — and it is worth
deciding which, because writing a test for unnecessary code makes it look
load-bearing to whoever reads it next.

## Documentation & Release Notes

- [`FEATURES.md`](FEATURES.md) — complete feature catalog and module inventory
- [`CHANGELOG.md`](CHANGELOG.md) — Keep-a-Changelog version history
- [`docs/releases/INDEX.md`](docs/releases/INDEX.md) — release index ([`v2.5.10`](docs/releases/v2.5.10.md), [`v2.5.9`](docs/releases/v2.5.9.md), [`v2.5.8`](docs/releases/v2.5.8.md), [`v2.5.7`](docs/releases/v2.5.7.md), [`v2.5.6`](docs/releases/v2.5.6.md), [`v2.5.5`](docs/releases/v2.5.5.md), [`v2.5.4`](docs/releases/v2.5.4.md), [`v2.5.3`](docs/releases/v2.5.3.md), [`v2.5.2`](docs/releases/v2.5.2.md), [`v2.5.1`](docs/releases/v2.5.1.md), [`v2.5.0`](docs/releases/v2.5.0.md), [`v2.4.14`](docs/releases/v2.4.14.md), [`v2.4.13`](docs/releases/v2.4.13.md), [`v2.4.12`](docs/releases/v2.4.12.md), [`v2.4.11`](docs/releases/v2.4.11.md), [`v2.4.10`](docs/releases/v2.4.10.md), [`v2.4.9`](docs/releases/v2.4.9.md), [`v2.4.8`](docs/releases/v2.4.8.md), [`v2.4.7`](docs/releases/v2.4.7.md), [`v2.4.6`](docs/releases/v2.4.6.md), [`v2.4.5`](docs/releases/v2.4.5.md), [`v2.4.4`](docs/releases/v2.4.4.md), [`v2.4.3`](docs/releases/v2.4.3.md), [`v2.4.2`](docs/releases/v2.4.2.md), [`v2.4.1`](docs/releases/v2.4.1.md), [`v2.4.0`](docs/releases/v2.4.0.md), [`v2.3.1`](docs/releases/v2.3.1.md), [`v2.3.0`](docs/releases/v2.3.0.md), [`v2.2.0`](docs/releases/v2.2.0.md), [`v2.1.0`](docs/releases/v2.1.0.md), [`v2.0.0`](docs/releases/v2.0.0.md))

## License

MIT.
