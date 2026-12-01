"""Offline tests: approval cards show the waiting question or request."""
import importlib.util
import json
import os
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location(
    "session_popup_approval", os.path.join(HERE, "..", "scripts", "session-popup.py"))
sp = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sp)


def transcript(*entries):
    f = tempfile.NamedTemporaryFile("w", suffix=".jsonl", delete=False)
    for e in entries:
        f.write(json.dumps(e) + "\n")
    f.close()
    return f.name


def call(tid, name, data):
    return {"type": "assistant", "message": {"content": [{"type": "tool_use", "id": tid, "name": name, "input": data}]}}


def result(tid):
    return {"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": tid, "content": "ok"}]}}


QUESTION = {"questions": [{"question": "Install PowerShell?", "header": "PowerShell", "options": [
    {"label": "Yes, install it", "description": "a"}, {"label": "No, skip testing", "description": "b"}]}]}


class ApprovalCards(unittest.TestCase):
    def test_question_shows_its_options(self):
        path = transcript(call("t1", "Bash", {"command": "ls"}), result("t1"), call("t2", "AskUserQuestion", QUESTION))
        body, ask, options = sp.approval_card(path, "Claude needs your permission to use AskUserQuestion")
        self.assertEqual(body, "Install PowerShell?")
        self.assertEqual(ask, "Choose in the session:")
        self.assertEqual([o["label"] for o in options], ["Yes, install it", "No, skip testing"])
        self.assertTrue(all(o["reply"] is False for o in options))  # they open the session

    def test_command_request_says_what_it_runs(self):
        path = transcript(call("t1", "Bash", {"command": "rm -rf build", "description": "Delete the build folder"}))
        self.assertEqual(sp.approval_card(path, "x")[0], "Wants to run: Delete the build folder")

    def test_other_requests(self):
        self.assertEqual(sp.approval_card(transcript(call("t", "Edit", {"file_path": "/a/b/app.py"})), "x")[0],
                         "Wants to change app.py")
        self.assertEqual(sp.approval_card(transcript(call("t", "mcp__gmail__send_message", {})), "x")[0],
                         "Wants to use send message")

    def test_nothing_pending_keeps_the_message(self):
        path = transcript(call("t1", "Bash", {"command": "ls"}), result("t1"))
        self.assertEqual(sp.approval_card(path, "Needs you")[0], "Needs you")


if __name__ == "__main__":
    unittest.main()
