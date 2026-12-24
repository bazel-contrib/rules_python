:::{default-domain} bzl
:::

# Building sdists in actions

When `experimental_action_install` is enabled on `pip.parse`, source
distributions (`.tar.gz` / `.zip`) are inspected statically at repository
evaluation time and compiled into wheels inside Bazel build actions
(`py_sdist_wheel`) before installation by `py_wheel_library`.

This page covers how to configure sdist builds per PyPI distribution and
when to use the available extension points and escape hatches.

## Per-distribution configuration

For most pure-Python and standard C/C++ packages, the default PEP 517
builder works out of the box. When a distribution needs extra build
dependencies, backend flags, or manual layout hints, configure them via
`pip.whl_mods` (or `package_annotation` in WORKSPACE):

- **`sdist_build_deps`**: Extra Python build-time dependencies (PEP 517
  `build-system.requires`) that are not already in your lockfile or the
  default bootstrap set (`pip`, `setuptools`, `wheel`, `packaging`, etc.).
- **`sdist_config_settings`**: PEP 517 `--config-settings` key/value
  pairs passed to the build backend (for example `cmake.define.*` for
  `scikit-build-core` or `setup-args` for `meson-python`).
- **`site_paths`**: Manual override for predicted top-level
  `site-packages/` paths when static sdist inspection cannot infer them
  (for example, packages whose layout is generated dynamically at build
  time).

```starlark
pip.whl_mods(
    hub_name = "pypi_mods",
    whl_name = "my_pkg",
    sdist_build_deps = ["@pypi//cython:pkg"],
    sdist_config_settings = {
        "cmake.define.ENABLE_FOO": "ON",
    },
    site_paths = ["my_pkg"],
)
```

## Choosing an extension point or escape hatch

Some distributions cannot be built with the default PEP 517 builder—for
example, cross-compiling `meson-python` packages, linking against
Bazel-managed C/C++ libraries, or compiling Rust extensions with vendored
Cargo crates. Choose the lightest mechanism that fits your case:

| Scenario | Mechanism | Scope |
|---|---|---|
| Standard PEP 517 backend with extra Python deps or flags | `sdist_build_deps`, `sdist_config_settings`, `site_paths` | Single distribution |
| Different build driver for one distribution (e.g. Meson cross-file or CMake toolchain wrapper) | `pip.whl_mods(sdist_builder = ...)` | Single distribution |
| Org-wide or platform-specific custom builder | `//python:sdist_builder_toolchain_type` + `py_sdist_builder_toolchain` | All sdists matching platform |
| Non-Python Bazel dependencies (C/C++ `CcInfo` libs, Rust crates via `rules_rust`, custom `py_wheel`) | `pip.whl_mods(sdist_wheel = ...)` | Single distribution |

### 1. Per-distribution custom builder (`sdist_builder`)

Use `sdist_builder` when a single distribution still builds its sdist
into a `.whl` via `py_sdist_wheel`, but needs a custom executable
builder instead of the default PEP 517 runner—for example:

- Generating a Meson `--cross-file` for cross-compiling `numpy`,
  `scipy`, or `pandas`.
- Generating a `CMAKE_TOOLCHAIN_FILE` for `scikit-build-core` packages
  like `opencv-python`.
- Wrapping `maturin` or `setuptools-rust` with custom environment or
  target flags.

`sdist_builder` overrides both any registered
`sdist_builder_toolchain_type` toolchain and the default builder for that
distribution only:

```starlark
pip.whl_mods(
    hub_name = "pypi_mods",
    whl_name = "numpy",
    sdist_builder = "//tools/sdist:meson_builder",
    sdist_config_settings = {
        "setup-args": "-Dallow-noblas=true",
    },
)
```

When `sdist_builder` is set, `rules_python` does not fail if PEP 517
`build-system.requires` packages (such as `meson-python`) are absent from
the pip hub, since the custom builder may bundle or resolve its own build
backend.

### 2. Per-distribution custom wheel target (`sdist_wheel`)

Use `sdist_wheel` when `py_sdist_wheel` itself is not expressive enough
because the build needs arbitrary Bazel dependencies or toolchains that
`py_sdist_wheel.build_deps` (which only accepts `PyInfo`) cannot carry—for
example:

- **Bazel-managed C/C++ libraries**: `lxml` linking `@libxml2` and
  `@libxslt`, `pillow` linking `@libjpeg_turbo` and `@zlib`, `psycopg2`
  linking `@libpq`, or `numpy` linking `@openblas`.
- **Rust extensions with Cargo crate dependencies**: `cryptography`,
  `pydantic-core`, or `orjson` built with `rules_rust` and vendored Cargo
  crates.
- **Native Bazel builds**: a package compiled directly with `cc_library`
  / `rust_library` / `py_library` and packaged with `py_wheel`.

`sdist_wheel` skips generating `py_sdist_wheel` for that distribution and
wires your target directly into `py_wheel_library`, `:whl_file`, and
`:whldir`. Your target can be either:

- A custom rule returning `PyBuiltWheelInfo` (from
  `//python:py_built_wheel_info.bzl`), or
- Any rule or filegroup producing a `.whl` file (such as `py_wheel`).

```starlark
# MODULE.bazel
pip.whl_mods(
    hub_name = "pypi_mods",
    whl_name = "cryptography",
    sdist_wheel = "//third_party/cryptography:wheel",
    site_paths = ["cryptography"],
)
```

All other `whl_library` targets (`:pkg`, `:srcs`, `:whl`, `:whldir`,
`:data`, `:dist_info`, entry points, and `Requires-Dist` dependency
wiring) continue to be generated automatically by `rules_python`.

`sdist_builder` and `sdist_wheel` are mutually exclusive on the same
distribution.
