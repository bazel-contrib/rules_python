"""Tests for parsing the `pip.override` tags."""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private/pypi:whl_overrides.bzl", "encode_whl_patches", "parse_whl_overrides", "unmatched_whl_overrides", "whl_overrides_for_hub")  # buildifier: disable=bzl-visibility

_tests = []

def _override(*, file = "", package = "", hub_name = "", patches = [], patch_strip = 0):
    return struct(
        file = file,
        hub_name = hub_name,
        package = package,
        patch_strip = patch_strip,
        patches = patches,
    )

def _mod(*overrides, is_root = True):
    return struct(
        name = "root" if is_root else "dep",
        is_root = is_root,
        tags = struct(override = list(overrides)),
    )

def _logger(messages):
    return struct(info = lambda message: messages.append(message()))

def _parse(*modules, infos = None):
    failures = []
    got = parse_whl_overrides(
        list(modules),
        logger = _logger(infos if infos != None else []),
        _fail = failures.append,
    )
    return got, failures

def _hub(packages, *, files = {}, declared_name = "", is_partial = False):
    return struct(
        declared_name = declared_name,
        files = files,
        is_partial = is_partial,
        packages = packages,
    )

def _unmatched(overrides, hubs, infos = None):
    return unmatched_whl_overrides(
        overrides,
        hubs,
        logger = _logger(infos if infos != None else []),
    )

def _encode(overrides):
    """Make the result comparable."""
    ret = {}
    for whl, patches in overrides.items():
        ret[whl] = {
            patch: json.decode(args)
            for patch, args in encode_whl_patches(patches).items()
        }
    return ret

def _test_file_and_package(env):
    infos = []
    got, failures = _parse(
        _mod(
            _override(file = "foo-1.0-py3-none-any.whl", patches = ["//:file.patch"], patch_strip = 1),
            _override(package = "Foo", patches = ["//:all.patch"]),
            _override(package = "foo==2.0", hub_name = "pypi", patches = ["//:all.patch", "//:v2.patch"]),
            _override(package = "bar", hub_name = "other", patches = ["//:bar.patch"]),
        ),
        # Overrides from other modules are ignored
        _mod(_override(package = "baz", patches = ["//:baz.patch"]), is_root = False),
        infos = infos,
    )
    env.expect.that_collection(failures).contains_exactly([])
    env.expect.that_collection(infos).contains_exactly([
        "Ignoring pip.override(package = 'baz') of the non-root module 'dep'",
    ])

    env.expect.that_dict(_encode(whl_overrides_for_hub(got, ["pypi"]))).contains_exactly({
        "foo": {
            "//:all.patch": {"patch_strip": 0, "versions": ["*", "2.0"]},
            "//:file.patch": {"patch_strip": 1, "whls": ["foo-1.0-py3-none-any.whl"]},
            "//:v2.patch": {"patch_strip": 0, "versions": ["2.0"]},
        },
    })
    env.expect.that_dict(_encode(whl_overrides_for_hub(got, ["other"]))).contains_exactly({
        "bar": {
            "//:bar.patch": {"patch_strip": 0, "versions": ["*"]},
        },
        "foo": {
            "//:all.patch": {"patch_strip": 0, "versions": ["*"]},
            "//:file.patch": {"patch_strip": 1, "whls": ["foo-1.0-py3-none-any.whl"]},
        },
    })

    env.expect.that_collection(_unmatched(got, {
        "other": _hub({"bar": ["1.0"]}),
        "pypi": _hub({"foo": ["2.0.0"]}, files = {"foo": ["foo-1.0-py3-none-any.whl"]}),
    })).contains_exactly([])
    env.expect.that_collection(_unmatched(got, {
        "other": _hub({"foo": ["1.0"]}, files = {"foo": ["foo-1.0-py3-none-any.whl"]}),
    })).contains_exactly([
        "pip.override(package = 'bar') does not match any package in hub 'other'; remove the override or update the package name",
        "pip.override(hub_name = 'pypi') refers to a hub that does not exist",
    ])

_tests.append(_test_file_and_package)

def _test_unmatched(env):
    got, failures = _parse(_mod(
        _override(package = "foo@1.2", patches = ["//:a.patch"]),
        _override(package = "bar@1!2.0", hub_name = "pypi", patches = ["//:b.patch"]),
    ))
    env.expect.that_collection(failures).contains_exactly([])

    # The package can be in any of the hubs that the override applies to.
    env.expect.that_collection(_unmatched(got, {
        "a_pypi": _hub({"foo": ["1.2.0+cpu"]}, declared_name = "pypi"),
        "b_pypi": _hub({"bar": ["1!2"]}, declared_name = "pypi"),
    })).contains_exactly([])

    env.expect.that_collection(_unmatched(got, {
        "pypi": _hub({"bar": ["2.0", "2.1"], "foo": ["1.3"]}),
    })).contains_exactly([
        "pip.override(package = 'foo@1.2') does not match any version of the package; remove the override or update the version, got: 1.3",
        "pip.override(package = 'bar@1!2.0') does not match any version of the package in hub 'pypi'; remove the override or update the version, got: 2.0, 2.1",
    ]).in_order()

    # A version that is not known may match.
    env.expect.that_collection(_unmatched(got, {
        "pypi": _hub({"bar": ["", "2.0"], "foo": [""]}),
    })).contains_exactly([])

    # The skipped part of a hub may have the package.
    infos = []
    env.expect.that_collection(_unmatched(got, {
        "pypi": _hub({}, is_partial = True),
    }, infos)).contains_exactly([])
    env.expect.that_collection(infos).contains_exactly([
        "Not checking pip.override(package = 'foo'), because a part of the hub is not evaluated",
        "Not checking pip.override(package = 'bar') in hub 'pypi', because a part of the hub is not evaluated",
    ])

    # A match in any of the hubs is enough, even if another one is partial.
    env.expect.that_collection(_unmatched(got, {
        "other": _hub({}, is_partial = True),
        "pypi": _hub({"bar": ["1!2"], "foo": ["1.2"]}),
    })).contains_exactly([])

    # The hubs that are fully evaluated are still checked.
    env.expect.that_collection(_unmatched(got, {
        "other": _hub({}, is_partial = True),
        "pypi": _hub({"foo": ["1.2"]}),
    })).contains_exactly([
        "pip.override(package = 'bar') does not match any package in hub 'pypi'; remove the override or update the package name",
    ])

_tests.append(_test_unmatched)

def _test_renamed_hub(env):
    got, failures = _parse(_mod(
        _override(package = "foo", hub_name = "a_pypi", patches = ["//:a.patch"]),
        _override(package = "bar", hub_name = "pypi", patches = ["//:b.patch"]),
    ))
    env.expect.that_collection(failures).contains_exactly([])

    hubs = {
        "a_pypi": _hub({"bar": ["1.0"], "foo": ["1.0"]}, declared_name = "pypi"),
        "b_pypi": _hub({"baz": ["1.0"]}, declared_name = "pypi"),
    }
    env.expect.that_collection(_unmatched(got, hubs)).contains_exactly([])

    # The hub can be referred to by both names.
    env.expect.that_dict(_encode(whl_overrides_for_hub(got, ["a_pypi", "pypi"]))).contains_exactly({
        "bar": {"//:b.patch": {"patch_strip": 0, "versions": ["*"]}},
        "foo": {"//:a.patch": {"patch_strip": 0, "versions": ["*"]}},
    })
    env.expect.that_dict(_encode(whl_overrides_for_hub(got, ["b_pypi", "pypi"]))).contains_exactly({
        "bar": {"//:b.patch": {"patch_strip": 0, "versions": ["*"]}},
    })

    got, failures = _parse(_mod(
        _override(package = "foo", hub_name = "b_pypi", patches = ["//:a.patch"]),
        _override(package = "foo", hub_name = "c_pypi", patches = ["//:a.patch"]),
    ))
    env.expect.that_collection(failures).contains_exactly([])
    env.expect.that_collection(_unmatched(got, hubs)).contains_exactly([
        "pip.override(package = 'foo') does not match any package in hub 'b_pypi'; remove the override or update the package name",
        "pip.override(hub_name = 'c_pypi') refers to a hub that does not exist",
    ])

_tests.append(_test_renamed_hub)

def _test_errors(env):
    for overrides, want in [
        ([_override(patches = ["//:a.patch"])], "pip.override needs exactly one of 'file' or 'package'"),
        ([_override(file = "foo-1.0-py3-none-any.whl", package = "foo")], "pip.override needs exactly one of 'file' or 'package'"),
        ([_override(file = "foo-1.0.tar.gz")], "Only whl overrides are supported"),
        ([_override(package = "foo@", patches = ["//:a.patch"])], "got '' which is not a valid PEP 440 version"),
        ([_override(package = "foo!@1.0", patches = ["//:a.patch"])], "got the name 'foo!'"),
        ([_override(package = "foo@1.2.*", patches = ["//:a.patch"])], "got '1.2.*' which is not a valid PEP 440 version; wildcards and version specifiers are not supported"),
        ([_override(package = "foo@>=1.2", patches = ["//:a.patch"])], "got '>=1.2' which is not a valid PEP 440 version"),
        ([_override(package = "foo@latest", patches = ["//:a.patch"])], "got 'latest' which is not a valid PEP 440 version"),
        ([_override(package = "foo>=1.2", patches = ["//:a.patch"])], "version specifiers other than '==' are not supported"),
        ([_override(package = "foo==1.2.*", patches = ["//:a.patch"])], "wildcards and version specifiers other than '==' are not supported"),
        ([_override(package = "foo[bar]", patches = ["//:a.patch"])], "URLs, extras and markers are not supported"),
        ([_override(package = "foo; python_version < '3.12'", patches = ["//:a.patch"])], "URLs, extras and markers are not supported"),
        (
            [_override(package = "foo@1.2", patches = ["//:a.patch"]), _override(package = "Foo==1.2.0", patches = ["//:b.patch"])],
            "Duplicate module overrides for package 'Foo==1.2.0'",
        ),
        (
            [
                _override(file = "foo-1.0-py3-none-any.whl", hub_name = "pypi", patches = ["//:a.patch"]),
                _override(file = "foo-1.0-py3-none-any.whl", hub_name = "pypi", patches = ["//:b.patch"]),
            ],
            "Duplicate module overrides for 'foo-1.0-py3-none-any.whl' in hub 'pypi'",
        ),
        (
            [_override(package = "foo@1.2", patches = ["//:a.patch"]), _override(package = "Foo@1.2.0", patches = ["//:b.patch"])],
            "Duplicate module overrides for package 'Foo@1.2.0'",
        ),
        (
            [_override(package = "foo", patches = ["//:a.patch"]), _override(package = "foo", patches = ["//:b.patch"])],
            "Duplicate module overrides for package 'foo'",
        ),
        (
            [
                _override(package = "foo", patches = ["//:a.patch"]),
                _override(package = "foo@1.0", patches = ["//:a.patch"], patch_strip = 1),
            ],
            "The patch '//:a.patch' for package 'foo@1.0' is used with different 'patch_strip' values",
        ),
    ]:
        _, failures = _parse(_mod(*overrides))
        env.expect.where(overrides = overrides).that_collection(failures).has_size(1)
        if failures:
            env.expect.that_str(failures[0]).contains(want)

    # The strip level of the same patch for a file and a package must match
    got, failures = _parse(_mod(
        _override(file = "foo-1.0-py3-none-any.whl", patches = ["//:a.patch"], patch_strip = 1),
        _override(package = "foo", patches = ["//:a.patch"]),
    ))
    env.expect.that_collection(failures).contains_exactly([])
    whl_overrides_for_hub(got, ["pypi"], _fail = failures.append)
    env.expect.that_collection(failures).contains_exactly([
        "The patch '//:a.patch' for package 'foo' is used with different 'patch_strip' values, use a copy of the patch file",
    ])

_tests.append(_test_errors)

def _test_file_in_hub(env):
    got, failures = _parse(_mod(
        _override(file = "foo-1.0-py3-none-any.whl", patches = ["//:all.patch"]),
        _override(file = "foo-1.0-py3-none-any.whl", hub_name = "pypi", patches = ["//:pypi.patch"]),
        _override(package = "foo", hub_name = "pypi", patches = ["//:pkg.patch"]),
    ))
    env.expect.that_collection(failures).contains_exactly([])

    # The file overrides go first, then the package overrides.
    env.expect.that_dict(_encode(whl_overrides_for_hub(got, ["pypi"]))).contains_exactly({
        "foo": {
            "//:all.patch": {"patch_strip": 0, "whls": ["foo-1.0-py3-none-any.whl"]},
            "//:pkg.patch": {"patch_strip": 0, "versions": ["*"]},
            "//:pypi.patch": {"patch_strip": 0, "whls": ["foo-1.0-py3-none-any.whl"]},
        },
    })
    env.expect.that_collection(
        encode_whl_patches(whl_overrides_for_hub(got, ["pypi"])["foo"]).keys(),
    ).contains_exactly(["//:all.patch", "//:pypi.patch", "//:pkg.patch"]).in_order()
    env.expect.that_dict(_encode(whl_overrides_for_hub(got, ["other"]))).contains_exactly({
        "foo": {
            "//:all.patch": {"patch_strip": 0, "whls": ["foo-1.0-py3-none-any.whl"]},
        },
    })

    # The file has to be in the hubs, unless the file names are not known.
    for files, want in [
        ({"foo": ["foo-1.0-py3-none-any.whl"]}, []),
        ({"foo": [""]}, []),
        ({"foo": ["foo-1.1-py3-none-any.whl"]}, [
            "pip.override(file = 'foo-1.0-py3-none-any.whl') does not match any wheel; remove the override or update the file name",
            "pip.override(file = 'foo-1.0-py3-none-any.whl') does not match any wheel in hub 'pypi'; remove the override or update the file name",
        ]),
    ]:
        env.expect.where(files = files).that_collection(_unmatched(got, {
            "pypi": _hub({"foo": ["1.0"]}, files = files),
        })).contains_exactly(want)

_tests.append(_test_file_in_hub)

def whl_overrides_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
