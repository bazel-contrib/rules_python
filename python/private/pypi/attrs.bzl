# Copyright 2023 The Bazel Authors. All rights reserved.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

"common attributes for whl_library and pip_repository"

load("//python/private:envvars.bzl", "envvars")

ATTRS = {
    "add_libdir_to_library_search_path": attr.bool(
        default = False,
        doc = """
If true, add the lib dir of the bundled interpreter to the library search path via `LDFLAGS`.

:::{versionadded} 1.3.0
:::
""",
    ),
    "download_only": attr.bool(
        doc = """
Whether to use "pip download" instead of "pip wheel". Disables building wheels from source, but allows use of
--platform, --python-version, --implementation, and --abi in --extra_pip_args to download wheels for a different
platform from the host platform.
        """,
    ),
    "enable_implicit_namespace_pkgs": attr.bool(
        default = False,
        doc = """
If true, disables conversion of native namespace packages into pkg-util style namespace packages. When set all py_binary
and py_test targets must specify either `legacy_create_init=False` or the global Bazel option
`--incompatible_default_to_explicit_init_py` to prevent `__init__.py` being automatically generated in every directory.

This option is required to support some packages which cannot handle the conversion to pkg-util style.

:::{versionchanged} 2.6.0
Namespace conversion recognizes `__init__.pyc` as the package initializer
when it is explicitly included in wheel data.
:::
            """,
    ),
    "environment": attr.string_dict(
        doc = """
Environment variables to set in the pip subprocess.
Can be used to set common variables such as `http_proxy`, `https_proxy` and `no_proxy`
Note that pip is run with "--isolated" on the CLI so `PIP_<VAR>_<NAME>`
style env vars are ignored, but env vars that control requests and urllib3
can be passed. If you need `PIP_<VAR>_<NAME>`, take a look at `extra_pip_args`
and `envsubst`.
        """,
        default = {},
    ),
    "envsubst": attr.string_list(
        mandatory = False,
        doc = """\
A list of environment variables to substitute (e.g. `["PIP_INDEX_URL",
"PIP_RETRIES"]`). The corresponding variables are expanded in `extra_pip_args`
using the syntax `$VARNAME` or `${VARNAME}` (expanding to empty string if unset)
or `${VARNAME:-default}` (expanding to default if the variable is unset or empty
in the environment). Note: On Bazel 6 and Bazel 7.0 changes to the variables named
here do not cause packages to be re-fetched. Don't fetch different things based
on the value of these variables.
""",
    ),
    "experimental_action_install": attr.bool(
        default = False,
        doc = """
If True, wheel extraction and installation are deferred to a Bazel build action
(`py_wheel_library`) producing a directory artifact (`TreeArtifact`) rather than
extracting wheel contents during the repository phase. Alternatively, the
{envvar}`RULES_PYTHON_EXPERIMENTAL_ACTION_INSTALL` environment variable can be
used to control this flag on `pip.parse` (and WORKSPACE `pip_parse`).

:::{note}
In this mode:
- Aspects that inspect `PyInfo.direct_original_sources` or `srcs` receive the
  installed wheel `TreeArtifact` directory rather than individual `.py` source
  files.
- The `:data` and `:extracted_whl_files` targets alias the installed wheel
  `TreeArtifact` directory rather than separate `filegroup` subsets, and
  `:dist_info` exposes only `entry_points.txt` (written at fetch time for
  downloaded wheels, or extracted via `OutputGroupInfo.dist_info` for
  action-built sdists, which runs `PyWheelInstall` in the exec configuration as
  well when `py_console_script_binary` is used).
- With `--//python/config_settings:venvs_site_packages=yes`, single-file virtual
  environment links into wheel `TreeArtifact`s (such as top-level modules,
  shared libraries, namespace `__init__.py` files, and merged conflict paths)
  create per-binary `UnresolvedSymlink` actions rather than runfiles root
  symlinks.
- A registered Python exec-tools toolchain (`//python:exec_tools_toolchain_type`)
  is required, and `whl_library` repositories require a fetch-time Python
  interpreter (`python_interpreter` or `python_interpreter_target`) to inspect
  `.whl` zip archives.
- If a custom `PyExecToolsInfo.precompiler` binary is configured on the
  exec-tools toolchain, it runs as a plain subprocess inside the wheel
  installation action using its documented CLI (`@params` file); worker settings
  (`--//tools/precompiler:execution_requirements` and `testing.ExecutionInfo`)
  do not apply.
- In `pip.whl_mods`, `filegroups`, `copy_files`, and `copy_executables` extract
  files from downloaded wheels via `py_wheel_extract_files`, and
  `additive_build_content` should use `wheel_glob(...)` (or
  `load(":wheel_files.bzl", "wheel_glob")` from external `.bzl` macros; note
  that `:wheel_files.bzl` is generated only when `experimental_action_install`
  is enabled, whereas `wheel_glob(...)` inside `additive_build_content` is
  auto-loaded in both modes), `py_wheel_headers`, `py_wheel_transform`,
  `post_install_patches`, or `py_wheel_extract_files` instead of
  `native.glob(...)` over extracted wheel paths (`site-packages/`, `include/`,
  `data/`). Note that `wheel_glob(...)` returns `:_extracted/<path>` labels in
  action mode and `<path>` in default mode; use `py_wheel_headers` or
  `wheel_extract_prefix() + "<path>"` rather than hardcoding `"_extracted/..."`
  in `includes`.
- Source distributions (`sdist`) are inspected statically at repository fetch
  time and built into a wheel via `py_sdist_wheel` during the build phase;
  `:whl` resolves to the `<dist>-<ver>.sdist_build.whl` file output while
  `:whldir` resolves to the `.whldir` directory artifact (which should be used
  for `py_wheel_transform`), `pip.override(patches = ...)` patches apply to the
  unpacked sdist before building (`pre_build_patches`), and sdists installing
  top-level compiled extension modules directly under `site-packages/` require
  `--//python/config_settings:venvs_site_packages=no`.
:::

:::{versionadded} VERSION_NEXT_FEATURE
:::
""",
    ),
    "extra_pip_args": attr.string_list(
        doc = """Extra arguments to pass on to pip. Must not contain spaces.

Supports environment variables using the syntax `$VARNAME` or
`${VARNAME}` (expanding to empty string if unset) or
`${VARNAME:-default}` (expanding to default if the variable is unset
or empty in the environment), if `"VARNAME"` is listed in the
`envsubst` attribute. See also `envsubst`.
""",
    ),
    "isolated": attr.bool(
        doc = """\
Whether or not to pass the [--isolated](https://pip.pypa.io/en/stable/cli/pip/#cmdoption-isolated) flag to
the underlying pip command. Alternatively, the {envvar}`RULES_PYTHON_PIP_ISOLATED` environment variable can be used
to control this flag.
""",
        default = True,
    ),
    "pip_data_exclude": attr.string_list(
        doc = "Additional data exclusion parameters to add to the pip packages BUILD file.",
    ),
    "python_interpreter": attr.string(
        doc = """\
The python interpreter to use. This can either be an absolute path or the name
of a binary found on the host's `PATH` environment variable. If no value is set
`python3` is defaulted for Unix systems and `python.exe` for Windows.
""",
        # NOTE: This attribute should not have a default. See `_get_python_interpreter_attr`
        # default = "python3"
    ),
    "python_interpreter_target": attr.label(
        allow_single_file = True,
        doc = """
If you are using a custom python interpreter built by another repository rule,
use this attribute to specify its BUILD target. This allows pip_repository to invoke
pip using the same interpreter as your toolchain. If set, takes precedence over
python_interpreter. An example value: "@python3_x86_64-unknown-linux-gnu//:python".
""",
    ),
    "quiet": attr.bool(
        default = True,
        doc = """\
If True, suppress printing stdout and stderr output to the terminal.

If you would like to get more diagnostic output, set
{envvar}`RULES_PYTHON_REPO_DEBUG=1 <RULES_PYTHON_REPO_DEBUG>`
or
{envvar}`RULES_PYTHON_REPO_DEBUG_VERBOSITY=INFO|DEBUG|TRACE <RULES_PYTHON_REPO_DEBUG_VERBOSITY>`
""",
    ),
    # 600 is documented as default here: https://docs.bazel.build/versions/master/skylark/lib/repository_ctx.html#execute
    "timeout": attr.int(
        default = 600,
        doc = "Timeout (in seconds) on the rule's execution duration.",
    ),
}

def use_isolated(ctx, attr):
    """Determine whether or not to pass the pip `--isolated` flag to the pip invocation.

    Args:
        ctx: repository or module context
        attr: attributes for the repo rule or tag extension

    Returns:
        True if --isolated should be passed
    """
    use_isolated = attr.isolated

    # The environment variable will take precedence over the attribute
    isolated_env = ctx.getenv(envvars.PIP_ISOLATED, None)
    if isolated_env != None:
        if isolated_env.lower() in ("0", "false"):
            use_isolated = False
        else:
            use_isolated = True

    return use_isolated

def use_action_install(ctx, attr):
    """Determine whether to extract wheels in a build action instead of repository phase.

    Args:
        ctx: repository or module context
        attr: attributes for the repo rule or tag extension

    Returns:
        True if build-action wheel installation should be used
    """
    env_val = ctx.getenv("RULES_PYTHON_EXPERIMENTAL_ACTION_INSTALL", None)
    if env_val != None:
        normalized = env_val.lower()
        if normalized in ("1", "true"):
            return True
        if normalized in ("0", "false", ""):
            return False
        fail(
            "Invalid value for RULES_PYTHON_EXPERIMENTAL_ACTION_INSTALL: '{}'; ".format(env_val) +
            "expected one of '1', 'true', '0', 'false', or ''",
        )
    return bool(attr.experimental_action_install)
