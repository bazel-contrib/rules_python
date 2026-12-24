"""Tests that `bazel_runfiles` is the implementation and `runfiles` aliases it."""

from __future__ import annotations

import pathlib
import shutil
import subprocess
import sys
import tempfile
import unittest
import zipfile

import bazel_runfiles
import bazel_runfiles.runfiles as bazel_runfiles_impl

from python import runfiles
from python.runfiles import runfiles as runfiles_alias

_IMPORTER = pathlib.Path(__file__).resolve().parent / "bazel_runfiles_importer.py"


def _run_check(check: str, *paths: pathlib.Path) -> subprocess.CompletedProcess[str]:
    """Runs a check of `bazel_runfiles_importer.py` with `paths` on sys.path."""
    return subprocess.run(
        [
            sys.executable,
            # Isolate Python so PYTHONPATH and user site-packages do not leak.
            "-I",
            _IMPORTER,
            check,
            *paths,
        ],
        capture_output=True,
        text=True,
        check=False,
    )


class BazelTargetTest(unittest.TestCase):
    def test_imports_like_the_wheel(self) -> None:
        # `@rules_python//python/runfiles` also gives the same import name
        # as the `bazel-runfiles` wheel.
        self.assertEqual(bazel_runfiles.Runfiles.__module__, "bazel_runfiles.runfiles")
        for name in ("Runfiles", "Path", "Create", "CreateOrRaise"):
            with self.subTest(name=name):
                self.assertTrue(hasattr(bazel_runfiles, name))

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


class SourceLayoutTest(unittest.TestCase):
    """Imports copies of the sources, laid out as other import paths see them."""

    def test_legacy_rules_python_prefix_still_imports(self) -> None:
        runfiles_src = pathlib.Path(runfiles.__file__).resolve().parent
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            runfiles_dest = tmp_path / "rules_python" / "python" / "runfiles"
            shutil.copytree(
                runfiles_src,
                runfiles_dest,
                ignore=shutil.ignore_patterns("__pycache__"),
            )
            # `//python/runfiles` also adds `runfiles/private` to sys.path.
            result = _run_check(
                "rules_python_prefix", tmp_path, runfiles_dest / "private"
            )
        self.assertEqual(result.returncode, 0, result.stderr)


class WheelTest(unittest.TestCase):
    """Imports from the built `bazel-runfiles` wheel, outside of Bazel's paths."""

    def setUp(self) -> None:
        # The wheel's name holds an unexpanded `{BUILD_EMBED_LABEL}`, which
        # `$(rootpath)` shell-quotes, so find it by glob instead.
        wheels = list(pathlib.Path("python/runfiles").glob("bazel_runfiles-*.whl"))
        self.assertEqual(len(wheels), 1, wheels)
        self.wheel = wheels[0].resolve()

    def _check_wheel(self, check: str, *, shadow: bool) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            paths: list[pathlib.Path] = []
            if shadow:
                # Like PyCharm's console, put an unrelated `runfiles` module
                # ahead of the wheel on sys.path.
                tmp_path = pathlib.Path(tmp)
                (tmp_path / "runfiles.py").write_text("SHADOW = True\n")
                paths.append(tmp_path)
            paths.append(self.wheel)
            result = _run_check(check, *paths)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_wheel_ships_both_packages_typed(self) -> None:
        with zipfile.ZipFile(self.wheel) as whl:
            names = {n for n in whl.namelist() if ".dist-info/" not in n}
        self.assertEqual(
            names,
            {
                "bazel_runfiles/__init__.py",
                "bazel_runfiles/py.typed",
                "bazel_runfiles/runfiles.py",
                "runfiles/__init__.py",
                "runfiles/py.typed",
                "runfiles/runfiles.py",
            },
        )

    def test_bazel_runfiles_imports_when_runfiles_is_shadowed(self) -> None:
        self._check_wheel("wheel_shadowed", shadow=True)

    def test_runfiles_still_imports_from_wheel(self) -> None:
        self._check_wheel("wheel_plain", shadow=False)


if __name__ == "__main__":
    unittest.main()
