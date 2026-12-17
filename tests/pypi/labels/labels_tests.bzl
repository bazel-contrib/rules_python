"""Tests for the label helpers."""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load(
    "//python/private/pypi:labels.bzl",
    "extra_label",
    "group_member",
)  # buildifier: disable=bzl-visibility

_tests = []

def _test_extra_label(env):
    env.expect.that_str(extra_label("foo")).equals("[foo]")

    # The base package without any extras
    env.expect.that_str(extra_label("")).equals("[]")

_tests.append(_test_extra_label)

def _test_group_member(env):
    for spec, want in {
        "Foo": "foo",
        "Foo [ Bar ]": "foo[bar]",
        "Foo.Bar[A-b]": "foo_bar[a_b]",
        "foo[]": "foo",
        "foo[bar]": "foo[bar]",
    }.items():
        env.expect.where(spec = spec).that_str(group_member(spec)).equals(want)

_tests.append(_test_group_member)

def _test_group_member_failures(env):
    for spec, want_substr in [
        ("foo[a, b]", "Expected at most one extra"),
        ("foo[a][b]", "Invalid group member syntax"),
        ("foo[a]bar", "Invalid group member syntax"),
        ("foo[a", "Invalid group member syntax"),
        ("foo]", "Invalid group member syntax"),
        ("foo[[a]]", "Invalid group member syntax"),
    ]:
        failures = []
        got = group_member(spec, _fail = failures.append)
        env.expect.where(spec = spec).that_str(got).equals(None)
        env.expect.where(spec = spec).that_collection(failures).has_size(1)
        if failures:
            env.expect.where(spec = spec).that_str(failures[0]).contains(
                want_substr,
            )

_tests.append(_test_group_member_failures)

def labels_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
