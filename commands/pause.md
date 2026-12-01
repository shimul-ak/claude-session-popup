---
description: Pause or resume Session Popup cards and sounds
argument-hint: "[30m | 1h | 2h | tomorrow | resume-only | off]"
---

Pause or resume the user's Session Popup cards. While paused, cards and sounds
are hidden. Cards still collect, and when the pause ends they all appear
together with one sound.

The script is `python3 "${CLAUDE_PLUGIN_ROOT}/scripts/session-popup.py"`.

What the user asked for: "$ARGUMENTS"

- A length of time (`30m`, `1h`, `2h`, `90m` and so on), `tomorrow` (until 8 am tomorrow) or `resume-only` (until they resume): run it with `--pause <that>`.
- `off` or `resume`: run it with `--pause off`.
- Nothing: run it with `--themes` to show the current settings, including the pause, and ask how long to pause for.

Report what the script prints. Mention that the same choices are on the cards: right-click any card or click ⋯, then Pause pop-ups. While paused the cards are hidden, so `/session-popup:pause off` is the way to resume early.
