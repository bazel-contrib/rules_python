"""Integration test for Unified PyPI Hub dynamic dependency resolution."""

from __future__ import annotations

import contextlib
import hashlib
import re
import unittest
import zipfile
from pathlib import Path

from tests.integration import runner


def _write_wheel(
    dest_dir: Path,
    *,
    dist_name: str,
    version: str,
    init_py: str,
    requires_dist: list[str] | None = None,
) -> tuple[Path, str]:
    """Create a minimal pure-Python `.whl` archive and return `(path, sha256)`."""
    norm_name = dist_name.replace("-", "_")
    wheel_path = dest_dir / f"{norm_name}-{version}-py3-none-any.whl"
    dist_info = f"{norm_name}-{version}.dist-info"
    reqs = "".join(f"Requires-Dist: {r}\n" for r in (requires_dist or []))
    with zipfile.ZipFile(wheel_path, "w", zipfile.ZIP_DEFLATED) as zf:
        zf.writestr(f"{norm_name}/__init__.py", init_py)
        zf.writestr(
            f"{dist_info}/METADATA",
            f"Metadata-Version: 2.1\nName: {dist_name}\nVersion: {version}\n{reqs}",
        )
        zf.writestr(
            f"{dist_info}/WHEEL",
            "Wheel-Version: 1.0\nGenerator: test\nRoot-Is-Purelib: true\nTag: py3-none-any\n",
        )
        zf.writestr(f"{dist_info}/RECORD", "")
    return wheel_path, hashlib.sha256(wheel_path.read_bytes()).hexdigest()


def _extracted_wheel_dirs(external_dir: Path, pattern: str) -> list[Path]:
    """Return materialized wheel spoke directories matching `pattern`."""
    return [
        path
        for path in external_dir.glob(pattern)
        if path.is_dir()
        and not path.name.endswith("_whl")
        and not path.name.endswith(".marker")
    ]


class UnifiedPypiTest(runner.TestCase):
    def test_configure_hides_unexposed_packages(self):
        self.run_bazel("test", "//:test_filtered_direct")
        result = self.run_bazel("build", "//:bin_filtered_six", check=False)
        self.assertNotEqual(
            result.exit_code,
            0,
            "Expected the alias of the unexposed package to be hidden",
        )
        self.assert_result_matches(
            result,
            r"alias '[^']*//six:six'.*is not visible from",
        )

    def test_configure_hides_unexposed_packages_in_unified_hub(self):
        self.run_bazel("cquery", "//:bin_filtered_six_unified")
        result = self.run_bazel("build", "//:bin_filtered_six_unified", check=False)
        self.assertNotEqual(
            result.exit_code,
            0,
            "Expected build to fail during execution phase",
        )
        self.assert_result_matches(
            result,
            'ERROR: PyPI package "six" is not available when building under PyPI hub "pypi_filtered"\\. Try adding it to the requirements of this hub',
        )

    def test_default_fallback_hub(self):
        self.run_bazel("test", "//:test_default")

    def test_transitioned_hub(self):
        self.run_bazel("test", "//:test_a")

    def test_requirement_macro_default_hub(self):
        self.run_bazel("test", "//:test_requirement_default")

    def test_requirement_macro_transitioned_hub(self):
        self.run_bazel("test", "//:test_requirement_a")

    def test_requirements_bzl_requires_opt_in(self):
        module_bazel = self.repo_root / "MODULE.bazel"
        without_opt_in = module_bazel.read_text().replace(
            "pip.default(unified_hub_requirements_bzl = True)\n",
            "",
        )
        with self._temp_modify_file(module_bazel, without_opt_in):
            result = self.run_bazel(
                "cquery", "//:test_requirement_default", check=False
            )
            self.assertNotEqual(
                result.exit_code,
                0,
                "Expected loading @pypi//:requirements.bzl to fail without the opt-in",
            )
            self.assert_result_matches(
                result, r"cannot load '[^']*//:requirements\.bzl': no such file"
            )

    def test_cli_override(self):
        self.run_bazel(
            "run",
            "--@rules_python//python/config_settings:venv=pypi_a",
            "//:test_cli",
        )

    def test_platform_specific_package(self):
        for hub in ("auto", "pypi_b"):
            with self.subTest(hub=hub):
                self.run_bazel(
                    "build",
                    "--platforms=//:linux_x86_64",
                    f"--@rules_python//python/config_settings:venv={hub}",
                    "@pypi//six",
                    "@pypi//six:whl",
                )

    def test_platform_specific_package_rejects_unsupported_platform(self):
        result = self.run_bazel(
            "cquery",
            "--platforms=//:windows_x86_64",
            "@pypi//six",
            check=False,
        )
        self.assertNotEqual(result.exit_code, 0)
        self.assert_result_matches(result, "No matching wheel")

    def test_disjoint_package_cquery_succeeds_but_build_fails(self):
        self.run_bazel("cquery", "//:bin_six_a")
        result = self.run_bazel("build", "//:bin_six_a", check=False)
        self.assertNotEqual(
            result.exit_code,
            0,
            "Expected build to fail during execution phase",
        )
        self.assert_result_matches(
            result,
            'ERROR: PyPI package "six" is not available when building under PyPI hub "pypi_a"\\. Try adding it to the requirements of this hub',
        )

    def test_sibling_extra_alias_cquery_succeeds_but_build_fails(self):
        self.run_bazel("cquery", "//:bin_extra_b")
        result = self.run_bazel("build", "//:bin_extra_b", check=False)
        self.assertNotEqual(
            result.exit_code,
            0,
            "Expected build to fail during execution phase",
        )
        self.assert_result_matches(
            result,
            'ERROR: PyPI package "colorama:my_colorama" is not available when building under PyPI hub "pypi_b"\\. Try adding it to the requirements of this hub',
        )

    @contextlib.contextmanager
    def _temp_modify_file(self, path, new_content):
        symlink_target = path.resolve() if path.is_symlink() else None
        original_content = path.read_text()
        if symlink_target is not None:
            path.unlink()
        path.write_text(new_content)
        try:
            yield
        finally:
            if symlink_target is not None:
                path.unlink(missing_ok=True)
                path.symlink_to(symlink_target)
            else:
                path.write_text(original_content)

    def test_invalid_default_hub_fails_evaluation(self):
        module_bazel = self.repo_root / "MODULE.bazel"
        invalid_content = module_bazel.read_text().replace(
            'pip.default(default_hub = "pypi_b")',
            'pip.default(default_hub = "invalid_hub")',
        )
        with self._temp_modify_file(module_bazel, invalid_content):
            # Run bazel cquery and expect it to fail during loading/extension phase
            result = self.run_bazel("cquery", "//:test_default", check=False)
            self.assertNotEqual(
                result.exit_code,
                0,
                "Expected extension evaluation to fail due to invalid default_hub",
            )
            self.assert_result_matches(
                result,
                "default_hub 'invalid_hub' is not a defined PyPI hub",
            )

    def test_unimplemented_declared_dep_fails_build(self):
        # Even though cquery succeeds:
        self.run_bazel("cquery", "//:bin_declared_only")

        # Build must fail because the package is not implemented by any concrete hub
        result = self.run_bazel("build", "//:bin_declared_only", check=False)
        self.assertNotEqual(result.exit_code, 0)
        self.assert_result_matches(
            result,
            'ERROR: PyPI package "declared_only_pkg" is not available when building under PyPI hub "pypi_b"\\. Try adding it to the requirements of this hub',
        )

    def test_unimplemented_declared_dep_alias_fails_build(self):
        # Build must fail for alias too
        result = self.run_bazel("build", "//:bin_declared_only_alias", check=False)
        self.assertNotEqual(result.exit_code, 0)
        self.assert_result_matches(
            result,
            'ERROR: PyPI package "declared_only_pkg:declared-only-alias" is not available when building under PyPI hub "pypi_b"\\. Try adding it to the requirements of this hub',
        )

    def test_cross_hub_uv_lock_spoke_deduplication_and_venv_reset(self):
        wheels_dir = self.test_tmp_dir / "wheels"
        wheels_dir.mkdir(parents=True, exist_ok=True)

        leaf_whl, leaf_sha = _write_wheel(
            wheels_dir,
            dist_name="leaf-same",
            version="1.0.0",
            init_py='LEAF = "leaf-1.0"\n',
        )
        b_whl, b_sha = _write_wheel(
            wheels_dir,
            dist_name="b",
            version="1.0.0",
            init_py='import leaf_same\nVAL = "b-1.0:" + leaf_same.LEAF\n',
            requires_dist=[
                "leaf-same",
                "excluded-by-uv-override",
            ],
        )
        x1_whl, x1_sha = _write_wheel(
            wheels_dir,
            dist_name="x",
            version="1.0.0",
            init_py='import leaf_same\nVAL = "x-1.0"\n',
            requires_dist=["leaf-same"],
        )
        x2_whl, x2_sha = _write_wheel(
            wheels_dir,
            dist_name="x",
            version="2.0.0",
            init_py='import leaf_same\nVAL = "x-2.0"\n',
            requires_dist=["leaf-same"],
        )

        leaf_uri = leaf_whl.resolve().as_uri()
        b_uri = b_whl.resolve().as_uri()
        x1_uri = x1_whl.resolve().as_uri()
        x2_uri = x2_whl.resolve().as_uri()

        uv_ab_lock = self.repo_root / "uv_ab.lock"
        uv_bc_lock = self.repo_root / "uv_bc.lock"
        test_app_py = self.repo_root / "test_app.py"
        module_bazel = self.repo_root / "MODULE.bazel"
        build_bazel = self.repo_root / "BUILD.bazel"

        def _uv_lock(x_ver: str, x_uri: str, x_sha: str) -> str:
            return (
                'version = 1\nrequires-python = ">=3.11"\n\n'
                '[[package]]\nname = "b"\nversion = "1.0.0"\n'
                'source = { registry = "https://pypi.org/simple" }\n'
                'dependencies = [{ name = "leaf-same" }]\n'
                f'wheels = [{{ url = "{b_uri}", hash = "sha256:{b_sha}" }}]\n\n'
                '[[package]]\nname = "leaf-same"\nversion = "1.0.0"\n'
                'source = { registry = "https://pypi.org/simple" }\n'
                f'wheels = [{{ url = "{leaf_uri}", hash = "sha256:{leaf_sha}" }}]\n\n'
                f'[[package]]\nname = "x"\nversion = "{x_ver}"\n'
                'source = { registry = "https://pypi.org/simple" }\n'
                'dependencies = [{ name = "leaf-same" }]\n'
                f'wheels = [{{ url = "{x_uri}", hash = "sha256:{x_sha}" }}]\n'
            )

        extra_module = """
pip.parse(
    hub_name = "pypi_ab",
    python_version = "3.11",
    uv_lock = "//:uv_ab.lock",
)
use_repo(pip, "pypi_ab")

pip.parse(
    hub_name = "pypi_bc",
    python_version = "3.11",
    uv_lock = "//:uv_bc.lock",
)
use_repo(pip, "pypi_bc")
"""

        extra_build = """
py_test(
    name = "test_app_a",
    srcs = ["test_app.py"],
    args = ["1.0"],
    config_settings = {"@rules_python//python/config_settings:venv": "pypi_ab"},
    main = "test_app.py",
    deps = ["@pypi//b", "@pypi//x"],
)

py_test(
    name = "test_app_c",
    srcs = ["test_app.py"],
    args = ["2.0"],
    config_settings = {"@rules_python//python/config_settings:venv": "pypi_bc"},
    main = "test_app.py",
    deps = ["@pypi//b", "@pypi//x"],
)
"""

        created_files = (uv_ab_lock, uv_bc_lock, test_app_py)
        try:
            uv_ab_lock.write_text(_uv_lock("1.0.0", x1_uri, x1_sha))
            uv_bc_lock.write_text(_uv_lock("2.0.0", x2_uri, x2_sha))
            test_app_py.write_text(
                "import importlib.metadata, sys, b, leaf_same, x\n"
                "want = sys.argv[1]\n"
                'assert leaf_same.LEAF == "leaf-1.0"\n'
                'assert b.VAL == "b-1.0:leaf-1.0"\n'
                'assert x.VAL == f"x-{want}"\n'
                'assert importlib.metadata.version("b") == "1.0.0"\n'
                'assert importlib.metadata.version("x") == f"{want}.0"\n'
            )

            with contextlib.ExitStack() as stack:
                stack.enter_context(
                    self._temp_modify_file(
                        module_bazel, module_bazel.read_text() + extra_module
                    )
                )
                stack.enter_context(
                    self._temp_modify_file(
                        build_bazel, build_bazel.read_text() + extra_build
                    )
                )
                # Behavior Test 6: Both non-site-packages and site-packages venv modes pass.
                for site_pkgs in ("no", "yes"):
                    self.run_bazel(
                        "test",
                        f"--@rules_python//python/config_settings:venvs_site_packages={site_pkgs}",
                        "//:test_app_a",
                        "//:test_app_c",
                    )

                # Behavior Test 5: Shared spokes are analyzed once under a single reset
                # configuration hash while conflicting `x` remains per-hub.
                cquery_result = self.run_bazel(
                    "cquery",
                    'kind("py_library rule", deps(//:test_app_a + //:test_app_c))',
                )
                cquery_lines = [
                    line.strip()
                    for line in cquery_result.stdout.splitlines()
                    if line.strip()
                ]
                shared_b_pkg = [
                    line
                    for line in cquery_lines
                    if re.search(r"[+~@]pypi_shared_311_b_[0-9a-f]{8}//:pkg\b", line)
                ]
                shared_leaf_srcs = [
                    line
                    for line in cquery_lines
                    if re.search(
                        r"[+~@]pypi_shared_311_leaf_same_[0-9a-f]{8}//:srcs\b",
                        line,
                    )
                ]
                ab_x_pkg = [
                    line
                    for line in cquery_lines
                    if re.search(r"[+~@]pypi_ab_311_x_[^/]*//:pkg\b", line)
                ]
                bc_x_pkg = [
                    line
                    for line in cquery_lines
                    if re.search(r"[+~@]pypi_bc_311_x_[^/]*//:pkg\b", line)
                ]
                self.assertEqual(len(shared_b_pkg), 1, cquery_result.stdout)
                self.assertEqual(len(shared_leaf_srcs), 1, cquery_result.stdout)
                self.assertEqual(len(ab_x_pkg), 1, cquery_result.stdout)
                self.assertEqual(len(bc_x_pkg), 1, cquery_result.stdout)

                # AC4: External output_base contains 1 shared `b` directory, 0
                # per-hub `b` directories, and 2 per-hub `x` directories.
                output_base = Path(self.run_bazel("info", "output_base").stdout.strip())
                external_dir = output_base / "external"
                self.assertEqual(
                    len(_extracted_wheel_dirs(external_dir, "*pypi_shared_311_b_*")),
                    1,
                )
                self.assertEqual(
                    _extracted_wheel_dirs(external_dir, "*pypi_ab_311_b_*"),
                    [],
                )
                self.assertEqual(
                    _extracted_wheel_dirs(external_dir, "*pypi_bc_311_b_*"),
                    [],
                )
                self.assertEqual(
                    len(_extracted_wheel_dirs(external_dir, "*pypi_ab_311_x_*")),
                    1,
                )
                self.assertEqual(
                    len(_extracted_wheel_dirs(external_dir, "*pypi_bc_311_x_*")),
                    1,
                )
        finally:
            for path in created_files:
                path.unlink(missing_ok=True)


if __name__ == "__main__":
    unittest.main()
