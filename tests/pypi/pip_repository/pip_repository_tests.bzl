""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private/pypi:parse_requirements.bzl", "host_platform")  # buildifier: disable=bzl-visibility
load(
    "//python/private/pypi:pip_repository.bzl",  # buildifier: disable=bzl-visibility
    "PIP_PARSE_PLATFORMS",
    "host_env",
)
load("//python/private/pypi:requirements_files_by_platform.bzl", "requirements_files_by_platform")  # buildifier: disable=bzl-visibility

_tests = []

def _test_lock_file_covers_windows_arm64(env):
    """Verify that a `pip_parse` lock file is used on Windows ARM64 hosts."""

    # The values that Bazel reports on a Windows ARM64 host.
    host = host_platform(struct(
        os = struct(name = "windows 11", arch = "aarch64"),
    ))
    got = requirements_files_by_platform(
        requirements_lock = "requirements_lock",
        platforms = PIP_PARSE_PLATFORMS,
    )
    env.expect.that_collection(got["requirements_lock"]).contains(host)

_tests.append(_test_lock_file_covers_windows_arm64)

def _test_windows_lock_file_covers_windows_arm64(env):
    """Verify that `requirements_windows` is used on Windows ARM64 hosts."""
    got = requirements_files_by_platform(
        requirements_lock = "requirements_lock",
        requirements_windows = "requirements_windows",
        platforms = PIP_PARSE_PLATFORMS,
    )
    env.expect.that_collection(got["requirements_windows"]).contains_exactly([
        "windows_aarch64",
        "windows_x86_64",
    ])

_tests.append(_test_windows_lock_file_covers_windows_arm64)

def _test_host_env(env):
    """Verify that the env has what Python reports on the host."""

    # The keys are the values that Bazel reports for the host.
    got = {}
    for os_name, arch in [
        # keep-sorted start
        ("freebsd", "amd64"),
        ("linux", "aarch64"),
        ("linux", "amd64"),
        ("linux", "arm"),
        ("linux", "i386"),
        ("mac os x", "aarch64"),
        ("mac os x", "x86_64"),
        ("windows 11", "aarch64"),
        ("windows 11", "amd64"),
        ("windows server 2022", "x86"),
        # keep-sorted end
    ]:
        host = host_env(
            struct(os = struct(name = os_name, arch = arch)),
            python_version = "3.11.1",
        )
        got[(os_name, arch)] = (
            host["platform_machine"],
            host["sys_platform"],
            host["platform_system"],
            host["os_name"],
        )

    env.expect.that_dict(got).contains_exactly({
        # keep-sorted start
        ("freebsd", "amd64"): ("amd64", "freebsd", "FreeBSD", "posix"),
        ("linux", "aarch64"): ("aarch64", "linux", "Linux", "posix"),
        ("linux", "amd64"): ("x86_64", "linux", "Linux", "posix"),
        ("linux", "arm"): ("armv7l", "linux", "Linux", "posix"),
        ("linux", "i386"): ("i686", "linux", "Linux", "posix"),
        ("mac os x", "aarch64"): ("arm64", "darwin", "Darwin", "posix"),
        ("mac os x", "x86_64"): ("x86_64", "darwin", "Darwin", "posix"),
        ("windows 11", "aarch64"): ("ARM64", "win32", "Windows", "nt"),
        ("windows 11", "amd64"): ("AMD64", "win32", "Windows", "nt"),
        ("windows server 2022", "x86"): ("x86", "win32", "Windows", "nt"),
        # keep-sorted end
    })

_tests.append(_test_host_env)

def pip_repository_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
