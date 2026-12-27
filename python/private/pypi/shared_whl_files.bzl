"""Extract a wheel that several `whl_library` repositories use only once.

The files of such a wheel are in one repository, which does not depend on a
hub. The repositories of the hubs become {obj}`whl_deps_repo`
repositories, which add the dependencies.
"""

load(":whl_archive.bzl", "whl_archive_attrs")
load(":whl_deps_repo.bzl", "whl_deps_attrs")

# The name of a repo with the files of a wheel. The names of the whl repos of
# a hub end with `__<repo>`, where `<repo>` has no `__`, and this name ends
# with `__shared`, so they never collide. If a wheel is used in more than one
# way, the names of the other repos get a number, e.g. `__shared_2`.
_SHARED_FILES_REPO_NAME_TEMPLATE = "whl_{}__shared"

def shared_whl_files(whl_libraries, *, hub_whl_map, extra_aliases):
    """Split the whl repos that use the same wheel in the same way.

    A wheel that only one repo uses is left as is, because the split would
    only add a repo and a layer of targets.

    Args:
        whl_libraries: {type}`dict[str, dict[str, object]]` the names of the
            `whl_library` repos and their args.
        hub_whl_map: {type}`dict[str, dict[str, dict[str, object]]]` the
            repos of each package of each hub.
        extra_aliases: {type}`dict[str, dict[str, list[str]]]` the extra
            targets that each hub aliases for each package.

    Returns:
        A struct with:
        * whl_libraries: {type}`dict[str, dict[str, object]]` the repos to
          create with `whl_library`.
        * whl_deps_repos: {type}`dict[str, dict[str, object]]` the repos to
          create with `whl_deps_repo`.
    """
    exclude = _repos_with_extra_aliases(hub_whl_map, extra_aliases)

    # dict[tuple wheel, list[struct(args, repos)]]
    candidates = {}
    for name, args in whl_libraries.items():
        if name in exclude or not _has_shareable_files(args):
            continue

        # The names of the repos of the same wheel may differ, because some
        # end with the target platforms.
        variants = candidates.setdefault(
            (args["filename"], tuple(args["urls"])),
            [],
        )
        files_args = _files_args(args)
        same = [v for v in variants if v.args == files_args]
        if same:
            same[0].repos.append(name)
        else:
            variants.append(struct(args = files_args, repos = [name]))

    libraries = dict(whl_libraries)
    deps_repos = {}
    count = {}
    for variants in candidates.values():
        for variant in variants:
            if len(variant.repos) < 2:
                continue

            # Prefer the shortest name, which has no target platforms if any of
            # the names has none.
            repos = [name.rpartition("__")[2] for name in variant.repos]
            files_repo = _SHARED_FILES_REPO_NAME_TEMPLATE.format(
                sorted(repos, key = len)[0],
            )
            count[files_repo] = count.get(files_repo, 0) + 1
            if count[files_repo] > 1:
                files_repo = "{}_{}".format(files_repo, count[files_repo])

            libraries[files_repo] = variant.args
            for name in variant.repos:
                deps_repos[name] = _deps_args(libraries.pop(name), files_repo)

    return struct(
        whl_libraries = libraries,
        whl_deps_repos = deps_repos,
    )

def _repos_with_extra_aliases(hub_whl_map, extra_aliases):
    """Return the repos that have targets that a `whl_deps_repo` lacks."""
    ret = {}
    for hub_name, whl_map in hub_whl_map.items():
        aliases = extra_aliases.get(hub_name, {})
        for whl_name, repos in whl_map.items():
            if aliases.get(whl_name):
                ret.update(repos)
    return ret

def _has_shareable_files(args):
    """Return whether the files of the wheel do not depend on the hub.

    Args:
        args: {type}`dict[str, object]` the args of the `whl_library`.

    Returns:
        {type}`bool` `True` for a wheel that Bazel downloads and extracts,
        without an annotation, which can add targets with dependencies.
    """
    return (
        bool(args.get("urls")) and
        args.get("filename", "").endswith(".whl") and
        "annotation" not in args and
        "python_interpreter" not in args and
        "python_interpreter_target" not in args
    )

def _files_args(args):
    """Return the args of the `whl_library` that only has the files."""

    # An empty template means that there are no targets with dependencies.
    ret = {"dep_template": ""}
    for key, value in args.items():
        if key in whl_archive_attrs and key not in whl_deps_attrs:
            ret[key] = value
    return ret

def _deps_args(args, files_repo):
    """Return the args of the `whl_deps_repo` of a hub."""
    ret = {
        "metadata_file": "@{}//:metadata.json".format(files_repo),
        "package_metadata_target": "@{}//:package_metadata".format(files_repo),
    }
    for key, value in args.items():
        if key in whl_deps_attrs:
            ret[key] = value
    return ret
