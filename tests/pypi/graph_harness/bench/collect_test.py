import gzip
import json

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
    with pytest.raises(ValueError):
        collect.parse_analyzed("INFO: Found 462 targets...")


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


def test_count_extension_repos():
    lock = {
        "moduleExtensions": {
            "@@rules_python+//tests/pypi/graph_harness:extension.bzl%bench": {
                "general": {"generatedRepoSpecs": {"a": {}, "b": {}}},
            },
            "@@other+//:ext.bzl%ext": {
                "general": {"generatedRepoSpecs": {"c": {}}},
            },
        },
    }

    assert collect.count_extension_repos(lock) == 2


def test_count_packages():
    stdout = "\n".join(
        [
            "@hub//:BUILD.bazel",
            "@hub//:requirements.bzl",
            "@hub//foo:foo",
            "@hub//foo:pkg",
            "@hub//bar:bar",
        ]
    )

    assert collect.count_packages(stdout) == 3


def test_tree_size(tmp_path):
    (tmp_path / "a").write_text("12345")
    (tmp_path / "sub").mkdir()
    (tmp_path / "sub" / "b").write_text("123")

    assert collect.tree_size(tmp_path) == (2, 8)


def test_merge():
    got = collect.merge(
        [
            {"version": 1, "bazel": "9.1.1", "fixtures": {"a": {"x": 1}}},
            {"version": 1, "bazel": "9.1.1", "fixtures": {"b": {"x": 2}}},
        ]
    )

    assert got == {
        "version": 1,
        "bazel": "9.1.1",
        "fixtures": {"a": {"x": 1}, "b": {"x": 2}},
    }


def test_merge_fails_on_duplicate_fixtures():
    with pytest.raises(ValueError):
        collect.merge(
            [
                {"version": 1, "bazel": "9", "fixtures": {"a": {}}},
                {"version": 1, "bazel": "9", "fixtures": {"a": {}}},
            ]
        )


def test_module_bazel():
    got = collect.module_bazel("dev")

    assert 'hub_name = "bench_dev"' in got
    assert 'path = "rules_python"' in got
    assert 'use_repo(bench, "bench_dev")' in got
