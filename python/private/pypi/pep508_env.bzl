# Copyright 2025 The Bazel Authors. All rights reserved.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

"""This module is for implementing PEP508 environment definition.
"""

load("@pypackaging.bzl", "pypackaging")

_DEFAULT = "//conditions:default"

# Here we store the aliases in the platform so that the users can specify any valid target in
# there.
_cpu_aliases = {
    "arm": "aarch32",
    "arm64": "aarch64",
}
_os_aliases = {
    "macos": "osx",
}

# See https://stackoverflow.com/a/45125525
# NOTE: There are many cpus, and unfortunately, the value isn't directly
# accessible to Starlark. Using CcToolchain.cpu might work, though.
# Some targets are aliases and are omitted below as their value is implied
# by the target they resolve to.
#
# The keys are the `@platforms//cpu` names and the values are what is used for
# `platform_machine` if there is no OS specific value below.
_platform_machine_values = {
    # keep-sorted start
    "aarch32": "aarch32",
    "aarch64": "aarch64",
    # @platforms//cpu:arm is an alias for @platforms//cpu:aarch32
    # @platforms//cpu:arm64 is an alias for @platforms//cpu:aarch64
    "arm64_32": "arm64_32",
    "arm64e": "arm64e",
    "armv6-m": "armv6-m",
    "armv7": "armv7",
    "armv7-m": "armv7-m",
    "armv7e-m": "armv7e-m",
    "armv7e-mf": "armv7e-mf",
    "armv7k": "armv7k",
    "armv8-m": "armv8-m",
    "cortex-r52": "cortex-r52",
    "cortex-r82": "cortex-r82",
    "i386": "i386",
    "mips64": "mips64",
    "ppc": "ppc",
    "ppc32": "ppc32",
    "ppc64le": "ppc64le",
    "riscv32": "riscv32",
    "riscv64": "riscv64",
    "s390x": "s390x",
    "wasm32": "wasm32",
    "wasm64": "wasm64",
    "x86_32": "x86_32",
    "x86_64": "x86_64",
    # keep-sorted end
}

# The names of the `@platforms//cpu` constraint values.
#
# The labels are absolute, because `py_cc_toolchain` uses the map in the
# repositories of the toolchains.
cpu_select_map = {
    str(Label("@platforms//cpu:" + cpu)): cpu
    for cpu in _platform_machine_values
} | {
    _DEFAULT: "",
}

# `platform.machine()` does not return the same value for the same hardware
# on all of the OSes and the markers of the packages rely on the difference,
# e.g. `platform_machine == 'aarch64'` is false on macOS.
#
# The keys are the `@platforms//os` names and the `@platforms//cpu` names.

# Apple silicon is `arm64`, the same as `uv` has for macOS and iOS.
_APPLE_PLATFORM_MACHINE = {
    # keep-sorted start
    "aarch64": "arm64",
    "arm64e": "arm64",
    # keep-sorted end
}

# The BSDs name the machines differently, `platform.machine()` is
# `uname -m`, see https://www.freebsd.org/platforms/ and
# https://www.openbsd.org/plat.html
_BSD_PLATFORM_MACHINE = {
    # keep-sorted start
    "aarch64": "arm64",
    "x86_32": "i386",
    "x86_64": "amd64",
    # keep-sorted end
}

# The 32-bit Linux values are the values of `uname -m` that are used in the
# platform tags of the wheels, see
# https://peps.python.org/pep-0599/#the-manylinux2014-policy
_LINUX_32_BIT_PLATFORM_MACHINE = {
    # keep-sorted start
    "aarch32": "armv7l",
    "armv7": "armv7l",
    "i386": "i686",
    "x86_32": "i686",
    # keep-sorted end
}

_platform_machine_os_values = {
    # keep-sorted start block=yes
    # Android has the Linux kernel and the same `uname -m` values, the 64-bit
    # ones are the same as what `uv` uses for its Android targets (see below)
    # and PEP 738 lists the ABIs: https://peps.python.org/pep-0738/
    "android": _LINUX_32_BIT_PLATFORM_MACHINE,
    "freebsd": _BSD_PLATFORM_MACHINE,
    "ios": _APPLE_PLATFORM_MACHINE,
    # The values for 64-bit Linux, macOS, iOS and Windows are the same as
    # what `uv` uses for its `--python-platform` targets:
    # https://github.com/astral-sh/uv/blob/02f0d85f2358964a18114c08cb2260cc06684c43/crates/uv-configuration/src/target_triple.rs#L1304
    # `uv` has no 32-bit Linux targets.
    "linux": _LINUX_32_BIT_PLATFORM_MACHINE,
    # `uname -m` is the name of the NetBSD port (`MACHINE`), e.g. `amd64`, and
    # `uname -p` is the CPU (`MACHINE_ARCH`), e.g. `x86_64`, see
    # https://www.netbsd.org/ports/ and the `-m evbarm -a aarch64` example in
    # https://www.netbsd.org/docs/guide/en/chap-build.html
    "netbsd": {
        "aarch64": "evbarm",
        "x86_32": "i386",
        "x86_64": "amd64",
    },
    "openbsd": _BSD_PLATFORM_MACHINE,
    "osx": _APPLE_PLATFORM_MACHINE,
    "tvos": _APPLE_PLATFORM_MACHINE,
    "visionos": _APPLE_PLATFORM_MACHINE,
    "watchos": _APPLE_PLATFORM_MACHINE,
    "windows": {
        "aarch64": "ARM64",
        # Python reports `x86` for all of the 32-bit x86 CPUs.
        "i386": "x86",
        "x86_32": "x86",
        "x86_64": "AMD64",
    },
    # keep-sorted end
}

# Platform system returns results from the `uname` call.
_platform_system_values = {
    # See https://peps.python.org/pep-0738/#platform
    "android": "Android",
    "freebsd": "FreeBSD",
    # See https://peps.python.org/pep-0730/#platform
    # NOTE: Per Pep 730, "iPadOS" is also an acceptable value
    "ios": "iOS",
    "linux": "Linux",
    "netbsd": "NetBSD",
    "openbsd": "OpenBSD",
    "osx": "Darwin",  # NOTE: macos is an alias to osx, we handle it through _os_aliases
    "windows": "Windows",
}

# The copy of SO [answer](https://stackoverflow.com/a/13874620) containing
# all of the platforms:
# ┍━━━━━━━━━━━━━━━━━━━━━┯━━━━━━━━━━━━━━━━━━━━━┑
# │ System              │ Value               │
# ┝━━━━━━━━━━━━━━━━━━━━━┿━━━━━━━━━━━━━━━━━━━━━┥
# │ Linux               │ linux or linux2 (*) │
# │ Windows             │ win32               │
# │ Windows/Cygwin      │ cygwin              │
# │ Windows/MSYS2       │ msys                │
# │ Mac OS X            │ darwin              │
# │ OS/2                │ os2                 │
# │ OS/2 EMX            │ os2emx              │
# │ RiscOS              │ riscos              │
# │ AtheOS              │ atheos              │
# │ FreeBSD 7           │ freebsd7            │
# │ FreeBSD 8           │ freebsd8            │
# │ FreeBSD N           │ freebsdN            │
# │ OpenBSD 6           │ openbsd6            │
# │ AIX                 │ aix (**)            │
# ┕━━━━━━━━━━━━━━━━━━━━━┷━━━━━━━━━━━━━━━━━━━━━┙
#
# (*) Prior to Python 3.3, the value for any Linux version is always linux2; after, it is linux.
# (**) Prior Python 3.8 could also be aix5 or aix7; use sys.platform.startswith()
#
# We are using only the subset that we actually support.
_sys_platform_values = {
    # These values are decided by the sys.platform docs.
    "android": "android",
    "emscripten": "emscripten",
    # NOTE: The below values are approximations. The sys.platform() docs
    # don't have documented values for these OSes. Per docs, the
    # sys.platform() value reflects the OS at the time Python was *built*
    # instead of the runtime (target) OS value.
    "freebsd": "freebsd",
    "ios": "ios",
    "linux": "linux",
    "openbsd": "openbsd",
    "osx": "darwin",  # NOTE: macos is an alias to osx, we handle it through _os_aliases
    "wasi": "wasi",
    "windows": "win32",
}

sys_platform_select_map = {
    # These values are decided by the sys.platform docs.
    "@platforms//os:{}".format(bazel_os): py_platform
    for bazel_os, py_platform in _sys_platform_values.items()
} | {
    # For lack of a better option, use empty string. No standard doc/spec
    # about sys_platform value.
    _DEFAULT: "",
}

# The "java" value is documented, but with Jython defunct,
# shouldn't occur in practice.
# The os.name value is technically a property of the runtime, not the
# targetted runtime OS, but the distinction shouldn't matter if
# things are properly configured.
os_name_select_map = {
    "@platforms//os:windows": "nt",
    _DEFAULT: "posix",
}

# The names of the `@platforms//os` constraint values that the env has values
# for.
os_select_map = {
    str(Label("@platforms//os:" + os)): os
    for os in (
        _platform_machine_os_values.keys() +
        _platform_system_values.keys() +
        _sys_platform_values.keys()
    )
} | {
    _DEFAULT: "",
}

def platform_machine(*, os, cpu):
    """Return the `platform_machine` value that Python reports.

    Args:
        os: {type}`str` the `@platforms//os` name, may be empty.
        cpu: {type}`str` the `@platforms//cpu` name.

    Returns:
        {type}`str` the value or an empty string if it cannot be determined:
        https://docs.python.org/3/library/platform.html#platform.machine
    """
    os_values = _platform_machine_os_values.get(os, {})
    return os_values.get(cpu, _platform_machine_values.get(cpu, ""))

def platform_env(*, os, cpu):
    """Return the markers that depend on the target OS and CPU.

    This is the single place where the `@platforms` names are mapped to the
    marker values, for both the repository and the analysis phase.

    Args:
        os: {type}`str` the `@platforms//os` name, may be empty.
        cpu: {type}`str` the `@platforms//cpu` name, may be empty.

    Returns:
        {type}`dict[str, str]` the `os_name`, `platform_machine`,
        `platform_system` and `sys_platform` values, where the values that
        cannot be determined are empty, except for `os_name`, which is `posix`.
    """
    return {
        "os_name": os_name_select_map.get(
            "@platforms//os:" + os,
            os_name_select_map[_DEFAULT],
        ),
        "platform_machine": platform_machine(os = os, cpu = cpu),
        # The value is empty string if it cannot be determined:
        # https://docs.python.org/3/library/platform.html#platform.system
        "platform_system": _platform_system_values.get(os, ""),
        # For lack of a better option, use empty string. No standard doc/spec
        # about sys_platform value.
        "sys_platform": _sys_platform_values.get(os, ""),
    }

def env(*, env = None, os, arch, python_version = "", extra = None):
    """Return an env target platform

    NOTE: This is for use during the loading phase. For the analysis phase,
    `env_marker_setting()` constructs the env dict.

    Args:
        env: {type}`str` the environment.
        os: {type}`str` the OS name.
        arch: {type}`str` the CPU name.
        python_version: {type}`str` the full python version.
        extra: {type}`str` the extra value to be added into the env.

    Returns:
        A dict that can be used as `env` in the marker evaluation.
    """
    env = dict(env or {})
    if extra != None:
        env["extra"] = extra

    if python_version:
        v = pypackaging.version.parse(python_version)
        major = v.release[0]
        minor = v.release[1]
        micro = v.release[2] if len(v.release) > 2 else 0
        env = env | {
            "implementation_version": "{}.{}.{}".format(major, minor, micro),
            "python_full_version": "{}.{}.{}".format(major, minor, micro),
            "python_version": "{}.{}".format(major, minor),
        }

    os = _os_aliases.get(os, os)
    arch = _cpu_aliases.get(arch, arch)
    values = platform_env(os = os, cpu = arch)
    if os:
        for key in ["os_name", "platform_system", "sys_platform"]:
            env.setdefault(key, values[key])

    if arch:
        env.setdefault("platform_machine", values["platform_machine"])

    set_missing_env_defaults(env)

    return env

def set_missing_env_defaults(env):
    """Sets defaults based on existing values.

    Args:
        env: dict; NOTE: modified in-place
    """
    if "implementation_name" not in env:
        # Use cpython as the default because it's likely the correct value.
        env["implementation_name"] = "cpython"
    if "platform_python_implementation" not in env:
        # The `platform_python_implementation` marker value is supposed to come
        # from `platform.python_implementation()`, however, PEP 421 introduced
        # `sys.implementation.name` and the `implementation_name` env marker to
        # replace it. Per the platform.python_implementation docs, there's now
        # essentially just two possible "registered" values: CPython or PyPy.
        # Rather than add a field to the toolchain, we just special case the value
        # from `sys.implementation.name` to handle the two documented values.
        platform_python_impl = env["implementation_name"]
        if platform_python_impl == "cpython":
            platform_python_impl = "CPython"
        elif platform_python_impl == "pypy":
            platform_python_impl = "PyPy"
        env["platform_python_implementation"] = platform_python_impl
    if "platform_release" not in env:
        env["platform_release"] = ""
    if "platform_version" not in env:
        env["platform_version"] = "0"
