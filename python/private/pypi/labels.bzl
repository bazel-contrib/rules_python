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

def requirement_label(tmpl, requirement, *, fail = fail):
    """Return the label for a requirement given a label template.

    This is public API as `pip_utils.requirement_label` in
    `@rules_python//python:pip.bzl`, because the generated `requirements.bzl`
    files, which may be vendored, use it.

    Args:
        tmpl: {type}`str` the label template with two `{}` placeholders for
            the package name and the target name.
        requirement: {type}`str` the name of the package with at most one
            extra, e.g. `foo`, `foo[]` or `foo[bar]`.
        fail: the function to call on errors, used in tests.

    Returns:
        {type}`str` the label of the `pkg` target if no extras are given, the
        label of the `[]` target if empty extras are given, or the label of
        the `[extra]` target if one extra is given.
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
        fail("Only the name and an extra are supported by 'requirement', got '{}'.".format(requirement))
    if len(extras) > 1:
        fail("Only a single extra is supported by 'requirement', got '{}'. Depend on the target of each extra instead.".format(requirement))

    return tmpl.format(name, extra_label(extras[0] if extras else ""))

def group_member(spec):
    """Normalize a member of a dependency group.

    Args:
        spec: {type}`str` the package name, e.g. `Foo`, or the package name
            with a single extra, e.g. `Foo[Bar]`.

    Returns:
        The normalized member, e.g. `foo` or `foo[bar]`.
    """
    name, _, extra = spec.partition("[")
    if "," in extra:
        fail("Expected at most one extra, list each of them separately: {}".format(spec))
    name = normalize_name(name.strip())
    extra = normalize_name(extra.partition("]")[0].strip()) if extra else ""
    return "{}[{}]".format(name, extra) if extra else name

def group_name_by_package(groups, *, fail = fail):
    """Return the group that each package is a member of.

    A package and its extras can only be members of a single group, because
    the targets of a package use the same group.

    Args:
        groups: {type}`dict[str, list[str]]` the group names and their
            members, e.g. `foo` or `foo[bar]`.
        fail: the function to call on errors, used in tests.

    Returns:
        {type}`dict[str, str]` the normalized package names and the names of
        their groups.
    """
    result = {}
    for group_name, members in groups.items():
        for member in members:
            package = group_member(member).partition("[")[0]
            other = result.setdefault(package, group_name)
            if other != group_name:
                fail((
                    "The package '{}' cannot be in the groups '{}' and '{}' " +
                    "of 'experimental_requirement_cycles'; merge the groups."
                ).format(package, other, group_name))

    return result
