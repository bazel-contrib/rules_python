:::{default-domain} bzl
:::
:::{bzl:currentfile} //python/config_settings/platform_machine:BUILD.bazel
:::

# //python/config_settings/platform_machine

The targets in this package are named after the values of the
`platform_machine` [environment
marker](https://packaging.python.org/en/latest/specifications/dependency-specifiers/#environment-markers).
Each of them matches the target platforms where Python reports that value, so
they can be used as `select()` keys.

The value does not only depend on the CPU, the same hardware has a different
name on each OS. A target does not match the platforms that use a different
value for the same CPU, e.g. `:aarch64` does not match macOS or Windows.

| CPU | Linux | macOS and iOS | Windows | other OSes |
|---|---|---|---|---|
| `@platforms//cpu:aarch64` | `aarch64` | `arm64` | `ARM64` | `aarch64` |
| `@platforms//cpu:x86_64` | `x86_64` | `x86_64` | `AMD64` | `x86_64` |
| `@platforms//cpu:x86_32` | `i686` | `x86_32` | `x86` | `x86_32` |
| `@platforms//cpu:armv7` | `armv7l` | `armv7` | `armv7` | `armv7` |

The name of the CPU in `@platforms//cpu` is the value for all of the other
CPUs, e.g. `:ppc64le`, `:riscv64` or `:s390x`.

The same values are used when the environment markers of the PyPI packages are
evaluated, see {attr}`pip.default.env`.

:::{versionadded} VERSION_NEXT_FEATURE
:::

::::{bzl:target} AMD64

Matches the Windows platforms with the `@platforms//cpu:x86_64` CPU.
::::

::::{bzl:target} ARM64

Matches the Windows platforms with the `@platforms//cpu:aarch64` CPU.
::::

::::{bzl:target} aarch64

Matches the platforms with the `@platforms//cpu:aarch64` CPU, except for
macOS, iOS and Windows.
::::

::::{bzl:target} arm64

Matches the macOS and iOS platforms with the `@platforms//cpu:aarch64` CPU.
::::

::::{bzl:target} armv7l

Matches the Linux platforms with the `@platforms//cpu:armv7` CPU.
::::

::::{bzl:target} i686

Matches the Linux platforms with the `@platforms//cpu:x86_32` CPU.
::::

::::{bzl:target} x86

Matches the Windows platforms with the `@platforms//cpu:x86_32` CPU.
::::

::::{bzl:target} x86_64

Matches the platforms with the `@platforms//cpu:x86_64` CPU, except for
Windows.
::::
