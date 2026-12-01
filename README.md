# Session Popup

A Claude Code plugin for macOS. When a session in the Claude desktop app is waiting for you, a card pops up with a sound. It shows the session's name and its last reply. One click opens that session.

![The four themes](docs/themes.png)

## What it does

- **Only when a session is really waiting.** A session that still has a background command or agent running stays quiet, because it will carry on by itself.
- **One click opens the session.** ✕ closes a card without opening it.
- **Expand a card (⌄)** to see the full reply, plus the session's question and its buttons. A reply button opens the session and pastes that answer into the message box; you press Enter. App buttons such as Commit open the session so you can use them there.
- **A tidy stack.** Newest card on top and three at a time; "+N more waiting" shows the rest. A session that finishes again replaces its own card. Cards stay until you click, close or clear them.
- **Drag the stack anywhere.** Its place is remembered.
- **Approval requests** get an amber card, when Claude Code reports one.

## Themes

| Theme | Look |
|---|---|
| `claude-auto` (default) | `claude-light` or `claude-dark`, following your Mac's appearance |
| `claude-light` | Claude's light surfaces (#F9F9F7) with clay accents (#D97757) |
| `claude-dark` | Claude's dark surfaces (#1F1F1F) with clay accents |
| `claude-clay` | Solid clay cards (#D97757) |
| `purple` | Deep purple cards (#3C3489) |

The Claude colours are the Claude desktop app's own tokens: clay `#D97757`, hover `#C86848`, emphasis `#BA5B3C`, and its warm grey ramp.

To preview or switch, type `/session-popup:theme` in Claude Code, or `/session-popup:theme claude-dark`.

## Install

You need a Mac with the Claude desktop app, and Apple's command line tools for the Swift compiler:

```bash
xcode-select --install
```

Then add this repository as a plugin marketplace and install the plugin:

```bash
claude plugin marketplace add shimul-ak/claude-session-popup
```

```bash
claude plugin install session-popup@session-popup-marketplace
```

The first session after installing compiles the pop-up in the background, which takes about 30 seconds. Until it's ready you get a plain macOS notification instead.

**Recommended:** in the Claude app, open Settings, then Claude Code, and turn off **Task complete** notifications, so you don't get two alerts for the same session.

**For the answer buttons:** the first time you use one, macOS asks to let `session-popup-…` control your computer (Accessibility). Allow it once. Without it, the answer is copied so you can paste it with ⌘V. After a plugin update the pop-up is rebuilt, and macOS may ask again.

## How it works

- `hooks/hooks.json` runs `scripts/session-popup.py` on `Stop`, `Notification` and `SessionStart`.
- The script reads the session's history file to find the name, the last reply, the question and its buttons. It also checks for background work still running.
- It finds the session's own link in the desktop app's session files (`~/Library/Application Support/Claude/claude-code-sessions/…/local_<id>.json`, which hold the Claude Code session id). The link is `claude://code/continue?session=local_<id>`.
- `popup/SessionPopup.swift` is a small AppKit app, compiled on your Mac into `~/.claude/session-popup/bin/`. The first card starts one window that holds the stack; later cards are handed to it.
- Your settings live in `~/.claude/session-popup/`: `config.json` (theme) and `position.json` (where you dragged the stack).

**Caveat:** the session link, the session files and the history format belong to the Claude desktop app and aren't a documented API. An app update could change them. If it does, cards still appear, but a click may open the "Sessions waiting for you" list instead of the session.

## Tests

```bash
python3 -m unittest discover -s tests
```

## Licence

MIT
