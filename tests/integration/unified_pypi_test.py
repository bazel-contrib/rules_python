"""Integration test for Unified PyPI Hub dynamic dependency resolution."""

import contextlib
import sys
import unittest

from tests.integration import runner

_IS_WINDOWS = sys.platform == "win32"
_VENV_PYPI_C = "--@rules_python//python/config_settings:venv=pypi_c"
_FAIL_AT_EXECUTION = (
    "--@rules_python//python/config_settings:unavailable_package_mode=fail_at_execution"
)
_INCOMPATIBLE_OUTPUT = "--output=starlark"
_INCOMPATIBLE_EXPR = (
    "--starlark:expr=str(target.label) + ' incompatible='"
    " + str('IncompatiblePlatformProvider' in providers(target))"
)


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

    def test_platform_specific_package_is_incompatible(self):
        # The hub is configured for Windows, but `six` has no wheel for it,
        # so the targets are incompatible instead of failing the analysis.
        result = self.run_bazel(
            "cquery",
            "--platforms=//:windows_x86_64",
            _INCOMPATIBLE_OUTPUT,
            _INCOMPATIBLE_EXPR,
            "set(@pypi//six @pypi//six:whl @pypi_b//six)",
        )

        # The labels of the hubs are canonical, e.g. `@@rules_python++pip+pypi`.
        for want in (
            r"[+~]pypi//six:six",
            r"[+~]pypi//six:whl",
            r"[+~]pypi_b//six:six",
        ):
            with self.subTest(target=want):
                self.assert_result_matches(result, f"(?m){want} incompatible=True$")

        # The targets are compatible with the platforms with a wheel.
        result = self.run_bazel(
            "cquery",
            "--platforms=//:linux_x86_64",
            _INCOMPATIBLE_OUTPUT,
            _INCOMPATIBLE_EXPR,
            "@pypi//six",
        )
        # The alias is resolved to the target in the wheel repository.
        self.assert_result_matches(result, r"(?m)_six_\w+//:\w+ incompatible=False$")

    @unittest.skipIf(_IS_WINDOWS, "six is available on Windows in pypi_c")
    def test_platform_specific_package_dependents_are_incompatible(self):
        # The incompatibility propagates from the wheel repository alias
        # through the hub aliases to the `py_library` and the `py_test`.
        result = self.run_bazel(
            "cquery",
            _VENV_PYPI_C,
            _INCOMPATIBLE_OUTPUT,
            _INCOMPATIBLE_EXPR,
            "//unavailable:all",
        )
        for want in ("lib", "lib_test"):
            with self.subTest(target=want):
                self.assert_result_matches(
                    result, f"(?m)//unavailable:{want} incompatible=True$"
                )

    @unittest.skipIf(_IS_WINDOWS, "six is available on Windows in pypi_c")
    def test_platform_specific_package_is_skipped_in_wildcard_build(self):
        result = self.run_bazel("build", _VENV_PYPI_C, "//unavailable/...")
        self.assertEqual(result.exit_code, 0)

        result = self.run_bazel("test", _VENV_PYPI_C, "//unavailable/...")
        self.assertEqual(result.exit_code, 0)
        self.assert_result_matches(result, r"//unavailable:lib_test\s+SKIPPED")

    def test_platform_specific_package_fails_explicit_build(self):
        result = self.run_bazel(
            "build",
            "--platforms=//:windows_x86_64",
            "@pypi//six",
            check=False,
        )
        self._assert_incompatible_error(result, hub="pypi_b")

    @unittest.skipIf(_IS_WINDOWS, "six is available on Windows in pypi_c")
    def test_platform_specific_package_fails_explicit_build_of_dependents(self):
        for target in ("//unavailable:lib", "//unavailable:lib_test"):
            with self.subTest(target=target):
                result = self.run_bazel("build", _VENV_PYPI_C, target, check=False)
                self._assert_incompatible_error(result, hub="pypi_c")

    def _assert_incompatible_error(self, result, *, hub):
        self.assertNotEqual(result.exit_code, 0)
        self.assert_result_matches(
            result,
            "is incompatible and cannot be built, but was explicitly requested",
        )
        self.assert_result_matches(
            result,
            rf"{hub}//six:_no_wheel_for_current_config .*didn't satisfy "
            r"constraint .*//python/private/pypi:wheel_available_for_current_config",
        )

    def test_platform_specific_package_fails_at_execution(self):
        # With the flag the targets are compatible and the analysis succeeds.
        result = self.run_bazel(
            "cquery",
            "--platforms=//:windows_x86_64",
            _FAIL_AT_EXECUTION,
            _INCOMPATIBLE_OUTPUT,
            _INCOMPATIBLE_EXPR,
            "set(@pypi//six @pypi//six:whl @pypi//six:data @pypi//six:dist_info)",
        )
        self.assertNotIn("incompatible=True", result.stdout)
        self.assertEqual(result.stdout.count("incompatible=False"), 4, result.stdout)

        # Building any of them fails with the explanation.
        for target in ("@pypi//six", "@pypi//six:whl", "@pypi//six:dist_info"):
            with self.subTest(target=target):
                result = self.run_bazel(
                    "build",
                    "--platforms=//:windows_x86_64",
                    _FAIL_AT_EXECUTION,
                    target,
                    check=False,
                )
                self._assert_fails_at_execution(result, platform="windows_x86_64")

    @unittest.skipIf(_IS_WINDOWS, "six is available on Windows in pypi_c")
    def test_platform_specific_package_dependents_fail_at_execution(self):
        result = self.run_bazel(
            "cquery",
            _VENV_PYPI_C,
            _FAIL_AT_EXECUTION,
            _INCOMPATIBLE_OUTPUT,
            _INCOMPATIBLE_EXPR,
            "//unavailable:all",
        )
        for want in ("lib", "lib_test"):
            with self.subTest(target=want):
                self.assert_result_matches(
                    result, f"(?m)//unavailable:{want} incompatible=False$"
                )

        # The `py_library` does not need the files of its dependencies.
        self.run_bazel("build", _VENV_PYPI_C, _FAIL_AT_EXECUTION, "//unavailable:lib")

        # The `py_test` needs the sources of the package to be built.
        for target in ("//unavailable:lib_test", "//unavailable/..."):
            with self.subTest(target=target):
                result = self.run_bazel(
                    "build", _VENV_PYPI_C, _FAIL_AT_EXECUTION, target, check=False
                )
                self._assert_fails_at_execution(result)

    def test_platform_not_configured_in_hub_fails_analysis_in_all_modes(self):
        result = self.run_bazel(
            "cquery",
            "--platforms=//:linux_s390x",
            _FAIL_AT_EXECUTION,
            "@pypi//six",
            check=False,
        )
        self.assertNotEqual(result.exit_code, 0)
        self.assert_result_matches(result, "No matching wheel")
        self.assert_result_matches(result, "_no_wheel_for_current_config_error")

    def _assert_fails_at_execution(self, result, *, platform=""):
        self.assertNotEqual(result.exit_code, 0)
        output = result.stdout + result.stderr
        self.assertNotIn("is incompatible and cannot be built", output)
        self.assert_result_matches(
            result,
            r"ERROR: No matching wheel for current configuration's Python "
            r"version and platform\.",
        )
        self.assert_result_matches(result, r'the distribution\s+"six" has no wheel')
        self.assert_result_matches(result, rf"target platform: .*{platform}")
        self.assert_result_matches(result, "unavailable_package_mode=fail_at_execution")

    def test_platform_specific_package_error_target_explains(self):
        result = self.run_bazel(
            "build",
            "--platforms=//:windows_x86_64",
            "@pypi_b//six:_no_wheel_for_current_config_error",
            check=False,
        )
        self.assertNotEqual(result.exit_code, 0)
        self.assert_result_matches(result, "No matching wheel")

    def test_platform_not_configured_in_hub_fails_analysis(self):
        # The hub is not configured for the platform at all, which is still
        # an error, also for the packages that are available everywhere else.
        for package in ("six", "colorama"):
            with self.subTest(package=package):
                result = self.run_bazel(
                    "cquery",
                    "--platforms=//:linux_s390x",
                    f"@pypi//{package}",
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
