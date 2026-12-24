"""Tests for the default pip platforms."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python:versions.bzl", "PLATFORMS")
load("//python/private/pypi:default_platforms.bzl", "default_platforms")  # buildifier: disable=bzl-visibility
load(
    "//python/private/pypi:env_marker_info.bzl",  # buildifier: disable=bzl-visibility
    "EnvMarkerInfo",
)
load(
    "//python/private/pypi:pep508_env.bzl",  # buildifier: disable=bzl-visibility
    pep508_env = "env",
)

_basic_tests = []
_tests = []

# The settings that select the variant of the toolchain distribution, which do
# not change the compatible wheels.
_IGNORED_SETTINGS = [
    "_is_py_pbs_distribution_",
]

def _normalize(labels):
    """Return the set of the canonical label strings.

    Args:
        labels: {type}`list[str | Label]` the labels to normalize.

    Returns:
        {type}`tuple[str]` the sorted canonical labels.
    """
    ret = {}
    for label in labels:
        label = Label(label)
        if any([s in label.name for s in _IGNORED_SETTINGS]):
            continue

        # `@platforms//os:macos` is an alias of `@platforms//os:osx`.
        if label.repo_name == "platforms" and label.package == "os" and label.name == "macos":
            label = Label("@platforms//os:osx")
        ret[str(label)] = None
    return tuple(sorted(ret))

def _test_all_toolchain_platforms_have_pip_platforms(env):
    pip_platforms = {
        _normalize(values["config_settings"]): name
        for name, values in default_platforms().items()
    }

    for name, platform in PLATFORMS.items():
        want = _normalize(platform.compatible_with + platform.target_settings)
        env.expect.where(
            toolchain_platform = name,
        ).that_str(
            pip_platforms.get(want, "<missing pip platform for {}>".format(want)),
        ).not_equals(
            "<missing pip platform for {}>".format(want),
        )

_basic_tests.append(_test_all_toolchain_platforms_have_pip_platforms)

def _test_pip_platforms_are_unique(env):
    seen = {}
    for name, values in default_platforms().items():
        key = _normalize(values["config_settings"])
        env.expect.where(
            pip_platform = name,
        ).that_str(seen.get(key, name)).equals(name)
        seen[key] = name

_basic_tests.append(_test_pip_platforms_are_unique)

def _test_marker_env_is_the_same_in_both_phases(name):
    """Verify the env of the repository phase and the analysis phase.

    The requirements are selected with the env of the platform when the hub
    repository is created and the markers of the dependencies are evaluated
    with the values that are selected for the target platform when building.
    """
    tests = []
    for platform_name, platform in default_platforms().items():
        is_variant = (
            platform_name.endswith("_freethreaded") or
            platform_name.endswith("_musl")
        )
        if is_variant:
            # The same OS and CPU as of the platform without the suffix.
            continue

        test_name = "{}_{}".format(name, platform_name)
        tests.append(test_name)
        native.platform(
            name = test_name + "_platform",
            constraint_values = [
                setting
                for setting in platform["config_settings"]
                if setting.startswith("@platforms//")
            ],
            tags = ["manual"],
        )
        want = pep508_env(
            os = platform["os_name"],
            arch = platform["arch_name"],
        )
        analysis_test(
            name = test_name,
            target = "//python/config_settings:_pip_env_marker_default_config",
            impl = _test_marker_env_is_the_same_in_both_phases_impl,
            config_settings = {
                "//command_line_option:platforms": [
                    str(Label(test_name + "_platform")),
                ],
            },
            attr_values = {
                "want": {
                    key: want[key]
                    for key in [
                        "os_name",
                        "platform_machine",
                        "platform_system",
                        "sys_platform",
                    ]
                },
            },
            attrs = {
                "want": attr.string_dict(),
            },
        )

    native.test_suite(name = name, tests = tests)

_tests.append(_test_marker_env_is_the_same_in_both_phases)

def _test_marker_env_is_the_same_in_both_phases_impl(env, target):
    actual_env = target[EnvMarkerInfo].env
    env.expect.that_dict({
        "os_name": actual_env["os_name"],
        "platform_machine": actual_env["platform_machine"],
        "platform_system": actual_env["platform_system"],
        "sys_platform": actual_env["sys_platform"],
    }).contains_exactly(env.ctx.attr.want)

def default_platforms_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(
        name = name,
        basic_tests = _basic_tests,
        tests = _tests,
    )
