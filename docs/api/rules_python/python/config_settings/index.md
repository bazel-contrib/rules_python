:::{default-domain} bzl
:::
:::{bzl:currentfile} //python/config_settings:BUILD.bazel
:::

# //python/config_settings

::::{bzl:flag} add_srcs_to_runfiles
Determines if the `srcs` of targets are added to their runfiles.

More specifically, the sources added to runfiles are the `.py` files in `srcs`.
If precompiling is performed, it is the `.py` files that are kept according
to {obj}`precompile_source_retention`.

Values:
* `auto`: (default) Automatically decide the effective value; the current
  behavior is `disabled`.
* `disabled`: Don't add `srcs` to a target's runfiles.
* `enabled`:  Add `srcs` to a target's runfiles.
:::{versionadded} 0.37.0
:::
:::{deprecated} 0.37.0
This is a transition flag and will be removed in a subsequent release.
:::
::::

::::{bzl:flag} build_python_zip
:scope: universal

Controls if a `py_binary/py_test` output is a self-executable zipapp.

When enabled, the output of `py_binary` or `py_test` targets will be a
self-executable zipapp.

:::{note}
This affects _all_ `py_binary` and `py_test` targets in the build, not
only the target(s) specified on the command line.
:::

Values:
* `true`
* `false`

This flag replaces the Bazel builtin `--build_python_zip` flag.

:::{versionadded} 1.7.0
:::
::::

::::{bzl:flag} coverage
A target that provides the `coverage` package used by `bazel coverage`, e.g.
`@pypi//coverage`.

This flag is roughly equivalent to putting a target in `deps` when coverage is
collected. It allows using the version of `coverage` locked in the requirements,
together with plugins and a `.coveragerc`, without having to modify the deps of
the executables (`py_binary`, `py_test`) or the Python toolchains.

* Must provide {obj}`PyInfo`.
* It is only added when coverage is collected, and only for the target config,
  i.e. build tools don't have it added. It isn't fetched for regular builds.
* The `.coveragerc` files in its runfiles, e.g. from the `data` of a
  `py_library`, are merged. See {ref}`coverage-from-pypi`.
* It can be set for a single target with the `config_settings` attribute.

If this flag isn't set, then the `coverage_tool` of the Python runtime is used.

:::{versionadded} VERSION_NEXT_FEATURE
:::
::::

::::{bzl:flag} debugger
A target for providing a custom debugger dependency.

This flag is roughly equivalent to putting a target in `deps`. It allows
injecting a dependency into executables (`py_binary`, `py_test`) without having
to modify their deps. The expectation is it points to a target that provides an
alternative debugger (pudb, winpdb, debugpy, etc).

* Must provide {obj}`PyInfo`.
* This dependency is only used for the target config, i.e. build tools don't
  have it added.

:::{note}
Setting this flag adds the debugger dependency, but doesn't automatically set
`PYTHONBREAKPOINT` to change `breakpoint()` behavior.
:::

:::{versionadded} 1.9.0
:::
::::

::::{bzl:flag} experimental_python_import_all_repositories
:scope: universal

Controls whether repository directories are added to the import path.

When enabled, the top-level directories in the runfiles root directory (which
are presumbed to be repository directories) are added to the Python import
search path.

It's recommended to set this to **`false`** to avoid external dependencies
unexpectedly interferring with import searching.

Values;
* `true` (default)
* `false`

This flag replaces the Bazel builtin
`--experimental_python_import_all_repositories` flag.

:::{versionadded} 1.7.0
:::
::::

::::{bzl:flag} python_path
:scope: universal

A fallback path to use for Python for particular legacy Windows-specific code
paths.

Deprecated, do not use. This flag is largely a no-op and was replaced by
toolchains. It only remains for some legacy Windows code-paths that will
be removed.

This flag replaces the Bazel builtin `--python_path` flag.

:::{deprecated} 1.7.0
Use toolchains instead.
:::

:::{versionadded} 1.7.0
:::
::::

:::{bzl:flag} python_version
:scope: universal

Determines the default hermetic Python toolchain version. This can be set to
one of the values that `rules_python` maintains.
:::

:::{bzl:target} python_version_major_minor
Parses the value of the `python_version` and transforms it into a `X.Y` value.
:::

::::{bzl:flag} incompatible_default_to_explicit_init_py
:scope: universal

Controls if missing `__init__.py` files are generated or not.

If false, `py_binary` and `py_test` will, for every `*.py` and `*.so` file,
create `__init__.py` files for the containing directory, and all parent
directories, that do not already have an `__init__.py` file. If true, this
behavior is disabled.

It's recommended to disable this behavior to avoid surprising import effects
from directories being importable when they otherwise wouldn't be, and for
how it can interfere with implicit namespace packages.

Values:
* `true`: do not generate missing `__init__.py` files
* `false` (default): generate missing `__init__.py` files

This flag replaces the Bazel builtin
`--incompatible_default_to_explicit_init_py` flag.

:::{versionadded} 1.7.0
:::
::::

:::{bzl:target} is_python_*
config_settings to match Python versions

The name pattern is `is_python_X.Y` (to match major.minor) and `is_python_X.Y.Z`
(to match major.minor.patch).

Note that the set of available targets depends on the configured
`TOOL_VERSIONS`. Versions may not always be available if the root module has
customized them, or as older Python versions are removed from rules_python's set
of builtin, known versions.

If you need to match a version that isn't present, then you have two options:
1. Manually define a `config_setting` and have it match {obj}`--python_version`
   or {obj}`python_version_major_minor`. This works best when you don't control the
   root module, or don't want to rely on the MODULE.bazel configuration. Such
   a config settings would look like:
   ```
   # Match any 3.5 version
   config_setting(
       name = "is_python_3.5",
       flag_values = {
           "@rules_python//python/config_settings:python_version_major_minor": "3.5",
       }
   )
   # Match exactly 3.5.1
   config_setting(
       name = "is_python_3.5.1",
       flag_values = {
           "@rules_python//python/config_settings:python_version": "3.5.1",
       }
   )
   ```

2. Use {obj}`python.single_version_override` to re-introduce the desired version so
   that the corresponding `//python/config_setting:is_python_XXX` target is
   generated.
:::

::::{bzl:flag} exec_tools_toolchain
Determines if the {obj}`exec_tools_toolchain_type` toolchain is enabled.

:::{note}
* Note that this only affects the rules_python generated toolchains.
:::

Values:

* `enabled`: Allow matching of the registered toolchains at build time.
* `disabled`: Prevent the toolchain from being matched at build time.

:::{versionadded} 0.33.2
:::
::::

::::{bzl:flag} precompile
Determines if Python source files should be compiled at build time.

:::{note}
The flag value is overridden by the target level {attr}`precompile` attribute,
except for the case of `force_enabled` and `forced_disabled`.
:::

Values:

* `auto`: (default) Automatically decide the effective value based on environment,
  target platform, etc.
* `enabled`: Compile Python source files at build time.
* `disabled`: Don't compile Python source files at build time.
* `force_enabled`: Like `enabled`, except overrides target-level setting. This
  is mostly useful for development, testing enabling precompilation more
  broadly, or as an escape hatch if build-time compiling is not available.
* `force_disabled`: Like `disabled`, except overrides target-level setting. This
  is useful useful for development, testing enabling precompilation more
  broadly, or as an escape hatch if build-time compiling is not available.
:::{versionadded} 0.33.0
:::
:::{versionchanged} 0.37.0
The `if_generated_source` value was removed
:::
::::

::::{bzl:flag} precompile_source_retention
Determines, when a source file is compiled, if the source file is kept
in the resulting output or not.

:::{note}
This flag is overridden by the target level `precompile_source_retention`
attribute.
:::

Values:

* `auto`: (default) Automatically decide the effective value based on environment,
  target platform, etc.
* `keep_source`: Include the original Python source.
* `omit_source`: Don't include the orignal py source.

:::{versionadded} 0.33.0
:::
:::{versionadded} 0.36.0
The `auto` value
:::
:::{versionchanged} 0.37.0
The `omit_if_generated_source` value was removed
::::

::::{bzl:flag} pyi_deps_to_runfiles
Controls whether dependencies listed in `pyi_deps` are propagated to runtime
runfiles.

Values:

* `auto`: (default) Automatically decide the effective value based on the
  compilation mode. In `opt` and standard builds, `pyi_deps` are pruned from
  runtime runfiles.
* `yes`: Propagate `pyi_deps` into runtime runfiles (legacy behavior).
* `no`: Do not propagate `pyi_deps` into runtime runfiles.

:::{versionadded} 2.5.0
:::
::::

::::{bzl:flag} validate_test_main
Determines if `py_test` runs a build-time validation that its main module
actually runs tests.

A common `py_test` pitfall is to define test classes or functions but forget
to add code that runs them (for example, assuming `py_test` automatically
invokes `unittest` or `pytest`). When that happens, the test does nothing and
silently passes.

When enabled, a validation action statically analyzes the main module and
fails the build if it defines test classes or functions but its top-level body
is "inert" -- i.e. it only contains definitions, imports, assignments, and
docstrings, with nothing that actually runs tests (such as an
`if __name__ == "__main__":` guard that invokes a test runner).

A module that defines no classes or functions at all (for example, one that
only imports other modules) is always allowed, since it isn't the
"defined some tests but forgot to run them" case this check targets.

This is only applicable to `py_test` targets that have a `main` source file;
targets using `main_module` are not checked.

Values:

* `auto`: (default) Automatically decide the effective value; the current
  behavior is `disabled`.
* `enabled`: Run the validation action.
* `disabled`: Don't run the validation action.

:::{note}
Enabling this requires the exec tools toolchain (with an exec interpreter) to
be registered, which is the case for the default hermetic toolchains.
:::

:::{versionadded} 2.3.0
:::
::::

::::{bzl:flag} py_linux_libc
Set what libc is used for the target platform. This will affect which whl binaries will be pulled and what toolchain will be auto-detected. Currently `rules_python` only supplies toolchains compatible with `glibc`.

Values:
* `glibc`: Use `glibc`, default.
* `muslc`: Use `muslc`.
:::{versionadded} 0.33.0
:::
::::

::::{bzl:flag} unavailable_package_mode
Set what happens with the targets of a PyPI package that has no wheel for a
platform and Python version that its hub is configured for, see
{ref}`unavailable-packages`. This applies to the `pip.parse` hubs and to the
`multi_pip_parse` hubs in `WORKSPACE`. The values are the same as of the
`unavailable_package_mode` flag of `rules_pycross`.

Values:
* `incompatible`: The targets are incompatible with the target platform, so
  wildcard patterns, such as `bazel build //...` and `bazel test //...`, skip
  the targets that depend on them and building them explicitly is an error.
  This is the default.
* `fail_at_execution`: The targets are analysed, so `bazel cquery` and the
  aspects work, and building anything that needs the files of the package,
  e.g. a binary or a test, fails with an error that explains why.

A platform or a Python version that the hub is not configured for at all is
an analysis error with both of the values.

:::{caution}
With `incompatible`, wildcard patterns silently skip building and running the
affected tests. To catch this, use `fail_at_execution` or request the tests
explicitly, without `--skip_incompatible_explicit_targets`.
:::

:::{versionadded} VERSION_NEXT_FEATURE
:::
::::

::::{bzl:flag} py_freethreaded
Set whether to use an interpreter with the experimental freethreaded option set to true.

Values:
* `no`: Use regular Python toolchains, default.
* `yes`: Use the experimental Python toolchain with freethreaded compile option enabled.
:::{versionadded} 0.38.0
:::
::::

::::{bzl:flag} py_pbs_distribution
Set which python-build-standalone archive the hermetic Python toolchains use.

Values:
* `auto`: Let `rules_python` choose; currently the same as `install_only`,
  default.
* `install_only`: Use the runtime with debug symbols.
* `install_only_stripped`: Use the runtime without debug symbols, which is
  substantially smaller.
* `full`: Use the runtime that also includes build artifacts.

If a Python version or platform has no archive of the selected kind, the
`install_only` archive is used instead.

See {ref}`Selecting the runtime archive <selecting-the-runtime-archive>` for
details.

:::{versionadded} 2.5.0
:::
::::

::::{bzl:flag} pip_env_marker_config
The target that provides the values for pip env marker evaluation.

Default: `//python/config_settings:_pip_env_marker_default_config`

This flag points to a target providing {obj}`EnvMarkerInfo`, which determines
the values used when environment markers are resolved at build time.

:::{versionadded} 1.5.0
:::
::::

::::{bzl:flag} pip_whl_osx_version
Set the minimum `osx` version that the `py_binary` using `whl` distributions from a PyPI index should support.

Values:
* `""`: Select the lowest available version of each wheel giving you the maximum compatibility. This is the default.
* `X.Y`: The string representation of the MacOS version. The allowed values depend on the `requirements.txt` lock file contents.

:::{versionadded} 0.33.0
:::
::::

::::{bzl:flag} pypi_default_extras
The extras that the default targets of the packages in the PyPI hubs have,
e.g. `@pypi//foo`, `@pypi//foo:pkg` and `@pypi//foo:whl`.

Values:
* `locked`: (default) The extras that the lock file requests for the package
  on the target platform.
* `none`: No extras, the same as `@pypi//foo:[]`. Depend on the
  `@pypi//foo:[extra]` targets to use the extras.

See {ref}`default-extras` for an example. The default may change to `none` in
`rules_python` 3.0.

:::{versionadded} VERSION_NEXT_FEATURE
:::
::::


::::

:::{flag} venvs_site_packages

Determines if libraries use a site-packages layout for their files.

Note this flag only affects PyPI dependencies of `--bootstrap_impl=script` binaries

:::{include} /_includes/experimental_api.md
:::


Values:
* `no` (default): Make libraries importable by adding to `sys.path`
* `yes`: Make libraries importable by creating paths in a binary's site-packages directory.
::::

::::{bzl:flag} bootstrap_impl
Determine how programs implement their startup process.

Values:
* `system_python`: (default) Use a bootstrap that requires a system Python available
  in order to start programs. This requires
  {obj}`PyRuntimeInfo.bootstrap_template` to be a Python program.
* `script`: Use a bootstrap that uses an arbitrary executable script (usually a
  shell script) instead of requiring it be a Python program.

:::{note}
The `script` bootstrap requires the toolchain to provide the `PyRuntimeInfo`
provider from `rules_python`. This loosely translates to using Bazel 7+ with a
toolchain created by rules_python. Most notably, WORKSPACE builds default to
using a legacy toolchain built into Bazel itself which doesn't support the
script bootstrap. If not available, the `system_python` bootstrap will be used
instead.
:::

:::{seealso}
{obj}`PyRuntimeInfo.bootstrap_template` and
{obj}`PyRuntimeInfo.stage2_bootstrap_template`
:::

:::{versionadded} 0.33.0
:::

::::

::::{bzl:flag} current_config
Fail the build if the current build configuration does not match the
{obj}`pip.parse` defined wheels.

Values:
* `fail`: Will fail in the build action ensuring that we get the error
  message no matter the action cache.
* ``: (empty string) The default value, that will just print a warning.

:::{seealso}
{obj}`pip.parse`
:::

:::{versionadded} 1.1.0
:::

::::

::::{bzl:flag} venv
Determines which PyPI repository hub is used when resolving package dependencies.

This flag is transitioned on automatically by executable targets (`py_binary`, `py_test`)
to select the appropriate concrete PyPI hub (e.g., when fallback or disjoint packages exist across multiple hubs).

Values:
* `auto`: (default) Resolves dependencies using the fallback or first available hub.
* `<hub_name>`: Explicitly forces resolution of packages from the
  specified concrete PyPI hub (corresponding to a
  {obj}`pip.parse.hub_name` value).

:::{versionadded} 2.2.0
:::
::::

::::{bzl:flag} venvs_use_declare_symlink
:scope: universal

Determines if relative symlinks are created using `declare_symlink()` at build
time.

This is only intended to work around
[#2489](https://github.com/bazel-contrib/rules_python/issues/2489), where some
packaging rules don't support `declare_symlink()` artifacts.

Values:
* `yes`: Use `declare_symlink()` and create relative symlinks at build time.
* `no`: Do not use `declare_symlink()`. Instead, the venv will be created at
  runtime.

:::{seealso}
{envvar}`RULES_PYTHON_EXTRACT_ROOT` for customizing where the runtime venv
is created.
:::

:::{versionadded} 1.2.0
:::
::::


## Removed Flags

:::{versionremoved} 2.1.0
The following flags were removed:

* `pip_whl`
* `pip_whl_osx_arch`
* `pip_whl_glibc_version`
* `pip_whl_muslc_version`
:::

