"""Tests for the dependency cycles between the PyPI packages.

`bazel query` follows all of the branches of the `select` expressions, so the
targets must not have dependency cycles on any platform, see `graph.bzl`. The
packages that depend on each other have to be in an
`experimental_requirement_cycles` group, and the tests also check what the
targets of such packages bring on each platform.
"""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load(
    ":graph.bzl",
    "NO_MATCH",
    "build_graph",
    "expect_closure",
    "expect_contains_installed",
    "expect_cycle",
    "expect_installed",
    "expect_no_cycle",
    "find_cycle",
    "pkg",
    "pkg_versions",
)

_tests = []

def _test_two_packages(env):
    packages = {
        "a": pkg(requires_dist = ["b"]),
        "b": pkg(requires_dist = ["a"]),
    }

    expect_cycle(env, build_graph(packages = packages))

    graph = build_graph(packages = packages, groups = {"g": ["a", "b"]})
    expect_no_cycle(env, graph)
    expect_closure(env, graph, "a", {"*": ["a", "b"]})
    expect_closure(env, graph, "b", {"*": ["a", "b"]})
    expect_closure(env, graph, "a", {"*": ["a", "b"]}, target = "whl")
    for name in packages:
        expect_contains_installed(env, graph, name)

_tests.append(_test_two_packages)

def _test_three_packages(env):
    packages = {
        "a": pkg(requires_dist = ["b"]),
        "b": pkg(requires_dist = ["c"]),
        "c": pkg(requires_dist = ["a"]),
    }

    expect_cycle(env, build_graph(packages = packages))

    graph = build_graph(packages = packages, groups = {"g": ["a", "b", "c"]})
    expect_no_cycle(env, graph)
    for name in packages:
        expect_closure(env, graph, name, {"*": ["a", "b", "c"]})
        expect_contains_installed(env, graph, name)

_tests.append(_test_three_packages)

def _test_dependencies_outside_of_the_group(env):
    packages = {
        "a": pkg(
            requires_dist = ["b", "leaf", "mac; sys_platform == 'darwin'"],
        ),
        "b": pkg(requires_dist = ["a"]),
        "leaf": pkg(),
        "mac": pkg(),
        "user": pkg(requires_dist = ["b"]),
    }

    graph = build_graph(packages = packages, groups = {"g": ["a", "b"]})
    expect_no_cycle(env, graph)
    for name in ["a", "b"]:
        expect_closure(env, graph, name, {
            "*": ["a", "b", "leaf"],
            "osx": ["a", "b", "leaf", "mac"],
        })
    expect_closure(env, graph, "leaf", {"*": ["leaf"]})
    expect_closure(env, graph, "user", {
        "*": ["a", "b", "leaf", "user"],
        "osx": ["a", "b", "leaf", "mac", "user"],
    })

_tests.append(_test_dependencies_outside_of_the_group)

def _test_no_cycles(env):
    packages = {
        "a": pkg(requires_dist = ["b", "c; sys_platform == 'linux'"]),
        "b": pkg(requires_dist = ["d"]),
        "c": pkg(requires_dist = ["d; python_version < '3.12'"]),
        "d": pkg(),
    }

    graph = build_graph(packages = packages)
    expect_no_cycle(env, graph)
    for name in packages:
        expect_installed(env, graph, name)
    expect_closure(env, graph, "a", {
        "linux": ["a", "b", "c", "d"],
        "osx": ["a", "b", "d"],
    })
    expect_closure(env, graph, "c", {
        "linux": ["c"],
        "linux_py311": ["c", "d"],
    })

_tests.append(_test_no_cycles)

def _test_dependency_on_itself(env):
    packages = {
        "a": pkg(requires_dist = ["a", "b"]),
        "b": pkg(),
    }

    graph = build_graph(packages = packages)
    expect_no_cycle(env, graph)
    expect_closure(env, graph, "a", {"*": ["a", "b"]})

_tests.append(_test_dependency_on_itself)

def _test_cycle_on_one_platform(env):
    packages = {
        "a": pkg(requires_dist = ["b"]),
        "b": pkg(requires_dist = ["a; sys_platform == 'linux'"]),
    }

    # The cycle is only there on Linux, but all of the branches of the
    # `select` expressions are followed.
    expect_cycle(env, build_graph(packages = packages))

    graph = build_graph(packages = packages, groups = {"g": ["a", "b"]})
    expect_no_cycle(env, graph)
    expect_closure(env, graph, "a", {"*": ["a", "b"]})

    # The group library is the same for all of the platforms, so `b` brings
    # `a` also where it does not depend on it.
    expect_closure(env, graph, "b", {"*": ["a", "b"]})

_tests.append(_test_cycle_on_one_platform)

def _test_cycle_across_platforms(env):
    packages = {
        "a": pkg(requires_dist = ["b; sys_platform == 'linux'"]),
        "b": pkg(requires_dist = ["a; sys_platform == 'win32'"]),
    }

    # There is no cycle on any single platform, but there is one with all of
    # the branches of the `select` expressions.
    graph = build_graph(packages = packages)
    expect_cycle(env, graph)
    expect_installed(env, graph, "a")
    expect_installed(env, graph, "b")

    graph = build_graph(packages = packages, groups = {"g": ["a", "b"]})
    expect_no_cycle(env, graph)
    expect_closure(env, graph, "a", {"*": ["a", "b"]})

_tests.append(_test_cycle_across_platforms)

def _test_cycle_on_one_python_version(env):
    packages = {
        "a": pkg(requires_dist = ["b"]),
        "b": pkg(requires_dist = ["a; python_version < '3.12'"]),
    }

    expect_cycle(env, build_graph(packages = packages))

    graph = build_graph(packages = packages, groups = {"g": ["a", "b"]})
    expect_no_cycle(env, graph)
    expect_closure(env, graph, "b", {"*": ["a", "b"]})

_tests.append(_test_cycle_on_one_python_version)

def _test_member_not_locked_on_a_platform(env):
    packages = {
        "a": pkg(requires_dist = ["b; sys_platform == 'linux'"]),
        "b": pkg(requires_dist = ["a"]),
    }
    lock = {
        "linux": {"a": "", "b": ""},
        "osx": {"a": ""},
    }

    graph = build_graph(
        packages = packages,
        lock = lock,
        groups = {"g": ["a", "b"]},
    )
    expect_no_cycle(env, graph)
    expect_closure(env, graph, "a", {
        "linux": ["a", "b"],
        # NOTE: the group library needs all of its members, so `a` cannot be
        # used on the platforms that `b` is not locked for.
        "osx": ["a", NO_MATCH],
    })

_tests.append(_test_member_not_locked_on_a_platform)

def _test_two_groups(env):
    packages = {
        "a": pkg(requires_dist = ["b"]),
        "b": pkg(requires_dist = ["a"]),
        "c": pkg(requires_dist = ["d"]),
        "d": pkg(requires_dist = ["c"]),
        "e": pkg(requires_dist = ["a", "c"]),
    }

    graph = build_graph(
        packages = packages,
        groups = {"g1": ["a", "b"], "g2": ["c", "d"]},
    )
    expect_no_cycle(env, graph)
    expect_closure(env, graph, "a", {"*": ["a", "b"]})
    expect_closure(env, graph, "d", {"*": ["c", "d"]})
    expect_closure(env, graph, "e", {"*": ["a", "b", "c", "d", "e"]})

_tests.append(_test_two_groups)

def _test_group_that_depends_on_a_group(env):
    packages = {
        "a": pkg(requires_dist = ["b"]),
        "b": pkg(requires_dist = ["c", "e"]),
        "c": pkg(requires_dist = ["d"]),
        "d": pkg(requires_dist = ["b"]),
        "e": pkg(requires_dist = ["f"]),
        "f": pkg(requires_dist = ["e"]),
    }

    graph = build_graph(
        packages = packages,
        groups = {"g1": ["b", "c", "d"], "g2": ["e", "f"]},
    )
    expect_no_cycle(env, graph)
    expect_closure(env, graph, "a", {"*": ["a", "b", "c", "d", "e", "f"]})
    expect_closure(env, graph, "c", {"*": ["b", "c", "d", "e", "f"]})
    expect_closure(env, graph, "e", {"*": ["e", "f"]})
    for name in packages:
        expect_contains_installed(env, graph, name)

_tests.append(_test_group_that_depends_on_a_group)

def _test_cycle_that_spans_two_groups(env):
    packages = {
        "a": pkg(requires_dist = ["b"]),
        "b": pkg(requires_dist = ["a", "c"]),
        "c": pkg(requires_dist = ["d"]),
        "d": pkg(requires_dist = ["c", "a"]),
    }

    # All of the packages of a cycle have to be in a single group.
    expect_cycle(
        env,
        build_graph(
            packages = packages,
            groups = {"g1": ["a", "b"], "g2": ["c", "d"]},
        ),
    )
    expect_no_cycle(
        env,
        build_graph(
            packages = packages,
            groups = {"g": ["a", "b", "c", "d"]},
        ),
    )

_tests.append(_test_cycle_that_spans_two_groups)

def _test_package_missing_from_the_group(env):
    packages = {
        "a": pkg(requires_dist = ["b", "c"]),
        "b": pkg(requires_dist = ["a"]),
        "c": pkg(requires_dist = ["a"]),
    }

    expect_cycle(
        env,
        build_graph(packages = packages, groups = {"g": ["a", "b"]}),
    )

_tests.append(_test_package_missing_from_the_group)

def _test_group_with_unrelated_packages(env):
    packages = {
        "a": pkg(requires_dist = ["b"]),
        "b": pkg(requires_dist = ["a"]),
        "c": pkg(),
    }

    graph = build_graph(packages = packages, groups = {"g": ["a", "b", "c"]})
    expect_no_cycle(env, graph)

    # All of the members bring the whole group.
    expect_closure(env, graph, "c", {"*": ["a", "b", "c"]})

    # Without a hub the members that are not in the lock file are ignored.
    graph = build_graph(
        packages = packages,
        groups = {"g": ["a", "b", "c", "not-locked"]},
        legacy = True,
    )
    expect_no_cycle(env, graph)
    expect_closure(env, graph, "c", {"*": ["a", "b", "c"]})

_tests.append(_test_group_with_unrelated_packages)

def _test_find_cycle_with_leaves(env):
    # The leaves are not targets of the graph, so they do not count towards
    # the bound of the search.
    edge = lambda target_label: struct(label = target_label, any_of = [], none_of = [])
    graph = struct(edges = {
        "@pypi//a:pkg": [edge("@repo_a//:{}".format(leaf)) for leaf in ["data", "dist_info", "srcs", "whl_file"]],
    })
    env.expect.that_collection(find_cycle(graph)).contains_exactly([])

_tests.append(_test_find_cycle_with_leaves)

def _test_versions_for_each_python(env):
    packages = {
        "a": pkg_versions({
            "1.0": pkg(requires_dist = ["b"]),
            "2.0": pkg(),
        }),
        "b": pkg(requires_dist = ["a"]),
    }
    lock = {
        "linux": {"a": "2.0", "b": ""},
        "linux_py311": {"a": "1.0", "b": ""},
    }

    expect_cycle(env, build_graph(packages = packages, lock = lock))

    # The group is used for all of the versions of the package.
    graph = build_graph(
        packages = packages,
        lock = lock,
        groups = {"g": ["a", "b"]},
    )
    expect_no_cycle(env, graph)
    expect_closure(env, graph, "a", {
        "linux": ["a", "b"],
        "linux_py311": ["a", "b"],
    })

_tests.append(_test_versions_for_each_python)

def _test_whl_targets(env):
    packages = {
        "a": pkg(requires_dist = ["b", "c"]),
        "b": pkg(requires_dist = ["a"]),
        "c": pkg(),
    }

    graph = build_graph(packages = packages, groups = {"g": ["a", "b"]})
    expect_closure(env, graph, "b", {"*": ["a", "b", "c"]}, target = "whl")
    expect_closure(env, graph, "c", {"*": ["c"]}, target = "whl")

_tests.append(_test_whl_targets)

def _test_legacy(env):
    packages = {
        "a": pkg(requires_dist = ["b", "c; sys_platform == 'linux'"]),
        "b": pkg(requires_dist = ["a"]),
        "c": pkg(),
    }

    expect_cycle(env, build_graph(packages = packages, legacy = True))

    graph = build_graph(
        packages = packages,
        groups = {"g": ["a", "b"]},
        legacy = True,
    )
    expect_no_cycle(env, graph)
    for target in ["pkg", "whl"]:
        expect_closure(env, graph, "b", {
            "linux": ["a", "b", "c"],
            "osx": ["a", "b"],
        }, target = target)

_tests.append(_test_legacy)

def requirement_cycles_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
