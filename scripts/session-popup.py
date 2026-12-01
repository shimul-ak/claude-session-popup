#!/usr/bin/env python3
"""Session Popup hook for Claude Code on macOS.

Hook use (reads the hook's JSON on stdin):
  UserPromptSubmit -> clear that session's card: you're already answering it
  Stop          -> a card when a session is really waiting for you
  Notification  -> an amber card when a session needs your approval
  SessionStart  -> run with --build to compile the pop-up in the background

Commands:
  session-popup.py --build                 compile the pop-up if needed (background)
  session-popup.py --theme NAME            save the theme and show a preview
  session-popup.py --preview [NAME]        show a preview without saving
  session-popup.py --themes                list the themes and the current settings
  session-popup.py --colors JSON [--base NAME]
                                           your own colours over a base theme, e.g.
                                           '{"card": "#2A1F3D", "accent": "#D97757"}'
  session-popup.py --reset-colors          forget your own colours
  session-popup.py --pause 30m|1h|2h|tomorrow|resume-only|off
                                           hide cards and sounds for a while
  session-popup.py --sound NAME|off        Glass, Ping, Pop, Hero, Funk, Purr, Submarine, Tink
  session-popup.py --scheduled on|off      cards for scheduled-task runs (off by default)

A Stop card is skipped while the session still has background work running
(a background command or agent it started that has not reported back),
because the session carries on by itself when that work finishes.
"""
import glob
import hashlib
import json
import os
import shutil
import subprocess
import sys
from datetime import datetime, timedelta, timezone
import re

PLUGIN_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SOURCE = os.path.join(PLUGIN_ROOT, "popup", "SessionPopup.swift")
DATA_DIR = os.path.expanduser("~/.claude/session-popup")
BIN_DIR = os.path.join(DATA_DIR, "bin")
CONFIG = os.path.join(DATA_DIR, "config.json")
SESSIONS_DIR = os.path.expanduser("~/Library/Application Support/Claude/claude-code-sessions")
FALLBACK_URL = "claude://code/needs-input?source=desktop_action"
THEMES = ["purple", "claude-light", "claude-dark", "claude-clay", "claude-auto"]
COLOR_KEYS = ["card", "border", "title", "text", "meta", "accent", "accentText", "approval",
              "approvalText", "button", "buttonText", "pill", "pillText"]
SOUNDS = ["Glass", "Ping", "Pop", "Hero", "Funk", "Purr", "Submarine", "Tink"]
MAX_AGE_HOURS = 2
DONE = re.compile(r"<task-id>([A-Za-z0-9_-]+)</task-id>")


# ---- always run the newest installed version ---------------------------------
def _version(name):
    try:
        return tuple(int(x) for x in name.split("."))
    except ValueError:
        return None


def newer_install():
    """The newest installed copy of this plugin's script, if newer than this one.

    Claude Code keeps each installed version in its own folder
    (.../session-popup/<version>/) and a running session keeps using the
    version it started with. Handing every event to the newest copy means an
    update takes effect without restarting sessions.
    """
    mine = _version(os.path.basename(PLUGIN_ROOT))
    if mine is None:
        return None  # not running from a versioned plugin folder (e.g. a checkout)
    base = os.path.dirname(PLUGIN_ROOT)
    best, best_version = None, mine
    for name in os.listdir(base):
        version = _version(name)
        script = os.path.join(base, name, "scripts", "session-popup.py")
        if version and version > best_version and os.path.exists(script):
            best, best_version = script, version
    return best


# ---- building the pop-up ------------------------------------------------------
def binary_path():
    with open(SOURCE, "rb") as fh:
        digest = hashlib.sha256(fh.read()).hexdigest()[:12]
    return os.path.join(BIN_DIR, "session-popup-" + digest)


def ensure_built(wait=False):
    """Return the pop-up binary, compiling it first if needed.

    Compiling takes 10-30 seconds, so by default it runs in the background and
    this returns None until it is ready.
    """
    path = binary_path()
    if os.path.exists(path):
        return path
    swiftc = shutil.which("swiftc") or ("/usr/bin/swiftc" if os.path.exists("/usr/bin/swiftc") else None)
    if not swiftc:
        return None
    os.makedirs(BIN_DIR, exist_ok=True)
    building = path + ".building"
    try:
        # another hook may already be compiling this version
        if os.path.exists(building) and (datetime.now().timestamp() - os.path.getmtime(building)) < 300:
            return None
        open(building, "w").close()
    except OSError:
        return None
    tmp = path + ".tmp"
    script = (
        '"%s" -O "%s" -o "%s" && mv -f "%s" "%s"; rm -f "%s"; '
        'find "%s" -name "session-popup-*" ! -name "%s*" -delete'
        % (swiftc, SOURCE, tmp, tmp, path, building, BIN_DIR, os.path.basename(path)))
    proc = subprocess.Popen(["/bin/sh", "-c", script], stdout=subprocess.DEVNULL,
                            stderr=subprocess.DEVNULL, start_new_session=True)
    if wait:
        proc.wait()
        return path if os.path.exists(path) else None
    return None


# ---- reading the session ------------------------------------------------------
def pending_background(transcript_path):
    cutoff = datetime.now(timezone.utc) - timedelta(hours=MAX_AGE_HOURS)
    launched, done = {}, set()
    with open(transcript_path, errors="ignore") as fh:
        for line in fh:
            if "toolUseResult" not in line and "<task-id>" not in line:
                continue
            try:
                entry = json.loads(line)
            except Exception:
                continue
            result = entry.get("toolUseResult")
            if isinstance(result, dict):
                # Bash run_in_background, and Agent launched in the background
                task_id = result.get("backgroundTaskId")
                if not task_id and result.get("status") == "async_launched":
                    task_id = result.get("agentId")
                if task_id:
                    launched[task_id] = entry.get("timestamp", "")
            if "<task-notification>" in line:
                done.update(DONE.findall(line))
    still_running = 0
    for task_id, stamp in launched.items():
        if task_id in done:
            continue
        try:
            if datetime.fromisoformat(stamp.replace("Z", "+00:00")) < cutoff:
                continue
        except Exception:
            pass
        still_running += 1
    return still_running


def prompt_text(entry):
    """What the user typed, if this entry is one of their prompts; else None.

    A prompt is plain text, or (in side chats and with attachments) a list of
    parts in which app notes are wrapped in <system-reminder> tags and quoted
    context sits in "> " lines after an <!-- attach --> marker.
    """
    if entry.get("type") != "user" or entry.get("isSidechain"):
        return None
    content = entry.get("message", {}).get("content")
    parts = [content] if isinstance(content, str) else [
        p.get("text", "") for p in content or [] if isinstance(p, dict) and p.get("type") == "text"]
    if isinstance(content, list) and any(isinstance(p, dict) and p.get("type") == "tool_result" for p in content):
        return None
    words = []
    for part in parts:
        part = part.strip()
        if not part or part.startswith("<system-reminder>") or part.startswith("<task-notification>") \
                or part.startswith("<command-") or part.startswith("<local-command"):
            continue
        part = part.replace("<!-- attach -->", "")
        lines = [l for l in part.splitlines() if not l.startswith(">")]
        text = "\n".join(lines).strip()
        if text:
            words.append(text)
    return " ".join(words) or None


def read_session(transcript_path, session_id=""):
    """The session's title, its last written reply, the next-step question with
    its buttons (the Claude app's next-step card) if the last turn ended with
    one, and the user's latest prompt in this session (not in a parent that a
    side chat was forked from)."""
    name, reply, ask, options, latest = "", "", "", [], ""
    with open(transcript_path, errors="ignore") as fh:
        for line in fh:
            if '"custom-title"' in line or '"agent-name"' in line:
                try:
                    entry = json.loads(line)
                    name = entry.get("customTitle") or entry.get("agentName") or name
                except Exception:
                    pass
                continue
            if '"type":"user"' in line:
                try:
                    entry = json.loads(line)
                except Exception:
                    continue
                text = prompt_text(entry)
                if text:
                    ask, options = "", []  # a new prompt: older buttons are stale
                    if not session_id or entry.get("sessionId") in (None, session_id):
                        latest = text
                continue
            if '"type":"assistant"' not in line:
                continue
            try:
                entry = json.loads(line)
            except Exception:
                continue
            if entry.get("isSidechain"):
                continue
            for part in entry.get("message", {}).get("content", []):
                if part.get("type") == "text" and part.get("text", "").strip():
                    reply = part["text"]
                elif part.get("type") == "tool_use" and part.get("name", "").endswith("wrap_up"):
                    data = part.get("input") or {}
                    ask = data.get("ask") or ""
                    actions = data.get("actions") or []
                    if isinstance(actions, str):
                        try:
                            actions = json.loads(actions)
                        except Exception:
                            actions = []
                    options = []
                    for item in actions if ask else []:
                        if not isinstance(item, dict):
                            continue
                        if item.get("action"):
                            label = item.get("label") or item["action"].replace("_", " ").capitalize()
                            options.append({"label": label, "reply": False})
                        elif item.get("label"):
                            options.append({"label": item["label"], "reply": True})
    reply = re.sub(r"`|\*\*|__|^#+ |^> ", "", reply, flags=re.M)
    reply = re.sub(r"\[([^\]]+)\]\([^)]+\)", r"\1", reply)
    reply = re.sub(r"[ \t]+", " ", reply)
    reply = re.sub(r"\n{3,}", "\n\n", reply).strip()
    if len(reply) > 1500:
        reply = reply[:1497].rstrip() + "…"
    return name, reply, ask, options, latest


def pending_tool(transcript_path):
    """The last tool call this session made that has no result yet: the one
    waiting for your approval or answer. Returns (name, input) or (None, {})."""
    calls, answered = {}, set()
    with open(transcript_path, errors="ignore") as fh:
        for line in fh:
            if '"tool_use"' not in line and '"tool_result"' not in line:
                continue
            try:
                entry = json.loads(line)
            except Exception:
                continue
            if entry.get("isSidechain"):
                continue
            content = entry.get("message", {}).get("content")
            for part in content if isinstance(content, list) else []:
                if not isinstance(part, dict):
                    continue
                if part.get("type") == "tool_use":
                    calls[part.get("id")] = (part.get("name", ""), part.get("input") or {})
                elif part.get("type") == "tool_result":
                    answered.add(part.get("tool_use_id"))
    waiting = [tid for tid in calls if tid not in answered]
    return calls[waiting[-1]] if waiting else (None, {})


def approval_card(transcript_path, message):
    """Text, question and buttons for a "needs your input" card.

    A question (AskUserQuestion) shows the question and its options; you choose
    in the session, since the app only takes answers in its own window. Any
    other request says what Claude wants to do."""
    try:
        name, data = pending_tool(transcript_path)
    except OSError:
        name, data = None, {}
    if name == "AskUserQuestion":
        questions = [q for q in data.get("questions") or [] if isinstance(q, dict)]
        if questions:
            first = questions[0]
            body = first.get("question", "")
            if len(questions) > 1:
                body += "\n(+%d more question%s)" % (len(questions) - 1, "s" if len(questions) > 2 else "")
            options = [{"label": o.get("label", ""), "reply": False}
                       for o in first.get("options") or [] if isinstance(o, dict) and o.get("label")]
            return body or "Claude has a question for you", "Choose in the session:", options
    if name:
        if name in ("Bash", "PowerShell"):
            what = data.get("description") or data.get("command") or ""
            body = "Wants to run: " + what
        elif name in ("Edit", "Write", "MultiEdit", "NotebookEdit"):
            body = "Wants to change " + os.path.basename(data.get("file_path") or data.get("notebook_path") or "a file")
        elif name == "WebFetch":
            body = "Wants to open " + (data.get("url") or "a web page")
        else:
            label = name.split("__")[-1].replace("_", " ")
            body = "Wants to use " + label
        if len(body) > 220:
            body = body[:217].rstrip() + "…"
        return body, "", []
    return message or "Needs your approval", "", []


def app_session(session_id):
    """The Claude desktop app's record of this session: (local id, record).

    The app keeps one file per session, claude-code-sessions/<account>/<org>/
    local_<id>.json, holding "cliSessionId" (the id hooks receive).
    """
    if not session_id:
        return None, {}
    needle = '"cliSessionId":"%s"' % session_id
    for path in glob.glob(os.path.join(SESSIONS_DIR, "*", "*", "local_*.json")):
        try:
            with open(path, errors="ignore") as fh:
                text = fh.read()
            if needle in text:
                try:
                    record = json.loads(text)
                except ValueError:
                    record = {}
                return os.path.basename(path)[:-len(".json")], record
        except OSError:
            continue
    return None, {}


def session_link(session_id):
    """claude://code/continue?session=local_<id> opens that exact session."""
    local_id, _ = app_session(session_id)
    return "claude://code/continue?session=" + local_id if local_id else FALLBACK_URL


def side_chat_parent(record):
    """For a "btw" side chat: the name of the session it was forked from."""
    spawned = record.get("spawnedFrom") or {}
    if not (spawned.get("btw") or spawned.get("sideSession")):
        return None
    parent_id = record.get("forkedFromSessionId") or spawned.get("sessionId") or ""
    for path in glob.glob(os.path.join(SESSIONS_DIR, "*", "*", parent_id + ".json")):
        try:
            with open(path) as fh:
                title = json.load(fh).get("title") or ""
            if title:
                return title
        except (OSError, ValueError):
            continue
    return spawned.get("name") or "a session"


def card_text(session_id, name, reply, latest):
    """Side chats are labelled by the session they came from, and start with the
    question you asked there last, so it is clear what the card is about."""
    _, record = app_session(session_id)
    parent = side_chat_parent(record)
    if parent is None:
        return name, reply
    question = re.sub(r"\s+", " ", re.sub(r"^btw:?\s*", "", latest or "", flags=re.I)).strip()
    if len(question) > 160:
        question = question[:157].rstrip() + "…"
    body = ("You asked: %s\n\n%s" % (question, reply)) if question else reply
    return "Side chat · " + parent, body


# ---- showing a card -------------------------------------------------------------
def clear_card(session_id):
    """Take this session's card off the stack (you are replying to it)."""
    popup = binary_path()
    if session_id and os.path.exists(popup):
        subprocess.Popen([popup, "--remove", session_id], stdout=subprocess.DEVNULL,
                         stderr=subprocess.DEVNULL, start_new_session=True)


def notify(name, reply, session_id, kind="done", ask="", options=None):
    popup = ensure_built()
    if popup:
        subprocess.Popen(
            [popup, kind, session_id or name or "session", name or "A Claude session finished",
             reply or "Ready for your reply.", session_link(session_id),
             json.dumps({"ask": ask, "options": options or []})],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
        return
    # not built yet (or no Swift compiler): a plain macOS notification, unless paused
    config = {}
    try:
        with open(CONFIG) as fh:
            config = json.load(fh)
    except Exception:
        pass
    until = config.get("pausedUntil")
    if until == -1 or (until and until > datetime.now().timestamp()):
        return
    subprocess.Popen(["osascript", "-e", fallback_script(name, reply, kind, config.get("sound"))],
                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)


def fallback_script(name, reply, kind, sound):
    """AppleScript for a plain macOS notification. With the sound off it has no
    "sound name" part at all: an empty sound name makes the notification fail."""
    def quoted(text):
        return '"%s"' % text.replace("\\", "\\\\").replace('"', "'")
    title = quoted(name or "Claude")
    text = quoted((reply or "Waiting for you").split("\n")[0][:200])
    script = "display notification %s with title %s" % (text, title)
    if sound != "off":
        chosen = sound or "Glass"
        script += ' sound name "%s"' % ("Ping" if kind == "approval" and chosen != "Ping" else chosen)
    return script


def hook():
    try:
        data = json.load(sys.stdin)
    except Exception:
        data = {}
    event = data.get("hook_event_name", "")
    session_id = data.get("session_id", "")
    path = data.get("transcript_path", "")
    if event == "SessionStart":
        ensure_built()
        return
    if event == "UserPromptSubmit":
        clear_card(session_id)
        return
    _, record = app_session(session_id)
    if record.get("scheduledTaskId") and not load_config().get("scheduledTasks"):
        return  # a scheduled task ran by itself; it isn't waiting on you
    if event == "Notification":
        message = data.get("message", "")
        if "waiting for your input" in message.lower():
            return  # the Stop card already says this
        try:
            name = read_session(path, session_id)[0]
            name, _ = card_text(session_id, name, "", "")
        except Exception:
            name = ""
        body, ask, options = approval_card(path, message)
        notify(name, body, session_id, "approval", ask, options)
        return
    name, reply, ask, options = "", "", "", []
    try:
        if pending_background(path):
            return
        name, reply, ask, options, latest = read_session(path, session_id)
        name, reply = card_text(session_id, name, reply, latest)
    except Exception:
        pass  # if reading fails, still tell the user
    notify(name, reply, session_id, "done", ask, options)


# ---- commands ---------------------------------------------------------------------
def load_config():
    try:
        with open(CONFIG) as fh:
            return json.load(fh)
    except Exception:
        return {}


def save_config(config):
    os.makedirs(DATA_DIR, exist_ok=True)
    with open(CONFIG, "w") as fh:
        json.dump(config, fh, indent=2, sort_keys=True)
    popup = binary_path()
    if os.path.exists(popup):  # apply to a stack that is already on screen
        subprocess.run([popup, "--reload"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def preview(theme):
    popup = ensure_built(wait=True)
    if not popup:
        print("The pop-up isn't built: install Apple's command line tools (xcode-select --install).")
        return 1
    subprocess.Popen([popup, "--preview"] + ([theme] if theme else []),
                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
    return 0


def pause_until(word):
    now = datetime.now()
    m = re.fullmatch(r"(\d+)\s*(m|min|mins|minutes|h|hr|hrs|hours)", word)
    if m:
        n = int(m.group(1))
        return (now + timedelta(minutes=n if m.group(2).startswith("m") else n * 60)).timestamp()
    if word == "tomorrow":
        return (now + timedelta(days=1)).replace(hour=8, minute=0, second=0, microsecond=0).timestamp()
    if word in ("resume-only", "until-resume", "indefinite"):
        return -1
    return None


def describe(config):
    theme = config.get("theme", "claude-auto")
    lines = ["Theme: %s%s" % (theme, " (on %s)" % config.get("base", "claude-auto") if theme == "custom" else "")]
    if config.get("colors"):
        lines.append("Your colours: " + ", ".join("%s %s" % kv for kv in sorted(config["colors"].items())))
    lines.append("Sound: %s" % config.get("sound", "Glass"))
    lines.append("Scheduled-task cards: %s" % ("on" if config.get("scheduledTasks") else "off"))
    until = config.get("pausedUntil")
    if until == -1:
        lines.append("Paused until you resume")
    elif until and until > datetime.now().timestamp():
        lines.append("Paused until %s" % datetime.fromtimestamp(until).strftime("%a %-I:%M %p").lower())
    else:
        lines.append("Not paused")
    return "\n".join(lines)


def main():
    if sys.platform != "darwin":
        return 0
    newer = None
    try:
        newer = newer_install()
    except OSError:
        pass
    if newer:
        os.execv(sys.executable, [sys.executable, newer] + sys.argv[1:])  # stdin carries over
    args = sys.argv[1:]
    if not args:
        hook()
        return 0
    cmd = args[0]
    arg = args[1] if len(args) > 1 else None
    config = load_config()
    if cmd == "--build":
        ensure_built()
        return 0
    if cmd == "--themes":
        current = config.get("theme", "claude-auto")
        for t in THEMES + (["custom"] if config.get("colors") else []):
            print(("* " if t == current else "  ") + t)
        print()
        print(describe(config))
        return 0
    if cmd in ("--theme", "--preview"):
        valid = THEMES + (["custom"] if config.get("colors") else [])
        if arg and arg not in valid:
            print("Unknown theme %r. Choose one of: %s" % (arg, ", ".join(valid)))
            return 1
        if cmd == "--theme" and arg:
            config["theme"] = arg
            save_config(config)
            print("Theme set to %s." % arg)
        return preview(arg)
    if cmd == "--colors":
        try:
            colors = json.loads(arg or "")
            assert isinstance(colors, dict)
        except Exception:
            print("Give the colours as JSON, e.g. '{\"card\": \"#2A1F3D\", \"accent\": \"#D97757\"}'")
            return 1
        bad = [k for k in colors if k not in COLOR_KEYS]
        bad += [k for k, v in colors.items() if not re.fullmatch(r"#?([0-9a-fA-F]{3}|[0-9a-fA-F]{6})", str(v))]
        if bad:
            print("Not understood: %s. Colour names: %s. Values: #RRGGBB." % (", ".join(sorted(set(bad))), ", ".join(COLOR_KEYS)))
            return 1
        config.setdefault("colors", {}).update({k: v if v.startswith("#") else "#" + v for k, v in colors.items()})
        if "--base" in args:
            base = args[args.index("--base") + 1] if args.index("--base") + 1 < len(args) else ""
            if base not in THEMES:
                print("Unknown base theme %r. Choose one of: %s" % (base, ", ".join(THEMES)))
                return 1
            config["base"] = base
        config["theme"] = "custom"
        save_config(config)
        print(describe(config))
        return preview("custom")
    if cmd == "--reset-colors":
        config.pop("colors", None)
        config.pop("base", None)
        if config.get("theme") == "custom":
            config["theme"] = "claude-auto"
        save_config(config)
        print(describe(config))
        return 0
    if cmd == "--pause":
        if arg in (None, "off", "resume"):
            config.pop("pausedUntil", None)
        else:
            until = pause_until(arg)
            if until is None:
                print("Say how long: 30m, 1h, 2h, tomorrow, resume-only, or off.")
                return 1
            config["pausedUntil"] = until
        save_config(config)
        print(describe(config))
        return 0
    if cmd == "--scheduled":
        if arg not in ("on", "off"):
            print("Say on or off.")
            return 1
        config["scheduledTasks"] = arg == "on"
        save_config(config)
        print(describe(config))
        return 0
    if cmd == "--sound":
        name = (arg or "").capitalize() if arg and arg.lower() != "off" else "off"
        if name != "off" and name not in SOUNDS:
            print("Choose off or one of: %s" % ", ".join(SOUNDS))
            return 1
        config["sound"] = name
        save_config(config)
        if name != "off":
            subprocess.Popen(["afplay", "/System/Library/Sounds/%s.aiff" % name],
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
        print(describe(config))
        return 0
    print(__doc__)
    return 0


if __name__ == "__main__":
    sys.exit(main())
