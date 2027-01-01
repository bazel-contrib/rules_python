"""Find the dependency cycles between the packages of a uv.lock file.

Each cycle must be a group of `experimental_requirement_cycles`, because Bazel
does not support cycles in the build graph.
"""

import tomllib

# The sources of the packages of the workspace, which have no whl repository.
_LOCAL_SOURCES = ("editable", "virtual")


def _is_local(pkg: dict) -> bool:
    return any(source in pkg["source"] for source in _LOCAL_SOURCES)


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

    All extras of the lock file count, because the hub uses all of them, see
    `uv_lock_extras_map`. The markers are ignored, because a group is the same
    on all platforms.
    """
    local = set()
    for pkg in lock["package"]:
        if _is_local(pkg):
            local.add(pkg["name"])

    edges: dict[str, set[str]] = {}
    for pkg in lock["package"]:
        name = pkg["name"]
        if name in local:
            continue
        deps = list(pkg.get("dependencies", []))
        for extra_deps in pkg.get("optional-dependencies", {}).values():
            deps.extend(extra_deps)
        # All versions of a package are the same member of a group.
        package_edges = edges.setdefault(name, set())
        for dep in deps:
            if dep["name"] != name and dep["name"] not in local:
                package_edges.add(dep["name"])
    return edges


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
