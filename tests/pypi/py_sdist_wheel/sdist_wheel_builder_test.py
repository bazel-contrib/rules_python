"""Unit tests for sdist_wheel_builder and py_sdist_wheel."""

from __future__ import annotations

import os
import pathlib
import subprocess
import sys
import tempfile
import unittest
import unittest.mock
import zipfile

import sdist_wheel_builder
import sdist_wheel_helpers

from python.runfiles import runfiles
from tests.pypi.py_sdist_wheel.make_test_sdist import write_sdist_tar


def _builder_env() -> dict[str, str]:
    builder_dir = str(pathlib.Path(sdist_wheel_builder.__file__ or "").resolve().parent)
    return {
        **os.environ,
        "PYTHONDONTWRITEBYTECODE": "1",
        "PYTHONPATH": builder_dir,
    }


class SdistWheelBuilderTest(unittest.TestCase):
    def test_built_sdist_demo_whldir_and_whl_file(self):
        rf = runfiles.Create()
        assert rf is not None
        whldir_rloc = rf.Rlocation(
            "rules_python/tests/pypi/py_sdist_wheel/sdist_demo-0.5.0.whldir"
        )
        assert whldir_rloc is not None
        whls = list(pathlib.Path(whldir_rloc).glob("*.whl"))
        self.assertEqual(len(whls), 1)
        with zipfile.ZipFile(whls[0]) as zf:
            init_text = zf.read("sdist_demo/__init__.py").decode("utf-8")
            self.assertIn('GREETING = "patched_before_build"', init_text)

        # Verify the regular .sdist_build.whl File output has identical bytes,
        # satisfies Gazelle modules_mapping get_wheel_name, and works with
        # whl_filegroup.
        whl_file_rloc = rf.Rlocation(
            "rules_python/tests/pypi/py_sdist_wheel/sdist_demo-0.5.0.sdist_build.whl"
        )
        assert whl_file_rloc is not None
        whl_file_path = pathlib.Path(whl_file_rloc)
        self.assertTrue(whl_file_path.is_file())
        self.assertEqual(whl_file_path.read_bytes(), whls[0].read_bytes())
        # Gazelle modules_mapping get_wheel_name check: suffix == ".whl" and prefix before "-" is dist
        self.assertEqual(whl_file_path.suffix, ".whl")
        self.assertEqual(
            whl_file_path.name[: whl_file_path.name.find("-")], "sdist_demo"
        )
        # PEP 427 wheel filename check: only 1 '-' so pip/uv reject it as invalid wheel filename
        self.assertLess(whl_file_path.stem.count("-"), 4)

        whl_fg_rloc = rf.Rlocation(
            "rules_python/tests/pypi/py_sdist_wheel/sdist_demo_whl_fg/sdist_demo/__init__.py"
        )
        assert whl_fg_rloc is not None
        self.assertIn(
            'GREETING = "patched_before_build"',
            pathlib.Path(whl_fg_rloc).read_text(encoding="utf-8"),
        )

        for bare_name in ("sdist_demo_bare_a", "sdist_demo_bare_b"):
            bare_rloc = rf.Rlocation(
                f"rules_python/tests/pypi/py_sdist_wheel/{bare_name}.sdist_build.whl"
            )
            assert bare_rloc is not None
            self.assertTrue(pathlib.Path(bare_rloc).is_file())

    def test_cross_platform_pure_python_sdist_builds(self):
        rf = runfiles.Create()
        assert rf is not None
        native_whldir_rloc = rf.Rlocation(
            "rules_python/tests/pypi/py_sdist_wheel/sdist_demo-0.5.0.whldir"
        )
        assert native_whldir_rloc is not None
        native_whls = list(pathlib.Path(native_whldir_rloc).glob("*.whl"))
        self.assertEqual(len(native_whls), 1)

        cross_whldir_rel = os.environ["CROSS_WHLDIR"]
        cross_whldir_rloc = rf.Rlocation(f"rules_python/{cross_whldir_rel}")
        assert cross_whldir_rloc is not None
        cross_whls = list(pathlib.Path(cross_whldir_rloc).glob("*.whl"))
        self.assertEqual(len(cross_whls), 1)
        self.assertTrue(cross_whls[0].name.endswith("-none-any.whl"))
        self.assertEqual(cross_whls[0].name, native_whls[0].name)
        self.assertEqual(cross_whls[0].read_bytes(), native_whls[0].read_bytes())

    def test_is_pure_python_wheel(self):
        for name in (
            "foo-1.0-py3-none-any.whl",
            "foo-1.0-py2.py3-none-any.whl",
            "foo-1.0-1-py3-none-any.whl",
            "foo-1.0-cp313-none-any.whl",
        ):
            self.assertTrue(
                sdist_wheel_builder._is_pure_python_wheel(pathlib.Path(name)),
                msg=f"Expected pure-Python wheel for {name}",
            )
        for name in (
            "foo-1.0-cp313-cp313-manylinux_2_17_x86_64.whl",
            "foo-1.0-cp313-abi3-linux_x86_64.whl",
            "foo-1.0-py3-none-linux_x86_64.whl",
            "foo-1.0-cp313-cp313-win_amd64.whl",
            "foo-1.0-py3-none-any.tar.gz",
            "invalid.whl",
        ):
            self.assertFalse(
                sdist_wheel_builder._is_pure_python_wheel(pathlib.Path(name)),
                msg=f"Expected non-pure-Python wheel for {name}",
            )

    def test_cross_platform_non_pure_wheel_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            native_whl = tmp_path / "cext-1.0-cp313-cp313-linux_x86_64.whl"
            native_whl.write_bytes(b"fake")

            # Same-host platform-specific wheel is allowed.
            sdist_wheel_builder._validate_built_wheel(
                native_whl,
                is_cross=False,
                target_os="linux",
                target_cpu="x86_64",
                host_os="linux",
                host_cpu="x86_64",
            )
            self.assertTrue(native_whl.exists())

            # Cross-platform pure-Python wheel is allowed.
            pure_whl = tmp_path / "pure-1.0-py3-none-any.whl"
            pure_whl.write_bytes(b"fake")
            sdist_wheel_builder._validate_built_wheel(
                pure_whl,
                is_cross=True,
                target_os="macos",
                target_cpu="aarch64",
                host_os="linux",
                host_cpu="x86_64",
            )
            self.assertTrue(pure_whl.exists())

            # Cross-platform platform-specific wheel is rejected and deleted.
            with self.assertRaisesRegex(
                RuntimeError,
                r"only supports cross-platform builds for pure-Python \(\*-none-any\.whl\) wheels",
            ):
                sdist_wheel_builder._validate_built_wheel(
                    native_whl,
                    is_cross=True,
                    target_os="macos",
                    target_cpu="aarch64",
                    host_os="linux",
                    host_cpu="x86_64",
                )
            self.assertFalse(native_whl.exists())

    def test_mismatched_target_python_version_fails_before_build(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            proc = subprocess.run(
                [
                    sys.executable,
                    str(pathlib.Path(sdist_wheel_builder.__file__).resolve()),
                    "--sdist",
                    str(tmp_path / "unused.tar.gz"),
                    "--wheel-dir",
                    str(tmp_path / "out.whldir"),
                    "--target-python-version",
                    "2.7",
                ],
                capture_output=True,
                text=True,
                check=False,
                env=_builder_env(),
            )
            self.assertNotEqual(proc.returncode, 0)
            self.assertIn(
                "Target Python version (2.7) differs from build Python interpreter",
                proc.stderr,
            )

    def test_bad_pre_build_patch_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            sdist_tar = write_sdist_tar(
                tmp_path / "patch_fail-1.0.tar.gz",
                {
                    "patch_fail-1.0/setup.py": (
                        "from setuptools import setup\n"
                        "setup(name='patch-fail', version='1.0', packages=['patch_fail'])\n"
                    ),
                    "patch_fail-1.0/patch_fail/__init__.py": "X = 1\n",
                },
            )
            bad_patch = tmp_path / "bad.patch"
            bad_patch.write_text(
                "--- a/patch_fail/__init__.py\n"
                "+++ b/patch_fail/__init__.py\n"
                "@@ -1,1 +1,1 @@\n"
                "-DOES_NOT_MATCH = 1\n"
                "+X = 2\n",
                encoding="utf-8",
            )
            proc = subprocess.run(
                [
                    sys.executable,
                    str(pathlib.Path(sdist_wheel_builder.__file__).resolve()),
                    "--sdist",
                    str(sdist_tar),
                    "--wheel-dir",
                    str(tmp_path / "out.whldir"),
                    "--patch",
                    f"{bad_patch}:1",
                ],
                capture_output=True,
                text=True,
                check=False,
                env=_builder_env(),
            )
            self.assertNotEqual(proc.returncode, 0)
            self.assertIn("context mismatch", proc.stderr)

    def test_dep_file_conflict_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            fp_a = tmp_path / "src/util/__init__.py"
            fp_b = tmp_path / "bin/util/__init__.py"
            fp_a.parent.mkdir(parents=True, exist_ok=True)
            fp_b.parent.mkdir(parents=True, exist_ok=True)
            fp_a.write_text("A = 1\n", encoding="utf-8")
            fp_b.write_text("B = 2\n", encoding="utf-8")
            with self.assertRaisesRegex(
                ValueError,
                "Conflicting build_deps files map to the same path '_main/util/__init__.py'",
            ):
                sdist_wheel_builder._stage_dep_files(
                    deps_dir=tmp_path / "deps",
                    prefix=tmp_path,
                    workspace_name="_main",
                    import_roots=["_main"],
                    dep_files=[
                        "src/util/__init__.py=util/__init__.py",
                        "bin/util/__init__.py=util/__init__.py",
                    ],
                )

    def test_missing_import_root_fails_and_non_wheel_bin_ignored(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            fp = tmp_path / "external/pypi_foo/site-packages/foo/__init__.py"
            fp.parent.mkdir(parents=True, exist_ok=True)
            fp.write_text("X = 1\n", encoding="utf-8")
            with self.assertRaisesRegex(
                ValueError,
                "Import root 'site-packages' does not exist under staged build_deps",
            ):
                sdist_wheel_builder._stage_dep_files(
                    deps_dir=tmp_path / "deps",
                    prefix=tmp_path,
                    workspace_name="_main",
                    import_roots=["site-packages"],
                    dep_files=[
                        "external/pypi_foo/site-packages/foo/__init__.py=../pypi_foo/site-packages/foo/__init__.py"
                    ],
                )

            non_wheel = tmp_path / "non_wheel_tree"
            (non_wheel / "bin").mkdir(parents=True, exist_ok=True)
            wheel_py, _, bin_dirs = (
                sdist_wheel_builder._resolve_wheel_and_bootstrap_paths(
                    tmp_path, ["non_wheel_tree"], []
                )
            )
            self.assertEqual(wheel_py, [])
            self.assertEqual(bin_dirs, [])

    def test_missing_build_backend_hint(self):
        self.assertEqual(
            sdist_wheel_helpers.missing_build_backend_hint(
                "pip._vendor.pyproject_hooks._impl.BackendUnavailable: "
                "Cannot import 'hatchling.build'\n"
            ),
            "\nHint: The build backend 'hatchling.build' could not be "
            "imported. Builds run with '--no-index --no-build-isolation', so "
            "the build backend, its plugins and the sdist's pyproject.toml "
            "'[build-system] requires' must be added to "
            "'py_sdist_wheel.build_deps'.",
        )
        self.assertIn(
            "The module 'hatch_vcs' could not be imported.",
            sdist_wheel_helpers.missing_build_backend_hint(
                "ModuleNotFoundError: No module named 'hatch_vcs'\n"
            ),
        )
        self.assertEqual(
            sdist_wheel_helpers.missing_build_backend_hint("error: oops\n"), ""
        )

    def test_absolutize_and_sanitize_compile_flags(self):
        with tempfile.TemporaryDirectory() as tmp:
            prefix = pathlib.Path(tmp)
            rel_dir = prefix / "external/llvm/resource"
            rel_dir.mkdir(parents=True)
            rel_sysroot = prefix / "external/sysroot"
            rel_sysroot.mkdir(parents=True)

            self.assertEqual(
                sdist_wheel_builder._absolutize_flag(
                    prefix, "-resource-dir=external/llvm/resource"
                ),
                f"-resource-dir={rel_dir.absolute()}",
            )
            self.assertEqual(
                sdist_wheel_builder._absolutize_flag(
                    prefix, "--sysroot=external/sysroot"
                ),
                f"--sysroot={rel_sysroot.absolute()}",
            )
            self.assertEqual(
                sdist_wheel_builder._absolutize_flag(prefix, "-O2"),
                "-O2",
            )

            lib_dir = prefix / "external/toolchain/lib"
            lib_dir.mkdir(parents=True)
            static_lib = prefix / "external/toolchain/libfoo.a"
            static_lib.write_bytes(b"")
            self.assertEqual(
                sdist_wheel_builder._absolutize_flag(
                    prefix, "-Lexternal/toolchain/lib"
                ),
                f"-L{lib_dir.absolute()}",
            )
            self.assertEqual(
                sdist_wheel_builder._absolutize_flag(
                    prefix,
                    "-Wl,-Lexternal/toolchain/lib,external/toolchain/libfoo.a,--version-script=external/toolchain/libfoo.a,-rpath,$ORIGIN",
                ),
                f"-Wl,-L{lib_dir.absolute()},{static_lib.absolute()},--version-script={static_lib.absolute()},-rpath,$ORIGIN",
            )
            self.assertEqual(
                sdist_wheel_builder._absolutize_flags(
                    prefix,
                    ["-D", "external", "-U", "external", "-I", "external"],
                ),
                [
                    "-D",
                    "external",
                    "-U",
                    "external",
                    "-I",
                    str((prefix / "external").absolute()),
                ],
            )
            self.assertEqual(
                sdist_wheel_builder._absolutize_flag(
                    prefix, "--gcc-toolchain=external/toolchain/lib"
                ),
                f"--gcc-toolchain={lib_dir.absolute()}",
            )
            self.assertEqual(
                sdist_wheel_builder._absolutize_flag(
                    prefix, "external/toolchain/libfoo.a"
                ),
                str(static_lib.absolute()),
            )

            self.assertEqual(sdist_wheel_builder._resolve_tool(prefix, ""), "")
            self.assertEqual(
                sdist_wheel_builder._resolve_tool(prefix, "/usr/bin/gcc"),
                "/usr/bin/gcc",
            )
            self.assertEqual(
                sdist_wheel_builder._resolve_tool(
                    prefix, "external/toolchain/libfoo.a"
                ),
                str(static_lib.absolute()),
            )
            self.assertEqual(
                sdist_wheel_builder._resolve_tool(prefix, "nonexistent/tool"),
                "nonexistent/tool",
            )

            sanitized = sdist_wheel_builder._sanitize_compile_flags(
                [
                    "-O2",
                    '-D__DATE__="redacted"',
                    '-D__TIMESTAMP__="redacted"',
                    '-D__TIME__="redacted"',
                    "-resource-dir=external/llvm/old",
                ],
                ["-resource-dir=external/llvm/resource"],
            )
            self.assertEqual(
                sanitized,
                [
                    "-O2",
                    '-D__DATE__="redacted"',
                    '-D__TIMESTAMP__="redacted"',
                    '-D__TIME__="redacted"',
                    "-resource-dir=external/llvm/resource",
                ],
            )

    def test_populate_scratch_bin_dir_posix_and_windows_launchers(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            sp = tmp_path / "site-packages"
            dist_info = sp / "demo_tool-1.0.dist-info"
            dist_info.mkdir(parents=True)
            (dist_info / "METADATA").write_text(
                "Metadata-Version: 2.1\nName: demo-tool\nVersion: 1.0\n",
                encoding="utf-8",
            )
            (dist_info / "entry_points.txt").write_text(
                "[console_scripts]\ndemo-cli = demo_tool:main\n",
                encoding="utf-8",
            )
            src_bin = tmp_path / "src_bin"
            src_bin.mkdir()
            copied_launcher = src_bin / "copied-cli"
            copied_launcher.write_text(
                "#!/bin/sh\n'''exec' \"$(dirname \"$0\")/python3\" \"$0\" \"$@\"\n' '''\n",
                encoding="utf-8",
            )

            posix_bin = tmp_path / "posix_bin"
            sdist_wheel_builder._populate_scratch_bin_dir(
                posix_bin,
                sys.executable,
                [src_bin],
                [str(sp)],
                is_windows=False,
            )
            copied_text = (posix_bin / "copied-cli").read_text(encoding="utf-8")
            self.assertNotIn("dirname", copied_text)
            self.assertIn("${0%/*}", copied_text)
            self.assertNotIn(
                "dirname",
                (posix_bin / "demo-cli").read_text(encoding="utf-8"),
            )

            win_bin = tmp_path / "win_bin"
            sdist_wheel_builder._populate_scratch_bin_dir(
                win_bin,
                sys.executable,
                [],
                [str(sp)],
                is_windows=True,
            )
            self.assertTrue((win_bin / "python.exe").exists())
            self.assertTrue((win_bin / "pythonw.exe").exists())
            self.assertTrue((win_bin / "demo-cli.bat").is_file())
            self.assertTrue((win_bin / "demo-cli-script.py").is_file())
            self.assertIn(
                '"%~dpn0-script.py"',
                (win_bin / "demo-cli.bat").read_text(encoding="utf-8"),
            )

    def test_apply_unified_patch_carries_relocated_hunk_offset(self):
        patch_text = (
            "--- a/sample.txt\n"
            "+++ b/sample.txt\n"
            "@@ -1 +1 @@\n"
            "-a\n"
            "+A\n"
            "@@ -2,0 +3 @@\n"
            "+X\n"
        )
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = pathlib.Path(tmp)
            patch_file = tmp_path / "relocated.patch"
            patch_file.write_text(patch_text, encoding="utf-8")

            # First hunk relocates from line 1 to line 2; second zero-context
            # hunk must carry that +1 shift and insert after 'b'.
            relocated_dir = tmp_path / "relocated"
            relocated_dir.mkdir()
            (relocated_dir / "sample.txt").write_text(
                "prefix\na\nb\n", encoding="utf-8"
            )
            sdist_wheel_helpers.apply_unified_patch(relocated_dir, patch_file, strip=1)
            self.assertEqual(
                (relocated_dir / "sample.txt").read_text(encoding="utf-8"),
                "prefix\nA\nb\nX\n",
            )

            # When no relocation occurs, placement is unchanged.
            exact_dir = tmp_path / "exact"
            exact_dir.mkdir()
            (exact_dir / "sample.txt").write_text("a\nb\n", encoding="utf-8")
            sdist_wheel_helpers.apply_unified_patch(exact_dir, patch_file, strip=1)
            self.assertEqual(
                (exact_dir / "sample.txt").read_text(encoding="utf-8"),
                "A\nb\nX\n",
            )

    def test_detect_host_cpu_fallback_when_platform_machine_empty(self):
        cases = (
            ("win-amd64", "x86_64"),
            ("win-arm64", "aarch64"),
            ("win32", "x86_32"),
            ("linux-x86_64", "x86_64"),
            ("macosx-14.0-arm64", "aarch64"),
        )
        for sysconfig_plat, expected_cpu in cases:
            with self.subTest(sysconfig_plat=sysconfig_plat):
                with unittest.mock.patch.object(
                    sdist_wheel_builder.platform, "machine", return_value=""
                ):
                    with unittest.mock.patch.object(
                        sdist_wheel_builder.sysconfig,
                        "get_platform",
                        return_value=sysconfig_plat,
                    ):
                        self.assertEqual(
                            sdist_wheel_builder._detect_host_cpu(), expected_cpu
                        )


if __name__ == "__main__":
    unittest.main()
