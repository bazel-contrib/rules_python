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

"""Constants and helpers used by parts of pip_repository for naming libraries
and wheels.
"""

load("@pypackaging.bzl", "pypackaging")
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

# The target of a package that the hub is configured for, but that has no
# wheel for the current configuration, see `unavailable_package`.
UNAVAILABLE_PACKAGE_LABEL = "_no_wheel_for_current_config"

# Building this target of a package fails with the list of the config settings
# that the package has a wheel for.
NO_MATCH_ERROR_LABEL = "_no_wheel_for_current_config_error"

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

def requirement_label(tmpl, requirement, *, _fail = fail):
    """Return the label for a requirement given a label template.

    This is public API as `pip_utils.requirement_label` in
    `@rules_python//python:pip.bzl`, because the generated `requirements.bzl`
    files, which may be vendored, use it.

    Args:
        tmpl: {type}`str` the label template with two `{}` placeholders for
            the package name and the target name.
        requirement: {type}`str` the name of the package with at most one
            extra, e.g. `foo`, `foo[]` or `foo[bar]`.
        _fail: the function to call on errors, used in tests.

    Returns:
        {type}`str | None` the label of the `pkg` target if no extras are
        given, the label of the `[]` target if empty extras are given, or the
        label of the `[extra]` target if one extra is given. `None` on errors.
    """
    name, bracket, rest = requirement.partition("[")
    name = normalize_name(name.strip())
    if not bracket:
        return tmpl.format(name, PY_LIBRARY_PUBLIC_LABEL)

    extras, closing, trailing = rest.partition("]")
    extras = sorted({
        normalize_name(extra.strip()): None
        for extra in extras.split(",")
        if extra.strip()
    })
    if not closing or trailing.strip():
        _fail("Only the name and an extra are supported by 'requirement', got '{}'.".format(requirement))
        return None
    if len(extras) > 1:
        _fail("Only a single extra is supported by 'requirement', got '{}'. Depend on the target of each extra instead.".format(requirement))
        return None

    return tmpl.format(name, extra_label(extras[0] if extras else ""))

def _parse_member(spec):
    # The requirement parser fails on the members that are not valid
    # requirements, e.g. because of an invalid marker.
    req = pypackaging.requirements.parse(spec)
    if req.url != None or req.specifier.specs:
        return None, (
            "The members of 'experimental_requirement_cycles' are the package " +
            "names with optional extras and an environment marker, without a " +
            "version or a URL: {}"
        ).format(spec)
    return req, None

def group_member_error(spec):
    """Check a member of a dependency group.

    Args:
        spec: {type}`str` the member, see {obj}`group_members`. A member that
            is not a valid requirement, e.g. because of an invalid marker,
            fails.

    Returns:
        {type}`str | None` the error message if the member has a version
        specifier or a URL, which the members cannot have.
    """
    return _parse_member(spec)[1]

def _split_member(spec):
    req, error = _parse_member(spec)
    if error:
        fail(error)
    return (
        normalize_name(req.name),
        [normalize_name(e) for e in req.extras],
        req.marker_str or "",
    )

def _format_member(name, extra, marker):
    member = "{}[{}]".format(name, extra) if extra else name
    return "{}; {}".format(member, marker) if marker else member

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

def group_name_by_package(groups, *, _fail = fail):
    """Return the group that each package is a member of.

    A package and its extras can only be members of a single group, because
    the targets of a package use the same group.

    Args:
        groups: {type}`dict[str, list[str]]` the group names and their
            members, see {obj}`group_members`.
        _fail: the function to call on errors, used in tests.

    Returns:
        {type}`dict[str, str] | None` the normalized package names and the
        names of their groups, or `None` on errors.
    """
    result = {}
    for group_name, members in groups.items():
        for package in group_nodes(members):
            other = result.setdefault(package, group_name)
            if other != group_name:
                _fail((
                    "The package '{}' cannot be in the groups '{}' and '{}' " +
                    "of 'experimental_requirement_cycles'; merge the groups."
                ).format(package, other, group_name))
                return None

    return result
