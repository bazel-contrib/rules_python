"""Toolchain for the unified Rust shrubbery binary."""

load("//python/private:sentinel_impl.bzl", "SentinelInfo")
load("//python/private:toolchain_types.bzl", "SHRUBBERY_TOOLCHAIN_TYPE")

def _shrubbery_toolchain_impl(ctx):
    shrubbery = ctx.attr.shrubbery
    if shrubbery != None and SentinelInfo in shrubbery:
        shrubbery = None

    return [
        platform_common.ToolchainInfo(
            shrubbery = shrubbery,
        ),
    ]

shrubbery_toolchain = rule(
    implementation = _shrubbery_toolchain_impl,
    doc = """
Provides the unified `shrubbery` ("Shell replacements for Bazel build tools in
Rust") subcommand binary.

This provides `ToolchainInfo` with the following attributes:
* `shrubbery`: {type}`Target | None`. Invoked as
  `<binary> <subcommand> [args...]`. Must provide `DefaultInfo.files_to_run`.
  If `None`, the rules fall back to their built-in Python or script
  implementations.
""",
    attrs = {
        "shrubbery": attr.label(
            # NOTE: This is an executable, but can't use `executable = True`
            # because the `//python:none` sentinel isn't executable.
            # `allow_files = True` (not `allow_single_file`) because binary
            # targets can have multiple files in `DefaultInfo.files`.
            allow_files = True,
            cfg = "exec",
            doc = """
The unified `shrubbery` binary.

To indicate no tool, specify the special target {obj}`//python:none`.
""",
        ),
    },
)

def get_shrubbery_tool(ctx, subcommand, fallback):
    """Returns how to run a rules_python build tool subcommand or its fallback.

    Prefers the `shrubbery` binary from the `shrubbery` toolchain, if one is
    resolved and provides it; otherwise, falls back to `fallback`. In both
    cases, `subcommand` is prepended to the tool's arguments.

    Args:
        ctx: The rule context. The rule must declare
            `SHRUBBERY_TOOLCHAIN_TYPE` as an optional toolchain.
        subcommand: {type}`str` Subcommand name passed as `argv[1]` when running
            either `shrubbery` or `fallback`.
        fallback: {type}`Target` Fallback tool target when no `shrubbery`
            toolchain is resolved.

    Returns:
        {type}`struct` with fields:
        * `executable`: {type}`Target` to pass to `actions_run()` or unwrap via
          `executable[DefaultInfo].files_to_run` for `ctx.actions.run()`.
        * `from_shrubbery_toolchain`: {type}`bool` True when resolved from the
          `shrubbery` toolchain.
        * `prefix_args`: {type}`list[str]` `[subcommand]`, prepended when
          invoking either `shrubbery` or its fallback tool.
        * `toolchain`: {type}`Label | None` the toolchain type to pass to
          `actions_run()` or `ctx.actions.run()` so the action runs on the exec
          platform the tool was built for. `None` when falling back to
          `fallback`.
    """
    toolchain = ctx.toolchains[SHRUBBERY_TOOLCHAIN_TYPE]
    use_shrubbery = bool(toolchain and toolchain.shrubbery)
    return struct(
        # Target to pass to `actions_run()` or unwrap via `files_to_run`.
        executable = toolchain.shrubbery if use_shrubbery else fallback,
        # True when resolved from the `shrubbery` toolchain.
        from_shrubbery_toolchain = use_shrubbery,
        # Subcommand argument prepended for `shrubbery` and fallback tools.
        prefix_args = [subcommand],
        # Toolchain type for `shrubbery`; `None` for default execution.
        toolchain = SHRUBBERY_TOOLCHAIN_TYPE if use_shrubbery else None,
    )
