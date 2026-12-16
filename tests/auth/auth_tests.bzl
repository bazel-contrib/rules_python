"""Tests for auth.bzl."""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private:auth.bzl", "get_auth")  # buildifier: disable=bzl-visibility

_tests = []

def _mock_ctx():
    # No netrc attribute, no NETRC and no HOME, so no netrc file is read.
    return struct(
        os = struct(name = "linux", environ = {}),
        getenv = lambda key, default = None: default,
    )

def _test_auth_patterns_default_is_a_dict(env):
    got = []

    def use_netrc(_netrc, _urls, patterns):
        got.append(patterns)
        return {}

    get_auth(
        _mock_ctx(),
        ["https://example.org/file.tar.gz"],
        # Like the uv extension, which has no `auth_patterns` attribute.
        ctx_attr = struct(),
        _use_netrc = use_netrc,
    )

    env.expect.that_collection(got).has_size(1)
    env.expect.that_str(type(got[0])).equals("dict")

_tests.append(_test_auth_patterns_default_is_a_dict)

def _test_auth_patterns_are_passed(env):
    got = []

    def use_netrc(_netrc, _urls, patterns):
        got.append(patterns)
        return {}

    get_auth(
        _mock_ctx(),
        ["https://example.org/file.tar.gz"],
        ctx_attr = struct(auth_patterns = {"example.org": "Bearer <password>"}),
        _use_netrc = use_netrc,
    )

    env.expect.that_dict(got[0]).contains_exactly({"example.org": "Bearer <password>"})

_tests.append(_test_auth_patterns_are_passed)

def _test_auth_patterns_must_be_a_dict(env):
    failures = []

    got = get_auth(
        _mock_ctx(),
        ["https://example.org/file.tar.gz"],
        ctx_attr = struct(auth_patterns = ["example.org"]),
        _use_netrc = lambda *_: fail("use_netrc must not be called"),
        _fail = failures.append,
    )

    env.expect.that_dict(got).contains_exactly({})
    env.expect.that_collection(failures).contains_exactly([
        "'auth_patterns' must be a dict, got list: [\"example.org\"]",
    ])

_tests.append(_test_auth_patterns_must_be_a_dict)

def auth_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
