# Copyright 2024 The Bazel Authors. All rights reserved.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#    http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

"""Create toolchain alias targets."""

load("@bazel_skylib//lib:selects.bzl", "selects")
load("//python:versions.bzl", "PLATFORMS")

def toolchain_aliases(
        *,
        name,
        platforms,
        custom_compatible_with = {},
        custom_target_settings = {},
        visibility = None,
        native = native):
    """Create toolchain aliases for the python toolchains.

    Args:
        name: {type}`str` The name of the current repository.
        platforms: {type}`platforms` The list of platforms that are supported
            for the current toolchain repository.
        custom_compatible_with: {type}`dict[str, list[str]]` The constraints of
            each of the `platforms` that isn't in `PLATFORMS`.
        custom_target_settings: {type}`dict[str, list[str]]` The config settings
            of each of the `platforms` that isn't in `PLATFORMS`.
        visibility: {type}`list[Target] | None` The visibility of the aliases.
        native: The native struct used in the macro, useful for testing.
    """
    custom_platforms = []
    for platform in platforms:
        if platform in PLATFORMS:
            compatible_with = PLATFORMS[platform].compatible_with
            target_settings = PLATFORMS[platform].target_settings
        else:
            custom_platforms.append(platform)
            compatible_with = custom_compatible_with.get(platform, [])
            target_settings = custom_target_settings.get(platform, [])

        match_all = list(target_settings)

        # A config_setting must have at least one condition.
        if compatible_with:
            _platform = "_" + platform
            native.config_setting(
                name = _platform,
                constraint_values = compatible_with,
                visibility = ["//visibility:private"],
            )
            match_all.append(_platform)
        selects.config_setting_group(
            name = platform,
            match_all = match_all or ["//conditions:default"],
            visibility = ["//visibility:private"],
        )

    prefix = name

    def _alias(name, target, windows_target):
        actuals = {}
        for platform in platforms:
            platform_target = windows_target if "windows" in platform else target
            if platform_target:
                actuals[platform] = "@{}_{}//:{}".format(prefix, platform, platform_target)
        _platform_alias(
            name = name,
            actuals = actuals,
            custom_platforms = custom_platforms,
            visibility = visibility,
            native = native,
        )

    for name in [
        "files",
        "includes",
        "libpython",
        "py3_runtime",
        "python_headers",
        "python_runtimes",
    ]:
        _alias(name, target = name, windows_target = name)

    _alias("python3", target = "bin/python3", windows_target = "python.exe")
    _alias("pip", target = "python_runtimes", windows_target = None)

def _platform_alias(*, name, actuals, custom_platforms, visibility, native):
    """Create an alias to the target of the first platform that matches.

    The settings of the known platforms are mutually exclusive. Those of a
    custom platform usually aren't: they match in addition to the ones of the
    known platform it is a variant of, which is ambiguous within one `select()`.
    So custom platforms are checked one by one, before the known ones. This is
    the same precedence that their toolchains have.

    Args:
        name: {type}`str` The name of the alias.
        actuals: {type}`dict[str, str]` The target for each platform.
        custom_platforms: {type}`list[str]` The platforms to check one by one,
            in order of precedence.
        visibility: {type}`list[Target] | None` The visibility of the alias.
        native: The native struct to create the aliases with.
    """
    branches = [
        {":" + platform: actuals[platform]}
        for platform in custom_platforms
        if platform in actuals
    ]
    known = {
        ":" + platform: actual
        for platform, actual in actuals.items()
        if platform not in custom_platforms
    }
    if known or not branches:
        branches.append(known)

    for i, branch in enumerate(branches):
        if i + 1 < len(branches):
            branch["//conditions:default"] = ":_{}_{}".format(name, i + 1)
        native.alias(
            name = "_{}_{}".format(name, i) if i else name,
            actual = select(branch),
            visibility = ["//visibility:private"] if i else visibility,
        )
