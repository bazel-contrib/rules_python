"""Tests for the `pypi_default_extras` flag."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python:py_binary.bzl", "py_binary")
load("//python:py_library.bzl", "py_library")
load("//python/private:common_labels.bzl", "labels")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:pkg_aliases.bzl", "DEFAULT_EXTRAS_NONE")  # buildifier: disable=bzl-visibility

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
        # The test checks the default under any global value of the flag.
        config_settings = {labels.PYPI_DEFAULT_EXTRAS: "locked"},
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
        config_settings = {labels.PYPI_DEFAULT_EXTRAS: "none"},
    )

def _test_none_impl(env, target):
    # The target is the package without extras.
    env.expect.that_target(target).label().equals(
        Label("//tests/pypi/default_extras:test_none_[]"),
    )

_tests.append(_test_none)

def _test_config_settings_of_a_binary(name):
    _subject(name)
    py_binary(
        name = name + "_bin",
        srcs = ["bin.py"],
        main = "bin.py",
        # The flag can be set for a single binary, like in the docs.
        config_settings = {labels.PYPI_DEFAULT_EXTRAS: "none"},
        deps = [name + "_pkg"],
    )
    analysis_test(
        name = name,
        impl = _test_config_settings_of_a_binary_impl,
        target = name + "_bin",
    )

def _test_config_settings_of_a_binary_impl(env, target):
    env.expect.that_target(target).label().equals(
        Label("//tests/pypi/default_extras:test_config_settings_of_a_binary_bin"),
    )

_tests.append(_test_config_settings_of_a_binary)

def default_extras_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, tests = _tests)
