"""A rule to generate the `coverage_wheels.bzl` file in a build action."""

def _gen_coverage_wheels_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".bzl")
    args = ctx.actions.args()
    args.add(ctx.file.lock, format = "--lock=%s")
    args.add(out, format = "--out=%s")
    args.add_joined(
        ctx.attr.python_versions,
        join_with = ",",
        format_joined = "--python_versions=%s",
    )
    ctx.actions.run(
        executable = ctx.executable._tool,
        arguments = [args],
        inputs = [ctx.file.lock],
        outputs = [out],
        mnemonic = "PyGenCoverageWheels",
        progress_message = "Generating the coverage wheels from %{input}",
    )
    return [DefaultInfo(files = depset([out]))]

gen_coverage_wheels = rule(
    implementation = _gen_coverage_wheels_impl,
    attrs = {
        "lock": attr.label(
            mandatory = True,
            allow_single_file = [".lock"],
            doc = "The `uv.lock` file to resolve the `coverage` wheels from.",
        ),
        "python_versions": attr.string_list(
            mandatory = True,
            doc = "The `X.Y` Python versions to resolve the wheels for.",
        ),
        "_tool": attr.label(
            default = ":gen_coverage_wheels_bin",
            executable = True,
            cfg = "exec",
        ),
    },
    doc = """
Generate the `coverage_wheels.bzl` file from the `uv.lock` file.

The action only reads the `uv.lock` file, so it does not need the network.
""",
)
