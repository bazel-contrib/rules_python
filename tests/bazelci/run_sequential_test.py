"""Unit tests for `.bazelci/run_sequential.py`."""

from __future__ import annotations

import pathlib
import subprocess
import sys
from collections.abc import Iterable
from unittest import mock

import pytest
import run_sequential
import yaml


def _make_bazelci(
    *,
    downstream: bool = False,
    cache_dir: str = "/tmp/bazelisk_cache",
    bazelisk_flags: list[str] | None = None,
    startup_flags: list[str] | None = None,
    disable_test_cache: bool = False,
) -> _FakeBazelCI:
    return _FakeBazelCI(
        downstream=downstream,
        cache_dir=cache_dir,
        bazelisk_flags=bazelisk_flags or [],
        startup_flags=startup_flags or [],
        disable_test_cache=disable_test_cache,
    )


def _ok_result() -> subprocess.CompletedProcess[bytes]:
    return subprocess.CompletedProcess(args=[], returncode=0)


def _write_yaml(path: pathlib.Path, data: object) -> None:
    with path.open("w", encoding="utf-8") as stream:
        yaml.safe_dump(data, stream, sort_keys=False)


def test_bazelci_prefers_buildkite_checkout_and_keeps_sys_path(
    tmp_path: pathlib.Path,
) -> None:
    checkout = tmp_path / "checkout"
    repo = tmp_path / "repo"
    checkout.mkdir()
    repo.mkdir()
    (checkout / "bazelci.py").write_text("SOURCE = 'checkout'\n", encoding="utf-8")
    (repo / "bazelci.py").write_text("SOURCE = 'repo'\n", encoding="utf-8")
    before_path = list(sys.path)

    with mock.patch.object(run_sequential, "_REPO_ROOT", repo), mock.patch.dict(
        "os.environ", {"BUILDKITE_BUILD_CHECKOUT_PATH": str(checkout)}, clear=True
    ), mock.patch.dict(sys.modules, {}, clear=False):
        sys.modules.pop("bazelci", None)
        module = run_sequential._bazelci()
        assert vars(module)["SOURCE"] == "checkout"
        assert sys.modules["bazelci"] is module

    assert sys.path == before_path


def test_bazelci_falls_back_to_repo_root(tmp_path: pathlib.Path) -> None:
    (tmp_path / "bazelci.py").write_text("SOURCE = 'repo'\n", encoding="utf-8")

    with mock.patch.object(run_sequential, "_REPO_ROOT", tmp_path), mock.patch.dict(
        "os.environ", {}, clear=True
    ), mock.patch.dict(sys.modules, {}, clear=False):
        sys.modules.pop("bazelci", None)
        module = run_sequential._bazelci()
        assert vars(module)["SOURCE"] == "repo"


def test_bazelci_falls_back_to_docker_workdir(tmp_path: pathlib.Path) -> None:
    repo = tmp_path / "repo"
    workdir = tmp_path / "workdir"
    repo.mkdir()
    workdir.mkdir()
    (workdir / "bazelci.py").write_text("SOURCE = 'workdir'\n", encoding="utf-8")

    with mock.patch.object(run_sequential, "_REPO_ROOT", repo), mock.patch.object(
        run_sequential, "_DOCKER_WORKDIR", workdir
    ), mock.patch.dict("os.environ", {}, clear=True), mock.patch.dict(
        sys.modules, {}, clear=False
    ):
        sys.modules.pop("bazelci", None)
        module = run_sequential._bazelci()
        assert vars(module)["SOURCE"] == "workdir"


def test_bazelci_missing_raises(tmp_path: pathlib.Path) -> None:
    with mock.patch.object(run_sequential, "_REPO_ROOT", tmp_path), mock.patch.object(
        run_sequential, "_DOCKER_WORKDIR", tmp_path
    ), mock.patch.dict("os.environ", {}, clear=True), pytest.raises(
        FileNotFoundError, match="bazelci.py"
    ):
        run_sequential._bazelci()


def test_expand_filters_platform_and_expands_bazel() -> None:
    matrix: run_sequential._MatrixConfig = {
        "platform": ["ubuntu2204", "windows"],
        "bazel": ["7.x", "8.x"],
    }
    group: dict[str, run_sequential._TaskConfig] = {
        "bcr": {
            "name": "BCR: Bazel {bazel}",
            "platform": "${{ platform }}",
            "bazel": "${{ bazel }}",
            "working_directory": "examples/bzlmod",
        },
        "pinned": {
            "name": "Pinned: Bazel {bazel}",
            "platform": "ubuntu2204",
            "bazel": "9.x",
            "working_directory": "examples/pip_parse",
        },
        "plain": {
            "name": "Plain",
            "platform": "windows",
            "working_directory": "examples/pip_parse",
        },
    }

    expanded = run_sequential._expand(group, matrix, "ubuntu2204")

    assert [name for name, _ in expanded] == [
        "BCR: Bazel 7.x",
        "BCR: Bazel 8.x",
        "Pinned: Bazel 9.x",
    ]
    assert expanded[0][1]["platform"] == "ubuntu2204"
    assert expanded[0][1]["bazel"] == "7.x"


def test_expand_ignores_placeholder_for_unknown_platform() -> None:
    matrix: run_sequential._MatrixConfig = {
        "platform": ["ubuntu2204"],
        "bazel": ["8.x"],
    }
    group: dict[str, run_sequential._TaskConfig] = {
        "bcr": {
            "platform": "${{ platform }}",
            "working_directory": "examples/bzlmod",
        }
    }

    assert run_sequential._expand(group, matrix, "unknown") == []


def test_expand_rejects_unsupported_key_and_matrix_exclude() -> None:
    with pytest.raises(ValueError, match="unsupported keys: shards"):
        run_sequential._validate_task("bad", {"platform": "ubuntu2204", "shards": 2})

    matrix_with_exclude: run_sequential._MatrixConfig = {
        "platform": ["ubuntu2204"],
        "bazel": ["8.x"],
        "exclude": [{"platform": "ubuntu2204"}],
    }
    with pytest.raises(ValueError, match="matrix.exclude"):
        run_sequential._expand({}, matrix_with_exclude, "ubuntu2204")


@pytest.mark.parametrize(
    "raw",
    [None, "", ".", "..", "../outside", "/abs/path"],
)
def test_resolve_working_dir_rejects_invalid_paths(
    tmp_path: pathlib.Path, raw: str | None
) -> None:
    task: run_sequential._TaskConfig = {}
    if raw is not None:
        task["working_directory"] = raw
    with mock.patch.object(run_sequential, "_REPO_ROOT", tmp_path), pytest.raises(
        ValueError, match="working_directory"
    ):
        run_sequential._resolve_working_dir(task)


def test_build_env_filters_protected_and_forwards_ipv6() -> None:
    bazelci = _make_bazelci()
    task: run_sequential._TaskConfig = {
        "bazel": "8.x",
        "environment": {
            "BUILDKITE_SECRET": "override",
            "bazelci_github_ref": "evil",
            "CUSTOM": "$BASE_VAL/sub",
        },
    }
    base_env = {
        "BASE_VAL": "/opt",
        "BUILDKITE_SECRET": "keep",
        "SSL_CERT_FILE": "/etc/ssl/cert.pem",
        "COURSIER_OPTS": "",
    }
    with mock.patch.dict("os.environ", base_env, clear=True):
        env, test_env = run_sequential._build_env(
            bazelci, "ubuntu2204", task, downstream=False
        )

    assert env["USE_BAZEL_VERSION"] == "8.x"
    assert env["BUILDKITE_SECRET"] == "keep"
    assert "bazelci_github_ref" not in env
    assert env["CUSTOM"] == "/opt/sub"
    assert test_env == [
        "--test_env=HOME",
        "--test_env=BAZELISK_USER_AGENT",
        "--test_env=USE_BAZEL_VERSION",
        "--test_env=SSL_CERT_FILE",
    ]


def test_build_env_downstream_and_skip_use_bazel_version() -> None:
    bazelci = _make_bazelci(downstream=True)
    task: run_sequential._TaskConfig = {
        "bazel": "7.x",
        "skip_use_bazel_version_for_test": True,
    }
    with mock.patch.dict("os.environ", {"USE_BAZEL_VERSION": "/tmp/but"}, clear=True):
        env, test_env = run_sequential._build_env(
            bazelci, "windows", task, downstream=True
        )

    assert env["USE_BAZEL_VERSION"] == "/tmp/but"
    assert test_env == ["--test_env=LocalAppData", "--test_env=BAZELISK_USER_AGENT"]


def test_header_formats_variants() -> None:
    with mock.patch.dict("os.environ", {}, clear=True):
        assert (
            run_sequential._header(
                "Gazelle: BCR, Bazel 8.x",
                {"bazel": "8.x", "working_directory": "gazelle/examples/x"},
                downstream=False,
            )
            == "Gazelle BCR / Bazel 8.x / gazelle/examples/x"
        )
        assert (
            run_sequential._header(
                "examples/pip_parse: Ubuntu",
                {"working_directory": "examples/pip_parse"},
                downstream=False,
            )
            == "examples/pip_parse Ubuntu / Bazel latest / examples/pip_parse"
        )
        assert (
            run_sequential._header(
                "BCR: Bazel 7.x",
                {"bazel": "7.x", "working_directory": "examples/bzlmod"},
                downstream=True,
            )
            == "BCR / Bazel downstream / examples/bzlmod"
        )

    with mock.patch.dict("os.environ", {"USE_BAZEL_VERSION": "9.1.0"}, clear=True):
        assert (
            run_sequential._header(
                "examples/pip_parse: Ubuntu",
                {"working_directory": "examples/pip_parse"},
                downstream=False,
            )
            == "examples/pip_parse Ubuntu / Bazel 9.1.0 / examples/pip_parse"
        )


def test_run_task_creates_cache_dir_passes_test_flags_and_cleans(
    tmp_path: pathlib.Path,
) -> None:
    workdir = tmp_path / "examples" / "pip_parse"
    workdir.mkdir(parents=True)
    cache_dir = tmp_path / "bazelisk_cache"
    bazelci = _make_bazelci(cache_dir=str(cache_dir), disable_test_cache=True)
    task: run_sequential._TaskConfig = {
        "working_directory": "examples/pip_parse",
        "shell_commands": ["echo one", "echo two"],
        "build_flags": {"--keep_going": None},
        "build_targets": ["//..."],
        "test_flags": {"--keep_going": None},
        "test_targets": ["--", "//..."],
    }
    calls: list[tuple[object, bool]] = []

    def fake_run(args, **kwargs):
        calls.append((args, kwargs.get("shell", False)))
        return _ok_result()

    with mock.patch.object(run_sequential, "_REPO_ROOT", tmp_path), mock.patch.dict(
        "os.environ", {"DISABLE_TEST_CACHE": "1"}, clear=True
    ), mock.patch.object(subprocess, "run", side_effect=fake_run):
        run_sequential._run_task(bazelci, "ubuntu2204", task, downstream=False)

    assert cache_dir.is_dir()
    assert calls[0] == ("set -e\necho one\necho two", True)
    test_cmd = calls[2][0]
    assert isinstance(test_cmd, list)
    assert "--test_output=errors" in test_cmd
    assert "--flaky_test_attempts=3" in test_cmd
    assert f"--sandbox_writable_path={cache_dir}" in test_cmd
    assert "--nocache_test_results" in test_cmd
    assert test_cmd[-2:] == ["--", "//..."]
    assert calls[-3][0] == ["bazel", "shutdown"]
    assert calls[-2][0] == ["git", "checkout", "--", "."]
    assert calls[-1][0] == [
        "git",
        "clean",
        "--force",
        "--quiet",
        "-d",
        "-x",
        "--exclude=bazel-*",
        "--",
        ".",
    ]


def test_run_task_windows_joins_batch_commands_with_and(
    tmp_path: pathlib.Path,
) -> None:
    (tmp_path / "examples" / "bzlmod").mkdir(parents=True)
    bazelci = _make_bazelci()
    task: run_sequential._TaskConfig = {
        "working_directory": "examples/bzlmod",
        "batch_commands": ["echo one", "echo two"],
    }
    recorded: list[tuple[object, bool]] = []

    def fake_run(args, **kwargs):
        recorded.append((args, kwargs.get("shell", False)))
        return _ok_result()

    with mock.patch.object(run_sequential, "_REPO_ROOT", tmp_path), mock.patch.object(
        subprocess, "run", side_effect=fake_run
    ):
        run_sequential._run_task(bazelci, "windows", task, downstream=False)

    assert recorded[0] == ("echo one && echo two", True)


def test_run_task_preserves_primary_error_when_cleanup_fails(
    tmp_path: pathlib.Path,
) -> None:
    (tmp_path / "examples" / "bzlmod").mkdir(parents=True)
    bazelci = _make_bazelci()
    task: run_sequential._TaskConfig = {
        "working_directory": "examples/bzlmod",
        "build_targets": ["//..."],
    }

    def fake_run(args, **kwargs):
        if isinstance(args, list) and "build" in args:
            raise subprocess.CalledProcessError(1, args)
        if isinstance(args, list) and args[:2] == ["bazel", "shutdown"]:
            return subprocess.CompletedProcess(args=args, returncode=2)
        if isinstance(args, list) and args[:2] == ["git", "checkout"]:
            return subprocess.CompletedProcess(args=args, returncode=128)
        return _ok_result()

    with mock.patch.object(run_sequential, "_REPO_ROOT", tmp_path), mock.patch.object(
        subprocess, "run", side_effect=fake_run
    ), pytest.raises(run_sequential._CleanupFailed) as exc_info:
        run_sequential._run_task(bazelci, "ubuntu2204", task, downstream=False)

    assert exc_info.value.step == "git checkout"
    assert exc_info.value.returncode == 128
    assert exc_info.value.primary is not None
    assert exc_info.value.primary.step == "Build"
    assert exc_info.value.primary.returncode == 1


def test_run_task_continues_git_cleanup_when_bazel_shutdown_raises_oserror(
    tmp_path: pathlib.Path,
) -> None:
    (tmp_path / "examples" / "bzlmod").mkdir(parents=True)
    bazelci = _make_bazelci()
    task: run_sequential._TaskConfig = {
        "working_directory": "examples/bzlmod",
        "shell_commands": ["echo ok"],
    }
    commands: list[object] = []

    def fake_run(args, **kwargs):
        commands.append(args)
        if isinstance(args, list) and args[:2] == ["bazel", "shutdown"]:
            raise FileNotFoundError("bazel not found")
        return _ok_result()

    with mock.patch.object(run_sequential, "_REPO_ROOT", tmp_path), mock.patch.object(
        subprocess, "run", side_effect=fake_run
    ):
        run_sequential._run_task(bazelci, "ubuntu2204", task, downstream=False)

    assert commands[-2:] == [
        ["git", "checkout", "--", "."],
        [
            "git",
            "clean",
            "--force",
            "--quiet",
            "-d",
            "-x",
            "--exclude=bazel-*",
            "--",
            ".",
        ],
    ]


def test_run_task_skips_bazel_shutdown_when_not_started(
    tmp_path: pathlib.Path,
) -> None:
    (tmp_path / "examples" / "bzlmod").mkdir(parents=True)
    bazelci = _make_bazelci()
    task: run_sequential._TaskConfig = {"working_directory": "examples/bzlmod"}
    commands: list[object] = []

    def fake_run(args, **kwargs):
        commands.append(args)
        return _ok_result()

    with mock.patch.object(run_sequential, "_REPO_ROOT", tmp_path), mock.patch.object(
        subprocess, "run", side_effect=fake_run
    ):
        run_sequential._run_task(bazelci, "ubuntu2204", task, downstream=False)

    assert commands == [
        ["git", "checkout", "--", "."],
        [
            "git",
            "clean",
            "--force",
            "--quiet",
            "-d",
            "-x",
            "--exclude=bazel-*",
            "--",
            ".",
        ],
    ]


def test_main_downstream_skips_duplicates_and_aborts_on_cleanup_failure(
    tmp_path: pathlib.Path, capsys: pytest.CaptureFixture[str]
) -> None:
    presubmit = tmp_path / "presubmit.yml"
    _write_yaml(
        presubmit,
        {
            "matrix": {"platform": ["ubuntu2204"], "bazel": ["7.x", "8.x"]},
            ".sequential_tasks": {
                "bcr": {
                    "skip_me": {
                        "name": "Skip",
                        "platform": "ubuntu2204",
                        "working_directory": "examples/a",
                        "skip_in_bazel_downstream_pipeline": "no",
                    },
                    "first": {
                        "name": "BCR {bazel}",
                        "platform": "ubuntu2204",
                        "bazel": "${{ bazel }}",
                        "working_directory": "examples/b",
                    },
                    "fail_cleanup": {
                        "name": "CleanupFail",
                        "platform": "ubuntu2204",
                        "working_directory": "examples/c",
                    },
                    "after_abort": {
                        "name": "AfterAbort",
                        "platform": "ubuntu2204",
                        "working_directory": "examples/d",
                    },
                }
            },
        },
    )
    bazelci = _make_bazelci(downstream=True)
    executed: list[str] = []

    def fake_run_task(_bazelci, _platform, task, _downstream):
        executed.append(task["name"])
        if task["name"] == "CleanupFail":
            raise run_sequential._CleanupFailed(
                "git clean", 1, primary=run_sequential._StepFailed("Tests", 3)
            )

    with mock.patch.object(run_sequential, "_PRESUBMIT", presubmit), mock.patch.object(
        run_sequential, "_bazelci", return_value=bazelci
    ), mock.patch.object(run_sequential, "_run_task", side_effect=fake_run_task):
        rc = run_sequential.main(["--group=bcr", "--platform=ubuntu2204"])

    assert rc == 1
    assert executed == ["BCR {bazel}", "CleanupFail"]
    out = capsys.readouterr().out
    assert "skipped" in out
    assert "duplicate" in out
    assert "FAILED: Tests (exit 3); cleanup git clean (exit 1)" in out
    assert "FAILED: not run, checkout not restored" in out


def test_main_exits_when_no_tasks_match(tmp_path: pathlib.Path) -> None:
    presubmit = tmp_path / "presubmit.yml"
    _write_yaml(
        presubmit,
        {
            "matrix": {"platform": ["ubuntu2204"], "bazel": ["8.x"]},
            ".sequential_tasks": {"bcr": {}},
        },
    )
    with mock.patch.object(run_sequential, "_PRESUBMIT", presubmit), pytest.raises(
        SystemExit, match="No tasks of group 'bcr'"
    ):
        run_sequential.main(["--group=bcr", "--platform=ubuntu2204"])


class _FakeBazelCI:
    DISABLE_TEST_CACHE_ENV_VAR: str = "DISABLE_TEST_CACHE"
    PROTECTED_ENV_VAR_PREFIXES: tuple[str, ...] = ("BUILDKITE_",)
    PROTECTED_ENV_VARS: tuple[str, ...] = ("BAZELCI_GITHUB_REF",)

    def __init__(
        self,
        *,
        downstream: bool,
        cache_dir: str,
        bazelisk_flags: list[str],
        startup_flags: list[str],
        disable_test_cache: bool,
    ) -> None:
        self._downstream = downstream
        self._cache_dir = cache_dir
        self._bazelisk_flags = bazelisk_flags
        self._startup_flags = startup_flags
        self._disable_test_cache = disable_test_cache
        self.compute_calls: list[tuple[str, list[str], str | None, str, bool]] = []

    def bazelisk_flags(self) -> list[str]:
        return list(self._bazelisk_flags)

    def common_startup_flags(self) -> list[str]:
        return list(self._startup_flags)

    def compute_flags(
        self,
        platform: str,
        flags: list[str],
        bep_file: str | None,
        bazel_binary: str,
        enable_remote_cache: bool = False,
    ) -> list[str]:
        self.compute_calls.append(
            (platform, list(flags), bep_file, bazel_binary, enable_remote_cache)
        )
        return ["--remote_cache=stub", *flags]

    def concurrent_test_jobs(self, platform: str) -> str:
        return "4" if platform == "windows" else "12"

    def flatten(self, seq: Iterable[object]) -> list[str]:
        out: list[str] = []
        for item in seq:
            if isinstance(item, str):
                out.append(item)
            elif isinstance(item, list):
                out.extend(item)
        return out

    def get_bazelisk_cache_directory(self) -> str:
        return self._cache_dir

    def is_downstream_pipeline(self) -> bool:
        return self._downstream

    def is_trueish(self, value: str | None) -> bool:
        return self._disable_test_cache and bool(value)
