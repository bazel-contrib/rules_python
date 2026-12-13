# Copyright 2023 The Bazel Authors. All rights reserved.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

"""render_pkg_aliases tests"""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load(
    "//python/private/pypi:render_pkg_aliases.bzl",
    "available_extras",
    "get_whl_flag_versions",
    "render_multiplatform_pkg_aliases",
    "render_pkg_aliases",
)  # buildifier: disable=bzl-visibility
load("//python/private/pypi:whl_config_setting.bzl", "whl_config_setting")  # buildifier: disable=bzl-visibility

_tests = []

def _test_empty(env):
    actual = render_pkg_aliases(
        aliases = None,
    )

    want = {}

    env.expect.that_dict(actual).contains_exactly(want)

_tests.append(_test_empty)

def _test_legacy_aliases(env):
    actual = render_pkg_aliases(
        aliases = {
            "foo": "pypi_foo",
        },
    )

    want_key = "foo/BUILD.bazel"
    want_content = """\
load("@rules_python//python/private/pypi:pkg_aliases.bzl", "pkg_aliases")

package(default_visibility = ["//visibility:public"])

pkg_aliases(
    name = "foo",
    actual = "pypi_foo",
)"""

    env.expect.that_dict(actual).contains_exactly({want_key: want_content})

_tests.append(_test_legacy_aliases)

def _test_hidden_aliases(env):
    actual = render_pkg_aliases(
        aliases = {
            "bar": "pypi_bar",
            "foo": "pypi_foo",
        },
        exposed_packages = ["foo"],
    )

    env.expect.that_str(actual["bar/BUILD.bazel"]).equals("""\
load("@rules_python//python/private/pypi:pkg_aliases.bzl", "pkg_aliases")

package(default_visibility = [
    "@pypi_bar//:__pkg__",
    "@pypi_foo//:__pkg__",
])

pkg_aliases(
    name = "bar",
    actual = "pypi_bar",
)""")
    env.expect.that_str(actual["foo/BUILD.bazel"]).equals("""\
load("@rules_python//python/private/pypi:pkg_aliases.bzl", "pkg_aliases")

package(default_visibility = ["//visibility:public"])

pkg_aliases(
    name = "foo",
    actual = "pypi_foo",
)""")

_tests.append(_test_hidden_aliases)

def _test_hidden_aliases_in_groups(env):
    actual = render_pkg_aliases(
        aliases = {
            "bar": "pypi_bar",
            "baz": "pypi_baz",
        },
        requirement_cycles = {
            "group": ["bar", "baz"],
        },
        exposed_packages = ["baz"],
    )

    env.expect.that_str(actual["bar/BUILD.bazel"]).equals("""\
load("@rules_python//python/private/pypi:pkg_aliases.bzl", "pkg_aliases")

package(default_visibility = [
    "@pypi_bar//:__pkg__",
    "@pypi_baz//:__pkg__",
    "//_groups:__pkg__",
])

pkg_aliases(
    name = "bar",
    actual = "pypi_bar",
    group_name = "group",
)""")

_tests.append(_test_hidden_aliases_in_groups)

def _test_bzlmod_aliases(env):
    # Use this function as it is used in pip_repository
    actual = render_multiplatform_pkg_aliases(
        aliases = {
            "bar-baz": {
                whl_config_setting(
                    # Add one with micro version to mimic construction in the extension
                    version = "3.2.2",
                ): "pypi_32_bar_baz",
                whl_config_setting(
                    version = "3.2",
                    target_platforms = [
                        "cp32_linux_x86_64",
                    ],
                ): "pypi_32_bar_baz_linux_x86_64",
            },
        },
        extra_hub_aliases = {"bar_baz": ["foo"]},
        platform_config_settings = {
            "linux_x86_64": [
                "@platforms//os:linux",
                "@platforms//cpu:x86_64",
            ],
        },
    )

    want_key = "bar_baz/BUILD.bazel"
    want_content = """\
load("@rules_python//python/private/pypi:pkg_aliases.bzl", "pkg_aliases")
load("@rules_python//python/private/pypi:whl_config_setting.bzl", "whl_config_setting")

package(default_visibility = ["//visibility:public"])

pkg_aliases(
    name = "bar_baz",
    actual = {
        "//_config:is_cp322": "pypi_32_bar_baz",
        whl_config_setting(
            target_platforms = ("cp32_linux_x86_64",),
            version = "3.2",
        ): "pypi_32_bar_baz_linux_x86_64",
    },
    extra_aliases = ["foo"],
)"""

    env.expect.that_str(actual.pop("_config/BUILD.bazel")).equals(
        """\
load("@rules_python//python/private/pypi:config_settings.bzl", "config_settings")

config_settings(
    name = "config_settings",
    platform_config_settings = {
        "linux_x86_64": [
            "@platforms//os:linux",
            "@platforms//cpu:x86_64",
        ],
    },
    python_versions = ["3.2"],
    visibility = ["//:__subpackages__"],
)""",
    )
    env.expect.that_collection(actual.keys()).contains_exactly([want_key])
    env.expect.that_str(actual[want_key]).equals(want_content)

_tests.append(_test_bzlmod_aliases)

def _test_bzlmod_aliases_target_platforms(env):
    actual = render_multiplatform_pkg_aliases(
        aliases = {
            "bar": {
                whl_config_setting(
                    version = "3.2",
                    target_platforms = [
                        "cp32_linux_x86_64",
                    ],
                ): "pypi_32_bar_linux_x86_64",
            },
        },
        platform_config_settings = {
            "linux_x86_64": ["@platforms//os:linux"],
            "windows_x86_64": ["@platforms//os:windows"],
        },
        target_platforms = {
            "3.2": ["windows_x86_64", "linux_x86_64"],
            # No package has a wheel for this Python version.
            "3.3": ["linux_x86_64"],
        },
    )

    # The platforms are defined once for all of the packages of the hub.
    env.expect.that_dict(actual).keys().contains_exactly([
        "_config/BUILD.bazel",
        "_config/target_platforms.bzl",
        "bar/BUILD.bazel",
    ])
    env.expect.that_str(actual["_config/target_platforms.bzl"]).equals("""\
\"\"\"The platforms that the hub is configured for by the Python version.\"\"\"

TARGET_PLATFORMS = {
    "3.2": [
        "linux_x86_64",
        "windows_x86_64"
    ],
    "3.3": [
        "linux_x86_64"
    ]
}
""")
    env.expect.that_str(actual["bar/BUILD.bazel"]).equals("""\
load("@rules_python//python/private/pypi:pkg_aliases.bzl", "pkg_aliases")
load("@rules_python//python/private/pypi:whl_config_setting.bzl", "whl_config_setting")
load("//_config:target_platforms.bzl", "TARGET_PLATFORMS")

package(default_visibility = ["//visibility:public"])

pkg_aliases(
    name = "bar",
    actual = {
        whl_config_setting(
            target_platforms = ("cp32_linux_x86_64",),
            version = "3.2",
        ): "pypi_32_bar_linux_x86_64",
    },
    target_platforms = TARGET_PLATFORMS,
)""")

    # The config settings exist for all of the Python versions that the
    # packages use in their `select()`, also for the ones without any wheel.
    env.expect.that_str(actual["_config/BUILD.bazel"]).equals("""\
load("@rules_python//python/private/pypi:config_settings.bzl", "config_settings")

config_settings(
    name = "config_settings",
    platform_config_settings = {
        "linux_x86_64": ["@platforms//os:linux"],
        "windows_x86_64": ["@platforms//os:windows"],
    },
    python_versions = [
        "3.2",
        "3.3",
    ],
    visibility = ["//:__subpackages__"],
)""")

_tests.append(_test_bzlmod_aliases_target_platforms)

def _test_aliases_are_created_for_all_wheels(env):
    actual = render_pkg_aliases(
        aliases = {
            "bar": {
                whl_config_setting(version = "3.1"): "pypi_31_bar",
                whl_config_setting(version = "3.2"): "pypi_32_bar",
            },
            "foo": {
                whl_config_setting(version = "3.1"): "pypi_32_foo",
                whl_config_setting(version = "3.2"): "pypi_31_foo",
            },
        },
    )

    want_files = [
        "bar/BUILD.bazel",
        "foo/BUILD.bazel",
    ]

    env.expect.that_dict(actual).keys().contains_exactly(want_files)

_tests.append(_test_aliases_are_created_for_all_wheels)

def _test_aliases_with_groups(env):
    actual = render_pkg_aliases(
        aliases = {
            "bar": {
                whl_config_setting(version = "3.1"): "pypi_31_bar",
                whl_config_setting(version = "3.2"): "pypi_32_bar",
            },
            "baz": {
                whl_config_setting(version = "3.1"): "pypi_31_baz",
                whl_config_setting(version = "3.2"): "pypi_32_baz",
            },
            "foo": {
                whl_config_setting(version = "3.1"): "pypi_32_foo",
                whl_config_setting(version = "3.2"): "pypi_31_foo",
            },
        },
        requirement_cycles = {
            "group": ["bar", "baz"],
        },
    )

    want_files = [
        "bar/BUILD.bazel",
        "foo/BUILD.bazel",
        "baz/BUILD.bazel",
        "_groups/BUILD.bazel",
    ]
    env.expect.that_dict(actual).keys().contains_exactly(want_files)

    want_key = "_groups/BUILD.bazel"

    # Just check that it contains a private whl
    env.expect.that_str(actual[want_key]).contains("//bar:_whl")

    want_key = "bar/BUILD.bazel"

    # Just check that we pass the group name
    env.expect.that_str(actual[want_key]).contains("group_name = \"group\"")

_tests.append(_test_aliases_with_groups)

def _test_empty_flag_versions(env):
    got = get_whl_flag_versions(
        settings = [],
    )
    want = {}
    env.expect.that_dict(got).contains_exactly(want)

_tests.append(_test_empty_flag_versions)

def _test_get_python_versions(env):
    got = get_whl_flag_versions(
        settings = {
            whl_config_setting(version = "3.3"): "foo",
            whl_config_setting(version = "3.2"): "foo",
        },
    )
    want = {
        "python_versions": ["3.2", "3.3"],
    }
    env.expect.that_dict(got).contains_exactly(want)

_tests.append(_test_get_python_versions)

def _test_get_python_versions_with_target_platforms(env):
    got = get_whl_flag_versions(
        settings = [
            whl_config_setting(version = "3.3", target_platforms = ["cp33_linux_x86_64"]),
            whl_config_setting(version = "3.2", target_platforms = ["cp32_linux_x86_64", "cp32_osx_aarch64"]),
        ],
    )
    want = {
        "python_versions": ["3.2", "3.3"],
        "target_platforms": [
            "linux_x86_64",
            "osx_aarch64",
        ],
    }
    env.expect.that_dict(got).contains_exactly(want)

_tests.append(_test_get_python_versions_with_target_platforms)

def _test_get_flag_versions_from_alias_target_platforms(env):
    got = get_whl_flag_versions(
        settings = [
            whl_config_setting(version = "3.3"),
            whl_config_setting(
                version = "3.3",
                target_platforms = ["cp33_linux_x86_64"],
            ),
        ],
    )
    want = {
        "python_versions": ["3.3"],
        "target_platforms": ["linux_x86_64"],
    }
    env.expect.that_dict(got).contains_exactly(want)

_tests.append(_test_get_flag_versions_from_alias_target_platforms)

def _test_aliases_with_extras(env):
    actual = render_pkg_aliases(
        aliases = {
            "foo": {
                whl_config_setting(version = "3.2", extras = ["b", "a"]): "pypi_32_foo",
            },
        },
    )

    env.expect.that_str(actual["foo/BUILD.bazel"]).contains("""\
pkg_aliases(
    name = "foo",
    actual = {
        whl_config_setting(
            extras = ("a", "b"),
            version = "3.2",
        ): "pypi_32_foo",
    },
)""")

_tests.append(_test_aliases_with_extras)

def _test_available_extras(env):
    got = available_extras({
        "bar": {
            whl_config_setting(version = "3.2"): "pypi_32_bar",
        },
        "foo": {
            whl_config_setting(version = "3.2", target_platforms = ["cp32_linux_x86_64"], extras = ["b"]): "pypi_32_foo",
            whl_config_setting(version = "3.2", target_platforms = ["cp32_osx_aarch64"], extras = ["a", "b"]): "pypi_32_foo",
        },
    })

    env.expect.that_dict(got).contains_exactly({
        "bar": [],
        "foo": ["a", "b"],
    })

_tests.append(_test_available_extras)

def _test_aliases_with_extras_for_repo_names(env):
    actual = render_pkg_aliases(
        aliases = {
            "foo": "pypi_foo",
        },
        extras = {"foo": ["a"]},
    )

    env.expect.that_str(actual["foo/BUILD.bazel"]).contains("""\
pkg_aliases(
    name = "foo",
    actual = "pypi_foo",
    extras = ["a"],
)""")

_tests.append(_test_aliases_with_extras_for_repo_names)

def _test_groups_with_extras(env):
    actual = render_pkg_aliases(
        aliases = {
            "bar": {whl_config_setting(version = "3.1"): "pypi_31_bar"},
            "foo": {whl_config_setting(version = "3.1"): "pypi_31_foo"},
        },
        requirement_cycles = {
            "group": [
                "Bar",
                "foo[Extra]",
                "foo[Other,Extra]; sys_platform == 'linux'",
                "not-in-the-hub",
            ],
        },
    )

    env.expect.that_str(actual["foo/BUILD.bazel"]).contains("""\
    group_name = "group",
    group_extras = ["extra", "other"],
    group_markers = {"other": "sys_platform == 'linux'"},
""")
    env.expect.that_str(actual["_groups/BUILD.bazel"]).contains("""\
    deps = [
        "//bar:_pkg",
        "//foo:_pkg",
    ],
""")
    env.expect.that_str(actual["bar/BUILD.bazel"]).contains("""\
    group_name = "group",
""")
    env.expect.that_bool("group_extras" in actual["bar/BUILD.bazel"]).equals(False)

_tests.append(_test_groups_with_extras)

def render_pkg_aliases_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
