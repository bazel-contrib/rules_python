"""Macro to generate all of the targets present in a {obj}`whl_library`."""

load("//python:py_library.bzl", "py_library")
load("//python/private:normalize_name.bzl", "normalize_name")
load(":env_marker_setting.bzl", "env_marker_setting")
load(
    ":labels.bzl",
    "DATA_LABEL",
    "DIST_INFO_LABEL",
    "EXTRACTED_WHEEL_FILES",
    "PY_LIBRARY_IMPL_LABEL",
    "PY_LIBRARY_PUBLIC_LABEL",
    "PY_SRCS_LABEL",
    "WHEEL_FILE",
    "WHEEL_FILE_IMPL_LABEL",
    "WHEEL_FILE_PUBLIC_LABEL",
    "extra_label",
    "whl_extra_label",
)
load(":pep508_deps.bzl", "deps", "deps_cache", "parse_requires_dist")

def _warn(msg):
    # buildifier: disable=print
    print(msg)

def whl_library_deps_targets(
        *,
        name = None,
        repo,
        aliases = None,
        metadata_name,
        requires_dist = [],
        provides_extra = None,
        extras = [],
        include = [],
        hub_extras = None,
        deps_with_extras = False,
        deps_without_extras = False,
        pkg_deprecation = None,
        group_deps = [],
        group_name = None,
        dep_template,
        tags = [],
        visibility = ["//visibility:public"],
        native = native,
        rules = struct(
            py_library = py_library,
            env_marker_setting = env_marker_setting,
            warn = _warn,
        )):
    """Create all of the whl_library targets.

    The hub repositories point to the following targets of a whl repository,
    so anything that is used instead of a whl repository needs to have them:
    * `pkg`, `[]`, `[<extra>]` and `whl`, which are created by this macro. The
      `[<extra>]` targets are created for all of the extras that are provided
      or requested and the `[]` target is always created.
    * `_whl[]` and `_whl[<extra>]`, which are the wheels of the `[]` and
      `[<extra>]` targets and their dependencies. The hub creates its `whl`
      target from them.
    * `srcs`, which this macro wraps and which can be any target with
      `PyInfo`, e.g. a rule that installs the wheel to a directory in a build
      action.
    * `whl_file`, `data`, `dist_info` and `extracted_whl_files`.

    Args:
        name: {type}`str` The wheel filename
        metadata_name: {type}`str` The package name as written in wheel
            `METADATA`.
        group_deps: {type}`list[str]` names of fellow members of the group (if
            any). These will be excluded from generated deps lists so as to avoid
            direct cycles. These dependencies will be provided at runtime by the
            group rules which wrap this library and its fellows together.
        requires_dist: {type}`list[str]` The list of `Requires-Dist` values from
            the whl `METADATA`. Optional because some packages don't have them.
        provides_extra: {type}`list[str] | None` The list of extras that the
            package provides. For each extra the `[<extra>]` target is created
            that includes the package and the dependencies of that extra.
            `None` means that the extras are not known, e.g. because the
            metadata of the package is not available when the targets are
            created, and then there are no warnings about the requested
            extras that are not provided.
        extras: {type}`list[str]` The list of requested extras. The `pkg`
            and `whl` targets include them, which is how the extras are used
            when there is no hub repository to select them, e.g. when using a
            vendored `requirements.bzl`. The `[<extra>]` targets are also
            created for the requested extras that the package does not
            provide and they are the same as the package without extras,
            because an unknown extra has no dependencies. A warning is
            printed for them, like `pip` does.
        include: {type}`list[str]` The list of packages to include.
        hub_extras: {type}`dict[str, list[str] | None] | None` The extras of
            each package that are available in the hub, which is the
            `packages` value of the hub `config.bzl`. A dependency on an
            extra that is not available uses the package without that extra
            and a warning is printed. The `[<extra>]` targets are created for
            the extras of this package, because the hub has aliases to them.
            A `None` value means that no extras are available.
        deps_with_extras: {type}`bool` Use the extras written in
            `requires_dist` for the dependencies, e.g. `bar[socks]` is a
            dependency on the `[socks]` target of `bar`. This needs
            `dep_template` to point to a hub repository, which has the
            `[<extra>]` targets for all of the extras in `hub_extras`. Without
            it the `pkg` targets of the dependencies are used, which include
            the extras from their requirement lines.
        deps_without_extras: {type}`bool` Use the `[]` targets for the
            dependencies that are written without extras in `requires_dist`,
            e.g. `Requires-Dist: bar` is a dependency on the `[]` target of
            `bar`, and for the dependencies on the extras that are not
            available. This needs `dep_template` to point to a hub
            repository, which is where the value comes from. Without it the
            `pkg` targets of the dependencies are used, which include all of
            the extras from their requirement lines.
        pkg_deprecation: {type}`str | None` The deprecation message of the
            `pkg` target. A hub passes no extras to its whl repositories, so
            their `pkg` is the package without extras and the users should
            depend on the hub or on the `[]` and `[<extra>]` targets instead.
            `alias` does not report its `deprecation`, so `pkg` is then a
            `py_library` that depends on the target of the requested extras.
        group_name: {type}`str | None` name of the dependency group (if any).
        dep_template: {type}`str | None` The dep_template to use.
        tags: {type}`list[str]` The tags set on the targets.
        repo: {type}`str | Label | None` The BUILD.bazel label to the parent
            repo that has the sources. If none, then will take the targets from
            the current dir.
        aliases: {type}`dict[str, str] | None` The list of aliases to create in
            the parent repo. If None, will create the default values. Empty list
            means no aliases.
        visibility: {type}`list[str]` The visibility of the targets.
        native: {type}`native` The native struct for overriding in tests.
        rules: {type}`struct` A struct with references to rules for creating
            targets and the `warn` function for printing the warnings. The
            tests can also pass the `select` function to inspect the
            conditional dependencies.
    """
    repo_label = Label(repo).same_package_label if repo else (lambda x: x)
    if aliases == None:
        aliases = {
            EXTRACTED_WHEEL_FILES: repo_label(EXTRACTED_WHEEL_FILES),
            DIST_INFO_LABEL: repo_label(DIST_INFO_LABEL),
            DATA_LABEL: repo_label(DATA_LABEL),
        }

    # If this library is a member of a group, its public label aliases need to
    # point to the group implementation rule not the implementation rules. We
    # also need to mark the implementation rules as visible to the group
    # implementation.
    if group_name and "//:" in dep_template:
        # This is the legacy behaviour where the group library is outside the hub repo
        #
        # It is expected to disappear when we drop WORKSPACE or drop the vendoring of
        # pip_parse `requirements.bzl` in WORKSPACE. The alternative would be to add
        # another argument to the macro, but it is already full of arguments.
        label_tmpl = dep_template.format(
            name = "_config",
            target = normalize_name(group_name) + "_{}",
        ).replace(
            "//:",
            "//_groups:",
        )
        aliases = aliases | {
            PY_LIBRARY_PUBLIC_LABEL: label_tmpl.format(PY_LIBRARY_PUBLIC_LABEL),
            WHEEL_FILE_PUBLIC_LABEL: label_tmpl.format(WHEEL_FILE_PUBLIC_LABEL),
        }
        impl_vis = [dep_template.format(
            name = "_config",
            target = "__pkg__",
        ).replace(
            "//:",
            "//_groups:",
        )]

        py_library_label = PY_LIBRARY_IMPL_LABEL
        whl_file_label = WHEEL_FILE_IMPL_LABEL
    else:
        py_library_label = PY_LIBRARY_PUBLIC_LABEL
        whl_file_label = WHEEL_FILE_PUBLIC_LABEL
        if group_name:
            impl_vis = [dep_template.format(name = "", target = "__subpackages__")]
        else:
            impl_vis = visibility

    targets = _extras_targets(
        name = metadata_name,
        provides_extra = provides_extra,
        extras = extras,
        hub_extras = (hub_extras or {}).get(normalize_name(metadata_name)) or [],
        excludes = group_deps,
        py_library_label = py_library_label,
        whl_file_label = whl_file_label,
        visibility = visibility,
        impl_vis = impl_vis,
        dep_template = dep_template,
        tags = tags,
        warn = lambda msg: rules.warn(msg),
    )

    if not requires_dist:
        # If the package is in a group but has no deps, we still need the public labels to
        # point at the srcs targets so that the group implementation can use them. We don't
        # need any of the extra targets, so just create the aliases.
        aliases = aliases | {
            targets.whl.name: targets.whl.actual,
        } | {
            lib.name: repo_label(PY_SRCS_LABEL)
            for lib in targets.libraries
        } | {
            lib.whl_name: repo_label(WHEEL_FILE)
            for lib in targets.libraries
        }

    for alias, actual in aliases.items():
        native.alias(
            name = alias,
            actual = actual,
            visibility = visibility,
        )

    if not requires_dist:
        _pkg(targets.pkg, visibility, pkg_deprecation, repo_label(PY_SRCS_LABEL), tags, native, rules)

        # If there are extras, then they will be visible in requires_dist.
        return

    package_deps = _parse_requires_dist(
        name = metadata_name,
        requires_dist = requires_dist,
        include = include,
        libraries = targets.libraries,
        deps_with_extras = deps_with_extras,
        available_extras = _available_extras(hub_extras, group_deps, py_library_label),
        deps_without_extras = deps_without_extras,
    )

    settings = _config_settings(
        package_deps = package_deps,
        rules = rules,
        visibility = ["//visibility:private"],
    )

    # Default `rules` structs and existing test mocks omit `select` when they
    # do not inspect conditional dependencies.
    if hasattr(rules, "select"):
        select_fn = rules.select
    else:
        select_fn = select

    if hasattr(native, "filegroup"):
        _whl_filegroups(
            libraries = targets.libraries,
            package_deps = package_deps,
            settings = settings,
            whl = repo_label(WHEEL_FILE),
            label = lambda dep: _pkg_label(dep_template, dep, WHEEL_FILE_PUBLIC_LABEL, whl_extra_label),
            select = select_fn,
            native = native,
        )

    if hasattr(rules, "py_library"):
        _py_libraries(
            libraries = targets.libraries,
            package_deps = package_deps,
            settings = settings,
            srcs = repo_label(PY_SRCS_LABEL),
            label = lambda dep: _pkg_label(dep_template, dep, PY_LIBRARY_PUBLIC_LABEL, extra_label),
            select = select_fn,
            tags = tags,
            rules = rules,
        )

    _warn_missing_extras(
        name = metadata_name,
        package_deps = package_deps,
        used = targets.used,
        excludes = group_deps if py_library_label != PY_LIBRARY_PUBLIC_LABEL else [],
        dep_template = dep_template,
        tags = tags,
        warn = lambda msg: rules.warn(msg),
    )
    _pkg(targets.pkg, targets.pkg.visibility, pkg_deprecation, repo_label(PY_SRCS_LABEL), tags, native, rules)
    native.alias(
        name = targets.whl.name,
        actual = targets.whl.actual,
        visibility = targets.whl.visibility,
    )

def _pkg(pkg, visibility, deprecation, srcs, tags, native, rules):
    if not deprecation:
        native.alias(name = pkg.name, actual = pkg.actual, visibility = visibility)
        return

    rules.py_library(
        name = pkg.name,
        srcs = [srcs],
        deps = [pkg.actual],
        precompile = "disabled",
        deprecation = deprecation,
        tags = tags,
        visibility = visibility,
    )

def _extras_targets(
        *,
        name,
        provides_extra,
        extras,
        hub_extras,
        excludes,
        py_library_label,
        whl_file_label,
        visibility,
        impl_vis,
        dep_template,
        tags,
        warn):
    """Return the libraries of the package, one for each of its extras.

    The hub selects the extras that are requested on each platform, so every
    provided extra has a target. A requested extra that is not provided has
    no dependencies, like in `pip`, but it keeps its target and its place in
    the name of the target with the requested extras, e.g. `[a,unknown]`, so
    that the hub can point to it.
    """
    requested_extras = sorted({normalize_name(e): None for e in extras})
    provided_extras = {normalize_name(e): None for e in provides_extra or []}

    # NOTE: the hub extras are requested for any version of the package in the
    # hub, so the warning may be for a version that the extra is not
    # requested for.
    unknown_extras = sorted({
        normalize_name(e): None
        for e in requested_extras + list(hub_extras)
        if normalize_name(e) not in provided_extras
    })
    if provides_extra != None:
        _warn_unknown_extras(name, unknown_extras, dep_template, tags, warn)

    # In the legacy mode the `[<extra>]` targets are not members of the group,
    # so they are public and keep the dependencies on the other members.
    is_legacy = py_library_label != PY_LIBRARY_PUBLIC_LABEL

    def _library(target, extras, is_member = True):
        return struct(
            name = target,
            whl_name = whl_file_label if target == py_library_label else WHEEL_FILE_IMPL_LABEL + target,
            extras = [e for e in extras if provides_extra == None or e in provided_extras],
            excludes = excludes if is_member or not is_legacy else [],
            visibility = impl_vis if is_member or not is_legacy else visibility,
        )

    # The target of the requested extras is the first one, so that the names of
    # the settings do not depend on the other extras.
    requested = extra_label(",".join(requested_extras))
    if is_legacy:
        # The member is only usable through the group library, so `[]` is
        # the same as `pkg` and includes the requested extras.
        requested = py_library_label
        pkg = struct(name = extra_label(""), actual = ":" + PY_LIBRARY_PUBLIC_LABEL, visibility = visibility)
        whl = struct(name = whl_extra_label(""), actual = ":" + WHEEL_FILE_PUBLIC_LABEL, visibility = visibility)
    else:
        pkg = struct(name = PY_LIBRARY_PUBLIC_LABEL, actual = ":" + requested, visibility = impl_vis)
        whl = struct(name = WHEEL_FILE_PUBLIC_LABEL, actual = ":" + WHEEL_FILE_IMPL_LABEL + requested, visibility = impl_vis)

    libraries = [_library(requested, requested_extras)]
    for extra in sorted(provided_extras.keys() + unknown_extras):
        if extra_label(extra) != requested:
            libraries.append(_library(extra_label(extra), [extra], is_member = False))
    if not is_legacy and requested != extra_label(""):
        libraries.append(_library(extra_label(""), []))

    # The targets of the extras that are not requested are not used, so there
    # is nothing to warn about for them.
    used = [requested, extra_label("")] + [extra_label(e) for e in requested_extras + list(hub_extras)]
    return struct(libraries = libraries, requested = requested, pkg = pkg, whl = whl, used = used)

def _warn_unknown_extras(name, unknown_extras, dep_template, tags, warn):
    repo, desc = _describe(name, dep_template, tags)
    for extra in unknown_extras:
        warn("WARNING: {}: {} does not provide the extra '{}'".format(repo, desc, extra))

def _warn_missing_extras(*, name, package_deps, used, excludes, dep_template, tags, warn):
    # The dependencies are only known here, where the `METADATA` of the wheel
    # is read, so there is a single warning for all of the targets.
    excludes = [normalize_name(e) for e in excludes]
    missing = {}
    for lib_name, lib_deps in package_deps.items():
        if lib_name not in used:
            continue
        for dep in lib_deps.missing_extras:
            if dep.partition("[")[0] not in excludes:
                missing[dep] = None
    if not missing:
        return

    repo, desc = _describe(name, dep_template, tags)
    warn((
        "WARNING: {}: {} requires {}, but these extras are not in the lock " +
        "file; add them to the requirements or the lock file"
    ).format(repo, desc, ", ".join(sorted(missing))))

def _describe(name, dep_template, tags):
    # The hub or, if the whl repositories depend on each other, the whl
    # repository of this package and the name and the version of the package.
    desc = " ".join([name] + [
        t.partition("=")[2]
        for t in tags
        if t.startswith("pypi_version=")
    ])
    return dep_template.format(name = normalize_name(name), target = "").partition("//")[0], desc

def _available_extras(hub_extras, group_deps, py_library_label):
    # In the legacy mode the targets of the extras of the packages of the
    # group would depend on each other and form cycles, so the dependencies
    # on the packages of the group use their public targets, which are the
    # group library with the extras of their requirement lines.
    if py_library_label == PY_LIBRARY_PUBLIC_LABEL:
        return hub_extras
    return dict(hub_extras or {}) | {normalize_name(m): [] for m in group_deps}

def _py_libraries(*, libraries, package_deps, settings, srcs, label, select, tags, rules):
    for lib in libraries:
        rules.py_library(
            name = lib.name,
            # We include as srcs to ensure that the (locations :pkg) works as expected.
            srcs = [srcs],
            deps = _deps(
                # We include as deps, so that `PyInfo` and friends (e.g. `pyi_srcs`) get
                # propagated. Just passing the target as `srcs` is not enough to propagate
                # `pyi_srcs`, see `tests/base_rules/py_library`.
                deps = [srcs],
                package_deps = package_deps[lib.name],
                settings = settings,
                label = label,
                select = select,
            ),
            # Disable precompilation on this wrapper target to prevent duplicate
            # pyc generation; the underlying PY_SRCS_LABEL target handles it.
            precompile = "disabled",
            tags = tags,
            visibility = lib.visibility,
        )

def _parse_requires_dist(
        *,
        name,
        requires_dist,
        include,
        libraries,
        deps_with_extras,
        available_extras,
        deps_without_extras):
    reqs = parse_requires_dist(requires_dist)
    cache = deps_cache(include)
    return {
        lib.name: deps(
            name = normalize_name(name),
            reqs = reqs,
            cache = cache,
            excludes = lib.excludes,
            extras = lib.extras,
            keep_extras = deps_with_extras,
            available_extras = available_extras,
            empty_extras = deps_without_extras,
        )
        for lib in libraries
    }

def _config_settings(package_deps, rules, **kwargs):
    """Generate config settings for the targets.

    A dependency can have a different marker in each target, so the names of
    the settings get a numeric suffix after a `.`, which cannot be in a
    normalized name, e.g. `include_foo.2`.

    Args:
        package_deps: {type}`dict[str, struct]` The deps of each target.
        rules: used for testing
        **kwargs: Extra kwargs to pass to the rule.

    Returns:
        {type}`dict[tuple[str, str], str]` the names of the settings by the dep
        and the marker expression.
    """
    settings = {}
    for lib_deps in package_deps.values():
        for dep, expression in lib_deps.deps_select.items():
            if (dep, expression) in settings:
                continue
            n = len([d for d, _ in settings if d == dep])
            settings[(dep, expression)] = "include_{}".format(dep) + (".{}".format(n + 1) if n else "")
            rules.env_marker_setting(
                name = settings[(dep, expression)],
                expression = expression,
                **kwargs
            )
    return settings

def _pkg_label(dep_template, dep, target, extra_target):
    # The dependencies on the extras are returned as `foo[bar]` and the ones
    # that need the package without extras as `foo[]`.
    dep_name, _, extra = dep.partition("[")
    return dep_template.format(
        name = dep_name,
        target = extra_target(extra.rstrip("]")) if extra else target,
    )

def _whl_filegroups(*, libraries, package_deps, settings, whl, label, select, native):
    for lib in libraries:
        # We include the whl file as srcs so that `$(location :whl)` expands to the whl file.
        # The transitive dependencies are available via the `data` attribute.
        native.filegroup(
            name = lib.whl_name,
            srcs = [whl],
            data = _deps(
                deps = [],
                package_deps = package_deps[lib.name],
                settings = settings,
                label = label,
                select = select,
            ),
            visibility = lib.visibility,
        )

def _deps(deps, package_deps, settings, label, select):
    deps = [] + deps + [label(d) for d in sorted(package_deps.deps)]

    for dep, expression in package_deps.deps_select.items():
        deps = deps + select({
            ":is_{}_true".format(settings[(dep, expression)]): [label(dep)],
            "//conditions:default": [],
        })

    return deps
