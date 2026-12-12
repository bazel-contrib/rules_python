"""A target that fails to build with a message.

The `<name>_host` repo of a Python version with no runtime for the host
defines its `python` target with this rule, so that fetching the repo (e.g.
with `bazel fetch --all` or `bazel vendor`) still works and only using the
interpreter fails.
"""

def _host_python_unavailable_impl(ctx):
    fail(ctx.attr.message)

host_python_unavailable = rule(
    implementation = _host_python_unavailable_impl,
    doc = "Fails the build with `message` when this target is analyzed.",
    attrs = {
        "message": attr.string(mandatory = True, doc = "The error to show."),
    },
)
