#!/usr/bin/env python3
"""Generate the jobs of the shared Buildkite pipeline.

Usage: dev/buildkite/pipeline.py | buildkite-agent pipeline upload

Emits Buildkite JSON using only the Python standard library; no input files
or credentials are required. The release artifacts job builds the files that
the release workflow downloads; see
dev/release_artifacts/download_from_buildkite.py.
"""

from __future__ import annotations

import json
from typing import TypedDict

# download_from_buildkite.py finds the job by this key.
RELEASE_ARTIFACTS_KEY = "release-artifacts"


def pipeline() -> dict[str, list[_Step]]:
    """Return the release artifacts job."""
    return {"steps": _release_artifacts_steps()}


def _release_artifacts_steps() -> list[_Step]:
    """Return the job that builds, checks and uploads the release artifacts.

    cross_build.sh cross-builds the platform binaries and builds the runfiles
    wheel, each in its own log group, then uploads the files with a
    SHA256SUMS file.
    """
    return [
        {
            "label": ":package: Release artifacts (cross-built and wheel)",
            "key": RELEASE_ARTIFACTS_KEY,
            "env": {},
            "command": "set -euo pipefail\ndev/release_artifacts/cross_build.sh",
            "timeout_in_minutes": 60,
        }
    ]


class _RequiredStep(TypedDict):
    # Display name in Buildkite.
    label: str
    # Stable identifier of the job.
    key: str
    # Extra environment variables of the job, e.g. the Bazelisk version.
    env: dict[str, str]
    # Shell command run from the root workspace.
    command: str


class _Step(_RequiredStep, total=False):
    # Cancels a stuck job.
    timeout_in_minutes: int


if __name__ == "__main__":
    print(json.dumps(pipeline(), indent=2))
