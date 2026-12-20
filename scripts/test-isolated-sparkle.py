"""Offline checks for false positives in the isolated macOS restart test."""
import base64
import plistlib
import runpy
import tempfile
import unittest
from pathlib import Path


probe = runpy.run_path(str(Path(__file__).with_name("verify-isolated-sparkle.py")))
check = probe["check_reopened"]


class ReopenTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.case = Path(folder.name)
        (self.case / "launched.pid").write_text("123\n")
        self.windows = [self.case / name for name in ("reopened.png", "settings-lifecycle.png")]
        for path in self.windows:
            path.write_bytes(b"\x89PNG\r\n\x1a\n" + bytes(2000))
        self.report = dict(result="LENTA_NORMAL_LAUNCH_OK", version=probe["CONFIG"]["version"],
                           pid=123, settingsCycles=9, panelVisible=True, hotKeyRegistered=True,
                           runLoopResponsive=True, menuReady=True, settingsWindowReused=True,
                           editingCommandsVerified=True)

    def test_receipt(self):
        check(self.case, self.report, 122)

    def test_external_panel_belongs_to_the_reopened_app(self):
        observed = dict(result="LENTA_UPDATE_INSTALL_RELAUNCH_OK", version=self.report["version"],
                        newPID=123, oldPID=122, windowVisible=True, panelMatched=True, width=1408, height=313)
        validate = probe["check_observation"]
        validate(observed, self.report, {"pid": 122})
        for field, value in dict(newPID=121, oldPID=123, version="0", windowVisible=False, panelMatched=False,
                                 width=True, height=0, result="window").items():
            with self.subTest(field=field), self.assertRaises(RuntimeError):
                validate(dict(observed, **{field: value}), self.report, {"pid": 122})
        with self.assertRaises(RuntimeError):
            validate(dict(observed, oldPID=123), self.report, {"pid": 123})

    def test_incomplete_or_wrong_receipt(self):
        fields = dict(result="opened", version="0.0.0", pid=125, settingsCycles=8)
        fields.update({key: False for key, value in self.report.items() if value is True})
        for key, value in fields.items():
            with self.subTest(key=key), self.assertRaises(RuntimeError):
                check(self.case, {**self.report, key: value}, 122)

    def test_same_process(self):
        with self.assertRaises(RuntimeError):
            check(self.case, self.report, 123)

    def test_missing_receipt_marker(self):
        (self.case / "launched.pid").unlink()
        with self.assertRaises(FileNotFoundError):
            check(self.case, self.report, 122)

    def test_wrong_window_output(self):
        for path in self.windows:
            original = path.read_bytes()
            for data in (bytes(3000), original[:64]):
                path.write_bytes(data)
                with self.subTest(path=path.name, size=len(data)), self.assertRaises(RuntimeError):
                    check(self.case, self.report, 122)
            path.write_bytes(original)


class NativeEntryTests(unittest.TestCase):
    def setUp(self):
        self.digest = bytes(range(32))
        self.version = probe["CONFIG"]["version"]
        self.resumed = dict(pid=333, version=self.version)
        self.event = dict(previous=111, probe=222, host=333, version=self.version,
                          binary=base64.b64encode(self.digest).decode("ascii"))

    def test_exact_native_handoff(self):
        probe["check_handoff"](self.event, 111, self.resumed, self.digest)

    def test_wrong_version_process_or_binary(self):
        for key, value in [("previous", 999), ("probe", 111), ("probe", 333), ("probe", 0),
                           ("probe", 222.0), ("host", 111), ("host", 444), ("version", "0.0.0"),
                           ("binary", "unrelated")]:
            with self.subTest(key=key, value=value), self.assertRaises(RuntimeError):
                probe["check_handoff"]({**self.event, key: value}, 111, self.resumed, self.digest)

    def test_only_the_installed_executable(self):
        with tempfile.TemporaryDirectory() as directory:
            app = Path(directory) / "Lenta.app"
            folder = app / "Contents/MacOS"
            folder.mkdir(parents=True)
            binary, helper = folder / "Lenta", folder / "SmokeLauncher"
            binary.write_bytes(b"fixture")
            info = app / "Contents/Info.plist"
            native = dict(CFBundleExecutable="Lenta", SURelaunchHostBundle=False)
            for preset in (dict(CFBundleExecutable="Lenta"),
                           dict(native, SURelaunchHostBundle=True),
                           dict(native, CFBundleExecutable="SmokeLauncher")):
                info.write_bytes(plistlib.dumps(preset))
                with self.assertRaises(RuntimeError):
                    probe["check_entry"](app)
            info.write_bytes(plistlib.dumps(native))
            probe["check_entry"](app)
            helper.touch()
            with self.assertRaises(RuntimeError):
                probe["check_entry"](app)
            helper.unlink()
            target = app / "Contents/Other"
            binary.rename(target)
            binary.symlink_to(target)
            with self.assertRaises(RuntimeError):
                probe["check_entry"](app)


if __name__ == "__main__":
    unittest.main()
