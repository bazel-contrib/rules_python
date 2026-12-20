#!/usr/bin/env python3
"""Run dev/buildkite/pipeline.py, the generator of the Buildkite jobs.

The bazel-contrib pipeline bootstrap runs `.buildkite/pipeline.py`, but the
BazelCI pipeline of the bazel organization fails pull requests that change
files in `.buildkite/`. So the jobs are defined and changed in
dev/buildkite/pipeline.py, and this stub should not need changes.
"""

import os
import runpy

# Not resolved, so that it also works from a Bazel runfiles tree.
_ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")

runpy.run_path(
    os.path.join(_ROOT, "dev", "buildkite", "pipeline.py"), run_name="__main__"
)
