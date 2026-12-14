"""Tests to check for env construction."""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load(
    "//python/private/pypi:pep508_env.bzl",  # buildifier: disable=bzl-visibility
    "platform_machine_conditions",
    "platform_machine_cpu_select_map",
    "platform_machine_select_map",
    "platform_system_values",
    "sys_platform_values",
    pep508_env = "env",
)

_tests = []

def _test_env_defaults(env):
    got = pep508_env(os = "exotic", arch = "exotic", python_version = "3.1.1")
    env.expect.that_dict(got).contains_exactly({
        "implementation_name": "cpython",
        "implementation_version": "3.1.1",
        "os_name": "posix",
        "platform_machine": "",
        "platform_python_implementation": "CPython",
        "platform_release": "",
        "platform_system": "",
        "platform_version": "0",
        "python_full_version": "3.1.1",
        "python_version": "3.1",
        "sys_platform": "",
    })

_tests.append(_test_env_defaults)

def _test_env_freebsd(env):
    got = pep508_env(os = "freebsd", arch = "arm64", python_version = "3.1.1")
    env.expect.that_dict(got).contains_exactly({
        "implementation_name": "cpython",
        "implementation_version": "3.1.1",
        "os_name": "posix",
        "platform_machine": "arm64",
        "platform_python_implementation": "CPython",
        "platform_release": "",
        "platform_system": "FreeBSD",
        "platform_version": "0",
        "python_full_version": "3.1.1",
        "python_version": "3.1",
        "sys_platform": "freebsd",
    })

_tests.append(_test_env_freebsd)

def _test_env_macos(env):
    got = pep508_env(os = "macos", arch = "arm64", python_version = "3.1.1")
    env.expect.that_dict(got).contains_exactly({
        "implementation_name": "cpython",
        "implementation_version": "3.1.1",
        "os_name": "posix",
        "platform_machine": "arm64",
        "platform_python_implementation": "CPython",
        "platform_release": "",
        "platform_system": "Darwin",
        "platform_version": "0",
        "python_full_version": "3.1.1",
        "python_version": "3.1",
        "sys_platform": "darwin",
    })

_tests.append(_test_env_macos)

def _test_env_platform_machine(env):
    """Test that the value is what Python reports for the OS and the CPU."""
    want = {
        # keep-sorted start
        ("android", "aarch64"): "aarch64",
        ("android", "armv7"): "armv7l",
        ("android", "x86_32"): "i686",
        ("android", "x86_64"): "x86_64",
        ("freebsd", "aarch64"): "arm64",
        ("freebsd", "x86_32"): "i386",
        ("freebsd", "x86_64"): "amd64",
        ("ios", "aarch64"): "arm64",
        ("ios", "x86_64"): "x86_64",
        ("linux", "aarch64"): "aarch64",
        ("linux", "arm"): "armv7l",
        ("linux", "arm64"): "aarch64",
        ("linux", "armv7"): "armv7l",
        ("linux", "i386"): "i686",
        ("linux", "ppc64le"): "ppc64le",
        ("linux", "riscv64"): "riscv64",
        ("linux", "s390x"): "s390x",
        ("linux", "x86_32"): "i686",
        ("linux", "x86_64"): "x86_64",
        ("macos", "arm64"): "arm64",
        ("netbsd", "aarch64"): "evbarm",
        ("netbsd", "x86_32"): "i386",
        ("netbsd", "x86_64"): "amd64",
        ("openbsd", "aarch64"): "arm64",
        ("openbsd", "x86_64"): "amd64",
        ("osx", "aarch64"): "arm64",
        ("osx", "arm64e"): "arm64",
        ("osx", "x86_64"): "x86_64",
        ("tvos", "aarch64"): "arm64",
        ("visionos", "aarch64"): "arm64",
        ("watchos", "aarch64"): "arm64",
        ("windows", "aarch64"): "ARM64",
        ("windows", "arm64"): "ARM64",
        ("windows", "i386"): "x86",
        ("windows", "x86_32"): "x86",
        ("windows", "x86_64"): "AMD64",
        # keep-sorted end
        # No OS, the name of the CPU is used.
        ("", "aarch64"): "aarch64",
        ("", "x86_32"): "x86_32",
    }
    env.expect.that_dict({
        (os, arch): pep508_env(os = os, arch = arch)["platform_machine"]
        for os, arch in want
    }).contains_exactly(want)

_tests.append(_test_env_platform_machine)

def _test_env_platform_machine_override(env):
    """Test that the value that is set by the user is not changed."""
    got = pep508_env(
        env = {"platform_machine": "custom"},
        os = "windows",
        arch = "x86_64",
    )
    env.expect.that_str(got["platform_machine"]).equals("custom")

_tests.append(_test_env_platform_machine_override)

def _test_platform_machine_conditions(env):
    """Test that the `platform_machine` config settings match the env."""
    default = "//conditions:default"
    cpus = sorted([
        cpu
        for cpu in platform_machine_cpu_select_map.values()
        if cpu
    ])

    # `emscripten` is an OS that is not in the table.
    # LINT.IfChange(platform_machine_oses)
    oses = [
        # keep-sorted start
        "android",
        "emscripten",
        "freebsd",
        "ios",
        "linux",
        "netbsd",
        "openbsd",
        "osx",
        "tvos",
        "visionos",
        "watchos",
        "windows",
        # keep-sorted end
    ]
    # LINT.ThenChange(//python/private/pypi/pep508_env.bzl:platform_machine_conditions)

    for os in oses:
        want = {}
        for cpu in cpus:
            value = pep508_env(os = os, arch = cpu)["platform_machine"]
            want.setdefault(value, []).append(cpu)

        got = {}
        for value, conditions in platform_machine_conditions.items():
            os_cpus = conditions.get(os, conditions.get(default, []))
            if os_cpus:
                got[value] = sorted(os_cpus)

        env.expect.where(os = os).that_dict(got).contains_exactly(want)

    # `py_cc_toolchain` uses the name of the CPU.
    expected_cpu_map = {
        str(Label("@platforms//cpu:" + cpu)): cpu
        for cpu in ["aarch64", "armv7", "x86_32", "x86_64"]
    }
    env.expect.that_dict({
        key: platform_machine_cpu_select_map[key]
        for key in expected_cpu_map
    }).contains_exactly(expected_cpu_map)

    # Each value has a target and the default is the empty value.
    env.expect.that_collection(
        platform_machine_select_map.values(),
    ).contains_exactly(
        platform_machine_conditions.keys() + [""],
    )

_tests.append(_test_platform_machine_conditions)

def _test_os_values_are_unique(env):
    """Test that there is one target for each value."""
    for values in [platform_system_values, sys_platform_values]:
        env.expect.that_collection(values.values()).contains_exactly(
            {v: None for v in values.values()}.keys(),
        )

_tests.append(_test_os_values_are_unique)

def env_test_suite(name):  # buildifier: disable=function-docstring
    test_suite(
        name = name,
        basic_tests = _tests,
    )
