"""Unit tests for toolchains_repo.bzl."""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private:repo_utils.bzl", "repo_utils")  # buildifier: disable=bzl-visibility
load("//python/private:toolchains_repo.bzl", "get_host_impl_repo_name")  # buildifier: disable=bzl-visibility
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

def toolchains_repo_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
