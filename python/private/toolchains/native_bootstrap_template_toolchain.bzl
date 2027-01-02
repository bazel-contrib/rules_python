"""Toolchain and forwarding target for the stage-1 native bootstrap template."""

load(
    "//python/private:toolchain_types.bzl",
    "NATIVE_BOOTSTRAP_TEMPLATE_TOOLCHAIN_TYPE",
)

def _native_bootstrap_template_toolchain_impl(ctx):
    target = ctx.attr.template
    di = target[DefaultInfo]
    if di.files_to_run and di.files_to_run.executable:
        template = di.files_to_run.executable
    elif len(ctx.files.template) == 1:
        template = ctx.files.template[0]
    else:
        fail((
            "template must be an executable target or produce exactly one " +
            "file, got: {}"
        ).format(ctx.files.template))

    return [
        platform_common.ToolchainInfo(
            template = template,
        ),
    ]

native_bootstrap_template_toolchain = rule(
    implementation = _native_bootstrap_template_toolchain_impl,
    doc = """
Provides the stage-1 native bootstrap template binary for a target platform.

This provides `ToolchainInfo` with the following attribute:
* `template`: {type}`File`. The stage-1 native bootstrap template binary.
""",
    attrs = {
        "template": attr.label(
            # `allow_files = True` (not `allow_single_file`) because binary
            # targets can have multiple files in `DefaultInfo.files`.
            allow_files = True,
            doc = "The stage-1 native bootstrap template binary.",
            mandatory = True,
        ),
    },
)

def _current_native_bootstrap_template_impl(ctx):
    toolchain = ctx.toolchains[NATIVE_BOOTSTRAP_TEMPLATE_TOOLCHAIN_TYPE]
    return [
        DefaultInfo(
            files = depset([toolchain.template]),
        ),
    ]

current_native_bootstrap_template = rule(
    implementation = _current_native_bootstrap_template_impl,
    doc = """
Forwards the stage-1 native bootstrap template file from the resolved
`native_bootstrap_template` toolchain for the current target platform.
""",
    toolchains = [NATIVE_BOOTSTRAP_TEMPLATE_TOOLCHAIN_TYPE],
)
