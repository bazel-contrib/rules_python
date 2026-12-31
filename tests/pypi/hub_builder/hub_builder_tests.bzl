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
load("//python/private:repo_utils.bzl", "repo_utils")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:attrs.bzl", "use_action_install")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:default_platforms.bzl", "default_platforms")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:hub_builder.bzl", _hub_builder = "hub_builder")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:parse_simpleapi_html.bzl", "parse_simpleapi_html")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:platform.bzl", _plat = "platform")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:pypi_cache.bzl", "pypi_cache")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:simpleapi_download.bzl", "simpleapi_download")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:whl_config_setting.bzl", "whl_config_setting")  # buildifier: disable=bzl-visibility
load("//tests/pypi/extension:pip_parse.bzl", _parse = "pip_parse")
load("//tests/support/mocks:mocks.bzl", "mocks")

_tests = []

_CONFLICT_CAUSE = (
    "This usually happens with the uv `[tool.uv] conflicts` setting, which " +
    "is not supported yet (see " +
    "https://github.com/bazel-contrib/rules_python/issues/4644); until then " +
    "use a separate lock file (project) and hub for each of the conflicting " +
    "groups."
)

_SIMPLE_UV_LOCK = json.encode({"package": [{
    "name": "simple",
    "source": {"registry": "https://pypi.org/simple"},
    "version": "0.0.1",
    "wheels": [{
        "hash": "sha256:deadbeef",
        "url": "https://files.pythonhosted.org/packages/simple-0.0.1-py3-none-any.whl",
    }],
}]})

def _mock_mctx(os_name = "unittest", arch_name = "exotic", environ = {}, mock_files = None):
    return mocks.mctx(
        os_name = os_name,
        arch_name = arch_name,
        environ = environ,
        mock_files = mock_files or {
            "requirements.txt": """\
simple==0.0.1 \
    --hash=sha256:deadbeef \
    --hash=sha256:deadbaaf""",
        },
    )

def _default_whl_abi_tags(os, cpu, freethreaded):
    platform = "{}_{}{}".format(os, cpu, freethreaded)
    return default_platforms()[platform]["whl_abi_tags"]

def _simpleapi_download(read_simpleapi):
    """Return the real `simpleapi_download` with a mocked `read_simpleapi`."""
    return lambda ctx, cache, **kwargs: simpleapi_download(
        ctx,
        cache = pypi_cache(),
        read_simpleapi = read_simpleapi,
        **kwargs
    )

def hub_builder(
        env,
        enable_pipstar_extract = True,
        debug = False,
        config = None,
        minor_mapping = {},
        whl_overrides = {},
        simpleapi_download_fn = None,
        log_printer = None,
        available_interpreters = {}):
    builder = _hub_builder(
        name = "pypi",
        module_name = "unit_test",
        config = config or struct(
            # no need to evaluate the markers with the interpreter
            enable_pipstar_extract = enable_pipstar_extract,
            index_url = "https://pypi.org/simple",
            platforms = {
                "{}_{}{}".format(os, cpu, freethreaded): _plat(
                    name = "{}_{}{}".format(os, cpu, freethreaded),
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
            },
            netrc = None,
            auth_patterns = None,
            toml_decode = json.decode,
        ),
        whl_overrides = whl_overrides,
        minor_mapping = minor_mapping or {"3.15": "3.15.19"},
        available_interpreters = available_interpreters or {
            "python_3_15_host": "unit_test_interpreter_target",
        },
        simpleapi_download_fn = simpleapi_download_fn or (lambda *a, **k: {}),
        logger = repo_utils.logger(
            struct(
                getenv = {
                    envvars.REPO_DEBUG: "1",
                    envvars.REPO_DEBUG_VERBOSITY: "TRACE" if debug else "FAIL",
                }.get,
            ),
            "unit-test",
            printer = log_printer,
        ),
        simpleapi_cache = {},
    )
    self = struct(
        build = lambda: env.expect.that_struct(
            builder.build(),
            attrs = dict(
                exposed_packages = subjects.collection,
                group_map = subjects.dict,
                whl_map = subjects.dict,
                whl_libraries = subjects.dict,
                extra_aliases = subjects.dict,
                target_platforms = subjects.dict,
            ),
        ),
        pip_parse = builder.pip_parse,
    )
    return self

def _test_simple(env):
    builder = hub_builder(env)
    builder.pip_parse(
        _mock_mctx(
            os_name = "osx",
            arch_name = "aarch64",
        ),
        _parse(
            hub_name = "pypi",
            python_version = "3.15",
            requirements_lock = "requirements.txt",
        ),
    )
    pypi = builder.build()

    pypi.exposed_packages().contains_exactly(["simple"])
    pypi.group_map().contains_exactly({})
    pypi.whl_map().contains_exactly({
        "simple": {
            "pypi_315_simple": [
                whl_config_setting(
                    version = "3.15",
                ),
            ],
        },
    })
    pypi.whl_libraries().contains_exactly({
        "pypi_315_simple": {
            "config_load": "@pypi//:config.bzl",
            "dep_template": "@pypi//{name}:{target}",
            "python_interpreter_target": "unit_test_interpreter_target",
            "requirement": "simple==0.0.1 --hash=sha256:deadbeef --hash=sha256:deadbaaf",
        },
    })
    pypi.extra_aliases().contains_exactly({})

    # The hub is only configured for the host platform by default.
    pypi.target_platforms().contains_exactly({
        "3.15": ["osx_aarch64"],
    })

_tests.append(_test_simple)

def _test_no_target_platforms(env):
    builder = hub_builder(env)
    builder.pip_parse(
        _mock_mctx(
            os_name = "osx",
            arch_name = "aarch64",
        ),
        _parse(
            hub_name = "pypi",
            python_version = "3.15",
            requirements_lock = "requirements.txt",
            # No platform of the config matches.
            target_platforms = ["linux_s390x"],
        ),
    )
    pypi = builder.build()

    # A Python version without platforms is omitted, because an empty list
    # would match all of the platforms of the Python version.
    pypi.target_platforms().contains_exactly({})

_tests.append(_test_no_target_platforms)

def _test_uv_lock_only(env):
    builder = hub_builder(env)
    builder.pip_parse(
        _mock_mctx(
            os_name = "osx",
            arch_name = "aarch64",
            mock_files = {
                "uv.lock": """{"package":[{"name":"simple","source":{"registry":"https://pypi.org/simple"},"version":"0.0.1","wheels":[{"hash":"sha256:deadbeef","url":"https://files.pythonhosted.org/packages/simple-0.0.1-py3-none-any.whl"}]}]}""",
            },
        ),
        _parse(
            hub_name = "pypi",
            python_version = "3.15",
            requirements_lock = None,
            uv_lock = "uv.lock",
            envsubst = ["FOO"],
        ),
        default_envsubst = ["INDEX"],
    )
    pypi = builder.build()

    pypi.exposed_packages().contains_exactly(["simple"])
    pypi.group_map().contains_exactly({})

    # The URLs of the lock file are not templates, so the env vars of
    # `pip.default` are not needed.
    pypi.whl_libraries().contains_exactly({
        "pypi__simple_py3_none_any_deadbeef": {
            "config_load": "@pypi//:config.bzl",
            "dep_template": "@pypi//{name}:{target}",
            "envsubst": ["FOO"],
            "filename": "simple-0.0.1-py3-none-any.whl",
            "index_url": "https://pypi.org/simple/simple",
            "integrity": "sha256-3q2+7w==",
            "requirement": "simple==0.0.1",
            "urls": ["https://files.pythonhosted.org/packages/simple-0.0.1-py3-none-any.whl"],
        },
    })

_tests.append(_test_uv_lock_only)

def _conflicting_uv_lock_failures(env, packages, target_platforms = []):
    """Run `hub_builder` on conflicting uv.lock packages and verify empty build.

    Args:
        env: {type}`struct` `rules_testing` test environment.
        packages: {type}`list[dict]` package entries for the mock `uv.lock`.
        target_platforms: {type}`list[str]` the platforms of the hub, the
            host platform if empty.

    Returns:
        {type}`list[str]` failure messages emitted through the builder logger.
    """
    logs = {}

    def _record_log(key, message):
        logs.setdefault(key.strip(), []).append(message)

    builder = hub_builder(
        env,
        log_printer = _record_log,
    )
    builder.pip_parse(
        _mock_mctx(
            os_name = "osx",
            arch_name = "aarch64",
            mock_files = {"uv.lock": json.encode({"package": packages})},
        ),
        _parse(
            hub_name = "pypi",
            python_version = "3.15",
            requirements_lock = None,
            target_platforms = target_platforms,
            uv_lock = "uv.lock",
        ),
    )

    # A hub that failed does not create any repositories.
    pypi = builder.build()
    pypi.exposed_packages().contains_exactly([])
    pypi.whl_map().contains_exactly({})
    pypi.whl_libraries().contains_exactly({})

    return logs.get("rules_python:unit-test FAIL:", [])

def _test_uv_lock_conflicting_versions(env):
    failures = _conflicting_uv_lock_failures(
        env,
        [
            {
                "name": "foo",
                "source": {"registry": "https://pypi.org/simple"},
                "version": "0.0.1",
                "wheels": [{
                    "hash": "sha256:deadbeef",
                    "url": "https://files.pythonhosted.org/packages/foo-0.0.1-py3-none-any.whl",
                }],
            },
            {
                "name": "foo",
                "source": {"registry": "https://pypi.org/simple"},
                "version": "0.0.2",
                "wheels": [{
                    "hash": "sha256:deadb11f",
                    "url": "https://files.pythonhosted.org/packages/foo-0.0.2-py3-none-any.whl",
                }],
            },
        ],
    )
    env.expect.that_collection(failures).contains_exactly([
        "The lock file has more than one entry of 'foo' for Python 3.15 " +
        "on the same platforms (cp315_osx_aarch64): " +
        "'foo-0.0.1-py3-none-any.whl' and 'foo-0.0.2-py3-none-any.whl'.\n" +
        _CONFLICT_CAUSE,
    ])

_tests.append(_test_uv_lock_conflicting_versions)

def _test_uv_lock_conflicting_sources(env):
    # The same version from two indexes, e.g. a CPU-only build of a package.
    failures = _conflicting_uv_lock_failures(
        env,
        [
            {
                "name": "torch",
                "source": {"registry": "https://pypi.org/simple"},
                "version": "2.10.0",
                "wheels": [{
                    "hash": "sha256:deadbeef",
                    "url": "https://files.pythonhosted.org/packages/torch-2.10.0-cp315-cp315-macosx_11_0_arm64.whl",
                }],
            },
            {
                "name": "torch",
                "source": {"registry": "https://download.pytorch.org/whl/cpu"},
                "version": "2.10.0",
                "wheels": [{
                    "hash": "sha256:deadb11f",
                    "url": "https://download.pytorch.org/whl/cpu/torch-2.10.0-py3-none-any.whl",
                }],
            },
        ],
    )
    env.expect.that_collection(failures).contains_exactly([
        "The lock file has more than one entry of 'torch' for Python 3.15 " +
        "on the same platforms (cp315_osx_aarch64): " +
        "'torch-2.10.0-cp315-cp315-macosx_11_0_arm64.whl' and " +
        "'torch-2.10.0-py3-none-any.whl'.\n" +
        _CONFLICT_CAUSE,
    ])

_tests.append(_test_uv_lock_conflicting_sources)

def _test_uv_lock_conflicting_same_filename(env):
    # Identical wheel filenames from two indexes fall back to their URLs.
    first_url = "https://files.pythonhosted.org/packages/torch-2.10.0-py3-none-any.whl"
    second_url = "https://download.pytorch.org/whl/cpu/torch-2.10.0-py3-none-any.whl"
    failures = _conflicting_uv_lock_failures(
        env,
        [
            {
                "name": "torch",
                "source": {"registry": "https://pypi.org/simple"},
                "version": "2.10.0",
                "wheels": [{
                    "hash": "sha256:deadbeef",
                    "url": first_url,
                }],
            },
            {
                "name": "torch",
                "source": {"registry": "https://download.pytorch.org/whl/cpu"},
                "version": "2.10.0",
                "wheels": [{
                    "hash": "sha256:deadb11f",
                    "url": second_url,
                }],
            },
        ],
    )
    env.expect.that_collection(failures).contains_exactly([
        "The lock file has more than one entry of 'torch' for Python 3.15 " +
        "on the same platforms (cp315_osx_aarch64): '" +
        first_url +
        "' and '" +
        second_url +
        "'.\n" +
        _CONFLICT_CAUSE,
    ])

_tests.append(_test_uv_lock_conflicting_same_filename)

def _test_uv_lock_conflicting_same_filename_with_credentials(env):
    # The URLs in the error must not leak the credentials.
    failures = _conflicting_uv_lock_failures(
        env,
        [
            {
                "name": "torch",
                "source": {"registry": "https://pypi.org/simple"},
                "version": "2.10.0",
                "wheels": [{
                    "hash": "sha256:deadbeef",
                    "url": "https://user:secret@pypi.example.org/torch-2.10.0-py3-none-any.whl",
                }],
            },
            {
                "name": "torch",
                "source": {"registry": "https://download.pytorch.org/whl/cpu"},
                "version": "2.10.0",
                "wheels": [{
                    "hash": "sha256:deadb11f",
                    "url": "https://token@download.example.org/torch-2.10.0-py3-none-any.whl",
                }],
            },
        ],
    )
    env.expect.that_collection(failures).contains_exactly([
        "The lock file has more than one entry of 'torch' for Python 3.15 " +
        "on the same platforms (cp315_osx_aarch64): " +
        "'https://***@pypi.example.org/torch-2.10.0-py3-none-any.whl' and " +
        "'https://***@download.example.org/torch-2.10.0-py3-none-any.whl'.\n" +
        _CONFLICT_CAUSE,
    ])
    for failure in failures:
        env.expect.that_bool("secret" in failure).equals(False)
        env.expect.that_bool("token@" in failure).equals(False)

_tests.append(_test_uv_lock_conflicting_same_filename_with_credentials)

def _test_uv_lock_conflicting_overlapping_platforms(env):
    # Both entries are used on Linux and their wheels have the same filename
    # and hash. The second one must not get a repo with another name.
    failures = _conflicting_uv_lock_failures(
        env,
        [
            {
                "name": "torch",
                "source": {"registry": "https://pypi.org/simple"},
                "version": "2.10.0",
                "wheels": [{
                    "hash": "sha256:deadbeef",
                    "url": "https://files.pythonhosted.org/packages/torch-2.10.0-py3-none-any.whl",
                }],
            },
            {
                "name": "torch",
                "resolution-markers": ["sys_platform == 'linux'"],
                "source": {"registry": "https://download.pytorch.org/whl/cpu"},
                "version": "2.10.0",
                "wheels": [{
                    "hash": "sha256:deadbeef",
                    "url": "https://download.pytorch.org/whl/cpu/torch-2.10.0-py3-none-any.whl",
                }],
            },
        ],
        target_platforms = [
            "linux_x86_64",
            "osx_aarch64",
        ],
    )

    # Without the args of the repos.
    summaries = [f.partition(" with different arguments.")[0] for f in failures]
    env.expect.that_collection(summaries).contains_exactly([
        "Attempting to create a duplicate library " +
        "pypi_315_torch_py3_none_any_deadbeef for torch",
    ])

_tests.append(_test_uv_lock_conflicting_overlapping_platforms)

def _test_target_platforms_all(env):
    builder = hub_builder(env)
    builder.pip_parse(
        _mock_mctx(
            os_name = "osx",
            arch_name = "aarch64",
            mock_files = {
                "uv.lock": json.encode({
                    "package": [
                        {
                            "name": "simple",
                            "source": {"registry": "https://pypi.org/simple"},
                            "version": "0.0.1",
                            "wheels": [
                                {
                                    "hash": "sha256:deadbeef",
                                    "url": "https://files.pythonhosted.org/packages/simple-0.0.1-py3-none-any.whl",
                                },
                            ],
                        },
                    ],
                }),
            },
        ),
        _parse(
            hub_name = "pypi",
            python_version = "3.15",
            requirements_lock = None,
            target_platforms = ["*"],
            uv_lock = "uv.lock",
        ),
    )
    pypi = builder.build()

    pypi.exposed_packages().contains_exactly(["simple"])
    pypi.whl_map().contains_exactly({
        "simple": {
            "pypi__simple_py3_none_any_deadbeef": [
                whl_config_setting(
                    target_platforms = (
                        "cp315_linux_aarch64",
                        "cp315_linux_x86_64",
                        "cp315_linux_x86_64_freethreaded",
                        "cp315_osx_aarch64",
                        "cp315_windows_aarch64",
                    ),
                    version = "3.15",
                ),
            ],
        },
    })

_tests.append(_test_target_platforms_all)

def _test_target_platforms_all_platform_wheels(env):
    builder = hub_builder(env)
    builder.pip_parse(
        _mock_mctx(
            os_name = "osx",
            arch_name = "aarch64",
            mock_files = {
                "uv.lock": json.encode({
                    "package": [
                        {
                            "name": "plat",
                            "source": {"registry": "https://pypi.org/simple"},
                            "version": "0.0.1",
                            "wheels": [
                                {
                                    "hash": "sha256:deadb001",
                                    "url": "https://files.pythonhosted.org/packages/plat-0.0.1-cp315-cp315-manylinux_2_17_x86_64.whl",
                                },
                                {
                                    "hash": "sha256:deadb002",
                                    "url": "https://files.pythonhosted.org/packages/plat-0.0.1-cp315-cp315t-manylinux_2_17_x86_64.whl",
                                },
                                {
                                    "hash": "sha256:deadb003",
                                    "url": "https://files.pythonhosted.org/packages/plat-0.0.1-cp315-cp315-manylinux_2_17_aarch64.whl",
                                },
                                {
                                    "hash": "sha256:deadb004",
                                    "url": "https://files.pythonhosted.org/packages/plat-0.0.1-cp315-cp315-macosx_11_0_arm64.whl",
                                },
                                {
                                    "hash": "sha256:deadb005",
                                    "url": "https://files.pythonhosted.org/packages/plat-0.0.1-cp315-cp315-win_arm64.whl",
                                },
                                {
                                    "hash": "sha256:deadb006",
                                    "url": "https://files.pythonhosted.org/packages/plat-0.0.1-py3-none-any.whl",
                                },
                            ],
                        },
                    ],
                }),
            },
        ),
        _parse(
            hub_name = "pypi",
            python_version = "3.15",
            requirements_lock = None,
            target_platforms = ["*"],
            uv_lock = "uv.lock",
        ),
    )
    pypi = builder.build()

    pypi.exposed_packages().contains_exactly(["plat"])

    # Each of the platforms selects its own platform specific wheel.
    pypi.whl_map().contains_exactly({
        "plat": {
            "pypi__plat_cp315_cp315_macosx_11_0_arm64_deadb004": [
                whl_config_setting(
                    target_platforms = ("cp315_osx_aarch64",),
                    version = "3.15",
                ),
            ],
            "pypi__plat_cp315_cp315_manylinux_2_17_aarch64_deadb003": [
                whl_config_setting(
                    target_platforms = ("cp315_linux_aarch64",),
                    version = "3.15",
                ),
            ],
            "pypi__plat_cp315_cp315_manylinux_2_17_x86_64_deadb001": [
                whl_config_setting(
                    target_platforms = ("cp315_linux_x86_64",),
                    version = "3.15",
                ),
            ],
            "pypi__plat_cp315_cp315_win_arm64_deadb005": [
                whl_config_setting(
                    target_platforms = ("cp315_windows_aarch64",),
                    version = "3.15",
                ),
            ],
            "pypi__plat_cp315_cp315t_manylinux_2_17_x86_64_deadb002": [
                whl_config_setting(
                    target_platforms = ("cp315_linux_x86_64_freethreaded",),
                    version = "3.15",
                ),
            ],
        },
    })

_tests.append(_test_target_platforms_all_platform_wheels)

def _test_simple_multiple_requirements(env):
    sub_tests = {
        ("osx", "aarch64"): "simple==0.0.2 --hash=sha256:deadb00f",
        ("windows", "aarch64"): "simple==0.0.1 --hash=sha256:deadbeef",
    }
    for (host_os, host_arch), want_requirement in sub_tests.items():
        builder = hub_builder(env)
        builder.pip_parse(
            mocks.mctx(
                mock_files = {
                    "darwin.txt": "simple==0.0.2 --hash=sha256:deadb00f",
                    "win.txt": "simple==0.0.1 --hash=sha256:deadbeef",
                },
                os_name = host_os,
                arch_name = host_arch,
            ),
            _parse(
                hub_name = "pypi",
                python_version = "3.15",
                requirements_darwin = "darwin.txt",
                requirements_windows = "win.txt",
            ),
        )
        pypi = builder.build()

        pypi.exposed_packages().contains_exactly(["simple"])
        pypi.group_map().contains_exactly({})
        pypi.whl_map().contains_exactly({
            "simple": {
                "pypi_315_simple": [
                    whl_config_setting(version = "3.15"),
                ],
            },
        })
        pypi.whl_libraries().contains_exactly({
            "pypi_315_simple": {
                "config_load": "@pypi//:config.bzl",
                "dep_template": "@pypi//{name}:{target}",
                "python_interpreter_target": "unit_test_interpreter_target",
                "requirement": want_requirement,
            },
        })
        pypi.extra_aliases().contains_exactly({})

_tests.append(_test_simple_multiple_requirements)

def _test_simple_extras_vs_no_extras(env):
    sub_tests = {
        ("osx", "aarch64"): "simple[foo]==0.0.1 --hash=sha256:deadbeef",
        ("windows", "aarch64"): "simple==0.0.1 --hash=sha256:deadbeef",
    }
    for (host_os, host_arch), want_requirement in sub_tests.items():
        builder = hub_builder(env)
        builder.pip_parse(
            mocks.mctx(
                mock_files = {
                    "darwin.txt": "simple[foo]==0.0.1 --hash=sha256:deadbeef",
                    "win.txt": "simple==0.0.1 --hash=sha256:deadbeef",
                },
                os_name = host_os,
                arch_name = host_arch,
            ),
            _parse(
                hub_name = "pypi",
                python_version = "3.15",
                requirements_darwin = "darwin.txt",
                requirements_windows = "win.txt",
            ),
        )
        pypi = builder.build()

        pypi.exposed_packages().contains_exactly(["simple"])
        pypi.group_map().contains_exactly({})
        pypi.whl_map().contains_exactly({
            "simple": {
                "pypi_315_simple": [
                    whl_config_setting(version = "3.15"),
                ],
            },
        })
        pypi.whl_libraries().contains_exactly({
            "pypi_315_simple": {
                "config_load": "@pypi//:config.bzl",
                "dep_template": "@pypi//{name}:{target}",
                "python_interpreter_target": "unit_test_interpreter_target",
                "requirement": want_requirement,
            },
        })
        pypi.extra_aliases().contains_exactly({})

_tests.append(_test_simple_extras_vs_no_extras)

def _test_simple_extras_vs_no_extras_simpleapi(env):
    def mockread_simpleapi(*_, parse_index, **__):
        if parse_index:
            content = """\
    <a href="/simple/>simple</a><br/>
"""
        else:
            content = """\
    <a href="/simple-0.0.1-py3-none-any.whl#sha256=deadbeef">simple-0.0.1-py3-none-any.whl</a><br/>
"""
        return struct(
            output = parse_simpleapi_html(
                content = content,
                parse_index = parse_index,
            ),
            success = True,
        )

    builder = hub_builder(
        env,
        simpleapi_download_fn = _simpleapi_download(mockread_simpleapi),
    )
    builder.pip_parse(
        mocks.mctx(
            mock_files = {
                "darwin.txt": "simple[foo]==0.0.1 --hash=sha256:deadbeef",
                "win.txt": "simple==0.0.1 --hash=sha256:deadbeef",
            },
        ),
        _parse(
            hub_name = "pypi",
            python_version = "3.15",
            requirements_darwin = "darwin.txt",
            requirements_windows = "win.txt",
            experimental_index_url = "https://example.com",
            target_platforms = ["osx_aarch64", "windows_aarch64"],
        ),
    )
    pypi = builder.build()

    pypi.exposed_packages().contains_exactly(["simple"])
    pypi.group_map().contains_exactly({})
    pypi.whl_map().contains_exactly({
        "simple": {
            "pypi__simple_py3_none_any_deadbeef_osx_aarch64": [
                whl_config_setting(
                    target_platforms = [
                        "cp315_osx_aarch64",
                    ],
                    version = "3.15",
                ),
            ],
            "pypi__simple_py3_none_any_deadbeef_windows_aarch64": [
                whl_config_setting(
                    target_platforms = [
                        "cp315_windows_aarch64",
                    ],
                    version = "3.15",
                ),
            ],
        },
    })
    pypi.whl_libraries().contains_exactly({
        "pypi__simple_py3_none_any_deadbeef_osx_aarch64": {
            "config_load": "@pypi//:config.bzl",
            "dep_template": "@pypi//{name}:{target}",
            "filename": "simple-0.0.1-py3-none-any.whl",
            "index_url": "https://example.com/simple/",
            "integrity": "sha256-3q2+7w==",
            "requirement": "simple[foo]==0.0.1",
            "urls": ["/simple-0.0.1-py3-none-any.whl"],
        },
        "pypi__simple_py3_none_any_deadbeef_windows_aarch64": {
            "config_load": "@pypi//:config.bzl",
            "dep_template": "@pypi//{name}:{target}",
            "filename": "simple-0.0.1-py3-none-any.whl",
            "index_url": "https://example.com/simple/",
            "integrity": "sha256-3q2+7w==",
            "requirement": "simple==0.0.1",
            "urls": ["/simple-0.0.1-py3-none-any.whl"],
        },
    })
    pypi.extra_aliases().contains_exactly({})

_tests.append(_test_simple_extras_vs_no_extras_simpleapi)

def _test_simple_sha512_simpleapi(env):
    """Non-sha256 pins match the index digests and are downloaded with `integrity`."""

    def mockread_simpleapi(*_, parse_index, **__):
        if parse_index:
            content = """\
    <a href="/simple/>simple</a><br/>
"""
        else:
            content = """\
    <a href="/simple-0.0.1-py3-none-any.whl#sha512=deadbeef">simple-0.0.1-py3-none-any.whl</a><br/>
"""
        return struct(
            output = parse_simpleapi_html(
                content = content,
                parse_index = parse_index,
            ),
            success = True,
        )

    builder = hub_builder(
        env,
        simpleapi_download_fn = _simpleapi_download(mockread_simpleapi),
    )
    builder.pip_parse(
        mocks.mctx(
            mock_files = {
                "win.txt": "simple==0.0.1 --hash=sha512:deadbeef",
            },
        ),
        _parse(
            hub_name = "pypi",
            python_version = "3.15",
            requirements_windows = "win.txt",
            experimental_index_url = "https://example.com",
            target_platforms = ["windows_aarch64"],
        ),
    )
    pypi = builder.build()

    pypi.exposed_packages().contains_exactly(["simple"])
    pypi.whl_map().contains_exactly({
        "simple": {
            "pypi__simple_py3_none_any_deadbeef": [
                whl_config_setting(
                    target_platforms = [
                        "cp315_windows_aarch64",
                    ],
                    version = "3.15",
                ),
            ],
        },
    })
    pypi.whl_libraries().contains_exactly({
        "pypi__simple_py3_none_any_deadbeef": {
            "config_load": "@pypi//:config.bzl",
            "dep_template": "@pypi//{name}:{target}",
            "filename": "simple-0.0.1-py3-none-any.whl",
            "index_url": "https://example.com/simple/",
            "integrity": "sha512-3q2+7w==",
            "requirement": "simple==0.0.1",
            "urls": ["/simple-0.0.1-py3-none-any.whl"],
        },
    })

_tests.append(_test_simple_sha512_simpleapi)

def _test_simple_multiple_python_versions(env):
    builder = hub_builder(
        env,
        available_interpreters = {
            "python_3_15_host": "unit_test_interpreter_target",
            "python_3_16_host": "unit_test_interpreter_target",
        },
        minor_mapping = {
            "3.15": "3.15.19",
            "3.16": "3.16.9",
        },
    )
    builder.pip_parse(
        mocks.mctx(
            mock_files = {
                "requirements_3_15.txt": """
simple==0.0.1 --hash=sha256:deadbeef
old-package==0.0.1 --hash=sha256:deadbaaf
""",
            },
            os_name = "linux",
            arch_name = "amd64",
        ),
        _parse(
            hub_name = "pypi",
            python_version = "3.15",
            requirements_lock = "requirements_3_15.txt",
        ),
    )
    builder.pip_parse(
        mocks.mctx(
            mock_files = {
                "requirements_3_16.txt": """
simple==0.0.2 --hash=sha256:deadb00f
new-package==0.0.1 --hash=sha256:deadb00f2
""",
            },
            os_name = "linux",
            arch_name = "amd64",
        ),
        _parse(
            hub_name = "pypi",
            python_version = "3.16",
            requirements_lock = "requirements_3_16.txt",
        ),
    )
    pypi = builder.build()

    pypi.exposed_packages().contains_exactly(["simple"])
    pypi.group_map().contains_exactly({})
    pypi.whl_map().contains_exactly({
        "new_package": {
            "pypi_316_new_package": [
                whl_config_setting(version = "3.16"),
            ],
        },
        "old_package": {
            "pypi_315_old_package": [
                whl_config_setting(version = "3.15"),
            ],
        },
        "simple": {
            "pypi_315_simple": [
                whl_config_setting(version = "3.15"),
            ],
            "pypi_316_simple": [
                whl_config_setting(version = "3.16"),
            ],
        },
    })
    pypi.whl_libraries().contains_exactly({
        "pypi_315_old_package": {
            "config_load": "@pypi//:config.bzl",
            "dep_template": "@pypi//{name}:{target}",
            "python_interpreter_target": "unit_test_interpreter_target",
            "requirement": "old-package==0.0.1 --hash=sha256:deadbaaf",
        },
        "pypi_315_simple": {
            "config_load": "@pypi//:config.bzl",
            "dep_template": "@pypi//{name}:{target}",
            "python_interpreter_target": "unit_test_interpreter_target",
            "requirement": "simple==0.0.1 --hash=sha256:deadbeef",
        },
        "pypi_316_new_package": {
            "config_load": "@pypi//:config.bzl",
            "dep_template": "@pypi//{name}:{target}",
            "python_interpreter_target": "unit_test_interpreter_target",
            "requirement": "new-package==0.0.1 --hash=sha256:deadb00f2",
        },
        "pypi_316_simple": {
            "config_load": "@pypi//:config.bzl",
            "dep_template": "@pypi//{name}:{target}",
            "python_interpreter_target": "unit_test_interpreter_target",
            "requirement": "simple==0.0.2 --hash=sha256:deadb00f",
        },
    })
    pypi.extra_aliases().contains_exactly({})

_tests.append(_test_simple_multiple_python_versions)

def _multiple_python_versions_hub(
        env,
        parse_args,
        uv_lock = _SIMPLE_UV_LOCK,
        uv_lock_by_version = {}):
    """Create a hub from uv.lock files for several Python versions.

    Args:
        env: {type}`struct` `rules_testing` test environment.
        parse_args: {type}`dict[str, dict[str, object]]` the additional args
            of the `pip.parse` call of each Python version. Each version has
            its own interpreter.
        uv_lock: {type}`str` the contents of the uv.lock file.
        uv_lock_by_version: {type}`dict[str, str]` the contents for the Python
            versions that have another uv.lock file.

    Returns:
        The subject of the built hub.
    """
    builder = hub_builder(
        env,
        available_interpreters = {
            "python_{}_host".format(v.replace(".", "_")): "interpreter_" + v
            for v in parse_args
        },
        minor_mapping = {v: v + ".0" for v in parse_args if v.count(".") == 1},
    )
    for python_version, args in parse_args.items():
        builder.pip_parse(
            _mock_mctx(
                os_name = "osx",
                arch_name = "aarch64",
                mock_files = {
                    "uv.lock": uv_lock_by_version.get(python_version, uv_lock),
                },
            ),
            _parse(
                hub_name = "pypi",
                python_version = python_version,
                requirements_lock = None,
                uv_lock = "uv.lock",
                **args
            ),
        )
    return builder.build()

def _setting(python_version):
    return whl_config_setting(
        version = python_version,
        target_platforms = [
            "cp{}_osx_aarch64".format(python_version.replace(".", "")),
        ],
    )

def _test_uv_lock_multiple_python_versions(env):
    pypi = _multiple_python_versions_hub(env, {"3.15": {}, "3.16": {}})

    # The contents of a downloaded wheel repo do not depend on the Python
    # version, so the Python versions share one repo.
    pypi.whl_map().contains_exactly({
        "simple": {
            "pypi__simple_py3_none_any_deadbeef": [
                _setting("3.15"),
                _setting("3.16"),
            ],
        },
    })
    pypi.whl_libraries().keys().contains_exactly([
        "pypi__simple_py3_none_any_deadbeef",
    ])

_tests.append(_test_uv_lock_multiple_python_versions)

def _test_uv_lock_multiple_python_versions_different_args(env):
    pypi = _multiple_python_versions_hub(env, {
        "3.15": {},
        "3.16": {"pip_data_exclude": ["**/*.txt"]},
        "3.17": {"pip_data_exclude": ["**/*.txt"]},
    })

    # The repos with different args stay separate and the versions with the
    # same args still share one.
    pypi.whl_map().contains_exactly({
        "simple": {
            "pypi__simple_py3_none_any_deadbeef": [
                _setting("3.15"),
            ],
            "pypi__simple_py3_none_any_deadbeef__316": [
                _setting("3.16"),
                _setting("3.17"),
            ],
        },
    })

_tests.append(_test_uv_lock_multiple_python_versions_different_args)

def _test_uv_lock_multiple_python_versions_different_extras(env):
    simple = json.decode(_SIMPLE_UV_LOCK)["package"][0]
    pypi = _multiple_python_versions_hub(
        env,
        {"3.15": {}, "3.16": {}},
        uv_lock_by_version = {
            "3.16": json.encode({"package": [
                simple | {"optional-dependencies": {"foo": []}},
            ]}),
        },
    )

    # The extras select the dependencies of the repo.
    pypi.whl_map().contains_exactly({
        "simple": {
            "pypi__simple_py3_none_any_deadbeef": [_setting("3.15")],
            "pypi__simple_py3_none_any_deadbeef__316": [_setting("3.16")],
        },
    })

_tests.append(_test_uv_lock_multiple_python_versions_different_extras)

def _test_uv_lock_multiple_patch_versions(env):
    # The order of the variables does not make the args different. They are not
    # dict literals, because buildifier sorts those.
    variables = [("A", "1"), ("B", "2")]
    pypi = _multiple_python_versions_hub(env, {
        "3.15.1": {"environment": dict(variables)},
        "3.15.2": {"environment": dict(reversed(variables))},
    })

    pypi.whl_libraries().keys().contains_exactly([
        "pypi__simple_py3_none_any_deadbeef",
    ])

_tests.append(_test_uv_lock_multiple_patch_versions)

def _test_uv_lock_multiple_python_versions_sdist(env):
    pypi = _multiple_python_versions_hub(
        env,
        {"3.15": {}, "3.16": {}},
        uv_lock = json.encode({"package": [{
            "name": "simple",
            "sdist": {
                "hash": "sha256:deadbeef",
                "url": "https://files.pythonhosted.org/packages/simple-0.0.1.tar.gz",
            },
            "source": {"registry": "https://pypi.org/simple"},
            "version": "0.0.1",
        }]}),
    )

    # Each Python version builds the sdist with its own interpreter.
    pypi.whl_map().contains_exactly({
        "simple": {
            "pypi_315_simple_sdist_deadbeef": [_setting("3.15")],
            "pypi_316_simple_sdist_deadbeef": [_setting("3.16")],
        },
    })

_tests.append(_test_uv_lock_multiple_python_versions_sdist)

def _test_uv_lock_multiple_python_versions_multiple_platforms(env):
    target_platforms = [
        "linux_x86_64",
        "linux_x86_64_freethreaded",
        "osx_aarch64",
    ]
    pypi = _multiple_python_versions_hub(
        env,
        {
            "3.15": {"target_platforms": target_platforms},
            "3.16": {"target_platforms": target_platforms},
        },
        uv_lock = json.encode({"package": [
            {
                "name": "plat",
                "source": {"registry": "https://pypi.org/simple"},
                "version": "0.0.1",
                "wheels": [
                    {
                        "hash": "sha256:deadb001",
                        "url": "https://files.pythonhosted.org/packages/plat-0.0.1-cp312-abi3-manylinux_2_17_x86_64.whl",
                    },
                    {
                        "hash": "sha256:deadb002",
                        "url": "https://files.pythonhosted.org/packages/plat-0.0.1-cp315-cp315t-manylinux_2_17_x86_64.whl",
                    },
                    {
                        "hash": "sha256:deadb003",
                        "url": "https://files.pythonhosted.org/packages/plat-0.0.1-cp316-cp316t-manylinux_2_17_x86_64.whl",
                    },
                    {
                        "hash": "sha256:deadb004",
                        "url": "https://files.pythonhosted.org/packages/plat-0.0.1-py3-none-any.whl",
                    },
                ],
            },
            {
                "name": "split",
                "resolution-markers": ["sys_platform == 'linux'"],
                "source": {"registry": "https://pypi.org/simple"},
                "version": "1.0.0",
                "wheels": [{
                    "hash": "sha256:deadc001",
                    "url": "https://files.pythonhosted.org/packages/split-1.0.0-py3-none-any.whl",
                }],
            },
            {
                "name": "split",
                "resolution-markers": ["sys_platform == 'darwin'"],
                "source": {"registry": "https://pypi.org/simple"},
                "version": "2.0.0",
                "wheels": [{
                    "hash": "sha256:deadc002",
                    "url": "https://files.pythonhosted.org/packages/split-2.0.0-py3-none-any.whl",
                }],
            },
        ]}),
    )

    # Identical abi3/py3 wheels are shared across Python versions while
    # version- and platform-specific wheels remain separate.
    pypi.whl_map().contains_exactly({
        "plat": {
            "pypi__plat_cp312_abi3_manylinux_2_17_x86_64_deadb001": [
                whl_config_setting(
                    target_platforms = ["cp315_linux_x86_64"],
                    version = "3.15",
                ),
                whl_config_setting(
                    target_platforms = ["cp316_linux_x86_64"],
                    version = "3.16",
                ),
            ],
            "pypi__plat_cp315_cp315t_manylinux_2_17_x86_64_deadb002": [
                whl_config_setting(
                    target_platforms = ["cp315_linux_x86_64_freethreaded"],
                    version = "3.15",
                ),
            ],
            "pypi__plat_cp316_cp316t_manylinux_2_17_x86_64_deadb003": [
                whl_config_setting(
                    target_platforms = ["cp316_linux_x86_64_freethreaded"],
                    version = "3.16",
                ),
            ],
            "pypi__plat_py3_none_any_deadb004": [
                whl_config_setting(
                    target_platforms = ["cp315_osx_aarch64"],
                    version = "3.15",
                ),
                whl_config_setting(
                    target_platforms = ["cp316_osx_aarch64"],
                    version = "3.16",
                ),
            ],
        },
        "split": {
            "pypi__split_py3_none_any_deadc001_linux_x86_64_linux_x86_64_freethreaded": [
                whl_config_setting(
                    target_platforms = [
                        "cp315_linux_x86_64",
                        "cp315_linux_x86_64_freethreaded",
                    ],
                    version = "3.15",
                ),
                whl_config_setting(
                    target_platforms = [
                        "cp316_linux_x86_64",
                        "cp316_linux_x86_64_freethreaded",
                    ],
                    version = "3.16",
                ),
            ],
            "pypi__split_py3_none_any_deadc002_osx_aarch64": [
                whl_config_setting(
                    target_platforms = ["cp315_osx_aarch64"],
                    version = "3.15",
                ),
                whl_config_setting(
                    target_platforms = ["cp316_osx_aarch64"],
                    version = "3.16",
                ),
            ],
        },
    })

_tests.append(_test_uv_lock_multiple_python_versions_multiple_platforms)

def _test_uv_lock_custom_platform_double_underscore_no_collision(env):
    # A custom platform containing `__` (such as `linux__316`) must not collide
    # with the `__316` suffix generated for a differing Python 3.16 variant of
    # platform `linux` and overwrite its repository args.
    config = struct(
        auth_patterns = None,
        enable_pipstar_extract = True,
        index_url = "https://pypi.org/simple",
        netrc = None,
        platforms = {
            "linux": _plat(
                arch_name = "x86_64",
                config_settings = [
                    "@platforms//os:linux",
                    "@platforms//cpu:x86_64",
                ],
                name = "linux",
                os_name = "linux",
                whl_abi_tags = ["abi3", "cp{major}{minor}"],
                whl_platform_tags = ["linux_x86_64"],
            ),
            "linux__316": _plat(
                arch_name = "aarch64",
                config_settings = [
                    "@platforms//os:linux",
                    "@platforms//cpu:aarch64",
                ],
                name = "linux__316",
                os_name = "linux",
                whl_abi_tags = ["abi3", "cp{major}{minor}"],
                whl_platform_tags = ["linux_aarch64"],
            ),
        },
        toml_decode = json.decode,
    )
    uv_lock = json.encode({"package": [
        {
            "name": "simple",
            "resolution-markers": ["platform_machine == 'x86_64'"],
            "source": {"registry": "https://pypi.org/simple"},
            "version": "0.0.1",
            "wheels": [{
                "hash": "sha256:deadbeef",
                "url": "https://files.pythonhosted.org/packages/simple-0.0.1-py3-none-any.whl",
            }],
        },
        {
            "name": "simple",
            "resolution-markers": ["platform_machine == 'aarch64'"],
            "source": {"registry": "https://pypi.org/simple"},
            "version": "0.0.2",
            "wheels": [{
                "hash": "sha256:deadbeef",
                "url": "https://files.pythonhosted.org/packages/simple-0.0.2-py3-none-any.whl",
            }],
        },
    ]})
    builder = hub_builder(
        env,
        available_interpreters = {
            "python_3_15_host": "interpreter_3.15",
            "python_3_16_host": "interpreter_3.16",
        },
        config = config,
        minor_mapping = {"3.15": "3.15.0", "3.16": "3.16.0"},
    )
    for python_version, exclude in [
        ("3.15", []),
        ("3.16", ["**/*.txt"]),
    ]:
        builder.pip_parse(
            _mock_mctx(
                arch_name = "x86_64",
                mock_files = {"uv.lock": uv_lock},
                os_name = "linux",
            ),
            _parse(
                hub_name = "pypi",
                pip_data_exclude = exclude,
                python_version = python_version,
                requirements_lock = None,
                target_platforms = ["linux", "linux__316"],
                uv_lock = "uv.lock",
            ),
        )
    pypi = builder.build()

    pypi.whl_libraries().keys().contains_exactly([
        "pypi_315_simple_py3_none_any_deadbeef_linux__316",
        "pypi_316_simple_py3_none_any_deadbeef_linux__316",
        "pypi__simple_py3_none_any_deadbeef_linux",
        "pypi__simple_py3_none_any_deadbeef_linux__316",
    ])
    pypi.whl_libraries().get(
        "pypi_315_simple_py3_none_any_deadbeef_linux__316",
        factory = subjects.dict,
    ).contains_at_least({
        "requirement": "simple==0.0.2",
    })
    pypi.whl_libraries().get(
        "pypi__simple_py3_none_any_deadbeef_linux__316",
        factory = subjects.dict,
    ).contains_at_least({
        "pip_data_exclude": ["**/*.txt"],
        "requirement": "simple==0.0.1",
    })

_tests.append(_test_uv_lock_custom_platform_double_underscore_no_collision)

def _test_skip_python_version_without_host_interpreter(env):
    # A module can ask for a Python version that has a toolchain but no
    # interpreter for this host, e.g. a dependency listing 3.9 when rules_python
    # ships no 3.9 CPython for aarch64-pc-windows-msvc. That version must be
    # skipped instead of failing the whole extension, like a version missing
    # from minor_mapping is.
    builder = hub_builder(
        env,
        available_interpreters = {
            "python_3_15_host": "unit_test_interpreter_target",
        },
        minor_mapping = {
            "3.15": "3.15.19",
            "3.16": "3.16.9",
        },
    )
    builder.pip_parse(
        mocks.mctx(
            mock_files = {
                "requirements_3_15.txt": """
simple==0.0.1 --hash=sha256:deadbeef
""",
            },
            os_name = "linux",
            arch_name = "amd64",
        ),
        _parse(
            hub_name = "pypi",
            python_version = "3.15",
            requirements_lock = "requirements_3_15.txt",
        ),
    )
    builder.pip_parse(
        mocks.mctx(
            mock_files = {
                "requirements_3_16.txt": """
simple==0.0.2 --hash=sha256:deadb00f
""",
            },
            os_name = "linux",
            arch_name = "amd64",
        ),
        _parse(
            hub_name = "pypi",
            python_version = "3.16",
            requirements_lock = "requirements_3_16.txt",
        ),
    )
    pypi = builder.build()

    pypi.exposed_packages().contains_exactly(["simple"])
    pypi.whl_map().contains_exactly({
        "simple": {
            "pypi_315_simple": [
                whl_config_setting(version = "3.15"),
            ],
        },
    })
    pypi.whl_libraries().contains_exactly({
        "pypi_315_simple": {
            "config_load": "@pypi//:config.bzl",
            "dep_template": "@pypi//{name}:{target}",
            "python_interpreter_target": "unit_test_interpreter_target",
            "requirement": "simple==0.0.1 --hash=sha256:deadbeef",
        },
    })

_tests.append(_test_skip_python_version_without_host_interpreter)

def _test_python_version_with_patch_version_host_interpreters(env):
    # The toolchains can be pinned to patch versions that are not the default
    # ones for the minor version. Then the minor version uses the interpreter
    # of the newest of them instead of being skipped, and the markers are
    # evaluated for its version, not for the default one.
    builder = hub_builder(
        env,
        available_interpreters = {
            # Another minor version sharing `python_3_15` without the trailing
            # underscore is not used.
            "python_3_150_1_host": "unit_test_interpreter_target_3_150_1",
            # Before the newest one, so a first-match lookup does not pick it.
            "python_3_15_0_host": "unit_test_interpreter_target_3_15_0",
            "python_3_15_10_host": "unit_test_interpreter_target_3_15_10",
            # After the newest one (and lexicographically greater), so neither
            # last-match nor string comparison picks the newest patch.
            "python_3_15_9_host": "unit_test_interpreter_target_3_15_9",
            # A newer minor version is not used.
            "python_3_16_1_host": "unit_test_interpreter_target_3_16_1",
        },
        minor_mapping = {
            "3.15": "3.15.19",
        },
    )
    builder.pip_parse(
        mocks.mctx(
            mock_files = {
                "requirements_3_15.txt": """
simple==0.0.1 ; python_full_version < "3.15.11" --hash=sha256:deadbeef
""",
            },
            os_name = "linux",
            arch_name = "amd64",
        ),
        _parse(
            hub_name = "pypi",
            python_version = "3.15",
            requirements_lock = "requirements_3_15.txt",
        ),
    )
    pypi = builder.build()

    pypi.whl_map().contains_exactly({
        "simple": {
            "pypi_315_simple": [
                whl_config_setting(version = "3.15"),
            ],
        },
    })
    pypi.whl_libraries().contains_exactly({
        "pypi_315_simple": {
            "config_load": "@pypi//:config.bzl",
            "dep_template": "@pypi//{name}:{target}",
            "python_interpreter_target": "unit_test_interpreter_target_3_15_10",
            "requirement": "simple==0.0.1 --hash=sha256:deadbeef",
        },
    })

_tests.append(_test_python_version_with_patch_version_host_interpreters)

def _test_python_version_host_interpreter_lookup(env):
    for python_version, available_interpreters, want in [
        # The X.Y interpreter is preferred over pinned patches.
        (
            "3.15",
            ["python_3_15_host", "python_3_15_10_host"],
            "python_3_15_host",
        ),
        # The mapped default patch is preferred over newer pinned patches.
        (
            "3.15",
            ["python_3_15_19_host", "python_3_15_20_host"],
            "python_3_15_19_host",
        ),
        # Patch 0 is matched rather than skipped by the -1 initial sentinel.
        (
            "3.15",
            ["python_3_15_0_host"],
            "python_3_15_0_host",
        ),
        # An X.Y.Z version has no fallback to other patches.
        (
            "3.15.18",
            ["python_3_15_10_host"],
            None,
        ),
        # Pre-releases are not used.
        (
            "3.15",
            ["python_3_15_0rc1_host"],
            None,
        ),
    ]:
        builder = hub_builder(
            env,
            available_interpreters = {
                name: "target_" + name
                for name in available_interpreters
            },
            minor_mapping = {"3.15": "3.15.19"},
        )
        builder.pip_parse(
            mocks.mctx(
                mock_files = {"requirements.txt": "simple==0.0.1"},
                os_name = "linux",
                arch_name = "amd64",
            ),
            _parse(
                hub_name = "pypi",
                python_version = python_version,
                requirements_lock = "requirements.txt",
            ),
        )
        want_libraries = {}
        if want:
            want_libraries["pypi_315_simple"] = {
                "config_load": "@pypi//:config.bzl",
                "dep_template": "@pypi//{name}:{target}",
                "python_interpreter_target": "target_" + want,
                "requirement": "simple==0.0.1",
            }
        builder.build().whl_libraries().contains_exactly(want_libraries)

_tests.append(_test_python_version_host_interpreter_lookup)

def _test_simple_with_markers(env):
    sub_tests = {
        ("osx", "aarch64"): "torch==2.4.1 --hash=sha256:deadbeef",
        ("linux", "x86_64"): "torch==2.4.1+cpu",
    }
    for (host_os, host_arch), want_requirement in sub_tests.items():
        builder = hub_builder(env)
        builder.pip_parse(
            mocks.mctx(
                mock_files = {
                    "universal.txt": """\
    torch==2.4.1+cpu ; platform_machine == 'x86_64'
    torch==2.4.1 ; platform_machine != 'x86_64' \
        --hash=sha256:deadbeef
    """,
                },
                os_name = host_os,
                arch_name = host_arch,
            ),
            _parse(
                hub_name = "pypi",
                python_version = "3.15",
                requirements_lock = "universal.txt",
            ),
        )
        pypi = builder.build()

        pypi.exposed_packages().contains_exactly(["torch"])
        pypi.group_map().contains_exactly({})
        pypi.whl_map().contains_exactly({
            "torch": {
                "pypi_315_torch": [
                    whl_config_setting(
                        version = "3.15",
                    ),
                ],
            },
        })
        pypi.whl_libraries().contains_exactly({
            "pypi_315_torch": {
                "config_load": "@pypi//:config.bzl",
                "dep_template": "@pypi//{name}:{target}",
                "python_interpreter_target": "unit_test_interpreter_target",
                "requirement": want_requirement,
            },
        })
        pypi.extra_aliases().contains_exactly({})

_tests.append(_test_simple_with_markers)

def _test_torch_experimental_index_url(env):
    def mockread_simpleapi(*_, parse_index, **__):
        if parse_index:
            content = """\
    <a href="/ignored/">torch</a>
"""
        else:
            content = """\
    <a href="/whl/cpu/torch-2.4.1%2Bcpu-cp310-cp310-linux_x86_64.whl#sha256=833490a28ac156762ed6adaa7c695879564fa2fd0dc51bcf3fdb2c7b47dc55e6">torch-2.4.1+cpu-cp310-cp310-linux_x86_64.whl</a><br/>
    <a href="/whl/cpu/torch-2.4.1%2Bcpu-cp310-cp310-win_amd64.whl#sha256=1dd062d296fb78aa7cfab8690bf03704995a821b5ef69cfc807af5c0831b4202">torch-2.4.1+cpu-cp310-cp310-win_amd64.whl</a><br/>
    <a href="/whl/cpu/torch-2.4.1%2Bcpu-cp311-cp311-linux_x86_64.whl#sha256=2b03e20f37557d211d14e3fb3f71709325336402db132a1e0dd8b47392185baf">torch-2.4.1+cpu-cp311-cp311-linux_x86_64.whl</a><br/>
    <a href="/whl/cpu/torch-2.4.1%2Bcpu-cp311-cp311-win_amd64.whl#sha256=76a6fe7b10491b650c630bc9ae328df40f79a948296b41d3b087b29a8a63cbad">torch-2.4.1+cpu-cp311-cp311-win_amd64.whl</a><br/>
    <a href="/whl/cpu/torch-2.4.1%2Bcpu-cp312-cp312-linux_x86_64.whl#sha256=8800deef0026011d502c0c256cc4b67d002347f63c3a38cd8e45f1f445c61364">torch-2.4.1+cpu-cp312-cp312-linux_x86_64.whl</a><br/>
    <a href="/whl/cpu/torch-2.4.1%2Bcpu-cp312-cp312-win_amd64.whl#sha256=3a570e5c553415cdbddfe679207327b3a3806b21c6adea14fba77684d1619e97">torch-2.4.1+cpu-cp312-cp312-win_amd64.whl</a><br/>
    <a href="/whl/cpu/torch-2.4.1%2Bcpu-cp38-cp38-linux_x86_64.whl#sha256=0c0a7cc4f7c74ff024d5a5e21230a01289b65346b27a626f6c815d94b4b8c955">torch-2.4.1+cpu-cp38-cp38-linux_x86_64.whl</a><br/>
    <a href="/whl/cpu/torch-2.4.1%2Bcpu-cp38-cp38-win_amd64.whl#sha256=330e780f478707478f797fdc82c2a96e9b8c5f60b6f1f57bb6ad1dd5b1e7e97e">torch-2.4.1+cpu-cp38-cp38-win_amd64.whl</a><br/>
    <a href="/whl/cpu/torch-2.4.1%2Bcpu-cp39-cp39-linux_x86_64.whl#sha256=3c99506980a2fb4b634008ccb758f42dd82f93ae2830c1e41f64536e310bf562">torch-2.4.1+cpu-cp39-cp39-linux_x86_64.whl</a><br/>
    <a href="/whl/cpu/torch-2.4.1%2Bcpu-cp39-cp39-win_amd64.whl#sha256=c4f2c3c026e876d4dad7629170ec14fff48c076d6c2ae0e354ab3fdc09024f00">torch-2.4.1+cpu-cp39-cp39-win_amd64.whl</a><br/>
    <a href="/whl/cpu/torch-2.4.1-cp310-cp310-manylinux_2_17_aarch64.manylinux2014_aarch64.whl#sha256=fa27b048d32198cda6e9cff0bf768e8683d98743903b7e5d2b1f5098ded1d343">torch-2.4.1-cp310-cp310-manylinux_2_17_aarch64.manylinux2014_aarch64.whl</a><br/>
    <a href="/whl/cpu/torch-2.4.1-cp310-none-macosx_11_0_arm64.whl#sha256=d36a8ef100f5bff3e9c3cea934b9e0d7ea277cb8210c7152d34a9a6c5830eadd">torch-2.4.1-cp310-none-macosx_11_0_arm64.whl</a><br/>
    <a href="/whl/cpu/torch-2.4.1-cp311-cp311-manylinux_2_17_aarch64.manylinux2014_aarch64.whl#sha256=30be2844d0c939161a11073bfbaf645f1c7cb43f62f46cc6e4df1c119fb2a798">torch-2.4.1-cp311-cp311-manylinux_2_17_aarch64.manylinux2014_aarch64.whl</a><br/>
    <a href="/whl/cpu/torch-2.4.1-cp311-none-macosx_11_0_arm64.whl#sha256=ddddbd8b066e743934a4200b3d54267a46db02106876d21cf31f7da7a96f98ea">torch-2.4.1-cp311-none-macosx_11_0_arm64.whl</a><br/>
    <a href="/whl/cpu/torch-2.4.1-cp312-cp312-manylinux_2_17_aarch64.manylinux2014_aarch64.whl#sha256=36109432b10bd7163c9b30ce896f3c2cca1b86b9765f956a1594f0ff43091e2a">torch-2.4.1-cp312-cp312-manylinux_2_17_aarch64.manylinux2014_aarch64.whl</a><br/>
    <a href="/whl/cpu/torch-2.4.1-cp312-none-macosx_11_0_arm64.whl#sha256=72b484d5b6cec1a735bf3fa5a1c4883d01748698c5e9cfdbeb4ffab7c7987e0d">torch-2.4.1-cp312-none-macosx_11_0_arm64.whl</a><br/>
    <a href="/whl/cpu/torch-2.4.1-cp38-cp38-manylinux_2_17_aarch64.manylinux2014_aarch64.whl#sha256=56ad2a760b7a7882725a1eebf5657abbb3b5144eb26bcb47b52059357463c548">torch-2.4.1-cp38-cp38-manylinux_2_17_aarch64.manylinux2014_aarch64.whl</a><br/>
    <a href="/whl/cpu/torch-2.4.1-cp38-none-macosx_11_0_arm64.whl#sha256=5fc1d4d7ed265ef853579caf272686d1ed87cebdcd04f2a498f800ffc53dab71">torch-2.4.1-cp38-none-macosx_11_0_arm64.whl</a><br/>
    <a href="/whl/cpu/torch-2.4.1-cp39-cp39-manylinux_2_17_aarch64.manylinux2014_aarch64.whl#sha256=1495132f30f722af1a091950088baea383fe39903db06b20e6936fd99402803e">torch-2.4.1-cp39-cp39-manylinux_2_17_aarch64.manylinux2014_aarch64.whl</a><br/>
    <a href="/whl/cpu/torch-2.4.1-cp39-none-macosx_11_0_arm64.whl#sha256=a38de2803ee6050309aac032676536c3d3b6a9804248537e38e098d0e14817ec">torch-2.4.1-cp39-none-macosx_11_0_arm64.whl</a><br/>
"""

        return struct(
            output = parse_simpleapi_html(
                content = content,
                parse_index = parse_index,
            ),
            success = True,
        )

    builder = hub_builder(
        env,
        config = struct(
            netrc = None,
            enable_pipstar_extract = True,
            index_url = "https://pypi.org/simple",
            auth_patterns = {},
            platforms = {
                "{}_{}".format(os, cpu): _plat(
                    name = "{}_{}".format(os, cpu),
                    os_name = os,
                    arch_name = cpu,
                    config_settings = [
                        "@platforms//os:{}".format(os),
                        "@platforms//cpu:{}".format(cpu),
                    ],
                    whl_platform_tags = whl_platform_tags,
                )
                for (os, cpu), whl_platform_tags in {
                    ("linux", "x86_64"): ["linux_x86_64", "manylinux_*_x86_64"],
                    ("linux", "aarch64"): ["linux_aarch64", "manylinux_*_aarch64"],
                    # this should be ignored as well because there is no sdist and no whls
                    # for intel Macs
                    ("osx", "x86_64"): ["macosx_*_x86_64"],
                    ("osx", "aarch64"): ["macosx_*_arm64"],
                    # The Windows platforms should be ignored: the
                    # `platform_machine` is `AMD64` or `ARM64` there, so the
                    # requirement is `torch==2.4.1`, the same as with `pip` on
                    # Windows, and it has no wheels for Windows.
                    ("windows", "x86_64"): ["win_amd64"],
                    ("windows", "aarch64"): ["win_arm64"],
                }.items()
            },
        ),
        available_interpreters = {
            "python_3_12_host": "unit_test_interpreter_target",
        },
        minor_mapping = {"3.12": "3.12.19"},
        simpleapi_download_fn = _simpleapi_download(mockread_simpleapi),
    )
    builder.pip_parse(
        mocks.mctx(
            mock_files = {
                "universal.txt": """\
torch==2.4.1 ; platform_machine != 'x86_64' \
    --hash=sha256:1495132f30f722af1a091950088baea383fe39903db06b20e6936fd99402803e \
    --hash=sha256:30be2844d0c939161a11073bfbaf645f1c7cb43f62f46cc6e4df1c119fb2a798 \
    --hash=sha256:36109432b10bd7163c9b30ce896f3c2cca1b86b9765f956a1594f0ff43091e2a \
    --hash=sha256:56ad2a760b7a7882725a1eebf5657abbb3b5144eb26bcb47b52059357463c548 \
    --hash=sha256:5fc1d4d7ed265ef853579caf272686d1ed87cebdcd04f2a498f800ffc53dab71 \
    --hash=sha256:72b484d5b6cec1a735bf3fa5a1c4883d01748698c5e9cfdbeb4ffab7c7987e0d \
    --hash=sha256:a38de2803ee6050309aac032676536c3d3b6a9804248537e38e098d0e14817ec \
    --hash=sha256:d36a8ef100f5bff3e9c3cea934b9e0d7ea277cb8210c7152d34a9a6c5830eadd \
    --hash=sha256:ddddbd8b066e743934a4200b3d54267a46db02106876d21cf31f7da7a96f98ea \
    --hash=sha256:fa27b048d32198cda6e9cff0bf768e8683d98743903b7e5d2b1f5098ded1d343
    # via -r requirements.in
torch==2.4.1+cpu ; platform_machine == 'x86_64' \
    --hash=sha256:0c0a7cc4f7c74ff024d5a5e21230a01289b65346b27a626f6c815d94b4b8c955 \
    --hash=sha256:1dd062d296fb78aa7cfab8690bf03704995a821b5ef69cfc807af5c0831b4202 \
    --hash=sha256:2b03e20f37557d211d14e3fb3f71709325336402db132a1e0dd8b47392185baf \
    --hash=sha256:330e780f478707478f797fdc82c2a96e9b8c5f60b6f1f57bb6ad1dd5b1e7e97e \
    --hash=sha256:3a570e5c553415cdbddfe679207327b3a3806b21c6adea14fba77684d1619e97 \
    --hash=sha256:3c99506980a2fb4b634008ccb758f42dd82f93ae2830c1e41f64536e310bf562 \
    --hash=sha256:76a6fe7b10491b650c630bc9ae328df40f79a948296b41d3b087b29a8a63cbad \
    --hash=sha256:833490a28ac156762ed6adaa7c695879564fa2fd0dc51bcf3fdb2c7b47dc55e6 \
    --hash=sha256:8800deef0026011d502c0c256cc4b67d002347f63c3a38cd8e45f1f445c61364 \
    --hash=sha256:c4f2c3c026e876d4dad7629170ec14fff48c076d6c2ae0e354ab3fdc09024f00
    # via -r requirements.in
""",
            },
        ),
        _parse(
            hub_name = "pypi",
            python_version = "3.12",
            experimental_index_url = "https://torch.index",
            requirements_lock = "universal.txt",
            target_platforms = [
                "linux_x86_64",
                "linux_aarch64",
                # this should be ignored as well because there is no sdist and no whls
                # for intel Macs
                "osx_x86_64",
                "osx_aarch64",
                "windows_x86_64",
                "windows_aarch64",
            ],
        ),
    )
    pypi = builder.build()

    pypi.exposed_packages().contains_exactly(["torch"])
    pypi.group_map().contains_exactly({})
    pypi.whl_map().contains_exactly({
        "torch": {
            "pypi__torch_cp312_cp312_linux_x86_64_8800deef_linux_x86_64": [
                whl_config_setting(
                    target_platforms = ["cp312_linux_x86_64"],
                    version = "3.12",
                ),
            ],
            "pypi__torch_cp312_cp312_manylinux_2_17_aarch64_36109432_linux_aarch64": [
                whl_config_setting(
                    target_platforms = ["cp312_linux_aarch64"],
                    version = "3.12",
                ),
            ],
            "pypi__torch_cp312_none_macosx_11_0_arm64_72b484d5_osx_aarch64": [
                whl_config_setting(
                    target_platforms = ["cp312_osx_aarch64"],
                    version = "3.12",
                ),
            ],
        },
    })
    pypi.whl_libraries().contains_exactly({
        "pypi__torch_cp312_cp312_linux_x86_64_8800deef_linux_x86_64": {
            "config_load": "@pypi//:config.bzl",
            "dep_template": "@pypi//{name}:{target}",
            "filename": "torch-2.4.1+cpu-cp312-cp312-linux_x86_64.whl",
            "index_url": "https://torch.index/torch/",
            "integrity": "sha256-iADe7wAmAR1QLAwlbMS2fQAjR/Y8OjjNjkXx9EXGE2Q=",
            "requirement": "torch==2.4.1+cpu",
            "urls": ["/whl/cpu/torch-2.4.1%2Bcpu-cp312-cp312-linux_x86_64.whl"],
        },
        "pypi__torch_cp312_cp312_manylinux_2_17_aarch64_36109432_linux_aarch64": {
            "config_load": "@pypi//:config.bzl",
            "dep_template": "@pypi//{name}:{target}",
            "filename": "torch-2.4.1-cp312-cp312-manylinux_2_17_aarch64.manylinux2014_aarch64.whl",
            "index_url": "https://torch.index/torch/",
            "integrity": "sha256-NhCUMrEL1xY8mzDOiW88LMobhrl2X5VqFZTw/0MJHio=",
            "requirement": "torch==2.4.1",
            "urls": ["/whl/cpu/torch-2.4.1-cp312-cp312-manylinux_2_17_aarch64.manylinux2014_aarch64.whl"],
        },
        "pypi__torch_cp312_none_macosx_11_0_arm64_72b484d5_osx_aarch64": {
            "config_load": "@pypi//:config.bzl",
            "dep_template": "@pypi//{name}:{target}",
            "filename": "torch-2.4.1-cp312-none-macosx_11_0_arm64.whl",
            "index_url": "https://torch.index/torch/",
            "integrity": "sha256-crSE1bbOwac1vz+locSIPQF0hpjF6c/b60/6t8eYfg0=",
            "requirement": "torch==2.4.1",
            "urls": ["/whl/cpu/torch-2.4.1-cp312-none-macosx_11_0_arm64.whl"],
        },
    })
    pypi.extra_aliases().contains_exactly({})

_tests.append(_test_torch_experimental_index_url)

def _test_index_url_precedence(env):
    for test in [
        struct(
            requirements_txt = "simple==0.0.1 --hash=sha256:deadb00f",
            experimental_index_url = "https://experimental.example.com/simple",
            experimental_extra_index_urls = [],
            expect_index_url = "https://experimental.example.com/simple",
            expect_extra_index_urls = [],
            expect_url = "experimental.example.com/simple/",
        ),
        struct(
            requirements_txt = """\
--index-url=https://file.example.com/simple
simple==0.0.1 --hash=sha256:deadb00f
""",
            experimental_index_url = "https://experimental.example.com/simple",
            experimental_extra_index_urls = [],
            expect_index_url = "https://experimental.example.com/simple",
            expect_extra_index_urls = [],
            expect_url = "experimental.example.com/simple/",
        ),
        struct(
            requirements_txt = "simple==0.0.1 --hash=sha256:deadb00f",
            experimental_index_url = "",
            experimental_extra_index_urls = [],
            expect_index_url = "https://pypi.org/simple",
            expect_extra_index_urls = [],
            expect_url = "pypi.org/simple/",
        ),
        struct(
            requirements_txt = """\
--extra-index-url=https://extra1.example.com/simple
--extra-index-url=https://extra2.example.com/simple
simple==0.0.1 --hash=sha256:deadb00f
""",
            experimental_index_url = "",
            experimental_extra_index_urls = [
                "https://ignored.example.com/simple",
            ],
            expect_index_url = "https://pypi.org/simple",
            expect_extra_index_urls = [
                "https://extra1.example.com/simple",
                "https://extra2.example.com/simple",
            ],
            expect_url = "pypi.org/simple/",
        ),
        # Regression: an unsubstituted ``$VAR`` template with the env var
        # unset must expand to "" and fall back to the config default,
        # rather than activating the experimental index-url path.
        struct(
            requirements_txt = "simple==0.0.1 --hash=sha256:deadb00f",
            experimental_index_url = "$RULES_PYTHON_PIP_INDEX_URL",
            experimental_extra_index_urls = [],
            envsubst = ["RULES_PYTHON_PIP_INDEX_URL"],
            environ = {},
            expect_index_url = "https://pypi.org/simple",
            expect_extra_index_urls = [],
            expect_url = "pypi.org/simple/",
        ),
        # When the env var is set, the experimental index-url path is
        # used, but the unresolved template is passed on, because the
        # resolved value may contain credentials.
        struct(
            requirements_txt = "simple==0.0.1 --hash=sha256:deadb00f",
            experimental_index_url = "${RULES_PYTHON_PIP_INDEX_URL:-}",
            experimental_extra_index_urls = [],
            envsubst = ["RULES_PYTHON_PIP_INDEX_URL"],
            environ = {"RULES_PYTHON_PIP_INDEX_URL": "https://from-env.example.com/simple"},
            expect_index_url = "${RULES_PYTHON_PIP_INDEX_URL:-}",
            expect_extra_index_urls = [],
            expect_url = "from-env.example.com/simple/",
        ),
        # The templates of a requirements file are not resolved either.
        struct(
            requirements_txt = """\
--index-url=$INDEX
--extra-index-url=${EXTRA}
simple==0.0.1 --hash=sha256:deadb00f
""",
            experimental_index_url = "",
            experimental_extra_index_urls = [],
            envsubst = ["INDEX", "EXTRA"],
            environ = {
                "EXTRA": "https://user:secret@extra.example.com/simple",
                "INDEX": "https://user:secret@index.example.com/simple",
            },
            expect_index_url = "$INDEX",
            expect_extra_index_urls = ["${EXTRA}"],
            expect_url = "../../files/simple-0.0.1-py3-none-any.whl",
        ),
    ]:
        got_kwargs = {}

        def mock_simpleapi_download(*_, **kwargs):
            got_kwargs.update(kwargs)
            return {
                "simple": struct(
                    whls = {
                        "sha256:deadb00f": struct(
                            yanked = None,
                            filename = "simple-0.0.1-py3-none-any.whl",
                            digest = "sha256:deadb00f",
                            url = test.expect_url,
                        ),
                    },
                    sdists = {},
                    hashes_by_version = {},
                    index_url = test.expect_index_url,
                ),
            }

        builder = hub_builder(
            env,
            simpleapi_download_fn = mock_simpleapi_download,
        )
        builder.pip_parse(
            _mock_mctx(
                environ = getattr(test, "environ", {}),
                mock_files = {
                    "requirements.txt": test.requirements_txt,
                },
            ),
            _parse(
                hub_name = "pypi",
                python_version = "3.15",
                experimental_index_url = test.experimental_index_url,
                experimental_extra_index_urls = test.experimental_extra_index_urls,
                envsubst = getattr(test, "envsubst", []),
                requirements_lock = "requirements.txt",
                target_platforms = [
                    "linux_x86_64",
                    "osx_aarch64",
                ],
            ),
        )
        pypi = builder.build()

        pypi.exposed_packages().contains_exactly(["simple"])
        pypi.whl_map().contains_exactly({
            "simple": {
                "pypi__simple_py3_none_any_deadb00f": [
                    whl_config_setting(
                        target_platforms = ("cp315_linux_x86_64", "cp315_osx_aarch64"),
                        version = "3.15",
                    ),
                ],
            },
        })
        want_whl_library = {
            "config_load": "@pypi//:config.bzl",
            "dep_template": "@pypi//{name}:{target}",
            "filename": "simple-0.0.1-py3-none-any.whl",
            "index_url": test.expect_index_url,
            "integrity": "sha256-3q2wDw==",
            "requirement": "simple==0.0.1",
            "urls": [test.expect_url],
        }
        if getattr(test, "envsubst", []):
            want_whl_library["envsubst"] = test.envsubst
        pypi.whl_libraries().contains_exactly({
            "pypi__simple_py3_none_any_deadb00f": want_whl_library,
        })
        pypi.extra_aliases().contains_exactly({})

        env.expect.that_dict(got_kwargs).contains_exactly({
            "attr": struct(
                auth_patterns = {},
                envsubst = getattr(test, "envsubst", []),
                extra_index_urls = test.expect_extra_index_urls,
                index_url = test.expect_index_url,
                index_url_overrides = {},
                netrc = None,
                sources = {
                    "simple": {"0.0.1": ["sha256:deadb00f"]},
                },
            ),
            "cache": {},
            "parallel_download": False,
        })

_tests.append(_test_index_url_precedence)

def _test_index_url_env_vars_scope(env):
    """Only the URLs of the index files can use the env vars of `pip.default`.

    A requirements file could send them to another host with a direct URL or a
    `pip` option otherwise, also if another platform uses the index for the
    package.
    """
    filename = "simple-0.0.1-py3-none-any.whl"
    direct_url = "https://other.example/$INDEX/" + filename

    def _dist(name, digest):
        return {
            digest: struct(
                yanked = None,
                filename = name,
                digest = digest,
                url = "../../files/" + name,
            ),
        }

    def mock_simpleapi_download(*_, **__):
        return {
            "sdist": struct(
                whls = {},
                sdists = _dist("sdist-0.0.1.tar.gz", "sha256:deadbeef"),
                hashes_by_version = {},
                index_url = "$INDEX/sdist/",
            ),
            "simple": struct(
                whls = _dist(filename, "sha256:deadb00f"),
                sdists = {},
                hashes_by_version = {},
                index_url = "$INDEX/simple/",
            ),
        }

    builder = hub_builder(
        env,
        simpleapi_download_fn = mock_simpleapi_download,
    )
    builder.pip_parse(
        _mock_mctx(
            environ = {"INDEX": "https://user:secret@index.example/simple"},
            mock_files = {
                "darwin.txt": """\
--find-links=https://other.example/$INDEX/
sdist==0.0.1 --hash=sha256:deadbeef
simple==0.0.1 --hash=sha256:deadb00f
""",
                "linux.txt": """\
from_pip==0.0.1
simple @ {} --hash=sha256:deadbaaf
""".format(direct_url),
            },
        ),
        _parse(
            hub_name = "pypi",
            python_version = "3.15",
            experimental_index_url = "$INDEX",
            envsubst = ["FOO"],
            requirements_darwin = "darwin.txt",
            requirements_linux = "linux.txt",
            target_platforms = [
                "linux_x86_64",
                "osx_aarch64",
            ],
        ),
        default_envsubst = ["INDEX"],
    )

    common = {
        "config_load": "@pypi//:config.bzl",
        "dep_template": "@pypi//{name}:{target}",
        # The env vars for the `pip` args.
        "envsubst": ["FOO"],
    }
    builder.build().whl_libraries().contains_exactly({
        "pypi_315_from_pip": common | {
            "python_interpreter_target": "unit_test_interpreter_target",
            "requirement": "from_pip==0.0.1",
        },
        "pypi_315_sdist_sdist_deadbeef": common | {
            "extra_pip_args": ["--find-links=https://other.example/$INDEX/"],
            "filename": "sdist-0.0.1.tar.gz",
            "index_envsubst": ["INDEX", "FOO"],
            "index_url": "$INDEX/sdist/",
            "integrity": "sha256-3q2+7w==",
            "python_interpreter_target": "unit_test_interpreter_target",
            "requirement": "sdist==0.0.1",
            "urls": ["../../files/sdist-0.0.1.tar.gz"],
        },
        "pypi__simple_py3_none_any_deadb00f_osx_aarch64": common | {
            "filename": filename,
            "index_envsubst": ["INDEX", "FOO"],
            "index_url": "$INDEX/simple/",
            "integrity": "sha256-3q2wDw==",
            "requirement": "simple==0.0.1",
            "urls": ["../../files/" + filename],
        },
        "pypi__simple_py3_none_any_deadbaaf_linux_x86_64": common | {
            "filename": filename,
            "integrity": "sha256-3q26rw==",
            "requirement": "simple",
            "urls": [direct_url],
        },
    })

_tests.append(_test_index_url_env_vars_scope)

def _test_download_only_multiple(env):
    builder = hub_builder(env)
    builder.pip_parse(
        mocks.mctx(
            mock_files = {
                "requirements.linux_x86_64.txt": """\
--platform=manylinux_2_17_x86_64
--python-version=315
--implementation=cp
--abi=cp315

simple==0.0.1 \
    --hash=sha256:deadbeef
extra==0.0.1 \
    --hash=sha256:deadb00f
""",
                "requirements.osx_aarch64.txt": """\
--platform=macosx_10_9_arm64
--python-version=315
--implementation=cp
--abi=cp315

simple==0.0.3 \
    --hash=sha256:deadbaaf
""",
            },
        ),
        _parse(
            hub_name = "pypi",
            python_version = "3.15",
            download_only = True,
            requirements_by_platform = {
                "requirements.linux_x86_64.txt": "linux_x86_64",
                "requirements.osx_aarch64.txt": "osx_aarch64",
            },
            target_platforms = [
                "linux_x86_64",
                "osx_aarch64",
            ],
        ),
    )
    pypi = builder.build()

    pypi.exposed_packages().contains_exactly(["simple"])
    pypi.group_map().contains_exactly({})
    pypi.whl_map().contains_exactly({
        "extra": {
            "pypi_315_extra": [
                whl_config_setting(version = "3.15"),
            ],
        },
        "simple": {
            "pypi_315_simple_linux_x86_64": [
                whl_config_setting(
                    target_platforms = ["cp315_linux_x86_64"],
                    version = "3.15",
                ),
            ],
            "pypi_315_simple_osx_aarch64": [
                whl_config_setting(
                    target_platforms = ["cp315_osx_aarch64"],
                    version = "3.15",
                ),
            ],
        },
    })
    pypi.whl_libraries().contains_exactly({
        "pypi_315_extra": {
            "config_load": "@pypi//:config.bzl",
            "dep_template": "@pypi//{name}:{target}",
            "download_only": True,
            "extra_pip_args": ["--platform=manylinux_2_17_x86_64", "--python-version=315", "--implementation=cp", "--abi=cp315"],
            "python_interpreter_target": "unit_test_interpreter_target",
            "requirement": "extra==0.0.1 --hash=sha256:deadb00f",
        },
        "pypi_315_simple_linux_x86_64": {
            "config_load": "@pypi//:config.bzl",
            "dep_template": "@pypi//{name}:{target}",
            "download_only": True,
            "extra_pip_args": ["--platform=manylinux_2_17_x86_64", "--python-version=315", "--implementation=cp", "--abi=cp315"],
            "python_interpreter_target": "unit_test_interpreter_target",
            "requirement": "simple==0.0.1 --hash=sha256:deadbeef",
        },
        "pypi_315_simple_osx_aarch64": {
            "config_load": "@pypi//:config.bzl",
            "dep_template": "@pypi//{name}:{target}",
            "download_only": True,
            "extra_pip_args": ["--platform=macosx_10_9_arm64", "--python-version=315", "--implementation=cp", "--abi=cp315"],
            "python_interpreter_target": "unit_test_interpreter_target",
            "requirement": "simple==0.0.3 --hash=sha256:deadbaaf",
        },
    })
    pypi.extra_aliases().contains_exactly({})

_tests.append(_test_download_only_multiple)

def _test_simple_get_index(env):
    got_simpleapi_download_args = []
    got_simpleapi_download_kwargs = {}

    def mocksimpleapi_download(*args, **kwargs):
        got_simpleapi_download_args.extend(args)
        got_simpleapi_download_kwargs.update(kwargs)
        return {
            "plat_pkg": struct(
                whls = {
                    "sha256:deadb44f": struct(
                        yanked = None,
                        filename = "plat-pkg-0.0.4-py3-none-linux_x86_64.whl",
                        digest = "sha256:deadb44f",
                        url = "example2.org/index/plat_pkg/",
                    ),
                },
                sdists = {},
                hashes_by_version = {
                    "0.0.4": ["sha256:deadb44f"],
                },
                index_url = "https://pypi.org/simple",
            ),
            "simple": struct(
                whls = {
                    "sha256:deadb00f": struct(
                        yanked = None,
                        filename = "simple-0.0.1-py3-none-any.whl",
                        digest = "sha256:deadb00f",
                        url = "example2.org",
                    ),
                },
                sdists = {
                    "sha256:deadbeef": struct(
                        yanked = None,
                        filename = "simple-0.0.1.tar.gz",
                        digest = "sha256:deadbeef",
                        url = "example.org",
                    ),
                },
                index_url = "https://pypi.org/simple",
            ),
            "some_other_pkg": struct(
                whls = {
                    "sha256:deadb33f": struct(
                        yanked = None,
                        filename = "some-other-pkg-0.0.1-py3-none-any.whl",
                        digest = "sha256:deadb33f",
                        url = "example2.org/index/some_other_pkg/",
                    ),
                },
                sdists = {},
                hashes_by_version = {
                    "0.0.1": ["sha256:deadb33f"],
                    "0.0.3": ["sha256:deadbeef"],
                },
                index_url = "https://with_index_url",
            ),
        }

    builder = hub_builder(
        env,
        simpleapi_download_fn = mocksimpleapi_download,
        whl_overrides = {
            "direct_without_sha": {
                "my_patch": 1,
            },
        },
    )
    builder.pip_parse(
        mocks.mctx(
            mock_files = {
                "requirements.txt": """
simple==0.0.1 \
    --hash=sha256:deadbeef \
    --hash=sha256:deadb00f
some_pkg==0.0.1 @ example-direct.org/some_pkg-0.0.1-py3-none-any.whl \
    --hash=sha256:deadbaaf
direct_without_sha==0.0.1 @ example-direct.org/direct_without_sha-0.0.1-py3-none-any.whl
some_other_pkg==0.0.1
plat_pkg==0.0.4
pip_fallback==0.0.1
direct_sdist_without_sha @ some-archive/any-name.tar.gz
git_dep @ git+https://git.server/repo/project@deadbeefdeadbeef
""",
            },
        ),
        _parse(
            hub_name = "pypi",
            python_version = "3.15",
            requirements_lock = "requirements.txt",
            extra_pip_args = [
                "--extra-args-for-sdist-building",
            ],
            target_platforms = [
                "linux_aarch64",
                "linux_x86_64",
                "linux_x86_64_freethreaded",
                "osx_aarch64",
                "windows_aarch64",
            ],
        ),
    )
    pypi = builder.build()

    pypi.exposed_packages().contains_exactly([
        "direct_sdist_without_sha",
        "direct_without_sha",
        "git_dep",
        "pip_fallback",
        "plat_pkg",
        "simple",
        "some_other_pkg",
        "some_pkg",
    ])
    pypi.group_map().contains_exactly({})
    pypi.whl_map().contains_exactly({
        "direct_sdist_without_sha": {
            "pypi_315_any_name": [
                whl_config_setting(
                    target_platforms = (
                        "cp315_linux_aarch64",
                        "cp315_linux_x86_64",
                        "cp315_linux_x86_64_freethreaded",
                        "cp315_osx_aarch64",
                        "cp315_windows_aarch64",
                    ),
                    version = "3.15",
                ),
            ],
        },
        "direct_without_sha": {
            "pypi__direct_without_sha_0_0_1_py3_none_any": [
                whl_config_setting(
                    target_platforms = (
                        "cp315_linux_aarch64",
                        "cp315_linux_x86_64",
                        "cp315_linux_x86_64_freethreaded",
                        "cp315_osx_aarch64",
                        "cp315_windows_aarch64",
                    ),
                    version = "3.15",
                ),
            ],
        },
        "git_dep": {
            "pypi_315_git_dep": [
                whl_config_setting(
                    version = "3.15",
                ),
            ],
        },
        "pip_fallback": {
            "pypi_315_pip_fallback": [
                whl_config_setting(
                    version = "3.15",
                ),
            ],
        },
        "plat_pkg": {
            "pypi__plat_py3_none_linux_x86_64_deadb44f": [
                whl_config_setting(
                    target_platforms = [
                        "cp315_linux_x86_64",
                        "cp315_linux_x86_64_freethreaded",
                    ],
                    version = "3.15",
                ),
            ],
        },
        "simple": {
            "pypi__simple_py3_none_any_deadb00f": [
                whl_config_setting(
                    target_platforms = (
                        "cp315_linux_aarch64",
                        "cp315_linux_x86_64",
                        "cp315_linux_x86_64_freethreaded",
                        "cp315_osx_aarch64",
                        "cp315_windows_aarch64",
                    ),
                    version = "3.15",
                ),
            ],
        },
        "some_other_pkg": {
            "pypi__some_py3_none_any_deadb33f": [
                whl_config_setting(
                    target_platforms = (
                        "cp315_linux_aarch64",
                        "cp315_linux_x86_64",
                        "cp315_linux_x86_64_freethreaded",
                        "cp315_osx_aarch64",
                        "cp315_windows_aarch64",
                    ),
                    version = "3.15",
                ),
            ],
        },
        "some_pkg": {
            "pypi__some_pkg_py3_none_any_deadbaaf": [
                whl_config_setting(
                    target_platforms = (
                        "cp315_linux_aarch64",
                        "cp315_linux_x86_64",
                        "cp315_linux_x86_64_freethreaded",
                        "cp315_osx_aarch64",
                        "cp315_windows_aarch64",
                    ),
                    version = "3.15",
                ),
            ],
        },
    })
    pypi.whl_libraries().contains_exactly({
        "pypi_315_any_name": {
            "config_load": "@pypi//:config.bzl",
            "dep_template": "@pypi//{name}:{target}",
            "extra_pip_args": ["--extra-args-for-sdist-building"],
            "filename": "any-name.tar.gz",
            "integrity": "",
            "python_interpreter_target": "unit_test_interpreter_target",
            "requirement": "direct_sdist_without_sha @ some-archive/any-name.tar.gz",
            "urls": ["some-archive/any-name.tar.gz"],
        },
        "pypi_315_git_dep": {
            "config_load": "@pypi//:config.bzl",
            "dep_template": "@pypi//{name}:{target}",
            "extra_pip_args": ["--extra-args-for-sdist-building"],
            "python_interpreter_target": "unit_test_interpreter_target",
            "requirement": "git_dep @ git+https://git.server/repo/project@deadbeefdeadbeef",
        },
        "pypi_315_pip_fallback": {
            "config_load": "@pypi//:config.bzl",
            "dep_template": "@pypi//{name}:{target}",
            "extra_pip_args": ["--extra-args-for-sdist-building"],
            "python_interpreter_target": "unit_test_interpreter_target",
            "requirement": "pip_fallback==0.0.1",
        },
        "pypi__direct_without_sha_0_0_1_py3_none_any": {
            "config_load": "@pypi//:config.bzl",
            "dep_template": "@pypi//{name}:{target}",
            "filename": "direct_without_sha-0.0.1-py3-none-any.whl",
            "integrity": "",
            "requirement": "direct_without_sha==0.0.1",
            "urls": ["example-direct.org/direct_without_sha-0.0.1-py3-none-any.whl"],
            "whl_patches": {"my_patch": "1"},
        },
        "pypi__plat_py3_none_linux_x86_64_deadb44f": {
            "config_load": "@pypi//:config.bzl",
            "dep_template": "@pypi//{name}:{target}",
            "filename": "plat-pkg-0.0.4-py3-none-linux_x86_64.whl",
            "index_url": "https://pypi.org/simple",
            "integrity": "sha256-3q20Tw==",
            "requirement": "plat_pkg==0.0.4",
            "urls": ["example2.org/index/plat_pkg/"],
        },
        "pypi__simple_py3_none_any_deadb00f": {
            "config_load": "@pypi//:config.bzl",
            "dep_template": "@pypi//{name}:{target}",
            "filename": "simple-0.0.1-py3-none-any.whl",
            "index_url": "https://pypi.org/simple",
            "integrity": "sha256-3q2wDw==",
            "requirement": "simple==0.0.1",
            "urls": ["example2.org"],
        },
        "pypi__some_pkg_py3_none_any_deadbaaf": {
            "config_load": "@pypi//:config.bzl",
            "dep_template": "@pypi//{name}:{target}",
            "filename": "some_pkg-0.0.1-py3-none-any.whl",
            "integrity": "sha256-3q26rw==",
            "requirement": "some_pkg==0.0.1",
            "urls": ["example-direct.org/some_pkg-0.0.1-py3-none-any.whl"],
        },
        "pypi__some_py3_none_any_deadb33f": {
            "config_load": "@pypi//:config.bzl",
            "dep_template": "@pypi//{name}:{target}",
            "filename": "some-other-pkg-0.0.1-py3-none-any.whl",
            "index_url": "https://with_index_url",
            "integrity": "sha256-3q2zPw==",
            "requirement": "some_other_pkg==0.0.1",
            "urls": ["example2.org/index/some_other_pkg/"],
        },
    })
    pypi.extra_aliases().contains_exactly({})
    env.expect.that_dict(got_simpleapi_download_kwargs).contains_exactly(
        {
            "attr": struct(
                auth_patterns = {},
                envsubst = [],
                extra_index_urls = [],
                index_url = "https://pypi.org/simple",
                index_url_overrides = {},
                netrc = None,
                sources = {
                    "pip_fallback": {"0.0.1": []},
                    "plat_pkg": {"0.0.4": []},
                    "simple": {
                        "0.0.1": ["sha256:deadb00f", "sha256:deadbeef"],
                    },
                    "some_other_pkg": {"0.0.1": []},
                },
            ),
            "cache": {},
            "parallel_download": False,
        },
    )

_tests.append(_test_simple_get_index)

def _test_optimum_sys_platform_extra(env):
    sub_tests = {
        ("osx", "aarch64"): "optimum[onnxruntime]==1.17.1",
        ("linux", "aarch64"): "optimum[onnxruntime-gpu]==1.17.1",
    }
    for (host_os, host_arch), want_requirement in sub_tests.items():
        builder = hub_builder(
            env,
        )
        builder.pip_parse(
            mocks.mctx(
                mock_files = {
                    "universal.txt": """\
optimum[onnxruntime]==1.17.1 ; sys_platform == 'darwin'
optimum[onnxruntime-gpu]==1.17.1 ; sys_platform == 'linux'
""",
                },
                os_name = host_os,
                arch_name = host_arch,
            ),
            _parse(
                hub_name = "pypi",
                python_version = "3.15",
                requirements_lock = "universal.txt",
            ),
        )
        pypi = builder.build()

        pypi.exposed_packages().contains_exactly(["optimum"])
        pypi.group_map().contains_exactly({})
        pypi.whl_map().contains_exactly({
            "optimum": {
                "pypi_315_optimum": [
                    whl_config_setting(version = "3.15"),
                ],
            },
        })
        pypi.whl_libraries().contains_exactly({
            "pypi_315_optimum": {
                "config_load": "@pypi//:config.bzl",
                "dep_template": "@pypi//{name}:{target}",
                "python_interpreter_target": "unit_test_interpreter_target",
                "requirement": want_requirement,
            },
        })
        pypi.extra_aliases().contains_exactly({})

_tests.append(_test_optimum_sys_platform_extra)

def _test_pipstar_platforms(env):
    builder = hub_builder(
        env,
        config = struct(
            enable_pipstar_extract = True,
            index_url = "https://pypi.org/simple",
            netrc = None,
            auth_patterns = {},
            platforms = {
                "my{}{}".format(os, cpu): _plat(
                    name = "my{}{}".format(os, cpu),
                    os_name = os,
                    arch_name = cpu,
                    marker = "python_version ~= \"3.13\"",
                    config_settings = [
                        "@platforms//os:{}".format(os),
                        "@platforms//cpu:{}".format(cpu),
                    ],
                )
                for os, cpu in [
                    ("linux", "x86_64"),
                    ("osx", "aarch64"),
                ]
            },
        ),
    )
    builder.pip_parse(
        mocks.mctx(
            mock_files = {
                "universal.txt": """\
optimum[onnxruntime]==1.17.1 ; sys_platform == 'darwin'
optimum[onnxruntime-gpu]==1.17.1 ; sys_platform == 'linux'
""",
            },
        ),
        _parse(
            hub_name = "pypi",
            python_version = "3.15",
            requirements_lock = "universal.txt",
            target_platforms = ["mylinuxx86_64", "myosxaarch64"],
        ),
    )
    pypi = builder.build()

    pypi.exposed_packages().contains_exactly(["optimum"])
    pypi.group_map().contains_exactly({})
    pypi.whl_map().contains_exactly({
        "optimum": {
            "pypi_315_optimum_mylinuxx86_64": [
                whl_config_setting(
                    version = "3.15",
                    target_platforms = [
                        "cp315_mylinuxx86_64",
                    ],
                ),
            ],
            "pypi_315_optimum_myosxaarch64": [
                whl_config_setting(
                    version = "3.15",
                    target_platforms = [
                        "cp315_myosxaarch64",
                    ],
                ),
            ],
        },
    })
    pypi.whl_libraries().contains_exactly({
        "pypi_315_optimum_mylinuxx86_64": {
            "config_load": "@pypi//:config.bzl",
            "dep_template": "@pypi//{name}:{target}",
            "python_interpreter_target": "unit_test_interpreter_target",
            "requirement": "optimum[onnxruntime-gpu]==1.17.1",
        },
        "pypi_315_optimum_myosxaarch64": {
            "config_load": "@pypi//:config.bzl",
            "dep_template": "@pypi//{name}:{target}",
            "python_interpreter_target": "unit_test_interpreter_target",
            "requirement": "optimum[onnxruntime]==1.17.1",
        },
    })
    pypi.extra_aliases().contains_exactly({})

_tests.append(_test_pipstar_platforms)

def _test_pipstar_platforms_limit(env):
    builder = hub_builder(
        env,
        config = struct(
            enable_pipstar_extract = True,
            index_url = "https://pypi.org/simple",
            netrc = None,
            auth_patterns = {},
            platforms = {
                "my{}{}".format(os, cpu): _plat(
                    name = "my{}{}".format(os, cpu),
                    os_name = os,
                    arch_name = cpu,
                    marker = "python_version ~= \"3.13\"",
                    config_settings = [
                        "@platforms//os:{}".format(os),
                        "@platforms//cpu:{}".format(cpu),
                    ],
                )
                for os, cpu in [
                    ("linux", "x86_64"),
                    ("osx", "aarch64"),
                ]
            },
        ),
    )
    builder.pip_parse(
        mocks.mctx(
            os_name = "linux",
            arch_name = "amd64",
            mock_files = {
                "universal.txt": """\
optimum[onnxruntime]==1.17.1 ; sys_platform == 'darwin'
optimum[onnxruntime-gpu]==1.17.1 ; sys_platform == 'linux'
""",
            },
        ),
        _parse(
            hub_name = "pypi",
            python_version = "3.15",
            requirements_lock = "universal.txt",
            target_platforms = ["my{os}{arch}"],
        ),
    )
    pypi = builder.build()

    pypi.exposed_packages().contains_exactly(["optimum"])
    pypi.group_map().contains_exactly({})
    pypi.whl_map().contains_exactly({
        "optimum": {
            "pypi_315_optimum": [
                whl_config_setting(version = "3.15"),
            ],
        },
    })
    pypi.whl_libraries().contains_exactly({
        "pypi_315_optimum": {
            "config_load": "@pypi//:config.bzl",
            "dep_template": "@pypi//{name}:{target}",
            "python_interpreter_target": "unit_test_interpreter_target",
            "requirement": "optimum[onnxruntime-gpu]==1.17.1",
        },
    })
    pypi.extra_aliases().contains_exactly({})

_tests.append(_test_pipstar_platforms_limit)

def _test_err_duplicate_repos(env):
    logs = {}
    log_printer = lambda key, message: logs.setdefault(key.strip(), []).append(message)
    builder = hub_builder(
        env,
        available_interpreters = {
            "python_3_15_1_host": "unit_test_interpreter_target_1",
            "python_3_15_2_host": "unit_test_interpreter_target_2",
        },
        log_printer = log_printer,
    )
    builder.pip_parse(
        _mock_mctx(
            os_name = "osx",
            arch_name = "aarch64",
            mock_files = {
                "requirements.txt": "foo==0.0.1",
            },
        ),
        _parse(
            hub_name = "pypi",
            python_version = "3.15.1",
            requirements_lock = "requirements.txt",
        ),
    )
    builder.pip_parse(
        _mock_mctx(
            os_name = "osx",
            arch_name = "aarch64",
            mock_files = {
                "requirements.txt": "foo==0.0.1",
            },
        ),
        _parse(
            hub_name = "pypi",
            python_version = "3.15.2",
            requirements_lock = "requirements.txt",
        ),
    )
    pypi = builder.build()

    pypi.exposed_packages().contains_exactly([])
    pypi.group_map().contains_exactly({})
    pypi.whl_map().contains_exactly({})
    pypi.whl_libraries().contains_exactly({})
    pypi.extra_aliases().contains_exactly({})
    env.expect.that_dict(logs).keys().contains_exactly(["rules_python:unit-test FAIL:"])
    env.expect.that_collection(logs["rules_python:unit-test FAIL:"]).contains_exactly([
        """\
Attempting to create a duplicate library pypi_315_foo for foo with different arguments. Already existing declaration has:
    common: {
        "dep_template": "@pypi//{name}:{target}",
        "config_load": "@pypi//:config.bzl",
        "requirement": "foo==0.0.1",
    }
    different: {
        "python_interpreter_target": ("unit_test_interpreter_target_1", "unit_test_interpreter_target_2"),
    }\
""",
    ]).in_order()

_tests.append(_test_err_duplicate_repos)

def _test_experimental_action_install_precedence(env):
    # When pip.parse sets experimental_action_install = True, RULES_PYTHON_EXPERIMENTAL_ACTION_INSTALL=0
    # in the environment must override it back to False.
    builder_disabled = hub_builder(env)
    builder_disabled.pip_parse(
        _mock_mctx(
            os_name = "osx",
            arch_name = "aarch64",
            environ = {"RULES_PYTHON_EXPERIMENTAL_ACTION_INSTALL": "0"},
            mock_files = {
                "requirements.txt": "simple==0.0.1 @ https://example.org/simple-0.0.1-py3-none-any.whl --hash=sha256:deadbeef",
            },
        ),
        _parse(
            hub_name = "pypi",
            python_version = "3.15",
            experimental_action_install = True,
            requirements_lock = "requirements.txt",
        ),
    )
    pypi_disabled = builder_disabled.build()
    pypi_disabled.whl_libraries().contains_exactly({
        "pypi_315_simple_py3_none_any_deadbeef": {
            "config_load": "@pypi//:config.bzl",
            "dep_template": "@pypi//{name}:{target}",
            "filename": "simple-0.0.1-py3-none-any.whl",
            "integrity": "sha256-3q2+7w==",
            "requirement": "simple==0.0.1",
            "urls": ["https://example.org/simple-0.0.1-py3-none-any.whl"],
        },
    })

    # When experimental_action_install is True (via pip.parse without env override),
    # python_interpreter_target is forwarded even for direct wheel URLs.
    builder_enabled = hub_builder(env)
    builder_enabled.pip_parse(
        _mock_mctx(
            os_name = "osx",
            arch_name = "aarch64",
            mock_files = {
                "requirements.txt": "simple==0.0.1 @ https://example.org/simple-0.0.1-py3-none-any.whl --hash=sha256:deadbeef",
            },
        ),
        _parse(
            hub_name = "pypi",
            python_version = "3.15",
            experimental_action_install = True,
            requirements_lock = "requirements.txt",
        ),
    )
    pypi_enabled = builder_enabled.build()
    pypi_enabled.whl_libraries().contains_exactly({
        "pypi_315_simple_py3_none_any_deadbeef": {
            "config_load": "@pypi//:config.bzl",
            "dep_template": "@pypi//{name}:{target}",
            "experimental_action_install": True,
            "filename": "simple-0.0.1-py3-none-any.whl",
            "integrity": "sha256-3q2+7w==",
            "python_interpreter_target": "unit_test_interpreter_target",
            "requirement": "simple==0.0.1",
            "urls": ["https://example.org/simple-0.0.1-py3-none-any.whl"],
        },
    })

_tests.append(_test_experimental_action_install_precedence)

def _test_use_action_install_parsing(env):
    for env_val in ("1", "true", "TRUE"):
        ctx = struct(getenv = {"RULES_PYTHON_EXPERIMENTAL_ACTION_INSTALL": env_val}.get)
        env.expect.that_bool(
            use_action_install(ctx, struct(experimental_action_install = False)),
        ).equals(True)

    for env_val in ("0", "false", "FALSE", ""):
        ctx = struct(getenv = {"RULES_PYTHON_EXPERIMENTAL_ACTION_INSTALL": env_val}.get)
        env.expect.that_bool(
            use_action_install(ctx, struct(experimental_action_install = True)),
        ).equals(False)

    unset_ctx = struct(getenv = {}.get)
    env.expect.that_bool(
        use_action_install(unset_ctx, struct(experimental_action_install = True)),
    ).equals(True)
    env.expect.that_bool(
        use_action_install(unset_ctx, struct(experimental_action_install = False)),
    ).equals(False)

_tests.append(_test_use_action_install_parsing)

def hub_builder_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
