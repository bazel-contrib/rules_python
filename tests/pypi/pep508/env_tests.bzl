"""Tests to check for env construction."""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load(
    "//python/private/pypi:pep508_env.bzl",  # buildifier: disable=bzl-visibility
    "cpu_select_map",
    "os_select_map",
    "platform_env",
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

def _test_select_maps(env):
    """Test that the select maps return the names of the constraint values."""
    env.expect.that_dict(os_select_map).contains_at_least({
        str(Label("@platforms//os:linux")): "linux",
        str(Label("@platforms//os:netbsd")): "netbsd",
        str(Label("@platforms//os:osx")): "osx",
        str(Label("@platforms//os:windows")): "windows",
        "//conditions:default": "",
    })
    env.expect.that_dict(cpu_select_map).contains_at_least({
        str(Label("@platforms//cpu:aarch64")): "aarch64",
        str(Label("@platforms//cpu:x86_32")): "x86_32",
        str(Label("@platforms//cpu:x86_64")): "x86_64",
        "//conditions:default": "",
    })

_tests.append(_test_select_maps)

def _test_platform_env(env):
    """Test the values that the analysis phase gets from the OS and the CPU."""
    env.expect.that_dict(
        platform_env(os = "windows", cpu = "x86_64"),
    ).contains_exactly({
        "os_name": "nt",
        "platform_machine": "AMD64",
        "platform_system": "Windows",
        "sys_platform": "win32",
    })
    env.expect.that_dict(
        platform_env(os = "osx", cpu = "aarch64"),
    ).contains_exactly({
        "os_name": "posix",
        "platform_machine": "arm64",
        "platform_system": "Darwin",
        "sys_platform": "darwin",
    })

    # The `//conditions:default` values of the select maps.
    env.expect.that_dict(platform_env(os = "", cpu = "")).contains_exactly({
        "os_name": "posix",
        "platform_machine": "",
        "platform_system": "",
        "sys_platform": "",
    })

_tests.append(_test_platform_env)

def env_test_suite(name):  # buildifier: disable=function-docstring
    test_suite(
        name = name,
        basic_tests = _tests,
    )
