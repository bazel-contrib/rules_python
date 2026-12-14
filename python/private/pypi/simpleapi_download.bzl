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

"""
A file that houses private functions used in the `bzlmod` extension with the same name.
"""

load("//python/private:auth.bzl", _get_auth = "get_auth")
load("//python/private:envsubst.bzl", "envsubst")
load("//python/private:normalize_name.bzl", "normalize_name")
load(":parse_simpleapi_html.bzl", "parse_simpleapi_html")
load(":urllib.bzl", "urllib")

def simpleapi_download(
        ctx,
        *,
        attr,
        cache,
        parallel_download = True,
        read_simpleapi = None,
        get_auth = None,
        _fail = fail):
    """Download Simple API HTML.

    First it queries all of the indexes for available packages and then it downloads the contents of
    the per-package URLs and hash digest values. This is to enable us to use bazel_downloader with
    `requirements.txt` files. As a side effect we also are able to "cross-compile" by fetching the
    right wheel for the right target platform through the information that we retrieve here.

    Args:
        ctx: The module_ctx or repository_ctx.
        attr: Contains the parameters for the download. They are grouped into a
          struct for better clarity. It must have attributes:
           * index_url: str, the index, or if `extra_index_urls` are passed, the default index.
           * index_url_overrides: dict[str, str], the index overrides for separate packages.
           * extra_index_urls: Will be looked at in the order they are defined and the first match
                wins. This is similar to what uv does, see
                https://docs.astral.sh/uv/concepts/indexes/#searching-across-multiple-indexes.
                PRs for implementing other strategies are welcome.
           * sources: dict[str, dict[str, list[str]]], the versions to
             download things for, with the locked `<algo>:<digest>` hashes of
             each version.
             If every version of a package has hashes, each hash is looked up
             on the first index that serves it and stored as a fact, so that
             the next evaluation does not call the indexes.
           * envsubst: list[str], the envsubst vars for performing substitution in index url.
           * netrc: The netrc parameter for ctx.download, see http_file for docs.
           * auth_patterns: The auth_patterns parameter for ctx.download, see
               http_file for docs.
        cache: An opaque object used to cache call results. For implementation
            see ./pypi_cache.bzl file. We use the canonical_id parameter for the key
            value to ensure that distribution fetches from different indexes do not cause
            cache collisions, because the index may return different locations from where
            the files should be downloaded. We are not using the built-in cache in the
            `download` function because the index may get updated at any time and we need
            to be able to refresh the data.
        parallel_download: A boolean to enable usage of bazel 7.1 non-blocking downloads.
        read_simpleapi: a function for reading and parsing of the SimpleAPI contents.
            Used in tests.
        get_auth: A function to get auth information passed to read_simpleapi. Used in tests.
        _fail: a function to print a failure. Used in tests.

    Returns:
        dict of pkg name to the parsed HTML contents - a list of structs.
    """
    if not attr.sources:
        return {}

    index_url_overrides = {
        normalize_name(p): i
        for p, i in (attr.index_url_overrides or {}).items()
    }
    sources = {
        normalize_name(pkg): versions
        for pkg, versions in attr.sources.items()
    }

    read_simpleapi = read_simpleapi or _read_simpleapi

    # The index URLs may be templates, which are stored as is in the facts,
    # but the file URLs are joined with the resolved URLs.
    resolve_url = lambda url: _normalize_url(
        envsubst(url, attr.envsubst, ctx.getenv),
    )

    # Ensure the value is not frozen
    index_urls = [] + (attr.extra_index_urls or [])
    if attr.index_url not in index_urls:
        index_urls.append(attr.index_url)

    if index_url_overrides or len(index_urls) == 1:
        # Only one index is used for each package, so there is no need to look
        # the packages up on the index root pages.
        configured = {
            pkg: [index_url_overrides.get(pkg, attr.index_url)]
            for pkg in sources
        }
        find_indexes = lambda sources, _versions: {
            pkg: configured[pkg]
            for pkg in sources
        }
    else:
        configured = {pkg: index_urls for pkg in sources}
        find_indexes = lambda sources, versions: _find_indexes(
            ctx,
            index_urls = index_urls,
            sources = sources,
            versions = versions,
            read_simpleapi = read_simpleapi,
            cache = cache,
            get_auth = get_auth,
            attr = attr,
            block = not parallel_download,
        )

    contents = {}
    locked = {}
    unlocked = {}
    for pkg, versions in sources.items():
        if not _is_locked(versions):
            unlocked[pkg] = versions
            continue

        result = _from_locked_facts(
            pkg,
            versions,
            configured[pkg],
            cache,
            resolve_url = resolve_url,
        )
        if result:
            contents[pkg] = result
        else:
            locked[pkg] = versions

    if not locked and not unlocked:
        return contents

    ctx.report_progress("Fetch package lists from PyPI index")

    read_pages = lambda urls, versions, allow_fail = False: _read_pages(
        ctx,
        urls = urls,
        versions = versions,
        allow_fail = allow_fail,
        read_simpleapi = read_simpleapi,
        cache = cache,
        get_auth = get_auth,
        attr = attr,
        block = not parallel_download,
    )

    # The root pages are not stored as facts for the locked packages, because
    # their files are stored by hash instead.
    locked_indexes = find_indexes(locked, None) if locked else {}

    # NOTE: we are not merging results from multiple indexes to replicate how
    # `pip` would handle this case. What we do is we select a particular index
    # to download the packages
    unlocked_indexes = find_indexes(
        unlocked,
        {pkg: None for pkg in unlocked},
    ) if unlocked else {}

    ctx.report_progress("Fetching package URLs from PyPI index")

    dist_urls = {
        pkg: _page_url(indexes[0], pkg)
        for pkg, indexes in unlocked_indexes.items()
    }
    pages = read_pages(
        dist_urls,
        {pkg: sorted(unlocked[pkg]) for pkg in dist_urls},
    )
    for pkg, output in pages.items():
        contents[pkg] = _with_index_url(dist_urls[pkg], output)

    found = _resolve_locked(
        locked,
        locked_indexes,
        read_pages,
        resolve_url = resolve_url,
    )
    for pkg, found_dists in found.items():
        contents[pkg] = _locked_result(
            pkg,
            locked[pkg],
            configured[pkg],
            found_dists,
            skipped = {},
            cache = cache,
            resolve_url = resolve_url,
        )

    return contents

def _is_locked(versions):
    """Return whether every requested version has locked hashes.

    Args:
        versions: {type}`dict[str, list[str]]` the locked `<algo>:<digest>`
            hashes for each requested version.

    Returns:
        {type}`bool` `True` if the distributions can be looked up by hash.
    """
    for hashes in versions.values():
        if not hashes:
            return False

    return True

def _find_indexes(
        ctx,
        *,
        index_urls,
        sources,
        versions,
        read_simpleapi,
        attr,
        block,
        **kwargs):
    """Return the indexes that have each package, in the declared order.

    Args:
        ctx: The module_ctx or repository_ctx.
        index_urls: {type}`list[str]` the indexes in the declared order.
        sources: {type}`dict[str, dict]` the requested packages.
        versions: {type}`dict[str, None] | None` the packages for which the
            root page lookup is stored as facts, `None` to not store any.
        read_simpleapi: the function to read the Simple API.
        attr: the attributes passed to `read_simpleapi`.
        block: {type}`bool` whether to download one index at a time.
        **kwargs: passed to `read_simpleapi`.

    Returns:
        {type}`dict[str, list[str]]` the index URLs for each package.
    """
    downloads = {}
    results = {}

    for index_url in index_urls:
        download = read_simpleapi(
            ctx = ctx,
            attr = attr,
            url = _normalize_url("{index_url}/".format(index_url = index_url)),
            parse_index = True,
            versions = versions,
            block = block,
            **kwargs
        )
        if hasattr(download, "wait"):
            downloads[index_url] = download
        else:
            results[index_url] = download

    for index_url, download in downloads.items():
        results[index_url] = download.wait()

    found_on_index = {}

    # Walk the indexes in the declared order. The `results` dict has cache hits
    # inserted before downloads, so its order depends on what is cached.
    for index_url in index_urls:
        result = results[index_url]
        if not result.success:
            # A failed read has no output, the package is not on this index.
            continue

        for pkg in sources:
            if result.output.get(pkg):
                found_on_index.setdefault(pkg, []).append(index_url)

    return found_on_index

def _page_url(index_url, pkg):
    return _normalize_url("{}/{}/".format(
        index_url,
        pkg.replace("_", "-"),  # Use the official normalization for URLs
    ))

def _read_pages(
        ctx,
        *,
        urls,
        versions,
        read_simpleapi,
        block,
        allow_fail,
        **kwargs):
    """Read the package pages in parallel.

    Args:
        ctx: The module_ctx or repository_ctx.
        urls: {type}`dict[str, str]` the package page URL for each package.
        versions: {type}`dict[str, list[str]]` the versions to store as facts
            for each package. The pages of the other packages are not stored.
        read_simpleapi: the function to read the Simple API.
        block: {type}`bool` whether to download one page at a time.
        allow_fail: {type}`bool` whether a page that fails to download is
            left out instead of failing the evaluation.
        **kwargs: passed to `read_simpleapi`.

    Returns:
        {type}`dict[str, struct]` the parsed package page for each package
        that was read.
    """
    if allow_fail:
        kwargs["allow_fail"] = True

    downloads = {}
    results = {}
    for pkg, url in urls.items():
        result = read_simpleapi(
            ctx = ctx,
            url = url,
            versions = versions.get(pkg),
            block = block,
            parse_index = False,
            **kwargs
        )
        if hasattr(result, "wait"):
            # We will process it in a separate loop:
            downloads[pkg] = result
        else:
            results[pkg] = result

    for pkg, d in downloads.items():
        # If we use `block` == False, then we need to have a second loop that
        # is collecting all of the results as they were being downloaded in
        # parallel.
        results[pkg] = d.wait()

    contents = {}
    for pkg, result in results.items():
        if not result.success:
            # A failed read has no output.
            continue

        contents[pkg] = result.output

    return contents

def _resolve_locked(sources, indexes, read_pages, *, resolve_url):
    """Find each locked hash on the first index that serves it.

    The indexes are read in the declared order, and an index is read only
    for the packages that still have hashes that were not found. A package
    page that fails to download on a later index serves no hashes, so that
    the hashes found on the earlier indexes are kept. The hashes that are
    not found are not stored as facts, so the next evaluation retries them.

    Args:
        sources: {type}`dict[str, dict[str, list[str]]]` the locked hashes for
            each version of each package.
        indexes: {type}`dict[str, list[str]]` the indexes that have each
            package, see {obj}`_find_indexes`.
        read_pages: the function to read the package pages, see
            {obj}`_read_pages`.
        resolve_url: the function to substitute the environment variables
            in an index URL.

    Returns:
        {type}`dict[str, dict[str, struct]]` for each package, the locked
        distribution for each found hash, see {obj}`_locked_result`.
    """

    # A package that no index has is left out, the same as for the packages
    # without locked hashes.
    found = {pkg: {} for pkg in sources if pkg in indexes}
    max_indexes = 0
    for candidates in indexes.values():
        max_indexes = max(max_indexes, len(candidates))

    for i in range(max_indexes):
        urls = {}
        index_by_pkg = {}
        for pkg, found_dists in found.items():
            candidates = indexes[pkg]
            if i < len(candidates) and _has_missing(sources[pkg], found_dists):
                index_by_pkg[pkg] = candidates[i]
                urls[pkg] = _page_url(candidates[i], pkg)

        if not urls:
            break

        # Read the pages without storing them as facts, the found
        # distributions are stored by hash instead.
        for pkg, page in read_pages(urls, {}, allow_fail = i > 0).items():
            _find_hashes(
                found[pkg],
                sources[pkg],
                index_url = index_by_pkg[pkg],
                page_url = resolve_url(urls[pkg]),
                page = page,
            )

    return found

def _has_missing(versions, found):
    for hashes in versions.values():
        for digest in hashes:
            if digest not in found:
                return True

    return False

def _find_hashes(found, versions, *, index_url, page_url, page):
    """Add the locked hashes that the page serves and were not found yet.

    Args:
        found: {type}`dict[str, struct]` the found distributions, modified in
            place.
        versions: {type}`dict[str, list[str]]` the locked hashes.
        index_url: {type}`str` the index URL of the page.
        page_url: {type}`str` the URL of the package page, with the
            environment variables substituted.
        page: {type}`struct` the parsed package page.
    """
    for hashes in versions.values():
        for digest in hashes:
            dist = page.whls.get(digest) or page.sdists.get(digest)
            if not dist or digest in found:
                continue

            found[digest] = struct(
                index_url = index_url,
                url = _relative_url(page_url, dist.url),
                filename = dist.filename,
                yanked = dist.yanked,
            )

def _relative_url(page_url, url):
    """Return the URL relative to the package page if it is on the same host.

    This keeps the lockfile small. The URL is kept as is if it is on another
    host, or if it is already relative.

    Args:
        page_url: {type}`str` the URL of the package page, ending with `/`.
        url: {type}`str` the URL of the file from the package page.

    Returns:
        {type}`str` the URL relative to the package page, a path from the
        root of the host or the URL as is.
    """
    if url.startswith(page_url):
        return url[len(page_url):]

    scheme, sep, rest = page_url.partition("://")
    if not sep:
        return url

    host, _, _ = rest.partition("/")
    origin = scheme + sep + host
    if url.startswith(origin + "/"):
        return url[len(origin):]

    return url

def _from_locked_facts(pkg, versions, indexes, cache, *, resolve_url):
    """Return the package from the facts if every locked hash is in them.

    Args:
        pkg: {type}`str` the normalized package name.
        versions: {type}`dict[str, list[str]]` the locked hashes.
        indexes: {type}`list[str]` the configured indexes for the package.
        cache: {type}`struct` the `pypi_cache` instance.
        resolve_url: see {obj}`_locked_result`.

    Returns:
        The same as {obj}`_locked_result` or `None` if a hash is missing.
    """
    found = {}
    skipped = {}
    for version, hashes in versions.items():
        version_skipped = cache.get_skipped(pkg, version)
        for digest in hashes:
            if digest in version_skipped:
                skipped[digest] = True
                continue

            # The facts from an index that is no longer configured are not
            # read.
            dist = cache.get_locked(pkg, version, digest, indexes)
            if not dist:
                return None

            found[digest] = dist

    return _locked_result(
        pkg,
        versions,
        indexes,
        found,
        skipped = skipped,
        cache = cache,
        resolve_url = resolve_url,
    )

def _locked_result(
        pkg,
        versions,
        indexes,
        found,
        *,
        skipped,
        cache,
        resolve_url):
    """Build the package sources from the found locked hashes.

    The found hashes are stored as facts, so that the next evaluation does not
    need to call the indexes. The wheels that no configured platform can
    select are only listed, so that the lockfile stays small.

    Args:
        pkg: {type}`str` the normalized package name.
        versions: {type}`dict[str, list[str]]` the locked hashes.
        indexes: {type}`list[str]` the configured indexes for the package.
        found: {type}`dict[str, struct]` the found distribution for each hash.
            The struct has the `index_url` of the index that serves it, the
            `url` that may be relative to the package page on that index, the
            `filename` and the `yanked` reason or `None`.
        skipped: {type}`dict[str, bool]` the hashes of the wheels that no
            configured platform can select, from the facts.
        cache: {type}`struct` the `pypi_cache` instance.
        resolve_url: the function to substitute the environment variables
            in an index URL. The URLs of the files from other indexes are
            joined with the resolved package page, because a template is
            not a valid base URL.

    Returns:
        {type}`struct` the same as the values of {obj}`simpleapi_download`.
        The `index_url` is the package page on the first index that serves a
        stored hash. The URLs of the files from other indexes are absolute.
        The `unselectable` dict has the hashes of the skipped wheels.
    """
    kept = {}
    unselectable = {}
    for version, hashes in versions.items():
        version_skipped = []
        for digest in hashes:
            locked = found.get(digest)
            if digest in skipped:
                version_skipped.append(digest)
            elif not locked:
                continue
            elif cache.is_selectable(locked.filename):
                kept[digest] = version
            else:
                version_skipped.append(digest)

        cache.set_skipped(pkg, version, version_skipped)
        for digest in version_skipped:
            unselectable[digest] = True

    used = {found[digest].index_url: True for digest in kept}
    primary = indexes[0]
    for index_url in indexes:
        if index_url in used:
            primary = index_url
            break

    whls = {}
    sdists = {}
    hashes_by_version = {}
    for digest, version in kept.items():
        locked = found[digest]
        cache.set_locked(pkg, version, digest, locked)
        url = locked.url
        if locked.index_url != primary:
            url = urllib.absolute_url(
                resolve_url(_page_url(locked.index_url, pkg)),
                url,
            )

        dist = struct(
            digest = digest,
            filename = locked.filename,
            version = version,
            metadata_url = "",
            metadata_sha256 = "",
            url = url,
            yanked = locked.yanked,
        )
        if locked.filename.endswith(".whl"):
            whls[digest] = dist
        else:
            sdists[digest] = dist
        hashes_by_version.setdefault(version, []).append(digest)

    return struct(
        sdists = sdists,
        whls = whls,
        hashes_by_version = {
            version: sorted(digests)
            for version, digests in hashes_by_version.items()
        },
        index_url = _page_url(primary, pkg),
        unselectable = unselectable,
    )

def _normalize_url(url):
    return urllib.strip_empty_path_segments(url)

def _read_simpleapi(ctx, url, attr, cache, versions, parse_index, get_auth = None, **download_kwargs):
    """Read SimpleAPI.

    Args:
        ctx: The module_ctx or repository_ctx.
        url: {type}`str`, the url parameter that can be passed to ctx.download.
        attr: The attribute that contains necessary info for downloading. The
          following attributes must be present:
           * envsubst: {type}`dict[str, str]` for performing substitutions in the URL.
           * netrc: The netrc parameter for ctx.download, see {obj}`http_file` for docs.
           * auth_patterns: The auth_patterns parameter for ctx.download, see
               {obj}`http_file` for docs.
        cache: {type}`struct` the `pypi_cache` instance.
        versions: {type}`list[str] The versions that have been requested.
        get_auth: A function to get auth information. Used in tests.
        parse_index:  {type}`bool` Whether to parse the content as a root index page
            (e.g. `/simple/`) instead of a package-specific page.
        **download_kwargs: Any extra params to ctx.download.
            Note that output and auth will be passed for you.

    Returns:
        A similar object to what `download` would return except that in result.out
        will be the parsed simple api contents.
    """
    real_url = _normalize_url(envsubst(url, attr.envsubst, ctx.getenv))

    cache_key = (url, real_url, versions)
    cached_result = cache.get(cache_key)
    if cached_result != None:
        # An empty result is an index root page without the packages.
        return struct(success = True, output = cached_result)

    output_str = envsubst(
        url,
        attr.envsubst,
        # Use env names in the subst values - this will be unique over
        # the lifetime of the execution of this function and we also use
        # `~` as the separator to ensure that we don't get clashes.
        {e: "~{}~".format(e) for e in attr.envsubst}.get,
    )

    # Transform the URL into a valid filename
    for char in [".", ":", "/", "\\", "-"]:
        output_str = output_str.replace(char, "_")

    output = ctx.path(output_str.strip("_").lower() + ".html")

    get_auth = get_auth or _get_auth

    # NOTE: this may have block = True or block = False in the download_kwargs
    download = ctx.download(
        url = [real_url],
        output = output,
        auth = get_auth(ctx, [real_url], ctx_attr = attr),
        **download_kwargs
    )

    if download_kwargs.get("block") == False:
        # Simulate the same API as ctx.download has
        return struct(
            wait = lambda: _read_index_result(
                ctx,
                result = download.wait(),
                output = output,
                cache = cache,
                cache_key = cache_key,
                parse_index = parse_index,
            ),
        )

    return _read_index_result(
        ctx,
        result = download,
        output = output,
        cache = cache,
        cache_key = cache_key,
        parse_index = parse_index,
    )

def _read_index_result(ctx, *, result, output, cache, cache_key, parse_index):
    if not result.success:
        return struct(success = False)

    content = ctx.read(output)

    # An index root page without packages is a successful read with an empty
    # result, so that the other indexes are still searched.
    output = parse_simpleapi_html(content = content, parse_index = parse_index)
    cache.setdefault(cache_key, output)
    return struct(success = True, output = output)

def _with_index_url(index_url, values):
    if not values:
        return values

    return struct(
        sdists = values.sdists,
        whls = values.whls,
        hashes_by_version = values.hashes_by_version,
        index_url = index_url,
        unselectable = {},
    )
