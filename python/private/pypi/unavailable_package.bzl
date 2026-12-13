"""A rule for a PyPI package that has no wheel for the current configuration."""

load("//python/private:py_info.bzl", "PyInfo")
load("//python/private:reexports.bzl", "BuiltinPyInfo")

_MESSAGE = """\
No matching wheel for current configuration's Python version and platform.

The hub is configured for the current configuration, but the distribution
"{package}" has no wheel for it. This distribution supports the following
Python configuration settings:
    {config_settings}

The current configuration is:
    target platform: {platform}
    Python version: {python_version}

This is an error at execution and not an incompatible target because of:
    --{flag}=fail_at_execution

See https://rules-python.readthedocs.io/en/latest/pypi/download.html#unavailable-packages
"""

def _unavailable_package_impl(ctx):
    # This is only analysed in the `fail_at_execution` mode, otherwise the
    # target is incompatible. The analysis of the dependents succeeds and the
    # action fails when the files of the package are needed, i.e. when the
    # package itself or a binary or a test that depends on it is built.
    # Building only a `py_library` that depends on it does not run the action,
    # which is the same as in rules_pycross.
    python_version = (
        ctx.attr._python_version[config_common.FeatureFlagInfo].value or
        "default"
    )
    out = ctx.actions.declare_file(ctx.label.name + ".error")
    ctx.actions.run_shell(
        outputs = [out],
        # Pass the message as an argument to avoid quoting it.
        command = 'printf "ERROR: %s\\n" "$1" >&2; exit 1',
        arguments = [
            _MESSAGE.format(
                package = ctx.attr.package,
                config_settings = "\n    ".join(ctx.attr.config_settings),
                # The target platform label, i.e. the `--platforms` value.
                platform = ctx.fragments.platform.platform,
                python_version = python_version,
                flag = ctx.attr._unavailable_package_mode.label,
            ),
        ],
        mnemonic = "PyUnavailablePackage",
        progress_message = "No wheel of %s for the current configuration" % ctx.attr.package,
    )

    if BuiltinPyInfo != None:
        maybe_builtin = [BuiltinPyInfo(transitive_sources = depset([out]))]
    else:
        maybe_builtin = []
    return [
        DefaultInfo(
            files = depset([out]),
            data_runfiles = ctx.runfiles([out]),
        ),
        PyInfo(
            transitive_sources = depset([out]),
        ),
    ] + maybe_builtin

unavailable_package = rule(
    implementation = _unavailable_package_impl,
    attrs = {
        "config_settings": attr.string_list(
            doc = "The config settings that the package has a wheel for.",
        ),
        "package": attr.string(
            mandatory = True,
            doc = "The name of the package.",
        ),
        "_python_version": attr.label(
            default = "//python/config_settings:python_version_major_minor",
        ),
        "_unavailable_package_mode": attr.label(
            default = "//python/config_settings:unavailable_package_mode",
        ),
    },
    fragments = ["platform"],
    doc = """
The target that the hub aliases of a package point to if the hub is configured
for the current configuration, but the package has no wheel for it.

It provides `PyInfo`, so that it can be used in `deps`, and its only output is
created by an action that always fails with an error that explains why. The
output is in the sources of `PyInfo`, so the binaries and tests that depend on
it fail to build.
""",
)
