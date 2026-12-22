"""Tests for //python:{python_version,PY2,PY3} and interpreter constraints."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("@rules_testing//lib:truth.bzl", "subjects")

_PYTHON_VERSION = str(Label("//python:python_version"))
_PY2 = str(Label("//python:PY2"))
_PY3 = str(Label("//python:PY3"))
_PY2_INTERPRETER_PATH = str(Label("//python/constraints:py2_interpreter_path"))
_PY3_INTERPRETER_PATH = str(Label("//python/constraints:py3_interpreter_path"))

_tests = []

def _select_subject_impl(ctx):
    _ = ctx  # @unused
    return []

_select_subject = rule(
    implementation = _select_subject_impl,
    attrs = {"selected": attr.string()},
)

def _test_python_version_flag_is_py3(name):
    analysis_test(
        name = name,
        impl = _test_python_version_flag_is_py3_impl,
        target = _PYTHON_VERSION,
    )

def _test_python_version_flag_is_py3_impl(env, target):
    env.expect.that_str(str(target.label)).equals(_PYTHON_VERSION)
    env.expect.that_str(
        target[config_common.FeatureFlagInfo].value,
    ).equals("PY3")

_tests.append(_test_python_version_flag_is_py3)

def _test_py_version_config_setting_labels(name):
    cases = {
        "py2": _PY2,
        "py3": _PY3,
    }
    test_names = []
    for suffix, label in cases.items():
        case_name = "{}_{}".format(name, suffix)
        analysis_test(
            name = case_name,
            impl = _test_py_version_config_setting_labels_impl,
            target = label,
            attrs = {"expected": attr.string(default = label)},
        )
        test_names.append(case_name)
    native.test_suite(name = name, tests = test_names)

def _test_py_version_config_setting_labels_impl(env, target):
    env.expect.that_str(str(target.label)).equals(env.ctx.attr.expected)

_tests.append(_test_py_version_config_setting_labels)

def _test_py3_config_setting_matches(name):
    _select_subject(
        name = name + "_subject",
        selected = select({
            _PY2: "py2",
            _PY3: "py3",
        }),
        tags = ["manual"],
    )
    analysis_test(
        name = name,
        impl = _test_py3_config_setting_matches_impl,
        target = name + "_subject",
    )

def _test_py3_config_setting_matches_impl(env, target):
    env.expect.that_target(target).attr(
        "selected",
        factory = subjects.str,
    ).equals("py3")

_tests.append(_test_py3_config_setting_matches)

def _test_interpreter_path_constraint_settings(name):
    cases = {
        "py2": _PY2_INTERPRETER_PATH,
        "py3": _PY3_INTERPRETER_PATH,
    }
    test_names = []
    for suffix, label in cases.items():
        case_name = "{}_{}".format(name, suffix)
        analysis_test(
            name = case_name,
            impl = _test_interpreter_path_constraint_settings_impl,
            target = label,
            attrs = {"expected": attr.string(default = label)},
        )
        test_names.append(case_name)
    native.test_suite(name = name, tests = test_names)

def _test_interpreter_path_constraint_settings_impl(env, target):
    env.expect.that_bool(
        platform_common.ConstraintSettingInfo in target,
    ).equals(True)
    env.expect.that_str(str(target.label)).equals(env.ctx.attr.expected)

_tests.append(_test_interpreter_path_constraint_settings)

def python_version_and_constraints_test_suite(name):
    """Registers tests for Python version and interpreter path targets.

    Args:
        name: The name of the test suite.
    """
    test_suite(name = name, tests = _tests)
