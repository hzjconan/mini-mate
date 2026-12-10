#!/usr/bin/env python3
"""MiniMate GitHub release automation.

Creates GitHub tags/releases only; it intentionally does not build, sign, export,
or upload installable app artifacts.
"""

from __future__ import annotations

import argparse
import re
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Iterable, Optional, Sequence, TextIO

ROOT = Path(__file__).resolve().parents[1]
TAG_RE = re.compile(r"^v(\d+)\.(\d+)\.(\d+)(?:-(alpha|beta)\.(\d+))?$")
CHANNELS = ("alpha", "beta", "stable")
MAX_NOTES_BYTES = 64 * 1024


class ReleaseError(Exception):
    """Domain/preflight error that maps to CLI exit code 2."""


class GateFailure(Exception):
    """Quality-gate or publishing failure that maps to CLI exit code 1."""


@dataclass(frozen=True)
class ReleasePlan:
    channel: str
    base_version: tuple[int, int, int]
    prerelease_number: Optional[int]
    version_label: str
    tag: str
    previous_tag: Optional[str]
    target_commit: str
    is_prerelease: bool


@dataclass(frozen=True)
class CommandResult:
    args: Sequence[str]
    returncode: int
    stdout: str
    stderr: str


class SubprocessRunner:
    """Small injectable command runner. Never invokes a shell."""

    def run(self, args: Sequence[str], cwd: Optional[Path] = None) -> CommandResult:
        try:
            completed = subprocess.run(
                list(args),
                cwd=str(cwd) if cwd else None,
                text=True,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                check=False,
            )
        except FileNotFoundError as exc:
            return CommandResult(args=list(args), returncode=127, stdout="", stderr=str(exc))
        return CommandResult(
            args=list(args),
            returncode=completed.returncode,
            stdout=completed.stdout,
            stderr=completed.stderr,
        )


def parse_release_tag(tag: str) -> Optional[tuple[tuple[int, int, int], Optional[str], Optional[int]]]:
    match = TAG_RE.match(tag)
    if not match:
        return None
    major, minor, patch = (int(match.group(1)), int(match.group(2)), int(match.group(3)))
    stage = match.group(4)
    number = int(match.group(5)) if match.group(5) else None
    return (major, minor, patch), stage, number


def release_tag_key(tag: str) -> tuple[int, int, int, int, int]:
    parsed = parse_release_tag(tag)
    if parsed is None:
        raise ValueError(f"not a release tag: {tag}")
    version, stage, number = parsed
    # SemVer ordering: alpha < beta < stable for the same numeric version.
    stage_rank = {None: 2, "alpha": 0, "beta": 1}[stage]
    return (*version, stage_rank, number or 0)


def _valid_tags(tags: Iterable[str]) -> dict[str, tuple[tuple[int, int, int], Optional[str], Optional[int]]]:
    valid: dict[str, tuple[tuple[int, int, int], Optional[str], Optional[int]]] = {}
    for tag in tags:
        parsed = parse_release_tag(tag)
        if parsed is not None:
            valid[tag] = parsed
    return valid


def _format_version(version: tuple[int, int, int]) -> str:
    return ".".join(str(part) for part in version)


def _infer_next_base(
    latest_stable: tuple[int, int, int], stable_delta_subjects: Sequence[str]
) -> tuple[int, int, int]:
    breaking_re = re.compile(r"^[A-Za-z]+(?:\([^)]*\))?!:")
    feat_re = re.compile(r"^feat(?:\([^)]*\))?:")
    breaking = any(
        breaking_re.match(message) or "BREAKING CHANGE:" in message
        for message in stable_delta_subjects
    )
    if breaking:
        return (latest_stable[0] + 1, 0, 0)
    if any(feat_re.match(message) for message in stable_delta_subjects):
        return (latest_stable[0], latest_stable[1] + 1, 0)
    return (latest_stable[0], latest_stable[1], latest_stable[2] + 1)


def ensure_candidate_tag_available(tag: str, tags: Sequence[str]) -> None:
    if tag in set(tags):
        raise ReleaseError(f"candidate tag 已存在: {tag}")


def compute_release_plan(
    channel: str,
    tags: Sequence[str],
    target_commit: str,
    delta_commits: Optional[Sequence[tuple[str, str]]] = None,
    stable_delta_subjects: Optional[Sequence[str]] = None,
) -> ReleasePlan:
    """Compute the next release plan from valid release tags.

    delta_commits is the commit list in previous_tag..HEAD order used only for
    empty-delta validation. Passing None skips that validation so callers can
    first discover previous_tag and then retrieve the real range.
    """
    if channel not in CHANNELS:
        raise ReleaseError(f"未知 release channel: {channel}")

    valid = _valid_tags(tags)
    stable_entries = [
        (tag, parsed[0]) for tag, parsed in valid.items() if parsed[1] is None
    ]
    latest_stable_entry = max(stable_entries, key=lambda item: item[1], default=None)

    if latest_stable_entry is None:
        if channel == "stable":
            base = (1, 0, 0)
        else:
            base = (0, 1, 0)
    else:
        latest_stable = latest_stable_entry[1]
        prerelease_bases = [
            parsed[0]
            for parsed in valid.values()
            if parsed[1] in ("alpha", "beta") and parsed[0] > latest_stable
        ]
        if prerelease_bases:
            base = max(prerelease_bases)
        else:
            base = _infer_next_base(latest_stable, list(stable_delta_subjects or []))

    prerelease_number: Optional[int] = None
    if channel in ("alpha", "beta"):
        existing_numbers = [
            parsed[2] or 0
            for parsed in valid.values()
            if parsed[0] == base and parsed[1] == channel
        ]
        prerelease_number = (max(existing_numbers) + 1) if existing_numbers else 1
        version_label = f"{_format_version(base)}-{channel}.{prerelease_number}"
    else:
        version_label = _format_version(base)

    tag = f"v{version_label}"
    ensure_candidate_tag_available(tag, tags)

    candidate_key = release_tag_key(tag)
    lower_tags = [existing for existing in valid if release_tag_key(existing) < candidate_key]
    previous_tag = max(lower_tags, key=release_tag_key, default=None)

    if previous_tag is not None and delta_commits is not None and len(delta_commits) == 0:
        raise ReleaseError(f"{previous_tag}..HEAD 没有新变化，不能复用或覆盖 release tag")

    return ReleasePlan(
        channel=channel,
        base_version=base,
        prerelease_number=prerelease_number,
        version_label=version_label,
        tag=tag,
        previous_tag=previous_tag,
        target_commit=target_commit,
        is_prerelease=channel in ("alpha", "beta"),
    )


def assert_no_sensitive_content(text: str) -> None:
    checks = [
        (re.compile(r"-----BEGIN (?:RSA |EC |OPENSSH |PGP )?PRIVATE KEY-----"), "私钥"),
        (re.compile(r"(?<![A-Za-z0-9])(?:sk[-_][A-Za-z0-9_-]{20,}|[A-Za-z0-9_+/=.=-]{32,})(?![A-Za-z0-9])"), "疑似 token"),
        (re.compile(r"(?<![\w/.])/(?:Users|home|private|tmp|var/folders)/[^\s)\]>'\"]+"), "本机绝对路径"),
        (re.compile(r"(?:^|[^\w])\.env(?:[^\w]|$)"), ".env"),
    ]
    categories = [label for pattern, label in checks if pattern.search(text)]
    if categories:
        raise ReleaseError("release notes 或 commit delta 含敏感信息类别: " + ", ".join(categories))


def _strip_conventional_prefix(subject: str) -> str:
    return re.sub(r"^(feat|fix|perf)(?:\([^)]*\))?(?:!)?:\s*", "", subject).strip() or subject


def _detail_delta(commits: Sequence[tuple[str, str]], tag: str, previous_tag: Optional[str]) -> str:
    range_label = f"{previous_tag}..HEAD" if previous_tag else f"HEAD（首个 release，含全部历史）"
    lines = [
        f"<details><summary>这次和上次的完整变化</summary>",
        "",
        f"范围：`{range_label}`",
        "",
    ]
    lines.extend(f"- {short_sha} {subject}" for short_sha, subject in commits)
    lines.extend(["", "</details>"])
    return "\n".join(lines)


def compose_final_notes(
    notes_body: str,
    commits: Sequence[tuple[str, str]],
    tag: str,
    previous_tag: Optional[str],
) -> str:
    assert_no_sensitive_content(notes_body)
    for _, subject in commits:
        assert_no_sensitive_content(subject)
    body = notes_body.strip()
    if not body:
        raise ReleaseError("release notes 不能为空")
    return body + "\n\n" + _detail_delta(commits, tag, previous_tag) + "\n"


def build_fallback_notes(
    commits: Sequence[tuple[str, str]], tag: str, previous_tag: Optional[str]
) -> str:
    features: list[str] = []
    fixes: list[str] = []
    for _, subject in commits:
        if re.match(r"^feat(?:\([^)]*\))?(?:!)?:", subject):
            features.append(_strip_conventional_prefix(subject))
        elif re.match(r"^fix(?:\([^)]*\))?(?:!)?:", subject):
            fixes.append(_strip_conventional_prefix(subject))
        elif re.match(r"^perf(?:\([^)]*\))?(?:!)?:", subject):
            fixes.append("体验优化：" + _strip_conventional_prefix(subject))

    lines = [
        "小瓜又长大了一点点。这版摘要是根据提交标题自动整理的，完整变化放在下面给你看。",
        "",
        "## 新学会的小事",
        "",
    ]
    if features:
        lines.extend(f"- {item}" for item in features[:5])
    else:
        lines.append("这次主要是把已有体验修稳了一点。")
    if fixes:
        lines.extend(["", "## 修好的小地方", ""])
        lines.extend(f"- {item}" for item in fixes[:5])
    lines.extend(["", _detail_delta(commits, tag, previous_tag)])
    notes = "\n".join(lines) + "\n"
    assert_no_sensitive_content(notes)
    return notes


def build_gh_release_command(plan: ReleasePlan, notes_path: Path, repo: str) -> list[str]:
    command = [
        "gh",
        "release",
        "create",
        plan.tag,
        "--repo",
        repo,
        "--target",
        plan.target_commit,
        "--title",
        f"MiniMate {plan.version_label}",
        "--notes-file",
        str(notes_path),
    ]
    if plan.is_prerelease:
        command.extend(["--prerelease", "--latest=false"])
    else:
        command.append("--latest=true")
    return command


def _run(runner: SubprocessRunner, args: Sequence[str], cwd: Optional[Path] = None) -> CommandResult:
    return runner.run(list(args), cwd=cwd)


def _require_success(result: CommandResult, stage: str) -> str:
    if result.returncode != 0:
        detail = (result.stderr or result.stdout).strip().splitlines()
        suffix = f": {detail[-1]}" if detail else ""
        raise ReleaseError(f"{stage} 失败{suffix}")
    return result.stdout


def _git_stdout(runner: SubprocessRunner, args: Sequence[str], stage: str) -> str:
    return _require_success(_run(runner, ["git", *args], cwd=ROOT), stage).strip()


def _git_log_commits(runner: SubprocessRunner, revision_range: str) -> list[tuple[str, str]]:
    output = _git_stdout(
        runner,
        ["log", "--format=%h%x00%s", revision_range],
        "读取 commit delta",
    )
    commits: list[tuple[str, str]] = []
    for line in output.splitlines():
        if "\x00" in line:
            short_sha, subject = line.split("\x00", 1)
            commits.append((short_sha.strip(), subject.strip()))
    return commits


def _git_stable_messages(runner: SubprocessRunner, latest_stable: Optional[str]) -> list[str]:
    if latest_stable is None:
        return []
    output = _git_stdout(
        runner,
        ["log", "--format=%B%x1e", f"{latest_stable}..HEAD"],
        "读取 stable delta",
    )
    return [part.strip() for part in output.split("\x1e") if part.strip()]


def latest_stable_tag(tags: Sequence[str]) -> Optional[str]:
    valid = _valid_tags(tags)
    stables = [tag for tag, parsed in valid.items() if parsed[1] is None]
    return max(stables, key=release_tag_key, default=None)


def build_plan_from_git(
    runner: SubprocessRunner, channel: str
) -> tuple[ReleasePlan, list[tuple[str, str]], list[str], list[str]]:
    inside = _git_stdout(runner, ["rev-parse", "--is-inside-work-tree"], "检查 git worktree")
    if inside != "true":
        raise ReleaseError("当前目录不在 git worktree 内")
    target_commit = _git_stdout(runner, ["rev-parse", "HEAD"], "读取 HEAD")
    tags_output = _git_stdout(runner, ["tag", "--list"], "读取本地 tags")
    tags = [line.strip() for line in tags_output.splitlines() if line.strip()]
    stable_messages = _git_stable_messages(runner, latest_stable_tag(tags))
    plan = compute_release_plan(
        channel=channel,
        tags=tags,
        target_commit=target_commit,
        delta_commits=None,
        stable_delta_subjects=stable_messages,
    )
    revision_range = f"{plan.previous_tag}..HEAD" if plan.previous_tag else "HEAD"
    commits = _git_log_commits(runner, revision_range)
    if plan.previous_tag and not commits:
        raise ReleaseError(f"{plan.previous_tag}..HEAD 没有新变化，不能复用或覆盖 release tag")
    return plan, commits, stable_messages, tags


def parse_github_remote(remote: str) -> Optional[str]:
    patterns = [
        r"^https://github\.com/([^/\s]+/[^/\s]+?)(?:\.git)?/?$",
        r"^git@github\.com:([^/\s]+/[^/\s]+?)(?:\.git)?$",
        r"^ssh://git@github\.com/([^/\s]+/[^/\s]+?)(?:\.git)?/?$",
    ]
    for pattern in patterns:
        match = re.match(pattern, remote.strip())
        if match:
            return match.group(1)
    return None


def validate_notes_file(path_text: str) -> str:
    path = Path(path_text).expanduser()
    if path.name.startswith(".env"):
        raise ReleaseError("notes 文件不得读取 .env*")
    try:
        data = path.read_bytes()
    except OSError as exc:
        raise ReleaseError(f"无法读取 notes 文件: {exc}") from exc
    if not data:
        raise ReleaseError("notes 文件不能为空")
    if len(data) > MAX_NOTES_BYTES:
        raise ReleaseError("notes 文件超过 64 KiB 限制")
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise ReleaseError("notes 文件必须是 UTF-8") from exc
    if not text.strip():
        raise ReleaseError("notes 文件不能为空")
    assert_no_sensitive_content(text)
    return text


def preflight_repository_state(runner: SubprocessRunner) -> str:
    remote = _git_stdout(runner, ["remote", "get-url", "origin"], "解析 GitHub remote")
    repo = parse_github_remote(remote)
    if not repo:
        raise ReleaseError("origin remote 不是可解析的 GitHub owner/repo")

    branch = _git_stdout(runner, ["symbolic-ref", "--short", "HEAD"], "检查当前分支")
    if branch != "main":
        raise ReleaseError(f"普通发布必须从 main 分支发起，当前分支是 {branch}")

    status = _git_stdout(runner, ["status", "--porcelain"], "检查工作树")
    if status:
        raise ReleaseError("普通发布要求 git 工作树干净；请先提交/清理或改用 --dry-run")

    _require_success(_run(runner, ["git", "fetch", "origin", "--tags"], cwd=ROOT), "git fetch origin --tags")
    head = _git_stdout(runner, ["rev-parse", "HEAD"], "读取 HEAD")
    origin_main = _git_stdout(runner, ["rev-parse", "origin/main"], "读取 origin/main")
    if head != origin_main:
        raise ReleaseError("HEAD 必须等于 origin/main；请先推送或同步后再发布")

    _require_success(_run(runner, ["gh", "auth", "status"], cwd=ROOT), "gh auth status")
    _require_success(_run(runner, ["xcodebuild", "-version"], cwd=ROOT), "xcodebuild -version")
    return repo


def preflight_candidate_tag(
    runner: SubprocessRunner, plan: ReleasePlan, local_tags: Sequence[str], repo: str
) -> None:
    if plan.tag in local_tags:
        raise ReleaseError(f"candidate tag 已存在于本地: {plan.tag}")
    remote_tag = _run(
        runner,
        ["git", "ls-remote", "--tags", "origin", f"refs/tags/{plan.tag}"],
        cwd=ROOT,
    )
    _require_success(remote_tag, "检查远端 tag 冲突")
    if remote_tag.stdout.strip():
        raise ReleaseError(f"candidate tag 已存在于远端: {plan.tag}")

    release_view = _run(runner, ["gh", "release", "view", plan.tag, "--repo", repo], cwd=ROOT)
    if release_view.returncode == 0:
        raise ReleaseError(f"GitHub release 已存在: {plan.tag}")
    combined = (release_view.stderr + release_view.stdout).lower()
    if "not found" not in combined:
        detail = (release_view.stderr or release_view.stdout).strip().splitlines()
        suffix = f": {detail[-1]}" if detail else ""
        raise ReleaseError(f"检查 GitHub release 冲突失败{suffix}")


QUALITY_GATES: tuple[tuple[str, list[str], Optional[Path]], ...] = (
    (
        "release 工具单元测试",
        ["python3", "-m", "unittest", "discover", "-s", "scripts/tests", "-v"],
        ROOT,
    ),
    (
        "Swift 纯逻辑全量单测",
        ["swift", "test"],
        ROOT / "Packages" / "MiniMateKit",
    ),
    (
        "App 模拟器无签名编译",
        [
            "xcodebuild",
            "-project",
            "App/MiniMate.xcodeproj",
            "-scheme",
            "MiniMate",
            "-destination",
            "generic/platform=iOS Simulator",
            "build",
            "CODE_SIGNING_ALLOWED=NO",
        ],
        ROOT,
    ),
)


def run_quality_gates(runner: SubprocessRunner, out: TextIO) -> None:
    for name, command, cwd in QUALITY_GATES:
        print(f"[gate] {name}...", file=out)
        result = _run(runner, command, cwd=cwd)
        if result.returncode != 0:
            detail = (result.stderr or result.stdout).strip().splitlines()
            suffix = f": {detail[-1]}" if detail else ""
            raise GateFailure(f"质量门禁失败（{name}）{suffix}")
        print(f"[gate] {name} 通过", file=out)


def _print_plan(
    plan: ReleasePlan,
    commits: Sequence[tuple[str, str]],
    notes_path: Path,
    repo: str,
    out: TextIO,
) -> None:
    print("release dry-run 计划（无副作用）", file=out)
    print(f"channel: {plan.channel}", file=out)
    print(f"candidate tag: {plan.tag}", file=out)
    print(f"previous tag: {plan.previous_tag or '(首个 release)'}", file=out)
    print(f"target commit: {plan.target_commit}", file=out)
    print(f"delta commits: {len(commits)}", file=out)
    print("将执行的质量门禁:", file=out)
    for name, command, cwd in QUALITY_GATES:
        print(f"- {name}: {' '.join(command)}", file=out)
    print("将执行的发布命令:", file=out)
    print(" ".join(build_gh_release_command(plan, notes_path, repo)), file=out)


def main(
    argv: Optional[Sequence[str]] = None,
    out: TextIO = sys.stdout,
    err: TextIO = sys.stderr,
    runner: Optional[SubprocessRunner] = None,
) -> int:
    parser = argparse.ArgumentParser(description="Create a MiniMate GitHub release/tag without binary artifacts.")
    parser.add_argument("channel", choices=CHANNELS)
    parser.add_argument("--notes-file", help="UTF-8 Markdown persona notes, <= 64 KiB")
    parser.add_argument("--dry-run", action="store_true", help="print the local release plan without network publishing or gates")
    args = parser.parse_args(argv)

    runner = runner or SubprocessRunner()
    try:
        if not args.dry_run:
            repo = preflight_repository_state(runner)
        else:
            remote = _git_stdout(runner, ["remote", "get-url", "origin"], "解析 GitHub remote")
            repo = parse_github_remote(remote)
            if not repo:
                raise ReleaseError("origin remote 不是可解析的 GitHub owner/repo")
        plan, commits, _, local_tags = build_plan_from_git(runner, args.channel)
        for _, subject in commits:
            assert_no_sensitive_content(subject)

        if args.notes_file:
            notes_body = validate_notes_file(args.notes_file)
            final_notes = compose_final_notes(notes_body, commits, plan.tag, plan.previous_tag)
        else:
            final_notes = build_fallback_notes(commits, plan.tag, plan.previous_tag)
        assert_no_sensitive_content(final_notes)

        final_notes_path = ROOT / ".build" / "release" / f"{plan.tag}-notes.md"
        if args.dry_run:
            _print_plan(plan, commits, final_notes_path, repo, out)
            return 0

        preflight_candidate_tag(runner, plan, local_tags, repo)
        run_quality_gates(runner, out)

        final_notes_path.parent.mkdir(parents=True, exist_ok=True)
        final_notes_path.write_text(final_notes, encoding="utf-8")
        command = build_gh_release_command(plan, final_notes_path, repo)
        result = _run(runner, command, cwd=ROOT)
        if result.returncode != 0:
            detail = (result.stderr or result.stdout).strip().splitlines()
            suffix = f": {detail[-1]}" if detail else ""
            raise GateFailure(
                "GitHub release 创建失败"
                + suffix
                + "；请手工检查远端状态，脚本不会自动删除半成品或自动重试"
            )

        fetch_result = _run(runner, ["git", "fetch", "origin", "--tags"], cwd=ROOT)
        if fetch_result.returncode != 0:
            print("警告：release 已创建，但同步本地 tags 失败；请手工运行 git fetch origin --tags", file=err)
        print(f"release created: {plan.tag}", file=out)
        release_url = result.stdout.strip().splitlines()
        if release_url:
            print(release_url[-1], file=out)
        return 0
    except ReleaseError as exc:
        print(f"preflight/domain 失败：{exc}", file=err)
        print("下一步：修正上述问题后重跑；脚本不会覆盖或重用既有 tag。", file=err)
        return 2
    except GateFailure as exc:
        print(str(exc), file=err)
        print("下一步：质量门禁失败时先修复测试/编译；GitHub 发布失败时先手工检查远端半成品，确认 candidate tag 状态后再处理。", file=err)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
