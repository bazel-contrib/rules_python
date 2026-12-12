"""hub_exposure tests"""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load(
    "//python/private/pypi:hub_exposure.bzl",
    "hub_exposure",
)  # buildifier: disable=bzl-visibility
load("//tests/support/mocks:mocks.bzl", "mocks")

_tests = []

_PYPROJECT = """\
[project]
dependencies = ["simple"]

[dependency-groups]
dev = ["other-pkg"]
test = ["simple", "not-in-hub"]
"""

def _hub(*, module_name = "root", pyproject = None):
    return struct(
        module_name = module_name,
        pyproject = pyproject,
        packages = ["other_pkg", "simple", "transitive_pkg"],
    )

def _configure(
        hub_name = "hub",
        dependency_groups = [],
        pyproject_toml = None,
        testonly = False,
        venv = ""):
    return mocks.tag(
        hub_name = hub_name,
        dependency_groups = dependency_groups,
        pyproject_toml = pyproject_toml,
        testonly = testonly,
        venv = venv,
    )

def _module(name = "root", is_root = True, configure = []):
    return mocks.module(name = name, is_root = is_root, configure = configure)

def _exposure(*modules, hubs = None, default_pyproject = None):
    failures = []
    got = hub_exposure(
        mocks.mctx(
            modules = list(modules),
            mock_files = {
                "other.toml": "[project]\ndependencies = [\"other-pkg\"]\n",
                "pyproject.toml": _PYPROJECT,
            },
        ),
        hubs = hubs or {"hub": _hub(pyproject = "pyproject.toml")},
        default_pyproject = default_pyproject,
        _fail = failures.append,
    )
    return got, failures

def _packages(got):
    return {hub: info.packages for hub, info in got.items()}

def _test_not_configured(env):
    got, failures = _exposure(_module())
    env.expect.that_collection(failures).contains_exactly([])
    env.expect.that_dict(got).contains_exactly({})

_tests.append(_test_not_configured)

def _test_configure(env):
    for groups, want in [
        (["*"], ["other_pkg", "simple"]),
        (["default"], ["simple"]),
        (["dev"], ["other_pkg"]),
        # `not-in-hub` is ignored
        (["group:test"], ["simple"]),
    ]:
        got, failures = _exposure(
            _module(configure = [_configure(dependency_groups = groups)]),
        )
        env.expect.where(groups = groups).that_collection(
            failures,
        ).contains_exactly([])
        env.expect.where(groups = groups).that_dict(
            _packages(got),
        ).contains_exactly({"hub": want})

_tests.append(_test_configure)

def _test_configure_all_packages(env):
    # Exposing all of the packages is the same as not configuring the hub, so
    # that e.g. the platform-specific packages stay public.
    got, failures = _exposure(_module(configure = [
        _configure(dependency_groups = ["default"]),
        _configure(dependency_groups = ["*", "transitive"]),
    ]))
    env.expect.that_collection(failures).contains_exactly([])
    env.expect.that_dict(got).contains_exactly({})

_tests.append(_test_configure_all_packages)

def _test_configure_combines_tags(env):
    got, failures = _exposure(_module(configure = [
        _configure(dependency_groups = ["default"]),
        _configure(dependency_groups = ["dev"]),
    ]))
    env.expect.that_collection(failures).contains_exactly([])
    env.expect.that_dict(_packages(got)).contains_exactly(
        {"hub": ["other_pkg", "simple"]},
    )

_tests.append(_test_configure_combines_tags)

def _test_configure_pyproject_precedence(env):
    # The tag wins over the `pip.parse` value.
    got, _ = _exposure(_module(configure = [
        _configure(pyproject_toml = "other.toml", dependency_groups = ["*"]),
    ]))
    env.expect.that_dict(_packages(got)).contains_exactly({"hub": ["other_pkg"]})

    # The `pip.default` value is used for the hubs of the root module.
    got, failures = _exposure(
        _module(configure = [_configure(dependency_groups = ["default"])]),
        hubs = {"hub": _hub()},
        default_pyproject = "pyproject.toml",
    )
    env.expect.that_collection(failures).contains_exactly([])
    env.expect.that_dict(_packages(got)).contains_exactly({"hub": ["simple"]})

_tests.append(_test_configure_pyproject_precedence)

def _test_configure_without_pyproject(env):
    # A tag without the dependency groups does not need a pyproject.toml and
    # does not limit the hub.
    got, failures = _exposure(
        _module(configure = [_configure()]),
        hubs = {"hub": _hub()},
    )
    env.expect.that_collection(failures).contains_exactly([])
    env.expect.that_dict(got).contains_exactly({})

_tests.append(_test_configure_without_pyproject)

def _test_configure_builder(env):
    # The `pyproject_toml` of a tag is used by the later tags of the hub.
    got, failures = _exposure(
        _module(configure = [
            _configure(pyproject_toml = "other.toml"),
            _configure(dependency_groups = ["default"]),
        ]),
        hubs = {"hub": _hub(pyproject = "pyproject.toml")},
    )
    env.expect.that_collection(failures).contains_exactly([])
    env.expect.that_dict(_packages(got)).contains_exactly({"hub": ["other_pkg"]})

    # The tags before it use the `pip.parse` value.
    got, failures = _exposure(
        _module(configure = [
            _configure(dependency_groups = ["default"]),
            _configure(pyproject_toml = "other.toml", dependency_groups = ["default"]),
        ]),
        hubs = {"hub": _hub(pyproject = "pyproject.toml")},
    )
    env.expect.that_collection(failures).contains_exactly([])
    env.expect.that_dict(_packages(got)).contains_exactly({"hub": ["other_pkg", "simple"]})

    # It is not used by the other modules.
    hubs = {"hub": _hub(module_name = "dep")}
    got, failures = _exposure(
        _module(configure = [_configure(hub_name = "hub", pyproject_toml = "other.toml")]),
        _module(
            name = "dep",
            is_root = False,
            configure = [_configure(hub_name = "hub", dependency_groups = ["default"])],
        ),
        hubs = hubs,
    )
    env.expect.that_str(got).equals(None)
    env.expect.that_collection(failures).contains_exactly([
        "pip.configure() for hub 'hub' selects the dependency groups [\"default\"], which need a pyproject.toml, set `pyproject_toml` on this or an earlier `pip.configure` or on `pip.parse`",
    ])

_tests.append(_test_configure_builder)

def _test_configure_module_precedence(env):
    hubs = {"hub": _hub(module_name = "dep", pyproject = "pyproject.toml")}

    # The owner of the hub can configure it.
    got, _ = _exposure(
        _module(),
        _module(
            name = "dep",
            is_root = False,
            configure = [_configure(dependency_groups = ["dev"])],
        ),
        hubs = hubs,
    )
    env.expect.that_dict(_packages(got)).contains_exactly({"hub": ["other_pkg"]})

    # The root module wins over the owner.
    got, _ = _exposure(
        _module(configure = [_configure(dependency_groups = ["default"])]),
        _module(
            name = "dep",
            is_root = False,
            configure = [_configure(dependency_groups = ["dev"])],
        ),
        hubs = hubs,
    )
    env.expect.that_dict(_packages(got)).contains_exactly({"hub": ["simple"]})

    # Other modules are ignored.
    got, _ = _exposure(
        _module(),
        _module(
            name = "other",
            is_root = False,
            configure = [_configure(dependency_groups = ["dev"])],
        ),
        hubs = hubs,
    )
    env.expect.that_dict(got).contains_exactly({})

_tests.append(_test_configure_module_precedence)

def _test_configure_errors(env):
    got, failures = _exposure(
        _module(configure = [_configure(hub_name = "missing")]),
    )
    env.expect.that_str(got).equals(None)
    env.expect.that_collection(failures).contains_exactly([
        "pip.configure() refers to unknown hub 'missing'. Available hubs: hub",
    ])

    got, failures = _exposure(
        _module(configure = [_configure(dependency_groups = ["*"])]),
        hubs = {"hub": _hub()},
    )
    env.expect.that_str(got).equals(None)
    env.expect.that_collection(failures).contains_exactly([
        "pip.configure() for hub 'hub' selects the dependency groups [\"*\"], which need a pyproject.toml, set `pyproject_toml` on this or an earlier `pip.configure` or on `pip.parse`",
    ])

    got, failures = _exposure(
        _module(configure = [_configure(dependency_groups = ["missing"])]),
    )
    env.expect.that_str(got).equals(None)
    env.expect.that_collection(failures).contains_exactly([
        "Unknown dependency group 'missing'. Available groups: default, group:dev, group:test",
    ])

_tests.append(_test_configure_errors)

def _test_configure_testonly(env):
    got, failures = _exposure(_module(configure = [
        _configure(dependency_groups = ["default"]),
        _configure(dependency_groups = ["dev", "test"], testonly = True),
    ]))
    env.expect.that_collection(failures).contains_exactly([])
    env.expect.that_dict(_packages(got)).contains_exactly({"hub": ["other_pkg", "simple"]})

    # `simple` is also selected by the non-testonly tag.
    env.expect.that_collection(got["hub"].testonly_packages).contains_exactly(["other_pkg"])

    got, _ = _exposure(_module(configure = [
        _configure(dependency_groups = ["*"], testonly = True),
    ]))
    env.expect.that_collection(got["hub"].testonly_packages).contains_exactly(["other_pkg", "simple"])

    # The hub that exposes all of the packages behaves as if it was not
    # configured, so the packages can't be made testonly.
    got, failures = _exposure(_module(configure = [
        _configure(dependency_groups = ["*", "transitive"], testonly = True),
    ]))
    env.expect.that_collection(failures).contains_exactly([
        "pip.configure() for hub 'hub' cannot use `testonly` when exposing all of the packages with [\"*\", \"transitive\"]",
    ])

    # The testonly packages need to be selected.
    got, failures = _exposure(_module(configure = [_configure(testonly = True)]))
    env.expect.that_str(got).equals(None)
    env.expect.that_collection(failures).contains_exactly([
        "pip.configure() for hub 'hub' uses `testonly`, which needs the `dependency_groups` of the testonly packages",
    ])

_tests.append(_test_configure_testonly)

def _test_configure_venvs(env):
    got, failures = _exposure(_module(configure = [
        _configure(venv = "dev", dependency_groups = ["dev"]),
        _configure(venv = "dev", dependency_groups = ["default"]),
        _configure(venv = "main", dependency_groups = ["default"]),
        _configure(venv = "all", dependency_groups = ["*", "transitive"]),
    ]))
    env.expect.that_collection(failures).contains_exactly([])

    # The hub itself is not configured.
    env.expect.that_dict(_packages(got)).contains_exactly({
        # A venv with all of the packages includes the transitive ones.
        "all": ["other_pkg", "simple", "transitive_pkg"],
        "dev": ["other_pkg", "simple"],
        "main": ["simple"],
    })
    env.expect.that_str(got["dev"].hub).equals("hub")
    env.expect.that_str(got["main"].hub).equals("hub")

_tests.append(_test_configure_venvs)

def _test_configure_venv_errors(env):
    hubs = {
        "hub": _hub(pyproject = "pyproject.toml"),
        "other": _hub(pyproject = "pyproject.toml"),
    }
    for configure, want in [
        ([_configure(venv = "other")], "pip.configure() venv 'other' conflicts with the hub of the same name"),
        ([_configure(venv = "pypi")], "pip.configure() venv name 'pypi' is reserved"),
        ([_configure(venv = "auto")], "pip.configure() venv name 'auto' is reserved"),
        ([_configure(venv = "dev", dependency_groups = ["*"]), _configure(hub_name = "other", venv = "dev")], "pip.configure() venv 'dev' is used with both hub 'hub' and hub 'other'"),
        ([_configure(venv = "dev")], "pip.configure() venv 'dev' needs the `dependency_groups` of its packages"),
        ([_configure(venv = "dev", testonly = True)], "pip.configure() does not support `testonly` for the venv 'dev', the packages are testonly only if they are testonly in the hub 'hub'"),
    ]:
        _, failures = _exposure(_module(configure = configure), hubs = hubs)
        env.expect.that_collection(failures).contains_exactly([want])

_tests.append(_test_configure_venv_errors)

def _test_configure_venv_with_pypi_hub(env):
    # A hub named `pypi` replaces the unified hub, which the venvs need. It
    # does not matter which hub the venv is for or which module has the hub
    # named `pypi`, because the root module can always rename it.
    for pypi_module in ["root", "dep"]:
        hubs = {
            "hub": _hub(pyproject = "pyproject.toml"),
            "pypi": _hub(module_name = pypi_module, pyproject = "pyproject.toml"),
        }
        for hub_name in ["hub", "pypi"]:
            got, failures = _exposure(
                _module(configure = [
                    _configure(hub_name = hub_name, venv = "dev", dependency_groups = ["dev"]),
                ]),
                hubs = hubs,
            )
            where = env.expect.where(hub_name = hub_name, pypi_module = pypi_module)
            where.that_str(got).equals(None)
            where.that_collection(failures).contains_exactly([
                "pip.configure() venv 'dev' of module 'root' needs the unified `@pypi` hub, which is not created, because module '{}' has a hub named 'pypi'. Rename the hub. If it belongs to another module, RULES_PYTHON_PYPI_HUB_RESERVED=1 renames it automatically, unless that module also uses pip.configure() for it".format(pypi_module),
            ])

    # The hub named `pypi` can still be configured itself.
    got, failures = _exposure(
        _module(configure = [
            _configure(hub_name = "pypi", dependency_groups = ["dev"]),
        ]),
        hubs = {
            "hub": _hub(pyproject = "pyproject.toml"),
            "pypi": _hub(pyproject = "pyproject.toml"),
        },
    )
    env.expect.that_collection(failures).contains_exactly([])
    env.expect.that_dict(_packages(got)).contains_exactly({"pypi": ["other_pkg"]})

_tests.append(_test_configure_venv_with_pypi_hub)

def _test_configure_venv_of_non_root_with_pypi_hub(env):
    # The other modules can't rename the hub named `pypi`, so their venvs are
    # ignored instead of failing the build of the root module.
    hubs = {
        "dep_hub": _hub(module_name = "dep", pyproject = "pyproject.toml"),
        "pypi": _hub(pyproject = "pyproject.toml"),
    }
    got, failures = _exposure(
        _module(configure = [
            _configure(hub_name = "pypi", dependency_groups = ["dev"]),
        ]),
        _module(name = "dep", is_root = False, configure = [
            # The ignored venv does not change the hub, e.g. its
            # `pyproject_toml` is not used by the tags that follow.
            _configure(hub_name = "dep_hub", venv = "dep_dev", dependency_groups = ["dev"], pyproject_toml = "other.toml"),
            # The hub of the module is still configured.
            _configure(hub_name = "dep_hub", dependency_groups = ["default"]),
        ]),
        hubs = hubs,
    )
    env.expect.that_collection(failures).contains_exactly([])
    env.expect.that_dict(_packages(got)).contains_exactly({
        "dep_hub": ["simple"],
        "pypi": ["other_pkg"],
    })

    # The venv cannot be used, so its other errors do not fail the build of
    # the root module either, e.g. a venv that is named like a hub of the root
    # module.
    _, failures = _exposure(
        _module(),
        _module(name = "dep", is_root = False, configure = [
            _configure(hub_name = "dep_hub", venv = "auto", dependency_groups = ["dev"]),
            _configure(hub_name = "dep_hub", venv = "tools", dependency_groups = ["dev"]),
        ]),
        hubs = hubs | {"tools": _hub()},
    )
    env.expect.that_collection(failures).contains_exactly([])

    # The errors are reported if the unified hub is there.
    _, failures = _exposure(
        _module(),
        _module(name = "dep", is_root = False, configure = [
            _configure(hub_name = "dep_hub", venv = "auto", dependency_groups = ["dev"]),
        ]),
        hubs = {"dep_hub": hubs["dep_hub"]},
    )
    env.expect.that_collection(failures).contains_exactly([
        "pip.configure() venv name 'auto' is reserved",
    ])

_tests.append(_test_configure_venv_of_non_root_with_pypi_hub)

def hub_exposure_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
