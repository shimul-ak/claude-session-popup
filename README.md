# Session Popup

A Claude Code plugin for macOS and Windows. When a session in the Claude desktop app is waiting for you, a card pops up with a sound. It shows the session's name and its last reply. One click opens that session.

![The four themes](docs/themes.png)

## What it does

- **Only when a session is really waiting.** A session that still has a background command or agent running stays quiet, because it will carry on by itself.
- **One click opens the session.** ✕ closes a card without opening it. Replying to a session in the app clears its card too.
- **Scheduled tasks stay quiet.** Runs started by a scheduled task don't pop up, since they don't need you. To get cards for them, run `python3 scripts/session-popup.py --scheduled on`.
- **Expand a card (⌄)** to see the full reply, plus the session's question and its buttons. A reply button opens the session and pastes that answer into the message box; you press Enter. App buttons such as Commit open the session so you can use them there.
- **A tidy stack.** Newest card on top and three at a time; "+N more waiting" shows the rest. A session that finishes again replaces its own card. Cards stay until you click, close or clear them.
- **Snooze a card** with its clock button: 10 minutes, 1 hour or tomorrow morning. It comes back with a sound, unless that session finishes again first, in which case the new card shows straight away.
- **Pause everything** for 30 minutes, 1 hour, until tomorrow morning or until you resume. While paused, cards and sounds are hidden. Cards still collect, and they appear together with one sound when the pause ends.
- **Drag the stack anywhere.** Its place is remembered.
- **Questions and approvals** get their own card and sound. A question from Claude shows the question and its options (click one to answer in the session); any other request says what Claude wants to do, such as the command it wants to run.
- **Side chats** ("btw") are labelled by the session they came from, e.g. "Side chat · Weekly report", and start with the question you asked there last.

## The menu

Right-click any card, or click **⋯** under the stack:

- **Theme:** the built-in themes, plus **Custom colours** once you've set some
- **Pause pop-ups** (or **Resume pop-ups** while paused)
- **Sound:** off, or Glass, Ping, Pop, Hero, Funk, Purr, Submarine or Tink
- **Snoozed:** your snoozed cards and when each comes back; pick one to bring it back now
- **Reset position:** back to the top-right corner

## Themes

| Theme | Look |
|---|---|
| `claude-auto` (default) | `claude-light` or `claude-dark`, following your Mac's appearance |
| `claude-light` | Claude's light surfaces (#F9F9F7) with clay accents (#D97757) |
| `claude-dark` | Claude's dark surfaces (#1F1F1F) with clay accents |
| `claude-clay` | Solid clay cards (#D97757) |
| `purple` | Deep purple cards (#3C3489) |

The Claude colours are the Claude desktop app's own tokens: clay `#D97757`, hover `#C86848`, emphasis `#BA5B3C`, and its warm grey ramp.

To preview or switch, use the menu, or type `/session-popup:theme` in Claude Code (or `/session-popup:theme claude-dark`).

### Your own colours

Start from any theme and change only the colours you want. Describe them to Claude:

```
/session-popup:theme custom dark navy cards with clay buttons
```

Or set them yourself:

```bash
python3 scripts/session-popup.py --colors '{"card": "#1B2A4A", "accent": "#D97757", "text": "#C9D3E6"}' --base claude-dark
```

![Custom colours next to claude-dark](docs/custom-colours.png)

| Colour | What it paints |
|---|---|
| `card` | Card background (the border follows it unless `border` is set) |
| `border` | Card outline |
| `title` | Session name and the question |
| `text` | The reply |
| `meta` | The time and the small icons |
| `accent` | The tick dot and the answer buttons |
| `accentText` | The tick and the answer-button text |
| `approval` | The approval dot and text |
| `approvalText` | The "!" in the approval dot |
| `button`, `buttonText` | App buttons such as Commit |
| `pill`, `pillText` | The ⋯, Clear all and +N more pills |

`--reset-colors` forgets them.

## Commands

| Command | Does |
|---|---|
| `/session-popup:theme [name or your colours]` | Preview or switch the theme, or make your own colours |
| `/session-popup:pause [30m, 1h, tomorrow, resume-only, off]` | Pause or resume cards and sounds; `off` resumes early |
| `/session-popup:sound [name or off]` | Choose the sound |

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

## Windows

The Windows version is a separate plugin in the same repository, `session-popup-windows`. It needs nothing installed beyond the Claude desktop app: it uses Windows PowerShell and the window toolkit built into Windows.

```bash
claude plugin marketplace add shimul-ak/claude-session-popup
```

```bash
claude plugin install session-popup-windows@session-popup-marketplace
```

It works like the Mac version: the same cards, colours, menu (right-click a card or click the ... pill), snooze, pause and dragging, side-chat labels, quiet scheduled tasks and clearing on reply. The differences:

- **Sounds** are Windows sounds: Notify, Messaging, Calendar, Email, Ding, Chimes, Chord and Tada (`/session-popup-windows:sound`).
- **Commands** are `/session-popup-windows:theme`, `:pause` and `:sound`.
- **Answer buttons** open the session and paste the answer into the message box without asking for any permission; you press Enter.
- **Settings** live in `%USERPROFILE%\.claude\session-popup\`.

**Status: new.** The session reading and settings are tested on macOS with PowerShell 7 (matching the Mac plugin on real sessions), but the pop-up window itself is new on Windows: please report anything that looks off.

## How it works

- `hooks/hooks.json` runs `scripts/session-popup.py` on `Stop`, `Notification`, `SessionStart` and `UserPromptSubmit` (to clear the card of a session you're replying to).
- The script reads the session's history file to find the name, the last reply, the question and its buttons. It also checks for background work still running.
- It finds the session's own link in the desktop app's session files (`~/Library/Application Support/Claude/claude-code-sessions/…/local_<id>.json`, which hold the Claude Code session id). The link is `claude://code/continue?session=local_<id>`.
- `popup/SessionPopup.swift` is a small AppKit app, compiled on your Mac into `~/.claude/session-popup/bin/`. The first card starts one window that holds the stack; later cards are handed to it. After a plugin update the pop-up is rebuilt under a new name; the running stack notices, passes its cards (and snoozes) to the new build, and exits, so updates take effect without losing cards. Sessions that were already open keep the plugin version they started with, so the script hands each event to the newest installed version: updates apply from the next reply, with no restarts.
- Your settings live in `~/.claude/session-popup/`: `config.json` (theme, colours, sound, pause) and `position.json` (where you dragged the stack).
- Cards and pills are accessible buttons, so VoiceOver can read and press them and open the menu.

**Caveat:** the session link, the session files and the history format belong to the Claude desktop app and aren't a documented API. An app update could change them. If it does, cards still appear, but a click may open the "Sessions waiting for you" list instead of the session.

## Tests

```bash
python3 -m unittest discover -s tests
```

Windows (or PowerShell 7 anywhere):

```bash
powershell -NoProfile -ExecutionPolicy Bypass -File tests/windows/run-tests.ps1
```

## Licence

MIT
