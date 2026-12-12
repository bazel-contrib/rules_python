"""Tests for the label helpers."""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python:pip.bzl", "pip_utils")
load("//python/private/pypi:labels.bzl", "extra_label", "group_member_error", "group_members", "group_name_by_package", "group_nodes", "requirement_label")  # buildifier: disable=bzl-visibility

_tests = []

_TMPL = "@@pypi//{}:{}"

def _test_requirement_label(env):
    for requirement, want in {
        "Foo.Bar": "@@pypi//foo_bar:pkg",
        "foo[ grpc ]": "@@pypi//foo:[grpc]",
        "foo[Async-Rest]": "@@pypi//foo:[async_rest]",
        "foo[]": "@@pypi//foo:[]",
        "foo[grpc,Grpc]": "@@pypi//foo:[grpc]",
        "foo[grpc]": "@@pypi//foo:[grpc]",
    }.items():
        env.expect.where(requirement = requirement).that_str(requirement_label(_TMPL, requirement)).equals(want)

_tests.append(_test_requirement_label)

def _test_requirement_label_is_public(env):
    # The generated `requirements.bzl` files use the public symbol.
    env.expect.that_str(
        pip_utils.requirement_label(_TMPL, "Foo[Bar]"),
    ).equals("@@pypi//foo:[bar]")

_tests.append(_test_requirement_label_is_public)

def _test_requirement_label_multiple_extras_fails(env):
    errors = []
    got = requirement_label(
        _TMPL,
        "google-api-core[grpc,async_rest]",
        _fail = lambda msg: errors.append(msg),
    )
    env.expect.that_bool(got == None).equals(True)
    env.expect.that_collection(errors).has_size(1)
    env.expect.that_str(errors[0]).contains("got 'google-api-core[grpc,async_rest]'")

_tests.append(_test_requirement_label_multiple_extras_fails)

def _test_requirement_label_version_fails(env):
    errors = []
    got = requirement_label(
        _TMPL,
        "foo[bar]==1.0",
        _fail = lambda msg: errors.append(msg),
    )
    env.expect.that_bool(got == None).equals(True)
    env.expect.that_collection(errors).contains_exactly([
        "Only the name and an extra are supported by 'requirement', got 'foo[bar]==1.0'.",
    ])

_tests.append(_test_requirement_label_version_fails)

def _test_requirement_label_unclosed_extra_fails(env):
    errors = []
    got = requirement_label(
        _TMPL,
        "foo[bar",
        _fail = lambda msg: errors.append(msg),
    )
    env.expect.that_bool(got == None).equals(True)
    env.expect.that_collection(errors).contains_exactly([
        "Only the name and an extra are supported by 'requirement', got 'foo[bar'.",
    ])

_tests.append(_test_requirement_label_unclosed_extra_fails)

def _test_extra_label(env):
    env.expect.that_str(extra_label("foo")).equals("[foo]")

    # The base package without any extras
    env.expect.that_str(extra_label("")).equals("[]")

_tests.append(_test_extra_label)

def _test_group_member(env):
    for spec, want in {
        "Foo": "foo",
        "Foo [ Bar ]": "foo[bar]",
        "Foo [Bar] ;  sys_platform == 'linux'": "foo[bar]; sys_platform == 'linux'",
        "Foo.Bar[A-b]": "foo_bar[a_b]",
        "Foo;python_version < \"3.12\"": "foo; python_version < \"3.12\"",
        "foo[]": "foo",
        "foo[bar]": "foo[bar]",
    }.items():
        env.expect.where(spec = spec).that_collection(group_members([spec])).contains_exactly([want])

_tests.append(_test_group_member)

def _test_group_member_error(env):
    for spec, want in {
        "foo": None,
        "foo @ https://example.org/foo.whl": "version or a URL: foo @ https://example.org/foo.whl",
        "foo==1.0": "version or a URL: foo==1.0",
        "foo[bar]; sys_platform == 'linux'": None,
        "foo[bar]>=1; sys_platform == 'linux'": "version or a URL: foo[bar]>=1; sys_platform == 'linux'",
    }.items():
        got = group_member_error(spec)
        if want == None:
            env.expect.where(spec = spec).that_bool(got == None).equals(True)
        else:
            env.expect.where(spec = spec).that_str(got).contains(want)

_tests.append(_test_group_member_error)

def _test_group_members(env):
    specs = [
        "Foo",
        "foo[B, a]; sys_platform == 'linux'",
        "Bar[x]",
        "foo",
    ]
    env.expect.that_collection(group_members(specs)).contains_exactly([
        "foo",
        "foo[a]; sys_platform == 'linux'",
        "foo[b]; sys_platform == 'linux'",
        "bar[x]",
    ]).in_order()
    env.expect.that_collection(group_members(specs, keep_markers = False)).contains_exactly([
        "foo",
        "foo[a]",
        "foo[b]",
        "bar[x]",
    ]).in_order()

_tests.append(_test_group_members)

def _test_group_nodes(env):
    env.expect.that_dict(group_nodes([
        "Foo",
        "foo[a,b]; sys_platform == 'linux'",
        "foo[a]; sys_platform == 'win32'",
        "foo[b]",
        "foo; sys_platform == 'linux'",
        "Bar[x]",
    ])).contains_exactly({
        "bar": {"x": ""},
        "foo": {
            # A member is in the group on the platforms that any of its
            # markers match.
            "": "",
            "a": "(sys_platform == 'linux') or (sys_platform == 'win32')",
            "b": "",
        },
    })

_tests.append(_test_group_nodes)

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
    got = group_name_by_package(
        {
            "one": ["foo[a]", "bar"],
            "two": ["Foo[b]", "baz"],
        },
        _fail = errors.append,
    )
    env.expect.that_bool(got == None).equals(True)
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
