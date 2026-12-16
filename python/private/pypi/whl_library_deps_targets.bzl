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
            and `whl` targets include them. The `[<extra>]` targets are also
            created for the requested extras that the package does not
            provide and they are the same as the package without extras,
            because an unknown extra has no dependencies. A warning is
            printed for them, like `pip` does.
        include: {type}`list[str]` The list of packages to include.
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
        excludes = group_deps,
        py_library_label = py_library_label,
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
            whl_file_label: repo_label(WHEEL_FILE),
        } | {
            lib.name: repo_label(PY_SRCS_LABEL)
            for lib in targets.libraries
        }

    for alias, actual in aliases.items():
        native.alias(
            name = alias,
            actual = actual,
            visibility = visibility,
        )

    for alias, actual in targets.aliases.items():
        native.alias(
            name = alias,
            actual = actual,
            visibility = targets.libraries[0].visibility,
        )

    if not requires_dist:
        if targets.pkg:
            native.alias(
                name = targets.pkg.name,
                actual = repo_label(PY_SRCS_LABEL),
                visibility = visibility,
            )

        # If there are extras, then they will be visible in requires_dist.
        return

    package_deps = _parse_requires_dist(
        name = metadata_name,
        requires_dist = requires_dist,
        include = include,
        libraries = targets.libraries,
        requested = targets.requested,
    )

    settings = _config_settings(
        package_deps = package_deps.libraries.values() + [package_deps.whl],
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
        # We include the whl file as srcs so that `$(location :whl)` expands to the whl file.
        # The transitive dependencies are available via the `data` attribute.
        native.filegroup(
            name = whl_file_label,
            srcs = [repo_label(WHEEL_FILE)],
            data = _deps(
                deps = [],
                package_deps = package_deps.whl,
                settings = settings,
                label = lambda dep: dep_template.format(
                    name = dep,
                    target = WHEEL_FILE_PUBLIC_LABEL,
                ),
                select = select_fn,
            ),
            visibility = impl_vis,
        )

    if hasattr(rules, "py_library"):
        _py_libraries(
            libraries = targets.libraries,
            package_deps = package_deps.libraries,
            settings = settings,
            srcs = repo_label(PY_SRCS_LABEL),
            label = lambda dep: dep_template.format(
                name = dep,
                target = PY_LIBRARY_PUBLIC_LABEL,
            ),
            select = select_fn,
            rules = rules,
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
        excludes,
        py_library_label,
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
        excludes: {type}`list[str]` The fellow members of the group.
        py_library_label: {type}`str` The name of the library target that
            includes the requested extras.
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
        * requested: {type}`list[str]` The requested extras that the package
          provides, which the `whl` target includes.
        * pkg: {type}`struct | None` The `pkg` library, which depends on the
          targets of the requested extras. It is `None` if no extras are
          requested, because then the base library is `pkg`, and in the
          legacy group mode, because `pkg` is the alias to the group library
          and the `[]` target is not created.
        * aliases: {type}`dict[str, str]` The aliases to create, i.e. `[]`
          if the base library is `pkg`.
    """
    requested_extras = sorted({normalize_name(e): None for e in extras})
    provided_extras = {normalize_name(e): None for e in provides_extra or []}
    unknown_extras = [e for e in requested_extras if e not in provided_extras]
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
        # the `[<extra>]` targets add the extra to the group library.
        base = ":" + PY_LIBRARY_PUBLIC_LABEL
        libraries = [_library(py_library_label, requested_extras)]
        pkg = None
    elif not requested_extras:
        # Without the requested extras `pkg` is the package without extras,
        # so that there is a single library like without the extras, and
        # `[]` is the alias to it.
        base = ":" + PY_LIBRARY_PUBLIC_LABEL
        libraries = [_library(PY_LIBRARY_PUBLIC_LABEL, [])]
        aliases[extra_label("")] = base
        pkg = None
    else:
        base = ":" + extra_label("")
        libraries = [_library(extra_label(""), [])]
        pkg = struct(
            # {type}`str` The name of the library.
            name = PY_LIBRARY_PUBLIC_LABEL,
            # {type}`list[str]` The targets of the requested extras.
            deps = [
                ":" + extra_label(e)
                for e in requested_extras
            ],
            # {type}`list[str]` The tags of the library.
            tags = tags + [
                "pypi_extra={}".format(e)
                for e in requested_extras
            ],
            # {type}`list[str]` The visibility of the library.
            visibility = impl_vis,
        )

    for extra in sorted(provided_extras.keys() + unknown_extras):
        libraries.append(_library(
            extra_label(extra),
            [extra],
            base = base,
            is_member = False,
        ))

    return struct(
        # {type}`list[struct]` The libraries to create.
        libraries = libraries,
        # {type}`list[str]` The requested extras that are provided.
        requested = [e for e in requested_extras if _is_provided(e)],
        # {type}`struct | None` The `pkg` library that depends on the
        # requested extras, `None` if there is no such library.
        pkg = pkg,
        # {type}`dict[str, str]` The aliases to create with the visibility of
        # the libraries.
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
    desc = " ".join([name] + [
        t.partition("=")[2]
        for t in tags
        if t.startswith("pypi_version=")
    ])
    repo = dep_template.format(
        name = normalize_name(name),
        target = "",
    ).partition("//")[0]
    for extra in unknown_extras:
        warn("WARNING: {}: {} does not provide the extra '{}'".format(
            repo,
            desc,
            extra,
        ))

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
        requested):
    """Parse the `Requires-Dist` into the deps of each library.

    Args:
        name: {type}`str` The package name.
        requires_dist: {type}`list[str]` The `Requires-Dist` values.
        include: {type}`list[str]` The packages to include.
        libraries: {type}`list[struct]` The libraries from
            `_extras_targets`.
        requested: {type}`list[str]` The requested extras.

    Returns:
        {type}`struct` with the fields:
        * libraries: {type}`dict[str, struct]` the deps of each library
          keyed by its name. The libraries of the extras only have the deps
          that are not in their base library.
        * whl: {type}`struct` the deps of the package with the requested
          extras.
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
        )

    # The deps of the package without extras for each of the `excludes`.
    base_deps = {}
    ret = {}
    for lib in libraries:
        lib_deps = _deps_of(lib.extras, lib.excludes)
        if lib.base:
            key = tuple(lib.excludes)
            if key not in base_deps:
                base_deps[key] = _deps_of([], lib.excludes)
            lib_deps = _added_deps(lib_deps, base_deps[key])
        ret[lib.name] = lib_deps

    # The package itself is installed without the extras, so the wheels of
    # `pkg` are the ones of the package without the extras and of the
    # requested extras, like the libraries of the extras.
    return struct(
        libraries = ret,
        whl = _deps_of([""] + requested, libraries[0].excludes),
    )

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

def _deps(deps, package_deps, settings, label, select):
    deps = [] + deps + [label(d) for d in sorted(package_deps.deps)]

    for dep, expression in package_deps.deps_select.items():
        deps = deps + select({
            ":is_{}_true".format(settings[(dep, expression)]): [label(dep)],
            "//conditions:default": [],
        })

    return deps
