"""Tests for the rendering of the `pythons_hub` repository."""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private:pythons_hub.bzl", "coverage_host_versions", "coverage_select")  # buildifier: disable=bzl-visibility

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

def _test_coverage_host_versions(env):
    got = coverage_host_versions(
        coverage_python_versions = ["3.11.9", "3.12.4", "3.13.1", "3.14.2"],
        host_compatible_repo_platforms = {
            # A custom toolchain name is not used for an `X.Y` version.
            "my_python_host": ["linux_x86_64"],
            # Not for this host.
            "python_3_11_host": ["osx_aarch64"],
            "python_3_12_host": ["linux_x86_64", "osx_aarch64"],
            # A pinned `X.Y.Z` toolchain is used for its `X.Y` version.
            "python_3_13_1_host": ["linux_x86_64"],
        },
        host_platform = "linux_x86_64",
    )

    # The `rules_python_coverage` pip hub skips the versions without a host
    # interpreter, so they must not select its `coverage` package.
    env.expect.that_collection(got).contains_exactly(["3.12.4", "3.13.1"])

_tests.append(_test_coverage_host_versions)

def pythons_hub_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
