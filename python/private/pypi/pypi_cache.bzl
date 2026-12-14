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
#      `<distribution>==<version>@<digest>@<index_url>` and map to
#      `[<url>[, <filename>[, <yanked>]]]`. The locked wheels
#      that no configured platform can select are listed under
#      `<distribution>==<version>` for the `wheel_filter` platforms. The
#      packages that are not on an index map to `""` in the index URL facts.
_FACT_VERSION = "v4"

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
        get_locked = lambda pkg, version, digest, indexes: (
            _pypi_cache_get_locked(self, pkg, version, digest, indexes)
        ),
        set_locked = lambda pkg, version, digest, dist: _pypi_cache_set_locked(
            self,
            pkg,
            version,
            digest,
            dist,
        ),
        is_selectable = lambda filename: _is_selectable(
            self._wheel_filter,
            filename,
        ),
        get_skipped = lambda pkg, version: _pypi_cache_get_skipped(
            self,
            pkg,
            version,
        ),
        set_skipped = lambda pkg, version, digests: _pypi_cache_set_skipped(
            self,
            pkg,
            version,
            digests,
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

    if types.is_dict(parsed_result):
        self._facts.setdefault(
            index_url,
            _index_entries(parsed_result, versions),
        )
        return _found_packages(parsed_result, versions)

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
    if types.is_dict(versions):
        return _pypi_cache_get_index(self, index_url, real_url, versions)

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

def _pypi_cache_get_index(self, index_url, real_url, packages):
    """Return the requested packages that are on an index root page.

    The packages that are not on the index are stored as facts too, so that
    the next evaluation does not read the root page of an index that has only
    some of the packages.

    Args:
        self: {type}`struct` The self of this implementation.
        index_url: {type}`str` The index root page URL as configured.
        real_url: {type}`str` The index root page URL with the environment
            variables substituted.
        packages: {type}`dict[str, None]` The requested packages.

    Returns:
        {type}`dict[str, str] | None` the package page URL of each requested
        package on the index, or `None` if the root page has to be read.
    """
    page = self._mcache.get(real_url)
    if page != None:
        if self._facts:
            self._facts.setdefault(index_url, _index_entries(page, packages))
        return _found_packages(page, packages)

    if not self._facts:
        return None

    return self._facts.get(index_url, packages)

def _index_entries(page, packages):
    """Return the index URL facts of the requested packages.

    Args:
        page: {type}`dict[str, str]` The parsed index root page.
        packages: {type}`dict[str, None]` The requested packages.

    Returns:
        {type}`dict[str, str]` the package page URL of each requested
        package, or `""` if the package is not on the index.
    """
    return {pkg: page.get(pkg, "") for pkg in packages}

def _found_packages(page, packages):
    return {pkg: page[pkg] for pkg in packages if page.get(pkg)}

def _pypi_cache_get_locked(self, pkg, version, digest, indexes):
    """Return the distribution that serves a locked hash from the facts.

    The facts are stored per index, so that the hubs that use different
    indexes do not overwrite each other's facts.

    Args:
        self: {type}`struct` The self of this implementation.
        pkg: {type}`str` The normalized package name.
        version: {type}`str` The locked version.
        digest: {type}`str` The locked `<algo>:<digest>` hash.
        indexes: {type}`list[str]` The configured indexes, in the declared
            order. The facts of the first index that has the hash are used.

    Returns:
        {type}`struct | None` with `index_url`, `url`, `filename` and `yanked`
        or `None` if the hash is not in the facts.
    """
    if not self._facts:
        return None

    for index_url in indexes:
        entry = self._facts.get_entry(
            _locked_fact_key(pkg, version, digest, index_url),
        )
        if not _is_locked_entry(entry):
            # Not stored for this index. Defensive: the facts come from a
            # user-editable lockfile, so a malformed value counts as absent.
            continue

        return _decode_locked_entry(index_url, entry)

    return None

def _pypi_cache_set_locked(self, pkg, version, digest, dist):
    """Store the distribution that serves a locked hash as a fact.

    Args:
        self: {type}`struct` The self of this implementation.
        pkg: {type}`str` The normalized package name.
        version: {type}`str` The locked version.
        digest: {type}`str` The locked `<algo>:<digest>` hash.
        dist: {type}`struct` with `index_url`, `url`, `filename` and
            `yanked`, see {obj}`_pypi_cache_get_locked`.
    """
    if not self._facts:
        return

    self._facts.set_entry(
        _locked_fact_key(pkg, version, digest, dist.index_url),
        _encode_locked_entry(dist),
    )

def _pypi_cache_get_skipped(self, pkg, version):
    """Return the locked wheels that no configured platform can select.

    The hashes stored in this evaluation are merged with the ones from the
    lockfile, because several hubs may lock different wheels of the same
    version.

    Args:
        self: {type}`struct` The self of this implementation.
        pkg: {type}`str` The normalized package name.
        version: {type}`str` The locked version.

    Returns:
        {type}`list[str]` the `<algo>:<digest>` hashes. The list from the
        lockfile is used only if it was stored for the same platforms.
    """
    if not self._facts or not self._wheel_filter:
        return []

    key = _skipped_fact_key(pkg, version)
    values = [self._facts.facts.get(key)]
    if self._facts.known_facts.get("wheel_filter") == self._wheel_filter.key:
        values.append(self._facts.get_known(key))

    digests = {}
    for value in values:
        if not types.is_list(value):
            # Defensive: the facts come from a user-editable lockfile.
            continue
        for digest in value:
            digests[digest] = True

    return digests.keys()

def _pypi_cache_set_skipped(self, pkg, version, digests):
    """Store the locked wheels that no configured platform can select.

    The hashes are merged with the ones that other hubs stored for the same
    version in this evaluation. The hashes from the lockfile are not, so that
    the hashes that no lock requests any more are dropped.

    Args:
        self: {type}`struct` The self of this implementation.
        pkg: {type}`str` The normalized package name.
        version: {type}`str` The locked version.
        digests: {type}`list[str]` the `<algo>:<digest>` hashes.
    """
    if not self._facts or not digests:
        return

    key = _skipped_fact_key(pkg, version)
    merged = {d: True for d in self._facts.facts.get(key, [])}
    for digest in digests:
        merged[digest] = True

    self._facts.facts["wheel_filter"] = self._wheel_filter.key
    self._facts.set_entry(key, sorted(merged.keys()))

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
        # `_is_selectable` results by the wheel tags, which many wheels share.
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

def _pypi_cache_get_facts(self):
    if not self._facts:
        return {}

    return self._facts.facts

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
            * `get_entry` method for getting a single fact by its key.
            * `set_entry` method for setting a single fact by its key.
            * `get_known` method for getting a single fact from the lockfile.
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
        get_entry = lambda key: _get_entry(
            facts,
            known_facts,
            key,
            facts_version,
        ),
        set_entry = lambda key, value: _set_entry(
            facts,
            key,
            value,
            facts_version,
        ),
        get_known = lambda key: _get_entry({}, known_facts, key, facts_version),
        known_facts = known_facts,
        facts = facts,
    )

def _get_entry(facts, known_facts, key, facts_version):
    """Return a fact from this evaluation or from the lockfile.

    Args:
        facts: {type}`dict` The facts of this evaluation.
        known_facts: The facts from the lockfile.
        key: {type}`str` The fact key.
        facts_version: {type}`str` The version of the facts schema.

    Returns:
        The fact value or `None`.
    """
    if key in facts:
        return facts[key]

    if known_facts.get("fact_version") != facts_version:
        # cannot trust known facts, different version that we know how to parse
        return None

    return known_facts.get(key)

def _set_entry(facts, key, value, facts_version):
    facts["fact_version"] = facts_version
    facts[key] = value

def _get_from_facts(facts, known_facts, index_url, requested_versions, facts_version):
    if known_facts.get("fact_version") != facts_version:
        # cannot trust known facts, different version that we know how to parse
        return None

    if type(requested_versions) == "dict":
        result = {}
        for pkg in requested_versions.keys():
            url = known_facts.get(_index_fact_key(pkg, index_url))
            if not types.is_string(url):
                # If the results are incomplete, return None, so that we can
                # fetch sources from the internet again.
                return None
            result[pkg] = url

        # Only persist the accessed (requested) packages. Packages that
        # exist in known_facts but are not in requested_versions (e.g.
        # removed from all requirements files) are dropped from the
        # computed facts so they get cleaned up from the lockfile.
        _store_facts(facts, facts_version, index_url, result)

        # The packages that are not on the index map to `""`.
        return _found_packages(result, requested_versions)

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
            url = url,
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

      # For requirements with hashes, e.g.
      # `foo==1.0@sha256:deadbeef@https://pypi.org/simple`, see
      # `_encode_locked_entry`
      "<distribution>==<version>@<digest>@<index_url>": ["<url>"],

      # The locked wheels that no `wheel_filter` platform can select.
      "<distribution>==<version>": ["<digest>"],
      "wheel_filter": ["<impl>|<major.minor>|<abi tags>|<platform tags>"],
    }
    ```

    The facts for requirements with hashes are stored by
    {obj}`_pypi_cache_set_locked` instead of this function.

    Adding a new field to the encoded entry requires bumping `_FACT_VERSION`.
    """
    if not value:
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

def _encode_dist_entry(digest, dist):
    """Encode a distribution into a compact string.

    The format is `<digest>[|<filename>[|<yanked>]]`. Only the digest is
    stored if the filename can be derived from the URL and the distribution
    is not yanked, which is the common case. Otherwise the optional fields are
    appended in a fixed order so that reading the value back is unambiguous:

    * `<digest>` - the filename is the URL basename and it is not yanked.
    * `<digest>|<filename>` - the filename differs from the URL basename.
    * `<digest>||<yanked>` - the filename is the URL basename and it is yanked.
    * `<digest>|<filename>|<yanked>` - both differ.

    The yank reason is the last field, so it may itself contain `|`. An empty
    yank reason is still distinct from not being yanked.

    Args:
        digest: {type}`str` The canonical `<algo>:<digest>` value.
        dist: {type}`struct` The distribution struct to encode.

    Returns:
        {type}`str` The compact representation of the distribution.
    """
    _, _, default_filename = dist.url.rpartition("/")
    has_diff = dist.filename != default_filename
    is_yanked = dist.yanked != None

    if is_yanked:
        return "|".join([digest, dist.filename if has_diff else "", dist.yanked])
    elif has_diff:
        return digest + "|" + dist.filename
    else:
        return digest

def _decode_dist_entry(entry, url):
    """Decode a distribution from its compact string representation.

    Args:
        entry: {type}`str` The compact representation created by
            `_encode_dist_entry`.
        url: {type}`str` The distribution URL, used to derive the default
            filename.

    Returns:
        A tuple of `(filename, digest, yanked)`.
    """
    parts = entry.split("|", 2)
    digest = parts[0]
    filename = parts[1] if len(parts) > 1 else ""
    yanked = parts[2] if len(parts) > 2 else None

    if not filename:
        _, _, filename = url.rpartition("/")

    return filename, digest, yanked

def _locked_fact_key(pkg, version, digest, index_url):
    """Return the fact key for a locked hash served by an index.

    The key is `<distribution>==<version>@<digest>@<index_url>`, so that the
    lockfile entries are grouped by the package name. The `==` keeps it
    distinct from the other keys. The index is part of the key, so that the
    hubs that serve the same hash from different indexes keep their own
    entries.

    Args:
        pkg: {type}`str` The normalized package name.
        version: {type}`str` The locked version.
        digest: {type}`str` The locked `<algo>:<digest>` hash.
        index_url: {type}`str` The index that serves the hash.

    Returns:
        {type}`str` The fact key, e.g.
        `foo==1.0@sha256:deadbeef@https://pypi.org/simple`.
    """
    return "{}=={}@{}@{}".format(pkg, version, digest, index_url)

def _skipped_fact_key(pkg, version):
    """Return the fact key for the locked wheels that are not stored.

    Args:
        pkg: {type}`str` The normalized package name.
        version: {type}`str` The locked version.

    Returns:
        {type}`str` The fact key, e.g. `foo==1.0`.
    """
    return "{}=={}".format(pkg, version)

def _encode_locked_entry(dist):
    """Encode the distribution that serves a locked hash.

    The format is `[<url>[, <filename>[, <yanked>]]]`, the index is in the
    key, see {obj}`_locked_fact_key`. The filename is stored only if it is
    not the URL basename or if the distribution is yanked, in which case it
    may be empty. See {obj}`_encode_dist_entry` for the same rules. The URL
    may be relative to the package page on the index.

    Args:
        dist: {type}`struct` with `index_url`, `url`, `filename` and `yanked`.

    Returns:
        {type}`list[str]` The compact representation of the distribution.
    """
    entry = [dist.url]
    _, _, default_filename = dist.url.rpartition("/")
    filename = "" if dist.filename == default_filename else dist.filename
    if dist.yanked != None:
        entry.extend([filename, dist.yanked])
    elif filename:
        entry.append(filename)
    return entry

def _is_locked_entry(entry):
    if not types.is_list(entry) or len(entry) < 1 or len(entry) > 3:
        return False

    for value in entry:
        if not types.is_string(value):
            return False

    return True

def _decode_locked_entry(index_url, entry):
    """Decode the distribution that serves a locked hash.

    Args:
        index_url: {type}`str` The index from the fact key.
        entry: {type}`list[str]` The value created by
            {obj}`_encode_locked_entry`.

    Returns:
        {type}`struct` with `index_url`, `url`, `filename` and `yanked`.
    """
    url = entry[0]
    filename = entry[1] if len(entry) > 1 else ""
    if not filename:
        _, _, filename = url.rpartition("/")

    return struct(
        index_url = index_url,
        url = url,
        filename = filename,
        yanked = entry[2] if len(entry) > 2 else None,
    )
