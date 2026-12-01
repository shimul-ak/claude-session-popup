"""Offline tests: scheduled-task runs, clearing a card on reply, the plain fallback notification."""
import importlib.util
import io
import json
import os
import tempfile
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location(
    "session_popup_rules", os.path.join(HERE, "..", "scripts", "session-popup.py"))
sp = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sp)


def run_hook(event):
    with mock.patch.object(sp.sys, "stdin", io.StringIO(json.dumps(event))):
        sp.hook()


class HookRules(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        folder = os.path.join(self.dir, "sessions", "acct", "org")
        os.makedirs(folder)
        with open(os.path.join(folder, "local_job.json"), "w") as fh:
            json.dump({"sessionId": "local_job", "cliSessionId": "cli-job", "scheduledTaskId": "t1"}, fh,
                      separators=(",", ":"))
        with open(os.path.join(folder, "local_chat.json"), "w") as fh:
            json.dump({"sessionId": "local_chat", "cliSessionId": "cli-chat"}, fh, separators=(",", ":"))
        self.transcript = os.path.join(self.dir, "t.jsonl")
        with open(self.transcript, "w") as fh:
            fh.write(json.dumps({"type": "assistant", "message": {"content": [{"type": "text", "text": "Done."}]}}) + "\n")
        self.patches = [
            mock.patch.object(sp, "SESSIONS_DIR", os.path.join(self.dir, "sessions")),
            mock.patch.object(sp, "CONFIG", os.path.join(self.dir, "config.json")),
            mock.patch.object(sp, "DATA_DIR", self.dir),
        ]
        for p in self.patches:
            p.start()
        self.notify = mock.patch.object(sp, "notify").start()

    def tearDown(self):
        mock.patch.stopall()

    def stop(self, sid):
        run_hook({"hook_event_name": "Stop", "session_id": sid, "transcript_path": self.transcript})

    def test_scheduled_task_runs_are_skipped_by_default(self):
        self.stop("cli-job")
        self.notify.assert_not_called()
        self.stop("cli-chat")
        self.notify.assert_called_once()

    def test_scheduled_task_cards_can_be_switched_on(self):
        with open(os.path.join(self.dir, "config.json"), "w") as fh:
            json.dump({"scheduledTasks": True}, fh)
        self.stop("cli-job")
        self.notify.assert_called_once()

    def test_replying_clears_the_card(self):
        popup = os.path.join(self.dir, "session-popup-x")
        open(popup, "w").close()
        with mock.patch.object(sp, "binary_path", lambda: popup), \
                mock.patch.object(sp.subprocess, "Popen") as popen:
            run_hook({"hook_event_name": "UserPromptSubmit", "session_id": "cli-chat"})
        popen.assert_called_once()
        self.assertEqual(popen.call_args[0][0], [popup, "--remove", "cli-chat"])
        self.notify.assert_not_called()


class FallbackNotification(unittest.TestCase):
    def test_sound_off_has_no_sound_part(self):
        script = sp.fallback_script("Weekly report", "All done", "done", "off")
        self.assertNotIn("sound name", script)
        self.assertIn('with title "Weekly report"', script)

    def test_sounds(self):
        self.assertIn('sound name "Glass"', sp.fallback_script("a", "b", "done", None))
        self.assertIn('sound name "Pop"', sp.fallback_script("a", "b", "done", "Pop"))
        self.assertIn('sound name "Ping"', sp.fallback_script("a", "b", "approval", "Pop"))

    def test_quotes_are_safe(self):
        script = sp.fallback_script('Say "hi"', 'He said "go"', "done", None)
        self.assertEqual(script.count('"'), 6)  # only the AppleScript quotes remain


if __name__ == "__main__":
    unittest.main()
