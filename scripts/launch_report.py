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
