"""Import checks that `bazel_runfiles_test` runs in a separate interpreter.

Usage: bazel_runfiles_importer.py CHECK SYS_PATH_ENTRY...

Run with `-I`, so that only the given entries and the stdlib are importable.
"""

import sys


def _wheel_shadowed() -> None:
    import runfiles

    assert hasattr(runfiles, "SHADOW") and runfiles.SHADOW, runfiles

    from bazel_runfiles import Runfiles
    from bazel_runfiles.runfiles import _RepositoryMapping  # noqa: F401

    assert Runfiles.__module__ == "bazel_runfiles.runfiles", Runfiles.__module__


def _wheel_plain() -> None:
    import bazel_runfiles
    import bazel_runfiles.runfiles
    from runfiles import Create, Runfiles
    from runfiles.runfiles import _RepositoryMapping, _Runfiles

    assert Runfiles is bazel_runfiles.Runfiles
    assert Create is bazel_runfiles.Create
    assert _RepositoryMapping is bazel_runfiles.runfiles._RepositoryMapping
    assert _Runfiles is Runfiles


def _rules_python_prefix() -> None:
    import bazel_runfiles
    from rules_python.python.runfiles import Runfiles
    from rules_python.python.runfiles.runfiles import (  # noqa: F401
        _RepositoryMapping,
    )

    assert Runfiles is bazel_runfiles.Runfiles
    assert Runfiles.__module__ == "bazel_runfiles.runfiles", Runfiles.__module__


_CHECKS = {
    # keep-sorted start
    "rules_python_prefix": _rules_python_prefix,
    "wheel_plain": _wheel_plain,
    "wheel_shadowed": _wheel_shadowed,
    # keep-sorted end
}

if __name__ == "__main__":
    sys.path[:0] = sys.argv[2:]
    _CHECKS[sys.argv[1]]()
