"""Tests for comparing versions like the PEP 440 `==` operator."""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private/pypi:version_eq.bzl", "version_eq")  # buildifier: disable=bzl-visibility

_tests = []

def _test_version_eq(env):
    for version, want, expected in [
        ("1.2.0", "1.2.0", True),
        # The zeros at the end and the spelling do not matter.
        ("1.2.0", "1.2", True),
        ("1.2", "1.2.0", True),
        ("1.0rc1", "1.0.0-RC.1", True),
        ("1.2.1", "1.2", False),
        # The local version is ignored only if it is not asked for.
        ("1.2.0+cpu", "1.2", True),
        ("1.2.0+cpu", "1.2.0+cpu", True),
        ("1.2.0+cpu", "1.2.0+gpu", False),
        ("1.2.0", "1.2.0+cpu", False),
        # The versions that are not valid are compared as strings.
        ("not-a-version", "not-a-version", True),
        ("not-a-version", "1.2", False),
        ("1.2", "not-a-version", False),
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
