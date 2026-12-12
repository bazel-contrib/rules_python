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

from python import runfiles
from python.bazel_runfiles import bazel_runfiles as sibling_bazel_runfiles
from python.bazel_runfiles.bazel_runfiles import runfiles as bazel_runfiles_impl
from python.runfiles import runfiles as runfiles_alias


class BazelTargetTest(unittest.TestCase):
    def test_bazel_runfiles_target_imports_like_the_wheel(self) -> None:
        # `@rules_python//python/bazel_runfiles` gives the same import name
        # as the `bazel-runfiles` wheel.
        self.assertEqual(bazel_runfiles.Runfiles.__module__, "bazel_runfiles.runfiles")
        self.assertEqual(
            pathlib.Path(bazel_runfiles.__file__).resolve(),
            pathlib.Path(sibling_bazel_runfiles.__file__).resolve(),
        )
        for name in ("Runfiles", "Path", "Create", "CreateOrRaise"):
            with self.subTest(name=name):
                self.assertTrue(hasattr(bazel_runfiles, name))

    def test_runfiles_aliases_bazel_runfiles(self) -> None:
        self.assertIs(runfiles.Runfiles, sibling_bazel_runfiles.Runfiles)
        self.assertIs(runfiles.Path, sibling_bazel_runfiles.Path)
        self.assertIs(runfiles.Create, sibling_bazel_runfiles.Create)
        self.assertIs(runfiles.CreateOrRaise, sibling_bazel_runfiles.CreateOrRaise)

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


_IMPORTER = str(pathlib.Path(__file__).resolve().parent / "bazel_runfiles_importer.py")


def _run_check(check: str, *paths: object) -> subprocess.CompletedProcess[str]:
    """Runs a check of `bazel_runfiles_importer.py` with `paths` on sys.path."""
    return subprocess.run(
        [sys.executable, "-I", _IMPORTER, check, *map(str, paths)],
        capture_output=True,
        text=True,
        check=False,
    )


class SourceLayoutTest(unittest.TestCase):
    """Imports copies of the sources, laid out as other import paths see them."""

    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = pathlib.Path(tmp.name)
        # The `python` directory: `runfiles/` and `bazel_runfiles/bazel_runfiles/`.
        self.src = pathlib.Path(runfiles.__file__).resolve().parents[1]

    def _copy(self, package: str, dest: pathlib.Path) -> None:
        shutil.copytree(
            self.src / package,
            dest / package,
            ignore=shutil.ignore_patterns("__pycache__"),
        )

    def test_legacy_rules_python_prefix_still_imports(self) -> None:
        python_dir = self.tmp / "rules_python" / "python"
        self._copy("runfiles", python_dir)
        self._copy("bazel_runfiles/bazel_runfiles", python_dir)
        result = _run_check("rules_python_prefix", self.tmp)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_bazel_target_does_not_fall_back_to_top_level_bazel_runfiles(
        self,
    ) -> None:
        # `python.runfiles` without its sibling `python.bazel_runfiles` is
        # broken. It must say so rather than pick up whatever top-level
        # `bazel_runfiles` is importable, e.g. another version from PyPI.
        python_dir = self.tmp / "tree" / "python"
        self._copy("runfiles", python_dir)
        # A regular package, so that it isn't merged with the `python`
        # namespace package of this test's own runfiles.
        (python_dir / "__init__.py").write_text("")
        decoy = self.tmp / "decoy" / "bazel_runfiles"
        decoy.mkdir(parents=True)
        (decoy / "__init__.py").write_text("")
        (decoy / "runfiles.py").write_text(
            "DECOY = True\n"
            "Runfiles = _Runfiles = _DirectoryBased = _ManifestBased = "
            "_RepositoryMapping = object\n"
        )
        result = _run_check("missing_sibling", self.tmp / "tree", self.tmp / "decoy")
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn("ModuleNotFoundError", result.stderr)
        self.assertIn("python.bazel_runfiles", result.stderr)


class WheelTest(unittest.TestCase):
    """Imports from the built `bazel-runfiles` wheel, outside of Bazel's paths."""

    def setUp(self) -> None:
        # The wheel's name holds an unexpanded `{BUILD_EMBED_LABEL}`, which
        # `$(rootpath)` shell-quotes, so find it by glob instead.
        wheels = list(pathlib.Path("python/runfiles").glob("bazel_runfiles-*.whl"))
        self.assertEqual(len(wheels), 1, wheels)
        self.wheel = str(wheels[0].resolve())

    def _check_wheel(self, check: str, *, shadow: bool) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            paths = []
            if shadow:
                # Like PyCharm's console, put an unrelated `runfiles` module
                # ahead of the wheel on sys.path.
                pathlib.Path(tmp, "runfiles.py").write_text("SHADOW = True\n")
                paths.append(tmp)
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
