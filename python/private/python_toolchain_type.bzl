"""Helper macro and label for the Python toolchain type target."""

load("@rules_python_internal//:rules_python_config.bzl", "config")

# The `toolchain_type` target itself. `//python:toolchain_type` is an alias of
# it on some Bazel versions, and `toolchain()` declarations that name an alias
# are analyzed once per configuration.
TARGET_TOOLCHAIN_TYPE_ACTUAL = (
    Label("//python:toolchain_type") if config.toolchain_type_in_rules_python else Label("@bazel_tools//tools/python:toolchain_type")
)

def python_toolchain_type(name, **kwargs):
    """Defines the Python toolchain type target or aliases `@bazel_tools`.

    Bazel versions that forward `@bazel_tools//tools/python:toolchain_type` to
    this target get the actual `toolchain_type`. On all others, this is an alias
    of the type in `@bazel_tools`, so that both labels always refer to the same
    type.

    Args:
        name: {type}`str` The name of the target.
        **kwargs: Additional attributes forwarded to `toolchain_type` or
            `alias`.
    """
    if config.toolchain_type_in_rules_python:
        native.toolchain_type(
            name = name,
            **kwargs
        )
    else:
        native.alias(
            name = name,
            actual = "@bazel_tools//tools/python:toolchain_type",
            **kwargs
        )
