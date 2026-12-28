#!/usr/bin/env python3
"""Generate release-artifact build and verification jobs for Buildkite.

Usage: dev/buildkite/pipeline.py | buildkite-agent pipeline upload

Emits Buildkite JSON using only the Python standard library; no input files or
credentials are required. Always runs PR-style checks on `bazel-contrib`'s
hosted queues: builds and verifies platform release binaries, then runs a
low-cost Bazel analysis-phase verification step against those binaries.
"""

from __future__ import annotations

import json
from typing import TypedDict

_LINUX_BUILD_QUEUE = "linux-medium"
_LINUX_VERIFY_QUEUE = "linux-small"
_MACOS_QUEUE = "macos-medium"
_WINDOWS_QUEUE = "windows-medium"
_WINDOWS_BASH = r'"%ProgramFiles%\Git\bin\bash.exe"'

# LINT.IfChange(buildkite_setup_timeout_budget)
# Platform builds and analysis-phase verification normally complete in a few
# minutes; 30 minutes bounds hung jobs while staying above the ~15.3-minute
# worst-case combined setup_python.py (6.1m) + setup_bazel.py (9.2m) download
# retry budget.
_BUILD_TIMEOUT_MINUTES = 30
# LINT.ThenChange(
#   //dev/buildkite/setup_bazel.py:buildkite_setup_timeout_budget,
#   //dev/buildkite/setup_python.py:buildkite_setup_timeout_budget,
# )

# Hosted bazel-contrib queues provide Apple Silicon (macos-medium) and x86-64
# Windows (windows-medium), so x86_64-apple-darwin, i686-pc-windows-msvc, and
# aarch64-pc-windows-msvc cross-compile on those queues.
# LINT.IfChange(release_build_matrix)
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
# LINT.ThenChange(
#   //.github/workflows/release_build_artifacts.yaml:release_build_matrix
# )


def _artifact_step(spec: _ArtifactBuild) -> _Step:
    triple = spec["triple"]
    script = f"dev/buildkite/build_release_artifact.sh {triple}"
    command = f"{_WINDOWS_BASH} {script}" if spec["windows"] else script
    return {
        "label": f"{spec['emoji']} Build {triple}",
        "key": f"build-{triple}",
        "agents": {"queue": spec["queue"]},
        "timeout_in_minutes": _BUILD_TIMEOUT_MINUTES,
        "command": command,
    }


def pipeline() -> dict[str, list[_Step]]:
    """Return Buildkite PR-style release-artifact build and verify steps."""
    build_steps = [_artifact_step(spec) for spec in _ARTIFACT_BUILDS]
    verify_step: _Step = {
        "label": ":mag: Verify release artifacts",
        "key": "verify-artifacts",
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


if __name__ == "__main__":
    print(json.dumps(pipeline(), indent=2))
