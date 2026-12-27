"""Rule for the legacy `//python:python_version` major-version flag."""

def _python_version_flag_impl(ctx):
    _ = ctx  # @unused

    # Intentionally always return PY3 (ignoring Bazel 7.x-8.x --python_version
    # and --incompatible_py3_is_default): rules_python no longer supports
    # Python 2, and Bazel 9+ removed those flags.
    return [config_common.FeatureFlagInfo(value = "PY3")]

# Intentionally omits `build_setting` to keep the target read-only, matching
# `@bazel_tools//tools/python:python_version`.
python_version_flag = rule(
    implementation = _python_version_flag_impl,
    provides = [config_common.FeatureFlagInfo],
    doc = "Always reports PY3 for the legacy `//python:python_version` flag.",
)
