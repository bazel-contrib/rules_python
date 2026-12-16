""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private/pypi:shared_whl_srcs.bzl", "shared_whl_srcs")  # buildifier: disable=bzl-visibility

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

def _shared(whl_libraries, hub_whl_map = {}):
    return shared_whl_srcs(
        whl_libraries,
        hub_whl_map = hub_whl_map,
        extra_aliases = {},
    )

def _metadata_files(deps):
    """Return the metadata file of the extracted wheel of each deps repo."""
    return {name: args["metadata_file"] for name, args in deps.items()}

def _test_shared_across_hubs(env):
    got = _shared({
        # The download args of the first registration are used.
        "mirror_312_foo": _whl(index_url = "https://mirror.example/foo"),
        "other_312_foo": _whl(
            config_load = "@other//:config.bzl",
            dep_template = "@other//{name}:{target}",
            group_name = "group",
            group_deps = ["foo", "bar"],
            requirement = "Foo[extra]==0.0.1",
        ),
        "pypi_311_foo": _whl(),
        "pypi_312_foo": _whl(),
    })

    env.expect.that_dict(got.srcs).contains_exactly({
        "whl_foo_0_0_1_py3_none_any": {
            "dep_template": "",
            "filename": "foo-0.0.1-py3-none-any.whl",
            "index_url": "https://mirror.example/foo",
            "integrity": "sha256-deadbeef",
            "requirement": "foo",
            "urls": [_URL],
        },
    })
    env.expect.that_dict(got.deps).contains_exactly({
        "mirror_312_foo": {
            "config_load": "@pypi//:config.bzl",
            "dep_template": "@pypi//{name}:{target}",
            "metadata_file": "@whl_foo_0_0_1_py3_none_any//:metadata.json",
            "requirement": "foo==0.0.1",
        },
        "other_312_foo": {
            "config_load": "@other//:config.bzl",
            "dep_template": "@other//{name}:{target}",
            "group_deps": ["foo", "bar"],
            "group_name": "group",
            "metadata_file": "@whl_foo_0_0_1_py3_none_any//:metadata.json",
            "requirement": "Foo[extra]==0.0.1",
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

def _test_unique_by_integrity(env):
    got = _shared({
        "a_312_foo": _whl(),
        "b_312_foo": _whl(integrity = "sha256-other"),
        # The integrity identifies the file, so the URLs of the first
        # registration are used for the same file from another index.
        "c_312_foo": _whl(
            urls = ["https://example.org/foo-0.0.1-py3-none-any.whl"],
        ),
        "d_312_foo": _whl(
            index_url = "${INDEX}/foo",
            urls = ["../../packages/foo-0.0.1-py3-none-any.whl"],
        ),
    })

    env.expect.that_dict(_metadata_files(got.deps)).contains_exactly({
        "a_312_foo": "@whl_foo_0_0_1_py3_none_any//:metadata.json",
        "b_312_foo": "@whl_foo_0_0_1_py3_none_any_2//:metadata.json",
        "c_312_foo": "@whl_foo_0_0_1_py3_none_any//:metadata.json",
        "d_312_foo": "@whl_foo_0_0_1_py3_none_any//:metadata.json",
    })
    env.expect.that_collection(
        got.srcs["whl_foo_0_0_1_py3_none_any"]["urls"],
    ).contains_exactly([_URL])

_tests.append(_test_unique_by_integrity)

def _test_unique_by_auth(env):
    # The wheel is downloaded with the auth args of the repo that extracts
    # it, so the wheels with different auth args are not shared.
    got = _shared({
        "a_312_foo": _whl(),
        "b_312_foo": _whl(netrc = "/home/user/.netrc"),
        "c_312_foo": _whl(auth_patterns = {"example.org": "Bearer <password>"}),
        "d_312_foo": _whl(envsubst = ["PIP_INDEX_URL"]),
    })

    env.expect.that_dict(_metadata_files(got.deps)).contains_exactly({
        "a_312_foo": "@whl_foo_0_0_1_py3_none_any//:metadata.json",
        "b_312_foo": "@whl_foo_0_0_1_py3_none_any_2//:metadata.json",
        "c_312_foo": "@whl_foo_0_0_1_py3_none_any_3//:metadata.json",
        "d_312_foo": "@whl_foo_0_0_1_py3_none_any_4//:metadata.json",
    })

_tests.append(_test_unique_by_auth)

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
    got = _shared({
        "other_312_foo": _whl(pip_data_exclude = ["**/*.txt"]),
        "pypi_312_foo": _whl(),
    })

    # The wheel is extracted once for each set of extraction args.
    env.expect.that_dict(_metadata_files(got.deps)).contains_exactly({
        "other_312_foo": "@whl_foo_0_0_1_py3_none_any//:metadata.json",
        "pypi_312_foo": "@whl_foo_0_0_1_py3_none_any_2//:metadata.json",
    })
    env.expect.that_dict(got.whl_libraries).contains_exactly({})

_tests.append(_test_different_extraction_args)

def _test_srcs_name(env):
    name = "whl_foo_0_0_1_py3_none_any"
    for case, whl_libraries, hub_whl_map, want in [
        (
            "collision with a whl_library",
            {
                "pypi_312_foo": _whl(),
                name: _whl(annotation = "@whl_mods//:foo.json"),
            },
            {},
            [name + "_2"],
        ),
        (
            "collision with a hub",
            {name + "_312_foo": _whl()},
            {name: {"foo": {name + "_312_foo": ["cp312"]}}},
            [name + "_2"],
        ),
        (
            "build tag and escaped version",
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
            {},
            [
                "whl_foo_0_0_1_1_py3_none_any",
                "whl_foo_0_0_1_2Blocal_2_py3_none_any",
            ],
        ),
    ]:
        got = _shared(whl_libraries, hub_whl_map)
        env.expect.where(case = case).that_collection(
            got.srcs.keys(),
        ).contains_exactly(want)

_tests.append(_test_srcs_name)

def _test_stable_abi_wheels_are_shared_across_python_versions(env):
    def _abi_whl(abi):
        filename = "foo-0.0.1-cp315-{}-manylinux_2_28_x86_64.whl".format(abi)
        return _whl(
            filename = filename,
            integrity = "sha256-" + abi,
            urls = ["https://files.pythonhosted.org/packages/" + filename],
        )

    got = _shared({
        "pypi_315_foo_abi3": _abi_whl("abi3"),
        "pypi_315_foo_abi3_abi3t": _abi_whl("abi3.abi3t"),
        "pypi_315_foo_abi3t": _abi_whl("abi3t"),
        "pypi_316_foo_abi3": _abi_whl("abi3"),
        "pypi_316_foo_abi3_abi3t": _abi_whl("abi3.abi3t"),
        "pypi_316_foo_abi3t": _abi_whl("abi3t"),
    })

    # Each wheel file is extracted once no matter how many Python versions
    # use it. The name has all of the compressed abi tags.
    abi3 = "@whl_foo_0_0_1_cp315_abi3_manylinux_2_28_x86_64//:metadata.json"
    abi3_abi3t = (
        "@whl_foo_0_0_1_cp315_abi3_abi3t_manylinux_2_28_x86_64" +
        "//:metadata.json"
    )
    abi3t = "@whl_foo_0_0_1_cp315_abi3t_manylinux_2_28_x86_64//:metadata.json"
    env.expect.that_dict(_metadata_files(got.deps)).contains_exactly({
        "pypi_315_foo_abi3": abi3,
        "pypi_315_foo_abi3_abi3t": abi3_abi3t,
        "pypi_315_foo_abi3t": abi3t,
        "pypi_316_foo_abi3": abi3,
        "pypi_316_foo_abi3_abi3t": abi3_abi3t,
        "pypi_316_foo_abi3t": abi3t,
    })
    env.expect.that_collection(got.srcs.keys()).has_size(3)
    env.expect.that_dict(got.whl_libraries).contains_exactly({})

_tests.append(_test_stable_abi_wheels_are_shared_across_python_versions)

def shared_whl_srcs_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
