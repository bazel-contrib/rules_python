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

    # The members are in the group on all of the platforms, so `b` brings
    # `a` also where it does not depend on it.
    expect_closure(env, graph, "b", {"*": ["a", "b"]})

    # The marker of a member is for the platforms where the other members
    # depend on it.
    graph = build_graph(packages = packages, groups = {
        "g": ["a; sys_platform == 'linux'", "b"],
    })
    expect_no_cycle(env, graph)
    expect_closure(env, graph, "a", {"*": ["a", "b"]})
    expect_closure(env, graph, "b", {
        "*": ["b"],
        "linux": ["a", "b"],
        "linux_py311": ["a", "b"],
    })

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

    # With the markers the targets bring what an installer would install.
    graph = build_graph(packages = packages, groups = {
        "g": ["a; sys_platform == 'win32'", "b; sys_platform == 'linux'"],
    })
    expect_no_cycle(env, graph)
    expect_installed(env, graph, "a")
    expect_installed(env, graph, "b")
    expect_closure(env, graph, "a", {
        "linux": ["a", "b"],
        "osx": ["a"],
        "windows": ["a"],
    })
    expect_closure(env, graph, "b", {
        "linux": ["b"],
        "osx": ["b"],
        "windows": ["a", "b"],
    })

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

    graph = build_graph(packages = packages, groups = {
        "g": ["a; python_version < '3.12'", "b"],
    })
    expect_no_cycle(env, graph)
    expect_installed(env, graph, "a")
    expect_installed(env, graph, "b")
    expect_closure(env, graph, "b", {
        "linux": ["b"],
        "linux_py311": ["a", "b"],
    })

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
    expect_closure(env, graph, "b", {
        "linux": ["a", "b"],
        "osx": ["a", NO_MATCH],
    })

    # The same is true for the wheels.
    expect_closure(env, graph, "a", {
        "linux": ["a", "b"],
        "osx": ["a", NO_MATCH],
    }, target = "whl")
    expect_closure(env, graph, "b", {
        "linux": ["a", "b"],
        "osx": ["a", NO_MATCH],
    }, target = "whl")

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

    # The members that are not in the lock file are ignored with a hub and
    # without one.
    for legacy in [False, True]:
        graph = build_graph(
            packages = packages,
            groups = {"g": ["a", "b", "c", "not-locked"]},
            legacy = legacy,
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
        "a": pkg(requires_dist = ["b; sys_platform == 'win32'", "c; sys_platform == 'linux'"]),
        "b": pkg(requires_dist = ["a"]),
        "c": pkg(),
    }

    expect_cycle(env, build_graph(packages = packages, legacy = True))

    # The member with the marker is only in the group library on Windows,
    # where `a` depends on it, but its own targets always include it.
    graph = build_graph(packages = packages, groups = {"g": ["a", "b; sys_platform == 'win32'"]}, legacy = True)
    expect_no_cycle(env, graph)
    for target in ["pkg", "whl"]:
        expect_closure(env, graph, "a", {
            "linux": ["a", "c"],
            "osx": ["a"],
            "windows": ["a", "b"],
        }, target = target)
        expect_closure(env, graph, "b", {
            "linux": ["a", "b", "c"],
            "osx": ["a", "b"],
        }, target = target)

_tests.append(_test_legacy)

def _test_legacy_member_with_a_marker(env):
    packages = {
        "a": pkg(requires_dist = ["b", "c; extra == 'x'"], provides_extra = ["x"]),
        "b": pkg(requires_dist = ["a[x]; sys_platform == 'linux'"]),
        "c": pkg(),
    }

    expect_cycle(env, build_graph(packages = packages, legacy = True))

    # The extra is only a member on Linux, like with a hub.
    graph = build_graph(packages = packages, groups = {
        "g": ["a", "a[x]; sys_platform == 'linux'", "b"],
    }, legacy = True)
    expect_no_cycle(env, graph)
    for name in ["a", "b"]:
        for target in ["pkg", "whl"]:
            expect_closure(env, graph, name, {
                "linux": ["a", "b", "c"],
                "linux_py311": ["a", "b", "c"],
                "osx": ["a", "b"],
                "windows": ["a", "b"],
            }, target = target)
    for name in packages:
        expect_contains_installed(env, graph, name)

_tests.append(_test_legacy_member_with_a_marker)

def _test_legacy_dependency_on_an_extra_member(env):
    packages = {
        "a": pkg(requires_dist = ["b[y]; extra == 'x'"], provides_extra = ["x"]),
        "b": pkg(requires_dist = ["a[x]; extra == 'y'"], provides_extra = ["y"]),
        "user": pkg(requires_dist = ["a[x]"]),
    }
    lock = {"linux": {"a": "[x]", "b": "[y]", "user": ""}}

    expect_cycle(env, build_graph(packages = packages, lock = lock, legacy = True))

    # The package that depends on an extra that is a member gets the whole
    # group, also through the targets with the wheels.
    graph = build_graph(packages = packages, lock = lock, groups = {"g": ["a[x]", "b[y]"]}, legacy = True)
    expect_no_cycle(env, graph)
    for target in ["pkg", "whl"]:
        expect_closure(env, graph, "user", {"linux": ["a", "b", "user"]}, target = target)

_tests.append(_test_legacy_dependency_on_an_extra_member)

def _test_extras(env):
    packages = {
        "a": pkg(requires_dist = ["b; extra == 'x'", "c; extra == 'y'"], provides_extra = ["x", "y"]),
        "b": pkg(),
        "c": pkg(),
        "user": pkg(requires_dist = ["a"]),
    }
    lock = {
        "linux": {"a": "[x]", "b": "", "c": "", "user": ""},
        "osx": {"a": "[x,y]", "b": "", "c": "", "user": ""},
        "windows": {"a": "", "b": "", "c": "", "user": ""},
    }

    graph = build_graph(packages = packages, lock = lock)
    expect_no_cycle(env, graph)
    for name in ["a", "user"]:
        expect_installed(env, graph, name)
    expect_closure(env, graph, "a", {
        "linux": ["a", "b"],
        "osx": ["a", "b", "c"],
        "windows": ["a"],
    })
    env.expect.that_collection(graph.warnings).contains_exactly([])

    # The `whl` target has the wheels of the extras that are locked for the
    # platform.
    expect_closure(env, graph, "a", {
        "linux": ["a", "b"],
        "osx": ["a", "b", "c"],
        "windows": ["a"],
    }, target = "whl")

    # The targets of the extras are the package without extras on the
    # platforms that the extra is not locked for.
    expect_closure(env, graph, "a", {"linux": ["a"], "osx": ["a"], "windows": ["a"]}, target = "[]")
    expect_closure(env, graph, "a", {
        "linux": ["a", "b"],
        "osx": ["a", "b"],
        "windows": ["a"],
    }, target = "[x]")
    expect_closure(env, graph, "a", {
        "linux": ["a"],
        "osx": ["a", "c"],
        "windows": ["a"],
    }, target = "[y]")

_tests.append(_test_extras)

def _test_extras_that_depend_on_other_extras(env):
    packages = {
        "a": pkg(
            requires_dist = ["a[x]; extra == 'all'", "b; extra == 'x'"],
            provides_extra = ["all", "x"],
        ),
        "b": pkg(),
    }
    lock = {"linux": {"a": "[all]", "b": ""}}

    graph = build_graph(packages = packages, lock = lock)
    expect_no_cycle(env, graph)
    expect_closure(env, graph, "a", {"linux": ["a", "b"]})

_tests.append(_test_extras_that_depend_on_other_extras)

def _test_extras_that_are_not_provided(env):
    packages = {
        "a": pkg(requires_dist = ["b"]),
        "b": pkg(requires_dist = ["a"]),
    }
    lock = {"linux": {"a": "[ghost]", "b": ""}}

    graph = build_graph(packages = packages, lock = lock, groups = {"g": ["a", "b"]})
    expect_no_cycle(env, graph)
    expect_closure(env, graph, "a", {"linux": ["a", "b"]})
    env.expect.that_collection(graph.warnings).contains_exactly([
        "WARNING: @pypi: a does not provide the extra 'ghost'",
    ])

_tests.append(_test_extras_that_are_not_provided)

def _test_cycle_through_an_extra(env):
    packages = {
        "a": pkg(requires_dist = ["b; extra == 'test'"], provides_extra = ["test"]),
        "b": pkg(requires_dist = ["a"]),
        "user": pkg(requires_dist = ["a"]),
    }
    lock = {"linux": {"a": "[test]", "b": "", "user": ""}}

    expect_cycle(env, build_graph(packages = packages, lock = lock))

    graph = build_graph(packages = packages, lock = lock, groups = {"g": ["a", "b"]})
    expect_no_cycle(env, graph)
    for name in ["a", "b"]:
        expect_closure(env, graph, name, {"linux": ["a", "b"]})
    expect_closure(env, graph, "user", {"linux": ["a", "b", "user"]})

_tests.append(_test_cycle_through_an_extra)

def _test_members_with_extras(env):
    packages = {
        "a": pkg(requires_dist = ["b", "c; extra == 'x'"], provides_extra = ["x", "z"]),
        "b": pkg(requires_dist = ["a", "d; extra == 'y'"], provides_extra = ["y"]),
        "c": pkg(),
        "d": pkg(),
    }
    lock = {
        "linux": {"a": "[x,z]", "b": "[y]", "c": "", "d": ""},
        "osx": {"a": "[x]", "b": "", "c": "", "d": ""},
    }

    expect_cycle(env, build_graph(packages = packages, lock = lock))

    graph = build_graph(packages = packages, lock = lock, groups = {"g": ["a", "b"]})
    expect_no_cycle(env, graph)

    # The members of the group are the packages without extras, so a
    # package only brings its own locked extras.
    expect_closure(env, graph, "a", {"linux": ["a", "b", "c"], "osx": ["a", "b", "c"]})
    expect_closure(env, graph, "b", {
        "linux": ["a", "b", "d"],
        "osx": ["a", "b"],
    })

_tests.append(_test_members_with_extras)

def _test_member_with_extra_on_one_platform(env):
    packages = {
        "a": pkg(requires_dist = ["b", "c; extra == 'x'"], provides_extra = ["x"]),
        "b": pkg(requires_dist = ["a"]),
        "c": pkg(),
    }
    lock = {
        "linux": {"a": "[x]", "b": "", "c": ""},
        "osx": {"a": "", "b": "", "c": ""},
    }

    expect_cycle(env, build_graph(packages = packages, lock = lock))

    graph = build_graph(packages = packages, lock = lock, groups = {"g": ["a", "b"]})
    expect_no_cycle(env, graph)
    expect_closure(env, graph, "a", {
        "linux": ["a", "b", "c"],
        "osx": ["a", "b"],
    })

    # The members of the group are the packages without extras.
    expect_closure(env, graph, "b", {"linux": ["a", "b"], "osx": ["a", "b"]})

    # All of the targets of a member bring the group.
    expect_closure(env, graph, "a", {
        "linux": ["a", "b", "c"],
        "osx": ["a", "b"],
    }, target = "[x]")
    expect_closure(env, graph, "a", {"linux": ["a", "b"], "osx": ["a", "b"]}, target = "[]")

_tests.append(_test_member_with_extra_on_one_platform)

def _test_cycle_through_an_extra_on_one_platform(env):
    packages = {
        "a": pkg(
            requires_dist = ["b; sys_platform == 'win32'", "b; extra == 'x'"],
            provides_extra = ["x"],
        ),
        "b": pkg(requires_dist = ["a"]),
    }
    lock = {
        "linux": {"a": "", "b": ""},
        "osx": {"a": "[x]", "b": ""},
    }

    expect_cycle(env, build_graph(packages = packages, lock = lock))

    graph = build_graph(packages = packages, lock = lock, groups = {"g": ["a", "b"]})
    expect_no_cycle(env, graph)
    expect_closure(env, graph, "a", {"linux": ["a", "b"], "osx": ["a", "b"]})

_tests.append(_test_cycle_through_an_extra_on_one_platform)

def _test_dependencies_on_extras(env):
    packages = {
        "a": pkg(requires_dist = ["b; extra == 'x'", "c; extra == 'y'"], provides_extra = ["x", "y"]),
        "b": pkg(),
        "c": pkg(),
        "user": pkg(requires_dist = ["a[x]"]),
        "user2": pkg(requires_dist = ["a[x,nope]", "a[y]; sys_platform == 'linux'"]),
    }
    lock = {
        platform: {"a": "[x,y]", "b": "", "c": "", "user": "", "user2": ""}
        for platform in ["linux", "osx"]
    }

    graph = build_graph(packages = packages, lock = lock)
    expect_no_cycle(env, graph)

    # Only the extras that the package depends on are used and not all of
    # the extras that are locked.
    expect_closure(env, graph, "user", {"linux": ["a", "b", "user"], "osx": ["a", "b", "user"]})
    expect_closure(env, graph, "user2", {
        "linux": ["a", "b", "c", "user2"],
        "osx": ["a", "b", "user2"],
    })

    # The extras that are not locked are not used.
    env.expect.that_collection(graph.warnings).contains_exactly([
        "WARNING: @pypi: user2 requires a[nope], but these extras are not in " +
        "the lock file; add them to the requirements or the lock file",
    ])

_tests.append(_test_dependencies_on_extras)

def _test_legacy_dependencies_on_extras(env):
    packages = {
        "a": pkg(requires_dist = ["b; extra == 'x'", "c; extra == 'y'"], provides_extra = ["x", "y"]),
        "b": pkg(),
        "c": pkg(),
        "user": pkg(requires_dist = ["a[x]"]),
        "user2": pkg(requires_dist = ["a[x,nope]", "a[y]; sys_platform == 'linux'"]),
    }
    lock = {
        platform: {"a": "[x,y]", "b": "", "c": "", "user": "", "user2": ""}
        for platform in ["linux", "osx"]
    }

    # The whl repositories that depend on each other use the locked extras
    # from the config repository like the hub does.
    graph = build_graph(packages = packages, lock = lock, legacy = True)
    expect_no_cycle(env, graph)
    expect_closure(env, graph, "user", {"linux": ["a", "b", "user"], "osx": ["a", "b", "user"]})
    expect_closure(env, graph, "user2", {
        "linux": ["a", "b", "c", "user2"],
        "osx": ["a", "b", "user2"],
    })
    env.expect.that_collection(graph.warnings).contains_exactly([
        "WARNING: @pip_user2: user2 requires a[nope], but these extras are " +
        "not in the lock file; add them to the requirements or the lock file",
    ])

_tests.append(_test_legacy_dependencies_on_extras)

def _test_dependency_on_an_extra_of_a_member(env):
    packages = {
        "a": pkg(requires_dist = ["b", "c; extra == 'x'"], provides_extra = ["x"]),
        "b": pkg(requires_dist = ["a"]),
        "c": pkg(),
        "user": pkg(requires_dist = ["a[x]"]),
        "user2": pkg(requires_dist = ["b"]),
    }
    lock = {"linux": {"a": "[x]", "b": "", "c": "", "user": "", "user2": ""}}

    graph = build_graph(packages = packages, lock = lock, groups = {"g": ["a", "b"]})
    expect_no_cycle(env, graph)
    expect_closure(env, graph, "user", {"linux": ["a", "b", "c", "user"]})
    expect_closure(env, graph, "user2", {"linux": ["a", "b", "user2"]})

_tests.append(_test_dependency_on_an_extra_of_a_member)

def _test_members_that_depend_on_extras(env):
    packages = {
        "a": pkg(requires_dist = ["b[y]; extra == 'x'", "c; extra == 'x'"], provides_extra = ["x"]),
        "b": pkg(requires_dist = ["a[x]; extra == 'y'", "d; extra == 'y'"], provides_extra = ["y"]),
        "c": pkg(),
        "d": pkg(),
    }
    lock = {"linux": {"a": "[x]", "b": "[y]", "c": "", "d": ""}}

    expect_cycle(env, build_graph(packages = packages, lock = lock))

    graph = build_graph(packages = packages, lock = lock, groups = {"g": ["a", "b"]})
    expect_no_cycle(env, graph)

    # The members of the group are the packages without extras, so the
    # dependencies of the extras of the other members are not there.
    expect_closure(env, graph, "a", {"linux": ["a", "b", "c"]})
    expect_closure(env, graph, "b", {"linux": ["a", "b", "d"]})
    env.expect.that_collection(graph.warnings).contains_exactly([
        "WARNING: @pypi: a requires b[y], but only the members of the group 'g' of " +
        "'experimental_requirement_cycles' are used for the packages of the " +
        "group, so the dependencies of the extra 'y' would be missing; add " +
        "'b[y]' to the group",
        "WARNING: @pypi: b requires a[x], but only the members of the group 'g' of " +
        "'experimental_requirement_cycles' are used for the packages of the " +
        "group, so the dependencies of the extra 'x' would be missing; add " +
        "'a[x]' to the group",
    ])

    # The extras that the members depend on are listed as members.
    for groups in [
        {"g": ["a[x]", "b[y]"]},
        {"g": ["a", "a[x]", "b", "b[y]"]},
    ]:
        graph = build_graph(packages = packages, lock = lock, groups = groups)
        expect_no_cycle(env, graph)
        expect_closure(env, graph, "a", {"linux": ["a", "b", "c", "d"]})
        expect_closure(env, graph, "b", {"linux": ["a", "b", "c", "d"]})
        env.expect.that_collection(graph.warnings).contains_exactly([])

    # Without a hub the extras of the members do not depend on each other
    # either. The requirement lines request the locked extras, so the group
    # library has them.
    expect_cycle(env, build_graph(packages = packages, lock = lock, legacy = True))
    graph = build_graph(packages = packages, lock = lock, groups = {"g": ["a", "b"]}, legacy = True)
    expect_no_cycle(env, graph)
    expect_closure(env, graph, "a", {"linux": ["a", "b", "c", "d"]}, target = "[x]")
    env.expect.that_collection(graph.warnings).contains_exactly([])

_tests.append(_test_members_that_depend_on_extras)

def _test_member_extra_on_one_platform(env):
    packages = {
        "a": pkg(requires_dist = ["b", "c; extra == 'x'", "d; extra == 'z'"], provides_extra = ["x", "z"]),
        "b": pkg(requires_dist = ["a[x]; sys_platform == 'linux'", "a; sys_platform != 'linux'"]),
        "c": pkg(),
        "d": pkg(),
    }
    lock = {
        # The extra that is a member is not locked on all of the platforms.
        "linux": {"a": "[x]", "b": "", "c": "", "d": ""},
        "osx": {"a": "[z]", "b": "", "c": "", "d": ""},
        "windows": {"a": "[x,z]", "b": "", "c": "", "d": ""},
    }

    expect_cycle(env, build_graph(packages = packages, lock = lock))

    graph = build_graph(packages = packages, lock = lock, groups = {"g": ["a[x]", "b"]})
    expect_no_cycle(env, graph)
    expect_closure(env, graph, "b", {
        "linux": ["a", "b", "c"],
        # The extra that is not locked for the platform is the package
        # without extras.
        "osx": ["a", "b"],
        "windows": ["a", "b", "c"],
    })
    expect_closure(env, graph, "a", {
        "linux": ["a", "b", "c"],
        "osx": ["a", "b", "d"],
        "windows": ["a", "b", "c", "d"],
    })

    # The extra is only needed by the members on Linux.
    graph = build_graph(packages = packages, lock = lock, groups = {
        "g": ["a", "a[x]; sys_platform == 'linux'", "b"],
    })
    expect_no_cycle(env, graph)
    expect_closure(env, graph, "b", {
        "linux": ["a", "b", "c"],
        "osx": ["a", "b"],
        "windows": ["a", "b"],
    })
    expect_closure(env, graph, "a", {"windows": ["a", "b", "c", "d"]})

    # All of the targets of the packages of the group bring the group.
    expect_closure(env, graph, "a", {
        "linux": ["a", "b", "c"],
        "osx": ["a", "b"],
        "windows": ["a", "b"],
    }, target = "[]")

_tests.append(_test_member_extra_on_one_platform)

def _test_members_with_many_extras_and_markers(env):
    packages = {
        "a": pkg(requires_dist = ["b", "c; extra == 'x'", "d; extra == 'z'"], provides_extra = ["x", "z"]),
        "b": pkg(requires_dist = ["a[x,z]"]),
        "c": pkg(),
        "d": pkg(),
    }
    lock = {
        platform: {"a": "[x,z]", "b": "", "c": "", "d": ""}
        for platform in ["linux", "osx", "windows"]
    }

    graph = build_graph(packages = packages, lock = lock, groups = {
        # A member is in the group on the platforms that any of its markers
        # match.
        "g": [
            "a[x,z]; sys_platform == 'linux'",
            "a[z]; sys_platform == 'darwin'",
            "b",
        ],
    })
    expect_no_cycle(env, graph)
    expect_closure(env, graph, "b", {
        "linux": ["a", "b", "c", "d"],
        "osx": ["a", "b", "d"],
        "windows": ["b"],
    })
    env.expect.that_collection(graph.warnings).contains_exactly([])

_tests.append(_test_members_with_many_extras_and_markers)

def _test_member_that_depends_on_an_extra_that_is_not_locked(env):
    packages = {
        "a": pkg(requires_dist = ["b[nope]"]),
        "b": pkg(requires_dist = ["a"]),
    }

    expect_cycle(env, build_graph(packages = packages))

    graph = build_graph(packages = packages, groups = {"g": ["a", "b"]})
    expect_no_cycle(env, graph)
    expect_closure(env, graph, "a", {"*": ["a", "b"]})

    # The extra is not locked, so it is missing like outside of a group.
    env.expect.that_collection(graph.warnings).contains_exactly([
        "WARNING: @pypi: a requires b[nope], but these extras are not in the " +
        "lock file; add them to the requirements or the lock file",
    ])

_tests.append(_test_member_that_depends_on_an_extra_that_is_not_locked)

def _test_legacy_with_extras(env):
    packages = {
        "a": pkg(requires_dist = ["b", "c; extra == 'x'"], provides_extra = ["x", "z"]),
        "b": pkg(requires_dist = ["a", "d; extra == 'y'"], provides_extra = ["y"]),
        "c": pkg(),
        "d": pkg(),
    }
    lock = {"linux": {"a": "[x]", "b": "[y]", "c": "", "d": ""}}

    expect_cycle(env, build_graph(packages = packages, lock = lock, legacy = True))

    graph = build_graph(packages = packages, lock = lock, groups = {"g": ["a", "b"]}, legacy = True)
    expect_no_cycle(env, graph)
    for name in ["a", "b"]:
        expect_closure(env, graph, name, {"linux": ["a", "b", "c", "d"]})

    # The targets of the extras are not in the group, they depend on it.
    expect_closure(env, graph, "a", {"linux": ["a", "b", "c", "d"]}, target = "[x]")
    expect_closure(env, graph, "a", {"linux": ["a", "b", "c", "d"]}, target = "[z]")

_tests.append(_test_legacy_with_extras)

def _test_legacy_with_extras_as_members(env):
    packages = {
        "a": pkg(requires_dist = ["b", "c; extra == 'x'"], provides_extra = ["x"]),
        "b": pkg(requires_dist = ["a[x]"]),
        "c": pkg(),
    }

    # The extras that are members are not requested in the lock file and
    # `q` is not provided by the package.
    graph = build_graph(packages = packages, groups = {"g": ["a", "a[x]", "a[q]", "b"]}, legacy = True)
    expect_no_cycle(env, graph)
    expect_closure(env, graph, "b", {"*": ["a", "b", "c"]})
    env.expect.that_collection(graph.warnings).contains_exactly([
        "WARNING: @pip_a: a does not provide the extra 'q'",
    ])

_tests.append(_test_legacy_with_extras_as_members)

def _test_group_name_that_is_not_normalized(env):
    packages = {
        "a": pkg(requires_dist = ["b"]),
        "b": pkg(requires_dist = ["a"]),
    }

    for legacy in [False, True]:
        graph = build_graph(packages = packages, groups = {"My-Group.1": ["a", "b"]}, legacy = legacy)
        expect_no_cycle(env, graph)
        expect_closure(env, graph, "a", {"*": ["a", "b"]})
        expect_closure(env, graph, "a", {"*": ["a", "b"]}, target = "whl")

_tests.append(_test_group_name_that_is_not_normalized)

def _test_dependencies_without_extras(env):
    packages = {
        "app": pkg(requires_dist = ["lib", "tool[x]"]),
        "big": pkg(),
        "lib": pkg(requires_dist = ["big; extra == 'all'"], provides_extra = ["all"]),
        "other": pkg(requires_dist = ["lib[all]"]),
        "tool": pkg(requires_dist = ["tool_dep; extra == 'x'"], provides_extra = ["x"]),
        "tool_dep": pkg(),
    }
    lock = {"linux": {
        "app": "",
        "big": "",
        "lib": "[all]",
        "other": "",
        "tool": "[x]",
        "tool_dep": "",
    }}

    # The dependencies use the packages with all of their locked extras.
    graph = build_graph(packages = packages, lock = lock)
    expect_no_cycle(env, graph)
    expect_closure(env, graph, "app", {"linux": ["app", "big", "lib", "tool", "tool_dep"]})

    # With a `uv.lock` file only the dependencies that are written with
    # extras do, which is what an installer installs. The same is true if
    # the whl repositories depend on each other, e.g. in `WORKSPACE`.
    for legacy in [False, True]:
        graph = build_graph(packages = packages, lock = lock, deps_without_extras = True, legacy = legacy)
        expect_no_cycle(env, graph)
        expect_closure(env, graph, "app", {"linux": ["app", "lib", "tool", "tool_dep"]})
        expect_closure(env, graph, "other", {"linux": ["big", "lib", "other"]})
        expect_closure(env, graph, "lib", {"linux": ["big", "lib"]})
        for name in packages:
            expect_installed(env, graph, name)

_tests.append(_test_dependencies_without_extras)

def _test_dependencies_without_extras_on_self_extras(env):
    packages = {
        # The package always requests its own extra.
        "a": pkg(
            requires_dist = ["a[x]; extra != 'never'", "leaf; extra == 'x'"],
            provides_extra = ["never", "x"],
        ),
        "app": pkg(requires_dist = ["a"]),
        "leaf": pkg(),
    }
    lock = {"linux": {"a": "[x]", "app": "", "leaf": ""}}

    graph = build_graph(packages = packages, lock = lock, deps_without_extras = True)
    expect_no_cycle(env, graph)
    expect_closure(env, graph, "app", {"linux": ["a", "app", "leaf"]})
    for name in packages:
        expect_installed(env, graph, name)

_tests.append(_test_dependencies_without_extras_on_self_extras)

def _test_dependencies_without_extras_have_no_cycle_through_an_extra(env):
    packages = {
        "a": pkg(requires_dist = ["b; extra == 'test'"], provides_extra = ["test"]),
        "b": pkg(requires_dist = ["a"]),
        "user": pkg(requires_dist = ["a"]),
    }
    lock = {"linux": {"a": "[test]", "b": "", "user": ""}}

    expect_cycle(env, build_graph(packages = packages, lock = lock))

    # `b` depends on `a` without the extra that depends on `b`.
    graph = build_graph(packages = packages, lock = lock, deps_without_extras = True)
    expect_no_cycle(env, graph)
    expect_closure(env, graph, "a", {"linux": ["a", "b"]})
    expect_closure(env, graph, "b", {"linux": ["a", "b"]})
    expect_closure(env, graph, "user", {"linux": ["a", "user"]})
    for name in packages:
        expect_installed(env, graph, name)

_tests.append(_test_dependencies_without_extras_have_no_cycle_through_an_extra)

def _test_dependencies_without_extras_in_a_group(env):
    packages = {
        "a": pkg(requires_dist = ["b", "c; extra == 'x'"], provides_extra = ["x"]),
        "b": pkg(requires_dist = ["a"]),
        "c": pkg(),
        "user": pkg(requires_dist = ["a"]),
    }
    lock = {"linux": {"a": "[x]", "b": "", "c": "", "user": ""}}

    expect_cycle(env, build_graph(packages = packages, lock = lock, deps_without_extras = True))

    graph = build_graph(
        packages = packages,
        lock = lock,
        groups = {"g": ["a", "b"]},
        deps_without_extras = True,
    )
    expect_no_cycle(env, graph)

    # The group library has the members without extras, so the package
    # without extras of a member does not bring the locked extras.
    expect_closure(env, graph, "user", {"linux": ["a", "b", "user"]})
    expect_closure(env, graph, "a", {"linux": ["a", "b", "c"]})
    for name in packages:
        expect_contains_installed(env, graph, name)

_tests.append(_test_dependencies_without_extras_in_a_group)

def _test_pkg_without_extras(env):
    packages = {
        "app": pkg(requires_dist = ["lib", "tool[x]", "other[gone]"]),
        "big": pkg(),
        "lib": pkg(requires_dist = ["big; extra == 'all'"], provides_extra = ["all"]),
        "other": pkg(requires_dist = ["big; extra == 'more'"], provides_extra = ["gone", "more"]),
        "tool": pkg(
            requires_dist = ["tool_dep; extra == 'x'", "big; extra == 'y'"],
            provides_extra = ["x", "y"],
        ),
        "tool_dep": pkg(),
    }
    lock = {"linux": {
        "app": "",
        "big": "",
        "lib": "[all]",
        "other": "[more]",
        "tool": "[x,y]",
        "tool_dep": "",
    }}

    # The hub of a requirements file, where the dependencies that are written
    # without extras use the `pkg` targets.
    graph = build_graph(packages = packages, lock = lock)
    expect_no_cycle(env, graph)
    expect_closure(env, graph, "app", {"linux": ["app", "big", "lib", "other", "tool", "tool_dep"]})
    expect_closure(env, graph, "lib", {"linux": ["big", "lib"]})

    # The `pkg` targets do not have the locked extras, so only the extras
    # that the dependencies are written with are used.
    graph = build_graph(packages = packages, lock = lock, pkg_without_extras = True)
    expect_no_cycle(env, graph)
    expect_closure(env, graph, "app", {"linux": ["app", "lib", "other", "tool", "tool_dep"]})
    expect_closure(env, graph, "lib", {"linux": ["lib"]})
    expect_closure(env, graph, "lib", {"linux": ["big", "lib"]}, target = "[all]")
    for name in packages:
        expect_installed(env, graph, name)

_tests.append(_test_pkg_without_extras)

def _test_pkg_without_extras_in_a_group(env):
    packages = {
        "a": pkg(requires_dist = ["b", "c; extra == 'x'"], provides_extra = ["x"]),
        "b": pkg(requires_dist = ["a"]),
        "c": pkg(),
    }
    lock = {"linux": {"a": "[x]", "b": "", "c": ""}}

    graph = build_graph(
        packages = packages,
        lock = lock,
        groups = {"g": ["a", "b"]},
        pkg_without_extras = True,
    )
    expect_no_cycle(env, graph)
    expect_closure(env, graph, "a", {"linux": ["a", "b"]})
    expect_closure(env, graph, "a", {"linux": ["a", "b", "c"]}, target = "[x]")
    for name in packages:
        expect_installed(env, graph, name)

_tests.append(_test_pkg_without_extras_in_a_group)

def requirement_cycles_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
