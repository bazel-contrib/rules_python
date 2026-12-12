:::{default-domain} bzl
:::
:::{bzl:currentfile} //python/config_settings/platform_system:BUILD.bazel
:::

# //python/config_settings/platform_system

The targets in this package are named after the values of the
`platform_system` [environment
marker](https://packaging.python.org/en/latest/specifications/dependency-specifiers/#environment-markers),
e.g. `:Linux`, `:Darwin` or `:Windows`. Each of them matches the target
platforms with the `@platforms//os` constraint of the OS where Python
reports that value, so they can be used as `select()` keys.

:::{seealso}
The [`//python/config_settings/platform_machine`](../platform_machine/index) package for the values
that depend on the CPU.
:::

:::{versionadded} VERSION_NEXT_FEATURE
:::
