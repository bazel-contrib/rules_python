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

"""Constants and helpers used by parts of pip_repository for naming libraries and wheels."""

load("//python/private:normalize_name.bzl", "normalize_name")

EXTRACTED_WHEEL_FILES = "extracted_whl_files"
WHEEL_FILE_PUBLIC_LABEL = "whl"
WHEEL_FILE_IMPL_LABEL = "_whl"
WHEEL_FILE = "whl_file"
PY_LIBRARY_PUBLIC_LABEL = "pkg"
PY_LIBRARY_IMPL_LABEL = "_pkg"
PY_SRCS_LABEL = "srcs"
DATA_LABEL = "data"
DIST_INFO_LABEL = "dist_info"
NODEPS_LABEL = "no_deps"

def extra_label(extra):
    """Return the label name for the target that includes an extra.

    Args:
        extra: {type}`str` the normalized name of the extra, an empty string
            means the base package without any extras.

    Returns:
        The target name, e.g. `[extra]`, or `[]` for the base package.
    """
    return "[{}]".format(extra)

def whl_extra_label(extra):
    """Return the label name for the target with the wheels of an extra.

    The targets are used by the hub repositories to create the `whl` targets
    and are not meant to be used directly.

    Args:
        extra: {type}`str` the normalized name of the extra, an empty string
            means the base package without any extras.

    Returns:
        The target name, e.g. `_whl[extra]`, or `_whl[]` for the base package.
    """
    return WHEEL_FILE_IMPL_LABEL + extra_label(extra)

def _split_member(spec):
    requirement, _, marker = spec.partition(";")
    name, _, extras = requirement.partition("[")
    extras = [
        normalize_name(extra.strip())
        for extra in extras.partition("]")[0].split(",")
        if extra.strip()
    ]
    return normalize_name(name.strip()), extras, marker.strip()

def _format_member(name, extra, marker):
    member = "{}[{}]".format(name, extra) if extra else name
    return "{}; {}".format(member, marker) if marker else member

def group_member(spec):
    """Normalize a member of a dependency group.

    Args:
        spec: {type}`str` the package name, e.g. `Foo`, the package name
            with a single extra, e.g. `Foo[Bar]`, and optionally the
            environment marker of the platforms that it is a member on, e.g.
            `Foo[Bar]; sys_platform == "linux"`.

    Returns:
        The normalized member, e.g. `foo`, `foo[bar]` or
        `foo[bar]; sys_platform == "linux"`.
    """
    name, extras, marker = _split_member(spec)
    if len(extras) > 1:
        fail("Expected at most one extra, list each of them separately: {}".format(spec))
    return _format_member(name, extras[0] if extras else "", marker)

def group_members(specs, *, keep_markers = True):
    """Normalize the members of a dependency group.

    Args:
        specs: {type}`list[str]` the members written like requirements, i.e.
            the package name with optional extras and an optional
            environment marker, e.g. `Foo[Bar,Baz]; sys_platform == "linux"`.
        keep_markers: {type}`bool` whether to keep the environment markers.

    Returns:
        {type}`list[str]` the normalized members with a single extra each,
        e.g. `foo[bar]; sys_platform == "linux"` and
        `foo[baz]; sys_platform == "linux"`.
    """
    members = {}
    for spec in specs:
        name, extras, marker = _split_member(spec)
        for extra in extras or [""]:
            members[_format_member(name, extra, marker if keep_markers else "")] = None
    return members.keys()

def group_nodes(members):
    """Return the members of a dependency group for each package.

    Args:
        members: {type}`list[str]` the members, see {obj}`group_members`.

    Returns:
        {type}`dict[str, dict[str, str]]` the normalized package names to
        the extras that are members, where an empty string is the package
        without extras. The value is the environment marker of the platforms
        that it is a member on, which is empty for all of the platforms.
    """
    nodes = {}
    for member in group_members(members):
        name, extras, marker = _split_member(member)
        extra = extras[0] if extras else ""
        markers = nodes.setdefault(name, {})
        if extra not in markers:
            markers[extra] = marker
        elif not marker or not markers[extra]:
            markers[extra] = ""
        elif marker != markers[extra]:
            markers[extra] = "({}) or ({})".format(markers[extra], marker)
    return nodes

def group_name_by_package(groups, *, fail = fail):
    """Return the group that each package is a member of.

    A package and its extras can only be members of a single group, because
    the targets of a package use the same group.

    Args:
        groups: {type}`dict[str, list[str]]` the group names and their
            members, see {obj}`group_members`.
        fail: the function to call on errors, used in tests.

    Returns:
        {type}`dict[str, str]` the normalized package names and the names of
        their groups.
    """
    result = {}
    for group_name, members in groups.items():
        for package in group_nodes(members):
            other = result.setdefault(package, group_name)
            if other != group_name:
                fail((
                    "The package '{}' cannot be in the groups '{}' and '{}' " +
                    "of 'experimental_requirement_cycles'; merge the groups."
                ).format(package, other, group_name))

    return result
