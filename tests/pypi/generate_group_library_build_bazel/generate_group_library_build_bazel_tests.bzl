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

""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private/pypi:generate_group_library_build_bazel.bzl", "generate_group_library_build_bazel", "group_library")  # buildifier: disable=bzl-visibility

_tests = []

def _test_simple(env):
    want = """\
load("@rules_python//python:py_library.bzl", "py_library")


## Group vbap

filegroup(
    name = "vbap_whl",
    srcs = [],
    data = [
        "@pypi_oletools//:_whl",
        "@pypi_pcodedmp//:_whl",
    ],
    visibility = [
        "@pypi_oletools//:__pkg__",
        "@pypi_pcodedmp//:__pkg__",
    ],
)

py_library(
    name = "vbap_pkg",
    srcs = [],
    deps = [
        "@pypi_oletools//:_pkg",
        "@pypi_pcodedmp//:_pkg",
    ],
    visibility = [
        "@pypi_oletools//:__pkg__",
        "@pypi_pcodedmp//:__pkg__",
    ],
)
"""
    actual = generate_group_library_build_bazel(
        repo_prefix = "pypi_",
        groups = {"vbap": ["pcodedmp", "oletools"]},
    )
    env.expect.that_str(actual).equals(want)

_tests.append(_test_simple)

def _test_in_hub(env):
    want = """\
load("@rules_python//python:py_library.bzl", "py_library")


## Group vbap

filegroup(
    name = "vbap_whl",
    srcs = [],
    data = [
        "//oletools:_whl",
        "//pcodedmp:_whl",
    ],
    visibility = ["//:__subpackages__"],
)

py_library(
    name = "vbap_pkg",
    srcs = [],
    deps = [
        "//oletools:_pkg",
        "//pcodedmp:_pkg",
    ],
    visibility = ["//:__subpackages__"],
)
"""
    actual = generate_group_library_build_bazel(
        repo_prefix = "",
        groups = {"vbap": ["pcodedmp", "oletools"]},
    )
    env.expect.that_str(actual).equals(want)

_tests.append(_test_in_hub)

def _test_in_hub_with_extras(env):
    actual = generate_group_library_build_bazel(
        repo_prefix = "",
        # The hub has a target with the members of each package.
        groups = {"vbap": ["Pcodedmp", "oletools[Full]; sys_platform == 'linux'"]},
    )

    # There are no whl targets for the extras, so the whl of the package is
    # in the group.
    env.expect.that_str(actual).contains("""\
filegroup(
    name = "vbap_whl",
    srcs = [],
    data = [
        "//oletools:_whl",
        "//pcodedmp:_whl",
    ],
    visibility = ["//:__subpackages__"],
)""")
    env.expect.that_str(actual).contains("""\
py_library(
    name = "vbap_pkg",
    srcs = [],
    deps = [
        "//oletools:_pkg",
        "//pcodedmp:_pkg",
    ],
    visibility = ["//:__subpackages__"],
)""")

_tests.append(_test_in_hub_with_extras)

def _test_with_extras_legacy(env):
    actual = generate_group_library_build_bazel(
        repo_prefix = "pip_",
        # The member with a marker is only in the group on the platforms
        # that the marker matches.
        groups = {"g": ["foo[a]; sys_platform == 'linux'", "bar"]},
    )

    want = """\
load("@rules_python//python:py_library.bzl", "py_library")
load("@rules_python//python/private/pypi:env_marker_setting.bzl", "env_marker_setting")


## Group g

filegroup(
    name = "g_whl",
    srcs = [],
    data = ["@pip_bar//:_whl"] + select(
        {
            ":is_g__foo__a_true": ["@pip_foo//:__whl[a]"],
            "//conditions:default": [],
        },
    ),
    visibility = [
        "@pip_bar//:__pkg__",
        "@pip_foo//:__pkg__",
    ],
)

py_library(
    name = "g_pkg",
    srcs = [],
    deps = ["@pip_bar//:_pkg"] + select(
        {
            ":is_g__foo__a_true": ["@pip_foo//:_[a]"],
            "//conditions:default": [],
        },
    ),
    visibility = [
        "@pip_bar//:__pkg__",
        "@pip_foo//:__pkg__",
    ],
)

env_marker_setting(
    name = "g__foo__a",
    expression = "sys_platform == 'linux'",
    visibility = ["//visibility:private"],
)
"""
    env.expect.that_str(actual).equals(want)

_tests.append(_test_with_extras_legacy)

def _test_marker_setting_names_are_unique(env):
    lib = group_library(
        "pip_",
        "g",
        # The names of the settings could be the same if they were joined
        # with single underscores.
        ["foo[x-member]; sys_platform == 'linux'", "foo-member-x; sys_platform == 'win32'"],
    )

    env.expect.that_dict(lib.settings).contains_exactly({
        "g__foo__x_member": "sys_platform == 'linux'",
        "g__foo_member_x": "sys_platform == 'win32'",
    })
    env.expect.that_dict(lib.lib_select).contains_exactly({
        "g__foo__x_member": ["@pip_foo//:_[x_member]"],
        "g__foo_member_x": ["@pip_foo_member_x//:_pkg"],
    })

_tests.append(_test_marker_setting_names_are_unique)

def generate_group_library_build_bazel_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
