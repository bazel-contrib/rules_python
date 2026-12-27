"""Optional Python C headers target for build actions that don't require py_cc_toolchain."""

load("//python/private:toolchain_types.bzl", "PY_CC_TOOLCHAIN_TYPE")

def _optional_py_cc_headers_impl(ctx):
    tc = ctx.toolchains[PY_CC_TOOLCHAIN_TYPE]
    if not tc:
        return []
    return [tc.py_cc_toolchain.headers.providers_map["CcInfo"]]

optional_py_cc_headers = rule(
    implementation = _optional_py_cc_headers_impl,
    toolchains = [
        config_common.toolchain_type(PY_CC_TOOLCHAIN_TYPE, mandatory = False),
    ],
    doc = """
Forwards `CcInfo` from `//python/cc:toolchain_type` when that toolchain is
registered, and succeeds with no `CcInfo` otherwise.
""",
)
