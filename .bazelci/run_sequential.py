#!/usr/bin/env python3
"""Runs a group of BazelCI tasks one after another in a single CI job.

BazelCI starts one job per task. For the short BCR and example tasks most of
a job is agent startup, checkout and Bazel setup, so this script runs the
tasks of a group that match one platform sequentially instead. It reuses the
flags of the downloaded `bazelci.py` (remote cache, BES, startup flags), so a
task runs the same `bazel build`, `bazel test` and `bazel coverage` commands
as it would as a separate job.

It runs every task even if an earlier one fails, then prints a summary and
exits non-zero if any task failed.

Usage:
    python3 .bazelci/run_sequential.py --group=bcr --platform=ubuntu2204

Input: the `.sequential_tasks` mapping of `.bazelci/presubmit.yml`, which maps
a group name to BazelCI task definitions. A task runs on `--platform` if its
`platform` is that platform or `${{ platform }}`. A task with
`bazel: ${{ bazel }}` runs once per `bazel` value of the top-level `matrix`.
"""

from __future__ import annotations

import argparse
import contextlib
import os
import pathlib
import re
import subprocess
import sys
import time

import yaml

_REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent
_PRESUBMIT = _REPO_ROOT / ".bazelci" / "presubmit.yml"
_PLATFORM_PLACEHOLDER = "${{ platform }}"
_BAZEL_PLACEHOLDER = "${{ bazel }}"


def _bazelci():
    """Imports the `bazelci.py` that the CI step downloads into the checkout."""
    # The BazelCI step runs `curl ... -o bazelci.py` in the checkout root and
    # then `python3 bazelci.py runner`, so the module isn't on `sys.path` for
    # this script.
    sys.path.insert(0, str(_REPO_ROOT))
    import bazelci  # pyrefly: ignore[missing-import] downloaded by the CI step

    return bazelci


def _expand(group: dict, matrix: dict, platform: str) -> list[tuple[str, dict]]:
    """Returns `(name, task)` for each task of `group` that runs on `platform`."""
    tasks = []
    for task_id, task in group.items():
        if task.get("platform") not in (platform, _PLATFORM_PLACEHOLDER):
            continue
        versions = [None]
        if task.get("bazel") == _BAZEL_PLACEHOLDER:
            versions = matrix["bazel"]
        for version in versions:
            expanded = dict(task, platform=platform)
            if version is not None:
                expanded["bazel"] = version
            name = expanded.get("name", task_id).format(bazel=version)
            tasks.append((name, expanded))
    return tasks


def _targets(targets: list[str]) -> list[str]:
    return ["--"] + [t for t in targets if t != "--"]


@contextlib.contextmanager
def _chdir(path: pathlib.Path):
    old = os.getcwd()
    os.chdir(path)
    try:
        yield
    finally:
        os.chdir(old)


class _StepFailed(Exception):
    """A step of a task, such as `Build`, exited with a non-zero code."""

    def __init__(self, step: str, returncode: int):
        super().__init__(f"{step} failed with exit code {returncode}")
        # The name of the failed step, e.g. `Build`.
        self.step = step
        # The exit code of the failed command.
        self.returncode = returncode


def _group(header: str) -> None:
    """Starts a Buildkite log group; `---` is collapsed, `+++` expanded."""
    print(f"\n{header}\n", flush=True)


def _run_step(step: str, marker: str, args, **kwargs) -> None:
    """Runs one command after a `$ ...` marker line; raises `_StepFailed`."""
    print(f"\n{marker}", flush=True)
    try:
        subprocess.run(args, check=True, **kwargs)
    except subprocess.CalledProcessError as e:
        raise _StepFailed(step, e.returncode) from e


class _CleanupFailed(_StepFailed):
    """The checkout could not be restored after a task."""


def _run_task(bazelci, platform: str, task: dict, downstream: bool) -> None:
    """Runs one task like `bazelci.py runner` does; raises `_StepFailed`."""
    env = dict(os.environ)
    # In the Bazel downstream pipeline, USE_BAZEL_VERSION already points at the
    # Bazel under test.
    if not downstream and task.get("bazel"):
        env["USE_BAZEL_VERSION"] = str(task["bazel"])
    env.update({k: str(v) for k, v in task.get("environment", {}).items()})

    test_env_vars = [
        "LocalAppData" if platform == "windows" else "HOME",
        "BAZELISK_USER_AGENT",
    ]
    if "USE_BAZEL_VERSION" in env:
        test_env_vars.append("USE_BAZEL_VERSION")
    test_env = [f"--test_env={v}" for v in test_env_vars]

    def bazel(step, command, flags, targets, extra=()) -> None:
        all_flags = list(extra) + bazelci.compute_flags(
            platform, flags + test_env, None, "bazel", enable_remote_cache=True
        )
        args = (
            ["bazel"]
            + bazelci.bazelisk_flags()
            + bazelci.common_startup_flags()
            + [command]
            + all_flags
            + _targets(targets)
        )
        print("\n$ " + " ".join(args), flush=True)
        try:
            subprocess.run(args, check=True, env=env)
        except subprocess.CalledProcessError as e:
            raise _StepFailed(step, e.returncode) from e

    with _chdir(_REPO_ROOT / task.get("working_directory", ".")):
        try:
            if platform == "windows":
                commands = task.get("batch_commands", [])
                if commands:
                    _run_step(
                        "Setup",
                        "$ " + " & ".join(commands),
                        "&".join(commands),
                        shell=True,
                        env=env,
                    )
            else:
                commands = task.get("shell_commands", [])
                if commands:
                    _run_step(
                        "Setup",
                        "$ " + "; ".join(commands),
                        "\n".join(["set -e"] + commands),
                        shell=True,
                        env=env,
                    )

            if task.get("build_targets"):
                bazel(
                    "Build",
                    "build",
                    bazelci.flatten(task.get("build_flags", [])),
                    task["build_targets"],
                )
            if task.get("test_targets"):
                extra = [
                    "--flaky_test_attempts=3",
                    "--build_tests_only",
                    "--local_test_jobs=" + bazelci.concurrent_test_jobs(platform),
                ]
                if platform != "windows":
                    extra.append(
                        "--sandbox_writable_path="
                        + bazelci.get_bazelisk_cache_directory()
                    )
                bazel(
                    "Tests",
                    "test",
                    bazelci.flatten(task.get("test_flags", [])),
                    task["test_targets"],
                    extra,
                )
            if task.get("coverage_targets"):
                bazel(
                    "Coverage",
                    "coverage",
                    bazelci.flatten(task.get("coverage_flags", [])),
                    task["coverage_targets"],
                    [
                        "--build_tests_only",
                        "--local_test_jobs=" + bazelci.concurrent_test_jobs(platform),
                        "--test_output=errors",
                    ],
                )
        finally:
            # Each task gets a fresh Bazel server and a clean working directory,
            # as it would in its own job; commands such as `echo ... >>
            # .bazelrc` or `gazelle update` edit files.
            subprocess.run(
                ["bazel"] + bazelci.common_startup_flags() + ["shutdown"],
                check=False,
                env=env,
            )
            for cmd in (
                ["git", "checkout", "--", "."],
                ["git", "clean", "-fdq", "--", "."],
            ):
                returncode = subprocess.run(cmd, check=False).returncode
                if returncode:
                    # The next task would run with this task's edits.
                    raise _CleanupFailed(" ".join(cmd[:2]), returncode)


def _header(name: str, task: dict) -> str:
    """Returns e.g. `Gazelle BCR / Bazel 8.x / <dir>` for a task.

    The name without its Bazel version is the family, e.g. `Gazelle: BCR,
    Bazel {bazel}` becomes `Gazelle BCR`. A task without `bazel` uses the
    latest release, as bazelci.py does.
    """
    family = re.sub(r"[,:]?\s*Bazel \d\S*$", "", name).replace(": ", " ")
    version = task.get("bazel", "latest")
    return f"{family} / Bazel {version} / {task.get('working_directory', '.')}"


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--group", required=True, help="Key in `.sequential_tasks`.")
    parser.add_argument("--platform", required=True, help="BazelCI platform name.")
    args = parser.parse_args(argv)

    config = yaml.safe_load(_PRESUBMIT.read_text(encoding="utf-8"))
    tasks = _expand(
        config[".sequential_tasks"][args.group], config["matrix"], args.platform
    )
    if not tasks:
        raise SystemExit(f"No tasks of group {args.group!r} run on {args.platform!r}")

    bazelci = _bazelci()
    downstream = bazelci.is_downstream_pipeline()
    results = []
    seen = set()
    for name, task in tasks:
        if downstream:
            if task.get("skip_in_bazel_downstream_pipeline"):
                results.append((name, "skipped", 0.0))
                continue
            # The downstream pipeline replaces the Bazel version, so tasks that
            # differ only in it are duplicates.
            key = repr(
                sorted(
                    (k, repr(v)) for k, v in task.items() if k not in ("bazel", "name")
                )
            )
            if key in seen:
                results.append((name, "duplicate", 0.0))
                continue
            seen.add(key)

        header = _header(name, task)
        _group(f"--- :bazel: {header}")
        start = time.monotonic()
        status = "passed"
        cleanup_failed = False
        try:
            _run_task(bazelci, args.platform, task, downstream)
        except _StepFailed as e:
            status = f"FAILED: {e.step}, exit code {e.returncode}"
            cleanup_failed = isinstance(e, _CleanupFailed)
            # Expands the group of the failed step.
            print("^^^ +++", flush=True)
            print(f":x: {header}: {status}", flush=True)
        results.append((name, status, time.monotonic() - start))
        if cleanup_failed:
            # The remaining tasks would run on a dirty checkout.
            break

    for name, _ in tasks[len(results) :]:
        results.append((name, "FAILED: not run, checkout not restored", 0.0))

    _group("+++ :clipboard: Summary")
    for name, status, seconds in results:
        print(f"{seconds:7.0f}s  {status:34}  {name}", flush=True)
    return 1 if any(s.startswith("FAILED") for _, s, _ in results) else 0


if __name__ == "__main__":
    sys.exit(main())
