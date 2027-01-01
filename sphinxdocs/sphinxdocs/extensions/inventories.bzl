"""Bzlmod module extension for fetching Sphinx intersphinx inventories.

:::{versionadded} VERSION_NEXT_FEATURE
:::
"""

load(
    "//sphinxdocs/private:inventories_extension.bzl",
    _inventories = "inventories",
)

inventories = _inventories
