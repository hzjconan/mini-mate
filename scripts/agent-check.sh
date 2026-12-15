#!/bin/bash
set -eu

usage() {
    echo 'Usage: bash scripts/agent-check.sh test [--filter PATTERN] | build-ios [--configuration Debug|Release]' >&2
    exit 2
}

mode=${1-}
case "$mode" in
    test)
        shift
        if [ "$#" -ne 0 ]; then
            [ "$#" -eq 2 ] && [ "$1" = --filter ] && [ -n "$2" ] || usage
        fi
        set -- swift test --package-path Packages/MiniMateKit "$@"
        ;;
    build-ios)
        shift
        if [ "$#" -ne 0 ]; then
            [ "$#" -eq 2 ] && [ "$1" = --configuration ] &&
                { [ "$2" = Debug ] || [ "$2" = Release ]; } || usage
        fi
        set -- xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate \
            -configuration "${2-Debug}" -destination 'generic/platform=iOS Simulator' \
            build CODE_SIGNING_ALLOWED=NO
        ;;
    *) usage ;;
esac

cd "$(dirname "$0")/.."
log=$(mktemp /tmp/minimate-check.XXXXXXXX)
echo "log=$log"
SECONDS=0
status=0
"$@" >"$log" 2>&1 || status=$?
echo "exit=$status elapsed=${SECONDS}s"

# SwiftPM may emit several empty XCTest summaries, then one Swift run per target.
summary_status=0
python3 - "$log" "$mode" "$status" <<'PY' || summary_status=$?
import re
import sys

path, mode, status = sys.argv[1:]
swift = re.compile(
    r"[✔✘✗✓⚠◇\U000f0000-\U0010fffd]?\ufe0f?\s*Test run with (\d+) tests?(?: in \d+ suites?)? "
    r"(?:passed|failed) after [\d.]+ seconds?(?: with (\d+) (known )?issues?)?\.?"
)
xctest = re.compile(
    r"Executed (\d+) tests?, (?:with (\d+) tests? skipped and )?(?:with )?\d+ failures?"
    r" \(\d+ unexpected\) in [\d.]+ (?:\([\d.]+\) )?seconds?\.?"
)
xc_line = first = last = ""
xc_tests = xc_skips = swift_tests = runs = reported_known = 0
warnings = skipped = known = 0
with open(path, errors="replace") as log:
    for raw in log:
        line = re.sub(r"\x1b\[[0-9;]*m", "", raw).strip()
        warnings += bool(re.search(r"\bwarning:", line, re.I))
        if mode != "test":
            continue
        skipped += bool(re.search(r"\bTest (?:case )?.* skipped(?:\b|:)", line, re.I))
        known += "recorded a known issue" in line
        if match := swift.fullmatch(line):
            runs += 1
            swift_tests += int(match[1])
            if match[3]:
                reported_known += int(match[2])
            last = line[:220]
            first = first or last
        elif match := xctest.fullmatch(line):
            # XCTest repeats counts for nested suites, so never sum these lines.
            xc_tests = max(xc_tests, int(match[1]))
            xc_skips = max(xc_skips, int(match[2] or 0))
            xc_line = line[:220]

skipped = max(skipped, xc_skips)
known = max(known, reported_known)
print(f"warnings={warnings} skipped={skipped} known_issues={known}")
if xc_line:
    print(xc_line)
if runs:
    print(f"swift_tests={swift_tests} runs={runs}")
    print(first)
    if runs > 2:
        print(f"... {runs - 2} more in log")
    if runs > 1:
        print(last)
if mode == "test" and status == "0" and not (xc_tests or swift_tests):
    sys.exit("no tests collected or missing test summary")
PY

if [ "$status" -ne 0 ]; then
    exit "$status"
fi
exit "$summary_status"
