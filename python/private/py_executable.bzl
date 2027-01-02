# Copyright 2022 The Bazel Authors. All rights reserved.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#    http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
"""Common functionality between test/binary executables."""

load("@bazel_skylib//lib:paths.bzl", "paths")
load("@bazel_skylib//lib:structs.bzl", "structs")
load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_python_internal//:rules_python_config.bzl", rp_config = "config")
load("//python/private/toolchains:shrubbery_toolchain.bzl", "get_shrubbery_tool")
load(
    "//python/private/zipapp:zipper_manifest.bzl",
    "map_zip_empty_filenames",
    "map_zip_runfiles",
    "zipper_is_symlink",
)
load(":attr_builders.bzl", "attrb")
load(
    ":attributes.bzl",
    "AGNOSTIC_EXECUTABLE_ATTRS",
    "COMMON_ATTRS",
    "COVERAGE_ATTRS",
    "IMPORTS_ATTRS",
    "PY_SRCS_ATTRS",
    "PrecompileAttr",
    "PycCollectionAttr",
    "REQUIRED_EXEC_GROUP_BUILDERS",
    "WINDOWS_CONSTRAINTS_ATTRS",
    "apply_config_settings_attr",
)
load(":builders.bzl", "builders")
load(":cc_helper.bzl", "cc_helper")
load(
    ":common.bzl",
    "ExplicitSymlink",
    "actions_run",
    "collect_cc_info",
    "collect_deps",
    "collect_imports",
    "collect_runfiles",
    "create_binary_semantics_struct",
    "create_cc_details_struct",
    "create_instrumented_files_info",
    "create_output_group_info",
    "create_py_info",
    "create_windows_exe_launcher",
    "csv",
    "filter_to_direct_sources",
    "filter_to_py_srcs",
    "is_bool",
    "is_windows_platform",
    "maybe_create_repo_mapping",
    "py_info_runfiles_files",
    "relative_path",
    "runfiles_root_path",
)
load(":common_labels.bzl", "labels")
load(":flags.bzl", "BootstrapImplFlag", "ValidateTestMainFlag", "VenvsUseDeclareSymlinkFlag", "read_possibly_native_flag")
load(":precompile.bzl", "maybe_precompile")
load(":py_cc_link_params_info.bzl", "PyCcLinkParamsInfo")
load(":py_executable_info.bzl", "PyExecutableInfo")
load(":py_info.bzl", "PyInfo", "VenvSymlinkKind")
load(":py_internal.bzl", "py_internal")
load(":reexports.bzl", "BuiltinPyInfo", "BuiltinPyRuntimeInfo")
load(":rule_builders.bzl", "ruleb")
load(":sentinel_impl.bzl", "SentinelInfo")
load(
    ":stamp_impl.bzl",
    "StampSettingInfo",
    _is_stamping_enabled_for_attr = "is_stamping_enabled",
)
load(
    ":toolchain_types.bzl",
    "EXEC_TOOLS_TOOLCHAIN_TYPE",
    "LAUNCHER_MAKER_TOOLCHAIN_TYPE",
    "SHRUBBERY_TOOLCHAIN_TYPE",
    TOOLCHAIN_TYPE = "TARGET_TOOLCHAIN_TYPE",
)
load(":transition_labels.bzl", "TRANSITION_LABELS")
load(":venv_runfiles.bzl", "create_venv_app_files")

_py_builtins = py_internal
_EXTERNAL_PATH_PREFIX = "external"
_ZIP_RUNFILES_DIRECTORY_NAME = "runfiles"
_INIT_PY = "__init__.py"

# The settings whose values are labels.
_LABEL_SETTINGS = [
    # keep-sorted start
    labels.COVERAGE,
    labels.DEBUGGER,
    # keep-sorted end
]

def _init_executable_attrs():
    attrs = (
        COMMON_ATTRS |
        AGNOSTIC_EXECUTABLE_ATTRS |
        PY_SRCS_ATTRS |
        IMPORTS_ATTRS |
        WINDOWS_CONSTRAINTS_ATTRS |
        {
            "interpreter_args": lambda: attrb.StringList(
                doc = """
Arguments that are only applicable to the interpreter.

The args an interpreter supports are specific to the interpreter. For
CPython, see <https://docs.python.org/3/using/cmdline.html>.

:::{note}
Only supported for {obj}`--bootstrap_impl=script` and
{obj}`--bootstrap_impl=native`. Ignored otherwise.
:::

:::{seealso}
The {any}`RULES_PYTHON_ADDITIONAL_INTERPRETER_ARGS` environment variable
:::

:::{versionadded} 1.3.0
:::
:::{versionchanged} VERSION_NEXT_FEATURE
Also supported for {obj}`--bootstrap_impl=native`.
:::
""",
            ),
            "legacy_create_init": lambda: attrb.Int(
                default = -1,
                values = [-1, 0, 1],
                doc = """
Whether to implicitly create empty `__init__.py` files in the runfiles tree.
These are created in every directory containing Python source code or shared
libraries, and every parent directory of those directories, excluding the repo
root directory. The default, `-1` (auto), means true unless
`--incompatible_default_to_explicit_init_py` or the `explicit_init_py`
module configuration option are used. If false, the user is responsible for
creating (possibly empty) `__init__.py` files and adding them to the `srcs` of
Python targets as required.

:::{versionchanged} 2.3.0
Now checks module-level `explicit_init_py` configuration before CLI flags.
:::
""",
            ),
            # TODO(b/203567235): In the Java impl, any file is allowed. While marked
            # label, it is more treated as a string, and doesn't have to refer to
            # anything that exists because it gets treated as suffix-search string
            # over `srcs`.
            "main": lambda: attrb.Label(
                allow_single_file = True,
                doc = """\
Optional; the name of the source file that is the main entry point of the
application. This file must also be listed in `srcs`. If left unspecified,
`name`, with `.py` appended, is used instead. If `name` does not match any
filename in `srcs`, `main` must be specified.

This is mutually exclusive with {obj}`main_module`.
""",
            ),
            "main_module": lambda: attrb.String(
                doc = """
Module name to execute as the main program.

When set, `srcs` is not required, and it is assumed the module is
provided by a dependency.

See <https://docs.python.org/3/using/cmdline.html#cmdoption-m> for more
information about running modules as the main program.

This is mutually exclusive with {obj}`main`.

:::{versionadded} 1.3.0
:::
:::{versionchanged} 1.7.0
Support added for {obj}`--bootstrap_impl=system_python`.
:::
""",
            ),
            "pyc_collection": lambda: attrb.String(
                default = PycCollectionAttr.INHERIT,
                values = sorted(PycCollectionAttr.__members__.values()),
                doc = """
Determines whether pyc files from dependencies should be manually included.

Valid values are:
* `inherit`: Inherit the value from {flag}`--precompile`.
* `include_pyc`: Add implicitly generated pyc files from dependencies. i.e.
  pyc files for targets that specify {attr}`precompile="inherit"`.
* `disabled`: Don't add implicitly generated pyc files. Note that
  pyc files may still come from dependencies that enable precompiling at the
  target level.
""",
            ),
            "python_version": lambda: attrb.String(
                # TODO(b/203567235): In the Java impl, the default comes from
                # --python_version. Not clear what the Starlark equivalent is.
                doc = """
The Python version this target should use.

The value should be in `X.Y` or `X.Y.Z` (or compatible) format. If empty or
unspecified, the incoming configuration's {obj}`--python_version` flag is
inherited. For backwards compatibility, the values `PY2` and `PY3` are
accepted, but treated as an empty/unspecified value.

:::{note}
In order for the requested version to be used, there must be a
toolchain configured to match the Python version. If there isn't, then it
may be silently ignored, or an error may occur, depending on the toolchain
configuration.
:::

:::{versionchanged} 1.1.0

This attribute was changed from only accepting `PY2` and `PY3` values to
accepting arbitrary Python versions.
:::
""",
            ),
            # Required to opt-in to the transition feature.
            "_allowlist_function_transition": lambda: attrb.Label(
                default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
            ),
            "_bootstrap_impl_flag": lambda: attrb.Label(
                default = labels.BOOTSTRAP_IMPL,
                providers = [BuildSettingInfo],
            ),
            "_build_python_zip_flag": attr.label(default = labels.BUILD_PYTHON_ZIP),
            "_coverage_flag": lambda: attrb.Label(
                default = "//python/private:coverage_if_target_config",
                providers = [PyInfo],
            ),
            "_debugger_flag": lambda: attrb.Label(
                default = "//python/private:debugger_if_target_config",
                providers = [PyInfo],
            ),
            "_default_to_explicit_init_py_flag": attr.label(
                default = "//python/config_settings:incompatible_default_to_explicit_init_py",
            ),
            "_exe_zip_maker": lambda: attrb.Label(
                cfg = "exec",
                default = "//tools/zipapp:exe_zip_maker",
            ),
            "_launcher": lambda: attrb.Label(
                cfg = "target",
                # NOTE: This is an executable, but is only used for Windows. It
                # can't have executable=True because the backing target is an
                # empty target for other platforms.
                default = "//tools/launcher:launcher",
            ),
            "_python_import_all_repositories_flag": attr.label(
                default = labels.PYTHON_IMPORT_ALL_REPOSITORIES,
            ),
            "_python_path_flag": attr.label(
                default = "//python/config_settings:python_path",
            ),
            "_python_version_flag": lambda: attrb.Label(
                default = labels.PYTHON_VERSION,
            ),
            "_stamp_flag": lambda: attrb.Label(
                default = "//python/private:stamp",
                providers = [StampSettingInfo],
            ),
            "_venvs_use_declare_symlink_flag": lambda: attrb.Label(
                default = labels.VENVS_USE_DECLARE_SYMLINK,
                providers = [BuildSettingInfo],
            ),
            "_zipapp_zipper": lambda: attrb.Label(
                cfg = "exec",
                default = "//tools/zipapp:zipper",
            ),
            "_zipper": lambda: attrb.Label(
                cfg = "exec",
                executable = True,
                default = "@bazel_tools//tools/zip:zipper",
            ),
        }
    )

    # Bazel 9+ resolves the launcher maker via LAUNCHER_MAKER_TOOLCHAIN_TYPE instead.
    if not rp_config.bazel_9_or_later:
        attrs["_windows_launcher_maker"] = lambda: attrb.Label(
            default = "@bazel_tools//tools/launcher:launcher_maker",
            cfg = "exec",
            executable = True,
        )
    return attrs

# Non-Google-specific attributes for executables
# These attributes are for rules that accept Python sources.
EXECUTABLE_ATTRS = _init_executable_attrs()

def convert_legacy_create_init_to_int(kwargs):
    """Convert "legacy_create_init" key to int, in-place.

    Args:
        kwargs: The kwargs to modify. The key "legacy_create_init", if present
            and bool, will be converted to its integer value, in place.
    """
    if is_bool(kwargs.get("legacy_create_init")):
        kwargs["legacy_create_init"] = 1 if kwargs["legacy_create_init"] else 0

def py_executable_impl(ctx, *, is_test, inherited_environment):
    return py_executable_base_impl(
        ctx = ctx,
        semantics = create_binary_semantics(),
        is_test = is_test,
        inherited_environment = inherited_environment,
    )

def create_binary_semantics():
    return create_binary_semantics_struct(
        # keep-sorted start
        get_native_deps_dso_name = _get_native_deps_dso_name,
        should_build_native_deps_dso = lambda ctx: False,
        # keep-sorted end
    )

def _should_create_init_files(ctx):
    # Each target has the first say in this setting.
    if ctx.attr.legacy_create_init != -1:
        return bool(ctx.attr.legacy_create_init)

    # Check if it's configured by a module extension.
    canonical_name = ctx.label.repo_name
    for sep in ("+", "~"):
        if canonical_name.startswith(sep):
            canonical_name = ""
        module_name = canonical_name.rstrip(sep) if sep not in canonical_name else canonical_name.split(sep)[0]
        module_configured_explicit_initpy = rp_config.modules_using_explicit_initpy.get(module_name, None)
        if module_configured_explicit_initpy != None:
            return not module_configured_explicit_initpy

    # Fall back to CLI setting.
    return not read_possibly_native_flag(ctx, "default_to_explicit_init_py")

def _create_executable(
        ctx,
        *,
        coverage,
        executable,
        main_py,
        imports,
        is_test,
        runtime_details,
        cc_details,
        native_deps_details,
        runfiles_details,
        extra_deps):
    _ = is_test, cc_details, native_deps_details  # @unused

    is_windows = is_windows_platform(ctx)

    if is_windows:
        if not executable.extension == "exe":
            fail("Should not happen: somehow we are generating a non-.exe file on windows")
        base_executable_name = executable.basename[0:-4]
    else:
        base_executable_name = executable.basename

    # Venv outputs are package-relative, so preserve the full target name to
    # avoid collisions between targets like foo/tool, bar/tool, and foo_tool.
    venv_output_prefix = ctx.label.name
    venv = None

    # The check for stage2_bootstrap_template is to support legacy
    # BuiltinPyRuntimeInfo providers, which is likely to come from
    # @bazel_tools//tools/python:autodetecting_toolchain, the toolchain used
    # for workspace builds when no rules_python toolchain is configured.
    if (
        runtime_details.effective_runtime and
        hasattr(runtime_details.effective_runtime, "stage2_bootstrap_template")
    ):
        venv = _create_venv(
            ctx,
            output_prefix = venv_output_prefix,
            imports = imports,
            runtime_details = runtime_details,
            add_runfiles_root_to_sys_path = (
                "1" if BootstrapImplFlag.get_value(ctx) == BootstrapImplFlag.SYSTEM_PYTHON else "0"
            ),
            extra_deps = extra_deps,
            coverage = coverage,
        )

        stage2_bootstrap = _create_stage2_bootstrap(
            ctx,
            coverage = coverage,
            output_prefix = base_executable_name,
            output_sibling = executable,
            main_py = main_py,
            imports = imports,
            runtime_details = runtime_details,
            venv = venv,
            build_data = runfiles_details.build_data,
        )
        venv_runfiles = ctx.runfiles(venv.files_without_interpreter).merge(venv.lib_runfiles)
        extra_runfiles = ctx.runfiles([stage2_bootstrap]).merge(venv_runfiles)
        zip_main = _create_zip_main(
            ctx,
            stage2_bootstrap = stage2_bootstrap,
            runtime_details = runtime_details,
            venv = venv,
        )
    else:
        stage2_bootstrap = None
        venv_runfiles = None
        extra_runfiles = ctx.runfiles()
        zip_main = ctx.actions.declare_file(base_executable_name + ".temp", sibling = executable)
        _create_stage1_bootstrap(
            ctx,
            output = zip_main,
            coverage = coverage,
            main_py = main_py,
            imports = imports,
            is_for_zip = True,
            runtime_details = runtime_details,
        )

    zip_file = ctx.actions.declare_file(base_executable_name + ".zip", sibling = executable)
    _create_zip_file(
        ctx,
        output = zip_file,
        zip_main = zip_main,
        runfiles = runfiles_details.runfiles_without_exe.merge(extra_runfiles),
    )

    extra_default_outputs = []

    # NOTE: --build_python_zip defaults to true on Windows
    build_zip_enabled = read_possibly_native_flag(ctx, "build_python_zip") and not is_windows
    if is_windows:
        # The legacy build_python_zip codepath isn't compatible with full venvs on Windows.
        build_zip_enabled = False

    # When --build_python_zip is enabled, then the zip file becomes
    # one of the default outputs.
    if build_zip_enabled:
        if not is_windows:
            # buildifier: disable=print
            print(
                """
======================================================================
WARNING: Target: {}
  The `--build_python_zip` flag and implicit zipapp output of `py_binary`
  and `py_test` is deprecated and will be removed in a future release.
  Switch to `py_zipapp_binary` or `py_zipapp_test`. For migration
  instructions and guide, see:

  https://github.com/bazel-contrib/rules_python/issues/3567
======================================================================
               """.rstrip().format(ctx.label),
            )

        extra_default_outputs.append(zip_file)

    # The logic here is a bit convoluted. Essentially, there are 3 types of
    # executables produced:
    # 1. (non-Windows) A bootstrap template based program.
    # 2. (non-Windows) A self-executable zip file of a bootstrap template based program.
    # 3. (Windows) A native Windows executable that finds and launches
    #    the actual underlying Bazel program (one of the above). Note that
    #    it implicitly assumes one of the above is located next to it, and
    #    that --build_python_zip defaults to true for Windows.

    should_create_executable_zip = False
    bootstrap_output = None
    if not is_windows:
        if build_zip_enabled:
            should_create_executable_zip = True
        else:
            bootstrap_output = executable
    else:
        create_windows_exe_launcher(
            ctx,
            output = executable,
            use_zip_file = build_zip_enabled,
            python_binary_path = runtime_details.executable_interpreter_path,
        )

        # On Windows, the main executable has an "exe" extension, so
        # here we re-use the un-extensioned name for the bootstrap output.
        bootstrap_output = ctx.actions.declare_file(base_executable_name, sibling = executable)

        # The launcher looks for the non-zip executable next to
        # itself, so add it to the default outputs.
        extra_default_outputs.append(bootstrap_output)

    if should_create_executable_zip:
        if bootstrap_output != None:
            fail("Should not occur: bootstrap_output should not be used " +
                 "when creating an executable zip")
        _create_executable_zip_file(
            ctx,
            output = executable,
            coverage = coverage,
            zip_file = zip_file,
            stage2_bootstrap = stage2_bootstrap,
            runtime_details = runtime_details,
            venv = venv,
        )
    elif bootstrap_output:
        _create_stage1_bootstrap(
            ctx,
            output = bootstrap_output,
            coverage = coverage,
            stage2_bootstrap = stage2_bootstrap,
            runtime_details = runtime_details,
            is_for_zip = False,
            imports = imports,
            main_py = main_py,
            venv = venv,
        )
    else:
        # Otherwise, this should be the Windows case of launcher + zip.
        # Double check this just to make sure.
        if not is_windows or not build_zip_enabled:
            fail(("Should not occur: The non-executable-zip and " +
                  "non-bootstrap-template case should have windows and zip " +
                  "both true, but got " +
                  "is_windows={is_windows} " +
                  "build_zip_enabled={build_zip_enabled}").format(
                is_windows = is_windows,
                build_zip_enabled = build_zip_enabled,
            ))

    app_runfiles = builders.RunfilesBuilder()
    app_runfiles.add(runfiles_details.app_runfiles)
    if venv_runfiles:
        app_runfiles.add(venv_runfiles)

    # The interpreter is added this late in the process so that it isn't
    # added to the zipped files.
    if venv and venv.interpreter_runfiles:
        extra_runfiles = extra_runfiles.merge(venv.interpreter_runfiles)
    return struct(
        # depset[File] of additional files that should be included as default
        # outputs.
        extra_default_outputs = depset(extra_default_outputs),
        # dict[str, depset[File]]; additional output groups that should be
        # returned.
        output_groups = {"python_zip_file": depset([zip_file])},
        # runfiles; additional runfiles to include.
        extra_runfiles = extra_runfiles,
        # File|None; the stage2 bootstrap file, if any
        stage2_bootstrap = stage2_bootstrap,
        # runfiles; runfiles for the app itself (e.g its deps, but no Python
        # runtime files)
        app_runfiles = app_runfiles.build(ctx),
        # depset[ExplicitSymlink]None; symlinks that should be created in
        # the venv to augment app_runfiles
        venv_app_symlinks = venv.lib_symlinks if venv else None,
        # File|None; the venv `bin/python3` file, if any.
        venv_python_exe = venv.interpreter if venv else None,
        # runfiles|None; runfiles in the venv for the interpreter
        venv_interpreter_runfiles = venv.interpreter_runfiles if venv else None,
        # runfiles|None; runfiles in the venv for the application
        venv_runfiles = venv_runfiles,
        # depset[ExplicitSymlink]|None; symlinks that should be created
        venv_interpreter_symlinks = venv.interpreter_symlinks if venv else None,
    )

def _create_zip_main(ctx, *, stage2_bootstrap, runtime_details, venv):
    if venv.interpreter:
        python_binary = runfiles_root_path(ctx, venv.interpreter.short_path)
    else:
        python_binary = ""
    python_binary_actual = venv.interpreter_actual_path

    # The location of this file doesn't really matter. It's added to
    # the zip file as the top-level __main__.py file and not included
    # elsewhere.
    output = ctx.actions.declare_file(ctx.label.name + "_zip__main__.py")
    ctx.actions.expand_template(
        template = runtime_details.effective_runtime.zip_main_template,
        output = output,
        substitutions = {
            "%python_binary%": python_binary,
            "%python_binary_actual%": python_binary_actual,
            "%stage2_bootstrap%": runfiles_root_path(ctx, stage2_bootstrap.short_path),
            "%workspace_name%": ctx.workspace_name,
        },
    )
    return output

# Create a venv the executable can use.
# For venv details and the venv startup process, see:
# * https://docs.python.org/3/library/venv.html
# * https://snarky.ca/how-virtual-environments-work/
# * https://github.com/python/cpython/blob/main/Modules/getpath.py
# * https://github.com/python/cpython/blob/main/Lib/site.py
def _create_venv(
        ctx,
        output_prefix,
        imports,
        runtime_details,
        add_runfiles_root_to_sys_path,
        extra_deps,
        coverage):
    venv_ctx_rel_root = "_{}.venv".format(output_prefix.lstrip("_"))
    runtime = runtime_details.effective_runtime
    if runtime.interpreter:
        interpreter_actual_path = runfiles_root_path(ctx, runtime.interpreter.short_path)
    else:
        interpreter_actual_path = runtime_details.executable_interpreter_path

    is_windows = is_windows_platform(ctx)
    if is_windows:
        venv_details = _create_venv_windows(
            ctx,
            venv_ctx_rel_root = venv_ctx_rel_root,
            interpreter_actual_path = interpreter_actual_path,
            runtime = runtime,
        )
    else:
        venv_details = _create_venv_unixy(
            ctx,
            venv_ctx_rel_root = venv_ctx_rel_root,
            interpreter_actual_path = interpreter_actual_path,
            runtime = runtime,
        )

    site_packages = "{}/{}".format(venv_ctx_rel_root, venv_details.site_packages)

    pth = ctx.actions.declare_file("{}/bazel.pth".format(site_packages))
    ctx.actions.write(pth, "import _bazel_site_init\n")

    site_init = ctx.actions.declare_file("{}/_bazel_site_init.py".format(site_packages))
    computed_subs = ctx.actions.template_dict()
    computed_subs.add_joined("%imports%", imports, join_with = ":", map_each = _map_each_identity)
    ctx.actions.expand_template(
        template = runtime.site_init_template,
        output = site_init,
        substitutions = {
            "%add_runfiles_root_to_sys_path%": add_runfiles_root_to_sys_path,
            "%coverage_from_deps%": "1" if coverage.dep else "0",
            "%coverage_tool%": _get_coverage_tool_runfiles_path(
                ctx,
                runtime,
                coverage = coverage,
            ),
            "%import_all%": "True" if read_possibly_native_flag(ctx, "python_import_all_repositories") else "False",
            "%interpreter_actual_path%": interpreter_actual_path,
            "%site_init_runfiles_path%": runfiles_root_path(ctx, site_init.short_path),
            "%workspace_name%": ctx.workspace_name,
        },
        computed_substitutions = computed_subs,
    )

    # See https://docs.python.org/3/library/sysconfig.html#posix-prefix
    # for how schemes map under the venv.
    venv_dir_map = {
        VenvSymlinkKind.BIN: "{}/{}".format(venv_ctx_rel_root, venv_details.bin_dir),
        VenvSymlinkKind.LIB: site_packages,
        VenvSymlinkKind.INCLUDE: "{}/{}".format(venv_ctx_rel_root, venv_details.include_dir),
        VenvSymlinkKind.DATA: venv_ctx_rel_root,
    }
    venv_app_files = create_venv_app_files(
        ctx,
        deps = collect_deps(ctx, extra_deps),
        venv_dir_map = venv_dir_map,
    )

    files_without_interpreter = [pth, site_init] + venv_app_files.venv_files
    if venv_details.pyvenv_cfg:
        files_without_interpreter.append(venv_details.pyvenv_cfg)

    return struct(
        # File or None; the `bin/python3` executable in the venv.
        # None if a full venv isn't created.
        interpreter = venv_details.interpreter,
        # Files in the venv that need to be created for the interpreter to work
        interpreter_runfiles = venv_details.interpreter_runfiles,
        # depset[ExplicitSymlink] of symlinks to create.
        # This is only used when declare_symlink() can't be used to represent
        # creating such a link (i.e Windows)
        interpreter_symlinks = venv_details.interpreter_symlinks,
        # bool; True if the venv should be recreated at runtime
        recreate_venv_at_runtime = venv_details.recreate_venv_at_runtime,
        # Runfiles root relative path or absolute path
        interpreter_actual_path = interpreter_actual_path,
        files_without_interpreter = files_without_interpreter,
        # string; venv-relative path to the site-packages directory.
        venv_site_packages = venv_details.site_packages,
        # string; runfiles-root relative path to venv root.
        venv_root = runfiles_root_path(
            ctx,
            paths.join(
                py_internal.get_label_repo_runfiles_path(ctx.label),
                venv_ctx_rel_root,
            ),
        ),
        # venv files for user library dependencies (files that are specific
        # to the executable bootstrap and python runtime aren't here).
        # `root_symlinks` should be used, otherwise, with symlinks files always go
        # to `_main` prefix, and binaries from non-root module become broken.
        lib_runfiles = ctx.runfiles(
            root_symlinks = venv_app_files.runfiles_symlinks,
        ),
        lib_symlinks = venv_app_files.explicit_symlinks,
    )

def _create_venv_unixy(ctx, *, venv_ctx_rel_root, runtime, interpreter_actual_path):
    interpreter_runfiles = builders.RunfilesBuilder()
    is_bootstrap_script = BootstrapImplFlag.get_value(ctx) in (
        BootstrapImplFlag.SCRIPT,
        BootstrapImplFlag.NATIVE,
    )
    create_full_venv = True

    # The legacy build_python_zip codepath (enabled by default on windows) isn't
    # compatible with full venv.
    # TODO: Use non-build_python_zip codepath for Windows
    if not rp_config.bazel_8_or_later and not is_bootstrap_script:
        # Full venv for Bazel 7 + system_python is disabled because packaging
        # it using build_python_zip=true or rules_pkg breaks.
        # * Using build_python_zip=true breaks because the legacy zipapp support
        #   doesn't handle symlinks correctly.
        # * Using rules_pkg breaks for two reasons:
        #   1. It requires rules_pkg 1.2, which crashes under Bazel 7
        #   2. It requires File.is_symlink, which is a Bazel 8+ API.
        # While bootstrap=script has the same problems, it has always been like
        # that.
        create_full_venv = False

    if create_full_venv:
        # The pyvenv.cfg file must be present to trigger the venv site hooks.
        # Because it's paths are expected to be absolute paths, we can't reliably
        # put much in it. See https://github.com/python/cpython/issues/83650
        pyvenv_cfg = ctx.actions.declare_file("{}/pyvenv.cfg".format(venv_ctx_rel_root))
        ctx.actions.write(pyvenv_cfg, "")
    else:
        pyvenv_cfg = None

    venvs_use_declare_symlink_enabled = (
        VenvsUseDeclareSymlinkFlag.get_value(ctx) == VenvsUseDeclareSymlinkFlag.YES
    )

    recreate_venv_at_runtime = False

    venv_bin_ctx_rel_path = "{}/bin".format(venv_ctx_rel_root)
    if create_full_venv:
        # Some wrappers around the interpreter (e.g. pyenv) use the program
        # name to decide what to do, so preserve the name.
        py_exe_basename = paths.basename(interpreter_actual_path)

        if not venvs_use_declare_symlink_enabled or not runtime.supports_build_time_venv:
            recreate_venv_at_runtime = True

            # When the venv symlinks are disabled, the $venv/bin/python3 file isn't
            # needed or used at runtime. However, the zip code uses the interpreter
            # File object to figure out some paths.
            interpreter = ctx.actions.declare_file("{}/{}".format(venv_bin_ctx_rel_path, py_exe_basename))
            ctx.actions.write(interpreter, "actual:{}".format(interpreter_actual_path))

        elif runtime.interpreter:
            # Even though ctx.actions.symlink() is used, using
            # declare_symlink() is required to ensure that the resulting file
            # in runfiles is always a symlink. An RBE implementation, for example,
            # may choose to write what symlink() points to instead.
            interpreter = ctx.actions.declare_symlink("{}/{}".format(venv_bin_ctx_rel_path, py_exe_basename))
            interpreter_runfiles.add(interpreter)

            rel_path = relative_path(
                # dirname is necessary because a relative symlink is relative to
                # the directory the symlink resides within.
                from_ = paths.dirname(runfiles_root_path(ctx, interpreter.short_path)),
                to = interpreter_actual_path,
            )
            ctx.actions.symlink(output = interpreter, target_path = rel_path)
        else:
            interpreter = ctx.actions.declare_symlink("{}/{}".format(venv_bin_ctx_rel_path, py_exe_basename))
            interpreter_runfiles.add(interpreter)
            ctx.actions.symlink(
                output = interpreter,
                target_path = interpreter_actual_path,
            )
    else:
        interpreter = None

    if runtime.interpreter_version_info:
        version = "{}.{}".format(
            runtime.interpreter_version_info.major,
            runtime.interpreter_version_info.minor,
        )
    else:
        version_flag = ctx.attr._python_version_flag[config_common.FeatureFlagInfo].value
        version_flag_parts = version_flag.split(".")[0:2]
        version = "{}.{}".format(*version_flag_parts)

    # See site.py logic: free-threaded builds append "t" to the venv lib dir name
    if "t" in runtime.abi_flags:
        version += "t"

    site_packages = "lib/python{}/site-packages".format(version)
    return _venv_details(
        interpreter = interpreter,
        pyvenv_cfg = pyvenv_cfg,
        site_packages = site_packages,
        bin_dir = "bin",
        include_dir = "include",
        recreate_venv_at_runtime = recreate_venv_at_runtime,
        interpreter_runfiles = interpreter_runfiles.build(ctx),
        interpreter_symlinks = depset(),
    )

def _create_venv_windows(ctx, *, venv_ctx_rel_root, runtime, interpreter_actual_path):
    interpreter_runfiles = builders.RunfilesBuilder()
    interpreter_symlinks = builders.DepsetBuilder()

    # Some wrappers around the interpreter (e.g. pyenv) use the program
    # name to decide what to do, so preserve the name.
    py_exe_basename = paths.basename(interpreter_actual_path)
    venv_bin_rel_path = "Scripts"
    venv_bin_ctx_rel_path = "{}/{}".format(venv_ctx_rel_root, venv_bin_rel_path)
    if not runtime.supports_build_time_venv:
        # When build-time venv isn't supported, the $venv/Scripts/python.exe
        # file isn't needed or used from runfiles at runtime. However,
        # stage1/zip bootstrap code uses the interpreter File object to
        # compute the venv path.
        interpreter = ctx.actions.declare_file(
            "{}/{}".format(venv_bin_ctx_rel_path, py_exe_basename),
        )
        ctx.actions.write(interpreter, "actual:{}".format(interpreter_actual_path))
    elif runtime.interpreter:
        venv_rel_path = paths.join(venv_bin_rel_path, py_exe_basename)
        venv_ctx_rel_path = paths.join(venv_ctx_rel_root, venv_rel_path)
        interpreter = ctx.actions.declare_file(venv_ctx_rel_path)
        interpreter_runfiles.add(interpreter)
        ctx.actions.symlink(output = interpreter, target_file = runtime.interpreter)

        rf_path = runfiles_root_path(ctx, interpreter.short_path)
        interpreter_symlinks.add(ExplicitSymlink(
            runfiles_path = rf_path,
            venv_path = venv_rel_path,
            link_to_path = interpreter_actual_path,
            files = depset([runtime.interpreter]),
        ))

        # This isn't strictly correct, but should work ok.
        interpreter_symlinks.add(ExplicitSymlink(
            runfiles_path = paths.join(paths.dirname(rf_path), "pythonw.exe"),
            venv_path = paths.join(paths.dirname(venv_rel_path), "pythonw.exe"),
            link_to_path = paths.join(paths.dirname(interpreter_actual_path), "pythonw.exe"),
            files = depset(),
        ))
    else:
        # It's OK to use declare_symlink here because an absolute path
        # will be written to it, so Bazel won't mangle it.
        interpreter = ctx.actions.declare_symlink("{}/{}".format(venv_bin_ctx_rel_path, py_exe_basename))
        interpreter_runfiles.add(interpreter)
        ctx.actions.symlink(
            output = interpreter,
            target_path = interpreter_actual_path,
        )

    # NOTE: The .dll files must exist, however, they may not be known at build time
    # if the interpreter is resolved at runtime.
    for f in runtime.venv_bin_files:
        venv_rel_path = paths.join(venv_bin_rel_path, f.basename)
        venv_ctx_rel_path = paths.join(venv_ctx_rel_root, venv_rel_path)

        venv_file = ctx.actions.declare_file(venv_ctx_rel_path)
        ctx.actions.symlink(output = venv_file, target_file = f)

        interpreter_runfiles.add(venv_file)

        rf_path = runfiles_root_path(ctx, venv_file.short_path)
        interpreter_symlinks.add(ExplicitSymlink(
            runfiles_path = rf_path,
            venv_path = venv_rel_path,
            link_to_path = runfiles_root_path(ctx, f.short_path),
            files = depset([f]),
        ))

    # See site.py logic: Windows uses a version/build agnostic site-packages path
    site_packages = "Lib/site-packages"

    return _venv_details(
        interpreter = interpreter,
        pyvenv_cfg = None,
        site_packages = site_packages,
        bin_dir = venv_bin_rel_path,
        include_dir = "Include",
        recreate_venv_at_runtime = True,
        interpreter_runfiles = interpreter_runfiles.build(ctx),
        interpreter_symlinks = interpreter_symlinks.build(),
    )

def _venv_details(
        *,
        interpreter,
        pyvenv_cfg,
        site_packages,
        bin_dir,
        include_dir,
        recreate_venv_at_runtime,
        interpreter_runfiles,
        interpreter_symlinks):
    """Helper to create a struct of platform-specific venv details."""
    return struct(
        # File; the `bin/python` executable (or equivalent) within the venv.
        interpreter = interpreter,
        # File|None; the pyvenv.cfg file, if any. May be none, in which case,
        # it's expected that one will be created at runtime.
        pyvenv_cfg = pyvenv_cfg,
        # str; venv-relative path to the site-packages directory
        site_packages = site_packages,
        # str; venv-relative path to the venv's bin directory.
        bin_dir = bin_dir,
        # str; venv-relative-path to the venv's include directory.
        include_dir = include_dir,
        # bool; True if the venv needs to be recreated at runtime (because the
        # build-time construction isn't sufficient). False if the build-time
        # constructed venv is sufficient.
        recreate_venv_at_runtime = recreate_venv_at_runtime,
        # runfiles; runfiles for interpreter-specific files in the venv.
        interpreter_runfiles = interpreter_runfiles,
        # depset[ExplicitSymlink] of symlinks specific
        # to the interpreter. Only used for Windows.
        interpreter_symlinks = interpreter_symlinks,
    )

def _map_each_identity(v):
    return v

def _get_coverage_details(ctx):
    """Returns how the `coverage` package is provided to the executable.

    The {obj}`--coverage` flag, which can also be set per target via
    `config_settings`, takes precedence over the `coverage_tool` of the Python
    runtime, which is handled by the bootstrap.

    Args:
        ctx: {type}`ctx` the rule ctx.

    Returns:
        {type}`struct` with attributes:
        * dep: {type}`Target | None` the `coverage` flag target to add to the
          dependencies of the executable.
        * rcfiles: {type}`depset[File]` the files that may contain the
          `.coveragerc` files to merge. They are filtered when the bootstrap is
          expanded, see `_map_coverage_rcfile`.
    """
    target = ctx.attr._coverage_flag
    if (
        not ctx.configuration.coverage_enabled or
        _is_tool_config(ctx) or
        SentinelInfo in target
    ):
        dep = None
        rcfiles = depset()
    else:
        dep = target
        rcfiles = target[DefaultInfo].default_runfiles.files
    return struct(
        # Target | None; `--coverage` target to add to executable deps.
        dep = dep,
        # depset[File]; runfiles from `dep` to scan for `.coveragerc` files.
        rcfiles = rcfiles,
    )

def _map_coverage_rcfile(f):
    """Maps a runfiles `File` to its `.coveragerc` `short_path`, if applicable.

    Args:
        f: {type}`File` runfile from the `--coverage` target.

    Returns:
        {type}`str | None` `File.short_path` (relative to the main repository,
        or `../<repo>/...` for external repositories), or `None` for
        non-`.coveragerc` files and `.coveragerc` files inside `site-packages`.
    """
    if f.basename != ".coveragerc":
        return None

    # Skip any `.coveragerc` shipped inside of a wheel.
    if "/site-packages/" in ("/" + f.short_path):
        return None
    return f.short_path

def _get_coverage_tool_runfiles_path(ctx, runtime, *, coverage):
    if (
        ctx.configuration.coverage_enabled and
        not coverage.dep and
        runtime and
        runtime.coverage_tool
    ):
        return runfiles_root_path(ctx, runtime.coverage_tool.short_path)
    else:
        return ""

def _create_stage2_bootstrap(
        ctx,
        *,
        coverage,
        output_prefix,
        output_sibling,
        main_py,
        imports,
        runtime_details,
        build_data,
        venv):
    output = ctx.actions.declare_file(
        # Prepend with underscore to prevent pytest from trying to
        # process the bootstrap for files starting with `test_`
        "_{}_stage2_bootstrap.py".format(output_prefix),
        sibling = output_sibling,
    )
    runtime = runtime_details.effective_runtime

    template = runtime.stage2_bootstrap_template

    if main_py:
        main_py_path = runfiles_root_path(ctx, main_py.short_path)
    else:
        main_py_path = ""

    # Expanded at execution time to avoid flattening the runfiles of the
    # `coverage` target during analysis.
    computed_subs = ctx.actions.template_dict()
    computed_subs.add_joined(
        "%coverage_rcfiles%",
        coverage.rcfiles,
        join_with = ":",
        map_each = _map_coverage_rcfile,
    )

    build_data_path = runfiles_root_path(
        ctx,
        build_data.build_data_file.short_path,
    )
    stable_status_path = _status_file_runfiles_path(
        ctx,
        build_data.stable_status_file,
    )
    volatile_status_path = _status_file_runfiles_path(
        ctx,
        build_data.volatile_status_file,
    )

    ctx.actions.expand_template(
        template = template,
        output = output,
        substitutions = {
            "%build_data_file%": build_data_path,
            "%coverage_instrumented%": str(int(ctx.configuration.coverage_enabled and ctx.coverage_instrumented())),
            "%coverage_tool%": _get_coverage_tool_runfiles_path(
                ctx,
                runtime,
                coverage = coverage,
            ),
            "%import_all%": "True" if read_possibly_native_flag(ctx, "python_import_all_repositories") else "False",
            "%imports%": ":".join(imports.to_list()),
            "%main%": main_py_path,
            "%main_module%": ctx.attr.main_module,
            "%stable_status_file%": stable_status_path,
            "%target%": str(ctx.label),
            "%venv_rel_site_packages%": venv.venv_site_packages,
            "%venv_root%": venv.venv_root,
            "%volatile_status_file%": volatile_status_path,
            "%workspace_name%": ctx.workspace_name,
        },
        computed_substitutions = computed_subs,
        is_executable = True,
    )
    return output

def _create_stage1_bootstrap(
        ctx,
        *,
        output,
        coverage,
        main_py = None,
        stage2_bootstrap = None,
        imports = None,
        is_for_zip,
        runtime_details,
        venv = None):
    """Create a legacy bootstrap script that is written in Python."""
    runtime = runtime_details.effective_runtime

    if venv:
        if venv.interpreter:
            python_binary_path = runfiles_root_path(ctx, venv.interpreter.short_path)
        else:
            python_binary_path = ""
    else:
        python_binary_path = runtime_details.executable_interpreter_path

    python_binary_actual = venv.interpreter_actual_path if venv else ""

    # Guard against the following:
    # * Runtime may not have 'supports_build_time_venv' if a really old version is autoloaded
    #   on bazel 7.6.x.
    if getattr(runtime, "supports_build_time_venv", False):
        resolve_python_binary_at_runtime = "0"
    else:
        resolve_python_binary_at_runtime = "1"

    subs = {
        "%interpreter_args%": "\n".join(ctx.attr.interpreter_args),
        "%is_zipfile%": "1" if is_for_zip else "0",
        "%python_binary%": python_binary_path,
        "%python_binary_actual%": python_binary_actual,
        "%recreate_venv_at_runtime%": str(int(venv.recreate_venv_at_runtime)) if venv else "0",
        "%resolve_python_binary_at_runtime%": resolve_python_binary_at_runtime,
        "%target%": str(ctx.label),
        "%venv_rel_site_packages%": venv.venv_site_packages if venv else "",
        "%workspace_name%": ctx.workspace_name,
    }
    computed_subs = ctx.actions.template_dict()
    runtime_venv_symlinks = None
    if venv:
        runtime_venv_symlinks = depset(
            transitive = [venv.interpreter_symlinks, venv.lib_symlinks],
        )
        computed_subs.add_joined(
            "%runtime_venv_symlinks%",
            runtime_venv_symlinks,
            join_with = "\n",
            map_each = _map_runtime_venv_symlink,
        )

    if stage2_bootstrap:
        subs["%stage2_bootstrap%"] = runfiles_root_path(ctx, stage2_bootstrap.short_path)
        template = runtime.bootstrap_template
        subs["%shebang%"] = runtime.stub_shebang
        if BootstrapImplFlag.get_value(ctx) == BootstrapImplFlag.NATIVE:
            _create_native_stage1_bootstrap(
                ctx,
                output = output,
                template = template,
                stage2_bootstrap_path = subs["%stage2_bootstrap%"],
                python_binary_path = python_binary_path,
                python_binary_actual = python_binary_actual,
                is_zipfile = subs["%is_zipfile%"],
                recreate_venv_at_runtime = subs["%recreate_venv_at_runtime%"],
                resolve_python_binary_at_runtime = (
                    resolve_python_binary_at_runtime
                ),
                venv_rel_site_packages = subs["%venv_rel_site_packages%"],
                runtime_venv_symlinks = runtime_venv_symlinks,
            )
            return
    elif not ctx.files.srcs:
        fail("mandatory 'srcs' files have not been provided")
    else:
        # Legacy runtimes use Bazel's bootstrap template, which can only run
        # the runtime's coverage_tool and can't load coverage from a dep.
        if coverage.dep:
            fail((
                "{}: the --coverage flag ({}) isn't supported with legacy " +
                "Python runtimes that lack stage2_bootstrap_template. Use a " +
                "rules_python toolchain, or unset the flag."
            ).format(ctx.label, labels.COVERAGE))
        subs["%shebang%"] = runtime.stub_shebang
        template = runtime.bootstrap_template
        subs["%coverage_tool%"] = _get_coverage_tool_runfiles_path(
            ctx,
            runtime,
            coverage = coverage,
        )
        subs["%import_all%"] = ("True" if read_possibly_native_flag(ctx, "python_import_all_repositories") else "False")
        subs["%imports%"] = ":".join(imports.to_list())
        subs["%main%"] = runfiles_root_path(ctx, main_py.short_path)

    ctx.actions.expand_template(
        template = template,
        output = output,
        substitutions = subs,
        computed_substitutions = computed_subs,
        is_executable = True,
    )

def _create_native_stage1_bootstrap(
        ctx,
        *,
        output,
        template,
        stage2_bootstrap_path,
        python_binary_path,
        python_binary_actual,
        is_zipfile,
        recreate_venv_at_runtime,
        resolve_python_binary_at_runtime,
        venv_rel_site_packages,
        runtime_venv_symlinks):
    """Embeds target bootstrap metadata into a native stage-1 launcher binary."""
    args = ctx.actions.args()
    args.use_param_file("@%s")
    args.set_param_file_format("multiline")
    args.add("--template", template)
    args.add("--output", output)
    args.add("--stage2-bootstrap-path", stage2_bootstrap_path)
    args.add("--python-binary", python_binary_path)
    args.add("--python-binary-actual", python_binary_actual)
    args.add("--is-zipfile", is_zipfile)
    args.add("--recreate-venv-at-runtime", recreate_venv_at_runtime)
    args.add(
        "--resolve-python-binary-at-runtime",
        resolve_python_binary_at_runtime,
    )
    args.add("--venv-rel-site-packages", venv_rel_site_packages)
    args.add("--workspace-name", ctx.workspace_name)
    args.add("--target", str(ctx.label))
    args.add_all(
        ctx.attr.interpreter_args,
        before_each = "--interpreter-arg",
    )
    if runtime_venv_symlinks:
        args.add_all(
            runtime_venv_symlinks,
            map_each = _map_runtime_venv_symlink,
            before_each = "--runtime-venv-symlink",
        )
    embedder_tool = get_shrubbery_tool(
        ctx,
        "native_bootstrap_embedder",
        None,
    )
    if not embedder_tool.from_shrubbery_toolchain:
        fail((
            "Using --bootstrap_impl=native requires the shrubbery " +
            "toolchain ({}), but none was found. Register a " +
            "shrubbery toolchain or enable " +
            "--@rules_python//python/private/toolchains:need_shrubbery=yes."
        ).format(
            SHRUBBERY_TOOLCHAIN_TYPE,
        ))
    ctx.actions.run(
        executable = embedder_tool.executable[DefaultInfo].files_to_run,
        arguments = embedder_tool.prefix_args + [args],
        inputs = [template],
        outputs = [output],
        mnemonic = "PyEmbedNativeBootstrap",
        progress_message = "Embedding native bootstrap config for %{label}",
        toolchain = embedder_tool.toolchain,
    )

def _map_runtime_venv_symlink(entry):
    return entry.venv_path + "|" + entry.link_to_path

def _create_zip_file(ctx, *, output, zip_main, runfiles):
    """Create a Python zipapp (zip with __main__.py entry point)."""
    zipper = get_shrubbery_tool(ctx, "zipper", ctx.attr._zipapp_zipper)
    if not zipper.from_shrubbery_toolchain:
        exec_tools_toolchain = ctx.toolchains[EXEC_TOOLS_TOOLCHAIN_TYPE]
        if exec_tools_toolchain == None or exec_tools_toolchain.exec_tools.exec_runtime == None:
            # Bazel's zipper doesn't need an exec runtime, but fails on
            # declared symlinks in the runfiles, such as the venv interpreter
            # of a py_binary.
            _create_zip_file_with_bazel_zipper(
                ctx,
                output = output,
                zip_main = zip_main,
                runfiles = runfiles,
            )
            return

    manifest = ctx.actions.args()
    manifest.use_param_file("%s", use_always = True)
    manifest.set_param_file_format("multiline")

    manifest.add(zip_main.path, format = "regular|0|__main__.py|%s")

    # The zipper stores declared symlinks, such as the venv interpreter of a
    # py_binary, as symlinks. It keeps the first entry for a path, so files
    # come before the empty files that they may replace.
    manifest.add_all(runfiles.files, map_each = map_zip_runfiles)
    manifest.add_all(
        # NOTE: Accessing runfiles.empty_filenames implicitly flattens the runfiles.
        # Smuggle a lambda in via a list to defer that flattening.
        [lambda: runfiles.empty_filenames],
        map_each = map_zip_empty_filenames,
        allow_closure = True,
    )
    manifest.add("rf-empty|" + _INIT_PY)

    inputs = [zip_main]
    zip_repo_mapping_manifest = maybe_create_repo_mapping(
        ctx = ctx,
        runfiles = runfiles,
    )
    if zip_repo_mapping_manifest:
        manifest.add(
            zip_repo_mapping_manifest.path,
            format = "rf-root-symlink|0|_repo_mapping|%s",
        )
        inputs.append(zip_repo_mapping_manifest)

    zipper_args = ctx.actions.args()
    zipper_args.add(output)
    zipper_args.add(ctx.workspace_name, format = "--workspace-name=%s")
    zipper_args.add(
        str(int(_py_builtins.get_legacy_external_runfiles(ctx))),
        format = "--legacy-external-runfiles=%s",
    )
    zipper_args.add("--compression=6")
    zipper_args.add("--runfiles-dir=" + _ZIP_RUNFILES_DIRECTORY_NAME)
    zipper_args.add(
        "\\" if is_windows_platform(ctx) else "/",
        format = "--target-platform-pathsep=%s",
    )

    actions_run(
        ctx,
        executable = zipper.executable,
        toolchain = zipper.toolchain,
        arguments = zipper.prefix_args + [manifest, zipper_args],
        inputs = depset(inputs, transitive = [runfiles.files]),
        outputs = [output],
        mnemonic = "PythonZipper",
        progress_message = "Building Python zip: %{label}",
    )

def _create_zip_file_with_bazel_zipper(ctx, *, output, zip_main, runfiles):
    workspace_name = ctx.workspace_name
    legacy_external_runfiles = _py_builtins.get_legacy_external_runfiles(ctx)

    manifest = ctx.actions.args()
    manifest.use_param_file("@%s", use_always = True)
    manifest.set_param_file_format("multiline")

    manifest.add("__main__.py={}".format(zip_main.path))
    manifest.add("__init__.py=")
    manifest.add(
        "{}=".format(_get_zip_runfiles_path(_INIT_PY, workspace_name)),
    )

    def map_zip_empty_filenames(list_paths_cb):
        return [
            # FIXME @aignas 2025-12-06: what kind of paths do we expect here? Will they
            # ever start with `../` or `external`?
            _get_zip_runfiles_path_legacy(path, workspace_name, legacy_external_runfiles) + "="
            for path in list_paths_cb().to_list()
        ]

    manifest.add_all(
        # NOTE: Accessing runfiles.empty_filenames implicitly flattens the runfiles.
        # Smuggle a lambda in via a list to defer that flattening.
        [lambda: runfiles.empty_filenames],
        map_each = map_zip_empty_filenames,
        allow_closure = True,
    )

    label = ctx.label

    def map_zip_runfiles(file):
        # Bazel's zipper reads through symlinks, so it can't store declared
        # (relative) symlinks such as the venv interpreter of a py_binary in
        # the runfiles. Fail with a clear message instead of a missing file
        # error. This runs when the zip is built, not during analysis, so
        # targets that don't build their zip are unaffected.
        if zipper_is_symlink(file) == "1":
            fail((
                "Building the Python zip of {label} requires the exec tools " +
                "toolchain with an exec runtime, because the runfiles " +
                "contain the symlink {path}, which Bazel's zipper can't " +
                "store. Register a `py_exec_tools_toolchain` (rules_python " +
                "registers one with its toolchains unless " +
                "--@rules_python//python/config_settings:exec_tools_toolchain=disabled)."
            ).format(label = label, path = file.short_path))
        return (
            # NOTE: Use "+" for performance
            _get_zip_runfiles_path_legacy(file.short_path, workspace_name, legacy_external_runfiles) +
            "=" + file.path
        )

    manifest.add_all(runfiles.files, map_each = map_zip_runfiles, allow_closure = True)

    inputs = [zip_main]
    zip_repo_mapping_manifest = maybe_create_repo_mapping(
        ctx = ctx,
        runfiles = runfiles,
    )
    if zip_repo_mapping_manifest:
        manifest.add("{}/_repo_mapping={}".format(
            _ZIP_RUNFILES_DIRECTORY_NAME,
            zip_repo_mapping_manifest.path,
        ))
        inputs.append(zip_repo_mapping_manifest)

    zip_cli_args = ctx.actions.args()
    zip_cli_args.add("cC")
    zip_cli_args.add(output)

    ctx.actions.run(
        executable = ctx.executable._zipper,
        arguments = [zip_cli_args, manifest],
        inputs = depset(inputs, transitive = [runfiles.files]),
        outputs = [output],
        use_default_shell_env = True,
        mnemonic = "PythonZipper",
        progress_message = "Building Python zip: %{label}",
    )

def _get_zip_runfiles_path(path, workspace_name = ""):
    # NOTE @aignas 2025-12-06: This is to avoid the prefix checking in the very
    # trivial case that is always happening once per this function call

    # NOTE: Use "+" for performance
    if workspace_name:
        # NOTE: Use "+" for performance
        return _ZIP_RUNFILES_DIRECTORY_NAME + "/" + workspace_name + "/" + path
    else:
        return _ZIP_RUNFILES_DIRECTORY_NAME + "/" + path

def _get_zip_runfiles_path_legacy(path, workspace_name, legacy_external_runfiles):
    if legacy_external_runfiles and path.startswith(_EXTERNAL_PATH_PREFIX):
        return _get_zip_runfiles_path(path.removeprefix(_EXTERNAL_PATH_PREFIX))
    elif path.startswith("../"):
        # NOTE: External runfiles (artifacts in other repos) will have a leading
        # path component of "../" so that they refer outside the main workspace
        # directory and into the runfiles root. So we simplify it, e.g.
        # "workspace/../foo/bar" to simply "foo/bar".
        return _get_zip_runfiles_path(path[3:])
    else:
        return _get_zip_runfiles_path(path, workspace_name)

def _create_executable_zip_file(
        ctx,
        *,
        output,
        coverage,
        zip_file,
        stage2_bootstrap,
        runtime_details,
        venv):
    prelude = ctx.actions.declare_file(
        "{}_zip_prelude.sh".format(output.basename),
        sibling = output,
    )
    if stage2_bootstrap:
        _create_stage1_bootstrap(
            ctx,
            output = prelude,
            coverage = coverage,
            stage2_bootstrap = stage2_bootstrap,
            runtime_details = runtime_details,
            is_for_zip = True,
            venv = venv,
        )
    else:
        ctx.actions.write(prelude, "#!/usr/bin/env python3\n")

    args = ctx.actions.args()
    args.add(prelude)
    args.add(zip_file)
    args.add(output)
    exe_zip_maker = get_shrubbery_tool(
        ctx,
        "exe_zip_maker",
        ctx.attr._exe_zip_maker,
    )
    actions_run(
        ctx,
        executable = exe_zip_maker.executable,
        toolchain = exe_zip_maker.toolchain,
        arguments = exe_zip_maker.prefix_args + [args],
        inputs = depset([prelude, zip_file]),
        outputs = [output],
        mnemonic = "PyBuildExecutableZip",
        progress_message = "Build Python zip executable: %{label}",
    )

def _get_cc_details_for_binary(ctx, extra_deps):
    cc_info = collect_cc_info(ctx, extra_deps = extra_deps)
    return create_cc_details_struct(
        cc_info_for_propagating = cc_info,
        cc_info_for_self_link = cc_info,
        cc_info_with_extra_link_time_libraries = None,
        extra_runfiles = ctx.runfiles(),
        cc_toolchain = None,
        feature_config = None,
    )

def _get_interpreter_path(ctx, *, runtime, flag_interpreter_path):
    # Hack around the fact that the autodetecting Python toolchain, which is
    # automatically registered, does not yet support Windows. In this case,
    # we want to fall back on --python_path. See tools/python/toolchain.bzl.
    # TODO(#7844): Remove this hack when the autodetecting toolchain has a
    # Windows implementation.
    if (
        runtime and
        runtime.interpreter_path != "/_magic_pyruntime_sentinel_do_not_use"
    ):
        if runtime.interpreter_path:
            interpreter_path = runtime.interpreter_path
        else:
            interpreter_path = "{}/{}".format(
                ctx.workspace_name,
                runtime.interpreter.short_path,
            )

            # NOTE: External runfiles (artifacts in other repos) will have a
            # leading path component of "../" so that they refer outside the
            # main workspace directory and into the runfiles root. By
            # normalizing, we simplify e.g. "workspace/../foo/bar" to simply
            # "foo/bar"
            interpreter_path = paths.normalize(interpreter_path)

    elif flag_interpreter_path:
        interpreter_path = flag_interpreter_path
    else:
        fail("Unable to determine interpreter path")

    return interpreter_path

def _get_native_deps_dso_name(ctx):
    _ = ctx  # @unused
    fail("Building native deps DSO not supported.")

def py_executable_base_impl(ctx, *, semantics, is_test, inherited_environment = []):
    """Base rule implementation for a Python executable.

    Google and Bazel call this common base and apply customizations using the
    semantics object.

    Args:
        ctx: The rule ctx
        semantics: BinarySemantics struct; see create_binary_semantics_struct()
        is_test: bool, True if the rule is a test rule (has `test=True`),
            False if not (has `executable=True`)
        inherited_environment: List of str; additional environment variable
            names that should be inherited from the runtime environment when the
            executable is run.
    Returns:
        DefaultInfo provider for the executable
    """
    _validate_executable(ctx)

    if not ctx.attr.main_module:
        main_py = determine_main(ctx)
    else:
        main_py = None

    # Keep a reference to the main source file (before it may be replaced with a
    # precompiled pyc below) so the test-main validation can statically analyze
    # the original source.
    main_py_source = main_py
    direct_sources = filter_to_direct_sources(ctx.files.srcs)
    precompile_result = maybe_precompile(ctx, direct_sources)

    required_py_files = filter_to_py_srcs(precompile_result.keep_srcs)
    required_pyc_files = []
    implicit_pyc_files = []
    implicit_pyc_source_files = filter_to_py_srcs(direct_sources)

    if ctx.attr.precompile == PrecompileAttr.ENABLED:
        required_pyc_files.extend(precompile_result.pyc_files)
    else:
        implicit_pyc_files.extend(precompile_result.pyc_files)

    # Sourceless precompiled builds omit the main py file from outputs, so
    # main has to be pointed to the precompiled main instead.
    # NOTE: main_py is None when main_module is used
    if (main_py != None and
        main_py not in precompile_result.keep_srcs and
        PycCollectionAttr.is_pyc_collection_enabled(ctx)):
        main_py = precompile_result.py_to_pyc_map[main_py]

    executable = _declare_executable_file(ctx)
    default_outputs = builders.DepsetBuilder()
    default_outputs.add(executable)
    default_outputs.add(precompile_result.keep_srcs)
    default_outputs.add(required_pyc_files)

    extra_deps = []

    # The debugger dependency should be prevented by select() config elsewhere,
    # but just to be safe, also guard against adding it to the output here.
    if not _is_tool_config(ctx):
        extra_deps.append(ctx.attr._debugger_flag)

    coverage = _get_coverage_details(ctx)
    if coverage.dep:
        extra_deps.append(coverage.dep)

    imports = collect_imports(ctx, extra_deps = extra_deps)
    runtime_details = _get_runtime_details(
        ctx,
        include_coverage_tool = not bool(coverage.dep),
    )
    cc_details = _get_cc_details_for_binary(ctx, extra_deps = extra_deps)
    native_deps_details = _get_native_deps_details(
        ctx,
        semantics = semantics,
        cc_details = cc_details,
        is_test = is_test,
    )
    runfiles_details = _get_base_runfiles_for_binary(
        ctx,
        executable = executable,
        extra_deps = extra_deps,
        required_py_files = required_py_files,
        required_pyc_files = required_pyc_files,
        implicit_pyc_files = implicit_pyc_files,
        implicit_pyc_source_files = implicit_pyc_source_files,
        runtime_runfiles = runtime_details.runfiles,
        extra_common_runfiles = [
            cc_details.extra_runfiles,
            native_deps_details.runfiles,
        ],
    )
    exec_result = _create_executable(
        ctx,
        coverage = coverage,
        executable = executable,
        main_py = main_py,
        imports = imports,
        is_test = is_test,
        runtime_details = runtime_details,
        cc_details = cc_details,
        native_deps_details = native_deps_details,
        runfiles_details = runfiles_details,
        extra_deps = extra_deps,
    )
    default_outputs.add(exec_result.extra_default_outputs)

    extra_exec_runfiles = exec_result.extra_runfiles.merge(
        ctx.runfiles(transitive_files = exec_result.extra_default_outputs),
    )

    # Copy any existing fields in case of company patches.
    runfiles_details = struct(**(
        structs.to_dict(runfiles_details) | dict(
            default_runfiles = runfiles_details.default_runfiles.merge(extra_exec_runfiles),
            data_runfiles = runfiles_details.data_runfiles.merge(extra_exec_runfiles),
        )
    ))

    providers = []

    _add_provider_default_info(
        providers,
        ctx,
        executable = executable,
        default_outputs = default_outputs.build(),
        runfiles_details = runfiles_details,
    )
    _add_provider_instrumented_files_info(providers, ctx)
    _add_provider_run_environment_info(providers, ctx, inherited_environment)
    _add_provider_py_executable_info(
        providers,
        app_runfiles = exec_result.app_runfiles,
        build_data_file = runfiles_details.build_data.build_data_file,
        interpreter_args = ctx.attr.interpreter_args,
        interpreter_path = runtime_details.executable_interpreter_path,
        main_py = main_py,
        runfiles_without_exe = runfiles_details.runfiles_without_exe,
        stage2_bootstrap = exec_result.stage2_bootstrap,
        venv_app_symlinks = exec_result.venv_app_symlinks,
        venv_interpreter_runfiles = exec_result.venv_interpreter_runfiles,
        venv_interpreter_symlinks = exec_result.venv_interpreter_symlinks,
        venv_python_exe = exec_result.venv_python_exe,
        venv_runfiles = exec_result.venv_runfiles,
    )
    _add_provider_py_runtime_info(providers, runtime_details)
    _add_provider_py_cc_link_params_info(providers, cc_details.cc_info_for_propagating)
    py_info = _add_provider_py_info(
        providers,
        ctx = ctx,
        original_sources = direct_sources,
        required_py_files = required_py_files,
        required_pyc_files = required_pyc_files,
        implicit_pyc_files = implicit_pyc_files,
        implicit_pyc_source_files = implicit_pyc_source_files,
        imports = imports,
    )
    output_groups = dict(exec_result.output_groups)
    if is_test:
        _maybe_add_test_main_validation(ctx, main_py_source, output_groups)
    _add_provider_output_group_info(providers, py_info, output_groups)

    return providers

def _maybe_add_test_main_validation(ctx, main_py, output_groups):
    """Adds a validation action that checks the test main actually runs tests.

    This is a safeguard against the common pitfall of defining test classes or
    functions but forgetting to invoke a test runner, which causes the test to
    silently pass without running anything. See the
    `//python/config_settings:validate_test_main` flag.

    Args:
        ctx: Rule ctx.
        main_py: File or None; the main entry point source file. None when the
            target uses `main_module` (which can't be statically analyzed here).
        output_groups: dict[str, depset[File]]; mutated in place to add the
            `_validation` output group when a validation action is created.
    """
    if not ValidateTestMainFlag.is_enabled(ctx):
        return

    # `main_module` targets execute a module by name; there's no single source
    # file to statically analyze, so the check doesn't apply.
    if main_py == None:
        return

    validator = get_shrubbery_tool(
        ctx,
        "py_test_main_validator",
        ctx.attr._validate_test_main,
    )
    if not validator.from_shrubbery_toolchain:
        exec_tools_toolchain = ctx.toolchains[EXEC_TOOLS_TOOLCHAIN_TYPE]
        if (
            exec_tools_toolchain == None or
            exec_tools_toolchain.exec_tools.exec_runtime == None
        ):
            fail(
                "Validating py_test main modules requires the exec tools " +
                "toolchain with an exec runtime, but none was found. Either " +
                "register one or set " +
                "--@rules_python//python/config_settings:validate_test_main=disabled.",
            )

    validation_output = ctx.actions.declare_file(ctx.label.name + "_validate_test_main.txt")

    args = ctx.actions.args()
    args.add(main_py, format = "--src=%s")
    args.add(main_py.short_path, format = "--src_name=%s")
    args.add(str(ctx.label), format = "--label=%s")
    args.add(validation_output, format = "--output=%s")

    actions_run(
        ctx,
        executable = validator.executable,
        toolchain = validator.toolchain,
        arguments = validator.prefix_args + [args],
        inputs = [main_py],
        outputs = [validation_output],
        mnemonic = "PyValidateTestMain",
        progress_message = "Validating py_test main %{label}",
    )
    if "_validation" in output_groups:
        output_groups["_validation"] = depset([validation_output], transitive = [output_groups["_validation"]])
    else:
        output_groups["_validation"] = depset([validation_output])

def _get_build_info(ctx, cc_toolchain):
    if hasattr(py_internal, "cc_toolchain_build_info_files"):
        build_info_files = py_internal.cc_toolchain_build_info_files(cc_toolchain)
    else:
        build_info_files = cc_toolchain._build_info_files
    if cc_helper.is_stamping_enabled(ctx):
        # Makes the target depend on BUILD_INFO_KEY, which helps to discover stamped targets
        # See b/326620485 for more details.
        ctx.version_file  # buildifier: disable=no-effect
        return build_info_files.non_redacted_build_info_files.to_list()
    else:
        return build_info_files.redacted_build_info_files.to_list()

def _validate_executable(ctx):
    if ctx.attr.python_version == "PY2":
        fail("It is not allowed to use Python 2")

    if ctx.attr.main and ctx.attr.main_module:
        fail((
            "Only one of main and main_module can be set, got: " +
            "main={}, main_module={}"
        ).format(ctx.attr.main, ctx.attr.main_module))

def _declare_executable_file(ctx):
    if is_windows_platform(ctx):
        executable = ctx.actions.declare_file(ctx.label.name + ".exe")
    else:
        executable = ctx.actions.declare_file(ctx.label.name)

    return executable

def _get_runtime_details(ctx, *, include_coverage_tool = True):
    """Gets various information about the Python runtime to use.

    While most information comes from the toolchain, various legacy and
    compatibility behaviors require computing some other information.

    Args:
        ctx: Rule ctx
        include_coverage_tool: bool; whether to stage `runtime.coverage_tool`
            and `runtime.coverage_files` when coverage is enabled.

    Returns:
        A struct; see inline-field comments of the return value for details.
    """

    # Bazel has --python_path. This flag has a computed default of "python" when
    # its actual default is null (see
    # TOOD(bazelbuild/bazel#7901): Remove this once --python_path flag is removed.

    flag_interpreter_path = read_possibly_native_flag(ctx, "python_path")
    if not flag_interpreter_path.startswith("python") and not paths.is_absolute(flag_interpreter_path):
        fail("'python_path' must be an absolute path or a name to be resolved from the system PATH (e.g., 'python', 'python3').")

    toolchain = ctx.toolchains[TOOLCHAIN_TYPE]
    effective_runtime = _get_runtime_from_toolchain(toolchain)
    runtime_files = get_runtime_files(
        ctx,
        effective_runtime,
        include_coverage_tool = include_coverage_tool,
    )
    runtime_runfiles = ctx.runfiles(transitive_files = runtime_files)

    # Toolchains built without py_runtime_pair may omit this private field.
    if (
        hasattr(toolchain, "_py3_runtime_runfiles") and
        toolchain._py3_runtime_runfiles != None
    ):
        runtime_runfiles = runtime_runfiles.merge(
            toolchain._py3_runtime_runfiles,
        )

    executable_interpreter_path = _get_interpreter_path(
        ctx,
        runtime = effective_runtime,
        flag_interpreter_path = flag_interpreter_path,
    )

    return struct(
        # PyRuntimeInfo: The runtime that should be used.
        effective_runtime = effective_runtime,
        # str; Path to the Python interpreter to use for running the executable
        # itself (not the bootstrap script). Either an absolute path (which
        # means it is platform-specific), or a runfiles-relative path (which
        # means the interpreter should be within `runtime_files`)
        executable_interpreter_path = executable_interpreter_path,
        # runfiles: Additional runfiles specific to the runtime that should
        # be included. For in-build runtimes, this should include the interpreter
        # and any supporting files.
        runfiles = runtime_runfiles,
    )

def get_runtime_files(ctx, runtime, *, include_coverage_tool = True):
    """Returns the runtime files an executable puts into its runfiles.

    Args:
        ctx: {type}`ctx` the rule or aspect ctx.
        runtime: {type}`PyRuntimeInfo` the runtime of the executable.
        include_coverage_tool: {type}`bool` whether to include
            `runtime.coverage_tool` and `runtime.coverage_files` when coverage
            is enabled.

    Returns:
        {type}`depset[File]`
    """
    direct = []  # List of files
    transitive = []  # List of depsets
    if runtime.interpreter:
        direct.append(runtime.interpreter)
        transitive.append(runtime.files)

    if ctx.configuration.coverage_enabled and include_coverage_tool:
        if runtime.coverage_tool:
            direct.append(runtime.coverage_tool)
        if runtime.coverage_files:
            transitive.append(runtime.coverage_files)
    return depset(direct = direct, transitive = transitive)

def _get_runtime_from_toolchain(toolchain):
    """Returns the validated Python 3 runtime from the selected toolchain."""

    if not hasattr(toolchain, "py3_runtime"):
        fail("Python toolchain field 'py3_runtime' is missing")
    if not toolchain.py3_runtime:
        fail("Python toolchain missing py3_runtime")
    py3_runtime = toolchain.py3_runtime

    if py3_runtime.python_version != "PY3":
        fail("Python toolchain py3_runtime must be python_version=PY3, got {}".format(
            py3_runtime.python_version,
        ))
    return py3_runtime

def _get_base_runfiles_for_binary(
        ctx,
        *,
        executable,
        extra_deps,
        required_py_files,
        required_pyc_files,
        implicit_pyc_files,
        implicit_pyc_source_files,
        runtime_runfiles,
        extra_common_runfiles):
    """Returns the set of runfiles necessary prior to executable creation.

    NOTE: The term "common runfiles" refers to the runfiles that are common to
        runfiles_without_exe, default_runfiles, and data_runfiles.

    Args:
        ctx: The rule ctx.
        executable: The main executable output.
        extra_deps: List of Targets; additional targets whose runfiles
            will be added to the common runfiles.
        required_py_files: `depset[File]` the direct, `.py` sources for the
            target that **must** be included by downstream targets. This should
            only be Python source files. It should not include pyc files.
        required_pyc_files: `depset[File]` the direct `.pyc` files this target
            produces.
        implicit_pyc_files: `depset[File]` pyc files that are only used if pyc
            collection is enabled.
        implicit_pyc_source_files: `depset[File]` source files for implicit pyc
            files that are used when the implicit pyc files are not.
        runtime_runfiles: runfiles for the python runtime.
        extra_common_runfiles: List of runfiles; additional runfiles that
            will be added to the common runfiles.

    Returns:
        struct with attributes:
        * default_runfiles: The default runfiles
        * data_runfiles: The data runfiles
        * runfiles_without_exe: The default runfiles, but without the executable
          or files specific to the original program/executable.
        * build_data: struct returned by `_write_build_data`.
        * app_runfiles: Runfiles for user-space dependencies (doesn't
          include the runtime or build data files)
    """
    app_runfiles = builders.RunfilesBuilder()
    app_runfiles.files.add(required_py_files)
    app_runfiles.files.add(required_pyc_files)
    pyc_collection_enabled = PycCollectionAttr.is_pyc_collection_enabled(ctx)
    if pyc_collection_enabled:
        app_runfiles.files.add(implicit_pyc_files)
    else:
        app_runfiles.files.add(implicit_pyc_source_files)

    for dep in (ctx.attr.deps + extra_deps):
        if not (PyInfo in dep or (BuiltinPyInfo != None and BuiltinPyInfo in dep)):
            continue
        info = dep[PyInfo] if PyInfo in dep else dep[BuiltinPyInfo]
        app_runfiles.files.add(py_info_runfiles_files(info, pyc_collection_enabled))

    app_runfiles.runfiles.append(collect_runfiles(ctx))
    if extra_deps:
        app_runfiles.add_targets(extra_deps)
    app_runfiles.add(extra_common_runfiles)

    app_runfiles = app_runfiles.build(ctx)

    if _should_create_init_files(ctx):
        # buildifier: disable=print
        print(
            """
======================================================================
WARNING: Target {} is using implicit __init__.py creation.
  This diabolic behavior is deprecated and will be disabled by default in a
  future release.
  See https://github.com/bazel-contrib/rules_python/issues/2945

  Ensure all __init__.py files are explicitly created and
  added to the srcs or deps of your targets.

  Disable implicit creation for your module in MODULE.bazel:

    rules_python_config = use_extension("@rules_python//python/extensions:config.bzl", "config")
    rules_python_config.explicit_init_py(default = True)

  Or for a specific target by setting:

    legacy_create_init = 0

  Or globally with the following Bazel flag:

    --incompatible_default_to_explicit_init_py
======================================================================
            """.rstrip().format(ctx.label),
        )
        app_runfiles = _py_builtins.merge_runfiles_with_generated_inits_empty_files_supplier(
            ctx = ctx,
            runfiles = app_runfiles,
        )

    runfiles_without_exe = builders.RunfilesBuilder()
    runfiles_without_exe.add(app_runfiles)
    runfiles_without_exe.add(runtime_runfiles)
    build_data = _write_build_data(ctx)
    runfiles_without_exe.add(build_data.files)

    runfiles_without_exe = runfiles_without_exe.build(ctx)

    runfiles_with_exe = runfiles_without_exe.merge(ctx.runfiles([executable]))

    # There are three types of runfiles:
    # 1. app: Deps added by a user. This is akin to the typical files that would
    #    be in a traditional venv. No Python runtime files or build data files.
    # 2. without-exe: (1) + build data + python runtime
    # 3. binary (default/data runfiles): (2) + main executable
    return struct(
        app_runfiles = app_runfiles,
        build_data = build_data,
        data_runfiles = runfiles_with_exe,
        default_runfiles = runfiles_with_exe,
        runfiles_without_exe = runfiles_without_exe,
    )

def _write_build_data(ctx):
    """Writes the build data file and collects the workspace status files.

    Args:
        ctx: The rule ctx.

    Returns:
        struct with attributes:
        * build_data_file: File; the `TARGET` and `STAMPED` lines of the build
          data.
        * volatile_status_file: File | None; `ctx.version_file` if stamping is
          enabled, otherwise None.
        * stable_status_file: File | None; `ctx.info_file` if stamping is
          enabled, otherwise None.
        * files: list[File]; the files above that exist, to add to the
          runfiles.
    """
    stamped = is_stamping_enabled(ctx)
    build_data_file = ctx.actions.declare_file(ctx.label.name + ".build_data.txt")
    ctx.actions.write(
        output = build_data_file,
        content = ctx.actions.args()
            .set_param_file_format("multiline")
            .add(str(ctx.label), format = "TARGET %s")
            .add("STAMPED TRUE" if stamped else "STAMPED FALSE"),
    )
    volatile_status_file = None
    stable_status_file = None
    files = [build_data_file]
    if stamped:
        # The workspace status files are read at runtime, so the executable
        # always sees the values of the latest build. Bazel ignores changes to
        # `ctx.version_file` when checking whether actions are up to date, so
        # volatile keys never invalidate the executable or its consumers.
        # Changes to `ctx.info_file` invalidate them like any other runfile.
        volatile_status_file = ctx.version_file
        stable_status_file = ctx.info_file
        files = [build_data_file, volatile_status_file, stable_status_file]

    return struct(
        # File: the `TARGET` and `STAMPED` lines of the build data.
        build_data_file = build_data_file,
        # File | None: `ctx.version_file` if stamping is enabled.
        volatile_status_file = volatile_status_file,
        # File | None: `ctx.info_file` if stamping is enabled.
        stable_status_file = stable_status_file,
        # list[File]: the files above that exist, to add to the runfiles.
        files = files,
    )

def _status_file_runfiles_path(ctx, status_file):
    if not status_file:
        return ""
    return runfiles_root_path(ctx, status_file.short_path)

def _get_native_deps_details(ctx, *, semantics, cc_details, is_test):
    if not semantics.should_build_native_deps_dso(ctx):
        return struct(dso = None, runfiles = ctx.runfiles())

    cc_info = cc_details.cc_info_for_self_link

    if not cc_info.linking_context.linker_inputs:
        return struct(dso = None, runfiles = ctx.runfiles())

    dso = ctx.actions.declare_file(semantics.get_native_deps_dso_name(ctx))
    share_native_deps = py_internal.share_native_deps(ctx)
    cc_feature_config = cc_details.feature_config
    if share_native_deps:
        linked_lib = _create_shared_native_deps_dso(
            ctx,
            cc_info = cc_info,
            is_test = is_test,
            requested_features = cc_feature_config.requested_features,
            feature_configuration = cc_feature_config.feature_configuration,
            cc_toolchain = cc_details.cc_toolchain,
        )
        ctx.actions.symlink(
            output = dso,
            target_file = linked_lib,
            progress_message = "Symlinking shared native deps for %{label}",
        )
    else:
        linked_lib = dso

    # The regular cc_common.link API can't be used because several
    # args are private-use only; see # private comments
    getattr(py_internal, "link", cc_common.link)(
        name = ctx.label.name,
        actions = ctx.actions,
        linking_contexts = [cc_info.linking_context],
        output_type = "dynamic_library",
        never_link = True,  # private
        native_deps = True,  # private
        feature_configuration = cc_feature_config.feature_configuration,
        cc_toolchain = cc_details.cc_toolchain,
        test_only_target = is_test,  # private
        stamp = 1 if is_stamping_enabled(ctx) else 0,
        main_output = linked_lib,  # private
        use_shareable_artifact_factory = True,  # private
    )
    return struct(
        dso = dso,
        runfiles = ctx.runfiles(files = [dso]),
    )

def _linkstamp_file(linkstamp):
    if hasattr(py_internal, "linkstamp_file"):
        return py_internal.linkstamp_file(linkstamp)
    return linkstamp.file()

def _create_shared_native_deps_dso(
        ctx,
        *,
        cc_info,
        is_test,
        feature_configuration,
        requested_features,
        cc_toolchain):
    linkstamps = [
        _linkstamp_file(linkstamp)
        for linker_input in cc_info.linking_context.linker_inputs.to_list()
        for linkstamp in linker_input.linkstamps
    ]

    partially_disabled_thin_lto = (
        cc_common.is_enabled(
            feature_name = "thin_lto_linkstatic_tests_use_shared_nonlto_backends",
            feature_configuration = feature_configuration,
        ) and not cc_common.is_enabled(
            feature_name = "thin_lto_all_linkstatic_use_shared_nonlto_backends",
            feature_configuration = feature_configuration,
        )
    )
    dso_hash = _get_shared_native_deps_hash(
        linker_inputs = cc_helper.get_static_mode_params_for_dynamic_library_libraries(
            depset([
                lib
                for linker_input in cc_info.linking_context.linker_inputs.to_list()
                for lib in linker_input.libraries
            ]),
        ),
        link_opts = [
            flag
            for input in cc_info.linking_context.linker_inputs.to_list()
            for flag in input.user_link_flags
        ],
        linkstamps = linkstamps,
        build_info_artifacts = _get_build_info(ctx, cc_toolchain) if linkstamps else [],
        features = requested_features,
        is_test_target_partially_disabled_thin_lto = is_test and partially_disabled_thin_lto,
    )
    return py_internal.declare_shareable_artifact(ctx, "_nativedeps/%x.so" % dso_hash)

# This is a minimal version of NativeDepsHelper.getSharedNativeDepsPath, see
# com.google.devtools.build.lib.rules.nativedeps.NativeDepsHelper#getSharedNativeDepsPath
# The basic idea is to take all the inputs that affect linking and encode (via
# hashing) them into the filename.
# TODO(b/234232820): The settings that affect linking must be kept in sync with the actual
# C++ link action. For more information, see the large descriptive comment on
# NativeDepsHelper#getSharedNativeDepsPath.
def _get_shared_native_deps_hash(
        *,
        linker_inputs,
        link_opts,
        linkstamps,
        build_info_artifacts,
        features,
        is_test_target_partially_disabled_thin_lto):
    # NOTE: We use short_path because the build configuration root in which
    # files are always created already captures the configuration-specific
    # parts, so no need to include them manually.
    parts = []
    for artifact in linker_inputs:
        parts.append(artifact.short_path)
    parts.append(str(len(link_opts)))
    parts.extend(link_opts)
    for artifact in linkstamps:
        parts.append(artifact.short_path)
    for artifact in build_info_artifacts:
        parts.append(artifact.short_path)
    parts.extend(sorted(features))

    # Sharing of native dependencies may cause an {@link
    # ActionConflictException} when ThinLTO is disabled for test and test-only
    # targets that are statically linked, but enabled for other statically
    # linked targets. This happens in case the artifacts for the shared native
    # dependency are output by {@link Action}s owned by the non-test and test
    # targets both. To fix this, we allow creation of multiple artifacts for the
    # shared native library - one shared among the test and test-only targets
    # where ThinLTO is disabled, and the other shared among other targets where
    # ThinLTO is enabled. See b/138118275
    parts.append("1" if is_test_target_partially_disabled_thin_lto else "0")

    return hash("".join(parts))

def determine_main(ctx):
    """Determine the main entry point .py source file.

    Args:
        ctx: The rule ctx.

    Returns:
        Artifact; the main file. If one can't be found, an error is raised.
    """
    if ctx.attr.main:
        proposed_main = ctx.attr.main.label.name
        if not proposed_main.endswith(".py"):
            fail("main must end in '.py'")
    else:
        if ctx.label.name.endswith(".py"):
            fail("name must not end in '.py'")
        proposed_main = ctx.label.name + ".py"

    main_files = [src for src in ctx.files.srcs if _path_endswith(src.short_path, proposed_main)]
    if not main_files:
        if ctx.attr.main:
            fail("could not find '{}' as specified by 'main' attribute".format(proposed_main))
        else:
            fail(("corresponding default '{}' does not appear in srcs. Add " +
                  "it or override default file name with a 'main' attribute").format(
                proposed_main,
            ))

    elif len(main_files) > 1:
        if ctx.attr.main:
            fail(("file name '{}' specified by 'main' attributes matches multiple files. " +
                  "Matches: {}").format(
                proposed_main,
                csv([f.short_path for f in main_files]),
            ))
        else:
            fail(("default main file '{}' matches multiple files in srcs. Perhaps specify " +
                  "an explicit file with 'main' attribute? Matches were: {}").format(
                proposed_main,
                csv([f.short_path for f in main_files]),
            ))
    return main_files[0]

def _path_endswith(path, endswith):
    # Use slash to anchor each path to prevent e.g.
    # "ab/c.py".endswith("b/c.py") from incorrectly matching.
    return ("/" + path).endswith("/" + endswith)

def is_stamping_enabled(ctx):
    """Tells if stamping is enabled or not.

    Args:
        ctx: The rule ctx
    Returns:
        bool; True if stamping is enabled, False if not.
    """

    # Always ignore stamping for exec config. This mitigates stamping
    # invalidating build action caching.
    if _is_tool_config(ctx):
        return False

    return _is_stamping_enabled_for_attr(ctx.attr)

def _is_tool_config(ctx):
    # NOTE: The is_tool_configuration() function is only usable by builtins.
    # See https://github.com/bazelbuild/bazel/issues/14444 for the FR for
    # a more public API. Until that's available, py_internal to the rescue.
    return py_internal.is_tool_configuration(ctx)

def _add_provider_default_info(providers, ctx, *, executable, default_outputs, runfiles_details):
    """Adds the DefaultInfo provider.

    Args:
        providers: list of providers to append to.
        ctx: The rule ctx.
        executable: File; the target's executable file.
        default_outputs: depset of Files; the files for DefaultInfo.files
        runfiles_details: runfiles that will become the default and data runfiles.
    """
    providers.append(DefaultInfo(
        executable = executable,
        files = default_outputs,
        default_runfiles = _py_builtins.make_runfiles_respect_legacy_external_runfiles(
            ctx,
            runfiles_details.default_runfiles,
        ),
        data_runfiles = _py_builtins.make_runfiles_respect_legacy_external_runfiles(
            ctx,
            runfiles_details.data_runfiles,
        ),
    ))

def _add_provider_instrumented_files_info(providers, ctx):
    """Adds the InstrumentedFilesInfo provider.

    Args:
        providers: list of providers to append to.
        ctx: The rule ctx.
    """
    providers.append(create_instrumented_files_info(ctx))

def _add_provider_run_environment_info(providers, ctx, inherited_environment):
    """Adds the RunEnvironmentInfo provider.

    Args:
        providers: list of providers to append to.
        ctx: The rule ctx.
        inherited_environment: list of strings; Environment variable names
            that should be inherited from the environment the executuble
            is run within.
    """
    expanded_env = {}
    for key, value in ctx.attr.env.items():
        expanded_env[key] = _py_builtins.expand_location_and_make_variables(
            ctx = ctx,
            attribute_name = "env[{}]".format(key),
            expression = value,
            targets = ctx.attr.data,
        )
    if "PYTHONBREAKPOINT" not in inherited_environment:
        inherited_environment = inherited_environment + ["PYTHONBREAKPOINT"]
    providers.append(RunEnvironmentInfo(
        environment = expanded_env,
        inherited_environment = inherited_environment,
    ))

def _add_provider_py_executable_info(
        providers,
        *,
        app_runfiles,
        build_data_file,
        interpreter_args,
        interpreter_path,
        main_py,
        runfiles_without_exe,
        stage2_bootstrap,
        venv_app_symlinks,
        venv_interpreter_runfiles,
        venv_interpreter_symlinks,
        venv_python_exe,
        venv_runfiles):
    """Adds the PyExecutableInfo provider.

    Args:
        providers: list of providers to append to.
        app_runfiles: runfiles; the runfiles for the application (deps, etc).
        build_data_file: File; a file with build stamp information.
        interpreter_args: list of strings; arguments to pass to the interpreter.
        interpreter_path: str; path to the Python interpreter.
        main_py: File; the main .py entry point.
        runfiles_without_exe: runfiles; the default runfiles, but without the executable.
        stage2_bootstrap: File; the stage 2 bootstrap script.
        venv_app_symlinks: depset[ExplicitSymlink]; symlinks to create for the
          venv that are the application (deps, etc).
        venv_interpreter_runfiles: runfiles; runfiles specific to the interpreter for the venv.
        venv_interpreter_symlinks: depset[ExplicitSymlink]; interpreter-specific symlinks to create for the venv.
        venv_python_exe: File; the python executable in the venv.
        venv_runfiles: runfiles; the venv's files for the application.
    """
    providers.append(PyExecutableInfo(
        app_runfiles = app_runfiles,
        build_data_file = build_data_file,
        interpreter_args = interpreter_args,
        interpreter_path = interpreter_path,
        main = main_py,
        runfiles_without_exe = runfiles_without_exe,
        stage2_bootstrap = stage2_bootstrap,
        venv_app_symlinks = venv_app_symlinks,
        venv_interpreter_runfiles = venv_interpreter_runfiles,
        venv_interpreter_symlinks = venv_interpreter_symlinks,
        venv_python_exe = venv_python_exe,
        venv_runfiles = venv_runfiles,
    ))

def _add_provider_py_runtime_info(providers, runtime_details):
    """Adds the PyRuntimeInfo provider.

    Args:
        providers: list of providers to append to.
        runtime_details: struct of runtime information; see _get_runtime_details()
    """
    py_runtime_info = runtime_details.effective_runtime
    providers.append(py_runtime_info)

    # Re-add the builtin PyRuntimeInfo for compatibility to make
    # transitioning easier, but only if it isn't already added because
    # returning the same provider type multiple times is an error.
    # NOTE: The PyRuntimeInfo from the toolchain could be a rules_python
    # PyRuntimeInfo or a builtin PyRuntimeInfo -- a user could have used the
    # builtin py_runtime rule or defined their own. We can't directly detect
    # the type of the provider object, but the rules_python PyRuntimeInfo
    # object has an extra attribute that the builtin one doesn't.
    if hasattr(py_runtime_info, "interpreter_version_info") and BuiltinPyRuntimeInfo != None:
        providers.append(BuiltinPyRuntimeInfo(
            interpreter_path = py_runtime_info.interpreter_path,
            interpreter = py_runtime_info.interpreter,
            files = py_runtime_info.files,
            coverage_tool = py_runtime_info.coverage_tool,
            coverage_files = py_runtime_info.coverage_files,
            python_version = py_runtime_info.python_version,
            stub_shebang = py_runtime_info.stub_shebang,
            bootstrap_template = py_runtime_info.bootstrap_template,
        ))

def _add_provider_py_cc_link_params_info(providers, cc_info):
    """Adds the PyCcLinkParamsInfo provider.

    Args:
        providers: list of providers to append to.
        cc_info: optional CcInfo; Linking information to propagate as
            PyCcLinkParamsInfo. Note that only the linking information
            is propagated, not the whole CcInfo.
    """

    # TODO(b/163083591): Remove the PyCcLinkParamsInfo once binaries-in-deps
    # are cleaned up.
    if cc_info:
        providers.append(
            PyCcLinkParamsInfo(cc_info = cc_info),
        )

def _add_provider_py_info(
        providers,
        *,
        ctx,
        original_sources,
        required_py_files,
        required_pyc_files,
        implicit_pyc_files,
        implicit_pyc_source_files,
        imports):
    """Adds the PyInfo provider.

    Args:
        providers: list of providers to append to.
        ctx: The rule ctx.
        original_sources: `depset[File]` the direct `.py` sources for the
            target that were the original input sources.
        required_py_files: `depset[File]` the direct, `.py` sources for the
            target that **must** be included by downstream targets. This should
            only be Python source files. It should not include pyc files.
        required_pyc_files: `depset[File]` the direct `.pyc` files this target
            produces.
        implicit_pyc_files: `depset[File]` pyc files that are only used if pyc
            collection is enabled.
        implicit_pyc_source_files: `depset[File]` source files for implicit pyc
            files that are used when the implicit pyc files are not.
        imports: depset of strings; the import paths to propagate

    Returns:
        PyInfo.
    """
    py_info, builtin_py_info = create_py_info(
        ctx,
        original_sources = original_sources,
        required_py_files = required_py_files,
        required_pyc_files = required_pyc_files,
        implicit_pyc_files = implicit_pyc_files,
        implicit_pyc_source_files = implicit_pyc_source_files,
        imports = imports,
    )
    providers.append(py_info)
    if builtin_py_info:
        providers.append(builtin_py_info)
    return py_info

def _add_provider_output_group_info(providers, py_info, output_groups):
    """Adds the OutputGroupInfo provider.

    Args:
        providers: list of providers to append to.
        py_info: PyInfo; the PyInfo provider.
        output_groups: dict[str, depset[File]]; used to create OutputGroupInfo
    """
    providers.append(create_output_group_info(py_info.transitive_sources, output_groups))

def _resolve_label_setting_values(config_settings):
    """Resolves the label values of `config_settings` relative to the caller.

    Like for label attributes, e.g. `":my_debugger"` refers to a target in the
    package of the caller. Otherwise, the transition would resolve it relative
    to `rules_python`.

    Args:
        config_settings: {type}`dict[Label | str, str]` the settings.

    Returns:
        {type}`dict[Label | str, str]` the settings with the label values
        converted to canonical label strings.
    """
    resolved = {}
    for key, value in config_settings.items():
        if value and str(native.package_relative_label(key)) in _LABEL_SETTINGS:
            value = str(native.package_relative_label(value))
        resolved[key] = value
    return resolved

def _add_config_setting_defaults(kwargs):
    config_settings = kwargs.get("config_settings", None)
    if config_settings == None:
        config_settings = {}
    elif type(config_settings) == "dict":
        # `config_settings` is configurable and may be a `select()`, which a
        # macro cannot inspect, so only plain dicts are resolved here.
        config_settings = _resolve_label_setting_values(config_settings)

    # NOTE: This code runs in loading phase within the context of the caller.
    # Label() must be used to resolve repo names within rules_python's
    # context to avoid unknown repo name errors.
    default = select({
        labels.PLATFORMS_OS_WINDOWS: {
            labels.ENABLE_RUNFILES: "true",
        },
        "//conditions:default": {},
    })

    # Let user-provided settings have precedence
    config_settings = default | config_settings
    kwargs["config_settings"] = config_settings

# buildifier: disable=unnamed-macro
def common_executable_macro_kwargs_setup(kwargs):
    convert_legacy_create_init_to_int(kwargs)
    _add_config_setting_defaults(kwargs)

def _transition_executable_impl(settings, attr):
    settings = dict(settings)
    apply_config_settings_attr(settings, attr)

    if attr.python_version and attr.python_version not in ("PY2", "PY3"):
        settings[labels.PYTHON_VERSION] = attr.python_version

    return settings

_MaybeBuiltinPyInfo = [BuiltinPyInfo] if BuiltinPyInfo != None else []

# NOTE: Exported publicly
def create_executable_rule_builder(implementation, **kwargs):
    """Create a rule builder for an executable Python program.

    :::{include} /_includes/volatile_api.md
    :::

    An executable rule is one that sets either `executable=True` or `test=True`,
    and the output is something that can be run directly (e.g. `bazel run`,
    `exec(...)` etc)

    :::{versionadded} 1.3.0
    :::

    Returns:
        {obj}`ruleb.Rule` with the necessary settings
        for creating an executable Python rule.
    """
    builder = ruleb.Rule(
        implementation = implementation,
        attrs = EXECUTABLE_ATTRS | (COVERAGE_ATTRS if kwargs.get("test") else {}),
        exec_groups = dict(REQUIRED_EXEC_GROUP_BUILDERS),  # Mutable copy
        fragments = ["py", "bazel_py"],
        provides = [PyExecutableInfo, PyInfo] + _MaybeBuiltinPyInfo,
        toolchains = [
            ruleb.ToolchainType(TOOLCHAIN_TYPE),
            ruleb.ToolchainType(EXEC_TOOLS_TOOLCHAIN_TYPE, mandatory = False),
            ruleb.ToolchainType(SHRUBBERY_TOOLCHAIN_TYPE, mandatory = False),
        ] + ([ruleb.ToolchainType(LAUNCHER_MAKER_TOOLCHAIN_TYPE)] if rp_config.bazel_9_or_later else []),
        cfg = dict(
            implementation = _transition_executable_impl,
            inputs = TRANSITION_LABELS + [
                labels.PYTHON_VERSION,
                "//command_line_option:build_runfile_links",
                "//command_line_option:enable_runfiles",
            ],
            outputs = TRANSITION_LABELS + [
                labels.PYTHON_VERSION,
                "//command_line_option:build_runfile_links",
                "//command_line_option:enable_runfiles",
            ],
        ),
        **kwargs
    )
    return builder

def cc_configure_features(
        ctx,
        *,
        cc_toolchain,
        extra_features,
        linking_mode = "static_linking_mode"):
    """Configure C++ features for Python purposes.

    Args:
        ctx: Rule ctx
        cc_toolchain: The CcToolchain the target is using.
        extra_features: list of strings; additional features to request be
            enabled.
        linking_mode: str; either "static_linking_mode" or
            "dynamic_linking_mode". Specifies the linking mode feature for
            C++ linking.

    Returns:
        struct of the feature configuration and all requested features.
    """
    requested_features = [linking_mode]
    requested_features.extend(extra_features)
    requested_features.extend(ctx.features)
    if "legacy_whole_archive" not in ctx.disabled_features:
        requested_features.append("legacy_whole_archive")
    feature_configuration = cc_common.configure_features(
        ctx = ctx,
        cc_toolchain = cc_toolchain,
        requested_features = requested_features,
        unsupported_features = ctx.disabled_features,
    )
    return struct(
        feature_configuration = feature_configuration,
        requested_features = requested_features,
    )
