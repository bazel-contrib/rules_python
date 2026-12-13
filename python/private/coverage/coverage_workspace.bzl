"""The coverage tool for the WORKSPACE toolchains.

With bzlmod the `coverage` package from the `@rules_python_coverage` pip hub,
which is created from the `uv.lock` file, is added to the dependencies of the
executables. The WORKSPACE macros cannot read the `uv.lock` file, so the
`coverage` version that it selects for each Python version and its wheels are
checked in as the `coverage_wheels.bzl` file and this creates a hub repository
from it.

The WORKSPACE builds do not set the Python version flag by default, so the
executables cannot select the `coverage` package of the toolchain that is used.
Instead, there is a target for each Python version in the hub, which only
selects the wheel based on the target platform, and it is used as the
`py_runtime.coverage_tool` of the toolchains. A `py_library` cannot be used
there, because it would be a dependency cycle, so the wheels are extracted as
plain files.

NOTE: This is loaded by `//python:repositories.bzl`, so it cannot load files
from the repositories that `py_repositories` creates, e.g. `@pypackaging.bzl`.
"""

load("@bazel_tools//tools/build_defs/repo:http.bzl", "http_archive")
load("//python/private:repo_utils.bzl", "repo_utils")
load("//python/private:text_util.bzl", "render")
load("//python/private/pypi:default_platforms.bzl", "default_platforms")
load("//python/private/pypi:platform.bzl", "platform")
load("//python/private/pypi:select_whl.bzl", "select_whl")
load("//python/private/pypi:whl_repo_name.bzl", "whl_repo_name")
load(":coverage_wheels.bzl", "COVERAGE_VERSIONS", "COVERAGE_WHEELS")

_HUB_NAME = "rules_python_coverage"

_COVERAGE_PATCH = Label("//python/private:coverage.patch")

# The BUILD file for the extracted wheel, see `py_runtime.coverage_tool`.
_WHL_BUILD_FILE = """\
filegroup(
    name = "coverage",
    srcs = ["coverage/__main__.py"],
    data = glob(["coverage/*.py", "coverage/**/*.py", "coverage/*.so"]),
    visibility = ["//visibility:public"],
)
"""

def _coverage_hub_repo_impl(rctx):
    tools = json.decode(rctx.attr.tools)

    used_platforms = {}
    for by_platform in tools.values():
        used_platforms.update(by_platform)

    config_settings = [
        render.call(
            "selects.config_setting_group",
            name = render.str("is_" + p),
            match_all = render.list(rctx.attr.platforms[p]),
        ) + "\n"
        for p in sorted(used_platforms)
    ]
    rctx.file("BUILD.bazel", "\n".join([
        """load("@bazel_skylib//lib:selects.bzl", "selects")""",
        "",
        """package(default_visibility = ["//visibility:public"])""",
        "",
    ] + config_settings))

    aliases = []
    for python_version in rctx.attr.python_versions:
        by_platform = tools.get(python_version, {})
        selects = {
            "//:is_" + p: "@{}_{}//:coverage".format(rctx.attr.name, repo)
            for p, repo in sorted(by_platform.items())
        }

        # The toolchains of the platforms that are not known here, e.g. the
        # ones that the users define, use the pure Python wheel.
        no_match_error = None
        if python_version in rctx.attr.default_tools:
            selects["//conditions:default"] = "@{}_{}//:coverage".format(
                rctx.attr.name,
                rctx.attr.default_tools[python_version],
            )
        else:
            no_match_error = render.str((
                "There is no coverage wheel for Python {} on the target " +
                "platform. See the `python/private/coverage/uv.lock` file " +
                "in rules_python for the supported platforms."
            ).format(python_version))

        aliases.append(render.alias(
            name = python_version,
            actual = render.select(selects, no_match_error = no_match_error),
        ) + "\n")
    rctx.file("coverage/BUILD.bazel", "\n".join([
        """package(default_visibility = ["//visibility:public"])""",
        "",
    ] + aliases))

coverage_hub_repo = repository_rule(
    implementation = _coverage_hub_repo_impl,
    attrs = {
        "default_tools": attr.string_dict(
            mandatory = True,
            doc = """
The suffix of the repository name of the pure Python wheel for each `X.Y`
Python version, which is used for the platforms that are not in `platforms`.
""",
        ),
        "platforms": attr.string_list_dict(
            mandatory = True,
            doc = "The config setting labels to match for each platform name.",
        ),
        "python_versions": attr.string_list(
            mandatory = True,
            doc = "The `X.Y` Python versions to create the coverage tool for.",
        ),
        "tools": attr.string(
            mandatory = True,
            doc = """
JSON encoded dict of `X.Y` Python versions to platform names to the suffixes of
the wheel repository names. It is a nested dict, so there is no attribute type
for it.
""",
        ),
    },
    doc = "The hub repository for the coverage tool of the WORKSPACE toolchains.",
)

def select_wheels(*, versions, wheels, platforms):
    """Select the `coverage` wheel for each Python version and platform.

    Args:
        versions: {type}`dict[str, str]` the `coverage` version for each `X.Y`
            Python version.
        wheels: {type}`dict[str, list[dict[str, str]]]` the `filename`,
            `sha256` and `url` of the wheels of each `coverage` version.
        platforms: {type}`dict[str, dict]` the platform definitions, see
            `default_platforms`.

    Returns:
        {type}`struct` with the following fields:
        * `wheels`: {type}`dict[str, struct]` the selected wheels with the
          `filename`, `sha256` and `url` fields by the suffix of the
          repository name.
        * `tools`: {type}`dict[str, dict[str, str]]` the suffix of the
          repository name of the wheel for each `X.Y` Python version and
          platform name.
        * `default_tools`: {type}`dict[str, str]` the suffix of the
          repository name of the pure Python wheel for each `X.Y` Python
          version, if there is one. It is for the platforms that are not in
          `platforms`.
    """
    logger = repo_utils.logger(name = "coverage", verbosity_level = "WARN")
    selected = {}
    tools = {}
    default_tools = {}
    for python_version, coverage_version in versions.items():
        major, _, minor = python_version.partition(".")
        whls = [struct(**whl) for whl in wheels[coverage_version]]

        pure_whl = select_whl(
            whls = whls,
            python_version = python_version,
            whl_abi_tags = ["none"],
            whl_platform_tags = ["any"],
            logger = logger,
        )
        if pure_whl:
            repo = whl_repo_name(pure_whl.filename, pure_whl.sha256)
            selected[repo] = pure_whl
            default_tools[python_version] = repo

        for name, values in platforms.items():
            # NOTE @aignas 2023-01-19: The coverage tool is not supported on
            # Windows, because the upstream coverage wrapper is written in
            # shell.
            if values["os_name"] == "windows":
                continue

            # NOTE: The `marker` of the platform is not evaluated, it only
            # excludes the platforms that have no toolchains for the Python
            # version, e.g. the freethreaded ones before 3.13, so the tools
            # for them are not used.
            p = platform(**values)
            whl = select_whl(
                whls = whls,
                python_version = python_version,
                whl_abi_tags = [
                    tag.format(major = major, minor = minor)
                    for tag in p.whl_abi_tags
                ],
                whl_platform_tags = p.whl_platform_tags,
                logger = logger,
            )
            if not whl:
                continue

            repo = whl_repo_name(whl.filename, whl.sha256)
            selected[repo] = whl
            tools.setdefault(python_version, {})[name] = repo

    return struct(
        wheels = selected,
        tools = tools,
        default_tools = default_tools,
    )

def _coverage_repositories():
    """Create the repositories of the selected wheels and the hub repository."""
    platforms = default_platforms()
    selected = select_wheels(
        versions = COVERAGE_VERSIONS,
        wheels = COVERAGE_WHEELS,
        platforms = platforms,
    )

    # The repositories are fetched lazily, so only the wheels that are used
    # get downloaded.
    for repo, whl in selected.wheels.items():
        http_archive(
            name = "{}_{}".format(_HUB_NAME, repo),
            build_file_content = _WHL_BUILD_FILE,
            patch_args = ["-p1"],
            patches = [_COVERAGE_PATCH],
            sha256 = whl.sha256,
            type = "zip",
            urls = [whl.url],
        )

    config_settings = {}
    for name, values in platforms.items():
        config_settings[name] = [
            str(Label(setting))
            for setting in values["config_settings"]
        ]

    coverage_hub_repo(
        name = _HUB_NAME,
        default_tools = selected.default_tools,
        platforms = config_settings,
        python_versions = sorted(selected.tools | selected.default_tools),
        tools = json.encode(selected.tools),
    )

def coverage_tool(python_version):
    """Return the coverage tool label and create the repositories for it.

    Args:
        python_version: {type}`str` the full Python version of the toolchain.

    Returns:
        {type}`str | None` the label of the coverage tool or `None` if there
        is no `coverage` version locked for the Python version.
    """
    major_minor = ".".join(python_version.split(".")[:2])
    if major_minor not in COVERAGE_VERSIONS:
        return None

    # This is called for each Python version that the toolchains are
    # registered for, so only select the wheels once.
    if not native.existing_rule(_HUB_NAME):
        _coverage_repositories()

    # A locked version may have no wheels that can be used.
    if major_minor not in native.existing_rule(_HUB_NAME)["python_versions"]:
        return None

    return "@{}//coverage:{}".format(_HUB_NAME, major_minor)
