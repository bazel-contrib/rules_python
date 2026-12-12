# Copyright 2025 The Bazel Authors. All rights reserved.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#    http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
"""Tests for construction of Python version matching config settings."""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private/pypi:pep508_deps.bzl", "deps_cache", "parse_requires_dist", _deps = "deps")  # buildifier: disable=bzl-visibility

_tests = []

def deps(name, *, requires_dist, **kwargs):
    return _deps(name, reqs = parse_requires_dist(requires_dist), **kwargs)

def test_simple_deps(env):
    got = deps(
        "foo",
        requires_dist = ["bar-Bar"],
    )
    env.expect.that_collection(got.deps).contains_exactly(["bar_bar"])
    env.expect.that_dict(got.deps_select).contains_exactly({})

_tests.append(test_simple_deps)

def test_can_add_os_specific_deps(env):
    got = deps(
        "foo",
        requires_dist = [
            "bar",
            "an_osx_dep; sys_platform=='darwin'",
            "posix_dep; os_name=='posix'",
            "win_dep; os_name=='nt'",
        ],
    )

    env.expect.that_collection(got.deps).contains_exactly(["bar"])
    env.expect.that_dict(got.deps_select).contains_exactly({
        "an_osx_dep": "sys_platform == \"darwin\"",
        "posix_dep": "os_name == \"posix\"",
        "win_dep": "os_name == \"nt\"",
    })

_tests.append(test_can_add_os_specific_deps)

def test_deps_are_added_to_more_specialized_platforms(env):
    got = deps(
        "foo",
        requires_dist = [
            "m1_dep; sys_platform=='darwin' and platform_machine=='arm64'",
            "mac_dep; sys_platform=='darwin'",
        ],
    )

    env.expect.that_collection(got.deps).contains_exactly([])
    env.expect.that_dict(got.deps_select).contains_exactly({
        "m1_dep": "sys_platform == \"darwin\" and platform_machine == \"arm64\"",
        "mac_dep": "sys_platform == \"darwin\"",
    })

_tests.append(test_deps_are_added_to_more_specialized_platforms)

def test_self_is_ignored(env):
    got = deps(
        "foo",
        requires_dist = [
            "bar",
            "req_dep; extra == 'requests'",
            "foo[requests]; extra == 'ssl'",
            "ssl_lib; extra == 'ssl'",
        ],
        extras = ["ssl"],
    )

    env.expect.that_collection(got.deps).contains_exactly(["bar", "req_dep", "ssl_lib"])
    env.expect.that_dict(got.deps_select).contains_exactly({})

_tests.append(test_self_is_ignored)

def test_self_dependencies_can_come_in_any_order(env):
    got = deps(
        "foo",
        requires_dist = [
            "bar",
            "baz; extra == 'feat'",
            "foo[feat2]; extra == 'all'",
            "foo[feat]; extra == 'feat2'",
            "foo[feat3]; extra == 'all'",
            "zdep; extra == 'all'",
        ],
        extras = ["all"],
    )

    env.expect.that_collection(got.deps).contains_exactly(["bar", "baz", "zdep"])
    env.expect.that_dict(got.deps_select).contains_exactly({})

_tests.append(test_self_dependencies_can_come_in_any_order)

def test_self_include_deps_from_previously_visited(env):
    got = deps(
        "foo",
        requires_dist = [
            "bar",
            "baz; extra == 'feat'",
            "foo[dev]; extra == 'all'",
            "foo[feat]; extra == 'feat2'",
            "dev_dep; extra == 'dev'",
        ],
        extras = ["feat2"],
    )

    env.expect.that_collection(got.deps).contains_exactly(["bar", "baz"])
    env.expect.that_dict(got.deps_select).contains_exactly({})

_tests.append(test_self_include_deps_from_previously_visited)

def test_self_extras_chain_is_fully_resolved(env):
    # 'all' pulls in 'b', which in turn pulls in 'c'. The first round discovers
    # exactly one new extra, which is also the number of extras known at the
    # start of the round, so a fixed point must not be declared yet.
    got = deps(
        "foo",
        requires_dist = [
            "bar",
            "foo[b]; extra == 'all'",
            "foo[c]; extra == 'b'",
            "b_dep; extra == 'b'",
            "c_dep; extra == 'c'",
        ],
        extras = ["all"],
    )

    env.expect.that_collection(got.deps).contains_exactly(["bar", "b_dep", "c_dep"])
    env.expect.that_dict(got.deps_select).contains_exactly({})

_tests.append(test_self_extras_chain_is_fully_resolved)

def test_self_extras_are_resolved_for_multi_word_names(env):
    # The name of the package and the names in its own requirements may be
    # spelled differently.
    for name in ["foo-bar", "foo_bar", "Foo.Bar"]:
        got = deps(
            name,
            requires_dist = [
                "bar",
                "foo-bar[b]; extra == 'all'",
                "Foo_Bar[c]; extra == 'b'",
                # Without a marker the extra is always required
                "foo.bar[d]",
                "b_dep; extra == 'b'",
                "c_dep; extra == 'c'",
                "d_dep; extra == 'd'",
            ],
            extras = ["all"],
        )

        env.expect.where(name = name).that_collection(got.deps).contains_exactly(["bar", "b_dep", "c_dep", "d_dep"])
        env.expect.where(name = name).that_dict(got.deps_select).contains_exactly({})

_tests.append(test_self_extras_are_resolved_for_multi_word_names)

def test_self_extras_with_platform_markers(env):
    # The markers of the requirements on the package itself may have more
    # than the `extra` in them.
    got = deps(
        "foo",
        requires_dist = [
            "foo[b]; extra == 'all' and python_version >= '3.10'",
            "foo[c]; extra == 'other' and python_version >= '3.10'",
            "b_dep; extra == 'b'",
            "c_dep; extra == 'c'",
        ],
        extras = ["all"],
    )

    env.expect.that_collection(got.deps).contains_exactly(["b_dep"])
    env.expect.that_dict(got.deps_select).contains_exactly({})

_tests.append(test_self_extras_with_platform_markers)

def test_self_extras_chain_with_multiple_requested_extras(env):
    # Two requested extras, and the first round discovers exactly two new ones
    # ('a' and 'b'), so the count of newly found extras again matches the number
    # known at the start of the round while 'c' is still undiscovered.
    got = deps(
        "foo",
        requires_dist = [
            "bar",
            "foo[a]; extra == 'x'",
            "foo[b]; extra == 'y'",
            "foo[c]; extra == 'a'",
            "a_dep; extra == 'a'",
            "b_dep; extra == 'b'",
            "c_dep; extra == 'c'",
        ],
        extras = ["x", "y"],
    )

    env.expect.that_collection(got.deps).contains_exactly(["bar", "a_dep", "b_dep", "c_dep"])
    env.expect.that_dict(got.deps_select).contains_exactly({})

_tests.append(test_self_extras_chain_with_multiple_requested_extras)

def test_self_extras_chain_resolved_beyond_the_first_round(env):
    # Here the counts only coincide on the second round: round one grows the set
    # from {all} to {all, p, q}, round two finds {p, q, r} -- three extras, which
    # matches the three known at the start of that round -- while 't' is only
    # reachable from 'r' on a third round.
    got = deps(
        "foo",
        requires_dist = [
            "bar",
            "foo[p]; extra == 'all'",
            "foo[q]; extra == 'all'",
            "foo[r]; extra == 'p'",
            "foo[t]; extra == 'r'",
            "p_dep; extra == 'p'",
            "q_dep; extra == 'q'",
            "r_dep; extra == 'r'",
            "t_dep; extra == 't'",
        ],
        extras = ["all"],
    )

    env.expect.that_collection(got.deps).contains_exactly(["bar", "p_dep", "q_dep", "r_dep", "t_dep"])
    env.expect.that_dict(got.deps_select).contains_exactly({})

_tests.append(test_self_extras_chain_resolved_beyond_the_first_round)

def _test_can_get_deps_based_on_specific_python_version(env):
    requires_dist = [
        "bar",
        "baz; python_full_version < '3.7.3'",
        "posix_dep; os_name=='posix' and python_version >= '3.8'",
    ]

    got = deps(
        "foo",
        requires_dist = requires_dist,
    )

    # since there is a single target platform, the deps_select will be empty
    env.expect.that_collection(got.deps).contains_exactly(["bar"])
    env.expect.that_dict(got.deps_select).contains_exactly({
        "baz": "python_full_version < \"3.7.3\"",
        "posix_dep": "os_name == \"posix\" and python_version >= \"3.8\"",
    })

_tests.append(_test_can_get_deps_based_on_specific_python_version)

def _test_include_only_particular_deps(env):
    requires_dist = [
        "bar",
        "baz; python_full_version < '3.7.3'",
        "posix_dep; os_name=='posix' and python_version >= '3.8'",
    ]

    got = deps(
        "foo",
        requires_dist = requires_dist,
        include = ["bar", "posix_dep"],
    )

    # since there is a single target platform, the deps_select will be empty
    env.expect.that_collection(got.deps).contains_exactly(["bar"])
    env.expect.that_dict(got.deps_select).contains_exactly({
        "posix_dep": "os_name == \"posix\" and python_version >= \"3.8\"",
    })

_tests.append(_test_include_only_particular_deps)

def test_all_markers_are_added(env):
    requires_dist = [
        "bar",
        "baz (<2,>=1.11) ; python_version < '3.8'",
        "baz (<2,>=1.14) ; python_version >= '3.8'",
    ]

    got = deps(
        "foo",
        requires_dist = requires_dist,
    )

    env.expect.that_collection(got.deps).contains_exactly(["bar"])
    env.expect.that_dict(got.deps_select).contains_exactly({
        "baz": "(python_version < \"3.8\") or (python_version >= \"3.8\")",
    })

_tests.append(test_all_markers_are_added)

def test_extra_with_conditional_and_unconditional_markers(env):
    requires_dist = [
        "bar",
        'baz!=1.56.0; sys_platform == "darwin" and extra == "client"',
        'baz; extra == "client"',
    ]

    got = deps(
        "foo",
        extras = ["client"],
        requires_dist = requires_dist,
    )

    env.expect.that_collection(got.deps).contains_exactly(["bar", "baz"])
    env.expect.that_dict(got.deps_select).contains_exactly({})

_tests.append(test_extra_with_conditional_and_unconditional_markers)

def test_span_all_python_versions(env):
    requires_dist = [
        "bar>=0.4.0; python_version >= \"3.13.0\"",
        "bar>=0.3.0; python_version ~= \"3.12.0\"",
        "bar>=0.2.0; python_version ~= \"3.11.0\"",
        "bar>=0.1.0; python_version < \"3.11\"",
    ]

    got = deps(
        "foo",
        requires_dist = requires_dist,
    )

    env.expect.that_collection(got.deps).contains_exactly([])
    env.expect.that_dict(got.deps_select).contains_exactly({
        "bar": "(python_version < \"3.11\") or (python_version >= \"3.13.0\") or (python_version ~= \"3.11.0\") or (python_version ~= \"3.12.0\")",
    })

_tests.append(test_span_all_python_versions)

def test_extras_with_hyphens_are_normalized(env):
    """Test that extras with hyphens in marker expressions are normalized.

    When wheel METADATA uses hyphens in marker expressions
    (e.g., extra == "db-backend") but the extras from requirement parsing
    are already normalized (e.g., "db_backend"), the deps should still
    resolve because marker evaluation normalizes per PEP 685.

    Args:
        env: the test environment.
    """
    requires_dist = [
        "bar",
        'baz-lib; extra == "db-backend"',
        'qux-async; extra == "async-driver"',
    ]

    got = deps(
        "foo",
        extras = ["db_backend", "async_driver"],
        requires_dist = requires_dist,
    )

    env.expect.that_collection(got.deps).contains_exactly([
        "bar",
        "baz_lib",
        "qux_async",
    ])
    env.expect.that_dict(got.deps_select).contains_exactly({})

_tests.append(test_extras_with_hyphens_are_normalized)

def test_deps_with_extras(env):
    got = deps(
        "foo",
        requires_dist = [
            "bar[Socks]",
            "baz[a,b]; sys_platform == 'linux'",
            "qux",
            "qux[c]; extra == 'feat'",
        ],
        extras = ["feat"],
        keep_extras = True,
    )

    # The extras of the dependencies are kept so that the targets with the
    # extras can be used.
    env.expect.that_collection(got.deps).contains_exactly(["bar[socks]", "qux", "qux[c]"])
    env.expect.that_dict(got.deps_select).contains_exactly({
        "baz[a]": "sys_platform == \"linux\"",
        "baz[b]": "sys_platform == \"linux\"",
    })

_tests.append(test_deps_with_extras)

def test_deps_with_extras_excludes_and_includes(env):
    got = deps(
        "foo",
        requires_dist = ["bar", "bar[socks]", "baz[a]", "baz[b]", "qux[b]"],
        # The excludes and the includes are packages, the packages are
        # excluded with all of their extras.
        excludes = ["Bar", "baz[A]; sys_platform == 'linux'"],
        include = ["bar", "baz"],
        keep_extras = True,
    )

    env.expect.that_collection(got.deps).contains_exactly([])
    env.expect.that_collection(got.excluded_extras).contains_exactly([
        "bar[socks]",
        "baz[a]",
        "baz[b]",
    ])

_tests.append(test_deps_with_extras_excludes_and_includes)

def test_deps_with_missing_extras(env):
    got = deps(
        "foo",
        requires_dist = [
            "bar[socks]",
            "baz[a,gone]; sys_platform == 'linux'",
            "qux",
            "qux[gone]; sys_platform == 'linux'",
            "quux[gone]",
            "unknown[any]",
        ],
        keep_extras = True,
        available_extras = {"bar": ["socks"], "baz": ["a"], "quux": [], "qux": []},
    )

    # The extras that are not available are dropped and the package itself is
    # used if there are no other extras.
    env.expect.that_collection(got.deps).contains_exactly(["bar[socks]", "quux", "qux", "unknown[any]"])
    env.expect.that_dict(got.deps_select).contains_exactly({
        "baz[a]": "sys_platform == \"linux\"",
    })
    env.expect.that_collection(got.missing_extras).contains_exactly(["baz[gone]", "quux[gone]", "qux[gone]"])

_tests.append(test_deps_with_missing_extras)

def test_deps_with_missing_extras_of_excluded(env):
    got = deps(
        "foo",
        requires_dist = ["bar[gone]", "baz[gone]"],
        excludes = ["bar"],
        keep_extras = True,
        available_extras = {"bar": [], "baz": []},
    )

    # The dependency on the excluded package is dropped, so there is nothing
    # to add to the lock file for it.
    env.expect.that_collection(got.deps).contains_exactly(["baz"])
    env.expect.that_collection(got.missing_extras).contains_exactly(["baz[gone]"])

_tests.append(test_deps_with_missing_extras_of_excluded)

def test_deps_with_missing_extras_that_are_not_used(env):
    got = deps(
        "foo",
        requires_dist = [
            "bar[gone]; extra == 'x'",
            "baz[gone]; extra == 'y'",
        ],
        extras = ["x"],
        keep_extras = True,
        available_extras = {"bar": [], "baz": []},
    )

    # Only the requirements of the requested extras are missing something.
    env.expect.that_collection(got.deps).contains_exactly(["bar"])
    env.expect.that_collection(got.missing_extras).contains_exactly(["bar[gone]"])

_tests.append(test_deps_with_missing_extras_that_are_not_used)

def test_deps_without_extras(env):
    got = deps(
        "foo",
        requires_dist = [
            "bar",
            "baz[a]",
            "qux; sys_platform == 'linux'",
            "qux[c]; sys_platform == 'win32'",
            "member",
            "other; extra == 'feat'",
        ],
        excludes = ["member"],
        extras = ["feat"],
        empty_extras = True,
    )

    # The dependencies that are written without extras are returned with
    # empty extras, the ones with extras are returned as the packages.
    env.expect.that_collection(got.deps).contains_exactly(["bar[]", "baz", "other[]"])
    env.expect.that_dict(got.deps_select).contains_exactly({
        "qux": "sys_platform == \"win32\"",
        "qux[]": "sys_platform == \"linux\"",
    })

_tests.append(test_deps_without_extras)

def test_deps_with_and_without_extras(env):
    got = deps(
        "foo",
        requires_dist = ["bar", "bar[socks]", "baz[a]", "qux"],
        excludes = ["baz[a]", "qux"],
        keep_extras = True,
        empty_extras = True,
    )

    env.expect.that_collection(got.deps).contains_exactly(["bar[]", "bar[socks]"])

_tests.append(test_deps_with_and_without_extras)

def _test_deps_cache(env):
    requires_dist = [
        "Bar; extra == 'a'",
        "baz; extra == 'b'",
        "qux; python_version < '3.10'",
        "foo[b]; extra == 'a'",
        "other",
    ]
    reqs = parse_requires_dist(requires_dist)
    include = ["bar", "Baz", "foo", "qux"]
    cache = deps_cache(include)

    # The calls for the targets of a package share the cache and the results
    # are the same as without it.
    for extras in [[], ["a"], ["b"]]:
        got = _deps("foo", reqs = reqs, extras = extras, cache = cache)
        want = deps("foo", requires_dist = requires_dist, extras = extras, include = include)
        env.expect.that_collection(got.deps).contains_exactly(want.deps)
        env.expect.that_dict(got.deps_select).contains_exactly(want.deps_select)

    # Each of the 3 different markers is evaluated once for each of the
    # extras, i.e. 9 times instead of 15 times without the cache.
    want = []
    for marker in ["extra == 'a'", "extra == 'b'", "python_version < '3.10'"]:
        want.extend([(marker, extra) for extra in ["", "a", "b"]])
    env.expect.that_collection(cache.markers.keys()).contains_exactly(want)
    env.expect.that_collection(cache.include.keys()).contains_exactly(["bar", "baz", "foo", "qux"])

_tests.append(_test_deps_cache)

def test_deps_with_missing_extras_and_without_extras(env):
    got = deps(
        "foo",
        requires_dist = ["bar[socks]", "baz[gone]", "qux"],
        keep_extras = True,
        available_extras = {"bar": ["socks"], "baz": [], "qux": ["other"]},
        empty_extras = True,
    )

    # The package without extras is used if none of the extras are available.
    env.expect.that_collection(got.deps).contains_exactly(["bar[socks]", "baz[]", "qux[]"])
    env.expect.that_collection(got.missing_extras).contains_exactly(["baz[gone]"])

_tests.append(test_deps_with_missing_extras_and_without_extras)

def test_deps_with_extras_of_packages_without_known_extras(env):
    got = deps(
        "foo",
        requires_dist = ["bar[socks]", "baz"],
        keep_extras = True,
        # The `packages` of a hub `config.bzl` in the format from before the
        # extras were recorded.
        available_extras = {"bar": None, "baz": None},
    )

    # No extras are available, so there are no dependencies on them.
    env.expect.that_collection(got.deps).contains_exactly(["bar", "baz"])
    env.expect.that_collection(got.missing_extras).contains_exactly(["bar[socks]"])

_tests.append(test_deps_with_extras_of_packages_without_known_extras)

def deps_test_suite(name):  # buildifier: disable=function-docstring
    test_suite(
        name = name,
        basic_tests = _tests,
    )
