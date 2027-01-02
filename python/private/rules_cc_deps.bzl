"""Labels for rules_cc `bzl_library` targets."""

load(":bzlmod_enabled.bzl", "BZLMOD_ENABLED")

def cc_action_names_deps():
    """Returns the rules_cc `action_names` target to depend on.

    Bzlmod uses rules_cc 0.2.28 or newer, where
    `@rules_cc//cc:action_names_bzl` is deprecated in favor of
    `@rules_cc//cc:action_names`. WORKSPACE builds stay pinned at
    rules_cc 0.1.5, which only has `action_names_bzl`.

    Returns:
        A list of labels.
    """
    if BZLMOD_ENABLED:
        return ["@rules_cc//cc:action_names"]
    return ["@rules_cc//cc:action_names_bzl"]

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

def cc_core_rules_deps(*names):
    """Returns the rules_cc `cc` core rule targets to depend on.

    Bzlmod uses rules_cc 0.2.28 or newer, where `@rules_cc//cc:core_rules` is
    deprecated in favor of the individual targets. WORKSPACE builds stay pinned
    at rules_cc 0.1.5, which only has the aggregate target.

    Args:
        *names: target names under `@rules_cc//cc`, e.g. `cc_library`.

    Returns:
        A list of labels.
    """
    if BZLMOD_ENABLED:
        return ["@rules_cc//cc:" + n for n in names]
    return ["@rules_cc//cc:core_rules"]

def cc_find_cc_toolchain_deps():
    """Returns the rules_cc `find_cc_toolchain` target to depend on.

    Bzlmod uses rules_cc 0.2.28 or newer, where
    `@rules_cc//cc:find_cc_toolchain_bzl` is deprecated in favor of
    `@rules_cc//cc:find_cc_toolchain`. WORKSPACE builds stay pinned at
    rules_cc 0.1.5, which only has `find_cc_toolchain_bzl`.

    Returns:
        A list of labels.
    """
    if BZLMOD_ENABLED:
        return ["@rules_cc//cc:find_cc_toolchain"]
    return ["@rules_cc//cc:find_cc_toolchain_bzl"]
