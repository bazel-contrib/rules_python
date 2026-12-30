#!/usr/bin/env python3
r"""Triggers, waits for, and downloads release artifacts via Buildkite's `bk` CLI.

Used by `.github/workflows/release_build_artifacts.yaml` to build platform
release binaries on the `bazel-contrib/rules-python` Buildkite pipeline, wait
for completion, and fetch checksum-verified binaries back into GitHub Actions.

Reads the Buildkite API token exclusively from the `BUILDKITE_API_TOKEN`
environment variable (requiring `write_builds`, `read_builds`, and
`read_artifacts` scopes) and passes it to `bk` via the environment. Uses only
the Python standard library.

Usage:
    dev/buildkite/release_build.py trigger --ref=2.6.0 --commit=<sha>
    dev/buildkite/release_build.py wait --build-number=123
    dev/buildkite/release_build.py download --build-number=123 \
        --output-dir=release-artifacts
"""

from __future__ import annotations

import argparse
import asyncio
import hashlib
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import traceback
from pathlib import Path

import pipeline as bk_pipeline

_BUILDKITE_ORG = "bazel-contrib"
_BUILDKITE_PIPELINE = "rules-python"
_TOKEN_ENV = "BUILDKITE_API_TOKEN"
_ORG_ENV = "BUILDKITE_ORGANIZATION_SLUG"

# LINT.IfChange(release_artifacts_dir)
# Trailing slash is significant: Buildkite artifact paths use `release-artifacts/<name>`.
_ARTIFACTS_PREFIX = "release-artifacts/"
# LINT.ThenChange(
#   //dev/buildkite/build_release_artifact.sh:release_artifacts_dir,
#   //dev/buildkite/verify_release_artifacts.sh:release_artifacts_dir,
# )

_COMMIT_SHA_RE = re.compile(r"^[0-9a-fA-F]{40}$")
_UUID_RE = re.compile(
    r"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"
)
_SAFE_FILENAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._+-]{0,254}$")
_HEX_SHA1_RE = re.compile(r"^[0-9a-fA-F]{40}$")
_LINE_BREAK_RE = re.compile(r"[\r\n]+")
# Strip all C0/C1 control characters except LF (`\x0a`) for multi-line stderr logs.
_MULTILINE_CONTROL_CHARS_RE = re.compile(r"[\x00-\x09\x0b-\x1f\x7f-\x9f]")

_FAILED_JOB_STATES = frozenset(
    {
        # keep-sorted start
        "blocked",
        "broken",
        "canceled",
        "expired",
        "failed",
        "timed_out",
        # keep-sorted end
    }
)

# LINT.IfChange(release_build_timeout_budget)
# Per-command timeout (<= 60s) for `bk` metadata calls (`build create`,
# `build view`, `artifacts list`) and single-binary `artifacts download` calls
# (~5-15 MiB `shrubbery` executables).
_BK_COMMAND_TIMEOUT_SECONDS = 60.0
# Cap concurrent `bk artifacts download` subprocesses so all 11 platform
# binaries finish in ~2 waves without saturating Buildkite API rate limits.
_MAX_CONCURRENT_DOWNLOADS = 6
# Seconds between Buildkite status polls inside `bk build watch`.
_DEFAULT_POLL_INTERVAL_SECONDS = 15
# Covers Buildkite's 30m build + 30m sequential `verify-artifacts` budget (60m)
# plus 10m hosted-queue wait.
_DEFAULT_WAIT_TIMEOUT_SECONDS = 4200
# Grace period past `bk build watch --timeout` so `bk` exits cleanly before
# Python terminates the subprocess.
_WATCH_TIMEOUT_GRACE_SECONDS = 60
# LINT.ThenChange(
#   //.github/workflows/release_build_artifacts.yaml:release_build_timeout_budget,
#   //dev/buildkite/pipeline.py:buildkite_setup_timeout_budget,
# )

# Exit status returned by `bk build watch` when a build finishes in a non-passed state.
_BK_WATCH_BUILD_FAILED_EXIT = 13
_CHUNK_SIZE = 65536


def _build_parser() -> argparse.ArgumentParser:
    """Builds the CLI argument parser for `trigger`, `wait`, and `download`."""
    parser = argparse.ArgumentParser(description=__doc__)
    subparsers = parser.add_subparsers(dest="command", required=True)

    def add_common_flags(sub: argparse.ArgumentParser) -> None:
        sub.add_argument(
            "--bk-bin",
            type=_parse_bk_bin,
            default=Path("bk"),
            help="Path or executable name for the Buildkite `bk` CLI (default: bk).",
        )
        sub.add_argument(
            "--warn-on-error",
            action="store_true",
            help="Log a GitHub Actions warning and exit 0 on Buildkite errors.",
        )

    trigger_parser = subparsers.add_parser(
        "trigger", help="Start a stamped release build on Buildkite."
    )
    add_common_flags(trigger_parser)
    trigger_parser.add_argument(
        "--ref",
        required=True,
        help="Release tag/ref passed as Buildkite branch and RULES_PYTHON_RELEASE_REF.",
    )
    trigger_parser.add_argument(
        "--commit",
        required=True,
        help="Full 40-character Git commit SHA to build.",
    )

    wait_parser = subparsers.add_parser(
        "wait", help="Wait for a Buildkite release build to finish."
    )
    add_common_flags(wait_parser)
    wait_parser.add_argument(
        "--build-number",
        required=True,
        type=int,
        help="Buildkite build number to wait for.",
    )
    wait_parser.add_argument(
        "--poll-interval",
        type=int,
        default=_DEFAULT_POLL_INTERVAL_SECONDS,
        help=(
            "Seconds between Buildkite status polls "
            f"(default: {_DEFAULT_POLL_INTERVAL_SECONDS})."
        ),
    )
    wait_parser.add_argument(
        "--timeout",
        type=int,
        default=_DEFAULT_WAIT_TIMEOUT_SECONDS,
        help=(
            "Maximum seconds to wait for the build "
            f"(default: {_DEFAULT_WAIT_TIMEOUT_SECONDS})."
        ),
    )

    download_parser = subparsers.add_parser(
        "download",
        help="Download and verify release artifacts from passed jobs of a finished build.",
    )
    add_common_flags(download_parser)
    download_parser.add_argument(
        "--build-number",
        required=True,
        type=int,
        help="Buildkite build number to download artifacts from.",
    )
    download_parser.add_argument(
        "--output-dir",
        type=Path,
        required=True,
        help=(
            "Destination directory (absolute or CWD-relative) for verified artifacts."
        ),
    )
    return parser


def _sanitize_single_line(value: object) -> str:
    """Flattens line breaks to spaces and strips control chars for GHA lines."""
    collapsed = _LINE_BREAK_RE.sub(" ", str(value))
    return bk_pipeline.sanitize_log_value(collapsed).strip()


def _sanitize_multiline(value: object) -> str:
    """Strips control characters except LF so multi-line stderr stays safe."""
    return _MULTILINE_CONTROL_CHARS_RE.sub("", str(value))


def _log(message: str) -> None:
    """Writes a line-flushed progress message so GHA logs stay ordered."""
    print(message, flush=True)


def _validate_commit(commit: str) -> str:
    if not _COMMIT_SHA_RE.fullmatch(commit):
        raise ValueError(
            "Invalid commit SHA (expected 40 hex chars): "
            f"{_sanitize_single_line(commit)!r}"
        )
    return commit.lower()


def _validate_build_number(build_number: int) -> int:
    if isinstance(build_number, bool) or build_number <= 0:
        raise ValueError(f"Invalid Buildkite build number: {build_number!r}")
    return build_number


def _validate_uuid(value: str, label: str) -> str:
    if not _UUID_RE.fullmatch(value):
        raise ValueError(f"Invalid Buildkite {label}: {_sanitize_single_line(value)!r}")
    return value


def _require_token() -> str:
    token = os.environ.get(_TOKEN_ENV, "").strip()
    if not token:
        raise ReleaseBuildError(
            f"Missing {_TOKEN_ENV} environment variable; cannot invoke bk."
        )
    return token


def _parse_bk_bin(value: str) -> Path:
    """Parses `--bk-bin`, preserving explicit path intent for `./bk` and relative paths."""
    if os.sep in value or (os.altsep and os.altsep in value):
        return Path(os.path.abspath(value))
    return Path(value)


def _resolve_bk_bin(bk_bin: Path) -> Path:
    if bk_bin.is_absolute() or bk_bin.parent != Path("."):
        resolved = Path(os.path.abspath(bk_bin))
        if not resolved.is_file():
            raise ReleaseBuildError(
                f"Buildkite CLI binary not found: {_sanitize_single_line(bk_bin)!r}"
            )
        return resolved
    resolved_str = shutil.which(bk_bin)
    if not resolved_str:
        raise ReleaseBuildError(
            f"Buildkite CLI {_sanitize_single_line(bk_bin)!r} not found on PATH; "
            "pass --bk-bin."
        )
    return Path(os.path.abspath(resolved_str))


def _bk_env(token: str) -> dict[str, str]:
    env = dict(os.environ)
    env[_TOKEN_ENV] = token
    env[_ORG_ENV] = _BUILDKITE_ORG
    env["BUILDKITE_NO_INPUT"] = "true"
    env["BUILDKITE_NO_PAGER"] = "true"
    return env


def _write_github_output(outputs: dict[str, str]) -> None:
    output_path = os.environ.get("GITHUB_OUTPUT", "")
    if not output_path:
        return
    with Path(output_path).open("a", encoding="utf-8") as fh:
        for key, value in outputs.items():
            fh.write(f"{key}={_sanitize_single_line(value)}\n")


def _format_bk_failure(
    subcmd: str, returncode: int, *, stdout: str, stderr: str
) -> str:
    parts = [f"bk {subcmd} exited with status {returncode}"]
    if stdout.strip():
        parts.append(
            "==================== STDOUT BEGIN ====================\n"
            f"{stdout.rstrip()}\n"
            "==================== STDOUT END ===================="
        )
    if stderr.strip():
        parts.append(
            "==================== STDERR BEGIN ====================\n"
            f"{stderr.rstrip()}\n"
            "==================== STDERR END ===================="
        )
    return "\n".join(parts)


async def _run_bk(
    bk_bin: Path,
    args: list[str],
    *,
    token: str,
    cwd: Path | None = None,
    capture_output: bool = True,
    allowed_returncodes: frozenset[int] = frozenset({0}),
    timeout: float = _BK_COMMAND_TIMEOUT_SECONDS,
) -> subprocess.CompletedProcess[str]:
    """Runs `bk` with token/org in env and raises on unexpected failures.

    Args:
        bk_bin: Path or executable name for the `bk` CLI.
        args: Arguments passed to `bk`.
        token: Buildkite API token passed via `BUILDKITE_API_TOKEN`.
        cwd: Optional working directory for `bk`.
        capture_output: Whether to capture stdout/stderr instead of streaming.
        allowed_returncodes: Process exit codes accepted without raising.
        timeout: Subprocess wall-clock timeout in seconds.

    Returns:
        Completed process result with an exit code in `allowed_returncodes`.
    """
    subcmd = " ".join(args[:2])
    resolved = _resolve_bk_bin(bk_bin)
    _log(f"Running: {shlex.join(['bk', *args])}")
    stdout_pipe = asyncio.subprocess.PIPE if capture_output else None
    stderr_pipe = asyncio.subprocess.PIPE if capture_output else None
    try:
        proc = await asyncio.create_subprocess_exec(
            resolved,
            *args,
            cwd=cwd,
            env=_bk_env(token),
            stdout=stdout_pipe,
            stderr=stderr_pipe,
        )
    except OSError as exc:
        exc.add_note(f"Failed to execute bk {subcmd}")
        raise

    try:
        raw_stdout, raw_stderr = await asyncio.wait_for(
            proc.communicate(), timeout=timeout
        )
    except asyncio.TimeoutError as exc:
        if proc.returncode is None:
            proc.kill()
            await proc.wait()
        exc.add_note(f"bk {subcmd} timed out after {int(timeout)}s")
        raise
    except BaseException:
        if proc.returncode is None:
            proc.kill()
            await proc.wait()
        raise

    returncode = proc.returncode
    assert returncode is not None  # type assert
    stdout = raw_stdout.decode("utf-8", errors="replace") if raw_stdout else ""
    stderr = raw_stderr.decode("utf-8", errors="replace") if raw_stderr else ""

    if returncode not in allowed_returncodes:
        raise ReleaseBuildError(
            _format_bk_failure(subcmd, returncode, stdout=stdout, stderr=stderr)
        )
    return subprocess.CompletedProcess(
        args=[str(resolved), *args],
        returncode=returncode,
        stdout=stdout,
        stderr=stderr,
    )


async def _run_bk_json(bk_bin: Path, args: list[str], *, token: str) -> object:
    """Runs a `bk` command and parses its JSON stdout."""
    result = await _run_bk(bk_bin, args, token=token, capture_output=True)
    try:
        return json.loads(result.stdout)
    except json.JSONDecodeError as exc:
        exc.add_note(f"bk {' '.join(args[:2])} returned invalid JSON")
        raise


def _parse_created_build(stdout: str) -> tuple[int, str]:
    pattern = re.compile(
        rf"https://buildkite\.com/{re.escape(_BUILDKITE_ORG)}/"
        rf"{re.escape(_BUILDKITE_PIPELINE)}/builds/([1-9][0-9]*)"
    )
    match = pattern.search(stdout)
    if not match:
        raise ReleaseBuildError(
            "Could not parse Buildkite build URL from `bk build create` output: "
            f"{_sanitize_single_line(stdout)!r}"
        )
    return int(match.group(1)), match.group(0)


async def trigger_build(
    *,
    bk_bin: Path,
    commit: str,
    ref: str,
    token: str,
) -> tuple[int, str]:
    """Creates a Buildkite release build via `bk build create`.

    Args:
        bk_bin: Path or executable name for the `bk` CLI.
        commit: Full 40-character Git commit SHA to build.
        ref: Release tag/ref passed as Buildkite branch and
            `RULES_PYTHON_RELEASE_REF`.
        token: Buildkite API token with `write_builds` scope.

    Returns:
        Tuple `(build_number, build_url)` parsed from `bk build create` output.
    """
    commit = _validate_commit(commit)
    ref = bk_pipeline.validate_embed_label(ref)
    build_message = f"Release artifacts for {ref}"

    _log(
        f"Triggering Buildkite build on {_BUILDKITE_ORG}/{_BUILDKITE_PIPELINE} "
        f"for ref={ref} (commit {commit})..."
    )
    result = await _run_bk(
        bk_bin,
        [
            "build",
            "create",
            # Skip interactive confirmation prompts that otherwise error under --no-input.
            "--yes",
            "--no-input",
            "--no-pager",
            f"--pipeline={_BUILDKITE_ORG}/{_BUILDKITE_PIPELINE}",
            f"--commit={commit}",
            f"--branch={ref}",
            # Release tags passed via --branch would otherwise be skipped by
            # pipeline branch filters.
            "--ignore-branch-filters",
            f"--message={build_message}",
            f"--env={bk_pipeline.RELEASE_REF_ENV}={ref}",
        ],
        token=token,
        capture_output=True,
    )
    return _parse_created_build(result.stdout)


async def _view_build(
    *, bk_bin: Path, build_number: int, token: str
) -> dict[str, object]:
    data = await _run_bk_json(
        bk_bin,
        [
            "build",
            "view",
            str(build_number),
            "--no-input",
            "--no-pager",
            f"--pipeline={_BUILDKITE_ORG}/{_BUILDKITE_PIPELINE}",
            "--output=json",
        ],
        token=token,
    )
    if not isinstance(data, dict):
        raise ReleaseBuildError("`bk build view` did not return a JSON object")
    return data


def _build_web_url(build_number: int) -> str:
    return (
        f"https://buildkite.com/{_BUILDKITE_ORG}/"
        f"{_BUILDKITE_PIPELINE}/builds/{build_number}"
    )


def _verify_artifacts_failed(build: dict[str, object]) -> bool:
    """Returns True if a non-retried `verify-artifacts` job ran and failed.

    When an upstream `build-*` step fails, Buildkite moves `verify-artifacts`
    to `waiting_failed` without running it, so artifacts from passed `build-*`
    jobs remain eligible. When all `build-*` steps pass and `verify-artifacts`
    executes and fails, no artifacts from the build are accepted.
    """
    raw_jobs = build.get("jobs")
    jobs = raw_jobs if isinstance(raw_jobs, list) else []
    for job in jobs:
        if not isinstance(job, dict):
            continue
        if job.get("type") != "script":
            continue
        if job.get("step_key") != bk_pipeline.VERIFY_ARTIFACTS_STEP_KEY:
            continue
        if job.get("retried") or job.get("soft_failed"):
            continue
        if str(job.get("state", "")) in _FAILED_JOB_STATES:
            return True
    return False


def _format_failed_jobs(build: dict[str, object]) -> str:
    failed: list[str] = []
    raw_jobs = build.get("jobs")
    jobs = raw_jobs if isinstance(raw_jobs, list) else []
    for job in jobs:
        if not isinstance(job, dict):
            continue
        if job.get("retried") or job.get("soft_failed"):
            continue
        state = str(job.get("state", ""))
        if state in _FAILED_JOB_STATES:
            name = _sanitize_single_line(
                job.get("name") or job.get("step_key") or job.get("id")
            )
            failed.append(f"{name} ({_sanitize_single_line(state)})")
    return ", ".join(failed)


def _log_job_summary(build: dict[str, object]) -> None:
    raw_jobs = build.get("jobs")
    jobs = raw_jobs if isinstance(raw_jobs, list) else []
    script_jobs: list[dict[str, object]] = []
    for job in jobs:
        if (
            isinstance(job, dict)
            and job.get("type") == "script"
            and not job.get("retried")
        ):
            script_jobs.append(job)
    if not script_jobs:
        return
    passed = sum(1 for job in script_jobs if job.get("state") == "passed")
    _log(f"Buildkite job summary ({passed}/{len(script_jobs)} passed):")
    for job in script_jobs:
        state = _sanitize_single_line(job.get("state", "unknown"))
        name = _sanitize_single_line(
            job.get("name") or job.get("step_key") or job.get("id")
        )
        _log(f"  [{state}] {name}")


async def wait_for_build(
    *,
    bk_bin: Path,
    build_number: int,
    token: str,
    poll_interval: int = _DEFAULT_POLL_INTERVAL_SECONDS,
    timeout: int = _DEFAULT_WAIT_TIMEOUT_SECONDS,
) -> dict[str, object]:
    """Watches a Buildkite build via `bk build watch` and confirms it passed.

    Args:
        bk_bin: Path or executable name for the `bk` CLI.
        build_number: Buildkite build number to watch.
        token: Buildkite API token with `read_builds` scope.
        poll_interval: Seconds between Buildkite status polls.
        timeout: Maximum seconds to wait for the build.

    Returns:
        Build JSON dictionary from `bk build view --output=json` when passed.

    Raises:
        BuildCompletedFailedError: If the build ran to completion in `failed`
            without `verify-artifacts` failing.
        ReleaseBuildError: If the build ended in another non-passed state,
            `verify-artifacts` failed, or `bk` exited unexpectedly.
    """
    build_number = _validate_build_number(build_number)
    if poll_interval < 1:
        raise ValueError("--poll-interval must be at least 1 second")
    if timeout <= 0:
        raise ValueError("--timeout must be positive")

    _log(
        f"Waiting for Buildkite build #{build_number} on "
        f"{_BUILDKITE_ORG}/{_BUILDKITE_PIPELINE} "
        f"(poll interval: {poll_interval}s, timeout: {timeout}s)..."
    )
    # Stream `bk build watch` progress directly to the workflow log. When a
    # build finishes in a non-passed state, `bk build watch` exits 13; inspect
    # the final build via `bk build view` so callers can distinguish a
    # completed `failed` build (which may still have passed jobs' artifacts)
    # from canceled/blocked/transport errors.
    watch_res = await _run_bk(
        bk_bin,
        [
            "build",
            "watch",
            str(build_number),
            "--no-input",
            "--no-pager",
            f"--pipeline={_BUILDKITE_ORG}/{_BUILDKITE_PIPELINE}",
            f"--interval={poll_interval}",
            f"--timeout={timeout}s",
        ],
        token=token,
        capture_output=False,
        allowed_returncodes=frozenset({0, _BK_WATCH_BUILD_FAILED_EXIT}),
        timeout=timeout + _WATCH_TIMEOUT_GRACE_SECONDS,
    )

    _log(
        f"bk build watch finished (exit {watch_res.returncode}); "
        f"fetching final status for build #{build_number}..."
    )

    # `bk build watch` exits 0 when a build pauses on a block step and exits 13
    # for non-passed terminal states; confirm the exact build state.
    build = await _view_build(bk_bin=bk_bin, build_number=build_number, token=token)
    _log_job_summary(build)
    state = str(build.get("state", ""))
    if state != "passed":
        details = _format_failed_jobs(build)
        web_url = _build_web_url(build_number)
        jobs_part = f"; failed jobs: {details}" if details else ""
        msg = (
            f"Buildkite build #{build_number} ended in state "
            f"{_sanitize_single_line(state)!r} ({web_url}){jobs_part}"
        )
        if state == "failed" and not _verify_artifacts_failed(build):
            raise BuildCompletedFailedError(msg)
        raise ReleaseBuildError(msg)
    return build


def _qualifying_job_ids(build: dict[str, object], build_number: int) -> set[str]:
    """Returns IDs of non-retried, non-soft-failed passed script jobs.

    Args:
        build: Build JSON dictionary from `bk build view --output=json`.
        build_number: Buildkite build number for error reporting.

    Returns:
        Non-empty set of eligible Buildkite job UUID strings.
    """
    raw_jobs = build.get("jobs")
    jobs = raw_jobs if isinstance(raw_jobs, list) else []
    job_ids: set[str] = set()
    for job in jobs:
        if not isinstance(job, dict):
            continue
        if (
            job.get("id")
            and job.get("type") == "script"
            and job.get("state") == "passed"
            and not job.get("retried")
            and not job.get("soft_failed")
        ):
            job_ids.add(str(job["id"]))
    if not job_ids:
        raise ReleaseBuildError(
            f"Buildkite build #{build_number} has no passed script jobs"
        )
    return job_ids


def _select_artifacts(
    raw_artifacts: list[dict[str, object]],
    qualifying_job_ids: set[str],
    build_number: int,
) -> dict[str, dict[str, object]]:
    """Filters finished artifacts from eligible jobs and validates filenames.

    Args:
        raw_artifacts: Artifact metadata dicts from `bk artifacts list`.
        qualifying_job_ids: Eligible Buildkite job IDs.
        build_number: Buildkite build number for error reporting.

    Returns:
        Mapping of validated single-component filenames to artifact metadata.
    """
    selected: dict[str, dict[str, object]] = {}
    for artifact in raw_artifacts:
        if artifact.get("state") != "finished":
            continue
        if str(artifact.get("job_id", "")) not in qualifying_job_ids:
            continue
        raw_path = str(artifact.get("path", "")).replace("\\", "/")
        if not raw_path.startswith(_ARTIFACTS_PREFIX):
            continue
        rel = raw_path[len(_ARTIFACTS_PREFIX) :]
        if ".." in rel or not _SAFE_FILENAME_RE.fullmatch(rel):
            raise ReleaseBuildError(
                "Rejected unsafe artifact path from Buildkite: "
                f"{_sanitize_single_line(raw_path)!r}"
            )
        if rel in selected:
            raise ReleaseBuildError(
                f"Duplicate artifact filename in Buildkite build #{build_number}: "
                f"{rel!r}"
            )
        selected[rel] = artifact

    if not selected:
        raise ReleaseBuildError(
            f"No finished artifacts matching {_ARTIFACTS_PREFIX!r} found in "
            f"Buildkite build #{build_number}"
        )
    return selected


def _parse_artifact_metadata(
    filename: str, artifact: dict[str, object]
) -> tuple[str, str, int | None, str]:
    """Validates artifact UUID, job UUID, optional file size, and SHA-1 digest.

    Args:
        filename: Validated artifact basename.
        artifact: Artifact metadata dictionary from `bk artifacts list`.

    Returns:
        Tuple `(artifact_id, job_id, expected_size, expected_sha1)`.
    """
    artifact_id = _validate_uuid(str(artifact.get("id", "")), "artifact ID")
    job_id = _validate_uuid(str(artifact.get("job_id", "")), "job ID")
    sha1sum = str(artifact.get("sha1sum") or "").strip()
    if not sha1sum:
        raise ReleaseBuildError(
            f"Artifact {filename!r} has no cryptographic checksum metadata"
        )
    if not _HEX_SHA1_RE.fullmatch(sha1sum):
        raise ReleaseBuildError(f"Artifact {filename!r} has invalid sha1sum metadata")
    raw_size = artifact.get("file_size")
    if isinstance(raw_size, int) and not isinstance(raw_size, bool):
        expected_size: int | None = raw_size
    else:
        expected_size = None
    return artifact_id, job_id, expected_size, sha1sum


def _verify_file_digest(
    path: Path,
    *,
    expected_size: int | None,
    expected_sha1: str,
    artifact_name: str,
) -> tuple[int, str]:
    """Verifies a downloaded file's byte length and SHA-1 digest.

    Args:
        path: Path to the downloaded artifact on disk.
        expected_size: Optional expected size in bytes from Buildkite metadata.
        expected_sha1: Expected 40-char hex SHA-1 digest.
        artifact_name: Artifact basename for error reporting.

    Returns:
        Tuple `(total_bytes, actual_sha1_hex)`.
    """
    sha1 = hashlib.sha1()
    total = 0
    with path.open("rb") as fh:
        while True:
            chunk = fh.read(_CHUNK_SIZE)
            if not chunk:
                break
            total += len(chunk)
            sha1.update(chunk)

    if expected_size is not None and total != expected_size:
        raise ReleaseBuildError(
            f"Artifact {artifact_name!r} size mismatch: got {total}, "
            f"expected {expected_size}"
        )
    digest = sha1.hexdigest()
    if digest != expected_sha1.lower():
        raise ReleaseBuildError(
            f"Artifact {artifact_name!r} SHA-1 mismatch: got {digest}, "
            f"expected {expected_sha1.lower()}"
        )
    return total, digest


async def _download_and_verify_artifact(
    *,
    bk_bin: Path,
    build_number: int,
    token: str,
    filename: str,
    artifact: dict[str, object],
    work_dir: Path,
    flat_dir: Path,
    semaphore: asyncio.Semaphore,
    index: int,
    total_files: int,
) -> None:
    """Downloads one artifact via `bk`, verifies its digest, and stages it.

    Args:
        bk_bin: Path or executable name for the `bk` CLI.
        build_number: Buildkite build number.
        token: Buildkite API token with `read_artifacts` scope.
        filename: Validated artifact basename.
        artifact: Artifact metadata dictionary from `bk artifacts list`.
        work_dir: Isolated temporary directory where `bk` extracts
            `_ARTIFACTS_PREFIX` for this artifact.
        flat_dir: Temporary staging directory receiving verified flat files.
        semaphore: Concurrency limiter shared across artifact download tasks.
        index: 1-based artifact index for progress logging.
        total_files: Total number of artifacts being downloaded.
    """
    artifact_id, job_id, expected_size, expected_sha1 = _parse_artifact_metadata(
        filename, artifact
    )
    async with semaphore:
        work_dir.mkdir(parents=True, exist_ok=True)
        _log(
            f"[{index}/{total_files}] Downloading {filename} "
            f"from Buildkite build #{build_number}..."
        )
        await _run_bk(
            bk_bin,
            [
                "artifacts",
                "download",
                artifact_id,
                "--no-input",
                "--no-pager",
                f"--pipeline={_BUILDKITE_ORG}/{_BUILDKITE_PIPELINE}",
                f"--build={build_number}",
                f"--job-uuid={job_id}",
            ],
            token=token,
            cwd=work_dir,
            capture_output=True,
        )

        # `bk artifacts download <id>` writes to `<cwd>/<artifact.Path>`.
        downloaded = (work_dir / _ARTIFACTS_PREFIX / filename).resolve()
        if (
            not downloaded.is_relative_to(work_dir.resolve())
            or not downloaded.is_file()
        ):
            raise ReleaseBuildError(
                "`bk artifacts download` did not produce expected file "
                f"{_ARTIFACTS_PREFIX}{filename}"
            )

        size_bytes, verified_sha1 = await asyncio.to_thread(
            _verify_file_digest,
            downloaded,
            expected_size=expected_size,
            expected_sha1=expected_sha1,
            artifact_name=filename,
        )
        _log(
            f"[{index}/{total_files}] Verified {filename} "
            f"({size_bytes} bytes, sha1={verified_sha1[:12]}...)"
        )
        dest = (flat_dir / filename).resolve()
        if dest.parent != flat_dir.resolve():
            raise ReleaseBuildError(
                f"Artifact path escaped staging directory: {filename!r}"
            )
        downloaded.rename(dest)


async def download_artifacts(
    *,
    bk_bin: Path,
    build_number: int,
    output_dir: Path,
    token: str,
) -> list[Path]:
    """Downloads and verifies artifacts from passed jobs of a finished build.

    Artifacts are downloaded concurrently (bounded by
    `_MAX_CONCURRENT_DOWNLOADS`) into isolated temporary directories before
    being moved atomically into `output_dir`.

    Args:
        bk_bin: Path or executable name for the `bk` CLI.
        build_number: Buildkite build number in state `passed` or `failed`.
        output_dir: Destination directory (absolute or CWD-relative). Replaced
            atomically once all artifacts pass verification.
        token: Buildkite API token with `read_builds` and `read_artifacts`.

    Returns:
        Sorted list of resolved absolute `Path`s to verified files under
        `output_dir.resolve()`.
    """
    build_number = _validate_build_number(build_number)

    _log(
        f"Inspecting Buildkite build #{build_number} on "
        f"{_BUILDKITE_ORG}/{_BUILDKITE_PIPELINE}..."
    )
    build = await _view_build(bk_bin=bk_bin, build_number=build_number, token=token)
    state = str(build.get("state", ""))
    if state not in {"passed", "failed"}:
        raise ReleaseBuildError(
            f"Refusing to download artifacts from Buildkite build #{build_number} "
            f"in state {_sanitize_single_line(state)!r} (expected 'passed' or 'failed')"
        )
    if _verify_artifacts_failed(build):
        raise ReleaseBuildError(
            f"Refusing to download artifacts from Buildkite build #{build_number}: "
            f"{bk_pipeline.VERIFY_ARTIFACTS_STEP_KEY!r} failed"
        )

    qualifying_job_ids = _qualifying_job_ids(build, build_number)
    _log(
        f"Build #{build_number} state={_sanitize_single_line(state)}; "
        f"{len(qualifying_job_ids)} passed script job(s) eligible. "
        f"Listing finished artifacts matching '{_ARTIFACTS_PREFIX}*'..."
    )

    raw_list = await _run_bk_json(
        bk_bin,
        [
            "artifacts",
            "list",
            str(build_number),
            "--no-input",
            "--no-pager",
            f"--pipeline={_BUILDKITE_ORG}/{_BUILDKITE_PIPELINE}",
            f"--path={_ARTIFACTS_PREFIX}*",
            "--state=finished",
            "--output=json",
        ],
        token=token,
    )
    if not isinstance(raw_list, list):
        raise ReleaseBuildError("`bk artifacts list` did not return a JSON list")
    raw_artifacts = [item for item in raw_list if isinstance(item, dict)]

    selected = _select_artifacts(raw_artifacts, qualifying_job_ids, build_number)
    _log(
        f"Found {len(selected)} artifact(s) to download from build #{build_number} "
        f"(out of {len(raw_artifacts)} finished artifact(s))."
    )

    resolved_output = output_dir.resolve()
    resolved_output.parent.mkdir(parents=True, exist_ok=True)
    stage_root = Path(
        tempfile.mkdtemp(prefix=".bk-artifacts-", dir=resolved_output.parent)
    )
    raw_dir = stage_root / "raw"
    flat_dir = stage_root / "flat"
    raw_dir.mkdir()
    flat_dir.mkdir()

    try:
        sorted_names = sorted(selected)
        total_files = len(sorted_names)
        semaphore = asyncio.Semaphore(_MAX_CONCURRENT_DOWNLOADS)
        tasks = [
            asyncio.create_task(
                _download_and_verify_artifact(
                    bk_bin=bk_bin,
                    build_number=build_number,
                    token=token,
                    filename=filename,
                    artifact=selected[filename],
                    work_dir=raw_dir / str(index),
                    flat_dir=flat_dir,
                    semaphore=semaphore,
                    index=index,
                    total_files=total_files,
                )
            )
            for index, filename in enumerate(sorted_names, start=1)
        ]
        try:
            await asyncio.gather(*tasks)
        except BaseException:
            for task in tasks:
                if not task.done():
                    task.cancel()
            await asyncio.gather(*tasks, return_exceptions=True)
            raise

        if resolved_output.exists():
            shutil.rmtree(resolved_output)
        flat_dir.rename(resolved_output)
        return [resolved_output / name for name in sorted_names]
    finally:
        shutil.rmtree(stage_root, ignore_errors=True)


class ReleaseBuildError(Exception):
    """Raised when triggering, waiting for, or downloading a release build fails."""


class BuildCompletedFailedError(ReleaseBuildError):
    """Raised when a Buildkite build ran to completion in state `failed`."""


async def _async_main(argv: list[str] | None = None) -> int:
    args = _build_parser().parse_args(argv)
    try:
        token = _require_token()
        if args.command == "trigger":
            number, web_url = await trigger_build(
                bk_bin=args.bk_bin,
                commit=args.commit,
                ref=args.ref,
                token=token,
            )
            _write_github_output({"build_number": str(number), "build_url": web_url})
            _log(f"Triggered Buildkite build #{number}: {web_url}")
            return 0

        if args.command == "wait":
            await wait_for_build(
                bk_bin=args.bk_bin,
                build_number=args.build_number,
                token=token,
                poll_interval=args.poll_interval,
                timeout=args.timeout,
            )
            web_url = _build_web_url(args.build_number)
            _write_github_output(
                {"passed": "true", "completed": "true", "build_url": web_url}
            )
            _log(f"Buildkite build #{args.build_number} passed: {web_url}")
            return 0

        if args.command == "download":
            files = await download_artifacts(
                bk_bin=args.bk_bin,
                build_number=args.build_number,
                output_dir=args.output_dir,
                token=token,
            )
            # `files` preserves `args.output_dir` (CWD-relative when invoked
            # with `--output-dir=release-artifacts` in GHA) for upload-artifact.
            output_glob = f"{args.output_dir.as_posix().rstrip('/')}/*"
            _write_github_output({"downloaded": "true", "files": output_glob})
            _log(
                f"Downloaded and verified {len(files)} release artifact(s) into "
                f"{_sanitize_single_line(args.output_dir)}"
            )
            return 0

        raise ReleaseBuildError(
            f"Unknown command: {_sanitize_single_line(args.command)!r}"
        )
    except (
        ReleaseBuildError,
        ValueError,
        OSError,
        subprocess.SubprocessError,
    ) as exc:
        full_msg = "".join(traceback.format_exception_only(exc)).rstrip()
        if "\n" in full_msg:
            print(_sanitize_multiline(full_msg), file=sys.stderr, flush=True)
        single_line = _sanitize_single_line(full_msg)
        if args.warn_on_error:
            if args.command == "wait":
                if isinstance(exc, BuildCompletedFailedError):
                    completed_str = "true"
                    suffix = " Downloading artifacts from jobs that succeeded."
                else:
                    completed_str = "false"
                    suffix = " Continuing release without prebuilt binaries."
                _write_github_output({"passed": "false", "completed": completed_str})
                _log(f"::warning::{single_line}{suffix}")
                return 0
            if args.command == "download":
                _write_github_output({"downloaded": "false"})
            _log(
                f"::warning::{single_line} "
                "Continuing release without prebuilt binaries."
            )
            return 0
        print(f"::error::{single_line}", file=sys.stderr, flush=True)
        return 1


def main(argv: list[str] | None = None) -> int:
    """Synchronous CLI entry point."""
    return asyncio.run(_async_main(argv))


if __name__ == "__main__":
    sys.exit(main())
