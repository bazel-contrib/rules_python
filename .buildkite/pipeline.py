#!/usr/bin/env python3
"""Generate the jobs of the shared Buildkite pipeline.

Usage: .buildkite/pipeline.py | buildkite-agent pipeline upload

Emits Buildkite JSON using only the Python standard library; no input files
or credentials are required. BazelCI keeps the test matrix; this pipeline
cross-builds the release artifacts, which the release workflow downloads; see
dev/release_artifacts/download_from_buildkite.py.
"""

from __future__ import annotations

import json
from typing import TypedDict

# download_from_buildkite.py finds the job by this key.
RELEASE_ARTIFACTS_KEY = "release-artifacts"


def pipeline() -> dict[str, list[_Step]]:
    """Return the pipeline's jobs."""
    return {"steps": [_release_artifacts_step()]}


def _release_artifacts_step() -> _Step:
    """Cross-build, check and upload the release artifacts in one job."""
    return {
        "label": ":package: Release artifacts (cross-built)",
        "key": RELEASE_ARTIFACTS_KEY,
        "env": {},
        "command": "set -euo pipefail\ndev/release_artifacts/cross_build.sh",
        "timeout_in_minutes": 60,
    }


class _Step(TypedDict):
    # Display name in Buildkite.
    label: str
    # Stable identifier of the job.
    key: str
    # Extra environment variables of the job.
    env: dict[str, str]
    # Shell command run from the root workspace.
    command: str
    # Cancels a stuck job.
    timeout_in_minutes: int


if __name__ == "__main__":
    print(json.dumps(pipeline(), indent=2))
