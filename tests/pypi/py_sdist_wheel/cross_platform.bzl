"""Helper rule to build a target under an alternate Bazel platform for testing."""

def _platform_transition_impl(settings, attr):
    _ = settings
    return {
        "//command_line_option:platforms": [str(attr.target_platform)],
    }

_platform_transition = transition(
    implementation = _platform_transition_impl,
    inputs = [],
    outputs = ["//command_line_option:platforms"],
)

def _cross_platform_filegroup_impl(ctx):
    target = ctx.attr.target[0]
    files = target[DefaultInfo].files
    return [
        DefaultInfo(
            files = files,
            runfiles = ctx.runfiles(transitive_files = files),
        ),
    ]

cross_platform_filegroup = rule(
    implementation = _cross_platform_filegroup_impl,
    attrs = {
        "target": attr.label(
            cfg = _platform_transition,
            mandatory = True,
        ),
        "target_platform": attr.label(
            mandatory = True,
        ),
        "_allowlist_function_transition": attr.label(
            default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
        ),
    },
)
