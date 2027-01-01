"""Generate a synthetic uv.lock file for the hub graph benchmarks.

The lock is written to the standard output. It has N packages with extras,
cycles between the extras of a package, cycles between packages and packages
forked per platform, see README.md. `--cycles-out` writes the cycles between
packages as the JSON of the `experimental_requirement_cycles` of the hub.

Usage:

    gen_synth_lock.py [--forks-list-both] [--cycles-out=FILE] N > uv.lock
"""

import argparse
import dataclasses
import json
import random
import sys

_REGISTRY = 'source = { registry = "https://example.org/simple" }'
_HASH = "sha256:" + "1" * 64
_LINUX = "sys_platform == 'linux'"
_OTHER = "sys_platform != 'linux'"
_FORKS = (("1.0", _LINUX), ("2.0", _OTHER))

# The cycles between packages repeat every `_CYCLES_PERIOD` packages. Each
# starts at its offset and its packages are consecutive: the other
# dependencies are only on later packages, so no other package is a part of a
# cycle.
_CYCLES_PERIOD = 25
_RING_OFFSET = 0
_EXTRA_CYCLE_OFFSET = 6
_MARKER_CYCLE_OFFSET = 11
_STAR_OFFSET = 16
_RING_SIZE = 3
_STAR_SIZE = 6

# A `(dep, extra, marker)` dependency of a package or of its extra.
_Edge = tuple[str, str | None, str | None]


def _dep_lines(name, forked, extra, marker, fork, forks_list_both):
    """Return the dependency lines on a package, two for a forked package.

    Inside a fork, uv lists only the version of the same fork, unless
    `forks_list_both` is set.
    """
    extra_field = ""
    if extra:
        extra_field = ', extra = ["{}"]'.format(extra)
    if name not in forked:
        marker_field = ""
        if marker:
            marker_field = ', marker = "{}"'.format(marker)
        return ['{{ name = "{}"{}{} }}'.format(name, extra_field, marker_field)]

    if forks_list_both:
        fork = None
    lines = []
    for version, fork_marker in _FORKS:
        if fork and fork_marker != fork:
            continue
        if fork:
            dep_marker = marker
        elif marker:
            dep_marker = "{} and {}".format(marker, fork_marker)
        else:
            dep_marker = fork_marker
        marker_field = ""
        if dep_marker:
            marker_field = ', marker = "{}"'.format(dep_marker)
        lines.append(
            '{{ name = "{}", version = "{}", {}{}{} }}'.format(
                name, version, _REGISTRY, extra_field, marker_field
            )
        )
    return lines


def _set_dep(graph, name, dep, extra=None, marker=None):
    """Makes a package, or its extra, depend on another package only once."""
    all_deps = [graph.deps[name], *graph.optional.get(name, {}).values()]
    for deps in all_deps:
        deps[:] = [edge for edge in deps if edge[0] != dep]
    if extra:
        graph.optional[name][extra].append((dep, None, marker))
    else:
        graph.deps[name].append((dep, None, marker))


def _add_ring(graph, packages):
    """Adds a cycle a -> b -> c -> a."""
    for i, name in enumerate(packages):
        _set_dep(graph, name, packages[(i + 1) % len(packages)])


def _add_extra_cycle(graph, packages):
    """Adds a cycle a[e1] -> b -> a, e.g. `litellm` and `semantic-router`."""
    a, b = packages
    _set_dep(graph, a, b, extra="e1")
    _set_dep(graph, b, a)


def _add_marker_cycle(graph, packages):
    """Adds a cycle a -> b -> a that exists only on Linux."""
    a, b = packages
    _set_dep(graph, a, b, marker=_LINUX)
    _set_dep(graph, b, a)


def _add_star(graph, packages):
    """Adds cycles of a package with each other one, e.g. of old `sphinx`."""
    center = packages[0]
    for name in packages[1:]:
        _set_dep(graph, center, name)
        _set_dep(graph, name, center)


def _add_cycles(graph):
    """Adds the cycles between packages."""
    shapes = (
        (_RING_OFFSET, _RING_SIZE, _add_ring),
        (_EXTRA_CYCLE_OFFSET, 2, _add_extra_cycle),
        (_MARKER_CYCLE_OFFSET, 2, _add_marker_cycle),
        (_STAR_OFFSET, _STAR_SIZE, _add_star),
    )
    for period in range(0, len(graph.names), _CYCLES_PERIOD):
        for offset, size, add in shapes:
            packages = graph.names[period + offset : period + offset + size]
            if len(packages) == size:
                add(graph, packages)
                graph.cycles["cycle_" + packages[0]] = packages


def _graph(n):
    """Return the random dependency graph of `n` packages."""
    rng = random.Random(42)
    names = ["p{:04d}".format(i) for i in range(n)]
    graph = _Graph(
        names=names,
        forked=set(names[5::10]),
        with_extras=set(names[::3]) | set(names[_EXTRA_CYCLE_OFFSET::_CYCLES_PERIOD]),
    )
    for i, name in enumerate(names):
        later = names[i + 1 :]
        deps: list[_Edge] = []
        for dep in rng.sample(later, min(3, len(later))):
            marker = None
            if rng.random() < 0.2:
                marker = "sys_platform == 'win32'"
            deps.append((dep, None, marker))
        if name in graph.with_extras:
            deps.append((name, "e0", None))
            extras: dict[str, list[_Edge]] = {}
            for extra in ("e0", "e1", "e2"):
                extras[extra] = []
                for dep in rng.sample(later, min(2, len(later))):
                    extras[extra].append((dep, None, None))
            # A cycle between the extras of the package.
            extras["e1"].append((name, "e2", None))
            extras["e2"].append((name, "e1", None))
            extras["all"] = [(name, "e1", None), (name, "e2", None)]
            graph.optional[name] = extras
        graph.deps[name] = deps
    _add_cycles(graph)
    return graph


def _edge_lines(graph, edges, fork, forks_list_both):
    """Return the dependency lines of the edges of a package in a fork."""
    lines = []
    for dep, extra, marker in edges:
        lines.extend(
            _dep_lines(dep, graph.forked, extra, marker, fork, forks_list_both)
        )
    return lines


def _package_lines(graph, name, version, fork, forks_list_both):
    """Return the lines of a `[[package]]` table and its extras."""
    out = [
        "[[package]]",
        'name = "{}"'.format(name),
        'version = "{}"'.format(version),
        _REGISTRY,
    ]
    if fork:
        out.append('resolution-markers = ["{}"]'.format(fork))
    lines = _edge_lines(graph, graph.deps[name], fork, forks_list_both)
    if lines:
        out.append("dependencies = [")
        for line in lines:
            out.append("    {},".format(line))
        out.append("]")
    out.append(
        'wheels = [{{ url = "https://example.org/{}-{}-py3-none-any.whl", hash = "{}" }}]'.format(
            name, version, _HASH
        )
    )
    out.append("")
    if name not in graph.optional:
        return out
    out.append("[package.optional-dependencies]")
    for extra in sorted(graph.optional[name]):
        out.append("{} = [".format(extra))
        edges = graph.optional[name][extra]
        for line in _edge_lines(graph, edges, fork, forks_list_both):
            out.append("    {},".format(line))
        out.append("]")
    out.append("")
    return out


def generate(graph, forks_list_both):
    """Return the text of the lock of a graph."""
    out = [
        "# A synthetic lock of the hub graph benchmarks, see gen_synth_lock.py.",
        "version = 1",
        "revision = 3",
        'requires-python = ">=3.12"',
        "resolution-markers = [",
        '    "{}",'.format(_LINUX),
        '    "{}",'.format(_OTHER),
        "]",
        "",
    ]
    for name in graph.names:
        if name in graph.forked:
            for version, fork in _FORKS:
                out += _package_lines(graph, name, version, fork, forks_list_both)
        else:
            out += _package_lines(graph, name, "1.0", None, forks_list_both)

    out.append("[[package]]")
    out.append('name = "root"')
    out.append('version = "0.0.0"')
    out.append('source = { virtual = "." }')
    out.append("dependencies = [")
    for name in graph.names:
        extra = None
        if name in graph.with_extras:
            extra = "all"
        for line in _dep_lines(name, graph.forked, extra, None, None, False):
            out.append("    {},".format(line))
    out.append("]")
    return "\n".join(out) + "\n"


@dataclasses.dataclass
class _Graph:
    """The dependency graph of the synthetic packages."""

    # The names of the packages, in the order of the lock.
    names: list[str]
    # The packages with a version per fork.
    forked: set[str]
    # The packages with extras.
    with_extras: set[str]
    # The `(dep, extra, marker)` dependencies of each package.
    deps: dict[str, list[_Edge]] = dataclasses.field(default_factory=dict)
    # The packages of each dependency cycle between packages, by group name.
    cycles: dict[str, list[str]] = dataclasses.field(default_factory=dict)
    # The `(dep, extra, marker)` dependencies of each extra of each package.
    optional: dict[str, dict[str, list[_Edge]]] = dataclasses.field(
        default_factory=dict
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("packages", type=int, help="the number of packages")
    parser.add_argument(
        "--forks-list-both",
        action="store_true",
        help=(
            "list the dependencies on both versions of a forked package in "
            "each fork, with contradictory markers, which uv does not do"
        ),
    )
    parser.add_argument(
        "--cycles-out",
        help="the JSON file to write the cycles between packages to",
    )
    args = parser.parse_args()
    graph = _graph(args.packages)
    sys.stdout.write(generate(graph, args.forks_list_both))
    if args.cycles_out:
        with open(args.cycles_out, "w", encoding="utf-8") as f:
            json.dump(graph.cycles, f, indent=2, sort_keys=True)
            f.write("\n")


if __name__ == "__main__":
    main()
