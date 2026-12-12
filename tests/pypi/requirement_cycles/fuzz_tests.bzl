"""Deterministic fuzz tests for the dependency cycles between the PyPI packages.

Small random graphs of packages with extras and markers are created with a
seeded generator. The packages of each strongly connected component of the
union of the dependencies are put in a group, and the targets are expected to
have no cycles, no dangling labels and to bring at least what an installer
installs.
"""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load(
    ":graph.bzl",
    "PLATFORMS",
    "build_graph",
    "expect_contains_installed",
    "expect_no_cycle",
    "pkg",
)

# The number of the graphs that each test creates.
_GRAPHS = 100

# The markers that the requirements may have.
_MARKERS = ["", "sys_platform == 'linux'", "python_version < '3.12'"]

def _rand(state, n):
    """Return the next state of a linear congruential generator and a number below `n`."""
    state = (state * 1103515245 + 12345) % 2147483648
    return state, (state // 65536) % n

def _package_graph(state):
    """Return the next state and the packages, the lock and the groups of a graph."""
    state, n = _rand(state, 3)
    names = ["p{}".format(i) for i in range(n + 2)]

    provides = {}
    for name in names:
        state, has_extra = _rand(state, 2)
        provides[name] = ["x"] if has_extra else []

    requires = {name: [] for name in names}
    edges = {name: {} for name in names}
    for name in names:
        for dep in names:
            if dep == name:
                continue
            state, kind = _rand(state, 4)
            if kind == 0:
                continue
            line = dep
            if kind == 2 and provides[dep]:
                line += "[x]"
            state, marker = _rand(state, len(_MARKERS) + 1)
            if marker == len(_MARKERS):
                # Only the extra of the package uses the dependency.
                if not provides[name]:
                    continue
                line += "; extra == 'x'"
            elif _MARKERS[marker]:
                line += "; " + _MARKERS[marker]
            requires[name].append(line)
            edges[name][dep] = None

    packages = {
        name: pkg(requires_dist = requires[name], provides_extra = provides[name])
        for name in names
    }

    groups = _groups(names, edges)
    members = {}
    for group in groups.values():
        members.update({name: None for name in group})

    # The members of a group are the packages without extras, so the
    # dependencies of the locked extras of the other members would be
    # missing, see `_test_members_that_depend_on_extras`.
    lock = {}
    for platform in PLATFORMS:
        lock[platform] = {}
        for name in names:
            state, with_extra = _rand(state, 2)
            locked_extra = with_extra and provides[name] and name not in members
            lock[platform][name] = "[x]" if locked_extra else ""

    return state, packages, lock, groups

def _reachable(edges, start):
    """Return the nodes that can be reached from the start node."""
    seen = {start: None}
    queue = [start]
    for _ in range(len(edges) + 1):
        next_queue = []
        for node in queue:
            for dep in edges[node]:
                if dep not in seen:
                    seen[dep] = None
                    next_queue.append(dep)
        queue = next_queue
    return seen

def _groups(names, edges):
    """Return the strongly connected components with more than one package."""
    reachable = {name: _reachable(edges, name) for name in names}
    groups = {}
    done = {}
    for name in names:
        if name in done:
            continue
        members = [
            other
            for other in names
            if other in reachable[name] and name in reachable[other]
        ]
        for member in members:
            done[member] = None
        if len(members) > 1:
            groups["g_" + name] = members
    return groups

def _test_fuzz(env, legacy):
    state = 42
    for _ in range(_GRAPHS):
        state, packages, lock, groups = _package_graph(state)
        graph = build_graph(packages = packages, lock = lock, groups = groups, legacy = legacy)
        expect_no_cycle(env, graph)
        for name in packages:
            expect_contains_installed(env, graph, name)

def _test_fuzz_hub(env):
    _test_fuzz(env, legacy = False)

def _test_fuzz_legacy(env):
    _test_fuzz(env, legacy = True)

def fuzz_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = [_test_fuzz_hub, _test_fuzz_legacy])
