# Copyright 2023 The Bazel Authors. All rights reserved.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

"""Generate the BUILD.bazel contents for a repo defined by a whl_library."""

load("//python/private:text_util.bzl", "render")

_RENDER = {
    "copy_executables": render.dict,
    "copy_files": render.dict,
    "data": render.list,
    "data_exclude": render.list,
    "dep_map": render.dict,
    "entry_points": render.dict_dict,
    "extras": render.list,
    "group_deps": render.list,
    "include": str,
    "repo": lambda maybe_label: repr(str(maybe_label)),
    "requires_dist": render.list,
    "srcs_exclude": render.list,
    "tags": render.list,
}

# NOTE @aignas 2024-10-25: We have to keep this so that files in
# this repository can be publicly visible without the need for
# export_files
_TEMPLATE = """\
{loads}

package(default_visibility = ["//visibility:public"])

{fn}(
{kwargs}
)
"""

_PACKAGE_METADATA = """\
whl_package_metadata(
{kwargs}
)
"""

def generate_whl_library_build_bazel(
        *,
        metadata_version,
        annotation = None,
        config_load,
        dep_map = {},
        is_shared_spoke = False,
        purl = None,
        requires_dist = [],
        **kwargs):
    """Generate a BUILD file for an unzipped Wheel

    Args:
        metadata_version: The version to use for tag generation.
        annotation: The annotation for the build file.
        config_load: {type}`str` The location from where to load the config.
        dep_map: {type}`dict[str, str]` Direct dependency label templates keyed
            by normalized package name.
        is_shared_spoke: {type}`bool` Whether the generated repo is a shared
            spoke.
        purl: {type}`dict[str, str] | None` The fields of the PyPI PURL passed
            to {obj}`whl_package_metadata`.
        requires_dist: {type}`list[str]` The list of dependencies from the METADATA file.
        **kwargs: Extra args serialized to be passed to the
            {obj}`whl_library_targets`.

    Returns:
        A complete BUILD file as a string
    """

    loads = []

    if dep_map or is_shared_spoke:
        kwargs["dep_map"] = dict(sorted(dep_map.items()))
    if is_shared_spoke:
        kwargs["is_shared_spoke"] = True

    if kwargs.get("repo"):
        fn = "whl_library_deps_targets"
    else:
        fn = "whl_library_targets"

    tags = [
        "pypi_name={}".format(kwargs.get("metadata_name")),
        "pypi_version={}".format(metadata_version),
    ]
    kwargs["tags"] = tags

    if not requires_dist:
        # no deps, we can leave the extra loads out
        pass
    elif config_load:
        loads.append("""load("{}", "{}")""".format(config_load, "packages"))
        kwargs["include"] = "packages"
        kwargs["requires_dist"] = requires_dist
    else:
        kwargs["requires_dist"] = requires_dist

    loads.extend([
        """load("@rules_python//python/private/pypi:{}.bzl", "{}")""".format(fn, fn),
    ])
    if purl:
        loads.append("""load("@rules_python//python/private/pypi:whl_package_metadata.bzl", "whl_package_metadata")""")

    additional_content = []
    if annotation:
        kwargs["data"] = annotation.data
        kwargs["copy_files"] = annotation.copy_files
        kwargs["copy_executables"] = annotation.copy_executables
        kwargs["data_exclude"] = kwargs.get("data_exclude", []) + annotation.data_exclude_glob
        kwargs["srcs_exclude"] = annotation.srcs_exclude_glob
        if annotation.additive_build_content:
            additional_content.append(annotation.additive_build_content)

    contents = "\n".join(
        [
            _TEMPLATE.format(
                loads = "\n".join(loads),
                fn = fn,
                kwargs = render.indent("\n".join([
                    "{} = {},".format(k, _RENDER.get(k, repr)(v))
                    for k, v in sorted(kwargs.items())
                ])),
            ),
        ] + ([_PACKAGE_METADATA.format(kwargs = render.indent("\n".join([
            "{} = {},".format(k, repr(v))
            for k, v in sorted(purl.items())
        ])))] if purl else []) + additional_content,
    )

    # NOTE: Ensure that we terminate with a new line
    return contents.rstrip() + "\n"
