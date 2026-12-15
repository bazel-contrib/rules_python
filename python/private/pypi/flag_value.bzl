"""Read the value of a flag target."""

load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")

def flag_value(target):
    """Get the value of a flag.

    Args:
        target: {type}`Target` a `config_common.FeatureFlagInfo` or a
            `BuildSettingInfo` flag.

    Returns:
        The value of the flag.
    """
    if config_common.FeatureFlagInfo in target:
        return target[config_common.FeatureFlagInfo].value
    if BuildSettingInfo in target:
        return target[BuildSettingInfo].value
    fail("Should not occur: {} does not have necessary providers".format(
        target.label,
    ))
