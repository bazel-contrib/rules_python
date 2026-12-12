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
    "group_member",
)
load(":pep508_deps.bzl", "deps", "parse_requires_dist")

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
            fail = fail,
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
            and `whl` targets include them, which is how the extras are used
            when there is no hub repository to select them, e.g. when using a
            vendored `requirements.bzl`. The `[<extra>]` targets are also
            created for the requested extras that the package does not
            provide and they are the same as the package without extras,
            because an unknown extra has no dependencies. A warning is
            printed for them, like `pip` does.
        include: {type}`list[str]` The list of packages to include.
        hub_extras: {type}`dict[str, list[str]] | None` The extras of
            each package that are available in the hub, which is the
            `packages` value of the hub `config.bzl`. A dependency on an
            extra that is not available uses the package without that extra
            and a warning is printed. The `[<extra>]` targets are created for
            the extras of this package, because the hub has aliases to them.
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
            targets, the `warn` function for printing the warnings and the
            `fail` function for the errors.
    """
    repo_label = Label(repo).same_package_label if repo else (lambda x: x)
    if aliases == None:
        aliases = {
            EXTRACTED_WHEEL_FILES: repo_label(EXTRACTED_WHEEL_FILES),
            DIST_INFO_LABEL: repo_label(DIST_INFO_LABEL),
            DATA_LABEL: repo_label(DATA_LABEL),
        }

    # The members of the group are the packages, e.g. `foo`, or the extras of
    # the packages, e.g. `foo[bar]`. Only the targets of the members are part
    # of the group.
    self_name = normalize_name(metadata_name)
    members = {group_member(m): None for m in group_deps} if group_name else {}
    member = lambda extra: "{}[{}]".format(self_name, extra) if extra else self_name
    is_member = lambda extra: member(extra) in members

    # There are no whl targets for the extras, so for the whl targets the
    # package is a member if the package or any of its extras is a member.
    whl_members = {m.partition("[")[0]: None for m in members}
    is_whl_member = self_name in whl_members

    # The target of an extra includes the package, so a member `foo[bar]`
    # also provides `foo` and the dependencies on the packages are compared
    # by the package name. Without the extras in the dependencies, e.g. with
    # the vendored `requirements.bzl`, a dependency on `foo[bar]` is a
    # dependency on `foo`, so only the package names are compared.
    dep_members = members | whl_members if deps_with_extras else whl_members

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
    # a member depend on the other members and the hub adds the group library
    # to them. In the legacy mode the `[<extra>]` targets are public and get
    # the other members through their public `pkg` targets, which are the
    # group library.
    is_hub_member = bool(group_name and not group_label and is_whl_member)

    def _excludes(extra):
        return dep_members if is_hub_member or is_member(extra) else []

    def _is_in_group_library(extra):
        # In the hub the implementation target of a member with an extra is
        # the package without extras on the platforms that do not request the
        # extra, so the package is always a part of the group library.
        return is_member(extra) or (is_hub_member and not extra)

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
    self_hub_extras = (hub_extras or {}).get(self_name, [])
    unknown_extras = sorted({
        normalize_name(e): None
        for e in requested_extras + list(self_hub_extras)
        if normalize_name(e) not in provided_extras
    })
    extras_targets = sorted(provided_extras.keys() + unknown_extras)
    used_extras = {
        normalize_name(e): None
        for e in requested_extras + list(self_hub_extras)
    }

    # The name and the version of the package for the warnings.
    self_desc = " ".join([metadata_name] + [
        t.partition("=")[2]
        for t in tags
        if t.startswith("pypi_version=")
    ])
    for extra in unknown_extras if provides_extra != None else []:
        rules.warn("WARNING: {} does not provide the extra '{}'".format(self_desc, extra))
    whl_file_label = ("_" if group_label and is_whl_member else "") + WHEEL_FILE_PUBLIC_LABEL

    # The `pkg` target includes the requested extras, so the package without
    # extras needs a separate target if any are requested. In the legacy mode
    # a member is only usable through the group library, which is built from
    # the implementation targets that include the requested extras, so `[]`
    # is the same as `pkg` there.
    base_label = extra_label("")
    is_legacy_member = bool(group_label and is_member(""))
    has_base_target = bool(requires_dist and requested_extras and not is_legacy_member)

    # The targets to create as tuples of the name, the member of the group
    # that the target is and the extras to include.
    pkg_targets = [(_name("", PY_LIBRARY_PUBLIC_LABEL), "", requested_extras)] + [
        (_name(extra, PY_LIBRARY_PUBLIC_LABEL), extra, [extra])
        for extra in extras_targets
    ] + ([(base_label, "", [])] if has_base_target else [])

    aliases = dict(aliases)
    if group_label:
        for extra in [""] + extras_targets:
            if is_member(extra):
                aliases[extra_label(extra) if extra else PY_LIBRARY_PUBLIC_LABEL] = group_label.format(PY_LIBRARY_PUBLIC_LABEL)
        if is_whl_member:
            aliases[WHEEL_FILE_PUBLIC_LABEL] = group_label.format(WHEEL_FILE_PUBLIC_LABEL)

    if not requires_dist:
        # If the package is in a group but has no deps, we still need the labels to point at
        # the srcs targets so that the group implementation can use them.
        aliases[whl_file_label] = repo_label(WHEEL_FILE)
        for name, _, _ in pkg_targets:
            aliases[name] = repo_label(PY_SRCS_LABEL)

    for alias, actual in aliases.items():
        native.alias(
            name = alias,
            actual = actual,
            visibility = visibility,
        )

    if not has_base_target:
        # The same visibility as the `pkg` target.
        native.alias(
            name = base_label,
            actual = ":" + PY_LIBRARY_PUBLIC_LABEL,
            visibility = visibility if group_label or not requires_dist else impl_vis,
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

    def _pkg_label(dep):
        dep_name, _, extra = dep.partition("[")
        return dep_template.format(
            name = dep_name,
            target = extra_label(extra.rstrip("]")) if extra else PY_LIBRARY_PUBLIC_LABEL,
        )

    reqs = parse_requires_dist(requires_dist)
    whl_label = lambda dep: dep_template.format(name = dep, target = WHEEL_FILE_PUBLIC_LABEL)

    if hasattr(native, "filegroup"):
        # We include the whl file as srcs so that `$(location :whl)` expands to the whl file.
        # The transitive dependencies are available via the `data` attribute. Only the
        # requested extras are included, like in the `pkg` target, and the members of
        # the group are compared by the package name, see `whl_members` above.
        whl_deps = deps(
            name = self_name,
            reqs = reqs,
            include = include,
            excludes = whl_members if is_whl_member else [],
            extras = requested_extras,
        )
        native.filegroup(
            name = whl_file_label,
            srcs = [repo_label(WHEEL_FILE)],
            data = _deps(
                deps = [],
                package_deps = whl_deps,
                conditions = _conditions(settings, whl_deps),
                label = whl_label,
            ),
            visibility = visibility if group_label and not is_whl_member else impl_vis,
        )

    if not hasattr(rules, "py_library"):
        pkg_targets = []

    for name, extra, want_extras in pkg_targets:
        package_deps = deps(
            name = self_name,
            reqs = reqs,
            include = include,
            excludes = _excludes(extra),
            extras = want_extras,
            keep_extras = deps_with_extras,
            available_extras = hub_extras,
        )

        # The targets of the extras that are not requested are not used, so
        # there is nothing to warn about.
        if not extra or extra in used_extras:
            missing_extras.update({dep: None for dep in package_deps.missing_extras})
        if _is_in_group_library(extra):
            outside = _extras_outside_group(package_deps, whl_members)
            if outside:
                rules.fail((
                    "The package '{}' in the group '{}' of " +
                    "'experimental_requirement_cycles' depends on {}, which " +
                    "would be a dependency cycle; add {} to the group"
                ).format(
                    member(extra),
                    group_name,
                    ", ".join(["'{}'".format(d) for d in outside]),
                    "them" if len(outside) > 1 else "it",
                ))
                return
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
                conditions = _conditions(settings, package_deps),
                label = _pkg_label,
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

    for dep in sorted(missing_extras):
        rules.warn((
            "WARNING: {} requires {dep}, but the extra '{extra}' is not in the " +
            "lock file; add {dep} to the requirements or the lock file"
        ).format(
            self_desc,
            dep = dep,
            extra = dep.partition("[")[2].rstrip("]"),
        ))

def _extras_outside_group(package_deps, whl_members):
    """Return the deps on the extras of the members that are not members.

    The members list their extras explicitly, so a dependency on `foo[bar]`
    is not a part of the group if only `foo` or another extra of `foo` is a
    member. The target of the extra in the hub includes the group library, so
    it would depend back on the group and Bazel would report a dependency
    cycle.

    Args:
        package_deps: {type}`struct` the value returned by {obj}`deps`, which
            does not have the dependencies on the members.
        whl_members: {type}`dict[str, None]` the normalized names of the
            packages that are members or have extras that are members.

    Returns:
        {type}`list[str]` the sorted dependencies, e.g. `["foo[bar]"]`.
    """
    return sorted([
        dep
        for dep in package_deps.deps + package_deps.deps_select.keys()
        if "[" in dep and dep.partition("[")[0] in whl_members
    ])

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

def _deps(deps, package_deps, conditions, label):
    deps = [] + deps + [label(d) for d in sorted(package_deps.deps)]

    for dep in package_deps.deps_select:
        deps = deps + select({
            ":is_{}_true".format(conditions[dep]): [label(dep)],
            "//conditions:default": [],
        })

    return deps
