"""Toolchain rule for custom Python sdist wheel builders.

:::{note}
This API is experimental and may change in future releases.
:::
"""

load(
    "//python/private/pypi:py_sdist_builder_toolchain.bzl",
    _py_sdist_builder_toolchain = "py_sdist_builder_toolchain",
)

py_sdist_builder_toolchain = _py_sdist_builder_toolchain
