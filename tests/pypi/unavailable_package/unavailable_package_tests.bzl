"""Tests for the target of a PyPI package without a wheel."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python:py_info.bzl", "PyInfo")
load("//python/private/pypi:unavailable_package.bzl", "unavailable_package")  # buildifier: disable=bzl-visibility

_tests = []

def _test_fail_at_execution(name):
    # The same definition as in the hub repositories.
    unavailable_package(
        name = name + "_subject",
        package = "foo",
        config_settings = [
            "//_config:is_cp311_linux_x86_64",
            "//_config:is_cp312",
        ],
        target_compatible_with = select({
            "//python/config_settings:_is_unavailable_package_mode_fail_at_execution": [],
            "//conditions:default": ["//python/private/pypi:wheel_available_for_current_config"],
        }),
        tags = ["manual"],
    )
    analysis_test(
        name = name,
        impl = _test_fail_at_execution_impl,
        target = name + "_subject",
        config_settings = {
            str(Label("//python/config_settings:unavailable_package_mode")): "fail_at_execution",
        },
    )

_tests.append(_test_fail_at_execution)

def _test_fail_at_execution_impl(env, target):
    # The target can be used in `deps` and the analysis succeeds, the action
    # that creates its only output explains why the build fails.
    env.expect.that_target(target).has_provider(PyInfo)
    env.expect.that_target(target).default_outputs().contains_exactly([
        "{package}/{name}.error",
    ])
    action = env.expect.that_target(target).action_named("PyUnavailablePackage")
    action.env().get(
        "UNAVAILABLE_PACKAGE_ERROR",
        factory = lambda value, *, meta: env.expect.that_str(value),
    ).contains("""\
The hub is configured for the current configuration, but the distribution
"foo" has no wheel for it. This distribution supports the following
Python configuration settings:
    //_config:is_cp311_linux_x86_64
    //_config:is_cp312
""")

def unavailable_package_test_suite(name):
    test_suite(name = name, tests = _tests)
