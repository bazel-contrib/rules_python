#!/usr/bin/env python3
"""Validates that `INPUT_REF` names an existing Git tag in `REPO`.

Used by `.github/workflows/release_build_artifacts.yaml` before any checkout of
the requested ref, cache access, or secret-bearing step runs. Reads `INPUT_REF`
and `REPO` from environment variables (because `workflow_call` payloads do not
expose reusable-workflow inputs in `GITHUB_EVENT_PATH`), queries the GitHub
Git References API via `gh api`, and writes `ref=<tag>` to `GITHUB_OUTPUT`.

Usage:
    GH_TOKEN=<token> REPO=bazel-contrib/rules_python INPUT_REF=2.6.0-rc0 \
        GITHUB_OUTPUT=<out.txt> .github/workflows/validate_release_tag.py
"""

from __future__ import annotations

import os
import re
import subprocess
import sys
from pathlib import Path

_REPO_RE = re.compile(r"^[A-Za-z0-9_][A-Za-z0-9_.-]*/[A-Za-z0-9_.][A-Za-z0-9_.-]*\Z")
# Release tags are single-segment refs (no slashes, whitespace, or control
# characters), which rejects pull-request refs like `refs/pull/123/head`.
_TAG_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._+-]{0,255}\Z")
_CONTROL_CHARS_RE = re.compile(r"(?:\x1b\[[0-9;?]*[ -/]*[@-~]|[\x00-\x1f\x7f-\x9f])")
# Conservative timeout (<= 60s) for a single `gh api` Git ref lookup.
_GH_TIMEOUT_SECONDS = 30.0


def _sanitize_log_value(value: object) -> str:
    """Strips ANSI escape sequences and control chars for GHA workflow lines."""
    return _CONTROL_CHARS_RE.sub("", str(value or ""))


def _validate_repo(repo: str) -> str:
    """Validates an `owner/name` repository slug fail-closed.

    Args:
        repo: Candidate `owner/name` repository slug.

    Returns:
        Validated `owner/name` string.
    """
    if not _REPO_RE.fullmatch(repo):
        raise ValueError(f"Invalid repository slug: {_sanitize_log_value(repo)!r}")
    owner, name = repo.split("/", 1)
    if ".." in repo or owner in {".", ".."} or name in {".", ".."}:
        raise ValueError(f"Invalid repository slug: {_sanitize_log_value(repo)!r}")
    return repo


def _validate_tag_syntax(ref: str) -> str:
    """Validates `ref` syntax as a safe single-segment release tag name.

    Args:
        ref: Candidate tag name from workflow input.

    Returns:
        Validated tag name.
    """
    if not _TAG_RE.fullmatch(ref) or ".." in ref:
        raise ValueError(
            f"inputs.ref must be a valid tag name (got {_sanitize_log_value(ref)!r})"
        )
    return ref


def _verify_tag_exists(repo: str, tag: str) -> None:
    """Confirms `refs/tags/<tag>` exists in `repo` via `gh api`.

    Args:
        repo: Validated `owner/name` repository slug.
        tag: Validated tag name.
    """
    endpoint = f"repos/{repo}/git/ref/tags/{tag}"
    try:
        result = subprocess.run(
            ["gh", "api", endpoint, "--jq", '.ref // ""'],
            capture_output=True,
            text=True,
            timeout=_GH_TIMEOUT_SECONDS,
            check=False,
        )
    except (subprocess.TimeoutExpired, OSError) as exc:
        exc.add_note(f"Failed to query GitHub ref {endpoint!r}")
        raise

    if result.returncode != 0:
        parts = [
            f"Tag {tag!r} was not found in {repo} (gh api exit {result.returncode})"
        ]
        if result.stdout.strip():
            parts.append(
                "==================== STDOUT BEGIN ====================\n"
                f"{result.stdout.rstrip()}\n"
                "==================== STDOUT END ===================="
            )
        if result.stderr.strip():
            parts.append(
                "==================== STDERR BEGIN ====================\n"
                f"{result.stderr.rstrip()}\n"
                "==================== STDERR END ===================="
            )
        raise LookupError("\n".join(parts))

    expected_ref = f"refs/tags/{tag}"
    actual_ref = result.stdout.strip()
    if actual_ref != expected_ref:
        raise LookupError(
            f"GitHub API ref mismatch for tag {tag!r}: expected "
            f"{expected_ref!r}, got {_sanitize_log_value(actual_ref)!r}"
        )


def _write_github_output(key: str, value: str) -> None:
    """Appends `key=value` to `$GITHUB_OUTPUT` when set.

    Args:
        key: Output variable name.
        value: Validated single-line output value.
    """
    output_path = os.environ.get("GITHUB_OUTPUT", "")
    if output_path:
        with Path(output_path).open("a", encoding="utf-8") as fh:
            fh.write(f"{key}={value}\n")


def validate_release_tag(repo: str, ref: str) -> str:
    """Validates `ref` syntax and confirms it exists as a tag in `repo`.

    Args:
        repo: GitHub `owner/name` repository slug.
        ref: Candidate release tag name.

    Returns:
        The validated tag name.
    """
    valid_repo = _validate_repo(repo)
    valid_tag = _validate_tag_syntax(ref)
    _verify_tag_exists(valid_repo, valid_tag)
    return valid_tag


def main() -> int:
    """Validates `INPUT_REF` against `REPO` and writes `ref` to `GITHUB_OUTPUT`."""
    repo = os.environ.get("REPO", "")
    ref = os.environ.get("INPUT_REF", "")
    try:
        valid_tag = validate_release_tag(repo, ref)
    except (ValueError, LookupError, OSError, subprocess.SubprocessError) as exc:
        msg = str(exc)
        if "\n" in msg:
            print(msg, file=sys.stderr, flush=True)
        first_line = _sanitize_log_value(msg.splitlines()[0] if msg else exc)
        print(f"::error::{first_line}", flush=True)
        return 1

    _write_github_output("ref", valid_tag)
    return 0


if __name__ == "__main__":
    sys.exit(main())
