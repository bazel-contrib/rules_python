"""The config settings for the values of the environment markers."""

load(
    ":pep508_env.bzl",
    "platform_machine_conditions",
    "platform_system_values",
    "sys_platform_values",
)

_DEFAULT = "//conditions:default"
_PUBLIC = ["//visibility:public"]

def platform_machine_config_settings(name):
    """Define a target for each value of the `platform_machine` marker.

    The value does not only depend on the CPU, e.g. it is `aarch64` on Linux,
    `arm64` on macOS and `ARM64` on Windows for the same CPU, so each target
    only matches the OSes that use its value.

    Args:
        name: {type}`str` not used.
    """
    _ = name  # @unused

    # No platform has this constraint value, so this never matches.
    native.config_setting(
        name = "_is_never",
        constraint_values = ["@platforms//:incompatible"],
    )

    cpus = {}
    for value, conditions in platform_machine_conditions.items():
        actual = {
            _DEFAULT: ":_is_never",
        }
        for os, cpu in conditions.items():
            if os != _DEFAULT:
                os = "@platforms//os:" + os
            if cpu:
                cpus[cpu] = None
                actual[os] = ":_is_cpu_" + cpu
            else:
                actual[os] = ":_is_never"

        native.alias(
            name = value,
            actual = select(actual),
            visibility = _PUBLIC,
        )

    for cpu in cpus:
        native.config_setting(
            name = "_is_cpu_" + cpu,
            constraint_values = ["@platforms//cpu:" + cpu],
        )

def platform_system_config_settings(name):
    """Define a target for each value of the `platform_system` marker.

    Args:
        name: {type}`str` not used.
    """
    _ = name  # @unused
    _os_config_settings(platform_system_values)

def sys_platform_config_settings(name):
    """Define a target for each value of the `sys_platform` marker.

    Args:
        name: {type}`str` not used.
    """
    _ = name  # @unused
    _os_config_settings(sys_platform_values)

def _os_config_settings(values):
    for os, value in values.items():
        native.config_setting(
            name = value,
            constraint_values = ["@platforms//os:" + os],
            visibility = _PUBLIC,
        )
