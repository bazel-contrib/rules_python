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
load(":labels.bzl", "group_member_error", "group_members", "group_name_by_package")
load(":parse_requirements.bzl", "parse_requirements")
load(":pep508_env.bzl", "env")
load(":pep508_evaluate.bzl", "evaluate")
load(":pep508_requirement.bzl", "requirement", "strip_extras")
load(":python_tag.bzl", "python_tag")
load(":requirements_files_by_platform.bzl", "requirements_files_by_platform")
load(":urllib.bzl", "urllib")
load(":whl_config_setting.bzl", "whl_config_setting")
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
        # The package that each whl_library repo is for.
        # dict[str repo_name, str whl_name]
        _whl_library_packages = {},  # modified by _add_whl_library
        # Map of repos and their config settings, and repo the config
        # setting originated from.
        # dict[str whl_name, dict[str config_setting, str repo_name]]
        _whl_map = {},  # modified by _add_whl_library
        # The kinds of the lock files used by the `pip.parse` calls, either
        # `uv_lock` or `requirements`. Dict acting as set.
        # dict[str kind, None]
        _lock_kinds = {},  # modified by _pip_parse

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
        deps_without_extras = False,
        group_map = {},
        extra_aliases = {},
        exposed_packages = [],
        whl_libraries = {},
        target_platforms = {},
    )
    if self._logger.failed():
        return ret

    whl_map = {}
    for key, settings in self._whl_map.items():
        for setting, repo in settings.items():
            whl_map.setdefault(key, {}).setdefault(repo, []).append(setting)

    # The groups of all of the `pip.parse` calls of the hub are used for all
    # of the whl repositories, because the hub has a single set of the group
    # libraries. Otherwise the whl repositories of a call without the groups
    # would depend on the packages of their group and result in dependency
    # cycles.
    for repo_name, whl_name in self._whl_library_packages.items():
        group_name = self._group_name_by_whl.get(whl_name)
        if not group_name:
            continue
        self._whl_libraries[repo_name] = self._whl_libraries[repo_name] | {
            "group_deps": self._group_map[group_name],
            "group_name": group_name,
        }

    # The keys of `_platforms()` are in the `{abi}_{platform}` format and the
    # config settings of the hub use the `X.Y` Python version.
    target_platforms = {}
    for python_version, platforms in self._platforms.items():
        if not platforms:
            # An empty list would match all of the platforms of the Python
            # version in `pkg_aliases`, but the hub is configured for none.
            continue

        target_platforms.setdefault(_major_minor_version(python_version), {}).update({
            key.partition("_")[2]: None
            for key in platforms
        })

    return struct(
        # The config settings for matching repo spokes.
        # dict[str repo_name, dict[str repo_name, list[str]]]
        whl_map = whl_map,
        # Whether the dependencies that are written without extras use the
        # packages without extras. A `uv.lock` file records the extras that
        # each dependency is requested with. A requirements file only has the
        # extras of each package, which `pip` installs for all of the
        # dependents, so the dependencies need all of them.
        # bool
        deps_without_extras = self._lock_kinds.keys() == ["uv_lock"],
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
        # The platforms that the hub is configured for by the Python version.
        # dict[str python_version, list[str]]
        target_platforms = {
            python_version: sorted(platforms)
            for python_version, platforms in target_platforms.items()
        },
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
        return

    _set_get_index_urls(self, module_ctx, pip_attr, default_envsubst, python_version)
    self._platforms[python_version] = _platforms(
        module_ctx,
        python_version = full_python_version,
        config = self._config,
        target_platforms = pip_attr.target_platforms or ["{os}_{arch}"],
    )
    self._lock_kinds["uv_lock" if pip_attr.uv_lock else "requirements"] = None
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

    # The groups are the same for all of the versions and the platforms of
    # the hub, the members can have environment markers to only be in the
    # group on some platforms. The groups of all of the `pip.parse` calls are
    # merged and applied in `_build`.
    for name, whls in group_map.items():
        for spec in whls:
            error = group_member_error(spec)
            if error:
                self._logger.fail(lambda error = error: "{} (the hub '{}')".format(error, self.name))
                return
        members = group_members(whls)
        existing = self._group_map.get(name)
        if existing != None and sorted(existing) != sorted(members):
            self._logger.fail(lambda name = name, existing = existing, members = members: (
                "The group '{}' of 'experimental_requirement_cycles' has different members " +
                "in the 'pip.parse' calls of the hub '{}': {} and {}"
            ).format(name, self.name, sorted(existing), sorted(members)))
            return
        self._group_map[name] = members

    group_name_by_whl = group_name_by_package(
        self._group_map,
        _fail = lambda msg: self._logger.fail(lambda: msg),
    )
    if group_name_by_whl == None:
        return
    self._group_name_by_whl.clear()
    self._group_name_by_whl.update(group_name_by_whl)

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

def _describe_whl_library(args, repo_name):
    """Describe a `whl_library` for an error message.

    Args:
        args: {type}`dict[str, object]` the `whl_library` kwargs.
        repo_name: {type}`str` the name of the repository.

    Returns:
        {type}`str` the file name if it is known, otherwise the requirement
        without the hashes, otherwise the name of the repository.
    """
    filename = args.get("filename")
    if filename:
        return filename

    requirement = args.get("requirement") or ""
    requirement = requirement.partition(" --hash")[0].strip()
    if requirement:
        return urllib.redact_userinfo(requirement)

    return repo_name

def _describe_conflicting_whl_libraries(
        first_args,
        first_repo,
        second_args,
        second_repo):
    """Describe two conflicting `whl_library` entries distinctly.

    Args:
        first_args: {type}`dict[str, object]` kwargs of the existing entry.
        first_repo: {type}`str` repository name of the existing entry.
        second_args: {type}`dict[str, object]` kwargs of the incoming entry.
        second_repo: {type}`str` repository name of the incoming entry.

    Returns:
        {type}`tuple[str, str]` two distinct descriptions, preferring
        filenames, then download URLs without credentials, then repository
        names.
    """
    first = _describe_whl_library(first_args, first_repo)
    second = _describe_whl_library(second_args, second_repo)
    if first != second:
        return first, second

    first_urls = first_args.get("urls")
    second_urls = second_args.get("urls")
    if first_urls and second_urls:
        first_url = urllib.redact_userinfo(first_urls[0])
        second_url = urllib.redact_userinfo(second_urls[0])
        if first_url != second_url:
            return first_url, second_url

    return first_repo, second_repo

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
    self._whl_library_packages[repo_name] = whl.name

    mapping = self._whl_map.setdefault(whl.name, {})
    existing = mapping.get(repo.config_setting)
    if existing and existing != repo_name:
        platforms = repo.config_setting.target_platforms or ["all"]
        first, second = _describe_conflicting_whl_libraries(
            self._whl_libraries[existing],
            existing,
            repo.args,
            repo_name,
        )
        self._logger.fail(lambda: (
            "The lock file has more than one entry of '{name}' for Python " +
            "{version} on the same platforms ({platforms}): '{first}' and " +
            "'{second}'.\n" +
            "This usually happens with the uv `[tool.uv] conflicts` " +
            "setting, which is not supported yet (see " +
            "https://github.com/bazel-contrib/rules_python/issues/4644); " +
            "until then use a separate lock file (project) and hub for each " +
            "of the conflicting groups."
        ).format(
            name = whl.name,
            version = python_version,
            platforms = ", ".join(platforms),
            first = first,
            second = second,
        ))
        return

    mapping[repo.config_setting] = repo_name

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
        # LINT.IfChange(platform_key_format)
        abi = "{}{}{}.{}".format(
            python_tag(values.env["implementation_name"]),
            python_version.release[0],
            python_version.release[1],
            python_version.release[2],
        )
        key = "{}_{}".format(abi, platform)
        # LINT.ThenChange(//python/private/pypi/requirements_files_by_platform.bzl:platform_key_format)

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
        srcs = _merge_extras(whl.srcs)

        # Different extras for the same distribution are not different
        # versions, but the requirements that differ in anything else that is
        # passed to the whl repositories need separate ones.
        is_multiple_versions = whl.is_multiple_versions and len({
            (s.requirement_line, tuple(s.extra_pip_args)): None
            for s in srcs
        }) > 1
        for src in srcs:
            repo = _whl_repo(
                src = src,
                index_url = whl.index_url,
                whl_library_args = whl_library_args,
                download_only = pip_attr.download_only,
                netrc = self._config.netrc or pip_attr.netrc,
                use_downloader = src.url and _use_downloader(self, python_version, whl.name),
                auth_patterns = self._config.auth_patterns or pip_attr.auth_patterns,
                python_version = _major_minor_version(python_version),
                is_multiple_versions = is_multiple_versions,
                interpreter = interpreter,
                enable_pipstar_extract = enable_pipstar_extract,
            )
            for config_setting in repo.config_settings if repo else []:
                _add_whl_library(
                    self,
                    python_version = python_version,
                    whl = whl,
                    repo = struct(
                        repo_name = repo.repo_name,
                        args = repo.args,
                        config_setting = config_setting,
                    ),
                )

def _merge_extras(srcs):
    """Merge the sources that differ only in the requested extras.

    The whl repositories create targets for all of the extras that a package
    provides, so the extras are not passed to them and the same distribution
    requested with different extras on different platforms uses a single whl
    repository. The extras of each platform are recorded so that the hub can
    expose only the requested extras for each platform.

    Args:
        srcs: {type}`list[struct]` the sources returned by `parse_requirements`.

    Returns:
        The list of sources without the extras in the requirement line and
        with an extra `extras_by_platform` attribute.
    """
    merged = {}
    for src in srcs:
        line = strip_extras(src.requirement_line)
        entry = merged.setdefault(
            (src.filename, src.url, line, tuple(src.extra_pip_args)),
            struct(
                src = src,
                line = line,
                extras_by_platform = {},
                target_platforms = [],
            ),
        )
        extras = sorted(requirement(src.requirement_line).extras)
        for p in src.target_platforms:
            if p not in entry.target_platforms:
                entry.target_platforms.append(p)
            entry.extras_by_platform[p] = extras

    return [
        struct(
            distribution = entry.src.distribution,
            extra_pip_args = entry.src.extra_pip_args,
            requirement_line = entry.line,
            target_platforms = entry.target_platforms,
            extras_by_platform = entry.extras_by_platform,
            filename = entry.src.filename,
            digest = entry.src.digest,
            url = entry.src.url,
            yanked = entry.src.yanked,
        )
        for entry in merged.values()
    ]

def _config_settings(*, src, version, target_platforms):
    """Return the config settings for each set of extras requested by the platforms.

    If the platforms request different extras, then `target_platforms` is not
    used and there is a setting for the platforms of each set of extras, so
    that the hub can select the extras. This also applies to the sources that
    would otherwise match any platform.
    """
    plats_by_extras = {}
    for p in src.target_platforms:
        plats_by_extras.setdefault(tuple(src.extras_by_platform.get(p, [])), []).append(p)

    if len(plats_by_extras) == 1:
        return [whl_config_setting(
            version = version,
            target_platforms = target_platforms or None,
            extras = plats_by_extras.keys()[0],
        )]

    return [
        whl_config_setting(
            version = version,
            target_platforms = plats,
            extras = extras,
        )
        for extras, plats in plats_by_extras.items()
    ]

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
    # Construct args separately so that the lock file can be smaller and does not include unused
    # attrs.
    whl_library_args = dict(
        dep_template = "@{}//{{name}}:{{target}}".format(self.name),
    )
    maybe_args = dict(
        # The following values are safe to omit if they have false like values
        annotation = whl_modifications.get(whl.name),
        # NOTE: the `group_name` and the `group_deps` are added in `_build`,
        # when the groups of all of the `pip.parse` calls are known.
        whl_patches = {
            p: json.encode(args)
            for p, args in self._whl_overrides.get(whl.name, {}).items()
        },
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
    is_whl = src.filename.endswith(".whl")
    if not (src.url and is_whl):
        # The requirement line is only needed for `pip` to download or build
        # the wheel.
        args["requirement"] = src.requirement_line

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
                config_settings = _config_settings(
                    src = src,
                    version = python_version,
                    target_platforms = target_platforms,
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
        config_settings = _config_settings(
            src = src,
            version = python_version,
            target_platforms = src.target_platforms,
        ),
    )

def _use_downloader(self, python_version, whl_name):
    return self._use_downloader.get(python_version, {}).get(
        normalize_name(whl_name),
        self._get_index_urls.get(python_version) != None,
    )
