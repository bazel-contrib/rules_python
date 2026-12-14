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

"""Macro to generate all of the targets present in a {obj}`whl_library`."""

load(":whl_library_deps_targets.bzl", _whl_library_deps_targets = "whl_library_deps_targets")
load(":whl_library_srcs.bzl", _whl_library_srcs = "whl_library_srcs")

whl_library_deps_targets = _whl_library_deps_targets
whl_library_srcs = _whl_library_srcs

def whl_library_targets(
        *,
        name,
        whl_file = None,
        metadata_name = "",
        requires_dist = [],
        provides_extra = None,
        extras = [],
        entry_points = {},
        include = [],
        hub_extras = None,
        deps_with_extras = False,
        deps_without_extras = False,
        pkg_deprecation = None,
        group_deps = [],
        group_name = None,
        dep_template = None,
        data_exclude = [],
        enable_implicit_namespace_pkgs = False,
        sdist_filename = None,
        namespace_package_files = [],
        filegroups = None,
        copy_files = {},
        copy_executables = {},
        srcs_exclude = [],
        data = [],
        visibility = ["//visibility:public"],
        **kwargs):
    """The macro to create whl targets from the METADATA.

    Args:
        name: {type}`str` The wheel filename
        whl_file: {type}`str | None` The label of a wheel stored in another repository.
        metadata_name: {type}`str` The package name as written in wheel `METADATA`.
        group_deps: {type}`list[str]` names of fellow members of the group (if
            any). These will be excluded from generated deps lists so as to avoid
            direct cycles. These dependencies will be provided at runtime by the
            group rules which wrap this library and its fellows together.
        requires_dist: {type}`list[str]` The list of `Requires-Dist` values from
            the whl `METADATA`.
        provides_extra: {type}`list[str] | None` The list of extras that the
            package provides, `None` if they are not known, see
            {obj}`whl_library_deps_targets`.
        extras: {type}`list[str]` The list of requested extras, see
            {obj}`whl_library_deps_targets`.
        entry_points: {type}`list[dict]` A list of parsed entry point definitions.
        include: {type}`list[str]` The list of packages to include.
        hub_extras: {type}`dict[str, list[str]] | None` The extras of
            each package that are requested in the hub.
        deps_with_extras: {type}`bool` Use the extras written in
            `requires_dist` for the dependencies.
        deps_without_extras: {type}`bool` Use the `[]` targets for the
            dependencies that are written without extras, see
            {obj}`whl_library_deps_targets`.
        pkg_deprecation: {type}`str | None` The deprecation message of the
            `pkg` target, see {obj}`whl_library_deps_targets`.
        group_name: {type}`str | None` name of the dependency group (if any).
        dep_template: {type}`str | None` The dep_template to use.
        data_exclude: {type}`list[str]` The globs for data attribute exclusion.
        enable_implicit_namespace_pkgs: {type}`boolean` generate __init__.py files for namespace pkgs.
        sdist_filename: {type}`str | None` The filename of the sdist.
        namespace_package_files: {type}`list[str]` A list of labels of files whose directories are namespace packages.
        filegroups: {type}`dict[str, list[str]] | None` A dictionary of the target names and the glob matches.
        copy_files: {type}`dict[str, str]` The mapping between src and dest locations.
        copy_executables: {type}`dict[str, str]` The mapping between src and dest locations for executables.
        srcs_exclude: {type}`list[str]` The globs for srcs attribute exclusion.
        data: {type}`list[str]` A list of labels to include as part of the `data` attribute.
        visibility: {type}`list[str]` The visibility of the targets.
        **kwargs: Extra args passed to the {obj}`whl_library_deps_targets` and {obj}`whl_library_srcs`.
    """
    whl_library_srcs(
        name = name,
        whl_file = whl_file,
        sdist_filename = sdist_filename,
        data_exclude = data_exclude,
        srcs_exclude = srcs_exclude,
        filegroups = filegroups,
        entry_points = entry_points,
        visibility = visibility,
        data = data,
        copy_files = copy_files,
        copy_executables = copy_executables,
        enable_implicit_namespace_pkgs = enable_implicit_namespace_pkgs,
        namespace_package_files = namespace_package_files,
        **kwargs
    )

    if dep_template:
        whl_library_deps_targets(
            name = name,
            metadata_name = metadata_name,
            requires_dist = requires_dist,
            dep_template = dep_template,  # only needed if requires_dist or group_name is present
            group_deps = group_deps,  # only needed if group_name is present
            group_name = group_name,  # must specify group_deps together
            provides_extra = provides_extra,
            extras = extras,
            include = include,  # only needed if requires_dist is present
            hub_extras = hub_extras,
            deps_with_extras = deps_with_extras,
            deps_without_extras = deps_without_extras,
            pkg_deprecation = pkg_deprecation,
            repo = None,  # set aliases in the same repo
            aliases = {},
            **kwargs
        )
