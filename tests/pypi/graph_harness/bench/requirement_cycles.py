"""Find the dependency cycles between the packages of a uv.lock file.

Each cycle must be a group of `experimental_requirement_cycles`, because Bazel
does not support cycles in the build graph.
"""

import tomllib

# The sources of the packages of the workspace, which have no whl repository.
_LOCAL_SOURCES = ("editable", "virtual")

# The name of a package and one of its extras, or "" for the package itself.
_Node = tuple[str, str]


def _is_local(pkg: dict) -> bool:
    return any(source in pkg["source"] for source in _LOCAL_SOURCES)


def _dep_nodes(deps: list[dict]) -> set[_Node]:
    """Returns the packages and the extras of a list of dependencies."""
    nodes = set()
    for dep in deps:
        nodes.add((dep["name"], ""))
        for extra in dep.get("extra", []):
            nodes.add((dep["name"], extra))
    return nodes


def _reachable(edges: dict, starts: list) -> set:
    """Returns the nodes that can be reached from the start nodes."""
    seen = set(starts)
    todo = list(starts)
    while todo:
        for node in edges.get(todo.pop(), ()):
            if node not in seen:
                seen.add(node)
                todo.append(node)
    return seen


def _package_edges(lock: dict) -> dict[str, set[str]]:
    """Returns the packages with a wheel that each package depends on.

    Only the extras that the workspace requests, directly or not, count. The
    markers are ignored, because a group is the same on all platforms.
    """
    edges: dict[_Node, set[_Node]] = {}
    local = set()
    for pkg in lock["package"]:
        name = pkg["name"]
        # All versions of a package are the same member of a group.
        edges.setdefault((name, ""), set()).update(
            _dep_nodes(pkg.get("dependencies", []))
        )
        for extra, deps in pkg.get("optional-dependencies", {}).items():
            edges.setdefault((name, extra), set()).update(_dep_nodes(deps))
        if _is_local(pkg):
            local.add(name)
            for deps in pkg.get("dev-dependencies", {}).values():
                edges[(name, "")].update(_dep_nodes(deps))

    roots = [node for node in edges if node[0] in local]
    package_edges: dict[str, set[str]] = {}
    for node in _reachable(edges, roots):
        name, _ = node
        if name in local:
            continue
        deps = package_edges.setdefault(name, set())
        for dep, _ in edges.get(node, ()):
            if dep != name and dep not in local:
                deps.add(dep)
    return package_edges


def find_cycles(lock_text: str) -> list[list[str]]:
    """Returns the sorted packages of each dependency cycle of a uv.lock file.

    Cycles that share a package are one cycle, like the groups of
    `experimental_requirement_cycles`, which must be distinct. The cycles
    between the extras of one package do not need a group.
    """
    edges = _package_edges(tomllib.loads(lock_text))
    reverse: dict[str, set[str]] = {}
    for name, deps in edges.items():
        for dep in deps:
            reverse.setdefault(dep, set()).add(name)

    cycles = []
    done = set()
    for name in sorted(edges):
        if name in done:
            continue
        cycle = _reachable(edges, [name]) & _reachable(reverse, [name])
        done.update(cycle)
        if len(cycle) > 1:
            cycles.append(sorted(cycle))
    return cycles
