"""Tests for comparing versions like the PEP 440 `==` operator."""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private/pypi:version_eq.bzl", "version_eq")  # buildifier: disable=bzl-visibility

_tests = []

def _test_version_eq(env):
    for version, want, expected in [
        ("1.2.0", "1.2", True),
        # The local version is ignored if it is not asked for.
        ("1.2.0+cpu", "1.2", True),
        ("1.2.1", "1.2", False),
        # The versions that are not valid are compared as strings.
        ("not-a-version", "not-a-version", True),
    ]:
        env.expect.where(
            version = version,
            want = want,
        ).that_bool(version_eq(version, want)).equals(expected)

_tests.append(_test_version_eq)

def version_eq_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
