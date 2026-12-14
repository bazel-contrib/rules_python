"""Tests for the target of a PyPI package without a wheel."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("//python:py_info.bzl", "PyInfo")
load("//python/private:common_labels.bzl", "labels")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:unavailable_package.bzl", "unavailable_package")  # buildifier: disable=bzl-visibility

_tests = []

def _test_fail_at_execution(name):
    unavailable_package(
        name = name + "_subject",
        package = "foo",
        config_settings = [
            "//_config:is_cp311_linux_x86_64",
            "//_config:is_cp312",
        ],
    )
    analysis_test(
        name = name,
        impl = _test_fail_at_execution_impl,
        target = name + "_subject",
        config_settings = {
            labels.UNAVAILABLE_PACKAGE_MODE: "fail_at_execution",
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
    action.argv().contains_predicate(matching.contains("""\
The hub is configured for the current configuration, but the distribution
"foo" has no wheel for it. This distribution supports the following
Python configuration settings:
    //_config:is_cp311_linux_x86_64
    //_config:is_cp312
"""))

def unavailable_package_test_suite(name):
    test_suite(name = name, tests = _tests)
