"""Tests that `bazel_runfiles` is the implementation and `runfiles` aliases it."""

from __future__ import annotations

import pathlib
import subprocess
import sys
import tempfile
import textwrap
import unittest

from python import bazel_runfiles, runfiles
from python.bazel_runfiles import runfiles as bazel_runfiles_impl
from python.runfiles import runfiles as runfiles_alias


class BazelTargetTest(unittest.TestCase):
    def test_runfiles_aliases_bazel_runfiles(self) -> None:
        self.assertIs(runfiles.Runfiles, bazel_runfiles.Runfiles)
        self.assertIs(runfiles.Path, bazel_runfiles.Path)
        self.assertIs(runfiles.Create, bazel_runfiles.Create)
        self.assertIs(runfiles.CreateOrRaise, bazel_runfiles.CreateOrRaise)

    def test_legacy_private_names_still_import(self) -> None:
        for name in (
            "_DirectoryBased",
            "_ManifestBased",
            "_RepositoryMapping",
            "_Runfiles",
        ):
            with self.subTest(name=name):
                self.assertIs(
                    getattr(runfiles_alias, name),
                    getattr(bazel_runfiles_impl, name),
                )


class WheelTest(unittest.TestCase):
    """Imports from the built `bazel-runfiles` wheel, outside of Bazel's paths."""

    def setUp(self) -> None:
        # The wheel's name holds an unexpanded `{BUILD_EMBED_LABEL}`, which
        # `$(rootpath)` shell-quotes, so find it by glob instead.
        wheels = list(pathlib.Path("python/runfiles").glob("bazel_runfiles-*.whl"))
        self.assertEqual(len(wheels), 1, wheels)
        self.wheel = str(wheels[0].resolve())

    def _run(self, code: str, *, shadow: bool) -> str:
        with tempfile.TemporaryDirectory() as tmp:
            paths = []
            if shadow:
                # Like PyCharm's console, put an unrelated `runfiles` module
                # ahead of the wheel on sys.path.
                pathlib.Path(tmp, "runfiles.py").write_text("SHADOW = True\n")
                paths.append(tmp)
            paths.append(self.wheel)
            prelude = f"import sys\nsys.path[:0] = {paths!r}\n"
            result = subprocess.run(
                [sys.executable, "-I", "-c", prelude + textwrap.dedent(code)],
                capture_output=True,
                text=True,
                check=False,
            )
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout.strip()

    def test_bazel_runfiles_imports_when_runfiles_is_shadowed(self) -> None:
        out = self._run(
            """
            import runfiles
            assert getattr(runfiles, "SHADOW", False), runfiles
            from bazel_runfiles import Runfiles
            from bazel_runfiles.runfiles import _RepositoryMapping
            print(Runfiles.__module__)
            """,
            shadow=True,
        )
        self.assertEqual(out, "bazel_runfiles.runfiles")

    def test_runfiles_still_imports_from_wheel(self) -> None:
        out = self._run(
            """
            import bazel_runfiles
            import bazel_runfiles.runfiles
            from runfiles import Runfiles, Create
            from runfiles.runfiles import _RepositoryMapping, _Runfiles
            assert Runfiles is bazel_runfiles.Runfiles
            assert Create is bazel_runfiles.Create
            assert _RepositoryMapping is bazel_runfiles.runfiles._RepositoryMapping
            assert _Runfiles is Runfiles
            print("ok")
            """,
            shadow=False,
        )
        self.assertEqual(out, "ok")


if __name__ == "__main__":
    unittest.main()
