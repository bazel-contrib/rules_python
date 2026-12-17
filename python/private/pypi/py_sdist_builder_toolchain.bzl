"""Rule that defines a toolchain for building Python sdists into wheels."""

load("//python/private:py_interpreter_program.bzl", "PyInterpreterProgramInfo")

def _py_sdist_builder_toolchain_impl(ctx):
    builder = ctx.attr.builder
    is_py_program = PyInterpreterProgramInfo in builder
    is_executable = builder[DefaultInfo].files_to_run.executable != None
    if not is_py_program and not is_executable:
        fail(
            "py_sdist_builder_toolchain.builder must be an executable target " +
            "or a py_interpreter_program (got {})".format(builder.label),
        )
    return [
        platform_common.ToolchainInfo(
            builder = builder,
        ),
    ]

py_sdist_builder_toolchain = rule(
    implementation = _py_sdist_builder_toolchain_impl,
    doc = """
Provides a toolchain for building Python source distributions (sdists) into
wheels (`.whl`) in Bazel build actions.

Registering a toolchain for {obj}`//python:sdist_builder_toolchain_type` lets
projects plug in a custom or cross-compiling sdist builder (for example, one
that handles backend-specific cross-compilation workarounds) without modifying
rules_python core.

This provides `ToolchainInfo` with the following attribute:

* `builder`: The executable target (or `py_interpreter_program`) invoked by
  `py_sdist_wheel` when no explicit per-target `builder` attribute is set.

The builder executable receives standard flags including `--sdist`,
`--wheel-dir`, `--out-wheel-file`, `--workspace-name`, `--target-os`,
`--target-cpu`, `--target-python-version`, `--python-path`, `--import-root`,
`--dep-file`, `--installed-wheel-dir`, `--config-setting`, `--env`, `--patch`,
and (when a C/C++ toolchain is resolved on POSIX) `--cc`, `--cxx`, `--ar`,
`--sysroot`, `--cflag`, `--cxxflag`, `--ldflag`, and `--target-python-include`.
It must write the built wheel into `--wheel-dir` with its canonical PEP 427
filename and (if `--out-wheel-file` is passed) copy it to `--out-wheel-file`.

:::{note}
This API is experimental and may change in future releases.
:::

:::{versionadded} VERSION_NEXT_FEATURE
:::
""",
    attrs = {
        "builder": attr.label(
            cfg = "exec",
            mandatory = True,
            doc = """
Executable target (e.g. `py_binary`, `sh_binary`, or native binary) that builds
a wheel from an sdist archive into a `.whldir` directory.
""",
        ),
    },
)
