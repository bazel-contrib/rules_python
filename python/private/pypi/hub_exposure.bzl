"""Compute the packages exposed by the hubs configured with `pip.configure`."""

load("//python/private:pyproject_utils.bzl", "read_pyproject")
load(":dependency_groups.bzl", "select_dependency_groups")

_VENV_NEEDS_UNIFIED_HUB = (
    "pip.configure() venv '{venv}' of module '{module}' needs the unified " +
    "`@pypi` hub, which is not created, because module '{pypi_module}' has " +
    "a hub named 'pypi'. Rename the hub. If it belongs to another module, " +
    "RULES_PYTHON_PYPI_HUB_RESERVED=1 renames it automatically, unless " +
    "that module also uses pip.configure() for it"
)

def hub_exposure(module_ctx, *, hubs, default_pyproject = None, _fail = fail):
    """Compute the packages exposed by the hubs configured with `pip.configure`.

    Args:
        module_ctx: {type}`module_ctx` the module context.
        hubs: {type}`dict[str, struct]` the hubs by name. Each struct has:
            * `module_name`: {type}`str` the module that created the hub.
            * `pyproject`: {type}`Label | None` from `pip.parse`.
            * `packages`: {type}`list[str]` the normalized names of all
              packages in the hub.
        default_pyproject: {type}`Label | None` from `pip.default`, only used
            for the hubs of the root module.
        _fail: {type}`callable` the failure function, mainly for testing.

    Returns:
        {type}`dict[str, struct] | None` the configured hubs and venvs mapped
        to a struct with:
          * `hub`: {type}`str` the hub that provides the packages. For a venv
            this is different from the key.
          * `packages`: {type}`list[str]` the sorted packages that the hub
            exposes.
          * `testonly_packages`: {type}`list[str]` the sorted packages whose
            aliases are testonly. A package is testonly only if all of the
            tags that select it are testonly.

        The hubs that are not configured or that expose all of their packages
        are not included, so that they behave the same. Returns `None` on
        failure.

        A venv is a named selection of the packages of a hub that is used
        through the unified `@pypi` hub.
    """

    # The root module wins over the owner of the hub when both configure it.
    root_modules = [mod for mod in module_ctx.modules if mod.is_root]
    root_name = root_modules[0].name if root_modules else None
    root_configured = {}
    for mod in root_modules:
        for tag in mod.tags.configure:
            if tag.venv in ("", tag.hub_name) and tag.dependency_groups:
                root_configured[tag.hub_name] = None

    configured = {}
    exposes_all = {}
    for mod in module_ctx.modules:
        # The tags of a module are applied in order like a builder: a tag
        # without a `pyproject_toml` uses the last one set for the hub.
        last_pyproject = {}
        for tag in mod.tags.configure:
            hub = tag.hub_name
            if hub not in hubs:
                _fail("pip.configure() refers to unknown hub '{}'. Available hubs: {}".format(
                    hub,
                    ", ".join(sorted(hubs)),
                ))
                return None

            info = hubs[hub]
            venv = tag.venv or hub
            if not mod.is_root and mod.name != info.module_name:
                # Only the root module and the module that created the hub can
                # configure it.
                continue
            if venv == hub and not mod.is_root and hub in root_configured:
                continue
            if venv != hub and "pypi" in hubs:
                # A hub named `pypi` takes the place of the unified hub, so
                # there is nothing to select the venv with.
                msg = _VENV_NEEDS_UNIFIED_HUB.format(
                    venv = venv,
                    module = mod.name,
                    pypi_module = hubs["pypi"].module_name,
                )
                if mod.is_root:
                    _fail(msg)
                    return None

                # Only the root module can rename the hub or set the
                # environment variable, so the venvs of the other modules
                # can't fail the build. The tag is ignored before anything
                # of it is used, so that it does not change the hub either.
                print("WARNING: ignoring the venv: " + msg)  # buildifier: disable=print
                continue
            if venv != hub:
                err = _venv_error(venv, hub, hubs = hubs, configured = configured, testonly = tag.testonly)
                if err:
                    _fail(err)
                    return None

            if tag.pyproject_toml:
                last_pyproject[hub] = tag.pyproject_toml
            if not tag.dependency_groups:
                # The tag does not select any packages.
                if tag.testonly:
                    _fail("pip.configure() for hub '{}' uses `testonly`, which needs the `dependency_groups` of the testonly packages".format(hub))
                    return None
                if venv != hub:
                    _fail("pip.configure() venv '{}' needs the `dependency_groups` of its packages".format(venv))
                    return None
                continue

            pyproject = last_pyproject.get(hub) or info.pyproject
            if not pyproject and info.module_name == root_name:
                pyproject = default_pyproject
            if not pyproject:
                _fail("pip.configure() for hub '{}' selects the dependency groups {}, which need a pyproject.toml, set `pyproject_toml` on this or an earlier `pip.configure` or on `pip.parse`".format(
                    hub,
                    tag.dependency_groups,
                ))
                return None

            selection = select_dependency_groups(
                read_pyproject(module_ctx, pyproject),
                tag.dependency_groups,
                _fail = _fail,
            )
            if selection == None:
                return None
            packages = selection.packages
            if selection.all and venv != hub:
                packages = info.packages
            elif selection.all:
                if tag.testonly:
                    _fail("pip.configure() for hub '{}' cannot use `testonly` when exposing all of the packages with {}".format(hub, tag.dependency_groups))
                    return None
                exposes_all[hub] = None

            # Multiple tags for the same hub or venv are combined.
            exposed = configured.setdefault(venv, struct(hub = hub, packages = {})).packages
            for name in packages:
                # The pyproject.toml may list packages that are not in the hub,
                # e.g. tools that are not locked.
                if name in info.packages:
                    exposed[name] = exposed.get(name, True) and tag.testonly

    return {
        name: struct(
            hub = info.hub,
            packages = sorted(info.packages),
            testonly_packages = sorted([pkg for pkg, testonly in info.packages.items() if testonly]),
        )
        for name, info in configured.items()
        if name not in exposes_all
    }

def _venv_error(venv, hub, *, hubs, configured, testonly):
    if venv in hubs:
        return "pip.configure() venv '{}' conflicts with the hub of the same name".format(venv)

    # `pypi` is the unified hub and `auto` is the default value of the
    # `//python/config_settings:venv` flag.
    if venv in ("pypi", "auto"):
        return "pip.configure() venv name '{}' is reserved".format(venv)

    if venv in configured and configured[venv].hub != hub:
        return "pip.configure() venv '{}' is used with both hub '{}' and hub '{}'".format(
            venv,
            configured[venv].hub,
            hub,
        )
    if testonly:
        return "pip.configure() does not support `testonly` for the venv '{}', the packages are testonly only if they are testonly in the hub '{}'".format(venv, hub)
    return None
