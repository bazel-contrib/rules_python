:::{default-domain} bzl
:::
:::{bzl:currentfile} //python/config_settings/platform_machine:BUILD.bazel
:::

(platform-machine-config-settings)=
# //python/config_settings/platform_machine

The targets in this package are named after the values of the
`platform_machine` [environment
marker](https://packaging.python.org/en/latest/specifications/dependency-specifiers/#environment-markers).
Each of them matches the target platforms where Python reports that value, so
they can be used as `select()` keys.

The value does not only depend on the CPU, the same hardware has a different
name on each OS. A target does not match the platforms that use a different
value for the same CPU, e.g. `:aarch64` does not match macOS or Windows.

<!-- LINT.IfChange(platform_machine_targets) -->
The values on Linux, Android, the Apple OSes and Windows:

| CPU | Linux, Android | Apple OSes | Windows |
|---|---|---|---|
| `aarch64` | `aarch64` | `arm64` | `ARM64` |
| `x86_64` | `x86_64` | `x86_64` | `AMD64` |
| `x86_32` | `i686` | `x86_32` | `x86` |
| `i386` | `i686` | `i386` | `x86` |
| `armv7`, `aarch32` | `armv7l` | CPU name | CPU name |
| `arm64e` | `arm64e` | `arm64` | `arm64e` |

The values on the BSDs and the other OSes:

| CPU | FreeBSD, OpenBSD | NetBSD | other OSes |
|---|---|---|---|
| `aarch64` | `arm64` | `evbarm` | `aarch64` |
| `x86_64` | `amd64` | `amd64` | `x86_64` |
| `x86_32` | `i386` | `i386` | `x86_32` |
| `i386` | `i386` | `i386` | `i386` |
| `armv7`, `aarch32` | CPU name | CPU name | CPU name |
| `arm64e` | `arm64e` | `arm64e` | `arm64e` |

The CPUs are the `@platforms//cpu` constraints and the Apple OSes are macOS,
iOS, tvOS, visionOS and watchOS. The name of the CPU is the value for all of
the other CPUs, e.g. `ppc64le`, `riscv64` or `s390x`.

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

::::{bzl:target} aarch32

Matches the platforms with the `@platforms//cpu:aarch32` CPU, except for
Android and Linux.
::::

::::{bzl:target} aarch64

Matches the platforms with the `@platforms//cpu:aarch64` CPU, except for
FreeBSD, NetBSD, OpenBSD, Windows, iOS, macOS, tvOS, visionOS and watchOS.
::::

::::{bzl:target} amd64

Matches the FreeBSD, NetBSD and OpenBSD platforms with the
`@platforms//cpu:x86_64` CPU.
::::

::::{bzl:target} arm64

Matches the FreeBSD and OpenBSD platforms with the `@platforms//cpu:aarch64`
CPU. Matches the iOS, macOS, tvOS, visionOS and watchOS platforms with the
`@platforms//cpu:aarch64` and `@platforms//cpu:arm64e` CPUs.
::::

::::{bzl:target} arm64_32

Matches the platforms with the `@platforms//cpu:arm64_32` CPU.
::::

::::{bzl:target} arm64e

Matches the platforms with the `@platforms//cpu:arm64e` CPU, except for iOS,
macOS, tvOS, visionOS and watchOS.
::::

::::{bzl:target} armv6-m

Matches the platforms with the `@platforms//cpu:armv6-m` CPU.
::::

::::{bzl:target} armv7

Matches the platforms with the `@platforms//cpu:armv7` CPU, except for Android
and Linux.
::::

::::{bzl:target} armv7-m

Matches the platforms with the `@platforms//cpu:armv7-m` CPU.
::::

::::{bzl:target} armv7e-m

Matches the platforms with the `@platforms//cpu:armv7e-m` CPU.
::::

::::{bzl:target} armv7e-mf

Matches the platforms with the `@platforms//cpu:armv7e-mf` CPU.
::::

::::{bzl:target} armv7k

Matches the platforms with the `@platforms//cpu:armv7k` CPU.
::::

::::{bzl:target} armv7l

Matches the Android and Linux platforms with the `@platforms//cpu:aarch32` and
`@platforms//cpu:armv7` CPUs.
::::

::::{bzl:target} armv8-m

Matches the platforms with the `@platforms//cpu:armv8-m` CPU.
::::

::::{bzl:target} cortex-r52

Matches the platforms with the `@platforms//cpu:cortex-r52` CPU.
::::

::::{bzl:target} cortex-r82

Matches the platforms with the `@platforms//cpu:cortex-r82` CPU.
::::

::::{bzl:target} evbarm

Matches the NetBSD platforms with the `@platforms//cpu:aarch64` CPU.
::::

::::{bzl:target} i386

Matches the platforms with the `@platforms//cpu:i386` CPU, except for Android,
Linux and Windows. Also matches the FreeBSD, NetBSD and OpenBSD platforms with
the `@platforms//cpu:i386` and `@platforms//cpu:x86_32` CPUs.
::::

::::{bzl:target} i686

Matches the Android and Linux platforms with the `@platforms//cpu:i386` and
`@platforms//cpu:x86_32` CPUs.
::::

::::{bzl:target} mips64

Matches the platforms with the `@platforms//cpu:mips64` CPU.
::::

::::{bzl:target} ppc

Matches the platforms with the `@platforms//cpu:ppc` CPU.
::::

::::{bzl:target} ppc32

Matches the platforms with the `@platforms//cpu:ppc32` CPU.
::::

::::{bzl:target} ppc64le

Matches the platforms with the `@platforms//cpu:ppc64le` CPU.
::::

::::{bzl:target} riscv32

Matches the platforms with the `@platforms//cpu:riscv32` CPU.
::::

::::{bzl:target} riscv64

Matches the platforms with the `@platforms//cpu:riscv64` CPU.
::::

::::{bzl:target} s390x

Matches the platforms with the `@platforms//cpu:s390x` CPU.
::::

::::{bzl:target} wasm32

Matches the platforms with the `@platforms//cpu:wasm32` CPU.
::::

::::{bzl:target} wasm64

Matches the platforms with the `@platforms//cpu:wasm64` CPU.
::::

::::{bzl:target} x86

Matches the Windows platforms with the `@platforms//cpu:i386` and
`@platforms//cpu:x86_32` CPUs.
::::

::::{bzl:target} x86_32

Matches the platforms with the `@platforms//cpu:x86_32` CPU, except for
Android, FreeBSD, Linux, NetBSD, OpenBSD and Windows.
::::

::::{bzl:target} x86_64

Matches the platforms with the `@platforms//cpu:x86_64` CPU, except for
FreeBSD, NetBSD, OpenBSD and Windows.
::::
<!-- LINT.ThenChange(//python/private/pypi/pep508_env.bzl:platform_machine_conditions) -->
