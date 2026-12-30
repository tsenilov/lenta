"""Verify the paste receipts without starting a GUI or touching a pasteboard."""
from contextlib import redirect_stdout
from io import StringIO
import json
from pathlib import Path
import runpy
import tempfile
import unittest
from unittest.mock import patch, Mock

probe = runpy.run_path(str(Path(__file__).with_name("verify-paste.py")))["main"]


class PasteReceiptTests(unittest.TestCase):
    def setUp(self):
        root = tempfile.TemporaryDirectory()
        self.addCleanup(root.cleanup)
        self.qa = Path(root.name)

    def run_probe(self, result="sent", acknowledged=True, ready=True, layout="RU"):
        def launch(args):
            work = Path(args[-2])
            state = {"active": True, "layout": layout, "title": "private"}
            (work / "receiver-state.json").write_text(json.dumps(state))
            if ready:
                (work / "receiver-ready").write_text("12345")
            return Mock()

        def run(args, **kwargs):
            if "--verify-paste-output" not in args:
                return
            output = Path(args[args.index("--verify-paste-output") + 1])
            output.write_text(json.dumps({"result": result, "accessibility": True, "pid": "private"}))
            if result == "permissionRequired":
                return
            event = {"keyCode": 9, "command": True, "matchesPasteKey": layout == "ABC",
                     "matchesRussianKey": layout == "RU", "matchesCommandV": acknowledged,
                     "layout": layout, "characters": "private"}
            for name in ("sender-down.json", "sender-up.json"):
                (output.parent / name).write_text(json.dumps(event))
            if acknowledged:
                (output.parent / "receiver-action.json").write_text('{"layout":"private","fixtureAccepted":true}')
                (output.parent / "receiver-ack").write_text("received")

        log = StringIO()
        with patch("subprocess.Popen", launch), patch("subprocess.run", side_effect=run) as calls, \
                patch("time.sleep"), patch("os.kill"), redirect_stdout(log):
            if ready and (result == "permissionRequired" or (result == "sent" and acknowledged)):
                probe("sender", self.qa)
            else:
                with self.assertRaises(SystemExit):
                    probe("sender", self.qa)
            self.assertEqual(sum("--verify-paste-output" in c.args[0] for c in calls.call_args_list), int(ready))
        latest = json.loads((self.qa / "external-paste.json").read_text())
        receipt = self.qa / f"external-paste-{latest['attempt']}.json"
        self.assertEqual(latest, json.loads(receipt.read_text()))
        self.assertEqual(latest, json.loads(log.getvalue().split("LENTA_EXTERNAL_PASTE_DIAGNOSTIC ")[1]))
        self.assertNotIn("private", log.getvalue())
        return latest

    def test_receipts_keep_success_and_failure_with_the_same_physical_key(self):
        success = self.run_probe()
        failure = self.run_probe(acknowledged=False)
        self.assertTrue(success["verified"])
        self.assertTrue(success["action"]["fixtureAccepted"])
        self.assertEqual(success, json.loads((self.qa / "external-paste-1.json").read_text()))
        self.assertEqual(failure["attempt"], 2)
        self.assertFalse(failure["verified"])
        self.assertNotIn("action", failure)
        for report in (success, failure):
            self.assertEqual(report["receiver"]["layout"], "RU")
            self.assertEqual(report["down"]["keyCode"], 9)
            self.assertFalse(report["down"]["matchesPasteKey"])
            self.assertTrue(report["up"]["matchesRussianKey"])

    def test_ack_alone_cannot_confirm_delivery(self):
        self.assertFalse(self.run_probe(result="eventFailed")["verified"])

    def test_abc_shortcut_alone_cannot_confirm_delivery(self):
        report = self.run_probe(acknowledged=False, layout="ABC")
        self.assertEqual(report["down"]["layout"], "ABC")
        self.assertTrue(report["down"]["matchesPasteKey"])
        self.assertFalse(report["verified"])

    def test_permission_required_stays_unverified(self):
        self.assertFalse(self.run_probe(result="permissionRequired", acknowledged=False)["verified"])

    def test_readiness_failure_is_recorded_before_sending(self):
        report = self.run_probe(ready=False)
        self.assertEqual(report["stage"], "receiverReady")
        self.assertFalse(report["verified"])


if __name__ == "__main__":
    unittest.main()
