---
description: Preview or switch the Session Popup colour theme, or make your own colours
argument-hint: "[purple | claude-light | claude-dark | claude-clay | claude-auto | custom <your colours in words>]"
---

Help the user choose the colours of their Session Popup cards. The script is
`python3 "${CLAUDE_PLUGIN_ROOT}/scripts/session-popup.py"`.

The built-in themes:
- `purple`: deep purple cards
- `claude-light`: Claude's light surfaces with clay (#D97757) accents
- `claude-dark`: Claude's dark surfaces with clay accents
- `claude-clay`: solid clay cards
- `claude-auto`: claude-light or claude-dark, following the Mac's appearance (the default)

What the user asked for: "$ARGUMENTS"

- **A built-in theme name:** run the script with `--theme <name>`. It saves the theme and shows a live preview.
- **Nothing:** run it with `--themes`, which lists the themes (current one marked `*`) and the current settings. Then ask which one they'd like to see. `--preview <name>` shows a theme without saving it.
- **Their own colours**, in words ("dark navy cards with clay buttons") or as hex codes: choose the colours and run it with `--colors '<json>'`. Add `--base <theme>` to set the theme the colours start from; the default is claude-auto. Only name the colours you change:
  - `card`: card background (the border follows it unless `border` is set)
  - `border`: card outline
  - `title`: session name and the question
  - `text`: the reply
  - `meta`: the time and the small icons
  - `accent`: the tick dot and the answer buttons
  - `accentText`: the tick and the answer-button text
  - `approval`: the "needs approval" dot and text
  - `approvalText`: the "!" in the approval dot
  - `button` and `buttonText`: app buttons such as Commit
  - `pill` and `pillText`: the ⋯, Clear all and +N more pills

  Keep text readable: check contrast between `text` and `card`, `title` and `card`, and `accentText` and `accent`. Aim for at least 4.5:1, and say so if the user's choice falls short. The command saves the colours as the `custom` theme and shows a preview.
- **Back to a built-in theme:** `--theme <name>`. To forget their colours as well, use `--reset-colors`.

Tell the user they can also switch themes on the cards themselves: right-click any card or click ⋯, then Theme. The first run may take up to 30 seconds while the pop-up is compiled.
