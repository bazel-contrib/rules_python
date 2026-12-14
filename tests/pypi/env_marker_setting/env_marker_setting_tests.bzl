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

def _select_value_impl(ctx):
    _ = ctx  # @unused
    return []

_select_value = rule(
    implementation = _select_value_impl,
    attrs = {
        "value": attr.string(),
    },
)

def _dummy_toolchain_impl(ctx):
    _ = ctx  # @unused
    return [platform_common.ToolchainInfo()]

_dummy_toolchain = rule(
    implementation = _dummy_toolchain_impl,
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

def _test_platform_machine_select_specialization(name):
    """Verify OS-specific `platform_machine` targets specialize OS/CPU keys."""
    native.platform(
        name = name + "_linux_x86_32_platform",
        constraint_values = [
            "@platforms//os:linux",
            "@platforms//cpu:x86_32",
        ],
        tags = ["manual"],
    )

    cases = [
        (
            "amd64_beats_sys_platform_win32",
            platform_targets.WINDOWS_X86_64,
            {
                "//python/config_settings/platform_machine:AMD64": "machine",
                "//python/config_settings/sys_platform:win32": "os",
                "//conditions:default": "default",
            },
            "machine",
        ),
        (
            "amd64_beats_platform_system_windows",
            platform_targets.WINDOWS_X86_64,
            {
                "//python/config_settings/platform_machine:AMD64": "machine",
                "//python/config_settings/platform_system:Windows": "os",
                "//conditions:default": "default",
            },
            "machine",
        ),
        (
            "amd64_beats_windows_constraint",
            platform_targets.WINDOWS_X86_64,
            {
                "//python/config_settings/platform_machine:AMD64": "machine",
                "@platforms//os:windows": "os",
                "//conditions:default": "default",
            },
            "machine",
        ),
        (
            "amd64_beats_x86_64_constraint",
            platform_targets.WINDOWS_X86_64,
            {
                "//python/config_settings/platform_machine:AMD64": "machine",
                "@platforms//cpu:x86_64": "cpu",
                "//conditions:default": "default",
            },
            "machine",
        ),
        (
            "arm64_beats_sys_platform_darwin",
            platform_targets.MAC_AARCH64,
            {
                "//python/config_settings/platform_machine:arm64": "machine",
                "//python/config_settings/sys_platform:darwin": "os",
                "//conditions:default": "default",
            },
            "machine",
        ),
        (
            "i686_beats_sys_platform_linux",
            str(Label(name + "_linux_x86_32_platform")),
            {
                "//python/config_settings/platform_machine:i686": "machine",
                "//python/config_settings/sys_platform:linux": "os",
                "//conditions:default": "default",
            },
            "machine",
        ),
    ]

    tests = []
    for case_name, platform, select_map, expected in cases:
        test_name = name + "_" + case_name
        tests.append(test_name)
        _select_value(
            name = test_name + "_subject",
            value = select(select_map),
            tags = ["manual"],
        )
        analysis_test(
            name = test_name,
            impl = _test_platform_machine_select_specialization_impl,
            target = test_name + "_subject",
            config_settings = {
                "//command_line_option:platforms": [platform],
            },
            attr_values = {
                "expected": expected,
            },
            attrs = {
                "expected": attr.string(),
            },
        )

    native.test_suite(
        name = name,
        tests = tests,
    )

def _test_platform_machine_select_specialization_impl(env, target):
    env.expect.that_str(
        target[TestingAspectInfo].attrs.value,
    ).equals(
        env.ctx.attr.expected,
    )

_tests.append(_test_platform_machine_select_specialization)

def _test_platform_machine_target_settings(name):
    """Verify `platform_machine` targets work in `toolchain.target_settings`."""
    native.toolchain_type(
        name = name + "_toolchain_type",
        tags = ["manual"],
    )
    _dummy_toolchain(
        name = name + "_impl",
        tags = ["manual"],
    )

    tests = []
    for case_name, setting, platform in [
        (
            "amd64",
            "//python/config_settings/platform_machine:AMD64",
            platform_targets.WINDOWS_X86_64,
        ),
        (
            "arm64",
            "//python/config_settings/platform_machine:arm64",
            platform_targets.MAC_AARCH64,
        ),
        (
            "x86_64",
            "//python/config_settings/platform_machine:x86_64",
            platform_targets.LINUX_X86_64,
        ),
        (
            "x86_64_non_matching",
            "//python/config_settings/platform_machine:x86_64",
            platform_targets.WINDOWS_X86_64,
        ),
    ]:
        test_name = name + "_" + case_name
        tests.append(test_name)
        native.toolchain(
            name = test_name + "_subject",
            target_settings = [setting],
            toolchain = ":" + name + "_impl",
            toolchain_type = ":" + name + "_toolchain_type",
            tags = ["manual"],
        )
        analysis_test(
            name = test_name,
            impl = _test_platform_machine_target_settings_impl,
            target = test_name + "_subject",
            config_settings = {
                "//command_line_option:platforms": [platform],
            },
        )

    native.test_suite(
        name = name,
        tests = tests,
    )

def _test_platform_machine_target_settings_impl(env, target):
    _ = env, target  # @unused

_tests.append(_test_platform_machine_target_settings)

def env_marker_setting_test_suite(name):
    test_suite(
        name = name,
        tests = _tests,
    )
