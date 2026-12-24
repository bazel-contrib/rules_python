"""Check generated jobs and failure propagation without starting Bazel."""

import json
import os
import subprocess
from pathlib import Path

import pipeline
import pytest


@pytest.fixture(name="fake_bazel_dir")
def fixture_fake_bazel_dir(tmp_path: Path) -> Path:
    """A directory with a `bazel` that echoes its args and exits $FAKE_EXIT."""
    # A real executable stands in for Bazel; no build server is started.
    bazel = tmp_path / "bazel"
    bazel.write_text('#!/bin/sh\nprintf "%s\\n" "$@"\nexit "$FAKE_EXIT"\n')
    bazel.chmod(0o755)
    return tmp_path


def test_executable_emits_json():
    result = subprocess.run(
        [str(Path(__file__).with_name("pipeline.py").resolve())],
        capture_output=True,
        text=True,
        check=True,
    )
    steps = json.loads(result.stdout)["steps"]

    assert [step["env"]["USE_BAZEL_VERSION"] for step in steps] == [
        "7.x",
        "8.x",
        "9.x",
    ]
    assert [step["key"] for step in steps] == [
        "linux-bazel-7",
        "linux-bazel-8",
        "linux-bazel-9",
    ]
    assert [step["agents"] for step in steps] == [
        {"queue": "linux-medium"},
        {"queue": "linux-medium"},
        {"queue": "linux-medium"},
    ]


@pytest.mark.parametrize(
    "step",
    pipeline.pipeline()["steps"],
    ids=lambda step: step["key"],
)
@pytest.mark.parametrize("exit_code", [0, 1, 3, 37])
def test_commands_preserve_arguments_and_bazel_failure(fake_bazel_dir, step, exit_code):
    env = dict(os.environ, **step["env"])
    env["PATH"] = str(fake_bazel_dir) + os.pathsep + env["PATH"]
    env["FAKE_EXIT"] = str(exit_code)

    result = subprocess.run(
        ["bash", "-c", step["command"]],
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )

    assert result.returncode == exit_code
    assert result.stdout == (
        "--host_jvm_args=-Xmx8g\n"
        "test\n"
        "--config=ci\n"
        "--config=fast-tests\n"
        "--notrack_incremental_state\n"
        "--nokeep_state_after_build\n"
        "//...\n"
    )
