"""Check generated jobs and failure propagation without starting Bazel."""

import json
import os
import subprocess
from pathlib import Path

import pipeline
import pytest

# The workspace root, which the release artifacts job runs from. Not resolved,
# so that it stays in the runfiles tree under Bazel.
_ROOT = Path(__file__).absolute().parents[2]


@pytest.fixture(name="fake_bazel_dir")
def fixture_fake_bazel_dir(tmp_path: Path) -> Path:
    """A directory with a `bazel` that echoes its args and exits $FAKE_EXIT."""
    # A real executable stands in for Bazel; no build server is started.
    bazel = tmp_path / "bazel"
    bazel.write_text('#!/bin/sh\nprintf "%s\\n" "$@"\nexit "$FAKE_EXIT"\n')
    bazel.chmod(0o755)
    return tmp_path


def _run(step, fake_bazel_dir, exit_code, **kwargs):
    env = dict(os.environ, **step["env"])
    env["PATH"] = str(fake_bazel_dir) + os.pathsep + env["PATH"]
    env["FAKE_EXIT"] = str(exit_code)
    # Never upload from a test that runs on a Buildkite agent.
    env.pop("BUILDKITE", None)
    return subprocess.run(
        ["bash", "-c", step["command"]],
        env=env,
        capture_output=True,
        text=True,
        check=False,
        **kwargs,
    )


def test_executable_emits_json():
    result = subprocess.run(
        [str(Path(__file__).with_name("pipeline.py").resolve())],
        capture_output=True,
        text=True,
        check=True,
    )
    config = json.loads(result.stdout)

    assert config == pipeline.pipeline()
    assert [step["key"] for step in config["steps"]] == [
        pipeline.RELEASE_ARTIFACTS_KEY,
    ]


def test_buildkite_stub_runs_the_generator():
    # The pipeline bootstrap runs the stub from the checkout root.
    result = subprocess.run(
        [str(_ROOT / ".buildkite" / "pipeline.py")],
        capture_output=True,
        text=True,
        check=True,
        cwd=_ROOT,
    )

    assert json.loads(result.stdout) == pipeline.pipeline()


def test_steps_use_cluster_default_queue():
    # The Default cluster has no queue named `default`; jobs without agent
    # rules run on the cluster's default queue.
    for step in pipeline.pipeline()["steps"]:
        assert "agents" not in step


@pytest.mark.parametrize("exit_code", [1, 3, 37])
def test_release_artifacts_fails_before_collecting_files(fake_bazel_dir, exit_code):
    (step,) = pipeline._release_artifacts_steps()

    # A failed build must fail the job before the files are checked, collected
    # or uploaded.
    result = _run(step, fake_bazel_dir, exit_code, cwd=_ROOT)

    assert result.returncode == exit_code, result.stderr
    assert result.stdout == (
        "--- :hammer: Build release artifacts\n"
        "build\n"
        "--config=ci\n"
        "--config=release_cross\n"
        "--verbose_failures\n"
        "//dev/release_artifacts:cross_built_artifacts\n"
    )
