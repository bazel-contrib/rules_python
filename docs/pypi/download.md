:::{default-domain} bzl
:::

# Download (bzlmod)

:::{seealso}
For WORKSPACE instructions see [here](./download-workspace).
:::

To add PyPI dependencies to your `MODULE.bazel` file, use the `pip.parse`
extension and call it to create the central external repo and individual wheel
external repos. Include the toolchain extension in the `MODULE.bazel` file as shown
in the first bzlmod example above.

```starlark
pip = use_extension("@rules_python//python/extensions:pip.bzl", "pip")

pip.parse(
    hub_name = "my_deps",
    python_version = "3.13",
    requirements_lock = "//:requirements_lock_3_11.txt",
    # Or use a uv.lock file:
    # uv_lock = "//:uv.lock",
)

use_repo(pip, "my_deps")
```

For more documentation, see the Bzlmod examples under the {gh-path}`examples` folder or the documentation
for the {obj}`@rules_python//python/extensions:pip.bzl` extension.

:::note}
We are using a host-platform compatible toolchain by default to setup pip dependencies.
During the setup phase, we create some symlinks, which may be inefficient on Windows
by default. In that case use the following `.bazelrc` options to improve performance if
you have admin privileges:

    startup --windows_enable_symlinks

This will enable symlinks on Windows and help with bootstrap performance of setting up the 
hermetic host python interpreter on this platform. Linux and OSX users should see no
difference.
:::

## Interpreter selection

The {obj}`pip.parse` `bzlmod` extension by default uses the hermetic Python toolchain for the host
platform, but you can customize the interpreter using {attr}`pip.parse.python_interpreter` and
{attr}`pip.parse.python_interpreter_target`.

You can use the pip extension multiple times. This configuration will create
multiple external repos that have no relation to one another and may result in
downloading the same wheels numerous times.

(unified-pypi-hub)=
## Unified `@pypi` Hub for Multi-Hub Configurations

:::{versionadded} 2.2.0
Unified `@pypi` hub repository for Bzlmod multi-hub configurations.
:::

When you call the `pip` extension multiple times with different `hub_name`
attributes, `rules_python` automatically generates a unified `@pypi` hub
repository (unless one of your concrete hubs is explicitly named `"pypi"`).

This unified `@pypi` repository acts as a dynamic proxy that routes package
dependencies to the active concrete hub at build time. This is especially
useful in monorepos where shared library targets need to depend on PyPI
packages without knowing which specific hub or requirements lock file the
consuming binary is using.

#### Reserved `"pypi"` Hub Name

The hub name `"pypi"` is **reserved** for the automatically generated unified
hub repository. Defining a concrete hub named `"pypi"` will cause a collision.

For details on how this collision is handled and resolved via environment
variables, see the {envvar}`RULES_PYTHON_PYPI_HUB_RESERVED` documentation.

#### Configuring the Unified Hub

To configure the unified hub, define your concrete hubs as usual, and
optionally designate a default hub using the `pip.default` tag's
`default_hub` attribute:

```starlark
pip = use_extension("@rules_python//python/extensions:pip.bzl", "pip")

# Define concrete hub 'pypi_a'
pip.parse(
    hub_name = "pypi_a",
    python_version = "3.14",
    requirements_lock = "//:requirements_a.txt",
)

# Define concrete hub 'pypi_b'
pip.parse(
    hub_name = "pypi_b",
    python_version = "3.14",
    requirements_lock = "//:requirements_b.txt",
)

# Designate 'pypi_b' as the default hub for the unified '@pypi' repository
pip.default(default_hub = "pypi_b")

# Import the unified hub repository
use_repo(pip, "pypi")
```

#### Dynamic Routing at Build Time

By default, the unified `@pypi` repository will resolve packages from the
designated `default_hub`. You can dynamically switch the active hub for a build
using the `--@rules_python//python/config_settings:venv` command-line flag
or via target transitions:

```bash
# Build using packages from 'pypi_a'
bazel build --@rules_python//python/config_settings:venv=pypi_a //my:binary
```

Shared library targets can simply depend on the unified hub (e.g.,
`@pypi//numpy`), and the dependency will automatically resolve to the correct
wheel version from the active hub during the build.

To migrate a hub that used to be named `pypi`, the root module can opt into a
`requirements.bzl` in the unified hub with
`pip.default(unified_hub_requirements_bzl = True)`. It has the per-package
macros of a concrete hub's (`requirement`, `whl_requirement`, `data_requirement`
and `dist_info_requirement`), so existing
`load("@pypi//:requirements.bzl", "requirement")` calls keep working after the
rename, and `requirement("numpy")` routes through the active hub like
`@pypi//numpy`. It has no `all_requirements` or other `all_*` lists: those are
fixed at loading time, before the active hub is known, so load them from a
concrete hub instead. Prefer `@pypi//<pkg>` labels in new code.

### Declaring Abstract Dependencies (pip.dep)

:::{versionadded} 2.2.0
Declaring abstract PyPI dependencies via `pip.dep` tags.
:::

Sometimes a shared library target or a ruleset needs to depend on a PyPI
package (e.g., `@pypi//numpy`), but does not want to force a specific package
version or a concrete `requirements.txt` lock file on its consumers.

Instead of calling `pip.parse()`, the module can declare its dependency using
the `pip.dep` tag:

```starlark
pip = use_extension("@rules_python//python/extensions:pip.bzl", "pip")

# Declare an abstract dependency on 'numpy' and specify extra targets that
# are expected to be available in the package.
pip.dep(
    name = "numpy",
    extra_targets = ["extra-alias"],
)
```

This ensures that the target structure `@pypi//numpy` (and
`@pypi//numpy:extra-alias`) exists in the unified `@pypi` hub repository, so the
declaring module can compile and analyze successfully without needing any local
requirements file.

The actual concrete implementation and version of the package must be provided
by a downstream module calling `pip.parse`.

If a downstream module attempts to build a target that depends on an abstract
dependency, but has not provided a concrete implementation for it via any
`pip.parse` call, the build will fail at execution time.


As with any repository rule or extension, if you would like to ensure that `pip_parse` is
re-executed to pick up a non-hermetic change to your environment (e.g., updating your system
`python` interpreter), you can force it to re-execute by running `bazel sync --only [pip_parse
name]`.

(pip-configure)=
## Configuring the Exposed Packages (pip.configure)

By default a hub exposes all of the packages from its requirements files or
`uv.lock` file, including the transitive dependencies. A `pip.configure` tag
can limit the hub to the packages listed in a `pyproject.toml` file: the
`[project] dependencies`, `[project.optional-dependencies]` and PEP 735
`[dependency-groups]` tables.

```toml
[project]
requires-python = "==3.13.0"
dependencies = ["numpy"]

[dependency-groups]
dev = ["pytest"]
```

```starlark
pip.parse(
    hub_name = "pypi_hub",
    pyproject_toml = "//:pyproject.toml",
    requirements_lock = "//:requirements_lock.txt",
)

pip.configure(
    hub_name = "pypi_hub",
    dependency_groups = ["default", "group:dev"],
)
```

Here `@pypi_hub//numpy` and `@pypi_hub//pytest` can be used, but the
dependencies of `numpy` are only used through `@pypi_hub//numpy`. The
`all_requirements` lists in the hub's `requirements.bzl` and the
[Unified @pypi Hub](unified-pypi-hub) only contain the exposed packages.

Use `["*"]` to select every group, or `["*", "transitive"]` to expose all of
the packages of the hub, including the transitive dependencies, which is the
same as not configuring the hub. Selecting the transitive dependencies of only
some of the groups is not supported. A tag without
{attr}`pip.configure.dependency_groups` does not limit the hub and does not
need a `pyproject.toml`.

The `pip.configure` tags work like a builder: they are applied in order and
the tags for the same hub are combined. A `pyproject_toml` set on a tag is used
by the later tags of the same module and hub, so it only needs to be set once:

```starlark
pip.configure(
    hub_name = "pypi_hub",
    pyproject_toml = "//tools:pyproject.toml",
    dependency_groups = ["default"],
)

# Uses //tools:pyproject.toml
pip.configure(
    hub_name = "pypi_hub",
    dependency_groups = ["group:dev"],
)
```

Only the root module and the module that created the hub can configure it; if
both do, the root module wins. A self reference such as `my-project[test]` in
the `pyproject.toml` selects the optional dependencies of the project. The
packages that are not part of the hub are ignored, so a single `pyproject.toml`
can list tools that are missing from the lock file.

:::{versionadded} VERSION_NEXT_FEATURE
:::

(per-os-arch-requirements)=
## Requirements for a specific OS/Architecture

In some cases, you may need to use different requirements files for different OS and architecture combinations.
This is enabled via the `requirements_by_platform` attribute in the `pip.parse` extension and the
{obj}`pip.parse` tag class. The keys of the dictionary are labels to the file, and the values are a
list of comma-separated target (os, arch) tuples.

For example:
```starlark
    # ...
    requirements_by_platform = {
        "requirements_linux_x86_64.txt": "linux_x86_64",
        "requirements_osx.txt": "osx_*",
        "requirements_linux_exotic.txt": "linux_exotic",
        "requirements_some_platforms.txt": "linux_aarch64,windows_*",
    },
    # For the list of standard platforms that the rules_python has toolchains for, default to
    # the following requirements file.
    requirements_lock = "requirements_lock.txt",
```

In case of duplicate platforms, `rules_python` will raise an error, as there has
to be an unambiguous mapping of the requirement files to the (os, arch) tuples.

An alternative way is to use per-OS requirement attributes.
```starlark
    # ...
    requirements_windows = "requirements_windows.txt",
    requirements_darwin = "requirements_darwin.txt",
    # For the remaining platforms (which is basically only linux OS), use this file.
    requirements_lock = "requirements_lock.txt",
)
```

:::{note}
If you are using a universal lock file but want to restrict the list of platforms that
the lock file will be evaluated against, consider using the aforementioned
`requirements_by_platform` attribute and listing the platforms explicitly.
:::

## Multi-platform support

Historically, the {obj}`pip_parse` and {obj}`pip.parse` have only been downloading/building
Python dependencies for the host platform that the `bazel` commands are executed on. Over
the years, people started needing support for building containers, and usually, that involves
fetching dependencies for a particular target platform that may be different from the host
platform.

Multi-platform support for cross-building the wheels can be done by
using {attr}`target_platforms` for the {bzl:obj}`pip.parse` bzlmod tag class

:::{warning}
This will not work for sdists with C extensions, but pure Python sdists may still work using the first
approach.
:::

By default, `rules_python` selects the host `{os}_{arch}` platform from its `MODULE.bazel`
file. This means that `rules_python` by default does not provide cross-platform building support
because some packages have very large wheels and users should be able to use `bazel query` with
minimal overhead. As a result, users should configure their `pip.parse`
calls and select which platforms they want to target via the
{attr}`pip.parse.target_platforms` attribute:
```starlark
    # Example of enabling free threaded and non-freethreaded switching on the host platform:
    target_platforms = ["{os}_{arch}", "{os}_{arch}_freethreaded"],

    # As another example, to enable building for `linux_x86_64` containers and the host platform:
    # target_platforms = ["{os}_{arch}", "linux_x86_64"],
)
```

(unavailable-packages)=
### Packages that are not available for a platform

A package may have no wheel for the configuration that is being built. There
are two cases:

1. The hub is configured for the current platform and Python version, i.e.
   the platform is in {attr}`pip.parse.target_platforms` of the `pip.parse`
   call for the Python version, but the package is not available for it, e.g.
   a package that is only locked for Linux is used when building for Windows.
   All of the targets of the package (`pkg`, `whl`, `data`, `dist_info`,
   etc.) are then
   [incompatible](https://bazel.build/extending/platforms#skipping-incompatible-targets)
   with the target platform and so are the targets that depend on them.
2. The hub is not configured for the current platform or Python version at
   all. The analysis of the targets that depend on any package of the hub
   fails with the `No matching wheel for current configuration's Python
   version and platform` error, because this is a mistake in the
   configuration, e.g. a platform is missing from
   {attr}`pip.parse.target_platforms`.

In the first case:

* `bazel build //...` and `bazel test //...` skip the targets that depend on
  the package and `bazel test` prints them as `SKIPPED`, so the same command
  works on all of the platforms.
* A target that is requested explicitly, e.g. `bazel test //foo:foo_test`,
  fails with an error that shows the dependency chain to the
  `_no_wheel_for_current_config` target of the package, unless
  `--skip_incompatible_explicit_targets` is used:

  ```
  ERROR: Analysis of target '//foo:foo_test' failed; build aborted: Target //foo:foo_test is incompatible and cannot be built, but was explicitly requested.
  Dependency chain:
      //foo:foo_test (a1b2c3)
      @@rules_python++pip+my_hub//numpy:pkg (a1b2c3)
      @@rules_python++pip+my_hub//numpy:_no_wheel_for_current_config (a1b2c3)   <-- target platform (//:my_platform) didn't satisfy constraint @@rules_python+//python/private/pypi:wheel_available_for_current_config
  ```

:::{note}
A target that is skipped is not built or tested, so a platform that is in
{attr}`pip.parse.target_platforms` without the requirements for it results in
skipped targets instead of an error. Check the `SKIPPED` targets in the
output of `bazel test //...` when adding a platform.
:::

If you want the analysis of such targets to succeed, e.g. to run `bazel
cquery` or an aspect over them, set the {flag}`--unavailable_package_mode`
flag to `fail_at_execution`. Then the targets
are compatible and anything that needs the files of the package, i.e. the
package itself and the binaries and tests that depend on it, fails to build
with an error that lists the configurations that the package is available
for. Building only a `py_library` that depends on the package succeeds,
because its default outputs do not include the files of its dependencies,
unless an output group with them is requested, e.g.
`--output_groups=compilation_outputs`. The second case is an analysis error
regardless of the flag.

To see which configurations a package is available for, build the
`_no_wheel_for_current_config_error` target that is next to the last target
of the dependency chain for the same configuration. It prints the values of
the flags that are used to select the wheels and fails with the list of the
supported configurations:

```shell
bazel build @my_hub//numpy:_no_wheel_for_current_config_error --platforms=//:my_platform
```

Use the name of the hub from the dependency chain here, because the
{ref}`unified @pypi hub <unified-pypi-hub>` has no such target.

The same applies to the `multi_pip_parse` hubs in `WORKSPACE`: the targets
of a package that is not in the requirements of one of the Python versions of
the hub are incompatible with that Python version. If the package is in the
requirements of the default Python version, then that is still used for the
Python versions without the package, as before. The `pip_parse` hubs in
`WORKSPACE` have a single set of requirements, so all of their packages are
always available.

Depending on a package that is not in the hub at all, e.g. because of a typo,
is still an error, and so is using a package that is missing from the hub
that the unified `@pypi` hub selects. The packages of a
[dependency cycle group](./circular-dependencies) are incompatible if any
package of the group is not available.

If only some of your targets need such a package, you can still use `select()`
to depend on it only on the platforms where it is available.

:::{versionchanged} VERSION_NEXT_FEATURE
The targets of a package that has no wheel for a platform that the hub is
configured for are incompatible, previously the analysis of the targets that
depend on such a package failed. Added the
{flag}`--unavailable_package_mode` flag.
:::

### Using `download_only` attribute

Let's say you have two requirements files:
```
# requirements.linux_x86_64.txt
--platform=manylinux_2_17_x86_64
--python-version=314
--implementation=cp
--abi=cp314

foo==0.0.1 --hash=sha256:deadbeef
bar==0.0.1 --hash=sha256:deadb00f
```

```
# requirements.osx_aarch64.txt contents
--platform=macosx_10_9_arm64
--python-version=314
--implementation=cp
--abi=cp314

foo==0.0.3 --hash=sha256:deadbaaf
```

With these 2 files your {bzl:obj}`pip.parse` could look like:
```starlark
pip.parse(
    hub_name = "pip",
    python_version = "3.14",
    # Tell `pip` to ignore sdists
    download_only = True,
    requirements_by_platform = {
        "requirements.linux_x86_64.txt": "linux_x86_64",
        "requirements.osx_aarch64.txt": "osx_aarch64",
    },
)
```

With this, `pip.parse` will create a hub repository that is going to
support only two platforms - `cp314_osx_aarch64` and
`cp314_linux_x86_64` - and it will only use `wheels` and ignore any sdists
that it may find on the PyPI-compatible indexes.

:::{warning}
Because bazel is not aware what exactly is downloaded, the same wheel may be downloaded
multiple times.
:::

:::{note}
This will only work for wheel-only setups, i.e., all of your dependencies need to have wheels
available on the PyPI index that you use.
:::

### Customizing `Requires-Dist` resolution

In order to understand what dependencies to pull for a particular package,
`rules_python` parses the `whl` file [`METADATA`][metadata].
Packages can express dependencies via `Requires-Dist`, and they can add conditions using
"environment markers", which represent the Python version, OS, etc.

While the PyPI integration provides reasonable defaults to support most
platforms and environment markers, the values it uses can be customized in case
more esoteric configurations are needed.

To customize the values used, you need to do two things:
1. Define a target that returns {obj}`EnvMarkerInfo`
2. Set the {obj}`//python/config_settings:pip_env_marker_config` flag to
   the target defined in (1).

The keys and values should be compatible with the [PyPA dependency specifiers
specification](https://packaging.python.org/en/latest/specifications/dependency-specifiers/).
You can return a subset of the keys. The markers can only use the variables
from the specification, so additional keys are not used.

:::{versionchanged} VERSION_NEXT_FEATURE
The markers that use variables outside of the specification are now errors.
:::

[metadata]: https://packaging.python.org/en/latest/specifications/core-metadata/

(bazel-downloader)=
### Bazel downloader and multi-platform wheel hub repository.

The {obj}`pip` extension supports pulling information from `PyPI` (or a compatible mirror), and it
will ensure that the [bazel downloader][bazel_downloader] is used for downloading the wheels.

This provides the following benefits:
* Integration with the [credential_helper](#credential-helper) to authenticate with private
  mirrors.
* Cache the downloaded wheels speeding up the consecutive re-initialization of the repositories.
* Reuse the same instance of the wheel for multiple target platforms.
* Allow using transitions and targeting free-threaded and musl platforms more easily.
* Avoids `pip` for wheel fetching and results in much faster dependency fetching.

Similar to [uv](https://docs.astral.sh/uv/configuration/indexes/), one can override the index that
is used for a single package. By default, we first search in the indexes specified by
`--extra-index-url`, then we fall back to the `--index-url` setting unless there are overrides
specified via {attr}`pip.parse.experimental_index_url_overrides`.

When using this feature during the `pip` extension evaluation you will see the accessed indexes similar to below:
```console
Loading: 0 packages loaded
    Fetching module extension @@//python/extensions:pip.bzl%pip; Fetch package lists from PyPI index
    Fetching https://pypi.org/simple/jinja2/

```

This does not mean that `rules_python` is fetching the wheels eagerly; rather,
it means that it is calling the PyPI server to get the Simple API response
to get the list of all available source and wheel distributions. Once it has
gotten all of the available distributions, it will select the right ones depending
on the `--hash` values in your `requirements_lock.txt` file (any hash algorithm
advertised by the index can be matched, not only `sha256`). If hashes are not
present in the requirements file, we will fall back to matching by version
specified in the lock file.

Fetching the distribution information from the PyPI allows `rules_python` to
know which `whl` should be used on which target platform and it will determine
that by parsing the `whl` filename based on [PEP600], [PEP656] standards. This
allows the user to configure the behaviour by using the following publicly
available flags:
* {obj}`--@rules_python//python/config_settings:py_linux_libc` for selecting the Linux libc variant.

[bazel_downloader]: https://bazel.build/rules/lib/builtins/repository_ctx#download
[pep600]: https://peps.python.org/pep-0600/
[pep656]: https://peps.python.org/pep-0656/

## Internal dependencies and private repositories

The `rules_python` Bazel module downloads Python interpreters and
dependencies as part of its functionality. These artifacts are fetched
using Bazel's internal HTTP downloader, not using the `pip` tool.

If you are in a network-restricted environment and must use internal
registries, you can configure the Bazel downloader to redirect all of
these downloads to a different registry.

Example of a `bazel_downloader.cfg`:
```cfg
all_blocked_message See internal.mirror.lan/registry/ for more information
allow s3.amazon.com

# Rewrite everything to files.pythonhosted to the internal mirror with two
# capture groups: the first group matches the host and is appended first,
# the second matches the entire path and is appended second
rewrite (files.pythonhosted.org)/(.*) internal.mirror.lan/python/$1/$2
rewrite (pypi.python.org)/(.*) internal.mirror.lan/python/$1/$2

# Allow the internal mirror and block everything else
allow internal.mirror.lan
block *
```

Use the config file with `--experimental_downloader_config=bazel_downloader.cfg`.

### How the config is parsed:

* Uses Java regular expressions
* Matching is performed only on host and path components of the URL, not the scheme
* Directives are applied in the following order: `rewrite, allow, block`
* Back references are numbered starting from `$1`
* Expressions must match the entire string being tested, not just find a substring.

If your patterns don't seem to match or rewrite:

* Begin with simple patterns to ensure they match as expected.
* Be cautious when using `block` statements to avoid unintentionally blocking necessary downloads. Add `block` statements incrementally and test thoroughly after each change.

### References:

* [Configuring Bazel's Downloader](https://blog.aspect.build/configuring-bazels-downloader)
* [URLRewriterConfig.java Source Code](https://github.com/bazelbuild/bazel/blob/master/src/main/java/com/google/devtools/build/lib/bazel/repository/downloader/UrlRewriterConfig.java)
* [Issue 3519](https://github.com/bazel-contrib/rules_python/issues/3519)

(credential-helper)=
## Credential Helper

The [Bazel downloader](#bazel-downloader) usage allows for the Bazel
[Credential Helper][cred-helper-design].
Your Python artifact registry may provide a credential helper for you.
Refer to your index's docs to see if one is provided.

The simplest form of a credential helper is a bash script that accepts an argument and spits out JSON to
stdout. For a service like Google Artifact Registry that uses ['Basic' HTTP Auth][rfc7617] and does
not provide a credential helper that conforms to the [spec][cred-helper-spec], the script might
look like:

```bash
#!/bin/bash
# cred_helper.sh
ARG=$1  # but we don't do anything with it as it's always "get"

# formatting is optional
echo '{'
echo '  "headers": {'
echo '    "Authorization": ["Basic dGVzdDoxMjPCow=="]'
echo '  }'
echo '}'
```

Configure Bazel to use this credential helper for your Python index `example.com`:

```
# .bazelrc
build --credential_helper=example.com=/full/path/to/cred_helper.sh
```

Bazel will call this file like `cred_helper.sh get` and use the returned JSON to inject headers
into whatever HTTP(S) request it performs against `example.com`.

See the [Credential Helper Spec][cred-helper-spec] for more details.


[rfc7617]: https://datatracker.ietf.org/doc/html/rfc7617
[cred-helper-design]: https://github.com/bazelbuild/proposals/blob/main/designs/2022-06-07-bazel-credential-helpers.md
[cred-helper-spec]: https://github.com/EngFlow/credential-helper-spec/blob/main/spec.md
