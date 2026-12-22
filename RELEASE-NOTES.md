## 0.15.31: rank changes and removals reach only the right members

### Bug fixes

- **A rule from "All ranks" to a set rank also moved members who were already there or past it.** A rule that promotes to rank 4 also promoted members at rank 4 and officers above it, and a rule that demotes to rank 5 also demoted members at rank 5 and below. Now only members who still have to reach the rank are matched. Rules that name their source ranks work as before.
- **"Skip this one" could lead to a second promotion or demotion.** When it was pressed while the button waited for the roster, the same person was offered again although the first change had worked. Now Skip does nothing until the roster has answered, which takes 8 seconds at most.
- **A prepared kick macro could still hold someone who had just become a kick exception.** This happened when the roster changed between preparing the macro and pressing it. The name is now taken out. On long lists, the next batch now also loads and the removals are recorded.
- **Saving a rule could switch it back on.** This happened when the rule was unticked while its form was open. It now stays off.
- **A new exception rule that ended in "off" caused a Lua error** and could not be saved.
- **A kick exception for the longest Cyrillic names was saved but did not protect the member.**
- **A bar or window that was being dragged when a fight started stayed attached to the cursor.** This affected the recruiting bar, the recruiting queue and the Roster bar.
- **The Remove Members page returned to Members after every fight.** It now returns to the page that was open, such as Kick Queue or Kick Log.

### Known issues

- If the game still slows down, type /gkeeper perf, play a few minutes, type it again and send what it prints to an officer.
