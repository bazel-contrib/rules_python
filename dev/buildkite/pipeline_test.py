#!/usr/bin/env python3
"""Check generated jobs and failure propagation without starting Bazel.

Usage: python3 -m unittest discover -s dev/buildkite -p '*_test.py'
"""

import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

import pipeline


class PipelineTest(unittest.TestCase):
    def test_executable_emits_json(self):
        result = subprocess.run(
            [str(Path(__file__).with_name("pipeline.py").resolve())],
            capture_output=True,
            text=True,
            check=True,
        )
        config = json.loads(result.stdout)
        steps = config["steps"]
        self.assertEqual(len(steps), 3)
        self.assertEqual(
            [step["env"]["USE_BAZEL_VERSION"] for step in steps],
            ["7.x", "8.x", "9.x"],
        )
        self.assertEqual(
            [step["key"] for step in steps],
            ["linux-bazel-7", "linux-bazel-8", "linux-bazel-9"],
        )

    def test_commands_preserve_arguments_and_bazel_failure(self):
        # A real executable stands in for Bazel; no build server is started.
        with tempfile.TemporaryDirectory() as directory:
            bazel = Path(directory) / "bazel"
            bazel.write_text('#!/bin/sh\nprintf "%s\\n" "$@"\nexit "$FAKE_EXIT"\n')
            bazel.chmod(0o755)
            for step in pipeline.pipeline()["steps"]:
                for exit_code in (0, 1, 3, 37):
                    with self.subTest(version=step["env"], exit_code=exit_code):
                        env = dict(os.environ, **step["env"])
                        env["PATH"] = directory + os.pathsep + env["PATH"]
                        env["FAKE_EXIT"] = str(exit_code)
                        result = subprocess.run(
                            ["bash", "-c", step["command"]],
                            env=env,
                            capture_output=True,
                            text=True,
                            check=False,
                        )
                        self.assertEqual(result.returncode, exit_code)
                        self.assertEqual(
                            result.stdout,
                            "test\n--config=ci\n--config=fast-tests\n//...\n",
                        )


if __name__ == "__main__":
    unittest.main()
