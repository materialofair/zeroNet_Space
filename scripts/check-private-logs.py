"""Check app and extension source for regressions in diagnostic logging.

This is a targeted source check for common console APIs, not a Swift parser.
Do not output a matched line. It could itself contain private data.
"""
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
CALL = re.compile(r"\b(print|debugPrint|dump|NSLog|os_log|os_log_error|Logger)\s*\(")
NUMERIC_ERROR = re.compile(
    r'NSLog\("[^"\\%]*\(%d\)", \(error as NSError\)\.code\)'
)


def check_source(text):
    for match in CALL.finditer(text):
        if not NUMERIC_ERROR.match(text, match.start()):
            yield text.count("\n", 0, match.start()) + 1


def main():
    count = 0
    flagged = 0
    for target in ("ZeroNet-Space", "SharedInbox", "ShareExtension"):
        for path in sorted((ROOT / target).rglob("*.swift")):
            count += 1
            for number in check_source(path.read_text(encoding="utf-8")):
                flagged += 1
                print(f"{path.relative_to(ROOT)}:{number} review diagnostic output", file=sys.stderr)
    print(f"{count} Swift files checked, {flagged} logging sites require review")
    return int(flagged != 0 or count == 0)


if __name__ == "__main__":
    sys.exit(main())
