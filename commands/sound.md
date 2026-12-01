---
description: Choose the Session Popup sound, or turn it off
argument-hint: "[Glass | Ping | Pop | Hero | Funk | Purr | Submarine | Tink | off]"
---

Set the sound Session Popup plays when a card arrives. Approval requests use
Ping, or Glass if Ping is the chosen sound, so the two kinds sound different.

The script is `python3 "${CLAUDE_PLUGIN_ROOT}/scripts/session-popup.py"`.

What the user asked for: "$ARGUMENTS"

- A sound name or `off`: run it with `--sound <name>`. It plays the new sound once.
- Nothing: list the sounds (Glass, Ping, Pop, Hero, Funk, Purr, Submarine, Tink, or off), show the current one with `--themes`, and ask which they want.

The same choice is on the cards: right-click any card or click ⋯, then Sound.
