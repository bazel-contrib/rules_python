# Copyright 2022 The Bazel Authors. All rights reserved.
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

"""WORKSPACE setup for development and testing of rules_python itself."""

load("@bazel_features//:deps.bzl", "bazel_features_deps")
load("@bazel_skylib//:workspace.bzl", "bazel_skylib_workspace")
load("@cgrindel_bazel_starlib//:deps.bzl", "bazel_starlib_dependencies")
load("@com_google_protobuf//:protobuf_deps.bzl", "protobuf_deps")
load("@rules_bazel_integration_test//bazel_integration_test:deps.bzl", "bazel_integration_test_rules_dependencies")
load("@rules_bazel_integration_test//bazel_integration_test:repo_defs.bzl", "bazel_binaries")
load("@rules_shell//shell:repositories.bzl", "rules_shell_dependencies", "rules_shell_toolchains")
load("//python:versions.bzl", "MINOR_MAPPING", "TOOL_VERSIONS")
load("//python/private:pythons_hub.bzl", "hub_repo")  # buildifier: disable=bzl-visibility
load("//python/private:runtime_env_repo.bzl", "runtime_env_repo")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:deps.bzl", "pypi_deps")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:whl_library.bzl", "whl_library")  # buildifier: disable=bzl-visibility
load("//tests/support/whl_from_dir:whl_from_dir_repo.bzl", "whl_from_dir_repo")  # buildifier: disable=bzl-visibility

def rules_python_internal_setup():
    """Setup for development and testing of rules_python itself."""

    hub_repo(
        name = "pythons_hub",
        minor_mapping = MINOR_MAPPING,
        default_python_version = "",
        python_versions = sorted(TOOL_VERSIONS.keys()),
        toolchain_names = [],
        toolchain_repo_names = {},
        toolchain_target_compatible_with_map = {},
        toolchain_target_settings_map = {},
        toolchain_platform_keys = {},
        toolchain_python_versions = {},
        toolchain_set_python_version_constraints = {},
        host_compatible_repo_platforms = {},
    )

    runtime_env_repo(name = "rules_python_runtime_env_tc_info")

    pypi_deps()

    bazel_skylib_workspace()

    protobuf_deps()

    bazel_integration_test_rules_dependencies()
    bazel_starlib_dependencies()

    # The integration tests are not run in the WORKSPACE builds of this repo,
    # this is only needed for loading their BUILD files. Bazel 9 and later
    # ignore the WORKSPACE files.
    # LINT.IfChange(workspace_bazel_binaries)
    bazel_binaries(versions = ["7.7.0", "8.5.1"])

    # LINT.ThenChange(//MODULE.bazel:bazel_binaries)
    bazel_features_deps()
    rules_shell_dependencies()
    rules_shell_toolchains()

    whl_from_dir_repo(
        name = "whl_with_data1_whl",
        root = "//tests/repos/whl_with_data1:BUILD.bazel",
        output = "whl_with_data1-1.0-any-none-any.whl",
    )
    whl_library(
        name = "whl_with_data1",
        whl_file = "@whl_with_data1_whl//:whl_with_data1-1.0-any-none-any.whl",
        requirement = "whl-with-data1",
    )

    whl_from_dir_repo(
        name = "whl_with_data2_whl",
        root = "//tests/repos/whl_with_data2:BUILD.bazel",
        output = "whl_with_data2-1.0-any-none-any.whl",
    )
    whl_library(
        name = "whl_with_data2",
        whl_file = "@whl_with_data2_whl//:whl_with_data2-1.0-any-none-any.whl",
        requirement = "whl-with-data2",
    )
