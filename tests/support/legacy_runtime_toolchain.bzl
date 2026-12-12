"""Minimal legacy PyRuntimeInfo toolchain without stage2_bootstrap_template.

This stands in for Bazel's builtin PyRuntimeInfo, which only exists on Bazel 7
(rules_python sets BuiltinPyRuntimeInfo to None on Bazel 8+). Remove this
fixture, along with the legacy bootstrap code path, once Bazel 7 is no longer
supported.
"""

_LegacyPyRuntimeInfo = provider(
    doc = "Minimal legacy PyRuntimeInfo provider for tests.",
    fields = [
        "bootstrap_template",
        "coverage_files",
        "coverage_tool",
        "files",
        "interpreter",
        "interpreter_path",
        "python_version",
        "stub_shebang",
    ],
)

def _legacy_py_runtime_toolchain_impl(ctx):
    runtime = _LegacyPyRuntimeInfo(
        bootstrap_template = ctx.file.bootstrap_template,
        coverage_files = depset(),
        coverage_tool = ctx.file.coverage_tool,
        files = depset(),
        interpreter = None,
        interpreter_path = "/usr/bin/python3",
        python_version = "PY3",
        stub_shebang = "#!/usr/bin/env python3",
    )
    return [
        platform_common.ToolchainInfo(
            py2_runtime = None,
            py3_runtime = runtime,
        ),
    ]

legacy_py_runtime_toolchain = rule(
    implementation = _legacy_py_runtime_toolchain_impl,
    attrs = {
        "bootstrap_template": attr.label(
            default = "//tests/support:legacy_bootstrap.tpl.sh",
            allow_single_file = True,
        ),
        "coverage_tool": attr.label(
            allow_single_file = True,
        ),
    },
)
