"""Validate a packaged smoke-test report before using the fixture's process ID."""
import json
import re


def launch_report(path, phase):
    try:
        report = json.loads(path.read_text())
    except (OSError, ValueError):
        raise SystemExit(f"{phase}: unreadable launch report") from None
    if not isinstance(report, dict):
        raise SystemExit(f"{phase}: malformed launch report")
    if report.get("result") != "LENTA_NORMAL_LAUNCH_OK":
        # Include the failing check without logging a path, window title or user text.
        message = report.get("error")
        reason = "unclassified launch failure"
        if isinstance(message, str):
            for prefix, label in (
                ("Normal startup", "panel startup"),
                ("The launch panel was hidden", "panel hidden"),
                ("The main panel", "panel rendering"),
                ("The rendered panel", "empty panel"),
                ("The application Settings", "settings command"),
                ("Command-comma", "settings shortcut"),
                ("Settings could not", "settings rendering"),
                ("Settings rendered", "empty settings"),
                ("An orphan window", "orphan settings window"),
                ("The packaged editing fixture", "keyboard focus"),
                ("The packaged editing shortcut", "shortcut dispatch"),
                ("Command-A ", "select all"),
                ("The packaged edit did not register", "undo registration"),
                ("Command-Z ", "undo"),
                ("Command-W ", "close window"),
            ):
                if message.startswith(prefix):
                    reason = label
                    break
            match = re.match(r"Settings cycle ([0-8]) opened an empty or duplicate window", message)
            if match:
                reason = "settings cycle " + match[1]
        raise SystemExit(f"{phase}: {reason}")
    pid = report.get("pid")
    if type(pid) is not int or not 1 < pid < 2**31:
        raise SystemExit(f"{phase}: invalid fixture process ID")
    return report


def input_idle_seconds():
    # Read elapsed time only, never key codes, pointer locations or event data.
    import ctypes
    cg = ctypes.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics")
    elapsed = cg.CGEventSourceSecondsSinceLastEventType
    elapsed.argtypes = [ctypes.c_int32, ctypes.c_uint32]
    elapsed.restype = ctypes.c_double
    # Combined session, left/right mouse down and key down.
    return min(elapsed(0, event) for event in (1, 3, 10))


def verify_when_idle(probe, idle=input_idle_seconds):
    """Repeat the complete launch sequence only on an interrupted desktop."""
    import time
    for attempt in range(3):
        deadline = time.monotonic() + 120
        while idle() < 5:
            if time.monotonic() >= deadline:
                raise SystemExit("Desktop remained busy before launch verification")
            time.sleep(0.5)
        started = time.monotonic()
        try:
            return probe()
        except SystemExit as error:
            interrupted = re.fullmatch(r"(normal launch|restart holder|replacement): (panel hidden|keyboard focus)", str(error))
            if not interrupted or attempt == 2 or idle() > time.monotonic() - started:
                raise
            print(f"{error}. Desktop input detected, repeating all launch checks.", flush=True)
