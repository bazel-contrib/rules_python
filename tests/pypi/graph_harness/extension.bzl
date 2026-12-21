"""A `pip` extension that creates the hubs with whl repositories of dummy wheels.

The hubs and their whl repositories are created with the same code as the
`pip` extension, but each whl repository extracts a dummy wheel from the
`bench_wheels` repository instead of a downloaded one. A dummy wheel has the
filename of the wheel of the uv.lock file, an empty package and the
`Requires-Dist` and `Provides-Extra` metadata of the package of the uv.lock
file, so the whl repositories depend on each other like with `pip`, but no
wheel is downloaded.
"""

load("@rules_python_internal//:rules_python_config.bzl", rp_config = "config")
load("@toml.bzl", "toml")
load(
    "//python/private/pypi:extension.bzl",  # buildifier: disable=bzl-visibility
    "PIP_TAG_CLASSES",
    "hub_repository_args",
    "parse_modules",
)
load(
    "//python/private/pypi:hub_repository.bzl",  # buildifier: disable=bzl-visibility
    "hub_repository",
)
load(
    "//python/private/pypi:pep508_requirement.bzl",  # buildifier: disable=bzl-visibility
    "requirement",
)
load(
    "//python/private/pypi:whl_library.bzl",  # buildifier: disable=bzl-visibility
    "whl_library",
)
load(
    "//tests/support/whl_from_dir:whl_from_dir_repo.bzl",  # buildifier: disable=bzl-visibility
    "zip_dir",
)

# The repository of the dummy wheels of all hubs.
_WHEELS_REPO = "bench_wheels"

# The args of `whl_library` that download a wheel or build an sdist. The whl
# repositories use a dummy wheel instead.
_DOWNLOAD_ARGS = [
    # keep-sorted start
    "extra_pip_args",
    "filename",
    "integrity",
    "python_interpreter",
    "python_interpreter_target",
    "sha256",
    "urls",
    # keep-sorted end
]

_WHEEL = """\
Wheel-Version: 1.0
Generator: rules_python uv.lock hub benchmarks
Root-Is-Purelib: true
Tag: py3-none-any
"""

def _dummy_whl_filename(args):
    """Return the filename of the dummy wheel of a whl repository.

    It is the filename of the wheel of the uv.lock file. For an sdist, a git
    or a direct URL source, which `pip` would build, it is a `py3-none-any`
    wheel with the version `0`, because only the requirement line tells the
    package. Nothing parses the version of the filename, the dummy wheel has
    the version of the uv.lock file in its METADATA.

    Args:
        args: {type}`dict[str, object]` the args of `whl_library`.

    Returns:
        {type}`str` the filename of the dummy wheel.
    """
    filename = args.get("filename", "")
    if filename.endswith(".whl"):
        return filename
    name = requirement(args["requirement"]).name_
    return "{}-0-py3-none-any.whl".format(name)

def _requires_dist(dep, extra = None):
    """Return the `Requires-Dist` value of a dependency of the uv.lock file.

    Args:
        dep: {type}`dict[str, object]` the dependency, e.g.
            `{"name": "foo", "extra": ["bar"], "marker": "..."}`.
        extra: {type}`str | None` the extra of the package that needs it.

    Returns:
        {type}`str` the requirement, e.g. `foo[bar] ; extra == "baz"`.
    """
    value = dep["name"]
    if dep.get("extra"):
        value += "[{}]".format(",".join(dep["extra"]))
    marker = dep.get("marker", "")
    if extra:
        extra_marker = 'extra == "{}"'.format(extra)
        if marker:
            marker = "({}) and {}".format(marker, extra_marker)
        else:
            marker = extra_marker
    if marker:
        value += " ; " + marker
    return value

def _metadata(pkg):
    """Return the METADATA of the dummy wheel of a package of the uv.lock file.

    Args:
        pkg: {type}`dict[str, object]` the package of the uv.lock file.

    Returns:
        {type}`str` the METADATA file.
    """
    lines = [
        "Metadata-Version: 2.1",
        "Name: " + pkg["name"],
        "Version: " + pkg.get("version", "0"),
    ]
    for dep in pkg.get("dependencies", []):
        lines.append("Requires-Dist: " + _requires_dist(dep))
    for extra, deps in pkg.get("optional-dependencies", {}).items():
        lines.append("Provides-Extra: " + extra)
        for dep in deps:
            lines.append("Requires-Dist: " + _requires_dist(dep, extra))
    return "\n".join(lines) + "\n"

def _lock_packages(rctx):
    """Index the packages of the uv.lock files.

    Args:
        rctx: {type}`repository_ctx` the context of `_bench_wheels`.

    Returns:
        {type}`struct` with the fields:
        * `by_filename`: {type}`dict[str, dict]` the package of each wheel
          filename.
        * `by_name`: {type}`dict[str, dict]` the first package of each name.
    """
    by_filename = {}
    by_name = {}
    for uv_lock in rctx.attr.uv_locks:
        lock = toml.decode(rctx.read(uv_lock))
        for pkg in lock.get("package", []):
            by_name.setdefault(pkg["name"], pkg)
            for wheel in pkg.get("wheels", []):
                if "url" not in wheel:
                    continue
                _, _, filename = wheel["url"].rpartition("/")
                by_filename.setdefault(filename, pkg)
    return struct(by_filename = by_filename, by_name = by_name)

def _bench_wheels_impl(rctx):
    packages = _lock_packages(rctx)
    zip_script = rctx.path(rctx.attr._zip_script)
    for filename, name in rctx.attr.wheels.items():
        pkg = packages.by_filename.get(filename) or packages.by_name[name]
        escaped = pkg["name"].replace("-", "_")
        dist_info = "{}-{}.dist-info".format(escaped, pkg.get("version", "0"))
        root = rctx.path("_tree/" + filename)
        files = {
            dist_info + "/METADATA": _metadata(pkg),
            dist_info + "/WHEEL": _WHEEL,
            escaped + "/__init__.py": "",
        }
        record = []
        for path, content in files.items():
            rctx.file(root.get_child(path), content)
            record.append(path + ",,")
        record.append(dist_info + "/RECORD,,")
        rctx.file(
            root.get_child(dist_info + "/RECORD"),
            "\n".join(record) + "\n",
        )
        zip_dir(
            rctx,
            root = root,
            output = rctx.path(filename),
            zip_script = zip_script,
        )
    rctx.delete("_tree")
    rctx.file("BUILD.bazel", 'exports_files(glob(["*.whl"]))\n')

_bench_wheels = repository_rule(
    implementation = _bench_wheels_impl,
    attrs = {
        # The uv.lock files of the hubs.
        "uv_locks": attr.label_list(mandatory = True),
        # dict[str filename, str name]: the dummy wheels and the normalized
        # name of their package.
        "wheels": attr.string_dict(mandatory = True),
        "_zip_script": attr.label(
            allow_single_file = True,
            default = "//tests/support/whl_from_dir:zip.ps1",
        ),
    },
    doc = "The dummy wheels of the whl repositories of the hubs.",
)

def _create_hubs(module_ctx):
    """Create the hubs, their whl repositories and the dummy wheels."""
    mods = parse_modules(
        module_ctx,
        enable_pipstar_extract = rp_config.bazel_8_or_later,
    )
    uv_locks = []
    for mod in module_ctx.modules:
        for tag in mod.tags.parse:
            if tag.uv_lock:
                uv_locks.append(tag.uv_lock)

    wheels = {}
    for name, args in mods.whl_libraries.items():
        filename = _dummy_whl_filename(args)
        wheels[filename] = requirement(args["requirement"]).name
        whl_args = {}
        for key, value in args.items():
            if key not in _DOWNLOAD_ARGS:
                whl_args[key] = value
        whl_library(
            name = name,
            whl_file = "@{}//:{}".format(_WHEELS_REPO, filename),
            **whl_args
        )
    _bench_wheels(name = _WHEELS_REPO, uv_locks = uv_locks, wheels = wheels)
    for hub_name in mods.hub_whl_map:
        hub_repository(**hub_repository_args(mods, hub_name))
    return mods

def _bench_impl(module_ctx):
    mods = _create_hubs(module_ctx)

    # Like the `pip` extension, so that the lockfile of the nested workspace
    # is the same as with `pip`.
    if mods.facts:
        return module_ctx.extension_metadata(
            reproducible = True,
            facts = mods.facts,
        )
    return module_ctx.extension_metadata(reproducible = True)

bench = module_extension(
    _bench_impl,
    tag_classes = PIP_TAG_CLASSES,
    doc = """The hubs of the benchmarks with whl repositories of dummy wheels,
see //tests/pypi/graph_harness/bench:README.md.
""",
)
