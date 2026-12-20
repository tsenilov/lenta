"""Launch Services receipts, independent of a graphical session."""
import json
from pathlib import Path
import tempfile
import unittest

from launch_report import launch_report


class LaunchReportTests(unittest.TestCase):
    def read(self, record):
        with tempfile.TemporaryDirectory() as root:
            path = Path(root) / "report.json"
            path.write_text(json.dumps(record))
            return launch_report(path, "restart holder")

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
