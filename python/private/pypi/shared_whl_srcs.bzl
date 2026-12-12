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

# The args that refer to the hub that the `whl_library` is created for.
_HUB_ARGS = [
    # keep-sorted start
    "config_load",
    "dep_template",
    # keep-sorted end
]

# The args that only influence where the wheel is downloaded from. The first
# registration wins, because the wheel is identified by its URL, filename and
# integrity.
_DOWNLOAD_ARGS = [
    # keep-sorted start
    "auth_patterns",
    "envsubst",
    "index_url",
    "netrc",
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

def shared_hub_repos(whl_libraries, *, hub_whl_map, hub_group_map, hub_uv_locks):
    """Reuse the repositories of a hub in the hubs that are equivalent to it.

    Two hubs are equivalent if they use the same `uv.lock` files and all of
    their `whl_library` repositories, the config settings that select them
    and the dependency groups are the same. The equivalent hubs then only
    differ in the hub name, so the repositories of the first hub are used by
    the others, which avoids creating and analyzing the same targets for each
    hub. The dependencies of the reused repositories go through the first
    hub, which is OK, because the same packages are behind the same labels.

    Hubs that differ in anything are left as they are, because a dependency
    of a wheel may be a different thing in a different hub (e.g. patched), and
    the dependency closure is not known here.

    The members of a dependency group are only visible to the hub that they
    are created for, so the reused repositories of the group members are made
    visible to the hubs that reuse them.

    Only the hubs that use `uv.lock` files are considered, because one lock
    file is commonly used for several hubs, while the requirements files of
    different hubs are rarely the same.

    Args:
        whl_libraries: {type}`dict[str, dict[str, object]]` The `whl_library`
            repository names and the kwargs to create them with.
        hub_whl_map: {type}`dict[str, dict[str, dict[str, object]]]` The
            `whl_library` repository names and the config settings that
            select them for each package in each hub.
        hub_group_map: {type}`dict[str, dict[str, list[str]]]` The dependency
            groups of each hub.
        hub_uv_locks: {type}`dict[str, dict[str, str]]` The `uv.lock` file
            of each Python version of each hub. The hubs that do not use
            `uv.lock` files are not present or have an empty value.

    Returns:
        A struct with the following fields:
        * whl_libraries: {type}`dict[str, dict[str, object]]` the
          `whl_libraries` without the repositories of the hubs that reuse
          the repositories of another hub.
        * hub_whl_map: {type}`dict[str, dict[str, dict[str, object]]]` the
          `hub_whl_map`, where the hubs that reuse the repositories of
          another hub point to its repositories.
    """
    first_hubs = {}
    reused = {}
    for hub_name, whl_map in hub_whl_map.items():
        uv_locks = hub_uv_locks.get(hub_name)
        if not uv_locks:
            continue

        key = _hub_key(
            hub_name,
            whl_libraries = whl_libraries,
            whl_map = whl_map,
            group_map = hub_group_map.get(hub_name),
            uv_locks = uv_locks,
        )
        if key == None:
            continue

        first_hub = first_hubs.setdefault(key, hub_name)
        if first_hub != hub_name:
            reused[hub_name] = first_hub

    if not reused:
        return struct(
            whl_libraries = whl_libraries,
            hub_whl_map = hub_whl_map,
        )

    dropped = {}
    group_visibility = {}
    new_hub_whl_map = {}
    for hub_name, whl_map in hub_whl_map.items():
        first_hub = reused.get(hub_name)
        if first_hub == None:
            new_hub_whl_map[hub_name] = whl_map
            continue

        new_whl_map = {}
        for whl_name, repos in whl_map.items():
            new_repos = {}
            for repo, settings in repos.items():
                dropped[repo] = None
                first_repo = first_hub + repo[len(hub_name):]
                new_repos[first_repo] = settings
                if whl_libraries[first_repo].get("group_name"):
                    group_visibility.setdefault(first_repo, []).append(
                        "@{}//:__subpackages__".format(hub_name),
                    )
            new_whl_map[whl_name] = new_repos
        new_hub_whl_map[hub_name] = new_whl_map

    new_whl_libraries = {}
    for name, args in whl_libraries.items():
        if name in dropped:
            continue

        if name in group_visibility:
            args = args | {"group_visibility": group_visibility[name]}
        new_whl_libraries[name] = args

    return struct(
        whl_libraries = new_whl_libraries,
        hub_whl_map = new_hub_whl_map,
    )

def _hub_key(hub_name, *, whl_libraries, whl_map, group_map, uv_locks):
    """Return the key that is the same for the equivalent hubs.

    Returns `None` if the hub cannot be compared with the others.
    """
    prefix = hub_name + "_"
    hub_label = "@{}//".format(hub_name)
    repos = []
    for whl_name, whl_repos in whl_map.items():
        for repo, settings in whl_repos.items():
            if not repo.startswith(prefix):
                return None

            args = []
            for arg, value in sorted(whl_libraries[repo].items()):
                if arg in _HUB_ARGS:
                    if not value.startswith(hub_label):
                        return None
                    value = value[len(hub_label):]
                args.append((arg, value))
            repos.append((whl_name, repo[len(prefix):], settings, args))

    return repr((
        sorted(uv_locks.items()),
        sorted((group_map or {}).items()),
        sorted(repos),
    ))

def shared_whl_srcs(whl_libraries, *, hub_whl_map, extra_aliases):
    """Split the whl_library repositories into the extracted and deps repositories.

    The wheels that are downloaded with the Bazel downloader are extracted once
    for each unique URL, filename and integrity combination. The arguments that
    only control the download (e.g. `index_url` and `envsubst`) are taken
    from the first registration of the wheel.

    Args:
        whl_libraries: {type}`dict[str, dict[str, object]]` The `whl_library`
            repository names and the kwargs to create them with.
        hub_whl_map: {type}`dict[str, dict[str, dict[str, object]]]` The
            `whl_library` repository names for each package in each hub.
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
    """Return the `whl_library` repos that have extra targets aliased by a hub."""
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
    """Return True if the wheel is downloaded with the Bazel downloader."""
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
    srcs_args["requirement"] = requirement(args["requirement"]).name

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
    base = "_".join([
        "whl",
        normalize_name(parsed.distribution),
        _escape(parsed.version),
    ] + ([parsed.build_tag] if parsed.build_tag else []) + [
        _escape(parsed.python_tag),
        _escape(parsed.abi_tag),
        parsed.platform_tag.partition(".")[0],
    ])
    name = base
    for i in range(2, len(srcs) + len(whl_libraries) + len(hub_whl_map) + 3):
        if name not in srcs and name not in whl_libraries and name not in hub_whl_map:
            break
        name = "{}_{}".format(base, i)
    return name
