"""Exercise the release packager with synthetic data only."""
import json
from pathlib import Path
import runpy
import unittest

desktop_client = runpy.run_path(str(Path(__file__).with_name("package-google-client.py")))["desktop_client"]
identifier = "123-example.apps.googleusercontent.com"


class DesktopClientTests(unittest.TestCase):
    def test_only_desktop_fields_survive(self):
        for fields in ({"client_id": identifier}, {"client_id": identifier, "client_secret": "x" * 24}):
            candidate = dict(fields, refresh_token="discard", project_id="discard", token_uri="discard")
            self.assertEqual(desktop_client(json.dumps({"installed": candidate})), {"installed": fields})

    def test_rejects_other_credentials_and_malformed_input(self):
        client = {"client_id": identifier}
        for data in ({"web": client}, {"type": "service_account"}, {"installed": client, "web": client},
                     {"installed": {}}, {"installed": {"client_id": "invalid"}},
                     {"installed": dict(client, client_secret="invalid")}, None, []):
            with self.subTest(data=data), self.assertRaises(SystemExit):
                desktop_client(json.dumps(data))
        with self.assertRaises(SystemExit):
            desktop_client("{")


if __name__ == "__main__":
    unittest.main()
