import json
import os
from pathlib import Path
import stat
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts/agent-check.sh"
EMPTY = "Executed 0 tests, with 0 failures (0 unexpected) in 0.0 (0.0) seconds"
PASS = "✔ Test run with 12 tests in 3 suites passed after 0.107 seconds."


class AgentCheckTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.work = Path(directory.name)
        for name in ("swift", "xcodebuild"):
            tool = self.work / name
            tool.write_text("""#!/usr/bin/env python3
import json, os, pathlib, sys
work = pathlib.Path(__file__).parent
(work / 'args').write_text(json.dumps([os.getcwd(), *sys.argv[1:]]))
sys.stdout.write((work / 'out').read_text())
sys.stderr.write((work / 'err').read_text())
sys.exit(int(os.environ['RESULT']))
""")
            tool.chmod(0o700)

    def run_check(self, *args, out="", err="", status=0, invalid=False):
        (self.work / "out").write_text(out)
        (self.work / "err").write_text(err)
        result = subprocess.run(
            ["bash", SCRIPT, *args], cwd=self.work, text=True, capture_output=True,
            env=dict(os.environ, PATH=f"{self.work}:{os.environ['PATH']}",
                     TMPDIR=str(self.work), RESULT=str(status)),
        )
        summary = result.stdout + result.stderr
        self.assertLess(len(summary.encode()), 1500)
        if invalid:
            self.assertNotEqual(result.returncode, 0)
            self.assertFalse((self.work / "args").exists())
            return
        log = Path(next(line[4:] for line in summary.splitlines() if line.startswith("log=")))
        self.addCleanup(log.unlink)
        self.assertTrue(log.is_absolute())
        self.assertNotIn(ROOT, log.resolve().parents)
        self.assertEqual(stat.S_IMODE(log.stat().st_mode), 0o600)
        self.assertIn(out, log.read_text())
        self.assertIn(err, log.read_text())
        self.assertIn(f"exit={status} ", summary)
        self.assertRegex(summary, r"elapsed=[0-9.]+s")
        self.assertEqual(json.loads((self.work / "args").read_text())[0], str(ROOT))
        return result.returncode, summary, log, json.loads((self.work / "args").read_text())[1:]

    def test_filter_and_bounded_private_logs(self):
        pattern = 'Sample Tests/(one|two).*; echo $HOME'
        body = "private body" * 1000
        out = f"{EMPTY}\n{body}\nwarning: {body}\n" + (EMPTY + "\n") * 100
        err = f"src:1: warning: {body}\n✘ Test a() recorded a known issue at {body}\n" \
              f"✘ Test b() skipped: {body}\n{PASS}\n"
        code, summary, log, args = self.run_check("test", "--filter", pattern, out=out, err=err)
        self.assertEqual(args, ["test", "--package-path", "Packages/MiniMateKit", "--filter", pattern])
        self.assertEqual(code, 0)
        for item in (PASS, EMPTY, "warnings=2", "skipped=1", "known_issues=1"):
            self.assertIn(item, summary)
        self.assertNotIn("private body", summary)
        code, _, other, args = self.run_check("test", out=PASS)
        self.assertEqual(args, ["test", "--package-path", "Packages/MiniMateKit"])
        self.assertEqual(code, 0)
        self.assertNotEqual(log, other)
        self.assertIn(body, log.read_text())

    def test_no_evidence_or_zero_tests(self):
        for line in ("", "Build complete!", EMPTY, PASS.replace("12", "0"),
                     "noise " + PASS, "Test run with 10 tests"):
            with self.subTest(line=line):
                code, summary, _, _ = self.run_check("test", out=line)
                self.assertNotEqual(code, 0)
                self.assertIn("no tests", summary)

    def test_xctest_and_known_issues(self):
        for line in (EMPTY.replace("0 tests", "1 test"),
                     "✘ Test run with 1 test passed after 0.1 seconds with 1 known issue."):
            code, summary, _, _ = self.run_check("test", out=line)
            self.assertEqual(code, 0)
            self.assertIn(line, summary)
            if "known issue" in line:
                self.assertIn("known_issues=1", summary)

    def test_multiple_swiftpm_runs(self):
        lines = [PASS] * 100 + [PASS.replace("12", "0")]
        code, summary, _, _ = self.run_check("test", out="\n".join(lines))
        self.assertEqual(code, 0)
        self.assertIn("swift_tests=1200", summary)
        self.assertIn("runs=101", summary)
        self.assertIn(PASS, summary)
        self.assertIn(lines[-1], summary)

    def test_failure_preserves_status(self):
        for command in ("test", "build-ios"):
            code, summary, _, _ = self.run_check(command, err="error: private body", status=65)
            self.assertEqual(code, 65)
            self.assertNotIn("private body", summary)

    def test_unsigned_build(self):
        for options, config in (([], "Debug"), (["--configuration", "Release"], "Release")):
            code, _, _, args = self.run_check("build-ios", *options)
            self.assertEqual(code, 0)
            self.assertEqual(args, ["-project", "App/MiniMate.xcodeproj", "-scheme", "MiniMate",
                                    "-configuration", config, "-destination",
                                    "generic/platform=iOS Simulator", "build", "CODE_SIGNING_ALLOWED=NO"])

    def test_invalid_arguments(self):
        for args in ([], ["other"], ["test", "--filter"], ["test", "--filter", ""],
                     ["test", "--filter", "foo", "bar"], ["test", "--configuration", "Debug"],
                     ["build-ios", "--filter", "a"], ["build-ios", "--configuration", "Unknown"]):
            with self.subTest(args=args):
                self.run_check(*args, invalid=True)
