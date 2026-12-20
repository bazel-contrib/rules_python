"""The analysis tests of the cache key of `bench_metrics`."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load(":bench.bzl", "bench_metrics")

_tests = []

def _test_hermetic_env(name):
    bench_metrics(
        name = name + "_subject",
        # A stub, so that the test does not fetch bazelisk.
        bazelisk = "bazelisk_stub.sh",
        fixture = "dev",
        tags = ["manual"],
        uv_lock = "//dev:uv.lock",
    )
    analysis_test(
        name = name,
        impl = _test_hermetic_env_impl,
        target = name + "_subject",
    )

_tests.append(_test_hermetic_env)

def _test_hermetic_env_impl(env, target):
    action = env.expect.that_target(target).action_named("BenchMetrics")

    # The shell environment, e.g. `PATH`, is not a part of the cache key.
    action.env().contains_exactly({"PATH": "/usr/bin:/bin"})

    # The nested Bazel is a declared input instead of the `bazel` of `PATH`.
    action.inputs().contains_predicate(
        matching.file_basename_equals("bazelisk_stub.sh"),
    )

def bench_test_suite(name):
    test_suite(name = name, tests = _tests)
