import gzip
import json
import re
from unittest import mock

import pytest

from tests.pypi.graph_harness.bench import collect

_EXTENSION = (
    "evaluate module extension: "
    "@@rules_python+//tests/pypi/graph_harness:extension.bzl%bench"
)


@pytest.fixture(name="profile")
def fixture_profile(tmp_path):
    events = [
        {"ph": "X", "name": _EXTENSION, "dur": 2500},
        {"ph": "X", "name": "runAnalysisPhase", "dur": 1000},
        {"ph": "X", "name": "runAnalysisPhase", "dur": 3000},
        {"ph": "X", "cat": "Fetching repository", "name": "@@a+"},
        {"ph": "X", "cat": "Fetching repository", "name": "@@a+"},
        {"ph": "X", "cat": "Fetching repository", "name": "@@b+"},
        {"ph": "C", "name": "Memory usage (Bazel)", "args": {"memory": "12.5"}},
        {"ph": "C", "name": "Memory usage (Bazel)", "args": {"memory": "40.0"}},
        {"ph": "C", "name": "CPU usage (Bazel)", "args": {"cpu": "99"}},
    ]
    path = tmp_path / "profile.json.gz"
    with gzip.open(path, "wt") as f:
        json.dump({"traceEvents": events}, f)
    return path


def test_parse_profile(profile):
    got = collect.parse_profile(profile)

    assert got.durations_ms[_EXTENSION] == 2.5
    # The longest of the events with the same name.
    assert got.durations_ms["runAnalysisPhase"] == 3.0
    assert got.peak_mb == 40.0
    assert got.fetched == {"@@a+", "@@b+"}


def test_parse_analyzed():
    stderr = "\n".join(
        [
            "Analyzing: 462 targets (0 packages loaded, 0 targets configured)",
            "INFO: Analyzed 462 targets (36 packages loaded, 786 targets configured).",
            "INFO: Found 462 targets...",
        ]
    )

    assert collect.parse_analyzed(stderr) == {
        "analysis_targets": 462,
        "analysis_packages_loaded": 36,
        "analysis_targets_configured": 786,
    }


def test_parse_analyzed_one_target():
    stderr = (
        "INFO: Analyzed target //:warmup (92 packages loaded, 3667 targets configured)."
    )

    assert collect.parse_analyzed(stderr)["analysis_targets"] == 1


def test_parse_analyzed_fails_without_the_summary():
    with pytest.raises(ValueError) as e:
        collect.parse_analyzed("INFO: Found 462 targets...")

    _assert_stderr(str(e.value), "INFO: Found 462 targets...")


def test_parse_steps():
    stderr = "\n".join(
        [
            "ERROR: no such package '@@hub//_config': BUILD file computation "
            "took 13659 steps, but --max_computation_steps=1",
            "ERROR: no such package '@@hub//': BUILD file computation took 34 "
            "steps, but --max_computation_steps=1",
            # Bazel may report the same package twice.
            "ERROR: no such package '@@hub//': BUILD file computation took 34 "
            "steps, but --max_computation_steps=1",
            "ERROR: something else",
        ]
    )

    assert collect.parse_steps(stderr) == {"@@hub//_config": 13659, "@@hub//": 34}


def test_parse_heap_mb():
    assert collect.parse_heap_mb("123MB\n") == 123.0


def test_count_configurations():
    stdout = "\n".join(
        [
            "Available configurations:",
            "3030ed4c fastbuild-noconfig (test-trimmed)",
            "55817e22 k8-fastbuild",
            "",
        ]
    )

    assert collect.count_configurations(stdout) == 2


def test_extension_repos():
    stdout = "\n".join(
        [
            "## @@rules_python+//tests/pypi/graph_harness:extension.bzl%bench:",
            "",
            "Fetched repositories:",
            "  - bench_dev (imported by <root>)",
            "  - bench_dev_a",
            "  - bench_dev_b",
            "",
            "## Usage in <root> from /ws/MODULE.bazel:12",
            'bench.parse(hub_name="bench_dev")',
            "use_repo(",
            "  bench,",
            '  "bench_dev",',
            ")",
        ]
    )

    assert collect.extension_repos(stdout) == [
        "bench_dev",
        "bench_dev_a",
        "bench_dev_b",
    ]


def test_whl_repos_query():
    got = collect.whl_repos_query(
        "rules_python++bench+",
        ["bench_dev", "bench_dev_a", "bench_dev_b"],
        hub="bench_dev",
    )

    # Without the hub.
    assert got == (
        "@@rules_python++bench+bench_dev_a//... + "
        "@@rules_python++bench+bench_dev_b//..."
    )


def test_copy_wheels(tmp_path):
    wheels = tmp_path / "wheels_dev"
    wheels.mkdir()
    (wheels / "foo-1.0-py3-none-any.whl").write_bytes(b"foo")
    # Like the tree artifact of `bench_wheels`.
    (wheels / "foo-1.0-py3-none-any.whl").chmod(0o444)
    wheels.chmod(0o555)
    workspace = tmp_path / "ws"
    workspace.mkdir()

    collect.copy_wheels(str(wheels), str(workspace))

    # A package of the root module, see extension.bzl.
    assert (workspace / "wheels" / "foo-1.0-py3-none-any.whl").read_bytes() == b"foo"
    assert (workspace / "wheels" / "BUILD.bazel").read_text() == (
        'exports_files(glob(["*.whl"]))\n'
    )


def test_canonical_prefix():
    got = collect.canonical_prefix("/out/external/rules_python++bench+bench_dev")

    assert got == "rules_python++bench+"


def test_tree_size(tmp_path):
    (tmp_path / "a").write_text("12345")
    (tmp_path / "sub").mkdir()
    (tmp_path / "sub" / "b").write_text("123")

    assert collect.tree_size(tmp_path) == (2, 8)


def test_merge():
    got = collect.merge(
        [
            {"bazel": "9.1.1", "fixtures": {"a": {"x": 1}}},
            {"bazel": "9.1.1", "fixtures": {"b": {"x": 2}}},
        ]
    )

    assert got == {
        "bazel": "9.1.1",
        "fixtures": {"a": {"x": 1}, "b": {"x": 2}},
    }


def test_module_bazel():
    got = collect.module_bazel("dev", {}, ["3.12"])

    assert 'hub_name = "bench_dev"' in got
    assert 'path = "rules_python"' in got
    assert 'use_repo(bench, "bench_dev")' in got
    assert "experimental_requirement_cycles = {}," in got


def test_module_bazel_requirement_cycles():
    got = collect.module_bazel("synth", {"cycle_a": ["a", "b"]}, ["3.12"])

    assert 'experimental_requirement_cycles = {"cycle_a": ["a", "b"]},' in got


def test_module_bazel_python_versions():
    cycles = {"cycle_a": ["a", "b"]}
    got = collect.module_bazel("dev", cycles, ["3.13", "3.14"])

    assert re.findall(r"^python\.toolchain\(.*\)$", got, re.MULTILINE) == [
        'python.toolchain(python_version = "3.13")',
        'python.toolchain(python_version = "3.14")',
    ]
    # One `bench.parse` per version, all of them in the same hub.
    assert re.findall(r'^    python_version = "(.*)",$', got, re.MULTILINE) == [
        "3.13",
        "3.14",
    ]
    assert got.count("bench.parse(") == 2
    assert got.count('hub_name = "bench_dev"') == 2
    assert got.count('experimental_requirement_cycles = {"cycle_a"') == 2
    assert got.count("use_repo(") == 1


def _fake_bazel(tmp_path, script):
    """Return a `_Bazel` that runs a shell script instead of Bazel."""
    bazel = tmp_path / "bazel"
    bazel.write_text("#!/bin/sh\n" + script)
    bazel.chmod(0o755)
    tmp = tmp_path / "tmp"
    tmp.mkdir()
    return collect._Bazel(str(bazel), str(tmp_path), str(tmp_path / "u"), str(tmp))


def _assert_stderr(message, stderr):
    assert (
        "==================== STDERR BEGIN ====================\n"
        + stderr
        + "\n==================== STDERR END ===================="
    ) in message


def test_run_fails_with_the_stderr(tmp_path):
    bazel = _fake_bazel(tmp_path, "echo boom >&2\nexit 3\n")

    with pytest.raises(SystemExit) as e:
        bazel.run("info")

    assert "failed with exit code 3" in str(e.value)
    _assert_stderr(str(e.value), "boom\n")


def test_run_times_out_with_the_stderr(tmp_path):
    # `exec`, so that the timeout kills the process that holds the pipes.
    bazel = _fake_bazel(tmp_path, "echo hung >&2\nexec sleep 30\n")

    with mock.patch.object(collect, "_TIMEOUT_SECS", 0.5):
        with pytest.raises(SystemExit) as e:
            bazel.run("info")

    assert "timed out after 0.5 s" in str(e.value)
    _assert_stderr(str(e.value), "hung\n")


_STEPS_ERROR = (
    "ERROR: no such package '@@hub//{}': BUILD file computation took 34 "
    "steps, but --max_computation_steps=1"
)


def _fake_steps_bazel(tmp_path, packages):
    """Return a `_Bazel` that reports the steps of the packages."""
    errors = "\n".join([_STEPS_ERROR.format(package) for package in packages])
    return _fake_bazel(tmp_path, 'echo "{}" >&2\nexit 1\n'.format(errors))


def test_steps_of_all_packages(tmp_path):
    # The root package has no rules, so `_packages` does not list it.
    bazel = _fake_steps_bazel(tmp_path, ["", "a"])

    assert collect._steps(bazel, ["@@hub//a"], "@hub//...") == {
        "@@hub//": 34,
        "@@hub//a": 34,
    }


def test_steps_fail_if_a_package_is_missing(tmp_path):
    bazel = _fake_steps_bazel(tmp_path, ["", "a"])

    with pytest.raises(SystemExit) as e:
        collect._steps(bazel, ["@@hub//a", "@@hub//b"], "@hub//...")

    assert "No steps for the packages: @@hub//b" in str(e.value)
    _assert_stderr(
        str(e.value), "\n".join([_STEPS_ERROR.format(p) for p in ["", "a"]]) + "\n"
    )


def test_running_keeps_the_error_if_the_shutdown_fails(tmp_path, capsys):
    bazel = _fake_bazel(tmp_path, "echo stuck >&2\nexit 7\n")

    with pytest.raises(ValueError, match="measurement"):
        with bazel.running():
            raise ValueError("measurement")

    assert "failed with exit code 7" in capsys.readouterr().err


def test_running_fails_if_the_shutdown_fails(tmp_path):
    bazel = _fake_bazel(tmp_path, "echo stuck >&2\nexit 7\n")

    with pytest.raises(SystemExit, match="failed with exit code 7"):
        with bazel.running():
            pass


@pytest.mark.parametrize(
    "platform, environ, want",
    [
        ("linux", {}, "/home/u/.cache/bazel/_bazel_u/cache/repos/v1"),
        (
            "linux",
            {"XDG_CACHE_HOME": "/xdg"},
            "/xdg/bazel/_bazel_u/cache/repos/v1",
        ),
        (
            "darwin",
            {},
            "/home/u/Library/Caches/bazel/_bazel_u/cache/repos/v1",
        ),
        (
            "darwin",
            {"XDG_CACHE_HOME": "/xdg"},
            "/xdg/bazel/_bazel_u/cache/repos/v1",
        ),
    ],
)
def test_repository_cache(platform, environ, want):
    got = collect.repository_cache(
        platform=platform, environ=environ, home="/home/u", user="u"
    )

    assert got == want


@pytest.mark.parametrize(
    "platform, environ, want",
    [
        ("linux", {}, "/home/u/.cache/bazelisk"),
        ("linux", {"XDG_CACHE_HOME": "/xdg"}, "/xdg/bazelisk"),
        ("darwin", {}, "/home/u/Library/Caches/bazelisk"),
        # Go's os.UserCacheDir of bazelisk ignores XDG_CACHE_HOME on macOS.
        ("darwin", {"XDG_CACHE_HOME": "/xdg"}, "/home/u/Library/Caches/bazelisk"),
        ("linux", {"BAZELISK_HOME": "/bh"}, "/bh"),
    ],
)
def test_bazelisk_home(platform, environ, want):
    got = collect.bazelisk_home(platform=platform, environ=environ, home="/home/u")

    assert got == want
