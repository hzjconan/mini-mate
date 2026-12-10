#!/usr/bin/env python3
"""Unit tests for scripts/release.py pure release logic."""

import io
import importlib.util
import sys
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("minimate_release", ROOT / "scripts" / "release.py")
release = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = release
SPEC.loader.exec_module(release)


class ReleasePlanTests(unittest.TestCase):
    def plan(self, channel, tags, commits=None, stable_subjects=None):
        if commits is None:
            commits = [("abcdef1", "feat: existing change")]
        return release.compute_release_plan(
            channel=channel,
            tags=tags,
            target_commit="abcdef1234567890",
            delta_commits=commits,
            stable_delta_subjects=stable_subjects if stable_subjects is not None else [s for _, s in commits],
        )

    def test_first_alpha_without_tags(self):
        plan = self.plan("alpha", [])
        self.assertEqual(plan.base_version, (0, 1, 0))
        self.assertEqual(plan.tag, "v0.1.0-alpha.1")
        self.assertIsNone(plan.previous_tag)
        self.assertEqual(plan.version_label, "0.1.0-alpha.1")
        self.assertTrue(plan.is_prerelease)

    def test_second_alpha_increments_and_previous_is_alpha1(self):
        plan = self.plan("alpha", ["v0.1.0-alpha.1"])
        self.assertEqual(plan.tag, "v0.1.0-alpha.2")
        self.assertEqual(plan.previous_tag, "v0.1.0-alpha.1")
        self.assertEqual(plan.prerelease_number, 2)

    def test_first_beta_and_first_stable_promotion(self):
        beta = self.plan("beta", ["v0.1.0-alpha.1", "v0.1.0-alpha.2"])
        self.assertEqual(beta.tag, "v0.1.0-beta.1")
        self.assertEqual(beta.previous_tag, "v0.1.0-alpha.2")

        stable = self.plan("stable", ["v0.1.0-alpha.2", "v0.1.0-beta.1"])
        self.assertEqual(stable.base_version, (1, 0, 0))
        self.assertEqual(stable.tag, "v1.0.0")
        self.assertFalse(stable.is_prerelease)
        self.assertEqual(stable.previous_tag, "v0.1.0-beta.1")

    def test_semver_ordering_prerelease_precedes_stable_and_beta_after_alpha(self):
        tags = ["v0.1.0-alpha.9", "v0.1.0-beta.1", "v0.1.0", "v0.1.0-alpha.10"]
        ordered = sorted(tags, key=release.release_tag_key)
        self.assertEqual(
            ordered,
            ["v0.1.0-alpha.9", "v0.1.0-alpha.10", "v0.1.0-beta.1", "v0.1.0"],
        )
        self.assertIsNone(release.parse_release_tag("release-1.0"))

    def test_stable_delta_inference_minor_patch_major(self):
        minor = self.plan(
            "stable",
            ["v1.0.0"],
            stable_subjects=["fix: one", "feat(camera): add capture"],
        )
        self.assertEqual(minor.base_version, (1, 1, 0))
        self.assertEqual(minor.tag, "v1.1.0")

        patch = self.plan(
            "stable",
            ["v1.0.0"],
            stable_subjects=["fix: one", "docs: two"],
        )
        self.assertEqual(patch.base_version, (1, 0, 1))

        major = self.plan(
            "stable",
            ["v1.0.0"],
            stable_subjects=["feat!: redesign", "fix: one"],
        )
        self.assertEqual(major.base_version, (2, 0, 0))

        major_footer = self.plan(
            "alpha",
            ["v1.0.0"],
            stable_subjects=["fix: one\n\nBREAKING CHANGE: storage format"],
        )
        self.assertEqual(major_footer.tag, "v2.0.0-alpha.1")

    def test_existing_higher_prerelease_base_is_used_and_stable_promotes_it(self):
        tags = ["v1.0.0", "v1.1.0-beta.2"]
        beta = self.plan("beta", tags, stable_subjects=[])
        self.assertEqual(beta.tag, "v1.1.0-beta.3")
        stable = self.plan("stable", tags, stable_subjects=[])
        self.assertEqual(stable.tag, "v1.1.0")
        self.assertEqual(stable.previous_tag, "v1.1.0-beta.2")

    def test_candidate_tag_conflict_is_domain_error(self):
        with self.assertRaisesRegex(release.ReleaseError, "candidate tag 已存在"):
            release.ensure_candidate_tag_available("v0.1.0-alpha.1", ["v0.1.0-alpha.1"])

    def test_empty_commit_range_is_domain_error(self):
        with self.assertRaisesRegex(release.ReleaseError, "没有新变化"):
            self.plan("beta", ["v0.1.0-alpha.1"], commits=[])

    def test_domain_error_maps_to_cli_exit_2(self):
        err = io.StringIO()
        with mock.patch.object(release, "build_plan_from_git", side_effect=release.ReleaseError("tag conflict")):
            code = release.main(["alpha", "--dry-run"], out=io.StringIO(), err=err)
        self.assertEqual(code, 2)
        self.assertIn("tag conflict", err.getvalue())


    def test_dry_run_cli_prints_explicit_repo_without_network_or_gates(self):
        calls = []

        class FakeRunner:
            def run(self, args, cwd=None):
                calls.append(list(args))
                mapping = {
                    ("git", "remote", "get-url", "origin"): "https://github.com/hzjconan/mini-mate.git\n",
                    ("git", "rev-parse", "--is-inside-work-tree"): "true\n",
                    ("git", "rev-parse", "HEAD"): "abcdef1234567890\n",
                    ("git", "tag", "--list"): "\n",
                    ("git", "log", "--format=%h%x00%s", "HEAD"): "abcdef1\x00feat: existing change\n",
                }
                key = tuple(args)
                if key in mapping:
                    return release.CommandResult(args=args, returncode=0, stdout=mapping[key], stderr="")
                raise AssertionError(f"unexpected command: {args}")

        out = io.StringIO()
        code = release.main(["alpha", "--dry-run"], out=out, err=io.StringIO(), runner=FakeRunner())
        self.assertEqual(code, 0)
        text = out.getvalue()
        self.assertIn("candidate tag: v0.1.0-alpha.1", text)
        self.assertIn("--repo hzjconan/mini-mate", text)
        self.assertFalse(any(call[:2] == ["git", "fetch"] for call in calls))
        self.assertFalse(any(call[:2] == ["gh", "release"] for call in calls))


class NotesTests(unittest.TestCase):
    def test_fallback_notes_classification_caps_and_disclosure(self):
        commits = [(f"{i:07x}", subject) for i, subject in enumerate([
            "feat: newest", "feat: newer", "feat: middle", "feat: older", "feat: oldest-in-cap", "feat: outside-cap",
            "fix: one", "fix: two", "perf: faster", "docs: documentation",
        ], start=1)]
        notes = release.build_fallback_notes(commits, "v0.1.0-alpha.1", None)
        self.assertIn("这版摘要是根据提交标题自动整理的", notes)
        feature_section = notes.split("## 新学会的小事", 1)[1].split("## 修好的小地方", 1)[0]
        self.assertEqual(feature_section.count("\n- "), 5)
        self.assertIn("newest", feature_section)
        self.assertNotIn("outside-cap", feature_section)
        self.assertIn("## 修好的小地方", notes)
        self.assertIn("faster", notes)
        self.assertIn("<details><summary>这次和上次的完整变化</summary>", notes)
        self.assertIn("docs: documentation", notes)

    def test_fallback_notes_without_features_or_fixes(self):
        notes = release.build_fallback_notes([("abcdef1", "docs: documentation")], "v0.1.0-alpha.1", None)
        self.assertIn("这次主要是把已有体验修稳了一点。", notes)
        self.assertNotIn("## 修好的小地方", notes)

    def test_sensitive_information_is_rejected_by_category(self):
        cases = [
            ("-----BEGIN PRIVATE KEY-----\nabc", "私钥"),
            ("token = sk_test_1234567890abcdef1234567890abcdef", "疑似 token"),
            ("aws example wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY", "疑似 token"),
            ("jwt eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJVadQssw5c", "疑似 token"),
            ("see /Users/alice/private/file.txt", "本机绝对路径"),
            ("SECRET_VALUE=abc in .env", ".env"),
        ]
        for text, category in cases:
            with self.subTest(category=category):
                with self.assertRaisesRegex(release.ReleaseError, category):
                    release.assert_no_sensitive_content(text)

    def test_compose_custom_notes_appends_complete_delta(self):
        final = release.compose_final_notes("# 小瓜来了\n\n## 新学会的小事\n\n- 能更稳地陪你说话", [("abcdef1", "fix: one")], "v0.1.0-alpha.1", None)
        self.assertTrue(final.startswith("# 小瓜来了"))
        self.assertIn("<details><summary>这次和上次的完整变化</summary>", final)
        self.assertIn("- abcdef1 fix: one", final)

    def test_notes_file_never_reads_env_path(self):
        with self.assertRaisesRegex(release.ReleaseError, "\\.env"):
            release.validate_notes_file(".env.release-test")


class PreflightCommandTests(unittest.TestCase):
    def test_release_view_uses_explicit_origin_repo(self):
        calls = []

        class FakeRunner:
            def run(self, args, cwd=None):
                calls.append(list(args))
                if args[:3] == ["git", "ls-remote", "--tags"]:
                    return release.CommandResult(args=args, returncode=0, stdout="", stderr="")
                if args[:3] == ["gh", "release", "view"]:
                    return release.CommandResult(args=args, returncode=1, stdout="", stderr="release not found")
                raise AssertionError(f"unexpected command: {args}")

        plan = release.ReleasePlan(
            channel="alpha",
            base_version=(0, 1, 0),
            prerelease_number=1,
            version_label="0.1.0-alpha.1",
            tag="v0.1.0-alpha.1",
            previous_tag=None,
            target_commit="abcdef1234567890",
            is_prerelease=True,
        )
        release.preflight_candidate_tag(FakeRunner(), plan, [], "hzjconan/mini-mate")
        gh_call = next(call for call in calls if call[:3] == ["gh", "release", "view"])
        self.assertIn("--repo", gh_call)
        self.assertEqual(gh_call[gh_call.index("--repo") + 1], "hzjconan/mini-mate")


class GitHubCommandTests(unittest.TestCase):
    def command(self, channel):
        plan = release.ReleasePlan(
            channel=channel,
            base_version=(0, 1, 0),
            prerelease_number=1 if channel != "stable" else None,
            version_label="0.1.0-alpha.1" if channel != "stable" else "1.0.0",
            tag="v0.1.0-alpha.1" if channel != "stable" else "v1.0.0",
            previous_tag=None,
            target_commit="abcdef1234567890",
            is_prerelease=channel != "stable",
        )
        return release.build_gh_release_command(plan, Path("/tmp/final-notes.md"), "hzjconan/mini-mate")

    def test_alpha_and_beta_commands_are_prerelease_not_latest(self):
        for channel in ("alpha", "beta"):
            cmd = self.command(channel)
            self.assertIn("--prerelease", cmd)
            self.assertIn("--latest=false", cmd)
            self.assertNotIn("--latest=true", cmd)
            self.assertNotIn(".ipa", " ".join(cmd))
            self.assertIn("--repo", cmd)
            self.assertEqual(cmd[cmd.index("--repo") + 1], "hzjconan/mini-mate")

    def test_stable_command_is_latest(self):
        cmd = self.command("stable")
        self.assertIn("--latest=true", cmd)
        self.assertNotIn("--prerelease", cmd)
        self.assertEqual(cmd[:3], ["gh", "release", "create"])
        self.assertIn("--target", cmd)
        self.assertIn("--notes-file", cmd)
        self.assertIn("--repo", cmd)
        self.assertEqual(cmd[cmd.index("--repo") + 1], "hzjconan/mini-mate")


if __name__ == "__main__":
    unittest.main()
