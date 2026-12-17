"""Unit tests for toolchains_repo.bzl."""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private:repo_utils.bzl", "repo_utils")  # buildifier: disable=bzl-visibility
load("//python/private:toolchains_repo.bzl", "get_host_impl_repo_name", "host_compatible_python_repo_impl")  # buildifier: disable=bzl-visibility
load("//tests/support/mocks:mocks.bzl", "mocks")

_tests = []

_GNU = "x86_64-unknown-linux-gnu"
_MUSL = "x86_64-unknown-linux-musl"
_ENV_VAR = "RULES_PYTHON_REPO_TOOLCHAIN_3_13_0_LINUX_X86_64"

def _bzlmod_rctx(environ = None):
    return mocks.rctx(
        attr = {
            "arch_names": {"0": "x86_64", "1": "x86_64"},
            "base_name": "python_3_13_host",
            "impl_repo_names": {"0": "python_3_13_" + _GNU, "1": "python_3_13_" + _MUSL},
            "name": "python_3_13_host",
            "os_names": {"0": "linux", "1": "linux"},
            "python_versions": {"0": "3.13.0", "1": "3.13.0"},
        },
        environ = environ,
    )

def _get(rctx, messages):
    return get_host_impl_repo_name(
        rctx = rctx,
        logger = repo_utils.logger(rctx, printer = lambda *a: messages.append(" ".join(a))),
        python_version = "",
        os_name = "linux",
        cpu_name = "x86_64",
        platforms = [_GNU, _MUSL],
    )

def _test_bzlmod_without_preference(env):
    messages = []
    got = _get(_bzlmod_rctx(), messages)
    env.expect.that_str(got).equals("python_3_13_" + _GNU)

_tests.append(_test_bzlmod_without_preference)

def _test_bzlmod_preference(env):
    messages = []
    got = _get(_bzlmod_rctx(environ = {_ENV_VAR: _MUSL}), messages)
    env.expect.that_str(got).equals("python_3_13_" + _MUSL)
    env.expect.that_collection(messages).contains_exactly([])

_tests.append(_test_bzlmod_preference)

def _test_bzlmod_unknown_preference(env):
    messages = []
    _get(_bzlmod_rctx(environ = {_ENV_VAR: "nope"}), messages)
    env.expect.that_int(len(messages)).equals(1)
    env.expect.that_str(messages[0]).contains(_MUSL)

_tests.append(_test_bzlmod_unknown_preference)

def _test_bzlmod_own_runtime_before_fallback(env):
    # The own 3.13.0 runtime and a 3.13.1 fallback both run on the host.
    def rctx(environ = None):
        return mocks.rctx(
            attr = {
                "arch_names": {"0": "x86_64", "1": "x86_64"},
                "base_name": "python_3_13_host",
                "impl_repo_names": {"0": "python_3_13_" + _GNU, "1": "python_3_13_1_" + _GNU},
                "name": "python_3_13_host",
                "os_names": {"0": "linux", "1": "linux"},
                "python_versions": {"0": "3.13.0", "1": "3.13.1"},
            },
            environ = environ,
        )

    def get(rctx):
        return get_host_impl_repo_name(
            rctx = rctx,
            logger = repo_utils.logger(rctx, printer = lambda *_: None),
            python_version = "",
            os_name = "linux",
            cpu_name = "x86_64",
            platforms = [_GNU, "0_" + _GNU],
        )

    env.expect.that_str(get(rctx())).equals("python_3_13_" + _GNU)
    env.expect.that_str(get(rctx(environ = {_ENV_VAR: _GNU}))).equals("python_3_13_" + _GNU)
    env.expect.that_str(get(rctx(environ = {_ENV_VAR: "0_" + _GNU}))).equals("python_3_13_1_" + _GNU)

_tests.append(_test_bzlmod_own_runtime_before_fallback)

def _test_bzlmod_no_host_runtime(env):
    rctx = mocks.rctx(
        attr = {
            "arch_names": {"0": "x86_64", "1": "aarch64"},
            "base_name": "python_3_9_host",
            "impl_repo_names": {"0": "python_3_9_" + _GNU, "1": "python_3_9_10_aarch64-pc-windows-msvc"},
            "name": "rules_python++python+python_3_9_host",
            "os_names": {"0": "linux", "1": "windows"},
            "platforms": [_GNU, "0_aarch64-pc-windows-msvc"],
            "python_version": "",
            "python_versions": {"0": "3.9.25", "1": "3.9.10"},
            "_rules_python_workspace": Label("//:WORKSPACE"),
        },
        os_name = "mac os x",
        arch_name = "aarch64",
    )

    # Fetching the repo works; only using its interpreter fails.
    host_compatible_python_repo_impl(rctx)

    build = rctx.mock_files["BUILD.bazel"]
    env.expect.that_str(build).contains("host_python_unavailable(\n    name = \"python\",")
    env.expect.that_str(build).contains(repr(
        "There is no Python 3.9.25 runtime for the host ('osx', 'aarch64') " +
        "in 'python_3_9_host', so its interpreter can't be used on this " +
        "host. Use a Python version that has a runtime for this host, or " +
        "set `python_interpreter_target` to an interpreter that runs on " +
        "it. The loaded platforms are: " +
        "[\"x86_64-unknown-linux-gnu\", \"0_aarch64-pc-windows-msvc\"]",
    ))

    # The pypi repo rules fail with the message in this file, and other repo
    # rules that run the interpreter get it on stderr.
    env.expect.that_str(rctx.mock_files["NO_HOST_RUNTIME.txt"]).contains(
        "There is no Python 3.9.25 runtime for the host ('osx', 'aarch64')",
    )
    env.expect.that_str(rctx.mock_files["python"]).contains(
        "There is no Python 3.9.25 runtime for the host ('\\''osx'\\'', '\\''aarch64'\\'')",
    )

_tests.append(_test_bzlmod_no_host_runtime)

def toolchains_repo_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
