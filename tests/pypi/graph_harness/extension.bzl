"""A `pip` extension that creates the hubs with whl repositories of dummy wheels.

The hubs and their whl repositories are created with the same code as the
`pip` extension, but each whl repository extracts a dummy wheel from the
`wheels` package of the root module instead of a downloaded one. The outer
Bazel writes the dummy wheels with `bench_wheels` and `collect.py` copies
them into the nested workspace, see bench/README.md. A dummy wheel has the
filename of the wheel of the uv.lock file, an empty package and the
`Requires-Dist` and `Provides-Extra` metadata of the package of the uv.lock
file, so the whl repositories depend on each other like with `pip`, but no
wheel is downloaded.
"""

load("@rules_python_internal//:rules_python_config.bzl", rp_config = "config")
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

# The package of the root module with the dummy wheels, see collect.py.
_WHEELS_PACKAGE = "@@//wheels"

# The dummy wheels of the packages of a git or a URL source, see
# gen_wheels.py.
_DIRECT_REFERENCES = Label("@@//wheels:direct_references.json")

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

def _direct_reference(requirement_line):
    """Return the URL of a `foo @ <url>` requirement line.

    Args:
        requirement_line: {type}`str` the requirement of `whl_library`, e.g.
            `foo @ git+https://example.org/foo@<commit>#subdirectory=foo`.

    Returns:
        {type}`str` the URL without the fragment and the options, e.g.
        `git+https://example.org/foo@<commit>`, or `""` without one.
    """
    _, sep, reference = requirement_line.partition(" @ ")
    if not sep:
        return ""
    url, _, _ = reference.strip().partition(" ")
    url, _, _ = url.partition("#")
    return url

def _pinned_version(requirement_line):
    """Return the version of a `foo==<version>` requirement line.

    Args:
        requirement_line: {type}`str` the requirement of `whl_library`.

    Returns:
        {type}`str` the version.
    """
    _, _, rest = requirement_line.partition("==")
    version, _, _ = rest.strip().partition(" ")
    version, _, _ = version.partition(";")
    return version

def _dummy_whl_filename(args, direct_references):
    """Return the filename of the dummy wheel of a whl repository.

    It is the filename of the wheel of the uv.lock file. For an sdist, a git
    or a direct URL source, which `pip` would build, it is the
    `<name>-<version>-py3-none-any.whl` of gen_wheels.py. The requirement
    line of a git or a URL source has no version, so its filename is in
    `direct_references.json`.

    Args:
        args: {type}`dict[str, object]` the args of `whl_library`.
        direct_references: {type}`dict[str, str]` the dummy wheel of each
            `<name> @ <url>` of `direct_references.json`.

    Returns:
        {type}`str` the filename of the dummy wheel.
    """
    filename = args.get("filename", "")
    if filename.endswith(".whl"):
        return filename
    req = requirement(args["requirement"])
    url = _direct_reference(args["requirement"])
    if url:
        return direct_references["{} @ {}".format(req.name, url)]
    version = _pinned_version(args["requirement"])
    return "{}-{}-py3-none-any.whl".format(req.name_, version)

def _create_hubs(module_ctx):
    """Create the hubs and their whl repositories of the dummy wheels."""
    mods = parse_modules(
        module_ctx,
        enable_pipstar_extract = rp_config.bazel_8_or_later,
    )
    direct_references = json.decode(module_ctx.read(_DIRECT_REFERENCES))
    for name, args in mods.whl_libraries.items():
        filename = _dummy_whl_filename(args, direct_references)
        whl_args = {}
        for key, value in args.items():
            if key not in _DOWNLOAD_ARGS:
                whl_args[key] = value
        whl_library(
            name = name,
            whl_file = "{}:{}".format(_WHEELS_PACKAGE, filename),
            **whl_args
        )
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
