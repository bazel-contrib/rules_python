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

"""Values and helpers for pip_repository related flags.

NOTE: The transitive loads of this should be kept minimal. This avoids loading
unnecessary files when all that are needed are flag definitions.
"""

load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("//python/private:common_labels.bzl", "labels")
load("//python/private:visibility.bzl", "NOT_ACTUALLY_PUBLIC")
load(":env_marker_info.bzl", "EnvMarkerInfo")
load(
    ":pep508_env.bzl",
    "os_select_map",
    "platform_env",
    "platform_machine_select_map",
)
load(":prepared_env_marker.bzl", "prepared_env_marker")

def define_pypi_internal_flags(name):
    """define internal PyPI flags used in PyPI hub repository by pkg_aliases.

    Args:
        name: not used
    """
    _default_env_marker_config(
        name = "_pip_env_marker_default_config",
    )
    prepared_env_marker(
        name = "_pip_env_marker_prepared",
        tags = ["manual"],
        # NOTE: Only public because it is used by the `env_marker_setting`
        # targets in the pip repos.
        visibility = NOT_ACTUALLY_PUBLIC,
    )

def _default_env_marker_config(**kwargs):
    _env_marker_config(
        os = select(os_select_map),
        # The values are the names of the CPUs.
        cpu = select(platform_machine_select_map),
        platform_release = select({
            "@platforms//os:osx": "USE_OSX_VERSION_FLAG",
            "//conditions:default": "",
        }),
        **kwargs
    )

def _env_marker_config_impl(ctx):
    # NOTE: `platform_machine` depends on both the OS and the CPU, e.g. it is
    # `AMD64` on Windows and `x86_64` on Linux for the same CPU.
    env = platform_env(os = ctx.attr.os, cpu = ctx.attr.cpu)

    # NOTE: Platform release for Android will be Android version:
    # https://peps.python.org/pep-0738/#platform
    # Similar for iOS:
    # https://peps.python.org/pep-0730/#platform
    platform_release = ctx.attr.platform_release
    if platform_release == "USE_OSX_VERSION_FLAG":
        platform_release = _get_flag(ctx.attr._pip_whl_osx_version_flag)
    env["platform_release"] = platform_release

    # NOTE: We intentionally do not call set_missing_env_defaults() here because
    # `env_marker_setting()` computes missing values using the toolchain.
    return [EnvMarkerInfo(env = env)]

_env_marker_config = rule(
    implementation = _env_marker_config_impl,
    attrs = {
        "cpu": attr.string(doc = "The `@platforms//cpu` name."),
        "os": attr.string(doc = "The `@platforms//os` name."),
        "platform_release": attr.string(),
        "_pip_whl_osx_version_flag": attr.label(
            default = labels.PIP_WHL_OSX_VERSION,
            providers = [[BuildSettingInfo], [config_common.FeatureFlagInfo]],
        ),
    },
)

def _get_flag(t):
    if config_common.FeatureFlagInfo in t:
        return t[config_common.FeatureFlagInfo].value
    if BuildSettingInfo in t:
        return t[BuildSettingInfo].value
    fail("Should not occur: {} does not have necessary providers")
