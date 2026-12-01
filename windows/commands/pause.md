---
description: Pause or resume Session Popup cards and sounds (Windows)
argument-hint: "[30m | 1h | 2h | tomorrow | resume-only | off]"
---

Pause or resume the user's Session Popup cards. While paused, cards and sounds are hidden; cards still collect and appear together with one sound when the pause ends.

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File "${CLAUDE_PLUGIN_ROOT}/scripts/hook.ps1" -Pause <value>`

What the user asked for: "$ARGUMENTS". Use their length of time (`30m`, `1h`, `2h`, `90m`), `tomorrow` (8 am), `resume-only`, or `off` to resume. With nothing given, run `-Themes` to show the settings and ask how long. Report what it prints. While paused the cards are hidden, so `/session-popup-windows:pause off` resumes early.
