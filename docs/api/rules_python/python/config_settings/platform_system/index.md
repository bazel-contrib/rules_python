:::{default-domain} bzl
:::
:::{bzl:currentfile} //python/config_settings/platform_system:BUILD.bazel
:::

# //python/config_settings/platform_system

The targets in this package are named after the values of the `platform_system`
[environment
marker](https://packaging.python.org/en/latest/specifications/dependency-specifiers/#environment-markers),
e.g. `:Linux`, `:Darwin` or `:Windows`. Each of them matches the target
platforms with the `@platforms//os` constraint of the OS where Python reports
that value, so they can be used as `select()` keys.

:::{seealso}
The [`//python/config_settings/platform_machine`](../platform_machine/index)
package for the values that depend on the CPU.
:::

:::{versionadded} VERSION_NEXT_FEATURE
:::

<!-- LINT.IfChange(platform_system_targets) -->
::::{bzl:target} Android

Matches the platforms with the `@platforms//os:android` OS.
::::

::::{bzl:target} Darwin

Matches the platforms with the `@platforms//os:osx` OS.
::::

::::{bzl:target} FreeBSD

Matches the platforms with the `@platforms//os:freebsd` OS.
::::

::::{bzl:target} Linux

Matches the platforms with the `@platforms//os:linux` OS.
::::

::::{bzl:target} NetBSD

Matches the platforms with the `@platforms//os:netbsd` OS.
::::

::::{bzl:target} OpenBSD

Matches the platforms with the `@platforms//os:openbsd` OS.
::::

::::{bzl:target} Windows

Matches the platforms with the `@platforms//os:windows` OS.
::::

::::{bzl:target} iOS

Matches the platforms with the `@platforms//os:ios` OS.
::::
<!-- LINT.ThenChange(//python/private/pypi/pep508_env.bzl:platform_system_values) -->
