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
load("//python/private/pypi:generate_whl_library_build_bazel.bzl", "generate_whl_library_build_bazel")  # buildifier: disable=bzl-visibility

_tests = []

def _test_all_workspace(env):
    want = """\
load("@pypi//:config.bzl", "deps_without_extras", "packages")
load("@rules_python//python/private/pypi:whl_library_targets.bzl", "whl_library_targets")
load("@rules_python//python/private/pypi:whl_package_metadata.bzl", "whl_package_metadata")

package(default_visibility = ["//visibility:public"])

whl_library_targets(
    copy_executables = {
        "exec_src": "exec_dest",
    },
    copy_files = {
        "file_src": "file_dest",
    },
    data = ["extra_target"],
    data_exclude = [
        "exclude_via_attr",
        "data_exclude_all",
    ],
    dep_template = "@pypi//{name}:{target}",
    deps_with_extras = True,
    deps_without_extras = deps_without_extras,
    group_deps = [
        "foo",
        "fox",
        "qux",
    ],
    group_name = "qux",
    hub_extras = packages,
    include = list(packages),
    metadata_name = "foo",
    name = "foo.whl",
    pkg_deprecation = "Depend on @pypi//foo (with the requested extras) or :[] / :[<extra>]; this target has no extras",
    requires_dist = [
        "foo",
        "bar-baz",
        "qux",
    ],
    srcs_exclude = ["srcs_exclude_all"],
    tags = [
        "pypi_name=foo",
        "pypi_version=0",
    ],
)

whl_package_metadata(
    distribution = "foo",
    file_name = "foo.whl",
    version = "0",
)

# SOMETHING SPECIAL AT THE END
"""
    actual = generate_whl_library_build_bazel(
        metadata_version = "0",
        metadata_name = "foo",
        dep_template = "@pypi//{name}:{target}",
        name = "foo.whl",
        requires_dist = ["foo", "bar-baz", "qux"],
        data_exclude = ["exclude_via_attr"],
        annotation = struct(
            copy_files = {"file_src": "file_dest"},
            copy_executables = {"exec_src": "exec_dest"},
            data = ["extra_target"],
            data_exclude_glob = ["data_exclude_all"],
            srcs_exclude_glob = ["srcs_exclude_all"],
            additive_build_content = """# SOMETHING SPECIAL AT THE END""",
        ),
        config_load = "@pypi//:config.bzl",
        group_name = "qux",
        group_deps = ["foo", "fox", "qux"],
        purl = {"distribution": "foo", "file_name": "foo.whl", "version": "0"},
    )
    env.expect.that_str(actual.replace("@@", "@")).equals(want)

_tests.append(_test_all_workspace)

def _test_all(env):
    want = """\
load("@pypi//:config.bzl", "deps_without_extras", "packages")
load("@rules_python//python/private/pypi:whl_library_targets.bzl", "whl_library_targets")
load("@rules_python//python/private/pypi:whl_package_metadata.bzl", "whl_package_metadata")

package(default_visibility = ["//visibility:public"])

whl_library_targets(
    copy_executables = {
        "exec_src": "exec_dest",
    },
    copy_files = {
        "file_src": "file_dest",
    },
    data = ["extra_target"],
    data_exclude = [
        "exclude_via_attr",
        "data_exclude_all",
    ],
    dep_template = "@pypi//{name}:{target}",
    deps_with_extras = True,
    deps_without_extras = deps_without_extras,
    extras = ["extra"],
    group_deps = [
        "foo",
        "fox",
        "qux",
    ],
    group_name = "qux",
    hub_extras = packages,
    include = list(packages),
    metadata_name = "foo",
    name = "foo.whl",
    pkg_deprecation = "Depend on @pypi//foo (with the requested extras) or :[] / :[<extra>]; this target has no extras",
    requires_dist = [
        "foo",
        "bar-baz",
        "qux",
    ],
    srcs_exclude = ["srcs_exclude_all"],
    tags = [
        "pypi_name=foo",
        "pypi_version=0",
    ],
)

whl_package_metadata(
    distribution = "foo",
    file_name = "foo.whl",
    version = "0",
)

# SOMETHING SPECIAL AT THE END
"""
    actual = generate_whl_library_build_bazel(
        metadata_version = "0",
        metadata_name = "foo",
        dep_template = "@pypi//{name}:{target}",
        name = "foo.whl",
        requires_dist = ["foo", "bar-baz", "qux"],
        data_exclude = ["exclude_via_attr"],
        annotation = struct(
            copy_files = {"file_src": "file_dest"},
            copy_executables = {"exec_src": "exec_dest"},
            data = ["extra_target"],
            data_exclude_glob = ["data_exclude_all"],
            srcs_exclude_glob = ["srcs_exclude_all"],
            additive_build_content = """# SOMETHING SPECIAL AT THE END""",
        ),
        config_load = "@pypi//:config.bzl",
        group_name = "qux",
        purl = {"distribution": "foo", "file_name": "foo.whl", "version": "0"},
        group_deps = ["foo", "fox", "qux"],
        extras = ["extra"],
    )
    env.expect.that_str(actual.replace("@@", "@")).equals(want)

_tests.append(_test_all)

def _test_all_with_loads(env):
    want = """\
load("@pypi//:config.bzl", "deps_without_extras", "packages")
load("@rules_python//python/private/pypi:whl_library_targets.bzl", "whl_library_targets")
load("@rules_python//python/private/pypi:whl_package_metadata.bzl", "whl_package_metadata")

package(default_visibility = ["//visibility:public"])

whl_library_targets(
    copy_executables = {
        "exec_src": "exec_dest",
    },
    copy_files = {
        "file_src": "file_dest",
    },
    data = ["extra_target"],
    data_exclude = [
        "exclude_via_attr",
        "data_exclude_all",
    ],
    dep_template = "@pypi//{name}:{target}",
    deps_with_extras = True,
    deps_without_extras = deps_without_extras,
    group_deps = [
        "foo",
        "fox",
        "qux",
    ],
    group_name = "qux",
    hub_extras = packages,
    include = list(packages),
    metadata_name = "foo",
    name = "foo.whl",
    pkg_deprecation = "Depend on @pypi//foo (with the requested extras) or :[] / :[<extra>]; this target has no extras",
    requires_dist = [
        "foo",
        "bar-baz",
        "qux",
    ],
    srcs_exclude = ["srcs_exclude_all"],
    tags = [
        "pypi_name=foo",
        "pypi_version=0",
    ],
)

whl_package_metadata(
    distribution = "foo",
    file_name = "foo.whl",
    version = "0",
)

# SOMETHING SPECIAL AT THE END
"""
    actual = generate_whl_library_build_bazel(
        metadata_version = "0",
        metadata_name = "foo",
        dep_template = "@pypi//{name}:{target}",
        name = "foo.whl",
        requires_dist = ["foo", "bar-baz", "qux"],
        data_exclude = ["exclude_via_attr"],
        annotation = struct(
            copy_files = {"file_src": "file_dest"},
            copy_executables = {"exec_src": "exec_dest"},
            data = ["extra_target"],
            data_exclude_glob = ["data_exclude_all"],
            srcs_exclude_glob = ["srcs_exclude_all"],
            additive_build_content = """# SOMETHING SPECIAL AT THE END""",
        ),
        group_name = "qux",
        config_load = "@pypi//:config.bzl",
        group_deps = ["foo", "fox", "qux"],
        purl = {"distribution": "foo", "file_name": "foo.whl", "version": "0"},
    )
    env.expect.that_str(actual.replace("@@", "@")).equals(want)

_tests.append(_test_all_with_loads)

def _test_no_deps_with_config(env):
    # The config is loaded without any deps, because it has the extras that
    # are requested from the package in the hub.
    want = """\
load("@pypi//:config.bzl", "deps_without_extras", "packages")
load("@rules_python//python/private/pypi:whl_library_targets.bzl", "whl_library_targets")

package(default_visibility = ["//visibility:public"])

whl_library_targets(
    dep_template = "@pypi//{name}:{target}",
    deps_without_extras = deps_without_extras,
    hub_extras = packages,
    include = list(packages),
    metadata_name = "foo",
    name = "foo.whl",
    pkg_deprecation = "Depend on @pypi//foo (with the requested extras) or :[] / :[<extra>]; this target has no extras",
    tags = [
        "pypi_name=foo",
        "pypi_version=0",
    ],
)
"""
    actual = generate_whl_library_build_bazel(
        metadata_version = "0",
        metadata_name = "foo",
        dep_template = "@pypi//{name}:{target}",
        name = "foo.whl",
        requires_dist = [],
        config_load = "@pypi//:config.bzl",
    )
    env.expect.that_str(actual.replace("@@", "@")).equals(want)

_tests.append(_test_no_deps_with_config)

def _test_deps_targets(env):
    want = """\
load("@rules_python//python/private/pypi:whl_library_deps_targets.bzl", "whl_library_deps_targets")

package(default_visibility = ["//visibility:public"])

whl_library_deps_targets(
    metadata_name = "foo",
    name = "foo.whl",
    repo = "@some_repo",
    tags = [
        "pypi_name=foo",
        "pypi_version=0",
    ],
)
"""
    actual = generate_whl_library_build_bazel(
        metadata_version = "0",
        metadata_name = "foo",
        name = "foo.whl",
        repo = "@some_repo",
        config_load = "",
    )
    env.expect.that_str(actual.replace("@@", "@")).equals(want)

_tests.append(_test_deps_targets)

def _test_deps_targets_extras(env):
    for provides_extra, want in {
        None: "provides_extra = None",
        (): "provides_extra = []",
        ("a",): "provides_extra = [\"a\"]",
    }.items():
        actual = generate_whl_library_build_bazel(
            metadata_version = "0",
            metadata_name = "foo",
            name = "foo.whl",
            repo = "@some_repo",
            config_load = "",
            provides_extra = None if provides_extra == None else list(provides_extra),
        )
        env.expect.that_str(actual).contains(want)

_tests.append(_test_deps_targets_extras)

def _test_deps_with_extras_needs_a_hub_or_config(env):
    for (dep_template, config_load), want in {
        # Without a hub the whl repositories depend on each other and need
        # the config with the locked extras.
        ("@pip_{name}//:{target}", ""): False,
        ("@pip_{name}//:{target}", "@pip__config//:config.bzl"): True,
        ("@pypi//{name}:{target}", ""): True,
    }.items():
        actual = generate_whl_library_build_bazel(
            metadata_version = "0",
            metadata_name = "foo",
            name = "foo.whl",
            repo = "@some_repo",
            config_load = config_load,
            dep_template = dep_template,
            requires_dist = ["bar[socks]"],
        )
        env.expect.that_bool("deps_with_extras = True" in actual).equals(want)

_tests.append(_test_deps_with_extras_needs_a_hub_or_config)

def generate_whl_library_build_bazel_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
