"""Compute the env for the environment markers of the target configuration."""

load("@pypackaging.bzl", "pypackaging")
load("//python/private:common_labels.bzl", "labels")
load("//python/private:toolchain_types.bzl", "TARGET_TOOLCHAIN_TYPE")
load(":env_marker_info.bzl", "EnvMarkerInfo")
load(":pep508_env.bzl", "set_missing_env_defaults")
load(":pep508_evaluate.bzl", "prepare")
load(":prepared_env_marker_info.bzl", "PreparedEnvMarkerInfo")

def _prepared_env_marker_impl(ctx):
    env = dict(ctx.attr._env_marker_config_flag[EnvMarkerInfo].env)

    runtime = ctx.toolchains[TARGET_TOOLCHAIN_TYPE].py3_runtime

    version_keys = (
        "implementation_version",
        "python_full_version",
        "python_version",
    )
    missing = [key for key in version_keys if key not in env]
    if missing:
        version_info = runtime.interpreter_version_info
        has_version = (
            version_info and
            version_info.major != None and
            version_info.minor != None
        )
        if has_version:
            major_minor = "{major}.{minor}".format(
                major = version_info.major,
                minor = version_info.minor,
            )
            full_version = pypackaging.markers.format_full_version(
                version_info,
            )
        else:
            major_minor_flag = ctx.attr._python_version_major_minor_flag
            full_version_flag = ctx.attr._python_full_version_flag
            feature_flag = config_common.FeatureFlagInfo
            major_minor = major_minor_flag[feature_flag].value
            full_version = full_version_flag[feature_flag].value

        # The configured values win over the derived ones.
        env.setdefault("python_version", major_minor)
        env.setdefault("python_full_version", full_version)
        env.setdefault("implementation_version", full_version)

    if "implementation_name" not in env and runtime.implementation_name:
        env["implementation_name"] = runtime.implementation_name

    set_missing_env_defaults(env)
    return [PreparedEnvMarkerInfo(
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
