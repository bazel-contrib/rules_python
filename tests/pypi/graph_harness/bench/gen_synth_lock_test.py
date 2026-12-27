import pytest

from tests.pypi.graph_harness.bench import gen_synth_lock


def test_cycles_of_three_packages():
    graph = gen_synth_lock._graph(60)

    for first in (0, 25, 50):
        a, b, c = graph.names[first : first + 3]
        for name, dep in ((a, b), (b, c), (c, a)):
            assert (dep, None, None) in graph.deps[name], (name, dep)


def _reachable(edges, start):
    """Returns the packages that a package depends on, transitively."""
    seen = set()
    todo = [start]
    while todo:
        for dep in edges[todo.pop()]:
            if dep not in seen:
                seen.add(dep)
                todo.append(dep)
    return seen


@pytest.mark.parametrize("n", [60, 200])
def test_cycles_are_all_cycles_between_packages(n):
    graph = gen_synth_lock._graph(n)
    edges = {}
    for name in graph.names:
        deps = list(graph.deps[name])
        for extra_deps in graph.optional.get(name, {}).values():
            deps.extend(extra_deps)
        # A dependency on an extra of the same package is not a cycle between
        # packages.
        edges[name] = {dep for dep, _, _ in deps if dep != name}
    reachable = {name: _reachable(edges, name) for name in graph.names}

    cycles = set()
    for name in graph.names:
        if name in reachable[name]:
            members = [dep for dep in reachable[name] if name in reachable[dep]]
            cycles.add(tuple(sorted(members)))

    assert cycles
    assert sorted(cycles) == sorted(tuple(c) for c in graph.cycles.values())
