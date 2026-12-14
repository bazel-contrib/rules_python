#!/usr/bin/env python3
"""Generate initial Linux fast-test jobs for the shared Buildkite pipeline.

Usage: dev/buildkite/pipeline.py | buildkite-agent pipeline upload

Emits Buildkite JSON using only the Python standard library; no input files
or credentials are required. This supplements BazelCI rather than replacing
its platform, nested-workspace, coverage, or integration-test matrix.
"""

from __future__ import annotations

import json
from typing import TypedDict

_BAZEL_VERSIONS = ("7.x", "8.x", "9.x")


def pipeline() -> dict[str, list[_Step]]:
    """Return Linux root-workspace fast tests for supported Bazel versions."""
    steps: list[_Step] = []
    for version in _BAZEL_VERSIONS:
        steps.append(
            {
                "label": f":python: Linux / Bazel {version} (fast tests)",
                "key": f"linux-bazel-{version[0]}",
                "env": {"USE_BAZEL_VERSION": version},
                "command": "set -euo pipefail\nbazel test --config=ci --config=fast-tests //...",
            }
        )
    return {"steps": steps}


class _Step(TypedDict):
    # Display name in Buildkite.
    label: str
    # Stable identifier for the supported Bazel major version.
    key: str
    # Bazelisk version selection for the job.
    env: dict[str, str]
    # Shell command run from the root workspace.
    command: str


if __name__ == "__main__":
    print(json.dumps(pipeline(), indent=2))
