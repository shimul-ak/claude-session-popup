"""Offline tests for the colour, pause and sound settings in scripts/session-popup.py."""
import importlib.util
import io
import json
import os
import tempfile
import unittest
from contextlib import redirect_stdout
from datetime import datetime
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location(
    "session_popup_settings", os.path.join(HERE, "..", "scripts", "session-popup.py"))
sp = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sp)


class Settings(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.patches = [
            mock.patch.object(sp, "DATA_DIR", self.dir),
            mock.patch.object(sp, "CONFIG", os.path.join(self.dir, "config.json")),
            mock.patch.object(sp, "binary_path", lambda: os.path.join(self.dir, "missing")),
            mock.patch.object(sp, "preview", lambda theme: 0),
            mock.patch.object(sp.sys, "platform", "darwin"),
            mock.patch.object(sp.subprocess, "Popen"),
        ]
        for p in self.patches:
            p.start()

    def tearDown(self):
        for p in self.patches:
            p.stop()

    def run_cli(self, *args):
        out = io.StringIO()
        with mock.patch.object(sp.sys, "argv", ["session-popup.py", *args]), redirect_stdout(out):
            code = sp.main()
        return code, out.getvalue()

    def config(self):
        with open(os.path.join(self.dir, "config.json")) as fh:
            return json.load(fh)

    def test_custom_colours_become_the_custom_theme(self):
        code, _ = self.run_cli("--colors", '{"card": "2A1F3D", "accent": "#D97757"}', "--base", "claude-dark")
        self.assertEqual(code, 0)
        c = self.config()
        self.assertEqual(c["theme"], "custom")
        self.assertEqual(c["base"], "claude-dark")
        self.assertEqual(c["colors"], {"card": "#2A1F3D", "accent": "#D97757"})

    def test_bad_colour_names_and_values_are_refused(self):
        code, out = self.run_cli("--colors", '{"background": "#000000", "card": "blue"}')
        self.assertEqual(code, 1)
        self.assertIn("background", out)
        self.assertIn("card", out)
        self.assertFalse(os.path.exists(os.path.join(self.dir, "config.json")))

    def test_reset_colours_goes_back_to_auto(self):
        self.run_cli("--colors", '{"card": "#111111"}')
        self.run_cli("--reset-colors")
        c = self.config()
        self.assertNotIn("colors", c)
        self.assertEqual(c["theme"], "claude-auto")

    def test_pause_for_a_while_then_resume(self):
        before = datetime.now().timestamp()
        self.run_cli("--pause", "90m")
        self.assertAlmostEqual(self.config()["pausedUntil"], before + 5400, delta=5)
        self.run_cli("--pause", "resume-only")
        self.assertEqual(self.config()["pausedUntil"], -1)
        self.run_cli("--pause", "off")
        self.assertNotIn("pausedUntil", self.config())

    def test_pause_until_tomorrow_morning(self):
        self.run_cli("--pause", "tomorrow")
        until = datetime.fromtimestamp(self.config()["pausedUntil"])
        self.assertEqual((until.hour, until.minute), (8, 0))
        self.assertEqual((until.date() - datetime.now().date()).days, 1)

    def test_unknown_pause_is_refused(self):
        code, _ = self.run_cli("--pause", "soon")
        self.assertEqual(code, 1)

    def test_sound(self):
        self.run_cli("--sound", "pop")
        self.assertEqual(self.config()["sound"], "Pop")
        self.run_cli("--sound", "off")
        self.assertEqual(self.config()["sound"], "off")
        code, _ = self.run_cli("--sound", "trumpet")
        self.assertEqual(code, 1)

    def test_theme_names(self):
        self.assertEqual(self.run_cli("--theme", "claude-dark")[0], 0)
        self.assertEqual(self.config()["theme"], "claude-dark")
        self.assertEqual(self.run_cli("--theme", "custom")[0], 1)  # no colours yet


if __name__ == "__main__":
    unittest.main()
