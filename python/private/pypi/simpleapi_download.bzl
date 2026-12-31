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
        get_auth = None):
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
           * extra_index_urls: Searched in declared order before `index_url`.
                For unlocked packages, the first index listing the package wins
                (like uv, see
                https://docs.astral.sh/uv/concepts/indexes/#searching-across-multiple-indexes).
                For locked packages, each hash is taken from the first index
                that serves it, as described under `sources`.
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
    read = lambda urls, versions, **kwargs: _read_pages(
        ctx,
        urls = urls,
        versions = versions,
        read_simpleapi = read_simpleapi,
        cache = cache,
        get_auth = get_auth,
        attr = attr,
        block = not parallel_download,
        **kwargs
    )

    # The index URLs may be templates, so the file URLs are joined with the
    # resolved URLs.
    resolve_url = lambda url: _normalize_url(
        envsubst(url, attr.envsubst, ctx.getenv),
    )
    fact_url = lambda url: _fact_url(ctx, attr, url)

    # Ensure the value is not frozen
    index_urls = [] + (attr.extra_index_urls or [])
    if attr.index_url not in index_urls:
        index_urls.append(attr.index_url)

    # With overrides or a single index, there is no need to look the packages
    # up on the index root pages.
    single_index = index_url_overrides or len(index_urls) == 1

    contents = {}
    locked = {}
    unlocked = {}
    hashes = {}

    # The skipped hashes and the locked results use the configured indexes,
    # which `_find_indexes` may reduce to the ones that list the package.
    configured = {}
    skip_scopes = {}
    for pkg, versions in sources.items():
        indexes = index_urls
        if single_index:
            indexes = [index_url_overrides.get(pkg, attr.index_url)]

        hashes[pkg] = _locked_hashes(versions)
        if not hashes[pkg]:
            unlocked[pkg] = indexes
            continue

        found = cache.get_locked(
            pkg,
            hashes[pkg].keys(),
            indexes,
            fact_url = fact_url,
        )
        configured[pkg] = indexes
        skip_scopes[pkg] = [fact_url(i) for i in indexes]
        skipped = [d for d in hashes[pkg] if d not in found]

        # Another hub can store a yanked wheel of a later index that this hub
        # skipped on an earlier index. Only this hub's skip ids tell them apart:
        # either all of these hashes were skipped, or the indexes are read.
        later = [
            d
            for d, dist in found.items()
            if dist.index_url != indexes[0] and dist.yanked != None and
               not cache.is_selectable(dist.filename)
        ]
        if later:
            if not cache.is_skipped(pkg, skipped + later, skip_scopes[pkg]):
                locked[pkg] = indexes
                continue
            skipped += later
            found = {d: v for d, v in found.items() if d not in later}
        elif skipped and not cache.is_skipped(pkg, skipped, skip_scopes[pkg]):
            locked[pkg] = indexes
            continue

        contents[pkg] = _locked_result(
            pkg,
            hashes[pkg],
            indexes,
            found,
            skipped = skipped,
            skip_scope = skip_scopes[pkg],
            cache = cache,
            resolve_url = resolve_url,
            fact_url = fact_url,
        )

    if not locked and not unlocked:
        return contents

    ctx.report_progress("Fetch package lists from PyPI index")
    if not single_index:
        unlocked = _find_indexes(read, index_urls, unlocked, store = True)

        # The root pages are not stored as facts for the locked packages,
        # because their files are stored by hash instead.
        locked = _find_indexes(read, index_urls, locked, store = False)

    ctx.report_progress("Fetching package URLs from PyPI index")

    # NOTE: for unlocked packages, we do not merge results from multiple
    # indexes, matching how `pip` selects a single index per package. Locked
    # packages resolve each hash across indexes below via `_find_locked`.
    dist_urls = {
        pkg: _page_url(indexes[0], pkg)
        for pkg, indexes in unlocked.items()
    }
    pages = read(dist_urls, {pkg: sorted(sources[pkg]) for pkg in dist_urls})
    for pkg, page in pages.items():
        contents[pkg] = _with_index_url(dist_urls[pkg], page)

    found = _find_locked(read, locked, hashes, resolve_url)
    for pkg, dists in found.items():
        contents[pkg] = _locked_result(
            pkg,
            hashes[pkg],
            configured[pkg],
            dists,
            skipped = [],
            skip_scope = skip_scopes[pkg],
            cache = cache,
            resolve_url = resolve_url,
            fact_url = fact_url,
        )

    return contents

def _locked_hashes(versions):
    """Return the version of each locked hash, or `{}` if a version has none.

    Args:
        versions: {type}`dict[str, list[str]]` mapping each requested version
            to its locked `<algo>:<digest>` hashes.

    Returns:
        {type}`dict[str, str]` mapping each locked digest to its version, or
        `{}` if any version has no locked hashes.
    """
    hashes = {}
    for version, digests in versions.items():
        if not digests:
            return {}

        for digest in digests:
            hashes[digest] = version

    return hashes

def _read_pages(
        ctx,
        *,
        urls,
        versions,
        read_simpleapi,
        parse_index = False,
        allow_fail = False,
        **kwargs):
    """Read the pages in parallel and return the output of each that succeeded.

    Args:
        ctx: The module_ctx or repository_ctx.
        urls: {type}`dict[str, str]` the URL to read for each key.
        versions: {type}`dict[str, object]` the `versions` to pass to
            `read_simpleapi` for each key. The pages of the other keys are
            not stored as facts.
        read_simpleapi: the function to read the Simple API.
        parse_index: {type}`bool` whether the pages are index root pages.
        allow_fail: {type}`bool` whether a page that fails to download is
            left out instead of failing the evaluation.
        **kwargs: passed to `read_simpleapi`.

    Returns:
        {type}`dict[str, object]` the parsed page for each key.
    """

    # Only pass `allow_fail` when True: existing `read_simpleapi` test doubles
    # do not accept `allow_fail`, while `ctx.download` defaults it to False.
    if allow_fail:
        kwargs["allow_fail"] = True

    results = {}
    for key, url in urls.items():
        results[key] = read_simpleapi(
            ctx = ctx,
            url = url,
            versions = versions.get(key),
            parse_index = parse_index,
            **kwargs
        )

    # With `block = False`, this second loop collects the results that were
    # being downloaded in parallel.
    pages = {}
    for key, result in results.items():
        if hasattr(result, "wait"):
            result = result.wait()
        if result.success:
            pages[key] = result.output

    return pages

def _find_indexes(read, index_urls, packages, *, store):
    """Return the indexes that have each package, in the declared order.

    The order of the cache hits and the downloads does not matter.

    Args:
        read: Callable to fetch Simple API pages in parallel.
        index_urls: {type}`list[str]` configured index URLs in search order.
        packages: {type}`dict[str, list[str]]` packages to look up on the index
            root pages.
        store: {type}`bool` whether to store per-package presence and misses on
            each index root page as lockfile facts.

    Returns:
        {type}`dict[str, list[str]]` mapping each found package to the
        configured index URLs that list it, in declared order.
    """
    if not packages:
        return {}

    versions = {pkg: None for pkg in packages} if store else None
    pages = read(
        {url: _normalize_url(url + "/") for url in index_urls},
        {url: versions for url in index_urls},
        parse_index = True,
    )

    found = {}
    for index_url in index_urls:
        page = pages.get(index_url, {})
        for pkg in packages:
            if page.get(pkg):
                found.setdefault(pkg, []).append(index_url)

    return found

def _page_url(index_url, pkg):
    """Return the normalized package page URL on an index.

    Args:
        index_url: {type}`str` the index root URL or template.
        pkg: {type}`str` the normalized package name.

    Returns:
        {type}`str` the package page URL ending with `/`.
    """
    return _normalize_url("{}/{}/".format(
        index_url,
        pkg.replace("_", "-"),  # Use the official normalization for URLs
    ))

def _find_locked(read, indexes, hashes, resolve_url):
    """Find each locked hash on the first index that serves it.

    An index is read only for the packages that still have hashes that were
    not found. A page that fails to download on a later index serves no
    hashes, and the hashes that are not found are not stored as facts, so
    the next evaluation retries them.

    Args:
        read: Callable to fetch Simple API pages in parallel.
        indexes: {type}`dict[str, list[str]]` mapping each package to its
            candidate index URLs in declared order.
        hashes: {type}`dict[str, dict[str, str]]` mapping each package to its
            locked digest-to-version mapping.
        resolve_url: Callable substituting environment variables in an index
            URL template.

    Returns:
        {type}`dict[str, dict[str, struct]]` the found distribution of each
        hash, see {obj}`_locked_result`.
    """
    found = {pkg: {} for pkg in indexes}
    max_indexes = max([len(c) for c in indexes.values()] + [0])
    for i in range(max_indexes):
        urls = {}
        for pkg, candidates in indexes.items():
            if i < len(candidates) and len(found[pkg]) < len(hashes[pkg]):
                urls[pkg] = _page_url(candidates[i], pkg)

        # The pages are not stored as facts, the found hashes are instead.
        for pkg, page in read(urls, {}, allow_fail = i > 0).items():
            page_url = resolve_url(urls[pkg])
            for digest in hashes[pkg]:
                dist = page.whls.get(digest) or page.sdists.get(digest)
                if not dist or digest in found[pkg]:
                    continue

                found[pkg][digest] = struct(
                    # str: configured index URL template that serves this hash.
                    index_url = indexes[pkg][i],
                    # str: distribution URL, absolute or relative to the
                    # package page on `index_url`.
                    url = _relative_url(page_url, dist.url),
                    # str: distribution filename.
                    filename = dist.filename,
                    # str | None: yank reason if yanked, else None.
                    yanked = dist.yanked,
                )

    return found

def _fact_url(ctx, attr, url):
    """Return the URL that keys the facts of an index in the lock file.

    An index URL template that uses its env vars is the key as is. So the
    values, which may have credentials, are not in the lock file, and the
    machines with different values have the same facts. A template that only
    uses its default values is resolved, because the files of the default
    index may have other URLs than those of a mirror.

    Args:
        ctx: The module_ctx or repository_ctx.
        attr: The attributes with the `envsubst`.
        url: {type}`str` the URL of an index or of a page on it, which may be
            a template.

    Returns:
        {type}`str` the URL without the user info, e.g. credentials.
    """
    default = _normalize_url(envsubst(url, attr.envsubst, lambda *_: ""))
    if default == _normalize_url(envsubst(url, attr.envsubst, ctx.getenv)):
        url = default
    return urllib.redact_userinfo(url)

def _split_origin(url):
    """Split a URL into the normalized origin, the user info and the path."""
    scheme, sep, rest = url.partition("://")
    if not sep:
        return "", "", url

    host, _, path = rest.partition("/")
    userinfo, _, host = host.rpartition("@")
    host = host.lower()
    port = {"http": ":80", "https": ":443"}.get(scheme)
    if port:
        host = host.removesuffix(port)
    return scheme + sep + host, userinfo, path

def _relative_url(page_url, url):
    """Return the URL relative to the page if it is on the same host.

    This keeps the resolved index URL templates out of the lock file and out
    of the args of the repositories, because the path that the URLs have in
    common, which may have a token, is not in the returned URL.

    Args:
        page_url: {type}`str` the resolved URL of the page ending with `/`.
        url: {type}`str` the absolute URL advertised on the page.

    Returns:
        {type}`str` the path relative to `page_url`, e.g. `../../files/foo`,
        or `url` unchanged if it is on another host or has another user info.
    """
    page_origin, page_userinfo, page_path = _split_origin(
        # Each `..` in the returned URL must match a directory of the page.
        urllib.remove_dot_segments(page_url),
    )
    origin, userinfo, path = _split_origin(
        urllib.strip_empty_path_segments(url),
    )
    if not origin or origin != page_origin:
        return url

    # The `$` is encoded in the links, see `parse_simpleapi_html`, but not in
    # the part that a relative link has from the page.
    page_userinfo = page_userinfo.replace("$", "%24")
    userinfo = userinfo.replace("$", "%24")
    if userinfo and userinfo != page_userinfo:
        return url
    page_path = page_path.replace("$", "%24")
    path = path.replace("$", "%24")

    page_dirs = page_path.rstrip("/").split("/") if page_path else []
    parts = path.split("/")
    common = 0
    for page_dir, part in zip(page_dirs, parts[:-1]):
        if page_dir != part:
            break
        common += 1

    ups = [".."] * (len(page_dirs) - common)
    return "/".join(ups + parts[common:])

def _relative_page(page_url, page):
    """Return the parsed page with the URLs relative to it.

    Args:
        page_url: {type}`str` the resolved URL of the page ending with `/`.
        page: {type}`dict[str, str] | struct` the parsed index root or package
            page.

    Returns:
        The same as `page`, but with the URLs from {obj}`_relative_url`.
    """
    if type(page) == "dict":
        # Only the presence of a package is used and a mirror of PyPI has too
        # many of them to resolve each URL.
        return {pkg: pkg.replace("_", "-") + "/" for pkg in page}

    relative = lambda url: _relative_url(
        page_url,
        urllib.absolute_url(page_url, url),
    )
    dists = {"sdists": {}, "whls": {}}
    for kind, by_digest in dists.items():
        for digest, dist in getattr(page, kind).items():
            by_digest[digest] = struct(
                digest = dist.digest,
                filename = dist.filename,
                metadata_sha256 = dist.metadata_sha256,
                metadata_url = relative(dist.metadata_url),
                url = relative(dist.url),
                version = dist.version,
                yanked = dist.yanked,
            )
    return struct(hashes_by_version = page.hashes_by_version, **dists)

def _locked_result(
        pkg,
        hashes,
        indexes,
        found,
        *,
        skipped,
        skip_scope,
        cache,
        resolve_url,
        fact_url):
    """Store the found locked hashes as facts and return the package sources.

    The wheels that no configured platform can select and that are not
    yanked are left out of the facts and of the result. Only their hashes are stored, so that the next
    evaluation knows that they are not missing.

    Args:
        pkg: {type}`str` the normalized package name.
        hashes: {type}`dict[str, str]` the version of each locked hash.
        indexes: {type}`list[str]` the configured indexes of the package.
        found: {type}`dict[str, struct]` the found distribution of each hash,
            with the `index_url` that serves it, the `url` that may be
            relative to the package page on that index, the `filename` and
            the `yanked` reason or `None`.
        skipped: {type}`list[str]` the hashes of the unselectable wheels from
            the facts.
        skip_scope: {type}`list[str]` the fact URLs of the configured indexes
            of the package, which key its skipped hashes.
        cache: {type}`struct` the `pypi_cache` instance.
        resolve_url: the function to substitute the environment variables in
            an index URL.
        fact_url: the function to return the index URL that keys the facts.

    Returns:
        {type}`struct` the same as the values of {obj}`simpleapi_download`.
        The `index_url` is the package page on the first index that serves a
        kept hash, or on the first configured index if no hash is kept, so
        that a warm evaluation returns the same. The URLs of the files from
        the other indexes are made absolute, or joined with their index URL
        template. The URLs of the
        primary index stay relative, so that the repositories resolve an
        index URL template and its credentials when they download the files.
        The `unselectable` dict has the hashes of the left out wheels.
    """
    unselectable = {}
    for digest in hashes:
        if digest in found:
            # A yanked wheel is kept, so that `parse_requirements` still
            # falls back to pip as it does without the filter.
            dist = found[digest]
            if dist.yanked == None and not cache.is_selectable(dist.filename):
                unselectable[digest] = True
        elif digest in skipped:
            unselectable[digest] = True
    cache.set_skipped(pkg, unselectable.keys(), skip_scope)
    found = {d: v for d, v in found.items() if d not in unselectable}

    primary = indexes[0]
    used = {dist.index_url: True for dist in found.values()}
    for index_url in indexes:
        if index_url in used:
            primary = index_url
            break

    whls = {}
    sdists = {}
    hashes_by_version = {}
    for digest, locked in found.items():
        cache.set_locked(pkg, digest, locked, fact_url = fact_url)
        url = locked.url
        if locked.index_url != primary:
            # The URL is relative to another index than the returned one.
            # The resolved URL is needed, because a template is not a valid
            # base URL.
            page_url = _page_url(locked.index_url, pkg)
            resolved = resolve_url(page_url)
            url = urllib.absolute_url(resolved, url)
            if resolved != page_url:
                relative = _relative_url(resolved, url)
                if relative != url:
                    url = page_url + relative

        version = hashes[digest]
        dist = struct(
            # str: canonical `<algo>:<digest>` hash.
            digest = digest,
            # str: distribution filename.
            filename = locked.filename,
            # str: package version string.
            version = version,
            # str: PEP 658 metadata URL (empty for locked facts).
            metadata_url = "",
            # str: PEP 658 metadata sha256 (empty for locked facts).
            metadata_sha256 = "",
            # str: distribution URL, absolute or relative to `index_url` (or
            # its host origin) when served by the primary index.
            url = url,
            # str | None: yank reason if yanked, else None.
            yanked = locked.yanked,
        )
        if locked.filename.endswith(".whl"):
            whls[digest] = dist
        else:
            sdists[digest] = dist
        hashes_by_version.setdefault(version, []).append(digest)

    return struct(
        # dict[str, struct]: mapping from digest to sdist distribution struct.
        sdists = sdists,
        # dict[str, struct]: mapping from digest to wheel distribution struct.
        whls = whls,
        # dict[str, list[str]]: mapping from version to sorted digests.
        hashes_by_version = {
            version: sorted(digests)
            for version, digests in hashes_by_version.items()
        },
        # str: package page URL on the primary index serving this package.
        index_url = _page_url(primary, pkg),
        # dict[str, bool]: the hashes of the locked wheels that no
        # configured platform can select.
        unselectable = unselectable,
    )

def _normalize_url(url):
    # The `//` in the default value of a template, e.g. of
    # `${INDEX:-file:///tmp/simple}`, is not an empty path segment.
    return url if "${" in url else urllib.strip_empty_path_segments(url)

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

    fact_url = _fact_url(ctx, attr, url)

    # The URLs on the pages of a template that uses its env vars may have the
    # values, so they are stored relative to the page. Such a page has its own
    # key, because another hub may use the same index without a template.
    page_url = None if fact_url == real_url else real_url
    memory_key = "{} {}".format(fact_url, real_url) if page_url else real_url
    cache_key = (fact_url, memory_key, versions)
    cached_result = cache.get(cache_key)
    if cached_result != None:
        # An empty result is an index root page without the packages.
        return struct(
            # bool: whether reading the cached Simple API page succeeded.
            success = True,
            # dict[str, str] | struct: parsed index root or package page.
            output = cached_result,
        )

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
                page_url = page_url,
                parse_index = parse_index,
            ),
        )

    return _read_index_result(
        ctx,
        result = download,
        output = output,
        cache = cache,
        cache_key = cache_key,
        page_url = page_url,
        parse_index = parse_index,
    )

def _read_index_result(
        ctx,
        *,
        result,
        output,
        cache,
        cache_key,
        page_url,
        parse_index):
    if not result.success:
        return struct(success = False)

    content = ctx.read(output)

    # An index root page without packages is a successful read with an empty
    # result, so that the other indexes are still searched.
    output = parse_simpleapi_html(content = content, parse_index = parse_index)
    if page_url:
        output = _relative_page(page_url, output)
    cache.setdefault(cache_key, output)
    return struct(
        # bool: whether reading the Simple API page succeeded.
        success = True,
        # dict[str, str] | struct: parsed index root or package page.
        output = output,
    )

def _with_index_url(index_url, values):
    if not values:
        return values

    return struct(
        sdists = values.sdists,
        whls = values.whls,
        hashes_by_version = values.hashes_by_version,
        index_url = index_url,
    )
