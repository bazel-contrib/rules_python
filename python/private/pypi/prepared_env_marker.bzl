"""Compute the env for the environment markers of the target configuration."""

load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("//python/private:common_labels.bzl", "labels")
load("//python/private:toolchain_types.bzl", "TARGET_TOOLCHAIN_TYPE")
load(":env_marker_info.bzl", "EnvMarkerInfo")
load(":pep508_env.bzl", "set_missing_env_defaults")
load(":pep508_evaluate.bzl", "prepare")
load(":prepared_env_marker_info.bzl", "PreparedEnvMarkerInfo")

def _prepared_env_marker_impl(ctx):
    env = dict(ctx.attr._env_marker_config_flag[EnvMarkerInfo].env)

    runtime = ctx.toolchains[TARGET_TOOLCHAIN_TYPE].py3_runtime

    if "python_version" not in env:
        if runtime.interpreter_version_info:
            version_info = runtime.interpreter_version_info
            env["python_version"] = "{major}.{minor}".format(
                major = version_info.major,
                minor = version_info.minor,
            )
            full_version = _format_full_version(version_info)
            env["python_full_version"] = full_version
            env["implementation_version"] = full_version
        else:
            env["python_version"] = _get_flag(
                ctx.attr._python_version_major_minor_flag,
            )
            full_version = _get_flag(ctx.attr._python_full_version_flag)
            env["python_full_version"] = full_version
            env["implementation_version"] = full_version

    if "implementation_name" not in env and runtime.implementation_name:
        env["implementation_name"] = runtime.implementation_name

    set_missing_env_defaults(env)
    return [PreparedEnvMarkerInfo(
        env = env,
        prepared = prepare(env),
    )]

prepared_env_marker = rule(
    doc = """
Computes the env for the environment markers of the target configuration.

The values of the `pip_env_marker_config` flag are completed with the values
from the Python toolchain and the defaults, and they are prepared for the
evaluation once, so that every `env_marker_setting` reuses them.
""",
    implementation = _prepared_env_marker_impl,
    attrs = {
        "_env_marker_config_flag": attr.label(
            default = labels.PIP_ENV_MARKER_CONFIG,
            providers = [EnvMarkerInfo],
        ),
        "_python_full_version_flag": attr.label(
            default = labels.PYTHON_VERSION,
            providers = [config_common.FeatureFlagInfo],
        ),
        "_python_version_major_minor_flag": attr.label(
            default = labels.PYTHON_VERSION_MAJOR_MINOR,
            providers = [config_common.FeatureFlagInfo],
        ),
    },
    provides = [PreparedEnvMarkerInfo],
    toolchains = [
        TARGET_TOOLCHAIN_TYPE,
    ],
)

def _format_full_version(info):
    """Format the full python interpreter version.

    Adapted from spec code at:
    https://packaging.python.org/en/latest/specifications/dependency-specifiers/#environment-markers

    Args:
        info: The provider from the Python runtime.

    Returns:
        a {type}`str` with the version
    """
    kind = info.releaselevel
    if kind == "final":
        kind = ""
        serial = ""
    else:
        kind = kind[0] if kind else ""
        serial = str(info.serial) if info.serial else ""

    return "{major}.{minor}.{micro}{kind}{serial}".format(
        v = info,
        major = info.major,
        minor = info.minor,
        micro = info.micro,
        kind = kind,
        serial = serial,
    )

def _get_flag(t):
    if config_common.FeatureFlagInfo in t:
        return t[config_common.FeatureFlagInfo].value
    if BuildSettingInfo in t:
        return t[BuildSettingInfo].value
    fail("Should not occur: {} does not have necessary providers")
