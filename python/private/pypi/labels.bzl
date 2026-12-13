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

def group_member(spec, _fail = fail):
    """Normalize a member of a dependency group.

    Args:
        spec: {type}`str` the package name, e.g. `Foo`, or the package name
            with a single extra, e.g. `Foo[Bar]`.
        _fail: {type}`callable` the failure function, mainly for testing.

    Returns:
        {type}`str | None` the normalized member, e.g. `foo` or `foo[bar]`, or
        `None` on failure.
    """
    name, open_bracket, rest = spec.partition("[")
    if not open_bracket:
        if "]" in name:
            _fail("Invalid group member syntax: {}".format(spec))
            return None
        return normalize_name(name.strip())

    extra, close_bracket, tail = rest.partition("]")
    if not close_bracket:
        _fail("Invalid group member syntax: {}".format(spec))
        return None
    if "[" in extra:
        _fail("Invalid group member syntax: {}".format(spec))
        return None
    if tail.strip():
        _fail("Invalid group member syntax: {}".format(spec))
        return None

    if "," in extra:
        msg = "Expected at most one extra, list each of them separately: {}"
        _fail(msg.format(spec))
        return None

    name = normalize_name(name.strip())
    extra = normalize_name(extra.strip())
    if not extra:
        return name
    return "{}[{}]".format(name, extra)
