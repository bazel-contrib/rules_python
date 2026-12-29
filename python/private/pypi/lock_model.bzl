"""A lock file format independent model of the locked packages.

The lock file parsers (e.g. `uv_lock.bzl`) translate the lock file into a list
of {obj}`lock_entry` values and {obj}`lock_requirements` selects the
distribution for each target platform and returns the same structs as
`parse_requirements`.
"""

load("//python/private:normalize_name.bzl", "normalize_name")
load(":select_whl.bzl", "select_whl")

def lock_dist(*, filename, url, digest, requirement = ""):
    """A distribution file (a wheel or an sdist) of a locked package.

    Args:
        filename: {type}`str` the file name.
        url: {type}`str` the URL to download the file from.
        digest: {type}`str` the `<algo>:<digest>` of the file or an empty
            string if it is unknown.
        requirement: {type}`str` a direct reference that `pip` builds the
            file from (e.g. `https://example.org/foo.tar.gz --hash=...`), it
            is used instead of the pinned version if it is set.

    Returns:
        {type}`struct` the distribution.
    """
    return struct(
        # str: distribution filename, or empty when not downloadable directly.
        filename = filename,
        # str: URL to download the distribution file from, or empty.
        url = url,
        # str: `<algo>:<digest>` hash string, or empty if unknown.
        digest = digest,
        # str: pip direct reference suffix used instead of the pinned version.
        requirement = requirement,
    )

def lock_entry(
        *,
        name,
        version,
        target_platforms,
        index_url = "",
        extras = [],
        wheels = [],
        sdist = None,
        direct_requirement = ""):
    """A single locked package.

    Args:
        name: {type}`str` the distribution name as written in the lock file.
        version: {type}`str` the locked version, empty for the local
            projects without a version, which have no files.
        target_platforms: {type}`list[str]` the target platforms that need
            this package.
        index_url: {type}`str` the index URL of the package.
        extras: {type}`list[str]` the extras to install.
        wheels: {type}`list[struct]` the {obj}`lock_dist` wheels.
        sdist: {type}`struct | None` the {obj}`lock_dist` sdist.
        direct_requirement: {type}`str` a direct reference that `pip` builds
            the package from (e.g. `git+https://...@<commit>`), used when
            there are no files to download.

    Returns:
        {type}`struct` the lock entry.
    """
    return struct(
        # str: distribution name as written in the lock file.
        name = name,
        # str: locked version, or empty for versionless local projects.
        version = version,
        # list[str]: target platform names that need this package.
        target_platforms = target_platforms,
        # str: package index URL, or empty if none.
        index_url = index_url,
        # list[str]: extra names to install for this package.
        extras = extras,
        # list[struct]: candidate wheel `lock_dist` values.
        wheels = wheels,
        # struct | None: source distribution `lock_dist`, if available.
        sdist = sdist,
        # str: pip direct reference suffix when no downloadable file exists.
        direct_requirement = direct_requirement,
    )

def _select_entry_srcs(entry, *, platforms, extra_pip_args, logger):
    """Select and group per-platform distributions for one lock entry.

    Args:
        entry: {type}`struct` a {obj}`lock_entry` value.
        platforms: {type}`dict[str, struct]` A dict of platform name to
            platform info (containing `.env` with {pep}`508` marker
            environment, `.whl_platform_tags`, and `.whl_abi_tags`).
        extra_pip_args: {type}`list[str]` Extra pip arguments to pass through.
        logger: {type}`struct` A logger for diagnostic messages.

    Returns:
        {type}`list[struct]` Per-distribution source structs for this entry.
    """
    name = entry.name
    extra_str = ""
    if entry.extras:
        extra_str = "[{}]".format(",".join(entry.extras))
    pinned = "{name}{extras}=={version}".format(
        name = name,
        extras = extra_str,
        version = entry.version,
    )
    direct_prefix = "{name}{extras} @ ".format(
        name = name,
        extras = extra_str,
    )

    fallback_dist = entry.sdist
    if not fallback_dist and entry.direct_requirement:
        # A direct reference is not a downloadable artifact. Leave `url` and
        # `filename` empty, matching `foo @ git+...` from a requirements file,
        # so `pip` builds it from the requirement line instead of the Bazel
        # downloader trying to fetch the URL.
        fallback_dist = lock_dist(
            filename = "",
            url = "",
            digest = "",
            requirement = entry.direct_requirement,
        )

    plat_to_dist = {}
    for p in entry.target_platforms:
        platform = platforms.get(p)
        if not platform:
            continue

        best_wheel = None
        if entry.wheels:
            best_wheel = select_whl(
                whls = entry.wheels,
                python_version = platform.env.get(
                    "python_full_version",
                    "3",
                ),
                whl_platform_tags = platform.whl_platform_tags,
                whl_abi_tags = platform.whl_abi_tags,
                implementation_name = platform.env.get(
                    "implementation_name",
                    "cpython",
                ),
                limit = 1,
                logger = logger,
            )

        dist = best_wheel or fallback_dist
        if dist:
            plat_to_dist[p] = dist

    # Group platforms by resolved distribution.
    dist_to_plats = {}
    for p, dist in plat_to_dist.items():
        key = dist.filename + dist.digest
        dist_to_plats.setdefault(
            key,
            struct(
                # struct: selected `lock_dist` shared by `plats`.
                dist = dist,
                # list[str]: target platforms resolved to `dist`.
                plats = [],
            ),
        ).plats.append(p)

    resolved_srcs = []
    for val in dist_to_plats.values():
        dist = val.dist
        if dist.requirement:
            requirement_line = direct_prefix + dist.requirement
        else:
            requirement_line = pinned

        # LINT.IfChange(parse_requirements_src)
        resolved_srcs.append(struct(
            # str: distribution name as written in the lock file.
            distribution = name,
            # list[str]: extra pip CLI arguments forwarded to whl_library.
            extra_pip_args = extra_pip_args,
            # str: pinned or direct-reference pip requirement line.
            requirement_line = requirement_line,
            # list[str]: sorted target platform names using this distribution.
            target_platforms = sorted(val.plats),
            # str: artifact filename, or empty when pip fetches directly.
            filename = dist.filename,
            # str: `<algo>:<digest>` artifact hash, or empty if unknown.
            digest = dist.digest,
            # str: artifact download URL, or empty when pip fetches directly.
            url = dist.url,
            # str | None: yank reason from index metadata, always None here.
            yanked = None,
        ))
        # LINT.ThenChange(
        #   //python/private/pypi/parse_requirements.bzl:parse_requirements_src
        # )

    return resolved_srcs

def lock_requirements(
        entries,
        *,
        all_platforms,
        platforms,
        logger,
        extra_pip_args = []):
    """Select the distributions of the locked packages for each platform.

    Args:
        entries: {type}`list[struct]` the {obj}`lock_entry` values.
        all_platforms: {type}`list[str]` The list of all platform names.
        platforms: {type}`dict[str, struct]` A dict of platform name to
            platform info (containing `.env` with {pep}`508` marker
            environment, `.whl_platform_tags`, and `.whl_abi_tags`).
        logger: {type}`struct` A logger for diagnostic messages.
        extra_pip_args: {type}`list[str]` Extra pip arguments to pass through.

    Returns:
        {type}`list[struct]` The same format as `parse_requirements`.
    """
    packages = {}
    for entry in entries:
        norm_name = normalize_name(entry.name)
        info = packages.setdefault(norm_name, {
            "resolved_srcs": [],
            "versions": {},
        })
        if entry.version:
            info["versions"][entry.version] = None
        info["index_url"] = entry.index_url
        info["resolved_srcs"].extend(_select_entry_srcs(
            entry,
            platforms = platforms,
            extra_pip_args = extra_pip_args,
            logger = logger,
        ))

    ret = []
    for norm_name, info in sorted(packages.items()):
        resolved_platforms = {}
        for src in info["resolved_srcs"]:
            for p in src.target_platforms:
                resolved_platforms[p] = None

        # LINT.IfChange(parse_requirements_package)
        ret.append(struct(
            # str: normalized distribution name.
            name = norm_name,
            # bool: True only when the package resolved on all configured
            # platforms. Workspace/root members (e.g.
            # `source = { virtual = "." }` or editable installs) resolve to no
            # wheel/sdist, and platform-specific packages only resolve on a
            # subset of platforms; exposing either in `all_requirements` /
            # `all_whl_requirements` would break builds on platforms without a
            # matching wheel/sdist.
            is_exposed = bool(all_platforms) and (
                len(resolved_platforms) == len(all_platforms)
            ),
            # bool: True when multiple versions of this package are locked.
            is_multiple_versions = len(info["versions"]) > 1,
            # str: index URL used to download the package, or empty.
            index_url = info["index_url"],
            # list[struct]: per-distribution source structs for this package.
            srcs = info["resolved_srcs"],
        ))
        # LINT.ThenChange(
        #   //python/private/pypi/parse_requirements.bzl:parse_requirements_package
        # )

    return ret
