"""Tests for whl_extract and gen_wheel_record."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("@rules_testing//lib:util.bzl", rt_util = "util")
load("//python/private:common_labels.bzl", "labels")  # buildifier: disable=bzl-visibility
load(
    "//python/private/pypi:gen_wheel_record.bzl",  # buildifier: disable=bzl-visibility
    "gen_wheel_record",
)
load(
    "//python/private/pypi:venv_rewrite_shebang.bzl",  # buildifier: disable=bzl-visibility
    "venv_rewrite_shebang",
)
load("//tests/support:support.bzl", "CC_TOOLCHAIN")
load(
    "//tests/support/platforms:platforms.bzl",  # buildifier: disable=bzl-visibility
    "platform_targets",
)

_tests = []

# Runs the build tools on a Windows exec platform, using the Python fallbacks
# instead of the shrubbery toolchain. The fallbacks are py_binary targets, and
# their Windows launcher needs a C++ toolchain.
_WINDOWS_EXEC_FALLBACK_CONFIG = {
    "//command_line_option:extra_execution_platforms": [
        platform_targets.WINDOWS_X86_64,
    ],
    "//command_line_option:extra_toolchains": [CC_TOOLCHAIN],
    labels.NEED_SHRUBBERY: "no",
}

def _assert_runs_python_rewriter(env, target, mnemonic, exe_suffix, subcommand):
    """Asserts that an action runs a Python rewriter instead of PowerShell.

    Args:
        env: The analysis test environment.
        target: The target under test.
        mnemonic: The mnemonic of the rewrite action.
        exe_suffix: The expected suffix of the rewriter executable path,
            ignoring a trailing `.exe`.
        subcommand: The expected rewriter subcommand.
    """
    action = env.expect.that_target(target).action_named(mnemonic)
    action.argv().not_contains("powershell.exe")
    argv = action.actual.argv
    exe_path = argv[0].removesuffix(".exe")
    env.expect.where(argv = argv).that_bool(
        exe_path.endswith(exe_suffix),
    ).equals(True)
    env.expect.where(argv = argv).that_str(argv[1]).equals(subcommand)

def _test_gen_wheel_record(name):
    rt_util.helper_target(
        native.genrule,
        name = name + "_src",
        outs = [name + "_orig/alpha-1.0.dist-info/RECORD"],
        cmd = "echo 'alpha-1.0.data/scripts/foo.sh' > $@",
    )
    rt_util.helper_target(
        gen_wheel_record,
        name = name + "_subject",
        srcs = [":" + name + "_src"],
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        impl = _test_gen_wheel_record_impl,
    )

_tests.append(_test_gen_wheel_record)

def _test_gen_wheel_record_impl(env, target):
    files = target[DefaultInfo].files.to_list()
    env.expect.that_collection(files).has_size(1)
    env.expect.that_str(files[0].short_path).contains(
        "site-packages/alpha-1.0.dist-info/RECORD",
    )

def _test_gen_wheel_record_windows(name):
    rt_util.helper_target(
        native.genrule,
        name = name + "_src",
        outs = [name + "_orig/beta-1.0.dist-info/RECORD"],
        cmd = "echo 'beta-1.0.data/scripts/foo.sh' > $@",
    )
    rt_util.helper_target(
        gen_wheel_record,
        name = name + "_subject",
        srcs = [":" + name + "_src"],
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        config_settings = {
            "//command_line_option:platforms": [
                platform_targets.WINDOWS_X86_64,
            ],
        },
        impl = _test_gen_wheel_record_windows_impl,
    )

_tests.append(_test_gen_wheel_record_windows)

def _test_gen_wheel_record_windows_impl(env, target):
    files = target[DefaultInfo].files.to_list()
    env.expect.that_collection(files).has_size(1)
    env.expect.that_str(files[0].short_path).contains(
        "site-packages/beta-1.0.dist-info/RECORD",
    )

def _test_gen_wheel_record_windows_exec(name):
    rt_util.helper_target(
        native.genrule,
        name = name + "_src",
        outs = [name + "_orig/zeta-1.0.dist-info/RECORD"],
        cmd = "echo 'zeta-1.0.data/scripts/foo.sh' > $@",
    )
    rt_util.helper_target(
        gen_wheel_record,
        name = name + "_subject",
        srcs = [":" + name + "_src"],
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        config_settings = _WINDOWS_EXEC_FALLBACK_CONFIG,
        impl = _test_gen_wheel_record_windows_exec_impl,
    )

_tests.append(_test_gen_wheel_record_windows_exec)

def _test_gen_wheel_record_windows_exec_impl(env, target):
    _assert_runs_python_rewriter(
        env,
        target,
        mnemonic = "PyRewriteWheelRecord",
        exe_suffix = "python/private/pypi/wheel_record_rewriter_py",
        subcommand = "wheel_record_rewriter",
    )

def _test_gen_wheel_record_multiple_srcs(name):
    rt_util.helper_target(
        native.genrule,
        name = name + "_src1",
        outs = [name + "_orig1/gamma-1.0.dist-info/RECORD"],
        cmd = "echo 'gamma-1.0.data/scripts/foo.sh' > $@",
    )
    rt_util.helper_target(
        native.genrule,
        name = name + "_src2",
        outs = [name + "_orig2/delta-2.0.dist-info/RECORD"],
        cmd = "echo 'delta-2.0.data/scripts/bar.sh' > $@",
    )
    rt_util.helper_target(
        gen_wheel_record,
        name = name + "_subject",
        srcs = [":" + name + "_src1", ":" + name + "_src2"],
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        impl = _test_gen_wheel_record_multiple_srcs_impl,
    )

_tests.append(_test_gen_wheel_record_multiple_srcs)

def _test_gen_wheel_record_multiple_srcs_impl(env, target):
    files = target[DefaultInfo].files.to_list()
    env.expect.that_collection(files).has_size(2)
    paths = [f.short_path for f in files]
    env.expect.that_bool(
        any(["site-packages/gamma-1.0.dist-info/RECORD" in p for p in paths]),
    ).equals(True)
    env.expect.that_bool(
        any(["site-packages/delta-2.0.dist-info/RECORD" in p for p in paths]),
    ).equals(True)

def _test_gen_wheel_record_rewritten_scripts(name):
    rt_util.helper_target(
        native.genrule,
        name = name + "_src",
        outs = [name + "_orig/epsilon-1.0.dist-info/RECORD"],
        cmd = "echo 'epsilon-1.0.data/scripts/foo.sh' > $@",
    )
    rt_util.helper_target(
        gen_wheel_record,
        name = name + "_subject",
        srcs = [":" + name + "_src"],
        rewritten_scripts = ["foo", "my tool"],
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        impl = _test_gen_wheel_record_rewritten_scripts_impl,
    )

_tests.append(_test_gen_wheel_record_rewritten_scripts)

def _test_gen_wheel_record_rewritten_scripts_impl(env, target):
    files = target[DefaultInfo].files.to_list()
    env.expect.that_collection(files).has_size(1)
    action = env.expect.that_target(target).action_generating(files[0].short_path)
    action.argv().contains("foo")
    action.argv().contains("my tool")

def _test_venv_rewrite_shebang_windows_exec(name):
    rt_util.helper_target(
        native.genrule,
        name = name + "_src",
        outs = [name + "_orig/foo"],
        cmd = "echo '#!python' > $@",
    )
    rt_util.helper_target(
        venv_rewrite_shebang,
        name = name + "_subject",
        src = ":" + name + "_src",
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        config_settings = _WINDOWS_EXEC_FALLBACK_CONFIG,
        impl = _test_venv_rewrite_shebang_windows_exec_impl,
    )

_tests.append(_test_venv_rewrite_shebang_windows_exec)

def _test_venv_rewrite_shebang_windows_exec_impl(env, target):
    _assert_runs_python_rewriter(
        env,
        target,
        mnemonic = "PyVenvRewriteBin",
        exe_suffix = "python/private/pypi/venv_shebang_rewriter_py",
        subcommand = "venv_shebang_rewriter",
    )

def whl_extract_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, tests = _tests)
