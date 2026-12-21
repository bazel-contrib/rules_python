"""Tests that the paths of .github/workflows/pypi_bench.yaml cover the bench."""

import os
import re

import pytest
import yaml

from python.runfiles import runfiles


def _workflow():
    rf = runfiles.CreateOrRaise()
    path = rf.root() / "rules_python/.github/workflows/pypi_bench.yaml"
    return yaml.safe_load(path.read_text(encoding="utf-8"))


def _glob_re(pattern):
    """Translate a path filter of GitHub Actions into a regex.

    `**` matches any characters, `*` any characters but `/` and `?` one
    character but `/`.
    """
    out = []
    i = 0
    while i < len(pattern):
        if pattern.startswith("**", i):
            out.append(".*")
            i += 2
        elif pattern[i] == "*":
            out.append("[^/]*")
            i += 1
        elif pattern[i] == "?":
            out.append("[^/]")
            i += 1
        else:
            out.append(re.escape(pattern[i]))
            i += 1
    return re.compile("".join(out) + r"\Z")


def _bench_srcs():
    """Return the paths in the repository of the files of `:bench_srcs`."""
    paths = []
    for rlocation in os.environ["BENCH_SRCS"].split():
        # `$(rlocationpaths)` gives `_main/<path>`: the canonical name of the
        # main repository, not its apparent name `rules_python` that
        # `_workflow` resolves with the repository mapping of `rf.root()`.
        _, _, path = rlocation.partition("/")
        paths.append(path)
    return paths


def test_glob_re():
    assert _glob_re("python/*.bzl").match("python/defs.bzl")
    assert not _glob_re("python/*.bzl").match("python/private/defs.bzl")
    assert _glob_re("python/**").match("python/private/pypi/BUILD.bazel")
    assert not _glob_re("MODULE.bazel").match("MODULE.bazel.lock")


@pytest.mark.parametrize("event", ["push", "pull_request"])
def test_paths_cover_the_cache_key(event):
    workflow = _workflow()
    triggers = workflow.get("on") or workflow[True]
    patterns = [_glob_re(p) for p in triggers[event]["paths"]]
    srcs = _bench_srcs()

    missing = []
    for path in srcs:
        if not any(p.match(path) for p in patterns):
            missing.append(path)

    assert srcs
    assert missing == []
