"""A `pip` extension that creates the hubs with dummy whl repositories.

The hubs are created with the same code as the `pip` extension, but each whl
repository is a local repository with empty targets, so no wheels are
downloaded and the hubs can be loaded and analyzed quickly.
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

# The targets of a whl repository that the hub aliases point to, see
# `pkg_aliases`. The `srcs` target is a `py_library`, see `_DUMMY_WHL_BUILD`.
_WHL_TARGETS = [
    "data",
    "dist_info",
    "extracted_whl_files",
    "whl",
    "whl_file",
]

_DUMMY_WHL_BUILD = """\
# A dummy whl repository of the uv.lock hub benchmarks, see
# //tests/pypi/graph_harness/bench:README.md.

load("{py_library}", "py_library")

[
    filegroup(
        name = name,
        visibility = ["//visibility:public"],
    )
    for name in {targets}
]

# The file is named after the repository, so that the sources of the whl
# repositories differ.
py_library(
    name = "srcs",
    srcs = ["{repo}.py"],
    visibility = ["//visibility:public"],
)

alias(
    name = "pkg",
    actual = ":srcs",
    visibility = ["//visibility:public"],
)
"""

_DUMMY_WHL_PY = """\
# The source of a dummy whl repository of the uv.lock hub benchmarks, see
# tests/pypi/graph_harness/bench/README.md.
# wheel: {filename}
"""

def _dummy_whl_library_impl(rctx):
    rctx.file("BUILD.bazel", _DUMMY_WHL_BUILD.format(
        py_library = str(Label("//python:py_library.bzl")),
        repo = rctx.attr.repo,
        targets = repr(_WHL_TARGETS),
    ))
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
    _create_hubs(module_ctx)

    # Not reproducible, so that the lockfile of the nested workspace of the
    # benchmark lists the repositories that the extension creates.
    return None

bench = module_extension(
    _bench_impl,
    tag_classes = PIP_TAG_CLASSES,
    doc = """The hub of a benchmark with dummy whl repositories, see
//tests/pypi/graph_harness/bench:README.md.
""",
)
