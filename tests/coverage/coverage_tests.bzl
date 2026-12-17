"""Tests for where the `coverage` package of the executables comes from."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", rt_util = "util")
load("//python:py_binary.bzl", "py_binary")
load("//python:py_runtime.bzl", "py_runtime")
load("//python:py_runtime_pair.bzl", "py_runtime_pair")
load("//python/private:bzlmod_enabled.bzl", "BZLMOD_ENABLED")  # buildifier: disable=bzl-visibility
load("//python/private:common.bzl", "maybe_builtin_build_python_zip")  # buildifier: disable=bzl-visibility
load("//python/private:common_labels.bzl", "labels")  # buildifier: disable=bzl-visibility
load("//tests/support:support.bzl", "CC_TOOLCHAIN")
load("//tests/support/platforms:platforms.bzl", "platform_targets")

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
        coverage_flag = "",
        expect_failure = False,
        extra_config_settings = {}):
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
        config_settings = config_settings | extra_config_settings,
        expect_failure = expect_failure,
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

def _test_runtime_coverage_tool_takes_precedence(name):
    rt_util.helper_target(
        native.filegroup,
        name = name + "_coverage_tool",
        srcs = [rt_util.empty_file(name + "_coverage_tool.py")],
    )
    rt_util.helper_target(
        py_runtime,
        name = name + "_runtime",
        coverage_tool = name + "_coverage_tool",
        interpreter_path = "/fake/python3",
        python_version = "PY3",
    )
    rt_util.helper_target(
        py_runtime_pair,
        name = name + "_runtime_pair",
        py3_runtime = name + "_runtime",
    )
    rt_util.helper_target(
        native.toolchain,
        name = name + "_toolchain",
        toolchain = name + "_runtime_pair",
        toolchain_type = "//python:toolchain_type",
    )
    _coverage_test(
        name,
        impl = _test_runtime_coverage_tool_takes_precedence_impl,
        python_version = _TOOLCHAIN_COVERAGE_VERSION,
        extra_config_settings = {
            "//command_line_option:extra_toolchains": [
                str(native.package_relative_label(name + "_toolchain")),
            ],
        },
    )

def _test_runtime_coverage_tool_takes_precedence_impl(env, target):
    name = target.label.name.removesuffix("_subject")
    runfiles = env.expect.that_target(target).runfiles()
    runfiles.contains_predicate(
        matching.str_endswith("/{}_coverage_tool.py".format(name)),
    )
    runfiles.not_contains_predicate(_TOOLCHAIN_COVERAGE)

_tests.append(_test_runtime_coverage_tool_takes_precedence)

def _test_no_toolchain_coverage_impl(env, target):
    env.expect.that_target(target).runfiles().not_contains_predicate(
        _TOOLCHAIN_COVERAGE,
    )

def _test_no_toolchain_coverage_for_legacy_runtimes(name):
    # The legacy runtimes use the bootstrap of Bazel, which can only run the
    # `coverage_tool` of the runtime, and fail if `coverage` is a dependency.
    _coverage_test(
        name,
        impl = _test_no_toolchain_coverage_impl,
        python_version = _TOOLCHAIN_COVERAGE_VERSION,
        extra_config_settings = {
            "//command_line_option:extra_execution_platforms": [
                "@bazel_tools//tools:host_platform",
                platform_targets.LINUX_X86_64,
            ],
            "//command_line_option:extra_toolchains": [
                str(Label("//tests/support:legacy_py_runtime_toolchain")),
                CC_TOOLCHAIN,
            ],
            "//command_line_option:platforms": [platform_targets.LINUX_X86_64],
            labels.BUILD_PYTHON_ZIP: False,
        } | maybe_builtin_build_python_zip("false"),
    )

_tests.append(_test_no_toolchain_coverage_for_legacy_runtimes)

def _test_no_toolchain_coverage_on_windows(name):
    # Like with WORKSPACE, coverage collection is not supported on Windows.
    _coverage_test(
        name,
        impl = _test_no_toolchain_coverage_impl,
        python_version = _TOOLCHAIN_COVERAGE_VERSION,
        extra_config_settings = {
            "//command_line_option:extra_execution_platforms": [
                "@bazel_tools//tools:host_platform",
                platform_targets.WINDOWS_X86_64,
            ],
            "//command_line_option:extra_toolchains": [CC_TOOLCHAIN],
            "//command_line_option:platforms": [
                platform_targets.WINDOWS_X86_64,
            ],
        },
    )

_tests.append(_test_no_toolchain_coverage_on_windows)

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
