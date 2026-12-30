#!/usr/bin/env python3
"""Try the production paste adapter against an independent disposable Cocoa app.

CI may not have a TCC grant. That case is recorded as unverified, never treated as
proof of successful paste. No permission or OS security setting is changed.
"""
import itertools
import json
import pathlib
import plistlib
import subprocess
import sys
import tempfile
import time
import uuid


def receiver_state(path):
    """Keep only fixture flags and coarse layout categories, even for malformed reports."""
    try:
        state = json.loads(path.read_text())
    except (ValueError, OSError):
        return {}
    if not isinstance(state, dict):
        return {}
    flags = ("active", "keyWindow", "textFocused", "command", "extraModifiers", "menuEnabled",
             "matchesPasteKey", "matchesRussianKey", "matchesCommandV", "syntheticClipboardReady",
             "fixtureAccepted")
    safe = {name: state[name] for name in flags if isinstance(state.get(name), bool)}
    if state.get("layout") in ("RU", "ABC", "other", "unknown"):
        safe["layout"] = state["layout"]
    if type(state.get("keyCode")) is int and 0 <= state["keyCode"] <= 65535:
        safe["keyCode"] = state["keyCode"]
    return safe


def save_report(work, qa, report):
    for key, name in (("receiver", "receiver-state"), ("down", "sender-down"),
                      ("up", "sender-up"), ("action", "receiver-action")):
        state = receiver_state(work / (name + ".json"))
        if state:
            report[key] = state
    # Both local and signed builds call this script repeatedly with the same QA directory.
    for attempt in itertools.count(1):
        try:
            with (qa / f"external-paste-{attempt}.json").open("x") as receipt:
                report["attempt"] = attempt
                data = json.dumps(report, indent=2)
                receipt.write(data)
            break
        except FileExistsError:
            continue
    (qa / "external-paste.json").write_text(data)
    # The signing runner removes both QA directories even on failure.
    print("LENTA_EXTERNAL_PASTE_DIAGNOSTIC " + json.dumps(report, separators=(",", ":")), flush=True)


def verify(sender, work, report):
    source = pathlib.Path(__file__).with_name("PasteTestReceiver.swift")
    app = work / "Receiver.app"
    binary = app / "Contents/MacOS/Receiver"
    binary.parent.mkdir(parents=True)
    with (app / "Contents/Info.plist").open("wb") as file:
        plistlib.dump({"CFBundleIdentifier": "org.lenta.ci-paste-receiver", "CFBundleExecutable": "Receiver",
                      "CFBundlePackageType": "APPL", "CFBundleName": "Lenta CI Paste Receiver"}, file)
    subprocess.run(["swiftc", str(source), "-o", str(binary)], check=True)
    subprocess.run(["codesign", "--force", "--sign", "-", str(app)], check=True)
    report["stage"] = "receiverReady"
    board = "org.lenta.qa.paste." + str(uuid.uuid4())
    receiver = subprocess.Popen(["open", "-n", "-W", str(app), "--args", str(work), board])
    pid = None
    try:
        for _ in range(100):
            if (work / "receiver-ready").exists():
                pid = int((work / "receiver-ready").read_text()); break
            time.sleep(0.1)
        if pid is None:
            raise SystemExit("External paste receiver did not launch")
        report["stage"] = "sender"
        output = work / "sender.json"
        subprocess.run([str(sender), "--verify-paste-to", str(pid), "--verify-paste-output", str(output),
                        "--verify-paste-board", board], check=True, timeout=15)
        response = json.loads(output.read_text())
        if response["result"] not in ("sent", "permissionRequired", "noTarget", "timedOut", "cancelled", "eventFailed"):
            raise SystemExit("Invalid paste result")
        report["result"] = response["result"]
        for flag in ("accessibility", "eventPosting"):
            if isinstance(response.get(flag), bool):
                report[flag] = response[flag]
        if report["result"] == "permissionRequired":
            report["stage"] = "permissionRequired"
            report["reason"] = "CI has no Accessibility / event posting grant; no permission bypass attempted"
            print("LENTA_EXTERNAL_PASTE_UNVERIFIED: CI permission unavailable")
        else:
            report["stage"] = "acknowledgement"
            for _ in range(50):
                if (work / "receiver-ack").exists():
                    break
                time.sleep(0.1)
            report["acknowledged"] = (work / "receiver-ack").exists()
            report["verified"] = report["result"] == "sent" and report["acknowledged"]
            if not report["verified"]:
                raise SystemExit("Real cross-process paste failed")
            report["stage"] = "verified"
            print("LENTA_EXTERNAL_PASTE_OK: production adapter pasted into independent Cocoa receiver")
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


def main(sender, qa):
    report = {"stage": "buildReceiver", "verified": False}
    with tempfile.TemporaryDirectory(prefix="Lenta external paste ") as temporary:
        work = pathlib.Path(temporary)
        try:
            verify(sender, work, report)
        finally:
            save_report(work, qa, report)


if __name__ == "__main__":
    main(pathlib.Path(sys.argv[1]).resolve(), pathlib.Path(sys.argv[2]).resolve())
