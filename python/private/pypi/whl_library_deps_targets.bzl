"""Macro to generate all of the targets present in a {obj}`whl_library`."""

load("//python:py_library.bzl", "py_library")
load("//python/private:normalize_name.bzl", "normalize_name")
load(":env_marker_setting.bzl", "env_marker_setting")
load(
    ":labels.bzl",
    "DATA_LABEL",
    "DIST_INFO_LABEL",
    "EXTRACTED_WHEEL_FILES",
    "PY_LIBRARY_PUBLIC_LABEL",
    "PY_SRCS_LABEL",
    "WHEEL_FILE",
    "WHEEL_FILE_PUBLIC_LABEL",
    "extra_label",
    "group_nodes",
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

    # The members of the group are the packages, e.g. `foo`, or the extras of
    # the packages, e.g. `foo[bar]`, and the targets of the members are the
    # ones that the group library is built from. The dependencies on the
    # packages of the group are excluded whatever their extras, and so are
    # the dependencies of the targets with the wheels.
    self_name = normalize_name(metadata_name)
    nodes = group_nodes(group_deps) if group_name else {}
    is_member = lambda extra: extra in nodes.get(self_name, {})
    is_whl_member = self_name in nodes

    # If this library is a member of a group, its public label aliases need to
    # point to the group implementation rule not the implementation rules. We
    # also need to mark the implementation rules as visible to the group
    # implementation.
    group_label = None
    if group_name and "//:" in dep_template:
        # This is the legacy behaviour where the group library is outside the hub repo
        #
        # It is expected to disappear when we drop WORKSPACE or drop the vendoring of
        # pip_parse `requirements.bzl` in WORKSPACE. The alternative would be to add
        # another argument to the macro, but it is already full of arguments.
        group_label = dep_template.format(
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
    elif group_name:
        impl_vis = [dep_template.format(name = "", target = "__subpackages__")]
    else:
        impl_vis = visibility

    # The targets of the members do not depend on the other members to avoid
    # cycles. If the group library is in the hub, then none of the targets of
    # a package in the group depend on the packages of the group and the hub
    # adds the group library to them. In the legacy mode the `[<extra>]`
    # targets that are not members are public and get the other members
    # through their public `pkg` targets, which are the group library.
    is_hub_member = bool(group_name and not group_label and is_whl_member)

    def _excludes(extra):
        return nodes.keys() if is_hub_member or is_member(extra) else []

    def _name(extra, public):
        # In the legacy mode the targets of the members are implementation
        # targets and the public targets are aliases to the group.
        prefix = "_" if group_label and is_member(extra) else ""
        return prefix + (extra_label(extra) if extra else public)

    def _visibility(extra):
        # In the legacy mode the targets that are not members are public.
        return visibility if group_label and not is_member(extra) else impl_vis

    # Create targets for every extra that the package provides, so that the hub
    # can select only the extras that are requested on each platform without
    # passing the extras to this repository. The extras that are requested,
    # either in the hub or by the `extras` arg, but are not provided by the
    # package also get targets. They do not add any dependencies and only
    # result in a warning, which is how `pip` treats unknown extras.
    requested_extras = sorted({normalize_name(e): None for e in extras})
    provided_extras = {normalize_name(e): None for e in provides_extra or []}

    # NOTE: the hub extras are requested for any version of the package in the
    # hub, so the warning below may be for a version that the extra is not
    # requested for.
    # A `None` value is the format of the `packages` in the hub `config.bzl`
    # before the extras were recorded.
    self_hub_extras = (hub_extras or {}).get(self_name) or []

    # The group library depends on the targets of the extras that are members
    # of the group, so they are needed even if nothing else requests them.
    member_extras = [e for e in nodes.get(self_name, {}) if e]
    wanted_extras = requested_extras + list(self_hub_extras) + member_extras
    unknown_extras = sorted({
        normalize_name(e): None
        for e in wanted_extras
        if normalize_name(e) not in provided_extras
    })
    extras_targets = sorted(provided_extras.keys() + unknown_extras)
    used_extras = {
        normalize_name(e): None
        for e in wanted_extras
    }

    # The name and the version of the package for the warnings.
    self_desc = " ".join([metadata_name] + [
        t.partition("=")[2]
        for t in tags
        if t.startswith("pypi_version=")
    ])

    # The hub or, if the whl repositories depend on each other, the whl
    # repository of this package, which the warnings name.
    repo_desc = ""
    if dep_template:
        repo_desc = dep_template.format(name = self_name, target = "").partition("//")[0] + ": "
    for extra in unknown_extras if provides_extra != None else []:
        rules.warn("WARNING: {}{} does not provide the extra '{}'".format(
            repo_desc,
            self_desc,
            extra,
        ))
    whl_file_label = ("_" if group_label and is_member("") else "") + WHEEL_FILE_PUBLIC_LABEL

    # The `pkg` target includes the requested extras, so the package without
    # extras needs a separate target if any are requested. In the legacy mode
    # a member is only usable through the group library, which is built from
    # the implementation targets that include the requested extras, so `[]`
    # is the same as `pkg` there.
    base_label = extra_label("")
    is_legacy_member = bool(group_label and is_member(""))
    has_base_target = bool(requires_dist and requested_extras and not is_legacy_member)

    # The extras that the package does not provide have no dependencies, so
    # they are resolved like the package without extras.
    def _known(extras):
        return [e for e in extras if provides_extra == None or e in provided_extras]

    # The targets to create as tuples of the name of the library, the name
    # of the target with its wheels, the member of the group that the target
    # is and the extras to include.
    base_whl_label = whl_extra_label("")
    pkg_targets = [(_name("", PY_LIBRARY_PUBLIC_LABEL), whl_file_label, "", _known(requested_extras))] + [
        (_name(extra, PY_LIBRARY_PUBLIC_LABEL), whl_extra_label(extra), extra, _known([extra]))
        for extra in extras_targets
    ] + ([(base_label, base_whl_label, "", [])] if has_base_target else [])

    # In the legacy mode the public targets of the members are the group
    # library together with the target of the member, because a member with
    # a marker is not in the group library on all of the platforms.
    legacy_members = {}
    if group_label:
        for extra in [""] + extras_targets:
            if is_member(extra):
                legacy_members[_name(extra, PY_LIBRARY_PUBLIC_LABEL)[1:]] = _name(extra, PY_LIBRARY_PUBLIC_LABEL)

    def _whl_impl(whl_name, extra):
        # In the legacy mode the targets with the wheels of the extras that
        # are members are the implementation targets that the group library
        # uses, and the public targets add the group library, like the
        # libraries of the members.
        if group_label and extra and is_member(extra):
            return "_" + whl_name
        return whl_name

    aliases = dict(aliases)

    if not requires_dist:
        # If the package is in a group but has no deps, we still need the labels to point at
        # the srcs targets so that the group implementation can use them.
        for name, whl_name, extra, _ in pkg_targets:
            aliases[name] = repo_label(PY_SRCS_LABEL)
            aliases[_whl_impl(whl_name, extra)] = repo_label(WHEEL_FILE)

    for alias, actual in aliases.items():
        native.alias(
            name = alias,
            actual = actual,
            visibility = visibility,
        )

    for public, impl in legacy_members.items() if hasattr(rules, "py_library") else []:
        rules.py_library(
            name = public,
            deps = [":" + impl, group_label.format(PY_LIBRARY_PUBLIC_LABEL)],
            visibility = visibility,
        )
    if group_label and hasattr(native, "filegroup"):
        # The wheel of the package is the only default output, the group
        # library only has the wheels of the members as `data`. The targets
        # are also `data`, because a `filegroup` does not forward the `data`
        # runfiles of its `srcs` without
        # `--incompatible_filegroup_runfiles_for_data`.
        public_wheels = {}
        if is_member(""):
            public_wheels[WHEEL_FILE_PUBLIC_LABEL] = ":" + whl_file_label
        for _, whl_name, extra, _ in pkg_targets:
            if _whl_impl(whl_name, extra) != whl_name:
                public_wheels[whl_name] = ":" + _whl_impl(whl_name, extra)
        for public, impl in public_wheels.items():
            wheels = [impl, group_label.format(WHEEL_FILE_PUBLIC_LABEL)]
            native.filegroup(
                name = public,
                srcs = wheels,
                data = wheels,
                visibility = visibility,
            )

    if not has_base_target:
        # The same visibility as the `pkg` and `whl` targets.
        base_visibility = visibility if group_label or not requires_dist else impl_vis
        native.alias(
            name = base_label,
            actual = ":" + PY_LIBRARY_PUBLIC_LABEL,
            visibility = base_visibility,
        )
        native.alias(
            name = base_whl_label,
            actual = ":" + WHEEL_FILE_PUBLIC_LABEL,
            visibility = base_visibility,
        )

    if not requires_dist:
        # If there are extras, then they will be visible in requires_dist.
        return

    # The settings for the deps that are included conditionally keyed by the
    # dep and the expression.
    settings = {}

    # The dependencies on the extras that are not available in the hub, they
    # are the same for all of the targets, so they are collected to warn once.
    missing_extras = {}

    # The dependencies on the extras of the other packages of the group that
    # are not members.
    unlisted_extras = {}

    def _pkg_label(dep):
        # The dependencies on the packages without extras are returned as
        # `foo[]`, if they need to use the `[]` target.
        dep_name, _, extra = dep.partition("[")
        return dep_template.format(
            name = dep_name,
            target = extra_label(extra.rstrip("]")) if extra else PY_LIBRARY_PUBLIC_LABEL,
        )

    reqs = parse_requires_dist(requires_dist)

    # In the legacy mode the targets of the extras of the packages of the
    # group would depend on each other and form cycles, so the dependencies
    # on the packages of the group only use the extras that are members,
    # whose public targets add the group library, and the public `pkg`
    # targets otherwise.
    dep_extras = hub_extras
    if group_label:
        # The extras that are members have public targets with the group.
        dep_extras = dict(hub_extras or {})
        for name, member_extras in nodes.items():
            dep_extras[name] = []
            for e in member_extras:
                if e and (hub_extras == None or e in (hub_extras.get(name) or [])):
                    dep_extras[name].append(e)

    # The targets of the extras use the same requirements, so the markers are
    # evaluated and the included packages are normalized once.
    cache = deps_cache(include)

    # Default `rules` structs and existing test mocks omit `select` when they
    # do not inspect conditional dependencies.
    if hasattr(rules, "select"):
        select_fn = rules.select
    else:
        select_fn = select

    def _whl_label(dep):
        # The wheels of the same package as `_pkg_label` uses.
        dep_name, _, extra = dep.partition("[")
        return dep_template.format(
            name = dep_name,
            target = whl_extra_label(extra.rstrip("]")) if extra else WHEEL_FILE_PUBLIC_LABEL,
        )

    for name, whl_name, extra, want_extras in pkg_targets:
        package_deps = deps(
            name = self_name,
            reqs = reqs,
            cache = cache,
            excludes = _excludes(extra),
            extras = want_extras,
            keep_extras = deps_with_extras,
            available_extras = dep_extras,
            empty_extras = deps_without_extras,
        )

        # The targets of the extras that are not requested are not used, so
        # there is nothing to warn about.
        if not extra or extra in used_extras:
            missing_extras.update({
                dep: None
                for dep in package_deps.missing_extras
                if not (group_label and dep.partition("[")[0] in nodes)
            })
            if is_hub_member:
                excluded = _excluded_extras(package_deps, nodes, hub_extras)
                unlisted_extras.update({dep: None for dep in excluded.unlisted})

                # The extras that are not locked are missing like they are
                # for the packages outside of the group.
                missing_extras.update({dep: None for dep in excluded.missing})
        conditions = _conditions(settings, package_deps)

        # Each library has a target with its wheel and the wheels of its
        # dependencies, which are the same packages as the library has.
        whl_deps = package_deps
        if hasattr(native, "filegroup"):
            # We include the whl file as srcs so that `$(location :whl)` expands to the whl file.
            # The transitive dependencies are available via the `data` attribute.
            native.filegroup(
                name = _whl_impl(whl_name, extra),
                srcs = [repo_label(WHEEL_FILE)],
                data = _deps(
                    deps = [],
                    package_deps = whl_deps,
                    conditions = _conditions(settings, whl_deps),
                    label = _whl_label,
                    select = select_fn,
                ),
                visibility = _visibility(extra),
            )

        if not hasattr(rules, "py_library"):
            continue

        rules.py_library(
            name = name,
            # We include as srcs to ensure that the (locations :pkg) works as expected.
            srcs = [repo_label(PY_SRCS_LABEL)],
            deps = _deps(
                # We include as deps, so that `PyInfo` and friends (e.g. `pyi_srcs`) get
                # propagated. Just passing the target as `srcs` is not enough to propagate
                # `pyi_srcs`, see `tests/base_rules/py_library`.
                deps = [repo_label(PY_SRCS_LABEL)],
                package_deps = package_deps,
                conditions = conditions,
                label = _pkg_label,
                select = select_fn,
            ),
            # Disable precompilation on this wrapper target to prevent duplicate
            # pyc generation; the underlying PY_SRCS_LABEL target handles it.
            precompile = "disabled",
            tags = tags,
            visibility = _visibility(extra),
        )

    for (_, expression), name in settings.items():
        rules.env_marker_setting(
            name = name,
            expression = expression,
            visibility = ["//visibility:private"],
        )

    for dep in sorted(unlisted_extras):
        rules.warn((
            "WARNING: {hub}: {} requires {dep}, but only the members of the group " +
            "'{group}' of 'experimental_requirement_cycles' are used for the " +
            "packages of the group, so the dependencies of the extra " +
            "'{extra}' would be missing; add '{dep}' to the group"
        ).format(
            self_desc,
            hub = dep_template.format(name = self_name, target = "").partition("//")[0],
            dep = dep,
            group = group_name,
            extra = dep.partition("[")[2].rstrip("]"),
        ))

    if missing_extras:
        # A single line for all of the targets and the platforms of this
        # repository. The dependencies are only known here, where the
        # `METADATA` of the wheel is read, so the warnings of the whl
        # repositories of a hub cannot be combined.
        rules.warn((
            "WARNING: {hub}: {} requires {deps}, but these extras are not in " +
            "the lock file; add them to the requirements or the lock file"
        ).format(
            self_desc,
            # The hub or, if the whl repositories depend on each other, the
            # whl repository of this package.
            hub = dep_template.format(name = self_name, target = "").partition("//")[0],
            deps = ", ".join(sorted(missing_extras)),
        ))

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

def _conditions(settings, package_deps):
    return {
        dep: _setting_name(settings, dep, expression)
        for dep, expression in package_deps.deps_select.items()
    }

def _setting_name(settings, dep, expression):
    """Return a unique name for the setting evaluating the expression for the dep.

    The first expression for a dep is named `include_<dep>` and any different
    expressions for the same dep get a numeric suffix. The suffix is separated
    with a `.`, which cannot be in a normalized name, so that the names do not
    clash with the ones of other deps, e.g. `baz_2`.
    """
    key = (dep, expression)
    if key not in settings:
        n = len([d for d, _ in settings if d == dep])
        settings[key] = "include_{}".format(dep) + (".{}".format(n + 1) if n else "")

    return settings[key]

def _deps(deps, package_deps, conditions, label, select):
    deps = [] + deps + [label(d) for d in sorted(package_deps.deps)]

    for dep in package_deps.deps_select:
        deps = deps + select({
            ":is_{}_true".format(conditions[dep]): [label(dep)],
            "//conditions:default": [],
        })

    return deps
