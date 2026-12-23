"""Implement a flag for matching the dependency specifiers at analysis time."""

load("//python/private:common_labels.bzl", "labels")
load(":pep508_evaluate.bzl", "evaluate_prepared")
load(":prepared_env_marker_info.bzl", "PreparedEnvMarkerInfo")

# Use capitals to hint its not an actual boolean type.
_ENV_MARKER_TRUE = "TRUE"
_ENV_MARKER_FALSE = "FALSE"

def env_marker_setting(*, name, expression, **kwargs):
    """Creates an env_marker setting.

    Generated targets:

    * `is_{name}_true`: config_setting that matches when the expression is true.
    * `{name}`: env marker target that evalutes the expression.

    Args:
        name: {type}`str` target name
        expression: {type}`str` the environment marker string to evaluate
        **kwargs: {type}`dict` additional common kwargs.
    """
    native.config_setting(
        name = "is_{}_true".format(name),
        flag_values = {
            ":{}".format(name): _ENV_MARKER_TRUE,
        },
        **kwargs
    )
    _env_marker_setting(
        name = name,
        expression = expression,
        **kwargs
    )

def _env_marker_setting_impl(ctx):
    info = ctx.attr._prepared_env_marker[PreparedEnvMarkerInfo]
    if evaluate_prepared(ctx.attr.expression, prepared = info.prepared):
        value = _ENV_MARKER_TRUE
    else:
        value = _ENV_MARKER_FALSE
    return [config_common.FeatureFlagInfo(value = value)]

_env_marker_setting = rule(
    doc = """
Evaluates an environment marker expression using target configuration info.

See
https://packaging.python.org/en/latest/specifications/dependency-specifiers
for the specification of behavior.
""",
    implementation = _env_marker_setting_impl,
    attrs = {
        "expression": attr.string(
            mandatory = True,
            doc = "Environment marker expression to evaluate.",
        ),
        "_prepared_env_marker": attr.label(
            default = labels.PIP_ENV_MARKER_PREPARED,
            providers = [PreparedEnvMarkerInfo],
        ),
    },
    provides = [config_common.FeatureFlagInfo],
)
