"""Tests for the label helpers."""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private/pypi:labels.bzl", "extra_label", "group_member", "group_name_by_package")  # buildifier: disable=bzl-visibility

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

def _test_group_name_by_package(env):
    env.expect.that_dict(group_name_by_package({
        "one": ["Foo[A]", "foo[b]", "bar"],
        "two": ["baz"],
    })).contains_exactly({
        "bar": "one",
        "baz": "two",
        "foo": "one",
    })

_tests.append(_test_group_name_by_package)

def _test_group_name_by_package_in_multiple_groups_fails(env):
    # This is what the `WORKSPACE` `pip_parse` and the hub repository use.
    errors = []
    group_name_by_package(
        {
            "one": ["foo[a]", "bar"],
            "two": ["Foo[b]", "baz"],
        },
        fail = errors.append,
    )
    env.expect.that_collection(errors).contains_exactly([
        "The package 'foo' cannot be in the groups 'one' and 'two' of 'experimental_requirement_cycles'; merge the groups.",
    ])

_tests.append(_test_group_name_by_package_in_multiple_groups_fails)

def labels_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
