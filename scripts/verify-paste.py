#!/usr/bin/env python3
"""Try the production paste adapter against an independent disposable Cocoa app.

CI may not have a TCC grant. That case is recorded as unverified, never treated as
proof of successful paste. No permission or OS security setting is changed.
"""
import json
import pathlib
import plistlib
import subprocess
import sys
import tempfile
import time
import uuid

sender = pathlib.Path(sys.argv[1]).resolve()
qa = pathlib.Path(sys.argv[2]).resolve()
source = pathlib.Path(__file__).with_name("PasteTestReceiver.swift")
with tempfile.TemporaryDirectory(prefix="Lenta external paste ") as temporary:
    work = pathlib.Path(temporary)
    app = work / "Receiver.app"
    binary = app / "Contents/MacOS/Receiver"
    binary.parent.mkdir(parents=True)
    with (app / "Contents/Info.plist").open("wb") as file:
        plistlib.dump({"CFBundleIdentifier": "org.lenta.ci-paste-receiver", "CFBundleExecutable": "Receiver",
                      "CFBundlePackageType": "APPL", "CFBundleName": "Lenta CI Paste Receiver"}, file)
    subprocess.run(["swiftc", str(source), "-o", str(binary)], check=True)
    subprocess.run(["codesign", "--force", "--sign", "-", str(app)], check=True)
    board = "org.lenta.qa.paste." + str(uuid.uuid4())
    receiver = subprocess.Popen(["open", "-n", "-W", str(app), "--args", str(work), board])
    pid = None
    try:
        for _ in range(100):
            if (work / "receiver-ready").exists():
                pid = int((work / "receiver-ready").read_text()); break
            time.sleep(0.1)
        if pid is None:
            if (work / "receiver-state.json").exists():
                print("Receiver readiness: " + (work / "receiver-state.json").read_text())
            raise SystemExit("External paste receiver did not launch")
        output = work / "sender.json"
        subprocess.run([str(sender), "--verify-paste-to", str(pid), "--verify-paste-output", str(output),
                        "--verify-paste-board", board], check=True, timeout=15)
        report = json.loads(output.read_text())
        if report["result"] == "permissionRequired":
            report["verified"] = False
            report["reason"] = "CI has no Accessibility / event posting grant; no permission bypass attempted"
            print("LENTA_EXTERNAL_PASTE_UNVERIFIED: CI permission unavailable")
        else:
            for _ in range(50):
                if (work / "receiver-ack").exists():
                    break
                time.sleep(0.1)
            report["verified"] = report["result"] == "sent" and (work / "receiver-ack").exists()
            if not report["verified"]:
                if (work / "receiver-state.json").exists():
                    report["receiver"] = json.loads((work / "receiver-state.json").read_text())
                for event in ("down", "up"):
                    diagnostic = work / f"sender-{event}.json"
                    if diagnostic.exists():
                        report[event] = json.loads(diagnostic.read_text())
                raise SystemExit("Real cross-process paste failed: " + json.dumps(report))
            print("LENTA_EXTERNAL_PASTE_OK: production adapter pasted into independent Cocoa receiver")
        (qa / "external-paste.json").write_text(json.dumps(report, indent=2))
    finally:
        if pid:
            try:
                import os, signal
                os.kill(pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
        try:
            receiver.wait(timeout=5)
        except subprocess.TimeoutExpired:
            receiver.terminate()
