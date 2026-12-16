"""Tests for the targets of a package that is a directory artifact.

A rule that installs a wheel in a build action has a directory (`TreeArtifact`)
instead of the extracted source files. The targets are in a separate package,
because the names of the targets that {obj}`whl_library_deps_targets` creates
are fixed.
"""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("@rules_testing//lib:util.bzl", rt_util = "util")
load("//python:py_info.bzl", "PyInfo")
load("//python:py_library.bzl", "py_library")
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
    )
    rt_util.helper_target(
        py_library,
        name = "dep_bar_pkg",
    )
    rt_util.helper_target(
        native.filegroup,
        name = "dep_bar_whl",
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
        env.expect.that_collection(
            info.venv_symlinks.to_list(),
        ).contains_exactly(want)
        env.expect.that_collection(info.imports.to_list()).contains_exactly([])
        files = target[DefaultInfo].files
        env.expect.that_depset_of_files(files).contains_exactly([
            f.short_path
            for f in targets.srcs[DefaultInfo].files.to_list()
        ])

_tests.append(_test_venv_symlinks_are_preserved)

def _test_targets_are_not_aliases(name):
    _targets()
    analysis_test(
        name = name,
        impl = _test_targets_are_not_aliases_impl,
        targets = {
            "base": ":[]",
            "extra_a": ":[a]",
            "pkg": ":pkg",
        },
    )

def _test_targets_are_not_aliases_impl(env, targets):
    # The label of an alias is the label of its actual target, so the `pkg`
    # target is the library itself and not an alias to the `[a]` target.
    env.expect.that_str(targets.base.label.name).equals("[]")
    env.expect.that_str(targets.extra_a.label.name).equals("[a]")
    env.expect.that_str(targets.pkg.label.name).equals("pkg")

_tests.append(_test_targets_are_not_aliases)

def tree_test_suite(name):
    test_suite(
        name = name,
        tests = _tests,
    )
