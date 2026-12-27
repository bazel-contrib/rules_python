:::{default-domain} bzl
:::

(sphinxdocs-intersphinx)=

# Hermetic Intersphinx Inventories

By default, Sphinx's `intersphinx` extension downloads external `objects.inv`
files during the Sphinx build action. In sandboxed or offline remote execution
environments, those live fetches fail or emit warnings.

The {obj}`//sphinxdocs/extensions:inventories.bzl%inventories`
Bzlmod extension moves inventory downloads into Bazel's repository phase so
Sphinx reads local files instead of performing network access during build
actions.

## Setup

### 1. Declare inventories in `MODULE.bazel`

```starlark
sphinx_inventories = use_extension(
    "@sphinxdocs//sphinxdocs/extensions:inventories.bzl",
    "inventories",
    dev_dependency = True,
)
sphinx_inventories.download(
    name = "python",
    cache_key_env = "SPHINXDOCS_INVENTORY_CACHE_KEY",
    urls = ["https://docs.python.org/3/objects.inv"],
)
use_repo(sphinx_inventories, "sphinx_inventories")
```

Each `download` tag creates a lazily fetched repository named `<name>` and
exposes an alias `@sphinx_inventories//:<name>` in the hub repository.

### 2. Pass the inventory into `sphinx_docs`

Wire the hub alias into {obj}`sphinx_docs` via `renamed_srcs`:

```starlark
sphinx_docs(
    name = "docs",
    ...
    renamed_srcs = {
        "@sphinx_inventories//:python": "python.inv",
    },
)
```

### 3. Point `intersphinx_mapping` to the local filename

In `conf.py`, pass the local filename as the second tuple element:

```python
intersphinx_mapping = {
    "python": ("https://docs.python.org/3", "python.inv"),
}
```

## Caching rolling URLs

If an inventory URL is immutable, pass `sha256` to pin the file and get full
Bazel repository and repo-contents caching.

For rolling documentation URLs whose `objects.inv` changes frequently, omit
`sha256` and set `cache_key_env` (for example,
`"SPHINXDOCS_INVENTORY_CACHE_KEY"`). CI builds can then pass a daily or weekly
UTC bucket via `--repo_env`:

```bash
bazel build \
  --repo_env="SPHINXDOCS_INVENTORY_CACHE_KEY=$(date -u +%Y-%m-%d)" \
  //docs:docs
```

When the environment variable is non-empty, Bazel caches the fetched inventory
repo in `--repo_contents_cache` and `--experimental_remote_repo_contents_cache`
under that key; when unset or empty, the repository stays non-reproducible and
only caches within the current output base.
