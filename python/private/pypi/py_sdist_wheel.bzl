"""Rule for building a Python wheel (.whl) from an sdist archive in a Bazel build action."""

load("@pypackaging.bzl", "pypackaging")
load("@rules_cc//cc:action_names.bzl", "ACTION_NAMES")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("//python/private:attr_builders.bzl", "attrb")
load("//python/private:attributes.bzl", "REQUIRED_EXEC_GROUP_BUILDERS")
load("//python/private:builders.bzl", "builders")
load("//python/private:common.bzl", "actions_run")
load("//python/private:normalize_name.bzl", "normalize_name")
load("//python/private:py_info.bzl", "PyInfo", "VenvSymlinkKind")
load("//python/private:reexports.bzl", "BuiltinPyInfo")
load("//python/private:rule_builders.bzl", "ruleb")
load(
    "//python/private:toolchain_types.bzl",
    "CC_TOOLCHAIN_TYPE",
    "EXEC_TOOLS_TOOLCHAIN_TYPE",
    "SDIST_BUILDER_TOOLCHAIN_TYPE",
    "TARGET_TOOLCHAIN_TYPE",
)
load(":py_built_wheel_info.bzl", "PyBuiltWheelInfo")

BOOTSTRAP_BUILD_PACKAGES = {
    "build": True,
    "installer": True,
    "more_itertools": True,
    "packaging": True,
    "pip": True,
    "pyproject_hooks": True,
    "setuptools": True,
    "tomli": True,
    "wheel": True,
}

_BOOTSTRAP_DEPS = [
    Label("@pypi__" + k + "//:lib")
    for k in BOOTSTRAP_BUILD_PACKAGES
]

_BOOTSTRAP_REPO_NAMES = {
    dep_label.repo_name: True
    for dep_label in _BOOTSTRAP_DEPS
}

_PLATFORM_CONSTRAINTS = {
    Label("@platforms//cpu:aarch32"): "cpu=arm",
    Label("@platforms//cpu:aarch64"): "cpu=aarch64",
    Label("@platforms//cpu:arm64e"): "cpu=aarch64",
    Label("@platforms//cpu:armv7"): "cpu=arm",
    Label("@platforms//cpu:i386"): "cpu=x86_32",
    # python/versions.bzl maps ppc64le-unknown-linux-gnu to @platforms//cpu:ppc,
    # so normalize both ppc and ppc64le to "ppc" to match _detect_host_cpu().
    Label("@platforms//cpu:ppc"): "cpu=ppc",
    Label("@platforms//cpu:ppc64le"): "cpu=ppc",
    Label("@platforms//cpu:riscv64"): "cpu=riscv64",
    Label("@platforms//cpu:s390x"): "cpu=s390x",
    Label("@platforms//cpu:x86_32"): "cpu=x86_32",
    Label("@platforms//cpu:x86_64"): "cpu=x86_64",
    Label("@platforms//os:linux"): "os=linux",
    Label("@platforms//os:macos"): "os=macos",
    Label("@platforms//os:windows"): "os=windows",
}

PY_SDIST_WHEEL_ATTRS = {
    "add_libdir_to_library_search_path": lambda: attrb.Bool(
        default = False,
        doc = """
If True, adds `-L<exec_prefix>/lib` for the build Python interpreter to `LDFLAGS`.
""",
    ),
    "build_deps": lambda: attrb.LabelList(
        cfg = "exec",
        default = [],
        providers = [[PyInfo]] + ([[BuiltinPyInfo]] if BuiltinPyInfo != None else []),
        doc = """
Additional build-time Python package dependencies (PEP 517 `build-system.requires`),
evaluated in the `exec` configuration. To satisfy version constraints that conflict
with the default bootstrap packages (e.g. `setuptools<70`), add the pinned package
to `build_deps`; it takes precedence.

The bootstrap packages (`pip`, `setuptools`, `wheel`, `packaging`, etc.) are
pinned in `_RULE_DEPS` in `python/private/pypi/deps.bzl`. Installed wheels
(e.g. from a pip hub) and `site-packages` import roots in `build_deps` come
before them on `PYTHONPATH`; other import roots (e.g. a first-party
`py_library`) come after them and cannot shadow a bootstrap package.
""",
    ),
    "builder": lambda: attrb.Label(
        cfg = "exec",
        default = None,
        doc = """
Optional executable tool that builds a wheel from an sdist into a `.whldir`
directory. Takes precedence over {obj}`//python:sdist_builder_toolchain_type`
and the built-in default builder.
""",
    ),
    "config_settings": lambda: attrb.StringDict(
        default = {},
        doc = """
PEP 517 `--config-settings=KEY=VALUE` pairs passed to the wheel build.
""",
    ),
    "config_settings_list": lambda: attrb.StringListDict(
        default = {},
        doc = """
Multi-valued PEP 517 `--config-settings=KEY=VALUE` pairs passed as repeated
flags to the wheel build.
""",
    ),
    "distribution": lambda: attrb.String(
        default = "",
        doc = "Optional Python distribution name; inferred from the `sdist` filename if omitted.",
    ),
    "environment": lambda: attrb.StringDict(
        default = {},
        doc = """
Environment variables to set during the PEP 517 wheel build action. When a
Bazel C++ toolchain is resolved, `CC`, `CXX`, `AR`, `CFLAGS`, `CXXFLAGS`, and
`LDFLAGS` are populated from it (and `CPPFLAGS` is populated from the exec
`py_cc_toolchain` headers when registered); set `use_default_shell_env = False`
to drop the inherited host shell environment for fully hermetic / RBE builds.
""",
    ),
    "pre_build_patch_strips": lambda: attrb.IntList(
        default = [],
        doc = "Optional per-patch strip counts corresponding 1:1 with `pre_build_patches`.",
    ),
    "pre_build_patches": lambda: attrb.LabelList(
        allow_files = True,
        default = [],
        doc = """
Unified diff patch files to apply to the unpacked sdist source directory before building.
Note that git-formatted patches with `a/` and `b/` path prefixes require strip `1` in
`pre_build_patch_strips`.
""",
    ),
    "sdist": lambda: attrb.Label(
        allow_single_file = list(_SDIST_EXTS),
        mandatory = True,
        doc = """
The source distribution archive (`.tar.gz` per PEP 625, "Filename of a Source
Distribution", or legacy `.zip` as accepted by upstream `packaging`).
""",
    ),
    "use_default_shell_env": lambda: attrb.Bool(
        default = True,
        doc = """
Whether the build action inherits the default shell environment (e.g. host
`PATH` for tools such as `cargo`, `cmake`, `make`, or `git`). Set to `False`
for fully hermetic / RBE builds when a hermetic C/C++ toolchain is configured;
when `False`, coreutils are not provided on `PATH` and `PKG_CONFIG_LIBDIR` is
set to `""` so build backends do not query host `pkg-config` files.
""",
    ),
    "version": lambda: attrb.String(
        default = "",
        doc = "Optional PEP 440 package version; inferred from the `sdist` filename if omitted.",
    ),
    "_bootstrap_deps": lambda: attrb.LabelList(
        cfg = "exec",
        default = _BOOTSTRAP_DEPS,
    ),
    "_default_builder": lambda: attrb.Label(
        cfg = "exec",
        default = Label("//python/private/pypi:sdist_wheel_builder"),
    ),
    "_platform_constraints": lambda: attrb.LabelKeyedStringDict(
        default = _PLATFORM_CONSTRAINTS,
    ),
    "_py_cc_headers": lambda: attrb.Label(
        cfg = "exec",
        default = Label("//python/private/pypi:current_optional_py_cc_headers"),
    ),
    "_sdist_wheel_builder_helpers": lambda: attrb.Label(
        allow_files = True,
        default = Label("//python/private/pypi:sdist_wheel_builder_helpers"),
    ),
}

# PEP 625 ("Filename of a Source Distribution") specifies `.tar.gz`; `.zip` is
# also accepted for legacy sdist compatibility matching upstream `packaging`.
_SDIST_EXTS = (".tar.gz", ".zip")

def _collect_deps(deps):
    files = builders.DepsetBuilder()
    sources = builders.DepsetBuilder()
    imports = builders.DepsetBuilder()
    venv_symlinks = builders.DepsetBuilder()
    for dep in deps:
        files.add(dep[DefaultInfo].files)
        if dep[DefaultInfo].default_runfiles:
            files.add(dep[DefaultInfo].default_runfiles.files)
        py = (
            dep[PyInfo] if PyInfo in dep else (dep[BuiltinPyInfo] if BuiltinPyInfo != None and BuiltinPyInfo in dep else None)
        )
        if py:
            files.add(py.transitive_sources)
            sources.add(py.transitive_sources)
            imports.add(py.imports)
            if hasattr(py, "venv_symlinks"):
                venv_symlinks.add(py.venv_symlinks)
    return struct(
        files = files.build(),
        sources = sources.build(),
        imports = imports.build(),
        venv_symlinks = venv_symlinks.build(),
    )

def _dir_only(f):
    return f.path if f.is_directory else None

def _venv_symlink_import_root(entry):
    if entry.kind != VenvSymlinkKind.LIB or not entry.link_to_path or not entry.venv_path:
        return None
    suffix = "/" + entry.venv_path
    if not entry.link_to_path.endswith(suffix):
        return None
    return entry.link_to_path[:-len(suffix)]

def _non_dir_dep_file(f):
    if f.is_directory:
        return None
    if f.owner and f.owner.repo_name in _BOOTSTRAP_REPO_NAMES:
        return None
    return f.path + "=" + f.short_path

def _validate_sdist_toolchains(exec_runtime, target_runtime):
    if not (
        exec_runtime and exec_runtime.interpreter_version_info and
        target_runtime and target_runtime.interpreter_version_info
    ):
        return
    evi = exec_runtime.interpreter_version_info
    tvi = target_runtime.interpreter_version_info
    if not (evi.major and evi.minor != None and tvi.major and tvi.minor != None):
        return
    if evi.major != tvi.major or evi.minor != tvi.minor:
        fail(
            "py_sdist_wheel requires exec and target Python toolchains to have matching " +
            "major.minor versions because build_deps are built in the exec configuration " +
            "(got exec Python {}.{}, target Python {}.{})".format(
                evi.major,
                evi.minor,
                tvi.major,
                tvi.minor,
            ),
        )

def _resolve_sdist_output_names(name):
    if name.endswith(".whldir"):
        stem = name[:-len(".whldir")]
        return name, stem + ".sdist_build.whl"
    if name.endswith(".sdist_build.whl"):
        stem = name[:-len(".sdist_build.whl")]
        return stem + ".whldir", name
    if name.endswith(".whl"):
        stem = name[:-len(".whl")]
        return stem + ".whldir", name
    return name + ".whldir", name + ".sdist_build.whl"

def _cc_toolchain_args(ctx, cc_toolchain, args):
    """Populates builder args for a resolved C/C++ toolchain.

    Args:
        ctx: Rule context.
        cc_toolchain: Resolved `CcToolchainInfo`.
        args: `ctx.actions.args()` builder to append C/C++ flags to.

    Returns:
        `struct(env = dict[str, str], transitive_inputs = list[depset[File]])`.
    """
    feature_config = cc_common.configure_features(
        ctx = ctx,
        cc_toolchain = cc_toolchain,
        requested_features = ctx.features,
        unsupported_features = ctx.disabled_features,
    )
    cc_bin = cc_common.get_tool_for_action(
        feature_configuration = feature_config,
        action_name = ACTION_NAMES.c_compile,
    )
    cxx_bin = cc_common.get_tool_for_action(
        feature_configuration = feature_config,
        action_name = ACTION_NAMES.cpp_compile,
    )
    pic_enabled = cc_common.is_enabled(
        feature_configuration = feature_config,
        feature_name = "pic",
    )
    supports_pic = cc_common.is_enabled(
        feature_configuration = feature_config,
        feature_name = "supports_pic",
    )
    use_pic = pic_enabled or supports_pic
    compile_vars = cc_common.create_compile_variables(
        cc_toolchain = cc_toolchain,
        feature_configuration = feature_config,
        use_pic = use_pic,
    )
    c_flags = cc_common.get_memory_inefficient_command_line(
        feature_configuration = feature_config,
        action_name = ACTION_NAMES.c_compile,
        variables = compile_vars,
    )
    cxx_flags = cc_common.get_memory_inefficient_command_line(
        feature_configuration = feature_config,
        action_name = ACTION_NAMES.cpp_compile,
        variables = compile_vars,
    )
    link_vars = cc_common.create_link_variables(
        cc_toolchain = cc_toolchain,
        feature_configuration = feature_config,
        is_using_linker = True,
        is_linking_dynamic_library = True,
    )
    cc_env = {}
    for action_name, variables in (
        (ACTION_NAMES.c_compile, compile_vars),
        (ACTION_NAMES.cpp_compile, compile_vars),
        (ACTION_NAMES.cpp_link_dynamic_library, link_vars),
    ):
        for k, v in cc_common.get_environment_variables(
            feature_configuration = feature_config,
            action_name = action_name,
            variables = variables,
        ).items():
            if k not in cc_env:
                cc_env[k] = v
    ld_flags = cc_common.get_memory_inefficient_command_line(
        feature_configuration = feature_config,
        action_name = ACTION_NAMES.cpp_link_dynamic_library,
        variables = link_vars,
    )
    static_rt_libs = cc_toolchain.static_runtime_lib(
        feature_configuration = feature_config,
    )
    if cc_bin:
        args.add(cc_bin, format = "--cc=%s")
    if cxx_bin:
        args.add(cxx_bin, format = "--cxx=%s")
    if cc_toolchain.ar_executable:
        args.add(cc_toolchain.ar_executable, format = "--ar=%s")
    if cc_toolchain.sysroot:
        args.add(cc_toolchain.sysroot, format = "--sysroot=%s")
    args.add_all(c_flags, format_each = "--cflag=%s")
    args.add_all(cxx_flags, format_each = "--cxxflag=%s")
    args.add_all(ld_flags, format_each = "--ldflag=%s")
    args.add_all(static_rt_libs, format_each = "--ldflag=%s")
    return struct(
        env = cc_env,
        transitive_inputs = [cc_toolchain.all_files, static_rt_libs],
    )

def _py_cc_header_args(headers_cc_info, args):
    """Populates builder args for host Python C headers.

    Collects `includes`, `system_includes` (populated by
    `cc_library(includes=...)` on Bazel 8), and `external_includes`.

    Args:
        headers_cc_info: `CcInfo` providing Python C headers.
        args: `ctx.actions.args()` builder to append include flags to.

    Returns:
        `depset[File]` of Python header files.
    """
    comp_ctx = headers_cc_info.compilation_context
    include_depsets = [
        comp_ctx.includes,
        comp_ctx.system_includes,
        comp_ctx.external_includes,
    ]
    args.add_all(
        depset(transitive = include_depsets),
        uniquify = True,
        format_each = "--target-python-include=%s",
    )
    return comp_ctx.headers

def _py_sdist_wheel_impl(ctx):
    if ctx.attr.add_libdir_to_library_search_path and "LDFLAGS" in ctx.attr.environment:
        fail("Can't set both environment LDFLAGS and add_libdir_to_library_search_path")
    patches = ctx.files.pre_build_patches
    strips = ctx.attr.pre_build_patch_strips or ([0] * len(patches))
    if len(strips) != len(patches):
        fail("pre_build_patch_strips length ({}) must match pre_build_patches length ({})".format(
            len(strips),
            len(patches),
        ))

    exec_runtime = ctx.toolchains[EXEC_TOOLS_TOOLCHAIN_TYPE].exec_tools.exec_runtime
    target_tc = ctx.toolchains[TARGET_TOOLCHAIN_TYPE]
    target_runtime = target_tc.py3_runtime if target_tc else None
    _validate_sdist_toolchains(exec_runtime, target_runtime)

    cc_tc_info = ctx.toolchains[CC_TOOLCHAIN_TYPE]
    cc_toolchain = cc_tc_info.cc if cc_tc_info else None

    if not ctx.attr.distribution or not ctx.attr.version:
        parsed = pypackaging.utils.parse_sdist_filename(ctx.file.sdist.basename)
        parsed_dist = normalize_name(parsed.name)
        parsed_ver = pypackaging.version.to_string(parsed.version)
    else:
        parsed_dist, parsed_ver = "", ""
    dist = normalize_name(ctx.attr.distribution) if ctx.attr.distribution else parsed_dist
    ver = pypackaging.version.to_string(pypackaging.version.parse(ctx.attr.version)) if ctx.attr.version else parsed_ver

    whldir_name, whl_file_name = _resolve_sdist_output_names(ctx.attr.name)
    out_wheel_dir = ctx.actions.declare_directory(whldir_name)
    out_wheel_file = ctx.actions.declare_file(whl_file_name)

    build_deps = _collect_deps(ctx.attr.build_deps)
    bootstrap_deps = _collect_deps(ctx.attr._bootstrap_deps)

    args = ctx.actions.args()
    args.add("--sdist", ctx.file.sdist.path)
    args.add("--wheel-dir", out_wheel_dir.path)
    args.add("--out-wheel-file", out_wheel_file.path)
    args.add("--workspace-name", ctx.workspace_name)

    args.add_all(
        build_deps.sources,
        map_each = _dir_only,
        expand_directories = False,
        uniquify = True,
        format_each = "--installed-wheel-dir=%s",
    )
    args.add_all(
        [d.label.workspace_root for d in ctx.attr._bootstrap_deps],
        uniquify = True,
        format_each = "--python-path=%s",
    )
    args.add_all(
        build_deps.imports,
        uniquify = True,
        format_each = "--import-root=%s",
    )
    args.add_all(
        build_deps.venv_symlinks,
        map_each = _venv_symlink_import_root,
        uniquify = True,
        format_each = "--import-root=%s",
    )
    args.add_all(
        build_deps.files,
        map_each = _non_dir_dep_file,
        expand_directories = False,
        uniquify = True,
        format_each = "--dep-file=%s",
    )

    if target_runtime and target_runtime.interpreter_version_info:
        tvi = target_runtime.interpreter_version_info
        if tvi.major and tvi.minor != None:
            args.add("--target-python-version", "{}.{}".format(tvi.major, tvi.minor))

    target_os = ""
    target_cpu = ""
    for constraint_target, spec in ctx.attr._platform_constraints.items():
        if ctx.target_platform_has_constraint(constraint_target[platform_common.ConstraintValueInfo]):
            kind, _, val = spec.partition("=")
            if kind == "os":
                target_os = val
            elif kind == "cpu":
                target_cpu = val
    if not target_os or not target_cpu:
        docs_url = "https://rules-python.readthedocs.io/en/latest/support.html#supported-platforms"
        fail(
            (
                "Unrecognized OS and CPU platform (got os='{}', cpu='{}'). " +
                "See documentation for supported platforms: {}"
            ).format(target_os, target_cpu, docs_url),
        )
    args.add("--target-os", target_os)
    args.add("--target-cpu", target_cpu)

    if ctx.attr.add_libdir_to_library_search_path:
        args.add("--add-libdir-to-library-search-path")

    for k, v in sorted(ctx.attr.config_settings.items()):
        args.add("--config-setting={}={}".format(k, v))
    for k, vals in sorted(ctx.attr.config_settings_list.items()):
        for v in vals:
            args.add("--config-setting={}={}".format(k, v))
    for k, v in sorted(ctx.attr.environment.items()):
        args.add("--env={}={}".format(k, v))

    for patch_file, strip_val in zip(patches, strips):
        args.add("--patch", "{}:{}".format(patch_file.path, strip_val))

    transitive_inputs = [build_deps.files, bootstrap_deps.files]

    # Skip Bazel C/C++ and Python header wiring on Windows: MSVC uses
    # different flags/env vars (INCLUDE/LIB, no -isystem) and its PATH
    # entry would override the inherited shell PATH.
    cc_env = {}
    if cc_toolchain and target_os != "windows":
        cc_result = _cc_toolchain_args(ctx, cc_toolchain, args)
        cc_env = cc_result.env
        transitive_inputs.extend(cc_result.transitive_inputs)

    # Host Python C headers (include/python3.x/Python.h, pyconfig.h).
    # Resolved in the exec configuration so cross-platform pure-Python builds
    # do not require a target-platform C++ toolchain just to analyze py_cc_toolchain.
    if CcInfo in ctx.attr._py_cc_headers and target_os != "windows":
        transitive_inputs.append(
            _py_cc_header_args(ctx.attr._py_cc_headers[CcInfo], args),
        )

    sdist_builder_tc = ctx.toolchains[SDIST_BUILDER_TOOLCHAIN_TYPE]
    if ctx.attr.builder:
        builder = ctx.attr.builder
    elif sdist_builder_tc:
        builder = sdist_builder_tc.builder
    else:
        builder = ctx.attr._default_builder

    is_default_builder = builder == ctx.attr._default_builder
    helper_files = (
        ctx.files._sdist_wheel_builder_helpers if is_default_builder else []
    )
    action_env = dict(cc_env)
    if not ctx.attr.use_default_shell_env:
        if "PKG_CONFIG_LIBDIR" not in action_env:
            action_env["PKG_CONFIG_LIBDIR"] = ""
    if helper_files:
        action_env["PYTHONDONTWRITEBYTECODE"] = "1"
        action_env["PYTHONPATH"] = helper_files[0].dirname
    inputs = depset(
        direct = [ctx.file.sdist] + patches + helper_files,
        transitive = transitive_inputs,
    )

    actions_run(
        ctx,
        executable = builder,
        arguments = [args],
        env = action_env,
        inputs = inputs,
        outputs = [out_wheel_dir, out_wheel_file],
        mnemonic = "PySdistWheelBuild",
        progress_message = "Building wheel from sdist {} into %{{output}}".format(ctx.file.sdist.basename),
        use_default_shell_env = ctx.attr.use_default_shell_env,
    )

    return [
        DefaultInfo(
            files = depset([out_wheel_file]),
            runfiles = ctx.runfiles(files = [out_wheel_file]),
        ),
        OutputGroupInfo(
            whl = depset([out_wheel_file]),
            whldir = depset([out_wheel_dir]),
        ),
        PyBuiltWheelInfo(
            directory = out_wheel_dir,
            distribution = dist,
            version = ver,
        ),
    ]

py_sdist_wheel = ruleb.Rule(
    implementation = _py_sdist_wheel_impl,
    doc = """
Builds a Python wheel (`.whl`) from an sdist archive in a Bazel build action.

Produces both:
- A default output `File` (`<stem>.sdist_build.whl`): contents are the built wheel;
  the filename is not a valid wheel filename — use `:whldir` (or
  `OutputGroupInfo.whldir` / `PyBuiltWheelInfo.directory`) for the real one.
- A `.whldir` directory artifact (`TreeArtifact`) containing the built wheel with its
  canonical PEP 427 filename.

:::{note}
On Linux and macOS, when Bazel C++ (`cc_toolchain`) and exec Python C
(`py_cc_toolchain`) toolchains are resolved, the default builder uses them for
compiling C/C++ extensions. Bazel C/C++ toolchain integration is not yet
supported on Windows (Windows builds continue to use the host compiler). Set
`use_default_shell_env = False` to disable inheriting the host shell
environment for fully hermetic builds (note that coreutils are not provided on
`PATH` in this mode). Cross-platform builds (`exec != target`) are supported
for platform-independent pure-Python wheels (`*-none-any.whl`);
platform-specific cross-compilation requires registering a custom
{obj}`py_sdist_builder_toolchain` for {obj}`//python:sdist_builder_toolchain_type`
or setting the `builder` attribute.
:::

:::{warning}
When no Bazel C/C++ toolchain is resolved (or when `use_default_shell_env` is
`True` and an sdist invokes ambient host tools), the host compiler, libc, and
environment are not part of the action key, so a remote cache may share outputs
between hosts with different toolchains. Configure a hermetic C/C++ toolchain
with `use_default_shell_env = False`, or use a separate remote cache per host
toolchain (e.g. `--remote_instance_name`) or
`--noremote_upload_local_results`.
:::

:::{versionadded} VERSION_NEXT_FEATURE
:::
""",
    exec_groups = dict(REQUIRED_EXEC_GROUP_BUILDERS),
    fragments = ["cpp"],
    attrs = PY_SDIST_WHEEL_ATTRS,
    provides = [PyBuiltWheelInfo],
    toolchains = [
        ruleb.ToolchainType(TARGET_TOOLCHAIN_TYPE, mandatory = False),
        ruleb.ToolchainType(EXEC_TOOLS_TOOLCHAIN_TYPE, mandatory = True),
        ruleb.ToolchainType(CC_TOOLCHAIN_TYPE, mandatory = False),
        ruleb.ToolchainType(SDIST_BUILDER_TOOLCHAIN_TYPE, mandatory = False),
    ],
).build()
