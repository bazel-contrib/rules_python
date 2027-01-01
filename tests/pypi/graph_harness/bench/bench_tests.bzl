"""The analysis tests of the cache key of `bench_metrics`."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load(":bench.bzl", "bench_metrics", "bench_wheels")

_tests = []

def _test_hermetic_env(name):
    bench_metrics(
        name = name + "_subject",
        # A stub, so that the test does not fetch bazelisk.
        bazelisk = "bazelisk_stub.sh",
        fixture = "dev",
        tags = ["manual"],
        uv_lock = "//dev:uv.lock",
        wheels = name + "_wheels",
    )
    bench_wheels(
        name = name + "_wheels",
        tags = ["manual"],
        uv_lock = "//dev:uv.lock",
    )
    analysis_test(
        name = name,
        impl = _test_hermetic_env_impl,
        target = name + "_subject",
        # The build may set the variables of `_test_cache_env`.
        config_settings = {
            "//command_line_option:action_env": [],
        },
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

    # The dummy wheels are built by a cached action of the outer Bazel.
    action.inputs().contains_predicate(
        matching.file_basename_equals("test_hermetic_env_wheels"),
    )

def _test_wheels(name):
    bench_wheels(
        name = name + "_subject",
        tags = ["manual"],
        uv_lock = "//dev:uv.lock",
    )
    analysis_test(
        name = name,
        impl = _test_wheels_impl,
        target = name + "_subject",
    )

_tests.append(_test_wheels)

def _test_wheels_impl(env, target):
    action = env.expect.that_target(target).action_named("BenchWheels")

    # Only the uv.lock file and the tools are the cache key of the wheels.
    action.inputs().contains_predicate(
        matching.file_basename_equals("uv.lock"),
    )

    # The zipper is `zipper.exe` on Windows, and its directory depends on
    # whether it is prebuilt.
    action.inputs().contains_predicate(
        matching.file_basename_contains("zipper"),
    )
    env.expect.that_target(target).default_outputs().contains_exactly([
        "{package}/{name}",
    ])

def _test_cache_env(name):
    bench_metrics(
        name = name + "_subject",
        # A stub, so that the test does not fetch bazelisk.
        bazelisk = "bazelisk_stub.sh",
        fixture = "dev",
        tags = ["manual"],
        uv_lock = "//dev:uv.lock",
        wheels = name + "_wheels",
    )
    bench_wheels(
        name = name + "_wheels",
        tags = ["manual"],
        uv_lock = "//dev:uv.lock",
    )
    analysis_test(
        name = name,
        impl = _test_cache_env_impl,
        target = name + "_subject",
        config_settings = {
            "//command_line_option:action_env": [
                "BAZELISK_HOME=/bazelisk",
                "OTHER=other",
                "XDG_CACHE_HOME=/xdg",
            ],
        },
    )

_tests.append(_test_cache_env)

def _test_cache_env_impl(env, target):
    action = env.expect.that_target(target).action_named("BenchMetrics")

    # Only the variables of the caches that the nested Bazel shares, see
    # collect.py.
    action.env().contains_exactly({
        "BAZELISK_HOME": "/bazelisk",
        "PATH": "/usr/bin:/bin",
        "XDG_CACHE_HOME": "/xdg",
    })

def _test_python_versions(name):
    bench_metrics(
        name = name + "_subject",
        # A stub, so that the test does not fetch bazelisk.
        bazelisk = "bazelisk_stub.sh",
        fixture = "dev",
        python_versions = [
            "3.13",
            "3.14",
        ],
        tags = ["manual"],
        uv_lock = "//dev:uv.lock",
        wheels = name + "_wheels",
    )
    bench_wheels(
        name = name + "_wheels",
        tags = ["manual"],
        uv_lock = "//dev:uv.lock",
    )
    analysis_test(
        name = name,
        impl = _test_python_versions_impl,
        target = name + "_subject",
    )

_tests.append(_test_python_versions)

def _test_python_versions_impl(env, target):
    action = env.expect.that_target(target).action_named("BenchMetrics")
    action.argv().contains_at_least([
        "--python-version=3.13",
        "--python-version=3.14",
    ]).in_order()

def bench_test_suite(name):
    test_suite(name = name, tests = _tests)
