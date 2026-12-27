"""env_marker_setting tests."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("@rules_testing//lib:util.bzl", "TestingAspectInfo")
load("//python:py_runtime.bzl", "py_runtime")
load("//python:py_runtime_pair.bzl", "py_runtime_pair")
load("//python/private:common_labels.bzl", "labels")  # buildifier: disable=bzl-visibility
load(
    "//python/private:toolchain_types.bzl",
    "TARGET_TOOLCHAIN_TYPE",
)  # buildifier: disable=bzl-visibility
load("//python/private/pypi:env_marker_info.bzl", "EnvMarkerInfo")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:env_marker_setting.bzl", "env_marker_setting")  # buildifier: disable=bzl-visibility
load(
    "//python/private/pypi:pep508_evaluate.bzl",
    "evaluate_prepared",
)  # buildifier: disable=bzl-visibility
load(
    "//python/private/pypi:prepared_env_marker_info.bzl",
    "PreparedEnvMarkerInfo",
)  # buildifier: disable=bzl-visibility

def _custom_env_markers_impl(ctx):
    _ = ctx  # @unused
    return [EnvMarkerInfo(env = {
        "os_name": "testos",
    })]

_custom_env_markers = rule(
    implementation = _custom_env_markers_impl,
)

def _configured_env_markers_impl(ctx):
    return [EnvMarkerInfo(env = dict(ctx.attr.env))]

_configured_env_markers = rule(
    implementation = _configured_env_markers_impl,
    attrs = {"env": attr.string_dict()},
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

def _expect_marker_str(env, prepared, var, expected):
    """Assert that a prepared marker variable equals `expected` verbatim.

    Uses `in` in both directions because `pypackaging` treats `in` on strings
    as case-sensitive substring matching rather than PEP 440 version equality,
    so spellings like `3.15.0rc1` stay distinct from `3.15.0c1` and `RC1`.

    Args:
        env: The `rules_testing` test environment.
        prepared: {type}`struct` prepared marker environment.
        var: {type}`str` marker variable name to check.
        expected: {type}`str` expected value (without single quotes).
    """
    for expression in (
        "{var} in '{expected}'".format(var = var, expected = expected),
        "'{expected}' in {var}".format(var = var, expected = expected),
    ):
        env.expect.where(
            expression = expression,
        ).that_bool(
            evaluate_prepared(expression, prepared = prepared),
        ).equals(True)

def _test_prepared_env_marker(name):
    _custom_env_markers(
        name = name + "_env",
        tags = ["manual"],
    )
    analysis_test(
        name = name,
        impl = _test_prepared_env_marker_impl,
        target = labels.PIP_ENV_MARKER_PREPARED,
        config_settings = {
            labels.PIP_ENV_MARKER_CONFIG: str(Label(name + "_env")),
            labels.PYTHON_VERSION: "3.12",
        },
    )

def _test_prepared_env_marker_impl(env, target):
    prepared = target[PreparedEnvMarkerInfo].prepared

    # The custom config is completed with the toolchain values and the
    # defaults.
    for var, expected in {
        "os_name": "testos",
        "platform_python_implementation": "CPython",
        "platform_release": "",
        "platform_version": "0",
        "python_version": "3.12",
    }.items():
        _expect_marker_str(env, prepared, var, expected)
    for expression, expected in {
        "os_name != 'testos'": False,
        "os_name == 'testos'": True,
        "python_version == '3.12'": True,
    }.items():
        env.expect.where(
            expression = expression,
        ).that_bool(
            evaluate_prepared(expression, prepared = prepared),
        ).equals(expected)

_tests.append(_test_prepared_env_marker)

def _test_full_version_from_toolchain(name):
    # The `interpreter_version_info` of the runtime and the expected
    # `python_full_version`.
    cases = {
        "alpha_serial_0": ({
            "major": "3",
            "micro": "0",
            "minor": "15",
            "releaselevel": "alpha",
            "serial": "0",
        }, "3.15.0a0"),
        "candidate": ({
            "major": "3",
            "micro": "0",
            "minor": "15",
            "releaselevel": "candidate",
            "serial": "1",
        }, "3.15.0rc1"),
        "final": ({
            "major": "3",
            "micro": "2",
            "minor": "15",
            "releaselevel": "final",
            "serial": "0",
        }, "3.15.2"),
        "no_micro": ({
            "major": "3",
            "minor": "15",
        }, "3.15.0"),
    }

    tests = []
    for case_name, (version_info, expected) in cases.items():
        test_name = name + "_" + case_name
        tests.append(test_name)
        py_runtime(
            name = test_name + "_runtime",
            interpreter_path = "/fake/python3",
            interpreter_version_info = version_info,
            tags = ["manual"],
        )
        py_runtime_pair(
            name = test_name + "_runtime_pair",
            py3_runtime = test_name + "_runtime",
            tags = ["manual"],
        )
        native.toolchain(
            name = test_name + "_toolchain",
            tags = ["manual"],
            toolchain = test_name + "_runtime_pair",
            toolchain_type = TARGET_TOOLCHAIN_TYPE,
        )
        analysis_test(
            name = test_name,
            impl = _test_full_version_from_toolchain_impl,
            target = labels.PIP_ENV_MARKER_PREPARED,
            config_settings = {
                # NOTE: `labels.EXTRA_TOOLCHAINS` resolves via `str(Label(...))`
                # to the placeholder alias, not Bazel's builtin transition flag.
                "//command_line_option:extra_toolchains": [
                    str(Label(test_name + "_toolchain")),
                ],
            },
            attr_values = {"expected": expected},
            attrs = {"expected": attr.string()},
        )
    native.test_suite(
        name = name,
        tests = tests,
    )

def _test_full_version_from_toolchain_impl(env, target):
    prepared = target[PreparedEnvMarkerInfo].prepared
    expected = env.ctx.attr.expected
    for var, value in {
        "implementation_version": expected,
        "python_full_version": expected,
        "python_version": "3.15",
    }.items():
        _expect_marker_str(env, prepared, var, value)

_tests.append(_test_full_version_from_toolchain)

def _test_configured_python_version_keys(name):
    # The configured keys of `pip_env_marker_config` and the expected values
    # of the three version keys; the toolchain version always wins.
    cases = {
        "all_keys_other_version": ({
            "implementation_version": "3.9.1",
            "python_full_version": "3.9.1",
            "python_version": "3.9",
        }, {
            "implementation_version": "3.12.4",
            "python_full_version": "3.12.4",
            "python_version": "3.12",
        }),
        "full_version_only": ({
            "python_full_version": "3.12.1",
        }, {
            "implementation_version": "3.12.4",
            "python_full_version": "3.12.4",
            "python_version": "3.12",
        }),
        "version_only": ({
            "python_version": "3.9",
        }, {
            "implementation_version": "3.12.4",
            "python_full_version": "3.12.4",
            "python_version": "3.12",
        }),
    }

    py_runtime(
        name = name + "_runtime",
        interpreter_path = "/fake/python3",
        interpreter_version_info = {
            "major": "3",
            "micro": "4",
            "minor": "12",
        },
        tags = ["manual"],
    )
    py_runtime_pair(
        name = name + "_runtime_pair",
        py3_runtime = name + "_runtime",
        tags = ["manual"],
    )
    native.toolchain(
        name = name + "_toolchain",
        tags = ["manual"],
        toolchain = name + "_runtime_pair",
        toolchain_type = TARGET_TOOLCHAIN_TYPE,
    )

    tests = []
    for case_name, (configured, expected) in cases.items():
        test_name = name + "_" + case_name
        tests.append(test_name)
        _configured_env_markers(
            name = test_name + "_env",
            env = configured,
            tags = ["manual"],
        )
        analysis_test(
            name = test_name,
            impl = _test_configured_python_version_keys_impl,
            target = labels.PIP_ENV_MARKER_PREPARED,
            config_settings = {
                # NOTE: `labels.EXTRA_TOOLCHAINS` resolves via `str(Label(...))`
                # to the placeholder alias, not Bazel's builtin transition flag.
                "//command_line_option:extra_toolchains": [
                    str(Label(name + "_toolchain")),
                ],
                labels.PIP_ENV_MARKER_CONFIG: str(Label(test_name + "_env")),
            },
            attr_values = {"expected": expected},
            attrs = {"expected": attr.string_dict()},
        )
    native.test_suite(
        name = name,
        tests = tests,
    )

def _test_configured_python_version_keys_impl(env, target):
    prepared = target[PreparedEnvMarkerInfo].prepared
    for var, value in env.ctx.attr.expected.items():
        _expect_marker_str(env, prepared, var, value)

_tests.append(_test_configured_python_version_keys)

def _test_missing_interpreter_version_info(name):
    py_runtime(
        name = name + "_runtime",
        interpreter_path = "/fake/python3",
        tags = ["manual"],
    )
    py_runtime_pair(
        name = name + "_runtime_pair",
        py3_runtime = name + "_runtime",
        tags = ["manual"],
    )
    native.toolchain(
        name = name + "_toolchain",
        tags = ["manual"],
        toolchain = name + "_runtime_pair",
        toolchain_type = TARGET_TOOLCHAIN_TYPE,
    )
    analysis_test(
        name = name,
        impl = _test_missing_interpreter_version_info_impl,
        target = labels.PIP_ENV_MARKER_PREPARED,
        config_settings = {
            # NOTE: `labels.EXTRA_TOOLCHAINS` resolves via `str(Label(...))`
            # to the placeholder alias, not Bazel's builtin transition flag.
            "//command_line_option:extra_toolchains": [
                str(Label(name + "_toolchain")),
            ],
            labels.PYTHON_VERSION: "",
        },
    )

def _test_missing_interpreter_version_info_impl(env, target):
    prepared = target[PreparedEnvMarkerInfo].prepared
    for var in (
        "implementation_version",
        "python_full_version",
        "python_version",
    ):
        _expect_marker_str(env, prepared, var, "")

_tests.append(_test_missing_interpreter_version_info)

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
        "implementation_version_from_toolchain": {
            "config_settings": {
                labels.PYTHON_VERSION: "3.12.0",
            },
            "expected": "TRUE",
            "expression": "implementation_version >= '3.12'",
        },
        "platform_python_implementation_default": {
            "config_settings": {
                labels.PYTHON_VERSION: "3.12.0",
            },
            "expected": "TRUE",
            "expression": "platform_python_implementation == 'CPython'",
        },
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
