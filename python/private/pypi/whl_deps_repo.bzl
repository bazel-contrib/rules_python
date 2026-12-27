""

load("//python/private:envvars.bzl", "envvars")
load("//python/private:repo_utils.bzl", "repo_utils")
load(":generate_whl_library_build_bazel.bzl", "generate_whl_library_build_bazel")
load(":pep508_requirement.bzl", "requirement")

# Reusable common attributes for generating BUILD.bazel from Requires-Dist in the wheel METADATA.
whl_deps_attrs = {
    "config_load": attr.string(
        doc = "The load location for configuration for pipstar.",
    ),
    "dep_template": attr.string(
        doc = """
The dep template to use for referencing the dependencies. It should have `{name}`
and `{target}` tokens that will be replaced with the normalized distribution name
and the target that we need respectively.

For example if your whl depends on `numpy` and your Python package repo is named
`pip` so that you would normally do `@pip//numpy`, then this should be: `@pip//{name}`.
""",
    ),
    "group_deps": attr.string_list(
        doc = "List of dependencies to skip in order to break the cycles within a dependency group.",
        default = [],
    ),
    "group_name": attr.string(
        doc = "Name of the group, if any.",
    ),
    "requirement": attr.string(
        doc = """
Python requirement string describing the package, e.g. `foo[bar]==1.0`. Only
the extras are used and it is not needed if no extras are requested.

:::{versionchanged} 2.6.0
This attribute is now optional when no extras are requested.
:::
""",
    ),
}

def _whl_deps_repo_impl(rctx):
    logger = repo_utils.logger(rctx)

    if rctx.attr.metadata_file and rctx.attr.metadata:
        logger.fail("Only one of 'metadata_file' and 'metadata' can be specified")
        return None
    if not (rctx.attr.metadata_file or rctx.attr.metadata):
        logger.fail("At least one of 'metadata_file' and 'metadata' must be specified")
        return None

    if rctx.attr.metadata_file:
        metadata_contents = rctx.read(rctx.attr.metadata_file)
    else:
        metadata_contents = rctx.attr.metadata

    metadata = struct(**json.decode(metadata_contents))

    if rctx.attr.requirement:
        extras = requirement(rctx.attr.requirement).extras
    else:
        extras = []

    build_file_contents = generate_whl_library_build_bazel(
        dep_template = rctx.attr.dep_template or "@{}{{name}}//:{{target}}".format(
            rctx.attr.repo_prefix,
        ),
        config_load = rctx.attr.config_load,
        metadata_name = metadata.name,
        metadata_version = metadata.version,
        requires_dist = metadata.requires_dist,
        group_deps = rctx.attr.group_deps,
        group_name = rctx.attr.group_name,
        repo = rctx.attr.repo or (
            str(rctx.attr.metadata_file) if rctx.attr.metadata_file else None
        ),
        extras = extras,
    )
    rctx.file("BUILD.bazel", build_file_contents)
    if rctx.attr.package_metadata_target:
        rctx.file("REPO.bazel", """\
repo(
    default_package_metadata = [
        "{}",
    ],
)
""".format(rctx.attr.package_metadata_target))

    if hasattr(rctx, "repo_metadata"):
        return rctx.repo_metadata(reproducible = True)

    return None

whl_deps_repo = repository_rule(
    attrs = whl_deps_attrs | {
        "metadata": attr.string(
            doc = """
The subset of the METADATA contents that is needed for generation of the dependencies.
* name: {type}`str`
* version: {type}`str`
* provides_extra: {type}`list[str]`
* requires_dist: {type}`list[str]`
""",
        ),
        "metadata_file": attr.label(doc = "An alternative way to pass {attr}`metadata` but as a file."),
        "package_metadata_target": attr.label(
            doc = """
The `package_metadata` target of the repo with the files, which has the PURL. It
is the default package metadata of the targets in this repo.
""",
        ),
        "repo": attr.label(doc = "A label at the root of the repo to get stuff from."),
    } | {
        "_rule_name": attr.string(default = "whl_deps_repo"),
    },
    doc = """
A repo rule that reuses the sources from a different place and then creates the necessary targets
so that this can be used in the repo.

Does not depend on any python.
""",
    implementation = _whl_deps_repo_impl,
    environ = [envvars.REPO_DEBUG],
)
