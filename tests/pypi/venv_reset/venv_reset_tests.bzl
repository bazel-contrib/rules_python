"""Analysis tests for `shared_spoke_alias` venv reset transition."""

load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("@rules_testing//lib:util.bzl", rt_util = "util")
load("//python:py_cc_link_params_info.bzl", "PyCcLinkParamsInfo")
load("//python:py_info.bzl", "PyInfo")
load("//python:py_library.bzl", "py_library")
load(
    "//python/private:common_labels.bzl",
    "labels",
)  # buildifier: disable=bzl-visibility
load(
    "//python/private:py_wheel.bzl",
    "PyWheelInfo",
)  # buildifier: disable=bzl-visibility
load(
    "//python/private:reexports.bzl",
    "BuiltinPyInfo",
)  # buildifier: disable=bzl-visibility
load(
    "//python/private/pypi:venv_reset.bzl",
    "shared_spoke_alias",
)  # buildifier: disable=bzl-visibility

_tests = []

def _flag_probe_impl(ctx):
    observations = [
        "venv=" + ctx.attr._venv[BuildSettingInfo].value,
        "py=" + ctx.attr._python_version[BuildSettingInfo].value,
        "ft=" + ctx.attr._py_freethreaded[BuildSettingInfo].value,
        "libc=" + ctx.attr._py_linux_libc[BuildSettingInfo].value,
        "sp=" + ctx.attr._venvs_site_packages[BuildSettingInfo].value,
    ]
    return [
        PyInfo(
            transitive_sources = depset(),
            imports = depset(observations),
        ),
    ]

_flag_probe = rule(
    implementation = _flag_probe_impl,
    attrs = {
        "_py_freethreaded": attr.label(
            default = labels.PY_FREETHREADED,
            providers = [BuildSettingInfo],
        ),
        "_py_linux_libc": attr.label(
            default = labels.PY_LINUX_LIBC,
            providers = [BuildSettingInfo],
        ),
        "_python_version": attr.label(
            default = labels.PYTHON_VERSION,
            providers = [BuildSettingInfo],
        ),
        "_venv": attr.label(
            default = labels.VENV,
            providers = [BuildSettingInfo],
        ),
        "_venvs_site_packages": attr.label(
            default = labels.VENVS_SITE_PACKAGES,
            providers = [BuildSettingInfo],
        ),
    },
)

def _test_resets_venv_only_and_preserves_other_settings(name):
    rt_util.helper_target(
        _flag_probe,
        name = name + "_probe",
    )
    rt_util.helper_target(
        shared_spoke_alias,
        name = name + "_spoke_alias",
        dep = name + "_probe",
    )
    analysis_test(
        name = name,
        impl = _test_resets_venv_only_and_preserves_other_settings_impl,
        target = name + "_spoke_alias",
        config_settings = {
            labels.PYTHON_VERSION: "3.12.0",
            labels.PY_FREETHREADED: "no",
            labels.PY_LINUX_LIBC: "musl",
            labels.VENV: "pypi_custom_hub",
            labels.VENVS_SITE_PACKAGES: "yes",
        },
    )

def _test_resets_venv_only_and_preserves_other_settings_impl(env, target):
    env.expect.that_collection(
        target[PyInfo].imports.to_list(),
    ).contains_exactly([
        "venv=",
        "py=3.12.0",
        "ft=no",
        "libc=musl",
        "sp=yes",
    ])

_tests.append(_test_resets_venv_only_and_preserves_other_settings)

def _set_venv_transition_impl(_settings, attr):
    return {labels.VENV: attr.venv_name}

_set_venv_transition = transition(
    implementation = _set_venv_transition_impl,
    inputs = [],
    outputs = [labels.VENV],
)

def _venv_hub_impl(ctx):
    dep = ctx.attr.dep
    dep_default = dep[DefaultInfo]
    return [
        DefaultInfo(
            files = dep_default.files,
            default_runfiles = dep_default.default_runfiles,
            data_runfiles = dep_default.data_runfiles,
        ),
        dep[PyInfo],
    ]

_venv_hub = rule(
    implementation = _venv_hub_impl,
    cfg = _set_venv_transition,
    attrs = {
        "dep": attr.label(mandatory = True),
        "venv_name": attr.string(mandatory = True),
        "_allowlist_function_transition": attr.label(
            default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
        ),
    },
)

def _test_two_venv_hubs_collapse_to_same_configured_artifact(name):
    rt_util.helper_target(
        write_file,
        name = name + "_src",
        out = name + "_mod.py",
        content = ["VALUE = 1", ""],
    )
    rt_util.helper_target(
        py_library,
        name = name + "_spoke_lib",
        srcs = [name + "_src"],
        precompile = "enabled",
    )
    rt_util.helper_target(
        shared_spoke_alias,
        name = name + "_spoke_alias_a",
        dep = name + "_spoke_lib",
    )
    rt_util.helper_target(
        shared_spoke_alias,
        name = name + "_spoke_alias_b",
        dep = name + "_spoke_lib",
    )
    rt_util.helper_target(
        _venv_hub,
        name = name + "_hub_a",
        dep = name + "_spoke_alias_a",
        venv_name = "pypi_a",
    )
    rt_util.helper_target(
        _venv_hub,
        name = name + "_hub_b",
        dep = name + "_spoke_alias_b",
        venv_name = "pypi_b",
    )
    analysis_test(
        name = name,
        impl = _test_two_venv_hubs_collapse_to_same_configured_artifact_impl,
        targets = {
            "hub_a": name + "_hub_a",
            "hub_b": name + "_hub_b",
        },
    )

def _test_two_venv_hubs_collapse_to_same_configured_artifact_impl(
        env,
        targets):
    a_files = [
        f
        for f in targets.hub_a[DefaultInfo].files.to_list()
        if f.extension == "pyc"
    ]
    b_files = [
        f
        for f in targets.hub_b[DefaultInfo].files.to_list()
        if f.extension == "pyc"
    ]
    env.expect.that_bool(len(a_files) > 0).equals(True)
    env.expect.that_collection(a_files).contains_exactly(b_files).in_order()

_tests.append(_test_two_venv_hubs_collapse_to_same_configured_artifact)

def _provider_emitter_impl(ctx):
    prefix = ctx.label.name

    default_file = ctx.actions.declare_file(prefix + "_default.txt")
    ctx.actions.write(default_file, "default")

    default_rf = ctx.actions.declare_file(prefix + "_default_rf.txt")
    ctx.actions.write(default_rf, "default_rf")

    data_rf = ctx.actions.declare_file(prefix + "_data_rf.txt")
    ctx.actions.write(data_rf, "data_rf")

    py_src = ctx.actions.declare_file(prefix + "_src.py")
    ctx.actions.write(py_src, "X = 1\n")

    wheel_file = ctx.actions.declare_file(prefix + "-1.0-py3-none-any.whl")
    ctx.actions.write(wheel_file, "whl")

    name_file = ctx.actions.declare_file(prefix + ".name")
    ctx.actions.write(name_file, "pkg-1.0-py3-none-any.whl")

    og_file = ctx.actions.declare_file(prefix + "_og.txt")
    ctx.actions.write(og_file, "og")

    linker_input = cc_common.create_linker_input(
        owner = ctx.label,
        user_link_flags = depset(["-lspoke_test"]),
    )
    cc_info = CcInfo(
        linking_context = cc_common.create_linking_context(
            linker_inputs = depset([linker_input]),
        ),
    )

    providers = [
        DefaultInfo(
            files = depset([default_file]),
            default_runfiles = ctx.runfiles(files = [default_rf]),
            data_runfiles = ctx.runfiles(files = [data_rf]),
        ),
        PyInfo(
            transitive_sources = depset([py_src]),
            imports = depset(["spoke_import_dir"]),
        ),
        PyWheelInfo(
            wheel = wheel_file,
            name_file = name_file,
        ),
        PyCcLinkParamsInfo(cc_info = cc_info),
        coverage_common.instrumented_files_info(ctx),
        OutputGroupInfo(custom_group = depset([og_file])),
    ]
    if BuiltinPyInfo and BuiltinPyInfo != PyInfo:
        providers.append(
            BuiltinPyInfo(
                transitive_sources = depset([py_src]),
                imports = depset(["spoke_import_dir"]),
            ),
        )
    return providers

_provider_emitter = rule(
    implementation = _provider_emitter_impl,
)

def _test_forwards_default_py_wheel_cc_and_output_group_providers(name):
    rt_util.helper_target(
        _provider_emitter,
        name = name + "_emitter",
    )
    rt_util.helper_target(
        shared_spoke_alias,
        name = name + "_spoke_alias",
        dep = name + "_emitter",
    )
    analysis_test(
        name = name,
        impl = _test_forwards_default_py_wheel_cc_and_output_group_providers_impl,
        target = name + "_spoke_alias",
    )

def _test_forwards_default_py_wheel_cc_and_output_group_providers_impl(
        env,
        target):
    emitter_name = env.ctx.label.name + "_emitter"

    default_info = target[DefaultInfo]
    env.expect.that_collection([
        f.basename
        for f in default_info.files.to_list()
    ]).contains_exactly([emitter_name + "_default.txt"])
    env.expect.that_collection([
        f.basename
        for f in default_info.default_runfiles.files.to_list()
    ]).contains_exactly([emitter_name + "_default_rf.txt"])
    env.expect.that_collection([
        f.basename
        for f in default_info.data_runfiles.files.to_list()
    ]).contains_exactly([emitter_name + "_data_rf.txt"])

    env.expect.that_bool(PyInfo in target).equals(True)
    py_info = target[PyInfo]
    env.expect.that_collection([
        f.basename
        for f in py_info.transitive_sources.to_list()
    ]).contains_exactly([emitter_name + "_src.py"])
    env.expect.that_collection(
        py_info.imports.to_list(),
    ).contains_exactly(["spoke_import_dir"])

    if BuiltinPyInfo != None:
        env.expect.that_bool(BuiltinPyInfo in target).equals(True)
        env.expect.that_collection([
            f.basename
            for f in target[BuiltinPyInfo].transitive_sources.to_list()
        ]).contains_exactly([emitter_name + "_src.py"])

    env.expect.that_bool(PyWheelInfo in target).equals(True)
    wheel_info = target[PyWheelInfo]
    env.expect.that_str(wheel_info.wheel.basename).equals(
        emitter_name + "-1.0-py3-none-any.whl",
    )
    env.expect.that_str(wheel_info.name_file.basename).equals(
        emitter_name + ".name",
    )

    env.expect.that_bool(PyCcLinkParamsInfo in target).equals(True)
    linking_context = target[PyCcLinkParamsInfo].cc_info.linking_context
    linker_inputs = linking_context.linker_inputs.to_list()
    env.expect.that_collection(linker_inputs).has_size(1)
    env.expect.that_collection(
        linker_inputs[0].user_link_flags,
    ).contains_exactly(["-lspoke_test"])

    env.expect.that_bool(InstrumentedFilesInfo in target).equals(True)

    env.expect.that_bool(OutputGroupInfo in target).equals(True)
    env.expect.that_collection([
        f.basename
        for f in target[OutputGroupInfo].custom_group.to_list()
    ]).contains_exactly([emitter_name + "_og.txt"])

_tests.append(_test_forwards_default_py_wheel_cc_and_output_group_providers)

def venv_reset_test_suite(name):
    """Create the test suite for `shared_spoke_alias`.

    Args:
        name: the name of the test suite.
    """
    test_suite(name = name, tests = _tests)
