"""Pure-Starlark transitive wheel closure hashing and multi-hub filtering."""

load("//python/private:normalize_name.bzl", "normalize_name")

def compute_hub_closure_keys(
        *,
        packages,
        python_version_tag,
        freethreaded,
        target_platform,
        whl_modifications = {},
        whl_overrides = {}):
    """Compute transitive closure keys for shareable wheels in a hub slice.

    Args:
        packages: `dict[str, struct]` package name to metadata struct with
            `filename`, `whl_sha256`, `deps`, and `extras`.
        python_version_tag: `str` compact Python minor tag (e.g. `"312"`).
        freethreaded: `bool` whether free-threaded Python ABI is active.
        target_platform: `str` target platform string for this slice.
        whl_modifications: `dict[str, object]` per-package wheel modifications.
        whl_overrides: `dict[str, object]` per-package wheel overrides.

    Returns:
        `dict[str, struct]` mapping normalized untainted package names to
        `struct(closure_key, repo_name, dep_map)`.
    """
    norm_packages = {}
    for raw_pkg, node in packages.items():
        pkg = normalize_name(raw_pkg)
        norm_packages[pkg] = None if pkg in norm_packages else node

    tainted_overrides = (
        {normalize_name(k): True for k in whl_modifications} |
        {normalize_name(k): True for k in whl_overrides}
    )
    ft_tag = "ft1" if freethreaded else "ft0"

    results = {}
    norm_deps_by_pkg = {}
    total_edges = 0
    sorted_pkgs = sorted(norm_packages)
    for pkg in sorted_pkgs:
        node = norm_packages[pkg]
        if (
            node == None or
            pkg in tainted_overrides or
            not node.filename or
            not node.filename.endswith(".whl") or
            not node.whl_sha256
        ):
            results[pkg] = None
            continue
        deps = sorted({
            normalize_name(d): None
            for d in (node.deps or [])
            if normalize_name(d) != pkg
        })
        norm_deps_by_pkg[pkg] = deps
        total_edges += len(deps)

    stack = [(pkg, False) for pkg in reversed(sorted_pkgs) if pkg not in results]
    visiting = {}

    # Each package can be pushed once initially, once as a post-order frame,
    # and once per incoming dependency edge.
    max_steps = 2 * len(norm_packages) + total_edges + 1

    for _ in range(max_steps):
        if not stack:
            break
        pkg, is_post = stack.pop()
        if is_post:
            visiting.pop(pkg, None)
            if pkg in results:
                continue
            node = norm_packages[pkg]
            child_sigs = []
            dep_map = {}
            tainted = False
            for dep_norm in norm_deps_by_pkg[pkg]:
                child_res = results.get(dep_norm)
                if child_res == None:
                    tainted = True
                    break
                child_sigs.append("{}:{}".format(dep_norm, child_res.closure_key))
                dep_map[dep_norm] = "@{}//:{{target}}".format(child_res.repo_name)
            if tainted:
                results[pkg] = None
                continue

            extras_str = ",".join(
                sorted({normalize_name(e): None for e in (node.extras or [])}),
            )
            payload = "|".join([
                "v1",
                python_version_tag,
                ft_tag,
                target_platform,
                pkg,
                node.whl_sha256,
                extras_str,
                ";".join(child_sigs),
            ])
            key = ("%x" % (0x100000000 | (hash(payload) & 0xffffffff)))[1:]
            results[pkg] = struct(
                # str: 8-character lowercase hex digest of the transitive closure.
                closure_key = key,
                # dict[str, str]: normalized direct dep name to spoke target template.
                dep_map = dep_map,
                # str: shared spoke repository name for this package closure.
                repo_name = "pypi_shared_{}_{}_{}".format(
                    python_version_tag,
                    pkg,
                    key,
                ),
            )
            continue

        if pkg in results:
            continue
        if pkg in visiting:
            results[pkg] = None
            continue

        tainted = False
        unvisited_deps = []
        for dep_norm in norm_deps_by_pkg[pkg]:
            if dep_norm not in norm_packages or dep_norm in visiting:
                tainted = True
                break
            if dep_norm in results:
                if results[dep_norm] == None:
                    tainted = True
                    break
            else:
                unvisited_deps.append(dep_norm)

        if tainted:
            results[pkg] = None
        else:
            visiting[pkg] = True
            stack.append((pkg, True))
            for dep_norm in reversed(unvisited_deps):
                stack.append((dep_norm, False))

    if stack:
        fail(
            "Exceeded max DFS steps ({}) computing PyPI closure keys".format(
                max_steps,
            ),
        )

    return {pkg: entry for pkg, entry in results.items() if entry != None}

def filter_multi_hub_closures(per_hub_closures):
    """Filter shared spoke repo names referenced by at least 2 distinct hubs.

    Args:
        per_hub_closures: `dict[str, list[dict[str, struct]]]` hub name to
            list of per-slice closure dicts returned by
            `compute_hub_closure_keys`.

    Returns:
        `dict[str, bool]` mapping each multi-hub `repo_name` to `True`.
    """
    hub_counts = {}
    for hub_slices in per_hub_closures.values():
        hub_repos = {}
        for slice_closures in hub_slices:
            for entry in slice_closures.values():
                hub_repos[entry.repo_name] = True
        for repo_name in hub_repos:
            hub_counts[repo_name] = hub_counts.get(repo_name, 0) + 1

    return {
        repo_name: True
        for repo_name, count in hub_counts.items()
        if count >= 2
    }
