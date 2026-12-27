"""Translate the uv.lock files into the lock model, see `lock_model.bzl`."""

load("//python/private:normalize_name.bzl", "normalize_name")
load("//python/uv/private:uv_lock_to_requirements.bzl", "uv_lock_extras_map")  # buildifier: disable=bzl-visibility
load(":hash.bzl", "hash")
load(":lock_model.bzl", "lock_dist", "lock_entry")
load(":pep508_evaluate.bzl", "evaluate")

def _uv_lock_package_dependencies(pkg):
    """Collect regular, optional, and development dependency edges."""
    deps = list(pkg.get("dependencies", []))
    for table in ["optional-dependencies", "dev-dependencies"]:
        for group in pkg.get(table, {}).values():
            deps.extend(group)
    return deps

def _uv_lock_package_platforms(packages, all_platforms, platforms):
    """Find each lock entry's platforms by walking dependency edges from roots.

    Follow all optional dependencies because uv_lock_extras_map enables every
    recorded extra. Development dependency groups must also remain available.
    """
    by_name = {}
    roots = []
    dependencies = []
    for i, pkg in enumerate(packages):
        by_name.setdefault(normalize_name(pkg["name"]), []).append(i)
        dependencies.append(_uv_lock_package_dependencies(pkg))
        source = pkg.get("source", {})
        if "virtual" in source or "editable" in source:
            roots.append(i)

    result = [[] for _ in packages]
    for p in all_platforms:
        marker_env = platforms[p].env
        compatible = {
            i: None
            for i, pkg in enumerate(packages)
            if not pkg.get("resolution-markers") or evaluate(
                " or ".join(pkg["resolution-markers"]),
                env = marker_env,
                strict = False,
            ) != False
        }
        if not roots:
            # Exported/synthetic locks without workspace roots retain the
            # package-level resolution-marker behavior.
            for i in compatible:
                result[i].append(p)
            continue

        visited = {i: None for i in roots if i in compatible}
        queue = list(visited)

        # Mark packages when enqueuing so cycles and diamonds cannot exceed
        # the number of packages. Starlark has no while loops.
        for _ in range(len(packages)):
            if not queue:
                break
            i = queue.pop()
            result[i].append(p)
            for dep in dependencies[i]:
                # Unknown values (notably `extra`) may remain as expressions;
                # only a definitively false platform marker excludes an edge.
                marker = dep.get("marker", "")
                if marker and evaluate(
                    marker,
                    env = marker_env,
                    strict = False,
                ) == False:
                    continue
                for target in by_name.get(normalize_name(dep["name"]), []):
                    if target not in compatible or target in visited:
                        continue

                    # Forked entries can share a name but differ in identity.
                    pkg = packages[target]
                    if "version" in dep and dep["version"] != pkg["version"]:
                        continue
                    pkg_source = pkg.get("source", {})
                    if "source" in dep and dep["source"] != pkg_source:
                        continue
                    visited[target] = None
                    queue.append(target)
    return result

def uv_lock_entries(uv_lock, *, all_platforms, platforms, logger):
    """Translate the uv.lock contents into the lock model.

    Args:
        uv_lock: {type}`dict` The decoded uv.lock contents.
        all_platforms: {type}`list[str]` The list of all platform names.
        platforms: {type}`dict[str, struct]` A dict of platform name to
            platform info (containing `.env` with PEP 508 marker environment).
        logger: {type}`struct` A logger for diagnostic messages.

    Returns:
        {type}`list[struct]` the {obj}`lock_entry` values.
    """
    if not platforms:
        fail("BUG: platforms must be configured")

    extras_map = uv_lock_extras_map(uv_lock)
    package_platforms = _uv_lock_package_platforms(
        uv_lock["package"],
        all_platforms,
        platforms,
    )

    entries = []
    for i, pkg in enumerate(uv_lock["package"]):
        name = pkg["name"]
        source = pkg.get("source") or {}
        registry = (source.get("registry") or "").rstrip("/")
        if registry.startswith("http://") or registry.startswith("https://"):
            index_url = "{}/{}".format(
                registry,
                normalize_name(name).replace("_", "-"),
            )
        else:
            index_url = ""

        # uv omits the version for local workspace members with a dynamic
        # version. Their dependency edges were already walked above.
        is_local = "editable" in source or "virtual" in source
        if "version" not in pkg and is_local:
            entries.append(lock_entry(
                name = name,
                version = "",
                target_platforms = [],
                index_url = index_url,
            ))
            continue
        version = pkg["version"]

        wheels = []
        has_local_files = False
        for wheel in pkg.get("wheels", []):
            if "url" not in wheel:
                # uv records the `filename` for the wheel of a `path` source
                # and the `path` for a wheel from a local index. Such a file
                # is not downloadable and it is not known where it is
                # relative to the lock file.
                has_local_files = True
                continue
            wheels.append(_uv_lock_dist(wheel))

        sdist = None
        locked_sdist = pkg.get("sdist", None)
        if locked_sdist and "url" in locked_sdist:
            sdist = _uv_lock_dist(locked_sdist)
        elif locked_sdist and "url" in source:
            sdist = _uv_lock_url_sdist(name, version, source, locked_sdist)
        elif locked_sdist:
            # uv records only the hash for the sdist of a `path` source and
            # the `path` for an sdist from a local index.
            has_local_files = True

        # A git source is not a downloadable artifact, `pip` builds it from
        # the requirement line.
        git = source.get("git")
        if has_local_files and not git:
            # NOTE: the files of a git source are not used, it is built from
            # the requirement.
            logger.warn(lambda: (
                "uv.lock: the files of '{}' that have no URL are not " +
                "supported yet, e.g. of a `path` source. They are ignored " +
                "and the package may not be available in the hub. Support " +
                "for the local wheels is planned."
            ).format(name))

        entries.append(lock_entry(
            name = name,
            version = version,
            target_platforms = package_platforms[i],
            index_url = index_url,
            extras = sorted(extras_map.get(name, [])),
            wheels = wheels,
            sdist = sdist,
            direct_requirement = _uv_lock_git_requirement(git) if git else "",
        ))

    return entries

def _uv_lock_dist(dist):
    url = dist["url"]
    _, _, filename = url.rpartition("/")
    return lock_dist(
        filename = filename,
        url = url,
        digest = _parse_uv_lock_hash(dist.get("hash", "")),
    )

def _uv_lock_url_sdist(name, version, source, sdist):
    """Get the sdist of a direct URL source.

    uv records only the hash for the sdist of a direct URL source, the URL is
    in the source itself.

    Args:
        name: {type}`str` the name of the package.
        version: {type}`str` the version of the package.
        source: {type}`dict[str, str]` the `source` of the package from
            uv.lock.
        sdist: {type}`dict[str, str]` the `sdist` of the package from uv.lock.

    Returns:
        {type}`struct` the {obj}`lock_dist` value.
    """
    url = source["url"]
    digest = _parse_uv_lock_hash(sdist.get("hash", ""))
    filename = _uv_lock_url_sdist_filename(name, version, url)
    return lock_dist(
        filename = filename,
        # Without a filename it cannot be downloaded by Bazel, so
        # leave it all to `pip`, the same as for a git source.
        url = url if filename else "",
        digest = digest if filename else "",
        requirement = _uv_lock_url_requirement(source, digest),
    )

# The archive extensions that `pip` can unpack.
_SDIST_EXTENSIONS = [
    # keep-sorted start
    ".tar",
    ".tar.bz2",
    ".tar.gz",
    ".tar.lz",
    ".tar.lzma",
    ".tar.xz",
    ".tbz",
    ".tgz",
    ".tlz",
    ".txz",
    ".zip",
    # keep-sorted end
]

def _uv_lock_url_sdist_filename(name, version, url):
    """Return the filename to download the sdist of a direct URL source to.

    The URL can end with anything, e.g.
    `https://github.com/org/foo/archive/<commit>.tar.gz`, so the file is named
    as an sdist of the package, which is what the rest of the code expects.

    Args:
        name: {type}`str` the name of the package.
        version: {type}`str` the version of the package.
        url: {type}`str` the `source.url` value from uv.lock.

    Returns:
        {type}`str` the filename or an empty string if the URL does not end
        with an archive extension that `pip` can unpack.
    """
    path, _, _ = url.partition("#")
    path, _, _ = path.partition("?")
    _, _, basename = path.rpartition("/")
    basename = basename.lower()
    for ext in _SDIST_EXTENSIONS:
        if basename.endswith(ext):
            return "{}-{}{}".format(normalize_name(name), version, ext)

    return ""

def _uv_lock_url_requirement(source, digest):
    """Turn a uv.lock URL source into a pip direct reference.

    A `foo==<version>` requirement is not enough to build the sdist: `pip`
    prefers a wheel of the same version from the index if there is one, which
    is not what is locked, e.g. if the URL is of a fork. The direct reference
    with the hash makes `pip` build the locked file and nothing else.

    Args:
        source: {type}`dict[str, str]` the `source` of the package from
            uv.lock, it has the `url` and optionally the `subdirectory` that
            the package is in.
        digest: {type}`str` the `<algo>:<hex digest>` of the sdist or an
            empty string.

    Returns:
        {type}`str` the pip direct reference, without the `<name> @ ` prefix.
    """
    requirement, _, _ = source["url"].partition("#")
    subdirectory = source.get("subdirectory")
    if subdirectory:
        requirement += "#subdirectory={}".format(subdirectory)
    if digest:
        requirement += " --hash={}".format(digest)
    return requirement

def _uv_lock_git_requirement(git_source):
    """Turn a uv.lock git source into a pip direct reference.

    uv records `<repo url>?<query>#<resolved commit>`, where the query carries
    `rev`, `tag` or `branch` and optionally `subdirectory`. pip expects
    `git+<repo url>@<commit>[#subdirectory=<dir>]`. Pinning to the resolved
    commit rather than the requested ref keeps the build reproducible.

    Args:
        git_source: {type}`str` the `source.git` value from uv.lock.

    Returns:
        {type}`str` the pip direct reference, without the `<name> @ ` prefix.
    """
    head, _, commit = git_source.partition("#")
    repo_url, _, query = head.partition("?")
    subdirectory = ""
    for param in query.split("&"):
        key, _, value = param.partition("=")
        if key == "subdirectory":
            # uv percent-encodes the value (`python%2Ffoo`), but pip reads the
            # `#subdirectory=` fragment as a literal path.
            subdirectory = _percent_decode(value)
    requirement = "git+{}@{}".format(repo_url, commit)
    if subdirectory:
        requirement += "#subdirectory={}".format(subdirectory)
    return requirement

# Printable ASCII, indexed by `code point - 0x20`, as Starlark has no `chr()`.
_PRINTABLE_ASCII = " !\"#$%&'()*+,-./0123456789:;<=>?@ABCDEFGHIJKLMNOPQRSTUVWXYZ[\\]^_`abcdefghijklmnopqrstuvwxyz{|}~"

def _percent_decode(value):
    """Decode `%XX` escapes of printable ASCII; leave any other escape as-is."""
    parts = value.split("%")
    out = [parts[0]]
    for part in parts[1:]:
        code = int(part[:2], 16) if len(part) >= 2 and _is_hex(part[:2]) else -1
        if code >= 0x20 and code <= 0x7e:
            out.append(_PRINTABLE_ASCII[code - 0x20] + part[2:])
        else:
            out.append("%" + part)
    return "".join(out)

def _is_hex(s):
    for c in s.elems():
        if c not in "0123456789abcdefABCDEF":
            return False
    return True

def _parse_uv_lock_hash(hash_str):
    """Parse a uv.lock `hash` value of the form `<algo>:<digest>`.

    The algorithm is not necessarily `sha256` because uv records the strongest
    digest that the index offers.
    """
    algo, _, hex_digest = hash_str.partition(":")
    return hash.digest(algo, hex_digest)
