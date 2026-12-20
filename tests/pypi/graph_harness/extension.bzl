"""A `pip` extension that creates the hubs with dummy whl repositories.

The hubs are created with the same code as the `pip` extension, but each whl
repository is a local repository with empty targets, so no wheels are
downloaded and the hubs can be loaded and analyzed quickly.
"""

load("@rules_python_internal//:rules_python_config.bzl", rp_config = "config")
load(
    "//python/private:text_util.bzl",  # buildifier: disable=bzl-visibility
    "render",
)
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

# The targets of a whl repository that the hub aliases point to, see
# `pkg_aliases`. The `srcs` target is a `py_library`, see `_dummy_whl_build`.
_WHL_TARGETS = [
    # keep-sorted start
    "data",
    "dist_info",
    "extracted_whl_files",
    "whl",
    "whl_file",
    # keep-sorted end
]

_DUMMY_WHL_BUILD_HEADER = """\
# A dummy whl repository of the uv.lock hub benchmarks, see
# //tests/pypi/graph_harness/bench:README.md.

load("{py_library}", "py_library")
"""

_PUBLIC = ["//visibility:public"]

_DUMMY_WHL_PY = """\
# The source of a dummy whl repository of the uv.lock hub benchmarks, see
# tests/pypi/graph_harness/bench/README.md.
# wheel: {filename}
"""

def _dummy_whl_build(repo):
    """Return the BUILD.bazel of a dummy whl repository."""
    parts = [_DUMMY_WHL_BUILD_HEADER.format(
        py_library = str(Label("//python:py_library.bzl")),
    )]
    for name in _WHL_TARGETS:
        parts.append(render.call(
            "filegroup",
            name = render.str(name),
            visibility = render.list(_PUBLIC),
        ))

    # The file is named after the repository, so that the sources of the whl
    # repositories differ.
    parts.append(render.call(
        "py_library",
        name = render.str("srcs"),
        srcs = render.list([repo + ".py"]),
        visibility = render.list(_PUBLIC),
    ))
    parts.append(render.alias(
        name = "pkg",
        actual = render.str(":srcs"),
        visibility = _PUBLIC,
    ))
    return "\n\n".join(parts) + "\n"

def _dummy_whl_library_impl(rctx):
    rctx.file("BUILD.bazel", _dummy_whl_build(rctx.attr.repo))
    rctx.file(
        rctx.attr.repo + ".py",
        _DUMMY_WHL_PY.format(filename = rctx.attr.filename),
    )

_dummy_whl_library = repository_rule(
    implementation = _dummy_whl_library_impl,
    attrs = {
        # The filename of the wheel, e.g. `foo-1.0-py3-none-any.whl`.
        "filename": attr.string(),
        # The apparent name of the repository.
        "repo": attr.string(mandatory = True),
    },
    doc = "A whl repository with empty targets and an empty `py_library`.",
)

def _create_hubs(module_ctx):
    """Create the hubs and their dummy whl repositories."""
    mods = parse_modules(
        module_ctx,
        enable_pipstar_extract = rp_config.bazel_8_or_later,
    )
    for name, args in mods.whl_libraries.items():
        _dummy_whl_library(
            name = name,
            filename = args.get("filename", ""),
            repo = name,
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
    doc = """The hub of a benchmark with dummy whl repositories, see
//tests/pypi/graph_harness/bench:README.md.
""",
)
