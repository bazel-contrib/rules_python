"""Tests for the targets of a package that is a directory artifact.

A rule that installs a wheel in a build action has a directory (`TreeArtifact`)
instead of the extracted source files. The targets are in a separate package,
because the names of the targets that {obj}`whl_library_deps_targets` creates
are fixed.
"""

load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("@rules_testing//lib:util.bzl", rt_util = "util")
load("//python:py_info.bzl", "PyInfo")
load("//python:py_library.bzl", "py_library")
load("//python/private/pypi:pkg_aliases.bzl", "pkg_aliases")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:whl_config_setting.bzl", "whl_config_setting")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:whl_library_deps_targets.bzl", "whl_library_deps_targets")  # buildifier: disable=bzl-visibility
load("//tests/venv_site_packages_libs/app_files_building:app_files_building_tests.bzl", "tree_venv_lib")

_tests = []

def _targets():
    if native.existing_rule("srcs"):
        return

    rt_util.helper_target(
        tree_venv_lib,
        name = "srcs",
        package = "foo",
        paths = [
            "site-packages/foo/__init__.py",
            "site-packages/foo/bar.py",
        ],
    )
    rt_util.helper_target(
        native.filegroup,
        name = "whl_file",
        # Any file can be the wheel in these tests.
        srcs = ["BUILD.bazel"],
    )
    rt_util.helper_target(
        py_library,
        name = "dep_bar_pkg",
    )
    rt_util.helper_target(
        native.filegroup,
        name = "dep_bar_whl",
        srcs = ["tree_tests.bzl"],
    )
    whl_library_deps_targets(
        name = "foo-1.0-py3-none-any.whl",
        metadata_name = "foo",
        requires_dist = ["bar; extra == 'a'"],
        provides_extra = ["a", "b"],
        extras = ["a"],
        dep_template = ":dep_{name}_{target}",
        repo = None,
        aliases = {},
        tags = ["manual"],
    )

def _test_venv_symlinks_are_preserved(name):
    _targets()
    analysis_test(
        name = name,
        impl = _test_venv_symlinks_are_preserved_impl,
        targets = {
            "base": ":[]",
            "extra_a": ":[a]",
            "extra_b": ":[b]",
            "pkg": ":pkg",
            "srcs": ":srcs",
        },
    )

def _test_venv_symlinks_are_preserved_impl(env, targets):
    want = targets.srcs[PyInfo].venv_symlinks.to_list()
    env.expect.that_collection(want).has_size(1)
    env.expect.that_bool(want[0].files.to_list()[0].is_directory).equals(True)

    # The wrappers only add the dependencies, so the directory of the package
    # is linked to the venv in the same way as when depending on `srcs`.
    for target in [targets.base, targets.extra_a, targets.extra_b, targets.pkg]:
        info = target[PyInfo]
        env.expect.that_collection(info.venv_symlinks.to_list()).contains_exactly(want)
        env.expect.that_collection(info.imports.to_list()).contains_exactly([])
        env.expect.that_depset_of_files(target[DefaultInfo].files).contains_exactly([
            f.short_path
            for f in targets.srcs[DefaultInfo].files.to_list()
        ])

_tests.append(_test_venv_symlinks_are_preserved)

def _test_hub_pkg_with_many_extras(name):
    _targets()

    # Create the `pkg` target of the hub repository for a platform that
    # requests more than one extra. The hub has aliases to the targets of the
    # whl repository with the same names, so the labels of the target work in
    # this package. Only the target itself is created, with a different name.
    pkg_aliases(
        name = "foo",
        actual = {
            whl_config_setting(
                version = "3.12",
                target_platforms = ["cp312_linux_x86_64"],
                extras = ("a", "b"),
            ): "repo",
            whl_config_setting(
                version = "3.12",
                target_platforms = ["cp312_osx_aarch64"],
                extras = ("a",),
            ): "repo",
        },
        native = struct(
            alias = lambda **_: None,
            filegroup = lambda **kwargs: rt_util.helper_target(
                native.filegroup,
                **(kwargs | {"name": name + "_" + kwargs["name"]})
            ),
        ),
        rules = struct(
            py_library = lambda **kwargs: rt_util.helper_target(
                py_library,
                **(kwargs | {"name": name + "_" + kwargs["name"]})
            ),
        ),
        # Use the platform with many extras; the other calls are for the
        # aliases that are not created here.
        select = lambda values, **_: values.get("//_config:is_cp312_linux_x86_64"),
    )
    analysis_test(
        name = name,
        impl = _test_hub_pkg_with_many_extras_impl,
        targets = {
            "dep_whl": ":dep_bar_whl",
            # The targets with the requested extras, which the `pkg` and
            # `whl` targets select unless the `pypi_default_extras` flag is
            # `none`.
            "pkg": name + "__pkg_locked",
            "srcs": ":srcs",
            "whl": name + "__whl_locked",
            "whl_file": ":whl_file",
        },
    )

def _test_hub_pkg_with_many_extras_impl(env, targets):
    want = targets.srcs[PyInfo].venv_symlinks.to_list()
    env.expect.that_collection(want).has_size(1)

    # The directory is linked once even though it is reachable through the
    # target of each extra.
    info = targets.pkg[PyInfo]
    env.expect.that_collection(info.venv_symlinks.to_list()).contains_exactly(want)
    env.expect.that_collection(info.imports.to_list()).contains_exactly([])

    # The `whl` target combines the wheels of the extras, which is the same
    # wheel, so `$(location)` still works. The wheels of the dependencies of
    # the extras are in the runfiles.
    whl_files = targets.whl_file[DefaultInfo].files.to_list()
    env.expect.that_collection(whl_files).has_size(1)
    env.expect.that_collection(
        targets.whl[DefaultInfo].files.to_list(),
    ).contains_exactly(whl_files)
    env.expect.that_collection(
        targets.whl[DefaultInfo].default_runfiles.files.to_list(),
    ).contains_at_least(targets.dep_whl[DefaultInfo].files.to_list())

    # Also for the targets that use it as `data`, also without
    # `--incompatible_filegroup_runfiles_for_data`.
    env.expect.that_collection(
        targets.whl[DefaultInfo].data_runfiles.files.to_list(),
    ).contains_at_least(targets.dep_whl[DefaultInfo].files.to_list())

_tests.append(_test_hub_pkg_with_many_extras)

def _test_hub_whl_of_a_group_member(name):
    _targets()

    # The group library has the wheels of the other members as `data`, like
    # the one of `generate_group_library_build_bazel`.
    write_file(
        name = name + "_member_wheel",
        out = name + "_member.whl",
        content = [],
        tags = ["manual"],
    )
    rt_util.helper_target(
        native.filegroup,
        name = name + "_group_whl",
        data = [name + "_member_wheel"],
    )

    def _local(label):
        # The labels of the hub point to the targets of the whl repository
        # and the group library, which are in this package with other names.
        if label.startswith("@repo//:"):
            return ":" + label.removeprefix("@repo//:")
        if label == "//_groups:g_whl":
            return ":" + name + "_group_whl"
        return ":" + name + "_" + label.removeprefix(":")

    def _filegroup(*, name, srcs = [], data = [], **_):
        rt_util.helper_target(
            native.filegroup,
            name = test_name + "_" + name,
            srcs = [_local(label) for label in srcs],
            data = [_local(label) for label in data],
        )

    test_name = name
    pkg_aliases(
        name = "foo",
        actual = {
            whl_config_setting(
                version = "3.12",
                target_platforms = ["cp312_linux_x86_64"],
                extras = ("a", "b"),
            ): "repo",
        },
        group_name = "g",
        group_extras = [""],
        native = struct(
            alias = lambda **_: None,
            filegroup = _filegroup,
        ),
        rules = struct(
            py_library = lambda **_: None,
            env_marker_setting = lambda **_: None,
        ),
        # Use the platform of the package; the other calls are for the
        # aliases that are not created here.
        select = lambda values, **_: values.get("//_config:is_cp312_linux_x86_64", []),
    )
    analysis_test(
        name = name,
        impl = _test_hub_whl_of_a_group_member_impl,
        targets = {
            "dep_whl": ":dep_bar_whl",
            "member_whl": name + "_member_wheel",
            # The target with the locked extras, which the `whl` target selects
            # unless the `pypi_default_extras` flag is `none`.
            "whl": name + "__whl_locked",
            "whl_file": ":whl_file",
        },
    )

def _test_hub_whl_of_a_group_member_impl(env, targets):
    # The wheel of the package is the default output, so `$(location)` works.
    whl_files = targets.whl_file[DefaultInfo].files.to_list()
    env.expect.that_collection(
        targets.whl[DefaultInfo].files.to_list(),
    ).contains_exactly(whl_files)

    # The wheels of the dependencies and of the other members of the group are
    # in the runfiles, also of the targets that use the wheel as `data`,
    # without `--incompatible_filegroup_runfiles_for_data`.
    want = targets.dep_whl[DefaultInfo].files.to_list() + targets.member_whl[DefaultInfo].files.to_list()
    for runfiles in [
        targets.whl[DefaultInfo].default_runfiles,
        targets.whl[DefaultInfo].data_runfiles,
    ]:
        env.expect.that_collection(runfiles.files.to_list()).contains_at_least(want)

_tests.append(_test_hub_whl_of_a_group_member)

def tree_test_suite(name):
    test_suite(
        name = name,
        tests = _tests,
    )
