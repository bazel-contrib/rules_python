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
load("//python/private/pypi:urllib.bzl", "urllib")  # buildifier: disable=bzl-visibility
load("//tests/support/mocks:mocks.bzl", "mocks")

_tests = []

_MAIN = "https://main.example/simple"
_EXTRA = "https://extra.example/simple"
_MIRROR = "https://mirror.example/simple"
_FOO_WHL = "sha256:" + "a" * 64
_FOO_SDIST = "sha256:" + "b" * 64
_FOO_CPU_WHL = "sha256:" + "c" * 64
_FOO_NEW_WHL = "sha256:" + "d" * 64
_BAR_WHL = "sha256:" + "e" * 64
_CPU_URL = "../../files/foo-1.0+cpu-py3-none-any.whl"
_SDIST_URL = "https://files.example/foo-1.0.tar.gz"
_WHL_URL = "../../files/foo-1.0-py3-none-any.whl"
_WHL_FILENAME = "foo-1.0-py3-none-any.whl"
_SDIST_FACT = {"foo@{}@{}".format(_FOO_SDIST, _MAIN): _SDIST_URL}
_WHL_FACT = {"foo@{}@{}".format(_FOO_WHL, _MAIN): _WHL_URL}

# The extra index has `foo`, but only its `+cpu` wheel, like `torch` on the
# PyTorch index in #4581. `bar` is only on the main index.
_PAGES = {
    _EXTRA + "/": '<a href="/simple/foo/">foo</a>',
    _EXTRA + "/foo/": '<a href="{}#{}">foo-1.0+cpu-py3-none-any.whl</a>'.format(
        _CPU_URL,
        _FOO_CPU_WHL.replace(":", "="),
    ),
    _MAIN + "/": '<a href="/simple/bar/">bar</a><a href="/simple/foo/">foo</a>',
    _MAIN + "/bar/": (
        '<a href="https://files.example/bar-2.0-py3-none-any.whl#{}">' +
        "bar-2.0-py3-none-any.whl</a>"
    ).format(_BAR_WHL.replace(":", "=")),
    _MAIN + "/foo/": "\n".join([
        '<a href="{}#{}">{}</a>'.format(
            _WHL_URL,
            _FOO_WHL.replace(":", "="),
            _WHL_FILENAME,
        ),
        '<a href="{}#{}">foo-1.0.tar.gz</a>'.format(
            _SDIST_URL,
            _FOO_SDIST.replace(":", "="),
        ),
        '<a href="https://files.example/foo-1.1-py3-none-any.whl#{}">foo-1.1-py3-none-any.whl</a>'.format(
            _FOO_NEW_WHL.replace(":", "="),
        ),
    ]),
    _MIRROR + "/": '<a href="/simple/foo/">foo</a>',
    _MIRROR + "/foo/": (
        '<a href="https://mirror.example/files/{}#{}">{}</a>'
    ).format(_WHL_FILENAME, _FOO_WHL.replace(":", "="), _WHL_FILENAME),
}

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
            whls = {"deadb33f": "bar"},
        ),
        "baz": struct(
            index_url = "https://main.com/baz/",
            sdists = {"deadbeef": "baz"},
            hashes_by_version = {"fizz": "baz"},
            whls = {"deadb33f": "baz"},
        ),
        "foo": struct(
            index_url = "https://extra.com/foo/",
            sdists = {"deadbeef": "foo"},
            hashes_by_version = {"fizz": "foo"},
            whls = {"deadb33f": "foo"},
        ),
    })

_tests.append(_test_simple)

def _test_index_order_does_not_depend_on_cache(env):
    """The first declared index wins, even if a later one is cached."""

    def read_simpleapi(url, parse_index, **kwargs):
        _ = kwargs  # @unused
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
    )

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
            whls = {"deadb33f": "ba-z"},
        ),
        "bar": struct(
            index_url = "https://main.com/bar/",
            sdists = {"deadbeef": "bar"},
            hashes_by_version = {"fizz": "bar"},
            whls = {"deadb33f": "bar"},
        ),
        "foo": struct(
            index_url = "https://extra.com/foo/",
            sdists = {"deadbeef": "foo"},
            hashes_by_version = {"fizz": "foo"},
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

def _no_network(*args):
    fail("Unexpected download: {}".format(args[1]))

def _download(
        mctx,
        sources,
        cache,
        index_url = _MAIN,
        extra = [_EXTRA],
        overrides = {}):
    return simpleapi_download(
        ctx = mctx,
        attr = struct(
            index_url_overrides = overrides,
            index_url = index_url,
            extra_index_urls = extra,
            sources = sources,
            envsubst = ["MIRROR"],
        ),
        cache = cache,
        parallel_download = False,
        get_auth = lambda ctx, urls, ctx_attr: {},
    )

def _run(env, sources, want, want_facts, pages = _PAGES, facts = {}, wheel_platforms = None, **kwargs):
    """Check a cold evaluation and then a warm one that makes no index calls."""
    for downloads in [pages, {"*": _no_network}]:
        mctx = mocks.mctx(
            facts = facts,
            environ = {"MIRROR": _MIRROR},
            mock_downloads = downloads,
        )
        cache = pypi_cache(mctx = mctx, wheel_platforms = wheel_platforms)
        got = _download(mctx, sources, cache, **kwargs)
        env.expect.that_dict(got).contains_exactly(want)
        env.expect.that_dict(cache.get_facts()).contains_exactly(want_facts)
        facts = want_facts

def _dist(digest, url, version = "1.0"):
    return struct(
        # str: canonical `<algo>:<digest>` hash.
        digest = digest,
        # str: distribution filename derived from `url`.
        filename = url.rpartition("/")[2],
        # str: package version string.
        version = version,
        # str: PEP 658 metadata URL.
        metadata_url = "",
        # str: PEP 658 metadata sha256.
        metadata_sha256 = "",
        # str: distribution URL, absolute or relative to the package page.
        url = url,
        # str | None: yank reason if yanked, else None.
        yanked = None,
    )

def _sources(index_url, *dists, unselectable = []):
    """Return the expected sources of a package.

    Args:
        index_url: the package page URL on the primary index.
        *dists: the expected distributions.
        unselectable: the hashes of the unselectable locked wheels, or `None`
            for the sources of an unlocked package, which have no such field.

    Returns:
        The same as the values of `simpleapi_download`.
    """
    whls = {}
    sdists = {}
    hashes_by_version = {}
    for d in dists:
        if d.filename.endswith(".whl"):
            whls[d.digest] = d
        else:
            sdists[d.digest] = d
        hashes_by_version.setdefault(d.version, []).append(d.digest)

    locked = {} if unselectable == None else {
        # dict[str, bool]: the hashes of the unselectable locked wheels.
        "unselectable": {d: True for d in unselectable},
    }
    return struct(
        # str: package page URL on the primary index.
        index_url = index_url,
        # dict[str, struct]: mapping from digest to sdist distribution struct.
        sdists = sdists,
        # dict[str, struct]: mapping from digest to wheel distribution struct.
        whls = whls,
        # dict[str, list[str]]: mapping from version to sorted digests.
        hashes_by_version = {
            v: sorted(digests)
            for v, digests in hashes_by_version.items()
        },
        **locked
    )

def _cpu_dist():
    return _dist(_FOO_CPU_WHL, _CPU_URL)

def _sdist():
    return _dist(_FOO_SDIST, _SDIST_URL)

def _whl_dist():
    return _dist(_FOO_WHL, _WHL_URL)

def _facts(*facts):
    result = {"fact_version": "v5"}
    for f in facts:
        result.update(f)
    return result

def _test_locked_reads_only_facts(env):
    """Each locked hash comes from the first index that serves it.

    The files from the other indexes have absolute URLs and the second
    evaluation makes no index calls.
    """
    _run(
        env,
        {
            "bar": {"2.0": [_BAR_WHL]},
            "foo": {"1.0": sorted([_FOO_CPU_WHL, _FOO_SDIST, _FOO_WHL])},
        },
        want = {
            "bar": _sources(_MAIN + "/bar/", _dist(
                _BAR_WHL,
                "https://files.example/bar-2.0-py3-none-any.whl",
                version = "2.0",
            )),
            "foo": _sources(
                _EXTRA + "/foo/",
                _cpu_dist(),
                _sdist(),
                _dist(_FOO_WHL, "https://main.example/files/" + _WHL_FILENAME),
            ),
        },
        want_facts = _facts(
            {
                "bar@{}@{}".format(_BAR_WHL, _MAIN): (
                    "https://files.example/bar-2.0-py3-none-any.whl"
                ),
                "foo@{}@{}".format(_FOO_CPU_WHL, _EXTRA): _CPU_URL,
            },
            _SDIST_FACT,
            _WHL_FACT,
        ),
    )

_tests.append(_test_locked_reads_only_facts)

def _test_locked_refetches_missing_facts(env):
    """A new hash or the facts of an index that is not configured refetch."""
    _run(
        env,
        {"foo": {"1.1": [_FOO_NEW_WHL]}},
        facts = _facts(_SDIST_FACT, _WHL_FACT),
        extra = [],
        want = {"foo": _sources(_MAIN + "/foo/", _dist(
            _FOO_NEW_WHL,
            "https://files.example/foo-1.1-py3-none-any.whl",
            version = "1.1",
        ))},
        want_facts = _facts({
            "foo@{}@{}".format(_FOO_NEW_WHL, _MAIN): (
                "https://files.example/foo-1.1-py3-none-any.whl"
            ),
        }),
    )
    _run(
        env,
        {"foo": {"1.0": [_FOO_WHL]}},
        facts = _facts({"foo@{}@https://old/simple".format(_FOO_WHL): "x"}),
        extra = [],
        want = {"foo": _sources(_MAIN + "/foo/", _whl_dist())},
        want_facts = _facts(_WHL_FACT),
    )

_tests.append(_test_locked_refetches_missing_facts)

def _test_locked_hubs_with_different_indexes(env):
    """Hubs that serve the same hash from different indexes keep their facts."""
    sources = {"foo": {"1.0": [_FOO_WHL]}}
    facts = {}
    for downloads in [_PAGES, {"*": _no_network}]:
        mctx = mocks.mctx(facts = facts, mock_downloads = downloads)
        cache = pypi_cache(mctx = mctx)
        for index_url in [_MAIN, _MIRROR]:
            _download(mctx, sources, cache, index_url = index_url, extra = [])

        facts = _facts(_WHL_FACT, {
            "foo@{}@{}".format(_FOO_WHL, _MIRROR): _WHL_URL,
        })
        env.expect.that_dict(cache.get_facts()).contains_exactly(facts)

_tests.append(_test_locked_hubs_with_different_indexes)

def _test_locked_empty_index_root(env):
    """An index root page without packages does not stop the evaluation."""
    pages = dict(_PAGES)
    pages[_EXTRA + "/"] = ""
    _run(
        env,
        {"foo": {"1.0": sorted([_FOO_SDIST, _FOO_WHL])}},
        pages = pages,
        want = {"foo": _sources(_MAIN + "/foo/", _sdist(), _whl_dist())},
        want_facts = _facts(_SDIST_FACT, _WHL_FACT),
    )

_tests.append(_test_locked_empty_index_root)

def _test_locked_failed_later_page(env):
    """A page that fails on a later index keeps the hashes found earlier.

    The missing hash is not stored, so that the next evaluation retries it.
    """
    pages = dict(_PAGES)
    pages.pop(_MAIN + "/foo/")
    mctx = mocks.mctx(facts = {}, mock_downloads = pages)
    cache = pypi_cache(mctx = mctx)
    got = _download(mctx, {"foo": {"1.0": [_FOO_CPU_WHL, _FOO_WHL]}}, cache)

    env.expect.that_dict(got).contains_exactly({
        "foo": _sources(_EXTRA + "/foo/", _cpu_dist()),
    })
    env.expect.that_dict(cache.get_facts()).contains_exactly(_facts({
        "foo@{}@{}".format(_FOO_CPU_WHL, _EXTRA): _CPU_URL,
    }))

_tests.append(_test_locked_failed_later_page)

def _test_locked_template_index(env):
    """The facts store the index template and URLs relative to its pages.

    The files are joined with the template, which the repositories resolve.
    """
    _run(
        env,
        {"foo": {"1.0": sorted([_FOO_CPU_WHL, _FOO_WHL])}},
        extra = [_EXTRA, "$MIRROR"],
        want = {"foo": _sources(
            _EXTRA + "/foo/",
            _cpu_dist(),
            _dist(_FOO_WHL, "$MIRROR/foo/../../files/" + _WHL_FILENAME),
        )},
        want_facts = _facts({
            "foo@{}@$MIRROR".format(_FOO_WHL): _WHL_URL,
            "foo@{}@{}".format(_FOO_CPU_WHL, _EXTRA): _CPU_URL,
        }),
    )

_tests.append(_test_locked_template_index)

def _test_locked_template_primary_index(env):
    """The files of a template primary index stay relative to the template.

    The repositories resolve the template, so the credentials of the env var
    are not in their args.
    """
    _run(
        env,
        {"foo": {"1.0": [_FOO_WHL]}},
        index_url = "$MIRROR",
        extra = [],
        want = {"foo": _sources(
            "$MIRROR/foo/",
            _dist(_FOO_WHL, _WHL_URL),
        )},
        want_facts = _facts({
            "foo@{}@$MIRROR".format(_FOO_WHL): _WHL_URL,
        }),
    )

_tests.append(_test_locked_template_primary_index)

def _test_template_index_no_secrets(env):
    """The value of an env var is not in the facts or the repository args.

    The secret can be in the user info or in the path of the index URL. The
    machines with different values have the same facts, so they can share a
    lock file.
    """
    whl = "files/" + _WHL_FILENAME
    for mirror in [
        "https://user:secret@mirror.example/simple",
        "https://user:secret@mirror.example/simple/",
        "https://mirror.example/secret/simple",
    ]:
        root, _, _ = mirror.rstrip("/").rpartition("/")
        host_path = root.partition("mirror.example")[2]
        for href in [
            "https://mirror.example{}/{}".format(host_path, whl),
            "{}/{}".format(host_path, whl),
            "../../" + whl,
        ]:
            pages = {
                mirror.rstrip("/") + "/": (
                    '<a href="{}/simple/foo/">foo</a>'.format(host_path)
                ),
                mirror.rstrip("/") + "/foo/": '<a href="{}#{}">{}</a>'.format(
                    href,
                    _FOO_WHL.replace(":", "="),
                    _WHL_FILENAME,
                ),
                _MAIN + "/": "",
            }
            for sources, index_args, want_facts in [
                (
                    {"foo": {"1.0": [_FOO_WHL]}},
                    {"extra": [], "index_url": "$MIRROR"},
                    {"foo@{}@$MIRROR".format(_FOO_WHL): _WHL_URL},
                ),
                (
                    _unlocked("foo"),
                    {"extra": [], "index_url": "$MIRROR"},
                    {"foo@$MIRROR": {_WHL_URL: _FOO_WHL}},
                ),
                (
                    {"foo": {"1.0": [_FOO_WHL]}},
                    {"extra": [], "overrides": {"foo": "$MIRROR"}},
                    {"foo@{}@$MIRROR".format(_FOO_WHL): _WHL_URL},
                ),
                (
                    _unlocked("foo"),
                    {"extra": [], "overrides": {"foo": "$MIRROR"}},
                    {"foo@$MIRROR": {_WHL_URL: _FOO_WHL}},
                ),
                (
                    {"foo": {"1.0": [_FOO_WHL]}},
                    {"extra": ["$MIRROR"]},
                    {"foo@{}@$MIRROR".format(_FOO_WHL): _WHL_URL},
                ),
                (
                    _unlocked("foo"),
                    {"extra": ["$MIRROR"]},
                    {
                        "foo@$MIRROR": {_WHL_URL: _FOO_WHL},
                        "foo@$MIRROR/": "foo/",
                        "foo@{}/".format(_MAIN): "",
                    },
                ),
            ]:
                mctx = mocks.mctx(
                    facts = {},
                    environ = {"MIRROR": mirror},
                    mock_downloads = pages,
                )
                cache = pypi_cache(mctx = mctx)
                got = _download(
                    mctx,
                    sources,
                    cache,
                    **index_args
                )
                expect = env.expect.where(mirror = mirror, href = href)
                expect.that_dict(cache.get_facts()).contains_exactly(
                    _facts(want_facts),
                )
                expect.that_str(got["foo"].index_url).equals("$MIRROR/foo/")
                expect.that_str(got["foo"].whls[_FOO_WHL].url).equals(_WHL_URL)

_tests.append(_test_template_index_no_secrets)

def _test_file_url_with_credentials(env):
    """The credentials of a file URL on another host are not in the facts.

    The file can only be downloaded with them, so nothing is stored and the
    index is read again by the next evaluation.
    """
    url = "https://user:secret@files.example/" + _WHL_FILENAME
    for sources in [{"foo": {"1.0": [_FOO_WHL]}}, _unlocked("foo")]:
        mctx = mocks.mctx(
            facts = {},
            mock_downloads = {
                _MAIN + "/foo/": '<a href="{}#{}">{}</a>'.format(
                    url,
                    _FOO_WHL.replace(":", "="),
                    _WHL_FILENAME,
                ),
            },
        )
        cache = pypi_cache(mctx = mctx)

        # The second call gets the page from memory
        for _ in range(2):
            got = _download(mctx, sources, cache, extra = [])
            env.expect.that_str(got["foo"].whls[_FOO_WHL].url).equals(url)
        env.expect.that_bool("secret" in str(cache.get_facts())).equals(False)

_tests.append(_test_file_url_with_credentials)

def _foo_page(url):
    """Return a package page with a single link."""
    return '<a href="{}#{}">{}</a>'.format(
        url,
        _FOO_WHL.replace(":", "="),
        _WHL_FILENAME,
    )

def _test_same_host_links(env):
    """The links are only made relative if nothing is lost."""
    path = "/secret/files/" + _WHL_FILENAME
    for mirror, link, want in [
        ("https://m.example:443", "https://m.example", _WHL_URL),
        ("https://m.example", "https://M.example:443", _WHL_URL),
        ("http://m.example:80", "http://m.example", _WHL_URL),
        ("https://u:p@m.example", "https://m.example", _WHL_URL),
        ("https://u:p@m.example", "https://u:p@m.example", _WHL_URL),
        ("https://m.example:8443", "https://m.example", None),
        ("https://m.example", "https://u:p@m.example", None),
        ("https://a:b@m.example", "https://u:p@m.example", None),
    ]:
        index = mirror + "/secret/simple"
        mctx = mocks.mctx(
            facts = {},
            environ = {"MIRROR": index},
            mock_downloads = {index + "/foo/": _foo_page(link + path)},
        )
        got = _download(
            mctx,
            {"foo": {"1.0": [_FOO_WHL]}},
            pypi_cache(mctx = mctx),
            index_url = "$MIRROR",
            extra = [],
        )
        env.expect.where(mirror = mirror, link = link).that_str(
            got["foo"].whls[_FOO_WHL].url,
        ).equals(want or link + path)

_tests.append(_test_same_host_links)

def _test_index_url_with_dot_segments(env):
    """The relative links resolve to the advertised URL."""
    link = "https://m.example/a/files/" + _WHL_FILENAME
    for index in [
        "https://m.example/a/simple",
        "https://m.example/a/./simple",
        "https://m.example/a/b/../simple",
        "https://m.example/a/b/c/../../simple",
    ]:
        mctx = mocks.mctx(
            facts = {},
            environ = {"MIRROR": index},
            mock_downloads = {index + "/foo/": _foo_page(link)},
        )
        got = _download(
            mctx,
            {"foo": {"1.0": [_FOO_WHL]}},
            pypi_cache(mctx = mctx),
            index_url = "$MIRROR",
            extra = [],
        )
        url = got["foo"].whls[_FOO_WHL].url
        expect = env.expect.where(index = index)
        expect.that_str(url).equals("../../files/" + _WHL_FILENAME)
        expect.that_str(
            urllib.absolute_url(index + "/foo/", url),
        ).equals(link)

_tests.append(_test_index_url_with_dot_segments)

def _test_link_below_the_page(env):
    """An empty segment after the page does not make the link root relative."""
    index = "https://m.example/simple"
    mctx = mocks.mctx(
        facts = {},
        mock_downloads = {
            index + "/foo/": _foo_page(index + "/foo//" + _WHL_FILENAME),
        },
    )
    got = _download(
        mctx,
        {"foo": {"1.0": [_FOO_WHL]}},
        pypi_cache(mctx = mctx),
        index_url = index,
        extra = [],
    )
    env.expect.that_str(got["foo"].whls[_FOO_WHL].url).equals(_WHL_FILENAME)

_tests.append(_test_link_below_the_page)

def _test_token_with_dollar_sign(env):
    """The token is not in the links, where the `$` is encoded."""
    index = "https://user:to$ken@m.example/to$ken/simple"
    for link in [
        "https://m.example/to$ken/files/",
        "https://user:to$ken@m.example/to$ken/files/",
        "https://user:to%24ken@m.example/to%24ken/files/",
        "../../files/",
        "/to$ken/files/",
    ]:
        mctx = mocks.mctx(
            facts = {},
            environ = {"MIRROR": index},
            mock_downloads = {
                index + "/foo/": _foo_page(link + _WHL_FILENAME),
            },
        )
        cache = pypi_cache(mctx = mctx)
        got = _download(
            mctx,
            {"foo": {"1.0": [_FOO_WHL]}},
            cache,
            index_url = "$MIRROR",
            extra = [],
        )
        expect = env.expect.where(link = link)
        expect.that_str(
            got["foo"].whls[_FOO_WHL].url,
        ).equals("../../files/" + _WHL_FILENAME)
        expect.that_bool("ken/" in str(cache.get_facts())).equals(False)

_tests.append(_test_token_with_dollar_sign)

def _test_facts_cannot_use_env_vars(env):
    """The URLs in the lock file are not templates."""
    link = "https://other.example/{}/" + _WHL_FILENAME
    mctx = mocks.mctx(
        facts = {},
        environ = {"MIRROR": _MIRROR},
        mock_downloads = {_MIRROR + "/foo/": _foo_page(link.format("dir"))},
    )
    for versions in [{"foo": {"1.0": [_FOO_WHL]}}, _unlocked("foo")]:
        cache = pypi_cache(mctx = mctx)
        _download(mctx, versions, cache, index_url = "$MIRROR", extra = [])
        facts = json.decode(
            json.encode(cache.get_facts()).replace("/dir/", "/$MIRROR/"),
        )
        mctx_with_facts = mocks.mctx(
            facts = facts,
            environ = {"MIRROR": _MIRROR},
        )
        got = _download(
            mctx_with_facts,
            versions,
            pypi_cache(mctx = mctx_with_facts),
            index_url = "$MIRROR",
            extra = [],
        )
        env.expect.where(versions = versions).that_str(
            got["foo"].whls[_FOO_WHL].url,
        ).equals(link.format("%24MIRROR"))

_tests.append(_test_facts_cannot_use_env_vars)

def _test_template_and_literal_index(env):
    """The facts of a template do not depend on the other hubs."""
    mctx = mocks.mctx(
        facts = {},
        environ = {"MIRROR": _MIRROR},
        mock_downloads = {
            _MIRROR + "/foo/": _foo_page(
                _MIRROR.rpartition("/")[0] + "/files/" + _WHL_FILENAME,
            ),
        },
    )
    cache = pypi_cache(mctx = mctx)
    for index_url in [_MIRROR, "$MIRROR"]:
        _download(
            mctx,
            _unlocked("foo"),
            cache,
            index_url = index_url,
            extra = [],
        )
    env.expect.that_dict(cache.get_facts()["foo@$MIRROR"]).contains_exactly({
        _WHL_URL: _FOO_WHL,
    })

_tests.append(_test_template_and_literal_index)

def _test_template_index_default_value(env):
    """The facts of a template that uses its default have the default URL.

    The facts of a mirror are not used for the default index then, because the
    files may have other URLs there.
    """
    template = "${{MIRROR:-{}}}".format(_MAIN)
    for environ, want in [
        ({}, "foo@{}@{}".format(_FOO_WHL, _MAIN)),
        ({"MIRROR": _MIRROR}, "foo@{}@{}".format(_FOO_WHL, template)),
    ]:
        mctx = mocks.mctx(
            facts = {},
            environ = environ,
            mock_downloads = _PAGES,
        )
        cache = pypi_cache(mctx = mctx)
        _download(
            mctx,
            {"foo": {"1.0": [_FOO_WHL]}},
            cache,
            index_url = template,
            extra = [],
        )
        env.expect.that_dict(cache.get_facts()).contains_exactly(
            _facts({want: _WHL_URL}),
        )

_tests.append(_test_template_index_default_value)

def _test_template_index_file_url_default(env):
    """The slashes of a `file` URL in a template are kept."""
    template = "${MIRROR:-file:///tmp/simple}"
    mctx = mocks.mctx(
        facts = {},
        environ = {},
        mock_downloads = {
            "file:///tmp/simple/foo/": '<a href="{}#{}">{}</a>'.format(
                _WHL_URL,
                _FOO_WHL.replace(":", "="),
                _WHL_FILENAME,
            ),
        },
    )
    cache = pypi_cache(mctx = mctx)
    got = _download(
        mctx,
        {"foo": {"1.0": [_FOO_WHL]}},
        cache,
        index_url = template,
        extra = [],
    )
    env.expect.that_str(got["foo"].index_url).equals(template + "/foo/")

_tests.append(_test_template_index_file_url_default)

def _test_unlocked_partial_extra_index_reads_only_facts(env):
    """The packages that are not on an index are stored as facts.

    The requirements have no hashes. See
    https://github.com/bazel-contrib/rules_python/issues/4581.
    """
    _run(
        env,
        {"bar": {"2.0": []}, "foo": {"1.0+cpu": []}},
        want = {
            "bar": _sources(_MAIN + "/bar/", _dist(
                _BAR_WHL,
                "https://files.example/bar-2.0-py3-none-any.whl",
                version = "2.0",
            ), unselectable = None),
            "foo": _sources(
                _EXTRA + "/foo/",
                _dist(_FOO_CPU_WHL, _CPU_URL, version = "1.0+cpu"),
                unselectable = None,
            ),
        },
        want_facts = {
            "bar@https://extra.example/simple/": "",
            "bar@https://main.example/simple": {
                "https://files.example/bar-2.0-py3-none-any.whl": _BAR_WHL,
            },
            "bar@https://main.example/simple/": "/simple/bar/",
            "fact_version": "v5",
            "foo@https://extra.example/simple": {
                "../../files/foo-1.0+cpu-py3-none-any.whl": _FOO_CPU_WHL,
            },
            "foo@https://extra.example/simple/": "/simple/foo/",
            "foo@https://main.example/simple/": "/simple/foo/",
        },
    )

_tests.append(_test_unlocked_partial_extra_index_reads_only_facts)

_BAZ_LINUX_WHL = "sha256:" + "1" * 64
_BAZ_WIN_WHL = "sha256:" + "2" * 64
_BAZ_SDIST = "sha256:" + "3" * 64
_BAZ_MAC_WHL = "sha256:" + "4" * 64
_BAZ_FILES = "https://files.example/"
_BAZ_LINUX_URL = _BAZ_FILES + "baz-1.0-cp313-cp313-manylinux_2_17_x86_64.whl"
_BAZ_WIN_URL = _BAZ_FILES + "baz-1.0-cp313-cp313-win_amd64.whl"
_BAZ_MAC_URL = _BAZ_FILES + "baz-1.0-cp313-cp313-macosx_11_0_arm64.whl"
_BAZ_SDIST_URL = _BAZ_FILES + "baz-1.0.tar.gz"

def _baz_page(*files):
    return "\n".join([
        '<a href="{}#{}">{}</a>'.format(url, digest.replace(":", "="), url.rpartition("/")[2])
        for url, digest in files
    ])

_BAZ_PAGES = {
    _MAIN + "/baz/": _baz_page(
        (_BAZ_LINUX_URL, _BAZ_LINUX_WHL),
        (_BAZ_WIN_URL, _BAZ_WIN_WHL),
        (_BAZ_MAC_URL, _BAZ_MAC_WHL),
        (_BAZ_SDIST_URL, _BAZ_SDIST),
    ),
}

_BAZ_SOURCES = {"baz": {"1.0": sorted([_BAZ_LINUX_WHL, _BAZ_SDIST, _BAZ_WIN_WHL])}}

def _platform(platform_tag, python_version = "3.13.1", abi = "cp313"):
    return struct(
        env = {
            "implementation_name": "cpython",
            "python_full_version": python_version,
        },
        whl_abi_tags = ["none", "abi3", abi],
        whl_platform_tags = ["any", platform_tag],
    )

_LINUX = _platform("manylinux_*_x86_64")
_WINDOWS = _platform("win_amd64")
_LINUX_FILTER = ["cpython|3.13|none,abi3,cp313|any,manylinux_*_x86_64"]

# The ids of sets of skipped hashes, which are the XOR of their digests.
_WIN_ID = "2" * 64
_MAC_ID = "4" * 64
_MAC_WIN_ID = "6" * 64
_BAZ_SKIPPED = "baz@unselectable@" + _MAIN

def _baz_fact(digest, url):
    return {"baz@{}@{}".format(digest, _MAIN): url}

_BAZ_LINUX_FACTS = _facts(
    _baz_fact(_BAZ_LINUX_WHL, _BAZ_LINUX_URL),
    _baz_fact(_BAZ_SDIST, _BAZ_SDIST_URL),
    {
        _BAZ_SKIPPED: [_WIN_ID],
        "wheel_filter": _LINUX_FILTER,
    },
)

# The facts that `main` without the filter stores for the same lock.
_BAZ_ALL_FACTS = _facts(
    _baz_fact(_BAZ_LINUX_WHL, _BAZ_LINUX_URL),
    _baz_fact(_BAZ_SDIST, _BAZ_SDIST_URL),
    _baz_fact(_BAZ_WIN_WHL, _BAZ_WIN_URL),
)

_BAZ_LINUX_SOURCES = _sources(
    _MAIN + "/baz/",
    _dist(_BAZ_LINUX_WHL, _BAZ_LINUX_URL),
    _dist(_BAZ_SDIST, _BAZ_SDIST_URL),
    unselectable = [_BAZ_WIN_WHL],
)

def _recording(calls, pages):
    """Serve the pages and record the downloaded URLs."""

    def download(mctx, url, output, *_args):
        calls.append(url)
        mctx.mock_files[output._path] = pages[url]
        return struct(success = True, wait = lambda: struct(success = True))

    return {url: download for url in pages}

def _download_baz(facts, wheel_platforms, sources = _BAZ_SOURCES, pages = _BAZ_PAGES):
    """Evaluate the locked `baz` sources and return the calls and the result."""
    calls = []
    mctx = mocks.mctx(facts = facts, mock_downloads = _recording(calls, pages))
    cache = pypi_cache(mctx = mctx, wheel_platforms = wheel_platforms)
    got = _download(mctx, sources, cache, extra = [])
    return struct(calls = calls, got = got, facts = cache.get_facts())

def _test_locked_skips_unselectable_wheels(env):
    """Only the locked wheels that a configured platform can select are stored.

    The other locked wheels are listed by hash, so that the next evaluation
    makes no index calls and returns the same sources. The sdist is kept.
    """
    _run(
        env,
        _BAZ_SOURCES,
        pages = _BAZ_PAGES,
        extra = [],
        wheel_platforms = [_LINUX],
        want = {"baz": _BAZ_LINUX_SOURCES},
        want_facts = _BAZ_LINUX_FACTS,
    )

_tests.append(_test_locked_skips_unselectable_wheels)

def _test_locked_wheel_filter_change_refetches(env):
    """A new platform refetches the wheels skipped for the old platforms."""
    result = _download_baz(_BAZ_LINUX_FACTS, [_LINUX, _WINDOWS])

    env.expect.that_collection(result.calls).contains_exactly([_MAIN + "/baz/"])
    env.expect.that_dict(result.got).contains_exactly({"baz": _sources(
        _MAIN + "/baz/",
        _dist(_BAZ_LINUX_WHL, _BAZ_LINUX_URL),
        _dist(_BAZ_SDIST, _BAZ_SDIST_URL),
        _dist(_BAZ_WIN_WHL, _BAZ_WIN_URL),
    )})
    env.expect.that_dict(result.facts).contains_exactly(_BAZ_ALL_FACTS)

_tests.append(_test_locked_wheel_filter_change_refetches)

def _test_locked_stored_wheel_becomes_unselectable(env):
    """The facts of `main` are used without index calls and shrink.

    This is the upgrade from the facts that store every locked hash, and also
    a platform that is removed from the configuration.
    """
    result = _download_baz(_BAZ_ALL_FACTS, [_LINUX])

    env.expect.that_collection(result.calls).contains_exactly([])
    env.expect.that_dict(result.got).contains_exactly({"baz": _BAZ_LINUX_SOURCES})
    env.expect.that_dict(result.facts).contains_exactly(_BAZ_LINUX_FACTS)

_tests.append(_test_locked_stored_wheel_becomes_unselectable)

def _test_locked_fewer_platforms_reads_only_facts(env):
    """The hashes skipped for more platforms stay skipped for fewer of them."""
    facts = _facts(
        _baz_fact(_BAZ_LINUX_WHL, _BAZ_LINUX_URL),
        _baz_fact(_BAZ_SDIST, _BAZ_SDIST_URL),
        _baz_fact(_BAZ_WIN_WHL, _BAZ_WIN_URL),
        {
            _BAZ_SKIPPED: [_MAC_ID],
            "wheel_filter": sorted(_LINUX_FILTER + [
                "cpython|3.13|none,abi3,cp313|any,win_amd64",
            ]),
        },
    )
    sources = {"baz": {"1.0": sorted([_BAZ_LINUX_WHL, _BAZ_MAC_WHL, _BAZ_SDIST, _BAZ_WIN_WHL])}}
    result = _download_baz(facts, [_LINUX], sources = sources)

    env.expect.that_collection(result.calls).contains_exactly([])
    env.expect.that_dict(result.facts).contains_exactly(_facts(
        _baz_fact(_BAZ_LINUX_WHL, _BAZ_LINUX_URL),
        _baz_fact(_BAZ_SDIST, _BAZ_SDIST_URL),
        {
            _BAZ_SKIPPED: [_MAC_WIN_ID],
            "wheel_filter": _LINUX_FILTER,
        },
    ))

_tests.append(_test_locked_fewer_platforms_reads_only_facts)

def _test_locked_wheel_filter_python_version(env):
    """A patch version reads only the facts, another minor version refetches."""
    patch = _download_baz(_BAZ_LINUX_FACTS, [_platform("manylinux_*_x86_64", "3.13.9")])
    env.expect.that_collection(patch.calls).contains_exactly([])
    env.expect.that_dict(patch.facts).contains_exactly(_BAZ_LINUX_FACTS)

    for platform in [
        _platform("manylinux_*_x86_64", "3.12.1", "cp312"),
        # The same Python version with another ABI, e.g. free-threaded.
        _platform("manylinux_*_x86_64", abi = "cp313t"),
    ]:
        result = _download_baz(_BAZ_LINUX_FACTS, [platform])
        env.expect.that_collection(result.calls).contains_exactly([_MAIN + "/baz/"])

_tests.append(_test_locked_wheel_filter_python_version)

def _test_locked_missing_hash_is_not_skipped(env):
    """A hash that the index does not serve is retried, a skipped one is not."""
    pages = {_MAIN + "/baz/": _baz_page(
        (_BAZ_LINUX_URL, _BAZ_LINUX_WHL),
        (_BAZ_WIN_URL, _BAZ_WIN_WHL),
    )}
    result = _download_baz({}, [_LINUX], pages = pages)
    env.expect.that_dict(result.facts).contains_exactly(_facts(
        _baz_fact(_BAZ_LINUX_WHL, _BAZ_LINUX_URL),
        {
            _BAZ_SKIPPED: [_WIN_ID],
            "wheel_filter": _LINUX_FILTER,
        },
    ))

    # The sdist is still missing, so the next evaluation reads the index.
    result = _download_baz(result.facts, [_LINUX], pages = _BAZ_PAGES)
    env.expect.that_collection(result.calls).contains_exactly([_MAIN + "/baz/"])
    env.expect.that_dict(result.facts).contains_exactly(_BAZ_LINUX_FACTS)

_tests.append(_test_locked_missing_hash_is_not_skipped)

def _test_locked_hubs_merge_skipped_hashes(env):
    """Hubs with overlapping locks keep the ids of their skipped hashes."""
    hubs = [
        {"baz": {"1.0": sorted([_BAZ_LINUX_WHL, _BAZ_WIN_WHL])}},
        {"baz": {"1.0": sorted([_BAZ_LINUX_WHL, _BAZ_MAC_WHL])}},
    ]
    want = _facts(_baz_fact(_BAZ_LINUX_WHL, _BAZ_LINUX_URL), {
        _BAZ_SKIPPED: sorted([_MAC_ID, _WIN_ID]),
        "wheel_filter": _LINUX_FILTER,
    })
    facts = {}
    for downloads in [_BAZ_PAGES, {"*": _no_network}]:
        mctx = mocks.mctx(facts = facts, mock_downloads = downloads)
        cache = pypi_cache(mctx = mctx, wheel_platforms = [_LINUX])
        for sources in hubs:
            _download(mctx, sources, cache, extra = [])
        env.expect.that_dict(cache.get_facts()).contains_exactly(want)
        facts = want

_tests.append(_test_locked_hubs_merge_skipped_hashes)

def _test_locked_skips_across_indexes(env):
    """The filter keeps the per-hash index resolution and the template keys.

    The skip ids come only from hashes, and the skip key has the index URL
    templates, so no credential is in them.
    """
    pages = dict(_PAGES)
    pages[_EXTRA + "/foo/"] = _baz_page(
        (_BAZ_FILES + "foo-1.0-cp313-cp313-win_amd64.whl", _FOO_CPU_WHL),
    )
    _run(
        env,
        {"foo": {"1.0": sorted([_FOO_CPU_WHL, _FOO_SDIST, _FOO_WHL])}},
        pages = pages,
        extra = ["$MIRROR", _EXTRA],
        wheel_platforms = [_LINUX],
        want = {"foo": _sources(
            "$MIRROR/foo/",
            _sdist(),
            _dist(_FOO_WHL, "../../files/" + _WHL_FILENAME),
            unselectable = [_FOO_CPU_WHL],
        )},
        want_facts = _facts(
            _SDIST_FACT,
            {
                "foo@{}@$MIRROR".format(_FOO_WHL): _WHL_URL,
                "foo@unselectable@$MIRROR,{},{}".format(_EXTRA, _MAIN): ["c" * 64],
                "wheel_filter": _LINUX_FILTER,
            },
        ),
    )

_tests.append(_test_locked_skips_across_indexes)

def _test_locked_yanked_wheels(env):
    """A yanked wheel is kept with its reason, also if it is unselectable.

    `parse_requirements` ignores yanked wheels and falls back to pip for a
    missing hash. A skipped hash would stop that fallback.
    """
    pages = {_MAIN + "/baz/": "\n".join([
        '<a href="{}#{}" data-yanked="bad">{}</a>'.format(
            url,
            digest.replace(":", "="),
            url.rpartition("/")[2],
        )
        for url, digest in [(_BAZ_LINUX_URL, _BAZ_LINUX_WHL), (_BAZ_WIN_URL, _BAZ_WIN_WHL)]
    ])}
    sources = {"baz": {"1.0": sorted([_BAZ_LINUX_WHL, _BAZ_WIN_WHL])}}
    want_facts = _facts(
        _baz_fact(_BAZ_LINUX_WHL, _BAZ_LINUX_URL + "||bad"),
        _baz_fact(_BAZ_WIN_WHL, _BAZ_WIN_URL + "||bad"),
    )
    for facts, downloads in [({}, pages), (want_facts, {"*": _no_network})]:
        mctx = mocks.mctx(facts = facts, mock_downloads = downloads)
        cache = pypi_cache(mctx = mctx, wheel_platforms = [_LINUX])
        got = _download(mctx, sources, cache, extra = [])
        env.expect.that_str(got["baz"].whls[_BAZ_LINUX_WHL].yanked).equals("bad")
        env.expect.that_str(got["baz"].whls[_BAZ_WIN_WHL].yanked).equals("bad")
        env.expect.that_dict(got["baz"].unselectable).contains_exactly({})
        env.expect.that_dict(cache.get_facts()).contains_exactly(want_facts)

_tests.append(_test_locked_yanked_wheels)

def _test_locked_skipped_hashes_per_indexes(env):
    """A hub with other indexes reads them, as they can yank a skipped wheel."""
    pages = dict(_BAZ_PAGES)
    pages[_MAIN + "/"] = '<a href="/simple/baz/">baz</a>'
    pages[_EXTRA + "/"] = '<a href="/simple/baz/">baz</a>'
    pages[_EXTRA + "/baz/"] = '<a href="{}#{}" data-yanked="bad">{}</a>'.format(
        _BAZ_WIN_URL,
        _BAZ_WIN_WHL.replace(":", "="),
        _BAZ_WIN_URL.rpartition("/")[2],
    )
    sources = {"baz": {"1.0": sorted([_BAZ_LINUX_WHL, _BAZ_WIN_WHL])}}
    mctx = mocks.mctx(facts = {}, mock_downloads = pages)
    cache = pypi_cache(mctx = mctx, wheel_platforms = [_LINUX])
    main_only = _download(mctx, sources, cache, extra = [])
    env.expect.that_dict(main_only["baz"].unselectable).contains_exactly({_BAZ_WIN_WHL: True})

    got = _download(mctx, sources, cache)
    env.expect.that_str(got["baz"].whls[_BAZ_WIN_WHL].yanked).equals("bad")
    env.expect.that_dict(got["baz"].unselectable).contains_exactly({})

_tests.append(_test_locked_skipped_hashes_per_indexes)

def _test_locked_skipped_hashes_index_without_package(env):
    """The skipped hashes use the configured indexes, also those without the package."""
    pages = dict(_BAZ_PAGES)
    pages[_MAIN + "/"] = '<a href="/simple/baz/">baz</a>'
    pages[_EXTRA + "/"] = ""
    facts = {}
    for downloads in [pages, {"*": _no_network}]:
        mctx = mocks.mctx(facts = facts, mock_downloads = downloads)
        cache = pypi_cache(mctx = mctx, wheel_platforms = [_LINUX])
        got = _download(mctx, _BAZ_SOURCES, cache)
        env.expect.that_dict(got).contains_exactly({"baz": _BAZ_LINUX_SOURCES})
        facts = cache.get_facts()

_tests.append(_test_locked_skipped_hashes_index_without_package)

def _test_locked_skip_before_later_index_fact(env):
    """A hash skipped on an index is not taken from a later index in the facts.

    Another hub stores the same hash as a yanked wheel of the later index.
    The warm result must match the cold one.
    """
    pages = {
        _EXTRA + "/": '<a href="/simple/baz/">baz</a>',
        _EXTRA + "/baz/": _baz_page((_BAZ_LINUX_URL, _BAZ_LINUX_WHL), (_BAZ_WIN_URL, _BAZ_WIN_WHL)),
        _MAIN + "/": '<a href="/simple/baz/">baz</a>',
        _MAIN + "/baz/": '<a href="{}#{}" data-yanked="bad">{}</a>'.format(
            _BAZ_WIN_URL,
            _BAZ_WIN_WHL.replace(":", "="),
            _BAZ_WIN_URL.rpartition("/")[2],
        ),
    }
    sources = {"baz": {"1.0": sorted([_BAZ_LINUX_WHL, _BAZ_WIN_WHL])}}
    mctx = mocks.mctx(facts = {}, mock_downloads = pages)
    cache = pypi_cache(mctx = mctx, wheel_platforms = [_LINUX])
    cold = _download(mctx, sources, cache)
    env.expect.that_dict(cold["baz"].unselectable).contains_exactly({_BAZ_WIN_WHL: True})
    main_only = _download(mctx, sources, cache, extra = [])
    env.expect.that_str(main_only["baz"].whls[_BAZ_WIN_WHL].yanked).equals("bad")

    mctx = mocks.mctx(facts = cache.get_facts(), mock_downloads = {"*": _no_network})
    cache = pypi_cache(mctx = mctx, wheel_platforms = [_LINUX])
    warm = _download(mctx, sources, cache)
    env.expect.that_dict(warm).contains_exactly(cold)

    # Without a skip id, the yanked wheel may come from the later index, so
    # the hub reads the indexes again.
    pages[_EXTRA + "/baz/"] = _baz_page((_BAZ_LINUX_URL, _BAZ_LINUX_WHL))
    mctx = mocks.mctx(facts = {}, mock_downloads = pages)
    cache = pypi_cache(mctx = mctx, wheel_platforms = [_LINUX])
    cold = _download(mctx, sources, cache)
    env.expect.that_str(cold["baz"].whls[_BAZ_WIN_WHL].yanked).equals("bad")
    calls = []
    mctx = mocks.mctx(facts = cache.get_facts(), mock_downloads = _recording(calls, pages))
    cache = pypi_cache(mctx = mctx, wheel_platforms = [_LINUX])
    env.expect.that_dict(_download(mctx, sources, cache)).contains_exactly(cold)
    env.expect.that_collection(calls).contains(_MAIN + "/baz/")

_tests.append(_test_locked_skip_before_later_index_fact)

def _test_locked_all_skipped_index_url(env):
    """A package with only skipped wheels has the same index URL warm and cold.

    The first configured index does not list the package.
    """
    pages = {
        _EXTRA + "/": "",
        _MAIN + "/": '<a href="/simple/baz/">baz</a>',
        _MAIN + "/baz/": _BAZ_PAGES[_MAIN + "/baz/"],
    }
    sources = {"baz": {"1.0": [_BAZ_WIN_WHL]}}
    mctx = mocks.mctx(facts = {}, mock_downloads = pages)
    cache = pypi_cache(mctx = mctx, wheel_platforms = [_LINUX])
    cold = _download(mctx, sources, cache)
    env.expect.that_dict(cold).contains_exactly({
        "baz": _sources(_EXTRA + "/baz/", unselectable = [_BAZ_WIN_WHL]),
    })

    mctx = mocks.mctx(facts = cache.get_facts(), mock_downloads = {"*": _no_network})
    cache = pypi_cache(mctx = mctx, wheel_platforms = [_LINUX])
    env.expect.that_dict(_download(mctx, sources, cache)).contains_exactly(cold)

_tests.append(_test_locked_all_skipped_index_url)

def _permutations(items):
    perms = [[]]
    for item in items:
        perms = [p[:i] + [item] + p[i:] for p in perms for i in range(len(p) + 1)]
    return perms

def _hub(sources, *indexes):
    return struct(sources = sources, indexes = list(indexes))

def _evaluate(scenario, hubs, facts):
    """Evaluate the hubs in order with one cache and return the results and facts."""
    mctx = mocks.mctx(
        facts = facts,
        environ = {"MIRROR": _MIRROR},
        mock_downloads = _recording([], scenario.pages),
    )
    cache = pypi_cache(mctx = mctx, wheel_platforms = scenario.platforms)
    results = [
        _download(mctx, h.sources, cache, index_url = h.indexes[-1], extra = h.indexes[:-1])
        for h in hubs
    ]
    return results, cache.get_facts()

def _result_diffs(label, got, want):
    diffs = []
    for pkg in sorted({p: True for p in list(got) + list(want)}):
        g, w = got.get(pkg), want.get(pkg)
        if g == w:
            continue
        if g == None or w == None:
            diffs.append("{} {}: got {}, want {}".format(label, pkg, g, w))
            continue
        for field in ["index_url", "whls", "sdists", "hashes_by_version", "unselectable"]:
            if getattr(g, field) != getattr(w, field):
                diffs.append("{} {}.{}: got {}, want {}".format(
                    label,
                    pkg,
                    field,
                    getattr(g, field),
                    getattr(w, field),
                ))
    return diffs

def _facts_diffs(label, got, want):
    return [
        "{} fact {}: got {}, want {}".format(label, k, got.get(k), want.get(k))
        for k in sorted({k: True for k in list(got) + list(want)})
        if got.get(k) != want.get(k)
    ]

_YANKED_WIN_PAGE = '<a href="{}#{}" data-yanked="bad">{}</a>'.format(
    _BAZ_WIN_URL,
    _BAZ_WIN_WHL.replace(":", "="),
    _BAZ_WIN_URL.rpartition("/")[2],
)
_BAZ_ROOT = '<a href="/simple/baz/">baz</a>'
_BAZ_LINUX_WIN = {"baz": {"1.0": sorted([_BAZ_LINUX_WHL, _BAZ_WIN_WHL])}}

def _with_pages(pages, more):
    result = dict(pages)
    result.update(more)
    return result

def _locked_scenarios():
    win_cpu_pages = dict(_PAGES)
    win_cpu_pages[_EXTRA + "/foo/"] = _baz_page(
        (_BAZ_FILES + "foo-1.0-cp313-cp313-win_amd64.whl", _FOO_CPU_WHL),
    )
    later_yank_pages = {
        _EXTRA + "/": _BAZ_ROOT,
        _EXTRA + "/baz/": _baz_page((_BAZ_LINUX_URL, _BAZ_LINUX_WHL), (_BAZ_WIN_URL, _BAZ_WIN_WHL)),
        _MAIN + "/": _BAZ_ROOT,
        _MAIN + "/baz/": _YANKED_WIN_PAGE,
    }
    later_yank_only_pages = dict(later_yank_pages)
    later_yank_only_pages[_EXTRA + "/baz/"] = _baz_page((_BAZ_LINUX_URL, _BAZ_LINUX_WHL))
    baz_hubs = [
        _hub(_BAZ_LINUX_WIN, _EXTRA, _MAIN),
        _hub(_BAZ_LINUX_WIN, _MAIN),
        _hub({"baz": {"1.0": [_BAZ_WIN_WHL]}}, _EXTRA, _MAIN),
    ]
    foo_hubs = [
        _hub({
            "bar": {"2.0": [_BAR_WHL]},
            "foo": {"1.0": sorted([_FOO_CPU_WHL, _FOO_SDIST, _FOO_WHL])},
        }, _EXTRA, _MAIN),
        _hub({"foo": {"1.0": sorted([_FOO_CPU_WHL, _FOO_WHL])}}, _MIRROR, _EXTRA),
        _hub({"foo": {"1.0": [_FOO_CPU_WHL], "1.1": [_FOO_NEW_WHL]}}, "$MIRROR", _MAIN),
    ]
    return [
        struct(name = "foo", pages = _PAGES, platforms = None, hubs = foo_hubs),
        struct(name = "foo-filter", pages = win_cpu_pages, platforms = [_LINUX], hubs = foo_hubs),
        struct(name = "later-yank", pages = later_yank_pages, platforms = [_LINUX], hubs = baz_hubs),
        struct(name = "later-yank-only", pages = later_yank_only_pages, platforms = [_LINUX], hubs = baz_hubs),
        struct(
            name = "extra-yank",
            pages = _with_pages(_BAZ_PAGES, {
                _EXTRA + "/": _BAZ_ROOT,
                _EXTRA + "/baz/": _YANKED_WIN_PAGE,
                _MAIN + "/": _BAZ_ROOT,
            }),
            platforms = [_LINUX],
            hubs = [
                _hub(_BAZ_LINUX_WIN, _MAIN),
                _hub(_BAZ_LINUX_WIN, _EXTRA, _MAIN),
                _hub(_BAZ_SOURCES, _EXTRA, _MAIN),
            ],
        ),
        struct(
            name = "index-without-package",
            pages = _with_pages(_BAZ_PAGES, {_EXTRA + "/": "", _MAIN + "/": _BAZ_ROOT}),
            platforms = [_LINUX],
            hubs = [
                _hub({"baz": {"1.0": [_BAZ_WIN_WHL]}}, _EXTRA, _MAIN),
                _hub(_BAZ_SOURCES, _EXTRA, _MAIN),
                _hub({"baz": {"1.0": sorted([_BAZ_LINUX_WHL, _BAZ_MAC_WHL])}}, _MAIN),
            ],
        ),
        struct(
            # The sdist and the Mac wheel are missing, so pip is the fallback.
            name = "missing-hash",
            pages = {
                _EXTRA + "/": _BAZ_ROOT,
                _EXTRA + "/baz/": _baz_page((_BAZ_MAC_URL, _BAZ_MAC_WHL)),
                _MAIN + "/": _BAZ_ROOT,
                _MAIN + "/baz/": _baz_page((_BAZ_LINUX_URL, _BAZ_LINUX_WHL), (_BAZ_WIN_URL, _BAZ_WIN_WHL)),
            },
            platforms = [_LINUX],
            hubs = [
                _hub(_BAZ_SOURCES, _MAIN),
                _hub(_BAZ_LINUX_WIN, _MAIN),
                _hub({"baz": {"1.0": sorted([_BAZ_LINUX_WHL, _BAZ_MAC_WHL, _BAZ_WIN_WHL])}}, _EXTRA, _MAIN),
            ],
        ),
        struct(
            name = "all-yanked",
            pages = {
                _EXTRA + "/": "",
                _MAIN + "/": _BAZ_ROOT,
                _MAIN + "/baz/": "\n".join([
                    '<a href="{}#{}" data-yanked="bad">{}</a>'.format(
                        url,
                        digest.replace(":", "="),
                        url.rpartition("/")[2],
                    )
                    for url, digest in [(_BAZ_LINUX_URL, _BAZ_LINUX_WHL), (_BAZ_WIN_URL, _BAZ_WIN_WHL)]
                ]),
            },
            platforms = [_LINUX],
            hubs = [_hub(_BAZ_LINUX_WIN, _MAIN), _hub(_BAZ_LINUX_WIN, _EXTRA, _MAIN)],
        ),
    ]

def _test_locked_warm_equals_cold(env):
    """A warm evaluation returns what a cold one returns, for every hub.

    Each hub must get the result of a cold evaluation of that hub alone, in
    any order of the hubs and of the indexes of each hub, cold and then warm
    from the facts of the cold evaluation. The result has the index URL, the
    kept files with their yank reasons and the skipped hashes, so it also
    decides the pip fallback of `parse_requirements`. The warm evaluation
    stores the same facts as the cold one.
    """
    diffs = []
    for scenario in _locked_scenarios():
        configs = [[]]
        for h in scenario.hubs:
            configs = [
                c + [_hub(h.sources, *p)]
                for c in configs
                for p in _permutations(h.indexes)
            ]

        for hubs in configs:
            alone = [_evaluate(scenario, [h], {})[0][0] for h in hubs]
            for cold_order in _permutations(range(len(hubs))):
                cold, cold_facts = _evaluate(scenario, [hubs[i] for i in cold_order], {})
                for warm_order in _permutations(range(len(hubs))):
                    warm, warm_facts = _evaluate(scenario, [hubs[i] for i in warm_order], cold_facts)
                    label = "{} indexes={} cold={} warm={}".format(
                        scenario.name,
                        [h.indexes for h in hubs],
                        cold_order,
                        warm_order,
                    )
                    diffs.extend(_facts_diffs(label, warm_facts, cold_facts))
                    for pos, i in enumerate(warm_order):
                        diffs.extend(_result_diffs(label + " warm hub {}".format(i), warm[pos], alone[i]))
                for pos, i in enumerate(cold_order):
                    diffs.extend(_result_diffs(
                        "{} indexes={} cold={} hub {}".format(scenario.name, [h.indexes for h in hubs], cold_order, i),
                        cold[pos],
                        alone[i],
                    ))

    env.expect.that_collection(diffs).contains_exactly([])

_tests.append(_test_locked_warm_equals_cold)

def simpleapi_download_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
