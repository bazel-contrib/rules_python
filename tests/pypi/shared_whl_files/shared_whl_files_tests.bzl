""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private/pypi:shared_whl_files.bzl", "shared_whl_files")  # buildifier: disable=bzl-visibility

_tests = []

_FILES_REPO = "whl_foo_py3_none_any_deadbeef__shared"
_FILES_REPO_2 = _FILES_REPO + "_2"

def _whl(hub = "a", **kwargs):
    return {
        "config_load": "@{}//:config.bzl".format(hub),
        "dep_template": "@{}//{{name}}:{{target}}".format(hub),
        "filename": "foo-0.0.1-py3-none-any.whl",
        "index_url": "https://pypi.org/simple/foo",
        "integrity": "sha256-deadbeef",
        "requirement": "foo==0.0.1",
        "urls": ["https://example.org/foo-0.0.1-py3-none-any.whl"],
    } | kwargs

def _files(**kwargs):
    return {
        "dep_template": "",
        "filename": "foo-0.0.1-py3-none-any.whl",
        "index_url": "https://pypi.org/simple/foo",
        "integrity": "sha256-deadbeef",
        "urls": ["https://example.org/foo-0.0.1-py3-none-any.whl"],
    } | kwargs

def _deps(hub, files_repo = _FILES_REPO, **kwargs):
    return {
        "config_load": "@{}//:config.bzl".format(hub),
        "dep_template": "@{}//{{name}}:{{target}}".format(hub),
        "metadata_file": "@{}//:metadata.json".format(files_repo),
        "package_metadata_target": "@{}//:package_metadata".format(files_repo),
        "requirement": "foo==0.0.1",
    } | kwargs

def _shared(whl_libraries, hub_whl_map = {}, extra_aliases = {}):
    return shared_whl_files(
        whl_libraries,
        hub_whl_map = hub_whl_map,
        extra_aliases = extra_aliases,
    )

def _test_shared_by_hubs(env):
    """The args of the dependencies stay with the hub."""
    group = {"group_deps": ["foo", "bar"], "group_name": "group"}
    got = _shared({
        "a__313__foo_py3_none_any_deadbeef": _whl(
            requirement = "foo[extra]==0.0.1",
        ),
        "a__foo_py3_none_any_deadbeef": _whl(),
        "b__foo_py3_none_any_deadbeef": _whl("b", **group),
    })

    env.expect.that_dict(got.whl_libraries).contains_exactly({
        _FILES_REPO: _files(),
    })
    env.expect.that_dict(got.whl_deps_repos).contains_exactly({
        "a__313__foo_py3_none_any_deadbeef": _deps(
            "a",
            requirement = "foo[extra]==0.0.1",
        ),
        "a__foo_py3_none_any_deadbeef": _deps("a"),
        "b__foo_py3_none_any_deadbeef": _deps("b", **group),
    })

_tests.append(_test_shared_by_hubs)

def _test_shared_by_python_versions(env):
    got = _shared({
        "a__312__foo_py3_none_any_deadbeef": _whl(),
        "a__313__foo_py3_none_any_deadbeef": _whl(
            requirement = "foo[extra]==0.0.1",
        ),
    })
    env.expect.that_dict(got.whl_libraries).contains_exactly({
        _FILES_REPO: _files(),
    })

_tests.append(_test_shared_by_python_versions)

def _test_shared_with_platforms_in_name(env):
    """A hub that has more versions of a package adds the platforms."""
    got = _shared({
        "a__foo_py3_none_any_deadbeef_linux_x86_64": _whl(),
        "b__foo_py3_none_any_deadbeef": _whl("b"),
    })
    env.expect.that_dict(got.whl_libraries).contains_exactly({
        _FILES_REPO: _files(),
    })
    env.expect.that_dict(got.whl_deps_repos).contains_exactly({
        "a__foo_py3_none_any_deadbeef_linux_x86_64": _deps("a"),
        "b__foo_py3_none_any_deadbeef": _deps("b"),
    })

_tests.append(_test_shared_with_platforms_in_name)

def _test_same_name_other_wheel(env):
    """The name only has a part of the digest."""
    other = {"urls": ["https://example.com/foo-0.0.1-py3-none-any.whl"]}
    got = _shared({
        "a__foo_py3_none_any_deadbeef": _whl(),
        "b__foo_py3_none_any_deadbeef": _whl("b"),
        "c__foo_py3_none_any_deadbeef": _whl("c", **other),
        "d__foo_py3_none_any_deadbeef": _whl("d", **other),
    })
    env.expect.that_dict(got.whl_libraries).contains_exactly({
        _FILES_REPO: _files(),
        _FILES_REPO_2: _files(**other),
    })

_tests.append(_test_same_name_other_wheel)

def _test_used_once(env):
    """A split would only add a repo and a layer of targets."""
    whl_libraries = {
        "a__bar_py3_none_any_deadbeef": _whl(
            filename = "bar-0.0.1-py3-none-any.whl",
        ),
        "a__foo_py3_none_any_deadbeef": _whl(),
    }
    got = _shared(whl_libraries)
    env.expect.that_dict(got.whl_libraries).contains_exactly(whl_libraries)
    env.expect.that_dict(got.whl_deps_repos).contains_exactly({})

_tests.append(_test_used_once)

def _test_other_file_args(env):
    """Only the repos with the same args for the files share them."""
    exclude = {"pip_data_exclude": ["**/*.txt"]}
    once = _whl("e", pip_data_exclude = ["**/*.md"])
    got = _shared({
        "a__foo_py3_none_any_deadbeef": _whl(),
        "b__foo_py3_none_any_deadbeef": _whl("b", **exclude),
        "c__foo_py3_none_any_deadbeef": _whl("c"),
        "d__foo_py3_none_any_deadbeef": _whl("d", **exclude),
        "e__foo_py3_none_any_deadbeef": once,
    })
    env.expect.that_dict(got.whl_libraries).contains_exactly({
        "e__foo_py3_none_any_deadbeef": once,
        _FILES_REPO: _files(),
        _FILES_REPO_2: _files(**exclude),
    })
    env.expect.that_dict(got.whl_deps_repos).contains_exactly({
        "a__foo_py3_none_any_deadbeef": _deps("a"),
        "b__foo_py3_none_any_deadbeef": _deps("b", _FILES_REPO_2),
        "c__foo_py3_none_any_deadbeef": _deps("c"),
        "d__foo_py3_none_any_deadbeef": _deps("d", _FILES_REPO_2),
    })

_tests.append(_test_other_file_args)

def _test_patched(env):
    """The hubs that patch a wheel in the same way share it."""
    patches = {"whl_patches": {"//:foo.patch": "{}"}}
    got = _shared({
        "a__foo_py3_none_any_deadbeef": _whl(**patches),
        "b__foo_py3_none_any_deadbeef": _whl("b", **patches),
    })
    env.expect.that_dict(got.whl_libraries).contains_exactly({
        _FILES_REPO: _files(**patches),
    })

_tests.append(_test_patched)

def _test_not_shareable(env):
    for name, args in {
        "annotation": {"annotation": "@mods//:foo.json"},
        "interpreter": {"python_interpreter_target": "@python//:python"},
        "no_urls": {"urls": []},
        "sdist": {"filename": "foo-0.0.1.tar.gz"},
    }.items():
        whl_libraries = {
            "a__foo_py3_none_any_deadbeef": _whl(**args),
            "b__foo_py3_none_any_deadbeef": _whl("b", **args),
        }
        got = _shared(whl_libraries)
        expect = env.expect.where(case = name)
        expect.that_dict(got.whl_libraries).contains_exactly(whl_libraries)
        expect.that_dict(got.whl_deps_repos).contains_exactly({})

_tests.append(_test_not_shareable)

def _test_extra_hub_aliases(env):
    """The deps repos do not have the targets of the extra aliases."""
    whl_libraries = {
        "a__foo_py3_none_any_deadbeef": _whl(),
        "b__foo_py3_none_any_deadbeef": _whl("b"),
    }
    got = _shared(
        whl_libraries,
        hub_whl_map = {
            "a": {"foo": {"a__foo_py3_none_any_deadbeef": []}},
            "b": {"foo": {"b__foo_py3_none_any_deadbeef": []}},
        },
        extra_aliases = {"a": {"foo": ["my_target"]}},
    )
    env.expect.that_dict(got.whl_libraries).contains_exactly(whl_libraries)
    env.expect.that_dict(got.whl_deps_repos).contains_exactly({})

_tests.append(_test_extra_hub_aliases)

def shared_whl_files_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
