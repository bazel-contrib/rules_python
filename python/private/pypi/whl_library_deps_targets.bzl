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
    # A BUILD macro runs in the loading phase, where `print` is the only way
    # to show a warning.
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
        whl_visibility = None,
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
            target includes them, which is how the extras are used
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
        whl_visibility: {type}`list[str] | None` The visibility of the targets
            with the wheels of the libraries, the same as the libraries if
            `None`.
        deps_with_extras: {type}`bool` Use the extras written in
            `requires_dist` for the dependencies, e.g. `bar[socks]` is a
            dependency on the `[socks]` target of `bar`. This needs
            `dep_template` to point to a hub repository, which has the
            `[<extra>]` targets for all of the extras in `hub_extras`. Without
            it the `pkg` targets of the dependencies are used, which include
            the extras from their requirement lines.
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
        tags = _name_tag(tags, metadata_name),
        # The lookup is deferred, because `pkg_aliases.bzl` passes `rules`
        # without `warn`, which is safe as `provides_extra` is `None` there.
        warn = lambda msg: rules.warn(msg),
    )

    if not requires_dist:
        # If the package is in a group but has no deps, we still need the public labels to
        # point at the srcs targets so that the group implementation can use them. We don't
        # need any of the extra targets, so just create the aliases.
        aliases = aliases | {
            lib.name: repo_label(PY_SRCS_LABEL)
            for lib in targets.libraries
        } | {
            lib.whl_name: repo_label(WHEEL_FILE)
            for lib in targets.libraries
        }

    for alias, actual in (aliases | targets.aliases).items():
        native.alias(
            name = alias,
            actual = actual,
            visibility = visibility,
        )

    if not requires_dist:
        if targets.pkg:
            native.alias(
                name = targets.pkg.name,
                actual = repo_label(PY_SRCS_LABEL),
                tags = tags,
                visibility = visibility,
            )
            native.alias(
                name = targets.whl.name,
                actual = repo_label(WHEEL_FILE),
                visibility = visibility,
            )

        # If there are extras, then they will be visible in requires_dist.
        return

    package_deps = _parse_requires_dist(
        name = metadata_name,
        requires_dist = requires_dist,
        include = include,
        libraries = targets.libraries,
        deps_with_extras = deps_with_extras,
        available_extras = _available_extras(hub_extras, group_deps, py_library_label),
    )

    settings = _config_settings(
        package_deps = package_deps.added.values(),
        rules = rules,
        visibility = ["//visibility:private"],
    )

    # Default `rules` structs and existing test mocks omit `select` when they
    # do not inspect conditional dependencies.
    if hasattr(rules, "select"):
        select_fn = rules.select
    else:
        select_fn = select

    for lib in targets.libraries if hasattr(native, "filegroup") else []:
        # We include the whl file as srcs so that `$(location :whl)` expands to the whl file.
        # The transitive dependencies are available via the `data` attribute.
        # The wheels of the extras add the wheels of the extra to the wheels
        # of the base library.
        native.filegroup(
            name = lib.whl_name,
            srcs = [repo_label(WHEEL_FILE)],
            data = _deps(
                deps = [lib.base_whl] if lib.base_whl else [],
                package_deps = package_deps.added[lib.name],
                settings = settings,
                label = lambda dep: _pkg_label(
                    dep_template,
                    dep,
                    WHEEL_FILE_PUBLIC_LABEL,
                    whl_extra_label,
                ),
                select = select_fn,
            ),
            visibility = whl_visibility or lib.visibility,
        )

    if hasattr(rules, "py_library"):
        _py_libraries(
            libraries = targets.libraries,
            package_deps = package_deps.added,
            settings = settings,
            srcs = repo_label(PY_SRCS_LABEL),
            label = lambda dep: _pkg_label(
                dep_template,
                dep,
                PY_LIBRARY_PUBLIC_LABEL,
                extra_label,
            ),
            select = select_fn,
            rules = rules,
        )

    _warn_missing_extras(
        name = metadata_name,
        package_deps = package_deps.full,
        used = targets.used,
        excludes = group_deps if py_library_label != PY_LIBRARY_PUBLIC_LABEL else [],
        dep_template = dep_template,
        tags = tags,
        warn = lambda msg: rules.warn(msg),
    )

    if targets.pkg and hasattr(rules, "py_library"):
        # The `pkg` target is a library and not an alias, so that the users
        # get the library itself, e.g. in the output of `bazel cquery`.
        rules.py_library(
            name = targets.pkg.name,
            srcs = [repo_label(PY_SRCS_LABEL)],
            deps = targets.pkg.deps,
            precompile = "disabled",
            tags = targets.pkg.tags,
            visibility = targets.pkg.visibility,
        )

    if targets.whl and hasattr(native, "filegroup"):
        # The `whl` target has the wheels of the requested extras like `pkg`
        # and the wheel of the package is the only default output.
        native.filegroup(
            name = targets.whl.name,
            srcs = [repo_label(WHEEL_FILE)],
            data = targets.whl.deps,
            visibility = targets.whl.visibility,
        )

def _name_tag(tags, name):
    """Add the `pypi_name=<name>` tag if it is not in the tags.

    Args:
        tags: {type}`list[str]` The tags of the targets.
        name: {type}`str` The package name.

    Returns:
        {type}`list[str]` The tags with the name of the package.
    """
    for tag in tags:
        if tag.startswith("pypi_name="):
            return tags
    return tags + ["pypi_name={}".format(normalize_name(name))]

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
    """Return the targets of the package, one for each of its extras.

    The hub selects the extras that are requested on each platform, so every
    provided extra has a target. A requested extra that is not provided has
    no dependencies, like in `pip`, but it keeps its target, so that the hub
    can point to it. There are no targets for the combinations of the
    extras, e.g. `[a,b]`, the `[a]` and `[b]` targets are used together
    instead.

    The `[<extra>]` targets depend on the package without extras and only
    add the dependencies of the extra, so that the dependencies of the
    package are only listed once.

    Args:
        name: {type}`str` The package name as written in the `METADATA`.
        provides_extra: {type}`list[str] | None` The extras that the package
            provides, `None` if they are not known.
        extras: {type}`list[str]` The requested extras.
        hub_extras: {type}`list[str]` The extras of the package that are
            requested in the hub.
        excludes: {type}`list[str]` The fellow members of the group.
        py_library_label: {type}`str` The name of the library target that
            includes the requested extras.
        whl_file_label: {type}`str` The name of the target with the wheels
            of the requested extras.
        visibility: {type}`list[str]` The visibility of the public targets.
        impl_vis: {type}`list[str]` The visibility of the implementation
            targets.
        dep_template: {type}`str` The template for the labels of the deps.
        tags: {type}`list[str]` The tags of the targets.
        warn: {type}`callable` The function to print the warnings.

    Returns:
        {type}`struct` with the fields:
        * libraries: {type}`list[struct]` The libraries to create, the
          first one is the package without the extras, which the others
          depend on.
        * pkg: {type}`struct | None` The `pkg` library, which depends on the
          targets of the requested extras. In the legacy group mode it is
          `None`, because `pkg` is the alias to the group library.
        * whl: {type}`struct | None` The `whl` target, which has the wheels
          of the requested extras, `None` in the legacy group mode.
        * aliases: {type}`dict[str, str]` The aliases to create. In the
          legacy group mode the `[]` and `_whl[]` targets are the aliases to
          the group library.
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

    def _is_provided(extra):
        return provides_extra == None or extra in provided_extras

    def _library(target, extras, base = None, is_member = True):
        is_private = is_member or not is_legacy
        return struct(
            # {type}`str` The name of the target.
            name = target,
            # {type}`str` The name of the target with the wheels of the
            # library and of its dependencies.
            whl_name = whl_file_label if target == py_library_label else WHEEL_FILE_IMPL_LABEL + target,
            # {type}`str | None` The label of the wheels of the base library.
            base_whl = base and base_whl,
            # {type}`list[str]` The extras whose deps the target includes.
            extras = [e for e in extras if _is_provided(e)],
            # {type}`str | None` The label of the library that the target
            # adds the dependencies of its extra to, `None` for the base
            # library.
            base = base,
            # {type}`list[str]` The deps to exclude.
            excludes = excludes if is_private else [],
            # {type}`list[str]` The tags of the target.
            tags = tags + [
                "pypi_extra={}".format(e)
                for e in extras
            ] if base else tags,
            # {type}`list[str]` The visibility of the target.
            visibility = impl_vis if is_private else visibility,
        )

    aliases = {}
    if is_legacy:
        # The member is only usable through the group library, which includes
        # the requested extras, so there is no target without the extras and
        # the `[<extra>]` targets add the extra to the group library. The
        # `[]` target, which the hub points to, is the group library.
        base = ":" + PY_LIBRARY_PUBLIC_LABEL
        base_whl = ":" + WHEEL_FILE_PUBLIC_LABEL
        aliases[extra_label("")] = base
        aliases[whl_extra_label("")] = base_whl
        libraries = [_library(py_library_label, requested_extras)]
        pkg = None
        whl = None
    else:
        base = ":" + extra_label("")
        base_whl = ":" + whl_extra_label("")
        libraries = [_library(extra_label(""), [])]
        pkg = struct(
            # {type}`str` The name of the library.
            name = PY_LIBRARY_PUBLIC_LABEL,
            # {type}`list[str]` The targets of the requested extras.
            deps = [
                ":" + extra_label(e)
                for e in requested_extras
            ] or [base],
            # {type}`list[str]` The tags of the library.
            tags = tags + [
                "pypi_extra={}".format(e)
                for e in requested_extras
            ],
            # {type}`list[str]` The visibility of the library.
            visibility = impl_vis,
        )
        whl = struct(
            # {type}`str` The name of the target.
            name = WHEEL_FILE_PUBLIC_LABEL,
            # {type}`list[str]` The wheels of the requested extras.
            deps = [
                ":" + whl_extra_label(e)
                for e in requested_extras
            ] or [base_whl],
            # {type}`list[str]` The visibility of the target.
            visibility = impl_vis,
        )

    for extra in sorted(provided_extras.keys() + unknown_extras):
        libraries.append(_library(
            extra_label(extra),
            [extra],
            base = base,
            is_member = False,
        ))

    # The targets of the extras that are not requested are not used, so there
    # is nothing to warn about for them.
    used = [libraries[0].name] + [
        extra_label(e)
        for e in requested_extras + list(hub_extras)
    ]
    return struct(
        # {type}`list[struct]` The libraries to create.
        libraries = libraries,
        # {type}`struct | None` The `pkg` library, `None` in the legacy mode.
        pkg = pkg,
        # {type}`struct | None` The `whl` target, `None` in the legacy mode.
        whl = whl,
        # {type}`list[str]` The names of the libraries that are used.
        used = used,
        # {type}`dict[str, str]` The aliases to create.
        aliases = aliases,
    )

def _warn_unknown_extras(name, unknown_extras, dep_template, tags, warn):
    """Warn about the requested extras that the package does not provide.

    Args:
        name: {type}`str` The package name.
        unknown_extras: {type}`list[str]` The extras that are not provided.
        dep_template: {type}`str` The template for the labels of the deps,
            used to get the name of the repo.
        tags: {type}`list[str]` The tags of the targets, used to get the
            version from the `pypi_version=` tag.
        warn: {type}`callable` The function to print the warnings.
    """
    repo, desc = _describe(name, dep_template, tags)
    for extra in unknown_extras:
        warn("WARNING: {}: {} does not provide the extra '{}'".format(
            repo,
            desc,
            extra,
        ))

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

def _py_libraries(
        *,
        libraries,
        package_deps,
        settings,
        srcs,
        label,
        select,
        rules):
    """Create a `py_library` for each of the libraries.

    All of the libraries wrap the same `srcs` target, so that there is a
    single list of the files of the wheel.

    Args:
        libraries: {type}`list[struct]` The libraries from `_extras_targets`.
        package_deps: {type}`dict[str, struct]` The deps of each library.
        settings: {type}`dict[tuple[str, str], str]` The names of the config
            settings, see `_config_settings`.
        srcs: {type}`str` The label of the sources of the package.
        label: {type}`callable` Returns the label of a dependency.
        select: {type}`callable` The `select` function.
        rules: {type}`struct` The rules to create the targets with.
    """
    for lib in libraries:
        rules.py_library(
            name = lib.name,
            # We include as srcs to ensure that the (locations :pkg) works as expected.
            srcs = [srcs],
            deps = _deps(
                # We include as deps, so that `PyInfo` and friends (e.g. `pyi_srcs`) get
                # propagated. Just passing the target as `srcs` is not enough to propagate
                # `pyi_srcs`, see `tests/base_rules/py_library`. The
                # libraries of the extras get them from the base library.
                deps = [lib.base or srcs],
                package_deps = package_deps[lib.name],
                settings = settings,
                label = label,
                select = select,
            ),
            # Disable precompilation on this wrapper target to prevent duplicate
            # pyc generation; the underlying PY_SRCS_LABEL target handles it.
            precompile = "disabled",
            tags = lib.tags,
            visibility = lib.visibility,
        )

def _parse_requires_dist(
        *,
        name,
        requires_dist,
        include,
        libraries,
        deps_with_extras,
        available_extras):
    """Parse the `Requires-Dist` into the deps of each library.

    Args:
        name: {type}`str` The package name.
        requires_dist: {type}`list[str]` The `Requires-Dist` values.
        include: {type}`list[str]` The packages to include.
        libraries: {type}`list[struct]` The libraries from
            `_extras_targets`.
        deps_with_extras: {type}`bool` Keep the extras of the dependencies.
        available_extras: {type}`dict[str, list[str]] | None` The extras
            that are available for each package.

    Returns:
        {type}`struct` with the fields:
        * full: {type}`dict[str, struct]` the deps of each library keyed by
          its name.
        * added: {type}`dict[str, struct]` the deps of each library that are
          not in its base library, which are the deps of the targets.
    """
    reqs = parse_requires_dist(requires_dist)
    cache = deps_cache(include)

    def _deps_of(extras, excludes):
        return deps(
            name = normalize_name(name),
            reqs = reqs,
            cache = cache,
            excludes = excludes,
            extras = extras,
            keep_extras = deps_with_extras,
            available_extras = available_extras,
        )

    # The deps of the package without extras for each of the `excludes`.
    base_deps = {}
    full = {}
    added = {}
    for lib in libraries:
        full[lib.name] = _deps_of(lib.extras, lib.excludes)
        added[lib.name] = full[lib.name]
        if lib.base:
            key = tuple(lib.excludes)
            if key not in base_deps:
                base_deps[key] = _deps_of([], lib.excludes)
            added[lib.name] = _added_deps(full[lib.name], base_deps[key])

    return struct(full = full, added = added)

def _added_deps(lib_deps, base_deps):
    """Return the deps of a library that its base library does not have.

    Args:
        lib_deps: {type}`struct` The deps of the library, see {obj}`deps`.
        base_deps: {type}`struct` The deps of the base library.

    Returns:
        {type}`struct` with the `deps` and the `deps_select` of the library
        that are not in the base library with the same condition.
    """
    added_select = {}
    for dep, expression in lib_deps.deps_select.items():
        if dep in base_deps.deps:
            continue
        if base_deps.deps_select.get(dep) == expression:
            continue
        added_select[dep] = expression

    return struct(
        deps = [d for d in lib_deps.deps if d not in base_deps.deps],
        deps_select = added_select,
    )

def _config_settings(package_deps, rules, **kwargs):
    """Generate config settings for the targets.

    A dependency can have a different marker in each target, so the names of
    the settings get a numeric suffix after a `.`, which cannot be in a
    normalized name, e.g. `include_foo.2`.

    Args:
        package_deps: {type}`list[struct]` The deps of the targets.
        rules: used for testing
        **kwargs: Extra kwargs to pass to the rule.

    Returns:
        {type}`dict[tuple[str, str], str]` the names of the settings by the dep
        and the marker expression.
    """
    settings = {}
    for lib_deps in package_deps:
        for dep, expression in lib_deps.deps_select.items():
            if (dep, expression) in settings:
                continue
            n = len([d for d, _ in settings if d == dep])
            setting = "include_{}".format(dep)
            if n:
                setting += ".{}".format(n + 1)
            settings[(dep, expression)] = setting
            rules.env_marker_setting(
                name = settings[(dep, expression)],
                expression = expression,
                **kwargs
            )
    return settings

def _pkg_label(dep_template, dep, target, extra_target):
    # The dependencies on the extras are returned as `foo[bar]`.
    dep_name, _, extra = dep.partition("[")
    return dep_template.format(
        name = dep_name,
        target = extra_target(extra.rstrip("]")) if extra else target,
    )

def _deps(deps, package_deps, settings, label, select):
    deps = [] + deps + [label(d) for d in sorted(package_deps.deps)]

    for dep, expression in package_deps.deps_select.items():
        deps = deps + select({
            ":is_{}_true".format(settings[(dep, expression)]): [label(dep)],
            "//conditions:default": [],
        })

    return deps
