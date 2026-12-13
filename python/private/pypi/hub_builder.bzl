"""A hub repository builder for incrementally building the hub configuration."""

load("@pypackaging.bzl", "pypackaging")
load("//python/private:envsubst.bzl", "envsubst")
load("//python/private:full_version.bzl", "full_version")
load("//python/private:normalize_name.bzl", "normalize_name")
load("//python/private:repo_utils.bzl", "repo_utils")
load("//python/private:text_util.bzl", "render")
load("//python/private:version_label.bzl", "version_label")
load(":attrs.bzl", "use_isolated")
load(":hash.bzl", "hash")
load(":parse_requirements.bzl", "parse_requirements")
load(":parse_requirements_txt.bzl", "parse_requirements_txt")
load(":parse_whl_name.bzl", "parse_whl_name")
load(":pep508_env.bzl", "env")
load(":pep508_evaluate.bzl", "evaluate")
load(":pep508_requirement.bzl", "requirement")
load(":python_tag.bzl", "python_tag")
load(":requirements_files_by_platform.bzl", "requirements_files_by_platform")
load(":whl_config_setting.bzl", "whl_config_setting")
load(":whl_overrides.bzl", "encode_whl_patches")
load(":whl_repo_name.bzl", "pypi_repo_name", "whl_repo_name")

def _major_minor_version(version_str):
    ver = pypackaging.version.parse(version_str)
    return "{}.{}".format(ver.release[0], ver.release[1])

def hub_builder(
        *,
        name,
        module_name,
        config,
        whl_overrides,
        minor_mapping,
        available_interpreters,
        simpleapi_download_fn,
        logger,
        simpleapi_cache):
    """Return a hub builder instance

    Args:
        name: {type}`str`, the name of the hub.
        module_name: {type}`str`, the module name that has created the hub.
        config: The platform configuration.
        whl_overrides: {type}`dict[str, struct]` - per-wheel overrides.
        minor_mapping: {type}`dict[str, str]` the mapping between minor and full versions.
        available_interpreters: {type}`dict[str, Label]` The dictionary of available
            interpreters that have been registered using the `python` bzlmod extension.
            The keys are in the form `python_{snake_case_version}_host`. This is to be
            used during the `repository_rule` and must be always compatible with the host.
        simpleapi_download_fn: the function used to download from SimpleAPI.
        simpleapi_cache: the cache for the download results.
        logger: the logger for this builder.
    """

    # buildifier: disable=uninitialized
    self = struct(
        name = name,
        module_name = module_name,

        # public methods, keep sorted and to minimum
        build = lambda: _build(self),
        pip_parse = lambda *a, **k: _pip_parse(self, *a, **k),

        # Build output related

        # The set of package names to expose. Dict acting as set
        # dict[str package, None]
        _exposed_packages = {},  # modified by _add_exposed_packages
        # Map of the per-package aliases.
        # The nested dict is a dict acting as a set.
        # dict[str whl_name, dict[str alias_name, bool]]
        _extra_aliases = {},  # modified by _add_extra_aliases
        # dict[str group_name, list[str]]
        _group_map = {},  # modified by _add_group_map
        # Mapping of whl_library repo names and their kwargs.
        # dict[str repo_name, dict[str, object] kwargs]
        _whl_libraries = {},  # modified by _add_whl_library
        # Map of repos and their config settings, and repo the config
        # setting originated from.
        # dict[str whl_name, dict[str config_setting, str repo_name]]
        _whl_map = {},  # modified by _add_whl_library
        # The versions of each package that are pinned in the lock files of
        # all platforms, an empty string for a version that is not known. The
        # nested dict is a dict acting as a set.
        # dict[str whl_name, dict[str version, None]]
        _whl_versions = {},  # modified by _add_whl_library and _add_pinned
        # The known wheel file names of each package that are pinned in the
        # lock files of all platforms. The nested dict is a dict acting as a
        # set.
        # dict[str whl_name, dict[str filename, None]]
        _whl_files = {},  # modified by _add_whl_library and _add_pinned
        # The versions of each package that have no known wheel file name,
        # e.g. of a wheel built from an sdist, an empty string for a version
        # that is not known. The nested dict is a dict acting as a set.
        # dict[str whl_name, dict[str version, None]]
        _whl_built_versions = {},  # modified by _add_whl_library and _add_pinned
        # The Python versions that are ignored, e.g. because there is no
        # host interpreter for them.
        # list[str]
        _skipped_python_versions = [],  # modified by _pip_parse

        # Internal

        # dict[str python_version, dict[str platform, PlatformInfo]]
        # where `PlatformInfo` is from `_platforms()`
        _platforms = {},
        # Supplemental index of `_group_map`
        # dict[str whl_name, str group_name]
        _group_name_by_whl = {},
        # Functions to download according to the config
        # dict[str python_version, callable]
        _get_index_urls = {},
        # Tells whether to use the downloader for a package.
        # dict[str python_version, dict[str package_name, bool use_downloader]]
        _use_downloader = {},
        _simpleapi_cache = simpleapi_cache,

        # Instance constants passed in by callers
        _config = config,
        _whl_overrides = whl_overrides,
        _logger = logger,
        _minor_mapping = minor_mapping,
        _available_interpreters = available_interpreters,
        _simpleapi_download_fn = simpleapi_download_fn,
    )

    # buildifier: enable=uninitialized
    return self

### PUBLIC methods

def _build(self):
    ret = struct(
        whl_map = {},
        group_map = {},
        extra_aliases = {},
        exposed_packages = [],
        whl_libraries = {},
        whl_versions = {},
        whl_files = {},
        whl_built_versions = {},
        is_partial = True,
    )
    if self._logger.failed():
        return ret

    whl_map = {}
    for key, settings in self._whl_map.items():
        for setting, repo in settings.items():
            whl_map.setdefault(key, {}).setdefault(repo, []).append(setting)

    return struct(
        # The config settings for matching repo spokes.
        # dict[str repo_name, dict[str repo_name, list[str]]]
        whl_map = whl_map,
        # Maps a wheel to a list of groups
        # dict[str group_name, list[str]]
        group_map = self._group_map,
        # The per-package aliases for the hub to create.
        # dict[str package, list[str]]
        extra_aliases = {
            whl: sorted(aliases)
            for whl, aliases in self._extra_aliases.items()
        },
        # The list of exposed packages in the hub.
        # list[str]
        exposed_packages = sorted(self._exposed_packages),

        # Mapping of whl_library repo names and their kwargs.
        # dict[str repo_name, dict[str, object] kwargs]
        whl_libraries = self._whl_libraries,
        # The pinned versions of each package, an empty string for a version
        # that is not known.
        # dict[str whl_name, list[str]]
        whl_versions = {
            whl: sorted(versions)
            for whl, versions in self._whl_versions.items()
        },
        # The pinned wheel file names of each package.
        # dict[str whl_name, list[str]]
        whl_files = {
            whl: sorted(files)
            for whl, files in self._whl_files.items()
        },
        # The pinned versions of each package without a known wheel file
        # name, an empty string for a version that is not known.
        # dict[str whl_name, list[str]]
        whl_built_versions = {
            whl: sorted(versions)
            for whl, versions in self._whl_built_versions.items()
        },
        # Whether a part of the hub was skipped, e.g. a Python version without
        # a host interpreter, so that the hub may have more packages.
        # bool
        is_partial = bool(self._skipped_python_versions),
    )

def _pip_parse(self, module_ctx, pip_attr, default_envsubst = [], python_version = None):
    python_version = python_version or pip_attr.python_version
    if python_version in self._platforms:
        fail((
            "Duplicate pip python version '{version}' for hub " +
            "'{hub}' in module '{module}': the Python versions " +
            "used for a hub must be unique"
        ).format(
            hub = self.name,
            module = self.module_name,
            version = python_version,
        ))

    full_python_version = full_version(
        version = python_version,
        minor_mapping = self._minor_mapping,
        fail_on_err = False,
    )
    if not full_python_version:
        # NOTE @aignas 2025-11-18: If the python version is not present in our
        # minor_mapping, then we will not register any packages and then the
        # select in the hub repository will fail, which will prompt the user to
        # configure the toolchain correctly and move forward.
        self._logger.info(lambda: (
            "Ignoring pip python version '{version}' for hub " +
            "'{hub}' in module '{module}' because there is no registered " +
            "toolchain for it."
        ).format(
            hub = self.name,
            module = self.module_name,
            version = python_version,
        ))
        self._skipped_python_versions.append(python_version)
        return

    if (pip_attr.python_interpreter_target == None and
        not pip_attr.python_interpreter and
        not _find_host_interpreter_name(
            python_version = python_version,
            full_python_version = full_python_version,
            available_interpreters = self._available_interpreters,
        )):
        # The version has a toolchain, but none of its interpreters runs on
        # this host, e.g. there is no CPython build for this os and cpu. Treat
        # it like a version missing from minor_mapping instead of failing the
        # extension, which would also take down every other version and hub,
        # including ones this host can use.
        self._logger.info(lambda: (
            "Ignoring pip python version '{version}' for hub " +
            "'{hub}' in module '{module}' because there is no " +
            "interpreter for it that runs on this host."
        ).format(
            hub = self.name,
            module = self.module_name,
            version = python_version,
        ))
        self._skipped_python_versions.append(python_version)
        return

    _set_get_index_urls(self, module_ctx, pip_attr, default_envsubst, python_version)
    self._platforms[python_version] = _platforms(
        module_ctx,
        python_version = full_python_version,
        config = self._config,
        target_platforms = pip_attr.target_platforms or ["{os}_{arch}"],
    )
    _add_group_map(self, pip_attr.experimental_requirement_cycles)
    _add_extra_aliases(self, pip_attr.extra_hub_aliases)
    _create_whl_repos(
        self,
        module_ctx,
        pip_attr = pip_attr,
        python_version = python_version,
        full_python_version = full_python_version,
        enable_pipstar_extract = bool(
            self._config.enable_pipstar_extract or
            self._get_index_urls.get(python_version),
        ),
    )

### end of PUBLIC methods
### setters for build outputs

def _add_exposed_packages(self, exposed_packages):
    """Add packages that are exposed.

    Args:
        self: implicitly added
        exposed_packages: {type}`dict[str package, None]` a dict acting as
            a set. The set of packages that should be exposed.
    """
    if self._exposed_packages:
        intersection = {}
        for pkg in exposed_packages:
            if pkg not in self._exposed_packages:
                continue
            intersection[pkg] = None
        self._exposed_packages.clear()
        exposed_packages = intersection

    self._exposed_packages.update(exposed_packages)

def _add_group_map(self, group_map):
    """Adds a group mapping for cycle breaking.

    Args:
        self: implicitly added.
        group_map: {type}`dict[str name, list[str]]`
    """

    # TODO @aignas 2024-04-05: how do we support different requirement
    # cycles for different abis/oses? For now we will need the users to
    # assume the same groups across all versions/platforms until we start
    # using an alternative cycle resolution strategy.
    group_map = {
        name: [normalize_name(whl_name) for whl_name in whls]
        for name, whls in group_map.items()
    }
    self._group_map.clear()
    self._group_name_by_whl.clear()

    self._group_map.update(group_map)
    self._group_name_by_whl.update({
        whl_name: group_name
        for group_name, group_whls in self._group_map.items()
        for whl_name in group_whls
    })

def _add_extra_aliases(self, extra_hub_aliases):
    """Adds per-package aliases to the hub.

    Args:
        self: Implicitly added
        extra_hub_aliases: {type}`dict[str package, list[str]]` Alias target
            names to add to a package's hub BUILD file.
    """
    for whl_name, aliases in extra_hub_aliases.items():
        self._extra_aliases.setdefault(whl_name, {}).update(
            {alias: True for alias in aliases},
        )

def _diff_dict(first, second):
    """A simple utility to shallow compare dictionaries.

    Args:
        first: The first dictionary to compare.
        second: The second dictionary to compare.

    Returns:
        A dictionary containing the differences, with keys "common", "different",
        "extra", and "missing", or None if the dictionaries are identical.
    """
    missing = {}
    extra = {
        key: value
        for key, value in second.items()
        if key not in first
    }
    common = {}
    different = {}

    for key, value in first.items():
        if key not in second:
            missing[key] = value
        elif value == second[key]:
            common[key] = value
        else:
            different[key] = (value, second[key])

    if missing or extra or different:
        return {
            "common": common,
            "different": different,
            "extra": extra,
            "missing": missing,
        }
    else:
        return None

def _add_whl_library(self, *, python_version, whl, repo):
    """Add a whl_library and kwargs to call it with for the hub.

    Args:
        self: implicitly added
        python_version: {type}`str` the python version to assume
        whl: struct from `_whl_library_args()`
        repo: struct from `_whl_repo`
    """
    if repo == None:
        # NOTE @aignas 2025-07-07: we guard against an edge-case where there
        # are more platforms defined than there are wheels for and users
        # disallow building from sdist.
        return

    # TODO @aignas 2025-06-29: we should not need the version in the repo_name if
    # we are using pipstar and we are downloading the wheel using the downloader
    #
    # However, for that we should first have a different way to reference closures with
    # extras. For example, if some package depends on `foo[extra]` and another depends on
    # `foo`, we should have 2 py_library targets.
    repo_name = "{}_{}_{}".format(self.name, version_label(python_version), repo.repo_name)

    if repo_name in self._whl_libraries:
        diff = _diff_dict(self._whl_libraries[repo_name], repo.args)
        if diff:
            self._logger.fail(lambda: (
                "Attempting to create a duplicate library {repo_name} for {whl_name} with different arguments. Already existing declaration has:\n".format(
                    repo_name = repo_name,
                    whl_name = whl.name,
                ) + "\n".join([
                    "    {}: {}".format(key, render.indent(render.dict(value)).lstrip())
                    for key, value in diff.items()
                    if value
                ])
            ))
            return
    self._whl_libraries[repo_name] = repo.args

    mapping = self._whl_map.setdefault(whl.name, {})
    if repo.config_setting in mapping and mapping[repo.config_setting] != repo_name:
        fail(
            "attempting to override an existing repo '{}' for config setting '{}' with a new repo '{}'".format(
                mapping[repo.config_setting],
                repo.config_setting,
                repo_name,
            ),
        )
    else:
        mapping[repo.config_setting] = repo_name
        filename = repo.args.get("filename", "")
        _add_pinned(
            self,
            whl.name,
            version = _whl_version(repo.args),
            filename = filename if filename.endswith(".whl") else "",
        )

def _add_pinned(self, whl_name, *, version, filename = ""):
    """Record a pinned version and wheel file of a package.

    Args:
        self: the builder.
        whl_name: {type}`str` the normalized name of the package.
        version: {type}`str` the version, empty if it is not known.
        filename: {type}`str` the wheel file name, empty if it is not known,
            e.g. for a wheel that is built from an sdist.
    """
    self._whl_versions.setdefault(whl_name, {})[version] = None
    if filename:
        self._whl_files.setdefault(whl_name, {})[filename] = None
    else:
        self._whl_built_versions.setdefault(whl_name, {})[version] = None

def _add_pinned_from_lock_files(self, module_ctx, pip_attr):
    """Record the pinned packages of all platforms, for checking the overrides.

    The requirements of the hub are only for its target platforms, but the
    `pip.override` tags may be for the packages and the wheels of the other
    platforms that are pinned in the same lock files.

    Args:
        self: the builder.
        module_ctx: {type}`module_ctx`.
        pip_attr: {type}`struct` the `pip.parse` tag.
    """
    if pip_attr.uv_lock and getattr(self._config, "toml_decode", None):
        uv_lock = self._config.toml_decode(module_ctx.read(pip_attr.uv_lock))
        for pkg in uv_lock.get("package", []):
            source = pkg.get("source") or {}
            if "version" not in pkg and ("editable" in source or "virtual" in source):
                # A local workspace member.
                continue

            whl_name = normalize_name(pkg["name"])
            version = pkg.get("version", "")
            wheels = pkg.get("wheels", [])
            for wheel in wheels:
                url = wheel.get("url") or wheel.get("path") or wheel.get("filename") or ""
                _add_pinned(self, whl_name, version = version, filename = url.rpartition("/")[2])
            if pkg.get("sdist") or not wheels:
                _add_pinned(self, whl_name, version = version)

    files = [
        pip_attr.requirements_lock,
        pip_attr.requirements_linux,
        pip_attr.requirements_darwin,
        pip_attr.requirements_windows,
    ] + (pip_attr.requirements_by_platform or {}).keys()
    for file in files:
        if not file:
            continue

        for _, line in parse_requirements_txt(module_ctx.read(file)).requirements:
            req = requirement(line)
            _add_pinned(self, req.name_, version = req.version)

def _whl_version(args):
    """Get the version of a package from the `whl_library` args.

    Args:
        args: {type}`dict[str, object]` the `whl_library` kwargs.

    Returns:
        {type}`str` the version of the wheel file or of the pinned
        requirement, an empty string if it is not known, e.g. for a VCS
        requirement.
    """
    filename = args.get("filename", "")
    if filename.endswith(".whl"):
        return parse_whl_name(filename).version

    line = args.get("requirement", "")
    if not line:
        return ""

    # A VCS or URL requirement has no pinned version.
    return requirement(line).version

### end of setters, below we have various functions to implement the public methods

def _set_get_index_urls(self, mctx, pip_attr, default_envsubst, python_version):
    if "*" in pip_attr.simpleapi_skip:
        # The SimpleAPI is not used for any of the packages.
        return

    # Combine default_envsubst and pip_attr.envsubst without duplications.
    combined_envsubst = {k: True for k in default_envsubst + pip_attr.envsubst}.keys()

    # Resolve the index URL through envsubst so the ``$VAR`` / ``${VAR:-default}``
    # form is honored when deciding whether the experimental index-url mode is
    # active. Without this, an unsubstituted template like ``$RULES_PYTHON_PIP_INDEX_URL``
    # is treated as truthy and the mode is forced on, even when the env var
    # would expand to the empty string.
    default_index_url = envsubst(
        pip_attr.experimental_index_url,
        combined_envsubst,
        mctx.getenv,
    ) or self._config.index_url
    default_extra_index_urls = pip_attr.experimental_extra_index_urls or []

    self._use_downloader.setdefault(python_version, {}).update({
        normalize_name(s): False
        for s in pip_attr.simpleapi_skip
    })
    self._get_index_urls[python_version] = lambda ctx, distributions, *, index_url = None, extra_index_urls = None: self._simpleapi_download_fn(
        ctx,
        attr = struct(
            index_url = envsubst(
                _select_default_index(index_url, default_index_url).rstrip("/"),
                combined_envsubst,
                mctx.getenv,
            ),
            extra_index_urls = [
                x.rstrip("/")
                for x in (extra_index_urls or default_extra_index_urls)
            ],
            index_url_overrides = pip_attr.experimental_index_url_overrides or {},
            sources = {
                d: versions
                for d, versions in distributions.items()
                if _use_downloader(self, python_version, d)
            },
            envsubst = combined_envsubst,
            # Auth related info
            netrc = self._config.netrc or pip_attr.netrc,
            auth_patterns = self._config.auth_patterns or pip_attr.auth_patterns,
        ),
        cache = self._simpleapi_cache,
        parallel_download = pip_attr.parallel_download,
    )

def _select_default_index(index, default):
    # We will use the value from the requirements file by default
    index = (index or default).rstrip("/")
    default = default.rstrip("/")

    # If the default is set to something else than the public mirror, use that
    return index if default == "https://pypi.org/simple" else default

def _host_interpreter_name(python_version):
    return "python_{}_host".format(python_version.replace(".", "_"))

def _find_host_interpreter_name(
        *,
        python_version,
        full_python_version,
        available_interpreters):
    for version_str in [
        python_version,
        full_python_version,
        _major_minor_version(python_version),
    ]:
        name = _host_interpreter_name(version_str)
        if name in available_interpreters:
            return name
    return None

def _detect_interpreter(self, pip_attr, python_version, full_python_version):
    python_interpreter_target = pip_attr.python_interpreter_target
    if python_interpreter_target == None and not pip_attr.python_interpreter:
        python_name = _find_host_interpreter_name(
            python_version = python_version,
            full_python_version = full_python_version,
            available_interpreters = self._available_interpreters,
        )
        if not python_name:
            fail((
                "Unable to find interpreter for pip hub '{hub_name}' for " +
                "python_version={version}: Make sure a corresponding " +
                '`python.toolchain(python_version="{version}")` call exists.' +
                "Expected to find {python_name} among registered versions:\n  {labels}"
            ).format(
                hub_name = self.name,
                version = python_version,
                python_name = _host_interpreter_name(python_version),
                labels = "  \n".join(self._available_interpreters),
            ))
        python_interpreter_target = self._available_interpreters[python_name]

    return struct(
        target = python_interpreter_target,
        path = pip_attr.python_interpreter,
    )

def _platforms(module_ctx, *, python_version, config, target_platforms):
    platforms = {}
    python_version = pypackaging.version.parse(python_version)

    if "*" in target_platforms:
        # All of the configured platforms.
        target_platforms = []

    target_platforms = sorted({
        p.format(
            os = repo_utils.get_platforms_os_name(module_ctx),
            arch = repo_utils.get_platforms_cpu_name(module_ctx),
        ): None
        for p in target_platforms
    })

    for platform, values in config.platforms.items():
        if target_platforms and platform not in target_platforms:
            continue

        # TODO @aignas 2025-07-07: this is probably doing the parsing of the version too
        # many times.
        abi = "{}{}{}.{}".format(
            python_tag(values.env["implementation_name"]),
            python_version.release[0],
            python_version.release[1],
            python_version.release[2],
        )
        key = "{}_{}".format(abi, platform)

        env_ = env(
            env = values.env,
            os = values.os_name,
            arch = values.arch_name,
            python_version = pypackaging.version.to_string(python_version),
        )

        if values.marker and not evaluate(values.marker, env = env_):
            continue

        platforms[key] = struct(
            env = env_,
            triple = "{}_{}_{}".format(abi, values.os_name, values.arch_name),
            whl_abi_tags = [
                v.format(
                    major = python_version.release[0],
                    minor = python_version.release[1],
                )
                for v in values.whl_abi_tags
            ],
            whl_platform_tags = values.whl_platform_tags,
        )
    return platforms

def _create_whl_repos(
        self,
        module_ctx,
        *,
        pip_attr,
        python_version,
        full_python_version,
        enable_pipstar_extract = False):
    """create all of the whl repositories

    Args:
        self: the builder.
        module_ctx: {type}`module_ctx`.
        pip_attr: {type}`struct` - the struct that comes from the tag class iteration.
        python_version: {type}`str` - the resolved python version for this pip.parse call.
        full_python_version: {type}`str` - the full X.Y.Z python version.
        enable_pipstar_extract: {type}`bool` - enable the pipstar extraction or not.
    """
    logger = self._logger
    platforms = self._platforms[python_version]
    _add_pinned_from_lock_files(self, module_ctx, pip_attr)
    requirements_by_platform = parse_requirements(
        module_ctx,
        requirements_by_platform = requirements_files_by_platform(
            requirements_by_platform = pip_attr.requirements_by_platform,
            requirements_linux = pip_attr.requirements_linux,
            requirements_lock = pip_attr.requirements_lock,
            requirements_osx = pip_attr.requirements_darwin,
            requirements_windows = pip_attr.requirements_windows,
            uv_lock = pip_attr.uv_lock,
            extra_pip_args = pip_attr.extra_pip_args,
            platforms = sorted(platforms),  # here we only need keys
            python_version = full_python_version,
            logger = logger,
        ),
        uv_lock = pip_attr.uv_lock,
        platforms = platforms,
        extra_pip_args = pip_attr.extra_pip_args,
        get_index_urls = self._get_index_urls.get(python_version),
        toml_decode = getattr(self._config, "toml_decode", None),
        logger = logger,
    )

    _add_exposed_packages(self, {
        whl.name: None
        for whl in requirements_by_platform
        if whl.is_exposed
    })

    whl_modifications = {}
    if pip_attr.whl_modifications != None:
        for mod, whl_name in pip_attr.whl_modifications.items():
            whl_modifications[normalize_name(whl_name)] = mod

    common_args = _common_args(
        self,
        module_ctx,
        pip_attr = pip_attr,
    )

    interpreter = _detect_interpreter(
        self,
        pip_attr,
        python_version,
        full_python_version,
    )

    for whl in requirements_by_platform:
        whl_library_args = common_args | _whl_library_args(
            self,
            whl = whl,
            whl_modifications = whl_modifications,
        )
        for src in whl.srcs:
            repo = _whl_repo(
                src = src,
                index_url = whl.index_url,
                whl_library_args = whl_library_args,
                download_only = pip_attr.download_only,
                netrc = self._config.netrc or pip_attr.netrc,
                use_downloader = src.url and _use_downloader(self, python_version, whl.name),
                auth_patterns = self._config.auth_patterns or pip_attr.auth_patterns,
                python_version = _major_minor_version(python_version),
                is_multiple_versions = whl.is_multiple_versions,
                interpreter = interpreter,
                enable_pipstar_extract = enable_pipstar_extract,
            )
            _add_whl_library(
                self,
                python_version = python_version,
                whl = whl,
                repo = repo,
            )

def _common_args(self, module_ctx, *, pip_attr):
    # Construct args separately so that the lock file can be smaller and does not include unused
    # attrs.
    whl_library_args = dict(
        dep_template = "@{}//{{name}}:{{target}}".format(self.name),
        config_load = "@{}//:config.bzl".format(self.name),
    )
    maybe_args = dict(
        # The following values are safe to omit if they have false like values
        add_libdir_to_library_search_path = pip_attr.add_libdir_to_library_search_path,
        download_only = pip_attr.download_only,
        enable_implicit_namespace_pkgs = pip_attr.enable_implicit_namespace_pkgs,
        environment = pip_attr.environment,
        envsubst = pip_attr.envsubst,
        pip_data_exclude = pip_attr.pip_data_exclude,
    )

    whl_library_args.update({k: v for k, v in maybe_args.items() if v})
    maybe_args_with_default = dict(
        # The following values have defaults next to them
        isolated = (use_isolated(module_ctx, pip_attr), True),
        quiet = (pip_attr.quiet, True),
        timeout = (pip_attr.timeout, 600),
    )
    whl_library_args.update({
        k: v
        for k, (v, default) in maybe_args_with_default.items()
        if v != default
    })
    return whl_library_args

def _whl_library_args(self, *, whl, whl_modifications):
    group_name = self._group_name_by_whl.get(whl.name)
    group_deps = self._group_map.get(group_name, [])

    # Construct args separately so that the lock file can be smaller and does not include unused
    # attrs.
    whl_library_args = dict(
        dep_template = "@{}//{{name}}:{{target}}".format(self.name),
    )
    maybe_args = dict(
        # The following values are safe to omit if they have false like values
        annotation = whl_modifications.get(whl.name),
        group_deps = group_deps,
        group_name = group_name,
        whl_patches = encode_whl_patches(self._whl_overrides.get(whl.name, {})),
    )

    whl_library_args.update({k: v for k, v in maybe_args.items() if v})
    return whl_library_args

def _whl_repo(
        *,
        src,
        whl_library_args,
        index_url,
        is_multiple_versions,
        download_only,
        netrc,
        auth_patterns,
        python_version,
        use_downloader,
        interpreter,
        enable_pipstar_extract = False):
    args = dict(whl_library_args)
    args["requirement"] = src.requirement_line
    is_whl = src.filename.endswith(".whl")

    if src.extra_pip_args and not is_whl:
        # pip is not used to download wheels and the python
        # `whl_library` helpers are only extracting things, however
        # for sdists, they will be built by `pip`, so we still
        # need to pass the extra args there, so only pop this for whls
        args["extra_pip_args"] = src.extra_pip_args

    if not (enable_pipstar_extract and is_whl):
        if interpreter.path:
            args["python_interpreter"] = interpreter.path
        if interpreter.target:
            args["python_interpreter_target"] = interpreter.target

    if not src.url or (not is_whl and download_only):
        if download_only and use_downloader:
            # If the user did not allow using sdists and we are using the downloader
            # and we are not using simpleapi_skip for this
            return None
        else:
            # Fallback to a pip-installed wheel
            target_platforms = src.target_platforms if is_multiple_versions else []
            return struct(
                repo_name = pypi_repo_name(
                    normalize_name(src.distribution),
                    *target_platforms
                ),
                args = args,
                config_setting = whl_config_setting(
                    version = python_version,
                    target_platforms = target_platforms or None,
                ),
            )

    # This is no-op because pip is not used to download the wheel.
    args.pop("download_only", None)

    if netrc:
        args["netrc"] = netrc
    if auth_patterns:
        args["auth_patterns"] = auth_patterns
    if index_url:
        args["index_url"] = index_url

    args["urls"] = [src.url]

    # The digest is always passed in the SRI format that the bazel downloader
    # supports. It may be empty if the digest uses a hash algorithm that
    # cannot be expressed as SRI (e.g. `md5`), in which case `whl_library`
    # will download without verification and warn.
    args["integrity"] = hash.integrity(src.digest)
    args["filename"] = src.filename

    # TODO @aignas 2025-11-02: once we have pipstar enabled we can add extra
    # targets to each hub for each extra combination and solve this more cleanly as opposed to
    # duplicating whl_library repositories.
    target_platforms = src.target_platforms if is_multiple_versions else []

    return struct(
        repo_name = whl_repo_name(src.filename, src.digest, *target_platforms),
        args = args,
        config_setting = whl_config_setting(
            version = python_version,
            target_platforms = src.target_platforms,
        ),
    )

def _use_downloader(self, python_version, whl_name):
    return self._use_downloader.get(python_version, {}).get(
        normalize_name(whl_name),
        self._get_index_urls.get(python_version) != None,
    )
