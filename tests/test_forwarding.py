"""An old installed version hands each event to the newest installed version."""
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "scripts", "session-popup.py")
STUB = '''import sys, json, os
open(os.path.join(os.path.dirname(__file__), "got.json"), "w").write(
    json.dumps({"argv": sys.argv[1:], "stdin": sys.stdin.read()}))
'''


@unittest.skipUnless(sys.platform == "darwin", "the plugin only runs on macOS")
class Forwarding(unittest.TestCase):
    def setUp(self):
        self.base = os.path.join(tempfile.mkdtemp(), "session-popup")
        for version, body in (("1.1.0", None), ("1.2.0", STUB), ("1.10.0", STUB)):
            folder = os.path.join(self.base, version, "scripts")
            os.makedirs(folder)
            if body is None:
                shutil.copy(SCRIPT, os.path.join(folder, "session-popup.py"))
            else:
                open(os.path.join(folder, "session-popup.py"), "w").write(body)

    def test_old_version_forwards_to_the_newest(self):
        old = os.path.join(self.base, "1.1.0", "scripts", "session-popup.py")
        subprocess.run([sys.executable, old, "--themes"], input='{"hook_event_name": "Stop"}',
                       text=True, check=True, timeout=20)
        # 1.10.0 is newer than 1.2.0 (numbers, not text)
        got = os.path.join(self.base, "1.10.0", "scripts", "got.json")
        self.assertTrue(os.path.exists(got))
        self.assertIn('"--themes"', open(got).read())
        self.assertIn("hook_event_name", open(got).read())
        self.assertFalse(os.path.exists(os.path.join(self.base, "1.2.0", "scripts", "got.json")))

    def test_newest_version_does_not_forward(self):
        shutil.copy(SCRIPT, os.path.join(self.base, "1.10.0", "scripts", "session-popup.py"))
        spec_path = os.path.join(self.base, "1.10.0", "scripts", "session-popup.py")
        import importlib.util
        spec = importlib.util.spec_from_file_location("sp_newest", spec_path)
        sp = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(sp)
        self.assertIsNone(sp.newer_install())

    def test_checkout_does_not_forward(self):
        import importlib.util
        spec = importlib.util.spec_from_file_location("sp_checkout", SCRIPT)
        sp = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(sp)
        self.assertIsNone(sp.newer_install())


if __name__ == "__main__":
    unittest.main()
