"""A cache for the PyPI index contents evaluation.

This is designed to work as the following:
- in-memory cache for results of PyPI index queries, so that we are not calling PyPI multiple times
  for the same package for different hub repos.

In the future the same will be used to:
- Store PyPI index query results as facts in the MODULE.bazel.lock file
"""

load("@bazel_skylib//lib:types.bzl", "types")
load(":parse_whl_name.bzl", "parse_whl_name")
load(":select_whl.bzl", "select_whl")
load(":urllib.bzl", "urllib")
load(":version_from_filename.bzl", "version_from_filename")

# This value should be changed whenever the storage format changes.
# Changing it simply means the information cached in the lockfile has to be
# recomputed.
#
# v2: the `dist_hashes` values and the `dist_yanked` keys are canonical
#      `<algo>:<digest>` strings instead of bare sha256 hex digests.
# v3: facts are shallow and compact. Index URL facts are keyed by
#      `<pkg_normalized>@<index_url>` and distribution facts are keyed by
#      `<distribution>@<root_url>`. Each distribution URL maps to a single
#      string with only the information that cannot be derived from the URL:
#      `<digest>[|<filename>[|<yanked>]]`.
# v4: distributions for requirements with hashes are keyed by
#      `<distribution>@<digest>@<index_url>` and map to
#      `<url>[|<filename>[|<yanked>]]`, where `<url>` may be relative to the
#      package page on `<index_url>` or its host origin. Packages that are not
#      on an index map to `""` in the index URL facts.
# v5: the facts of an index URL template that uses its env vars are keyed by
#      the template, and their URLs on the same host are relative to the page.
#      The locked wheels that no `wheel_filter` platform can select are not
#      stored. An id of the set of their hashes is listed under
#      `<distribution>@unselectable@<index_url>[,<index_url>...]`.
#      Older readers see them as missing and read the index again.
_FACT_VERSION = "v5"

_NOOP_LOGGER = struct(debug = lambda *_args, **_kwargs: None)

def pypi_cache(mctx = None, store = None, wheel_platforms = None):
    """The cache for PyPI index queries.

    Currently the key is of the following structure:
    (url, real_url, versions)

    Args:
        mctx: The module context
        store: The in-memory store, should implement dict interface for get and setdefault
        wheel_platforms: {type}`list[struct] | None` the target platforms of
            all hubs that read the index, as the values of
            `hub_builder.bzl%hub_platforms`. If set, the facts store only the
            locked wheels that one of them can select.

    Returns:
        A cache struct
    """
    mcache = memory_cache(store)
    fcache = facts_cache(getattr(mctx, "facts", None))

    # buildifier: disable=uninitialized
    self = struct(
        _mcache = mcache,
        _facts = fcache,
        _wheel_filter = _wheel_filter(wheel_platforms),
        setdefault = lambda key, parsed_result: _pypi_cache_setdefault(self, key, parsed_result),
        get = lambda key: _pypi_cache_get(self, key),
        get_facts = lambda: _pypi_cache_get_facts(self),
        # Callable[[str, list[str], list[str]], dict[str, struct]]: read
        # stored locked-hash distribution facts for a package.
        get_locked = lambda pkg, digests, indexes, fact_url = None: (
            _pypi_cache_get_locked(
                self,
                pkg,
                digests,
                indexes,
                fact_url = fact_url,
            )
        ),
        # Callable[[str, str, struct], None]: persist a locked-hash
        # distribution fact for a package.
        set_locked = lambda pkg, digest, dist, fact_url = None: (
            _pypi_cache_set_locked(
                self,
                pkg,
                digest,
                dist,
                fact_url = fact_url,
            )
        ),
        # Callable[[str], bool]: whether a configured platform can select
        # the distribution with this filename.
        is_selectable = lambda filename: _is_selectable(
            self._wheel_filter,
            filename,
        ),
        # Callable[[str, list[str], list[str]], bool]: whether these locked
        # hashes of a package are the unselectable wheels that a lock stored
        # for the same indexes.
        is_skipped = lambda pkg, digests, indexes: _pypi_cache_is_skipped(
            self,
            pkg,
            digests,
            indexes,
        ),
        # Callable[[str, list[str], list[str]], None]: store the hashes of
        # the unselectable locked wheels of a package on these indexes.
        set_skipped = lambda pkg, digests, indexes: _pypi_cache_set_skipped(
            self,
            pkg,
            digests,
            indexes,
        ),
    )

    # buildifier: enable=uninitialized
    return self

def _pypi_cache_setdefault(self, key, parsed_result):
    """Store the value if not yet cached.

    Args:
        self: {type}`struct` The self of this implementation.
        key: {type}`str` The cache key, can be any string.
        parsed_result: {type}`struct` The result of `parse_simpleapi_html` function.

    index_url and distribution is used to write to the MODULE.bazel.lock file as facts
    real_index_url and distribution is used to write to in-memory cache to ensure that there are
    no duplicate calls to the PyPI indexes

    Returns:
        The `parse_result`.
    """
    index_url, real_url, versions = key
    self._mcache.setdefault(real_url, parsed_result)
    if not versions or not self._facts:
        return parsed_result

    # Filter the packages to only what is needed before writing to the facts cache
    filtered = _filter_packages(parsed_result, versions)
    return self._facts.setdefault(index_url, filtered)

def _pypi_cache_get(self, key):
    """Return the parsed result from the cache.

    Args:
        self: {type}`struct` The self of this implementation.
        key: {type}`str` The cache key, can be any string.

    Returns:
        The {type}`struct` or `None` based on if the result is in the cache or not.
    """
    index_url, real_url, versions = key

    # When retrieving from memory cache, filter down to only what is needed. If the
    # cache is empty, we will attempt to read from facts, however, reading from memory
    # first allows us to not parse the contents of the lock file that may add up.
    cached = _filter_packages(self._mcache.get(real_url), versions)
    if not versions or not self._facts:
        # Without versions the result is only cached in memory.
        return cached

    if not cached:
        # Could not get from in-memory, read from lockfile facts
        cached = self._facts.get(index_url, versions)
    else:
        # We might be using something from memory that is not yet stored in facts (e.g. we processed
        # the requirements.txt for one Python version and the deps got cached, but new python
        # version means different deps, which may add extras.
        self._facts.setdefault(index_url, cached)

    return cached

def _pypi_cache_get_locked(self, pkg, digests, indexes, *, fact_url = None):
    """Return the facts of the locked hashes that are stored.

    Args:
        self: {type}`struct` The self of this implementation.
        pkg: {type}`str` The normalized package name.
        digests: {type}`list[str]` The locked `<algo>:<digest>` hashes.
        indexes: {type}`list[str]` The configured indexes. The facts of the
            first index that has a hash are used.
        fact_url: {type}`callable | None` returns the URL that keys the facts
            of an index, e.g. the resolved URL without the userinfo.

    Returns:
        {type}`dict[str, struct]` mapping each stored digest to a struct with
        `index_url`, `url` (absolute, or relative to the package page on
        `index_url` or its host origin), `filename`, and `yanked`.
    """
    if not self._facts:
        return {}

    known = self._facts.known_facts
    if known.get("fact_version") != _FACT_VERSION:
        known = {}

    found = {}
    for digest in digests:
        for index_url in indexes:
            key = _locked_fact_key(
                pkg,
                digest,
                fact_url(index_url) if fact_url else index_url,
            )
            entry = self._facts.facts.get(key) or known.get(key)
            if not entry or not types.is_string(entry):
                continue

            filename, url, yanked = _decode_locked_entry(entry)
            found[digest] = struct(
                # str: configured index URL template that serves this hash.
                index_url = index_url,
                # str: file URL, absolute or relative to the package page on
                # `index_url` or its host origin.
                url = _encode_url(url),
                # str: distribution filename.
                filename = filename,
                # str | None: yank reason if yanked, else None.
                yanked = yanked,
            )
            break

    return found

def _pypi_cache_set_locked(self, pkg, digest, dist, *, fact_url = None):
    """Store the facts of a locked hash.

    Args:
        self: {type}`struct` The self of this implementation.
        pkg: {type}`str` The normalized package name.
        digest: {type}`str` The locked `<algo>:<digest>` hash.
        dist: {type}`struct` Distribution details with `index_url` (index URL
            template), `url` (absolute, or relative to the package page on
            `index_url` or its host origin), `filename`, and `yanked`.
        fact_url: {type}`callable | None` returns the URL that keys the facts
            of an index, e.g. the resolved URL without the userinfo.
    """
    if not self._facts or _has_credentials(dist.url):
        return

    self._facts.facts["fact_version"] = _FACT_VERSION
    index_url = dist.index_url
    key = _locked_fact_key(
        pkg,
        digest,
        fact_url(index_url) if fact_url else index_url,
    )

    # The URL takes the place of the digest, which is in the key.
    self._facts.facts[key] = _encode_dist_entry(dist.url, dist)

def _pypi_cache_get_facts(self):
    if not self._facts:
        return {}

    return self._facts.facts

def _pypi_cache_is_skipped(self, pkg, digests, indexes):
    """Return whether the hashes are the unselectable wheels of a lock.

    The ids from the lockfile are used only if they were stored for the same
    platforms or for more, because a wheel that none of them selects is also
    not selected by fewer platforms. The ids that other hubs with the same
    indexes stored in this evaluation are used too.

    Args:
        self: {type}`struct` The self of this implementation.
        pkg: {type}`str` The normalized package name.
        digests: {type}`list[str]` the `<algo>:<digest>` hashes.
        indexes: {type}`list[str]` the URLs that key the facts of the
            indexes of the package. Another index can yank a wheel.

    Returns:
        {type}`bool` whether a lock stored exactly these hashes as skipped.
    """
    if not self._facts or not self._wheel_filter or not digests:
        return False

    key = _skipped_fact_key(pkg, indexes)
    values = [self._facts.facts.get(key)]
    known = self._facts.known_facts
    stored_filter = known.get("wheel_filter")
    if (
        known.get("fact_version") == _FACT_VERSION and
        types.is_list(stored_filter) and
        all([k in stored_filter for k in self._wheel_filter.key])
    ):
        values.append(known.get(key))

    set_id = _skipped_set_id(digests)
    for value in values:
        # Defensive: the facts come from a user-editable lockfile.
        if types.is_list(value) and set_id in value:
            return True

    return False

def _pypi_cache_set_skipped(self, pkg, digests, indexes):
    """Store the locked hashes of a package that no platform can select.

    Only an id of the set of hashes is stored. The ids of the other hubs in
    this evaluation are kept, but not the ones from the lockfile, so that the
    sets that no lock requests any more are dropped.

    Args:
        self: {type}`struct` The self of this implementation.
        pkg: {type}`str` The normalized package name.
        digests: {type}`list[str]` the `<algo>:<digest>` hashes.
        indexes: {type}`list[str]` the URLs that key the facts of the
            indexes of the package.
    """
    if not self._facts or not digests:
        return

    key = _skipped_fact_key(pkg, indexes)
    merged = {i: True for i in self._facts.facts.get(key, [])}
    merged[_skipped_set_id(digests)] = True

    self._facts.facts["fact_version"] = _FACT_VERSION
    self._facts.facts["wheel_filter"] = self._wheel_filter.key
    self._facts.facts[key] = sorted(merged.keys())

def _skipped_set_id(digests):
    """Return an id of a set of hashes that does not depend on their order.

    It is the XOR of the hex digests. They are cryptographic hashes, so two
    different sets of them get the same id only by chance.

    Args:
        digests: {type}`list[str]` the `<algo>:<digest>` hashes.

    Returns:
        {type}`str` the id in hex.
    """
    set_id = 0
    for digest in {d: True for d in digests}:
        hexdigest = digest.rpartition(":")[2]
        if hexdigest and not hexdigest.lstrip("0123456789abcdefABCDEF"):
            set_id ^= int(hexdigest, 16)
        else:
            # Defensive: a hash that is not hex, from a user-editable lock.
            set_id ^= hash(digest)
    return "%x" % set_id

def _wheel_filter(wheel_platforms):
    """Return the filter for the locked wheels to store.

    The `key` identifies the platforms, so that the skipped wheels that were
    stored for other platforms are not used. It has only the major and minor
    Python version, because the wheel tags do not depend on the patch version.

    Args:
        wheel_platforms: {type}`list[struct] | None` see {obj}`pypi_cache`.

    Returns:
        {type}`struct | None` the filter or `None` to store all wheels.
    """
    if not wheel_platforms:
        return None

    platforms = {}
    for p in wheel_platforms:
        key = "|".join([
            p.env["implementation_name"],
            ".".join(p.env["python_full_version"].split(".")[:2]),
            ",".join(p.whl_abi_tags),
            ",".join(p.whl_platform_tags),
        ])
        platforms[key] = p

    return struct(
        key = sorted(platforms.keys()),
        platforms = platforms.values(),
        # The `_is_selectable` results by the wheel tags, which many wheels
        # share.
        selectable_by_tags = {},
    )

def _is_selectable(wheel_filter, filename):
    """Return whether a configured platform can select the distribution.

    Args:
        wheel_filter: {type}`struct | None` see {obj}`_wheel_filter`.
        filename: {type}`str` the filename of the distribution.

    Returns:
        {type}`bool` `True` for sdists, for all files without a filter and
        for the wheels that one of the platforms can select.
    """
    if wheel_filter == None or not filename.endswith(".whl"):
        return True

    parsed = parse_whl_name(filename)
    tags = "-".join([parsed.python_tag, parsed.abi_tag, parsed.platform_tag])
    if tags not in wheel_filter.selectable_by_tags:
        wheel_filter.selectable_by_tags[tags] = _is_selectable_by_any(
            wheel_filter.platforms,
            struct(filename = filename),
        )
    return wheel_filter.selectable_by_tags[tags]

def _is_selectable_by_any(platforms, dist):
    for p in platforms:
        if select_whl(
            whls = [dist],
            python_version = p.env["python_full_version"],
            implementation_name = p.env["implementation_name"],
            whl_abi_tags = p.whl_abi_tags,
            whl_platform_tags = p.whl_platform_tags,
            logger = _NOOP_LOGGER,
        ):
            return True

    return False

def memory_cache(cache = None):
    """SimpleAPI cache for making fewer calls.

    We are using the `real_url` as the key in the cache functions on purpose in order to get the
    best possible cache hits.

    Args:
        cache: the storage to store things in memory.

    Returns:
        struct with 2 methods, `get` and `setdefault`.
    """
    if cache == None:
        cache = {}

    return struct(
        get = lambda real_url: cache.get(real_url),
        setdefault = lambda real_url, value: cache.setdefault(real_url, value),
    )

def _filter_packages(dists, requested_versions):
    if dists == None or not requested_versions:
        return dists

    if type(dists) == "dict":
        # The packages that are not on the index map to `""`.
        return {pkg: dists.get(pkg, "") for pkg in requested_versions}

    hashes_by_version = {}
    whls = {}
    sdists = {}

    for digest, d in dists.sdists.items():
        if d.version not in requested_versions:
            continue

        sdists[digest] = d
        hashes_by_version.setdefault(d.version, []).append(digest)

    for digest, d in dists.whls.items():
        if d.version not in requested_versions:
            continue

        whls[digest] = d
        hashes_by_version.setdefault(d.version, []).append(digest)

    if not whls and not sdists:
        # TODO @aignas 2026-03-08: add logging
        #print("WARN: no dists matched for versions {}".format(requested_versions))
        return None

    return struct(
        whls = whls,
        sdists = sdists,
        hashes_by_version = {
            k: sorted(v)
            for k, v in hashes_by_version.items()
        },
    )

def facts_cache(known_facts, facts_version = _FACT_VERSION):
    """The facts cache.

    Here we have a way to store things as facts and the main thing to keep in mind is that we should
    not use the real_url in case it contains credentials in it (e.g. is of form `https://<username>:<password>@<host>`).

    Args:
        known_facts: An opaque object coming from {obj}`module_ctx.facts`.
        facts_version: {type}`str` the version of the facts schema, used for short-circuiting.

    Returns:
        A struct that has:
            * `get` method for getting values from the facts cache.
            * `setdefault` method for setting values in the cache.
            * `facts` attribute that should be passed to the {obj}`module_ctx.extension_metadata` to persist facts.
    """
    if known_facts == None:
        return None

    facts = {}

    return struct(
        get = lambda index_url, versions: _get_from_facts(
            facts,
            known_facts,
            index_url,
            versions,
            facts_version,
        ),
        setdefault = lambda url, value: _store_facts(facts, facts_version, url, value),
        known_facts = known_facts,
        facts = facts,
    )

def _has_credentials(url):
    """Whether the URL has user info, which must not be in the lock file.

    The files may only be downloadable with it, so their facts are not stored
    and the index is read again by the next evaluation.
    """
    return urllib.redact_userinfo(url) != url

def _encode_url(url):
    """Encode the `$`, because the URLs in the lock file are not templates.

    The URLs of the simple API pages are encoded by `parse_simpleapi_html`.
    """
    return url.replace("$", "%24")

def _get_from_facts(facts, known_facts, index_url, requested_versions, facts_version):
    if known_facts.get("fact_version") != facts_version:
        # cannot trust known facts, different version that we know how to parse
        return None

    if type(requested_versions) == "dict":
        result = {}
        for pkg in requested_versions.keys():
            url = known_facts.get(_index_fact_key(pkg, index_url))
            if url == None:
                # If the results are incomplete, return None, so that we can
                # fetch sources from the internet again.
                return None
            result[pkg] = url

        # Only persist the accessed (requested) packages. Packages that
        # exist in known_facts but are not in requested_versions (e.g.
        # removed from all requirements files) are dropped from the
        # computed facts so they get cleaned up from the lockfile.
        return _store_facts(facts, facts_version, index_url, result)

    fact_key = _dist_fact_key(index_url)
    known_sources = {}
    retrieved_versions = {}
    used_entries = {}

    for url, entry in known_facts.get(fact_key, {}).items():
        if type(entry) != "string":
            # Defensive: `fact_version` guards against older schemas, but the
            # facts come from a user-editable lockfile (e.g. a botched merge),
            # so skip anything that is not an encoded entry instead of failing.
            continue

        filename, digest, yanked = _decode_dist_entry(entry, url)

        version = version_from_filename(filename)
        if version not in requested_versions:
            continue

        retrieved_versions[version] = True
        used_entries[url] = entry

        if filename.endswith(".whl"):
            dists = known_sources.setdefault("whls", {})
        else:
            dists = known_sources.setdefault("sdists", {})

        # NOTE: an empty digest is kept so that the result matches the
        # output of `parse_simpleapi_html` for indexes that do not advertise
        # any hashes.
        known_sources.setdefault("hashes_by_version", {}).setdefault(version, []).append(digest)

        dists.setdefault(digest, struct(
            digest = digest,
            filename = filename,
            version = version,
            metadata_url = "",
            metadata_sha256 = "",
            url = _encode_url(url),
            yanked = yanked,
        ))

    if not known_sources:
        # We found nothing in facts
        return None

    if len(requested_versions) != len(retrieved_versions):
        # If the results are incomplete, then return None, so that we can fetch sources from the
        # internet again.
        return None

    # Persist these facts for the next run because we have used them. The raw
    # entries are copied as-is instead of re-encoding the decoded structs, so
    # that a no-op run leaves the lockfile unchanged.
    facts["fact_version"] = facts_version
    facts.setdefault(fact_key, {}).update(used_entries)

    return struct(
        whls = known_sources.get("whls", {}),
        sdists = known_sources.get("sdists", {}),
        hashes_by_version = {
            k: sorted(v)
            for k, v in known_sources.get("hashes_by_version", {}).items()
        },
    )

def _store_facts(facts, fact_version, index_url, value):
    """Store values as facts in the lock file.

    The main idea is to ensure that the lock file is small and it is only
    storing what we would need to fetch from the internet. Any derivative
    information we can get from this that can be achieved using pure Starlark
    functions should be done in Starlark.

    All keys are top-level so that Bazel's lockfile merge driver can merge
    concurrent changes to different packages cleanly. The schema is:

    ```
    facts: {
      "fact_version": "<_FACT_VERSION>",

      # From the index page, e.g. `foo@https://pypi.org/simple/`, or `""`
      # if the package is not on the index.
      "<pkg_normalized>@<index_url>": "<package page URL>",

      # From the package page, e.g. `foo@https://pypi.org/simple`
      "<distribution>@<root_url>": {
        "<dist url>": "<encoded entry>",  # see `_encode_dist_entry`
      },

      # For requirements with hashes, stored by `_pypi_cache_set_locked`,
      # e.g. `foo@sha256:deadbeef@https://pypi.org/simple`. `<url>` may be
      # relative to the package page on `<index_url>` or its host origin.
      "<distribution>@<digest>@<index_url>": "<url>[|<filename>[|<yanked>]]",

      # The ids of the sets of locked wheels that no `wheel_filter` platform
      # can select, for the indexes of the package in order, see
      # `_pypi_cache_set_skipped`.
      "<distribution>@unselectable@<index_url>[,<index_url>...]": ["<set id>"],
      "wheel_filter": ["<impl>|<major.minor>|<abi tags>|<platform tags>"],
    }
    ```

    Adding a new field to the encoded entry requires bumping `_FACT_VERSION`.
    """
    if not value:
        return value

    if type(value) == "dict":
        urls = value.values()
    else:
        urls = [d.url for d in value.sdists.values() + value.whls.values()]
    if any([_has_credentials(url) for url in urls]):
        return value

    facts["fact_version"] = fact_version

    if type(value) == "dict":
        for pkg, url in value.items():
            facts[_index_fact_key(pkg, index_url)] = url
        return value

    fact_key = _dist_fact_key(index_url)
    entries = facts.setdefault(fact_key, {})

    # NOTE: iterate separately instead of `sdists | whls`, because both are
    # keyed by digest and hashless sdists and wheels would collide on `""`.
    for dists in (value.sdists, value.whls):
        for digest, d in dists.items():
            entries[d.url] = _encode_dist_entry(digest, d)

    return value

def _index_fact_key(pkg, index_url):
    """Return the fact key for a package found on an index page.

    The key is `<pkg_normalized>@<index_url>`, so that the lockfile entries
    are grouped by the package name.

    The `index_url` always ends with `/` (see `simpleapi_download`), whereas
    the `root_url` in {obj}`_dist_fact_key` never does. This is what keeps
    the two kinds of keys from colliding for the same package and index.

    Args:
        pkg: {type}`str` The normalized package name.
        index_url: {type}`str` The URL of the index page, e.g.
            `https://pypi.org/simple/`.

    Returns:
        {type}`str` The fact key, e.g. `foo@https://pypi.org/simple/`.
    """
    return pkg + "@" + index_url

def _dist_fact_key(index_url):
    """Return the fact key for the distributions of a package index page.

    The key is `<distribution>@<root_url>`, so that the lockfile entries are
    grouped by the package name. The `root_url` never ends with `/`, which
    keeps it distinct from the {obj}`_index_fact_key` for the same package.

    Args:
        index_url: {type}`str` The URL of the package page in the index, e.g.
            `https://pypi.org/simple/foo/`.

    Returns:
        {type}`str` The fact key, e.g. `foo@https://pypi.org/simple`.
    """
    root_url, _, distribution = index_url.rstrip("/").rpartition("/")
    return distribution + "@" + root_url.rstrip("/")

def _encode_dist_entry(value, dist):
    """Encode a distribution into a compact string.

    The format is `<value>[|<filename>[|<yanked>]]`, where `<value>` is
    `<digest>` for unlocked package-page facts and `<url>` for locked hash
    facts. Only `<value>` is stored if the filename can be derived from the URL
    and the distribution is not yanked, which is the common case. Otherwise the
    optional fields are appended in a fixed order so reading the value back is
    unambiguous:

    * `<value>` - the filename is the URL basename and it is not yanked.
    * `<value>|<filename>` - the filename differs from the URL basename.
    * `<value>||<yanked>` - the filename is the URL basename and it is yanked.
    * `<value>|<filename>|<yanked>` - both differ.

    The yank reason is the last field, so it may itself contain `|`. An empty
    yank reason is still distinct from not being yanked.

    Args:
        value: {type}`str` The leading value (`<algo>:<digest>` for unlocked
            package-page facts or the distribution URL for locked hash facts).
        dist: {type}`struct` The distribution struct to encode.

    Returns:
        {type}`str` The compact representation of the distribution.
    """
    _, _, default_filename = dist.url.rpartition("/")
    has_diff = dist.filename != default_filename
    is_yanked = dist.yanked != None

    if is_yanked:
        return "|".join([value, dist.filename if has_diff else "", dist.yanked])
    elif has_diff:
        return value + "|" + dist.filename
    else:
        return value

def _split_dist_entry(entry):
    """Split a compact distribution entry into its raw fields.

    Args:
        entry: {type}`str` The compact representation created by
            `_encode_dist_entry`.

    Returns:
        A tuple of `(value, filename, yanked)` where `filename` is `""` when
        omitted and `yanked` is `None` when not yanked.
    """
    parts = entry.split("|", 2)
    value = parts[0]
    filename = parts[1] if len(parts) > 1 else ""
    yanked = parts[2] if len(parts) > 2 else None
    return value, filename, yanked

def _decode_dist_entry(entry, url):
    """Decode an unlocked package-page distribution entry.

    Args:
        entry: {type}`str` The compact representation created by
            `_encode_dist_entry` with a leading digest.
        url: {type}`str` The distribution URL, used to derive the default
            filename.

    Returns:
        A tuple of `(filename, digest, yanked)`.
    """
    digest, filename, yanked = _split_dist_entry(entry)
    if not filename:
        _, _, filename = url.rpartition("/")

    return filename, digest, yanked

def _decode_locked_entry(entry):
    """Decode a locked-hash distribution entry.

    Args:
        entry: {type}`str` The compact representation created by
            `_encode_dist_entry` with a leading distribution URL.

    Returns:
        A tuple of `(filename, url, yanked)`.
    """
    url, filename, yanked = _split_dist_entry(entry)
    if not filename:
        _, _, filename = url.rpartition("/")

    return filename, url, yanked

def _locked_fact_key(pkg, digest, index_url):
    """Return the fact key for a locked hash on an index.

    Args:
        pkg: {type}`str` The normalized package name.
        digest: {type}`str` The locked `<algo>:<digest>` hash.
        index_url: {type}`str` The configured index URL template.

    Returns:
        {type}`str` The fact key `<pkg>@<digest>@<index_url>`.
    """
    return "{}@{}@{}".format(pkg, digest, index_url)

def _skipped_fact_key(pkg, indexes):
    """Return the fact key for the locked wheels of a package that are not stored.

    Args:
        pkg: {type}`str` The normalized package name.
        indexes: {type}`list[str]` The URLs that key the facts of the indexes.

    Returns:
        {type}`str` The fact key `<pkg>@unselectable@<index_url>[,<index_url>...]`.
    """
    return "{}@unselectable@{}".format(pkg, ",".join(indexes))
