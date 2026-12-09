"""Analysis tests for py_sdist_wheel."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("//python:py_runtime.bzl", "py_runtime")
load("//python:py_runtime_pair.bzl", "py_runtime_pair")
load("//python/private:toolchain_types.bzl", "TARGET_TOOLCHAIN_TYPE")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:py_sdist_wheel.bzl", "py_sdist_wheel")  # buildifier: disable=bzl-visibility
load("//tests/support:support.bzl", "CC_TOOLCHAIN")

_tests = []

def _test_unrecognized_target_cpu_fails(name):
    native.platform(
        name = name + "_ppc32_platform",
        constraint_values = [
            "@platforms//os:linux",
            "@platforms//cpu:ppc32",
        ],
    )

    # Register a stub Python toolchain matching ppc32 so Bazel 7/8 does not
    # fall back to @bazel_tools//tools/python:_autodetecting_py_runtime_pair
    # (which fails toolchain resolution under --incompatible_python_disallow_native_rules
    # before py_sdist_wheel's implementation runs).
    py_runtime(
        name = name + "_ppc32_py_runtime",
        interpreter_path = "/usr/bin/python3",
        python_version = "PY3",
    )
    py_runtime_pair(
        name = name + "_ppc32_py_runtime_pair",
        py3_runtime = name + "_ppc32_py_runtime",
    )
    native.toolchain(
        name = name + "_ppc32_py_toolchain",
        target_compatible_with = [
            "@platforms//os:linux",
            "@platforms//cpu:ppc32",
        ],
        toolchain = name + "_ppc32_py_runtime_pair",
        toolchain_type = TARGET_TOOLCHAIN_TYPE,
    )
    py_sdist_wheel(
        name = name + "_subject",
        sdist = ":gen_demo_sdist",
        tags = ["manual"],
    )
    analysis_test(
        name = name,
        config_settings = {
            "//command_line_option:extra_toolchains": [
                str(native.package_relative_label(name + "_ppc32_py_toolchain")),
                CC_TOOLCHAIN,
            ],
            "//command_line_option:platforms": [
                str(native.package_relative_label(name + "_ppc32_platform")),
            ],
        },
        expect_failure = True,
        impl = _test_unrecognized_target_cpu_fails_impl,
        target = name + "_subject",
    )

def _test_unrecognized_target_cpu_fails_impl(env, target):
    env.expect.that_target(target).failures().contains_predicate(
        matching.contains(
            "Unrecognized OS and CPU platform (got os='linux', cpu=''). " +
            "See documentation for supported platforms: " +
            "https://rules-python.readthedocs.io/en/latest/support.html#supported-platforms",
        ),
    )

_tests.append(_test_unrecognized_target_cpu_fails)

def py_sdist_wheel_bzl_test_suite(name):
    test_suite(
        name = name,
        tests = _tests,
    )
