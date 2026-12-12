"""Import checks that `bazel_runfiles_test` runs in a separate interpreter.

Usage: bazel_runfiles_importer.py CHECK SYS_PATH_ENTRY...

Run with `-I`, so that only the given entries and the stdlib are importable.
"""

import sys


def _wheel_shadowed() -> None:
    import runfiles

    assert getattr(runfiles, "SHADOW", False), runfiles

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
    from rules_python.python.bazel_runfiles import bazel_runfiles
    from rules_python.python.runfiles import Runfiles
    from rules_python.python.runfiles.runfiles import (  # noqa: F401
        _RepositoryMapping,
    )

    assert Runfiles is bazel_runfiles.Runfiles
    expected = "rules_python.python.bazel_runfiles.bazel_runfiles.runfiles"
    assert Runfiles.__module__ == expected, Runfiles.__module__


def _missing_sibling() -> None:
    import bazel_runfiles.runfiles

    assert bazel_runfiles.runfiles.DECOY

    # Must raise: `python.bazel_runfiles` is missing, and the top-level decoy
    # is not a substitute for it.
    from python.runfiles import runfiles  # noqa: F401


_CHECKS = {
    "missing_sibling": _missing_sibling,
    "rules_python_prefix": _rules_python_prefix,
    "wheel_plain": _wheel_plain,
    "wheel_shadowed": _wheel_shadowed,
}

if __name__ == "__main__":
    sys.path[:0] = sys.argv[2:]
    _CHECKS[sys.argv[1]]()
