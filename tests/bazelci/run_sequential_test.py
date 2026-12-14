"""Tests for the repository cache flags of .bazelci/run_sequential.py."""

from __future__ import annotations

import importlib.util

import pytest

from python.runfiles import runfiles


@pytest.fixture(name="run_sequential", scope="module")
def fixture_run_sequential():
    rf = runfiles.CreateOrRaise()
    path = rf.Rlocation("rules_python/.bazelci/run_sequential.py")
    spec = importlib.util.spec_from_file_location("run_sequential", path)
    assert spec and spec.loader, path
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


@pytest.mark.parametrize(
    ("bazel_version", "expected"),
    [
        # Bazel 7 and Bazel 8 before 8.3.0 don't have the flag.
        ("7.x", None),
        ("7.4.1", None),
        ("8.2.1", None),
        # Versions without the symlink replanting fix disable it.
        ("8.3.0", False),
        ("8.7.9", False),
        ("9.0.0", False),
        ("9.0.0rc3", False),
        # Versions with the fix share it.
        ("8.8.0", True),
        ("8.x", True),
        ("9.0.1", True),
        ("9.x", True),
        ("10.0.0rc4", True),
        ("latest", True),
        ("last_green", True),
        (None, True),
    ],
)
def test_shares_repo_contents_cache(run_sequential, bazel_version, expected):
    got = run_sequential._shares_repo_contents_cache(bazel_version)

    assert got is expected


@pytest.mark.parametrize(
    ("bazel_version", "expected"),
    [
        ("7.x", ["--repository_cache=/c/repos"]),
        ("8.4.0", ["--repository_cache=/c/repos", "--repo_contents_cache="]),
        (
            "9.x",
            [
                "--repository_cache=/c/repos",
                "--repo_contents_cache=/c/repos/contents",
            ],
        ),
    ],
)
def test_repo_cache_flags(run_sequential, bazel_version, expected):
    got = run_sequential._repo_cache_flags("/c/repos", bazel_version)

    assert got == expected


def test_repo_cache_flags_without_shared_cache(run_sequential):
    got = run_sequential._repo_cache_flags("", "9.x")

    assert got == []
