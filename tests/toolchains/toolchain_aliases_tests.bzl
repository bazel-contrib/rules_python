"""Tests for the alias targets of the `@python_X_Y_Z` repositories."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private:bzlmod_enabled.bzl", "BZLMOD_ENABLED")  # buildifier: disable=bzl-visibility
load("//tests/support:support.bzl", "CUSTOM_RUNTIME")

# MODULE.bazel registers the custom platform `linux-x86-debug` for this version.
_REPO = "python_3_14_4"

_ALIASES = [
    "files",
    "includes",
    "libpython",
    "pip",
    "py3_runtime",
    "python3",
    "python_headers",
    "python_runtimes",
]

_tests = []

def _define_test(name, *, custom_runtime, expected_platform):
    analysis_test(
        name = name,
        impl = _test_aliases_impl,
        targets = {
            alias: "@{}//:{}".format(_REPO, alias)
            for alias in _ALIASES
        },
        attrs = {
            "expected_repo_suffix": attr.string(),
        },
        attr_values = {
            "expected_repo_suffix": "{}_{}".format(_REPO, expected_platform),
            # The custom runtime is only registered for this platform.
            "target_compatible_with": [
                "@platforms//os:linux",
                "@platforms//cpu:x86_64",
            ],
        },
        config_settings = {
            CUSTOM_RUNTIME: custom_runtime,
        },
    )

def _test_aliases_impl(env, targets):
    expected = env.ctx.attr.expected_repo_suffix
    for alias in _ALIASES:
        repo = getattr(targets, alias).label.repo_name
        env.expect.where(alias = alias, repo = repo).that_bool(
            repo.endswith(expected),
        ).equals(True)

def _test_custom_platform_enabled(name):
    _define_test(
        name,
        custom_runtime = "linux-x86-debug",
        expected_platform = "linux-x86-debug",
    )

_tests.append(_test_custom_platform_enabled)

def _test_custom_platform_disabled(name):
    _define_test(
        name,
        custom_runtime = "",
        expected_platform = "x86_64-unknown-linux-gnu",
    )

_tests.append(_test_custom_platform_disabled)

def toolchain_aliases_test_suite(name):
    test_suite(
        name = name,
        # The custom platform is only registered with bzlmod.
        tests = _tests if BZLMOD_ENABLED else [],
    )
