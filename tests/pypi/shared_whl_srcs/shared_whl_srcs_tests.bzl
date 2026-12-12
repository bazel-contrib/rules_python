""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private/pypi:shared_whl_srcs.bzl", "shared_hub_repos", "shared_whl_srcs")  # buildifier: disable=bzl-visibility

_tests = []

_URL = "https://files.pythonhosted.org/packages/foo-0.0.1-py3-none-any.whl"

def _whl(**kwargs):
    return {
        "config_load": "@pypi//:config.bzl",
        "dep_template": "@pypi//{name}:{target}",
        "filename": "foo-0.0.1-py3-none-any.whl",
        "index_url": "https://pypi.org/simple/foo",
        "integrity": "sha256-deadbeef",
        "requirement": "foo==0.0.1",
        "urls": [_URL],
    } | kwargs

def _test_shared_across_hubs(env):
    got = shared_whl_srcs(
        {
            "other_312_foo": _whl(
                config_load = "@other//:config.bzl",
                dep_template = "@other//{name}:{target}",
                group_name = "group",
                group_deps = ["foo", "bar"],
                requirement = "foo[extra]==0.0.1",
            ),
            "pypi_311_foo": _whl(),
            "pypi_312_foo": _whl(),
        },
        hub_whl_map = {},
        extra_aliases = {},
    )

    env.expect.that_dict(got.srcs).contains_exactly({
        "whl_foo_0_0_1_py3_none_any": {
            "dep_template": "",
            "filename": "foo-0.0.1-py3-none-any.whl",
            "index_url": "https://pypi.org/simple/foo",
            "integrity": "sha256-deadbeef",
            "requirement": "foo",
            "urls": [_URL],
        },
    })
    env.expect.that_dict(got.deps).contains_exactly({
        "other_312_foo": {
            "config_load": "@other//:config.bzl",
            "dep_template": "@other//{name}:{target}",
            "group_deps": ["foo", "bar"],
            "group_name": "group",
            "metadata_file": "@whl_foo_0_0_1_py3_none_any//:metadata.json",
            "requirement": "foo[extra]==0.0.1",
        },
        "pypi_311_foo": {
            "config_load": "@pypi//:config.bzl",
            "dep_template": "@pypi//{name}:{target}",
            "metadata_file": "@whl_foo_0_0_1_py3_none_any//:metadata.json",
            "requirement": "foo==0.0.1",
        },
        "pypi_312_foo": {
            "config_load": "@pypi//:config.bzl",
            "dep_template": "@pypi//{name}:{target}",
            "metadata_file": "@whl_foo_0_0_1_py3_none_any//:metadata.json",
            "requirement": "foo==0.0.1",
        },
    })
    env.expect.that_dict(got.whl_libraries).contains_exactly({})

_tests.append(_test_shared_across_hubs)

def _test_first_index_url_wins(env):
    got = shared_whl_srcs(
        {
            "mirror_312_foo": _whl(
                index_url = "${PIP_INDEX_URL}/foo",
                envsubst = ["PIP_INDEX_URL"],
            ),
            "pypi_312_foo": _whl(),
        },
        hub_whl_map = {},
        extra_aliases = {},
    )

    env.expect.that_dict(got.srcs).contains_exactly({
        "whl_foo_0_0_1_py3_none_any": {
            "dep_template": "",
            "envsubst": ["PIP_INDEX_URL"],
            "filename": "foo-0.0.1-py3-none-any.whl",
            "index_url": "${PIP_INDEX_URL}/foo",
            "integrity": "sha256-deadbeef",
            "requirement": "foo",
            "urls": [_URL],
        },
    })
    env.expect.that_collection(got.deps.keys()).contains_exactly([
        "mirror_312_foo",
        "pypi_312_foo",
    ])

_tests.append(_test_first_index_url_wins)

def _test_unique_by_url_and_integrity(env):
    got = shared_whl_srcs(
        {
            "a_312_foo": _whl(),
            "b_312_foo": _whl(integrity = "sha256-other"),
            "c_312_foo": _whl(urls = ["https://example.org/foo-0.0.1-py3-none-any.whl"]),
            # A relative URL is kept together with the unresolved index_url
            "d_312_foo": _whl(
                index_url = "${INDEX}/foo",
                urls = ["../../packages/foo-0.0.1-py3-none-any.whl"],
            ),
        },
        hub_whl_map = {},
        extra_aliases = {},
    )

    env.expect.that_dict({
        name: args["metadata_file"]
        for name, args in got.deps.items()
    }).contains_exactly({
        "a_312_foo": "@whl_foo_0_0_1_py3_none_any//:metadata.json",
        "b_312_foo": "@whl_foo_0_0_1_py3_none_any_2//:metadata.json",
        "c_312_foo": "@whl_foo_0_0_1_py3_none_any_3//:metadata.json",
        "d_312_foo": "@whl_foo_0_0_1_py3_none_any_4//:metadata.json",
    })

_tests.append(_test_unique_by_url_and_integrity)

def _test_not_shared(env):
    excluded = _whl()
    patched = _whl(whl_patches = {"//:foo.patch": "{}"})
    annotated = _whl(annotation = "@whl_mods//:foo.json")
    no_integrity = _whl(integrity = "")
    sdist = _whl(filename = "foo-0.0.1.tar.gz")
    pip = {
        "dep_template": "@pypi//{name}:{target}",
        "requirement": "foo==0.0.1",
    }
    got = shared_whl_srcs(
        {
            "annotated": annotated,
            "excluded": excluded,
            "no_integrity": no_integrity,
            "patched": patched,
            "pip": pip,
            "sdist": sdist,
        },
        hub_whl_map = {"pypi": {"Foo": {"excluded": []}}},
        extra_aliases = {"pypi": {"foo": ["bin/foo"]}},
    )

    env.expect.that_dict(got.srcs).contains_exactly({})
    env.expect.that_dict(got.deps).contains_exactly({})
    env.expect.that_dict(got.whl_libraries).contains_exactly({
        "annotated": annotated,
        "excluded": excluded,
        "no_integrity": no_integrity,
        "patched": patched,
        "pip": pip,
        "sdist": sdist,
    })

_tests.append(_test_not_shared)

def _test_different_extraction_args(env):
    other = _whl(pip_data_exclude = ["**/*.txt"])
    got = shared_whl_srcs(
        {
            "other_312_foo": other,
            "pypi_312_foo": _whl(),
        },
        hub_whl_map = {},
        extra_aliases = {},
    )

    # The wheel is extracted once for each set of extraction args.
    env.expect.that_dict({
        name: args["metadata_file"]
        for name, args in got.deps.items()
    }).contains_exactly({
        "other_312_foo": "@whl_foo_0_0_1_py3_none_any//:metadata.json",
        "pypi_312_foo": "@whl_foo_0_0_1_py3_none_any_2//:metadata.json",
    })
    env.expect.that_dict(got.whl_libraries).contains_exactly({})

_tests.append(_test_different_extraction_args)

def _test_name_collision_with_whl_library(env):
    got = shared_whl_srcs(
        {
            "pypi_312_foo": _whl(),
            "whl_foo_0_0_1_py3_none_any": _whl(annotation = "@whl_mods//:foo.json"),
        },
        hub_whl_map = {},
        extra_aliases = {},
    )

    env.expect.that_collection(got.srcs.keys()).contains_exactly([
        "whl_foo_0_0_1_py3_none_any_2",
    ])

_tests.append(_test_name_collision_with_whl_library)

def _test_name_collision_with_hub(env):
    got = shared_whl_srcs(
        {
            "whl_foo_0_0_1_py3_none_any_312_foo": _whl(),
        },
        hub_whl_map = {
            "whl_foo_0_0_1_py3_none_any": {
                "foo": {"whl_foo_0_0_1_py3_none_any_312_foo": ["cp312"]},
            },
        },
        extra_aliases = {},
    )

    env.expect.that_collection(got.srcs.keys()).contains_exactly([
        "whl_foo_0_0_1_py3_none_any_2",
    ])

_tests.append(_test_name_collision_with_hub)

def _test_stable_abi_wheels_are_shared_across_python_versions(env):
    def _abi_whl(abi):
        filename = "foo-0.0.1-cp315-{}-manylinux_2_28_x86_64.whl".format(abi)
        return _whl(
            filename = filename,
            integrity = "sha256-" + abi,
            urls = ["https://files.pythonhosted.org/packages/" + filename],
        )

    got = shared_whl_srcs(
        {
            "pypi_315_foo_abi3": _abi_whl("abi3"),
            "pypi_315_foo_abi3_abi3t": _abi_whl("abi3.abi3t"),
            "pypi_315_foo_abi3t": _abi_whl("abi3t"),
            "pypi_316_foo_abi3": _abi_whl("abi3"),
            "pypi_316_foo_abi3_abi3t": _abi_whl("abi3.abi3t"),
            "pypi_316_foo_abi3t": _abi_whl("abi3t"),
        },
        hub_whl_map = {},
        extra_aliases = {},
    )

    # Each wheel file is extracted once no matter how many Python versions
    # use it. The name has all of the compressed abi tags.
    env.expect.that_dict({
        name: args["metadata_file"]
        for name, args in got.deps.items()
    }).contains_exactly({
        "pypi_315_foo_abi3": "@whl_foo_0_0_1_cp315_abi3_manylinux_2_28_x86_64//:metadata.json",
        "pypi_315_foo_abi3_abi3t": "@whl_foo_0_0_1_cp315_abi3_abi3t_manylinux_2_28_x86_64//:metadata.json",
        "pypi_315_foo_abi3t": "@whl_foo_0_0_1_cp315_abi3t_manylinux_2_28_x86_64//:metadata.json",
        "pypi_316_foo_abi3": "@whl_foo_0_0_1_cp315_abi3_manylinux_2_28_x86_64//:metadata.json",
        "pypi_316_foo_abi3_abi3t": "@whl_foo_0_0_1_cp315_abi3_abi3t_manylinux_2_28_x86_64//:metadata.json",
        "pypi_316_foo_abi3t": "@whl_foo_0_0_1_cp315_abi3t_manylinux_2_28_x86_64//:metadata.json",
    })
    env.expect.that_collection(got.srcs.keys()).has_size(3)
    env.expect.that_dict(got.whl_libraries).contains_exactly({})

_tests.append(_test_stable_abi_wheels_are_shared_across_python_versions)

def _test_build_tag_is_in_the_name(env):
    got = shared_whl_srcs(
        {
            "pypi_312_foo_1": _whl(
                filename = "foo-0.0.1-1-py3-none-any.whl",
                integrity = "sha256-one",
            ),
            "pypi_312_foo_2": _whl(
                filename = "foo-0.0.1%2Blocal-2-py3-none-any.whl",
                integrity = "sha256-two",
            ),
        },
        hub_whl_map = {},
        extra_aliases = {},
    )

    env.expect.that_collection(got.srcs.keys()).contains_exactly([
        "whl_foo_0_0_1_1_py3_none_any",
        "whl_foo_0_0_1_2Blocal_2_py3_none_any",
    ])

_tests.append(_test_build_tag_is_in_the_name)

def _hub_whl(hub, **kwargs):
    return _whl(
        config_load = "@{}//:config.bzl".format(hub),
        dep_template = "@{}//{{name}}:{{target}}".format(hub),
        **kwargs
    )

def _hubs(**overrides):
    """Return two hubs that are equivalent unless overridden."""
    kwargs = {
        "hub_group_map": {},
        "hub_uv_locks": {
            "other": {"3.12": "@@//:uv.lock"},
            "pypi": {"3.12": "@@//:uv.lock"},
        },
        "hub_whl_map": {
            "other": {"foo": {"other_312_foo": ["cp312"]}},
            "pypi": {"foo": {"pypi_312_foo": ["cp312"]}},
        },
        "whl_libraries": {
            "other_312_foo": _hub_whl("other"),
            "pypi_312_foo": _hub_whl("pypi"),
        },
    } | overrides
    whl_libraries = kwargs.pop("whl_libraries")
    return shared_hub_repos(whl_libraries, **kwargs)

def _test_hub_repos_are_reused(env):
    got = _hubs()

    # The repositories of the first hub are used.
    env.expect.that_dict(got.whl_libraries).contains_exactly({
        "other_312_foo": _hub_whl("other"),
    })
    env.expect.that_dict(got.hub_whl_map).contains_exactly({
        "other": {"foo": {"other_312_foo": ["cp312"]}},
        "pypi": {"foo": {"other_312_foo": ["cp312"]}},
    })

_tests.append(_test_hub_repos_are_reused)

def _test_reused_group_members_are_visible(env):
    group = {"group_deps": ["foo", "bar"], "group_name": "group"}
    got = _hubs(
        hub_group_map = {
            "other": {"group": ["foo", "bar"]},
            "pypi": {"group": ["foo", "bar"]},
        },
        whl_libraries = {
            "other_312_foo": _hub_whl("other", **group),
            "pypi_312_foo": _hub_whl("pypi", **group),
        },
    )

    # The members of a group are only visible to their own hub by default.
    env.expect.that_dict(got.whl_libraries).contains_exactly({
        "other_312_foo": _hub_whl(
            "other",
            group_visibility = ["@pypi//:__subpackages__"],
            **group
        ),
    })
    env.expect.that_dict(got.hub_whl_map).contains_exactly({
        "other": {"foo": {"other_312_foo": ["cp312"]}},
        "pypi": {"foo": {"other_312_foo": ["cp312"]}},
    })

_tests.append(_test_reused_group_members_are_visible)

def _test_hub_repos_are_not_reused(env):
    whl_libraries = {
        "other_312_foo": _hub_whl("other"),
        "pypi_312_foo": _hub_whl("pypi"),
    }
    hub_whl_map = {
        "other": {"foo": {"other_312_foo": ["cp312"]}},
        "pypi": {"foo": {"pypi_312_foo": ["cp312"]}},
    }

    for case, overrides in {
        "different args": {
            "whl_libraries": whl_libraries | {
                "other_312_foo": _hub_whl("other", whl_patches = {"@//:foo.patch": "{}"}),
            },
        },
        "different config settings": {
            "hub_whl_map": hub_whl_map | {
                "other": {"foo": {"other_312_foo": ["cp312", "cp313"]}},
            },
        },
        "different groups": {
            "hub_group_map": {"other": {"group": ["foo", "bar"]}},
        },
        "different packages": {
            "hub_whl_map": hub_whl_map | {
                "other": hub_whl_map["other"] | {"bar": {"other_312_bar": ["cp312"]}},
            },
            "whl_libraries": whl_libraries | {
                "other_312_bar": _hub_whl("other", requirement = "bar==0.0.1"),
            },
        },
        "different uv.lock": {
            "hub_uv_locks": {
                "other": {"3.12": "@@//other:uv.lock"},
                "pypi": {"3.12": "@@//:uv.lock"},
            },
        },
        "no uv.lock": {
            "hub_uv_locks": {"pypi": {"3.12": "@@//:uv.lock"}},
        },
    }.items():
        got = _hubs(**overrides)
        want_whl_libraries = overrides.get("whl_libraries", whl_libraries)
        want_hub_whl_map = overrides.get("hub_whl_map", hub_whl_map)

        env.expect.where(case = case).that_dict(got.whl_libraries).contains_exactly(want_whl_libraries)
        env.expect.where(case = case).that_dict(got.hub_whl_map).contains_exactly(want_hub_whl_map)

_tests.append(_test_hub_repos_are_not_reused)

def shared_whl_srcs_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
