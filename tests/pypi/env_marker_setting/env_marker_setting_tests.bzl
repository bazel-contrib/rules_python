"""env_marker_setting tests."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("@rules_testing//lib:util.bzl", "TestingAspectInfo")
load("//python/private:common_labels.bzl", "labels")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:env_marker_info.bzl", "EnvMarkerInfo")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:env_marker_setting.bzl", "env_marker_setting")  # buildifier: disable=bzl-visibility
load("//tests/support/platforms:platforms.bzl", "platform_targets")

def _custom_env_markers_impl(ctx):
    _ = ctx  # @unused
    return [EnvMarkerInfo(env = {
        "os_name": "testos",
    })]

_custom_env_markers = rule(
    implementation = _custom_env_markers_impl,
)

_tests = []

def _test_custom_env_markers(name):
    def _impl(env, target):
        env.expect.where(
            expression = target[TestingAspectInfo].attrs.expression,
        ).that_str(
            target[config_common.FeatureFlagInfo].value,
        ).equals("TRUE")

    env_marker_setting(
        name = name + "_subject",
        expression = "os_name == 'testos'",
    )
    _custom_env_markers(name = name + "_env")
    analysis_test(
        name = name,
        impl = _impl,
        target = name + "_subject",
        config_settings = {
            labels.PIP_ENV_MARKER_CONFIG: str(Label(name + "_env")),
        },
    )

_tests.append(_test_custom_env_markers)

def _test_expr(name):
    def impl(env, target):
        env.expect.where(
            expression = target[TestingAspectInfo].attrs.expression,
        ).that_str(
            target[config_common.FeatureFlagInfo].value,
        ).equals(
            env.ctx.attr.expected,
        )

    cases = {
        # The `platform_machine` depends on the OS and the CPU.
        "platform_machine_{}_{}".format(platform.name, expected.lower()): {
            "config_settings": {
                "//command_line_option:platforms": [platform],
            },
            "expected": expected,
            "expression": expression,
        }
        for platform, expected, expression in [
            (
                platform_targets.LINUX_AARCH64,
                "TRUE",
                "platform_machine == 'aarch64' and sys_platform == 'linux'",
            ),
            (
                platform_targets.LINUX_AARCH64,
                "FALSE",
                "platform_machine == 'arm64' or platform_machine == 'ARM64'",
            ),
            (
                platform_targets.LINUX_X86_64,
                "TRUE",
                "platform_machine == 'x86_64' and platform_machine != 'AMD64'",
            ),
            (
                platform_targets.LINUX_X86_64,
                "FALSE",
                "platform_machine == 'AMD64' or platform_machine == 'amd64'",
            ),
            (
                platform_targets.MAC_AARCH64,
                "TRUE",
                "platform_machine == 'arm64' and sys_platform == 'darwin'",
            ),
            (
                platform_targets.MAC_AARCH64,
                "FALSE",
                "platform_machine == 'aarch64' or platform_machine == 'ARM64'",
            ),
            (
                platform_targets.MAC_X86_64,
                "TRUE",
                "platform_machine == 'x86_64'",
            ),
            (
                platform_targets.MAC_X86_64,
                "FALSE",
                "platform_machine == 'AMD64' or platform_machine == 'arm64'",
            ),
            (
                platform_targets.WINDOWS_AARCH64,
                "TRUE",
                "platform_machine == 'ARM64' and sys_platform == 'win32'",
            ),
            (
                platform_targets.WINDOWS_AARCH64,
                "FALSE",
                "platform_machine == 'aarch64' or platform_machine == 'arm64'",
            ),
            (
                platform_targets.WINDOWS_X86_64,
                "TRUE",
                "platform_machine == 'AMD64' and sys_platform == 'win32'",
            ),
            (
                platform_targets.WINDOWS_X86_64,
                "FALSE",
                "platform_machine == 'x86_64' or platform_machine == 'amd64'",
            ),
            # An s390x Linux, the name of the CPU is the value.
            (
                platform_targets.EXOTIC_UNIX,
                "TRUE",
                "platform_machine == 's390x'",
            ),
        ]
    } | {
        "python_full_version_lt_negative": {
            "config_settings": {
                labels.PYTHON_VERSION: "3.12.0",
            },
            "expected": "FALSE",
            "expression": "python_full_version < '3.8'",
        },
        "python_version_gte": {
            "config_settings": {
                labels.PYTHON_VERSION: "3.12.0",
            },
            "expected": "TRUE",
            "expression": "python_version >= '3.12.0'",
        },
    }

    tests = []
    for case_name, case in cases.items():
        test_name = name + "_" + case_name
        tests.append(test_name)
        env_marker_setting(
            name = test_name + "_subject",
            expression = case["expression"],
        )
        analysis_test(
            name = test_name,
            impl = impl,
            target = test_name + "_subject",
            config_settings = case["config_settings"],
            attr_values = {
                "expected": case["expected"],
            },
            attrs = {
                "expected": attr.string(),
            },
        )
    native.test_suite(
        name = name,
        tests = tests,
    )

_tests.append(_test_expr)

def env_marker_setting_test_suite(name):
    test_suite(
        name = name,
        tests = _tests,
    )
