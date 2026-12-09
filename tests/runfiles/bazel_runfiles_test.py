"""Tests that `bazel_runfiles` is the implementation and `runfiles` aliases it."""

from __future__ import annotations

import pathlib
import shutil
import subprocess
import sys
import tempfile
import textwrap
import unittest
import zipfile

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


def _run_isolated(code: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [sys.executable, "-I", "-c", textwrap.dedent(code)],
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
        self.src = pathlib.Path(bazel_runfiles.__file__).resolve().parents[1]

    def _copy(self, package: str, dest: pathlib.Path) -> None:
        shutil.copytree(
            self.src / package,
            dest / package,
            ignore=shutil.ignore_patterns("__pycache__"),
        )

    def test_legacy_rules_python_prefix_still_imports(self) -> None:
        python_dir = self.tmp / "rules_python" / "python"
        self._copy("runfiles", python_dir)
        self._copy("bazel_runfiles", python_dir)
        result = _run_isolated(
            f"""
            import sys
            sys.path.insert(0, {str(self.tmp)!r})
            from rules_python.python.runfiles import Runfiles
            from rules_python.python.runfiles.runfiles import _RepositoryMapping
            from rules_python.python import bazel_runfiles
            assert Runfiles is bazel_runfiles.Runfiles
            print(Runfiles.__module__)
            """
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            result.stdout.strip(), "rules_python.python.bazel_runfiles.runfiles"
        )

    def test_bazel_target_does_not_fall_back_to_top_level_bazel_runfiles(
        self,
    ) -> None:
        # `python.runfiles` without its sibling `python.bazel_runfiles` is
        # broken. It must say so rather than pick up whatever top-level
        # `bazel_runfiles` is importable, e.g. another version from PyPI.
        self._copy("runfiles", self.tmp / "tree" / "python")
        decoy = self.tmp / "decoy" / "bazel_runfiles"
        decoy.mkdir(parents=True)
        (decoy / "__init__.py").write_text("")
        (decoy / "runfiles.py").write_text(
            "DECOY = True\n"
            "Runfiles = _Runfiles = _DirectoryBased = _ManifestBased = "
            "_RepositoryMapping = object\n"
        )
        result = _run_isolated(
            f"""
            import sys
            sys.path[:0] = [{str(self.tmp / "tree")!r}, {str(self.tmp / "decoy")!r}]
            import bazel_runfiles.runfiles
            assert bazel_runfiles.runfiles.DECOY
            from python.runfiles import runfiles
            print("imported decoy:", getattr(runfiles, "DECOY", None))
            """
        )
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
