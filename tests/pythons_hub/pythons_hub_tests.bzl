"""Tests for the rendering of the `pythons_hub` repository."""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private:pythons_hub.bzl", "coverage_host_versions", "coverage_select")  # buildifier: disable=bzl-visibility

_tests = []

_SENTINEL = str(Label("//python/private:sentinel"))

def _is_python(python_version):
    return str(Label("//python/config_settings:is_python_" + python_version))

def _coverage_select(**kwargs):
    return coverage_select(actual = "@coverage//coverage", **kwargs)

def _test_coverage_select_without_versions(env):
    got = _coverage_select(python_versions = [])

    env.expect.that_str(got).equals('"{}"'.format(_SENTINEL))

_tests.append(_test_coverage_select_without_versions)

def _test_coverage_select(env):
    # The `X.Y` config settings match all of the `X.Y.Z` toolchains.
    got = _coverage_select(python_versions = ["3.12", "3.11"])

    env.expect.that_str(got).equals("""\
select(
    {{
        "{py311}": "@coverage//coverage",
        "{py312}": "@coverage//coverage",
        "//conditions:default": "{sentinel}",
    }},
)""".format(
        py311 = _is_python("3.11"),
        py312 = _is_python("3.12"),
        sentinel = _SENTINEL,
    ))

_tests.append(_test_coverage_select)

def _test_coverage_host_versions(env):
    got = coverage_host_versions(
        coverage_python_versions = ["3.11", "3.12", "3.13", "3.14"],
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
    env.expect.that_collection(got).contains_exactly(["3.12", "3.13"])

_tests.append(_test_coverage_host_versions)

def pythons_hub_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
