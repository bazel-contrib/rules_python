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

""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("@rules_testing//lib:truth.bzl", "subjects")
load("//python/private:envvars.bzl", "envvars")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:default_platforms.bzl", "default_platforms")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:extension.bzl", "build_config", "host_interpreters", "parse_modules")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:platform.bzl", _plat = "platform")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:whl_config_setting.bzl", "whl_config_setting")  # buildifier: disable=bzl-visibility
load("//tests/support/mocks:mocks.bzl", "mocks")
load(":pip_parse.bzl", _configure = "configure", _parse = "pip_parse")

_tests = []

_CONFIGURE_REQUIREMENTS = """\
simple==0.0.1 \
    --hash=sha256:deadbeef \
    --hash=sha256:deadbaaf
other-pkg==0.0.2 \
    --hash=sha256:deadbeef \
    --hash=sha256:deadbaaf
transitive-pkg==0.0.3 \
    --hash=sha256:deadbeef \
    --hash=sha256:deadbaaf
"""

_CONFIGURE_PYPROJECT = """\
[project]
dependencies = ["simple"]

[dependency-groups]
dev = ["other-pkg"]
test = ["simple"]
"""

_SIMPLE_UV_LOCK = """\
[[package]]
name = "simple"
version = "0.0.1"
source = { registry = "https://pypi.org/simple" }
wheels = [
    { url = "https://files.pythonhosted.org/packages/simple-0.0.1-py3-none-any.whl", hash = "sha256:deadbeef" },
]
"""

def _pypi_mock_mctx(*modules, os_name = "unittest", arch_name = "exotic", environ = {}, read = None, mock_files = {}):
    _ = read  # @unused
    return mocks.mctx(
        modules = list(modules),
        os_name = os_name,
        arch_name = arch_name,
        environ = environ,
        mock_files = {
            "requirements.txt": """\
simple==0.0.1 \
    --hash=sha256:deadbeef \
    --hash=sha256:deadbaaf""",
        } | mock_files,
    )

def _default(
        *,
        arch_name = None,
        auth_patterns = None,
        config_settings = None,
        default_hub = "",
        env = None,
        envsubst = None,
        index_url = None,
        marker = None,
        netrc = None,
        os_name = None,
        platform = None,
        pyproject_toml = None,
        unified_hub_requirements_bzl = False,
        whl_platform_tags = None,
        whl_abi_tags = None):
    return struct(
        arch_name = arch_name,
        auth_patterns = auth_patterns or {},
        config_settings = config_settings,
        default_hub = default_hub,
        env = env or {},
        envsubst = envsubst or [],
        index_url = index_url or "",
        marker = marker or "",
        netrc = netrc,
        os_name = os_name,
        platform = platform,
        pyproject_toml = pyproject_toml,
        unified_hub_requirements_bzl = unified_hub_requirements_bzl,
        whl_abi_tags = whl_abi_tags or [],
        whl_platform_tags = whl_platform_tags or [],
    )

def _default_whl_abi_tags(os, cpu, freethreaded):
    platform = "{}_{}{}".format(os, cpu, freethreaded)
    return default_platforms()[platform]["whl_abi_tags"]

# The default value for the default platforms tags use in `_mod`.
_default_tags_default = [
    _default(
        platform = "{}_{}{}".format(os, cpu, freethreaded),
        os_name = os,
        arch_name = cpu,
        config_settings = [
            "@platforms//os:{}".format(os),
            "@platforms//cpu:{}".format(cpu),
        ],
        whl_abi_tags = _default_whl_abi_tags(os, cpu, freethreaded),
        whl_platform_tags = whl_platform_tags,
    )
    for (os, cpu, freethreaded), whl_platform_tags in {
        ("linux", "x86_64", ""): ["linux_x86_64", "manylinux_*_x86_64"],
        ("linux", "x86_64", "_freethreaded"): ["linux_x86_64", "manylinux_*_x86_64"],
        ("linux", "aarch64", ""): ["linux_aarch64", "manylinux_*_aarch64"],
        ("osx", "aarch64", ""): ["macosx_*_arm64"],
        ("windows", "aarch64", ""): ["win_arm64"],
    }.items()
]

def _dep(*, name, extra_targets = []):
    return struct(
        name = name,
        extra_targets = extra_targets,
    )

def _mod(
        *,
        name,
        default = _default_tags_default,
        parse = [],
        override = [],
        whl_mods = [],
        dep = [],
        configure = [],
        is_root = True):
    return struct(
        name = name,
        tags = struct(
            configure = configure,
            parse = parse,
            override = override,
            whl_mods = whl_mods,
            default = default,
            dep = dep,
        ),
        is_root = is_root,
    )

def _parse_modules(env, **kwargs):
    return env.expect.that_struct(
        parse_modules(**kwargs),
        attrs = dict(
            configured_hubs = subjects.dict,
            declared_deps = subjects.dict,
            default_hub = subjects.str,
            exposed_packages = subjects.dict,
            hub_group_map = subjects.dict,
            hub_whl_map = subjects.dict,
            unified_hub_requirements_bzl = subjects.bool,
            whl_libraries = subjects.dict,
            whl_mods = subjects.dict,
        ),
    )

def _build_config(env, **kwargs):
    return env.expect.that_struct(
        build_config(
            enable_pipstar_extract = True,
            **kwargs
        ),
        attrs = dict(
            auth_patterns = subjects.dict,
            netrc = subjects.str,
            platforms = subjects.dict,
        ),
    )

def _test_simple(env):
    pypi = _parse_modules(
        env,
        module_ctx = _pypi_mock_mctx(
            _mod(
                name = "rules_python",
                parse = [
                    _parse(
                        hub_name = "pypi",
                        python_version = "3.15",
                        simpleapi_skip = ["simple"],
                        requirements_lock = "requirements.txt",
                    ),
                ],
            ),
            os_name = "linux",
            arch_name = "x86_64",
        ),
        available_interpreters = {
            "python_3_15_host": "unit_test_interpreter_target",
        },
        interpreter_platforms = {"python_3_15_host": ["linux_x86_64"]},
        minor_mapping = {"3.15": "3.15.19"},
    )

    pypi.exposed_packages().contains_exactly({"pypi": ["simple"]})
    pypi.hub_group_map().contains_exactly({"pypi": {}})
    pypi.hub_whl_map().contains_exactly({"pypi": {
        "simple": {
            "pypi_315_simple": [
                whl_config_setting(
                    version = "3.15",
                ),
            ],
        },
    }})
    pypi.whl_libraries().contains_exactly({
        "pypi_315_simple": {
            "config_load": "@pypi//:config.bzl",
            "dep_template": "@pypi//{name}:{target}",
            "python_interpreter_target": "unit_test_interpreter_target",
            "requirement": "simple==0.0.1 --hash=sha256:deadbeef --hash=sha256:deadbaaf",
        },
    })
    pypi.whl_mods().contains_exactly({})

_tests.append(_test_simple)

def _test_pip_parse_pyproject_toml(env):
    # pip.parse() reads the version from pyproject.toml's requires-python when
    # python_version is not set explicitly. Verify it works both when the
    # toolchain was registered by full version (python_3_15_19_host) and when
    # registered by minor version (python_3_15_host).
    for available_interpreters in [
        {"python_3_15_19_host": "unit_test_interpreter_target"},
        {"python_3_15_host": "unit_test_interpreter_target"},
    ]:
        pypi = _parse_modules(
            env,
            module_ctx = _pypi_mock_mctx(
                _mod(
                    name = "rules_python",
                    parse = [
                        _parse(
                            hub_name = "pypi",
                            pyproject_toml = "pyproject.toml",
                            simpleapi_skip = ["simple"],
                            requirements_lock = "requirements.txt",
                        ),
                    ],
                ),
                os_name = "linux",
                arch_name = "x86_64",
                mock_files = {
                    "pyproject.toml": "[project]\nrequires-python = \"==3.15.19\"\n",
                },
            ),
            available_interpreters = available_interpreters,
            interpreter_platforms = {
                name: ["linux_x86_64"]
                for name in available_interpreters
            },
            minor_mapping = {"3.15": "3.15.19"},
        )

        # Resolves identically to passing python_version = "3.15.19" explicitly:
        # the full version drives interpreter selection, hub naming uses major.minor.
        pypi.exposed_packages().contains_exactly({"pypi": ["simple"]})
        pypi.hub_whl_map().contains_exactly({"pypi": {
            "simple": {
                "pypi_315_simple": [
                    whl_config_setting(
                        version = "3.15",
                    ),
                ],
            },
        }})
        pypi.whl_libraries().contains_exactly({
            "pypi_315_simple": {
                "config_load": "@pypi//:config.bzl",
                "dep_template": "@pypi//{name}:{target}",
                "python_interpreter_target": "unit_test_interpreter_target",
                "requirement": "simple==0.0.1 --hash=sha256:deadbeef --hash=sha256:deadbaaf",
            },
        })

_tests.append(_test_pip_parse_pyproject_toml)

def _test_simple_isolated(env):
    """Simulate `isolate = True` with parse_modules.

    No pip.default tags, but requirements parsing still produces the expected
    hub output.
    """
    pypi = _parse_modules(
        env,
        module_ctx = _pypi_mock_mctx(
            _mod(
                name = "my_module",
                default = [],  # no platform tags
                parse = [
                    _parse(
                        hub_name = "pypi",
                        python_version = "3.15",
                        simpleapi_skip = ["simple"],
                        requirements_lock = "requirements.txt",
                    ),
                ],
            ),
            os_name = "linux",
            arch_name = "x86_64",
        ),
        available_interpreters = {
            "python_3_15_host": "unit_test_interpreter_target",
        },
        interpreter_platforms = {"python_3_15_host": ["linux_x86_64"]},
        minor_mapping = {"3.15": "3.15.19"},
    )

    pypi.exposed_packages().contains_exactly({"pypi": ["simple"]})
    pypi.hub_group_map().contains_exactly({"pypi": {}})
    pypi.hub_whl_map().contains_exactly({"pypi": {
        "simple": {
            "pypi_315_simple": [
                whl_config_setting(
                    version = "3.15",
                ),
            ],
        },
    }})
    pypi.whl_libraries().contains_exactly({
        "pypi_315_simple": {
            "config_load": "@pypi//:config.bzl",
            "dep_template": "@pypi//{name}:{target}",
            "python_interpreter_target": "unit_test_interpreter_target",
            "requirement": "simple==0.0.1 --hash=sha256:deadbeef --hash=sha256:deadbaaf",
        },
    })
    pypi.whl_mods().contains_exactly({})

_tests.append(_test_simple_isolated)

def _test_build_pipstar_platform(env):
    config = _build_config(
        env,
        module_ctx = _pypi_mock_mctx(
            _mod(
                name = "rules_python",
                default = [
                    _default(
                        platform = "myplat",
                        os_name = "linux",
                        arch_name = "x86_64",
                        config_settings = [
                            "@platforms//os:linux",
                            "@platforms//cpu:x86_64",
                        ],
                    ),
                    _default(),
                    _default(
                        platform = "myplat2",
                        os_name = "linux",
                        arch_name = "x86_64",
                        config_settings = [
                            "@platforms//os:linux",
                            "@platforms//cpu:x86_64",
                        ],
                    ),
                    _default(platform = "myplat2"),
                    _default(
                        netrc = "my_netrc",
                        auth_patterns = {"foo": "bar"},
                    ),
                ],
            ),
        ),
    )
    config.auth_patterns().contains_exactly({"foo": "bar"})
    config.netrc().equals("my_netrc")
    config.platforms().contains_exactly({
        "myplat": struct(
            name = "myplat",
            os_name = "linux",
            arch_name = "x86_64",
            config_settings = [
                "@platforms//os:linux",
                "@platforms//cpu:x86_64",
            ],
            env = {"implementation_name": "cpython"},
            marker = "",
            whl_abi_tags = ["none", "abi3", "cp{major}{minor}"],
            whl_platform_tags = ["any"],
        ),
    } | {
        name: _plat(**values)
        for name, values in default_platforms().items()
    })

_tests.append(_test_build_pipstar_platform)

def _test_multiple_default_tags(env):
    """Test that multiple pip.default tags do not trigger duplicate default hub failures.

    Only when multiple tags explicitly define default_hub should it fail.
    """
    pypi = _parse_modules(
        env,
        module_ctx = _pypi_mock_mctx(
            _mod(
                name = "rules_python",
                default = _default_tags_default + [
                    _default(platform = "extra_custom_platform"),
                ],
                parse = [
                    _parse(
                        hub_name = "pypi",
                        python_version = "3.15",
                        simpleapi_skip = ["simple"],
                        requirements_lock = "requirements.txt",
                    ),
                ],
            ),
            os_name = "linux",
            arch_name = "x86_64",
        ),
        available_interpreters = {
            "python_3_15_host": "unit_test_interpreter_target",
        },
        interpreter_platforms = {"python_3_15_host": ["linux_x86_64"]},
        minor_mapping = {"3.15": "3.15.19"},
    )
    pypi.exposed_packages().contains_exactly({"pypi": ["simple"]})

_tests.append(_test_multiple_default_tags)

def _test_name_collision_no_env(env):
    """Test that a hub named 'pypi' is NOT renamed when the env var is not set."""
    pypi = _parse_modules(
        env,
        module_ctx = _pypi_mock_mctx(
            _mod(
                name = "rules_python",
                parse = [
                    _parse(
                        hub_name = "pypi",
                        python_version = "3.15",
                        simpleapi_skip = ["simple"],
                        requirements_lock = "requirements.txt",
                    ),
                ],
            ),
            os_name = "linux",
            arch_name = "x86_64",
            environ = {},  # Env var NOT set
        ),
        available_interpreters = {
            "python_3_15_host": "unit_test_interpreter_target",
        },
        interpreter_platforms = {"python_3_15_host": ["linux_x86_64"]},
        minor_mapping = {"3.15": "3.15.19"},
    )

    # The hub name remains 'pypi'
    pypi.exposed_packages().contains_exactly({"pypi": ["simple"]})
    pypi.default_hub().equals(None)

_tests.append(_test_name_collision_no_env)

def _test_name_collision_with_env(env):
    """Test that a hub named 'pypi' is silently renamed to module_name_pypi and routed as default_hub when the env var is set."""
    pypi = _parse_modules(
        env,
        module_ctx = _pypi_mock_mctx(
            _mod(
                name = "rules_python",
                parse = [
                    _parse(
                        hub_name = "pypi",
                        python_version = "3.15",
                        simpleapi_skip = ["simple"],
                        requirements_lock = "requirements.txt",
                    ),
                ],
            ),
            os_name = "linux",
            arch_name = "x86_64",
            environ = {envvars.PYPI_HUB_RESERVED: "1"},
        ),
        available_interpreters = {
            "python_3_15_host": "unit_test_interpreter_target",
        },
        interpreter_platforms = {"python_3_15_host": ["linux_x86_64"]},
        minor_mapping = {"3.15": "3.15.19"},
    )

    # The hub name is renamed to 'rules_python_pypi'
    pypi.exposed_packages().contains_exactly({"rules_python_pypi": ["simple"]})

    # It is used as the default_hub
    pypi.default_hub().equals("rules_python_pypi")

_tests.append(_test_name_collision_with_env)

def _test_default_hub_precedence(env):
    """Test that pip.default(default_hub = ...) has precedence over the fallback renamed default hub."""
    pypi = _parse_modules(
        env,
        module_ctx = _pypi_mock_mctx(
            _mod(
                name = "rules_python",
                default = _default_tags_default + [
                    _default(
                        platform = "extra_custom_platform",
                        default_hub = "other_pypi",
                    ),
                ],
                parse = [
                    _parse(
                        hub_name = "pypi",
                        python_version = "3.15",
                        simpleapi_skip = ["simple"],
                        requirements_lock = "requirements.txt",
                    ),
                    _parse(
                        hub_name = "other_pypi",
                        python_version = "3.15",
                        simpleapi_skip = ["simple"],
                        requirements_lock = "requirements.txt",
                    ),
                ],
            ),
            os_name = "linux",
            arch_name = "x86_64",
            environ = {envvars.PYPI_HUB_RESERVED: "1"},
        ),
        available_interpreters = {
            "python_3_15_host": "unit_test_interpreter_target",
        },
        interpreter_platforms = {"python_3_15_host": ["linux_x86_64"]},
        minor_mapping = {"3.15": "3.15.19"},
    )

    # The hub named 'pypi' is renamed to 'rules_python_pypi'
    pypi.exposed_packages().contains_exactly({
        "other_pypi": ["simple"],
        "rules_python_pypi": ["simple"],
    })

    # But the default_hub remains 'other_pypi' because pip.default has higher precedence!
    pypi.default_hub().equals("other_pypi")

_tests.append(_test_default_hub_precedence)

def _parse_unified_hub_requirements_bzl(env, *modules):
    return _parse_modules(
        env,
        module_ctx = _pypi_mock_mctx(
            os_name = "linux",
            arch_name = "x86_64",
            *modules
        ),
        available_interpreters = {
            "python_3_15_host": "unit_test_interpreter_target",
        },
        interpreter_platforms = {"python_3_15_host": ["linux_x86_64"]},
        minor_mapping = {"3.15": "3.15.19"},
    )

def _unified_hub_requirements_bzl_mod(name, is_root, unified_hub_requirements_bzl):
    return _mod(
        name = name,
        is_root = is_root,
        default = _default_tags_default + [
            _default(unified_hub_requirements_bzl = unified_hub_requirements_bzl),
        ],
        parse = [
            _parse(
                hub_name = name + "_pypi",
                python_version = "3.15",
                simpleapi_skip = ["simple"],
                requirements_lock = "requirements.txt",
            ),
        ],
    )

def _test_unified_hub_requirements_bzl_off_by_default(env):
    pypi = _parse_unified_hub_requirements_bzl(
        env,
        _unified_hub_requirements_bzl_mod("root", is_root = True, unified_hub_requirements_bzl = False),
    )
    pypi.unified_hub_requirements_bzl().equals(False)

_tests.append(_test_unified_hub_requirements_bzl_off_by_default)

def _test_unified_hub_requirements_bzl_root_opt_in(env):
    pypi = _parse_unified_hub_requirements_bzl(
        env,
        _unified_hub_requirements_bzl_mod("root", is_root = True, unified_hub_requirements_bzl = True),
    )
    pypi.unified_hub_requirements_bzl().equals(True)

_tests.append(_test_unified_hub_requirements_bzl_root_opt_in)

def _test_unified_hub_requirements_bzl_ignored_outside_root(env):
    """Only the root module decides whether the unified hub gets a requirements.bzl."""
    pypi = _parse_unified_hub_requirements_bzl(
        env,
        _unified_hub_requirements_bzl_mod("root", is_root = True, unified_hub_requirements_bzl = False),
        _unified_hub_requirements_bzl_mod("rules_python", is_root = False, unified_hub_requirements_bzl = True),
    )
    pypi.unified_hub_requirements_bzl().equals(False)

_tests.append(_test_unified_hub_requirements_bzl_ignored_outside_root)

def _test_extension_dep(env):
    pypi = _parse_modules(
        env,
        module_ctx = _pypi_mock_mctx(
            _mod(
                name = "my_module",
                dep = [
                    _dep(
                        name = "declared-pkg",
                        extra_targets = ["declared-alias"],
                    ),
                ],
            ),
            os_name = "linux",
            arch_name = "x86_64",
        ),
        available_interpreters = {},
        interpreter_platforms = {},
        minor_mapping = {},
    )

    pypi.declared_deps().contains_exactly({"declared_pkg": {"declared-alias": None}})
    pypi.exposed_packages().contains_exactly({})
    pypi.hub_group_map().contains_exactly({})
    pypi.hub_whl_map().contains_exactly({})
    pypi.whl_libraries().contains_exactly({})
    pypi.whl_mods().contains_exactly({})

_tests.append(_test_extension_dep)

def _test_extension_dep_coexists_with_concrete_hub(env):
    pypi = _parse_modules(
        env,
        module_ctx = _pypi_mock_mctx(
            _mod(
                name = "my_module",
                parse = [
                    _parse(
                        hub_name = "pypi_a",
                        python_version = "3.15",
                        simpleapi_skip = ["simple"],
                        requirements_lock = "requirements.txt",
                    ),
                ],
                dep = [
                    _dep(
                        name = "simple",
                        extra_targets = ["extra-target"],
                    ),
                ],
            ),
            os_name = "linux",
            arch_name = "x86_64",
        ),
        available_interpreters = {
            "python_3_15_host": "unit_test_interpreter_target",
        },
        interpreter_platforms = {"python_3_15_host": ["linux_x86_64"]},
        minor_mapping = {"3.15": "3.15.19"},
    )

    pypi.declared_deps().contains_exactly({"simple": {"extra-target": None}})
    pypi.exposed_packages().contains_exactly({"pypi_a": ["simple"]})
    pypi.hub_group_map().contains_exactly({"pypi_a": {}})
    pypi.hub_whl_map().contains_exactly({"pypi_a": {
        "simple": {
            "pypi_a_315_simple": [
                whl_config_setting(
                    version = "3.15",
                ),
            ],
        },
    }})
    pypi.whl_libraries().contains_exactly({
        "pypi_a_315_simple": {
            "config_load": "@pypi_a//:config.bzl",
            "dep_template": "@pypi_a//{name}:{target}",
            "python_interpreter_target": "unit_test_interpreter_target",
            "requirement": "simple==0.0.1 --hash=sha256:deadbeef --hash=sha256:deadbaaf",
        },
    })
    pypi.whl_mods().contains_exactly({})

_tests.append(_test_extension_dep_coexists_with_concrete_hub)

def _test_default_index_setting(env):
    def mock_simpleapi_download(*_, attr, **_kwargs):
        digest_in_lock_file = "sha256:deadbeef"
        return {
            "simple": struct(
                whls = {
                    digest_in_lock_file: struct(
                        yanked = None,
                        filename = "simple-0.0.1-py3-none-any.whl",
                        digest = digest_in_lock_file,
                        url = "file://simple-0.0.1-py3-none-any.whl",
                    ),
                },
                sdists = {},
                hashes_by_version = {},
                index_url = attr.index_url,
            ),
        }

    for test in [
        struct(
            modules = [
                _mod(
                    name = "my_module",
                    parse = [
                        _parse(
                            hub_name = "pypi_a",
                            python_version = "3.15",
                            requirements_lock = "requirements.txt",
                        ),
                    ],
                ),
            ],
            want_index_url = "https://pypi.org/simple",
            want_index_envsubst = [],
        ),
        struct(
            modules = [
                _mod(
                    name = "my_module",
                    default = [
                        _default(
                            index_url = "https://pypi.internal.org/simple",
                        ),
                    ],
                    parse = [
                        _parse(
                            hub_name = "pypi_a",
                            python_version = "3.15",
                            requirements_lock = "requirements.txt",
                        ),
                    ],
                ),
            ],
            want_index_url = "https://pypi.internal.org/simple",
            want_index_envsubst = [],
        ),
        struct(
            modules = [
                _mod(
                    name = "my_module",
                    default = [
                        _default(
                            index_url = "https://pypi.internal.org/simple",
                        ),
                    ],
                    parse = [
                        _parse(
                            hub_name = "pypi_a",
                            python_version = "3.15",
                            requirements_lock = "requirements_with_index_url.txt",
                        ),
                    ],
                ),
            ],
            # We want the file to have lower precedence than our default if the
            # `my_module` is setting the default.
            want_index_url = "https://pypi.internal.org/simple",
            want_index_envsubst = [],
        ),
        struct(
            modules = [
                _mod(
                    name = "my_module",
                    default = [
                        _default(
                            index_url = "${RULES_PYTHON_PIP_INDEX_URL}",
                            envsubst = ["RULES_PYTHON_PIP_INDEX_URL"],
                        ),
                    ],
                    parse = [
                        _parse(
                            hub_name = "pypi_a",
                            python_version = "3.15",
                            requirements_lock = "requirements.txt",
                        ),
                    ],
                ),
            ],
            environ = {"RULES_PYTHON_PIP_INDEX_URL": "https://pypi.internal.org/simple"},
            # The unresolved template is passed on, because the resolved value
            # may contain credentials.
            want_index_url = "${RULES_PYTHON_PIP_INDEX_URL}",
            want_index_envsubst = ["RULES_PYTHON_PIP_INDEX_URL"],
        ),
        struct(
            modules = [
                _mod(
                    name = "my_module",
                    default = [
                        _default(
                            index_url = "${RULES_PYTHON_PIP_INDEX_URL}",
                            envsubst = ["RULES_PYTHON_PIP_INDEX_URL"],
                        ),
                    ],
                    parse = [
                        _parse(
                            hub_name = "pypi_a",
                            python_version = "3.15",
                            requirements_lock = "requirements_with_index_url.txt",
                        ),
                    ],
                ),
            ],
            environ = {"RULES_PYTHON_PIP_INDEX_URL": "https://pypi.internal.org/simple"},
            # We want the file to have lower precedence than our default if the
            # `my_module` is setting the default. The unresolved template is
            # passed on, because the resolved value may contain credentials.
            want_index_url = "${RULES_PYTHON_PIP_INDEX_URL}",
            want_index_envsubst = ["RULES_PYTHON_PIP_INDEX_URL"],
        ),
        struct(
            modules = [
                _mod(
                    name = "my_module",
                    default = [
                        _default(
                            index_url = "${INDEX:-https://pypi.org/simple}",
                            envsubst = ["INDEX"],
                        ),
                    ],
                    parse = [
                        _parse(
                            hub_name = "pypi_a",
                            python_version = "3.15",
                            requirements_lock = "requirements_internal.txt",
                        ),
                    ],
                ),
            ],
            # A template of the `my_module` overrides the index of the file, also
            # if it resolves to the public index.
            want_index_url = "${INDEX:-https://pypi.org/simple}",
            want_index_envsubst = ["INDEX"],
        ),
    ]:
        pypi = _parse_modules(
            env,
            module_ctx = _pypi_mock_mctx(
                environ = getattr(test, "environ", {}),
                os_name = "linux",
                arch_name = "x86_64",
                mock_files = {
                    "requirements.txt": """\
simple==0.0.1 \
    --hash=sha256:deadbeef \
    --hash=sha256:deadbaaf""",
                    "requirements_internal.txt": """\
--index-url="https://file.example/simple"

simple==0.0.1 \
    --hash=sha256:deadbeef \
    --hash=sha256:deadbaaf""",
                    "requirements_with_index_url.txt": """\
--index-url="https://pypi.org/simple"

simple==0.0.1 \
    --hash=sha256:deadbeef \
    --hash=sha256:deadbaaf""",
                },
                *test.modules
            ),
            available_interpreters = {
                "python_3_15_host": "unit_test_interpreter_target",
            },
            interpreter_platforms = {"python_3_15_host": ["linux_x86_64"]},
            minor_mapping = {"3.15": "3.15.19"},
            simpleapi_download = mock_simpleapi_download,
        )

        want_whl_library = {
            "config_load": "@pypi_a//:config.bzl",
            "dep_template": "@pypi_a//{name}:{target}",
            "filename": "simple-0.0.1-py3-none-any.whl",
            "index_url": test.want_index_url,
            "integrity": "sha256-3q2+7w==",
            "requirement": "simple==0.0.1",
            "urls": ["file://simple-0.0.1-py3-none-any.whl"],
        }
        if test.want_index_envsubst:
            # The env vars of `pip.default` are needed to resolve the index
            # URL template in the repository rules.
            want_whl_library["index_envsubst"] = test.want_index_envsubst
        pypi.whl_libraries().contains_exactly({
            "pypi_a__simple_py3_none_any_deadbeef": want_whl_library,
        })

_tests.append(_test_default_index_setting)

def _test_shared_whl_repo_names_unambiguous(env):
    # The names of the second repo of `pip`, which has other args, and of the
    # first repos of the other hubs must not be the same.
    parse = []
    for hub_name, python_version, exclude in [
        ("pip", "3.11", []),
        ("pip", "3.12", ["**/*.txt"]),
        ("pip_312", "3.12", []),
        ("pip__312", "3.12", []),
    ]:
        parse.append(_parse(
            hub_name = hub_name,
            python_version = python_version,
            requirements_lock = None,
            uv_lock = "uv.lock",
            pip_data_exclude = exclude,
        ))
    pypi = _parse_modules(
        env,
        module_ctx = _pypi_mock_mctx(
            _mod(name = "rules_python", parse = parse),
            os_name = "linux",
            arch_name = "x86_64",
            mock_files = {"uv.lock": _SIMPLE_UV_LOCK},
        ),
        available_interpreters = {
            "python_3_11_host": "unit_test_interpreter_target",
            "python_3_12_host": "unit_test_interpreter_target",
        },
        interpreter_platforms = {
            "python_3_11_host": ["linux_x86_64"],
            "python_3_12_host": ["linux_x86_64"],
        },
        minor_mapping = {"3.11": "3.11.9", "3.12": "3.12.9"},
    )

    pypi.whl_libraries().keys().contains_exactly([
        "pip__312__simple_py3_none_any_deadbeef",
        "pip__simple_py3_none_any_deadbeef",
        "pip__simple_py3_none_any_deadbeef__312",
        "pip_312__simple_py3_none_any_deadbeef",
    ])

_tests.append(_test_shared_whl_repo_names_unambiguous)

def _test_default_slash_only_index_url_fails(env):
    for index_url in ["/", "//"]:
        failures = []
        config = build_config(
            module_ctx = _pypi_mock_mctx(
                _mod(
                    name = "my_module",
                    default = [_default(index_url = index_url)],
                ),
                os_name = "linux",
                arch_name = "x86_64",
            ),
            enable_pipstar_extract = True,
            _fail = failures.append,
        )

        env.expect.that_bool(config == None).equals(True)
        env.expect.that_collection(failures).contains_exactly([
            (
                'pip.default(index_url = "{}") is not a valid index URL. ' +
                "To not use the SimpleAPI for the packages of a hub, set " +
                '`simpleapi_skip = ["*"]` on `pip.parse` instead.'
            ).format(index_url),
        ])

_tests.append(_test_default_slash_only_index_url_fails)

def _test_simpleapi_skip_all(env):
    downloads = []

    pypi = _parse_modules(
        env,
        module_ctx = _pypi_mock_mctx(
            _mod(
                name = "my_module",
                parse = [
                    _parse(
                        hub_name = "pypi",
                        python_version = "3.15",
                        simpleapi_skip = ["*"],
                        requirements_lock = "requirements.txt",
                    ),
                ],
            ),
            os_name = "linux",
            arch_name = "x86_64",
            mock_files = {
                "requirements.txt": """\
other==0.0.2 \
    --hash=sha256:deadb00f
simple==0.0.1 \
    --hash=sha256:deadbeef \
    --hash=sha256:deadbaaf""",
            },
        ),
        available_interpreters = {
            "python_3_15_host": "unit_test_interpreter_target",
        },
        interpreter_platforms = {"python_3_15_host": ["linux_x86_64"]},
        minor_mapping = {"3.15": "3.15.19"},
        simpleapi_download = lambda *args, **kwargs: downloads.append(kwargs),
    )

    # The SimpleAPI is not used and all of the packages are downloaded with pip.
    env.expect.that_collection(downloads).contains_exactly([])
    pypi.whl_libraries().contains_exactly({
        "pypi_315_other": {
            "config_load": "@pypi//:config.bzl",
            "dep_template": "@pypi//{name}:{target}",
            "python_interpreter_target": "unit_test_interpreter_target",
            "requirement": "other==0.0.2 --hash=sha256:deadb00f",
        },
        "pypi_315_simple": {
            "config_load": "@pypi//:config.bzl",
            "dep_template": "@pypi//{name}:{target}",
            "python_interpreter_target": "unit_test_interpreter_target",
            "requirement": "simple==0.0.1 --hash=sha256:deadbeef --hash=sha256:deadbaaf",
        },
    })

_tests.append(_test_simpleapi_skip_all)

def _configure_parse_modules(env, *modules):
    return _parse_modules(
        env,
        module_ctx = _pypi_mock_mctx(
            os_name = "linux",
            arch_name = "x86_64",
            mock_files = {
                "pyproject.toml": _CONFIGURE_PYPROJECT,
                "requirements.txt": _CONFIGURE_REQUIREMENTS,
            },
            *modules
        ),
        available_interpreters = {
            "python_3_15_host": "unit_test_interpreter_target",
        },
        interpreter_platforms = {"python_3_15_host": ["linux_x86_64"]},
        minor_mapping = {"3.15": "3.15.19"},
    )

def _configure_parse(**kwargs):
    return _parse(
        hub_name = "pypi_a",
        python_version = "3.15",
        simpleapi_skip = ["simple", "other-pkg", "transitive-pkg"],
        requirements_lock = "requirements.txt",
        **kwargs
    )

def _test_configure(env):
    # The selection itself is tested in `hub_exposure_tests`.
    pypi = _configure_parse_modules(
        env,
        _mod(
            name = "rules_python",
            parse = [_configure_parse(pyproject_toml = "pyproject.toml")],
            configure = [
                _configure(hub_name = "pypi_a", dependency_groups = ["test"]),
            ],
        ),
    )

    pypi.exposed_packages().contains_exactly({"pypi_a": ["simple"]})
    pypi.configured_hubs().contains_exactly({"pypi_a": ["simple"]})

_tests.append(_test_configure)

def _test_configure_platform_specific(env):
    # A selected package that is not available on all of the platforms is
    # public, but it is not in the `all_*requirements`.
    pypi = _parse_modules(
        env,
        module_ctx = _pypi_mock_mctx(
            _mod(
                name = "rules_python",
                parse = [_configure_parse(
                    pyproject_toml = "pyproject.toml",
                    target_platforms = ["linux_x86_64", "windows_aarch64"],
                )],
                configure = [
                    _configure(hub_name = "pypi_a", dependency_groups = ["default", "dev"]),
                ],
            ),
            os_name = "linux",
            arch_name = "x86_64",
            mock_files = {
                "pyproject.toml": _CONFIGURE_PYPROJECT,
                "requirements.txt": _CONFIGURE_REQUIREMENTS.replace(
                    "other-pkg==0.0.2",
                    "other-pkg==0.0.2 ; sys_platform == 'win32'",
                ),
            },
        ),
        available_interpreters = {
            "python_3_15_host": "unit_test_interpreter_target",
        },
        interpreter_platforms = {"python_3_15_host": ["linux_x86_64"]},
        minor_mapping = {"3.15": "3.15.19"},
    )

    pypi.exposed_packages().contains_exactly({"pypi_a": ["simple"]})
    pypi.configured_hubs().contains_exactly({"pypi_a": ["other_pkg", "simple"]})

_tests.append(_test_configure_platform_specific)

def _test_configure_default_pyproject(env):
    # The `pip.default` pyproject.toml is used for the hubs of the root module.
    pypi = _configure_parse_modules(
        env,
        _mod(
            name = "rules_python",
            default = _default_tags_default + [
                _default(pyproject_toml = "pyproject.toml"),
            ],
            parse = [_configure_parse()],
            configure = [
                _configure(hub_name = "pypi_a", dependency_groups = ["dev"]),
            ],
        ),
    )

    pypi.configured_hubs().contains_exactly({"pypi_a": ["other_pkg"]})

_tests.append(_test_configure_default_pyproject)

def _test_not_configured_exposes_all(env):
    # The pyproject.toml does not filter the hub without `pip.configure`.
    pypi = _configure_parse_modules(
        env,
        _mod(
            name = "rules_python",
            parse = [_configure_parse()],
        ),
    )

    pypi.exposed_packages().contains_exactly({
        "pypi_a": ["other_pkg", "simple", "transitive_pkg"],
    })
    pypi.configured_hubs().contains_exactly({})

_tests.append(_test_not_configured_exposes_all)

def _test_wheel_filter(env):
    """Verifies that the wheel filter has the platforms of the index hubs.

    The filter is the same on every host and has the Python versions of all
    hubs that read the index.
    """

    def mock_simpleapi_download(_ctx, *, attr, cache, **_kwargs):
        # Store a skipped wheel, so that the facts have the filter.
        cache.set_skipped("simple", ["sha256:deadbaaf"], [attr.index_url])
        return {"simple": struct(
            whls = {"sha256:deadbeef": struct(
                yanked = None,
                filename = "simple-0.0.1-py3-none-any.whl",
                digest = "sha256:deadbeef",
                url = "https://example.org/simple-0.0.1-py3-none-any.whl",
            )},
            sdists = {},
            hashes_by_version = {"0.0.1": ["sha256:deadbeef"]},
            index_url = attr.index_url + "/simple/",
            unselectable = {"sha256:deadbaaf": True},
        )}

    filters = []
    for os_name, arch_name in [("osx", "aarch64"), ("linux", "x86_64")]:
        mods = parse_modules(
            module_ctx = mocks.mctx(
                _mod(
                    name = "my_module",
                    parse = [
                        _parse(
                            hub_name = "pypi_a",
                            python_version = "3.15",
                            requirements_lock = "requirements.txt",
                        ),
                        # Another hub with another Python version.
                        _parse(
                            hub_name = "pypi_d",
                            python_version = "3.14",
                            requirements_lock = "requirements.txt",
                        ),
                        # A hub with a `uv_lock` does not read the index.
                        _parse(
                            hub_name = "pypi_b",
                            python_version = "3.13",
                            uv_lock = "uv.lock",
                        ),
                        # A Python version without a toolchain is ignored.
                        _parse(
                            hub_name = "pypi_c",
                            python_version = "3.99",
                            requirements_lock = "requirements.txt",
                        ),
                    ],
                ),
                os_name = os_name,
                arch_name = arch_name,
                facts = {},
                mock_files = {
                    "requirements.txt": "simple==0.0.1 --hash=sha256:deadbeef --hash=sha256:deadbaaf",
                    "uv.lock": """\
[[package]]
name = "simple"
version = "0.0.1"
source = { registry = "https://pypi.org/simple" }
wheels = [
    { url = "https://example.org/simple-0.0.1-py3-none-any.whl", hash = "sha256:deadbeef" },
]
""",
                },
            ),
            available_interpreters = {
                "python_3_13_host": "unit_test_interpreter_target",
                "python_3_14_host": "unit_test_interpreter_target",
                "python_3_15_host": "unit_test_interpreter_target",
            },
            interpreter_platforms = {
                "python_3_13_host": ["linux_x86_64", "osx_aarch64"],
                "python_3_14_host": ["linux_x86_64", "osx_aarch64"],
                "python_3_15_host": ["linux_x86_64", "osx_aarch64"],
            },
            minor_mapping = {"3.13": "3.13.2", "3.14": "3.14.1", "3.15": "3.15.19"},
            simpleapi_download = mock_simpleapi_download,
        )
        filters.append(mods.facts["wheel_filter"])

    wheel_filter = filters[0]
    env.expect.that_collection(filters[1]).contains_exactly(wheel_filter).in_order()
    env.expect.that_collection(
        {key.split("|")[1]: None for key in wheel_filter}.keys(),
    ).contains_exactly(["3.14", "3.15"])

    # The filter has the platforms that the host does not run.
    env.expect.that_collection(wheel_filter).contains_at_least([
        "cpython|3.15|none,abi3,cp315|any,linux_x86_64,manylinux_*_x86_64",
        "cpython|3.15|none,abi3,cp315|any,win_amd64",
        "cpython|3.15|none,abi3t,cp315t|any,win_amd64",
    ])

_tests.append(_test_wheel_filter)

def _test_wheel_filter_pinned_patches(env):
    """Verifies that the wheel filter has the platforms of all pinned patches.

    A hub for `3.15` uses a pinned `3.15.1` toolchain when there is no `3.15`
    one, so a platform marker that only `3.15.1` passes must be in the filter.
    """

    def mock_simpleapi_download(_ctx, *, attr, cache, **_kwargs):
        cache.set_skipped("simple", ["sha256:deadbaaf"], [attr.index_url])
        return {"simple": struct(
            whls = {},
            sdists = {},
            hashes_by_version = {},
            index_url = attr.index_url + "/simple/",
            unselectable = {"sha256:deadbaaf": True},
        )}

    mods = parse_modules(
        module_ctx = mocks.mctx(
            _mod(
                name = "my_module",
                default = _default_tags_default + [_default(
                    platform = "old_patch",
                    os_name = "linux",
                    arch_name = "x86_64",
                    config_settings = ["@platforms//os:linux"],
                    marker = "python_full_version < '3.15.2'",
                    whl_platform_tags = ["old_patch_tag"],
                )],
                parse = [_parse(
                    hub_name = "pypi",
                    python_version = "3.15",
                    requirements_lock = "requirements.txt",
                )],
            ),
            os_name = "linux",
            arch_name = "x86_64",
            facts = {},
            mock_files = {
                "requirements.txt": "simple==0.0.1 --hash=sha256:deadbaaf",
            },
        ),
        available_interpreters = {
            "python_3_15_1_host": "unit_test_interpreter_target",
        },
        interpreter_platforms = {"python_3_15_1_host": ["linux_x86_64"]},
        minor_mapping = {"3.15": "3.15.2"},
        simpleapi_download = mock_simpleapi_download,
    )

    env.expect.that_collection(mods.facts["wheel_filter"]).contains(
        "cpython|3.15|none,abi3,cp315|any,old_patch_tag",
    )

_tests.append(_test_wheel_filter_pinned_patches)

def _test_host_interpreters(env):
    got = host_interpreters(
        _pypi_mock_mctx(os_name = "windows", arch_name = "aarch64"),
        {
            "python_3_13_host": "@python_3_13_host//:python",
            "python_3_9_host": "@python_3_9_host//:python",
        },
        {
            "python_3_13_host": ["linux_x86_64", "windows_aarch64"],
            "python_3_9_host": ["linux_x86_64", "windows_x86_64"],
        },
    )

    # 3.9 has no runtime for windows aarch64, so pip.parse skips it there.
    env.expect.that_dict(got).contains_exactly({
        "python_3_13_host": "@python_3_13_host//:python",
    })

_tests.append(_test_host_interpreters)

def _test_skips_version_without_host_runtime(env):
    pypi = _parse_modules(
        env,
        module_ctx = _pypi_mock_mctx(
            _mod(
                name = "rules_python",
                parse = [
                    _parse(
                        hub_name = "pypi",
                        python_version = python_version,
                        simpleapi_skip = ["simple"],
                        requirements_lock = "requirements.txt",
                    )
                    for python_version in ["3.13", "3.12"]
                ],
            ),
            os_name = "windows",
            arch_name = "aarch64",
        ),
        available_interpreters = {
            "python_3_12_host": "python_3_12_interpreter",
            "python_3_13_host": "python_3_13_interpreter",
        },
        interpreter_platforms = {
            "python_3_12_host": ["linux_x86_64", "windows_x86_64"],
            "python_3_13_host": ["linux_x86_64", "windows_aarch64"],
        },
        minor_mapping = {"3.12": "3.12.11", "3.13": "3.13.5"},
    )

    # Here 3.12 has no runtime for windows aarch64, so the hub only has 3.13.
    # (3.9 would not show the check: the default `win_arm64` platform needs
    # 3.11 or newer.)
    pypi.hub_whl_map().contains_exactly({"pypi": {
        "simple": {
            "pypi_313_simple": [
                whl_config_setting(
                    version = "3.13",
                ),
            ],
        },
    }})
    pypi.whl_libraries().contains_exactly({
        "pypi_313_simple": {
            "config_load": "@pypi//:config.bzl",
            "dep_template": "@pypi//{name}:{target}",
            "python_interpreter_target": "python_3_13_interpreter",
            "requirement": "simple==0.0.1 --hash=sha256:deadbeef --hash=sha256:deadbaaf",
        },
    })

_tests.append(_test_skips_version_without_host_runtime)

def extension_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
