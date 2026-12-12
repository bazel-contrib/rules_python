"""Tests for gen_coverage_wheels."""

from __future__ import annotations

from pathlib import Path

import pytest
import tomllib

from python.private.coverage import gen_coverage_wheels

_URL = "https://files.pythonhosted.org/packages/ab/cd"

_LOCK = f"""\
version = 1
requires-python = ">=3.9"

[[package]]
name = "coverage"
version = "7.0"
source = {{ registry = "https://pypi.org/simple" }}
resolution-markers = ["python_full_version < '3.10'"]
sdist = {{ url = "{_URL}/coverage-7.0.tar.gz", hash = "sha256:aa00" }}
wheels = [
    {{ url = "{_URL}/coverage-7.0-py3-none-any.whl", hash = "sha256:aa02" }},
    {{ url = "{_URL}/coverage-7.0-cp39-cp39-win32.whl", hash = "sha256:aa01" }},
]

[[package]]
name = "coverage"
version = "8.0"
source = {{ registry = "https://pypi.org/simple" }}
resolution-markers = ["python_full_version >= '3.10'"]
wheels = [
    {{ url = "{_URL}/coverage-8.0-py3-none-any.whl", hash = "sha256:bb01" }},
]

[[package]]
name = "coverage"
version = "9.0"
source = {{ registry = "https://pypi.org/simple" }}
wheels = [
    {{ url = "{_URL}/coverage-9.0-py3-none-any.whl", hash = "sha256:cc01" }},
]

[[package]]
name = "other"
version = "1.0"
source = {{ registry = "https://pypi.org/simple" }}
wheels = [
    {{ url = "{_URL}/other-1.0-py3-none-any.whl", hash = "sha256:dd01" }},
]

[[package]]
name = "project"
version = "0.0.0"
source = {{ virtual = "." }}
dependencies = [
    {{ name = "coverage", version = "7.0", source = {{ registry = "https://pypi.org/simple" }}, marker = "python_full_version < '3.10'" }},
    {{ name = "coverage", version = "8.0", source = {{ registry = "https://pypi.org/simple" }}, marker = "python_full_version == '3.10.*'" }},
    {{ name = "coverage", version = "9.0", source = {{ registry = "https://pypi.org/simple" }}, marker = "python_full_version >= '3.11' and python_full_version < '3.14'" }},
    {{ name = "other", marker = "python_full_version >= '3.14'" }},
]
"""

_WANT = '''\
"""The `coverage` wheels that the WORKSPACE toolchains use.

@generated from the `uv.lock` file by
`bazel run //python/private/coverage:coverage_wheels.update`. DO NOT EDIT.
"""

# The `coverage` version that is locked for each `X.Y` Python version.
COVERAGE_VERSIONS = {
    "3.10": "8.0",
    "3.9": "7.0",
}

# The wheels of each `coverage` version.
COVERAGE_WHEELS = {
    "7.0": [
        {"filename": "coverage-7.0-cp39-cp39-win32.whl", "sha256": "aa01", "url": "https://files.pythonhosted.org/packages/ab/cd/coverage-7.0-cp39-cp39-win32.whl"},
        {"filename": "coverage-7.0-py3-none-any.whl", "sha256": "aa02", "url": "https://files.pythonhosted.org/packages/ab/cd/coverage-7.0-py3-none-any.whl"},
    ],
    "8.0": [
        {"filename": "coverage-8.0-py3-none-any.whl", "sha256": "bb01", "url": "https://files.pythonhosted.org/packages/ab/cd/coverage-8.0-py3-none-any.whl"},
    ],
}
'''


@pytest.fixture(name="lock")
def fixture_lock() -> dict:
    return tomllib.loads(_LOCK)


def test_resolve_evaluates_the_markers(lock: dict):
    got = gen_coverage_wheels.resolve(lock, ["3.9", "3.10", "3.11", "3.13"])

    assert got == {"3.9": "7.0", "3.10": "8.0", "3.11": "9.0", "3.13": "9.0"}


def test_resolve_without_a_version_in_the_dependency():
    # The dependencies do not have the version if there is only one version
    # of the package in the lock file.
    lock = tomllib.loads(
        """\
[[package]]
name = "coverage"
version = "7.0"
source = { registry = "https://pypi.org/simple" }

[[package]]
name = "project"
version = "0.0.0"
source = { editable = "." }
dependencies = [{ name = "coverage" }]
"""
    )

    assert gen_coverage_wheels.resolve(lock, ["3.9", "3.14"]) == {
        "3.9": "7.0",
        "3.14": "7.0",
    }


def test_resolve_fails_without_a_locked_version(lock: dict):
    with pytest.raises(ValueError, match=r"for Python 3\.14, got: \[\]"):
        gen_coverage_wheels.resolve(lock, ["3.14"])


def test_wheels_are_sorted_and_only_for_the_versions(lock: dict):
    got = gen_coverage_wheels.wheels(lock, {"7.0"})

    assert got == {
        "7.0": [
            {
                "filename": "coverage-7.0-cp39-cp39-win32.whl",
                "sha256": "aa01",
                "url": f"{_URL}/coverage-7.0-cp39-cp39-win32.whl",
            },
            {
                "filename": "coverage-7.0-py3-none-any.whl",
                "sha256": "aa02",
                "url": f"{_URL}/coverage-7.0-py3-none-any.whl",
            },
        ],
    }


def test_wheels_fail_for_other_hash_algorithms(lock: dict):
    lock["package"][0]["wheels"][0]["hash"] = "md5:aa02"

    with pytest.raises(ValueError, match="Expected a sha256 hash, got: md5:aa02"):
        gen_coverage_wheels.wheels(lock, {"7.0"})


def test_main_writes_the_bzl_file(tmp_path: Path):
    lock_file = tmp_path / "uv.lock"
    lock_file.write_text(_LOCK, encoding="utf-8")
    out = tmp_path / "coverage_wheels.bzl"

    gen_coverage_wheels.main(
        [
            f"--lock={lock_file}",
            f"--out={out}",
            "--python_versions=3.9,3.10",
        ]
    )

    assert out.read_bytes().decode("utf-8") == _WANT


def test_main_rejects_unknown_args(tmp_path: Path):
    with pytest.raises(SystemExit):
        gen_coverage_wheels.main(
            [
                f"--lock={tmp_path / 'uv.lock'}",
                f"--out={tmp_path / 'out.bzl'}",
                "--python_versions=3.9",
                "--python_version=3.10",
            ]
        )
