---
description: Preview or switch the Session Popup colour theme
argument-hint: "[purple | claude-light | claude-dark | claude-clay | claude-auto]"
---

Help the user pick a colour theme for their Session Popup cards.

The themes:
- `purple`: deep purple cards
- `claude-light`: Claude's light surfaces with clay (#D97757) accents
- `claude-dark`: Claude's dark surfaces with clay accents
- `claude-clay`: solid clay cards
- `claude-auto`: claude-light or claude-dark, following the Mac's appearance (the default)

If the user named a theme ("$ARGUMENTS" is not empty), save it and show its preview:

```bash
python3 "${CLAUDE_PLUGIN_ROOT}/scripts/session-popup.py" --theme $ARGUMENTS
```

If no theme was named, list the themes (the current one has a `*`):

```bash
python3 "${CLAUDE_PLUGIN_ROOT}/scripts/session-popup.py" --themes
```

Then ask which one they want to see. To preview a theme without saving it, run the script with `--preview <theme>`. A preview shows three sample cards in the user's pop-up position. It closes when they click it, or after a minute.

The first run may take up to 30 seconds while the pop-up is compiled.
