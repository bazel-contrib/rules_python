"""Tests for the rendering of the `pythons_hub` repository."""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private:pythons_hub.bzl", "coverage_select")  # buildifier: disable=bzl-visibility

_tests = []

def _coverage_select(**kwargs):
    return coverage_select(
        actual = "@coverage//coverage",
        rules_python = "rules_python",
        **kwargs
    )

def _test_coverage_select_without_versions(env):
    got = _coverage_select(
        coverage_python_versions = [],
        minor_mapping = {"3.12": "3.12.4"},
    )

    env.expect.that_str(got).equals('"@@rules_python//python/private:sentinel"')

_tests.append(_test_coverage_select_without_versions)

def _test_coverage_select(env):
    got = _coverage_select(
        coverage_python_versions = [
            # The other toolchains of a version in the `minor_mapping` are
            # matched as well.
            "3.12.1",
            "3.12.4",
            # The version is not in the `minor_mapping`.
            "3.11.9",
        ],
        minor_mapping = {"3.12": "3.12.4"},
    )

    env.expect.that_str(got).equals("""\
select(
    {
        "@@rules_python//python/config_settings:is_python_3.11.9": "@coverage//coverage",
        "@@rules_python//python/config_settings:is_python_3.12": "@coverage//coverage",
        "//conditions:default": "@@rules_python//python/private:sentinel",
    },
)""")

_tests.append(_test_coverage_select)

def pythons_hub_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
