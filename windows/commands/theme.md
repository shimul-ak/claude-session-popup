---
description: Preview or switch the Session Popup colour theme, or make your own colours (Windows)
argument-hint: "[purple | claude-light | claude-dark | claude-clay | claude-auto | custom <your colours in words>]"
---

Help the user choose the colours of their Session Popup cards. Run the script with PowerShell:
`powershell.exe -NoProfile -ExecutionPolicy Bypass -File "${CLAUDE_PLUGIN_ROOT}/scripts/hook.ps1" <options>`

The built-in themes: `purple`, `claude-light` (Claude's light surfaces with clay #D97757), `claude-dark`, `claude-clay` (solid clay cards) and `claude-auto` (light or dark, following Windows; the default).

What the user asked for: "$ARGUMENTS"

- **A theme name:** `-Theme <name>` saves it and shows a live preview.
- **Nothing:** `-Themes` lists the themes (current one marked `*`) and the settings; ask which to see. `-Preview <name>` shows one without saving.
- **Their own colours**, in words or hex: choose colours and run `-Colors '<json>'`, optionally with `-Base <theme>`. Only name the colours you change: `card`, `border`, `title`, `text`, `meta`, `accent` (tick dot and answer buttons), `accentText`, `approval`, `approvalText`, `button`, `buttonText`, `pill`, `pillText`. Keep text readable (aim for 4.5:1 contrast between `text`/`title` and `card`, and `accentText` and `accent`).
- **Back to a built-in theme:** `-Theme <name>`; `-ResetColors` forgets their colours.

They can also switch on the cards: right-click any card or click the ... pill, then Theme.
