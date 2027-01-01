#!/usr/bin/env python3
"""Runs a group of BazelCI tasks one after another in a single CI job.

BazelCI starts one job per task. For the short BCR and example tasks most of
a job is agent startup, checkout and Bazel setup, so this script runs the
tasks of a group that match one platform sequentially instead. It reuses the
flags of the downloaded `bazelci.py` (remote cache, BES, startup flags), so a
task runs the same `bazel build`, `bazel test` and `bazel coverage` commands
as it would as a separate job.

It keeps running later tasks after a task failure unless checkout cleanup
(`git checkout` or `git clean`) fails, in which case it stops the group and
marks remaining tasks failed as not run so no task executes on a dirty
checkout. In Bazel downstream pipelines, it skips tasks with
`skip_in_bazel_downstream_pipeline` and duplicate tasks that differ only in
`bazel` or `name`. It prints a summary and exits non-zero if any task failed.

Usage:
    ./.bazelci/run_sequential.py --group=bcr --platform=ubuntu2204

Input: the `.sequential_tasks` mapping of `.bazelci/presubmit.yml`, which maps
a group name to BazelCI task definitions. Every task must set
`working_directory` to a relative subdirectory inside the repository root. A
task runs on `--platform` if its `platform` is that platform or
`${{ platform }}` (when `--platform` is in `matrix.platform`). A task with
`bazel: ${{ bazel }}` runs once per `bazel` value of the top-level `matrix`.
Note: `--overwrite_bazel_version` is not forwarded separately because
`bazelci.py` does not expose a flag indicating it was set; downstream runs
preserve `USE_BAZEL_VERSION`.
"""

from __future__ import annotations

import argparse
import contextlib
import importlib.util
import os
import pathlib
import re
import shlex
import subprocess
import sys
import time
from collections.abc import Iterable, Iterator, Mapping, Sequence
from typing import Protocol, TypedDict, cast

import yaml

_REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent
_PRESUBMIT = _REPO_ROOT / ".bazelci" / "presubmit.yml"
# Where the Linux jobs of BazelCI mount the Buildkite checkout in the container.
_DOCKER_WORKDIR = pathlib.Path("/workdir")
_PLATFORM_PLACEHOLDER = "${{ platform }}"
_BAZEL_PLACEHOLDER = "${{ bazel }}"
_DESCRIPTION = (__doc__ or "Runs a group of BazelCI tasks sequentially.").splitlines()[
    0
]

_IPV6_ENV_VARS = (
    # keep-sorted start
    "COURSIER_OPTS",
    "JAVA_TOOL_OPTIONS",
    "SSL_CERT_FILE",
    # keep-sorted end
)

_SUPPORTED_TASK_KEYS = frozenset(
    {
        # keep-sorted start
        "batch_commands",
        "bazel",
        "build_flags",
        "build_targets",
        "coverage_flags",
        "coverage_targets",
        "environment",
        "name",
        "platform",
        "shell_commands",
        "skip_in_bazel_downstream_pipeline",
        "skip_use_bazel_version_for_test",
        "test_flags",
        "test_targets",
        "working_directory",
        # keep-sorted end
    }
)


def _bazelci() -> _BazelCI:
    """Loads the downloaded `bazelci.py` without mutating `sys.path`.

    In Bazel downstream and migration pipelines, `bazelci.py` downloads itself
    into `BUILDKITE_BUILD_CHECKOUT_PATH` and then clones and `chdir`s into a
    separate repository checkout, so `_REPO_ROOT` does not contain `bazelci.py`.
    The Linux jobs run in a container without that variable, where the checkout
    is `_DOCKER_WORKDIR`.

    Returns:
        The loaded `bazelci` module.
    """
    candidates: list[pathlib.Path] = []
    checkout = os.environ.get("BUILDKITE_BUILD_CHECKOUT_PATH")
    if checkout:
        candidates.append(pathlib.Path(checkout) / "bazelci.py")
    candidates.append(_REPO_ROOT / "bazelci.py")
    candidates.append(_DOCKER_WORKDIR / "bazelci.py")

    script_path: pathlib.Path | None = None
    for candidate in candidates:
        if candidate.is_file():
            script_path = candidate
            break
    if script_path is None:
        searched = ", ".join(str(path) for path in candidates)
        raise FileNotFoundError(f"Could not find bazelci.py (searched: {searched})")

    spec = importlib.util.spec_from_file_location("bazelci", script_path)
    assert spec is not None and spec.loader is not None  # type assert
    module = importlib.util.module_from_spec(spec)
    # Register before exec so helpers imported by bazelci (e.g. collect_metrics)
    # find the loaded module via `import bazelci`.
    sys.modules["bazelci"] = module
    spec.loader.exec_module(module)
    return cast("_BazelCI", module)


def _validate_task(task_id: str, task: Mapping[str, object]) -> None:
    """Validates that a task uses only keys implemented by this runner.

    Args:
        task_id: Identifier of the task in `.sequential_tasks`.
        task: Raw task configuration mapping.
    """
    unsupported = sorted(task.keys() - _SUPPORTED_TASK_KEYS)
    if unsupported:
        keys = ", ".join(unsupported)
        raise ValueError(f"Task {task_id!r} uses unsupported keys: {keys}")


def _resolve_working_dir(task: _TaskConfig) -> pathlib.Path:
    """Resolves a task's `working_directory` strictly inside `_REPO_ROOT`.

    Requiring a subdirectory prevents `git clean` from deleting CI scripts such
    as `bazelci.py` and `collect_metrics.py` downloaded into `_REPO_ROOT`.

    Args:
        task: Task configuration containing `working_directory`.

    Returns:
        Resolved path to the task's working directory.
    """
    raw = task.get("working_directory")
    if not raw:
        raise ValueError("Sequential task must specify `working_directory`")
    if os.path.isabs(raw):
        raise ValueError(
            f"`working_directory` must be relative to the repository root: {raw!r}"
        )
    repo_root = _REPO_ROOT.resolve()
    resolved = (repo_root / raw).resolve()
    if resolved == repo_root or repo_root not in resolved.parents:
        raise ValueError(
            f"`working_directory` must be a subdirectory inside {repo_root}: {raw!r}"
        )
    return resolved


def _expand(
    group: Mapping[str, _TaskConfig], matrix: _MatrixConfig, platform: str
) -> list[tuple[str, _TaskConfig]]:
    """Returns `(name, task)` for each task of `group` that runs on `platform`.

    Args:
        group: Mapping of task IDs to task definitions in `.sequential_tasks`.
        matrix: Top-level `matrix` section of `.bazelci/presubmit.yml`.
        platform: Target BazelCI platform name.

    Returns:
        Expanded list of `(display_name, task_config)` pairs.
    """
    if matrix.get("exclude"):
        raise ValueError("`matrix.exclude` is not supported by run_sequential.py")
    matrix_platforms = set(matrix.get("platform", []))
    tasks: list[tuple[str, _TaskConfig]] = []
    for task_id, task in group.items():
        _validate_task(task_id, task)
        task_platform = task.get("platform")
        matches_placeholder = (
            task_platform == _PLATFORM_PLACEHOLDER and platform in matrix_platforms
        )
        if task_platform != platform and not matches_placeholder:
            continue
        versions: Sequence[str | None] = [None]
        if task.get("bazel") == _BAZEL_PLACEHOLDER:
            versions = matrix["bazel"]
        for version in versions:
            expanded = cast("_TaskConfig", dict(task, platform=platform))
            if version is not None:
                expanded["bazel"] = version
            name = str(expanded.get("name", task_id))
            bazel_version = expanded.get("bazel")
            if bazel_version is not None:
                name = name.format(bazel=bazel_version)
            tasks.append((name, expanded))
    return tasks


def _targets(targets: Sequence[str]) -> list[str]:
    """Prefixes a target list with `--`, removing any inner `--` separator.

    Args:
        targets: Target patterns from a task definition.

    Returns:
        Argument list beginning with `--`.
    """
    return ["--"] + [t for t in targets if t != "--"]


@contextlib.contextmanager
def _chdir(path: pathlib.Path) -> Iterator[None]:
    """Temporarily changes the process working directory to `path`.

    Args:
        path: Directory to enter.

    Yields:
        Nothing; restores the previous working directory on exit.
    """
    old = os.getcwd()
    os.chdir(path)
    try:
        yield
    finally:
        os.chdir(old)


def _group(header: str) -> None:
    """Starts a Buildkite log group; `---` is collapsed, `+++` expanded.

    Args:
        header: Buildkite log group header line.
    """
    print(f"\n{header}\n", flush=True)


def _run_step(step: str, args: Sequence[str], *, env: Mapping[str, str]) -> None:
    """Runs a subprocess command after logging it; raises `_StepFailed`.

    Args:
        step: Human-readable step name (e.g. `Build`).
        args: Command and arguments executed without a shell.
        env: Environment variables for the subprocess.
    """
    print("\n$ " + shlex.join(args), flush=True)
    try:
        subprocess.run(args, check=True, env=env)
    except subprocess.CalledProcessError as e:
        raise _StepFailed(step, e.returncode) from e


def _run_shell_step(
    step: str, display: str, script: str, *, env: Mapping[str, str]
) -> None:
    """Runs a shell snippet after logging it; raises `_StepFailed`.

    Args:
        step: Human-readable step name (e.g. `Setup`).
        display: Command line printed after `$ `.
        script: Shell or batch script text from checked-in `presubmit.yml`.
        env: Environment variables for the subprocess.
    """
    print(f"\n$ {display}", flush=True)
    try:
        # Commands come from checked-in `.bazelci/presubmit.yml` and use shell
        # syntax such as `>>`. `bazelci.execute_*_commands` cannot be reused
        # directly because it does not accept a per-task `env`.
        subprocess.run(script, check=True, shell=True, env=env)
    except subprocess.CalledProcessError as e:
        raise _StepFailed(step, e.returncode) from e


def _build_env(
    bazelci: _BazelCI, platform: str, task: _TaskConfig, downstream: bool
) -> tuple[dict[str, str], list[str]]:
    """Builds the per-task subprocess environment and `--test_env` flags.

    Args:
        bazelci: Loaded `bazelci` module.
        platform: Target BazelCI platform name.
        task: Expanded task configuration.
        downstream: Whether running in Bazel's downstream pipeline.

    Returns:
        Tuple of `(env, test_env_flags)`.
    """
    env = dict(os.environ)
    # In the Bazel downstream pipeline, USE_BAZEL_VERSION already points at the
    # Bazel under test.
    if not downstream and task.get("bazel"):
        env["USE_BAZEL_VERSION"] = str(task["bazel"])

    for key, value in task.get("environment", {}).items():
        upper_key = key.upper()
        if (
            upper_key.startswith(bazelci.PROTECTED_ENV_VAR_PREFIXES)
            or upper_key in bazelci.PROTECTED_ENV_VARS
        ):
            print(
                f"Ignoring protected environment variable from task config: {key}",
                flush=True,
            )
            continue
        env[key] = os.path.expandvars(str(value))

    test_env_vars = [
        "LocalAppData" if platform == "windows" else "HOME",
        "BAZELISK_USER_AGENT",
    ]
    if "USE_BAZEL_VERSION" in env and not task.get(
        "skip_use_bazel_version_for_test", False
    ):
        test_env_vars.append("USE_BAZEL_VERSION")
    # Match bazelci.py: forward non-empty IPv6/TLS settings to tests.
    for var in _IPV6_ENV_VARS:
        if env.get(var):
            test_env_vars.append(var)
    return env, [f"--test_env={var}" for var in test_env_vars]


def _run_setup(platform: str, task: _TaskConfig, env: Mapping[str, str]) -> bool:
    """Runs a task's `batch_commands` or `shell_commands` if configured.

    Args:
        platform: Target BazelCI platform name.
        task: Expanded task configuration.
        env: Environment variables for the subprocess.

    Returns:
        True if any setup commands were executed, False otherwise.
    """
    if platform == "windows":
        commands = task.get("batch_commands", [])
        if not commands:
            return False
        # Join with `&&` so cmd.exe stops on the first failure (matching
        # `set -e` on POSIX); upstream `bazelci.execute_batch_commands` uses `&`.
        display = " && ".join(commands)
        script = display
    else:
        commands = task.get("shell_commands", [])
        if not commands:
            return False
        display = "; ".join(commands)
        script = "\n".join(["set -e", *commands])
    _run_shell_step("Setup", display, script, env=env)
    return True


def _run_bazel(
    bazelci: _BazelCI,
    platform: str,
    step: str,
    command: str,
    flags: Sequence[str],
    test_env: Sequence[str],
    targets: Sequence[str],
    env: Mapping[str, str],
    extra: Sequence[str] = (),
) -> None:
    """Runs one Bazel command with flags computed by `bazelci.py`.

    Args:
        bazelci: Loaded `bazelci` module.
        platform: Target BazelCI platform name.
        step: Human-readable step name (e.g. `Build`, `Tests`, `Coverage`).
        command: Bazel subcommand (`build`, `test`, or `coverage`).
        flags: Task-specific flattened flags.
        test_env: `--test_env=...` flags shared across commands.
        targets: Target patterns to pass after `--`.
        env: Environment variables for the subprocess.
        extra: Additional flags prepended before `bazelci.compute_flags()`.
    """
    combined = [*flags, *test_env]
    if any("$OUTPUT_BASE" in flag for flag in combined):
        raise ValueError(
            "`$OUTPUT_BASE` in task flags is not supported because "
            "`bazelci.get_output_base()` reads `os.environ` instead of per-task `env`"
        )
    all_flags = list(extra) + bazelci.compute_flags(
        platform,
        combined,
        # BEP upload and flaky-test annotations are not used for sequential runs.
        bep_file=None,
        bazel_binary="bazel",
        enable_remote_cache=True,
    )
    args = [
        "bazel",
        *bazelci.bazelisk_flags(),
        *bazelci.common_startup_flags(),
        command,
        *all_flags,
        *_targets(targets),
    ]
    _run_step(step, args, env=env)


def _run_cleanup(
    bazelci: _BazelCI, env: Mapping[str, str], started_bazel: bool
) -> None:
    """Shuts down Bazel (if started) and restores the working directory.

    Each task gets a fresh Bazel server and a clean working directory, as it
    would in its own job; setup commands such as `echo ... >> .bazelrc` or
    `gazelle update` edit files.

    Args:
        bazelci: Loaded `bazelci` module.
        env: Environment variables for the subprocess.
        started_bazel: Whether setup or a Bazel step may have started a server.
    """
    if started_bazel:
        # Best-effort: `check=False` and catching `OSError` ensure git cleanup
        # still runs and never masks an earlier task failure (e.g. if Bazel
        # failed to launch).
        try:
            shutdown = subprocess.run(
                ["bazel", *bazelci.common_startup_flags(), "shutdown"],
                check=False,
                env=env,
            )
        except OSError as e:
            print(f"Warning: failed to launch bazel shutdown: {e}", flush=True)
        else:
            if shutdown.returncode:
                print(
                    f"Warning: bazel shutdown exited with code {shutdown.returncode}",
                    flush=True,
                )

    cleanup_commands = (
        ["git", "checkout", "--", "."],
        [
            "git",
            "clean",
            # Required when `clean.requireForce` is enabled (the default).
            "--force",
            "--quiet",
            # No long form: remove untracked directories.
            "-d",
            # No long form: also remove ignored files (e.g. `MODULE.bazel.lock`,
            # leftover `vendor/`), matching `bazelci.py`.
            "-x",
            # Skip Bazel convenience symlinks/junctions: on Windows, `git clean
            # -d -x` traverses NTFS junctions like `bazel-bzlmod`, recursing
            # through `external/rules_python~` back into the checkout.
            "--exclude=bazel-*",
            "--",
            ".",
        ],
    )
    for cmd in cleanup_commands:
        returncode = subprocess.run(cmd, check=False).returncode
        if returncode:
            raise _CleanupFailed(" ".join(cmd[:2]), returncode)


def _run_task(
    bazelci: _BazelCI, platform: str, task: _TaskConfig, downstream: bool
) -> None:
    """Runs one task like `bazelci.py runner` does; raises `_StepFailed`.

    Args:
        bazelci: Loaded `bazelci` module.
        platform: Target BazelCI platform name.
        task: Expanded task configuration.
        downstream: Whether running in Bazel's downstream pipeline.
    """
    working_dir = _resolve_working_dir(task)
    env, test_env = _build_env(bazelci, platform, task, downstream)
    started_bazel = False
    primary_error: _StepFailed | None = None
    fatal_error = False

    with _chdir(working_dir):
        try:
            setup_key = "batch_commands" if platform == "windows" else "shell_commands"
            if task.get(setup_key):
                started_bazel = True
                _run_setup(platform, task, env)

            build_targets = task.get("build_targets")
            if build_targets:
                started_bazel = True
                _run_bazel(
                    bazelci,
                    platform,
                    "Build",
                    "build",
                    bazelci.flatten(task.get("build_flags", ())),
                    test_env,
                    build_targets,
                    env,
                )

            test_targets = task.get("test_targets")
            if test_targets:
                started_bazel = True
                extra = [
                    # Matches `bazelci.execute_bazel_test`.
                    "--flaky_test_attempts=3",
                    "--build_tests_only",
                    "--local_test_jobs=" + bazelci.concurrent_test_jobs(platform),
                    # Sequential runs do not upload BEP test logs, so print
                    # failing test output even if a workspace `.bazelrc` omits it.
                    "--test_output=errors",
                ]
                if platform != "windows":
                    # Match bazelci.py: Bazel requires `--sandbox_writable_path`
                    # to exist beforehand, and the outer job has no `test_targets`.
                    cache_dir = bazelci.get_bazelisk_cache_directory()
                    os.makedirs(cache_dir, mode=0o755, exist_ok=True)
                    extra.append(f"--sandbox_writable_path={cache_dir}")
                if bazelci.is_trueish(
                    os.getenv(bazelci.DISABLE_TEST_CACHE_ENV_VAR, "")
                ):
                    extra.append("--nocache_test_results")
                _run_bazel(
                    bazelci,
                    platform,
                    "Tests",
                    "test",
                    bazelci.flatten(task.get("test_flags", ())),
                    test_env,
                    test_targets,
                    env,
                    extra,
                )

            coverage_targets = task.get("coverage_targets")
            if coverage_targets:
                started_bazel = True
                _run_bazel(
                    bazelci,
                    platform,
                    "Coverage",
                    "coverage",
                    bazelci.flatten(task.get("coverage_flags", ())),
                    test_env,
                    coverage_targets,
                    env,
                    [
                        "--build_tests_only",
                        "--local_test_jobs=" + bazelci.concurrent_test_jobs(platform),
                        "--test_output=errors",
                    ],
                )
        except _StepFailed as e:
            primary_error = e
            raise
        except BaseException:
            fatal_error = True
            raise
        finally:
            try:
                _run_cleanup(bazelci, env, started_bazel)
            except _CleanupFailed as cleanup_error:
                if not fatal_error:
                    if primary_error is not None:
                        raise _CleanupFailed(
                            cleanup_error.step,
                            cleanup_error.returncode,
                            primary=primary_error,
                        ) from primary_error
                    raise


def _downstream_skip_reason(task: _TaskConfig, seen: set[str]) -> str | None:
    """Returns why a task should be skipped in a downstream pipeline, or None.

    Args:
        task: Expanded task configuration.
        seen: Set of deduplication keys for tasks already scheduled.

    Returns:
        `"skipped"`, `"duplicate"`, or `None` when the task should run.
    """
    if task.get("skip_in_bazel_downstream_pipeline"):
        return "skipped"
    # The downstream pipeline replaces the Bazel version, so tasks that differ
    # only in `bazel` or `name` are duplicates.
    key = repr(
        sorted((k, repr(v)) for k, v in task.items() if k not in ("bazel", "name"))
    )
    if key in seen:
        return "duplicate"
    seen.add(key)
    return None


def _header(name: str, task: _TaskConfig, downstream: bool) -> str:
    """Returns e.g. `Gazelle BCR / Bazel 8.x / <dir>` for a task.

    The name without its Bazel version is the family, e.g. `Gazelle: BCR,
    Bazel {bazel}` becomes `Gazelle BCR`. A task without `bazel` displays
    `USE_BAZEL_VERSION` if set, or `latest` (as `bazelci.py` uses); downstream
    runs display `downstream`.

    Args:
        name: Expanded task display name.
        task: Expanded task configuration.
        downstream: Whether running in Bazel's downstream pipeline.

    Returns:
        Formatted Buildkite log group title.
    """
    family = re.sub(r"[,:]?\s*Bazel \d\S*$", "", name).replace(": ", " ")
    if downstream:
        version = "downstream"
    else:
        version = str(
            task.get("bazel") or os.environ.get("USE_BAZEL_VERSION") or "latest"
        )
    return f"{family} / Bazel {version} / {task.get('working_directory', '.')}"


class _BazelCI(Protocol):
    """Subset of `bazelci.py` helpers used by this runner."""

    DISABLE_TEST_CACHE_ENV_VAR: str
    PROTECTED_ENV_VAR_PREFIXES: tuple[str, ...]
    PROTECTED_ENV_VARS: tuple[str, ...]

    def bazelisk_flags(self) -> list[str]: ...

    def common_startup_flags(self) -> list[str]: ...

    def compute_flags(
        self,
        platform: str,
        flags: list[str],
        bep_file: str | None,
        bazel_binary: str,
        enable_remote_cache: bool = False,
    ) -> list[str]: ...

    def concurrent_test_jobs(self, platform: str) -> str: ...

    def flatten(self, seq: Iterable[object]) -> list[str]: ...

    def get_bazelisk_cache_directory(self) -> str: ...

    def is_downstream_pipeline(self) -> bool: ...

    def is_trueish(self, value: str | None) -> bool: ...


class _MatrixConfig(TypedDict, total=False):
    """Top-level `matrix` config in `.bazelci/presubmit.yml`.

    See https://github.com/bazelbuild/continuous-integration/blob/master/buildkite/README.md
    """

    bazel: list[str]
    exclude: list[object]
    platform: list[str]


class _TaskConfig(TypedDict, total=False):
    """Task definition in `.bazelci/presubmit.yml`.

    See https://github.com/bazelbuild/continuous-integration/blob/master/buildkite/README.md
    """

    batch_commands: list[str]
    bazel: str
    build_flags: dict[str, None] | list[str]
    build_targets: list[str]
    coverage_flags: dict[str, None] | list[str]
    coverage_targets: list[str]
    environment: dict[str, object]
    name: str
    platform: str
    shell_commands: list[str]
    skip_in_bazel_downstream_pipeline: str | bool
    skip_use_bazel_version_for_test: bool
    test_flags: dict[str, None] | list[str]
    test_targets: list[str]
    working_directory: str


class _StepFailed(Exception):
    """A step of a task, such as `Build`, exited with a non-zero code.

    Kept as a carrier instead of `Exception.add_note()` because host `python3`
    on `ubuntu2204` is Python 3.10.
    """

    def __init__(self, step: str, returncode: int):
        super().__init__(f"{step} failed with exit code {returncode}")
        # The name of the failed step, e.g. `Build`.
        self.step = step
        # The exit code of the failed command.
        self.returncode = returncode


class _CleanupFailed(_StepFailed):
    """The checkout could not be restored after a task."""

    def __init__(
        self, step: str, returncode: int, *, primary: _StepFailed | None = None
    ):
        super().__init__(step, returncode)
        # Earlier task failure that occurred before cleanup failed, if any.
        self.primary = primary


def main(argv: list[str] | None = None) -> int:
    """CLI entry point for running a sequential task group."""
    parser = argparse.ArgumentParser(description=_DESCRIPTION)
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
    results: list[tuple[str, str, float]] = []
    seen: set[str] = set()
    for name, task in tasks:
        if downstream:
            skip_reason = _downstream_skip_reason(task, seen)
            if skip_reason is not None:
                results.append((name, skip_reason, 0.0))
                continue

        header = _header(name, task, downstream)
        _group(f"--- :bazel: {header}")
        start = time.monotonic()
        status = "passed"
        cleanup_failed = False
        try:
            _run_task(bazelci, args.platform, task, downstream)
        except _StepFailed as e:
            if isinstance(e, _CleanupFailed) and e.primary is not None:
                status = (
                    f"FAILED: {e.primary.step} (exit {e.primary.returncode}); "
                    f"cleanup {e.step} (exit {e.returncode})"
                )
            else:
                status = f"FAILED: {e.step}, exit code {e.returncode}"
            cleanup_failed = isinstance(e, _CleanupFailed)
            # Expands the group of the failed task.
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
