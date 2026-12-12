"""Parse the `pip.override` tags into the patches for each hub."""

load("//python/private:normalize_name.bzl", "normalize_name")
load(":parse_whl_name.bzl", "parse_whl_name")

# The characters that are not a part of a `<name>` or a `<name>@<version>`,
# e.g. the ones of a requirement specifier.
_INVALID_PACKAGE_CHARS = "=<>!~ ;["

def _patch_args(patch_strip):
    return struct(
        # int: the number of the leading path segments to strip.
        patch_strip = patch_strip,
        # list[str]: the package versions to patch, `*` for all of them.
        versions = [],
        # list[str]: the wheel file names to patch.
        whls = [],
    )

def parse_whl_overrides(modules, *, _fail = fail):
    """Collect the `pip.override` tags of the root module.

    Args:
        modules: {type}`list[module]` the `module_ctx.modules`.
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
                # Overrides are only supported in root modules. Silently
                # ignore the override:
                continue

            if bool(attr.file) == bool(attr.package):
                _fail("pip.override needs exactly one of 'file' or 'package', got: file = '{}', package = '{}'".format(attr.file, attr.package))
                continue

            if attr.file:
                _add_file_override(files, seen_files, attr, _fail = _fail)
            else:
                _add_package_override(packages, seen_packages, attr, _fail = _fail)

    return struct(
        # dict[str, dict[Label, struct]]: the patches by the normalized name
        # of the package, which apply to the wheel files in all of the hubs.
        files = files,
        # dict[str, dict[str, dict[Label, struct]]]: the patches by the hub
        # name (an empty string for all hubs) and the normalized name of the
        # package, which apply to the versions of the package.
        packages = packages,
    )

def _add_file_override(files, seen_files, attr, *, _fail):
    if attr.hub_name:
        _fail("pip.override(file = '{}') applies to all hubs and does not support 'hub_name'".format(attr.file))
        return

    if not attr.file.endswith(".whl"):
        _fail("Only whl overrides are supported at this time")
        return

    if attr.file in seen_files:
        _fail("Duplicate module overrides for '{}'".format(attr.file))
        return
    seen_files[attr.file] = None

    whl_name = normalize_name(parse_whl_name(attr.file).distribution)
    for patch in attr.patches:
        patches = files.setdefault(whl_name, {})
        patches.setdefault(patch, _patch_args(attr.patch_strip)).whls.append(attr.file)

def _add_package_override(packages, seen_packages, attr, *, _fail):
    name, sep, version = attr.package.partition("@")
    has_invalid_chars = bool([
        c
        for c in _INVALID_PACKAGE_CHARS.elems()
        if c in attr.package
    ])
    if (sep and not version) or not name or has_invalid_chars:
        _fail("pip.override(package = '{}') needs to be a package name or '<name>@<version>'".format(attr.package))
        return

    whl_name = normalize_name(name)
    key = (attr.hub_name, whl_name, version)
    if key in seen_packages:
        _fail("Duplicate module overrides for package '{}'{}".format(
            attr.package,
            " in hub '{}'".format(attr.hub_name) if attr.hub_name else "",
        ))
        return
    seen_packages[key] = None

    patches = packages.setdefault(attr.hub_name, {}).setdefault(whl_name, {})
    for patch in attr.patches:
        args = patches.setdefault(patch, _patch_args(attr.patch_strip))
        if args.patch_strip != attr.patch_strip:
            _fail("The patch '{}' for package '{}' is used with different 'patch_strip' values, use a copy of the patch file".format(patch, attr.package))
            continue
        args.versions.append(version or "*")

def whl_overrides_for_hub(overrides, hub_name, *, _fail = fail):
    """Get the patches of the packages in a hub.

    Args:
        overrides: {type}`struct` the result of {obj}`parse_whl_overrides`.
        hub_name: {type}`str` the name of the hub.
        _fail: {type}`callable` the function to call on errors, for tests.

    Returns:
        {type}`dict[str, dict[Label, struct]]` the patches for each package
        name with the `patch_strip` and the wheel file names (`whls`) and the
        versions (`versions`, `*` for all) that they apply to.
    """
    ret = {}
    for whl_name, patches in overrides.files.items():
        ret[whl_name] = dict(patches)

    for key in ["", hub_name]:
        for whl_name, patches in overrides.packages.get(key, {}).items():
            whl_patches = ret.setdefault(whl_name, {})
            for patch, args in patches.items():
                existing = whl_patches.get(patch)
                if not existing:
                    whl_patches[patch] = args
                    continue

                if existing.patch_strip != args.patch_strip:
                    _fail("The patch '{}' for package '{}' is used with different 'patch_strip' values, use a copy of the patch file".format(patch, whl_name))
                    continue

                merged = _patch_args(existing.patch_strip)
                merged.whls.extend(existing.whls)
                merged.versions.extend(existing.versions + args.versions)
                whl_patches[patch] = merged

    return ret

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
        if args.whls:
            encoded["whls"] = args.whls
        ret[patch] = json.encode(encoded)
    return ret

def unmatched_whl_overrides(overrides, hub_packages):
    """Find the package overrides that do not match any package.

    Args:
        overrides: {type}`struct` the result of {obj}`parse_whl_overrides`.
        hub_packages: {type}`dict[str, list[str]]` the normalized package names of
            each hub.

    Returns:
        {type}`list[str]` the error messages, empty if all overrides match.
    """
    errors = []
    for hub_name, packages in sorted(overrides.packages.items()):
        if hub_name and hub_name not in hub_packages:
            errors.append("pip.override(hub_name = '{}') refers to a hub that does not exist".format(hub_name))
            continue

        hubs = [hub_name] if hub_name else hub_packages.keys()
        for whl_name in sorted(packages):
            if not [h for h in hubs if whl_name in hub_packages[h]]:
                errors.append("pip.override(package = '{}') does not match any package{}".format(
                    whl_name,
                    " in hub '{}'".format(hub_name) if hub_name else "",
                ))

    return errors
