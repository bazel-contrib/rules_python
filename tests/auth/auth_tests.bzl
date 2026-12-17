"""Tests for auth.bzl."""

load("@bazel_skylib//lib:types.bzl", "types")
load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private:auth.bzl", "get_auth")  # buildifier: disable=bzl-visibility

_tests = []

def _mock_ctx():
    """Return a minimal repository/module context with no netrc environment.

    Returns:
        struct: Minimal mock context so no netrc file is read.
    """
    return struct(
        # struct: Mock OS metadata with an empty environment.
        os = struct(
            # str: Simulated operating system name.
            name = "linux",
            # dict[str, str]: Environment variables (no NETRC or HOME).
            environ = {},
        ),
        # callable: Environment lookup returning the default value.
        getenv = lambda _key, default = None: default,
    )

def _test_auth_patterns_default_is_a_dict(env):
    got = []

    def use_netrc(_netrc, _urls, patterns):
        got.append(patterns)
        return {}

    get_auth(
        _mock_ctx(),
        ["https://example.org/file.tar.gz"],
        # Matches dist_manifest callers, which omit auth_patterns when empty.
        ctx_attr = struct(),
        _use_netrc = use_netrc,
    )

    env.expect.that_collection(got).has_size(1)
    env.expect.that_bool(types.is_dict(got[0])).equals(True)
    env.expect.that_dict(got[0]).contains_exactly({})

_tests.append(_test_auth_patterns_default_is_a_dict)

def _test_auth_patterns_are_passed(env):
    got = []
    patterns = {"example.org": "Bearer <password>"}

    def use_netrc(_netrc, _urls, auth_patterns):
        got.append(auth_patterns)
        return {}

    get_auth(
        _mock_ctx(),
        ["https://example.org/file.tar.gz"],
        ctx_attr = struct(auth_patterns = patterns),
        _use_netrc = use_netrc,
    )

    env.expect.that_dict(got[0]).contains_exactly(patterns)

_tests.append(_test_auth_patterns_are_passed)

def _test_auth_patterns_must_be_a_dict(env):
    cases = [
        (
            ["example.org"],
            "'auth_patterns' must be a dict, got list: [\"example.org\"]",
        ),
        ("", "'auth_patterns' must be a dict, got string: \"\""),
        ([], "'auth_patterns' must be a dict, got list: []"),
        (None, "'auth_patterns' must be a dict, got NoneType: None"),
    ]
    for bad_value, expected_error in cases:
        failures = []
        got = get_auth(
            _mock_ctx(),
            ["https://example.org/file.tar.gz"],
            ctx_attr = struct(auth_patterns = bad_value),
            _use_netrc = lambda *_: fail("use_netrc must not be called"),
            _fail = failures.append,
        )

        env.expect.that_bool(got == None).equals(True)
        env.expect.that_collection(failures).contains_exactly([expected_error])

_tests.append(_test_auth_patterns_must_be_a_dict)

def auth_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
