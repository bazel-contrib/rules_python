"""Implementation of the Sphinx intersphinx inventories module extension."""

load(":sphinx_inventories_hub_repo.bzl", "sphinx_inventories_hub_repo")
load(":sphinx_inventory_repo.bzl", "sphinx_inventory_repo")

_HUB_NAME = "sphinx_inventories"

_download = tag_class(
    doc = """
Declare a Sphinx intersphinx inventory file to download.

Creates a repository named `<name>` containing the downloaded `objects.inv`
file (exposed as `@<name>//:inventory`) and an alias
`@sphinx_inventories//:<name>` in the hub repository. If multiple modules
declare the same `name`, the first declaration wins.

:::{versionadded} VERSION_NEXT_FEATURE
:::
""",
    attrs = {
        "cache_key_env": attr.string(
            doc = """
Optional environment variable name read via `rctx.getenv()` when `sha256` is
omitted (for example, `"SPHINXDOCS_INVENTORY_CACHE_KEY"`). Pass a date bucket
via `--repo_env` to share cached copies across CI runs and refresh periodically.
Ignored when `sha256` is set.
""",
        ),
        "name": attr.string(
            mandatory = True,
            doc = """
Name of the repository to create for this inventory and of the alias target
exposed in the `@sphinx_inventories` hub repository (for example, `"python"`
creates repo `@python` and alias `@sphinx_inventories//:python`).
""",
        ),
        "sha256": attr.string(
            doc = """
Optional expected SHA-256 hex digest of the inventory file. Omit for rolling
documentation URLs whose inventory files update frequently.
""",
        ),
        "urls": attr.string_list(
            allow_empty = False,
            mandatory = True,
            doc = """
URLs of the Sphinx inventory file to download, tried in order until one
succeeds (for example, `["https://docs.python.org/3/objects.inv"]`).
""",
        ),
    },
)

def _validate_inventory_name(name, module_name, _fail = fail):
    """Validates an inventory alias name.

    Args:
        name: {type}`str` inventory name declared on a `download` tag.
        module_name: {type}`str` name of the module declaring the tag.
        _fail: {type}`callable` injectable fail function for testing.

    Returns:
        {type}`bool` True if `name` is valid, False after calling `_fail`.
    """
    if not name:
        _fail(
            "inventory name must not be empty in module {}".format(
                repr(module_name),
            ),
        )
        return False

    if name == _HUB_NAME:
        _fail(
            (
                "inventory name {} in module {} conflicts with the hub " +
                "repository name"
            ).format(
                repr(name),
                repr(module_name),
            ),
        )
        return False

    return True

def _collect_inventories(modules, _fail = fail):
    """Collects and validates inventory declarations across Bzlmod modules.

    If multiple declarations share a `name`, the first declaration is kept.

    Args:
        modules: {type}`list[module]` Bzlmod module objects with `name` and
            `tags.download` attributes.
        _fail: {type}`callable` injectable fail function for testing.

    Returns:
        {type}`dict[str, struct] | None` mapping inventory name to
        `struct(urls, sha256, cache_key_env)`, or `None` after calling `_fail`.
    """
    collected = {}
    for mod in modules:
        for tag in mod.tags.download:
            if not _validate_inventory_name(tag.name, mod.name, _fail = _fail):
                return None

            urls = list(tag.urls)
            if not urls:
                _fail(
                    (
                        "inventory {} in module {} must specify at least " +
                        "one URL"
                    ).format(
                        repr(tag.name),
                        repr(mod.name),
                    ),
                )
                return None

            if tag.name in collected:
                continue

            collected[tag.name] = struct(
                # str: Optional env var name supplying an unpinned cache key.
                cache_key_env = tag.cache_key_env,
                # str: Optional SHA-256 hex digest (empty string if unpinned).
                sha256 = tag.sha256,
                # list[str]: Download URLs for the Sphinx inventory file.
                urls = urls,
            )
    return collected

def _inventories_impl(
        mctx,
        _repo_rule = sphinx_inventory_repo,
        _hub_repo_rule = sphinx_inventories_hub_repo,
        _fail = fail):
    collected = _collect_inventories(mctx.modules, _fail = _fail)
    if collected == None:
        return None

    repo_names = []
    for name in sorted(collected.keys()):
        spec = collected[name]
        _repo_rule(
            name = name,
            cache_key_env = spec.cache_key_env,
            sha256 = spec.sha256,
            urls = spec.urls,
        )
        repo_names.append(name)

    _hub_repo_rule(
        name = _HUB_NAME,
        inventories = repo_names,
    )

    if hasattr(mctx, "extension_metadata"):
        return mctx.extension_metadata(reproducible = True)
    return None

inventories = module_extension(
    doc = """
Bzlmod extension to fetch Sphinx intersphinx inventory (`objects.inv`) files.

Collects `download` tags across modules, creates one repository named `<name>`
per inventory so each file is fetched lazily and cached independently, and
exposes them as aliases in the `@sphinx_inventories` hub repository.

Example in `MODULE.bazel`:

```starlark
sphinx_inventories = use_extension(
    "@sphinxdocs//sphinxdocs/extensions:inventories.bzl",
    "inventories",
    dev_dependency = True,
)
sphinx_inventories.download(
    name = "python",
    urls = ["https://docs.python.org/3/objects.inv"],
)
use_repo(sphinx_inventories, "sphinx_inventories")
```

Then wire `@sphinx_inventories//:python` into `sphinx_docs.renamed_srcs` and
point `intersphinx_mapping` in `conf.py` to the local file name.

:::{versionadded} VERSION_NEXT_FEATURE
:::
""",
    implementation = _inventories_impl,
    tag_classes = {
        "download": _download,
    },
)

inventories_extension_testing = struct(
    # callable: Function to collect and deduplicate inventory tags.
    collect_inventories = _collect_inventories,
    # str: Name of the generated hub repository.
    hub_name = _HUB_NAME,
    # callable: Module extension implementation with injectable repo rules.
    impl = _inventories_impl,
)
