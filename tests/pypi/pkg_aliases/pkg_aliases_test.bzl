# Copyright 2024 The Bazel Authors. All rights reserved.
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

"""pkg_aliases tests"""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private:common_labels.bzl", "labels")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:config_settings.bzl", "config_settings")  # buildifier: disable=bzl-visibility
load(
    "//python/private/pypi:pkg_aliases.bzl",
    "multiplatform_whl_aliases",
    "pkg_aliases",
)  # buildifier: disable=bzl-visibility
load("//python/private/pypi:whl_config_setting.bzl", "whl_config_setting")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:whl_library_deps_targets.bzl", "whl_library_deps_targets")  # buildifier: disable=bzl-visibility

_tests = []

def _wheels_call(kwargs):
    """Return the args of a `filegroup` with the wheels without the `data`.

    The targets with the wheels are also `data`, so that their runfiles are
    forwarded without `--incompatible_filegroup_runfiles_for_data`.
    """
    kwargs = dict(kwargs)
    data = kwargs.pop("data", None)
    if data != kwargs["srcs"]:
        fail("Expected the srcs as the data, got: {}".format(data))
    return kwargs

def _test_legacy_aliases(env):
    got = {}
    pkg_aliases(
        name = "foo",
        actual = "repo",
        native = struct(
            alias = lambda name, actual, visibility = None: got.update({name: actual}),
        ),
        extra_aliases = ["my_special"],
    )

    # buildifier: disable=unsorted-dict-items
    want = {
        "foo": ":pkg",
        "pkg": ":[]",
        "[]": "@repo//:[]",
        "srcs": "@repo//:srcs",
        "whl_file": "@repo//:whl_file",
        "whl": ":_whl[]",
        "_whl[]": "@repo//:_whl[]",
        "data": "@repo//:data",
        "dist_info": "@repo//:dist_info",
        "extracted_whl_files": "@repo//:extracted_whl_files",
        "my_special": "@repo//:my_special",
    }

    env.expect.that_dict(got).contains_exactly(want)

_tests.append(_test_legacy_aliases)

def _test_config_setting_aliases(env):
    # Use this function as it is used in pip_repository
    got = {}
    unavailable = {}
    actual_no_match_error = []

    def mock_select(value, no_match_error = None):
        if no_match_error and no_match_error not in actual_no_match_error:
            actual_no_match_error.append(no_match_error)
        return value

    pkg_aliases(
        name = "bar_baz",
        actual = {
            "//:my_config_setting": "bar_baz_repo",
        },
        extra_aliases = ["my_special"],
        native = struct(
            alias = lambda *, name, actual, visibility = None, tags = None: got.update({name: actual}),
        ),
        rules = struct(
            unavailable_package = lambda *, name, **kwargs: unavailable.update({name: kwargs}),
        ),
        select = mock_select,
    )

    # buildifier: disable=unsorted-dict-items
    want = {
        "pkg": ":[]",
        "[]": {
            "//:my_config_setting": "@bar_baz_repo//:[]",
            "//conditions:default": "_no_wheel_for_current_config_error",
        },
        # Building this prints the current config values and fails with an
        # error that explains why the package is incompatible.
        "_no_wheel_for_current_config_error": {Label("//python/config_settings:is_not_matching_current_config"): labels.NONE},
    }
    env.expect.that_dict(got).contains_at_least(want)

    # The hub is not configured for anything else, so all of the targets fail
    # the analysis if there is no match and nothing is incompatible.
    for name in [
        "[]",
        "_whl[]",
        "data",
        "dist_info",
        "extracted_whl_files",
        "srcs",
        "whl_file",
        "my_special",
    ]:
        env.expect.that_dict(got[name]).contains_exactly({
            "//:my_config_setting": "@bar_baz_repo//:" + name,
            "//conditions:default": "_no_wheel_for_current_config_error",
        })
    env.expect.that_dict(unavailable).contains_exactly({})
    env.expect.that_collection(actual_no_match_error).has_size(1)
    env.expect.that_str(actual_no_match_error[0]).contains("""\
configuration settings:
    //:my_config_setting

""")
    env.expect.that_str(actual_no_match_error[0]).contains(
        "//python/config_settings:current_config=fail",
    )

_tests.append(_test_config_setting_aliases)

def _test_unavailable_platforms(env):
    got = {}
    unavailable = {}
    actual_no_match_error = []

    def mock_select(value, no_match_error = None):
        if no_match_error and no_match_error not in actual_no_match_error:
            actual_no_match_error.append(no_match_error)
        return value

    def mock_alias(*, name, actual, visibility = None, tags = None):
        _ = visibility, tags  # @unused
        got.update({name: actual})

    pkg_aliases(
        name = "bar_baz",
        actual = {
            whl_config_setting(
                version = "3.11",
                target_platforms = ("cp311_linux_x86_64",),
            ): "repo_311",
            # This is used for all of the platforms of the Python version.
            whl_config_setting(version = "3.12"): "repo_312",
        },
        extra_aliases = ["my_special"],
        target_platforms = {
            "3.11": ["linux_x86_64", "windows_x86_64"],
            "3.12": ["linux_x86_64", "windows_x86_64"],
            "3.13": ["linux_x86_64_freethreaded"],
        },
        native = struct(
            alias = mock_alias,
        ),
        rules = struct(
            unavailable_package = lambda *, name, **kwargs: unavailable.update({name: kwargs}),
        ),
        select = mock_select,
    )

    # The hub is configured for the platforms that the package has no wheel
    # for, so all of the targets are incompatible with them and the targets
    # depending on them are skipped. Anything else is an error.
    for name in [
        "[]",
        "_whl[]",
        "data",
        "dist_info",
        "extracted_whl_files",
        "srcs",
        "whl_file",
        "my_special",
    ]:
        env.expect.that_dict(got[name]).contains_exactly({
            "//_config:is_cp311_linux_x86_64": "@repo_311//:" + name,
            "//_config:is_cp311_windows_x86_64": "_no_wheel_for_current_config",
            "//_config:is_cp312": "@repo_312//:" + name,
            "//_config:is_cp313_linux_x86_64_freethreaded": "_no_wheel_for_current_config",
            "//conditions:default": "_no_wheel_for_current_config_error",
        })

    # The target lists the config settings that the package has a wheel for.
    env.expect.that_dict(unavailable).contains_exactly({
        "_no_wheel_for_current_config": {
            "config_settings": [
                "//_config:is_cp311_linux_x86_64",
                "//_config:is_cp312",
            ],
            "package": "bar_baz",
            "visibility": ["//visibility:private"],
        },
    })

    # The error only lists the config settings with a wheel.
    env.expect.that_collection(actual_no_match_error).has_size(1)
    env.expect.that_str(actual_no_match_error[0]).contains("""\
configuration settings:
    //_config:is_cp311_linux_x86_64
    //_config:is_cp312

""")

_tests.append(_test_unavailable_platforms)

def _test_available_on_all_platforms(env):
    unavailable = {}

    pkg_aliases(
        name = "bar_baz",
        actual = {
            whl_config_setting(
                version = "3.11",
                target_platforms = ("cp311_linux_x86_64", "cp311_windows_x86_64"),
            ): "repo_311",
        },
        target_platforms = {
            "3.11": ["linux_x86_64", "windows_x86_64"],
        },
        native = struct(
            alias = lambda **_: None,
        ),
        rules = struct(
            unavailable_package = lambda *, name, **kwargs: unavailable.update({name: kwargs}),
        ),
        select = lambda value, no_match_error = None: value,
    )

    env.expect.that_dict(unavailable).contains_exactly({})

_tests.append(_test_available_on_all_platforms)

def _test_no_platforms_for_python_version(env):
    got = {}
    unavailable = {}

    def mock_alias(*, name, actual, visibility = None, tags = None):
        _ = visibility, tags  # @unused
        got.update({name: actual})

    pkg_aliases(
        name = "bar_baz",
        actual = {
            whl_config_setting(
                version = "3.11",
                target_platforms = ("cp311_linux_x86_64",),
            ): "repo_311",
        },
        target_platforms = {
            # The markers of the hub exclude all of the platforms, so the hub
            # is not configured for any platform of this Python version.
            "3.12": [],
        },
        native = struct(
            alias = mock_alias,
        ),
        rules = struct(
            unavailable_package = lambda *, name, **kwargs: unavailable.update({name: kwargs}),
        ),
        select = lambda value, no_match_error = None: value,
    )

    # The wildcard config setting of the Python version is not incompatible,
    # so the analysis fails for it.
    env.expect.that_dict(got["[]"]).contains_exactly({
        "//_config:is_cp311_linux_x86_64": "@repo_311//:[]",
        "//conditions:default": "_no_wheel_for_current_config_error",
    })
    env.expect.that_dict(unavailable).contains_exactly({})

_tests.append(_test_no_platforms_for_python_version)

def _test_config_setting_aliases_many(env):
    # Use this function as it is used in pip_repository
    got = {}
    actual_no_match_error = []

    def mock_select(value, no_match_error = None):
        if no_match_error and no_match_error not in actual_no_match_error:
            actual_no_match_error.append(no_match_error)
        return value

    pkg_aliases(
        name = "bar_baz",
        actual = {
            (
                "//:my_config_setting",
                "//:another_config_setting",
            ): "bar_baz_repo",
            "//:third_config_setting": "foo_repo",
        },
        extra_aliases = ["my_special"],
        native = struct(
            alias = lambda *, name, actual, visibility = None, tags = None: got.update({name: actual}),
            config_setting = lambda **_: None,
        ),
        select = mock_select,
    )

    # buildifier: disable=unsorted-dict-items
    want = {
        "my_special": {
            (
                "//:my_config_setting",
                "//:another_config_setting",
            ): "@bar_baz_repo//:my_special",
            "//:third_config_setting": "@foo_repo//:my_special",
            "//conditions:default": "_no_wheel_for_current_config_error",
        },
    }
    env.expect.that_dict(got).contains_at_least(want)
    env.expect.that_collection(actual_no_match_error).has_size(1)
    env.expect.that_str(actual_no_match_error[0]).contains("""\
configuration settings:
    //:another_config_setting
    //:my_config_setting
    //:third_config_setting
""")

_tests.append(_test_config_setting_aliases_many)

def _test_multiplatform_whl_aliases(env):
    # Use this function as it is used in pip_repository
    got = {}
    actual_no_match_error = []

    def mock_select(value, no_match_error = None):
        if no_match_error and no_match_error not in actual_no_match_error:
            actual_no_match_error.append(no_match_error)
        return value

    pkg_aliases(
        name = "bar_baz",
        actual = {
            whl_config_setting(
                version = "3.9",
            ): "version_repo",
            whl_config_setting(
                version = "3.9",
                target_platforms = ["cp39_linux_x86_64"],
            ): "version_platform_repo",
            "//:my_config_setting": "bzlmod_repo",
        },
        extra_aliases = [],
        native = struct(
            alias = lambda *, name, actual, visibility = None, tags = None: got.update({name: actual}),
        ),
        select = mock_select,
    )

    # buildifier: disable=unsorted-dict-items
    want = {
        "pkg": ":[]",
        "[]": {
            "//:my_config_setting": "@bzlmod_repo//:[]",
            "//_config:is_cp39": "@version_repo//:[]",
            "//_config:is_cp39_linux_x86_64": "@version_platform_repo//:[]",
            "//conditions:default": "_no_wheel_for_current_config_error",
        },
    }
    env.expect.that_dict(got).contains_at_least(want)
    env.expect.that_collection(actual_no_match_error).has_size(1)
    env.expect.that_str(actual_no_match_error[0]).contains("""\
configuration settings:
    //:my_config_setting
    //_config:is_cp39
    //_config:is_cp39_linux_x86_64

""")

_tests.append(_test_multiplatform_whl_aliases)

def _test_group_aliases(env):
    # Use this function as it is used in pip_repository
    actual = []

    pkg_aliases(
        name = "foo",
        actual = "repo",
        group_name = "my_group",
        native = struct(
            alias = lambda **kwargs: actual.append(kwargs),
        ),
    )

    # buildifier: disable=unsorted-dict-items
    want = [
        {
            "name": "foo",
            "actual": ":pkg",
        },
        {
            "name": "_pkg",
            "actual": "@repo//:[]",
            "visibility": ["//_groups:__subpackages__"],
        },
        {
            "name": "_whl",
            "actual": "@repo//:_whl[]",
            "visibility": ["//_groups:__subpackages__"],
        },
        {
            "name": "data",
            "actual": "@repo//:data",
        },
        {
            "name": "dist_info",
            "actual": "@repo//:dist_info",
        },
        {
            "name": "extracted_whl_files",
            "actual": "@repo//:extracted_whl_files",
        },
        {
            "name": "[]",
            "actual": "//_groups:my_group_pkg",
        },
        {
            "name": "_whl[]",
            "actual": "//_groups:my_group_whl",
        },
        {
            "name": "pkg",
            "actual": "//_groups:my_group_pkg",
        },
        {
            "name": "whl",
            "actual": "//_groups:my_group_whl",
        },
        {
            "name": "srcs",
            "actual": "@repo//:srcs",
            "visibility": ["//visibility:private"],
        },
        {
            "name": "whl_file",
            "actual": "@repo//:whl_file",
            "visibility": ["//visibility:private"],
        },
    ]
    env.expect.that_collection(actual).contains_exactly(want)

_tests.append(_test_group_aliases)

def _test_group_aliases_no_match(env):
    got = {}

    def mock_alias(*, name, actual, visibility = None, tags = None):
        _ = visibility, tags  # @unused
        got.update({name: actual})

    pkg_aliases(
        name = "foo",
        actual = {
            "//_config:is_cp311_linux_x86_64": "repo",
        },
        group_name = "my_group",
        target_platforms = {
            "3.11": ["linux_x86_64", "windows_x86_64"],
        },
        native = struct(
            alias = mock_alias,
        ),
        rules = struct(
            unavailable_package = lambda **_: None,
        ),
        select = lambda value, no_match_error = None: value,
    )

    # The group library depends on the implementation targets of all of the
    # members, so the whole group is incompatible if one of the members has
    # no wheel for a platform of the hub.
    env.expect.that_dict(got).contains_at_least({
        "pkg": "//_groups:my_group_pkg",
        "whl": "//_groups:my_group_whl",
        "_pkg": {
            "//_config:is_cp311_linux_x86_64": "@repo//:[]",
            "//_config:is_cp311_windows_x86_64": "_no_wheel_for_current_config",
            "//conditions:default": "_no_wheel_for_current_config_error",
        },
        "_whl": {
            "//_config:is_cp311_linux_x86_64": "@repo//:_whl[]",
            "//_config:is_cp311_windows_x86_64": "_no_wheel_for_current_config",
            "//conditions:default": "_no_wheel_for_current_config_error",
        },
    })

_tests.append(_test_group_aliases_no_match)

def _test_deps_and_aliases(env):
    # Use this function as it is used in pip_repository
    actual_aliases = []
    actual_deps_targets = {}

    # buildifier: disable=unsorted-dict-items
    want_aliases = [
        {
            "name": "foo",
            "actual": ":pkg",
        },
        {
            "name": "data",
            "actual": "@repo//:data",
        },
        {
            "name": "dist_info",
            "actual": "@repo//:dist_info",
        },
        {
            "name": "extracted_whl_files",
            "actual": "@repo//:extracted_whl_files",
        },
        {
            "name": "pkg",
            "actual": "//_groups:my_group_pkg",
        },
        {
            "name": "whl",
            "actual": "//_groups:my_group_whl",
        },
        {
            "name": "srcs",
            "actual": "@repo//:srcs",
            "visibility": ["//visibility:private"],
        },
        {
            "name": "whl_file",
            "actual": "@repo//:whl_file",
            "visibility": ["//visibility:private"],
        },
    ]
    want_deps_targets = {
        "aliases": {},
        "dep_template": "//{name}:{target}",
        "group_deps": ["bar", "foo"],
        "group_name": "my_group",
        "include": [],
        "metadata_name": "foo",
        "repo": None,
        "requires_dist": ["bar", "baz; python_version > \"3.10\""],
        "visibility": ["//visibility:public"],
    }

    pkg_aliases(
        name = "foo",
        actual = "repo",
        group_name = "my_group",
        group_deps = [
            "bar",
            "foo",
        ],
        requires_dist = [
            "bar",
            "baz; python_version > \"3.10\"",
        ],
        native = struct(
            alias = lambda **kwargs: actual_aliases.append(kwargs),
        ),
        rules = struct(
            whl_library_deps_targets = lambda **kwargs: actual_deps_targets.update(kwargs),
        ),
    )
    env.expect.that_collection(actual_aliases).contains_exactly(want_aliases)
    env.expect.that_dict(actual_deps_targets).contains_at_least(want_deps_targets)

_tests.append(_test_deps_and_aliases)

def _test_deps_and_aliases_integration(env):
    # Use this function as it is used in pip_repository
    actual_aliases = []
    actual_env_marker_settings = []
    actual_py_library = {}

    # buildifier: disable=unsorted-dict-items
    want_aliases = [
        {
            "name": "foo",
            "actual": ":pkg",
        },
        {
            "name": "pkg",
            "actual": ":[]",
            "visibility": ["//:__subpackages__"],
        },
        {
            "name": "whl",
            "actual": ":_whl[]",
            "visibility": ["//:__subpackages__"],
        },
        {
            "name": "data",
            "actual": "@repo//:data",
        },
        {
            "name": "dist_info",
            "actual": "@repo//:dist_info",
        },
        {
            "name": "extracted_whl_files",
            "actual": "@repo//:extracted_whl_files",
        },
        {
            "name": "pkg",
            "actual": "//_groups:my_group_pkg",
        },
        {
            "name": "whl",
            "actual": "//_groups:my_group_whl",
        },
        {
            "name": "srcs",
            "actual": "@repo//:srcs",
            "visibility": ["//visibility:private"],
        },
        {
            "name": "whl_file",
            "actual": "@repo//:whl_file",
            "visibility": ["//visibility:private"],
        },
    ]

    # buildifier: disable=unsorted-dict-items
    want_settings = [
        {
            "name": "include_baz",
            "expression": "python_version > \"3.10\"",
            "visibility": ["//visibility:private"],
        },
    ]

    # buildifier: disable=unsorted-dict-items
    want_library = {
        "name": "[]",
        "deps": ["srcs", "//bar:pkg"] + select({":is_include_baz_true": ["//baz:pkg"], "//conditions:default": []}),
        "srcs": ["srcs"],
        "tags": [],
        "visibility": ["//:__subpackages__"],
    }

    pkg_aliases(
        name = "foo",
        actual = "repo",
        group_name = "my_group",
        requires_dist = [
            "bar",
            "baz; python_version > \"3.10\"",
        ],
        native = struct(
            alias = lambda **kwargs: actual_aliases.append(kwargs),
        ),
        rules = struct(
            whl_library_deps_targets = whl_library_deps_targets,
            env_marker_setting = lambda **kwargs: actual_env_marker_settings.append(kwargs),
            py_library = lambda **kwargs: actual_py_library.update(kwargs),
        ),
    )
    env.expect.that_collection(actual_aliases).contains_exactly(want_aliases)
    env.expect.that_collection(actual_env_marker_settings).contains_exactly(want_settings)
    env.expect.that_dict(actual_py_library).contains_at_least(want_library)

_tests.append(_test_deps_and_aliases_integration)

def _test_multiplatform_whl_aliases_empty(env):
    # Check that we still work with an empty requirements.txt
    got = multiplatform_whl_aliases(aliases = {})
    env.expect.that_dict(got).contains_exactly({})

_tests.append(_test_multiplatform_whl_aliases_empty)

def _test_multiplatform_whl_aliases_nofilename(env):
    aliases = {
        "//:label": "foo",
    }
    got = multiplatform_whl_aliases(aliases = aliases)
    env.expect.that_dict(got).contains_exactly(aliases)

_tests.append(_test_multiplatform_whl_aliases_nofilename)

def _test_multiplatform_whl_aliases_nofilename_target_platforms(env):
    aliases = {
        whl_config_setting(
            version = "3.1",
            target_platforms = [
                "cp31_linux_x86_64",
                "cp31_linux_aarch64",
            ],
        ): "foo",
    }

    got = multiplatform_whl_aliases(aliases = aliases)

    want = {
        "//_config:is_cp31_linux_aarch64": "foo",
        "//_config:is_cp31_linux_x86_64": "foo",
    }
    env.expect.that_dict(got).contains_exactly(want)

_tests.append(_test_multiplatform_whl_aliases_nofilename_target_platforms)

def _mock_alias(container):
    return lambda name, **kwargs: container.append(name)

def _mock_config_setting_group(container):
    return lambda name, **kwargs: container.append(name)

def _mock_config_setting(container):
    def _inner(name, flag_values = None, constraint_values = None, **_):
        if flag_values or constraint_values:
            container.append(name)
            return

        fail("At least one of 'flag_values' or 'constraint_values' needs to be set")

    return _inner

def _test_config_settings_exist_legacy(env):
    aliases = {
        whl_config_setting(
            version = "3.11",
            target_platforms = [
                "cp311_linux_aarch64",
                "cp311_linux_x86_64",
            ],
        ): "repo",
    }
    available_config_settings = []
    config_settings(
        python_versions = ["3.11"],
        native = struct(
            alias = _mock_alias(available_config_settings),
            config_setting = _mock_config_setting([]),
        ),
        selects = struct(
            config_setting_group = _mock_config_setting_group(available_config_settings),
        ),
        platform_config_settings = {
            "linux_aarch64": [
                "@platforms//cpu:aarch64",
                "@platforms//os:linux",
            ],
            "linux_x86_64": [
                "@platforms//cpu:x86_64",
                "@platforms//os:linux",
            ],
        },
    )

    got_aliases = multiplatform_whl_aliases(
        aliases = aliases,
    )
    got = [a.partition(":")[-1] for a in got_aliases]

    env.expect.that_collection(available_config_settings).contains_at_least(got)

_tests.append(_test_config_settings_exist_legacy)

_LINUX = "//_config:is_cp312_linux_x86_64"
_OSX = "//_config:is_cp312_osx_aarch64"
_WINDOWS = "//_config:is_cp312_windows_x86_64"

def _extras_actual(extras_by_platform):
    return {
        whl_config_setting(
            version = "3.12",
            target_platforms = ["cp312_" + platform],
            extras = extras,
        ): repo
        for platform, (repo, extras) in extras_by_platform.items()
    }

def _test_extras_aliases(env):
    got = {}
    py_library_calls = []
    pkg_aliases(
        name = "foo",
        actual = _extras_actual({
            "linux_x86_64": ("repo", ["bar"]),
            "osx_aarch64": ("repo", ["baz"]),
            "windows_x86_64": ("other_repo", []),
        }),
        native = struct(
            alias = lambda *, name, actual, visibility = None, tags = None: got.update({name: actual}),
        ),
        rules = struct(
            py_library = lambda **kwargs: py_library_calls.append(kwargs),
        ),
        select = lambda value, no_match_error = None: value,
    )

    # buildifier: disable=unsorted-dict-items
    want = {
        "foo": ":pkg",
        "pkg": {
            _LINUX: ":[bar]",
            _OSX: ":[baz]",
            _WINDOWS: ":[]",
            # The `[]` target has the no match error.
            "//conditions:default": ":[]",
        },
        # The wheels are selected like the libraries.
        "whl": {
            _LINUX: ":_whl[bar]",
            _OSX: ":_whl[baz]",
            _WINDOWS: ":_whl[]",
            "//conditions:default": ":_whl[]",
        },
        "_whl[]": {
            _LINUX: "@repo//:_whl[]",
            _OSX: "@repo//:_whl[]",
            _WINDOWS: "@other_repo//:_whl[]",
            "//conditions:default": "_no_wheel_for_current_config_error",
        },
        "_whl[bar]": {
            _LINUX: "@repo//:_whl[bar]",
            _OSX: "@repo//:_whl[]",
            _WINDOWS: "@other_repo//:_whl[]",
            "//conditions:default": "_no_wheel_for_current_config_error",
        },
        "_whl[baz]": {
            _LINUX: "@repo//:_whl[]",
            _OSX: "@repo//:_whl[baz]",
            _WINDOWS: "@other_repo//:_whl[]",
            "//conditions:default": "_no_wheel_for_current_config_error",
        },
        "[]": {
            _LINUX: "@repo//:[]",
            _OSX: "@repo//:[]",
            _WINDOWS: "@other_repo//:[]",
            "//conditions:default": "_no_wheel_for_current_config_error",
        },
        "[bar]": {
            _LINUX: "@repo//:[bar]",
            _OSX: "@repo//:[]",
            _WINDOWS: "@other_repo//:[]",
            "//conditions:default": "_no_wheel_for_current_config_error",
        },
        "[baz]": {
            _LINUX: "@repo//:[]",
            _OSX: "@repo//:[baz]",
            _WINDOWS: "@other_repo//:[]",
            "//conditions:default": "_no_wheel_for_current_config_error",
        },
    }
    env.expect.that_dict(got).contains_at_least(want)
    env.expect.that_collection(py_library_calls).contains_exactly([])

_tests.append(_test_extras_aliases)

def _test_extras_aliases_union(env):
    got = {}
    py_library_calls = []
    filegroup_calls = []
    pkg_aliases(
        name = "foo",
        actual = _extras_actual({
            "linux_x86_64": ("repo", ["a", "b"]),
            "osx_aarch64": ("repo", ["c"]),
            "windows_x86_64": ("repo", []),
        }),
        native = struct(
            alias = lambda *, name, actual, visibility = None, tags = None: got.update({name: actual}),
            filegroup = lambda **kwargs: filegroup_calls.append(_wheels_call(kwargs)),
        ),
        rules = struct(
            py_library = lambda **kwargs: py_library_calls.append(kwargs),
        ),
        select = lambda value, no_match_error = None: value,
    )

    # The sources are the default outputs of the target like they are for the
    # `pkg` targets of the whl repositories.
    # buildifier: disable=unsorted-dict-items
    env.expect.that_collection(py_library_calls).contains_exactly([{
        "name": "pkg",
        "srcs": [":srcs"],
        "deps": {
            _LINUX: [":[a]", ":[b]"],
            _OSX: [":[c]"],
            _WINDOWS: [":[]"],
            "//conditions:default": [":[]"],
        },
        "precompile": "disabled",
    }])

    # The wheels of the extras are combined in the same way.
    env.expect.that_collection(filegroup_calls).contains_exactly([{
        "name": "whl",
        "srcs": {
            _LINUX: [":_whl[a]", ":_whl[b]"],
            _OSX: [":_whl[c]"],
            _WINDOWS: [":_whl[]"],
            "//conditions:default": [":_whl[]"],
        },
    }])
    env.expect.that_collection(got.keys()).not_contains("pkg")
    env.expect.that_collection(got.keys()).not_contains("whl")
    env.expect.that_dict(got).contains_at_least({
        "srcs": {
            _LINUX: "@repo//:srcs",
            _OSX: "@repo//:srcs",
            _WINDOWS: "@repo//:srcs",
            "//conditions:default": "_no_wheel_for_current_config_error",
        },
    })

_tests.append(_test_extras_aliases_union)

def _test_extras_aliases_union_single_repo(env):
    got = {}
    py_library_calls = []

    # This is how `WORKSPACE` uses a single repo for each package.
    pkg_aliases(
        name = "foo",
        actual = "repo",
        extras = ["b", "a"],
        native = struct(
            alias = lambda *, name, actual, visibility = None, tags = None: got.update({name: actual}),
        ),
        rules = struct(
            py_library = lambda **kwargs: py_library_calls.append(kwargs),
        ),
    )

    # The `pkg` target of the repo includes all of the requested extras.
    # buildifier: disable=unsorted-dict-items
    env.expect.that_dict(got).contains_at_least({
        "pkg": "@repo//:pkg",
        "[]": "@repo//:[]",
        "[a]": "@repo//:[a]",
        "[b]": "@repo//:[b]",
        "whl": "@repo//:whl",
        "_whl[]": "@repo//:_whl[]",
        "_whl[a]": "@repo//:_whl[a]",
        "_whl[b]": "@repo//:_whl[b]",
    })
    env.expect.that_collection(py_library_calls).contains_exactly([])

_tests.append(_test_extras_aliases_union_single_repo)

def _test_extras_aliases_union_single_repo_group(env):
    got = {}
    py_library_calls = []
    filegroup_calls = []

    # This is `WORKSPACE` with `use_hub_alias_dependencies = True`.
    pkg_aliases(
        name = "foo",
        actual = "repo",
        extras = ["b", "a"],
        group_name = "group",
        native = struct(
            alias = lambda *, name, actual, visibility = None, tags = None: got.update({name: actual}),
            filegroup = lambda **kwargs: filegroup_calls.append(_wheels_call(kwargs)),
        ),
        rules = struct(
            py_library = lambda **kwargs: py_library_calls.append(kwargs),
        ),
    )

    # The targets of the repo do not depend on the other members of the
    # group, so the group library is added to the targets of the extras.
    # buildifier: disable=unsorted-dict-items
    env.expect.that_dict(got).contains_at_least({
        "_pkg": "@repo//:[]",
        "[]": "//_groups:group_pkg",
        "_whl": "@repo//:_whl[]",
        "_whl[]": "//_groups:group_whl",
    })
    env.expect.that_dict(got).keys().not_contains("pkg")
    env.expect.that_dict(got).keys().not_contains("[a]")
    env.expect.that_dict(got).keys().not_contains("whl")
    env.expect.that_collection(filegroup_calls).contains_exactly([
        {"name": "_whl[a]", "srcs": ["//_groups:group_whl", "@repo//:_whl[a]"]},
        {"name": "_whl[b]", "srcs": ["//_groups:group_whl", "@repo//:_whl[b]"]},
        {"name": "whl", "srcs": [":_whl[a]", ":_whl[b]"]},
    ])  # buildifier: @unsorted-dict-items
    env.expect.that_collection(py_library_calls).contains_exactly([
        {
            "name": "[a]",
            "srcs": [":srcs"],
            "deps": ["//_groups:group_pkg", "@repo//:[a]"],
            "precompile": "disabled",
        },
        {
            "name": "[b]",
            "srcs": [":srcs"],
            "deps": ["//_groups:group_pkg", "@repo//:[b]"],
            "precompile": "disabled",
        },
        {
            "name": "pkg",
            "srcs": [":srcs"],
            "deps": [":[a]", ":[b]"],
            "precompile": "disabled",
        },
    ])  # buildifier: @unsorted-dict-items

_tests.append(_test_extras_aliases_union_single_repo_group)

def _test_extras_with_deps(env):
    got = {}

    # The hub creates the `pkg` targets if it has the dependencies, then the
    # extras need to be passed to the macro creating them.
    pkg_aliases(
        name = "foo",
        actual = _extras_actual({
            "linux_x86_64": ("repo", ["b"]),
            "osx_aarch64": ("repo", ["a"]),
        }),
        requires_dist = ["bar; extra == 'a'"],
        provides_extra = ["a", "b"],
        native = struct(
            alias = lambda **_: None,
        ),
        rules = struct(
            whl_library_deps_targets = lambda **kwargs: got.update(kwargs),
        ),
        select = lambda value, no_match_error = None: value,
    )

    env.expect.that_dict(got).contains_at_least({
        "extras": ["a", "b"],
        "provides_extra": ["a", "b"],
        "requires_dist": ["bar; extra == 'a'"],
    })

_tests.append(_test_extras_with_deps)

def _test_extras_aliases_group(env):
    got = {}
    got_visibility = {}
    py_library_calls = []
    filegroup_calls = []

    def _alias(*, name, actual, visibility = None, **_):
        got[name] = actual
        if visibility:
            got_visibility[name] = visibility

    pkg_aliases(
        name = "foo",
        actual = _extras_actual({
            "linux_x86_64": ("repo", ["bar"]),
            "osx_aarch64": ("repo", []),
        }),
        group_name = "group",
        native = struct(
            alias = _alias,
            filegroup = lambda **kwargs: filegroup_calls.append(_wheels_call(kwargs)),
        ),
        rules = struct(
            py_library = lambda **kwargs: py_library_calls.append(kwargs),
        ),
        select = lambda value, no_match_error = None: value,
    )

    # The package without extras is the member of the group by default, the
    # `[bar]` extra is not a member of the group. The `[bar]` target adds the
    # extra to the group library and it is only the group library on the
    # platforms that do not request the extra, like `[]`. The targets of the
    # repos are not used directly, because they do not depend on the other
    # members.
    # buildifier: disable=unsorted-dict-items
    env.expect.that_dict(got).contains_at_least({
        "pkg": {
            _LINUX: ":[bar]",
            _OSX: "//_groups:group_pkg",
            "//conditions:default": "//_groups:group_pkg",
        },
        "[]": "//_groups:group_pkg",
        "_pkg": {
            _LINUX: "@repo//:[]",
            _OSX: "@repo//:[]",
            "//conditions:default": "_no_wheel_for_current_config_error",
        },
    })
    env.expect.that_dict(got).keys().not_contains("[bar]")
    env.expect.that_collection(py_library_calls).contains_exactly([
        {
            "name": "[bar]",
            "srcs": [":srcs"],
            "deps": {
                _LINUX: ["//_groups:group_pkg", "@repo//:[bar]"],
                _OSX: ["//_groups:group_pkg"],
                "//conditions:default": ["//_groups:group_pkg"],
            },
            "precompile": "disabled",
        },
    ])  # buildifier: @unsorted-dict-items

    # The wheels have the same targets as the libraries.
    # buildifier: disable=unsorted-dict-items
    env.expect.that_dict(got).contains_at_least({
        "whl": {
            _LINUX: ":_whl[bar]",
            _OSX: "//_groups:group_whl",
            "//conditions:default": "//_groups:group_whl",
        },
        "_whl[]": "//_groups:group_whl",
        "_whl": {
            _LINUX: "@repo//:_whl[]",
            _OSX: "@repo//:_whl[]",
            "//conditions:default": "_no_wheel_for_current_config_error",
        },
    })
    env.expect.that_collection(filegroup_calls).contains_exactly([
        {
            "name": "_whl[bar]",
            "srcs": {
                _LINUX: ["//_groups:group_whl", "@repo//:_whl[bar]"],
                _OSX: ["//_groups:group_whl"],
                "//conditions:default": ["//_groups:group_whl"],
            },
        },
    ])  # buildifier: @unsorted-dict-items
    env.expect.that_dict(got_visibility).contains_at_least({
        "_pkg": ["//_groups:__subpackages__"],
        "_whl": ["//_groups:__subpackages__"],
    })

_tests.append(_test_extras_aliases_group)

def _test_no_whl_pkg_references(env):
    labels = []

    def _collect(value):
        values = value.values() if type(value) == type({}) else [value]
        for v in values:
            labels.extend(v if type(v) == type([]) else [v])

    for group_name in [None, "group"]:
        pkg_aliases(
            name = "foo",
            actual = _extras_actual({
                "linux_x86_64": ("repo", ["a", "b"]),
                "osx_aarch64": ("repo", ["a"]),
                "windows_x86_64": ("other_repo", []),
            }),
            group_name = group_name,
            native = struct(
                alias = lambda *, actual, **_: _collect(actual),
                filegroup = lambda *, srcs, **_: _collect(srcs),
            ),
            rules = struct(
                py_library = lambda *, deps, **_: _collect(deps),
                unavailable_package = lambda **_: None,
            ),
            select = lambda value, no_match_error = None: value,
        )

    # The `pkg` targets of the whl repositories of a hub are deprecated, so
    # the hub uses the `[]` and `[<extra>]` targets instead.
    env.expect.that_collection([
        label
        for label in labels
        if label.startswith("@") and label.endswith("//:pkg")
    ]).contains_exactly([])
    env.expect.that_collection(labels).contains("@repo//:[a]")

_tests.append(_test_no_whl_pkg_references)

def pkg_aliases_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
