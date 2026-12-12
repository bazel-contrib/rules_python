"""Tests for the default pip platforms."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("@rules_testing//lib:util.bzl", "TestingAspectInfo")
load("//python:versions.bzl", "PLATFORMS")
load("//python/private/pypi:default_platforms.bzl", "default_platforms")  # buildifier: disable=bzl-visibility
load(
    "//python/private/pypi:pep508_env.bzl",  # buildifier: disable=bzl-visibility
    "os_name_select_map",
    "platform_machine_select_map",
    "platform_system_select_map",
    "sys_platform_select_map",
    pep508_env = "env",
)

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

_tests.append(_test_all_toolchain_platforms_have_pip_platforms)

def _test_pip_platforms_are_unique(env):
    seen = {}
    for name, values in default_platforms().items():
        key = _normalize(values["config_settings"])
        env.expect.where(
            pip_platform = name,
        ).that_str(seen.get(key, name)).equals(name)
        seen[key] = name

_tests.append(_test_pip_platforms_are_unique)

def _marker_env_impl(ctx):
    _ = ctx  # @unused
    return []

# The values of the env markers in the analysis phase.
_marker_env = rule(
    implementation = _marker_env_impl,
    attrs = {
        "os_name": attr.string(),
        "platform_machine": attr.string(),
        "platform_system": attr.string(),
        "sys_platform": attr.string(),
    },
)

def _test_marker_env_is_the_same_in_both_phases(name):
    """Verify the env of the repository phase and the analysis phase.

    The requirements are selected with the env of the platform when the hub
    repository is created and the markers of the dependencies are evaluated
    with the values that are selected for the target platform when building.
    """
    _marker_env(
        name = name + "_subject",
        os_name = select(os_name_select_map),
        platform_machine = select(platform_machine_select_map),
        platform_system = select(platform_system_select_map),
        sys_platform = select(sys_platform_select_map),
    )

    tests = []
    for platform_name, platform in default_platforms().items():
        if platform_name.endswith("_freethreaded") or platform_name.endswith("_musl"):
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
        )
        want = pep508_env(
            os = platform["os_name"],
            arch = platform["arch_name"],
        )
        analysis_test(
            name = test_name,
            target = name + "_subject",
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

def _test_marker_env_is_the_same_in_both_phases_impl(env, target):
    attrs = target[TestingAspectInfo].attrs
    env.expect.that_dict({
        "os_name": attrs.os_name,
        "platform_machine": attrs.platform_machine,
        "platform_system": attrs.platform_system,
        "sys_platform": attrs.sys_platform,
    }).contains_exactly(env.ctx.attr.want)

def default_platforms_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(
        name = name,
        basic_tests = _tests,
        tests = [_test_marker_env_is_the_same_in_both_phases],
    )
