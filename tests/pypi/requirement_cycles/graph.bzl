"""Helpers to test the dependency graph of the targets of the PyPI packages.

The targets of the whl repositories, of the hub repository and of the
libraries of the `experimental_requirement_cycles` groups are created with the
real macros from a small model of a lock file and their dependencies are
recorded instead of creating the targets. The graph has the dependencies of
all of the branches of the `select` expressions, which is what `bazel query`
sees, so a dependency cycle on a single platform is a cycle in the graph. The
conditions are kept, so that the packages that a target brings on a platform
can be compared with what an installer would install.
"""

load("@bazel_skylib//lib:types.bzl", "types")
load("//python/private:normalize_name.bzl", "normalize_name")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:generate_group_library_build_bazel.bzl", "group_library")  # buildifier: disable=bzl-visibility
load(
    "//python/private/pypi:labels.bzl",
    "DATA_LABEL",
    "DIST_INFO_LABEL",
    "EXTRACTED_WHEEL_FILES",
    "NO_MATCH_ERROR_LABEL",
    "PY_LIBRARY_PUBLIC_LABEL",
    "PY_SRCS_LABEL",
    "WHEEL_FILE",
    "extra_label",
    "group_members",
    "group_name_by_package",
    "group_nodes",
    "whl_extra_label",
)  # buildifier: disable=bzl-visibility
load("//python/private/pypi:pep508_env.bzl", pep508_env = "env")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:pep508_evaluate.bzl", "evaluate")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:pep508_requirement.bzl", "requirement")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:pkg_aliases.bzl", "DEFAULT_EXTRAS_NONE", "pkg_aliases")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:whl_config_setting.bzl", "whl_config_setting")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:whl_library_deps_targets.bzl", "whl_library_deps_targets")  # buildifier: disable=bzl-visibility

_DEFAULT = "//conditions:default"

# The label that is in the closure of a target on the platforms that the
# package of the target has no wheel for.
NO_MATCH = "<no match>"

# The targets of the whl repositories that are not created by the macros.
_LEAVES = [
    # keep-sorted start
    DATA_LABEL,
    DIST_INFO_LABEL,
    EXTRACTED_WHEEL_FILES,
    PY_SRCS_LABEL,
    WHEEL_FILE,
    # keep-sorted end
]

# The hub, the whl repositories with a hub and the ones without it.
_MODEL_REPO_PREFIXES = [
    # keep-sorted start
    "@pip_",
    "@pypi//",
    "@repo_",
    # keep-sorted end
]

def _platform(python_version, os, arch):
    """Build a platform descriptor for marker evaluation and config settings.

    Args:
        python_version: {type}`str` major.minor Python version.
        os: {type}`str` target operating system name.
        arch: {type}`str` target CPU architecture name.

    Returns:
        {type}`struct` platform descriptor with config suffix and PEP 508 env.
    """
    return struct(
        # str: major.minor Python version for this platform.
        python_version = python_version,
        # str: platform config suffix (for example, `cp312_linux_x86_64`).
        config = "cp{}_{}_{}".format(python_version.replace(".", ""), os, arch),
        # dict[str, str]: PEP 508 environment markers for this platform.
        env = pep508_env(
            os = os,
            arch = arch,
            python_version = python_version + ".0",
        ),
    )

PLATFORMS = {
    # keep-sorted start
    "linux": _platform("3.12", "linux", "x86_64"),
    "linux_py311": _platform("3.11", "linux", "x86_64"),
    "osx": _platform("3.12", "osx", "aarch64"),
    "windows": _platform("3.12", "windows", "x86_64"),
    # keep-sorted end
}

def pkg(requires_dist = [], provides_extra = []):
    """A version of a package.

    Args:
        requires_dist: {type}`list[str]` the `Requires-Dist` of the package.
        provides_extra: {type}`list[str]` the `Provides-Extra` of the package.

    Returns:
        A struct with the `versions` of the package, which is version `1.0`.
    """
    return struct(
        # dict[str, struct]: version string mapped to package metadata struct.
        versions = {
            "1.0": struct(
                # list[str]: `Requires-Dist` entries for this version.
                requires_dist = requires_dist,
                # list[str]: `Provides-Extra` names for this version.
                provides_extra = provides_extra,
            ),
        },
    )

def pkg_versions(versions):
    """A package with several versions.

    Args:
        versions: {type}`dict[str, struct]` the versions mapped to the values
            returned by `pkg`.

    Returns:
        A struct like `pkg` returns.
    """
    return struct(
        # dict[str, struct]: version string mapped to package metadata struct.
        versions = {
            version: value.versions["1.0"]
            for version, value in versions.items()
        },
    )

def _versions(packages):
    """Return the packages indexed by normalized name and version.

    Args:
        packages: {type}`dict[str, struct]` package definitions from `pkg` or
            `pkg_versions`.

    Returns:
        {type}`dict[str, dict[str, struct]]` normalized package name to version
        metadata map.
    """
    return {
        normalize_name(name): value.versions
        for name, value in packages.items()
    }

def _locked(versions, lock):
    """Return the locked version and extras of the packages for each platform.

    Args:
        versions: {type}`dict[str, dict[str, struct]]` the packages.
        lock: {type}`dict[str, dict[str, str]] | None` the platform names to
            the locked packages, where the value is the version, the extras
            or both, e.g. `1.0`, `[a,b]` or `1.0[a,b]`. All of the packages
            are locked without extras on all of the platforms by default.

    Returns:
        {type}`dict[str, dict[str, struct]]`
    """
    if lock == None:
        lock = {}
        for platform in PLATFORMS:
            lock[platform] = {name: "" for name in versions}

    ret = {}
    for platform, packages in lock.items():
        ret[platform] = {}
        for name, spec in packages.items():
            version, _, extras = spec.partition("[")
            raw_extras = extras.rstrip("]").split(",")
            extras = [
                normalize_name(e.strip())
                for e in raw_extras
                if e.strip()
            ]
            ret[platform][normalize_name(name)] = struct(
                # str: locked version string for this package.
                version = version or versions[normalize_name(name)].keys()[0],
                # tuple[str, ...]: sorted normalized extras locked for package.
                extras = tuple(sorted(extras)),
            )
    return ret

def _abs_label(package, raw_label):
    """Return the absolute label string for a label used inside `package`.

    Args:
        package: {type}`str` package label prefix without target name.
        raw_label: {type}`str | Label` target label to resolve.

    Returns:
        {type}`str` resolved absolute label string.
    """
    raw_label = str(raw_label)
    if raw_label.startswith(":"):
        return package + raw_label
    elif raw_label.startswith("//"):
        return package.partition("//")[0] + raw_label
    elif raw_label.startswith("@"):
        return raw_label
    else:
        return package + ":" + raw_label

def _is_modelled(target_label):
    """Tell if the label is in the hub or in a whl repository of the model.

    The other labels, e.g. the ones of `rules_python`, are left out of the
    graph. Their string form depends on bzlmod being enabled, so the
    repositories of the model are matched instead.

    Args:
        target_label: {type}`str` absolute label to check.

    Returns:
        {type}`bool` true if the label belongs to a modelled repository.
    """
    for prefix in _MODEL_REPO_PREFIXES:
        if target_label.startswith(prefix):
            return True
    return False

def _select(values, **_):
    """Return the values of all of the branches with their conditions.

    Args:
        values: {type}`dict[str | tuple[str, ...], str | list[str]]` select
            mapping passed by the real macros.
        **_: ignored kwargs such as `no_match_error`.

    Returns:
        {type}`list[struct]` flattened branch structs with conditions.
    """
    conditions = [k for k in values if k != _DEFAULT]
    ret = []
    for condition, value in values.items():
        for target_label in value if types.is_list(value) else [value]:
            ret.append(struct(
                # str | tuple[str, ...]: condition key for this branch.
                condition = condition,
                # list[str | tuple[str, ...]]: all non-default branch keys.
                conditions = conditions,
                # str: target label referenced by this branch.
                label = target_label,
            ))
    return ret

def _conditions(package, condition):
    """Resolve a single condition or tuple of OR-ed conditions.

    Args:
        package: {type}`str` package label prefix without target name.
        condition: {type}`str | tuple[str, ...]` select condition key.

    Returns:
        {type}`list[str]` resolved absolute condition labels.
    """
    if not types.is_tuple(condition):
        condition = (condition,)
    ret = []
    for c in condition:
        ret.append(_abs_label(package, c))
    return ret

def _add(graph, package, name, deps):
    """Record the dependencies of a target.

    Args:
        graph: the graph to add to.
        package: {type}`str` the label of the package without the target name.
        name: {type}`str` the name of the target.
        deps: {type}`list[str | struct]` labels and branches of a `select`,
            see `_select`.
    """
    if not types.is_list(deps):
        fail("Expected a list of dependencies, got: {}".format(deps))

    edges = []
    for dep in deps:
        # The edges of the labels that are not in a `select` hold on all of
        # the platforms.
        any_of = []
        none_of = []
        if types.is_string(dep):
            target_label = dep
        else:
            # A branch of a `select`, see `_select`.
            target_label = dep.label
            if dep.condition == _DEFAULT:
                for other in dep.conditions:
                    none_of.extend(_conditions(package, other))
            else:
                any_of = _conditions(package, dep.condition)

        target_label = _abs_label(package, target_label)
        if not _is_modelled(target_label):
            continue
        edges.append(struct(
            # str: resolved dependency target label.
            label = target_label,
            # list[str]: the conditions that the edge needs one of, or empty
            # if it does not need any.
            any_of = any_of,
            # list[str]: the conditions that must not hold, which are the
            # other branches for the `//conditions:default` branch.
            none_of = none_of,
        ))

    key = "{}:{}".format(package, name)
    if key in graph.edges:
        fail("The target {} is created twice".format(key))
    graph.edges[key] = edges

def _mocks(graph, package):
    """Build mocked `native` and `rules` structs that record target edges.

    Args:
        graph: {type}`struct` mutable graph state returned by `build_graph`.
        package: {type}`str` package label prefix without target name.

    Returns:
        {type}`tuple[struct, struct]` mocked `(native, rules)` structs.
    """

    def _alias(*, name, actual, **_):
        # The `actual` is a label or the branches of a `select`.
        _add(graph, package, name, [actual] if types.is_string(actual) else actual)

    def _filegroup(*, name, srcs = [], data = [], **_):
        _add(graph, package, name, srcs + data)

    def _py_library(*, name, srcs = [], deps = [], **_):
        _add(graph, package, name, srcs + deps)

    def _env_marker_setting(*, name, expression, **_):
        graph.settings["{}:is_{}_true".format(package, name)] = expression

    native = struct(
        # function: mock `native.alias` recording edges into `graph`.
        alias = _alias,
        # function: mock `native.filegroup` recording edges into `graph`.
        filegroup = _filegroup,
    )
    rules = struct(
        # function: mock `py_library` recording edges into `graph`.
        py_library = _py_library,
        # function: mock `env_marker_setting` recording marker expressions.
        env_marker_setting = _env_marker_setting,
        # function: records the warnings into `graph`.
        warn = graph.warnings.append,
        # function: mock `select` preserving all branch conditions.
        select = _select,
    )
    return native, rules

def _whl_library(
        graph,
        *,
        package,
        name,
        version,
        pkg,
        extras,
        dep_template,
        group_name,
        groups,
        all_locked):
    """Instantiate mocked wheel library targets for a package version.

    Args:
        graph: {type}`struct` mutable graph state.
        package: {type}`str` wheel repository package prefix.
        name: {type}`str` normalized package name.
        version: {type}`str` locked package version.
        pkg: {type}`struct` package version metadata.
        extras: {type}`tuple[str, ...] | list[str]` locked extras for package.
        dep_template: {type}`str` label template for wheel dependencies.
        group_name: {type}`str | None` cycle group name, if any.
        groups: {type}`dict[str, list[str]]` cycle group definitions.
        all_locked: {type}`dict[str, None]` the packages that are locked on
            any platform, which are the packages of the hub.
    """
    native, rules = _mocks(graph, package)
    whl_library_deps_targets(
        name = "{}-{}-py3-none-any.whl".format(name, version),
        metadata_name = name,
        requires_dist = pkg.requires_dist,
        provides_extra = pkg.provides_extra,
        # The extras are only passed to the whl repositories without a hub,
        # which selects the targets of the extras that are in its
        # `config.bzl` otherwise.
        extras = list(extras),
        hub_extras = graph.hub_extras,
        # The dependencies use the extras in the `Requires-Dist` that are
        # locked, which the hub or the config repository of `WORKSPACE`
        # have.
        deps_with_extras = True,
        include = all_locked.keys(),
        deps_without_extras = graph.deps_without_extras,
        dep_template = dep_template,
        group_name = group_name,
        group_deps = groups.get(group_name, []),
        repo = None,
        aliases = {},
        native = native,
        rules = rules,
    )

def _hub_package(graph, *, name, repos, group_name, groups):
    """Instantiate mocked hub package alias targets for a package.

    Args:
        graph: {type}`struct` mutable graph state.
        name: {type}`str` normalized package name.
        repos: {type}`dict[str, str]` platform name to wheel repo name map.
        group_name: {type}`str | None` cycle group name, if any.
        groups: {type}`dict[str, list[str]]` the members of the groups.
    """
    native, rules = _mocks(graph, "@pypi//" + name)
    markers = group_nodes(groups.get(group_name, [])).get(name, {})
    pkg_aliases(
        name = name,
        actual = {
            whl_config_setting(
                version = PLATFORMS[platform].python_version,
                target_platforms = [PLATFORMS[platform].config],
                # The hub selects the targets of the locked extras.
                extras = graph.locked[platform][name].extras,
            ): repo
            for platform, repo in repos.items()
        },
        group_name = group_name,
        group_extras = sorted(markers) or None,
        group_markers = {extra: marker for extra, marker in markers.items() if marker},
        native = native,
        rules = rules,
        select = _select,
    )

def _group_libraries(graph, *, package, repo_prefix, groups):
    """Record group `py_library` and wheel `filegroup` dependencies.

    Args:
        graph: {type}`struct` mutable graph state.
        package: {type}`str` groups package label prefix.
        repo_prefix: {type}`str` legacy repo prefix or empty string for hub.
        groups: {type}`dict[str, list[str]]` cycle group definitions.
    """
    for group_name, members in groups.items():
        lib = group_library(repo_prefix, group_name, members)
        for setting, expression in lib.settings.items():
            graph.settings["{}:is_{}_true".format(package, setting)] = expression
        lib_deps = list(lib.lib_deps)
        whl_deps = list(lib.whl_deps)
        for setting in lib.settings:
            condition = ":is_{}_true".format(setting)
            lib_deps.extend(_select({condition: lib.lib_select[setting], _DEFAULT: []}))
            whl_deps.extend(_select({condition: lib.whl_select[setting], _DEFAULT: []}))
        _add(graph, package, lib.name + "_pkg", lib_deps)
        _add(graph, package, lib.name + "_whl", whl_deps)

# The helper is called in the analysis tests and returns a struct instead of
# creating targets: the real macros that it calls get mocked `native` and
# `rules` structs, which record the targets in the graph.
# buildifier: disable=unnamed-macro
def build_graph(
        *,
        packages,
        lock = None,
        groups = {},
        legacy = False,
        deps_without_extras = False,
        pkg_without_extras = False):
    """Create the targets of the packages and return their dependencies.

    Args:
        packages: {type}`dict[str, struct]` the packages by name, created via
            `pkg` for single-version packages or `pkg_versions` for
            multi-version packages.
        lock: {type}`dict[str, dict[str, str]] | None` the packages that are
            locked for each platform in `PLATFORMS`, where the value is the
            version, the extras or both, e.g. `1.0`, `[a,b]` or `1.0[a,b]`.
            All of the packages are locked without extras on all of the
            platforms by default.
        groups: {type}`dict[str, list[str]]` the
            `experimental_requirement_cycles` value.
        legacy: {type}`bool` create the targets like the vendored
            `requirements.bzl` does, where there is no hub repository and a
            whl repository per package.
        deps_without_extras: {type}`bool` create the targets like the hub of
            a `uv.lock` file does, where the dependencies that are written
            without extras use the packages without extras.
        pkg_without_extras: {type}`bool` evaluate the targets with the
            `pypi_default_extras` flag set to `none`, where the `pkg` targets
            do not have the locked extras. The graph has the targets of both
            values of the flag.

    Returns:
        A struct with the graph to be used with the functions in this file.
        The labels of the packages are `@pypi//<name>:<target>` or
        `@pip_<name>//:<target>` in the legacy mode.
    """
    versions = _versions(packages)
    locked = _locked(versions, lock)
    graph = struct(
        # dict[str, list[struct]]: target labels mapped to dependency edge
        # structs with `label`, `condition`, and `others`.
        edges = {},
        # dict[str, str]: config setting labels mapped to marker expressions.
        settings = {},
        # dict[str, str]: whl repository labels mapped to package names.
        repos = {},
        # list[str]: the warnings that are printed when the targets are
        # created.
        warnings = [],
        # dict[str, dict[str, struct]]: normalized package names mapped to
        # version metadata structs.
        versions = versions,
        # dict[str, dict[str, struct]]: platform names mapped to locked package
        # version and extras structs.
        locked = locked,
        # bool: whether the graph models legacy vendored repos without a hub.
        legacy = legacy,
        deps_without_extras = deps_without_extras,
        pkg_without_extras = pkg_without_extras,
        # The extras of each package that are locked on any platform.
        hub_extras = {name: [] for name in versions},
    )
    for packages in locked.values():
        for name, locked_pkg in packages.items():
            for extra in locked_pkg.extras:
                if extra not in graph.hub_extras[name]:
                    graph.hub_extras[name].append(extra)

    all_locked = {}
    for platform_locked in locked.values():
        for name in platform_locked:
            all_locked[name] = None
    groups = _locked_groups(groups, all_locked)
    group_names = group_name_by_package(groups)

    if legacy:
        _legacy_repos(graph, all_locked = all_locked, groups = groups, group_names = group_names)
    else:
        _hub_repos(graph, all_locked = all_locked, groups = groups, group_names = group_names)
    return graph

def _locked_groups(groups, all_locked):
    """Return the normalized groups without the members that are not locked.

    Like the hub and `pip_parse`, the members of the packages that are not
    in the lock file are dropped.

    Args:
        groups: {type}`dict[str, list[str]]` the
            `experimental_requirement_cycles` value.
        all_locked: {type}`dict[str, None]` the packages that are locked on
            any platform.

    Returns:
        {type}`dict[str, list[str]]` the groups.
    """
    ret = {}
    for group_name, members in groups.items():
        ret[group_name] = []
        for member in group_members(members):
            if group_nodes([member]).keys()[0] in all_locked:
                ret[group_name].append(member)
    return ret

def _legacy_repos(graph, *, all_locked, groups, group_names):
    """Create the targets of a whl repository per package without a hub.

    Args:
        graph: {type}`struct` mutable graph state.
        all_locked: {type}`dict[str, None]` the packages that are locked on
            any platform.
        groups: {type}`dict[str, list[str]]` cycle group definitions.
        group_names: {type}`dict[str, str]` the packages to their groups.
    """
    for name in sorted(all_locked):
        extras = {}
        version = None
        for platform_locked in graph.locked.values():
            if name in platform_locked:
                version = platform_locked[name].version
                for extra in platform_locked[name].extras:
                    extras[extra] = None
        repo = "@pip_{}//".format(name)
        graph.repos[repo] = name
        _whl_library(
            graph,
            package = repo,
            name = name,
            version = version,
            pkg = graph.versions[name][version],
            extras = sorted(extras),
            dep_template = "@pip_{name}//:{target}",
            group_name = group_names.get(name),
            groups = groups,
            all_locked = all_locked,
        )
    _group_libraries(
        graph,
        package = "@pip__config//_groups",
        repo_prefix = "pip_",
        groups = groups,
    )

def _hub_repos(graph, *, all_locked, groups, group_names):
    """Create the targets of the whl repositories and of the hub.

    Args:
        graph: {type}`struct` mutable graph state.
        all_locked: {type}`dict[str, None]` the packages that are locked on
            any platform.
        groups: {type}`dict[str, list[str]]` cycle group definitions.
        group_names: {type}`dict[str, str]` the packages to their groups.
    """
    for name in sorted(all_locked):
        # The whl repositories for each platform.
        repos = {}
        for platform, platform_locked in graph.locked.items():
            if name not in platform_locked:
                continue

            locked_pkg = platform_locked[name]
            repo = "repo_{}_{}".format(name, locked_pkg.version.replace(".", "_"))
            repos[platform] = repo
            package = "@{}//".format(repo)
            if package in graph.repos:
                continue

            graph.repos[package] = name
            _whl_library(
                graph,
                package = package,
                name = name,
                version = locked_pkg.version,
                pkg = graph.versions[name][locked_pkg.version],
                extras = [],
                dep_template = "@pypi//{name}:{target}",
                group_name = group_names.get(name),
                groups = groups,
                all_locked = all_locked,
            )

        _hub_package(
            graph,
            name = name,
            repos = repos,
            group_name = group_names.get(name),
            groups = groups,
        )

    _group_libraries(
        graph,
        package = "@pypi//_groups",
        repo_prefix = "",
        groups = groups,
    )

def label(graph, name, target = PY_LIBRARY_PUBLIC_LABEL):
    """Return the label of the target of the package that the users depend on.

    Args:
        graph: the value returned by `build_graph`.
        name: {type}`str` the package name.
        target: {type}`str` the name of the target of the package.

    Returns:
        {type}`str` the label.
    """
    name = normalize_name(name)
    if graph.legacy:
        return "@pip_{}//:{}".format(name, target)
    return "@pypi//{}:{}".format(name, target)

def find_cycle(graph):
    """Return the first dependency cycle with all of the `select` branches.

    Args:
        graph: the value returned by `build_graph`.

    Returns:
        {type}`list[str]` the labels of the cycle or an empty list.
    """
    edges = graph.edges

    # Every target is pushed and popped once and every edge is looked at
    # once, so the search takes at most this many steps. The labels that are
    # not targets of the graph, e.g. the leaves, are never pushed.
    steps = 2
    for deps in edges.values():
        steps += len(deps) + 2
    done = {}
    for root in edges:
        if root in done:
            continue

        # The nodes on the path from the root and the index of the next
        # dependency to visit for each of them.
        path = [root]
        next_dep = {root: 0}
        for _ in range(steps):
            if not path:
                break
            node = path[-1]
            deps = edges.get(node, [])
            if next_dep[node] >= len(deps):
                done[node] = None
                next_dep.pop(node)
                path.pop()
                continue

            dep = deps[next_dep[node]].label
            next_dep[node] += 1
            if dep in next_dep:
                return path[path.index(dep):] + [dep]
            if dep in edges and dep not in done:
                next_dep[dep] = 0
                path.append(dep)

        if path:
            fail(
                "The cycle search did not finish, the bound of {} steps is too low".format(
                    steps,
                ),
            )

    return []

def dangling_labels(graph):
    """Return the dependencies that are not created by the macros.

    Args:
        graph: the value returned by `build_graph`.

    Returns:
        {type}`list[str]` the targets and their dependencies that do not exist.
    """
    ret = {}
    for target, edges in graph.edges.items():
        for edge in edges:
            if edge.label in graph.edges:
                continue
            repo, _, leaf = edge.label.partition(":")
            if leaf in _LEAVES and repo in graph.repos:
                continue
            ret["{} -> {}".format(target, edge.label)] = None
    return sorted(ret)

def _holds(graph, condition, platform):
    """Evaluate whether a single select condition holds on `platform`.

    Args:
        graph: {type}`struct` value returned by `build_graph`.
        condition: {type}`str` resolved config setting label.
        platform: {type}`struct` platform descriptor from `PLATFORMS`.

    Returns:
        {type}`bool` true if the condition matches `platform`.
    """
    if condition == DEFAULT_EXTRAS_NONE:
        return graph.pkg_without_extras
    if condition in graph.settings:
        return evaluate(graph.settings[condition], env = platform.env)

    prefix = "@pypi//_config:is_"
    if condition.startswith(prefix):
        # Either the Python version and the platform or only the version.
        setting = condition[len(prefix):]
        return setting in [platform.config, platform.config.partition("_")[0]]

    fail("Unknown select condition: {}".format(condition))

def _is_active(graph, edge, platform):
    """Return whether a dependency edge is active on `platform`.

    Args:
        graph: {type}`struct` value returned by `build_graph`.
        edge: {type}`struct` dependency edge from `graph.edges`.
        platform: {type}`struct` platform descriptor from `PLATFORMS`.

    Returns:
        {type}`bool` true if `edge` applies on `platform`.
    """
    for condition in edge.none_of:
        if _holds(graph, condition, platform):
            return False
    if not edge.any_of:
        return True
    for condition in edge.any_of:
        if _holds(graph, condition, platform):
            return True
    return False

def closure(graph, root, platform):
    """Return the packages that the target brings on the platform.

    Args:
        graph: the value returned by `build_graph`.
        root: {type}`str` the label of the target.
        platform: {type}`str` the name of the platform in `PLATFORMS`.

    Returns:
        {type}`list[str]` the sorted names of the packages. `NO_MATCH` is in
        the list if the build would fail, because a package has no wheel
        for the platform.
    """
    if root not in graph.edges:
        fail("No such target: {}, have: {}".format(root, sorted(graph.edges)))

    platform = PLATFORMS[platform]
    packages = {}
    seen = {root: None}
    queue = [root]
    for _ in range(len(graph.edges) + 1):
        if not queue:
            break
        next_queue = []
        for node in queue:
            for edge in graph.edges.get(node, []):
                if not _is_active(graph, edge, platform):
                    continue
                dep = edge.label
                repo, _, target = dep.partition(":")
                if repo in graph.repos and target in _LEAVES:
                    packages[graph.repos[repo]] = None
                elif target == NO_MATCH_ERROR_LABEL:
                    packages[NO_MATCH] = None
                elif dep not in seen:
                    seen[dep] = None
                    next_queue.append(dep)
        queue = next_queue

    return sorted(packages)

def installed(graph, name, platform):
    """Return the packages that an installer installs for the package.

    The package is installed with the extras that are locked for it on the
    platform. The dependencies of a package are the locked packages with the
    extras that are written in the `Requires-Dist` and are locked. The
    dependencies that are written without extras, or with the extras that
    are not locked, are installed with all of their locked extras, like `pip`
    does it with a requirements file. If the graph is created with
    `deps_without_extras`, they are installed without extras. If it is
    created with `pkg_without_extras`, the package itself is also installed
    without extras.

    Args:
        graph: the value returned by `build_graph`.
        name: {type}`str` the name of the package.
        platform: {type}`str` the name of the platform in `PLATFORMS`.

    Returns:
        {type}`list[str]` the sorted names of the packages.
    """
    locked = graph.locked[platform]
    env = PLATFORMS[platform].env
    name = normalize_name(name)

    # The packages and the extras that they are installed with.
    seen = {(name, () if graph.pkg_without_extras else locked[name].extras): None}
    queue = list(seen)
    steps = 1
    for locked_pkg in locked.values():
        steps += len(locked_pkg.extras) + 2
    for _ in range(steps):
        next_queue = []
        for node, extras in queue:
            pkg = graph.versions[node][locked[node].version]

            # The package may request its own extras, which the targets
            # resolve, e.g. `a[x]; extra != "never"`.
            extras = _self_extras(pkg, node, env, list(extras))
            for line in pkg.requires_dist:
                req = requirement(line)
                if req.name_ == node or req.name_ not in locked:
                    continue
                if req.marker and not _any_extra(req.marker, env, extras):
                    continue
                for dep in _installed_deps(graph, locked, req):
                    if dep not in seen:
                        seen[dep] = None
                        next_queue.append(dep)
        queue = next_queue

    return sorted({node: None for node, _ in seen})

def _installed_deps(graph, locked, req):
    """Return the package and the extras that a requirement installs.

    The extras that are locked on any platform are used like the hub does,
    which installs the package without the extra on the platforms that do
    not lock it.
    """
    deps = [
        (req.name_, (extra,) if extra in locked[req.name_].extras else ())
        for extra in req.extras
        if extra in graph.hub_extras[req.name_]
    ]
    if deps:
        return deps
    if graph.deps_without_extras or graph.pkg_without_extras:
        return [(req.name_, ())]
    return [(req.name_, locked[req.name_].extras)]

def _self_extras(pkg, name, env, extras):
    """Return the extras together with the extras that they request from the package."""
    extras = {e: None for e in extras}
    reqs = [requirement(line) for line in pkg.requires_dist]
    for _ in range(len(reqs) + 1):
        found = {}
        for req in reqs:
            if req.name_ != name:
                continue
            if req.marker and not _any_extra(req.marker, env, list(extras)):
                continue
            found.update({e: None for e in req.extras if e not in extras})
        if not found:
            break
        extras.update(found)
    return list(extras)

def _any_extra(marker, env, extras):
    """Return whether the marker holds for any of the extras.

    Args:
        marker: {type}`str` the marker of the requirement.
        env: {type}`dict[str, str]` the environment of the platform.
        extras: {type}`tuple[str, ...]` the extras, none means no extras.

    Returns:
        {type}`bool` true if the marker holds.
    """
    for extra in list(extras) or [""]:
        if evaluate(marker, env = env | {"extra": extra}):
            return True
    return False

def expect_no_cycle(env, graph):
    """Expect that there are no cycles and that all of the targets exist.

    The targets with the wheels are a part of the graph, and they are also
    expected to bring the wheels of the same packages as the libraries.

    Args:
        env: the test env.
        graph: the value returned by `build_graph`.
    """
    cycle = find_cycle(graph)
    env.expect.where(
        cycle = " -> ".join(cycle),
    ).that_bool(bool(cycle)).equals(False)
    env.expect.that_collection(dangling_labels(graph)).contains_exactly([])

    for platform, packages in graph.locked.items():
        for name in packages:
            for pkg_target, whl_target in _whl_targets(graph, name).items():
                env.expect.where(
                    target = label(graph, name, whl_target),
                    platform = platform,
                ).that_collection(
                    closure(graph, label(graph, name, whl_target), platform),
                ).contains_exactly(
                    closure(graph, label(graph, name, pkg_target), platform),
                )

def _whl_targets(graph, name):
    """Return the names of the libraries and of the targets with their wheels."""
    targets = {"pkg": "whl"}

    # The hub and the whl repositories without a hub have the targets for
    # the locked extras.
    for extra in [""] + graph.hub_extras[name]:
        targets[extra_label(extra)] = whl_extra_label(extra)
    return targets

def expect_cycle(env, graph):
    """Expect that there is a cycle, e.g. if the packages are not in a group.

    Args:
        env: the test env.
        graph: the value returned by `build_graph`.
    """
    env.expect.that_bool(bool(find_cycle(graph))).equals(True)

def expect_closure(env, graph, name, want, target = PY_LIBRARY_PUBLIC_LABEL):
    """Expect the packages that a target brings.

    Args:
        env: the test env.
        graph: the value returned by `build_graph`.
        name: {type}`str` the package name.
        want: {type}`dict[str, list[str]]` the platform names to the names of
            the packages, and `*` for all of the remaining platforms.
        target: {type}`str` the name of the target of the package.
    """
    want_by_platform = {}
    for platform, packages in want.items():
        if platform == "*":
            continue
        if platform not in PLATFORMS:
            fail("Unknown platform: {}".format(platform))
        want_by_platform[platform] = packages
    if "*" in want:
        for platform in PLATFORMS:
            want_by_platform.setdefault(platform, want["*"])

    root = label(graph, name, target)
    for platform, packages in want_by_platform.items():
        got = closure(graph, root, platform)
        env.expect.where(
            target = root,
            platform = platform,
        ).that_collection(got).contains_exactly(packages)

def expect_installed(env, graph, name):
    """Expect that the `pkg` target brings what an installer would install.

    Args:
        env: the test env.
        graph: the value returned by `build_graph`.
        name: {type}`str` the package name.
    """
    root = label(graph, name)
    for platform, packages in graph.locked.items():
        if normalize_name(name) not in packages:
            continue
        env.expect.where(
            target = root,
            platform = platform,
        ).that_collection(closure(graph, root, platform)).contains_exactly(
            installed(graph, name, platform),
        )

def expect_contains_installed(env, graph, name):
    """Expect that the `pkg` target brings at least what an installer would.

    The targets of the packages in a group bring the whole group, which can
    be more than what is installed, but nothing may be missing.

    Args:
        env: the test env.
        graph: the value returned by `build_graph`.
        name: {type}`str` the package name.
    """
    root = label(graph, name)
    for platform, packages in graph.locked.items():
        if normalize_name(name) not in packages:
            continue
        got = closure(graph, root, platform)

        # The target can only bring the packages if it can be built.
        env.expect.where(
            target = root,
            platform = platform,
        ).that_collection(got).not_contains(NO_MATCH)
        env.expect.where(
            target = root,
            platform = platform,
        ).that_collection(got).contains_at_least(
            installed(graph, name, platform),
        )
