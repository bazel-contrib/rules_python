"""Analysis tests for py_sdist_wheel."""

load("@rules_cc//cc:action_names.bzl", "ACTION_NAMES")
load(
    "@rules_cc//cc:cc_toolchain_config_lib.bzl",
    "env_entry",
    "env_set",
    "feature",
    "flag_group",
    "flag_set",
    "tool_path",
)
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/toolchains:cc_toolchain.bzl", "cc_toolchain")
load(
    "@rules_cc//cc/toolchains:cc_toolchain_config_info.bzl",
    "CcToolchainConfigInfo",
)
load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("//python:py_built_wheel_info.bzl", "PyBuiltWheelInfo")
load("//python:py_runtime.bzl", "py_runtime")
load("//python:py_runtime_pair.bzl", "py_runtime_pair")
load("//python:py_sdist_builder_toolchain.bzl", "py_sdist_builder_toolchain")
load(
    "//python/private:toolchain_types.bzl",
    "CC_TOOLCHAIN_TYPE",
    "SDIST_BUILDER_TOOLCHAIN_TYPE",
    "TARGET_TOOLCHAIN_TYPE",
)  # buildifier: disable=bzl-visibility
load("//python/private/pypi:py_sdist_wheel.bzl", "py_sdist_wheel")  # buildifier: disable=bzl-visibility
load("//tests/support:support.bzl", "CC_TOOLCHAIN")

_tests = []

def _fake_sdist_cc_config_impl(ctx):
    return cc_common.create_cc_toolchain_config_info(
        ctx = ctx,
        features = [
            feature(
                name = "fake_sdist_flags",
                enabled = True,
                flag_sets = [
                    flag_set(
                        actions = [ACTION_NAMES.c_compile],
                        flag_groups = [
                            flag_group(flags = ["-DFAKE_SDIST_CFLAG"]),
                        ],
                    ),
                    flag_set(
                        actions = [ACTION_NAMES.cpp_compile],
                        flag_groups = [
                            flag_group(flags = ["-DFAKE_SDIST_CXXFLAG"]),
                        ],
                    ),
                ],
                env_sets = [
                    env_set(
                        actions = [ACTION_NAMES.c_compile],
                        env_entries = [
                            env_entry(
                                key = "FAKE_CC_ENV",
                                value = "from_c_compile",
                            ),
                        ],
                    ),
                    env_set(
                        actions = [ACTION_NAMES.cpp_link_dynamic_library],
                        env_entries = [
                            env_entry(
                                key = "FAKE_LINK_ENV",
                                value = "from_link",
                            ),
                        ],
                    ),
                ],
            ),
        ],
        toolchain_identifier = "fake_sdist_cc",
        host_system_name = "local",
        target_system_name = "local",
        target_cpu = "k8",
        target_libc = "unknown",
        compiler = "clang",
        abi_version = "unknown",
        abi_libc_version = "unknown",
        tool_paths = [
            tool_path(name = "gcc", path = "fake_cc"),
            tool_path(name = "ar", path = "fake_ar"),
            tool_path(name = "cpp", path = "fake_cpp"),
            tool_path(name = "ld", path = "fake_ld"),
            tool_path(name = "nm", path = "fake_nm"),
            tool_path(name = "objdump", path = "fake_objdump"),
            tool_path(name = "strip", path = "fake_strip"),
        ],
    )

_fake_sdist_cc_config = rule(
    implementation = _fake_sdist_cc_config_impl,
    provides = [CcToolchainConfigInfo],
)

def _fake_builder_exe_impl(ctx):
    exe = ctx.actions.declare_file(ctx.attr.name)
    ctx.actions.write(output = exe, content = "", is_executable = True)
    return [DefaultInfo(executable = exe)]

_fake_builder_exe = rule(
    implementation = _fake_builder_exe_impl,
    executable = True,
)

def _test_unrecognized_target_cpu_fails(name):
    native.platform(
        name = name + "_ppc32_platform",
        constraint_values = [
            "@platforms//os:linux",
            "@platforms//cpu:ppc32",
        ],
    )

    # Register a stub Python toolchain matching ppc32 so Bazel 7/8 does not
    # fall back to @bazel_tools//tools/python:_autodetecting_py_runtime_pair
    # (which fails toolchain resolution under --incompatible_python_disallow_native_rules
    # before py_sdist_wheel's implementation runs).
    py_runtime(
        name = name + "_ppc32_py_runtime",
        interpreter_path = "/usr/bin/python3",
        python_version = "PY3",
    )
    py_runtime_pair(
        name = name + "_ppc32_py_runtime_pair",
        py3_runtime = name + "_ppc32_py_runtime",
    )
    native.toolchain(
        name = name + "_ppc32_py_toolchain",
        target_compatible_with = [
            "@platforms//os:linux",
            "@platforms//cpu:ppc32",
        ],
        toolchain = name + "_ppc32_py_runtime_pair",
        toolchain_type = TARGET_TOOLCHAIN_TYPE,
    )
    py_sdist_wheel(
        name = name + "_subject",
        sdist = ":gen_demo_sdist",
        tags = ["manual"],
    )
    analysis_test(
        name = name,
        config_settings = {
            "//command_line_option:extra_toolchains": [
                str(native.package_relative_label(name + "_ppc32_py_toolchain")),
                CC_TOOLCHAIN,
            ],
            "//command_line_option:platforms": [
                str(native.package_relative_label(name + "_ppc32_platform")),
            ],
        },
        expect_failure = True,
        impl = _test_unrecognized_target_cpu_fails_impl,
        target = name + "_subject",
    )

def _test_unrecognized_target_cpu_fails_impl(env, target):
    env.expect.that_target(target).failures().contains_predicate(
        matching.contains(
            "Unrecognized OS and CPU platform (got os='linux', cpu=''). " +
            "See documentation for supported platforms: " +
            "https://rules-python.readthedocs.io/en/latest/support.html#supported-platforms",
        ),
    )

_tests.append(_test_unrecognized_target_cpu_fails)

def _test_cc_and_py_cc_toolchain_wiring(name):
    native.filegroup(
        name = name + "_cc_files",
        srcs = ["pre_build.patch"],
        tags = ["manual"],
    )
    _fake_sdist_cc_config(
        name = name + "_cc_config",
        tags = ["manual"],
    )
    cc_toolchain(
        name = name + "_cc_toolchain_impl",
        all_files = name + "_cc_files",
        ar_files = name + "_cc_files",
        as_files = name + "_cc_files",
        compiler_files = name + "_cc_files",
        dwp_files = name + "_cc_files",
        linker_files = name + "_cc_files",
        objcopy_files = name + "_cc_files",
        strip_files = name + "_cc_files",
        toolchain_config = name + "_cc_config",
        tags = ["manual"],
    )
    native.toolchain(
        name = name + "_cc_toolchain",
        toolchain = name + "_cc_toolchain_impl",
        toolchain_type = CC_TOOLCHAIN_TYPE,
        tags = ["manual"],
    )
    native.platform(
        name = name + "_linux_x86_64_platform",
        constraint_values = [
            "@platforms//os:linux",
            "@platforms//cpu:x86_64",
        ],
    )
    py_sdist_wheel(
        name = name + "_subject",
        sdist = ":gen_demo_sdist",
        use_default_shell_env = False,
        tags = ["manual"],
    )
    analysis_test(
        name = name,
        config_settings = {
            "//command_line_option:extra_toolchains": [
                str(native.package_relative_label(name + "_cc_toolchain")),
                "//tests/support/cc_toolchains:fake_py_cc_toolchain",
            ],
            "//command_line_option:platforms": [
                str(
                    native.package_relative_label(
                        name + "_linux_x86_64_platform",
                    ),
                ),
            ],
        },
        impl = _test_cc_and_py_cc_toolchain_wiring_impl,
        target = name + "_subject",
    )

def _test_cc_and_py_cc_toolchain_wiring_impl(env, target):
    action = env.expect.that_target(target).action_named("PySdistWheelBuild")
    action.argv().contains_at_least([
        "--cflag=-DFAKE_SDIST_CFLAG",
        "--cxxflag=-DFAKE_SDIST_CXXFLAG",
    ])
    action.argv().contains_predicate(matching.contains("--cc="))
    action.argv().contains_predicate(matching.str_endswith("fake_cc"))
    action.argv().contains_predicate(matching.contains("--ar="))
    action.argv().contains_predicate(matching.str_endswith("fake_ar"))
    action.argv().contains_predicate(
        matching.contains("--target-python-include="),
    )
    input_paths = env.expect.that_collection(
        [f.short_path for f in action.actual.inputs.to_list()],
    )
    input_paths.contains_predicate(
        matching.str_endswith("tests/pypi/py_sdist_wheel/pre_build.patch"),
    )
    input_paths.contains_predicate(
        matching.str_endswith("tests/support/cc_toolchains/py_header.h"),
    )
    action.env().contains_at_least({
        "FAKE_CC_ENV": "from_c_compile",
        "FAKE_LINK_ENV": "from_link",
        "PKG_CONFIG_LIBDIR": "",
    })

_tests.append(_test_cc_and_py_cc_toolchain_wiring)

def _test_sdist_builder_toolchain_selection(name):
    _fake_builder_exe(
        name = name + "_tc_builder",
        tags = ["manual"],
    )
    py_sdist_builder_toolchain(
        name = name + "_sdist_builder_impl",
        builder = name + "_tc_builder",
        tags = ["manual"],
    )
    native.toolchain(
        name = name + "_sdist_builder_toolchain",
        toolchain = name + "_sdist_builder_impl",
        toolchain_type = SDIST_BUILDER_TOOLCHAIN_TYPE,
        tags = ["manual"],
    )
    py_sdist_wheel(
        name = name + "_subject",
        sdist = ":gen_demo_sdist",
        tags = ["manual"],
    )
    analysis_test(
        name = name,
        config_settings = {
            "//command_line_option:extra_toolchains": [
                str(
                    native.package_relative_label(
                        name + "_sdist_builder_toolchain",
                    ),
                ),
                CC_TOOLCHAIN,
            ],
        },
        impl = _test_sdist_builder_toolchain_selection_impl,
        target = name + "_subject",
    )

def _test_sdist_builder_toolchain_selection_impl(env, target):
    action = env.expect.that_target(target).action_named("PySdistWheelBuild")
    action.argv().contains_predicate(matching.str_endswith("_tc_builder"))
    action.env().keys().not_contains("PYTHONPATH")

    info = target[PyBuiltWheelInfo]
    env.expect.that_str(info.distribution).equals("sdist_demo")
    env.expect.that_str(info.version).equals("0.5.0")
    env.expect.that_bool(info.directory.is_directory).equals(True)

_tests.append(_test_sdist_builder_toolchain_selection)

def _test_sdist_builder_explicit_attr_overrides_toolchain(name):
    _fake_builder_exe(
        name = name + "_tc_builder",
        tags = ["manual"],
    )
    _fake_builder_exe(
        name = name + "_explicit_builder",
        tags = ["manual"],
    )
    py_sdist_builder_toolchain(
        name = name + "_sdist_builder_impl",
        builder = name + "_tc_builder",
        tags = ["manual"],
    )
    native.toolchain(
        name = name + "_sdist_builder_toolchain",
        toolchain = name + "_sdist_builder_impl",
        toolchain_type = SDIST_BUILDER_TOOLCHAIN_TYPE,
        tags = ["manual"],
    )
    py_sdist_wheel(
        name = name + "_subject",
        builder = name + "_explicit_builder",
        sdist = ":gen_demo_sdist",
        tags = ["manual"],
    )
    analysis_test(
        name = name,
        config_settings = {
            "//command_line_option:extra_toolchains": [
                str(
                    native.package_relative_label(
                        name + "_sdist_builder_toolchain",
                    ),
                ),
                CC_TOOLCHAIN,
            ],
        },
        impl = _test_sdist_builder_explicit_attr_overrides_toolchain_impl,
        target = name + "_subject",
    )

def _test_sdist_builder_explicit_attr_overrides_toolchain_impl(env, target):
    action = env.expect.that_target(target).action_named("PySdistWheelBuild")
    action.argv().contains_predicate(
        matching.str_endswith("_explicit_builder"),
    )
    action.argv().not_contains_predicate(
        matching.str_endswith("_tc_builder"),
    )

_tests.append(_test_sdist_builder_explicit_attr_overrides_toolchain)

def _test_sdist_builder_toolchain_rejects_non_executable(name):
    native.filegroup(
        name = name + "_non_exe",
        srcs = [],
        tags = ["manual"],
    )
    py_sdist_builder_toolchain(
        name = name + "_subject",
        builder = name + "_non_exe",
        tags = ["manual"],
    )
    analysis_test(
        name = name,
        expect_failure = True,
        impl = _test_sdist_builder_toolchain_rejects_non_executable_impl,
        target = name + "_subject",
    )

def _test_sdist_builder_toolchain_rejects_non_executable_impl(env, target):
    env.expect.that_target(target).failures().contains_predicate(
        matching.contains(
            "py_sdist_builder_toolchain.builder must be an executable target",
        ),
    )

_tests.append(_test_sdist_builder_toolchain_rejects_non_executable)

def py_sdist_wheel_bzl_test_suite(name):
    test_suite(
        name = name,
        tests = _tests,
    )
