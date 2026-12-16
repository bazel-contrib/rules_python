"""Share the extracted wheel repositories between the whl_library repositories.

A wheel is extracted once into a `whl_library` repository and each original
`whl_library` repository is replaced by a {obj}`whl_deps_repo` that wires the
dependencies of the wheel together by reading the `METADATA` from the extracted
repository.
"""

load("//python/private:normalize_name.bzl", "normalize_name")
load(":parse_whl_name.bzl", "parse_whl_name")
load(":pep508_requirement.bzl", "requirement")
load(":urllib.bzl", "urllib")
load(":whl_archive.bzl", "whl_archive_attrs")
load(":whl_deps_repo.bzl", "whl_deps_attrs")

# The args that are only used to wire the dependencies of the wheel and are
# passed to the `whl_deps_repo`.
_DEPS_ARGS = whl_deps_attrs.keys()

# The args that only influence where the wheel is downloaded from and that
# are not part of the key, so the first registration wins. The auth args
# (e.g. `netrc`) are part of the key, so that a wheel is downloaded with the
# auth of each hub that uses it.
_DOWNLOAD_ARGS = [
    # keep-sorted start
    "index_url",
    "urls",
    # keep-sorted end
]

# The args that modify the extracted wheel and that are not supported when
# sharing the extracted wheel.
_UNSUPPORTED_ARGS = [
    # keep-sorted start
    "annotation",
    "whl_patches",
    # keep-sorted end
]

def shared_whl_srcs(whl_libraries, *, hub_whl_map, extra_aliases):
    """Split the whl_library repos into the extracted and deps repos.

    The wheels that are downloaded with the Bazel downloader are extracted once
    for each unique URL, filename, integrity and extraction args combination.
    The `index_url` is taken from the first registration of the wheel.

    Args:
        whl_libraries: {type}`dict[str, dict[str, object]]` The `whl_library`
            repository names and the kwargs to create them with.
        hub_whl_map: {type}`dict[str, dict[str, dict[str, list[str]]]]` The
            `whl_library` repository names and the config settings that
            select them for each package in each hub.
        extra_aliases: {type}`dict[str, dict[str, list[str]]]` The extra
            targets that each hub aliases for each package. These targets
            are not available in the `whl_deps_repo`, so the wheels of these
            packages are not shared.

    Returns:
        A struct with the following fields:
        * srcs: {type}`dict[str, dict[str, object]]` the `whl_library`
          repositories that only extract the wheel.
        * deps: {type}`dict[str, dict[str, object]]` the `whl_deps_repo`
          repositories that use the extracted wheel.
        * whl_libraries: {type}`dict[str, dict[str, object]]` the
          `whl_library` repositories that are created as before.
    """
    srcs = {}
    deps = {}
    libraries = {}
    srcs_name_by_key = {}
    exclude = _repos_with_extra_aliases(hub_whl_map, extra_aliases)

    for name, args in whl_libraries.items():
        if name in exclude or not _is_shareable(args):
            libraries[name] = args
            continue

        srcs_args = _srcs_args(args)
        key = _srcs_key(args, srcs_args)
        srcs_name = srcs_name_by_key.get(key)
        if srcs_name == None:
            srcs_name = _srcs_name(
                args["filename"],
                srcs,
                whl_libraries,
                hub_whl_map,
            )
            srcs_name_by_key[key] = srcs_name
            srcs[srcs_name] = srcs_args

        deps[name] = _deps_args(args, srcs_name)

    return struct(
        srcs = srcs,
        deps = deps,
        whl_libraries = libraries,
    )

def _repos_with_extra_aliases(hub_whl_map, extra_aliases):
    """Return the `whl_library` repos with extra targets aliased by a hub."""
    repos = {}
    for hub_name, whl_map in hub_whl_map.items():
        hub_extra_aliases = extra_aliases.get(hub_name, {})
        for whl_name, whl_repos in whl_map.items():
            if not hub_extra_aliases.get(normalize_name(whl_name)):
                continue
            for repo in whl_repos:
                repos[repo] = None
    return repos

def _is_shareable(args):
    """Return True if the extracted wheel can be shared.

    The wheel must be downloaded with the Bazel downloader, have an integrity
    and not be modified by patches or annotations.
    """
    for arg in _UNSUPPORTED_ARGS:
        if arg in args:
            return False

    # The integrity is empty if the digest cannot be represented as SRI, then
    # we cannot ensure that the URLs point to the same file.
    if not args.get("urls") or not args.get("integrity"):
        return False

    return args.get("filename", "").endswith(".whl")

def _srcs_key(args, srcs_args):
    """Return the key identifying the downloaded and extracted wheel.

    The URLs are not resolved using `envsubst`, so that credentials do not end
    up in the key. This means that the relative URLs cannot be resolved,
    because the `index_url` may be a template, so they are kept together with
    the `index_url` that they are relative to. The other args that only
    influence the download are not part of the key, so the first registration
    wins.
    """
    index_url = args.get("index_url", "")
    urls = tuple([
        url if urllib.is_absolute(url) else (index_url, url)
        for url in args["urls"]
    ])
    extract_args = {
        k: srcs_args[k]
        for k in sorted(srcs_args)
        if k not in _DOWNLOAD_ARGS
    }
    return (urls, json.encode(extract_args))

def _srcs_args(args):
    """Return the args for the `whl_library` that only extracts the wheel."""
    srcs_args = {
        k: v
        for k, v in args.items()
        if k in whl_archive_attrs and k not in _DEPS_ARGS
    }

    # The extras do not influence the extraction of the wheel, but the
    # requirement is mandatory.
    srcs_args["requirement"] = normalize_name(
        requirement(args["requirement"]).name,
    )

    # Do not create the dependency targets in the extracted repo.
    srcs_args["dep_template"] = ""
    return srcs_args

def _deps_args(args, srcs_name):
    """Return the args for the `whl_deps_repo`."""
    deps_args = {
        k: v
        for k, v in args.items()
        if k in _DEPS_ARGS
    }
    deps_args["metadata_file"] = "@{}//:metadata.json".format(srcs_name)
    return deps_args

def _escape(value):
    """Return the value that can be used in a repository name."""
    for char in [".", "!", "+", "%"]:
        value = value.replace(char, "_")
    return value

def _srcs_name(filename, srcs, whl_libraries, hub_whl_map):
    """Return a unique repository name for the extracted wheel.

    Wheels with the same filename but different URLs or integrity get a numeric
    suffix in the order they are registered, and so do the wheels that would
    be named like a `whl_library` or a hub repository.
    """
    parsed = parse_whl_name(filename)

    # All of the python and abi tags are kept, because they are short and
    # they tell apart e.g. the `abi3` and the `abi3.abi3t` wheels. Only the
    # first of the platform tags is used, because they are long.
    parts = [
        "whl",
        normalize_name(parsed.distribution),
        _escape(parsed.version),
    ]
    if parsed.build_tag:
        parts.append(parsed.build_tag)
    parts.extend([
        _escape(parsed.python_tag),
        _escape(parsed.abi_tag),
        parsed.platform_tag.partition(".")[0],
    ])
    base = "_".join(parts)

    # Each taken name rules out at most one suffix, so there is always a free
    # name within this range.
    name = base
    taken = len(srcs) + len(whl_libraries) + len(hub_whl_map)
    for i in range(2, taken + 3):
        if (name not in srcs and
            name not in whl_libraries and
            name not in hub_whl_map):
            break
        name = "{}_{}".format(base, i)
    return name
