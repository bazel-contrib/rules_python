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
        "pkg": "@repo//:[]",
        "[]": "@repo//:[]",
        "srcs": "@repo//:srcs",
        "whl_file": "@repo//:whl_file",
        "whl": "@repo//:_whl[]",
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
        # The `pkg` target points to the targets of the whl repositories, like
        # `[]`, and not to the `[]` alias.
        "pkg": {
            "//:my_config_setting": "@bar_baz_repo//:[]",
            "//conditions:default": "_no_wheel_for_current_config_error",
        },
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
        "pkg": {
            "//:my_config_setting": "@bzlmod_repo//:[]",
            "//_config:is_cp39": "@version_repo//:[]",
            "//_config:is_cp39_linux_x86_64": "@version_platform_repo//:[]",
            "//conditions:default": "_no_wheel_for_current_config_error",
        },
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

def _member_whl_label(label):
    """Return the label of the target with the wheels for a library label."""
    if label.endswith("_pkg"):
        return label.removesuffix("_pkg") + "_whl"
    if label == "pkg":
        return "whl"
    if label.startswith(":_[") or label.startswith("_["):
        return label.replace("_[", "_whl_member[", 1)
    if "[" not in label:
        return label
    prefix, _, extras = label.rpartition("[")
    return prefix + "_whl[" + extras

def _expect_wheels(env, got, group_name):
    """Expect the wheels of a package in a group to mirror its libraries."""
    want = {}
    for name, deps in got.libraries.items():
        whl_deps = []
        for dep in deps:
            if type(dep) == type({}):
                whl_deps.append({k: [_member_whl_label(x) for x in v] for k, v in dep.items()})
            else:
                whl_deps.append(_member_whl_label(dep))
        want[_member_whl_label(name)] = whl_deps
    env.expect.that_dict(got.wheels).contains_exactly(want)
    env.expect.that_str(_member_whl_label("//_groups:{}_pkg".format(group_name))).equals("//_groups:{}_whl".format(group_name))

def _group_targets(**kwargs):
    """Return the aliases, the libraries, the wheels and the marker settings of a package in a group."""
    aliases = {}
    libraries = {}
    wheels = {}
    settings = {}
    visibilities = {}
    unavailable = []

    def _py_library(*, name, deps, visibility = None, **_):
        libraries[name] = deps
        if visibility:
            visibilities[name] = visibility

    def _filegroup(*, name, srcs, data, visibility = None):
        # The targets are also `data` to forward their runfiles.
        if data != srcs:
            fail("Expected the srcs as the data, got: {}".format(data))
        wheels[name] = srcs
        if visibility:
            visibilities[name] = visibility

    pkg_aliases(
        name = "foo",
        native = struct(
            alias = lambda *, name, actual, **_: aliases.update({name: actual}),
            filegroup = _filegroup,
        ),
        rules = struct(
            py_library = _py_library,
            env_marker_setting = lambda *, name, expression, **_: settings.update({name: expression}),
            unavailable_package = lambda *, name, **_: unavailable.append(name),
        ),
        # The values are lists, so that the dependencies can be added to them.
        select = lambda value, no_match_error = None: [value],
        **kwargs
    )
    return struct(
        aliases = aliases,
        libraries = libraries,
        settings = settings,
        unavailable = unavailable,
        visibility = visibilities,
        wheels = wheels,
    )

def _test_group_aliases(env):
    # Use this function as it is used in pip_repository
    got = _group_targets(actual = "repo", group_name = "my_group")

    env.expect.that_dict(got.aliases).contains_exactly({
        "data": "@repo//:data",
        "dist_info": "@repo//:dist_info",
        "extracted_whl_files": "@repo//:extracted_whl_files",
        "foo": ":pkg",
        "pkg": ":[]",
        "srcs": "@repo//:srcs",
        "whl": ":_whl[]",
        "whl_file": "@repo//:whl_file",
    })

    # The group library uses the `_pkg` target, which has the members of the
    # group in this package, and all of the public targets are the target of
    # the whl repository together with the group library.
    want = {
        "[]": ["//_groups:my_group_pkg", "@repo//:[]"],
        "_[]": ["@repo//:[]"],
        "_pkg": [":_[]"],
    }
    env.expect.that_dict(got.libraries).contains_exactly(want)

    _expect_wheels(env, got, "my_group")
    env.expect.that_dict(got.visibility).contains_exactly({
        "_[]": ["//visibility:private"],
        "_pkg": ["//_groups:__subpackages__"],
        "_whl": ["//_groups:__subpackages__"],
        "_whl[]": ["//visibility:private"],
        "_whl_member[]": ["//visibility:private"],
    })
    env.expect.that_dict(got.settings).contains_exactly({})

_tests.append(_test_group_aliases)

def _test_group_aliases_no_match(env):
    got = _group_targets(
        actual = {
            "//_config:is_cp311_linux_x86_64": "repo",
        },
        group_name = "my_group",
        target_platforms = {
            "3.11": ["linux_x86_64", "windows_x86_64"],
        },
    )

    # The group library depends on the members of the group in each package,
    # so the whole group is incompatible if one of the members has no wheel
    # for a platform of the hub.
    member = {
        "//_config:is_cp311_linux_x86_64": ["@repo//:[]"],
        "//_config:is_cp311_windows_x86_64": ["_no_wheel_for_current_config"],
        "//conditions:default": ["_no_wheel_for_current_config_error"],
    }
    env.expect.that_dict(got.libraries).contains_at_least({
        "_[]": [member],
        "_pkg": [":_[]"],
    })
    _expect_wheels(env, got, "my_group")
    env.expect.that_collection(got.unavailable).contains_exactly([
        "_no_wheel_for_current_config",
    ])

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
        "include": [],
        "metadata_name": "foo",
        "repo": None,
        "requires_dist": ["bar", "baz; python_version > \"3.10\""],
        "visibility": ["//visibility:public"],
    }

    pkg_aliases(
        name = "foo",
        actual = "repo",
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
    actual_py_library = []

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
        "tags": ["pypi_name=foo"],
        "visibility": ["//visibility:public"],
    }

    pkg_aliases(
        name = "foo",
        actual = "repo",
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
            py_library = lambda **kwargs: actual_py_library.append(kwargs),
        ),
    )
    env.expect.that_collection(actual_aliases).contains_exactly(want_aliases)
    env.expect.that_collection(actual_env_marker_settings).contains_exactly(want_settings)
    env.expect.that_collection([
        c["name"]
        for c in actual_py_library
    ]).contains_exactly(["[]", "pkg"])
    env.expect.that_dict(actual_py_library[0]).contains_at_least(want_library)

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
_NO_MATCH = "_no_wheel_for_current_config_error"

def _extras_actual(extras_by_platform):
    return {
        whl_config_setting(
            version = "3.12",
            target_platforms = ["cp312_" + platform],
            extras = extras,
        ): repo
        for platform, (repo, extras) in extras_by_platform.items()
    }

# The cases of the `pkg`, `[]` and `[<extra>]` targets of the hub. `aliases`
# are the expected aliases and `libraries` the deps of all of the libraries.
# buildifier: disable=unsorted-dict-items
_EXTRAS_CASES = {
    "one_extra_per_platform": struct(
        kwargs = dict(actual = _extras_actual({
            "linux_x86_64": ("repo", ["bar"]),
            "osx_aarch64": ("repo", ["baz"]),
            "windows_x86_64": ("other_repo", []),
        })),
        aliases = {
            "pkg": {_LINUX: "@repo//:[bar]", _OSX: "@repo//:[baz]", _WINDOWS: "@other_repo//:[]", "//conditions:default": _NO_MATCH},
            "[]": {_LINUX: "@repo//:[]", _OSX: "@repo//:[]", _WINDOWS: "@other_repo//:[]", "//conditions:default": _NO_MATCH},
            # The platforms that do not request the extra get the package
            # without extras.
            "[bar]": {_LINUX: "@repo//:[bar]", _OSX: "@repo//:[]", _WINDOWS: "@other_repo//:[]", "//conditions:default": _NO_MATCH},
            "[baz]": {_LINUX: "@repo//:[]", _OSX: "@repo//:[baz]", _WINDOWS: "@other_repo//:[]", "//conditions:default": _NO_MATCH},
        },
        libraries = {},
    ),
    "many_extras_on_a_platform": struct(
        kwargs = dict(actual = _extras_actual({
            "linux_x86_64": ("repo", ["a", "b"]),
            "osx_aarch64": ("repo", ["c"]),
            "windows_x86_64": ("repo", []),
        })),
        # `pkg` is a library that depends on the targets of the requested
        # extras of the whl repositories, there is no `[a,b]` target.
        aliases = {
            "[a]": {_LINUX: "@repo//:[a]", _OSX: "@repo//:[]", _WINDOWS: "@repo//:[]", "//conditions:default": _NO_MATCH},
        },
        libraries = {"pkg": {
            _LINUX: ["@repo//:[a]", "@repo//:[b]"],
            _OSX: ["@repo//:[c]"],
            _WINDOWS: ["@repo//:[]"],
            "//conditions:default": [_NO_MATCH],
        }},
    ),
    "single_repo": struct(
        # This is how `WORKSPACE` uses a single repo for each package.
        kwargs = dict(actual = "repo", extras = ["b", "a"]),
        aliases = {"[]": "@repo//:[]", "[a]": "@repo//:[a]", "[b]": "@repo//:[b]"},
        libraries = {"pkg": ["@repo//:[a]", "@repo//:[b]"]},
    ),
    "single_repo_one_extra": struct(
        # `pkg` is the alias to the target of the whl repository.
        kwargs = dict(actual = "repo", extras = ["a"]),
        aliases = {"pkg": "@repo//:[a]", "[]": "@repo//:[]", "[a]": "@repo//:[a]"},
        libraries = {},
    ),
}

def _whl_label(label):
    if label.endswith("_pkg"):
        return label.removesuffix("_pkg") + "_whl"
    if label == "pkg":
        return "whl"
    if "[" not in label:
        return label
    prefix, _, extras = label.rpartition("[")
    return prefix + "_whl[" + extras

def _whl(value):
    """Return the targets with the wheels for the targets of the libraries."""
    if type(value) == type([]):
        return [_whl_label(v) for v in value]
    if type(value) != type({}):
        return _whl_label(value)
    ret = {}
    for k, v in value.items():
        ret[k] = [_whl_label(x) for x in v] if type(v) == type([]) else _whl_label(v)
    return ret

def _test_extras_targets(env):
    for name, case in _EXTRAS_CASES.items():
        aliases = {}
        libraries = {}
        wheels = {}
        py_library_calls = []

        def _py_library(**kwargs):
            py_library_calls.append(kwargs)
            libraries[kwargs["name"]] = kwargs["deps"]

        pkg_aliases(
            name = "foo",
            native = struct(
                alias = lambda *, name, actual, **_: aliases.update({name: actual}),
                filegroup = lambda *, name, srcs, **_: wheels.update({name: srcs}),
            ),
            rules = struct(py_library = _py_library),
            select = lambda value, no_match_error = None: value,
            **case.kwargs
        )
        env.expect.where(case = name).that_dict(aliases).contains_at_least(case.aliases)
        env.expect.where(case = name).that_dict(libraries).contains_exactly(case.libraries)
        env.expect.where(case = name).that_collection(aliases.keys()).contains_none_of(case.libraries.keys())

        # The wheels have the same targets as the libraries.
        env.expect.where(case = name).that_dict(aliases).contains_at_least({
            _whl(k): _whl(v)
            for k, v in case.aliases.items()
        })
        env.expect.where(case = name).that_dict(wheels).contains_exactly({
            _whl(k): _whl(v)
            for k, v in case.libraries.items()
        })

        # The aliases of the extras point to the targets of the whl
        # repositories or to the libraries, so that there are no chains of
        # aliases. The alias named after the package is the shorthand of
        # `pkg`.
        for alias, actual in aliases.items():
            if alias == "foo":
                continue
            for target in actual.values() if type(actual) == type({}) else [actual]:
                if target.startswith(":"):
                    env.expect.where(
                        case = name,
                        alias = alias,
                    ).that_collection(
                        libraries.keys() + wheels.keys(),
                    ).contains(target[1:])

        # Like in the whl repositories, the sources are the default outputs.
        for call in py_library_calls:
            env.expect.where(case = name).that_dict(call).contains_at_least({"precompile": "disabled", "srcs": [":srcs"]})

_tests.append(_test_extras_targets)

def _test_extras_with_deps(env):
    got = {}

    # The hub creates the targets if it has the dependencies, so it needs all
    # of the requested extras.
    pkg_aliases(
        name = "foo",
        actual = _extras_actual({
            "linux_x86_64": ("repo", ["b"]),
            "osx_aarch64": ("repo", ["a"]),
        }),
        requires_dist = ["bar; extra == 'a'"],
        provides_extra = ["a", "b"],
        native = struct(alias = lambda **_: None),
        rules = struct(whl_library_deps_targets = lambda **kwargs: got.update(kwargs)),
        select = lambda value, no_match_error = None: value,
    )
    env.expect.that_dict(got).contains_at_least({"extras": ["a", "b"], "provides_extra": ["a", "b"]})

_tests.append(_test_extras_with_deps)

def _test_extras_aliases_group(env):
    got = _group_targets(
        actual = _extras_actual({
            "linux_x86_64": ("repo", ["bar", "baz"]),
            "osx_aarch64": ("repo", []),
        }),
        group_name = "group",
    )

    # The package without extras is the member of the group by default. The
    # extras are added to the group library on the platforms that request
    # them and the package is not in the group on the platforms that it has
    # no wheel for.
    group = "//_groups:group_pkg"
    want = {
        "[]": [{
            _LINUX: [group, "@repo//:[]"],
            _OSX: [group, "@repo//:[]"],
            "//conditions:default": [group, "_no_wheel_for_current_config_error"],
        }],
        "[bar]": [{
            _LINUX: [group, "@repo//:[bar]"],
            _OSX: [group, "@repo//:[]"],
            "//conditions:default": [group, "_no_wheel_for_current_config_error"],
        }],
        "[baz]": [{
            _LINUX: [group, "@repo//:[baz]"],
            _OSX: [group, "@repo//:[]"],
            "//conditions:default": [group, "_no_wheel_for_current_config_error"],
        }],
        # There is no `[bar,baz]` target, `pkg` depends on the targets of the
        # extras.
        "pkg": [{
            _LINUX: [":[bar]", ":[baz]"],
            _OSX: [":[]"],
            "//conditions:default": [":[]"],
        }],
        "_[]": [{
            _LINUX: ["@repo//:[]"],
            _OSX: ["@repo//:[]"],
            "//conditions:default": ["_no_wheel_for_current_config_error"],
        }],
        "_pkg": [":_[]"],
    }
    env.expect.that_dict(got.libraries).contains_exactly(want)
    env.expect.that_collection(got.aliases.keys()).not_contains("pkg")

    _expect_wheels(env, got, "group")

_tests.append(_test_extras_aliases_group)

def _test_extras_aliases_group_with_extras_and_markers(env):
    got = _group_targets(
        actual = _extras_actual({
            "linux_x86_64": ("repo", ["bar"]),
            "osx_aarch64": ("repo", []),
        }),
        group_name = "group",
        # The `bar` and the `other` extras are the members of the group, the
        # latter is not in the lock file.
        group_extras = ["bar", "other"],
        group_markers = {"bar": "sys_platform == 'linux'"},
    )

    # The members use the package without extras on the platforms that do not
    # request the extra and a member with a marker is only used where the
    # marker matches.
    env.expect.that_dict(got.settings).contains_exactly({
        "_group_member_bar": "sys_platform == 'linux'",
    })
    group = "//_groups:group_pkg"
    want = {
        "[]": [{
            _LINUX: [group, "@repo//:[]"],
            _OSX: [group, "@repo//:[]"],
            "//conditions:default": [group, "_no_wheel_for_current_config_error"],
        }],
        "[bar]": [{
            _LINUX: [group, "@repo//:[bar]"],
            _OSX: [group, "@repo//:[]"],
            "//conditions:default": [group, "_no_wheel_for_current_config_error"],
        }],
        "[other]": [{
            _LINUX: [group, "@repo//:[]"],
            _OSX: [group, "@repo//:[]"],
            "//conditions:default": [group, "_no_wheel_for_current_config_error"],
        }],
        "_[bar]": [{
            _LINUX: ["@repo//:[bar]"],
            _OSX: ["@repo//:[]"],
            "//conditions:default": ["_no_wheel_for_current_config_error"],
        }],
        "_[other]": [{
            _LINUX: ["@repo//:[]"],
            _OSX: ["@repo//:[]"],
            "//conditions:default": ["_no_wheel_for_current_config_error"],
        }],
        "_pkg": [
            {
                ":is__group_member_bar_true": [":_[bar]"],
                "//conditions:default": [],
            },
            ":_[other]",
        ],
    }
    env.expect.that_dict(got.libraries).contains_exactly(want)
    env.expect.that_collection(got.aliases["pkg"]).contains_exactly([
        {_LINUX: ":[bar]", _OSX: ":[]", "//conditions:default": ":[]"},
    ])

    _expect_wheels(env, got, "group")

_tests.append(_test_extras_aliases_group_with_extras_and_markers)

def _test_no_whl_pkg_references(env):
    labels = []

    def _collect(value):
        for v in value if type(value) == type([]) else [value]:
            for labels_of_setting in v.values() if type(v) == type({}) else [v]:
                labels.extend(labels_of_setting if type(labels_of_setting) == type([]) else [labels_of_setting])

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
            select = lambda value, no_match_error = None: [value],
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

def _test_wheels_of_the_extras_are_private(env):
    got = {}

    def _record(*, name, visibility = None, **_):
        if name.startswith("_whl"):
            got[name] = visibility

    for group_name in [None, "group"]:
        pkg_aliases(
            name = "foo",
            actual = _extras_actual({
                "linux_x86_64": ("repo", ["a", "b"]),
                "osx_aarch64": ("repo", ["a"]),
            }),
            group_name = group_name,
            native = struct(alias = _record, filegroup = _record),
            rules = struct(py_library = lambda **_: None),
            select = lambda value, no_match_error = None: value,
        )

    # Only `whl` is the public target with the wheels, the group library is
    # the only other user of the implementation target.
    env.expect.that_dict(got).contains_exactly({
        name: ["//_groups:__subpackages__"] if name == "_whl" else ["//visibility:private"]
        for name in got
    })
    env.expect.that_collection(got.keys()).contains_at_least(["_whl[a]", "_whl[b]", "_whl[]"])

    # There are no targets for the combinations of the extras.
    env.expect.that_collection(got.keys()).contains_none_of(["_whl[a,b]"])

_tests.append(_test_wheels_of_the_extras_are_private)

def pkg_aliases_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
