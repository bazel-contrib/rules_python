""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private/pypi:labels.bzl", "extra_label", "whl_extra_label")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:whl_library_deps_targets.bzl", "whl_library_deps_targets")  # buildifier: disable=bzl-visibility
load("//tests/support/mocks:mocks.bzl", "mocks")

_tests = []

def _test_whl_library_deps_targets(env):
    filegroup_calls = []
    py_library_calls = []
    env_marker_setting_calls = []

    m_glob = mocks.glob()

    m_glob.results.append([])  # bin
    m_glob.results.append([])  # rewrite-bin
    m_glob.results.append(["site-packages/foo/SRCS.py"])  # srcs
    m_glob.results.append(["site-packages/foo/DATA.txt"])  # data
    m_glob.results.append(["site-packages/foo/PYI.pyi"])  # pyi

    whl_library_deps_targets(
        name = "foo-0-py3-none-any.whl",
        metadata_name = "Foo",
        dep_template = "@pypi//{name}:{target}",
        requires_dist = [
            "foo",  # this self-edge will be ignored
            "bar",
            "bar-baz; python_version < \"8.2\"",
            "booo",  # this is effectively excluded due to the list below
        ],
        include = ["foo", "bar", "bar_baz"],
        # Overrides for testing
        repo = None,
        aliases = None,
        native = struct(
            filegroup = lambda **kwargs: filegroup_calls.append(kwargs),
            alias = lambda **kwargs: None,
            config_setting = lambda **_: None,
            glob = m_glob.glob,
        ),
        rules = struct(
            py_library = lambda **kwargs: py_library_calls.append(kwargs),
            env_marker_setting = lambda **kwargs: env_marker_setting_calls.append(kwargs),
            create_inits = lambda *args, **kwargs: ["_create_inits_target"],
            venv_rewrite_shebang = lambda **kwargs: None,
        ),
    )

    env.expect.that_collection(filegroup_calls).contains_exactly([
        {
            "name": "_whl[]",
            # NOTE @aignas 2026-07-25: depending on the brackets position one may get different
            # results in the expectation.
            "srcs": ["whl_file"],
            "data": ["@pypi//bar:whl"] + select({
                ":is_include_bar_baz_true": ["@pypi//bar_baz:whl"],
                "//conditions:default": [],
            }),
            "visibility": ["//visibility:public"],
        },
    ])  # buildifier: @unsorted-dict-items

    env.expect.that_collection(py_library_calls).has_size(1)
    if len(py_library_calls) != 1:
        return
    py_library_call = py_library_calls[0]

    env.expect.that_dict(py_library_call).contains_exactly({
        "name": "[]",
        "srcs": ["srcs"],
        "deps": ["srcs", "@pypi//bar:pkg"] + select({
            ":is_include_bar_baz_true": ["@pypi//bar_baz:pkg"],
            "//conditions:default": [],
        }),
        "precompile": "disabled",
        "tags": [],
        "visibility": ["//visibility:public"],
    })  # buildifier: @unsorted-dict-items

    env.expect.that_collection(m_glob.calls).contains_exactly([])

    env.expect.that_collection(env_marker_setting_calls).contains_exactly([
        {
            "name": "include_bar_baz",
            "expression": "python_version < \"8.2\"",
            "visibility": ["//visibility:private"],
        },
    ])  # buildifier: @unsorted-dict-items

_tests.append(_test_whl_library_deps_targets)

def _test_whl_library_deps_targets_no_deps(env):
    alias_calls = []
    filegroup_calls = []
    py_library_calls = []
    env_marker_setting_calls = []

    whl_library_deps_targets(
        name = "foo-0-py3-none-any.whl",
        metadata_name = "Foo",
        dep_template = "@pypi//{name}:{target}",
        requires_dist = [],
        provides_extra = ["A"],
        group_name = "qux",
        repo = None,
        aliases = {},
        native = struct(
            filegroup = lambda **kwargs: filegroup_calls.append(kwargs),
            alias = lambda **kwargs: alias_calls.append(kwargs),
            config_setting = lambda **_: None,
            glob = lambda **_: [],
        ),
        rules = struct(
            py_library = lambda **kwargs: py_library_calls.append(kwargs),
            env_marker_setting = lambda **kwargs: env_marker_setting_calls.append(kwargs),
        ),
    )

    # If the package is in a group but has no deps, then the public labels should be aliases
    # to the srcs targets and no other targets should be created.
    env.expect.that_collection(alias_calls).contains_exactly([
        {
            "name": "[]",
            "actual": "srcs",
            "visibility": ["//visibility:public"],
        },
        {
            "name": "_whl[]",
            "actual": "whl_file",
            "visibility": ["//visibility:public"],
        },
        {
            "name": "[a]",
            "actual": "srcs",
            "visibility": ["//visibility:public"],
        },
        {
            "name": "_whl[a]",
            "actual": "whl_file",
            "visibility": ["//visibility:public"],
        },
        {
            "name": "pkg",
            "actual": ":[]",
            "visibility": ["//visibility:public"],
        },
        {
            "name": "whl",
            "actual": ":_whl[]",
            "visibility": ["//visibility:public"],
        },
    ])  # buildifier: @unsorted-dict-items

    env.expect.that_collection(filegroup_calls).contains_exactly([])
    env.expect.that_collection(py_library_calls).contains_exactly([])
    env.expect.that_collection(env_marker_setting_calls).contains_exactly([])

_tests.append(_test_whl_library_deps_targets_no_deps)

def _test_extras(env):
    filegroup_calls = []
    py_library_calls = []
    env_marker_setting_calls = []

    whl_library_deps_targets(
        name = "foo-0-py3-none-any.whl",
        metadata_name = "Foo",
        dep_template = "@pypi//{name}:{target}",
        requires_dist = [
            "bar[socks]",
            "grpc; extra == 'grpc'",
            "aiohttp; extra == 'async' and python_version < '3.12'",
            "uvloop; extra == 'async'",
            "foo[grpc]; extra == 'all'",
        ],
        provides_extra = ["async", "grpc", "all"],
        include = ["bar", "grpc", "aiohttp", "uvloop"],
        deps_with_extras = True,
        repo = None,
        aliases = {},
        native = struct(
            filegroup = lambda **kwargs: filegroup_calls.append(kwargs),
            alias = lambda **kwargs: None,
        ),
        rules = struct(
            py_library = lambda **kwargs: py_library_calls.append(kwargs),
            env_marker_setting = lambda **kwargs: env_marker_setting_calls.append(kwargs),
        ),
    )

    # The `pkg` target has no extras because none were requested and there is
    # a target for each extra that the package provides. Without the extras
    # available in the hub, the dependencies use the targets with the extras
    # directly.
    env.expect.that_collection([
        (c["name"], c["deps"])
        for c in py_library_calls
    ]).contains_exactly([
        ("[]", ["srcs", "@pypi//bar:[socks]"]),
        ("[all]", ["srcs", "@pypi//bar:[socks]", "@pypi//grpc:pkg"]),
        ("[async]", ["srcs", "@pypi//bar:[socks]", "@pypi//uvloop:pkg"] + select({
            ":is_include_aiohttp_true": ["@pypi//aiohttp:pkg"],
            "//conditions:default": [],
        })),
        ("[grpc]", ["srcs", "@pypi//bar:[socks]", "@pypi//grpc:pkg"]),
    ])
    env.expect.that_collection([
        (c["name"], c["data"])
        for c in filegroup_calls
    ]).contains_exactly([
        ("_whl[]", ["@pypi//bar:_whl[socks]"]),
        # The wheels of each extra for the hub to select.
        ("_whl[all]", ["@pypi//bar:_whl[socks]", "@pypi//grpc:whl"]),
        ("_whl[async]", ["@pypi//bar:_whl[socks]", "@pypi//uvloop:whl"] + select({
            ":is_include_aiohttp_true": ["@pypi//aiohttp:whl"],
            "//conditions:default": [],
        })),
        ("_whl[grpc]", ["@pypi//bar:_whl[socks]", "@pypi//grpc:whl"]),
    ])
    env.expect.that_collection(env_marker_setting_calls).contains_exactly([
        {
            "name": "include_aiohttp",
            "expression": "python_version < \"3.12\"",
            "visibility": ["//visibility:private"],
        },
    ])  # buildifier: @unsorted-dict-items

_tests.append(_test_extras)

def _test_unknown_extras_in_hub(env):
    alias_calls = []
    py_library_calls = []
    warnings = []

    whl_library_deps_targets(
        name = "foo-1.0-py3-none-any.whl",
        metadata_name = "Foo",
        dep_template = "@pypi//{name}:{target}",
        requires_dist = [
            "bar",
            "grpc; extra == 'grpc'",
        ],
        provides_extra = ["grpc", "async"],
        # The hub requests the `grpc` extra and the `nope` extra that the
        # package does not provide.
        include = ["bar", "foo", "grpc"],
        hub_extras = {"bar": [], "foo": ["grpc", "nope"], "grpc": []},
        tags = ["pypi_name=Foo", "pypi_version=1.0"],
        repo = None,
        aliases = {},
        native = struct(
            filegroup = lambda **kwargs: None,
            alias = lambda **kwargs: alias_calls.append(kwargs),
        ),
        rules = struct(
            py_library = lambda **kwargs: py_library_calls.append(kwargs),
            env_marker_setting = lambda **kwargs: None,
            warn = warnings.append,
        ),
    )

    # The extras are not passed to the whl repositories of a hub, so the `pkg`
    # target does not include them. The extra that the package does not
    # provide is the same as the package without extras and results in a
    # warning, just like in `pip`.
    env.expect.that_collection([
        (c["name"], c["actual"])
        for c in alias_calls
    ]).contains_exactly([
        ("pkg", ":[]"),
        ("whl", ":_whl[]"),
    ])
    env.expect.that_collection([
        (c["name"], c["deps"])
        for c in py_library_calls
    ]).contains_exactly([
        ("[]", ["srcs", "@pypi//bar:pkg"]),
        ("[async]", ["srcs", "@pypi//bar:pkg"]),
        ("[grpc]", ["srcs", "@pypi//bar:pkg", "@pypi//grpc:pkg"]),
        ("[nope]", ["srcs", "@pypi//bar:pkg"]),
    ])
    env.expect.that_collection(warnings).contains_exactly([
        "WARNING: @pypi: Foo 1.0 does not provide the extra 'nope'",
    ])

_tests.append(_test_unknown_extras_in_hub)

def _test_unknown_extras_in_hub_no_deps(env):
    alias_calls = []
    warnings = []

    whl_library_deps_targets(
        name = "foo-1.0-py3-none-any.whl",
        metadata_name = "foo",
        dep_template = "@pypi//{name}:{target}",
        requires_dist = [],
        provides_extra = [],
        hub_extras = {"foo": ["nope"]},
        repo = None,
        aliases = {},
        native = struct(
            filegroup = lambda **kwargs: None,
            alias = lambda **kwargs: alias_calls.append(kwargs),
        ),
        rules = struct(
            py_library = lambda **kwargs: None,
            env_marker_setting = lambda **kwargs: None,
            warn = warnings.append,
        ),
    )

    env.expect.that_collection([
        (c["name"], c["actual"])
        for c in alias_calls
    ]).contains_exactly([
        ("_whl[]", "whl_file"),
        ("[]", "srcs"),
        ("[nope]", "srcs"),
        ("_whl[nope]", "whl_file"),
        ("pkg", ":[]"),
        ("whl", ":_whl[]"),
    ])
    env.expect.that_collection(warnings).contains_exactly([
        "WARNING: @pypi: foo does not provide the extra 'nope'",
    ])

_tests.append(_test_unknown_extras_in_hub_no_deps)

def _test_hub_extras_not_known(env):
    py_library_calls = []

    whl_library_deps_targets(
        name = "foo-1.0-py3-none-any.whl",
        metadata_name = "foo",
        dep_template = "@pypi//{name}:{target}",
        requires_dist = ["bar"],
        provides_extra = [],
        include = ["bar", "foo"],
        # The `packages` of a hub `config.bzl` in the format from before the
        # extras were recorded.
        hub_extras = {"bar": None, "foo": None},
        repo = None,
        aliases = {},
        native = struct(
            filegroup = lambda **kwargs: None,
            alias = lambda **kwargs: None,
        ),
        rules = struct(
            py_library = lambda **kwargs: py_library_calls.append(kwargs),
            env_marker_setting = lambda **kwargs: None,
            warn = lambda msg: None,
        ),
    )

    # No extras are available, so there are no targets for them.
    env.expect.that_collection([c["name"] for c in py_library_calls]).contains_exactly(["[]"])

_tests.append(_test_hub_extras_not_known)

def _test_requested_extras(env):
    alias_calls = []
    py_library_calls = []
    filegroup_calls = []
    warnings = []

    whl_library_deps_targets(
        name = "foo-0-py3-none-any.whl",
        metadata_name = "Foo",
        dep_template = "@pip_{name}//:{target}",
        requires_dist = [
            "bar",
            "grpc; extra == 'grpc'",
            "uvloop; extra == 'async'",
        ],
        provides_extra = ["async", "grpc"],
        extras = ["Grpc", "nope"],
        repo = None,
        aliases = {},
        native = struct(
            filegroup = lambda **kwargs: filegroup_calls.append(kwargs),
            alias = lambda **kwargs: alias_calls.append(kwargs),
        ),
        rules = struct(
            py_library = lambda **kwargs: py_library_calls.append(kwargs),
            env_marker_setting = lambda **kwargs: None,
            warn = warnings.append,
        ),
    )
    env.expect.that_collection(warnings).contains_exactly([
        "WARNING: @pip_foo: Foo does not provide the extra 'nope'",
    ])

    # The `pkg` target is the alias to the target with the requested extras,
    # which is needed if there is no hub to select the extras, and the `[]`
    # target is the package without extras. The requested extra that the
    # package does not provide does not have any dependencies, just like in
    # `pip`.
    env.expect.that_collection([
        (c["name"], c["actual"])
        for c in alias_calls
    ]).contains_exactly([
        ("pkg", ":[grpc,nope]"),
        ("whl", ":_whl[grpc,nope]"),
    ])
    env.expect.that_collection([
        (c["name"], c["deps"])
        for c in py_library_calls
    ]).contains_exactly([
        ("[grpc,nope]", ["srcs", "@pip_bar//:pkg", "@pip_grpc//:pkg"]),
        ("[]", ["srcs", "@pip_bar//:pkg"]),
        ("[async]", ["srcs", "@pip_bar//:pkg", "@pip_uvloop//:pkg"]),
        ("[grpc]", ["srcs", "@pip_bar//:pkg", "@pip_grpc//:pkg"]),
        ("[nope]", ["srcs", "@pip_bar//:pkg"]),
    ])

    # The `whl` target includes the wheels of the requested extras.
    env.expect.that_collection([
        (c["name"], c["data"])
        for c in filegroup_calls
    ]).contains_exactly([
        ("_whl[grpc,nope]", ["@pip_bar//:whl", "@pip_grpc//:whl"]),
        ("_whl[async]", ["@pip_bar//:whl", "@pip_uvloop//:whl"]),
        ("_whl[grpc]", ["@pip_bar//:whl", "@pip_grpc//:whl"]),
        ("_whl[nope]", ["@pip_bar//:whl"]),
        ("_whl[]", ["@pip_bar//:whl"]),
    ])

_tests.append(_test_requested_extras)

def _test_requested_extras_multiple(env):
    alias_calls = []
    py_library_calls = []
    filegroup_calls = []

    # This is `foo[extra1,extra2]` in the lock file.
    whl_library_deps_targets(
        name = "foo-0-py3-none-any.whl",
        metadata_name = "foo",
        dep_template = "@pip_{name}//:{target}",
        requires_dist = [
            "base",
            "dep1; extra == 'extra1'",
            "dep2; extra == 'extra2'",
            "dep3; extra == 'extra3'",
        ],
        provides_extra = ["extra1", "extra2", "extra3"],
        extras = ["extra2", "extra1"],
        repo = None,
        aliases = {},
        native = struct(
            filegroup = lambda **kwargs: filegroup_calls.append(kwargs),
            alias = lambda **kwargs: alias_calls.append(kwargs),
        ),
        rules = struct(
            py_library = lambda **kwargs: py_library_calls.append(kwargs),
            env_marker_setting = lambda **kwargs: None,
            warn = lambda msg: None,
        ),
    )

    # The `pkg` target has the dependencies of all of the requested extras,
    # the `[]` target has none of them and each `[<extra>]` target has the
    # dependencies of the package and of that extra only.
    env.expect.that_collection([
        (c["name"], c["actual"])
        for c in alias_calls
    ]).contains_exactly([
        ("pkg", ":[extra1,extra2]"),
        ("whl", ":_whl[extra1,extra2]"),
    ])
    env.expect.that_collection([
        (c["name"], c["deps"])
        for c in py_library_calls
    ]).contains_exactly([
        ("[extra1,extra2]", ["srcs", "@pip_base//:pkg", "@pip_dep1//:pkg", "@pip_dep2//:pkg"]),
        ("[]", ["srcs", "@pip_base//:pkg"]),
        ("[extra1]", ["srcs", "@pip_base//:pkg", "@pip_dep1//:pkg"]),
        ("[extra2]", ["srcs", "@pip_base//:pkg", "@pip_dep2//:pkg"]),
        ("[extra3]", ["srcs", "@pip_base//:pkg", "@pip_dep3//:pkg"]),
    ])
    env.expect.that_collection([
        (c["name"], c["data"])
        for c in filegroup_calls
    ]).contains_exactly([
        ("_whl[extra1,extra2]", ["@pip_base//:whl", "@pip_dep1//:whl", "@pip_dep2//:whl"]),
        ("_whl[extra1]", ["@pip_base//:whl", "@pip_dep1//:whl"]),
        ("_whl[extra2]", ["@pip_base//:whl", "@pip_dep2//:whl"]),
        ("_whl[extra3]", ["@pip_base//:whl", "@pip_dep3//:whl"]),
        ("_whl[]", ["@pip_base//:whl"]),
    ])

_tests.append(_test_requested_extras_multiple)

def _test_pkg_deprecation(env):
    alias_calls = []
    py_library_calls = []

    for requires_dist in [[], ["bar"]]:
        whl_library_deps_targets(
            name = "foo-0-py3-none-any.whl",
            metadata_name = "foo",
            dep_template = "@pypi//{name}:{target}",
            requires_dist = requires_dist,
            pkg_deprecation = "use the hub",
            repo = None,
            aliases = {},
            native = struct(
                filegroup = lambda **kwargs: None,
                alias = lambda **kwargs: alias_calls.append(kwargs),
            ),
            rules = struct(
                py_library = lambda **kwargs: py_library_calls.append(kwargs),
                env_marker_setting = lambda **kwargs: None,
            ),
        )

    # `alias` does not report its deprecation, so `pkg` is a library.
    env.expect.that_collection([c["name"] for c in alias_calls]).not_contains("pkg")
    env.expect.that_collection([
        (c["name"], c["deps"], c["deprecation"])
        for c in py_library_calls
        if c["name"] == "pkg"
    ]).contains_exactly([
        ("pkg", [":[]"], "use the hub"),
        ("pkg", [":[]"], "use the hub"),
    ])

_tests.append(_test_pkg_deprecation)

def _test_requested_extras_not_known(env):
    alias_calls = []
    warnings = []

    whl_library_deps_targets(
        name = "foo-0-py3-none-any.whl",
        metadata_name = "Foo",
        dep_template = "@pip_{name}//:{target}",
        requires_dist = [],
        # The extras are not known, e.g. the wheel is built in a build action.
        provides_extra = None,
        extras = ["nope"],
        repo = None,
        aliases = {},
        native = struct(
            filegroup = lambda **kwargs: None,
            alias = lambda **kwargs: alias_calls.append(kwargs),
        ),
        rules = struct(
            warn = warnings.append,
        ),
    )

    # The target is still created, but there is no warning.
    env.expect.that_collection(warnings).contains_exactly([])
    env.expect.that_collection([c["name"] for c in alias_calls]).contains_exactly([
        "whl",
        "pkg",
        "[nope]",
        "_whl[nope]",
        "[]",
        "_whl[]",
    ])

_tests.append(_test_requested_extras_not_known)

def _test_requested_extra_not_provided_is_the_package(env):
    py_library_calls = []

    whl_library_deps_targets(
        name = "foo-0-py3-none-any.whl",
        metadata_name = "foo",
        dep_template = "@pip_{name}//:{target}",
        # The requirement is only for the package without extras.
        requires_dist = ["bar; extra == ''"],
        provides_extra = [],
        extras = ["ghost"],
        repo = None,
        aliases = {},
        native = struct(
            filegroup = lambda **kwargs: None,
            alias = lambda **kwargs: None,
        ),
        rules = struct(
            py_library = lambda **kwargs: py_library_calls.append(kwargs),
            env_marker_setting = lambda **kwargs: None,
            warn = lambda msg: None,
        ),
    )

    # The extra that is not provided has no dependencies, so its target is
    # the same as the package without extras.
    env.expect.that_collection([
        (c["name"], c["deps"])
        for c in py_library_calls
    ]).contains_exactly([
        ("[ghost]", ["srcs", "@pip_bar//:pkg"]),
        ("[]", ["srcs", "@pip_bar//:pkg"]),
    ])

_tests.append(_test_requested_extra_not_provided_is_the_package)

def _test_requested_extras_no_deps(env):
    alias_calls = []
    py_library_calls = []

    whl_library_deps_targets(
        name = "foo-0-py3-none-any.whl",
        metadata_name = "Foo",
        dep_template = "@pypi//{name}:{target}",
        requires_dist = [],
        extras = ["nope"],
        repo = None,
        aliases = {},
        native = struct(
            filegroup = lambda **kwargs: None,
            alias = lambda **kwargs: alias_calls.append(kwargs),
        ),
        rules = struct(
            py_library = lambda **kwargs: py_library_calls.append(kwargs),
            env_marker_setting = lambda **kwargs: None,
            warn = lambda _: None,
        ),
    )

    env.expect.that_collection([
        (c["name"], c["actual"])
        for c in alias_calls
    ]).contains_exactly([
        ("_whl[]", "whl_file"),
        ("[]", "srcs"),
        ("[nope]", "srcs"),
        ("_whl[nope]", "whl_file"),
        ("pkg", ":[nope]"),
        ("whl", ":_whl[nope]"),
    ])
    env.expect.that_collection(py_library_calls).contains_exactly([])

_tests.append(_test_requested_extras_no_deps)

def _test_requested_extras_in_group_legacy(env):
    alias_calls = []
    py_library_calls = []
    filegroup_calls = []

    whl_library_deps_targets(
        name = "foo-0-py3-none-any.whl",
        metadata_name = "foo",
        dep_template = "@pip_{name}//:{target}",
        requires_dist = ["qux", "bar; extra == 'a'", "baz; extra == 'a'"],
        provides_extra = ["a"],
        extras = ["a"],
        group_name = "group",
        group_deps = ["foo", "bar"],
        repo = None,
        aliases = {},
        native = struct(
            filegroup = lambda **kwargs: filegroup_calls.append(kwargs),
            alias = lambda **kwargs: alias_calls.append(kwargs),
        ),
        rules = struct(
            py_library = lambda **kwargs: py_library_calls.append(kwargs),
            env_marker_setting = lambda **kwargs: None,
        ),
    )

    # The implementation target of the member includes the requested extras
    # and so does the group library that is built from it. The public
    # targets of the member are the group library and the target of the
    # member, so `[]` is the same as `pkg` and also includes the requested
    # extras.
    env.expect.that_collection([
        (c["name"], c["actual"], c["visibility"])
        for c in alias_calls
    ]).contains_exactly([
        ("[]", ":pkg", ["//visibility:public"]),
        ("_whl[]", ":whl", ["//visibility:public"]),
    ])
    env.expect.that_collection([
        (c["name"], c["deps"], c["visibility"])
        for c in py_library_calls
    ]).contains_exactly([
        ("pkg", [":_pkg", "@pip__config//_groups:group_pkg"], ["//visibility:public"]),
        ("_pkg", ["srcs", "@pip_baz//:pkg", "@pip_qux//:pkg"], ["@pip__config//_groups:__pkg__"]),
        ("[a]", ["srcs", "@pip_bar//:pkg", "@pip_baz//:pkg", "@pip_qux//:pkg"], ["//visibility:public"]),
    ])

    # The wheel of the member is the default output of its `whl` target.
    env.expect.that_collection([
        (c["name"], c["srcs"])
        for c in filegroup_calls
        if c["name"] == "whl"
    ]).contains_exactly([
        ("whl", [":_whl", "@pip__config//_groups:group_whl"]),
    ])

_tests.append(_test_requested_extras_in_group_legacy)

def _test_requested_extras_in_group(env):
    alias_calls = []
    py_library_calls = []
    filegroup_calls = []

    whl_library_deps_targets(
        name = "foo-0-py3-none-any.whl",
        metadata_name = "foo",
        dep_template = "@pypi//{name}:{target}",
        requires_dist = ["qux", "bar", "bar; extra == 'a'", "baz; extra == 'a'"],
        provides_extra = ["a", "b"],
        extras = ["a"],
        group_name = "group",
        group_deps = ["foo", "bar"],
        repo = None,
        aliases = {},
        native = struct(
            filegroup = lambda **kwargs: filegroup_calls.append(kwargs),
            alias = lambda **kwargs: alias_calls.append(kwargs),
        ),
        rules = struct(
            py_library = lambda **kwargs: py_library_calls.append(kwargs),
            env_marker_setting = lambda **kwargs: None,
        ),
    )

    # The group library is in the hub, which adds it to all of the targets of
    # the member, so none of them depend on the other members. Otherwise the
    # `[<extra>]` targets of two members would depend on each other.
    hub_only = ["@pypi//:__subpackages__"]
    env.expect.that_collection([
        (c["name"], c["actual"], c["visibility"])
        for c in alias_calls
    ]).contains_exactly([
        ("pkg", ":[a]", hub_only),
        ("whl", ":_whl[a]", hub_only),
    ])
    env.expect.that_collection([
        (c["name"], c["deps"], c["visibility"])
        for c in py_library_calls
    ]).contains_exactly([
        ("[a]", ["srcs", "@pypi//baz:pkg", "@pypi//qux:pkg"], hub_only),
        ("[b]", ["srcs", "@pypi//qux:pkg"], hub_only),
        ("[]", ["srcs", "@pypi//qux:pkg"], hub_only),
    ])
    env.expect.that_collection([
        (c["name"], c["data"], c["visibility"])
        for c in filegroup_calls
    ]).contains_exactly([
        ("_whl[a]", ["@pypi//baz:whl", "@pypi//qux:whl"], hub_only),
        ("_whl[b]", ["@pypi//qux:whl"], hub_only),
        ("_whl[]", ["@pypi//qux:whl"], hub_only),
    ])

_tests.append(_test_requested_extras_in_group)

def _test_extras_in_group(env):
    py_library_calls = []
    filegroup_calls = []

    whl_library_deps_targets(
        name = "foo-0-py3-none-any.whl",
        metadata_name = "foo",
        dep_template = "@pypi//{name}:{target}",
        requires_dist = ["baz", "bar; extra == 'a'", "qux; extra == 'a'"],
        provides_extra = ["a"],
        group_name = "group",
        # Only the `a` extra is in a cycle with `qux`.
        group_deps = ["Foo[A]", "qux"],
        repo = None,
        aliases = {},
        native = struct(
            filegroup = lambda **kwargs: filegroup_calls.append(kwargs),
            alias = lambda **kwargs: None,
        ),
        rules = struct(
            py_library = lambda **kwargs: py_library_calls.append(kwargs),
            env_marker_setting = lambda **kwargs: None,
        ),
    )

    # Only the member targets exclude the other members and the targets are
    # visible to the hub that creates the group library.
    env.expect.that_collection([
        (c["name"], c["deps"], c["visibility"])
        for c in py_library_calls
    ]).contains_exactly([
        ("[]", ["srcs", "@pypi//baz:pkg"], ["@pypi//:__subpackages__"]),
        ("[a]", ["srcs", "@pypi//bar:pkg", "@pypi//baz:pkg"], ["@pypi//:__subpackages__"]),
    ])
    env.expect.that_collection([
        (c["name"], c["data"])
        for c in filegroup_calls
    ]).contains_exactly([
        ("_whl[]", ["@pypi//baz:whl"]),
        ("_whl[a]", ["@pypi//bar:whl", "@pypi//baz:whl"]),
    ])

_tests.append(_test_extras_in_group)

def _test_whl_of_extra_in_group_legacy(env):
    # The `a` extra of `foo` is in a cycle with `bar`. The wheels of a
    # package are only used through the group library if any of its extras
    # is a member, so the whl targets of both packages do not depend on each
    # other.
    for name, kwargs in {
        "bar": dict(requires_dist = ["foo[a]", "qux"]),
        "foo": dict(
            requires_dist = ["bar; extra == 'a'", "baz"],
            provides_extra = ["a"],
            extras = ["a"],
        ),
    }.items():
        alias_calls = []
        filegroup_calls = []
        py_library_calls = []

        whl_library_deps_targets(
            name = name + "-1-py3-none-any.whl",
            metadata_name = name,
            dep_template = "@pip_{name}//:{target}",
            group_name = "g",
            group_deps = ["foo[a]", "bar"],
            repo = None,
            aliases = {},
            native = struct(
                filegroup = lambda **kwargs: filegroup_calls.append(kwargs),
                alias = lambda **kwargs: alias_calls.append(kwargs),
            ),
            rules = struct(
                py_library = lambda **kwargs: py_library_calls.append(kwargs),
                env_marker_setting = lambda **kwargs: None,
            ),
            **kwargs
        )

        impls = ["_whl"] if name == "bar" else ["__whl[a]"]
        env.expect.where(name = name).that_collection([
            (c["name"], c["data"], c["visibility"])
            for c in filegroup_calls
            if c["name"] in impls
        ]).contains_exactly([
            (whl_name, ["@pip_qux//:whl"] if name == "bar" else ["@pip_baz//:whl"], ["@pip__config//_groups:__pkg__"])
            for whl_name in impls
        ])

        # The public targets of the members have the wheel of the package
        # and the group, the targets that are not members are like the
        # libraries, so that the other repositories can use them.
        group = "@pip__config//_groups:g_whl"
        public = {"whl": [":_whl", group]} if name == "bar" else {
            "_whl[]": ["whl_file"],
            "_whl[a]": [":__whl[a]", group],
        }
        env.expect.where(name = name).that_collection([
            (c["name"], c["srcs"], c["visibility"])
            for c in filegroup_calls
            if c["name"] not in impls
        ]).contains_exactly([
            (public_name, srcs, ["//visibility:public"])
            for public_name, srcs in public.items()
        ])

        # Without a hub the dependencies do not have the extras, so the
        # members do not depend on the packages of the other members.
        env.expect.where(name = name).that_collection([
            (c["name"], c["deps"])
            for c in py_library_calls
        ]).contains_at_least([
            ("_pkg", ["srcs", "@pip_qux//:pkg"]) if name == "bar" else ("_[a]", ["srcs", "@pip_baz//:pkg"]),
        ])

_tests.append(_test_whl_of_extra_in_group_legacy)

_UNLISTED = (
    "WARNING: @pypi: baz requires {}, but only the members of the group 'group' of " +
    "'experimental_requirement_cycles' are used for the packages of the " +
    "group, so the dependencies of the extra '{}' would be missing; add " +
    "'{}' to the group"
)

def _test_extras_of_members_outside_group(env):
    # The extra that is not in the hub is missing like outside of a group.
    missing = (
        "WARNING: @pypi: baz requires foo[gone], but these extras are not in " +
        "the lock file; add them to the requirements or the lock file"
    )
    for group_deps, want in {
        # The extras that are members and the extras of the packages that
        # are not members are fine.
        ("foo", "baz", "foo[bar]", "foo[win]"): [missing],
        # The listed extra that is not locked is missing as well.
        ("foo", "baz", "foo[bar]", "foo[win]", "foo[gone]"): [missing],
        ("foo", "baz"): [_UNLISTED.format("foo[bar]", "bar", "foo[bar]"), _UNLISTED.format("foo[win]", "win", "foo[win]"), missing],
        ("foo", "baz", "foo[bar]"): [_UNLISTED.format("foo[win]", "win", "foo[win]"), missing],
        # The members can have markers.
        ("foo", "baz", "foo[bar,win]; sys_platform == 'win32'"): [missing],
        # The package of the extra is in the group through its other extra.
        ("baz", "foo[win]"): [_UNLISTED.format("foo[bar]", "bar", "foo[bar]"), missing],
    }.items():
        warnings = []
        whl_library_deps_targets(
            name = "baz-0-py3-none-any.whl",
            metadata_name = "baz",
            dep_template = "@pypi//{name}:{target}",
            requires_dist = [
                "foo[bar,gone]",
                "foo[win]; sys_platform == 'win32'",
                "other[extra]",
            ],
            provides_extra = ["x"],
            include = ["baz", "foo", "other"],
            hub_extras = {"baz": [], "foo": ["bar", "win"], "other": ["extra"]},
            deps_with_extras = True,
            group_name = "group",
            group_deps = list(group_deps),
            repo = None,
            aliases = {},
            native = struct(
                filegroup = lambda **kwargs: None,
                alias = lambda **kwargs: None,
            ),
            rules = struct(
                py_library = lambda **kwargs: None,
                env_marker_setting = lambda **kwargs: None,
                warn = warnings.append,
            ),
        )

        env.expect.where(group_deps = group_deps).that_collection(warnings).contains_exactly(want)

_tests.append(_test_extras_of_members_outside_group)

def _test_package_of_member_extra_is_excluded(env):
    py_library_calls = []
    errors = []

    whl_library_deps_targets(
        name = "baz-0-py3-none-any.whl",
        metadata_name = "baz",
        dep_template = "@pypi//{name}:{target}",
        # The extra is not in the lock file on all platforms, so the
        # dependency is on the package without extras there.
        requires_dist = ["foo[bar]; sys_platform == 'linux'", "foo; sys_platform != 'linux'", "qux"],
        provides_extra = ["x"],
        include = ["baz", "foo", "qux"],
        hub_extras = {"baz": [], "foo": ["bar"], "qux": []},
        deps_with_extras = True,
        group_name = "group",
        group_deps = ["foo[bar]", "baz"],
        repo = None,
        aliases = {},
        native = struct(
            filegroup = lambda **kwargs: None,
            alias = lambda **kwargs: None,
        ),
        rules = struct(
            py_library = lambda **kwargs: py_library_calls.append(kwargs),
            env_marker_setting = lambda **kwargs: None,
            warn = lambda _: None,
            fail = errors.append,
        ),
    )

    # The target of `foo[bar]` includes `foo`, so `foo` is provided by the
    # group library and none of the targets depend on it.
    env.expect.that_collection(errors).contains_exactly([])
    env.expect.that_collection([
        (c["name"], c["deps"])
        for c in py_library_calls
    ]).contains_exactly([
        ("[]", ["srcs", "@pypi//qux:pkg"]),
        ("[x]", ["srcs", "@pypi//qux:pkg"]),
    ])

_tests.append(_test_package_of_member_extra_is_excluded)

def _test_extras_in_group_legacy(env):
    alias_calls = []
    py_library_calls = []
    filegroup_calls = []

    whl_library_deps_targets(
        name = "foo-0-py3-none-any.whl",
        metadata_name = "foo",
        dep_template = "@pip_{name}//:{target}",
        requires_dist = ["qux", "bar; extra == 'a'"],
        provides_extra = ["a", "b"],
        group_name = "group",
        group_deps = ["foo", "foo[a]", "qux"],
        repo = None,
        aliases = {},
        native = struct(
            filegroup = lambda **kwargs: filegroup_calls.append(kwargs),
            alias = lambda **kwargs: alias_calls.append(kwargs),
        ),
        rules = struct(
            py_library = lambda **kwargs: py_library_calls.append(kwargs),
            env_marker_setting = lambda **kwargs: None,
        ),
    )

    # The member targets are implementation targets and the public targets
    # are them together with the group library in the config repo.
    env.expect.that_collection([
        (c["name"], c["actual"])
        for c in alias_calls
    ]).contains_exactly([
        ("[]", ":pkg"),
        ("_whl[]", ":whl"),
    ])
    env.expect.that_collection([
        (c["name"], c["deps"], c["visibility"])
        for c in py_library_calls
    ]).contains_exactly([
        ("pkg", [":_pkg", "@pip__config//_groups:group_pkg"], ["//visibility:public"]),
        ("[a]", [":_[a]", "@pip__config//_groups:group_pkg"], ["//visibility:public"]),
        ("_pkg", ["srcs"], ["@pip__config//_groups:__pkg__"]),
        ("_[a]", ["srcs", "@pip_bar//:pkg"], ["@pip__config//_groups:__pkg__"]),
        ("[b]", ["srcs", "@pip_qux//:pkg"], ["//visibility:public"]),
    ])
    env.expect.that_collection([
        (c["name"], c.get("data"), c["visibility"])
        for c in filegroup_calls
    ]).contains_exactly([
        # The public targets have the wheels of the group as well.
        ("whl", [":_whl", "@pip__config//_groups:group_whl"], ["//visibility:public"]),
        ("_whl[a]", [":__whl[a]", "@pip__config//_groups:group_whl"], ["//visibility:public"]),
        # The implementation targets are only used through the group library.
        ("_whl", [], ["@pip__config//_groups:__pkg__"]),
        ("__whl[a]", ["@pip_bar//:whl"], ["@pip__config//_groups:__pkg__"]),
        # The extra that is not a member is like its library.
        ("_whl[b]", ["@pip_qux//:whl"], ["//visibility:public"]),
    ])

_tests.append(_test_extras_in_group_legacy)

def _test_deps_with_extras(env):
    filegroup_calls = []
    py_library_calls = []
    env_marker_setting_calls = []
    warnings = []

    whl_library_deps_targets(
        name = "foo-0-py3-none-any.whl",
        metadata_name = "foo",
        dep_template = "@pypi//{name}:{target}",
        requires_dist = [
            "bar[socks]",
            "baz[a,b]; sys_platform == 'linux'",
            "baz; sys_platform == 'darwin'",
            # The name is the same as the old name of the second setting of `baz`.
            "baz-2; sys_platform == 'win32'",
            "qux[missing]",
            # The same missing extra on different platforms and in an extra.
            "quux[gone]; sys_platform == 'linux'",
            "quux[gone,here]; sys_platform == 'win32'",
            "quux[gone]; extra == 'x'",
            # The missing extra is only used by an extra that is not requested.
            "corge[nope]; extra == 'x'",
        ],
        provides_extra = ["x"],
        tags = ["pypi_name=foo", "pypi_version=1.0"],
        include = ["bar", "baz", "baz_2", "corge", "quux", "qux"],
        # The values are the extras that are available in the hub
        hub_extras = {
            "bar": ["socks"],
            "baz": ["a", "b"],
            "baz_2": [],
            "corge": [],
            "quux": ["here"],
            "qux": [],
        },
        deps_with_extras = True,
        repo = None,
        aliases = {},
        native = struct(
            filegroup = lambda **kwargs: filegroup_calls.append(kwargs),
            alias = lambda **kwargs: None,
        ),
        rules = struct(
            py_library = lambda **kwargs: py_library_calls.append(kwargs),
            env_marker_setting = lambda **kwargs: env_marker_setting_calls.append(kwargs),
            warn = warnings.append,
        ),
    )

    # The dependencies use the targets with the extras. The extras that are
    # not in the hub are dropped, so that the build works like before. The
    # targets with the wheels have the same dependencies.
    def _when(setting, label):
        return select({
            ":is_include_{}_true".format(setting): [label],
            "//conditions:default": [],
        })

    def _want(srcs, public, extra_label):
        baz = (
            _when("baz", "@pypi//baz:" + public) +
            _when("baz[a]", "@pypi//baz:" + extra_label("a")) +
            _when("baz[b]", "@pypi//baz:" + extra_label("b")) +
            _when("baz_2", "@pypi//baz_2:" + public)
        )
        quux = _when("quux", "@pypi//quux:" + public)
        quux_here = _when("quux[here]", "@pypi//quux:" + extra_label("here"))
        bar = "@pypi//bar:" + extra_label("socks")
        return struct(
            public = srcs + [bar, "@pypi//qux:" + public] + baz + quux + quux_here,
            x = srcs + [
                bar,
                "@pypi//corge:" + public,
                "@pypi//quux:" + public,
                "@pypi//qux:" + public,
            ] + baz + quux_here,
        )

    want = _want(["srcs"], "pkg", extra_label)
    env.expect.that_collection([
        (c["name"], c["deps"])
        for c in py_library_calls
    ]).contains_exactly([
        ("[]", want.public),
        ("[x]", want.x),
    ])
    want = _want([], "whl", whl_extra_label)
    env.expect.that_collection([
        (c["name"], c["data"])
        for c in filegroup_calls
    ]).contains_exactly([
        ("_whl[]", want.public),
        ("_whl[x]", want.x),
    ])

    # A single warning names the hub and lists each missing extra once, not
    # for each target or platform that uses it. The `[x]` target is not
    # used, because the extra is not requested, so `corge[nope]` is not
    # listed.
    env.expect.that_collection(warnings).contains_exactly([
        "WARNING: @pypi: foo 1.0 requires quux[gone], qux[missing], but these extras are not in the lock file; add them to the requirements or the lock file",
    ])
    env.expect.that_collection([
        (c["name"], c["expression"])
        for c in env_marker_setting_calls
    ]).contains_exactly([
        ("include_baz", "sys_platform == \"darwin\""),
        ("include_baz_2", "sys_platform == \"win32\""),
        ("include_baz[a]", "sys_platform == \"linux\""),
        ("include_baz[b]", "sys_platform == \"linux\""),
        ("include_quux", "sys_platform == \"linux\""),
        ("include_quux[here]", "sys_platform == \"win32\""),
    ])

_tests.append(_test_deps_with_extras)

def _test_deps_with_extras_of_packages_without_known_extras(env):
    alias_calls = []
    py_library_calls = []
    warnings = []

    whl_library_deps_targets(
        name = "foo-0-py3-none-any.whl",
        metadata_name = "foo",
        dep_template = "@pypi//{name}:{target}",
        requires_dist = ["bar[socks]"],
        provides_extra = [],
        tags = ["pypi_name=foo", "pypi_version=1.0"],
        include = ["bar", "foo"],
        # The `packages` of a hub `config.bzl` in the format from before the
        # extras were recorded.
        hub_extras = {"bar": None, "foo": None},
        deps_with_extras = True,
        deps_without_extras = True,
        repo = None,
        aliases = {},
        native = struct(
            filegroup = lambda **kwargs: None,
            alias = lambda **kwargs: alias_calls.append(kwargs),
        ),
        rules = struct(
            py_library = lambda **kwargs: py_library_calls.append(kwargs),
            env_marker_setting = lambda **kwargs: None,
            warn = warnings.append,
        ),
    )

    # No extras are available, so the dependency uses the package without
    # extras and there are no targets for the extras.
    env.expect.that_collection([
        (c["name"], c["deps"])
        for c in py_library_calls
    ]).contains_exactly([
        ("[]", ["srcs", "@pypi//bar:[]"]),
    ])
    env.expect.that_collection([
        (c["name"], c["actual"])
        for c in alias_calls
    ]).contains_exactly([
        ("pkg", ":[]"),
        ("whl", ":_whl[]"),
    ])
    env.expect.that_collection(warnings).contains_exactly([
        "WARNING: @pypi: foo 1.0 requires bar[socks], but these extras are not in the lock file; add them to the requirements or the lock file",
    ])

_tests.append(_test_deps_with_extras_of_packages_without_known_extras)

def _test_setting_names_are_unique_across_extras(env):
    py_library_calls = []
    env_marker_setting_calls = []

    whl_library_deps_targets(
        name = "pkg-0-py3-none-any.whl",
        metadata_name = "pkg",
        dep_template = "@pypi//{name}:{target}",
        # The targets of the package and of the extra use different
        # expressions for `foo` and the second one must not get the name of
        # the setting for `foo-2`.
        requires_dist = [
            "foo; extra != 'x' and python_version < '3.12'",
            "foo; extra == 'x' and python_version < '3.11'",
            "foo-2; python_version < '3.10'",
        ],
        provides_extra = ["x"],
        repo = None,
        aliases = {},
        native = struct(
            alias = lambda **kwargs: None,
        ),
        rules = struct(
            py_library = lambda **kwargs: py_library_calls.append(kwargs),
            env_marker_setting = lambda **kwargs: env_marker_setting_calls.append(kwargs),
        ),
    )

    env.expect.that_collection([
        (c["name"], c["expression"])
        for c in env_marker_setting_calls
    ]).contains_exactly([
        ("include_foo", "python_version < \"3.12\""),
        ("include_foo.2", "python_version < \"3.11\""),
        ("include_foo_2", "python_version < \"3.10\""),
    ])
    env.expect.that_collection([
        (c["name"], c["deps"])
        for c in py_library_calls
    ]).contains_exactly([
        ("[]", ["srcs"] + select({
            ":is_include_foo_true": ["@pypi//foo:pkg"],
            "//conditions:default": [],
        }) + select({
            ":is_include_foo_2_true": ["@pypi//foo_2:pkg"],
            "//conditions:default": [],
        })),
        ("[x]", ["srcs"] + select({
            ":is_include_foo.2_true": ["@pypi//foo:pkg"],
            "//conditions:default": [],
        }) + select({
            ":is_include_foo_2_true": ["@pypi//foo_2:pkg"],
            "//conditions:default": [],
        })),
    ])

_tests.append(_test_setting_names_are_unique_across_extras)

def _test_deps_with_extras_legacy(env):
    py_library_calls = []
    warnings = []

    whl_library_deps_targets(
        name = "foo-0-py3-none-any.whl",
        metadata_name = "foo",
        # Without the hub, e.g. with the vendored `requirements.bzl`.
        dep_template = "@pip_{name}//:{target}",
        requires_dist = [
            "bar[socks]",
            "baz[a]; sys_platform == 'linux'",
            "qux[missing]",
        ],
        repo = None,
        aliases = {},
        native = struct(
            alias = lambda **kwargs: None,
        ),
        rules = struct(
            py_library = lambda **kwargs: py_library_calls.append(kwargs),
            env_marker_setting = lambda **kwargs: None,
            warn = warnings.append,
        ),
    )

    # The dependencies use the `pkg` targets, which include the extras from
    # the requirement lines of the dependencies, so the extras that are not
    # provided or not requested do not result in warnings.
    env.expect.that_collection([
        (c["name"], c["deps"])
        for c in py_library_calls
    ]).contains_exactly([
        ("[]", ["srcs", "@pip_bar//:pkg", "@pip_qux//:pkg"] + select({
            ":is_include_baz_true": ["@pip_baz//:pkg"],
            "//conditions:default": [],
        })),
    ])
    env.expect.that_collection(warnings).contains_exactly([])

_tests.append(_test_deps_with_extras_legacy)

def _test_deps_without_extras(env):
    py_library_calls = []
    filegroup_calls = []
    env_marker_setting_calls = []

    whl_library_deps_targets(
        name = "foo-0-py3-none-any.whl",
        metadata_name = "foo",
        dep_template = "@pypi//{name}:{target}",
        requires_dist = [
            "bar",
            "baz[socks]",
            "qux; sys_platform == 'linux'",
            "qux[c]; sys_platform == 'win32'",
            "other; extra == 'a'",
        ],
        provides_extra = ["a"],
        deps_without_extras = True,
        repo = None,
        aliases = {},
        native = struct(
            filegroup = lambda **kwargs: filegroup_calls.append(kwargs),
            alias = lambda **kwargs: None,
        ),
        rules = struct(
            py_library = lambda **kwargs: py_library_calls.append(kwargs),
            env_marker_setting = lambda **kwargs: env_marker_setting_calls.append(kwargs),
        ),
    )

    # The dependencies that are written without extras use the packages
    # without extras. The extras of the dependencies are not used, so the
    # `pkg` targets with all of the requested extras are used for them.
    qux = select({
        ":is_include_qux_true": ["@pypi//qux:pkg"],
        "//conditions:default": [],
    }) + select({
        ":is_include_qux[]_true": ["@pypi//qux:[]"],
        "//conditions:default": [],
    })
    env.expect.that_collection([
        (c["name"], c["deps"])
        for c in py_library_calls
    ]).contains_exactly([
        ("[]", ["srcs", "@pypi//bar:[]", "@pypi//baz:pkg"] + qux),
        ("[a]", ["srcs", "@pypi//bar:[]", "@pypi//baz:pkg", "@pypi//other:[]"] + qux),
    ])
    env.expect.that_collection([
        (c["name"], c["expression"])
        for c in env_marker_setting_calls
    ]).contains_exactly([
        ("include_qux", "sys_platform == \"win32\""),
        ("include_qux[]", "sys_platform == \"linux\""),
    ])

    # The targets with the wheels use the wheels of the same packages.
    qux_whl = select({
        ":is_include_qux_true": ["@pypi//qux:whl"],
        "//conditions:default": [],
    }) + select({
        ":is_include_qux[]_true": ["@pypi//qux:_whl[]"],
        "//conditions:default": [],
    })
    env.expect.that_collection([
        (c["name"], c["data"])
        for c in filegroup_calls
    ]).contains_exactly([
        ("_whl[]", ["@pypi//bar:_whl[]", "@pypi//baz:whl"] + qux_whl),
        ("_whl[a]", ["@pypi//bar:_whl[]", "@pypi//baz:whl", "@pypi//other:_whl[]"] + qux_whl),
    ])

_tests.append(_test_deps_without_extras)

def _test_deps_with_and_without_extras(env):
    py_library_calls = []
    warnings = []

    whl_library_deps_targets(
        name = "foo-0-py3-none-any.whl",
        metadata_name = "foo",
        dep_template = "@pypi//{name}:{target}",
        requires_dist = ["bar", "baz[socks]", "qux[gone]"],
        hub_extras = {"bar": ["all"], "baz": ["socks"], "qux": ["other"]},
        deps_with_extras = True,
        deps_without_extras = True,
        repo = None,
        aliases = {},
        native = struct(
            alias = lambda **kwargs: None,
        ),
        rules = struct(
            py_library = lambda **kwargs: py_library_calls.append(kwargs),
            env_marker_setting = lambda **kwargs: None,
            warn = warnings.append,
        ),
    )

    # The dependencies use the extras that they are written with, so the
    # package without extras is used if there are none or if they are not
    # available.
    env.expect.that_collection([
        (c["name"], c["deps"])
        for c in py_library_calls
    ]).contains_exactly([
        ("[]", ["srcs", "@pypi//bar:[]", "@pypi//baz:[socks]", "@pypi//qux:[]"]),
    ])
    env.expect.that_collection(warnings).contains_exactly([
        "WARNING: @pypi: foo requires qux[gone], but these extras are not in " +
        "the lock file; add them to the requirements or the lock file",
    ])

_tests.append(_test_deps_with_and_without_extras)

def whl_library_deps_targets_test_suite(name):
    """create the test suite.

    args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
