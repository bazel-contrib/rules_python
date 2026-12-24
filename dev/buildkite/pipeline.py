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
# Root MODULE.bazel registers all Python toolchains (`register_all_versions`),
# producing ~4.7M configured targets across the test matrix. That OOMs on the
# default `linux-small` queue (2 vCPU, 4 GB RAM, 1 GB default JVM heap) and
# exceeds or thrashes `linux-medium`'s 4 GB default JVM heap on Bazel 7.x/8.x.
# Run on `linux-medium` (4 vCPU, 16 GB RAM) with an 8 GB JVM heap and one-shot
# flags that avoid retaining incremental Skyframe state on ephemeral CI runners.
_AGENT_QUEUE = "linux-medium"
_TEST_COMMAND = (
    "set -euo pipefail\n"
    "bazel --host_jvm_args=-Xmx8g test"
    " --config=ci --config=fast-tests"
    " --notrack_incremental_state --nokeep_state_after_build"
    " //..."
)


def pipeline() -> dict[str, list[_Step]]:
    """Return Linux root-workspace fast tests for supported Bazel versions."""
    steps: list[_Step] = []
    for version in _BAZEL_VERSIONS:
        steps.append(
            {
                "label": f":python: Linux / Bazel {version} (fast tests)",
                "key": f"linux-bazel-{version[0]}",
                "agents": {"queue": _AGENT_QUEUE},
                "env": {"USE_BAZEL_VERSION": version},
                "command": _TEST_COMMAND,
            }
        )
    return {"steps": steps}


class _Step(TypedDict):
    """Buildkite command step object.

    See https://buildkite.com/docs/pipelines/configure/step-types/command-step
    """

    # Display name in Buildkite.
    label: str
    # Stable identifier for the supported Bazel major version.
    key: str
    # Buildkite agent targeting tags (e.g. hosted queue size).
    agents: dict[str, str]
    # Bazelisk version selection for the job.
    env: dict[str, str]
    # Shell command run from the root workspace.
    command: str


if __name__ == "__main__":
    print(json.dumps(pipeline(), indent=2))
