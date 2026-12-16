"""Labels for the rules_cc `cc/common` bzl_library targets."""

load(":bzlmod_enabled.bzl", "BZLMOD_ENABLED")

def cc_common_deps(*names):
    """Returns the rules_cc `cc/common` targets to depend on.

    Bzlmod uses rules_cc 0.2.28 or newer, where `@rules_cc//cc/common` is
    deprecated in favor of the individual targets. WORKSPACE builds stay pinned
    at rules_cc 0.1.5, which only has the aggregate target, because rules_cc
    0.2.28 requires a newer bazel_features and calling
    compatibility_proxy_repo() in WORKSPACE (breaking existing
    py_repositories()-only setups).

    Args:
        *names: target names under `@rules_cc//cc/common`, e.g. `cc_info`.

    Returns:
        A list of labels.
    """
    if BZLMOD_ENABLED:
        return ["@rules_cc//cc/common:" + n for n in names]
    return ["@rules_cc//cc/common"]
