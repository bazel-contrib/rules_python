"""Tests for the deprecation helpers."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", rt_util = "util")
load("//python/private:deprecation.bzl", "with_deprecation")  # buildifier: disable=bzl-visibility

_tests = []
_basic_tests = []

def _warn_impl(ctx):
    with_deprecation.warn(
        "WARNING: Target {} is deprecated.".format(ctx.label),
        fail_on_deprecation = ctx.attr.fail_on_deprecation,
        is_root = True,
    )
    return []

_warn = rule(
    implementation = _warn_impl,
    attrs = {
        "fail_on_deprecation": attr.bool(),
    },
)

def _test_warn_fails_on_deprecation(name):
    rt_util.helper_target(
        _warn,
        name = name + "_subject",
        fail_on_deprecation = True,
    )
    analysis_test(
        name = name,
        impl = _test_warn_fails_on_deprecation_impl,
        target = name + "_subject",
        expect_failure = True,
    )

def _test_warn_fails_on_deprecation_impl(env, target):
    env.expect.that_target(target).failures().contains_predicate(
        matching.str_matches(
            "*_subject is deprecated.*RULES_PYTHON_FAIL_ON_DEPRECATION=1*",
        ),
    )

_tests.append(_test_warn_fails_on_deprecation)

def _test_should_fail_only_for_the_root_module(env):
    for is_root, fail_on_deprecation, want in [
        (True, True, True),
        (False, True, False),
        (True, False, False),
        (False, False, False),
    ]:
        got = with_deprecation.should_fail(
            is_root = is_root,
            fail_on_deprecation = fail_on_deprecation,
        )
        env.expect.where(
            is_root = is_root,
            fail_on_deprecation = fail_on_deprecation,
        ).that_bool(got).equals(want)

_basic_tests.append(_test_should_fail_only_for_the_root_module)

def deprecation_test_suite(name):
    test_suite(name = name, basic_tests = _basic_tests, tests = _tests)
