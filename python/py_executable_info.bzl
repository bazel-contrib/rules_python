# LINT.IfChange(explicit_symlink)
"""Provider for executable-specific information.

The `PyExecutableInfo` provider contains information about an executable that
isn't otherwise available from its public attributes or other providers.

It exposes information primarily useful for consumers to package the executable,
or derive a new executable from the base binary.

::::{bzl:typedef} ExplicitSymlink

A runfile that should be created as a symlink pointing to a specific location.

This is only used on Windows, where Bazel does not preserve `declare_symlink`
with relative paths.

:::{bzl:field} files
:type: depset[File]

Files that should be included if this symlink is used.
:::

:::{bzl:field} link_to_path
:type: str

Runfiles-root-relative path the symlink should point to.
:::

:::{bzl:field} runfiles_path
:type: str

Runfiles-root-relative path for the symlink.
:::

:::{bzl:field} venv_path
:type: str

Venv-root-relative path for the symlink.
:::

::::
"""
# LINT.ThenChange(//python/private/common.bzl:explicit_symlink)

load("//python/private:py_executable_info.bzl", _PyExecutableInfo = "PyExecutableInfo")

PyExecutableInfo = _PyExecutableInfo
