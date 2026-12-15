"""Tests that toolchain constraints name real `constraint_value` targets."""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python:versions.bzl", "PLATFORMS")  # buildifier: disable=bzl-visibility

_tests = []

# Aliases in `@platforms` that make a `toolchain()` declaration depend on the
# configuration, so Bazel analyzes it once per configuration.
_ALIASES = [
    str(Label(alias))
    for alias in [
        "@platforms//cpu:arm",
        "@platforms//cpu:arm64",
        "@platforms//os:macos",
    ]
]

def _test_platform_constraints_are_not_aliases(env):
    found = []
    for name, platform in PLATFORMS.items():
        for constraint in platform.compatible_with:
            if str(Label(constraint)) in _ALIASES:
                found.append("{}: {}".format(name, constraint))
    env.expect.that_collection(found).contains_exactly([])

_tests.append(_test_platform_constraints_are_not_aliases)

def toolchain_constraints_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
