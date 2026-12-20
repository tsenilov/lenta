"""Run the noninteractive AppKit interaction tests from an already-built native XCTest bundle."""
import argparse
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

SUITE = "LentaMacTests.HeadlessInteractionTests"
REQUIRED = {
    "testContextMenuResolvesAfterSelectingItsCollectionAndFirstCard",
    "testControlDragHidesAtTheUpperEdgeAndOnlyRestoresAfterCancellation",
    "testExternalDragPublishesPromisedFilesInSelectionOrder",
    "testFileCaptureAndCopyWithoutPasteboardOrLaunchServices",
    "testPlainAndRichCopyRepresentationsWithoutPasteboardService",
    "testPreviewFitsImageIntoOffscreenBitmap",
    "testTextAndRichDragRepresentationsMatchTheirDestinationFormats",
}
POLICY = r"""(version 1)
(allow default)
(deny network*)
(deny iokit-open)
(deny appleevent-send)
(deny mach-lookup (global-name-regex #"(?i:windowserver|carenderserver|appleevent|cfprefsd|securityd|usernoted|iconservices|pasteboard|com\.apple\.pboard|com\.apple\.lsd)"))
(deny file-write* (require-all (subpath (param "USER_HOME")) (require-not (subpath (param "SCRATCH")))))
"""

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("bundle", type=Path, help="LentaMacTests.xctest from the checkout under review")
    bundle = parser.parse_args().bundle.resolve(strict=True)
    if bundle.name != "LentaMacTests.xctest" or not (bundle / "Contents/MacOS/LentaMacTests").is_file():
        parser.error("expected the built LentaMacTests.xctest bundle")

    os.umask(0o077)
    with tempfile.TemporaryDirectory(prefix="lenta-interactions-") as directory:
        scratch = Path(directory).resolve()
        home, temp = scratch / "home", scratch / "tmp"
        home.mkdir()
        temp.mkdir()
        profile = scratch / "offline.sb"
        profile.write_text(POLICY)
        env = {"HOME": str(home), "CFFIXED_USER_HOME": str(home), "TMPDIR": str(temp) + "/",
               "PATH": "/usr/bin:/bin", "LC_ALL": "C",
               "DEVELOPER_DIR": os.environ.get("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")}
        run = subprocess.run(["/usr/bin/sandbox-exec", "-D", "USER_HOME="+str(Path.home()),
                              "-D", "SCRATCH="+str(scratch), "-f", profile, "/usr/bin/xcrun", "xctest",
                              "-XCTest", SUITE, bundle], cwd=scratch, env=env, stdin=subprocess.DEVNULL,
                             stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=90)
    sys.stdout.buffer.write(run.stdout)
    log = run.stdout.decode(errors="replace")
    pattern = r"^Test Case '-\[" + re.escape(SUITE) + r" (\w+)\]' "
    started = re.findall(pattern + r"started\.", log, re.M)
    passed = re.findall(pattern + r"passed ", log, re.M)
    if run.returncode or sorted(started) != sorted(passed) or not REQUIRED.issubset(passed):
        raise SystemExit("Headless interaction cases did not all pass.")

if __name__ == "__main__":
    main()
