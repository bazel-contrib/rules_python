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

""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private/pypi:pypi_cache.bzl", "pypi_cache")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:simpleapi_download.bzl", "simpleapi_download")  # buildifier: disable=bzl-visibility
load("//tests/support/mocks:mocks.bzl", "mocks")

_tests = []

def _unlocked(*names):
    """Request version 1.0 of each package without hashes."""
    return {name: {"1.0": []} for name in names}

def _test_simple(env):
    calls = []

    def read_simpleapi(ctx, url, versions, attr, cache, get_auth, block, parse_index):
        if parse_index:
            return struct(
                success = True,
                output = {
                    "bar": "/bar/",
                    "baz": "/baz/",
                } if "main" in url else {
                    "foo": "/foo/",
                },
            )

        _ = ctx, attr, cache, get_auth, versions  # buildifier: disable=unused-variable
        env.expect.that_bool(block).equals(False)
        calls.append(url)
        return struct(
            output = struct(
                sdists = {"deadbeef": url.strip("/").split("/")[-1]},
                whls = {"deadb33f": url.strip("/").split("/")[-1]},
                hashes_by_version = {"fizz": url.strip("/").split("/")[-1]},
            ),
            success = True,
        )

    contents = simpleapi_download(
        ctx = mocks.mctx(),
        attr = struct(
            index_url_overrides = {},
            index_url = "https://main.com",
            extra_index_urls = ["https://extra.com"],
            sources = _unlocked("bar", "baz", "foo"),
            envsubst = [],
        ),
        cache = pypi_cache(),
        parallel_download = True,
        read_simpleapi = read_simpleapi,
    )

    env.expect.that_collection(calls).contains_exactly([
        "https://extra.com/foo/",
        "https://main.com/bar/",
        "https://main.com/baz/",
    ])
    env.expect.that_dict(contents).contains_exactly({
        "bar": struct(
            index_url = "https://main.com/bar/",
            sdists = {"deadbeef": "bar"},
            hashes_by_version = {"fizz": "bar"},
            unselectable = {},
            whls = {"deadb33f": "bar"},
        ),
        "baz": struct(
            index_url = "https://main.com/baz/",
            sdists = {"deadbeef": "baz"},
            hashes_by_version = {"fizz": "baz"},
            unselectable = {},
            whls = {"deadb33f": "baz"},
        ),
        "foo": struct(
            index_url = "https://extra.com/foo/",
            sdists = {"deadbeef": "foo"},
            hashes_by_version = {"fizz": "foo"},
            unselectable = {},
            whls = {"deadb33f": "foo"},
        ),
    })

_tests.append(_test_simple)

def _test_index_order_does_not_depend_on_cache(env):
    """The first index in the declared order wins, even if a later one is cached."""

    def read_simpleapi(url, parse_index, **kwargs):
        _ = kwargs  # buildifier: disable=unused-variable
        if parse_index:
            result = struct(success = True, output = {"foo": "/foo/"})

            # The default index is a cache hit and the extra index is a download
            return result if "main" in url else struct(wait = lambda: result)

        return struct(
            output = struct(sdists = {}, whls = {}, hashes_by_version = {}),
            success = True,
        )

    contents = simpleapi_download(
        ctx = mocks.mctx(),
        attr = struct(
            index_url_overrides = {},
            index_url = "https://main.com",
            extra_index_urls = ["https://extra.com"],
            sources = _unlocked("foo"),
            envsubst = [],
        ),
        cache = pypi_cache(),
        parallel_download = True,
        read_simpleapi = read_simpleapi,
    )

    env.expect.that_str(
        contents["foo"].index_url,
    ).equals("https://extra.com/foo/")

_tests.append(_test_index_order_does_not_depend_on_cache)

def _test_index_overrides(env):
    calls = []
    fails = []

    def read_simpleapi(ctx, *, url, versions, attr, cache, get_auth, block, parse_index):
        if parse_index:
            return struct(
                success = True,
                output = {
                    # normalized
                    "ba_z": "/ba-z/",
                    "bar": "/bar/",
                    "foo": "/foo-should-fail/",
                } if "main" in url else {
                    "foo": "/foo/",
                },
            )

        _ = ctx, attr, cache, get_auth, versions  # buildifier: disable=unused-variable
        env.expect.that_bool(block).equals(False)
        calls.append(url)
        return struct(
            output = struct(
                sdists = {"deadbeef": url.strip("/").split("/")[-1]},
                whls = {"deadb33f": url.strip("/").split("/")[-1]},
                hashes_by_version = {"fizz": url.strip("/").split("/")[-1]},
            ),
            success = True,
        )

    contents = simpleapi_download(
        ctx = mocks.mctx(),
        attr = struct(
            index_url_overrides = {
                "foo": "https://extra.com",
            },
            index_url = "https://main.com",
            extra_index_urls = [],
            sources = _unlocked("ba_z", "bar", "foo"),
            envsubst = [],
        ),
        cache = pypi_cache(),
        parallel_download = True,
        read_simpleapi = read_simpleapi,
        _fail = fails.append,
    )

    env.expect.that_collection(fails).contains_exactly([])
    env.expect.that_collection(calls).contains_exactly([
        "https://main.com/bar/",
        "https://main.com/ba-z/",
        "https://extra.com/foo/",
    ])
    env.expect.that_dict(contents).contains_exactly({
        "ba_z": struct(
            index_url = "https://main.com/ba-z/",
            sdists = {"deadbeef": "ba-z"},
            hashes_by_version = {"fizz": "ba-z"},
            unselectable = {},
            whls = {"deadb33f": "ba-z"},
        ),
        "bar": struct(
            index_url = "https://main.com/bar/",
            sdists = {"deadbeef": "bar"},
            hashes_by_version = {"fizz": "bar"},
            unselectable = {},
            whls = {"deadb33f": "bar"},
        ),
        "foo": struct(
            index_url = "https://extra.com/foo/",
            sdists = {"deadbeef": "foo"},
            hashes_by_version = {"fizz": "foo"},
            unselectable = {},
            whls = {"deadb33f": "foo"},
        ),
    })

_tests.append(_test_index_overrides)

def _test_download_url(env):
    downloads = {}
    reads = [
        "",
        "",
        "",
    ]

    def download(url, output, **kwargs):
        _ = kwargs  # buildifier: disable=unused-variable
        downloads[url[0]] = output
        return struct(success = True)

    simpleapi_download(
        ctx = struct(
            getenv = {}.get,
            download = download,
            report_progress = lambda _: None,
            # We will first add a download to the list, so this is a poor man's `next(foo)`
            # implementation
            read = lambda i: reads[len(downloads) - 1],
            path = lambda i: "path/for/" + i,
        ),
        attr = struct(
            index_url_overrides = {},
            index_url = "https://example.com/main/simple/",
            extra_index_urls = [],
            sources = _unlocked("bar", "baz", "foo"),
            envsubst = [],
        ),
        cache = pypi_cache(),
        parallel_download = False,
        get_auth = lambda ctx, urls, ctx_attr: struct(),
    )

    env.expect.that_dict(downloads).contains_exactly({
        "https://example.com/main/simple/bar/": "path/for/https___example_com_main_simple_bar.html",
        "https://example.com/main/simple/baz/": "path/for/https___example_com_main_simple_baz.html",
        "https://example.com/main/simple/foo/": "path/for/https___example_com_main_simple_foo.html",
    })

_tests.append(_test_download_url)

def _test_download_url_parallel(env):
    downloads = {}
    reads = [
        # The first read is the index which seeds the downloads later
        """
        <a href="/main/simple/bar/">bar</a>
        <a href="/main/simple/baz/">baz</a>
        <a href="/main/simple/foo/">foo</a>
        """,
        "",
        "",
        "",
        "",
    ]

    def download(url, output, **kwargs):
        _ = kwargs  # buildifier: disable=unused-variable
        downloads[url[0]] = output
        return struct(wait = lambda: struct(success = True))

    simpleapi_download(
        ctx = struct(
            getenv = {}.get,
            download = download,
            report_progress = lambda _: None,
            # We will first add a download to the list, so this is a poor man's `next(foo)`
            # implementation. We use 2 because we will enqueue 2 downloads in parallel.
            read = lambda i: reads[len(downloads) - 2],
            path = lambda i: "path/for/" + i,
        ),
        attr = struct(
            index_url_overrides = {},
            index_url = "https://example.com/default/simple/",
            extra_index_urls = ["https://example.com/extra/simple/"],
            sources = _unlocked("bar", "baz", "foo"),
            envsubst = [],
        ),
        cache = pypi_cache(),
        parallel_download = True,
        get_auth = lambda ctx, urls, ctx_attr: struct(),
    )

    env.expect.that_dict(downloads).contains_exactly({
        "https://example.com/default/simple/": "path/for/https___example_com_default_simple.html",
        "https://example.com/extra/simple/": "path/for/https___example_com_extra_simple.html",
        "https://example.com/extra/simple/bar/": "path/for/https___example_com_extra_simple_bar.html",
        "https://example.com/extra/simple/baz/": "path/for/https___example_com_extra_simple_baz.html",
        "https://example.com/extra/simple/foo/": "path/for/https___example_com_extra_simple_foo.html",
    })

_tests.append(_test_download_url_parallel)

def _test_download_url_parallel_with_overrides(env):
    downloads = {}
    reads = [
        "",
        "",
        "",
    ]

    def download(url, output, **kwargs):
        _ = kwargs  # buildifier: disable=unused-variable
        downloads[url[0]] = output
        return struct(wait = lambda: struct(success = True))

    simpleapi_download(
        ctx = struct(
            getenv = {}.get,
            download = download,
            report_progress = lambda _: None,
            # We will first add a download to the list, so this is a poor man's `next(foo)`
            # implementation. We use 2 because we will enqueue 2 downloads in parallel.
            read = lambda i: reads[len(downloads) - 2],
            path = lambda i: "path/for/" + i,
        ),
        attr = struct(
            index_url_overrides = {
                "bar": "https://example.com/extra/simple/",
            },
            index_url = "https://example.com/default/simple/",
            extra_index_urls = [],
            sources = _unlocked("bar", "baz", "foo"),
            envsubst = [],
        ),
        cache = pypi_cache(),
        parallel_download = True,
        get_auth = lambda ctx, urls, ctx_attr: struct(),
    )

    env.expect.that_dict(downloads).contains_exactly({
        "https://example.com/default/simple/baz/": "path/for/https___example_com_default_simple_baz.html",
        "https://example.com/default/simple/foo/": "path/for/https___example_com_default_simple_foo.html",
        "https://example.com/extra/simple/bar/": "path/for/https___example_com_extra_simple_bar.html",
    })

_tests.append(_test_download_url_parallel_with_overrides)

def _test_download_envsubst_url(env):
    downloads = {}
    reads = [
        "",
        "",
        "",
    ]

    def download(url, output, **kwargs):
        _ = kwargs  # buildifier: disable=unused-variable
        downloads[url[0]] = output
        return struct(success = True)

    simpleapi_download(
        ctx = struct(
            getenv = {"INDEX_URL": "https://example.com/main/simple/"}.get,
            download = download,
            report_progress = lambda _: None,
            # We will first add a download to the list, so this is a poor man's `next(foo)`
            # implementation
            read = lambda i: reads[len(downloads) - 1],
            path = lambda i: "path/for/" + i,
        ),
        attr = struct(
            index_url_overrides = {},
            index_url = "$INDEX_URL",
            extra_index_urls = [],
            sources = _unlocked("bar", "baz", "foo"),
            envsubst = ["INDEX_URL"],
        ),
        cache = pypi_cache(),
        parallel_download = False,
        get_auth = lambda ctx, urls, ctx_attr: struct(),
    )

    env.expect.that_dict(downloads).contains_exactly({
        "https://example.com/main/simple/bar/": "path/for/~index_url~_bar.html",
        "https://example.com/main/simple/baz/": "path/for/~index_url~_baz.html",
        "https://example.com/main/simple/foo/": "path/for/~index_url~_foo.html",
    })

_tests.append(_test_download_envsubst_url)

_MAIN = "https://main.example/simple"
_EXTRA = "https://extra.example/simple"
_FOO_WHL = "sha256:" + "a" * 64
_FOO_SDIST = "sha256:" + "b" * 64
_FOO_CPU_WHL = "sha256:" + "c" * 64
_FOO_NEW_WHL = "sha256:" + "d" * 64

def _key(pkg_version, digest, index_url):
    """Return the fact key of a locked hash served by an index."""
    return "{}@{}@{}".format(pkg_version, digest, index_url)

def _root_page(*names):
    return "\n".join([
        '<a href="/simple/{0}/">{0}</a>'.format(name)
        for name in names
    ])

def _pkg_page(*files):
    links = []
    for url, digest in files:
        _, _, filename = url.rpartition("/")
        links.append('<a href="{}#{}">{}</a>'.format(
            url,
            digest.replace(":", "="),
            filename,
        ))
    return "\n".join(links)

# The extra index has `foo`, but not the locked files of `foo==1.0`, like the
# `+cpu` wheels of `torch` on the PyTorch index in #4581.
_INDEXES = {
    _EXTRA + "/": _root_page("foo"),
    _EXTRA + "/foo/": _pkg_page(
        ("../../files/foo-1.0+cpu-py3-none-any.whl", _FOO_CPU_WHL),
    ),
    _MAIN + "/": _root_page("foo"),
    _MAIN + "/foo/": _pkg_page(
        ("../../files/foo-1.0-py3-none-any.whl", _FOO_WHL),
        ("https://files.example/foo-1.0.tar.gz", _FOO_SDIST),
        ("https://files.example/foo-1.1-py3-none-any.whl", _FOO_NEW_WHL),
    ),
}

def _no_network(*args):
    fail("Unexpected download: {}".format(args[1]))

def _download_locked(
        mctx,
        sources,
        cache = None,
        index_url = _MAIN,
        extra_index_urls = None,
        envsubst = None):
    if extra_index_urls == None:
        extra_index_urls = [_EXTRA]
    return simpleapi_download(
        ctx = mctx,
        attr = struct(
            index_url_overrides = {},
            index_url = index_url,
            extra_index_urls = extra_index_urls,
            sources = sources,
            envsubst = envsubst or [],
        ),
        cache = cache or pypi_cache(mctx = mctx),
        parallel_download = False,
        get_auth = lambda ctx, urls, ctx_attr: {},
    )

def _foo_1_0(url, digest, filename):
    return struct(
        digest = digest,
        filename = filename,
        version = "1.0",
        metadata_url = "",
        metadata_sha256 = "",
        url = url,
        yanked = None,
    )

_FOO_1_0 = struct(
    index_url = _MAIN + "/foo/",
    sdists = {
        _FOO_SDIST: _foo_1_0(
            "https://files.example/foo-1.0.tar.gz",
            _FOO_SDIST,
            "foo-1.0.tar.gz",
        ),
    },
    whls = {
        _FOO_WHL: _foo_1_0(
            "../../files/foo-1.0-py3-none-any.whl",
            _FOO_WHL,
            "foo-1.0-py3-none-any.whl",
        ),
    },
    hashes_by_version = {"1.0": sorted([_FOO_SDIST, _FOO_WHL])},
    unselectable = {},
)

_FOO_1_0_FACTS = {
    "fact_version": "v4",
    _key("foo==1.0", _FOO_SDIST, _MAIN): [
        "https://files.example/foo-1.0.tar.gz",
    ],
    _key("foo==1.0", _FOO_WHL, _MAIN): ["../../files/foo-1.0-py3-none-any.whl"],
}

def _test_locked_skips_index_without_hash(env):
    """An index that has the package, but not the locked hash, is skipped."""
    mctx = mocks.mctx(facts = {}, mock_downloads = _INDEXES)
    cache = pypi_cache(mctx = mctx)

    contents = _download_locked(
        mctx,
        {"foo": {"1.0": sorted([_FOO_SDIST, _FOO_WHL])}},
        cache = cache,
    )

    env.expect.that_dict(contents).contains_exactly({"foo": _FOO_1_0})

    # Only the locked hashes are stored, not the index or package pages.
    env.expect.that_dict(cache.get_facts()).contains_exactly(_FOO_1_0_FACTS)

_tests.append(_test_locked_skips_index_without_hash)

def _test_locked_merges_indexes(env):
    """Each locked hash is taken from the first index that serves it."""
    mctx = mocks.mctx(facts = {}, mock_downloads = _INDEXES)
    cache = pypi_cache(mctx = mctx)

    contents = _download_locked(
        mctx,
        {"foo": {"1.0": sorted([_FOO_CPU_WHL, _FOO_WHL])}},
        cache = cache,
    )

    # The package page of the first index is used, the URLs of the files from
    # other indexes are absolute.
    env.expect.that_dict(contents).contains_exactly({
        "foo": struct(
            index_url = _EXTRA + "/foo/",
            sdists = {},
            whls = {
                _FOO_CPU_WHL: _foo_1_0(
                    "../../files/foo-1.0+cpu-py3-none-any.whl",
                    _FOO_CPU_WHL,
                    "foo-1.0+cpu-py3-none-any.whl",
                ),
                _FOO_WHL: _foo_1_0(
                    "https://main.example/files/foo-1.0-py3-none-any.whl",
                    _FOO_WHL,
                    "foo-1.0-py3-none-any.whl",
                ),
            },
            hashes_by_version = {"1.0": sorted([_FOO_CPU_WHL, _FOO_WHL])},
            unselectable = {},
        ),
    })
    env.expect.that_dict(cache.get_facts()).contains_exactly({
        "fact_version": "v4",
        _key("foo==1.0", _FOO_CPU_WHL, _EXTRA): [
            "../../files/foo-1.0+cpu-py3-none-any.whl",
        ],
        _key("foo==1.0", _FOO_WHL, _MAIN): [
            "../../files/foo-1.0-py3-none-any.whl",
        ],
    })

_tests.append(_test_locked_merges_indexes)

def _test_locked_reads_only_facts(env):
    """The second evaluation reads the locked hashes from the facts only.

    See https://github.com/bazel-contrib/rules_python/issues/4581.
    """
    sources = {"foo": {"1.0": sorted([_FOO_SDIST, _FOO_WHL])}}
    mctx = mocks.mctx(facts = {}, mock_downloads = _INDEXES)
    cache = pypi_cache(mctx = mctx)
    _download_locked(mctx, sources, cache = cache)
    facts = cache.get_facts()

    # Any call to an index fails the test.
    mctx = mocks.mctx(facts = facts, mock_downloads = {"*": _no_network})
    cache = pypi_cache(mctx = mctx)
    contents = _download_locked(mctx, sources, cache = cache)

    env.expect.that_dict(contents).contains_exactly({"foo": _FOO_1_0})
    env.expect.that_dict(cache.get_facts()).contains_exactly(_FOO_1_0_FACTS)

_tests.append(_test_locked_reads_only_facts)

def _test_locked_relock_refetches(env):
    """A new locked hash is fetched and the facts of the old one are dropped."""
    mctx = mocks.mctx(facts = _FOO_1_0_FACTS, mock_downloads = _INDEXES)
    cache = pypi_cache(mctx = mctx)

    contents = _download_locked(
        mctx,
        {"foo": {"1.1": [_FOO_NEW_WHL]}},
        cache = cache,
    )

    env.expect.that_dict(contents).contains_exactly({
        "foo": struct(
            index_url = _MAIN + "/foo/",
            sdists = {},
            whls = {
                _FOO_NEW_WHL: struct(
                    digest = _FOO_NEW_WHL,
                    filename = "foo-1.1-py3-none-any.whl",
                    version = "1.1",
                    metadata_url = "",
                    metadata_sha256 = "",
                    url = "https://files.example/foo-1.1-py3-none-any.whl",
                    yanked = None,
                ),
            },
            hashes_by_version = {"1.1": [_FOO_NEW_WHL]},
            unselectable = {},
        ),
    })
    env.expect.that_dict(cache.get_facts()).contains_exactly({
        "fact_version": "v4",
        _key("foo==1.1", _FOO_NEW_WHL, _MAIN): [
            "https://files.example/foo-1.1-py3-none-any.whl",
        ],
    })

_tests.append(_test_locked_relock_refetches)

def _test_locked_ignores_unconfigured_index(env):
    """The facts from an index that is no longer configured are refetched."""
    facts = dict(_FOO_1_0_FACTS)
    facts.pop(_key("foo==1.0", _FOO_WHL, _MAIN))
    facts[_key("foo==1.0", _FOO_WHL, "https://old.example/simple")] = [
        "foo.whl",
    ]
    mctx = mocks.mctx(facts = facts, mock_downloads = _INDEXES)
    cache = pypi_cache(mctx = mctx)

    contents = _download_locked(
        mctx,
        {"foo": {"1.0": sorted([_FOO_SDIST, _FOO_WHL])}},
        cache = cache,
    )

    env.expect.that_dict(contents).contains_exactly({"foo": _FOO_1_0})
    env.expect.that_dict(cache.get_facts()).contains_exactly(_FOO_1_0_FACTS)

_tests.append(_test_locked_ignores_unconfigured_index)

def _test_locked_hubs_with_different_indexes(env):
    """Hubs that serve the same hash from different indexes keep their facts."""
    mirror = "https://mirror.example/simple"
    pages = dict(_INDEXES)
    pages[mirror + "/foo/"] = _pkg_page(
        ("../../files/foo-1.0-py3-none-any.whl", _FOO_WHL),
    )
    sources = {"foo": {"1.0": [_FOO_WHL]}}

    mctx = mocks.mctx(facts = {}, mock_downloads = pages)
    cache = pypi_cache(mctx = mctx)
    for index_url in [_MAIN, mirror]:
        _download_locked(
            mctx,
            sources,
            cache = cache,
            index_url = index_url,
            extra_index_urls = [],
        )
    facts = cache.get_facts()

    env.expect.that_dict(facts).contains_exactly({
        "fact_version": "v4",
        _key("foo==1.0", _FOO_WHL, _MAIN): [
            "../../files/foo-1.0-py3-none-any.whl",
        ],
        _key("foo==1.0", _FOO_WHL, mirror): [
            "../../files/foo-1.0-py3-none-any.whl",
        ],
    })

    # Any call to an index fails the test.
    mctx = mocks.mctx(facts = facts, mock_downloads = {"*": _no_network})
    cache = pypi_cache(mctx = mctx)
    for index_url in [_MAIN, mirror]:
        _download_locked(
            mctx,
            sources,
            cache = cache,
            index_url = index_url,
            extra_index_urls = [],
        )

    env.expect.that_dict(cache.get_facts()).contains_exactly(facts)

_tests.append(_test_locked_hubs_with_different_indexes)

def _test_locked_empty_index_root(env):
    """An index root page without packages does not stop the evaluation."""
    pages = dict(_INDEXES)
    pages[_EXTRA + "/"] = ""
    mctx = mocks.mctx(facts = {}, mock_downloads = pages)

    contents = _download_locked(
        mctx,
        {"foo": {"1.0": sorted([_FOO_SDIST, _FOO_WHL])}},
    )

    env.expect.that_dict(contents).contains_exactly({"foo": _FOO_1_0})

_tests.append(_test_locked_empty_index_root)

def _test_locked_failed_supplementary_page(env):
    """A package page that fails on a later index serves no hashes.

    The hashes found on the earlier indexes are kept and the missing hash is
    not stored, so that the next evaluation retries it.
    """
    pages = dict(_INDEXES)

    # The main index lists `foo`, but its package page fails.
    pages.pop(_MAIN + "/foo/")
    mctx = mocks.mctx(facts = {}, mock_downloads = pages)
    cache = pypi_cache(mctx = mctx)

    contents = _download_locked(
        mctx,
        {"foo": {"1.0": sorted([_FOO_CPU_WHL, _FOO_WHL])}},
        cache = cache,
    )

    env.expect.that_dict(contents).contains_exactly({
        "foo": struct(
            index_url = _EXTRA + "/foo/",
            sdists = {},
            whls = {
                _FOO_CPU_WHL: _foo_1_0(
                    "../../files/foo-1.0+cpu-py3-none-any.whl",
                    _FOO_CPU_WHL,
                    "foo-1.0+cpu-py3-none-any.whl",
                ),
            },
            hashes_by_version = {"1.0": [_FOO_CPU_WHL]},
            unselectable = {},
        ),
    })
    env.expect.that_dict(cache.get_facts()).contains_exactly({
        "fact_version": "v4",
        _key("foo==1.0", _FOO_CPU_WHL, _EXTRA): [
            "../../files/foo-1.0+cpu-py3-none-any.whl",
        ],
    })

_tests.append(_test_locked_failed_supplementary_page)

def _test_locked_template_index_joins_resolved_url(env):
    """The files of a template index are joined with the resolved URL.

    The template is stored in the facts, so that the substituted values,
    e.g. credentials, are not stored.
    """
    mirror = "https://mirror.example/simple"
    pages = dict(_INDEXES)
    pages[mirror + "/"] = _root_page("foo")
    pages[mirror + "/foo/"] = _pkg_page(
        ("/files/foo-1.0-py3-none-any.whl", _FOO_WHL),
    )
    sources = {"foo": {"1.0": sorted([_FOO_CPU_WHL, _FOO_WHL])}}
    want = {
        "foo": struct(
            index_url = _EXTRA + "/foo/",
            sdists = {},
            whls = {
                _FOO_CPU_WHL: _foo_1_0(
                    "../../files/foo-1.0+cpu-py3-none-any.whl",
                    _FOO_CPU_WHL,
                    "foo-1.0+cpu-py3-none-any.whl",
                ),
                _FOO_WHL: _foo_1_0(
                    "https://mirror.example/files/foo-1.0-py3-none-any.whl",
                    _FOO_WHL,
                    "foo-1.0-py3-none-any.whl",
                ),
            },
            hashes_by_version = {"1.0": sorted([_FOO_CPU_WHL, _FOO_WHL])},
            unselectable = {},
        ),
    }

    mctx = mocks.mctx(
        facts = {},
        environ = {"MIRROR": mirror},
        mock_downloads = pages,
    )
    cache = pypi_cache(mctx = mctx)
    cold = _download_locked(
        mctx,
        sources,
        cache = cache,
        extra_index_urls = [_EXTRA, "$MIRROR"],
        envsubst = ["MIRROR"],
    )
    facts = cache.get_facts()

    env.expect.that_dict(cold).contains_exactly(want)
    env.expect.that_dict(facts).contains_exactly({
        "fact_version": "v4",
        _key("foo==1.0", _FOO_CPU_WHL, _EXTRA): [
            "../../files/foo-1.0+cpu-py3-none-any.whl",
        ],
        _key("foo==1.0", _FOO_WHL, "$MIRROR"): [
            "/files/foo-1.0-py3-none-any.whl",
        ],
    })

    # Any call to an index fails the test.
    mctx = mocks.mctx(
        facts = facts,
        environ = {"MIRROR": mirror},
        mock_downloads = {"*": _no_network},
    )
    warm = _download_locked(
        mctx,
        sources,
        extra_index_urls = [_EXTRA, "$MIRROR"],
        envsubst = ["MIRROR"],
    )

    env.expect.that_dict(warm).contains_exactly(want)

_tests.append(_test_locked_template_index_joins_resolved_url)

_BAR_WHL = "sha256:" + "e" * 64

# The locked files of `foo==1.0` are split between the indexes and `bar` is
# only on the main index.
_SPLIT_INDEXES = {
    _EXTRA + "/": _root_page("foo"),
    _EXTRA + "/foo/": _pkg_page(
        ("../../files/foo-1.0-py3-none-any.whl", _FOO_WHL),
    ),
    _MAIN + "/": _root_page("bar", "foo"),
    _MAIN + "/bar/": _pkg_page(
        ("https://files.example/bar-2.0-py3-none-any.whl", _BAR_WHL),
    ),
    _MAIN + "/foo/": _pkg_page(
        ("https://files.example/foo-1.0.tar.gz", _FOO_SDIST),
    ),
}

def _test_locked_split_across_indexes_reads_only_facts(env):
    """Locked hashes split between the indexes are read from the facts only."""
    sources = {
        "bar": {"2.0": [_BAR_WHL]},
        "foo": {"1.0": sorted([_FOO_SDIST, _FOO_WHL])},
    }
    mctx = mocks.mctx(facts = {}, mock_downloads = _SPLIT_INDEXES)
    cache = pypi_cache(mctx = mctx)
    cold = _download_locked(mctx, sources, cache = cache)
    facts = cache.get_facts()

    env.expect.that_dict(cold).contains_exactly({
        "bar": struct(
            index_url = _MAIN + "/bar/",
            sdists = {},
            whls = {
                _BAR_WHL: struct(
                    digest = _BAR_WHL,
                    filename = "bar-2.0-py3-none-any.whl",
                    version = "2.0",
                    metadata_url = "",
                    metadata_sha256 = "",
                    url = "https://files.example/bar-2.0-py3-none-any.whl",
                    yanked = None,
                ),
            },
            hashes_by_version = {"2.0": [_BAR_WHL]},
            unselectable = {},
        ),
        "foo": struct(
            index_url = _EXTRA + "/foo/",
            sdists = {
                _FOO_SDIST: _foo_1_0(
                    "https://files.example/foo-1.0.tar.gz",
                    _FOO_SDIST,
                    "foo-1.0.tar.gz",
                ),
            },
            whls = {
                _FOO_WHL: _foo_1_0(
                    "../../files/foo-1.0-py3-none-any.whl",
                    _FOO_WHL,
                    "foo-1.0-py3-none-any.whl",
                ),
            },
            hashes_by_version = {"1.0": sorted([_FOO_SDIST, _FOO_WHL])},
            unselectable = {},
        ),
    })
    env.expect.that_dict(facts).contains_exactly({
        _key("bar==2.0", _BAR_WHL, _MAIN): [
            "https://files.example/bar-2.0-py3-none-any.whl",
        ],
        "fact_version": "v4",
        _key("foo==1.0", _FOO_SDIST, _MAIN): [
            "https://files.example/foo-1.0.tar.gz",
        ],
        _key("foo==1.0", _FOO_WHL, _EXTRA): [
            "../../files/foo-1.0-py3-none-any.whl",
        ],
    })

    # Any call to an index, including the root pages, fails the test.
    mctx = mocks.mctx(facts = facts, mock_downloads = {"*": _no_network})
    cache = pypi_cache(mctx = mctx)
    warm = _download_locked(mctx, sources, cache = cache)

    env.expect.that_dict(warm).contains_exactly(cold)
    env.expect.that_dict(cache.get_facts()).contains_exactly(facts)

_tests.append(_test_locked_split_across_indexes_reads_only_facts)

def _test_unlocked_partial_extra_index_reads_only_facts(env):
    """An extra index with only some of the packages is read from the facts.

    The requirements have no hashes. See
    https://github.com/bazel-contrib/rules_python/issues/4581.
    """
    sources = {"bar": {"2.0": []}, "foo": {"1.0": []}}
    mctx = mocks.mctx(facts = {}, mock_downloads = _SPLIT_INDEXES)
    cache = pypi_cache(mctx = mctx)
    cold = _download_locked(mctx, sources, cache = cache)
    facts = cache.get_facts()

    env.expect.that_collection(sorted(cold.keys())).contains_exactly([
        "bar",
        "foo",
    ])
    env.expect.that_str(cold["bar"].index_url).equals(_MAIN + "/bar/")
    env.expect.that_str(cold["foo"].index_url).equals(_EXTRA + "/foo/")
    env.expect.that_str(facts["bar@" + _EXTRA + "/"]).equals("")

    # Any call to an index, including the root pages, fails the test.
    mctx = mocks.mctx(facts = facts, mock_downloads = {"*": _no_network})
    cache = pypi_cache(mctx = mctx)
    warm = _download_locked(mctx, sources, cache = cache)

    env.expect.that_dict(warm).contains_exactly(cold)
    env.expect.that_dict(cache.get_facts()).contains_exactly(facts)

_tests.append(_test_unlocked_partial_extra_index_reads_only_facts)

_BAZ_LINUX_WHL = "sha256:" + "1" * 64
_BAZ_WIN_WHL = "sha256:" + "2" * 64
_BAZ_SDIST = "sha256:" + "3" * 64
_BAZ_LINUX_FILENAME = "baz-1.0-cp313-cp313-manylinux_2_17_x86_64.whl"
_BAZ_WIN_FILENAME = "baz-1.0-cp313-cp313-win_amd64.whl"

# The files are on the same host as the index.
_FILTER_INDEXES = {
    _EXTRA + "/": _root_page("foo"),
    _MAIN + "/": _root_page("baz"),
    _MAIN + "/baz/": _pkg_page(
        ("https://main.example/files/" + _BAZ_LINUX_FILENAME, _BAZ_LINUX_WHL),
        ("https://main.example/files/" + _BAZ_WIN_FILENAME, _BAZ_WIN_WHL),
        ("https://main.example/simple/baz/baz-1.0.tar.gz", _BAZ_SDIST),
    ),
}

_BAZ_SOURCES = {
    "baz": {"1.0": sorted([_BAZ_LINUX_WHL, _BAZ_SDIST, _BAZ_WIN_WHL])},
}

def _platform(platform_tag):
    return struct(
        env = {
            "implementation_name": "cpython",
            "python_full_version": "3.13.1",
        },
        whl_abi_tags = ["none", "abi3", "cp313"],
        whl_platform_tags = ["any", platform_tag],
    )

_LINUX = _platform("manylinux_*_x86_64")
_WINDOWS = _platform("win_amd64")

def _baz_dist(digest, filename, url):
    return struct(
        digest = digest,
        filename = filename,
        version = "1.0",
        metadata_url = "",
        metadata_sha256 = "",
        url = url,
        yanked = None,
    )

_BAZ_LINUX = _baz_dist(
    _BAZ_LINUX_WHL,
    _BAZ_LINUX_FILENAME,
    "/files/" + _BAZ_LINUX_FILENAME,
)
_BAZ_SDIST_DIST = _baz_dist(_BAZ_SDIST, "baz-1.0.tar.gz", "baz-1.0.tar.gz")

_BAZ_LINUX_FACTS = {
    "baz==1.0": [_BAZ_WIN_WHL],
    _key("baz==1.0", _BAZ_LINUX_WHL, _MAIN): ["/files/" + _BAZ_LINUX_FILENAME],
    _key("baz==1.0", _BAZ_SDIST, _MAIN): ["baz-1.0.tar.gz"],
    "fact_version": "v4",
    "wheel_filter": ["cpython|3.13|none,abi3,cp313|any,manylinux_*_x86_64"],
}

def _recording(calls, pages):
    """Serve the pages and record the downloaded URLs."""

    def download(mctx, url, output, *_args):
        calls.append(url)
        mctx.mock_files[output._path] = pages[url]
        return struct(success = True, wait = lambda: struct(success = True))

    return {url: download for url in pages}

def _test_locked_skips_unselectable_wheels(env):
    """Only the locked wheels that a configured platform can select are stored.

    The other wheels are listed for the platforms, so that the next
    evaluation does not call the index. The URLs on the same host as the
    index are stored relative to the package page.
    """
    mctx = mocks.mctx(facts = {}, mock_downloads = _FILTER_INDEXES)
    cache = pypi_cache(mctx = mctx, wheel_platforms = [_LINUX])
    cold = _download_locked(mctx, _BAZ_SOURCES, cache = cache)

    env.expect.that_dict(cold).contains_exactly({
        "baz": struct(
            index_url = _MAIN + "/baz/",
            sdists = {_BAZ_SDIST: _BAZ_SDIST_DIST},
            whls = {_BAZ_LINUX_WHL: _BAZ_LINUX},
            hashes_by_version = {"1.0": sorted([_BAZ_LINUX_WHL, _BAZ_SDIST])},
            unselectable = {_BAZ_WIN_WHL: True},
        ),
    })
    env.expect.that_dict(cache.get_facts()).contains_exactly(_BAZ_LINUX_FACTS)

    # Any call to an index fails the test.
    mctx = mocks.mctx(
        facts = cache.get_facts(),
        mock_downloads = {"*": _no_network},
    )
    cache = pypi_cache(mctx = mctx, wheel_platforms = [_LINUX])
    warm = _download_locked(mctx, _BAZ_SOURCES, cache = cache)

    env.expect.that_dict(warm).contains_exactly(cold)
    env.expect.that_dict(cache.get_facts()).contains_exactly(_BAZ_LINUX_FACTS)

_tests.append(_test_locked_skips_unselectable_wheels)

def _test_locked_wheel_filter_change_refetches(env):
    """A new platform refetches the wheels skipped for the old platforms."""
    calls = []
    mctx = mocks.mctx(
        facts = _BAZ_LINUX_FACTS,
        mock_downloads = _recording(calls, _FILTER_INDEXES),
    )
    cache = pypi_cache(mctx = mctx, wheel_platforms = [_LINUX, _WINDOWS])
    contents = _download_locked(mctx, _BAZ_SOURCES, cache = cache)

    env.expect.that_collection(calls).contains_exactly([
        _EXTRA + "/",
        _MAIN + "/",
        _MAIN + "/baz/",
    ])
    env.expect.that_dict(contents).contains_exactly({
        "baz": struct(
            index_url = _MAIN + "/baz/",
            sdists = {_BAZ_SDIST: _BAZ_SDIST_DIST},
            whls = {
                _BAZ_LINUX_WHL: _BAZ_LINUX,
                _BAZ_WIN_WHL: _baz_dist(
                    _BAZ_WIN_WHL,
                    _BAZ_WIN_FILENAME,
                    "/files/" + _BAZ_WIN_FILENAME,
                ),
            },
            hashes_by_version = {"1.0": _BAZ_SOURCES["baz"]["1.0"]},
            unselectable = {},
        ),
    })
    env.expect.that_dict(cache.get_facts()).contains_exactly({
        _key("baz==1.0", _BAZ_LINUX_WHL, _MAIN): [
            "/files/" + _BAZ_LINUX_FILENAME,
        ],
        _key("baz==1.0", _BAZ_SDIST, _MAIN): ["baz-1.0.tar.gz"],
        _key("baz==1.0", _BAZ_WIN_WHL, _MAIN): ["/files/" + _BAZ_WIN_FILENAME],
        "fact_version": "v4",
    })

_tests.append(_test_locked_wheel_filter_change_refetches)

def _test_locked_stored_wheel_becomes_unselectable(env):
    """A stored wheel that the platforms no longer select is skipped offline."""
    facts = {
        _key("baz==1.0", _BAZ_LINUX_WHL, _MAIN): [
            "/files/" + _BAZ_LINUX_FILENAME,
        ],
        _key("baz==1.0", _BAZ_SDIST, _MAIN): ["baz-1.0.tar.gz"],
        _key("baz==1.0", _BAZ_WIN_WHL, _MAIN): ["/files/" + _BAZ_WIN_FILENAME],
        "fact_version": "v4",
    }
    mctx = mocks.mctx(facts = facts, mock_downloads = {"*": _no_network})
    cache = pypi_cache(mctx = mctx, wheel_platforms = [_LINUX])
    _download_locked(mctx, _BAZ_SOURCES, cache = cache)

    env.expect.that_dict(cache.get_facts()).contains_exactly(_BAZ_LINUX_FACTS)

_tests.append(_test_locked_stored_wheel_becomes_unselectable)

def simpleapi_download_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
