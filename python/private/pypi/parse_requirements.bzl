# Copyright 2024 The Bazel Authors. All rights reserved.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

"""Requirements parsing for whl_library creation.

Use cases that the code needs to cover:
* A single requirements_lock file that is used for the host platform.
* Per-OS requirements_lock files that are used for the host platform.
* A target platform specific requirements_lock that is used with extra
  pip arguments with --platform, etc and download_only = True.

In the last case only a single `requirements_lock` file is allowed, in all
other cases we assume that there may be a desire to resolve the requirements
file for the host platform to be backwards compatible with the legacy
behavior.
"""

load("//python/private:normalize_name.bzl", "normalize_name")
load("//python/private:repo_utils.bzl", "repo_utils")
load("//python/uv/private:uv_lock_to_requirements.bzl", "uv_lock_extras_map")  # buildifier: disable=bzl-visibility
load(":argparse.bzl", "argparse")
load(":hash.bzl", "hash")
load(":index_sources.bzl", "index_sources")
load(":parse_requirements_txt.bzl", "parse_requirements_txt")
load(":pep508_evaluate.bzl", "evaluate")
load(":pep508_requirement.bzl", "requirement")
load(":select_whl.bzl", "select_whl")

def parse_requirements(
        ctx,
        *,
        requirements_by_platform = {},
        extra_pip_args = [],
        platforms,
        get_index_urls = None,
        extract_url_srcs = True,
        uv_lock = None,
        toml_decode = None,
        uv_packages_by_platform = None,
        logger):
    """Get the requirements with platforms that the requirements apply to.

    Args:
        ctx: A context that has .read function that would read contents from a label.
        platforms: The target platform descriptions. Cannot be empty and needs to have
            at least the host platform and the definitions.
        requirements_by_platform (label_keyed_string_dict): a way to have
            different package versions (or different packages) for different
            os, arch combinations.
        extra_pip_args (string list): Extra pip arguments to perform extra validations and to
            be joined with args found in files.
        get_index_urls: Callable[[ctx, dict[str, list[str]]], dict], a callable to get all
            of the distribution URLs from a PyPI index. Accepts ctx and
            distribution names to query.
        extract_url_srcs: A boolean to enable extracting URLs from requirement
            lines to enable using bazel downloader.
        uv_lock: {type}`str | None` an optional label/file path to the uv.lock
            file. The ctx.read function will be used to read the contents.
            If provided, the function will use the uv.lock file as the primary
            source for package metadata and perform a consistency check against
            requirements files if both are provided.
        toml_decode: {type}`callable | None` A function to decode TOML
            content (e.g. `toml.decode`). Required when `uv_lock` is provided.
        uv_packages_by_platform: {type}`dict | None` Optional output dict
            populated with `platform -> norm_pkg_name -> struct` wheel metadata.
        logger: repo_utils.logger, a simple struct to log diagnostic messages.

    Returns:
        {type}`list[struct]` where each struct contains the following attributes:
         * `name`: {type}`str` The normalized distribution name.
         * `is_exposed`: {type}`bool` `True` if the package should be exposed via the hub
           repository.
         * `is_multiple_versions`: {type}`bool` `True` if multiple versions have been
           specified for this package.
         * `index_url`: {type}`str` The index URL used to download the package.
         * `srcs`: {type}`list[struct]` A list of per-distribution source entries, each
           containing: `distribution`, `extra_pip_args`, `requirement_line`,
           `target_platforms`, `filename`, `digest`, `url`, `yanked`. The `digest`
           is a `<algo>:<digest>` string or empty if the artifact digest is unknown.
    """
    if uv_lock and toml_decode:
        decoded = toml_decode(ctx.read(uv_lock))
        if decoded:
            all_platforms = (
                _get_all_platforms(requirements_by_platform) if requirements_by_platform else sorted(platforms.keys())
            )
            return _parse_uv_lock_json(
                uv_lock = decoded,
                all_platforms = all_platforms,
                platforms = platforms,
                extra_pip_args = extra_pip_args,
                uv_packages_by_platform = uv_packages_by_platform,
                logger = logger,
            )

    return _parse_requirements_from_req_files(
        ctx = ctx,
        requirements_by_platform = requirements_by_platform,
        extra_pip_args = extra_pip_args,
        platforms = platforms,
        get_index_urls = get_index_urls,
        extract_url_srcs = extract_url_srcs,
        logger = logger,
    )

def _get_all_platforms(requirements_by_platform):
    """Get the set of all platform names from requirements_by_platform."""
    all_platforms = {}
    for plats in requirements_by_platform.values():
        for p in plats:
            all_platforms[p] = None
    return sorted(all_platforms)

def _uv_dep_matches(dep, pkg):
    """Return True if a `uv.lock` dependency table entry matches `pkg`.

    Args:
        dep: {type}`dict` dependency entry from `dependencies` /
            `optional-dependencies` / `dev-dependencies`.
        pkg: {type}`dict` candidate `[[package]]` entry from `uv.lock`.

    Returns:
        {type}`bool` True if `version` and `source` constraints (when present)
        match `pkg`.
    """
    return (
        ("version" not in dep or dep["version"] == pkg.get("version")) and
        ("source" not in dep or dep["source"] == pkg.get("source", {}))
    )

def _eval_marker_cached(marker, marker_env, cache):
    """Evaluate a PEP 508 `marker` with `strict = False`, memoized in `cache`.

    Args:
        marker: {type}`str` PEP 508 marker expression.
        marker_env: {type}`dict[str, str]` platform PEP 508 environment.
        cache: {type}`dict[str, bool | str]` per-platform memoization cache.

    Returns:
        {type}`bool | str` `True`, `False`, or a residual marker expression
        referencing unbound variables such as `extra`.
    """
    if marker not in cache:
        cache[marker] = evaluate(marker, env = marker_env, strict = False)
    return cache[marker]

def _uv_lock_package_platforms(
        packages,
        all_platforms,
        platforms,
        extras_map = {},
        uv_deps_by_platform = None):
    """Find each lock entry's platforms by walking dependency edges from roots.

    Follow all optional dependencies because uv_lock_extras_map enables every
    recorded extra. Development dependency groups must also remain available.

    Args:
        packages: {type}`list[dict]` `uv.lock` package entries.
        all_platforms: {type}`list[str]` platform names to evaluate.
        platforms: {type}`dict[str, struct]` platform name to platform info.
        extras_map: {type}`dict[str, list[str]]` enabled extras per package name.
        uv_deps_by_platform: {type}`dict | None` optional output dict populated
            with `platform -> norm_pkg_name -> list[str]` active runtime deps.

    Returns:
        {type}`list[dict[str, None]]` mapping each package index to its set of
        active platform keys.
    """
    by_name = {}
    norm_names = []
    roots = []
    runtime_deps = []
    dependencies = []
    for i, pkg in enumerate(packages):
        norm_name = normalize_name(pkg["name"])
        norm_names.append(norm_name)
        by_name.setdefault(norm_name, []).append(i)
        runtime = list(pkg.get("dependencies", []))
        for group in pkg.get("optional-dependencies", {}).values():
            runtime.extend(group)
        dev = []
        for group in pkg.get("dev-dependencies", {}).values():
            dev.extend(group)
        runtime_deps.append(runtime)
        dependencies.append(runtime + dev)
        source = pkg.get("source", {})
        if "virtual" in source or "editable" in source:
            roots.append(i)

    result = [{} for _ in packages]
    for p in all_platforms:
        marker_env = platforms[p].env
        mcache = {}
        compatible = {
            i: None
            for i, pkg in enumerate(packages)
            if not pkg.get("resolution-markers") or _eval_marker_cached(
                " or ".join(pkg["resolution-markers"]),
                marker_env,
                mcache,
            ) != False
        }
        if not roots:
            # Exported/synthetic locks without workspace roots retain the
            # package-level resolution-marker behavior.
            for i in compatible:
                result[i][p] = None
        else:
            visited = {i: None for i in roots if i in compatible}
            queue = list(visited)

            # Mark packages when enqueuing so cycles and diamonds cannot exceed
            # the number of packages. Starlark has no while loops.
            for _ in range(len(packages)):
                if not queue:
                    break
                i = queue.pop()
                result[i][p] = None
                for dep in dependencies[i]:
                    # Unknown values (notably `extra`) may remain as expressions;
                    # only a definitively false platform marker excludes an edge.
                    marker = dep.get("marker", "")
                    if marker and _eval_marker_cached(marker, marker_env, mcache) == False:
                        continue
                    for target in by_name.get(normalize_name(dep["name"]), []):
                        if target not in compatible or target in visited:
                            continue

                        # Forked entries can share a name but differ in identity.
                        if not _uv_dep_matches(dep, packages[target]):
                            continue
                        visited[target] = None
                        queue.append(target)

        if uv_deps_by_platform != None:
            uv_deps_by_platform[p] = _collect_platform_runtime_deps(
                packages = packages,
                norm_names = norm_names,
                runtime_deps = runtime_deps,
                by_name = by_name,
                package_platforms = result,
                platform_name = p,
                marker_env = marker_env,
                marker_cache = mcache,
                extras_map = extras_map,
            )
    return result

def _collect_platform_runtime_deps(
        *,
        packages,
        norm_names,
        runtime_deps,
        by_name,
        package_platforms,
        platform_name,
        marker_env,
        marker_cache,
        extras_map):
    """Map each unique active package on `platform_name` to its active runtime deps.

    Workspace (`virtual` / `editable`) entries are skipped, and packages with
    more than one active `[[package]]` entry on `platform_name` are omitted so
    callers treat multi-version collisions as tainted.

    Args:
        packages: {type}`list[dict]` `uv.lock` package entries.
        norm_names: {type}`list[str]` normalized package name for each index.
        runtime_deps: {type}`list[list[dict]]` regular and optional dependency
            entries for each package index.
        by_name: {type}`dict[str, list[int]]` normalized package name to indices.
        package_platforms: {type}`list[dict[str, None]]` active platform sets per
            package index.
        platform_name: {type}`str` platform key being evaluated.
        marker_env: {type}`dict[str, str]` PEP 508 environment for `platform_name`.
        marker_cache: {type}`dict[str, bool | str]` memoized marker evaluations
            for `platform_name`.
        extras_map: {type}`dict[str, list[str]]` enabled extras per package name.

    Returns:
        {type}`dict[str, list[str]]` normalized package name to sorted active
        dependency names on `platform_name`.
    """
    plat_deps = {}
    seen = {}
    for i, pkg in enumerate(packages):
        if platform_name not in package_platforms[i]:
            continue
        source = pkg.get("source") or {}
        if "editable" in source or "virtual" in source:
            continue
        norm_name = norm_names[i]
        if norm_name in seen:
            plat_deps.pop(norm_name, None)
            continue
        seen[norm_name] = True

        extra_candidates = sorted(extras_map.get(pkg["name"], [])) or [""]
        active = {}
        for dep in runtime_deps[i]:
            dep_norm = normalize_name(dep["name"])
            if dep_norm == norm_name:
                continue
            marker = dep.get("marker", "")
            if marker:
                res = _eval_marker_cached(marker, marker_env, marker_cache)
                if res == False:
                    continue
                if res != True and not any([
                    evaluate(res, env = {"extra": x}, strict = False) != False
                    for x in extra_candidates
                ]):
                    continue
            targets = by_name.get(dep_norm)
            if targets == None or any([
                platform_name in package_platforms[t] and _uv_dep_matches(dep, packages[t])
                for t in targets
            ]):
                active[dep_norm] = True
        plat_deps[norm_name] = sorted(active)
    return plat_deps

def _parse_uv_lock_json(
        uv_lock,
        all_platforms,
        logger,
        extra_pip_args = None,
        platforms = {},
        uv_packages_by_platform = None):
    """Parse uv.lock JSON and build the same return structs as parse_requirements.

    Args:
        uv_lock: {type}`dict` The decoded uv.lock contents.
        all_platforms: {type}`list[str]` The list of all platform names.
        logger: {type}`struct` A logger for diagnostic messages.
        extra_pip_args: {type}`list[str] | None` Extra pip arguments to pass through.
        platforms: {type}`dict[str, struct]` A dict of platform name to platform info
            (containing `.env` with PEP 508 marker environment).
        uv_packages_by_platform: {type}`dict | None` Optional dict populated
            with `platform -> norm_pkg_name -> struct` wheel metadata.

    Returns:
        {type}`list[struct]` The same format as {func}`parse_requirements`.
    """
    extras_map = uv_lock_extras_map(uv_lock)
    uv_packages = {}

    if not platforms:
        fail("BUG: platforms must be configured")

    packages = uv_lock["package"]
    active_deps = {} if uv_packages_by_platform != None else None
    package_platforms = _uv_lock_package_platforms(
        packages,
        all_platforms,
        platforms,
        extras_map = extras_map,
        uv_deps_by_platform = active_deps,
    )

    for i, pkg in enumerate(packages):
        name = pkg["name"]
        norm_name = normalize_name(name)
        source = pkg.get("source") or {}
        entry = uv_packages.setdefault(norm_name, {
            "distribution": name,
            "resolved_srcs": [],
            "versions": {},
        })
        registry = (source.get("registry") or "").rstrip("/")
        if registry.startswith("http://") or registry.startswith("https://"):
            index_url = "{}/{}".format(registry, norm_name.replace("_", "-"))
        else:
            index_url = ""
        entry["index_url"] = index_url

        # uv omits the version for local workspace members with a dynamic
        # version. Their dependency edges were already walked above.
        if "version" not in pkg and ("editable" in source or "virtual" in source):
            continue
        version = pkg["version"]
        entry["versions"][version] = None

        pkg_extras = sorted(extras_map.get(name, []))
        extra_str = "[{}]".format(",".join(pkg_extras)) if pkg_extras else ""

        pkg_platforms = sorted(package_platforms[i])

        # Prepare candidates
        candidates = []
        for wheel in pkg.get("wheels", []):
            url = wheel["url"]
            _, _, filename = url.rpartition("/")
            candidates.append(struct(
                filename = filename,
                url = url,
                digest = _parse_uv_lock_hash(wheel.get("hash", "")),
                kind = "wheel",
            ))

        sdist_struct = None
        sdist = pkg.get("sdist", None)
        if sdist:
            url = sdist["url"]
            _, _, filename = url.rpartition("/")
            sdist_struct = struct(
                filename = filename,
                url = url,
                digest = _parse_uv_lock_hash(sdist.get("hash", "")),
                kind = "sdist",
            )

        git_struct = None
        if pkg.get("source", {}).get("git"):
            # A git source is not a downloadable artifact. Leave `url` and
            # `filename` empty, the same as a `foo @ git+...` line from a
            # requirements file, so that `pip` builds it from the requirement
            # line instead of the Bazel downloader trying to fetch the URL.
            git_struct = struct(
                filename = "",
                url = "",
                digest = "",
                kind = "git",
                requirement = _uv_lock_git_requirement(pkg["source"]["git"]),
            )

        plat_to_src = {}
        for p in pkg_platforms:
            platform = platforms.get(p)
            if not platform:
                continue

            best_wheel = None
            if candidates:
                best_wheel = select_whl(
                    whls = candidates,
                    python_version = platform.env.get("python_full_version", "3"),
                    whl_platform_tags = platform.whl_platform_tags,
                    whl_abi_tags = platform.whl_abi_tags,
                    implementation_name = platform.env.get("implementation_name", "cpython"),
                    limit = 1,
                    logger = logger,
                )

            if best_wheel:
                plat_to_src[p] = best_wheel
                if (
                    uv_packages_by_platform != None and
                    norm_name in active_deps.get(p, {}) and
                    best_wheel.url and
                    best_wheel.filename.endswith(".whl") and
                    hash.integrity(best_wheel.digest)
                ):
                    uv_packages_by_platform.setdefault(p, {})[norm_name] = struct(
                        # list[str]: active direct wheel dependencies.
                        deps = active_deps[p][norm_name],
                        # list[str]: enabled extras for this wheel.
                        extras = pkg_extras,
                        # str: wheel filename.
                        filename = best_wheel.filename,
                        # str: canonical wheel digest.
                        whl_sha256 = best_wheel.digest,
                    )
            elif sdist_struct:
                plat_to_src[p] = sdist_struct
            elif git_struct:
                plat_to_src[p] = git_struct

        # Group platforms by resolved source
        src_to_plats = {}
        for p, src in plat_to_src.items():
            key = src.filename + src.digest
            src_to_plats.setdefault(key, struct(src = src, plats = [])).plats.append(p)

        # Build resolved_srcs
        for key, val in src_to_plats.items():
            src = val.src
            plats = sorted(val.plats)
            if src.kind == "git":
                requirement_line = "{name}{extras} @ {requirement}".format(
                    name = name,
                    extras = extra_str,
                    requirement = src.requirement,
                )
            else:
                requirement_line = "{name}{extras}=={version}".format(
                    name = name,
                    extras = extra_str,
                    version = version,
                )
            entry["resolved_srcs"].append(struct(
                distribution = name,
                extra_pip_args = extra_pip_args or [],
                requirement_line = requirement_line,
                target_platforms = plats,
                filename = src.filename,
                digest = src.digest,
                url = src.url,
                yanked = None,
            ))

    ret = []
    for norm_name, info in sorted(uv_packages.items()):
        versions = sorted(info["versions"].keys())
        resolved_platforms = {}
        for src in info["resolved_srcs"]:
            for p in src.target_platforms:
                resolved_platforms[p] = None
        item = struct(
            name = norm_name,
            # Only expose packages that resolved on all configured platforms.
            # Workspace/root members (e.g. `source = { virtual = "." }` or
            # editable installs) resolve to no wheel/sdist, and
            # platform-specific packages only resolve on a subset of platforms;
            # exposing either in `all_requirements` / `all_whl_requirements`
            # would break builds on platforms where the package has no matching
            # wheel/sdist. This mirrors the requirements file path.
            is_exposed = bool(all_platforms) and (
                len(resolved_platforms) == len(all_platforms)
            ),
            is_multiple_versions = len(versions) > 1,
            index_url = info["index_url"],
            srcs = info["resolved_srcs"],
        )
        ret.append(item)

    logger.debug(lambda: "Parsed {} packages from uv.lock".format(len(ret)))
    return ret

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

def _parse_requirements_from_req_files(
        ctx,
        *,
        requirements_by_platform,
        extra_pip_args,
        platforms,
        get_index_urls,
        extract_url_srcs,
        logger):
    """Parse requirements from requirements.txt files (existing behavior)."""
    options = {}
    requirements = {}
    all_files_parsed = {}
    index_url = None
    extra_index_urls = []

    # The same lines are used on many platforms, so parse them once.
    parsed_reqs = {}
    for file, plats in requirements_by_platform.items():
        logger.trace(lambda: "Using {} for {}".format(file, plats))
        contents = ctx.read(file)

        parse_result = parse_requirements_txt(contents)

        if file not in all_files_parsed:
            all_files_parsed[file] = parse_result.requirements

        tokenized_options = []
        for opt in parse_result.options:
            for p in opt.split(" "):
                tokenized_options.append(p)

        pip_args = tokenized_options + extra_pip_args

        # Parse the index URL from the requirement files once per file
        index_url = argparse.index_url(pip_args, index_url)
        extra_index_urls = argparse.extra_index_url(pip_args, [])
        if argparse.platform(pip_args, []):
            # No use of downloader if the user specifies "--platform" pip arg. This means that
            # they intend to use pip to download the wheels
            #
            # TODO @aignas 2026-04-11: consider removing this line in the next major release
            # (3.0).
            get_index_urls = None

        for _, req_line in parse_result.requirements:
            if req_line not in parsed_reqs:
                parsed_reqs[req_line] = requirement(req_line)

        for plat in plats:
            plat_env = platforms.get(plat)

            plat_reqs = []
            for entry in parse_result.requirements:
                marker = parsed_reqs[entry[1]].marker
                if not marker or (
                    plat_env and evaluate(marker, env = plat_env.env)
                ):
                    plat_reqs.append(entry)
            requirements[plat] = plat_reqs

            options[plat] = pip_args

            index_url = argparse.index_url(pip_args, index_url)
            extra_index_urls = argparse.extra_index_url(pip_args, [])
            platform = argparse.platform(pip_args, [])
            if platform:
                get_index_urls = None

    reqs_by_name = {}
    requirements_by_platform = {}

    for plat, parse_results in requirements.items():
        requirements_dict = {}
        for entry in sorted(
            parse_results,
            key = lambda x: (len(x[1].partition("==")[0]), x),
        ):
            requirements_dict[parsed_reqs[entry[1]].name] = entry

        extra_pip_args_for_plat = options[plat]

        for distribution, requirement_line in requirements_dict.values():
            for_whl = reqs_by_name.setdefault(
                normalize_name(distribution),
                {},
            )

            for_req = for_whl.setdefault(
                (requirement_line, ",".join(extra_pip_args_for_plat)),
                struct(
                    distribution = distribution,
                    srcs = index_sources(requirement_line),
                    requirement_line = requirement_line,
                    target_platforms = [],
                    extra_pip_args = extra_pip_args_for_plat,
                ),
            )
            for_req.target_platforms.append(plat)

    index_urls = {}
    if get_index_urls:
        distributions = {}
        for entries in all_files_parsed.values():
            for entry in entries:
                name, req_line = entry
                srcs = index_sources(req_line)
                if srcs.url:
                    continue
                versions = distributions.setdefault(normalize_name(name), {})
                versions[srcs.version] = None

        distributions = {k: sorted(v.keys()) for k, v in distributions.items()}

        index_urls = get_index_urls(
            ctx,
            distributions,
            index_url = index_url,
            extra_index_urls = extra_index_urls,
        )

    ret = []
    for name, reqs in sorted(reqs_by_name.items()):
        requirement_target_platforms = {}
        for r in reqs.values():
            for p in r.target_platforms:
                requirement_target_platforms[p] = None

        pkg_sources = index_urls.get(name)
        package_srcs = _package_srcs(
            name = name,
            reqs = reqs,
            pkg_sources = pkg_sources,
            platforms = platforms,
            extract_url_srcs = extract_url_srcs,
            logger = logger,
        )

        item = struct(
            name = normalize_name(name),
            is_exposed = len(requirement_target_platforms) == len(requirements),
            is_multiple_versions = len(reqs.values()) > 1,
            index_url = pkg_sources.index_url if pkg_sources else "",
            srcs = package_srcs,
        )
        ret.append(item)
        if not item.is_exposed and logger:
            logger.trace(lambda: "Package '{}' will not be exposed because it is only present on a subset of platforms: {} out of {}".format(
                name,
                sorted(requirement_target_platforms),
                sorted(requirements),
            ))

    logger.debug(lambda: "Will configure whl repos: {}".format([w.name for w in ret]))

    return ret

def _package_srcs(
        *,
        name,
        reqs,
        pkg_sources,
        platforms,
        logger,
        extract_url_srcs):
    """A function to return sources for a particular package."""
    srcs = {}
    for r in sorted(reqs.values(), key = lambda r: r.requirement_line):
        extra_pip_args = tuple(r.extra_pip_args)

        for target_platform in r.target_platforms:
            if platforms and target_platform not in platforms:
                fail("The target platform '{}' could not be found in {}".format(
                    target_platform,
                    platforms.keys(),
                ))

            dist, can_fallback = _add_dists(
                requirement = r,
                target_platform = platforms.get(target_platform),
                index_urls = pkg_sources,
                logger = logger,
            )
            logger.debug(lambda: "The whl dist is: {}".format(dist.filename if dist else dist))

            if extract_url_srcs and dist:
                req_line = r.srcs.requirement
            elif can_fallback or (not extract_url_srcs and dist):
                dist = struct(
                    url = "",
                    filename = "",
                    digest = "",
                    yanked = None,
                )
                req_line = r.srcs.requirement_line
            else:
                continue

            key = (
                dist.filename,
                req_line,
                extra_pip_args,
            )
            entry = srcs.setdefault(
                key,
                struct(
                    distribution = name,
                    extra_pip_args = r.extra_pip_args,
                    requirement_line = req_line,
                    target_platforms = [],
                    filename = dist.filename,
                    digest = dist.digest,
                    url = dist.url,
                    yanked = dist.yanked,
                ),
            )

            if target_platform not in entry.target_platforms:
                entry.target_platforms.append(target_platform)

    return srcs.values()

def select_requirement(requirements, *, platform):
    """A simple function to get a requirement for a particular platform.

    Only used in WORKSPACE.

    Args:
        requirements (list[struct]): The list of requirements as returned by
            the `parse_requirements` function above.
        platform (str or None): The host platform. Usually an output of the
            `host_platform` function. If None, then this function will return
            the first requirement it finds.

    Returns:
        None if not found or a struct returned as one of the values in the
        parse_requirements function. The requirement that should be downloaded
        by the host platform will be returned.
    """
    maybe_requirement = [
        req
        for req in requirements
        if not platform or [p for p in req.target_platforms if p.endswith(platform)]
    ]
    if not maybe_requirement:
        # Sometimes the package is not present for host platform if there
        # are whls specified only in particular requirements files, in that
        # case just continue, however, if the download_only flag is set up,
        # then the user can also specify the target platform of the wheel
        # packages they want to download, in that case there will be always
        # a requirement here, so we will not be in this code branch.
        return None

    return maybe_requirement[0]

def host_platform(ctx):
    """Return a string representation of the repository OS.

    Only used in WORKSPACE.

    Args:
        ctx (struct): The `module_ctx` or `repository_ctx` attribute.

    Returns:
        The string representation of the platform that we can later used in the `pip`
        machinery.
    """
    return "{}_{}".format(
        repo_utils.get_platforms_os_name(ctx),
        repo_utils.get_platforms_cpu_name(ctx),
    )

def _add_dists(*, requirement, index_urls, target_platform, logger = None):
    """Populate dists based on the information from the PyPI index.

    This function will modify the given requirements_by_platform data structure.

    Args:
        requirement: The result of parse_requirements function.
        index_urls: The result of simpleapi_download.
        target_platform: The target_platform information.
        logger: A logger for printing diagnostic info.

    Returns:
        (dist, can_fallback_to_pip): a struct with distribution details and how to fetch
        it and a boolean flag to tell the other layers if we should add an entry to
        fallback for pip if there are no supported whls found - if there is an sdist, we
        can attempt the fallback, otherwise better to not, because the pip command will
        fail and the error message will be confusing. What is more that would lead to
        breakage of the bazel query.
    """

    if requirement.srcs.url:
        if not requirement.srcs.filename:
            logger.debug(lambda: "Could not detect the filename from the URL, falling back to pip: {}".format(
                requirement.srcs.url,
            ))
            return None, True

        # Handle direct URLs in requirements
        dist = struct(
            url = requirement.srcs.url,
            filename = requirement.srcs.filename,
            digest = hash.preferred_digest(requirement.srcs.hashes),
            yanked = None,
        )

        return dist, False

    if not index_urls:
        return None, True

    whls = []
    sdist = None

    # First try to find distributions by the hashes if provided
    hashes_to_use = requirement.srcs.hashes
    if not hashes_to_use:
        version = requirement.srcs.version
        hashes_to_use = index_urls.hashes_by_version.get(version, [])
        logger.warn(lambda: "requirement file has been generated without hashes, will use all hashes for the given version {} that could find on the index:\n    {}".format(version, hashes_to_use))

    for digest in hashes_to_use:
        # For now if the artifact is marked as yanked we just ignore it.
        #
        # See https://packaging.python.org/en/latest/specifications/simple-repository-api/#adding-yank-support-to-the-simple-api

        maybe_whl = index_urls.whls.get(digest)
        if maybe_whl and maybe_whl.yanked == None:
            whls.append(maybe_whl)
            continue

        maybe_sdist = index_urls.sdists.get(digest)
        if maybe_sdist and maybe_sdist.yanked == None:
            sdist = maybe_sdist
            continue

        logger.warn(lambda: "Could not find a whl or an sdist with hash {}; note that the index may be advertising digests calculated with a different hash algorithm".format(digest))

    yanked = {}
    for dist in whls + [sdist]:
        if dist and dist.yanked != None:
            yanked.setdefault(dist.yanked, []).append(dist.filename)
    if yanked:
        logger.warn(lambda: "\n".join([
            "the following distributions got yanked:",
        ] + [
            "reason: {}\n  {}".format(reason, "\n".join(sorted(dists)))
            for reason, dists in yanked.items()
        ]))

    if not target_platform:
        # The pipstar platforms are undefined here, so we cannot do any matching
        return sdist, True

    if not whls and not sdist:
        # If there are no suitable wheels to handle for now allow fallback to pip, it
        # may be a little bit more helpful when debugging? Most likely something is
        # going a bit wrong here, should we raise an error because the digests have
        # most likely mismatched? We are already printing a warning above.
        return None, True

    # Select a single wheel that can work on the target_platform
    return select_whl(
        whls = whls,
        python_version = target_platform.env["python_full_version"],
        implementation_name = target_platform.env["implementation_name"],
        whl_abi_tags = target_platform.whl_abi_tags,
        whl_platform_tags = target_platform.whl_platform_tags,
        logger = logger,
    ) or sdist, sdist != None
