#!/usr/bin/env python3
"""Check launch policy and exercise the packaged app through Launch Services."""
import json
import os
import signal
import time
import pathlib
import plistlib
import re
import subprocess
import sys
import tempfile

from launch_report import launch_report, verify_when_idle

archive = pathlib.Path(sys.argv[1]).resolve()
qa = pathlib.Path(sys.argv[2]).resolve()
qa.mkdir(parents=True, exist_ok=True)


def verify_launch():
    with tempfile.TemporaryDirectory(prefix="Lenta café launch test ") as temporary:
        folder = pathlib.Path(temporary).resolve()
        subprocess.run(["ditto", "-x", "-k", str(archive), str(folder)], check=True)
        app = folder / "Lenta.app"
        subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], check=True)
        license_source = pathlib.Path(__file__).resolve().parents[1] / "Sources/Lenta/Resources/Sparkle-LICENSE.txt"
        packaged_license = app / "Contents/Resources/Sparkle-LICENSE.txt"
        if packaged_license.read_bytes() != license_source.read_bytes():
            raise SystemExit("The packaged Sparkle license differs from the vendored notice")
        checked = []
        seen = set()
        for path in app.rglob("*"):
            if not path.is_file() or path.resolve() in seen:
                continue
            seen.add(path.resolve())
            with path.open("rb") as file:
                magic = file.read(4)
            if magic not in (b"\xca\xfe\xba\xbe", b"\xcf\xfa\xed\xfe", b"\xfe\xed\xfa\xcf", b"\xce\xfa\xed\xfe"):
                continue
            architectures = subprocess.check_output(["lipo", "-archs", str(path)], text=True).split()
            for architecture in architectures:
                details = subprocess.run(["codesign", "-d", "--verbose=4", "--arch", architecture, str(path)],
                                         text=True, capture_output=True, check=True).stderr
                flags = re.search(r"flags=0x([0-9a-fA-F]+)", details)
                team = re.search(r"TeamIdentifier=(.+)", details)
                if not flags:
                    raise SystemExit(f"No CodeDirectory flags for {path.relative_to(app)} ({architecture})")
                runtime = bool(int(flags.group(1), 16) & 0x10000)
                team_id = team.group(1).strip() if team else "not set"
                if runtime and team_id in ("not set", "", "(not set)"):
                    raise SystemExit(f"Incompatible signing: Hardened Runtime without Apple Team ID: {path.relative_to(app)} ({architecture})")
                checked.append({"path": str(path.relative_to(app)), "arch": architecture,
                                "hardenedRuntime": runtime, "teamID": team_id})
        if not checked:
            raise SystemExit("No signed Mach-O binaries found in packaged application")
        (qa / "launch-signing-policy.json").write_text(json.dumps(checked, indent=2))
        probe = subprocess.run([str(app / "Contents/MacOS/Lenta"), "--permission-probe"],
                               text=True, capture_output=True, check=True, timeout=10)
        permission = json.loads(probe.stdout)
        assert isinstance(permission["accessibility"], bool) and isinstance(permission["eventPosting"], bool)
        (qa / "permission-probe.json").write_text(json.dumps(permission, indent=2))
        print("LENTA_PERMISSION_PROBE_OK: fresh process returned both OS permission signals")

        def launch(name):
            home = pathlib.Path(tempfile.mkdtemp(prefix="home-", dir=folder))
            preferences = home / "Library/Preferences"
            preferences.mkdir(parents=True)
            bindings = {action: {"code": code, "key": key, "modifiers": 1966080}
                        for action, code, key in [("open", 96, "F5"), ("favorites", 97, "F6"),
                                                  ("pause", 98, "F7"), ("queueNext", 100, "F8"),
                                                  ("quickSearch", 101, "F9")]}
            with (preferences / "org.lenta.clipboard.plist").open("xb") as target:
                plistlib.dump({"keyboard.shortcuts": json.dumps(bindings).encode()}, target)
            return (["open", "-n", "-W", "--env", f"CFFIXED_USER_HOME={home}",
                     str(app), "--args"], home / name)

        def export(output):
            for artifact in (output, output.with_suffix(".png"), output.parent / "settings-lifecycle.png"):
                with tempfile.NamedTemporaryFile(dir=qa, delete=False) as staged:
                    staged.write(artifact.read_bytes())
                os.replace(staged.name, qa / artifact.name)

        open_app, output = launch("normal-launch.json")
        result = subprocess.run([*open_app,
                                 "-recordingEnabled", "NO", "-mouse.enabled", "NO", "-updates.automatic", "NO",
                                 "--smoke-test-output", str(output)],
                                text=True, capture_output=True, timeout=45)
        if not output.exists():
            raise SystemExit(f"Finder-style launch produced no report (exit {result.returncode})")
        report = launch_report(output, "normal launch")
        if result.returncode != 0:
            raise SystemExit(f"Finder-style launch failed (exit {result.returncode})")
        if report.get("settingsCycles") != 9 or report.get("settingsWindowReused") is not True or report.get("panelVisible") is not True:
            raise SystemExit("Settings lifecycle or panel restoration failed: " + json.dumps(report))
        if report.get("editingCommandsVerified") is not True:
            raise SystemExit("The packaged editing commands were not verified")
        export(output)
        print("LENTA_EDITING_COMMANDS_OK: Command-A, Command-Z and Command-W dispatched in the real application")
        print("LENTA_SETTINGS_LIFECYCLE_OK: nine open/close cycles, direct/menu/Command-comma, one reused window, no orphans")
        print("LENTA_NORMAL_LAUNCH_OK: extracted ZIP, Launch Services, visible panel, status menu and responsive event loop")
        print(f"LENTA_SIGNING_POLICY_OK: {len(checked)} signed architecture slices checked")
        if os.environ.get("CI") == "true":
            # An old instance owns the Carbon hotkey until it has fully exited.
            # Verify that permission-recovery restart waits before registering it.
            hold_app, held = launch("restart-before.json")
            restart_app, restarted = launch("restart-after.json")
            flags = ["-recordingEnabled", "NO", "-mouse.enabled", "NO", "-updates.automatic", "NO"]
            holder = subprocess.Popen([*hold_app, *flags, "--smoke-test-output", str(held), "--smoke-hold"])
            old_pid = None
            try:
                for _ in range(100):
                    if held.exists():
                        old = launch_report(held, "restart holder")
                        old_pid = old["pid"]
                        break
                    time.sleep(0.1)
                if old_pid is None or old.get("hotKeyRegistered") is not True:
                    raise SystemExit("Restart fixture did not register the global hotkey")
                following = subprocess.Popen([*restart_app, *flags,
                                              "--wait-for-process", str(old_pid), "--smoke-test-output", str(restarted)])
                time.sleep(0.5)
                assert not restarted.exists(), "Replacement started before old instance terminated"
                os.kill(old_pid, signal.SIGTERM); old_pid = None
                following.wait(timeout=20)
                report = launch_report(restarted, "replacement")
                if report["pid"] == old["pid"] or report.get("hotKeyRegistered") is not True:
                    raise SystemExit("Replacement did not acquire the global hotkey in a new process")
                export(held)
                export(restarted)
                print("LENTA_RECOVERY_RESTART_OK: new process waited and registered the global hotkey")
            finally:
                if old_pid:
                    try:
                        os.kill(old_pid, signal.SIGTERM)
                    except ProcessLookupError:
                        pass
                try:
                    holder.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    holder.terminate()


if os.environ.get("CI") == "true":
    verify_when_idle(verify_launch)
else:
    verify_launch()
