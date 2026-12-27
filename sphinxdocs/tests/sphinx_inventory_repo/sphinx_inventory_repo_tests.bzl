"""Unit tests for sphinx_inventory_repo, hub repo, and inventories extension."""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load(
    "//sphinxdocs/private:inventories_extension.bzl",
    "inventories_extension_testing",
)  # buildifier: disable=bzl-visibility
load(
    "//sphinxdocs/private:sphinx_inventories_hub_repo.bzl",
    "sphinx_inventories_hub_repo_testing",
)  # buildifier: disable=bzl-visibility
load(
    "//sphinxdocs/private:sphinx_inventory_repo.bzl",
    "sphinx_inventory_repo_testing",
)  # buildifier: disable=bzl-visibility
load("//tests/support/mocks:mocks.bzl", "mocks")

_tests = []

def _test_validate_valid_urls(env):
    valid_url_lists = [
        ["https://docs.python.org/3/objects.inv"],
        [
            "https://mirror.example.com/objects.inv",
            "http://example.com/objects.inv",
            "file:///tmp/objects.inv",
        ],
    ]
    for urls in valid_url_lists:
        errors = []
        ok = sphinx_inventory_repo_testing.validate_inventory_urls(
            urls,
            _fail = errors.append,
        )
        env.expect.that_bool(ok).equals(True)
        env.expect.that_collection(errors).contains_exactly([])

_tests.append(_test_validate_valid_urls)

def _test_validate_empty_urls(env):
    errors = []
    ok = sphinx_inventory_repo_testing.validate_inventory_urls(
        [],
        _fail = errors.append,
    )
    env.expect.that_bool(ok).equals(False)
    env.expect.that_collection(errors).contains_exactly([
        "inventory urls must not be empty",
    ])

_tests.append(_test_validate_empty_urls)

def _test_validate_invalid_urls(env):
    invalid_url_lists = [
        [""],
        ["ftp://example.com/objects.inv"],
        ["https://"],
        ["objects.inv"],
        [
            "https://docs.python.org/3/objects.inv",
            "ftp://example.com/objects.inv",
        ],
    ]
    for urls in invalid_url_lists:
        errors = []
        ok = sphinx_inventory_repo_testing.validate_inventory_urls(
            urls,
            _fail = errors.append,
        )
        env.expect.that_bool(ok).equals(False)
        env.expect.that_int(len(errors)).equals(1)
        if errors:
            env.expect.that_str(errors[0]).contains(
                "must use http://, https://, or file://",
            )

_tests.append(_test_validate_invalid_urls)

def _test_repo_impl_unpinned(env):
    rctx = mocks.rctx(
        attr = {
            "cache_key_env": "",
            "sha256": "",
            "urls": ["https://docs.python.org/3/objects.inv"],
        },
    )
    result = sphinx_inventory_repo_testing.impl(rctx)

    env.expect.that_collection(rctx.download_calls).contains_exactly([
        {
            "output": "objects.inv",
            "url": ["https://docs.python.org/3/objects.inv"],
        },
    ])
    env.expect.that_collection(rctx.getenv_calls).contains_exactly([])
    env.expect.that_str(rctx.mock_files["REPO.bazel"]).equals("")
    env.expect.that_str(rctx.mock_files["BUILD.bazel"]).equals(
        sphinx_inventory_repo_testing.build_content,
    )
    env.expect.that_collection(rctx.repo_metadata_calls).contains_exactly([
        {"reproducible": False},
    ])
    env.expect.that_bool(result.metadata["reproducible"]).equals(False)

_tests.append(_test_repo_impl_unpinned)

def _test_repo_impl_unpinned_cache_key_env_set(env):
    rctx = mocks.rctx(
        attr = {
            "cache_key_env": "SPHINXDOCS_INVENTORY_CACHE_KEY",
            "sha256": "",
            "urls": ["https://docs.python.org/3/objects.inv"],
        },
        environ = {"SPHINXDOCS_INVENTORY_CACHE_KEY": "2026-12-26"},
    )
    result = sphinx_inventory_repo_testing.impl(rctx)

    env.expect.that_collection(rctx.getenv_calls).contains_exactly([
        "SPHINXDOCS_INVENTORY_CACHE_KEY",
    ])
    env.expect.that_bool(result.metadata["reproducible"]).equals(True)

_tests.append(_test_repo_impl_unpinned_cache_key_env_set)

def _test_repo_impl_unpinned_cache_key_env_unset(env):
    rctx = mocks.rctx(
        attr = {
            "cache_key_env": "SPHINXDOCS_INVENTORY_CACHE_KEY",
            "sha256": "",
            "urls": ["https://docs.python.org/3/objects.inv"],
        },
    )
    result = sphinx_inventory_repo_testing.impl(rctx)

    env.expect.that_collection(rctx.getenv_calls).contains_exactly([
        "SPHINXDOCS_INVENTORY_CACHE_KEY",
    ])
    env.expect.that_bool(result.metadata["reproducible"]).equals(False)

_tests.append(_test_repo_impl_unpinned_cache_key_env_unset)

def _test_repo_impl_pinned(env):
    urls = [
        "https://mirror.example.com/objects.inv",
        "https://docs.python.org/3/objects.inv",
    ]
    rctx = mocks.rctx(
        attr = {
            "cache_key_env": "SPHINXDOCS_INVENTORY_CACHE_KEY",
            "sha256": "deadbeef",
            "urls": urls,
        },
        environ = {"SPHINXDOCS_INVENTORY_CACHE_KEY": "2026-12-26"},
    )
    result = sphinx_inventory_repo_testing.impl(rctx)

    env.expect.that_collection(rctx.download_calls).contains_exactly([
        {
            "canonical_id": " ".join(urls),
            "output": "objects.inv",
            "sha256": "deadbeef",
            "url": urls,
        },
    ])
    env.expect.that_collection(rctx.getenv_calls).contains_exactly([])
    env.expect.that_bool(result.metadata["reproducible"]).equals(True)

_tests.append(_test_repo_impl_pinned)

def _test_repo_impl_pinned_canonical_id_disabled(env):
    urls = ["https://docs.python.org/3/objects.inv"]
    rctx = mocks.rctx(
        attr = {
            "cache_key_env": "",
            "sha256": "deadbeef",
            "urls": urls,
        },
        environ = {"BAZEL_HTTP_RULES_URLS_AS_DEFAULT_CANONICAL_ID": "0"},
    )
    result = sphinx_inventory_repo_testing.impl(rctx)

    env.expect.that_collection(rctx.download_calls).contains_exactly([
        {
            "output": "objects.inv",
            "sha256": "deadbeef",
            "url": urls,
        },
    ])
    env.expect.that_bool(result.metadata["reproducible"]).equals(True)

_tests.append(_test_repo_impl_pinned_canonical_id_disabled)

def _test_repo_impl_without_repo_metadata(env):
    rctx = mocks.rctx(
        attr = {
            "cache_key_env": "",
            "sha256": "",
            "urls": ["https://docs.python.org/3/objects.inv"],
        },
        with_repo_metadata = False,
    )
    result = sphinx_inventory_repo_testing.impl(rctx)

    env.expect.that_bool(result == None).equals(True)
    env.expect.that_collection(rctx.repo_metadata_calls).contains_exactly([])

_tests.append(_test_repo_impl_without_repo_metadata)

def _test_hub_repo_impl(env):
    rctx = mocks.rctx(
        attr = {
            "inventories": ["sphinx", "python"],
        },
    )
    result = sphinx_inventories_hub_repo_testing.impl(rctx)

    env.expect.that_str(rctx.mock_files["REPO.bazel"]).equals("")
    env.expect.that_str(rctx.mock_files["BUILD.bazel"]).equals(
        "\n".join([
            "# Generated by sphinx_inventories_hub_repo",
            'package(default_visibility = ["//visibility:public"])',
            "",
            "alias(",
            '    name = "python",',
            '    actual = "@python//:inventory",',
            ")",
            "",
            "alias(",
            '    name = "sphinx",',
            '    actual = "@sphinx//:inventory",',
            ")",
            "",
        ]),
    )
    env.expect.that_collection(rctx.repo_metadata_calls).contains_exactly([
        {"reproducible": True},
    ])
    env.expect.that_bool(result.metadata["reproducible"]).equals(True)

_tests.append(_test_hub_repo_impl)

def _test_hub_repo_impl_empty(env):
    rctx = mocks.rctx(attr = {"inventories": []})
    sphinx_inventories_hub_repo_testing.impl(rctx)

    env.expect.that_str(rctx.mock_files["BUILD.bazel"]).equals(
        "\n".join([
            "# Generated by sphinx_inventories_hub_repo",
            'package(default_visibility = ["//visibility:public"])',
            "",
        ]),
    )

_tests.append(_test_hub_repo_impl_empty)

def _test_hub_repo_impl_without_repo_metadata(env):
    rctx = mocks.rctx(
        attr = {"inventories": []},
        with_repo_metadata = False,
    )
    result = sphinx_inventories_hub_repo_testing.impl(rctx)

    env.expect.that_bool(result == None).equals(True)
    env.expect.that_collection(rctx.repo_metadata_calls).contains_exactly([])

_tests.append(_test_hub_repo_impl_without_repo_metadata)

def _test_extension_creates_repos_and_hub(env):
    mctx = mocks.mctx(
        mocks.module(
            "root",
            is_root = True,
            download = [
                mocks.tag(
                    cache_key_env = "SPHINXDOCS_INVENTORY_CACHE_KEY",
                    name = "sphinx",
                    sha256 = "",
                    urls = ["https://www.sphinx-doc.org/en/master/objects.inv"],
                ),
                mocks.tag(
                    cache_key_env = "",
                    name = "python",
                    sha256 = "abc123",
                    urls = [
                        "https://mirror.example.com/python.inv",
                        "https://docs.python.org/3/objects.inv",
                    ],
                ),
            ],
        ),
        mocks.module(
            "dep_mod",
            download = [
                mocks.tag(
                    cache_key_env = "",
                    name = "python",
                    sha256 = "abc123",
                    urls = [
                        "https://mirror.example.com/python.inv",
                        "https://docs.python.org/3/objects.inv",
                    ],
                ),
            ],
        ),
    )
    inventory_repo = mocks.repo()
    hub_repo = mocks.repo()

    result = inventories_extension_testing.impl(
        mctx,
        _repo_rule = inventory_repo.rule,
        _hub_repo_rule = hub_repo.rule,
    )

    env.expect.that_collection(inventory_repo.calls).contains_exactly([
        {
            "cache_key_env": "",
            "name": "python",
            "sha256": "abc123",
            "urls": [
                "https://mirror.example.com/python.inv",
                "https://docs.python.org/3/objects.inv",
            ],
        },
        {
            "cache_key_env": "SPHINXDOCS_INVENTORY_CACHE_KEY",
            "name": "sphinx",
            "sha256": "",
            "urls": ["https://www.sphinx-doc.org/en/master/objects.inv"],
        },
    ]).in_order()
    env.expect.that_collection(hub_repo.calls).contains_exactly([
        {
            "inventories": ["python", "sphinx"],
            "name": "sphinx_inventories",
        },
    ])
    env.expect.that_collection(mctx.extension_metadata_calls).contains_exactly([
        {"reproducible": True},
    ])
    env.expect.that_bool(result.metadata["reproducible"]).equals(True)

_tests.append(_test_extension_creates_repos_and_hub)

def _test_extension_without_extension_metadata(env):
    mctx = mocks.mctx(
        mocks.module("root", is_root = True, download = []),
        with_extension_metadata = False,
    )
    inventory_repo = mocks.repo()
    hub_repo = mocks.repo()

    result = inventories_extension_testing.impl(
        mctx,
        _repo_rule = inventory_repo.rule,
        _hub_repo_rule = hub_repo.rule,
    )

    env.expect.that_bool(result == None).equals(True)
    env.expect.that_collection(inventory_repo.calls).contains_exactly([])
    env.expect.that_collection(hub_repo.calls).contains_exactly([
        {"inventories": [], "name": "sphinx_inventories"},
    ])

_tests.append(_test_extension_without_extension_metadata)

def _test_extension_first_definition_wins(env):
    modules = [
        mocks.module(
            "mod_a",
            is_root = True,
            download = [
                mocks.tag(
                    cache_key_env = "FIRST_ENV",
                    name = "python",
                    sha256 = "firstsha",
                    urls = ["https://docs.python.org/3/objects.inv"],
                ),
            ],
        ),
        mocks.module(
            "mod_b",
            download = [
                mocks.tag(
                    cache_key_env = "SECOND_ENV",
                    name = "python",
                    sha256 = "secondsha",
                    urls = ["https://docs.python.org/3.13/objects.inv"],
                ),
            ],
        ),
    ]
    errors = []
    collected = inventories_extension_testing.collect_inventories(
        modules,
        _fail = errors.append,
    )

    env.expect.that_collection(errors).contains_exactly([])
    env.expect.that_collection(collected.keys()).contains_exactly(["python"])
    env.expect.that_collection(collected["python"].urls).contains_exactly([
        "https://docs.python.org/3/objects.inv",
    ])
    env.expect.that_str(collected["python"].sha256).equals("firstsha")
    env.expect.that_str(collected["python"].cache_key_env).equals("FIRST_ENV")

_tests.append(_test_extension_first_definition_wins)

def _test_extension_rejects_invalid_names(env):
    cases = [
        ("", "inventory name must not be empty"),
        ("sphinx_inventories", "conflicts with the hub repository name"),
    ]
    for bad_name, expected_msg in cases:
        modules = [
            mocks.module(
                "mod_a",
                download = [
                    mocks.tag(
                        cache_key_env = "",
                        name = bad_name,
                        sha256 = "",
                        urls = ["https://docs.python.org/3/objects.inv"],
                    ),
                ],
            ),
        ]
        errors = []
        collected = inventories_extension_testing.collect_inventories(
            modules,
            _fail = errors.append,
        )

        env.expect.that_bool(collected == None).equals(True)
        env.expect.that_int(len(errors)).equals(1)
        if errors:
            env.expect.that_str(errors[0]).contains(expected_msg)

_tests.append(_test_extension_rejects_invalid_names)

def _test_extension_rejects_empty_urls(env):
    modules = [
        mocks.module(
            "mod_a",
            download = [
                mocks.tag(
                    cache_key_env = "",
                    name = "python",
                    sha256 = "",
                    urls = [],
                ),
            ],
        ),
    ]
    errors = []
    collected = inventories_extension_testing.collect_inventories(
        modules,
        _fail = errors.append,
    )

    env.expect.that_bool(collected == None).equals(True)
    env.expect.that_int(len(errors)).equals(1)
    if errors:
        env.expect.that_str(errors[0]).contains(
            "must specify at least one URL",
        )

_tests.append(_test_extension_rejects_empty_urls)

def sphinx_inventory_repo_test_suite(name):
    test_suite(name = name, basic_tests = _tests)
