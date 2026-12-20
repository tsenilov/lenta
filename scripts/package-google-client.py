"""Install only the fields used by the native Desktop OAuth flow, before signing."""
import json
import os
from pathlib import Path
import re
import sys


def desktop_client(raw):
    # A desktop app is a public client. Never copy a web client, service account,
    # API key, authorization grant or arbitrary project metadata into the app.
    try:
        if len(raw.encode()) > 64000:
            raise ValueError
        data = json.loads(raw)
        if set(data) != {"installed"}:
            raise ValueError
        client = data["installed"]
        client_id = client["client_id"]
        if not re.fullmatch(r"[0-9]+-[A-Za-z0-9_-]+\.apps\.googleusercontent\.com", client_id):
            raise ValueError
        public = {"client_id": client_id}
        if "client_secret" in client:
            value = client["client_secret"]
            if not re.fullmatch(r"(?:GOCSPX-)?[A-Za-z0-9_-]{16,64}", value):
                raise ValueError
            public["client_secret"] = value
        return {"installed": public}
    except (ValueError, KeyError, TypeError, RecursionError):
        raise SystemExit("Expected a Google Desktop app OAuth client.") from None


if __name__ == "__main__":
    config = desktop_client(os.environ.get("LENTA_GOOGLE_DESKTOP_CLIENT", ""))
    destination = Path(sys.argv[1]) / "Contents/Resources/GoogleOAuth.json"
    with destination.open("x", encoding="utf-8") as output:
        json.dump(config, output, separators=(",", ":"))
