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
    "group_nodes",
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
        group_deps: {type}`list[str]` the members of the group (if any), see
            {obj}`group_members`. None of the targets depend on the packages
            of the group, whatever their extras and on all of the platforms,
            so that there are no dependency cycles in any branch of the
            `select` expressions. These dependencies are provided by the
            group library, which the targets of the hub repository add.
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
        label_tmpl = None
        py_library_label = PY_LIBRARY_PUBLIC_LABEL
        whl_file_label = WHEEL_FILE_PUBLIC_LABEL
        if group_name:
            impl_vis = [dep_template.format(name = "", target = "__subpackages__")]
        else:
            impl_vis = visibility

    nodes = group_nodes(group_deps) if group_name else {}
    targets = _extras_targets(
        name = metadata_name,
        provides_extra = provides_extra,
        extras = extras,
        hub_extras = (hub_extras or {}).get(normalize_name(metadata_name)) or [],
        nodes = nodes,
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

    if label_tmpl:
        _legacy_members(
            libraries = targets.libraries,
            srcs = repo_label(PY_SRCS_LABEL),
            group = label_tmpl,
            visibility = visibility,
            native = native,
            rules = rules,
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
        available_extras = _available_extras(hub_extras, nodes, py_library_label),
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
        used = [lib for lib in targets.libraries if lib.used],
        nodes = nodes,
        is_legacy = py_library_label != PY_LIBRARY_PUBLIC_LABEL,
        hub_extras = hub_extras,
        group_name = group_name,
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
        nodes,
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
        nodes: {type}`dict[str, dict[str, str]]` The members of the group,
            see {obj}`group_nodes`.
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

    # The members of the group are the packages, e.g. `foo`, or the extras of
    # the packages, e.g. `foo[bar]`. The group library depends on the targets
    # of the extras that are members, so they are needed even if nothing else
    # requests them.
    members = nodes.get(normalize_name(name), {})
    wanted_extras = requested_extras + list(hub_extras) + [e for e in members if e]

    # NOTE: the hub extras are requested for any version of the package in the
    # hub, so the warning may be for a version that the extra is not
    # requested for.
    unknown_extras = sorted({
        normalize_name(e): None
        for e in wanted_extras
        if normalize_name(e) not in provided_extras
    })
    if provides_extra != None:
        _warn_unknown_extras(name, unknown_extras, dep_template, tags, warn)

    # In the legacy mode the targets of the members are the implementation
    # targets of the group library and the other targets are public and keep
    # the dependencies on the packages of the group. If the group library is
    # in the hub, then none of the targets depend on the packages of the
    # group and the hub adds the group library to them.
    is_legacy = py_library_label != PY_LIBRARY_PUBLIC_LABEL
    is_base_member = is_legacy and "" in members

    def _is_provided(extra):
        return provides_extra == None or extra in provided_extras

    def _library(target, extras, member = ""):
        is_member = member in members
        impl = "_" if is_legacy and is_member and target != py_library_label else ""

        # The libraries of the extras add the dependencies of the extra to
        # the base library. In the legacy mode the implementation targets of
        # the members are in the group library, so they have all of their
        # dependencies and do not depend on the public targets.
        lib_base = None if not member or (is_legacy and is_member) else base
        return struct(
            # {type}`str` The name of the target.
            name = impl + target,
            # {type}`tuple[str, str] | None` The public targets of a member in
            # the legacy mode.
            public = (PY_LIBRARY_PUBLIC_LABEL, WHEEL_FILE_PUBLIC_LABEL) if target == py_library_label else ((target, WHEEL_FILE_IMPL_LABEL + target) if impl else None),
            # {type}`str` The name of the target with the wheels of the
            # library and of its dependencies.
            whl_name = whl_file_label if target == py_library_label else impl + WHEEL_FILE_IMPL_LABEL + target,
            # {type}`str | None` The label of the wheels of the base library.
            base_whl = lib_base and base_whl,
            # {type}`list[str]` The extras whose deps the target includes.
            extras = [e for e in extras if _is_provided(e)],
            # {type}`str | None` The label of the library that the target
            # adds the dependencies of its extra to, `None` if the target has
            # all of its dependencies.
            base = lib_base,
            # {type}`list[str]` The deps to exclude.
            excludes = nodes.keys() if is_member or (members and not is_legacy) else [],
            # {type}`list[str]` The tags of the target.
            tags = tags + [
                "pypi_extra={}".format(e)
                for e in extras
            ] if member else tags,
            # {type}`list[str]` The visibility of the target.
            visibility = impl_vis if is_member or not is_legacy else visibility,
            # {type}`bool` If the target is used, see `_warn_missing_extras`.
            used = member in wanted_extras or not member,
        )

    aliases = {}
    if is_base_member:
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
        pkg_vis = visibility if is_legacy else impl_vis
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
            visibility = pkg_vis,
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
            visibility = pkg_vis,
        )

    for extra in sorted(provided_extras.keys() + unknown_extras):
        libraries.append(_library(extra_label(extra), [extra], member = extra))

    return struct(
        # {type}`list[struct]` The libraries to create.
        libraries = libraries,
        # {type}`struct | None` The `pkg` library, `None` in the legacy mode.
        pkg = pkg,
        # {type}`struct | None` The `whl` target, `None` in the legacy mode.
        whl = whl,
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

def _warn_missing_extras(*, name, package_deps, used, nodes, is_legacy, hub_extras, group_name, dep_template, tags, warn):
    # The dependencies are only known here, where the `METADATA` of the wheel
    # is read, so there is a single warning for all of the targets.
    missing = {}
    unlisted = {}
    for lib in used:
        lib_deps = package_deps[lib.name]
        for dep in lib_deps.missing_extras:
            if not (is_legacy and dep.partition("[")[0] in nodes):
                missing[dep] = None
        if nodes.get(normalize_name(name)) != None and not is_legacy:
            excluded = _excluded_extras(lib_deps, nodes, hub_extras)
            unlisted.update({dep: None for dep in excluded.unlisted})

            # The extras that are not locked are missing like they are for
            # the packages outside of the group.
            missing.update({dep: None for dep in excluded.missing})

    repo, desc = _describe(name, dep_template, tags)
    for dep in sorted(unlisted):
        warn((
            "WARNING: {}: {} requires {}, but only the members of the group " +
            "'{}' of 'experimental_requirement_cycles' are used for the " +
            "packages of the group, so the dependencies of the extra " +
            "'{}' would be missing; add '{}' to the group"
        ).format(repo, desc, dep, group_name, dep.partition("[")[2].rstrip("]"), dep))
    if missing:
        warn((
            "WARNING: {}: {} requires {}, but these extras are not in the lock " +
            "file; add them to the requirements or the lock file"
        ).format(repo, desc, ", ".join(sorted(missing))))

def _excluded_extras(package_deps, nodes, hub_extras):
    """Return the excluded deps on the extras that are not members of the group.

    The dependencies on the packages of the group are excluded and the group
    library is used instead, which only has the extras of the packages that
    are listed as members. The dependencies of the other extras would be
    silently missing.

    Args:
        package_deps: {type}`struct` the value returned by {obj}`deps`.
        nodes: {type}`dict[str, dict[str, str]]` the members of the group,
            see {obj}`group_nodes`.
        hub_extras: {type}`dict[str, list[str]] | None` the extras that are
            available in the hub, the dependencies on the other extras use
            the package without extras.

    Returns:
        {type}`struct` with the dependencies, e.g. `foo[bar]`:
        * `unlisted`: {type}`list[str]` the extras that are locked, but are
          not members of the group.
        * `missing`: {type}`list[str]` the extras that are not locked.
    """
    unlisted = []
    missing = []
    for dep in package_deps.excluded_extras:
        name, _, extra = dep.partition("[")
        extra = extra.rstrip("]")
        if hub_extras != None and extra not in (hub_extras.get(name) or []):
            # The listed members that are not locked are missing as well.
            missing.append(dep)
        elif extra not in nodes[name]:
            unlisted.append(dep)
    return struct(
        # list[str]: the locked extras that are not members of the group.
        unlisted = unlisted,
        # list[str]: the extras that are not locked.
        missing = missing,
    )

def _describe(name, dep_template, tags):
    # The hub or, if the whl repositories depend on each other, the whl
    # repository of this package and the name and the version of the package.
    desc = " ".join([name] + [
        t.partition("=")[2]
        for t in tags
        if t.startswith("pypi_version=")
    ])
    return dep_template.format(name = normalize_name(name), target = "").partition("//")[0], desc

def _available_extras(hub_extras, nodes, py_library_label):
    # In the legacy mode the targets of the extras of the packages of the
    # group would depend on each other and form cycles, so the dependencies
    # on the packages of the group only use the extras that are members,
    # whose public targets add the group library, and the public `pkg`
    # targets otherwise.
    if py_library_label == PY_LIBRARY_PUBLIC_LABEL:
        return hub_extras

    available = dict(hub_extras or {})
    for name, member_extras in nodes.items():
        available[name] = [
            e
            for e in member_extras
            if e and (hub_extras == None or e in (hub_extras.get(name) or []))
        ]
    return available

def _legacy_members(*, libraries, srcs, group, visibility, native, rules):
    # In the legacy mode the public targets of the members are the group
    # library together with the target of the member, because a member with
    # a marker is not in the group library on all of the platforms.
    for lib in libraries:
        if not lib.public:
            continue
        pkg, whl = lib.public
        if hasattr(rules, "py_library"):
            rules.py_library(
                name = pkg,
                # Like the other wrappers, the sources are the default
                # outputs and they are not precompiled again.
                srcs = [srcs],
                deps = [":" + lib.name, group.format(PY_LIBRARY_PUBLIC_LABEL)],
                precompile = "disabled",
                visibility = visibility,
            )
        if hasattr(native, "filegroup"):
            # The wheel of the package is the only default output, the group
            # library only has the wheels of the members as `data`. The
            # targets are also `data`, because a `filegroup` does not forward
            # the `data` runfiles of its `srcs` without
            # `--incompatible_filegroup_runfiles_for_data`.
            wheels = [":" + lib.whl_name, group.format(WHEEL_FILE_PUBLIC_LABEL)]
            native.filegroup(
                name = whl,
                srcs = wheels,
                data = wheels,
                visibility = visibility,
            )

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
