"""Integration test for Unified PyPI Hub dynamic dependency resolution."""

import contextlib
import unittest

from tests.integration import runner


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

    def test_configure_testonly(self):
        self.run_bazel(
            "test",
            "//:test_testonly",
            "//:test_testonly_dep",
            "//:test_testonly_unified",
            "//:test_all_testonly_requirements",
        )
        self.run_bazel(
            "build",
            "//:bin_all_requirements",
            "//:bin_testonly_dep",
            "//:all_testonly_whl_and_data",
        )
        result = self.run_bazel("build", "//:bin_testonly", check=False)
        self.assertNotEqual(
            result.exit_code,
            0,
            "Expected the testonly package to be rejected in a binary",
        )
        self.assert_result_matches(
            result,
            r"non-test target '//:bin_testonly' depends on testonly",
        )

    def test_configure_testonly_wrapped_targets_are_not_public(self):
        result = self.run_bazel("build", "//:bin_testonly_wrapped", check=False)
        self.assertNotEqual(
            result.exit_code,
            0,
            "Expected the target that the testonly target wraps to be hidden",
        )
        self.assert_result_matches(
            result,
            r"alias '[^']*//six:_testonly_pkg'.*is not visible from",
        )

    def test_configure_testonly_pkg_has_default_outputs(self):
        result = self.run_bazel(
            "cquery",
            "--output=files",
            "@pypi_testonly//colorama:pkg",
        )
        self.assert_result_matches(result, r"colorama/__init__\.py")

    def test_configure_venvs(self):
        self.run_bazel(
            "test",
            "//:test_venv_colorama",
            "//:test_venv_dev",
            "//:test_venv_hidden_package",
            "//:test_default",
        )
        self.run_bazel("cquery", "//:bin_venv_six")
        result = self.run_bazel("build", "//:bin_venv_six", check=False)
        self.assertNotEqual(
            result.exit_code,
            0,
            "Expected build to fail during execution phase",
        )
        self.assert_result_matches(
            result,
            'ERROR: PyPI package "six" is not available when building under the venv "pypi_b_colorama" of PyPI hub "pypi_b"\\. Try adding it to the dependency_groups of this venv in pip\\.configure',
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
        original_content = path.read_text()
        path.write_text(new_content)
        try:
            yield
        finally:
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


if __name__ == "__main__":
    unittest.main()
