""

load("//python/private:envvars.bzl", "envvars")
load("//python/private:repo_utils.bzl", "repo_utils")
load(":generate_whl_library_build_bazel.bzl", "generate_whl_library_build_bazel")
load(":pep508_requirement.bzl", "requirement")

# Reusable common attributes for generating BUILD.bazel from Requires-Dist in the wheel METADATA.
whl_deps_attrs = {
    "config_load": attr.string(
        doc = """
The label of a `.bzl` file with the configuration of the hub repository, e.g.
`@pypi//:config.bzl`. It is loaded by the `BUILD.bazel` file of the wheel
repository and must define:
* `packages`: {type}`dict[str, list[str]]` the normalized names of the
  packages in the hub mapped to the extras that the lock file has for them.
  The dependencies on the packages that are not in it are dropped and the
  dependencies on the extras that are not in it use the package without
  them. A `None` value means that no extras are available.
* `deps_without_extras`: {type}`bool` whether the dependencies that are
  written without extras in the wheel `METADATA` use the `[]` targets of the
  packages instead of the `pkg` targets.

:::{versionchanged} VERSION_NEXT_FEATURE
The file must define `deps_without_extras` and the values of `packages` are
the extras of the packages.
:::
""",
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
the extras are used and it is not needed if no extras are requested: the `pkg`
target includes the dependencies of the requested extras and the `[<extra>]`
targets are created for them even if the package does not provide them.

The targets for all of the extras that the package provides are always created,
so this is only needed if the extras are not selected by a hub repository, e.g.
when using a vendored `requirements.bzl`.

:::{versionchanged} VERSION_NEXT_FEATURE
This attribute is now optional when no extras are requested.
:::
""",
    ),
}

def _whl_deps_repo_impl(rctx):
    logger = repo_utils.logger(rctx)

    if rctx.attr.metadata_file and rctx.attr.metadata:
        logger.fail("Only one of 'metadata_file' and 'metadata' can be specified")
        return
    if not (rctx.attr.metadata_file or rctx.attr.metadata):
        logger.fail("At least one of 'metadata_file' and 'metadata' must be specified")
        return

    if rctx.attr.metadata_file:
        metadata_contents = rctx.read(rctx.attr.metadata_file)
    else:
        metadata_contents = rctx.attr.metadata

    metadata = struct(**json.decode(metadata_contents))

    # The `metadata` attribute is supplied by the user and may not have the
    # extras, e.g. when it is not created from the wheel `METADATA`. Then the
    # extras that the package provides are not known.
    provides_extra = None
    if hasattr(metadata, "provides_extra"):
        provides_extra = metadata.provides_extra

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
        provides_extra = provides_extra,
        # The requirement is not set if the extras are selected by the hub.
        extras = extras,
    )
    rctx.file("BUILD.bazel", build_file_contents)

whl_deps_repo = repository_rule(
    attrs = whl_deps_attrs | {
        "metadata": attr.string(
            doc = """
The subset of the METADATA contents that is needed for generation of the dependencies.
* name: {type}`str`
* version: {type}`str`
* provides_extra: {type}`list[str]`, optional. If it is missing, the extras that
  the package provides are not known and no warnings are printed for the
  requested extras.
* requires_dist: {type}`list[str]`
""",
        ),
        "metadata_file": attr.label(doc = "An alternative way to pass {attr}`metadata` but as a file."),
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
