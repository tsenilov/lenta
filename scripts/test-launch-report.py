"""Launch Services receipts, independent of a graphical session."""
import json
from pathlib import Path
import tempfile
import unittest

from launch_report import launch_report, verify_when_idle


class LaunchReportTests(unittest.TestCase):
    def read(self, record):
        with tempfile.TemporaryDirectory() as root:
            path = Path(root) / "report.json"
            path.write_text(json.dumps(record))
            return launch_report(path, "restart holder")

    def test_retries_only_interrupted_focus_or_panel_visibility(self):
        for reason in ("keyboard focus", "panel hidden"):
            outcomes = iter([False, True])
            def probe():
                if not next(outcomes):
                    raise SystemExit("replacement: " + reason)
                return True
            times = iter([15, 0, 15])
            self.assertTrue(verify_when_idle(probe, lambda: next(times)))
            with self.assertRaises(SystemExit):
                verify_when_idle(lambda: self.fail_launch(reason), lambda: 60)
        with self.assertRaises(SystemExit):
            verify_when_idle(lambda: self.fail_launch("panel startup"), lambda: 60)
        times = iter([15, 0, 15, 0, 15])
        with self.assertRaises(SystemExit):
            verify_when_idle(lambda: self.fail_launch("keyboard focus"), lambda: next(times))

    def fail_launch(self, reason):
        raise SystemExit("replacement: " + reason)

    def test_valid(self):
        report = {"result": "LENTA_NORMAL_LAUNCH_OK", "pid": 42, "hotKeyRegistered": False}
        self.assertEqual(self.read(report), report)

    def test_error_without_pid_identifies_failed_check(self):
        for message, reason in [
            ("The packaged editing fixture could not obtain keyboard focus", "keyboard focus"),
            ("Settings cycle 4 opened an empty or duplicate window: private", "settings cycle 4"),
            ("The packaged editing fixture lost keyboard focus", "keyboard focus"),
            ("The packaged edit did not register for undo", "undo registration"),
            ("Command-Z did not undo the focused editor's change", "undo"),
            ("Private details", "unclassified launch failure"),
        ]:
            with self.assertRaisesRegex(SystemExit, "^restart holder: " + reason + "$"):
                self.read({"result": "LENTA_NORMAL_LAUNCH_FAILED", "error": message})

    def test_rejects_bad_reports(self):
        for payload in [None, [], {}, {"result": "unexpected", "pid": 42}]:
            with self.assertRaises(SystemExit):
                self.read(payload)
        for pid in (None, -1, 0, 1, True, 2.5, "12", 2**31):
            with self.assertRaisesRegex(SystemExit, "invalid fixture process ID"):
                self.read({"result": "LENTA_NORMAL_LAUNCH_OK", "pid": pid})

    def test_missing_and_broken_files_do_not_leak_contents(self):
        with tempfile.TemporaryDirectory() as root:
            path = Path(root) / "private"
            for data in (None, "{"):
                if data:
                    path.write_text(data)
                with self.assertRaisesRegex(SystemExit, "^restart holder: unreadable launch report$"):
                    launch_report(path, "restart holder")


if __name__ == "__main__":
    unittest.main()
