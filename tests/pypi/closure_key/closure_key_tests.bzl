"""Unit tests for PyPI transitive closure keys and multi-hub filtering."""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load(
    "//python/private/pypi:closure_key.bzl",
    "compute_hub_closure_keys",
    "filter_multi_hub_closures",
)  # buildifier: disable=bzl-visibility

_tests = []

def _pkg(
        whl_sha256,
        deps = [],
        extras = [],
        filename = "pkg-1.0.0-py3-none-any.whl"):
    """Build a package metadata struct for `compute_hub_closure_keys`.

    Args:
        whl_sha256: `str` wheel digest string (empty if unhashed).
        deps: `list[str]` direct dependency package names.
        extras: `list[str]` enabled extras on this package.
        filename: `str` wheel or sdist artifact filename.

    Returns:
        `struct` matching the `packages` value schema.
    """
    return struct(
        deps = deps,
        extras = extras,
        filename = filename,
        whl_sha256 = whl_sha256,
    )

def _test_shared_overlap_and_divergent_branch(env):
    ab = compute_hub_closure_keys(
        packages = {
            "a": _pkg("sha_a", deps = ["b", "conflict-x"]),
            "b": _pkg("sha_b", deps = ["leaf-same"]),
            "conflict-x": _pkg("sha_x_v1"),
            "leaf-same": _pkg("sha_leaf_same"),
        },
        python_version_tag = "312",
        freethreaded = False,
        target_platform = "cp312_linux_x86_64",
    )
    bc = compute_hub_closure_keys(
        packages = {
            "b": _pkg("sha_b", deps = ["leaf-same"]),
            "c": _pkg("sha_c", deps = ["b", "conflict-x"]),
            "conflict-x": _pkg("sha_x_v2"),
            "leaf-same": _pkg("sha_leaf_same"),
        },
        python_version_tag = "312",
        freethreaded = False,
        target_platform = "cp312_linux_x86_64",
    )

    env.expect.that_dict(ab).keys().contains_exactly(
        ["a", "b", "conflict_x", "leaf_same"],
    )
    env.expect.that_dict(bc).keys().contains_exactly(
        ["b", "c", "conflict_x", "leaf_same"],
    )

    env.expect.that_str(ab["leaf_same"].repo_name).equals(
        bc["leaf_same"].repo_name,
    )
    env.expect.that_str(ab["b"].repo_name).equals(bc["b"].repo_name)

    want_leaf_repo = "pypi_shared_312_leaf_same_" + ab["leaf_same"].closure_key
    env.expect.that_str(ab["leaf_same"].repo_name).equals(want_leaf_repo)

    want_b_repo = "pypi_shared_312_b_" + ab["b"].closure_key
    env.expect.that_str(ab["b"].repo_name).equals(want_b_repo)
    env.expect.that_dict(ab["b"].dep_map).contains_exactly({
        "leaf_same": "@{}//:{{target}}".format(want_leaf_repo),
    })
    env.expect.that_str(ab["conflict_x"].repo_name).not_equals(
        bc["conflict_x"].repo_name,
    )

    shared = filter_multi_hub_closures({"pypi_ab": [ab], "pypi_bc": [bc]})
    env.expect.that_dict(shared).contains_exactly({
        want_b_repo: True,
        want_leaf_repo: True,
    })

_tests.append(_test_shared_overlap_and_divergent_branch)

def _test_transitive_divergence_changes_ancestor_key(env):
    hub_v1 = compute_hub_closure_keys(
        packages = {
            "leaf": _pkg("sha_leaf_v1"),
            "mid": _pkg("sha_mid", deps = ["leaf"]),
            "top": _pkg("sha_top", deps = ["mid"]),
        },
        python_version_tag = "312",
        freethreaded = False,
        target_platform = "cp312_linux_x86_64",
    )
    hub_v2 = compute_hub_closure_keys(
        packages = {
            "leaf": _pkg("sha_leaf_v2"),
            "mid": _pkg("sha_mid", deps = ["leaf"]),
            "top": _pkg("sha_top", deps = ["mid"]),
        },
        python_version_tag = "312",
        freethreaded = False,
        target_platform = "cp312_linux_x86_64",
    )

    for pkg_name in ["leaf", "mid", "top"]:
        env.expect.where(pkg = pkg_name).that_str(
            hub_v1[pkg_name].repo_name,
        ).not_equals(hub_v2[pkg_name].repo_name)

_tests.append(_test_transitive_divergence_changes_ancestor_key)

def _test_python_minor_versions_never_share(env):
    packages = {"pure-pkg": _pkg("sha_pure")}
    py311 = compute_hub_closure_keys(
        packages = packages,
        python_version_tag = "311",
        freethreaded = False,
        target_platform = "linux_x86_64",
    )
    py312 = compute_hub_closure_keys(
        packages = packages,
        python_version_tag = "312",
        freethreaded = False,
        target_platform = "linux_x86_64",
    )

    env.expect.that_str(py311["pure_pkg"].closure_key).not_equals(
        py312["pure_pkg"].closure_key,
    )
    env.expect.that_str(py311["pure_pkg"].repo_name).equals(
        "pypi_shared_311_pure_pkg_" + py311["pure_pkg"].closure_key,
    )
    env.expect.that_str(py312["pure_pkg"].repo_name).equals(
        "pypi_shared_312_pure_pkg_" + py312["pure_pkg"].closure_key,
    )

_tests.append(_test_python_minor_versions_never_share)

def _test_freethreaded_and_platform_slices_never_share(env):
    packages = {"pkg": _pkg("sha_pkg")}
    slices = [
        ("linux_gil", False, "cp312_linux_x86_64"),
        ("linux_ft", True, "cp312_linux_x86_64"),
        ("musl_gil", False, "cp312_linux_x86_64_musl"),
        ("osx_gil", False, "cp312_osx_aarch64"),
    ]
    seen_keys = {}
    for label, freethreaded, platform in slices:
        got = compute_hub_closure_keys(
            packages = packages,
            python_version_tag = "312",
            freethreaded = freethreaded,
            target_platform = platform,
        )
        key = got["pkg"].closure_key
        env.expect.where(slice = label).that_bool(key in seen_keys).equals(
            False,
        )
        seen_keys[key] = label

_tests.append(_test_freethreaded_and_platform_slices_never_share)

def _test_extras_order_insensitive_and_distinct_from_no_extras(env):
    with_extras_a = compute_hub_closure_keys(
        packages = {"requests": _pkg("sha_req", extras = ["socks", "Sec-Ext"])},
        python_version_tag = "312",
        freethreaded = False,
        target_platform = "cp312_linux_x86_64",
    )
    with_extras_b = compute_hub_closure_keys(
        packages = {"requests": _pkg("sha_req", extras = ["sec_ext", "SOCKS"])},
        python_version_tag = "312",
        freethreaded = False,
        target_platform = "cp312_linux_x86_64",
    )
    without_extras = compute_hub_closure_keys(
        packages = {"requests": _pkg("sha_req", extras = [])},
        python_version_tag = "312",
        freethreaded = False,
        target_platform = "cp312_linux_x86_64",
    )

    env.expect.that_str(with_extras_a["requests"].closure_key).equals(
        with_extras_b["requests"].closure_key,
    )
    env.expect.that_str(with_extras_a["requests"].closure_key).not_equals(
        without_extras["requests"].closure_key,
    )

_tests.append(_test_extras_order_insensitive_and_distinct_from_no_extras)

def _test_taint_propagates_from_sdist_unhashed_mods_overrides_missing_and_cycles(
        env):
    got = compute_hub_closure_keys(
        packages = {
            "clean-leaf": _pkg("sha_clean_leaf"),
            "missing-dep": _pkg("sha_m", deps = ["nonexistent", "clean-leaf"]),
            "mod-pkg": _pkg("sha_mod"),
            "override-pkg": _pkg("sha_override"),
            "parent-cycle": _pkg("sha_pc", deps = ["t1", "clean-leaf"]),
            "parent-mod": _pkg("sha_pm", deps = ["mod-pkg", "clean-leaf"]),
            "parent-override": _pkg("sha_po", deps = ["override-pkg"]),
            "parent-sdist": _pkg("sha_ps", deps = ["sdist-pkg", "clean-leaf"]),
            "parent-unhashed": _pkg("sha_pu", deps = ["unhashed-pkg"]),
            "sdist-pkg": _pkg("sha_sdist", filename = "sdist_pkg-1.0.0.tar.gz"),
            "self-pkg": _pkg("sha_self", deps = ["Self_Pkg", "clean-leaf"]),
            "t1": _pkg("sha_t1", deps = ["t2"]),
            "t2": _pkg("sha_t2", deps = ["t3", "clean-leaf"]),
            "t3": _pkg("sha_t3", deps = ["t1"]),
            "unhashed-pkg": _pkg(""),
        },
        python_version_tag = "312",
        freethreaded = False,
        target_platform = "cp312_linux_x86_64",
        whl_modifications = {"Mod-Pkg": {"additive_build_content": "# custom"}},
        whl_overrides = {"Override-Pkg": ["//patches:override.patch"]},
    )

    env.expect.that_dict(got).keys().contains_exactly(
        ["clean_leaf", "self_pkg"],
    )
    env.expect.that_dict(got["self_pkg"].dep_map).contains_exactly({
        "clean_leaf": "@{}//:{{target}}".format(got["clean_leaf"].repo_name),
    })

_tests.append(
    _test_taint_propagates_from_sdist_unhashed_mods_overrides_missing_and_cycles,
)

def _test_single_hub_filtered_out_even_with_duplicate_slices(env):
    closures = compute_hub_closure_keys(
        packages = {
            "b": _pkg("sha_b", deps = ["leaf-same"]),
            "leaf-same": _pkg("sha_leaf_same"),
        },
        python_version_tag = "312",
        freethreaded = False,
        target_platform = "cp312_linux_x86_64",
    )
    env.expect.that_dict(
        filter_multi_hub_closures({"only_hub": [closures, closures]}),
    ).contains_exactly({})

_tests.append(_test_single_hub_filtered_out_even_with_duplicate_slices)

def closure_key_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite.
    """
    test_suite(name = name, basic_tests = _tests)
