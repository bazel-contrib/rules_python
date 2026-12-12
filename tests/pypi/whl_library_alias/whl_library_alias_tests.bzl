"""Tests for the `whl_library_alias` repository rule of `multi_pip_parse`."""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private/pypi:whl_library_alias.bzl", "render_whl_library_alias_build")  # buildifier: disable=bzl-visibility

_tests = []

_MINOR_MAPPING = {
    "3.10": "3.10.1",
    "3.11": "3.11.2",
    "3.12": "3.12.3",
}

def _render(**kwargs):
    return render_whl_library_alias_build(
        minor_mapping = _MINOR_MAPPING,
        rules_python = "rules_python",
        wheel_name = "foo",
        **kwargs
    )

def _test_default_version(env):
    got = _render(
        default_version = "3.10",
        python_versions = ["3.10", "3.11"],
        version_map = {"3.10": "pip_310_", "3.11": "pip_311_"},
    )

    env.expect.that_str(got).contains("""\
alias(
    name = "pkg",
    actual = select({
        "@rules_python//python/config_settings:is_python_3.10.1": "@pip_310_foo//:pkg",
        "@rules_python//python/config_settings:is_python_3.11.2": "@pip_311_foo//:pkg",
        "//conditions:default": "@pip_310_foo//:pkg",
    },
    ),
    visibility = ["//visibility:public"],
)""")
    env.expect.that_bool("_no_wheel_for_current_config" in got).equals(False)

_tests.append(_test_default_version)

def _test_default_version_is_used_for_the_other_versions(env):
    # The package is not in the requirements of 3.11, but the default version
    # has always been used for anything that does not match.
    got = _render(
        default_version = "3.10",
        python_versions = ["3.10", "3.11"],
        version_map = {"3.10": "pip_310_"},
    )

    env.expect.that_str(got).contains("""\
        "@rules_python//python/config_settings:is_python_3.10.1": "@pip_310_foo//:whl",
        "//conditions:default": "@pip_310_foo//:whl",
""")
    env.expect.that_bool("_no_wheel_for_current_config" in got).equals(False)

_tests.append(_test_default_version_is_used_for_the_other_versions)

def _test_not_configured_is_an_error(env):
    # Without the Python versions of the hub everything else is an error.
    got = _render(
        default_version = "",
        python_versions = [],
        version_map = {"3.11": "pip_311_"},
    )

    env.expect.that_str(got).contains("""\
alias(
    name = "pkg",
    actual = select({
        "@rules_python//python/config_settings:is_python_3.11.2": "@pip_311_foo//:pkg",
    },
    no_match_error=\"\"\"No matching wheel for current configuration's Python version.
""")
    env.expect.that_bool("_no_wheel_for_current_config" in got).equals(False)
    env.expect.that_bool("//conditions:default" in got).equals(False)

_tests.append(_test_not_configured_is_an_error)

def _test_unavailable_for_python_version(env):
    got = _render(
        default_version = "",
        python_versions = ["3.10", "3.11", "3.12"],
        version_map = {"3.11": "pip_311_"},
    )

    # The hub is configured for 3.10 and 3.12, any other version is an error.
    env.expect.that_str(got).contains("""\
alias(
    name = "dist_info",
    actual = select({
        "@rules_python//python/config_settings:is_python_3.11.2": "@pip_311_foo//:dist_info",
        "@rules_python//python/config_settings:is_python_3.10.1": ":_no_wheel_for_current_config",
        "@rules_python//python/config_settings:is_python_3.12.3": ":_no_wheel_for_current_config",
    },
    no_match_error=\"\"\"No matching wheel for current configuration's Python version.
""")

    # The targets are defined once for all of the aliases.
    env.expect.that_str(got).contains("""\
load("@rules_python//python/private/pypi:unavailable_package.bzl", "unavailable_package")

# The package is not in the requirements of some of the Python versions, so
# the targets are incompatible with them. No platform has the constraint value.
unavailable_package(
    name = "_no_wheel_for_current_config",
    package = "foo",
    config_settings = ["@rules_python//python/config_settings:is_python_3.11.2"],
    target_compatible_with = select({
        "@rules_python//python/config_settings:_is_unavailable_package_mode_fail_at_execution": [],
        "//conditions:default": ["@rules_python//python/private/pypi:wheel_available_for_current_config"],
    }),
    tags = ["manual"],
)
""")
    env.expect.that_str(got).contains("""\
alias(
    name = "_no_wheel_for_current_config_error",
    actual = select(
        {"@rules_python//python/config_settings:is_not_matching_current_config": "@rules_python//python:none"},
        no_match_error = \"\"\"No matching wheel for current configuration's Python version.
""")

_tests.append(_test_unavailable_for_python_version)

def _test_unavailable_for_default_version(env):
    # This used to fail in the repository rule.
    got = _render(
        default_version = "3.10",
        python_versions = ["3.10", "3.11"],
        version_map = {"3.11": "pip_311_"},
    )

    env.expect.that_str(got).contains("""\
alias(
    name = "whl",
    actual = select({
        "@rules_python//python/config_settings:is_python_3.11.2": "@pip_311_foo//:whl",
        "@rules_python//python/config_settings:is_python_3.10.1": ":_no_wheel_for_current_config",
        "@rules_python//python/config_settings:is_python_version_unset": ":_no_wheel_for_current_config",
    },
    no_match_error=\"\"\"No matching wheel for current configuration's Python version.
""")

_tests.append(_test_unavailable_for_default_version)

def _test_versions_with_the_same_config_setting(env):
    # `3.11` and `3.11.2` have the same config setting, which can only be used
    # as a key once, and `3.12` and `3.12.3` are only unavailable once.
    got = _render(
        default_version = "",
        python_versions = ["3.11", "3.11.2", "3.12", "3.12.3"],
        version_map = {"3.11": "pip_311_"},
    )

    env.expect.that_str(got).contains("""\
alias(
    name = "pkg",
    actual = select({
        "@rules_python//python/config_settings:is_python_3.11.2": "@pip_311_foo//:pkg",
        "@rules_python//python/config_settings:is_python_3.12.3": ":_no_wheel_for_current_config",
    },
""")

_tests.append(_test_versions_with_the_same_config_setting)

def whl_library_alias_test_suite(name):
    test_suite(
        name = name,
        basic_tests = _tests,
    )
