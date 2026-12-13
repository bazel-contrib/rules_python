"""Tests for where the `coverage` package of the executables comes from."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", rt_util = "util")
load("//python:py_binary.bzl", "py_binary")
load("//python/private:bzlmod_enabled.bzl", "BZLMOD_ENABLED")  # buildifier: disable=bzl-visibility
load("//python/private:common_labels.bzl", "labels")  # buildifier: disable=bzl-visibility

# The version that has `python.toolchain(configure_coverage_tool = True)` in
# the `MODULE.bazel` file.
_TOOLCHAIN_COVERAGE_VERSION = "3.12.16"

# A version without the coverage tool of the toolchain.
_NO_TOOLCHAIN_COVERAGE_VERSION = "3.14"

_TOOLCHAIN_COVERAGE = matching.str_matches(
    "*rules_python_coverage_*/coverage/__init__.py",
)
_FLAG_COVERAGE = matching.str_matches("*dev_pip_*/coverage/__init__.py")

_tests = []

def _coverage_test(
        name,
        *,
        impl,
        python_version,
        collect_code_coverage = True,
        coverage_flag = ""):
    rt_util.helper_target(
        py_binary,
        name = name + "_subject",
        srcs = [rt_util.empty_file(name + "_subject.py")],
    )
    config_settings = {
        "//command_line_option:collect_code_coverage": collect_code_coverage,
        labels.PYTHON_VERSION: python_version,
    }
    if coverage_flag:
        config_settings[labels.COVERAGE] = coverage_flag
    analysis_test(
        name = name,
        impl = impl,
        target = name + "_subject",
        config_settings = config_settings,
    )

def _test_toolchain_coverage(name):
    _coverage_test(
        name,
        impl = _test_toolchain_coverage_impl,
        python_version = _TOOLCHAIN_COVERAGE_VERSION,
    )

def _test_toolchain_coverage_impl(env, target):
    runfiles = env.expect.that_target(target).runfiles()
    runfiles.contains_predicate(_TOOLCHAIN_COVERAGE)
    runfiles.not_contains_predicate(_FLAG_COVERAGE)

_tests.append(_test_toolchain_coverage)

def _test_toolchain_coverage_only_when_collecting_coverage(name):
    _coverage_test(
        name,
        impl = _test_no_coverage_impl,
        python_version = _TOOLCHAIN_COVERAGE_VERSION,
        collect_code_coverage = False,
    )

def _test_no_coverage_impl(env, target):
    runfiles = env.expect.that_target(target).runfiles()
    runfiles.not_contains_predicate(_TOOLCHAIN_COVERAGE)
    runfiles.not_contains_predicate(_FLAG_COVERAGE)

_tests.append(_test_toolchain_coverage_only_when_collecting_coverage)

def _test_no_toolchain_coverage_for_the_other_versions(name):
    _coverage_test(
        name,
        impl = _test_no_coverage_impl,
        python_version = _NO_TOOLCHAIN_COVERAGE_VERSION,
    )

_tests.append(_test_no_toolchain_coverage_for_the_other_versions)

def _test_coverage_flag_takes_precedence(name):
    _coverage_test(
        name,
        impl = _test_coverage_flag_takes_precedence_impl,
        python_version = _TOOLCHAIN_COVERAGE_VERSION,
        coverage_flag = str(Label("@dev_pip//coverage")),
    )

def _test_coverage_flag_takes_precedence_impl(env, target):
    runfiles = env.expect.that_target(target).runfiles()
    runfiles.contains_predicate(_FLAG_COVERAGE)
    runfiles.not_contains_predicate(_TOOLCHAIN_COVERAGE)

_tests.append(_test_coverage_flag_takes_precedence)

def coverage_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    if not BZLMOD_ENABLED:
        # The `rules_python_coverage` and `dev_pip` hubs are only created
        # with bzlmod.
        return

    test_suite(name = name, tests = _tests)
