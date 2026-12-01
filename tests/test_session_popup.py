"""Offline tests for the session-reading parts of scripts/session-popup.py."""
import importlib.util
import json
import os
import tempfile
import unittest
from datetime import datetime, timezone
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location(
    "session_popup", os.path.join(HERE, "..", "scripts", "session-popup.py"))
sp = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sp)

NOW = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")


def transcript(lines):
    f = tempfile.NamedTemporaryFile("w", suffix=".jsonl", delete=False)
    for line in lines:
        f.write(json.dumps(line, separators=(",", ":")) + "\n")
    f.close()
    return f.name


def user(text):
    return {"type": "user", "message": {"role": "user", "content": text}}


def assistant(*parts):
    return {"type": "assistant", "message": {"content": list(parts)}}


def wrap_up(ask, actions):
    return {"type": "tool_use", "name": "mcp__ccd_turn__wrap_up",
            "input": {"recap": "r", "ask": ask, "actions": actions}}


class ReadSession(unittest.TestCase):
    def test_name_reply_question_and_buttons(self):
        path = transcript([
            user("Fix the label"),
            assistant(wrap_up("Release it?", [{"label": "Yes, release it"}, {"action": "create_pr"}])),
            assistant({"type": "text", "text": "The fix is **ready**. See [the notes](x.md)."}),
            {"type": "custom-title", "customTitle": "Fix label"},
        ])
        name, reply, ask, options, latest = sp.read_session(path)
        self.assertEqual(name, "Fix label")
        self.assertEqual(reply, "The fix is ready. See the notes.")
        self.assertEqual(ask, "Release it?")
        self.assertEqual(options, [{"label": "Yes, release it", "reply": True},
                                   {"label": "Create pr", "reply": False}])

    def test_answered_question_is_dropped(self):
        path = transcript([
            assistant(wrap_up("Release it?", [{"label": "Yes"}])),
            user("Yes"),
            assistant({"type": "text", "text": "Released."}),
        ])
        _, reply, ask, options, _ = sp.read_session(path)
        self.assertEqual((reply, ask, options), ("Released.", "", []))

    def test_subagent_text_is_ignored(self):
        path = transcript([
            assistant({"type": "text", "text": "Main reply"}),
            dict(assistant({"type": "text", "text": "Subagent chatter"}), isSidechain=True),
        ])
        self.assertEqual(sp.read_session(path)[1], "Main reply")


class SideChats(unittest.TestCase):
    def side_chat(self):
        """A parent session and a btw side chat forked from it, as the app records them."""
        root = tempfile.mkdtemp()
        folder = os.path.join(root, "acct", "org")
        os.makedirs(folder)
        with open(os.path.join(folder, "local_parent.json"), "w") as fh:
            json.dump({"sessionId": "local_parent", "cliSessionId": "cli-parent",
                       "title": "Task feasibility cross-check"}, fh)
        with open(os.path.join(folder, "local_side.json"), "w") as fh:
            json.dump({"sessionId": "local_side", "cliSessionId": "cli-side",
                       "title": "btw: Is there any way we can get the first touch",
                       "forkedFromSessionId": "local_parent",
                       "spawnedFrom": {"sessionId": "local_parent", "btw": True, "sideSession": True}},
                      fh, separators=(",", ":"))
        return root

    def side_prompt(self, text):
        return {"type": "user", "sessionId": "cli-side", "message": {"role": "user", "content": [
            {"type": "text", "text": "<system-reminder>\nThe user forked this session.\n</system-reminder>"},
            {"type": "text", "text": "<!-- attach -->\n> quoted earlier reply\n\n" + text}]}}

    def test_side_chat_card_names_its_parent_and_latest_question(self):
        path = transcript([
            dict(user("Check the task"), sessionId="cli-parent"),
            dict(assistant(wrap_up("Post the questions?", [{"label": "Yes"}])), sessionId="cli-parent"),
            {"type": "custom-title", "customTitle": "btw: Is there any way we can get the first touch"},
            self.side_prompt("btw: is there any way we can get first touch?"),
            dict(assistant({"type": "text", "text": "Yes, from the first page view."}), sessionId="cli-side"),
            self.side_prompt("Add the comparison to the report"),
            dict(assistant({"type": "text", "text": "I added the comparison as a new section."}), sessionId="cli-side"),
        ])
        with mock.patch.object(sp, "SESSIONS_DIR", self.side_chat()):
            name, reply, ask, options, latest = sp.read_session(path, "cli-side")
            self.assertEqual(latest, "Add the comparison to the report")
            self.assertEqual((ask, options), ("", []))  # the parent's buttons don't carry over
            title, body = sp.card_text("cli-side", name, reply, latest)
            self.assertEqual(title, "Side chat · Task feasibility cross-check")
            self.assertEqual(body, "You asked: Add the comparison to the report\n\n"
                                   "I added the comparison as a new section.")
            # the parent keeps its own name
            self.assertEqual(sp.card_text("cli-parent", "Task feasibility cross-check", "r", "q"),
                             ("Task feasibility cross-check", "r"))

    def test_prompt_text_skips_app_notes_and_tool_results(self):
        self.assertEqual(sp.prompt_text(self.side_prompt("hello")), "hello")
        self.assertIsNone(sp.prompt_text({"type": "user", "message": {"content": "<task-notification>x"}}))
        self.assertIsNone(sp.prompt_text({"type": "user", "message": {"content": [
            {"type": "tool_result", "content": "ok"}]}}))


class PendingBackground(unittest.TestCase):
    def test_running_command_counts_until_notified(self):
        launch = {"type": "user", "timestamp": NOW, "toolUseResult": {"backgroundTaskId": "b1"}}
        self.assertEqual(sp.pending_background(transcript([launch])), 1)
        done = {"type": "user", "message": {"content": "<task-notification>\n<task-id>b1</task-id>"}}
        self.assertEqual(sp.pending_background(transcript([launch, done])), 0)

    def test_background_agent_counts(self):
        launch = {"type": "user", "timestamp": NOW,
                  "toolUseResult": {"status": "async_launched", "agentId": "a1"}}
        self.assertEqual(sp.pending_background(transcript([launch])), 1)

    def test_old_launch_is_ignored(self):
        launch = {"type": "user", "timestamp": "2020-01-01T00:00:00.000Z",
                  "toolUseResult": {"backgroundTaskId": "b1"}}
        self.assertEqual(sp.pending_background(transcript([launch])), 0)

    def test_quoted_text_is_not_a_launch(self):
        quoted = {"type": "user", "message": {"content": [{"type": "tool_result",
                  "content": "Command running in background with ID: b9"}]}}
        self.assertEqual(sp.pending_background(transcript([quoted])), 0)


class SessionLink(unittest.TestCase):
    def test_finds_the_desktop_session(self):
        root = tempfile.mkdtemp()
        folder = os.path.join(root, "acct", "org")
        os.makedirs(folder)
        with open(os.path.join(folder, "local_abc-123.json"), "w") as fh:
            json.dump({"sessionId": "local_abc-123", "cliSessionId": "cli-1"}, fh, separators=(",", ":"))
        with mock.patch.object(sp, "SESSIONS_DIR", root):
            self.assertEqual(sp.session_link("cli-1"), "claude://code/continue?session=local_abc-123")
            self.assertEqual(sp.session_link("unknown"), sp.FALLBACK_URL)
            self.assertEqual(sp.session_link(""), sp.FALLBACK_URL)


if __name__ == "__main__":
    unittest.main()
