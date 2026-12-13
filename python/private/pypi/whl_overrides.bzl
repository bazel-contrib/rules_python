"""Parse the `pip.override` tags into the patches for each hub."""

load("@pypackaging.bzl", "pypackaging")
load("//python/private:normalize_name.bzl", "normalize_name")
load(":parse_whl_name.bzl", "parse_whl_name")
load(":version_eq.bzl", "version_eq")

def _patch_args(patch_strip):
    return struct(
        # int: the number of the leading path segments to strip.
        patch_strip = patch_strip,
        # list[str]: the package versions to patch, `*` for all of them.
        versions = [],
        # list[str]: the wheel file names to patch.
        whls = [],
        # list[int]: the position of the patch among the package overrides
        # of the package, empty if it is only used by the file overrides.
        order = [],
    )

def parse_whl_overrides(modules, *, logger = None, _fail = fail):
    """Collect the `pip.override` tags of the root module.

    Args:
        modules: {type}`list[module]` the `module_ctx.modules`.
        logger: {type}`struct | None` the logger for the ignored overrides.
        _fail: {type}`callable` the function to call on errors, for tests.

    Returns:
        {type}`struct` the overrides, see the fields below.
    """
    files = {}
    packages = {}
    seen_files = {}
    seen_packages = {}
    for module in modules:
        for attr in module.tags.override:
            if not module.is_root:
                # Overrides are only supported in root modules.
                if logger:
                    logger.info(lambda: "Ignoring pip.override({} = '{}') of the non-root module '{}'".format(
                        "file" if attr.file else "package",
                        attr.file or attr.package,
                        module.name,
                    ))
                continue

            if bool(attr.file) == bool(attr.package):
                _fail("pip.override needs exactly one of 'file' or 'package', got: file = '{}', package = '{}'".format(attr.file, attr.package))
                continue

            if attr.file:
                _add_file_override(files, seen_files, attr, _fail = _fail)
            else:
                _add_package_override(packages, seen_packages, attr, _fail = _fail)

    return struct(
        # dict[str, dict[str, dict[Label, struct]]]: the patches by the hub
        # name (an empty string for all hubs) and the normalized name of the
        # package, which apply to the wheel files.
        files = files,
        # dict[str, dict[str, dict[Label, struct]]]: the patches by the hub
        # name (an empty string for all hubs) and the normalized name of the
        # package, which apply to the versions of the package.
        packages = packages,
    )

def _add_patches(patches, attr, *, name, version = None, whl = None, _fail):
    for patch in attr.patches:
        args = patches.setdefault(patch, _patch_args(attr.patch_strip))
        if args.patch_strip != attr.patch_strip:
            _fail("The patch '{}' for package '{}' is used with different 'patch_strip' values, use a copy of the patch file".format(patch, name))
            continue
        if whl:
            args.whls.append(whl)
        else:
            args.versions.append(version or "*")

def _add_file_override(files, seen_files, attr, *, _fail):
    if not attr.file.endswith(".whl"):
        _fail("Only whl overrides are supported at this time")
        return

    key = (attr.hub_name, attr.file)
    if key in seen_files:
        _fail("Duplicate module overrides for '{}'{}".format(
            attr.file,
            " in hub '{}'".format(attr.hub_name) if attr.hub_name else "",
        ))
        return
    seen_files[key] = None

    whl_name = normalize_name(parse_whl_name(attr.file).distribution)
    patches = files.setdefault(attr.hub_name, {}).setdefault(whl_name, {})
    _add_patches(patches, attr, name = attr.file, whl = attr.file, _fail = _fail)

def _parse_package(package, *, _fail):
    """Parse `<name>`, `<name>@<version>` or `<name>==<version>`.

    Args:
        package: {type}`str` the value of `pip.override.package`.
        _fail: {type}`callable` the function to call on errors.

    Returns:
        {type}`tuple[str, str] | None` the name as written and the exact
        version (empty for all versions), `None` on errors.
    """
    error = "pip.override(package = '{}') needs to be '<name>', '<name>@<version>' or '<name>==<version>'".format(package)
    name, at, version = package.partition("@")
    if at:
        # The `rules_pycross` style, which is not PEP 508.
        name, version = name.strip(), version.strip()
        if not pypackaging.utils.is_normalized_name(pypackaging.utils.canonicalize_name(name)):
            _fail("{}, got the name '{}'".format(error, name))
            return None
        if not pypackaging.version.try_parse(version):
            _fail("{}, got '{}' which is not a valid PEP 440 version; wildcards and version specifiers are not supported".format(error, version))
            return None
        package = "{}=={}".format(name, version)

    req = pypackaging.requirements.parse(package)
    if req.url or req.extras or req.marker:
        _fail("{}; URLs, extras and markers are not supported".format(error))
        return None

    specs = req.specifier.specs
    if not specs:
        return req.raw_name, ""

    if len(specs) > 1 or specs[0].operator != "==" or specs[0].version.endswith(".*"):
        _fail("{}; wildcards and version specifiers other than '==' are not supported".format(error))
        return None

    if not pypackaging.version.try_parse(specs[0].version):
        _fail("{}, got '{}' which is not a valid PEP 440 version".format(error, specs[0].version))
        return None

    return req.raw_name, specs[0].version

def _add_package_override(packages, seen_packages, attr, *, _fail):
    parsed = _parse_package(attr.package, _fail = _fail)
    if parsed == None:
        return
    name, version = parsed

    # The key of the version, so that equal versions (`1.2` and `1.2.0`) are
    # duplicates.
    version_key = pypackaging.version.parse(version).key if version else None

    whl_name = normalize_name(name)
    key = (attr.hub_name, whl_name, version_key)
    if key in seen_packages:
        _fail("Duplicate module overrides for package '{}'{}".format(
            attr.package,
            " in hub '{}'".format(attr.hub_name) if attr.hub_name else "",
        ))
        return
    seen_packages[key] = None

    patches = packages.setdefault(attr.hub_name, {}).setdefault(whl_name, {})
    _add_patches(patches, attr, name = attr.package, version = version, _fail = _fail)

def whl_overrides_for_hub(overrides, hub_names, *, _fail = fail):
    """Get the patches of the packages in a hub.

    The patches of a wheel are applied in this order: the wheel file
    overrides for all hubs, the wheel file overrides for the hub, the package
    overrides for all hubs and then the package overrides for the hub. The
    dict has the order of the file overrides and `order` has the position of
    the patch among the package overrides, see {obj}`get_whl_patches`.

    Args:
        overrides: {type}`struct` the result of {obj}`parse_whl_overrides`.
        hub_names: {type}`list[str]` the names that `pip.override.hub_name`
            can use for the hub: the name of the hub and the names declared
            in `pip.parse` if the hub was renamed.
        _fail: {type}`callable` the function to call on errors, for tests.

    Returns:
        {type}`dict[str, dict[Label, struct]]` the patches for each package
        name with the `patch_strip`, the wheel file names (`whls`) and the
        versions (`versions`, `*` for all) that they apply to and the
        position among the package overrides (`order`).
    """
    keys = [""]
    for hub_name in hub_names:
        if hub_name not in keys:
            keys.append(hub_name)

    ret = {}
    for is_package, overrides_by_hub in [(False, overrides.files), (True, overrides.packages)]:
        for key in keys:
            for whl_name, patches in overrides_by_hub.get(key, {}).items():
                whl_patches = ret.setdefault(whl_name, {})
                for patch, args in patches.items():
                    _add_hub_patch(whl_patches, whl_name, patch, args, is_package = is_package, _fail = _fail)

    return ret

def _add_hub_patch(whl_patches, whl_name, patch, args, *, is_package, _fail):
    existing = whl_patches.get(patch)
    if existing and existing.patch_strip != args.patch_strip:
        _fail("The patch '{}' for package '{}' is used with different 'patch_strip' values, use a copy of the patch file".format(patch, whl_name))
        return

    merged = _patch_args(args.patch_strip)
    if existing:
        merged.whls.extend(existing.whls)
        merged.versions.extend(existing.versions)
        merged.order.extend(existing.order)
    merged.whls.extend(args.whls)
    merged.versions.extend(args.versions)
    if is_package and not merged.order:
        merged.order.append(len([p for p in whl_patches.values() if p.order]))

    # The key keeps its position in the dict, which is the order of the file
    # overrides.
    whl_patches[patch] = merged

def encode_whl_patches(patches):
    """Encode the patches of a package for the `whl_patches` attribute.

    Args:
        patches: {type}`dict[Label, struct]` the patches of a package from
            {obj}`whl_overrides_for_hub`.

    Returns:
        {type}`dict[Label, str]` the patches and their JSON encoded args,
        without the empty `whls` and `versions`, so that the args of the wheel
        file overrides stay the same as before.
    """
    ret = {}
    for patch, args in patches.items():
        encoded = {"patch_strip": args.patch_strip}
        if args.versions:
            encoded["versions"] = args.versions
            encoded["order"] = args.order[0]
        if args.whls:
            encoded["whls"] = args.whls
        ret[patch] = json.encode(encoded)
    return ret

def unmatched_whl_overrides(overrides, hubs, *, logger = None):
    """Find the overrides that do not match any package or wheel file.

    An override passes if it matches in any of the hubs that it applies to.
    If it matches nothing and a part of one of the hubs was not evaluated, the
    check is skipped, because that part may have the package.

    Args:
        overrides: {type}`struct` the result of {obj}`parse_whl_overrides`.
        hubs: {type}`dict[str, struct]` the hubs by name with:
            * `declared_names`: {type}`list[str]` the names declared in
              `pip.parse`, which differ from the name of the hub if the hub
              was renamed.
            * `packages`: {type}`dict[str, list[str]]` the versions of each
              package by the normalized name, with an empty string for a
              version that is not known.
            * `files`: {type}`dict[str, list[str]]` the known wheel file names
              of each package by the normalized name.
            * `built_versions`: {type}`dict[str, list[str]]` the versions of
              each package by the normalized name that have no known wheel
              file name, e.g. of a wheel built from an sdist, with an empty
              string for a version that is not known, e.g. of a VCS
              requirement.
            * `is_partial`: {type}`bool` whether a part of the hub was
              skipped, e.g. a Python version without a host interpreter. Such
              a hub may have more packages and versions than `packages`.
        logger: {type}`struct | None` the logger for the skipped checks.

    Returns:
        {type}`list[str]` the error messages, empty if all overrides match.
    """
    errors = []
    hub_names = {}
    for overrides_by_hub in [overrides.files, overrides.packages]:
        hub_names.update({hub_name: None for hub_name in overrides_by_hub})
    hub_names = sorted(hub_names)
    for hub_name in hub_names:
        selected = [
            hub
            for name, hub in sorted(hubs.items())
            if not hub_name or hub_name == name or hub_name in hub.declared_names
        ]
        if hub_name and not selected:
            errors.append("pip.override(hub_name = '{}') refers to a hub that does not exist".format(hub_name))
            continue

        is_partial = bool([hub for hub in selected if hub.is_partial])
        suffix = " in hub '{}'".format(hub_name) if hub_name else ""

        check = struct(
            errors = errors,
            is_partial = is_partial,
            logger = logger,
            suffix = suffix,
        )

        for whl_name, patches in sorted(overrides.files.get(hub_name, {}).items()):
            files = {}
            built_versions = {}
            for hub in selected:
                files.update({f: None for f in hub.files.get(whl_name, [])})
                built_versions.update({v: None for v in hub.built_versions.get(whl_name, [])})

            for args in patches.values():
                for whl in args.whls:
                    _check(
                        check,
                        "file = '{}'".format(whl),
                        whl in files or _is_built(whl, built_versions),
                        ("does not match any wheel", "remove the override or update the file name"),
                    )

        for whl_name, patches in sorted(overrides.packages.get(hub_name, {}).items()):
            versions = None
            for hub in selected:
                if whl_name in hub.packages:
                    versions = (versions or {}) | {v: None for v in hub.packages[whl_name]}

            _check(
                check,
                "package = '{}'".format(whl_name),
                versions != None,
                ("does not match any package", "remove the override or update the package name"),
            )
            if versions == None:
                continue

            wanted = {}
            for args in patches.values():
                wanted.update({v: None for v in args.versions if v != "*"})

            for want in wanted:
                _check(
                    check,
                    "package = '{}@{}'".format(whl_name, want),
                    # A version that is not known, e.g. of a VCS requirement,
                    # may match.
                    "" in versions or bool([v for v in versions if version_eq(v, want)]),
                    (
                        "does not match any version of the package",
                        "remove the override or update the version, got: {}".format(", ".join(sorted(versions))),
                    ),
                )

    return errors

def _is_built(whl, built_versions):
    """Tell if a wheel file can be built from a pinned version.

    Args:
        whl: {type}`str` the wheel file name of a `file` override.
        built_versions: {type}`dict[str, None]` the pinned versions of the
            package without a known wheel file name.

    Returns:
        {type}`bool` whether the version of the wheel is one of them, or one
        of them is not known, e.g. of a VCS requirement.
    """
    if "" in built_versions:
        return True

    version = parse_whl_name(whl).version
    return bool([v for v in built_versions if version_eq(v, version)])

def _check(check, override, is_matched, error):
    """Report an override that does not match.

    Args:
        check: {type}`struct` the `errors` list, the `logger`, whether the
            selected hubs are partially evaluated (`is_partial`) and the
            `suffix` of the messages.
        override: {type}`str` the attributes of the override.
        is_matched: {type}`bool` whether the override matches.
        error: {type}`tuple[str, str]` the error and the hint.
    """
    if is_matched:
        return
    if check.is_partial:
        if check.logger:
            check.logger.info(lambda: "Not checking pip.override({}){}, because a part of the hub is not evaluated".format(override, check.suffix))
        return
    check.errors.append("pip.override({}) {}{}; {}".format(override, error[0], check.suffix, error[1]))
