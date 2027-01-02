"""Tests for the shrubbery toolchain configuration and registration."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:unit_test.bzl", "unit_test")
load("@rules_testing//lib:util.bzl", rt_util = "util")
load("//python:packaging.bzl", "py_wheel")
load("//python:py_binary.bzl", "py_binary")
load("//python/private:common_labels.bzl", "labels")  # buildifier: disable=bzl-visibility
load(
    "//python/private:toolchain_types.bzl",
    "NATIVE_BOOTSTRAP_TEMPLATE_TOOLCHAIN_TYPE",
    "SHRUBBERY_TOOLCHAIN_TYPE",
)  # buildifier: disable=bzl-visibility
load(
    "//python/private/toolchains:native_bootstrap_template_toolchain.bzl",
    "current_native_bootstrap_template",
    "native_bootstrap_template_toolchain",
)  # buildifier: disable=bzl-visibility
load("//python/private/toolchains:repo.bzl", "configure_tool_toolchains")  # buildifier: disable=bzl-visibility
load("//python/private/toolchains:shrubbery_toolchain.bzl", "shrubbery_toolchain")  # buildifier: disable=bzl-visibility
load("//python/zipapp:py_zipapp_binary.bzl", "py_zipapp_binary")
load("//tests/support:support.bzl", "NOT_WINDOWS", "SUPPORTS_BZLMOD")
load("//tests/support/mocks:mocks.bzl", "mocks")

_tests = []

# Under bzlmod, MODULE.bazel registers @rules_python_tools//toolchains:all,
# which points to the unified Rust shrubbery binary (from source in git, or
# prebuilt in release archives) when need_shrubbery is "auto" (in dev mode) or
# "yes", and falls back to the built-in Python/script tools when "no".
#
# In WORKSPACE mode, rules_rust is a stub and the Python fallback is used, so
# skip there.
#
# On Windows, py_zipapp uses the Bazel launcher instead of a self-executable
# zip (so PyZipAppCreateExecutableZip is not created), so skip py_zipapp action
# tests on Windows.
_ZIPAPP_COMPATIBLE_WITH = SUPPORTS_BZLMOD + NOT_WINDOWS
_SHRUBBERY_SUFFIX = "crates/shrubbery/shrubbery"
_PYTHON_EXE_ZIP_MAKER_SUFFIX = "tools/zipapp/exe_zip_maker_.py"
_PYTHON_WHEELMAKER_SUFFIX = "tools/wheelmaker"
_PYTHON_ZIP_MAIN_MAKER_SUFFIX = "tools/zipapp/zip_main_maker_.py"
_PYTHON_ZIPPER_SUFFIX = "tools/zipapp/zipper_.py"

def _endswith_exe(suffix):
    return matching.custom(
        "<endswith '{}[.exe]'>".format(suffix),
        lambda v: v.removesuffix(".exe").endswith(suffix),
    )

def _define_py_zipapp_subject(name):
    rt_util.helper_target(
        py_binary,
        name = name + "_bin",
        srcs = ["main.py"],
        main = "main.py",
    )
    rt_util.helper_target(
        py_zipapp_binary,
        name = name + "_subject",
        binary = name + "_bin",
    )

def _test_py_zipapp_default_uses_toolchain_shrubbery(name):
    _define_py_zipapp_subject(name)
    analysis_test(
        name = name,
        impl = _test_py_zipapp_uses_toolchain_shrubbery_impl,
        target = name + "_subject",
        attr_values = {"target_compatible_with": _ZIPAPP_COMPATIBLE_WITH},
    )

_tests.append(_test_py_zipapp_default_uses_toolchain_shrubbery)

def _test_py_zipapp_uses_toolchain_shrubbery(name):
    _define_py_zipapp_subject(name)
    analysis_test(
        name = name,
        impl = _test_py_zipapp_uses_toolchain_shrubbery_impl,
        target = name + "_subject",
        config_settings = {
            labels.NEED_SHRUBBERY: "yes",
        },
        attr_values = {"target_compatible_with": _ZIPAPP_COMPATIBLE_WITH},
    )

def _test_py_zipapp_uses_toolchain_shrubbery_impl(env, target):
    for mnemonic, subcommand in [
        # keep-sorted start
        ("PyZipAppCreateExecutableZip", "exe_zip_maker"),
        ("PyZipAppCreateMainPy", "zip_main_maker"),
        ("PyZipAppCreateZip", "zipper"),
        # keep-sorted end
    ]:
        action = env.expect.that_target(target).action_named(mnemonic)
        action.argv().contains_predicate(
            matching.str_endswith(_SHRUBBERY_SUFFIX),
        )
        action.argv().contains(subcommand)

_tests.append(_test_py_zipapp_uses_toolchain_shrubbery)

def _assert_exe_followed_by_subcommand(env, action, exe_suffix, subcommand):
    argv = action.actual.argv
    pairs = [
        (argv[i], argv[i + 1])
        for i in range(len(argv) - 1)
    ]

    def _matches_pair(pair):
        exe, arg = pair
        return (
            exe.removesuffix(".exe").endswith(exe_suffix) and
            arg == subcommand
        )

    desc = "<(endswith '{}[.exe]', '{}')>".format(exe_suffix, subcommand)
    env.expect.that_collection(pairs).contains_predicate(
        matching.custom(desc, _matches_pair),
    )

def _test_py_zipapp_flag_disabled_uses_python_fallbacks(name):
    _define_py_zipapp_subject(name)
    analysis_test(
        name = name,
        impl = _test_py_zipapp_flag_disabled_uses_python_fallbacks_impl,
        target = name + "_subject",
        config_settings = {
            labels.NEED_SHRUBBERY: "no",
        },
        attr_values = {"target_compatible_with": _ZIPAPP_COMPATIBLE_WITH},
    )

def _test_py_zipapp_flag_disabled_uses_python_fallbacks_impl(env, target):
    for mnemonic, py_suffix, subcommand in [
        # keep-sorted start
        ("PyZipAppCreateExecutableZip", _PYTHON_EXE_ZIP_MAKER_SUFFIX, "exe_zip_maker"),
        ("PyZipAppCreateMainPy", _PYTHON_ZIP_MAIN_MAKER_SUFFIX, "zip_main_maker"),
        ("PyZipAppCreateZip", _PYTHON_ZIPPER_SUFFIX, "zipper"),
        # keep-sorted end
    ]:
        action = env.expect.that_target(target).action_named(mnemonic)
        _assert_exe_followed_by_subcommand(env, action, py_suffix, subcommand)

_tests.append(_test_py_zipapp_flag_disabled_uses_python_fallbacks)

def _define_py_wheel_subject(name):
    rt_util.helper_target(
        py_wheel,
        name = name + "_subject",
        distribution = "mydist",
        version = "1.0.0",
    )

def _test_py_wheel_default_uses_toolchain_shrubbery(name):
    _define_py_wheel_subject(name)
    analysis_test(
        name = name,
        impl = _test_py_wheel_uses_toolchain_shrubbery_impl,
        target = name + "_subject",
        attr_values = {"target_compatible_with": SUPPORTS_BZLMOD},
    )

_tests.append(_test_py_wheel_default_uses_toolchain_shrubbery)

def _test_py_wheel_uses_toolchain_shrubbery(name):
    _define_py_wheel_subject(name)
    analysis_test(
        name = name,
        impl = _test_py_wheel_uses_toolchain_shrubbery_impl,
        target = name + "_subject",
        config_settings = {
            labels.NEED_SHRUBBERY: "yes",
        },
        attr_values = {"target_compatible_with": SUPPORTS_BZLMOD},
    )

def _test_py_wheel_uses_toolchain_shrubbery_impl(env, target):
    action = env.expect.that_target(target).action_named("PyWheel")
    action.argv().contains_predicate(_endswith_exe(_SHRUBBERY_SUFFIX))
    action.argv().contains("wheelmaker")

_tests.append(_test_py_wheel_uses_toolchain_shrubbery)

def _test_py_wheel_flag_disabled_uses_python_wheelmaker(name):
    _define_py_wheel_subject(name)
    analysis_test(
        name = name,
        impl = _test_py_wheel_flag_disabled_uses_python_wheelmaker_impl,
        target = name + "_subject",
        config_settings = {
            labels.NEED_SHRUBBERY: "no",
        },
        attr_values = {"target_compatible_with": SUPPORTS_BZLMOD},
    )

def _test_py_wheel_flag_disabled_uses_python_wheelmaker_impl(env, target):
    action = env.expect.that_target(target).action_named("PyWheel")
    _assert_exe_followed_by_subcommand(
        env,
        action,
        _PYTHON_WHEELMAKER_SUFFIX,
        "wheelmaker",
    )

_tests.append(_test_py_wheel_flag_disabled_uses_python_wheelmaker)

def _define_native_bootstrap_subject(name):
    rt_util.helper_target(
        py_binary,
        name = name + "_subject",
        srcs = ["main.py"],
        main = "main.py",
    )

def _test_native_bootstrap_uses_toolchain_shrubbery(name):
    _define_native_bootstrap_subject(name)
    analysis_test(
        name = name,
        impl = _test_native_bootstrap_uses_toolchain_shrubbery_impl,
        target = name + "_subject",
        config_settings = {
            labels.BOOTSTRAP_IMPL: "native",
            labels.BUILD_PYTHON_ZIP: False,
            labels.NEED_SHRUBBERY: "yes",
        },
        attr_values = {"target_compatible_with": _ZIPAPP_COMPATIBLE_WITH},
    )

def _test_native_bootstrap_uses_toolchain_shrubbery_impl(env, target):
    action = env.expect.that_target(target).action_named(
        "PyEmbedNativeBootstrap",
    )
    action.argv().contains_predicate(_endswith_exe(_SHRUBBERY_SUFFIX))
    action.argv().contains("native_bootstrap_embedder")

_tests.append(_test_native_bootstrap_uses_toolchain_shrubbery)

def _test_native_bootstrap_flag_disabled_fails(name):
    _define_native_bootstrap_subject(name)
    analysis_test(
        name = name,
        impl = _test_native_bootstrap_flag_disabled_fails_impl,
        target = name + "_subject",
        expect_failure = True,
        config_settings = {
            labels.BOOTSTRAP_IMPL: "native",
            labels.BUILD_PYTHON_ZIP: False,
            labels.NEED_SHRUBBERY: "no",
        },
        attr_values = {"target_compatible_with": _ZIPAPP_COMPATIBLE_WITH},
    )

def _test_native_bootstrap_flag_disabled_fails_impl(env, target):
    env.expect.that_target(target).failures().contains_predicate(
        matching.str_matches("*requires the shrubbery toolchain*"),
    )

_tests.append(_test_native_bootstrap_flag_disabled_fails)

def _test_native_bootstrap_template_toolchain_override(name):
    custom_tpl = rt_util.empty_file(name + "_custom_template.bin")
    rt_util.helper_target(
        native_bootstrap_template_toolchain,
        name = name + "_tc_impl",
        template = custom_tpl,
    )
    native.toolchain(
        name = name + "_tc",
        toolchain = name + "_tc_impl",
        toolchain_type = NATIVE_BOOTSTRAP_TEMPLATE_TOOLCHAIN_TYPE,
    )
    _define_native_bootstrap_subject(name)
    analysis_test(
        name = name,
        impl = _test_native_bootstrap_template_toolchain_override_impl,
        target = name + "_subject",
        config_settings = {
            labels.BOOTSTRAP_IMPL: "native",
            labels.BUILD_PYTHON_ZIP: False,
            labels.EXTRA_TOOLCHAINS: [
                str(Label("//{}:{}_tc".format(native.package_name(), name))),
            ],
            labels.NEED_SHRUBBERY: "yes",
        },
        attr_values = {"target_compatible_with": _ZIPAPP_COMPATIBLE_WITH},
    )

def _test_native_bootstrap_template_toolchain_override_impl(env, target):
    action = env.expect.that_target(target).action_named(
        "PyEmbedNativeBootstrap",
    )
    action.inputs().contains(
        "{package}/{test_name}_custom_template.bin",
    )

_tests.append(_test_native_bootstrap_template_toolchain_override)

def _test_prebuilt_file_toolchain_target(name):
    rt_util.helper_target(
        shrubbery_toolchain,
        name = name + "_subject",
        shrubbery = "main.py",
    )
    analysis_test(
        name = name,
        impl = _test_prebuilt_file_toolchain_target_impl,
        target = name + "_subject",
    )

def _test_prebuilt_file_toolchain_target_impl(env, target):
    tc_info = target[platform_common.ToolchainInfo]
    exe = tc_info.shrubbery[DefaultInfo].files_to_run.executable
    env.expect.that_file(exe).short_path_equals(
        "tests/shrubbery_toolchain/main.py",
    )

_tests.append(_test_prebuilt_file_toolchain_target)

def _test_prebuilt_native_bootstrap_template_toolchain_target(name):
    rt_util.helper_target(
        native_bootstrap_template_toolchain,
        name = name + "_subject",
        template = "main.py",
    )
    analysis_test(
        name = name,
        impl = _test_prebuilt_native_bootstrap_template_toolchain_target_impl,
        target = name + "_subject",
    )

def _test_prebuilt_native_bootstrap_template_toolchain_target_impl(env, target):
    tc_info = target[platform_common.ToolchainInfo]
    env.expect.that_file(tc_info.template).short_path_equals(
        "tests/shrubbery_toolchain/main.py",
    )

_tests.append(_test_prebuilt_native_bootstrap_template_toolchain_target)

def _test_current_native_bootstrap_template(name):
    custom_tpl = rt_util.empty_file(name + "_custom_template.bin")
    rt_util.helper_target(
        native_bootstrap_template_toolchain,
        name = name + "_tc_impl",
        template = custom_tpl,
    )
    native.toolchain(
        name = name + "_tc",
        toolchain = name + "_tc_impl",
        toolchain_type = NATIVE_BOOTSTRAP_TEMPLATE_TOOLCHAIN_TYPE,
    )
    rt_util.helper_target(
        current_native_bootstrap_template,
        name = name + "_subject",
    )
    analysis_test(
        name = name,
        impl = _test_current_native_bootstrap_template_impl,
        target = name + "_subject",
        config_settings = {
            labels.EXTRA_TOOLCHAINS: [
                str(Label("//{}:{}_tc".format(native.package_name(), name))),
            ],
        },
        attr_values = {"target_compatible_with": SUPPORTS_BZLMOD},
    )

def _test_current_native_bootstrap_template_impl(env, target):
    env.expect.that_target(target).default_outputs().contains_exactly([
        "{package}/{test_name}_custom_template.bin",
    ])

_tests.append(_test_current_native_bootstrap_template)

def _test_configure_tool_toolchains_from_source(name):
    unit_test(
        name = name,
        impl = _test_configure_tool_toolchains_from_source_impl,
    )

def _test_configure_tool_toolchains_from_source_impl(env):
    http_file = mocks.repo()
    shrubbery_repo = mocks.repo()
    template_repo = mocks.repo()
    tools_toolchains_repo = mocks.repo()
    configure_tool_toolchains(
        http_file = http_file.rule,
        prebuilt_shrubbery_toolchain_impl_repo = shrubbery_repo.rule,
        prebuilt_native_bootstrap_template_toolchain_impl_repo = (
            template_repo.rule
        ),
        tools_toolchains_repo = tools_toolchains_repo.rule,
        artifacts_manifest_json = "\n",
    )
    env.expect.that_collection(http_file.calls).contains_exactly([])
    env.expect.that_collection(shrubbery_repo.calls).contains_exactly([])
    env.expect.that_collection(template_repo.calls).contains_exactly([])
    env.expect.that_collection(tools_toolchains_repo.calls).contains_exactly([
        {
            "exec_compatible_with": {},
            "name": "rules_python_tools",
            "target_compatible_with": {},
            "target_settings": {
                "0": [
                    "@rules_python//python/private/toolchains:is_need_shrubbery_enabled",
                ],
            },
            "toolchain_impls": [
                "@rules_python//python/private/toolchains/from_source:shrubbery",
                "@rules_python//python/private/toolchains/from_source:native_bootstrap_template",
            ],
            "toolchain_names": [
                "shrubbery_from_source",
                "native_bootstrap_template_from_source",
            ],
            "toolchain_types": [
                str(SHRUBBERY_TOOLCHAIN_TYPE),
                str(NATIVE_BOOTSTRAP_TEMPLATE_TOOLCHAIN_TYPE),
            ],
        },
    ])

_tests.append(_test_configure_tool_toolchains_from_source)

def _test_configure_tool_toolchains_prebuilt(name):
    unit_test(
        name = name,
        impl = _test_configure_tool_toolchains_prebuilt_impl,
    )

def _test_configure_tool_toolchains_prebuilt_impl(env):
    manifest_json = json.encode({
        "artifacts": {
            "shrubbery": [
                {
                    "exec_compatible_with": [
                        "@platforms//cpu:aarch64",
                        "@platforms//os:macos",
                    ],
                    "name": "shrubbery_aarch64_apple_darwin",
                    "sha256": "deadbeef1",
                    "urls": ["https://example.com/shrubbery-aarch64-apple-darwin"],
                },
                {
                    "exec_compatible_with": [
                        "@platforms//cpu:x86_64",
                        "@platforms//os:windows",
                    ],
                    "name": "shrubbery_x86_64_pc_windows_msvc",
                    "sha256": "deadbeef2",
                    "urls": ["https://example.com/shrubbery-x86_64-pc-windows-msvc.exe"],
                },
            ],
            "stage1_native_bootstrap_template": [
                {
                    "name": "stage1_native_bootstrap_template_aarch64_apple_darwin",
                    "sha256": "cafebabe1",
                    "target_compatible_with": [
                        "@platforms//cpu:aarch64",
                        "@platforms//os:macos",
                    ],
                    "urls": [
                        "https://example.com/stage1_native_bootstrap_template-aarch64-apple-darwin",
                    ],
                },
            ],
        },
    })
    http_file = mocks.repo()
    shrubbery_repo = mocks.repo()
    template_repo = mocks.repo()
    tools_toolchains_repo = mocks.repo()
    configure_tool_toolchains(
        http_file = http_file.rule,
        prebuilt_shrubbery_toolchain_impl_repo = shrubbery_repo.rule,
        prebuilt_native_bootstrap_template_toolchain_impl_repo = (
            template_repo.rule
        ),
        tools_toolchains_repo = tools_toolchains_repo.rule,
        artifacts_manifest_json = manifest_json,
    )
    env.expect.that_collection(http_file.calls).contains_exactly([
        {
            "executable": True,
            "name": "rules_python_shrubbery_aarch64_apple_darwin_file",
            "sha256": "deadbeef1",
            "urls": ["https://example.com/shrubbery-aarch64-apple-darwin"],
        },
        {
            "executable": True,
            "name": "rules_python_shrubbery_x86_64_pc_windows_msvc_file",
            "sha256": "deadbeef2",
            "urls": ["https://example.com/shrubbery-x86_64-pc-windows-msvc.exe"],
        },
        {
            "executable": False,
            "name": "rules_python_stage1_native_bootstrap_template_aarch64_apple_darwin_file",
            "sha256": "cafebabe1",
            "urls": [
                "https://example.com/stage1_native_bootstrap_template-aarch64-apple-darwin",
            ],
        },
    ])
    env.expect.that_collection(shrubbery_repo.calls).contains_exactly([
        {
            "name": "rules_python_shrubbery_aarch64_apple_darwin_toolchain",
            "shrubbery": "@rules_python_shrubbery_aarch64_apple_darwin_file//file",
        },
        {
            "name": "rules_python_shrubbery_x86_64_pc_windows_msvc_toolchain",
            "shrubbery": "@rules_python_shrubbery_x86_64_pc_windows_msvc_file//file",
        },
    ])
    env.expect.that_collection(template_repo.calls).contains_exactly([
        {
            "name": "rules_python_stage1_native_bootstrap_template_aarch64_apple_darwin_toolchain",
            "template": "@rules_python_stage1_native_bootstrap_template_aarch64_apple_darwin_file//file",
        },
    ])
    env.expect.that_collection(tools_toolchains_repo.calls).contains_exactly([
        {
            "exec_compatible_with": {
                "0": [
                    "@platforms//cpu:aarch64",
                    "@platforms//os:macos",
                ],
                "1": [
                    "@platforms//cpu:x86_64",
                    "@platforms//os:windows",
                ],
            },
            "name": "rules_python_tools",
            "target_compatible_with": {
                "2": [
                    "@platforms//cpu:aarch64",
                    "@platforms//os:macos",
                ],
            },
            "target_settings": {
                "0": [
                    "@rules_python//python/private/toolchains:is_need_shrubbery_enabled",
                ],
                "1": [
                    "@rules_python//python/private/toolchains:is_need_shrubbery_enabled",
                ],
            },
            "toolchain_impls": [
                "@rules_python_shrubbery_aarch64_apple_darwin_toolchain//:toolchain",
                "@rules_python_shrubbery_x86_64_pc_windows_msvc_toolchain//:toolchain",
                "@rules_python_stage1_native_bootstrap_template_aarch64_apple_darwin_toolchain//:toolchain",
            ],
            "toolchain_names": [
                "shrubbery_aarch64_apple_darwin",
                "shrubbery_x86_64_pc_windows_msvc",
                "stage1_native_bootstrap_template_aarch64_apple_darwin",
            ],
            "toolchain_types": [
                str(SHRUBBERY_TOOLCHAIN_TYPE),
                str(SHRUBBERY_TOOLCHAIN_TYPE),
                str(NATIVE_BOOTSTRAP_TEMPLATE_TOOLCHAIN_TYPE),
            ],
        },
    ])

_tests.append(_test_configure_tool_toolchains_prebuilt)

def shrubbery_toolchain_test_suite(name):
    test_suite(
        name = name,
        tests = _tests,
    )
