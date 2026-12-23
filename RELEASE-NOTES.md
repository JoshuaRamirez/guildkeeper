## 0.16.4: search the list of people who left

### New features

- **The Removed & Left page has a search box.** Type part of a name, or of the officer who removed them, to narrow the list. The mouse wheel moves three rows at a time, and a long list scrolls more smoothly.

### Bug fixes

- **An applicant answered with /gkeeper accept or /gkeeper decline stayed in the queue,** so the next press could whisper someone who had just been declined. They leave the queue now.
- **Level ranges that had never been searched could be left for last,** because joining two of them recorded the result as searched and empty.
- **Text was cut off** on the Rules page with the game's text size enlarged, and at the right edge of the Removed & Left and Watch List pages in German.
- **"No player named ..." lines** that GuildKeeper's own hidden messages can cause are hidden on newer game clients too.

### Known issues

- Guild lead mode has been tested outside the game only. If a page is missing after /reload, tell an officer.
- If the game still slows down, type /gkeeper perf, play a few minutes, type it again and send what it prints to an officer.
