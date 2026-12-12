"""Tests for the `pypi_default_extras` flag."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python:py_library.bzl", "py_library")
load("//python/private/pypi:pkg_aliases.bzl", "DEFAULT_EXTRAS_NONE")  # buildifier: disable=bzl-visibility

_FLAG = str(Label("//python/config_settings:pypi_default_extras"))

_tests = []

def _subject(name):
    """Create the `pkg` target of a hub like `pkg_aliases` does."""
    py_library(
        name = name + "_[]",
    )
    py_library(
        name = name + "_[extra]",
        deps = [name + "_[]"],
    )
    py_library(
        name = name + "_pkg_locked",
        deps = [name + "_[extra]"],
    )
    native.alias(
        name = name + "_pkg",
        actual = select({
            DEFAULT_EXTRAS_NONE: name + "_[]",
            "//conditions:default": name + "_pkg_locked",
        }),
    )

def _test_default(name):
    _subject(name)
    analysis_test(
        name = name,
        impl = _test_default_impl,
        target = name + "_pkg",
    )

def _test_default_impl(env, target):
    env.expect.that_target(target).label().equals(
        Label("//tests/pypi/default_extras:test_default_pkg_locked"),
    )

_tests.append(_test_default)

def _test_none(name):
    _subject(name)
    analysis_test(
        name = name,
        impl = _test_none_impl,
        target = name + "_pkg",
        config_settings = {_FLAG: "none"},
    )

def _test_none_impl(env, target):
    # The target is the package without extras.
    env.expect.that_target(target).label().equals(
        Label("//tests/pypi/default_extras:test_none_[]"),
    )

_tests.append(_test_none)

def default_extras_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, tests = _tests)
