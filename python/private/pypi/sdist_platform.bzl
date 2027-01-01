"""The OS and CPU of a configuration, for building wheels from sdists."""

load("//python/private:common_labels.bzl", "labels")

SdistPlatformInfo = provider(
    doc = "The OS and CPU of the platform that a target is configured for.",
    fields = {
        "cpu": """
:type: str

The CPU name that `sdist_wheel_builder.py` uses, or `""` if it is unknown.
""",
        "os": """
:type: str

The OS name that `sdist_wheel_builder.py` uses, or `""` if it is unknown.
""",
    },
)

_PLATFORM_CONSTRAINTS = {
    # keep-sorted start
    Label("@platforms//cpu:aarch32"): "cpu=arm",
    Label("@platforms//cpu:aarch64"): "cpu=aarch64",
    Label("@platforms//cpu:arm64e"): "cpu=aarch64",
    Label("@platforms//cpu:armv7"): "cpu=arm",
    Label("@platforms//cpu:i386"): "cpu=x86_32",
    # python/versions.bzl maps ppc64le-unknown-linux-gnu to @platforms//cpu:ppc,
    # so normalize both ppc and ppc64le to "ppc" to match _detect_host_cpu().
    Label("@platforms//cpu:ppc"): "cpu=ppc",
    Label("@platforms//cpu:ppc64le"): "cpu=ppc",
    Label("@platforms//cpu:riscv64"): "cpu=riscv64",
    Label("@platforms//cpu:s390x"): "cpu=s390x",
    Label("@platforms//cpu:x86_32"): "cpu=x86_32",
    Label("@platforms//cpu:x86_64"): "cpu=x86_64",
    Label("@platforms//os:linux"): "os=linux",
    Label(labels.PLATFORMS_OS_MACOS): "os=macos",
    Label(labels.PLATFORMS_OS_WINDOWS): "os=windows",
    # keep-sorted end
}

def _sdist_platform_impl(ctx):
    values = {"cpu": "", "os": ""}
    for constraint, spec in ctx.attr._constraints.items():
        constraint_value = constraint[platform_common.ConstraintValueInfo]
        if ctx.target_platform_has_constraint(constraint_value):
            kind, _, value = spec.partition("=")
            values[kind] = value
    return [SdistPlatformInfo(**values)]

sdist_platform = rule(
    implementation = _sdist_platform_impl,
    attrs = {
        "_constraints": attr.label_keyed_string_dict(
            default = _PLATFORM_CONSTRAINTS,
        ),
    },
    doc = """
Provides the OS and CPU of the platform that it is configured for. A
dependency with `cfg = "exec"` provides those of the execution platform.
""",
    provides = [SdistPlatformInfo],
)
