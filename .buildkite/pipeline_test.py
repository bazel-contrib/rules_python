#!/usr/bin/env python3
"""Check generated jobs and failure propagation without starting Bazel.

Usage: python3 -m unittest discover -s .buildkite -p '*_test.py'
"""

import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

import pipeline

# The workspace root, which the jobs run from. Not resolved, so that it stays
# in the runfiles tree under Bazel.
_ROOT = Path(__file__).absolute().parent.parent


class PipelineTest(unittest.TestCase):
    def test_executable_emits_json(self):
        result = subprocess.run(
            [str(Path(__file__).with_name("pipeline.py").resolve())],
            capture_output=True,
            text=True,
            check=True,
        )
        config = json.loads(result.stdout)
        self.assertEqual(config, pipeline.pipeline())
        self.assertEqual(
            [step["key"] for step in config["steps"]],
            [pipeline.RELEASE_ARTIFACTS_KEY],
        )

    def test_release_artifacts_preserves_bazel_arguments_and_failure(self):
        (step,) = [
            step
            for step in pipeline.pipeline()["steps"]
            if step["key"] == pipeline.RELEASE_ARTIFACTS_KEY
        ]
        # A real executable stands in for Bazel; no build server is started.
        with tempfile.TemporaryDirectory() as directory:
            bazel = Path(directory) / "bazel"
            bazel.write_text('#!/bin/sh\nprintf "%s\\n" "$@"\nexit "$FAKE_EXIT"\n')
            bazel.chmod(0o755)
            # A failed build must fail the job before the files are checked or
            # uploaded.
            for exit_code in (1, 3, 37):
                with self.subTest(exit_code=exit_code):
                    env = dict(os.environ, **step["env"])
                    env["PATH"] = directory + os.pathsep + env["PATH"]
                    env["FAKE_EXIT"] = str(exit_code)
                    env.pop("BUILDKITE", None)
                    result = subprocess.run(
                        ["bash", "-c", step["command"]],
                        cwd=_ROOT,
                        env=env,
                        capture_output=True,
                        text=True,
                        check=False,
                    )
                    self.assertEqual(result.returncode, exit_code, result.stderr)
                    self.assertEqual(
                        result.stdout,
                        "--- :hammer: Build release artifacts\n"
                        "build\n"
                        "--config=ci\n"
                        "--config=release_cross\n"
                        "--verbose_failures\n"
                        "//dev/release_artifacts:cross_built_artifacts\n",
                    )


if __name__ == "__main__":
    unittest.main()
