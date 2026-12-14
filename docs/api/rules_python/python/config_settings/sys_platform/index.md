:::{default-domain} bzl
:::
:::{bzl:currentfile} //python/config_settings/sys_platform:BUILD.bazel
:::

# //python/config_settings/sys_platform

The targets in this package are named after the values of the `sys_platform`
[environment
marker](https://packaging.python.org/en/latest/specifications/dependency-specifiers/#environment-markers),
e.g. `:linux`, `:darwin` or `:win32`. Each of them matches the target platforms
with the `@platforms//os` constraint of the OS where Python reports that value,
so they can be used as `select()` keys.

:::{seealso}
The [`//python/config_settings/platform_machine`](../platform_machine/index)
package for the values that depend on the CPU.
:::

:::{versionadded} VERSION_NEXT_FEATURE
:::

<!-- LINT.IfChange(sys_platform_targets) -->
::::{bzl:target} android

Matches the platforms with the `@platforms//os:android` OS.
::::

::::{bzl:target} darwin

Matches the platforms with the `@platforms//os:osx` OS.
::::

::::{bzl:target} emscripten

Matches the platforms with the `@platforms//os:emscripten` OS.
::::

::::{bzl:target} freebsd

Matches the platforms with the `@platforms//os:freebsd` OS.
::::

::::{bzl:target} ios

Matches the platforms with the `@platforms//os:ios` OS.
::::

::::{bzl:target} linux

Matches the platforms with the `@platforms//os:linux` OS.
::::

::::{bzl:target} openbsd

Matches the platforms with the `@platforms//os:openbsd` OS.
::::

::::{bzl:target} wasi

Matches the platforms with the `@platforms//os:wasi` OS.
::::

::::{bzl:target} win32

Matches the platforms with the `@platforms//os:windows` OS.
::::
<!-- LINT.ThenChange(//python/private/pypi/pep508_env.bzl:sys_platform_values) -->
