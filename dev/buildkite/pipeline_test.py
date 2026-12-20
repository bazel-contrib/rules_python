"""Check generated jobs and failure propagation without starting Bazel."""

import json
import os
import re
import subprocess
from pathlib import Path

import pipeline
import pytest

# The workspace root, which the release artifacts job runs from. Not resolved,
# so that it stays in the runfiles tree under Bazel.
_ROOT = Path(__file__).absolute().parents[2]
_PRESUBMIT = _ROOT / ".bazelci" / "presubmit.yml"


@pytest.fixture(name="fake_bazel_dir")
def fixture_fake_bazel_dir(tmp_path: Path) -> Path:
    """A directory with a `bazel` that echoes its args and exits $FAKE_EXIT."""
    # A real executable stands in for Bazel; no build server is started.
    bazel = tmp_path / "bazel"
    bazel.write_text('#!/bin/sh\nprintf "%s\\n" "$@"\nexit "$FAKE_EXIT"\n')
    bazel.chmod(0o755)
    return tmp_path


@pytest.fixture(name="presubmit")
def fixture_presubmit() -> str:
    return _PRESUBMIT.read_text()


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


def _job(key):
    (job,) = [job for job in pipeline.jobs() if job["key"] == key]
    return job


def test_executable_emits_json():
    result = subprocess.run(
        [str(Path(pipeline.__file__))],
        capture_output=True,
        text=True,
        check=True,
    )
    config = json.loads(result.stdout)
    jobs = []
    for step in config["steps"]:
        jobs.extend(step.get("steps", [step]))

    assert config == pipeline.pipeline()
    # The groups hold the task jobs.
    assert jobs == pipeline.jobs()
    assert [step.get("key") for step in config["steps"][:5]] == [
        "linux-bazel-7",
        "linux-bazel-8",
        "linux-bazel-9",
        pipeline.RELEASE_ARTIFACTS_KEY,
        "buildifier",
    ]
    assert [step["env"].get("USE_BAZEL_VERSION") for step in config["steps"][:4]] == [
        "7.x",
        "8.x",
        "9.x",
        None,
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


def test_tasks_match_presubmit(presubmit):
    # The ids of the tasks, which are indented by two spaces under `tasks:`.
    tasks = presubmit.split("\ntasks:\n", 1)[1]
    task_ids = re.findall(r"^  ([a-z0-9_]+):\s*$", tasks, re.MULTILINE)

    assert task_ids == list(pipeline.TASKS)


def test_every_task_has_a_job_or_is_skipped():
    keys = [job["key"] for job in pipeline.jobs()]
    skipped = pipeline.skipped_tasks()

    for key, _, _, _ in pipeline._expand_tasks():
        assert (key in keys) != (key in skipped), key


def test_keys_are_unique():
    keys = [job["key"] for job in pipeline.jobs()]

    assert len(keys) == len(set(keys))


def test_platforms_without_agents_get_no_jobs():
    keys = [job["key"] for job in pipeline.jobs()]

    skipped = 0
    for key, platform, _, _ in pipeline._expand_tasks():
        if pipeline.AGENTS[platform] is None:
            skipped += 1
            assert key not in keys
            assert pipeline.skipped_tasks()[key] == f"no {platform} agents"
    assert skipped > 0


def test_no_queue_named_default():
    # The Default cluster has no queue named `default`; jobs without agent
    # rules run on the cluster's default queue.
    for job in pipeline.jobs():
        assert job.get("agents", {}).get("queue") != "default", job["key"]


def test_commands_are_not_interpolated():
    # buildkite-agent pipeline upload interpolates `$` in the commands.
    for job in pipeline.jobs():
        assert "$" not in job.get("command", ""), job["key"]


def test_buildifier_matches_presubmit(presubmit):
    buildifier = presubmit.split("\nbuildifier:\n", 1)[1]

    assert f"version: {pipeline.BUILDIFIER_VERSION}\n" in buildifier
    assert f'warnings: "{pipeline.BUILDIFIER_WARNINGS}"\n' in buildifier


def test_matrix_task_expands_over_platforms_and_bazel_versions():
    keys = []
    for job in pipeline.jobs():
        if job["key"].startswith("bcr_test-"):
            keys.append(job["key"])

    # Only ubuntu2204 has agents.
    assert keys == [
        "bcr_test-ubuntu2204-bazel-7",
        "bcr_test-ubuntu2204-bazel-8",
        "bcr_test-ubuntu2204-bazel-9",
    ]
    assert "bcr_test-windows-bazel-9" in pipeline.skipped_tasks()
    job = _job("bcr_test-ubuntu2204-bazel-9")
    assert job["label"] == "BCR: Bazel 9.x (ubuntu2204)"
    assert "agents" not in job
    assert job["env"] == {"USE_BAZEL_VERSION": "9.x"}
    assert job["command"] == (
        "set -euo pipefail\n"
        "cd examples/bzlmod\n"
        "bazel build --keep_going -- //...\n"
        "bazel test --build_tests_only --flaky_test_attempts=3 --keep_going -- //..."
    )
    assert job["artifact_paths"] == ["examples/bzlmod/bazel-testlogs/**/test.log"]


def test_soft_fail_and_targets_after_separator():
    job = _job("ubuntu_rolling")

    assert "agents" not in job
    assert job["env"] == {"USE_BAZEL_VERSION": "rolling"}
    assert job["soft_fail"] == [{"exit_status": 1}, {"exit_status": 3}]
    assert job["command"] == (
        "set -euo pipefail\n"
        "bazel test --build_tests_only --flaky_test_attempts=3"
        " --test_tag_filters=-integration-test --config=ci --keep_going"
        " -- //tests/..."
    )


def test_shell_commands_run_before_bazel():
    job = _job("integration_test_compile_pip_requirements_ubuntu")

    assert job["command"].split("\n")[:4] == [
        "set -euo pipefail",
        "cd tests/integration/compile_pip_requirements",
        "echo '' > requirements_lock.txt",
        "! git diff --exit-code",
    ]


def test_windows_runs_batch_commands_instead_of_shell_commands():
    # The Windows tasks get no jobs until a windows queue exists, so this checks
    # the commands that they would run.
    tasks = pipeline.TASKS
    command = pipeline._command(
        "windows", tasks["integration_test_bzlmod_windows_no_symlinks"]
    )
    lines = str(command).split("\n")

    assert lines[2] == "cmd //c 'echo startup --nowindows_enable_symlinks >> .bazelrc'"
    assert lines[3].startswith("bazel build ")
    compile_pip_requirements = pipeline._command(
        "windows", tasks["integration_test_compile_pip_requirements_windows"]
    )
    assert "git diff" not in str(compile_pip_requirements)
    from_external_repo = pipeline._command(
        "windows",
        tasks["integration_compile_pip_requirements_test_from_external_repo_windows"],
    )
    assert from_external_repo is None


@pytest.mark.parametrize("exit_code", [0, 1, 3, 37])
def test_task_commands_preserve_arguments_and_bazel_failure(fake_bazel_dir, exit_code):
    step = _job("ubuntu_min_bzlmod")

    result = _run(step, fake_bazel_dir, exit_code, cwd=_ROOT)

    assert result.returncode == exit_code, result.stderr
    build = (
        "build\n"
        "--experimental_repository_cache_hardlinks=false\n"
        "--keep_going\n"
        "--build_tag_filters=-integration-test\n"
        "--verbose_failures\n"
        "--config=ci\n"
        "--\n"
        "...\n"
        "@rules_python//examples/wheel/...\n"
    )
    test = (
        "test\n"
        "--build_tests_only\n"
        "--flaky_test_attempts=3\n"
        "--test_tag_filters=-integration-test\n"
        "--config=ci\n"
        "--\n"
        "...\n"
    )
    # A failed build stops the job before the tests.
    assert result.stdout == (build + test if exit_code == 0 else build)


@pytest.mark.parametrize(
    "step",
    pipeline._fast_test_steps(),
    ids=lambda step: step["key"],
)
@pytest.mark.parametrize("exit_code", [0, 1, 3, 37])
def test_commands_preserve_arguments_and_bazel_failure(fake_bazel_dir, step, exit_code):
    result = _run(step, fake_bazel_dir, exit_code)

    assert result.returncode == exit_code
    assert result.stdout == "test\n--config=ci\n--config=fast-tests\n//...\n"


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
