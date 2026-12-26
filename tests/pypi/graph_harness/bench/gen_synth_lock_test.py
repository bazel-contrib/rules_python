from tests.pypi.graph_harness.bench import gen_synth_lock


def test_cycles_of_three_packages():
    graph = gen_synth_lock._graph(60)

    for first in (0, 25, 50):
        a, b, c = graph.names[first : first + 3]
        for name, dep in ((a, b), (b, c), (c, a)):
            assert (dep, None, None) in graph.deps[name], (name, dep)
