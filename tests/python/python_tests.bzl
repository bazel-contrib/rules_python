# Copyright 2024 The Bazel Authors. All rights reserved.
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

"""Unit tests for //python/extensions:python.bzl bzlmod extension."""

load("@pythons_hub//:versions.bzl", "MINOR_MAPPING")
load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python:versions.bzl", "TOOL_VERSIONS")
load("//python/private:bzlmod_enabled.bzl", "BZLMOD_ENABLED")  # buildifier: disable=bzl-visibility
load("//python/private:envvars.bzl", "envvars")  # buildifier: disable=bzl-visibility
load("//python/private:python.bzl", "host_repos_for", "parse_modules")  # buildifier: disable=bzl-visibility
load("//python/private:repo_utils.bzl", "repo_utils")  # buildifier: disable=bzl-visibility
load("//python/private:toolchains_repo.bzl", "get_host_impl_repo_name")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:extension.bzl", "host_interpreters")  # buildifier: disable=bzl-visibility
load("//tests/support/mocks:mocks.bzl", "mocks")
load("//tests/support/mocks:python_ext.bzl", "python_ext")

_tests = []

def _rules_python_module(is_root = False):
    """A mock of what the real rules_python MODULE.bazel looks like."""
    return python_ext.module(
        name = "rules_python",
        defaults = [python_ext.defaults(python_version = "3.14")],
        toolchain = [python_ext.toolchain(python_version = "3.14")],
        is_root = is_root,
    )

def _test_default_from_rules_python_when_rules_python_is_root(env):
    """Verify that rules_python (as root module) default is applied."""
    py = parse_modules(
        module_ctx = python_ext.mctx(
            _rules_python_module(is_root = True),
        ),
        logger = repo_utils.logger(verbosity_level = 0, name = "python"),
    )

    # The value there should be consistent in bzlmod with the automatically
    # calculated value Please update the MINOR_MAPPING in //python:versions.bzl
    # when this part starts failing.
    env.expect.that_dict(py.config.minor_mapping).contains_exactly(MINOR_MAPPING)
    env.expect.that_collection(py.config.kwargs).has_size(0)
    env.expect.that_collection(py.config.default.keys()).contains_exactly([
        "base_urls",
        "tool_versions",
        "platforms",
    ])
    env.expect.that_str(py.default_python_version).equals("3.14")

    want_toolchain = struct(
        name = "python_3_14",
        python_version = "3.14",
        register_coverage_tool = False,
    )
    env.expect.that_collection(py.toolchains).contains_exactly([want_toolchain])

_tests.append(_test_default_from_rules_python_when_rules_python_is_root)

def _test_default_from_rules_python_when_rules_python_is_not_root(env):
    """Verify that rules_python default applies when rules_python is not the root module."""
    py = parse_modules(
        module_ctx = python_ext.mctx(
            _rules_python_module(),
        ),
        logger = repo_utils.logger(verbosity_level = 0, name = "python"),
    )

    env.expect.that_str(py.default_python_version).equals("3.14")

    want_toolchain = struct(
        name = "python_3_14",
        python_version = "3.14",
        register_coverage_tool = False,
    )
    env.expect.that_collection(py.toolchains).contains_exactly([want_toolchain])

_tests.append(_test_default_from_rules_python_when_rules_python_is_not_root)

def _test_default_with_patch_version(env):
    py = parse_modules(
        module_ctx = python_ext.mctx(
            modules = [
                python_ext.module(
                    name = "alpha",
                    is_root = True,
                    toolchain = [python_ext.toolchain(python_version = "3.11.2")],
                ),
                _rules_python_module(is_root = False),
            ],
        ),
        logger = repo_utils.logger(verbosity_level = 0, name = "python"),
    )

    env.expect.that_str(py.default_python_version).equals("3.11.2")

    want_toolchain = struct(
        name = "python_3_11_2",
        python_version = "3.11.2",
        register_coverage_tool = False,
    )
    env.expect.that_collection(py.toolchains).contains_at_least([want_toolchain])

_tests.append(_test_default_with_patch_version)

def _test_toolchain_ordering(env):
    py = parse_modules(
        module_ctx = python_ext.mctx(
            python_ext.module(
                name = "my_module",
                is_root = True,
                toolchain = [
                    python_ext.toolchain(python_version = "3.10"),
                    python_ext.toolchain(python_version = "3.10.15"),
                    python_ext.toolchain(python_version = MINOR_MAPPING["3.10"]),
                    python_ext.toolchain(python_version = "3.10.13"),
                    python_ext.toolchain(python_version = "3.11.1"),
                    python_ext.toolchain(python_version = "3.11.10"),
                    python_ext.toolchain(
                        python_version = MINOR_MAPPING["3.11"],
                        is_default = True,
                    ),
                ],
            ),
            _rules_python_module(),
        ),
        logger = repo_utils.logger(verbosity_level = 0, name = "python"),
    )
    got_versions = [
        t.python_version
        for t in py.toolchains
    ]

    env.expect.that_str(py.default_python_version).equals(MINOR_MAPPING["3.11"])
    env.expect.that_dict(py.config.minor_mapping).contains_exactly(MINOR_MAPPING)
    env.expect.that_collection(got_versions).contains_exactly([
        # First the full-version toolchains that are in minor_mapping
        # so that they get matched first if only the `python_version` is in MINOR_MAPPING
        #
        # The default version is always set in the `python_version` flag, so know, that
        # the default match will be somewhere in the first bunch.
        "3.10",
        MINOR_MAPPING["3.10"],
        "3.14",
        MINOR_MAPPING["3.11"],
        # Next, the rest, where we will match things based on the `python_version` being
        # the same
        "3.10.15",
        "3.10.13",
        "3.11.1",
        "3.11.10",
    ]).in_order()

_tests.append(_test_toolchain_ordering)

def _test_default_from_defaults(env):
    py = parse_modules(
        module_ctx = python_ext.mctx(
            python_ext.module(
                name = "my_root_module",
                defaults = [python_ext.defaults(python_version = "3.11")],
                is_root = True,
                toolchain = [
                    python_ext.toolchain(python_version = "3.10"),
                    python_ext.toolchain(python_version = "3.11"),
                    python_ext.toolchain(python_version = "3.12"),
                ],
            ),
        ),
        logger = repo_utils.logger(verbosity_level = 0, name = "python"),
    )

    env.expect.that_str(py.default_python_version).equals("3.11")

    want_toolchains = [
        struct(
            name = "python_3_" + minor_version,
            python_version = "3." + minor_version,
            register_coverage_tool = False,
        )
        for minor_version in ["10", "11", "12"]
    ]
    env.expect.that_collection(py.toolchains).contains_exactly(want_toolchains)

_tests.append(_test_default_from_defaults)

def _test_default_from_defaults_env(env):
    py = parse_modules(
        module_ctx = python_ext.mctx(
            python_ext.module(
                name = "my_root_module",
                defaults = [
                    python_ext.defaults(
                        python_version = "3.11",
                        python_version_env = "PYENV_VERSION",
                    ),
                ],
                is_root = True,
                toolchain = [
                    python_ext.toolchain(python_version = "3.10"),
                    python_ext.toolchain(python_version = "3.11"),
                    python_ext.toolchain(python_version = "3.12"),
                ],
            ),
            environ = {"PYENV_VERSION": "3.12"},
        ),
        logger = repo_utils.logger(verbosity_level = 0, name = "python"),
    )

    env.expect.that_str(py.default_python_version).equals("3.12")

    want_toolchains = [
        struct(
            name = "python_3_" + minor_version,
            python_version = "3." + minor_version,
            register_coverage_tool = False,
        )
        for minor_version in ["10", "11", "12"]
    ]
    env.expect.that_collection(py.toolchains).contains_exactly(want_toolchains)

_tests.append(_test_default_from_defaults_env)

def _test_default_from_defaults_file(env):
    py = parse_modules(
        module_ctx = python_ext.mctx(
            python_ext.module(
                name = "my_root_module",
                defaults = [
                    python_ext.defaults(
                        python_version_file = "@@//:.python-version",
                    ),
                ],
                is_root = True,
                toolchain = [
                    python_ext.toolchain(python_version = "3.10"),
                    python_ext.toolchain(python_version = "3.11"),
                    python_ext.toolchain(python_version = "3.12"),
                ],
            ),
            mock_files = {"@@//:.python-version": "3.12\n"},
        ),
        logger = repo_utils.logger(verbosity_level = 0, name = "python"),
    )

    env.expect.that_str(py.default_python_version).equals("3.12")

    want_toolchains = [
        struct(
            name = "python_3_" + minor_version,
            python_version = "3." + minor_version,
            register_coverage_tool = False,
        )
        for minor_version in ["10", "11", "12"]
    ]
    env.expect.that_collection(py.toolchains).contains_exactly(want_toolchains)

_tests.append(_test_default_from_defaults_file)

def _test_default_from_single_toolchain(env):
    py = parse_modules(
        module_ctx = python_ext.mctx(
            python_ext.module(
                name = "my_root_module",
                is_root = True,
                toolchain = [python_ext.toolchain(python_version = "3.12")],
            ),
            _rules_python_module(),
        ),
        logger = repo_utils.logger(verbosity_level = 0, name = "python"),
    )
    env.expect.that_str(py.default_python_version).equals("3.12")

_tests.append(_test_default_from_single_toolchain)

def _test_defaults_overrides_single_toolchain(env):
    py = parse_modules(
        module_ctx = python_ext.mctx(
            python_ext.module(
                name = "my_root_module",
                defaults = [
                    # This relies on rules_python registering 3.14
                    python_ext.defaults(python_version = "3.14"),
                ],
                is_root = True,
                toolchain = [python_ext.toolchain(python_version = "3.12")],
            ),
            _rules_python_module(),
        ),
        logger = repo_utils.logger(verbosity_level = 0, name = "python"),
    )
    env.expect.that_str(py.default_python_version).equals("3.14")

_tests.append(_test_defaults_overrides_single_toolchain)

def _test_defaults_overrides_toolchains_setting_is_default(env):
    py = parse_modules(
        module_ctx = python_ext.mctx(
            python_ext.module(
                name = "my_root_module",
                defaults = [python_ext.defaults(python_version = "3.13")],
                is_root = True,
                toolchain = [
                    python_ext.toolchain(python_version = "3.13"),
                    python_ext.toolchain(
                        python_version = "3.12",
                        is_default = True,
                    ),
                ],
            ),
            _rules_python_module(),
        ),
        logger = repo_utils.logger(verbosity_level = 0, name = "python"),
    )
    env.expect.that_str(py.default_python_version).equals("3.13")

_tests.append(_test_defaults_overrides_toolchains_setting_is_default)

def _test_first_occurance_of_the_toolchain_wins(env):
    py = parse_modules(
        module_ctx = python_ext.mctx(
            modules = [
                python_ext.module(
                    name = "my_module",
                    is_root = True,
                    toolchain = [python_ext.toolchain(python_version = "3.12")],
                ),
                python_ext.module(
                    name = "some_module",
                    is_root = False,
                    toolchain = [
                        python_ext.toolchain(
                            python_version = "3.12",
                            configure_coverage_tool = True,
                        ),
                    ],
                ),
                _rules_python_module(),
            ],
            environ = {
                envvars.BZLMOD_DEBUG: "1",
            },
        ),
        logger = repo_utils.logger(verbosity_level = 0, name = "python"),
    )

    env.expect.that_str(py.default_python_version).equals("3.12")

    my_module_toolchain = struct(
        name = "python_3_12",
        python_version = "3.12",
        # NOTE: coverage stays disabled even though `some_module` was
        # configuring something else.
        register_coverage_tool = False,
    )
    rules_python_toolchain = struct(
        name = "python_3_14",
        python_version = "3.14",
        register_coverage_tool = False,
    )
    env.expect.that_collection(py.toolchains).contains_exactly([
        rules_python_toolchain,
        my_module_toolchain,  # default toolchain is last
    ]).in_order()

    env.expect.that_dict(py.debug_info).contains_exactly({
        "toolchains_registered": [
            {"module": {"is_root": True, "name": "my_module"}, "name": "python_3_12"},
            {"module": {"is_root": False, "name": "rules_python"}, "name": "python_3_14"},
        ],
    })

_tests.append(_test_first_occurance_of_the_toolchain_wins)

def _test_configure_coverage_tool_python_versions(env):
    py = parse_modules(
        module_ctx = python_ext.mctx(
            modules = [
                python_ext.module(
                    name = "my_module",
                    is_root = True,
                    toolchain = [
                        python_ext.toolchain(
                            python_version = "3.12",
                            configure_coverage_tool = True,
                        ),
                        python_ext.toolchain(
                            python_version = "3.8.20",
                            configure_coverage_tool = True,
                        ),
                    ],
                ),
                _rules_python_module(),
            ],
        ),
        logger = repo_utils.logger(verbosity_level = 0, name = "python"),
    )

    env.expect.that_collection(py.toolchains).contains_exactly([
        struct(
            name = "python_3_12",
            python_version = "3.12",
            register_coverage_tool = True,
        ),
        # The `coverage` package is not bundled for this version.
        struct(
            name = "python_3_8_20",
            python_version = "3.8.20",
            register_coverage_tool = False,
        ),
        struct(
            name = "python_3_14",
            python_version = "3.14",
            register_coverage_tool = False,
        ),
    ])

_tests.append(_test_configure_coverage_tool_python_versions)

def _test_auth_overrides(env):
    py = parse_modules(
        module_ctx = python_ext.mctx(
            python_ext.module(
                name = "my_module",
                is_root = True,
                override = [
                    python_ext.override(
                        auth_patterns = {"foo": "bar"},
                        netrc = "/my/netrc",
                    ),
                ],
                toolchain = [python_ext.toolchain(python_version = "3.12")],
            ),
            _rules_python_module(),
        ),
        logger = repo_utils.logger(verbosity_level = 0, name = "python"),
    )

    env.expect.that_dict(py.config.default).contains_at_least({
        "auth_patterns": {"foo": "bar"},
        "netrc": "/my/netrc",
    })
    env.expect.that_str(py.default_python_version).equals("3.12")

    my_module_toolchain = struct(
        name = "python_3_12",
        python_version = "3.12",
        register_coverage_tool = False,
    )
    rules_python_toolchain = struct(
        name = "python_3_14",
        python_version = "3.14",
        register_coverage_tool = False,
    )
    env.expect.that_collection(py.toolchains).contains_exactly([
        rules_python_toolchain,
        my_module_toolchain,
    ]).in_order()

_tests.append(_test_auth_overrides)

def _test_libpython_override(env):
    py = parse_modules(
        module_ctx = python_ext.mctx(
            python_ext.module(
                name = "my_module",
                is_root = True,
                override = [
                    python_ext.override(libpython = "exclude"),
                ],
                toolchain = [python_ext.toolchain(python_version = "3.12")],
            ),
            _rules_python_module(),
        ),
        logger = repo_utils.logger(verbosity_level = 0, name = "python"),
    )

    env.expect.that_dict(py.config.default).contains_at_least({
        "libpython": "exclude",
    })

_tests.append(_test_libpython_override)

def _test_single_version_override_keeps_strip_prefix(env):
    # This version has `full` archives for the freethreaded builds, which use
    # a different strip_prefix.
    python_version = "3.13.0"
    py = parse_modules(
        module_ctx = python_ext.mctx(
            python_ext.module(
                name = "my_module",
                is_root = True,
                single_version_override = [
                    python_ext.single_version_override(
                        libpython = "exclude",
                        python_version = python_version,
                    ),
                ],
                toolchain = [python_ext.toolchain(python_version = "3.13")],
            ),
            _rules_python_module(),
        ),
        logger = repo_utils.logger(verbosity_level = 0, name = "python"),
    )

    env.expect.that_dict(
        py.config.default["tool_versions"][python_version]["strip_prefix"],
    ).contains_exactly(TOOL_VERSIONS[python_version]["strip_prefix"])

_tests.append(_test_single_version_override_keeps_strip_prefix)

_ARCHIVE_FLAVOR_MANIFEST = """
1111111111111111111111111111111111111111111111111111111111111111  20260414/cpython-3.14.4+20260414-x86_64-unknown-linux-gnu-install_only.tar.gz
2222222222222222222222222222222222222222222222222222222222222222  20260414/cpython-3.14.4+20260414-x86_64-unknown-linux-gnu-install_only_stripped.tar.gz
3333333333333333333333333333333333333333333333333333333333333333  20240415/cpython-3.12.3+20240415-x86_64-unknown-linux-gnu-install_only.tar.gz
4444444444444444444444444444444444444444444444444444444444444444  20260414/cpython-3.14.4+20260414-x86_64-unknown-linux-gnu-pgo+lto-full.tar.zst
"""

def _test_archive_flavor_platform_keys(env):
    py = parse_modules(
        module_ctx = python_ext.mctx(
            python_ext.module(
                name = "my_module",
                is_root = True,
                toolchain = [python_ext.toolchain(python_version = "3.14")],
            ),
        ),
        logger = repo_utils.logger(verbosity_level = 0, name = "python"),
        _default_runtime_manifest = _ARCHIVE_FLAVOR_MANIFEST,
    )
    tool_versions = py.config.default["tool_versions"]
    platform = "x86_64-unknown-linux-gnu"
    stripped = platform + "-install_only_stripped"
    full = platform + "-full"

    # The plain platform key prefers install_only.
    py_3_14 = tool_versions["3.14.4"]
    env.expect.that_str(py_3_14["sha256"][platform]).equals("1" * 64)
    env.expect.that_str(py_3_14["strip_prefix"][platform]).equals("python")

    # Each other flavor gets its own platform key.
    env.expect.that_str(py_3_14["sha256"][stripped]).equals("2" * 64)
    env.expect.that_str(py_3_14["url"][stripped][0]).contains("install_only_stripped")
    env.expect.that_str(py_3_14["strip_prefix"][stripped]).equals("python")
    env.expect.that_str(py_3_14["sha256"][full]).equals("4" * 64)
    env.expect.that_str(py_3_14["url"][full][0]).contains("-full.tar.zst")
    env.expect.that_str(py_3_14["strip_prefix"][full]).equals("python/install")

    # Releases without other flavors only have the plain platform key; the
    # other distributions fall back to it when toolchains are registered.
    py_3_12 = tool_versions["3.12.3"]
    env.expect.that_str(py_3_12["sha256"][platform]).equals("3" * 64)
    env.expect.that_collection(py_3_12["sha256"].keys()).contains_exactly([platform])

    # The distribution variants are registered as separate platforms.
    platforms = py.config.default["platforms"]
    env.expect.that_collection(platforms[stripped].target_settings).contains(
        str(Label("//python/config_settings:_is_py_pbs_distribution_install_only_stripped")),
    )
    env.expect.that_collection(platforms[platform].target_settings).contains(
        str(Label("//python/config_settings:_is_py_pbs_distribution_install_only")),
    )

_tests.append(_test_archive_flavor_platform_keys)

def _test_add_target_settings(env):
    py = parse_modules(
        module_ctx = python_ext.mctx(
            python_ext.module(
                name = "my_module",
                is_root = True,
                override = [
                    python_ext.override(
                        add_target_settings = [
                            "@@//my:custom_setting",
                        ],
                    ),
                ],
                toolchain = [python_ext.toolchain(python_version = "3.12")],
            ),
            _rules_python_module(),
        ),
        logger = repo_utils.logger(verbosity_level = 0, name = "python"),
    )

    env.expect.that_collection(
        py.config.add_target_settings,
    ).contains_exactly(["@@//my:custom_setting"])

_tests.append(_test_add_target_settings)

def _test_add_new_version(env):
    py = parse_modules(
        module_ctx = python_ext.mctx(
            python_ext.module(
                name = "my_module",
                is_root = True,
                override = [
                    python_ext.override(
                        available_python_versions = [
                            "3.12.4",
                            "3.13.0",
                            "3.13.1",
                            "3.13.99",
                        ],
                        base_urls = [],
                        minor_mapping = {
                            "3.13": "3.13.99",
                        },
                    ),
                ],
                single_version_override = [
                    python_ext.single_version_override(
                        distutils = None,
                        distutils_content = "",
                        patch_strip = 0,
                        patches = [],
                        python_version = "3.13.0",
                        sha256 = {
                            "aarch64-unknown-linux-gnu": "deadbeef",
                        },
                        strip_prefix = "prefix",
                        urls = ["example.org"],
                    ),
                ],
                single_version_platform_override = [
                    python_ext.single_version_platform_override(
                        # `coverage_tool` is declared as `attr.label` on the tag class
                        # (so bzlmod resolves it relative to the calling module), so it
                        # is a `Label`, not a plain `str`, by the time it reaches here.
                        # See https://github.com/bazel-contrib/rules_python/issues/2570.
                        coverage_tool = Label("@my_module//:specific_cov_tool"),
                        patch_strip = 2,
                        patches = ["specific-patch.txt"],
                        platform = "aarch64-unknown-linux-gnu",
                        python_version = "3.13.99",
                        sha256 = "deadb00f",
                        strip_prefix = "python",
                        urls = ["something.org", "else.org"],
                    ),
                ],
                toolchain = [python_ext.toolchain(python_version = "3.13")],
            ),
        ),
        logger = repo_utils.logger(verbosity_level = 0, name = "python"),
    )

    env.expect.that_str(py.default_python_version).equals("3.13")
    env.expect.that_collection(py.config.default["tool_versions"].keys()).contains_exactly([
        "3.12.4",
        "3.13.0",
        "3.13.1",
        "3.13.99",
    ])
    env.expect.that_dict(py.config.default["tool_versions"]["3.13.0"]).contains_exactly({
        "sha256": {"aarch64-unknown-linux-gnu": "deadbeef"},
        "strip_prefix": {"aarch64-unknown-linux-gnu": "prefix"},
        "url": {"aarch64-unknown-linux-gnu": ["example.org"]},
    })

    # The Label must be converted to its canonical string form: `python_repository`
    # (which ultimately consumes this value) declares `coverage_tool` as `attr.string`.
    coverage_tool = py.config.default["tool_versions"]["3.13.99"]["coverage_tool"]["aarch64-unknown-linux-gnu"]
    env.expect.that_str(type(coverage_tool)).equals("string")
    env.expect.that_str(coverage_tool).equals(str(Label("@my_module//:specific_cov_tool")))

    env.expect.that_dict(py.config.default["tool_versions"]["3.13.99"]).contains_exactly({
        "coverage_tool": {"aarch64-unknown-linux-gnu": coverage_tool},
        "patch_strip": {"aarch64-unknown-linux-gnu": 2},
        "patches": {"aarch64-unknown-linux-gnu": ["specific-patch.txt"]},
        "sha256": {"aarch64-unknown-linux-gnu": "deadb00f"},
        "strip_prefix": {"aarch64-unknown-linux-gnu": "python"},
        "url": {"aarch64-unknown-linux-gnu": ["something.org", "else.org"]},
    })
    env.expect.that_dict(py.config.minor_mapping).contains_exactly({
        "3.12": "3.12.4",  # The `minor_mapping` will be overriden only for the missing keys
        "3.13": "3.13.99",
    })
    env.expect.that_collection(py.toolchains).contains_exactly([
        struct(
            name = "python_3_13",
            python_version = "3.13",
            register_coverage_tool = False,
        ),
    ])

_tests.append(_test_add_new_version)

def _test_register_all_versions(env):
    py = parse_modules(
        module_ctx = python_ext.mctx(
            python_ext.module(
                name = "my_module",
                is_root = True,
                override = [
                    python_ext.override(
                        available_python_versions = [
                            "3.12.4",
                            "3.13.0",
                            "3.13.1",
                            "3.13.99",
                        ],
                        base_urls = [],
                        register_all_versions = True,
                    ),
                ],
                single_version_override = [
                    python_ext.single_version_override(
                        python_version = "3.13.0",
                        sha256 = {
                            "aarch64-unknown-linux-gnu": "deadbeef",
                        },
                        urls = ["example.org"],
                    ),
                ],
                single_version_platform_override = [
                    python_ext.single_version_platform_override(
                        platform = "aarch64-unknown-linux-gnu",
                        python_version = "3.13.99",
                        sha256 = "deadb00f",
                        urls = ["something.org"],
                    ),
                ],
                toolchain = [python_ext.toolchain(python_version = "3.13")],
            ),
        ),
        logger = repo_utils.logger(verbosity_level = 0, name = "python"),
    )

    env.expect.that_str(py.default_python_version).equals("3.13")
    env.expect.that_collection(py.config.default["tool_versions"].keys()).contains_exactly([
        "3.12.4",
        "3.13.0",
        "3.13.1",
        "3.13.99",
    ])
    env.expect.that_dict(py.config.minor_mapping).contains_exactly({
        # The mapping is calculated automatically
        "3.12": "3.12.4",
        "3.13": "3.13.99",
    })
    env.expect.that_collection(py.toolchains).contains_exactly([
        struct(
            name = name,
            python_version = version,
            register_coverage_tool = False,
        )
        for name, version in {
            "python_3_12": "3.12",
            "python_3_12_4": "3.12.4",
            "python_3_13": "3.13",
            "python_3_13_0": "3.13.0",
            "python_3_13_1": "3.13.1",
            "python_3_13_99": "3.13.99",
        }.items()
    ])

_tests.append(_test_register_all_versions)

def _test_ignore_unsupported_versions(env):
    py = parse_modules(
        module_ctx = python_ext.mctx(
            python_ext.module(
                name = "my_module",
                is_root = True,
                override = [
                    python_ext.override(
                        available_python_versions = [
                            "3.12.4",
                            "3.13.0",
                            "3.13.1",
                        ],
                        base_urls = [],
                        minor_mapping = {
                            "3.12": "3.12.4",
                            "3.13": "3.13.1",
                        },
                    ),
                ],
                single_version_override = [
                    python_ext.single_version_override(
                        python_version = "3.13.0",
                        sha256 = {
                            "aarch64-unknown-linux-gnu": "deadbeef",
                        },
                        urls = ["example.org"],
                    ),
                ],
                single_version_platform_override = [
                    python_ext.single_version_platform_override(
                        platform = "aarch64-unknown-linux-gnu",
                        python_version = "3.13.99",
                        sha256 = "deadb00f",
                        urls = ["something.org"],
                    ),
                ],
                toolchain = [
                    python_ext.toolchain(python_version = "3.11"),
                    python_ext.toolchain(python_version = "3.12"),
                    python_ext.toolchain(
                        python_version = "3.13",
                        is_default = True,
                    ),
                ],
            ),
        ),
        logger = repo_utils.logger(verbosity_level = 0, name = "python"),
    )

    env.expect.that_str(py.default_python_version).equals("3.13")
    env.expect.that_collection(py.config.default["tool_versions"].keys()).contains_exactly([
        "3.12.4",
        "3.13.0",
        "3.13.1",
    ])
    env.expect.that_dict(py.config.minor_mapping).contains_exactly({
        # The mapping is calculated automatically
        "3.12": "3.12.4",
        "3.13": "3.13.1",
    })
    env.expect.that_collection(py.toolchains).contains_exactly([
        struct(
            name = name,
            python_version = version,
            register_coverage_tool = False,
        )
        for name, version in {
            # NOTE: that '3.11' wont be actually registered and present in the
            # `tool_versions` above.
            "python_3_11": "3.11",
            "python_3_12": "3.12",
            "python_3_13": "3.13",
        }.items()
    ])

_tests.append(_test_ignore_unsupported_versions)

def _test_add_patches(env):
    py = parse_modules(
        module_ctx = python_ext.mctx(
            python_ext.module(
                name = "my_module",
                is_root = True,
                override = [
                    python_ext.override(
                        available_python_versions = ["3.13.0"],
                        base_urls = [],
                        minor_mapping = {
                            "3.13": "3.13.0",
                        },
                    ),
                ],
                single_version_override = [
                    python_ext.single_version_override(
                        distutils = None,
                        distutils_content = "",
                        patch_strip = 1,
                        patches = ["common.txt"],
                        python_version = "3.13.0",
                        sha256 = {
                            "aarch64-apple-darwin": "deadbeef",
                            "aarch64-unknown-linux-gnu": "deadbeef",
                        },
                        strip_prefix = "prefix",
                        urls = ["example.org"],
                    ),
                ],
                single_version_platform_override = [
                    python_ext.single_version_platform_override(
                        coverage_tool = "specific_cov_tool",
                        patch_strip = 2,
                        patches = ["specific-patch.txt"],
                        platform = "aarch64-unknown-linux-gnu",
                        python_version = "3.13.0",
                        sha256 = "deadb00f",
                        strip_prefix = "python",
                        urls = ["something.org", "else.org"],
                    ),
                ],
                toolchain = [python_ext.toolchain(python_version = "3.13")],
            ),
        ),
        logger = repo_utils.logger(verbosity_level = 0, name = "python"),
    )

    env.expect.that_str(py.default_python_version).equals("3.13")
    env.expect.that_dict(py.config.default["tool_versions"]).contains_exactly({
        "3.13.0": {
            "coverage_tool": {"aarch64-unknown-linux-gnu": "specific_cov_tool"},
            "patch_strip": {"aarch64-apple-darwin": 1, "aarch64-unknown-linux-gnu": 2},
            "patches": {
                "aarch64-apple-darwin": ["common.txt"],
                "aarch64-unknown-linux-gnu": ["specific-patch.txt"],
            },
            "sha256": {"aarch64-apple-darwin": "deadbeef", "aarch64-unknown-linux-gnu": "deadb00f"},
            "strip_prefix": {"aarch64-apple-darwin": "prefix", "aarch64-unknown-linux-gnu": "python"},
            "url": {
                "aarch64-apple-darwin": ["example.org"],
                "aarch64-unknown-linux-gnu": ["something.org", "else.org"],
            },
        },
    })
    env.expect.that_dict(py.config.minor_mapping).contains_exactly({
        "3.13": "3.13.0",
    })
    env.expect.that_collection(py.toolchains).contains_exactly([
        struct(
            name = "python_3_13",
            python_version = "3.13",
            register_coverage_tool = False,
        ),
    ])

_tests.append(_test_add_patches)

def _test_fail_two_overrides(env):
    errors = []
    parse_modules(
        module_ctx = python_ext.mctx(
            python_ext.module(
                name = "my_module",
                is_root = True,
                override = [
                    python_ext.override(base_urls = ["foo"]),
                    python_ext.override(base_urls = ["bar"]),
                ],
                toolchain = [python_ext.toolchain(python_version = "3.13")],
            ),
        ),
        _fail = errors.append,
        logger = repo_utils.logger(verbosity_level = 0, name = "python"),
    )
    env.expect.that_collection(errors).contains_exactly([
        "Only a single 'python.override' can be present",
    ])

_tests.append(_test_fail_two_overrides)

def _test_minor_mapping_errors(env):
    for minor_mapping, want_error in [
        (
            {"3.13.1": "3.13.1"},
            "Expected the `minor_mapping` key to be of `X.Y` format " +
            "but got `3.13.1`",
        ),
        (
            {"foo": "3.13.1"},
            "Expected the `minor_mapping` key to be of `X.Y` format " +
            "but got `foo`",
        ),
        (
            {"3.13a1": "3.13.1"},
            "Expected the `minor_mapping` key to be of `X.Y` format " +
            "but got `3.13a1`",
        ),
        (
            {"3.13.post1": "3.13.1"},
            "Expected the `minor_mapping` key to be of `X.Y` format " +
            "but got `3.13.post1`",
        ),
        (
            {"3.13.dev0": "3.13.1"},
            "Expected the `minor_mapping` key to be of `X.Y` format " +
            "but got `3.13.dev0`",
        ),
        (
            {"3.13+local": "3.13.1"},
            "Expected the `minor_mapping` key to be of `X.Y` format " +
            "but got `3.13+local`",
        ),
        (
            {"3.13": "foo"},
            "Expected the `minor_mapping` value to be a valid PEP 440 " +
            "version but got `foo`",
        ),
    ]:
        errors = []
        parse_modules(
            module_ctx = python_ext.mctx(
                python_ext.module(
                    name = "my_module",
                    is_root = True,
                    override = [
                        python_ext.override(minor_mapping = minor_mapping),
                    ],
                    toolchain = [python_ext.toolchain(python_version = "3.13")],
                ),
            ),
            _fail = errors.append,
            logger = repo_utils.logger(verbosity_level = 0, name = "python"),
        )
        actual = env.expect.where(minor_mapping = minor_mapping)
        actual.that_collection(errors).contains_exactly([want_error])

_tests.append(_test_minor_mapping_errors)

def _test_single_version_override_errors(env):
    for test in [
        struct(
            overrides = [
                python_ext.single_version_override(
                    distutils_content = "foo",
                    python_version = "3.12.4",
                ),
                python_ext.single_version_override(
                    distutils_content = "foo",
                    python_version = "3.12.4",
                ),
            ],
            want_error = "Only a single 'python.single_version_override' can be present for '3.12.4'",
        ),
        struct(
            overrides = [
                python_ext.single_version_override(
                    distutils_content = "foo",
                    python_version = "3.13.99",
                ),
            ],
            want_error = "When introducing a new python_version '3.13.99', 'sha256' and 'urls' must be specified",
        ),
    ]:
        errors = []
        parse_modules(
            module_ctx = python_ext.mctx(
                python_ext.module(
                    name = "my_module",
                    is_root = True,
                    single_version_override = test.overrides,
                    toolchain = [python_ext.toolchain(python_version = "3.13")],
                ),
            ),
            _fail = errors.append,
            logger = repo_utils.logger(verbosity_level = 0, name = "python"),
        )
        env.expect.that_collection(errors).contains_exactly([test.want_error])

_tests.append(_test_single_version_override_errors)

def _test_single_version_platform_override_errors(env):
    for test in [
        struct(
            overrides = [
                python_ext.single_version_platform_override(
                    coverage_tool = "foo",
                    platform = "foo",
                    python_version = "3.12.4",
                ),
                python_ext.single_version_platform_override(
                    coverage_tool = "foo",
                    platform = "foo",
                    python_version = "3.12.4",
                ),
            ],
            want_error = "Only a single 'python.single_version_platform_override' can be present for '(\"3.12.4\", \"foo\")'",
        ),
        struct(
            overrides = [
                python_ext.single_version_platform_override(
                    platform = "foo",
                    python_version = "3.12",
                ),
            ],
            want_error = "The 'python_version' attribute needs to specify the full version in at least 'X.Y.Z' format, got: '3.12'",
        ),
        struct(
            overrides = [
                python_ext.single_version_platform_override(
                    platform = "foo",
                    python_version = "foo",
                ),
            ],
            want_error = "The 'python_version' attribute needs to be a valid PEP 440 version, got: 'foo'",
        ),
    ]:
        errors = []
        parse_modules(
            module_ctx = python_ext.mctx(
                python_ext.module(
                    name = "my_module",
                    is_root = True,
                    single_version_platform_override = test.overrides,
                    toolchain = [python_ext.toolchain(python_version = "3.13")],
                ),
            ),
            _fail = lambda *a: errors.append(" ".join(a)),
            logger = repo_utils.logger(verbosity_level = 0, name = "python"),
        )
        env.expect.that_collection(errors).contains_exactly([test.want_error])

_tests.append(_test_single_version_platform_override_errors)

# TODO @aignas 2024-09-03: add failure tests:
# * incorrect platform failure
# * missing python_version failure

def _host_toolchains():
    linux = struct(os_name = "linux", arch = "x86_64")
    windows = struct(os_name = "windows", arch = "aarch64")
    return [
        struct(
            name = "python_3_9",
            compatible_version = "3.9",
            full_python_version = "3.9.25",
            impl_repos = {
                "python_3_9_x86_64-unknown-linux-gnu": ("x86_64-unknown-linux-gnu", linux),
            },
        ),
        struct(
            name = "python_3_9_5",
            compatible_version = "3.9.5",
            full_python_version = "3.9.5",
            impl_repos = {
                "python_3_9_5_x86_64-unknown-linux-gnu": ("x86_64-unknown-linux-gnu", linux),
            },
        ),
        struct(
            name = "python_3_9_10",
            compatible_version = "3.9.10",
            full_python_version = "3.9.10",
            impl_repos = {
                "python_3_9_10_aarch64-pc-windows-msvc": ("aarch64-pc-windows-msvc", windows),
            },
        ),
    ]

def _test_host_repos_list_every_platform(env):
    got = host_repos_for(_host_toolchains())

    env.expect.that_collection([r.name for r in got]).contains_exactly([
        "python_3_9_host",
        "python_3_9_5_host",
        "python_3_9_10_host",
    ]).in_order()

    # The own runtime comes first, then the other 3.9 releases, newest
    # first. The host's runtime is picked when the repo is fetched.
    env.expect.that_collection(got[0].kwargs["platforms"]).contains_exactly([
        "x86_64-unknown-linux-gnu",
        "0_aarch64-pc-windows-msvc",
        "1_x86_64-unknown-linux-gnu",
    ]).in_order()
    env.expect.that_dict(got[0].kwargs["os_names"]).contains_exactly({
        "0": "linux",
        "1": "windows",
        "2": "linux",
    })
    env.expect.that_dict(got[0].kwargs["impl_repo_names"]).contains_exactly({
        "0": "python_3_9_x86_64-unknown-linux-gnu",
        "1": "python_3_9_10_aarch64-pc-windows-msvc",
        "2": "python_3_9_5_x86_64-unknown-linux-gnu",
    })
    env.expect.that_collection(got[2].kwargs["platforms"]).contains_exactly([
        "aarch64-pc-windows-msvc",
    ])

    # The pip extension reads these to skip versions without a host runtime.
    env.expect.that_dict({
        r.name: r.platforms
        for r in got
    }).contains_exactly({
        "python_3_9_10_host": ["windows_aarch64"],
        "python_3_9_5_host": ["linux_x86_64"],
        "python_3_9_host": ["linux_x86_64", "windows_aarch64"],
    })

_tests.append(_test_host_repos_list_every_platform)

def _pick_host_runtimes(host_repos, *, os_name, cpu_name):
    """Runs the host repo selection and the pip host check on the same data.

    Returns:
        struct with `impl_repo_names`, the runtime each host repo picks (`None`
        if it has none for the host), and `pip_interpreters`, the host repos
        the pip extension keeps.
    """
    impl_repo_names = {}
    for host_repo in host_repos:
        rctx = mocks.rctx(attr = host_repo.kwargs)
        impl_repo_names[host_repo.name] = get_host_impl_repo_name(
            rctx = rctx,
            logger = repo_utils.logger(rctx, printer = lambda *_: None),
            python_version = "",
            os_name = os_name,
            cpu_name = cpu_name,
            platforms = host_repo.kwargs["platforms"],
        )
    pip_interpreters = host_interpreters(
        mocks.mctx(os_name = os_name, arch_name = cpu_name),
        {r.name: r.name for r in host_repos},
        {r.name: r.platforms for r in host_repos},
    )
    return struct(
        impl_repo_names = impl_repo_names,
        pip_interpreters = sorted(pip_interpreters),
    )

def _test_host_repos_round_trip(env):
    host_repos = host_repos_for(_host_toolchains())

    # The own runtime wins over the 3.9.5 fallback for the same host.
    got = _pick_host_runtimes(host_repos, os_name = "linux", cpu_name = "x86_64")
    env.expect.that_dict(got.impl_repo_names).contains_exactly({
        "python_3_9_10_host": None,
        "python_3_9_5_host": "python_3_9_5_x86_64-unknown-linux-gnu",
        "python_3_9_host": "python_3_9_x86_64-unknown-linux-gnu",
    })
    env.expect.that_collection(got.pip_interpreters).contains_exactly([
        "python_3_9_5_host",
        "python_3_9_host",
    ])

    got = _pick_host_runtimes(host_repos, os_name = "windows", cpu_name = "aarch64")
    env.expect.that_dict(got.impl_repo_names).contains_exactly({
        "python_3_9_10_host": "python_3_9_10_aarch64-pc-windows-msvc",
        "python_3_9_5_host": None,
        "python_3_9_host": "python_3_9_10_aarch64-pc-windows-msvc",
    })
    env.expect.that_collection(got.pip_interpreters).contains_exactly([
        "python_3_9_10_host",
        "python_3_9_host",
    ])

    got = _pick_host_runtimes(host_repos, os_name = "osx", cpu_name = "aarch64")
    env.expect.that_dict(got.impl_repo_names).contains_exactly({
        "python_3_9_10_host": None,
        "python_3_9_5_host": None,
        "python_3_9_host": None,
    })
    env.expect.that_collection(got.pip_interpreters).contains_exactly([])

_tests.append(_test_host_repos_round_trip)

def _test_host_repos_fallbacks_of_mixed_flavors(env):
    linux = struct(os_name = "linux", arch = "x86_64")
    windows = struct(os_name = "windows", arch = "x86_64")
    got = host_repos_for([
        struct(
            name = "python_3_13",
            compatible_version = "3.13",
            full_python_version = "3.13.11",
            impl_repos = {
                "python_3_13_x86_64-pc-windows-msvc": ("x86_64-pc-windows-msvc", windows),
            },
        ),
        struct(
            name = "python_3_13_10",
            compatible_version = "3.13.10",
            full_python_version = "3.13.10",
            impl_repos = {
                "python_3_13_10_x86_64-unknown-linux-gnu-freethreaded": ("x86_64-unknown-linux-gnu-freethreaded", linux),
            },
        ),
        struct(
            name = "python_3_13_5",
            compatible_version = "3.13.5",
            full_python_version = "3.13.5",
            impl_repos = {
                "python_3_13_5_x86_64-unknown-linux-gnu": ("x86_64-unknown-linux-gnu", linux),
            },
        ),
    ])

    # Across releases the newest fallback comes first whatever its flavor,
    # as on `main`, and the attributes at each index belong to the platform
    # at that index.
    env.expect.that_collection(got[0].kwargs["platforms"]).contains_exactly([
        "x86_64-pc-windows-msvc",
        "0_x86_64-unknown-linux-gnu-freethreaded",
        "1_x86_64-unknown-linux-gnu",
    ]).in_order()
    env.expect.that_dict(got[0].kwargs["impl_repo_names"]).contains_exactly({
        "0": "python_3_13_x86_64-pc-windows-msvc",
        "1": "python_3_13_10_x86_64-unknown-linux-gnu-freethreaded",
        "2": "python_3_13_5_x86_64-unknown-linux-gnu",
    })
    env.expect.that_dict(got[0].kwargs["python_versions"]).contains_exactly({
        "0": "3.13.11",
        "1": "3.13.10",
        "2": "3.13.5",
    })
    env.expect.that_dict(got[0].kwargs["os_names"]).contains_exactly({
        "0": "windows",
        "1": "linux",
        "2": "linux",
    })

    got = _pick_host_runtimes(got, os_name = "linux", cpu_name = "x86_64")
    env.expect.that_str(got.impl_repo_names["python_3_13_host"]).equals(
        "python_3_13_10_x86_64-unknown-linux-gnu-freethreaded",
    )

_tests.append(_test_host_repos_fallbacks_of_mixed_flavors)

def _test_host_repos_fallback_keys_do_not_replace_own(env):
    linux = struct(os_name = "linux", arch = "x86_64")
    windows = struct(os_name = "windows", arch = "x86_64")
    got = host_repos_for([
        struct(
            name = "python_3_9",
            compatible_version = "3.9",
            full_python_version = "3.9.25",
            impl_repos = {
                "python_3_9_0_custom": ("0_custom", linux),
            },
        ),
        struct(
            name = "python_3_9_5",
            compatible_version = "3.9.5",
            full_python_version = "3.9.5",
            impl_repos = {
                "python_3_9_5_custom": ("custom", windows),
            },
        ),
    ])

    env.expect.that_collection(got[0].kwargs["platforms"]).contains_exactly([
        "0_custom",
        "0_0_custom",
    ]).in_order()
    env.expect.that_dict(got[0].kwargs["impl_repo_names"]).contains_exactly({
        "0": "python_3_9_0_custom",
        "1": "python_3_9_5_custom",
    })

_tests.append(_test_host_repos_fallback_keys_do_not_replace_own)

def _test_host_repos_fallback_prefers_regular_over_freethreaded(env):
    linux = struct(os_name = "linux", arch = "x86_64")
    windows = struct(os_name = "windows", arch = "x86_64")
    got = host_repos_for([
        struct(
            name = "python_3_13",
            compatible_version = "3.13",
            full_python_version = "3.13.11",
            impl_repos = {
                "python_3_13_x86_64-pc-windows-msvc": ("x86_64-pc-windows-msvc", windows),
            },
        ),
        struct(
            name = "python_3_13_5",
            compatible_version = "3.13.5",
            full_python_version = "3.13.5",
            # The freethreaded build is registered first on purpose.
            impl_repos = {
                "python_3_13_5_x86_64-unknown-linux-gnu-freethreaded": ("x86_64-unknown-linux-gnu-freethreaded", linux),
                "python_3_13_5_x86_64-unknown-linux-gnu-full": ("x86_64-unknown-linux-gnu-full", linux),
            },
        ),
    ])

    # Within a release, a freethreaded build never comes before a regular
    # one, as on `main`.
    env.expect.that_collection(got[0].kwargs["platforms"]).contains_exactly([
        "x86_64-pc-windows-msvc",
        "0_x86_64-unknown-linux-gnu-full",
        "1_x86_64-unknown-linux-gnu-freethreaded",
    ]).in_order()

    got = _pick_host_runtimes(got, os_name = "linux", cpu_name = "x86_64")
    env.expect.that_str(got.impl_repo_names["python_3_13_host"]).equals(
        "python_3_13_5_x86_64-unknown-linux-gnu-full",
    )

_tests.append(_test_host_repos_fallback_prefers_regular_over_freethreaded)

def python_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)

def register_python_tests(name):
    """Registers the python tests if Bzlmod is enabled, otherwise defines an empty test_suite.

    Args:
        name: The name of the test target.
    """
    if BZLMOD_ENABLED:
        python_test_suite(name = name)
    else:
        native.test_suite(
            name = name,
            tests = [],
        )
