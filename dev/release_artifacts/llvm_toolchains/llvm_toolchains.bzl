"""Wraps @llvm_toolchains targets so Bazel 7 never evaluates @llvm."""

load("@rules_python_internal//:rules_python_config.bzl", "config")
load("//python/private:bzlmod_enabled.bzl", "BZLMOD_ENABLED")  # buildifier: disable=bzl-visibility

def llvm_cross_toolchain(name):
    """Declares an alias to `@llvm_toolchains//:<name>` on Bazel 8+ with Bzlmod.

    On Bazel 7 or WORKSPACE, declares an incompatible stub toolchain instead so
    `register_toolchains` in MODULE.bazel never loads `@llvm_toolchains`
    (`llvm@0.8.27` calls `rctx.repo_metadata`, which Bazel 7 lacks).

    Args:
        name: Toolchain target name in `@llvm_toolchains`.
    """
    if BZLMOD_ENABLED and config.bazel_8_or_later:
        native.alias(
            name = name,
            actual = "@llvm_toolchains//:" + name,
            tags = ["manual"],
        )
    else:
        native.toolchain(
            name = name,
            tags = ["manual"],
            target_compatible_with = ["@platforms//:incompatible"],
            toolchain = ":_empty",
            toolchain_type = "@bazel_tools//tools/cpp:toolchain_type",
        )
