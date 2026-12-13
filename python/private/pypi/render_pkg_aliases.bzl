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

"""render_pkg_aliases is a function to generate BUILD.bazel contents used to create user-friendly aliases.

This is used in bzlmod and non-bzlmod setups."""

load("@bazel_skylib//lib:types.bzl", "types")
load("//python/private:normalize_name.bzl", "normalize_name")
load("//python/private:text_util.bzl", "render")
load(
    ":generate_group_library_build_bazel.bzl",
    "generate_group_library_build_bazel",
)  # buildifier: disable=bzl-visibility
load(":labels.bzl", "group_members", "group_name_by_package", "group_nodes")

NO_MATCH_ERROR_MESSAGE_TEMPLATE = """\
No matching wheel for current configuration's Python version.

The current build configuration's Python version doesn't match any of the Python
versions available for this wheel. This wheel supports the following Python versions:
    {supported_versions}

As matched by the `@{rules_python}//python/config_settings:is_python_<version>`
configuration settings.

To determine the current configuration's Python version, run:
    `bazel config <config id>` (shown further below)
and look for
    {rules_python}//python/config_settings:python_version

If the value is missing, then the "default" Python version is being used,
which has a "null" version value and will not match version constraints.
"""

_TARGET_PLATFORMS_TEMPLATE = """\
\"\"\"The platforms that the hub is configured for by the Python version.\"\"\"

TARGET_PLATFORMS = {}
"""

def _repr_dict(*, value_repr = repr, **kwargs):
    return {k: value_repr(v) for k, v in kwargs.items() if v}

def _repr_config_setting(alias):
    if alias.target_platforms or alias.extras:
        return render.call(
            "whl_config_setting",
            **_repr_dict(
                extras = alias.extras,
                target_platforms = alias.target_platforms,
                version = alias.version,
            )
        )
    else:
        return repr(
            "//_config:is_cp{}".format(alias.version.replace(".", "")),
        )

def _repr_actual(aliases):
    if type(aliases) == type(""):
        return repr(aliases)
    else:
        return render.dict(aliases, key_repr = _repr_config_setting)

def _render_common_aliases(
        *,
        name,
        aliases,
        visibility,
        has_target_platforms = False,
        **kwargs):
    kwargs = _repr_dict(**kwargs)
    if has_target_platforms and not types.is_string(aliases):
        # All of the packages use the same value, so it is defined once.
        kwargs["target_platforms"] = "TARGET_PLATFORMS"

    pkg_aliases = render.call(
        "pkg_aliases",
        name = repr(name),
        actual = _repr_actual(aliases),
        **kwargs
    )
    extra_loads = ""
    if "whl_config_setting" in pkg_aliases:
        extra_loads += """load("@rules_python//python/private/pypi:whl_config_setting.bzl", "whl_config_setting")"""
        extra_loads += "\n"
    if "target_platforms" in kwargs:
        extra_loads += """load("//_config:target_platforms.bzl", "TARGET_PLATFORMS")"""
        extra_loads += "\n"

    return """\
load("@rules_python//python/private/pypi:pkg_aliases.bzl", "pkg_aliases")
{extra_loads}
package(default_visibility = {visibility})

{aliases}""".format(
        aliases = pkg_aliases,
        extra_loads = extra_loads,
        visibility = render.list(visibility),
    )

def render_pkg_aliases(
        *,
        aliases,
        requirement_cycles = None,
        extra_hub_aliases = {},
        extras = {},
        exposed_packages = None,
        **kwargs):
    """Create alias declarations for each PyPI package.

    The aliases should be appended to the pip_repository BUILD.bazel file. These aliases
    allow users to use requirement() without needed a corresponding `use_repo()` for each dep
    when using bzlmod.

    Args:
        aliases: dict, the keys are normalized distribution names and values are the
            whl_config_setting instances.
        requirement_cycles: any package groups to also add.
        extra_hub_aliases: The list of extra aliases for each whl to be added
          in addition to the default ones.
        extras: {type}`dict[str, list[str]]` The requested extras for each
          whl when the aliases are repo names.
        exposed_packages: The packages that should be public. When set, the
            aliases of the other packages are only visible to the wheel
            repositories.
        **kwargs: Extra kwargs to pass to the rules.

    Returns:
        A dict of file paths and their contents.
    """
    contents = {}
    if not aliases:
        return contents
    elif type(aliases) != type({}):
        fail("The aliases need to be provided as a dict, got: {}".format(type(aliases)))

    whl_group_mapping = {}
    group_extras = {}
    group_markers = {}
    if requirement_cycles:
        # The members that are not in the hub are ignored, so that the group
        # libraries do not depend on the targets that do not exist.
        packages = {normalize_name(name): None for name in aliases}
        hub_cycles = {}
        for name, whls in requirement_cycles.items():
            hub_cycles[name] = []
            for member in group_members(whls):
                if group_nodes([member]).keys()[0] in packages:
                    hub_cycles[name].append(member)
        requirement_cycles = hub_cycles

        whl_group_mapping = group_name_by_package(requirement_cycles)
        for members in requirement_cycles.values():
            for whl_name, markers in group_nodes(members).items():
                # The package without extras is the default member.
                if markers.keys() != [""]:
                    group_extras[whl_name] = sorted(markers)
                group_markers[whl_name] = {
                    extra: marker
                    for extra, marker in markers.items()
                    if marker
                }

    public = ["//visibility:public"]
    if exposed_packages != None:
        exposed_packages = {
            normalize_name(name): None
            for name in exposed_packages
        }
    internal_visibility = _internal_visibility(
        aliases,
        has_groups = bool(requirement_cycles),
    )

    files = {}
    for name, pkg_aliases in aliases.items():
        name = normalize_name(name)
        visibility = public
        if exposed_packages != None and name not in exposed_packages:
            visibility = internal_visibility
        files["{}/BUILD.bazel".format(name)] = _render_common_aliases(
            name = name,
            aliases = pkg_aliases,
            extra_aliases = extra_hub_aliases.get(name, []),
            extras = extras.get(name, []),
            group_name = whl_group_mapping.get(name),
            group_extras = group_extras.get(name),
            group_markers = group_markers.get(name),
            visibility = visibility,
            **kwargs
        ).strip()

    if requirement_cycles:
        files["_groups/BUILD.bazel"] = generate_group_library_build_bazel("", requirement_cycles)
    return files

def _internal_visibility(aliases, has_groups = False):
    """Return the visibility list for packages that are not exposed.

    The wheel repositories depend on the aliases of the hub, so the aliases
    have to be visible to them.

    Args:
        aliases: {type}`dict[str, str | dict[struct, str]]` package-to-repo
            alias mapping.
        has_groups: {type}`bool` whether requirement cycle groups exist.

    Returns:
        {type}`list[str]` visibility package specifications.
    """
    repo_names = {}
    for pkg_aliases in aliases.values():
        if type(pkg_aliases) == type(""):
            repo_names[pkg_aliases] = None
            continue

        for repo_name in pkg_aliases.values():
            repo_names[repo_name] = None

    visibility = [
        "@{}//:__pkg__".format(repo_name)
        for repo_name in sorted(repo_names)
    ]
    if has_groups:
        visibility.append("//_groups:__pkg__")
    return visibility

def _major_minor(python_version):
    major, _, tail = python_version.partition(".")
    minor, _, _ = tail.partition(".")
    return "{}.{}".format(major, minor)

def _major_minor_versions(python_versions):
    if not python_versions:
        return []

    # Use a dict as a simple set
    return sorted({_major_minor(v): None for v in python_versions})

def render_multiplatform_pkg_aliases(
        *,
        aliases,
        platform_config_settings = {},
        target_platforms = {},
        **kwargs):
    """Render the multi-platform pkg aliases.

    Args:
        aliases: dict[str, list(whl_config_setting)] A list of aliases that will be
          transformed from ones having `filename` to ones having `config_setting`.
        platform_config_settings: {type}`dict[str, list[str]]` contains all of the
            target platforms and their appropriate `target_settings`.
        target_platforms: {type}`dict[str, list[str]]` The platforms that the
            hub is configured for by the Python version in the `X.Y` format.
            The targets of the packages that have no wheel for them are
            incompatible instead of failing the analysis.
        **kwargs: extra arguments passed to render_pkg_aliases.

    Returns:
        A dict of file paths and their contents.
    """

    flag_versions = get_whl_flag_versions(
        settings = [
            a
            for bunch in aliases.values()
            for a in bunch
        ],
    )

    contents = render_pkg_aliases(
        aliases = aliases,
        has_target_platforms = bool(target_platforms),
        **kwargs
    )
    if target_platforms:
        contents["_config/target_platforms.bzl"] = _render_target_platforms(target_platforms)
    contents["_config/BUILD.bazel"] = _render_config_settings(
        # The packages use the config settings of all of the Python versions
        # that the hub is configured for, also of the ones without any wheel.
        python_versions = _major_minor_versions(
            flag_versions.get("python_versions", []) + list(target_platforms),
        ),
        platform_config_settings = platform_config_settings,
        visibility = ["//:__subpackages__"],
    )
    return contents

def _render_target_platforms(target_platforms):
    """Render `_config/target_platforms.bzl` with the hub's platforms.

    Args:
        target_platforms: {type}`dict[str, list[str]]` The platforms that the
            hub is configured for by Python version.

    Returns:
        {type}`str` The contents of `_config/target_platforms.bzl`.
    """
    return _TARGET_PLATFORMS_TEMPLATE.format(json.encode_indent(
        {
            python_version: sorted(platforms)
            for python_version, platforms in sorted(target_platforms.items())
        },
        indent = "    ",
    ))

def _render_config_settings(platform_config_settings, **kwargs):
    return """\
load("@rules_python//python/private/pypi:config_settings.bzl", "config_settings")

{}""".format(render.call(
        "config_settings",
        name = repr("config_settings"),
        platform_config_settings = render.dict(
            platform_config_settings,
            value_repr = render.list,
        ),
        **_repr_dict(value_repr = render.list, **kwargs)
    ))

def get_whl_flag_versions(settings):
    """Return all of the flag versions that is used by the settings

    Args:
        settings: list[whl_config_setting]

    Returns:
        dict, which may have keys:
          * python_versions
    """
    python_versions = {}
    target_platforms = {}

    for setting in settings:
        if not setting.version:
            continue

        if setting.version:
            python_versions[setting.version] = None

        for plat in setting.target_platforms or []:
            target_platforms[_non_versioned_platform(plat)] = None

    return {
        k: sorted(v)
        for k, v in {
            "python_versions": python_versions,
            "target_platforms": target_platforms,
        }.items()
        if v
    }

def _non_versioned_platform(p, *, strict = False):
    """A small utility function that converts 'cp311_linux_x86_64' to 'linux_x86_64'.

    This is so that we can tighten the code structure later by using strict = True.
    """
    has_abi = p.startswith("cp")
    if has_abi:
        return p.partition("_")[-1]
    elif not strict:
        return p
    else:
        fail("Expected to always have a platform in the form '{{abi}}_{{os}}_{{arch}}', got: {}".format(p))

def available_extras(aliases):
    """Return the extras that are available in the hub for each package.

    Args:
        aliases: {type}`dict[str, dict[struct, str]]` the packages to the
            {obj}`whl_config_setting` instances and the repo names.

    Returns:
        {type}`dict[str, list[str]]` the sorted extras for each package.
    """
    ret = {}
    for pkg, settings in aliases.items():
        extras = {}
        for setting in settings:
            for extra in setting.extras or []:
                extras[extra] = None
        ret[pkg] = sorted(extras)
    return ret
