"""The config settings for the values of the environment markers."""

load(
    ":pep508_env.bzl",
    "platform_machine_conditions",
    "platform_system_values",
    "sys_platform_values",
)

_DEFAULT = "//conditions:default"
_PUBLIC = ["//visibility:public"]

# No platform has this constraint value, so it never matches.
_NEVER = str(Label("@platforms//:incompatible"))
_NEVER_SETTING = ":_is_never"

def _ensure_config_setting(created, os, cpu):
    """Create a private `config_setting` for `(os, cpu)` and return its label.

    Args:
        created: {type}`dict[str, None]` target names already defined in the
            current package; modified in-place.
        os: {type}`str` the `@platforms//os` name or `//conditions:default`.
        cpu: {type}`str` the `@platforms//cpu` name.

    Returns:
        {type}`str` package-relative label to the private `config_setting`.
    """
    if os == _DEFAULT:
        name = "_is_cpu_" + cpu
        constraint_values = [str(Label("@platforms//cpu:" + cpu))]
    else:
        name = "_is_os_{}_{}".format(os, cpu)
        constraint_values = [
            str(Label("@platforms//os:" + os)),
            str(Label("@platforms//cpu:" + cpu)),
        ]

    if name not in created:
        native.config_setting(
            name = name,
            constraint_values = constraint_values,
            tags = ["manual"],
        )
        created[name] = None

    return ":" + name

def platform_machine_config_settings(name):
    """Define a target for each value of the `platform_machine` marker.

    The value does not only depend on the CPU, e.g. it is `aarch64` on Linux,
    `arm64` on macOS and `ARM64` on Windows for the same CPU, so each target
    only matches the OSes that use its value.

    Args:
        name: {type}`str` unused; accepted to satisfy buildifier's macro naming
            convention.
    """
    _ = name  # @unused

    native.config_setting(
        name = "_is_never",
        constraint_values = [_NEVER],
        tags = ["manual"],
    )
    created = {}

    # Workaround: Bazel's `config_setting` cannot express negated OS exclusions
    # (for `//conditions:default` fallbacks) or disjunctions across multiple
    # `(os, cpu)` combinations. For values that need exclusions or disjunctions,
    # we expose an `alias` whose `select()` resolves every branch to a private
    # `config_setting` (never to raw `constraint_value` targets). Resolving to
    # `config_setting` targets ensures `select()` specialization behaves
    # consistently alongside `sys_platform` / `platform_system` (for example,
    # `platform_machine:AMD64` specializes `sys_platform:win32` instead of
    # losing to it) and keeps targets usable as `config_setting` inputs.
    for value, conditions in platform_machine_conditions.items():
        if len(conditions) == 1:
            only_os, only_cpus = conditions.items()[0]
            if len(only_cpus) == 1:
                cpu_label = str(Label("@platforms//cpu:" + only_cpus[0]))
                constraint_values = [cpu_label]
                if only_os != _DEFAULT:
                    os_label = str(Label("@platforms//os:" + only_os))
                    constraint_values.insert(0, os_label)
                native.config_setting(
                    name = value,
                    constraint_values = constraint_values,
                    visibility = _PUBLIC,
                )
                continue

        actual = {
            _DEFAULT: _NEVER_SETTING,
        }
        for os, cpus in conditions.items():
            if os == _DEFAULT:
                key = _DEFAULT
            else:
                key = str(Label("@platforms//os:" + os))

            if not cpus:
                actual[key] = _NEVER_SETTING
            elif len(cpus) == 1:
                actual[key] = _ensure_config_setting(created, os, cpus[0])
            else:
                # Any of the CPUs.
                helper_name = "_is_any_{}_{}".format(value, os)
                actual[key] = ":" + helper_name
                cpu_select = {_DEFAULT: _NEVER_SETTING}
                for cpu in cpus:
                    cpu_select[str(Label("@platforms//cpu:" + cpu))] = (
                        _ensure_config_setting(created, os, cpu)
                    )
                native.alias(
                    name = helper_name,
                    actual = select(cpu_select),
                    tags = ["manual"],
                )

        native.alias(
            name = value,
            actual = select(actual),
            visibility = _PUBLIC,
        )

def platform_system_config_settings(name):
    """Define a target for each value of the `platform_system` marker.

    Args:
        name: {type}`str` unused; accepted to satisfy buildifier's macro naming
            convention.
    """
    _ = name  # @unused
    _os_config_settings(platform_system_values)

def sys_platform_config_settings(name):
    """Define a target for each value of the `sys_platform` marker.

    Args:
        name: {type}`str` unused; accepted to satisfy buildifier's macro naming
            convention.
    """
    _ = name  # @unused
    _os_config_settings(sys_platform_values)

def _os_config_settings(values):
    """Define public `config_setting` targets for an OS marker mapping.

    Args:
        values: {type}`dict[str, str]` mapping `@platforms//os` names to marker
            values.
    """
    for os, value in values.items():
        native.config_setting(
            name = value,
            constraint_values = [str(Label("@platforms//os:" + os))],
            visibility = _PUBLIC,
        )
