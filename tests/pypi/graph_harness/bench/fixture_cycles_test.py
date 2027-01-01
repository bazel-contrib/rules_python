"""Tests that a fixture declares exactly the dependency cycles of its uv.lock."""

import json
import os
from pathlib import Path

import bazel_runfiles

from tests.pypi.graph_harness.bench import requirement_cycles


def _read(env_var):
    path = bazel_runfiles.CreateOrRaise().Rlocation(os.environ[env_var])
    assert path is not None
    return Path(path).read_text(encoding="utf-8")


def test_requirement_cycles_are_the_cycles_of_the_lock():
    declared = []
    if os.environ["REQUIREMENT_CYCLES"]:
        for packages in json.loads(_read("REQUIREMENT_CYCLES")).values():
            declared.append(sorted(packages))

    assert sorted(declared) == requirement_cycles.find_cycles(_read("UV_LOCK"))
