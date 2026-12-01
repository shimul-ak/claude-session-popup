---
description: Choose the Session Popup sound, or turn it off (Windows)
argument-hint: "[Notify | Messaging | Calendar | Email | Ding | Chimes | Chord | Tada | off]"
---

Set the Windows sound Session Popup plays when a card arrives. Approval requests use a different sound so the two kinds sound different.

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File "${CLAUDE_PLUGIN_ROOT}/scripts/hook.ps1" -Sound <name>`

What the user asked for: "$ARGUMENTS". With nothing given, list the sounds, show the current one with `-Themes`, and ask. The same choice is on the cards: right-click a card or click ..., then Sound.
