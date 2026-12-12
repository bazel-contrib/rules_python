"""Rule and transition to reset the PyPI venv flag on shared wheel spokes."""

load("//python/private:common_labels.bzl", "labels")
load(
    "//python/private:py_cc_link_params_info.bzl",
    "PyCcLinkParamsInfo",
)
load("//python/private:py_info.bzl", "PyInfo")
load("//python/private:py_wheel.bzl", "PyWheelInfo")
load("//python/private:reexports.bzl", "BuiltinPyInfo")

_FORWARDED_PROVIDERS = (
    PyInfo,
    PyWheelInfo,
    PyCcLinkParamsInfo,
    InstrumentedFilesInfo,
    OutputGroupInfo,
) + (
    (BuiltinPyInfo,) if BuiltinPyInfo != None and BuiltinPyInfo != PyInfo else ()
)

def _reset_venv_transition_impl(_settings, _attr):
    """Reset only the `--venv` build setting to `""` on shared wheel spokes.

    Python version, free-threaded ABI, libc, and platform flags are intentionally
    left untouched because those dimensions are already encoded in `ClosureKey`.

    Args:
        _settings: unused incoming build settings dict.
        _attr: unused rule attributes struct.

    Returns:
        `dict[str, str]` transition output setting `labels.VENV` to `""`.
    """
    return {labels.VENV: ""}

_reset_venv_transition = transition(
    implementation = _reset_venv_transition_impl,
    inputs = [],
    outputs = [labels.VENV],
)

def _shared_spoke_alias_impl(ctx):
    """Forward providers from the venv-reset shared wheel spoke verbatim.

    Depset fields on `DefaultInfo`, `PyInfo`, and `OutputGroupInfo` are passed
    through directly without `.to_list()` flattening.

    Args:
        ctx: rule analysis context.

    Returns:
        `list[Provider]` providers forwarded from `ctx.attr.dep`.
    """

    # Outgoing Starlark transitions expose single-label attributes as a 1-item list.
    dep = ctx.attr.dep[0]
    default_info = dep[DefaultInfo]
    providers = [
        DefaultInfo(
            files = default_info.files,
            default_runfiles = default_info.default_runfiles,
            data_runfiles = default_info.data_runfiles,
        ),
    ]
    for provider_type in _FORWARDED_PROVIDERS:
        if provider_type in dep:
            providers.append(dep[provider_type])
    return providers

shared_spoke_alias = rule(
    doc = """
Forwards a self-contained shared wheel spoke target after resetting `--venv` to
`""`, collapsing duplicate `ConfiguredTarget`s across multi-hub `--venv`
transitions.
""",
    implementation = _shared_spoke_alias_impl,
    attrs = {
        "dep": attr.label(
            doc = "Target in the shared wheel spoke repository to forward.",
            mandatory = True,
            cfg = _reset_venv_transition,
        ),
        # Required to opt-in to the transition feature.
        "_allowlist_function_transition": attr.label(
            default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
        ),
    },
)
