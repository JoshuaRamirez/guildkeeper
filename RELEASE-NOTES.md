## 0.2.5: the Roster bar and the recruiting bar stay still in combat

### Bug fixes

- **The Roster bar jumped every time you went into or out of combat.** It grew taller to say "In combat: the roster button waits", its button vanished, and both came back when combat ended. Now the bar stays exactly as it was through combat: same size, same place, same text. Its button does nothing if pressed in combat (the game does not allow it then), and the bar catches up once, when combat ends.
- **The recruiting bar shrank in combat and grew back after.** It collapsed to a short label and hid its totals line and reply button for the fight. Now it keeps its size, label and buttons through combat. A whisper that arrives mid-fight shows on the bar when combat ends; pressing the bar's own buttons in combat still works and updates the label at once.
