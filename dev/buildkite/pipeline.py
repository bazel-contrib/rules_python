#!/usr/bin/env python3
"""Generate release-artifact build and verification jobs for Buildkite.

Usage: dev/buildkite/pipeline.py | buildkite-agent pipeline upload

Emits Buildkite JSON using only the Python standard library; no input files or
credentials are required. By default runs PR-style checks on `bazel-contrib`'s
hosted queues: builds and verifies platform release binaries (without version
stamping to preserve remote cache hits), then runs a low-cost Bazel
analysis-phase verification step against those binaries.

When `RULES_PYTHON_RELEASE_REF` is set in the environment (for API-triggered
release builds from GitHub Actions), the built binaries are stamped with that
release ref.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
from typing import TypedDict

RELEASE_REF_ENV = "RULES_PYTHON_RELEASE_REF"
VERIFY_ARTIFACTS_STEP_KEY = "verify-artifacts"

_LINUX_BUILD_QUEUE = "linux-medium"
_LINUX_VERIFY_QUEUE = "linux-small"
_MACOS_QUEUE = "macos-medium"
_WINDOWS_QUEUE = "windows-medium"
_WINDOWS_BASH = r'"%ProgramFiles%\Git\bin\bash.exe"'
# Allow only safe git ref/tag characters (no whitespace, control chars, or
# shell/cmd.exe metacharacters) because embed labels are passed on step
# commands across POSIX sh and Windows cmd.exe.
_SAFE_EMBED_LABEL_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._/+-]{0,255}$")
_CONTROL_CHARS_RE = re.compile(r"[\x00-\x1f\x7f-\x9f]")

# LINT.IfChange(buildkite_setup_timeout_budget)
# Platform builds and analysis-phase verification normally complete in a few
# minutes; 30 minutes bounds hung jobs while staying above the ~15.3-minute
# worst-case combined setup_python.py (6.1m) + setup_bazel.py (9.2m) download
# retry budget.
_BUILD_TIMEOUT_MINUTES = 30
# LINT.ThenChange(
#   //.github/workflows/release_build_artifacts.yaml:release_build_timeout_budget,
#   //dev/buildkite/release_build.py:release_build_timeout_budget,
#   //dev/buildkite/setup_bazel.py:buildkite_setup_timeout_budget,
#   //dev/buildkite/setup_python.py:buildkite_setup_timeout_budget,
# )

# Hosted bazel-contrib queues provide Apple Silicon (macos-medium) and x86-64
# Windows (windows-medium), so x86_64-apple-darwin, i686-pc-windows-msvc, and
# aarch64-pc-windows-msvc cross-compile on those queues.
_ARTIFACT_BUILDS: tuple[_ArtifactBuild, ...] = (
    # keep-sorted start block=yes
    {
        "triple": "aarch64-apple-darwin",
        "queue": _MACOS_QUEUE,
        "emoji": ":darwin:",
        "windows": False,
    },
    {
        "triple": "aarch64-pc-windows-msvc",
        "queue": _WINDOWS_QUEUE,
        "emoji": ":windows:",
        "windows": True,
    },
    {
        "triple": "i686-pc-windows-msvc",
        "queue": _WINDOWS_QUEUE,
        "emoji": ":windows:",
        "windows": True,
    },
    {
        "triple": "linux",
        "queue": _LINUX_BUILD_QUEUE,
        "emoji": ":linux:",
        "windows": False,
    },
    {
        "triple": "x86_64-apple-darwin",
        "queue": _MACOS_QUEUE,
        "emoji": ":darwin:",
        "windows": False,
    },
    {
        "triple": "x86_64-pc-windows-msvc",
        "queue": _WINDOWS_QUEUE,
        "emoji": ":windows:",
        "windows": True,
    },
    # keep-sorted end
)


def sanitize_log_value(value: str) -> str:
    """Strips control characters so untrusted values cannot forge log lines."""
    return _CONTROL_CHARS_RE.sub("", value)


def validate_embed_label(embed_label: str) -> str:
    """Validates a release embed label for safe use on POSIX and Windows commands."""
    segments = embed_label.split("/")
    if (
        not _SAFE_EMBED_LABEL_RE.fullmatch(embed_label)
        or ".." in embed_label
        or any(segment in ("", ".") for segment in segments)
    ):
        safe = sanitize_log_value(embed_label)
        raise ValueError(f"Invalid release embed label: {safe!r}")
    return embed_label


def _artifact_step(spec: _ArtifactBuild, *, embed_label: str = "") -> _Step:
    triple = spec["triple"]
    if embed_label:
        script = (
            "dev/buildkite/build_release_artifact.sh "
            f"--embed-label={embed_label} -- {triple}"
        )
    else:
        script = f"dev/buildkite/build_release_artifact.sh {triple}"
    command = f"{_WINDOWS_BASH} {script}" if spec["windows"] else script
    return {
        "label": f"{spec['emoji']} Build {triple}",
        "key": f"build-{triple}",
        "agents": {"queue": spec["queue"]},
        "timeout_in_minutes": _BUILD_TIMEOUT_MINUTES,
        "command": command,
    }


def pipeline(*, embed_label: str = "") -> dict[str, list[_Step]]:
    """Return Buildkite release-artifact build and verify steps.

    Args:
        embed_label: Optional release ref passed to Bazel `--embed_label` via
            `--stamp`. When empty, stamping is omitted for PR cache hits.
    """
    validated_label = validate_embed_label(embed_label) if embed_label else ""
    build_steps = [
        _artifact_step(spec, embed_label=validated_label) for spec in _ARTIFACT_BUILDS
    ]
    verify_step: _Step = {
        "label": ":mag: Verify release artifacts",
        "key": VERIFY_ARTIFACTS_STEP_KEY,
        "depends_on": [step["key"] for step in build_steps],
        "agents": {"queue": _LINUX_VERIFY_QUEUE},
        "timeout_in_minutes": _BUILD_TIMEOUT_MINUTES,
        "command": "dev/buildkite/verify_release_artifacts.sh",
    }
    return {"steps": [*build_steps, verify_step]}


class _ArtifactBuild(TypedDict):
    """Buildkite build-step configuration for a single release triple."""

    # Target triple passed to build.sh and verify.sh (`linux` cross-compiles
    # all Linux musl targets in dev/platforms).
    triple: str
    # Hosted Buildkite agent queue on bazel-contrib.
    queue: str
    # Buildkite emoji prefix for the step label.
    emoji: str
    # True when the hosted worker runs commands through cmd.exe.
    windows: bool


class _RequiredStep(TypedDict):
    """Required fields of a Buildkite command step object.

    See https://buildkite.com/docs/pipelines/configure/step-types/command-step
    """

    # Display name in Buildkite.
    label: str
    # Stable identifier for the step.
    key: str
    # Buildkite agent targeting tags (e.g. hosted queue size).
    agents: dict[str, str]
    # Maximum execution time for the job.
    timeout_in_minutes: int
    # Shell command run from the root workspace.
    command: str


class _Step(_RequiredStep, total=False):
    """Buildkite command step object with optional dependency list."""

    # Step keys that must succeed before this step starts.
    depends_on: list[str]


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.parse_args(argv)
    try:
        steps = pipeline(embed_label=os.environ.get(RELEASE_REF_ENV, ""))
    except ValueError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1

    print(json.dumps(steps, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
