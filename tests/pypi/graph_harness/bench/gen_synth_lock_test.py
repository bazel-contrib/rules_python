import pytest

from tests.pypi.graph_harness.bench import gen_synth_lock, requirement_cycles


def _edges(graph, name, dep):
    """Returns the `(extra, marker)` of the dependencies of a package on another."""
    edges = [(None, marker) for d, _, marker in graph.deps[name] if d == dep]
    for extra, deps in graph.optional.get(name, {}).items():
        edges += [(extra, marker) for d, _, marker in deps if d == dep]
    return edges


@pytest.mark.parametrize("first", [0, 25, 50])
def test_cycle_shapes(first):
    graph = gen_synth_lock._graph(75)
    names = graph.names[first : first + 25]

    a, b, c = names[0:3]
    for name, dep in ((a, b), (b, c), (c, a)):
        assert _edges(graph, name, dep) == [(None, None)]

    # Only the extra closes the cycle.
    a, b = names[6:8]
    assert _edges(graph, a, b) == [("e1", None)]
    assert _edges(graph, b, a) == [(None, None)]

    # The cycle exists only on Linux.
    a, b = names[11:13]
    assert _edges(graph, a, b) == [(None, "sys_platform == 'linux'")]
    assert _edges(graph, b, a) == [(None, None)]

    center, *others = names[16:22]
    for name in others:
        assert _edges(graph, center, name) == [(None, None)]
        assert _edges(graph, name, center) == [(None, None)]


@pytest.mark.parametrize("forks_list_both", [False, True])
def test_cycles_are_the_cycles_of_the_lock(forks_list_both):
    graph = gen_synth_lock._graph(60)

    lock = gen_synth_lock.generate(graph, forks_list_both)

    assert requirement_cycles.find_cycles(lock) == sorted(
        sorted(packages) for packages in graph.cycles.values()
    )
