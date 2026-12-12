"""Tests that the targets of the packages and their extras have no cycles.

`bazel query` follows all of the branches of the `select` expressions, so a
dependency cycle that is only there on some platforms breaks it on all of
them. The tests create the targets of the whl repositories, of the hub and
of the group libraries and check the graph with all of the branches.
"""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private/pypi:pkg_aliases.bzl", "pkg_aliases")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:whl_config_setting.bzl", "whl_config_setting")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:whl_library_deps_targets.bzl", "whl_library_deps_targets")  # buildifier: disable=bzl-visibility

_tests = []

_PLATFORMS = ["linux_x86_64", "osx_aarch64"]

def _pkg(requires_dist = [], provides_extra = [], extras = {}):
    """A package in the lock file.

    Args:
        requires_dist: the `Requires-Dist` of the package.
        provides_extra: the `Provides-Extra` of the package.
        extras: the extras that the lock file requests for each platform.

    Returns:
        A struct.
    """
    return struct(
        requires_dist = requires_dist,
        provides_extra = provides_extra,
        extras = {p: extras.get(p, []) for p in _PLATFORMS},
    )

def _all_extras(pkg):
    extras = {}
    for platform_extras in pkg.extras.values():
        for extra in platform_extras:
            extras[extra] = None
    return sorted(extras)

def _whl_kwargs(packages):
    # The extras are not passed to the whl repositories, they get the extras
    # that are requested in the hub from its `config.bzl`.
    return {
        # The dependencies use the extras from the `Requires-Dist`.
        "deps_with_extras": True,
        "hub_extras": {name: _all_extras(pkg) for name, pkg in packages.items()},
        "include": packages.keys(),
    }

def _all_branches(values, **_):
    ret = []
    for value in values.values():
        if type(value) == type([]):
            ret.extend(value)
        else:
            ret.append(value)
    return ret

def _set_edges(edges, package, name, deps):
    """Record the dependencies of the target that are labels.

    Args:
        edges: the graph to add to.
        package: the label of the package of the target without the name.
        name: the name of the target.
        deps: a label or a list of labels, which can be relative.
    """
    labels = []
    for dep in deps if type(deps) == type([]) else [deps]:
        dep = str(dep)
        if dep.startswith(":"):
            labels.append(package + dep)
        elif dep.startswith("@") or dep.startswith("//"):
            labels.append(dep)
    edges["{}:{}".format(package, name)] = labels

def _graph(packages, groups = {}):
    """Create the targets and return their dependencies.

    Args:
        packages: {type}`dict[str, struct]` the packages by name, see `_pkg`.
        groups: {type}`dict[str, list[str]]` the dependency groups.

    Returns:
        {type}`dict[str, list[str]]` the labels of the dependencies of each
        target with all of the branches of the `select` expressions.
    """
    edges = {}
    group_names = {}
    for group, members in groups.items():
        for member in members:
            group_names[member] = group
        edges["//_groups:{}_pkg".format(group)] = [
            "@pypi//{}:_pkg".format(member)
            for member in members
        ]

    for pkg_name, pkg in packages.items():
        repo = "@repo_{}//".format(pkg_name)
        hub = "@pypi//{}".format(pkg_name)
        group = group_names.get(pkg_name)

        whl_library_deps_targets(
            name = pkg_name + "-1.0-py3-none-any.whl",
            metadata_name = pkg_name,
            requires_dist = pkg.requires_dist,
            provides_extra = pkg.provides_extra,
            dep_template = "@pypi//{name}:{target}",
            group_name = group,
            group_deps = groups.get(group, []),
            repo = None,
            aliases = {},
            native = struct(
                filegroup = lambda **_: None,
                alias = lambda *, name, actual, **_: _set_edges(edges, repo, name, actual),
            ),
            rules = struct(
                py_library = lambda *, name, deps, **_: _set_edges(edges, repo, name, deps),
                env_marker_setting = lambda **_: None,
                warn = lambda _: None,
                select = _all_branches,
            ),
            **_whl_kwargs(packages)
        )
        pkg_aliases(
            name = pkg_name,
            actual = {
                whl_config_setting(
                    version = "3.12",
                    target_platforms = ["cp312_" + platform],
                    extras = extras,
                ): "repo_" + pkg_name
                for platform, extras in pkg.extras.items()
            },
            group_name = group,
            native = struct(
                alias = lambda *, name, actual, **_: _set_edges(edges, hub, name, actual),
            ),
            rules = struct(
                py_library = lambda *, name, deps, **_: _set_edges(edges, hub, name, deps),
            ),
            select = _all_branches,
        )

    return edges

def _find_cycle(edges):
    """Return the first dependency cycle that is found or an empty list."""
    done = {}
    for root in edges:
        if root in done:
            continue

        # The nodes on the path from the root and the index of the next
        # dependency to visit for each of them.
        path = [root]
        next_dep = {root: 0}
        for _ in range(len(edges) * len(edges) + 1):
            if not path:
                break
            node = path[-1]
            deps = edges.get(node, [])
            if next_dep[node] >= len(deps):
                done[node] = None
                next_dep.pop(node)
                path.pop()
                continue

            dep = deps[next_dep[node]]
            next_dep[node] += 1
            if dep in next_dep:
                return path[path.index(dep):] + [dep]
            if dep not in done:
                next_dep[dep] = 0
                path.append(dep)

    return []

def _expect_cycle(env, packages, groups, want):
    edges = _graph(packages, groups)

    # The graph has the targets that the test is about.
    env.expect.that_collection(edges.keys()).contains_at_least([
        "@pypi//foo:pkg",
        "@repo_foo//:pkg",
    ])
    cycle = _find_cycle(edges)
    env.expect.where(
        groups = groups,
        cycle = " -> ".join(cycle),
    ).that_bool(bool(cycle)).equals(want)

def _test_members_with_extras(env):
    packages = {
        "bar": _pkg(
            requires_dist = ["foo", "qux; extra == 'x'"],
            provides_extra = ["x"],
            extras = {"linux_x86_64": ["x"], "osx_aarch64": ["x"]},
        ),
        "baz": _pkg(),
        "foo": _pkg(
            requires_dist = ["bar", "baz; extra == 'a'"],
            provides_extra = ["a", "b"],
            extras = {"linux_x86_64": ["a", "b"], "osx_aarch64": ["a"]},
        ),
        "qux": _pkg(),
    }

    # The packages depend on each other, so they need a group.
    _expect_cycle(env, packages, {}, True)
    _expect_cycle(env, packages, {"g": ["foo", "bar"]}, False)

_tests.append(_test_members_with_extras)

def _test_member_with_extra_on_one_platform(env):
    packages = {
        "bar": _pkg(requires_dist = ["foo"]),
        "baz": _pkg(),
        "foo": _pkg(
            requires_dist = ["bar", "baz; extra == 'a'"],
            provides_extra = ["a"],
            extras = {"linux_x86_64": ["a"]},
        ),
    }

    _expect_cycle(env, packages, {}, True)
    _expect_cycle(env, packages, {"g": ["foo", "bar"]}, False)

_tests.append(_test_member_with_extra_on_one_platform)

def _test_cycle_on_one_platform(env):
    packages = {
        "bar": _pkg(requires_dist = ["foo"]),
        "foo": _pkg(
            requires_dist = ["bar; sys_platform == 'win32'", "bar; extra == 'a'"],
            provides_extra = ["a"],
            extras = {"osx_aarch64": ["a"]},
        ),
    }

    # The cycle is only there on some platforms, but all of the branches of
    # the `select` expressions are followed.
    _expect_cycle(env, packages, {}, True)
    _expect_cycle(env, packages, {"g": ["foo", "bar"]}, False)

_tests.append(_test_cycle_on_one_platform)

def _test_no_cycle_without_group(env):
    packages = {
        "bar": _pkg(),
        "foo": _pkg(
            requires_dist = ["bar; extra == 'a'"],
            provides_extra = ["a"],
            extras = {"linux_x86_64": ["a"]},
        ),
    }

    _expect_cycle(env, packages, {}, False)

_tests.append(_test_no_cycle_without_group)

def _test_members_that_depend_on_extras(env):
    packages = {
        "bar": _pkg(
            requires_dist = ["foo[a]", "qux; extra == 'x'"],
            provides_extra = ["x"],
            extras = {"linux_x86_64": ["x"]},
        ),
        "baz": _pkg(),
        "foo": _pkg(
            requires_dist = ["bar[x]; sys_platform == 'linux'", "baz; extra == 'a'"],
            provides_extra = ["a"],
            extras = {"linux_x86_64": ["a"], "osx_aarch64": ["a"]},
        ),
        "qux": _pkg(),
    }

    _expect_cycle(env, packages, {}, True)
    _expect_cycle(env, packages, {"g": ["foo", "bar"]}, False)

_tests.append(_test_members_that_depend_on_extras)

def extras_graph_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
