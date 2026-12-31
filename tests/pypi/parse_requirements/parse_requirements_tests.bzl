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
load("//python/private:envvars.bzl", "envvars")  # buildifier: disable=bzl-visibility
load("//python/private:repo_utils.bzl", "repo_utils")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:parse_requirements.bzl", "select_requirement", _parse_requirements = "parse_requirements")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:pep508_env.bzl", pep508_env = "env")  # buildifier: disable=bzl-visibility
load("//tests/support/mocks:mocks.bzl", "mocks")

def _mock_ctx():
    testdata = {
        "requirements_direct": """\
foo[extra] @ https://some-url/package.whl
""",
        "requirements_direct_sdist": """
foo @ https://github.com/org/foo/downloads/foo-1.1.tar.gz
""",
        "requirements_extra_args": """\
--index-url=example.org

foo[extra]==0.0.1 \
    --hash=sha256:deadbeef
""",
        "requirements_foo": """\
foo==0.0.1 \
    --hash=sha256:deadb00f
""",
        "requirements_foo_local": """\
foo==0.0.1+local \
    --hash=sha256:deadbeef
""",
        "requirements_git": """
foo @ git+https://github.com/org/foo.git@deadbeef
""",
        "requirements_linux": """\
foo==0.0.3 --hash=sha256:deadbaaf --hash=sha256:5d15t
""",
        # download_only = True
        "requirements_linux_download_only": """\
--platform=manylinux_2_17_x86_64
--python-version=39
--implementation=cp
--abi=cp39

foo==0.0.1 --hash=sha256:deadbeef
bar==0.0.1 --hash=sha256:deadb00f
""",
        "requirements_lock": """\
foo[extra]==0.0.1 --hash=sha256:deadbeef
""",
        "requirements_lock_dupe": """\
foo[extra,extra_2]==0.0.1 --hash=sha256:deadbeef
foo==0.0.1 --hash=sha256:deadbeef
foo[extra]==0.0.1 --hash=sha256:deadbeef
""",
        "requirements_marker": """\
foo[extra]==0.0.1 ; os_name == 'nt' --hash=sha256:deadbeef
bar==0.0.1 --hash=sha256:deadbeef
""",
        "requirements_multi_version": """\
foo==0.0.1; python_full_version < '3.10.0' \
    --hash=sha256:deadbeef
foo==0.0.2; python_full_version >= '3.10.0' \
    --hash=sha256:deadb11f
boo==0.0.4; python_full_version < '3.10.0' \
    --hash=sha256:deadbaaf
""",
        "requirements_no_hash": """\
foo==0.0.2
""",
        "requirements_optional_hash": """
bar==0.0.4 @ https://example.org/bar-0.0.4.whl
foo==0.0.5 @ https://example.org/foo-0.0.5.whl --hash=sha256:deadbeef
""",
        "requirements_osx": """\
foo==0.0.3 --hash=sha256:deadbaaf --hash=sha256:deadb11f --hash=sha256:5d15t
""",
        "requirements_osx_download_only": """\
--platform=macosx_10_9_arm64
--python-version=39
--implementation=cp
--abi=cp39

foo==0.0.3 --hash=sha256:deadbaaf
""",
        "requirements_sha512": """\
foo==0.0.1 --hash=sha512:deadbeef
""",
        "requirements_wheels": """\
foo==0.0.1 --hash=sha256:linux --hash=sha256:win --hash=sha256:sdist
""",
        "requirements_windows": """\
foo[extra]==0.0.2 --hash=sha256:deadbeef
bar==0.0.1 --hash=sha256:deadb00f
""",
        "uv_lock_dynamic_workspace": """{"package":[
            {"name":"project","source":{"virtual":"."},"dependencies":[{"name":"member"}]},
            {"name":"member","source":{"editable":"member"},"dependencies":[{"name":"foo"}]},
            {"name":"foo","version":"0.0.1","source":{"registry":"https://pypi.org/simple"},"wheels":[{"hash":"sha256:deadbeef","url":"https://files.pythonhosted.org/packages/foo-0.0.1-py3-none-any.whl"}]}
        ]}""",
        "uv_lock_empty": """{"package":[]}""",
        "uv_lock_foo": """{"package":[{"dependencies":[{"extra":"extra","name":"bar"}],"name":"foo","source":{"registry":"https://pypi.org/simple"},"version":"0.0.1","wheels":[{"hash":"sha256:deadbeef","url":"https://files.pythonhosted.org/packages/foo-0.0.1-py3-none-any.whl"}]}]}""",
        "uv_lock_foo_bar": """{"package":[{"name":"bar","version":"0.0.1","source":{"registry":"https://pypi.org/simple"},"sdist":{"hash":"sha256:deadb00f","url":"https://files.pythonhosted.org/packages/bar-0.0.1.tar.gz"}},{"name":"foo","version":"0.0.1","source":{"registry":"https://pypi.org/simple"},"wheels":[{"hash":"sha256:deadbeef","url":"https://files.pythonhosted.org/packages/foo-0.0.1-py3-none-any.whl"}]}]}""",
        "uv_lock_foo_dep_extra": """{"package":[{"name":"bar","version":"0.0.2","source":{"registry":"https://pypi.org/simple"},"wheels":[{"hash":"sha256:deadbeef","url":"https://files.pythonhosted.org/packages/bar-0.0.2-py3-none-any.whl"}]},{"name":"foo","version":"0.0.1","source":{"registry":"https://pypi.org/simple"},"dependencies":[{"name":"bar","extra":["extra1"]}],"wheels":[{"hash":"sha256:baadbeef","url":"https://files.pythonhosted.org/packages/foo-0.0.1-py3-none-any.whl"}]}]}""",
        "uv_lock_foo_multi_versions": """{"package":[{"name":"foo","source":{"registry":"https://pypi.org/simple"},"version":"0.0.1","wheels":[{"hash":"sha256:deadbeef","url":"https://files.pythonhosted.org/packages/foo-0.0.1-py3-none-any.whl"}]},{"name":"foo","source":{"registry":"https://pypi.org/simple"},"version":"0.0.2","wheels":[{"hash":"sha256:deadb11f","url":"https://files.pythonhosted.org/packages/foo-0.0.2-py3-none-any.whl"}]}]}""",
        "uv_lock_foo_multi_wheel_dedup": """{"package":[{"name":"foo","version":"0.0.1","source":{"registry":"https://pypi.org/simple"},"wheels":[{"hash":"sha256:aaa","url":"https://files.pythonhosted.org/packages/foo-0.0.1-cp39-cp39-manylinux_2_17_x86_64.whl"},{"hash":"sha256:bbb","url":"https://files.pythonhosted.org/packages/foo-0.0.1-py3-none-any.whl"}]}]}""",
        "uv_lock_foo_only": """{"package":[{"name":"foo","source":{"registry":"https://pypi.org/simple"},"version":"0.0.2"}]}""",
        "uv_lock_foo_optional_deps": """{"package":[{"name":"foo","version":"0.0.1","source":{"registry":"https://pypi.org/simple"},"optional-dependencies":{"extra1":[],"extra2":[]},"wheels":[{"hash":"sha256:deadbeef","url":"https://files.pythonhosted.org/packages/foo-0.0.1-py3-none-any.whl"}]}]}""",
        "uv_lock_foo_path": """{"package":[{"name":"bar","source":{"path":"../bar-0.0.1-py3-none-any.whl"},"version":"0.0.1","wheels":[{"filename":"bar-0.0.1-py3-none-any.whl","hash":"sha256:deadbeef"}]},{"name":"foo","sdist":{"hash":"sha256:feedcafe"},"source":{"path":"../foo-0.0.1.tar.gz"},"version":"0.0.1"}]}""",
        "uv_lock_foo_requires_dist_extras": """{"package":[{"name":"foo","version":"0.0.1","source":{"registry":"https://pypi.org/simple"},"wheels":[{"hash":"sha256:deadbeef","url":"https://files.pythonhosted.org/packages/foo-0.0.1-py3-none-any.whl"}]},{"name":"root-pkg","source":{"virtual":"."},"version":"0.0.0","dependencies":[{"name":"foo"}],"metadata":{"requires-dist":[{"name":"foo","extras":["all"]}]}}]}""",
        "uv_lock_foo_resolution_markers_dedup": """{"package":[{"name":"foo","source":{"registry":"https://pypi.org/simple"},"version":"0.0.1","resolution-markers":["sys_platform == 'linux'"],"wheels":[{"hash":"sha256:aaa","url":"https://files.pythonhosted.org/packages/foo-0.0.1-cp39-cp39-manylinux_2_17_x86_64.whl"},{"hash":"sha256:bbb","url":"https://files.pythonhosted.org/packages/foo-0.0.1-py3-none-any.whl"}]},{"name":"foo","source":{"registry":"https://pypi.org/simple"},"version":"0.0.2","resolution-markers":["sys_platform == 'darwin'"],"wheels":[{"hash":"sha256:ccc","url":"https://files.pythonhosted.org/packages/foo-0.0.2-cp39-cp39-macosx_11_0_arm64.whl"},{"hash":"sha256:ddd","url":"https://files.pythonhosted.org/packages/foo-0.0.2-py3-none-any.whl"}]}]}""",
        "uv_lock_foo_sdist": """{"package":[{"name":"foo","sdist":{"hash":"sha256:feedcafe","url":"https://files.pythonhosted.org/packages/foo-0.0.1.tar.gz"},"source":{"registry":"https://pypi.org/simple"},"version":"0.0.1","wheels":[{"hash":"sha256:deadbeef","url":"https://files.pythonhosted.org/packages/foo-0.0.1-py3-none-any.whl"}]}]}""",
        "uv_lock_foo_sha512": """{"package":[{"name":"foo","source":{"registry":"https://pypi.org/simple"},"version":"0.0.1","wheels":[{"hash":"sha512:deadbeef","url":"https://files.pythonhosted.org/packages/foo-0.0.1-py3-none-any.whl"}]}]}""",
        "uv_lock_foo_url_sdist": """{"package":[{"name":"foo","sdist":{"hash":"sha256:feedcafe"},"source":{"url":"https://example.org/archive/0123abcd.tar.gz"},"version":"0.0.1"}]}""",
        "uv_lock_foo_virtual": """{"package":[{"name":"foo","source":{"registry":"https://pypi.org/simple"},"version":"0.0.1","wheels":[{"hash":"sha256:deadbeef","url":"https://files.pythonhosted.org/packages/foo-0.0.1-py3-none-any.whl"}]},{"name":"virtual-pkg","source":{"virtual":true},"version":"0.0.0","dependencies":[{"name":"foo"}]}]}""",
        "uv_lock_foo_with_extras": """{"package":[{"name":"foo","provides-extras":["extra"],"source":{"registry":"https://pypi.org/simple"},"version":"0.0.1","wheels":[{"hash":"sha256:deadbeef","url":"https://files.pythonhosted.org/packages/foo-0.0.1-py3-none-any.whl"}]}]}""",
        "uv_lock_git_vcs": """{"package":[{"name":"foo","source":{"git":"https://github.com/org/foo?rev=deadbeef#deadbeef"},"version":"0.1.0"}]}""",
        "uv_lock_git_vcs_subdirectory": """{"package":[{"name":"foo","source":{"git":"https://github.com/org/mono.git?subdirectory=python%2Ffoo&branch=main#0123abcd"},"version":"0.1.0+g0123abcd"}]}""",
        "uv_lock_rules_python_pkg": """{"package":[{"name":"rules_python","source":{"registry":"https://pypi.org/simple"},"version":"0.0.1","wheels":[{"hash":"sha256:deadbeef","url":"https://files.pythonhosted.org/packages/rules_python-0.0.1-py3-none-any.whl"}]}]}""",
    }

    return mocks.mctx(
        os_name = "linux",
        arch_name = "x86_64",
        mock_files = testdata,
    )

_tests = []

def _make_platforms(platform_names):
    """Create minimal platform structs for testing, matching py3-none-any wheels."""
    platforms = {}
    for name in platform_names:
        platforms[name] = struct(
            env = pep508_env(python_version = "3.11.0", os = "linux", arch = "x86_64"),
            whl_abi_tags = ["none"],
            whl_platform_tags = ["any"],
        )
    return platforms

def parse_requirements(debug = False, ctx = None, printer = None, **kwargs):
    """Get requirements by calling the original parse_requirements.

    Args:
      debug: If True, set verbosity to TRACE.
      ctx: An optional context overriding the default test fixtures.
      printer: An optional function to call with the log messages instead of
        printing them.
      **kwargs: forwarded to the underlying function.

    Returns:
      The result of the underlying parse_requirements call.
    """
    kwargs.setdefault("toml_decode", json.decode)

    # Provide default platforms when not specified.
    if "platforms" not in kwargs:
        if "requirements_by_platform" in kwargs:
            platform_names = {}
            for _plats in kwargs["requirements_by_platform"].values():
                for _p in _plats:
                    platform_names[_p] = None
            platform_names = sorted(platform_names)
            kwargs["platforms"] = _make_platforms(platform_names)
        elif "uv_lock" in kwargs:
            kwargs["platforms"] = _make_platforms(["linux_x86_64"])

    return _parse_requirements(
        ctx = ctx or _mock_ctx(),
        logger = repo_utils.logger(struct(
            getenv = {
                envvars.REPO_DEBUG: "1",
                envvars.REPO_DEBUG_VERBOSITY: "TRACE" if debug else "INFO",
            }.get,
        ), "unit-test", printer = printer),
        **kwargs
    )

def _test_simple(env):
    """Test basic parsing of a single ``requirements_lock`` file."""
    got = parse_requirements(
        requirements_by_platform = {
            "requirements_lock": ["linux_x86_64", "windows_x86_64"],
        },
    )
    env.expect.that_collection(got).contains_exactly([
        struct(
            name = "foo",
            index_url = "",
            is_exposed = True,
            is_multiple_versions = False,
            srcs = [
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    requirement_line = "foo[extra]==0.0.1 --hash=sha256:deadbeef",
                    target_platforms = [
                        "linux_x86_64",
                        "windows_x86_64",
                    ],
                    url = "",
                    filename = "",
                    digest = "",
                    yanked = None,
                ),
            ],
        ),
    ])

_tests.append(_test_simple)

def _test_direct_urls_integration(env):
    """Check that we are using the filename from index_sources."""
    got = parse_requirements(
        requirements_by_platform = {
            "requirements_direct": ["linux_x86_64"],
            "requirements_direct_sdist": ["osx_x86_64"],
        },
    )
    env.expect.that_collection(got).contains_exactly([
        struct(
            name = "foo",
            index_url = "",
            is_exposed = True,
            is_multiple_versions = True,
            srcs = [
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    filename = "foo-1.1.tar.gz",
                    requirement_line = "foo @ https://github.com/org/foo/downloads/foo-1.1.tar.gz",
                    digest = "",
                    target_platforms = ["osx_x86_64"],
                    url = "https://github.com/org/foo/downloads/foo-1.1.tar.gz",
                    yanked = None,
                ),
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    filename = "package.whl",
                    requirement_line = "foo[extra]",
                    digest = "",
                    target_platforms = ["linux_x86_64"],
                    url = "https://some-url/package.whl",
                    yanked = None,
                ),
            ],
        ),
    ])

_tests.append(_test_direct_urls_integration)

def _test_direct_urls_no_extract(env):
    """Check that URL requirements are not dropped when extract_url_srcs=False."""
    got = parse_requirements(
        requirements_by_platform = {
            "requirements_direct": ["linux_x86_64"],
            "requirements_direct_sdist": ["osx_x86_64"],
        },
        extract_url_srcs = False,
    )
    env.expect.that_collection(got).contains_exactly([
        struct(
            name = "foo",
            index_url = "",
            is_exposed = True,
            is_multiple_versions = True,
            srcs = [
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    filename = "",
                    requirement_line = "foo @ https://github.com/org/foo/downloads/foo-1.1.tar.gz",
                    digest = "",
                    target_platforms = ["osx_x86_64"],
                    url = "",
                    yanked = None,
                ),
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    filename = "",
                    requirement_line = "foo[extra] @ https://some-url/package.whl",
                    digest = "",
                    target_platforms = ["linux_x86_64"],
                    url = "",
                    yanked = None,
                ),
            ],
        ),
    ])

_tests.append(_test_direct_urls_no_extract)

def _test_extra_pip_args(env):
    """Test that ``extra_pip_args`` are merged with per-requirement-file args."""
    got = parse_requirements(
        requirements_by_platform = {
            "requirements_extra_args": ["linux_x86_64"],
        },
        extra_pip_args = ["--trusted-host=example.org"],
    )
    env.expect.that_collection(got).contains_exactly([
        struct(
            name = "foo",
            index_url = "",
            is_exposed = True,
            is_multiple_versions = False,
            srcs = [
                struct(
                    distribution = "foo",
                    extra_pip_args = ["--index-url=example.org", "--trusted-host=example.org"],
                    requirement_line = "foo[extra]==0.0.1 --hash=sha256:deadbeef",
                    target_platforms = [
                        "linux_x86_64",
                    ],
                    url = "",
                    filename = "",
                    digest = "",
                    yanked = None,
                ),
            ],
        ),
    ])

_tests.append(_test_extra_pip_args)

def _test_dupe_requirements(env):
    """Test that duplicate requirement entries are deduplicated."""
    got = parse_requirements(
        requirements_by_platform = {
            "requirements_lock_dupe": ["linux_x86_64"],
        },
    )
    env.expect.that_collection(got).contains_exactly([
        struct(
            name = "foo",
            index_url = "",
            is_exposed = True,
            is_multiple_versions = False,
            srcs = [
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    requirement_line = "foo[extra,extra_2]==0.0.1 --hash=sha256:deadbeef",
                    target_platforms = ["linux_x86_64"],
                    url = "",
                    filename = "",
                    digest = "",
                    yanked = None,
                ),
            ],
        ),
    ])

_tests.append(_test_dupe_requirements)

def _test_multi_os(env):
    """Test per-OS requirements parsing with ``select_requirement``."""
    got = parse_requirements(
        requirements_by_platform = {
            "requirements_linux": ["linux_x86_64"],
            "requirements_windows": ["windows_x86_64"],
        },
    )

    env.expect.that_collection(got).contains_exactly([
        struct(
            name = "bar",
            index_url = "",
            is_exposed = False,
            is_multiple_versions = False,
            srcs = [
                struct(
                    distribution = "bar",
                    extra_pip_args = [],
                    requirement_line = "bar==0.0.1 --hash=sha256:deadb00f",
                    target_platforms = ["windows_x86_64"],
                    url = "",
                    filename = "",
                    digest = "",
                    yanked = None,
                ),
            ],
        ),
        struct(
            name = "foo",
            index_url = "",
            is_exposed = True,
            is_multiple_versions = True,
            srcs = [
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    requirement_line = "foo==0.0.3 --hash=sha256:deadbaaf --hash=sha256:5d15t",
                    target_platforms = ["linux_x86_64"],
                    url = "",
                    filename = "",
                    digest = "",
                    yanked = None,
                ),
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    requirement_line = "foo[extra]==0.0.2 --hash=sha256:deadbeef",
                    target_platforms = ["windows_x86_64"],
                    url = "",
                    filename = "",
                    digest = "",
                    yanked = None,
                ),
            ],
        ),
    ])
    env.expect.that_str(
        select_requirement(
            got[1].srcs,
            platform = "windows_x86_64",
        ).requirement_line,
    ).equals("foo[extra]==0.0.2 --hash=sha256:deadbeef")

_tests.append(_test_multi_os)

def _test_multi_os_legacy(env):
    """Test download-only per-OS requirements parsing."""
    got = parse_requirements(
        requirements_by_platform = {
            "requirements_linux_download_only": ["cp39_linux_x86_64"],
            "requirements_osx_download_only": ["cp39_osx_aarch64"],
        },
    )

    env.expect.that_collection(got).contains_exactly([
        struct(
            name = "bar",
            index_url = "",
            is_exposed = False,
            is_multiple_versions = False,
            srcs = [
                struct(
                    distribution = "bar",
                    extra_pip_args = ["--platform=manylinux_2_17_x86_64", "--python-version=39", "--implementation=cp", "--abi=cp39"],
                    requirement_line = "bar==0.0.1 --hash=sha256:deadb00f",
                    target_platforms = ["cp39_linux_x86_64"],
                    url = "",
                    filename = "",
                    digest = "",
                    yanked = None,
                ),
            ],
        ),
        struct(
            name = "foo",
            index_url = "",
            is_exposed = True,
            is_multiple_versions = True,
            srcs = [
                struct(
                    distribution = "foo",
                    extra_pip_args = ["--platform=manylinux_2_17_x86_64", "--python-version=39", "--implementation=cp", "--abi=cp39"],
                    requirement_line = "foo==0.0.1 --hash=sha256:deadbeef",
                    target_platforms = ["cp39_linux_x86_64"],
                    url = "",
                    filename = "",
                    digest = "",
                    yanked = None,
                ),
                struct(
                    distribution = "foo",
                    extra_pip_args = ["--platform=macosx_10_9_arm64", "--python-version=39", "--implementation=cp", "--abi=cp39"],
                    requirement_line = "foo==0.0.3 --hash=sha256:deadbaaf",
                    target_platforms = ["cp39_osx_aarch64"],
                    url = "",
                    filename = "",
                    digest = "",
                    yanked = None,
                ),
            ],
        ),
    ])

_tests.append(_test_multi_os_legacy)

def _test_select_requirement_none_platform(env):
    """Test that ``select_requirement`` returns the first src when platform is ``None``."""
    got = select_requirement(
        [
            struct(
                some_attr = "foo",
                target_platforms = ["linux_x86_64"],
            ),
        ],
        platform = None,
    )
    env.expect.that_str(got.some_attr).equals("foo")

_tests.append(_test_select_requirement_none_platform)

def _test_env_marker_resolution(env):
    """Test environment marker resolution with platform env information."""

    got = parse_requirements(
        requirements_by_platform = {
            "requirements_marker": ["cp311_linux_super_exotic", "cp311_windows_x86_64"],
        },
        platforms = {
            "cp311_linux_super_exotic": struct(
                env = pep508_env(os = "linux", arch = "x86_64", python_version = "3.11.0"),
                whl_abi_tags = [],
                whl_platform_tags = [],
            ),
            "cp311_windows_x86_64": struct(
                env = pep508_env(os = "windows", arch = "x86_64", python_version = "3.11.0"),
                whl_abi_tags = [],
                whl_platform_tags = [],
            ),
        },
    )
    env.expect.that_collection(got).contains_exactly([
        struct(
            name = "bar",
            index_url = "",
            is_exposed = True,
            is_multiple_versions = False,
            srcs = [
                struct(
                    distribution = "bar",
                    extra_pip_args = [],
                    requirement_line = "bar==0.0.1 --hash=sha256:deadbeef",
                    target_platforms = ["cp311_linux_super_exotic", "cp311_windows_x86_64"],
                    url = "",
                    filename = "",
                    digest = "",
                    yanked = None,
                ),
            ],
        ),
        struct(
            name = "foo",
            index_url = "",
            is_exposed = False,
            is_multiple_versions = False,
            srcs = [
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    requirement_line = "foo[extra]==0.0.1 --hash=sha256:deadbeef",
                    target_platforms = ["cp311_windows_x86_64"],
                    url = "",
                    filename = "",
                    digest = "",
                    yanked = None,
                ),
            ],
        ),
    ])

_tests.append(_test_env_marker_resolution)

def _test_different_package_version(env):
    """Test that different package versions across platforms are handled."""
    got = parse_requirements(
        requirements_by_platform = {
            "requirements_foo": ["linux_aarch64"],
            "requirements_foo_local": ["linux_x86_64"],
        },
    )
    env.expect.that_collection(got).contains_exactly([
        struct(
            name = "foo",
            index_url = "",
            is_exposed = True,
            is_multiple_versions = True,
            srcs = [
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    requirement_line = "foo==0.0.1 --hash=sha256:deadb00f",
                    target_platforms = ["linux_aarch64"],
                    url = "",
                    filename = "",
                    digest = "",
                    yanked = None,
                ),
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    requirement_line = "foo==0.0.1+local --hash=sha256:deadbeef",
                    target_platforms = ["linux_x86_64"],
                    url = "",
                    filename = "",
                    digest = "",
                    yanked = None,
                ),
            ],
        ),
    ])

_tests.append(_test_different_package_version)

def _test_different_package_extras(env):
    """Test that different extras across platforms are handled."""
    got = parse_requirements(
        requirements_by_platform = {
            "requirements_foo": ["linux_aarch64"],
            "requirements_lock": ["linux_x86_64"],
        },
    )
    env.expect.that_collection(got).contains_exactly([
        struct(
            name = "foo",
            index_url = "",
            is_exposed = True,
            is_multiple_versions = True,
            srcs = [
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    requirement_line = "foo==0.0.1 --hash=sha256:deadb00f",
                    target_platforms = ["linux_aarch64"],
                    url = "",
                    filename = "",
                    digest = "",
                    yanked = None,
                ),
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    requirement_line = "foo[extra]==0.0.1 --hash=sha256:deadbeef",
                    target_platforms = ["linux_x86_64"],
                    url = "",
                    filename = "",
                    digest = "",
                    yanked = None,
                ),
            ],
        ),
    ])

_tests.append(_test_different_package_extras)

def _test_optional_hash(env):
    """Test parsing of requirements with optional hashes and URLs."""
    got = parse_requirements(
        requirements_by_platform = {
            "requirements_optional_hash": ["linux_x86_64"],
        },
    )
    env.expect.that_collection(got).contains_exactly([
        struct(
            name = "bar",
            index_url = "",
            is_exposed = True,
            is_multiple_versions = False,
            srcs = [
                struct(
                    distribution = "bar",
                    extra_pip_args = [],
                    requirement_line = "bar==0.0.4",
                    target_platforms = ["linux_x86_64"],
                    url = "https://example.org/bar-0.0.4.whl",
                    filename = "bar-0.0.4.whl",
                    digest = "",
                    yanked = None,
                ),
            ],
        ),
        struct(
            name = "foo",
            index_url = "",
            is_exposed = True,
            is_multiple_versions = False,
            srcs = [
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    requirement_line = "foo==0.0.5",
                    target_platforms = ["linux_x86_64"],
                    url = "https://example.org/foo-0.0.5.whl",
                    filename = "foo-0.0.5.whl",
                    digest = "sha256:deadbeef",
                    yanked = None,
                ),
            ],
        ),
    ])

_tests.append(_test_optional_hash)

def _test_git_sources(env):
    """Test parsing of git-sourced requirements."""
    got = parse_requirements(
        requirements_by_platform = {
            "requirements_git": ["linux_x86_64"],
        },
    )
    env.expect.that_collection(got).contains_exactly([
        struct(
            name = "foo",
            index_url = "",
            is_exposed = True,
            is_multiple_versions = False,
            srcs = [
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    requirement_line = "foo @ git+https://github.com/org/foo.git@deadbeef",
                    target_platforms = ["linux_x86_64"],
                    url = "",
                    filename = "",
                    digest = "",
                    yanked = None,
                ),
            ],
        ),
    ])

_tests.append(_test_git_sources)

def _test_overlapping_shas_with_index_results(env):
    """Test that index results with overlapping shas are matched to the correct platform."""
    got = parse_requirements(
        requirements_by_platform = {
            "requirements_linux": ["cp39_linux_x86_64"],
            "requirements_osx": ["cp39_osx_x86_64"],
        },
        platforms = {
            "cp39_linux_x86_64": struct(
                env = pep508_env(
                    python_version = "3.9.0",
                    os = "linux",
                    arch = "x86_64",
                ),
                whl_abi_tags = ["none"],
                whl_platform_tags = ["any"],
            ),
            "cp39_osx_x86_64": struct(
                env = pep508_env(
                    python_version = "3.9.0",
                    os = "osx",
                    arch = "x86_64",
                ),
                whl_abi_tags = ["none"],
                whl_platform_tags = ["macosx_*_x86_64"],
            ),
        },
        get_index_urls = lambda _, __, **kwargs: {
            "foo": struct(
                index_url = "https://example.com",
                sdists = {
                    "sha256:5d15t": struct(
                        url = "sdist",
                        digest = "sha256:5d15t",
                        filename = "foo-0.0.1.tar.gz",
                        yanked = None,
                    ),
                },
                whls = {
                    "sha256:deadb11f": struct(
                        url = "super2",
                        digest = "sha256:deadb11f",
                        filename = "foo-0.0.1-py3-none-macosx_14_0_x86_64.whl",
                        yanked = None,
                    ),
                    "sha256:deadbaaf": struct(
                        url = "super2",
                        digest = "sha256:deadbaaf",
                        filename = "foo-0.0.1-py3-none-any.whl",
                        yanked = None,
                    ),
                },
            ),
        },
    )

    env.expect.that_collection(got).contains_exactly([
        struct(
            name = "foo",
            index_url = "https://example.com",
            is_exposed = True,
            is_multiple_versions = True,
            srcs = [
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    filename = "foo-0.0.1-py3-none-any.whl",
                    requirement_line = "foo==0.0.3",
                    digest = "sha256:deadbaaf",
                    target_platforms = ["cp39_linux_x86_64"],
                    url = "super2",
                    yanked = None,
                ),
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    filename = "foo-0.0.1-py3-none-macosx_14_0_x86_64.whl",
                    requirement_line = "foo==0.0.3",
                    digest = "sha256:deadb11f",
                    target_platforms = ["cp39_osx_x86_64"],
                    url = "super2",
                    yanked = None,
                ),
            ],
        ),
    ])

_tests.append(_test_overlapping_shas_with_index_results)

def _test_non_sha256_hash_matching(env):
    """Test that non-sha256 pins are matched against the index digests."""
    got = parse_requirements(
        requirements_by_platform = {
            "requirements_sha512": ["cp311_linux_x86_64"],
        },
        platforms = {
            "cp311_linux_x86_64": struct(
                env = pep508_env(
                    python_version = "3.11.0",
                    os = "linux",
                    arch = "x86_64",
                ),
                whl_abi_tags = ["none"],
                whl_platform_tags = ["any"],
            ),
        },
        get_index_urls = lambda _, __, **kwargs: {
            "foo": struct(
                index_url = "https://example.com",
                sdists = {},
                whls = {
                    "sha512:deadbeef": struct(
                        url = "https://example.com/foo-0.0.1-py3-none-any.whl",
                        digest = "sha512:deadbeef",
                        filename = "foo-0.0.1-py3-none-any.whl",
                        yanked = None,
                    ),
                },
            ),
        },
    )

    env.expect.that_collection(got).contains_exactly([
        struct(
            name = "foo",
            index_url = "https://example.com",
            is_exposed = True,
            is_multiple_versions = False,
            srcs = [
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    filename = "foo-0.0.1-py3-none-any.whl",
                    requirement_line = "foo==0.0.1",
                    digest = "sha512:deadbeef",
                    target_platforms = ["cp311_linux_x86_64"],
                    url = "https://example.com/foo-0.0.1-py3-none-any.whl",
                    yanked = None,
                ),
            ],
        ),
    ])

_tests.append(_test_non_sha256_hash_matching)

def _test_get_index_urls_different_versions(env):
    """Test that different versions from index URLs are matched correctly per platform."""
    got = parse_requirements(
        requirements_by_platform = {
            "requirements_multi_version": [
                "cp39_linux_x86_64",
                "cp310_linux_x86_64",
            ],
        },
        platforms = {
            "cp310_linux_x86_64": struct(
                env = pep508_env(
                    python_version = "3.10.0",
                    os = "linux",
                    arch = "x86_64",
                ),
                whl_abi_tags = ["none"],
                whl_platform_tags = ["any"],
            ),
            "cp39_linux_x86_64": struct(
                env = pep508_env(
                    python_version = "3.9.0",
                    os = "linux",
                    arch = "x86_64",
                ),
                whl_abi_tags = ["none"],
                whl_platform_tags = ["any"],
            ),
        },
        get_index_urls = lambda _, __, **kwargs: {
            "foo": struct(
                index_url = "",
                sdists = {},
                whls = {
                    "sha256:deadb11f": struct(
                        url = "super2",
                        digest = "sha256:deadb11f",
                        filename = "foo-0.0.2-py3-none-any.whl",
                        yanked = None,
                    ),
                    "sha256:deadbaaf": struct(
                        url = "super2",
                        digest = "sha256:deadbaaf",
                        filename = "foo-0.0.1-py3-none-any.whl",
                        yanked = None,
                    ),
                },
            ),
        },
    )

    env.expect.that_collection(got).contains_exactly([
        struct(
            name = "boo",
            index_url = "",
            is_exposed = False,
            is_multiple_versions = False,
            srcs = [
                struct(
                    distribution = "boo",
                    extra_pip_args = [],
                    filename = "",
                    requirement_line = "boo==0.0.4 --hash=sha256:deadbaaf",
                    digest = "",
                    target_platforms = ["cp39_linux_x86_64"],
                    url = "",
                    yanked = None,
                ),
            ],
        ),
        struct(
            name = "foo",
            index_url = "",
            is_exposed = True,
            is_multiple_versions = True,
            srcs = [
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    filename = "",
                    requirement_line = "foo==0.0.1 --hash=sha256:deadbeef",
                    digest = "",
                    target_platforms = ["cp39_linux_x86_64"],
                    url = "",
                    yanked = None,
                ),
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    filename = "foo-0.0.2-py3-none-any.whl",
                    requirement_line = "foo==0.0.2",
                    digest = "sha256:deadb11f",
                    target_platforms = ["cp310_linux_x86_64"],
                    url = "super2",
                    yanked = None,
                ),
            ],
        ),
    ])

_tests.append(_test_get_index_urls_different_versions)

def _test_get_index_urls_cross_platform(env):
    """Verifies that distributions from all requirement files are passed to ``get_index_urls``.

    This ensures the lockfile facts are platform-independent.
    """
    calls = []

    def _get_index_urls(_, distributions, **__):
        calls.append(distributions)
        return {}

    parse_requirements(
        requirements_by_platform = {
            "requirements_osx": ["cp39_osx_x86_64"],
            # requirements_windows has no matching platforms (simulating
            # a macOS build where windows-specific files aren't used).
            "requirements_windows": [],
        },
        platforms = {
            "cp39_osx_x86_64": struct(
                env = pep508_env(
                    python_version = "3.9.0",
                    os = "osx",
                    arch = "x86_64",
                ),
                whl_abi_tags = ["none"],
                whl_platform_tags = ["macosx_*_x86_64"],
            ),
        },
        get_index_urls = _get_index_urls,
    )

    # distributions must include packages from ALL files, even those with
    # no matching platforms:
    #   - foo: 0.0.2 from requirements_windows, 0.0.3 from requirements_osx
    #   - bar: 0.0.1 from requirements_windows only
    env.expect.that_collection(calls).contains_exactly([
        {
            "bar": {"0.0.1": ["sha256:deadb00f"]},
            "foo": {
                "0.0.2": ["sha256:deadbeef"],
                "0.0.3": [
                    "sha256:5d15t",
                    "sha256:deadb11f",
                    "sha256:deadbaaf",
                ],
            },
        },
    ])

_tests.append(_test_get_index_urls_cross_platform)

def _test_get_index_urls_without_hashes(env):
    """Verifies that a package with a line without hashes is not locked."""
    calls = []

    def _get_index_urls(_, distributions, **__):
        calls.append(distributions)
        return {}

    parse_requirements(
        requirements_by_platform = {
            "requirements_no_hash": ["cp39_osx_x86_64"],
            "requirements_windows": [],
        },
        platforms = _make_platforms(["cp39_osx_x86_64"]),
        get_index_urls = _get_index_urls,
    )

    env.expect.that_collection(calls).contains_exactly([
        {
            "bar": {"0.0.1": ["sha256:deadb00f"]},
            "foo": {"0.0.2": []},
        },
    ])

_tests.append(_test_get_index_urls_without_hashes)

def _test_unselectable_wheels_do_not_fall_back_to_pip(env):
    """Verifies that locked wheels that no platform can select are skipped.

    Without the filter these wheels are found and do not fall back to pip, so
    with the filter they do not either, also next to a missing hash. Only
    hashes that the index does not serve still fall back to pip.
    """
    for requirements, unselectable, want_srcs in [
        ("requirements_sha512", {"sha512:deadbeef": True}, []),
        # `sha256:win` is skipped, `sha256:linux` and `sha256:sdist` are missing.
        ("requirements_wheels", {"sha256:win": True}, []),
        ("requirements_sha512", {}, [
            struct(
                distribution = "foo",
                extra_pip_args = [],
                filename = "",
                requirement_line = "foo==0.0.1 --hash=sha512:deadbeef",
                digest = "",
                target_platforms = ["cp39_linux_x86_64"],
                url = "",
                yanked = None,
            ),
        ]),
    ]:
        got = parse_requirements(
            requirements_by_platform = {
                requirements: ["cp39_linux_x86_64"],
            },
            get_index_urls = lambda _, __, **kwargs: {
                "foo": struct(
                    index_url = "https://example.com",
                    unselectable = unselectable,
                    sdists = {},
                    whls = {},
                    hashes_by_version = {},
                ),
            },
        )

        env.expect.that_collection(got).contains_exactly([
            struct(
                name = "foo",
                index_url = "https://example.com",
                is_exposed = True,
                is_multiple_versions = False,
                srcs = want_srcs,
            ),
        ])

_tests.append(_test_unselectable_wheels_do_not_fall_back_to_pip)

def _test_filtered_wheels_select_the_same_files(env):
    """Verifies that leaving out the unselectable wheels selects the same files."""

    def dist(digest, filename):
        return struct(
            url = "https://example.com/" + filename,
            digest = digest,
            filename = filename,
            yanked = None,
        )

    linux = dist("sha256:linux", "foo-0.0.1-cp313-cp313-manylinux_2_17_x86_64.whl")
    win = dist("sha256:win", "foo-0.0.1-cp313-cp313-win_amd64.whl")
    sdist = dist("sha256:sdist", "foo-0.0.1.tar.gz")
    platforms = {
        "cp313_linux_x86_64": struct(
            env = pep508_env(python_version = "3.13.0", os = "linux", arch = "x86_64"),
            whl_abi_tags = ["abi3", "cp313"],
            whl_platform_tags = ["manylinux_*_x86_64"],
        ),
        # No locked wheel is for it, so the sdist is used.
        "cp313_osx_aarch64": struct(
            env = pep508_env(python_version = "3.13.0", os = "osx", arch = "aarch64"),
            whl_abi_tags = ["abi3", "cp313"],
            whl_platform_tags = ["macosx_*_arm64"],
        ),
    }
    results = []
    for whls, unselectable in [
        ({linux.digest: linux, win.digest: win}, {}),
        ({linux.digest: linux}, {win.digest: True}),
    ]:
        results.append(parse_requirements(
            requirements_by_platform = {"requirements_wheels": platforms.keys()},
            platforms = platforms,
            get_index_urls = lambda _, __, **kwargs: {
                "foo": struct(
                    index_url = "https://example.com",
                    unselectable = unselectable,
                    sdists = {sdist.digest: sdist},
                    whls = whls,
                    hashes_by_version = {},
                ),
            },
        ))

    env.expect.that_collection(results[1]).contains_exactly(results[0])
    env.expect.that_collection(
        sorted([s.filename for s in results[0][0].srcs]),
    ).contains_exactly([linux.filename, sdist.filename])

_tests.append(_test_filtered_wheels_select_the_same_files)

def _test_get_index_urls_single_py_version(env):
    """Test index URL matching when only a single Python version is used."""
    got = parse_requirements(
        requirements_by_platform = {
            "requirements_multi_version": [
                "cp310_linux_x86_64",
            ],
        },
        platforms = {
            "cp310_linux_x86_64": struct(
                env = pep508_env(
                    python_version = "3.10.0",
                    os = "linux",
                    arch = "x86_64",
                ),
                whl_abi_tags = ["none"],
                whl_platform_tags = ["any"],
            ),
        },
        get_index_urls = lambda _, __, **kwargs: {
            "foo": struct(
                index_url = "",
                sdists = {},
                whls = {
                    "sha256:deadb11f": struct(
                        url = "super2",
                        digest = "sha256:deadb11f",
                        filename = "foo-0.0.2-py3-none-any.whl",
                        yanked = None,
                    ),
                },
            ),
        },
    )

    env.expect.that_collection(got).contains_exactly([
        struct(
            name = "foo",
            index_url = "",
            is_exposed = True,
            is_multiple_versions = False,
            srcs = [
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    filename = "foo-0.0.2-py3-none-any.whl",
                    requirement_line = "foo==0.0.2",
                    digest = "sha256:deadb11f",
                    target_platforms = ["cp310_linux_x86_64"],
                    url = "super2",
                    yanked = None,
                ),
            ],
        ),
    ])

_tests.append(_test_get_index_urls_single_py_version)

def _test_get_index_urls_all_versions(env):
    """Test that all versions from all requirement files are passed to ``get_index_urls``."""
    calls = []

    def _get_index_urls(_, distributions, **__):
        calls.append({k: list(v) for k, v in distributions.items()})
        return {}

    parse_requirements(
        requirements_by_platform = {
            "requirements_multi_version": ["cp39_linux_x86_64"],
        },
        platforms = {
            "cp39_linux_x86_64": struct(
                env = pep508_env(
                    python_version = "3.9.0",
                    os = "linux",
                    arch = "x86_64",
                ),
                whl_abi_tags = ["none"],
                whl_platform_tags = ["any"],
            ),
        },
        get_index_urls = _get_index_urls,
    )

    env.expect.that_collection(calls).contains_exactly([
        {
            # boo should be also passed even though it is present on one platform.
            "boo": ["0.0.4"],
            # Both versions 0.0.1 and 0.0.2 should be passed to get_index_urls, even
            # though only 0.0.1 matches the cp39_linux_x86_64 platform markers.
            "foo": ["0.0.1", "0.0.2"],
        },
    ])

_tests.append(_test_get_index_urls_all_versions)

def _test_uv_lock_consistent(env):
    """Test that uv_lock with requirements_by_platform uses correct platforms."""
    got = parse_requirements(
        requirements_by_platform = {
            "requirements_lock": ["linux_x86_64", "windows_x86_64"],
        },
        uv_lock = "uv_lock_foo_with_extras",
    )
    env.expect.that_collection(got).contains_exactly([
        struct(
            name = "foo",
            index_url = "https://pypi.org/simple/foo",
            is_exposed = True,
            is_multiple_versions = False,
            srcs = [
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    requirement_line = "foo[extra]==0.0.1",
                    target_platforms = ["linux_x86_64", "windows_x86_64"],
                    filename = "foo-0.0.1-py3-none-any.whl",
                    digest = "sha256:deadbeef",
                    url = "https://files.pythonhosted.org/packages/foo-0.0.1-py3-none-any.whl",
                    yanked = None,
                ),
            ],
        ),
    ])

_tests.append(_test_uv_lock_consistent)

def _test_uv_lock_primary_source(env):
    """Test that uv.lock can be used as the sole source without requirements files."""
    got = parse_requirements(
        uv_lock = "uv_lock_foo_sdist",
    )
    env.expect.that_collection(got).contains_exactly([
        struct(
            name = "foo",
            index_url = "https://pypi.org/simple/foo",
            is_exposed = True,
            is_multiple_versions = False,
            srcs = [
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    requirement_line = "foo==0.0.1",
                    target_platforms = ["linux_x86_64"],
                    filename = "foo-0.0.1-py3-none-any.whl",
                    digest = "sha256:deadbeef",
                    url = "https://files.pythonhosted.org/packages/foo-0.0.1-py3-none-any.whl",
                    yanked = None,
                ),
            ],
        ),
    ])

_tests.append(_test_uv_lock_primary_source)

def _test_uv_lock_url_sdist(env):
    """Test that the sdist of a direct URL source uses the URL of the source."""

    # uv only records the hash in the `sdist` of such a package.
    logs = []
    got = parse_requirements(
        uv_lock = "uv_lock_foo_url_sdist",
        printer = lambda *args: logs.append(args),
    )
    env.expect.that_collection(logs).contains_exactly([])
    env.expect.that_collection(got).contains_exactly([
        struct(
            name = "foo",
            index_url = "",
            is_exposed = True,
            is_multiple_versions = False,
            srcs = [
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    # Not `foo==0.0.1`: pip would prefer a wheel of that
                    # version from the index to the locked sdist.
                    requirement_line = "foo @ https://example.org/archive/0123abcd.tar.gz --hash=sha256:feedcafe",
                    target_platforms = ["linux_x86_64"],
                    # Not the basename of the URL, which can be anything.
                    filename = "foo-0.0.1.tar.gz",
                    digest = "sha256:feedcafe",
                    url = "https://example.org/archive/0123abcd.tar.gz",
                    yanked = None,
                ),
            ],
        ),
    ])

_tests.append(_test_uv_lock_url_sdist)

def _test_uv_lock_url_sdist_variants(env):
    """Test the filename and the requirement of the direct URL sdists."""
    cases = {
        # name: (source, want filename, want url, want requirement)
        "Foo.Bar": (
            {"url": "https://example.org/a/0123abcd.tar.gz"},
            "foo_bar-0.0.1.tar.gz",
            "https://example.org/a/0123abcd.tar.gz",
            "Foo.Bar @ https://example.org/a/0123abcd.tar.gz --hash=sha256:feedcafe",
        ),
        "fragment": (
            {"url": "https://example.org/a/main.zip?token=a/b.txt#egg=fragment"},
            "fragment-0.0.1.zip",
            "https://example.org/a/main.zip?token=a/b.txt#egg=fragment",
            "fragment @ https://example.org/a/main.zip?token=a/b.txt --hash=sha256:feedcafe",
        ),
        "subdirectory": (
            {"subdirectory": "python/foo", "url": "https://example.org/a/main.tgz"},
            "subdirectory-0.0.1.tgz",
            "https://example.org/a/main.tgz",
            "subdirectory @ https://example.org/a/main.tgz#subdirectory=python/foo --hash=sha256:feedcafe",
        ),
        # Bazel cannot download it without a filename, so it is left to pip.
        "unsupported": (
            {"url": "https://example.org/a/main.tar.zst"},
            "",
            "",
            "unsupported @ https://example.org/a/main.tar.zst --hash=sha256:feedcafe",
        ),
        "upper": (
            {"url": "https://example.org/a/MAIN.TAR.BZ2"},
            "upper-0.0.1.tar.bz2",
            "https://example.org/a/MAIN.TAR.BZ2",
            "upper @ https://example.org/a/MAIN.TAR.BZ2 --hash=sha256:feedcafe",
        ),
    } | {
        "ext" + ext.replace(".", "-"): (
            {"url": "https://example.org/a/main" + ext},
            "ext{}-0.0.1{}".format(ext.replace(".", "_"), ext),
            "https://example.org/a/main" + ext,
            "ext{} @ https://example.org/a/main{} --hash=sha256:feedcafe".format(
                ext.replace(".", "-"),
                ext,
            ),
        )
        for ext in [
            ".tar",
            ".tbz",
            ".tar.xz",
            ".txz",
            ".tlz",
            ".tar.lz",
            ".tar.lzma",
        ]
    }

    logs = []
    got = parse_requirements(
        ctx = mocks.mctx(
            os_name = "linux",
            arch_name = "x86_64",
            mock_files = {
                "uv.lock": json.encode({
                    "package": [
                        {
                            "name": name,
                            "sdist": {"hash": "sha256:feedcafe"},
                            "source": case[0],
                            "version": "0.0.1",
                        }
                        for name, case in cases.items()
                    ],
                }),
            },
        ),
        uv_lock = "uv.lock",
        printer = lambda *args: logs.append(args),
    )

    env.expect.that_collection(logs).contains_exactly([])
    env.expect.that_dict({
        pkg.srcs[0].distribution: (
            pkg.srcs[0].filename,
            pkg.srcs[0].url,
            pkg.srcs[0].requirement_line,
        )
        for pkg in got
    }).contains_exactly({
        name: case[1:]
        for name, case in cases.items()
    })

    # Only the sdists that are downloaded by Bazel have the digest.
    env.expect.that_dict({
        pkg.srcs[0].distribution: pkg.srcs[0].digest
        for pkg in got
    }).contains_exactly({
        name: "sha256:feedcafe" if case[1] else ""
        for name, case in cases.items()
    })

_tests.append(_test_uv_lock_url_sdist_variants)

def _test_uv_lock_url_sdist_with_extras(env):
    """Test that the extras are in the direct reference."""
    got = parse_requirements(
        ctx = mocks.mctx(
            os_name = "linux",
            arch_name = "x86_64",
            mock_files = {
                "uv.lock": json.encode({
                    "package": [
                        {
                            "name": "foo",
                            "provides-extras": ["extra"],
                            "sdist": {"hash": "sha256:feedcafe"},
                            "source": {"url": "https://example.org/a/main.tar.gz"},
                            "version": "0.0.1",
                        },
                        {
                            "dependencies": [
                                {"extra": ["extra"], "name": "foo"},
                            ],
                            "name": "root",
                            "source": {"virtual": "."},
                            "version": "0",
                        },
                    ],
                }),
            },
        ),
        uv_lock = "uv.lock",
    )

    requirement_lines = []
    for pkg in got:
        requirement_lines.extend([src.requirement_line for src in pkg.srcs])
    env.expect.that_collection(requirement_lines).contains_exactly([
        "foo[extra] @ https://example.org/a/main.tar.gz --hash=sha256:feedcafe",
    ])

_tests.append(_test_uv_lock_url_sdist_with_extras)

def _test_uv_lock_path_source(env):
    """Test that the local files of a path source are not a failure."""

    # uv records no URL for them: the hash for an sdist and the filename for a
    # wheel. There is nothing to download, so they have no sources, the same
    # as the workspace members.
    logs = []
    got = parse_requirements(
        uv_lock = "uv_lock_foo_path",
        printer = lambda _, message: logs.append(message),
    )
    env.expect.that_collection(logs).contains_exactly([
        "uv.lock: the files of '{}' that have no URL are not supported yet, e.g. of a `path` source. They are ignored and the package may not be available in the hub. Support for the local wheels is planned.".format(name)
        for name in ["bar", "foo"]
    ])
    env.expect.that_collection(got).contains_exactly([
        struct(
            name = "bar",
            index_url = "",
            is_exposed = False,
            is_multiple_versions = False,
            srcs = [],
        ),
        struct(
            name = "foo",
            index_url = "",
            is_exposed = False,
            is_multiple_versions = False,
            srcs = [],
        ),
    ])

_tests.append(_test_uv_lock_path_source)

def _test_uv_lock_git_source_with_local_wheel(env):
    """Test that git source files without a URL are not warned about."""
    logs = []
    got = parse_requirements(
        ctx = mocks.mctx(
            os_name = "linux",
            arch_name = "x86_64",
            mock_files = {
                "uv.lock": json.encode({
                    "package": [
                        {
                            "name": "foo",
                            "source": {"git": "https://github.com/org/foo?rev=deadbeef#deadbeef"},
                            "version": "0.1.0",
                            "wheels": [{"filename": "foo-0.1.0-py3-none-any.whl"}],
                        },
                    ],
                }),
            },
        ),
        uv_lock = "uv.lock",
        printer = lambda *args: logs.append(args),
    )
    env.expect.that_collection(logs).contains_exactly([])

    # It is built from the requirement.
    requirement_lines = []
    for pkg in got:
        requirement_lines.extend([src.requirement_line for src in pkg.srcs])
    env.expect.that_collection(requirement_lines).contains_exactly([
        "foo @ git+https://github.com/org/foo@deadbeef",
    ])

_tests.append(_test_uv_lock_git_source_with_local_wheel)

def _test_uv_lock_non_sha256_hash(env):
    """Test that non-sha256 uv.lock hashes are propagated to the sources."""
    got = parse_requirements(
        uv_lock = "uv_lock_foo_sha512",
    )
    env.expect.that_collection(got).contains_exactly([
        struct(
            name = "foo",
            index_url = "https://pypi.org/simple/foo",
            is_exposed = True,
            is_multiple_versions = False,
            srcs = [
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    requirement_line = "foo==0.0.1",
                    target_platforms = ["linux_x86_64"],
                    filename = "foo-0.0.1-py3-none-any.whl",
                    digest = "sha512:deadbeef",
                    url = "https://files.pythonhosted.org/packages/foo-0.0.1-py3-none-any.whl",
                    yanked = None,
                ),
            ],
        ),
    ])

_tests.append(_test_uv_lock_non_sha256_hash)

def _test_uv_lock_primary_source_multiple_versions(env):
    """Test that uv.lock with multiple versions of the same package works."""
    got = parse_requirements(
        uv_lock = "uv_lock_foo_multi_versions",
    )
    env.expect.that_collection(got).contains_exactly([
        struct(
            name = "foo",
            index_url = "https://pypi.org/simple/foo",
            is_exposed = True,
            is_multiple_versions = True,
            srcs = [
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    requirement_line = "foo==0.0.1",
                    target_platforms = ["linux_x86_64"],
                    filename = "foo-0.0.1-py3-none-any.whl",
                    digest = "sha256:deadbeef",
                    url = "https://files.pythonhosted.org/packages/foo-0.0.1-py3-none-any.whl",
                    yanked = None,
                ),
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    requirement_line = "foo==0.0.2",
                    target_platforms = ["linux_x86_64"],
                    filename = "foo-0.0.2-py3-none-any.whl",
                    digest = "sha256:deadb11f",
                    url = "https://files.pythonhosted.org/packages/foo-0.0.2-py3-none-any.whl",
                    yanked = None,
                ),
            ],
        ),
    ])

_tests.append(_test_uv_lock_primary_source_multiple_versions)

def _test_uv_lock_primary_source_with_extras(env):
    """Test that uv.lock extras are included in requirement lines."""
    got = parse_requirements(
        uv_lock = "uv_lock_foo_with_extras",
    )
    env.expect.that_collection(got).contains_exactly([
        struct(
            name = "foo",
            index_url = "https://pypi.org/simple/foo",
            is_exposed = True,
            is_multiple_versions = False,
            srcs = [
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    requirement_line = "foo[extra]==0.0.1",
                    target_platforms = ["linux_x86_64"],
                    filename = "foo-0.0.1-py3-none-any.whl",
                    digest = "sha256:deadbeef",
                    url = "https://files.pythonhosted.org/packages/foo-0.0.1-py3-none-any.whl",
                    yanked = None,
                ),
            ],
        ),
    ])

_tests.append(_test_uv_lock_primary_source_with_extras)

def _test_uv_lock_primary_source_includes_virtual(env):
    """Test that virtual packages in uv.lock are included."""
    got = parse_requirements(
        uv_lock = "uv_lock_foo_virtual",
    )
    env.expect.that_collection(got).contains_exactly([
        struct(
            name = "foo",
            index_url = "https://pypi.org/simple/foo",
            is_exposed = True,
            is_multiple_versions = False,
            srcs = [
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    requirement_line = "foo==0.0.1",
                    target_platforms = ["linux_x86_64"],
                    filename = "foo-0.0.1-py3-none-any.whl",
                    digest = "sha256:deadbeef",
                    url = "https://files.pythonhosted.org/packages/foo-0.0.1-py3-none-any.whl",
                    yanked = None,
                ),
            ],
        ),
        struct(
            name = "virtual_pkg",
            index_url = "",
            is_exposed = False,
            is_multiple_versions = False,
            srcs = [],
        ),
    ])

_tests.append(_test_uv_lock_primary_source_includes_virtual)

def _test_uv_lock_dynamic_workspace_version(env):
    """Resolve registry dependencies of workspace entries without locked versions."""
    got = {pkg.name: pkg for pkg in parse_requirements(uv_lock = "uv_lock_dynamic_workspace")}
    env.expect.that_bool(got["member"].is_exposed).equals(False)
    env.expect.that_collection(got["member"].srcs).contains_exactly([])
    env.expect.that_bool(got["project"].is_exposed).equals(False)
    env.expect.that_bool(got["foo"].is_exposed).equals(True)
    env.expect.that_collection([src.requirement_line for src in got["foo"].srcs]).contains_exactly(["foo==0.0.1"])

_tests.append(_test_uv_lock_dynamic_workspace_version)

def _test_uv_lock_cross_consistent(env):
    """Test that the uv.lock and requirements work together for cross-platform."""
    got = parse_requirements(
        requirements_by_platform = {
            "requirements_lock": ["linux_x86_64", "windows_x86_64"],
        },
        uv_lock = "uv_lock_foo_with_extras",
    )
    env.expect.that_collection(got).contains_exactly([
        struct(
            name = "foo",
            index_url = "https://pypi.org/simple/foo",
            is_exposed = True,
            is_multiple_versions = False,
            srcs = [
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    requirement_line = "foo[extra]==0.0.1",
                    target_platforms = ["linux_x86_64", "windows_x86_64"],
                    filename = "foo-0.0.1-py3-none-any.whl",
                    digest = "sha256:deadbeef",
                    url = "https://files.pythonhosted.org/packages/foo-0.0.1-py3-none-any.whl",
                    yanked = None,
                ),
            ],
        ),
    ])

_tests.append(_test_uv_lock_cross_consistent)

def _test_uv_lock_vcs_entry(env):
    """Test that a uv.lock git source is built by pip from a direct reference."""
    got = parse_requirements(
        uv_lock = "uv_lock_git_vcs",
    )
    env.expect.that_collection(got).contains_exactly([
        struct(
            name = "foo",
            index_url = "",
            is_exposed = True,
            is_multiple_versions = False,
            srcs = [
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    requirement_line = "foo @ git+https://github.com/org/foo@deadbeef",
                    target_platforms = ["linux_x86_64"],
                    filename = "",
                    digest = "",
                    url = "",
                    yanked = None,
                ),
            ],
        ),
    ])

_tests.append(_test_uv_lock_vcs_entry)

def _test_uv_lock_vcs_entry_subdirectory(env):
    """Test that a uv.lock git source pins the resolved commit and keeps its subdirectory."""
    got = parse_requirements(
        uv_lock = "uv_lock_git_vcs_subdirectory",
    )
    env.expect.that_collection(got).contains_exactly([
        struct(
            name = "foo",
            index_url = "",
            is_exposed = True,
            is_multiple_versions = False,
            srcs = [
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    requirement_line = "foo @ git+https://github.com/org/mono.git@0123abcd#subdirectory=python/foo",
                    target_platforms = ["linux_x86_64"],
                    filename = "",
                    digest = "",
                    url = "",
                    yanked = None,
                ),
            ],
        ),
    ])

_tests.append(_test_uv_lock_vcs_entry_subdirectory)

def _test_uv_lock_rules_python_pkg_not_skipped(env):
    """Test that 'rules_python' package is not skipped from uv.lock."""
    got = parse_requirements(
        uv_lock = "uv_lock_rules_python_pkg",
    )
    env.expect.that_collection(got).contains_exactly([
        struct(
            name = "rules_python",
            index_url = "https://pypi.org/simple/rules-python",
            is_exposed = True,
            is_multiple_versions = False,
            srcs = [
                struct(
                    distribution = "rules_python",
                    extra_pip_args = [],
                    requirement_line = "rules_python==0.0.1",
                    target_platforms = ["linux_x86_64"],
                    filename = "rules_python-0.0.1-py3-none-any.whl",
                    digest = "sha256:deadbeef",
                    url = "https://files.pythonhosted.org/packages/rules_python-0.0.1-py3-none-any.whl",
                    yanked = None,
                ),
            ],
        ),
    ])

_tests.append(_test_uv_lock_rules_python_pkg_not_skipped)

def _test_uv_lock_no_consistency_check(env):
    """Test that uv.lock is used as the primary source when both uv.lock and requirements exist."""
    got = parse_requirements(
        requirements_by_platform = {
            "requirements_lock": ["linux_x86_64"],
        },
        uv_lock = "uv_lock_foo",
    )

    # The result comes from uv.lock (no extras since uv_lock_foo doesn't have provides-extras)
    env.expect.that_collection(got).contains_exactly([
        struct(
            name = "foo",
            index_url = "https://pypi.org/simple/foo",
            is_exposed = True,
            is_multiple_versions = False,
            srcs = [
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    requirement_line = "foo==0.0.1",
                    target_platforms = ["linux_x86_64"],
                    filename = "foo-0.0.1-py3-none-any.whl",
                    digest = "sha256:deadbeef",
                    url = "https://files.pythonhosted.org/packages/foo-0.0.1-py3-none-any.whl",
                    yanked = None,
                ),
            ],
        ),
    ])

_tests.append(_test_uv_lock_no_consistency_check)

def _test_uv_lock_multiple_packages(env):
    """Test that multiple packages from uv.lock are all returned."""
    got = parse_requirements(
        uv_lock = "uv_lock_foo_bar",
    )
    env.expect.that_collection(got).contains_exactly([
        struct(
            name = "bar",
            index_url = "https://pypi.org/simple/bar",
            is_exposed = True,
            is_multiple_versions = False,
            srcs = [
                struct(
                    distribution = "bar",
                    extra_pip_args = [],
                    requirement_line = "bar==0.0.1",
                    target_platforms = ["linux_x86_64"],
                    filename = "bar-0.0.1.tar.gz",
                    digest = "sha256:deadb00f",
                    url = "https://files.pythonhosted.org/packages/bar-0.0.1.tar.gz",
                    yanked = None,
                ),
            ],
        ),
        struct(
            name = "foo",
            index_url = "https://pypi.org/simple/foo",
            is_exposed = True,
            is_multiple_versions = False,
            srcs = [
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    requirement_line = "foo==0.0.1",
                    target_platforms = ["linux_x86_64"],
                    filename = "foo-0.0.1-py3-none-any.whl",
                    digest = "sha256:deadbeef",
                    url = "https://files.pythonhosted.org/packages/foo-0.0.1-py3-none-any.whl",
                    yanked = None,
                ),
            ],
        ),
    ])

_tests.append(_test_uv_lock_multiple_packages)

def _test_uv_lock_with_extra_pip_args(env):
    """Test that extra_pip_args are passed through with uv.lock."""
    got = parse_requirements(
        uv_lock = "uv_lock_foo",
        extra_pip_args = ["--index-url=example.org"],
    )
    env.expect.that_collection(got).contains_exactly([
        struct(
            name = "foo",
            index_url = "https://pypi.org/simple/foo",
            is_exposed = True,
            is_multiple_versions = False,
            srcs = [
                struct(
                    distribution = "foo",
                    extra_pip_args = ["--index-url=example.org"],
                    requirement_line = "foo==0.0.1",
                    target_platforms = ["linux_x86_64"],
                    filename = "foo-0.0.1-py3-none-any.whl",
                    digest = "sha256:deadbeef",
                    url = "https://files.pythonhosted.org/packages/foo-0.0.1-py3-none-any.whl",
                    yanked = None,
                ),
            ],
        ),
    ])

_tests.append(_test_uv_lock_with_extra_pip_args)

def _test_uv_lock_multi_os_with_requirements(env):
    """Test that uv.lock works with requirements_by_platform for multi-platform."""
    got = parse_requirements(
        requirements_by_platform = {
            "requirements_foo": ["linux_aarch64"],
            "requirements_lock": ["linux_x86_64", "windows_x86_64"],
        },
        uv_lock = "uv_lock_foo",
    )
    env.expect.that_collection(got).contains_exactly([
        struct(
            name = "foo",
            index_url = "https://pypi.org/simple/foo",
            is_exposed = True,
            is_multiple_versions = False,
            srcs = [
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    requirement_line = "foo==0.0.1",
                    target_platforms = ["linux_aarch64", "linux_x86_64", "windows_x86_64"],
                    filename = "foo-0.0.1-py3-none-any.whl",
                    digest = "sha256:deadbeef",
                    url = "https://files.pythonhosted.org/packages/foo-0.0.1-py3-none-any.whl",
                    yanked = None,
                ),
            ],
        ),
    ])

_tests.append(_test_uv_lock_multi_os_with_requirements)

def _test_uv_lock_extras_optional_deps(env):
    """Test that extras from optional-dependencies in uv.lock are included."""
    got = parse_requirements(
        uv_lock = "uv_lock_foo_optional_deps",
    )
    env.expect.that_collection(got).contains_exactly([
        struct(
            name = "foo",
            index_url = "https://pypi.org/simple/foo",
            is_exposed = True,
            is_multiple_versions = False,
            srcs = [
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    requirement_line = "foo[extra1,extra2]==0.0.1",
                    target_platforms = ["linux_x86_64"],
                    filename = "foo-0.0.1-py3-none-any.whl",
                    digest = "sha256:deadbeef",
                    url = "https://files.pythonhosted.org/packages/foo-0.0.1-py3-none-any.whl",
                    yanked = None,
                ),
            ],
        ),
    ])

_tests.append(_test_uv_lock_extras_optional_deps)

def _test_uv_lock_extras_dep_edge(env):
    """Test that dep extra edges in uv.lock add extras to the dependency."""
    got = parse_requirements(
        uv_lock = "uv_lock_foo_dep_extra",
    )
    env.expect.that_collection(got).contains_exactly([
        struct(
            name = "bar",
            index_url = "https://pypi.org/simple/bar",
            is_exposed = True,
            is_multiple_versions = False,
            srcs = [
                struct(
                    distribution = "bar",
                    extra_pip_args = [],
                    requirement_line = "bar[extra1]==0.0.2",
                    target_platforms = ["linux_x86_64"],
                    filename = "bar-0.0.2-py3-none-any.whl",
                    digest = "sha256:deadbeef",
                    url = "https://files.pythonhosted.org/packages/bar-0.0.2-py3-none-any.whl",
                    yanked = None,
                ),
            ],
        ),
        struct(
            name = "foo",
            index_url = "https://pypi.org/simple/foo",
            is_exposed = True,
            is_multiple_versions = False,
            srcs = [
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    requirement_line = "foo==0.0.1",
                    target_platforms = ["linux_x86_64"],
                    filename = "foo-0.0.1-py3-none-any.whl",
                    digest = "sha256:baadbeef",
                    url = "https://files.pythonhosted.org/packages/foo-0.0.1-py3-none-any.whl",
                    yanked = None,
                ),
            ],
        ),
    ])

_tests.append(_test_uv_lock_extras_dep_edge)

def _test_uv_lock_wheel_dedup_single_version(env):
    """Test that overlapping wheels for a single version are deduplicated to one per platform."""
    got = parse_requirements(
        uv_lock = "uv_lock_foo_multi_wheel_dedup",
        platforms = {
            "cp39_linux_x86_64": struct(
                env = pep508_env(python_version = "3.9.0", os = "linux", arch = "x86_64"),
                whl_abi_tags = ["none", "abi3", "cp39"],
                whl_platform_tags = ["any", "linux_x86_64", "manylinux_*_x86_64"],
            ),
        },
    )
    env.expect.that_collection(got).contains_exactly([
        struct(
            name = "foo",
            index_url = "https://pypi.org/simple/foo",
            is_exposed = True,
            is_multiple_versions = False,
            srcs = [
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    requirement_line = "foo==0.0.1",
                    target_platforms = ["cp39_linux_x86_64"],
                    filename = "foo-0.0.1-cp39-cp39-manylinux_2_17_x86_64.whl",
                    digest = "sha256:aaa",
                    url = "https://files.pythonhosted.org/packages/foo-0.0.1-cp39-cp39-manylinux_2_17_x86_64.whl",
                    yanked = None,
                ),
            ],
        ),
    ])

_tests.append(_test_uv_lock_wheel_dedup_single_version)

def _test_uv_lock_wheel_dedup_resolution_markers(env):
    """Test that resolution-markers filtering and wheel dedup work together.

    Two versions of foo with resolution-markers for different platforms.
    Each version has a platform-specific wheel and a generic py3-none-any wheel.
    The dedup should pick the platform-specific wheel for each platform and
    the resolution-markers should split versions across platforms.
    """
    got = parse_requirements(
        uv_lock = "uv_lock_foo_resolution_markers_dedup",
        platforms = {
            "cp39_linux_x86_64": struct(
                env = pep508_env(python_version = "3.9.0", os = "linux", arch = "x86_64"),
                whl_abi_tags = ["none", "abi3", "cp39"],
                whl_platform_tags = ["any", "linux_x86_64", "manylinux_*_x86_64"],
            ),
            "cp39_osx_aarch64": struct(
                env = pep508_env(python_version = "3.9.0", os = "osx", arch = "aarch64"),
                whl_abi_tags = ["none", "abi3", "cp39"],
                whl_platform_tags = ["any", "macosx_*_arm64"],
            ),
        },
    )
    env.expect.that_collection(got).contains_exactly([
        struct(
            name = "foo",
            index_url = "https://pypi.org/simple/foo",
            is_exposed = True,
            is_multiple_versions = True,
            srcs = [
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    requirement_line = "foo==0.0.1",
                    target_platforms = ["cp39_linux_x86_64"],
                    filename = "foo-0.0.1-cp39-cp39-manylinux_2_17_x86_64.whl",
                    digest = "sha256:aaa",
                    url = "https://files.pythonhosted.org/packages/foo-0.0.1-cp39-cp39-manylinux_2_17_x86_64.whl",
                    yanked = None,
                ),
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    requirement_line = "foo==0.0.2",
                    target_platforms = ["cp39_osx_aarch64"],
                    filename = "foo-0.0.2-cp39-cp39-macosx_11_0_arm64.whl",
                    digest = "sha256:ccc",
                    url = "https://files.pythonhosted.org/packages/foo-0.0.2-cp39-cp39-macosx_11_0_arm64.whl",
                    yanked = None,
                ),
            ],
        ),
    ])

_tests.append(_test_uv_lock_wheel_dedup_resolution_markers)

def _test_uv_lock_requires_dist_extras(env):
    """Test that extras from metadata.requires-dist appear in requirement_line."""
    got = parse_requirements(
        uv_lock = "uv_lock_foo_requires_dist_extras",
    )
    env.expect.that_collection(got).contains_exactly([
        struct(
            name = "foo",
            index_url = "https://pypi.org/simple/foo",
            is_exposed = True,
            is_multiple_versions = False,
            srcs = [
                struct(
                    distribution = "foo",
                    extra_pip_args = [],
                    requirement_line = "foo[all]==0.0.1",
                    target_platforms = ["linux_x86_64"],
                    filename = "foo-0.0.1-py3-none-any.whl",
                    digest = "sha256:deadbeef",
                    url = "https://files.pythonhosted.org/packages/foo-0.0.1-py3-none-any.whl",
                    yanked = None,
                ),
            ],
        ),
        struct(
            name = "root_pkg",
            index_url = "",
            is_exposed = False,
            is_multiple_versions = False,
            srcs = [],
        ),
    ])

_tests.append(_test_uv_lock_requires_dist_extras)

def _uv_graph_package(name, version = "0.0.1", **kwargs):
    return dict({
        "name": name,
        "source": {"registry": "https://pypi.org/simple"},
        "version": version,
        "wheels": [{"url": "https://example.org/{}-{}-py3-none-any.whl".format(name, version)}],
    }, **kwargs)

def _uv_platform(os, arch, whl_platform_tags, python_version = "3.11.0"):
    major, minor = python_version.split(".")[:2]
    return struct(
        env = pep508_env(python_version = python_version, os = os, arch = arch),
        whl_abi_tags = ["none", "abi3", "cp{}{}".format(major, minor)],
        whl_platform_tags = ["any"] + whl_platform_tags,
    )

_UV_GRAPH_PLATFORMS = {
    "linux_x86_64": _uv_platform("linux", "x86_64", ["manylinux_*_x86_64"]),
    "osx_aarch64": _uv_platform("osx", "aarch64", ["macosx_*_arm64"]),
}

def _parse_uv_graph(packages, platforms = _UV_GRAPH_PLATFORMS):
    return {pkg.name: pkg for pkg in parse_requirements(
        ctx = struct(read = lambda _: json.encode({"package": packages})),
        uv_lock = "uv.lock",
        platforms = platforms,
    )}

def _src_by_platform(pkg):
    return {
        p: src
        for src in pkg.srcs
        for p in src.target_platforms
    }

def _test_uv_lock_dependency_markers(env):
    for wheels in [
        [{"url": "https://example.org/uvloop-0.0.1-cp311-cp311-manylinux_2_17_x86_64.whl"}],
        [{"url": "https://example.org/uvloop-0.0.1-py3-none-any.whl"}],
    ]:
        got = _parse_uv_graph([
            _uv_graph_package("root", source = {"virtual": "."}, dependencies = [
                {"marker": "sys_platform == 'linux'", "name": "uvloop"},
            ]),
            _uv_graph_package("uvloop", wheels = wheels, sdist = {"url": "https://example.org/uvloop-0.0.1.tar.gz"}),
        ])
        env.expect.that_bool(got["uvloop"].is_exposed).equals(False)
        env.expect.that_collection(got["uvloop"].srcs).has_size(1)
        env.expect.that_collection(got["uvloop"].srcs[0].target_platforms).contains_exactly(["linux_x86_64"])

_tests.append(_test_uv_lock_dependency_markers)

def _test_uv_lock_transitive_markers(env):
    got = _parse_uv_graph([
        _uv_graph_package("root", source = {"editable": "."}, dependencies = [
            {"marker": "sys_platform == 'linux'", "name": "parent"},
        ]),
        _uv_graph_package("parent", dependencies = [{"name": "child"}]),
        _uv_graph_package("child"),
        _uv_graph_package("unreachable"),
    ])
    for name in ["parent", "child"]:
        env.expect.that_collection(got[name].srcs[0].target_platforms).contains_exactly(["linux_x86_64"])
    env.expect.that_bool(got["unreachable"].is_exposed).equals(False)
    env.expect.that_collection(got["unreachable"].srcs).has_size(0)

_tests.append(_test_uv_lock_transitive_markers)

def _test_uv_lock_all_extras(env):
    got = _parse_uv_graph([
        _uv_graph_package("root", source = {"virtual": "."}, dependencies = [
            {"name": "parent"},
            {"extra": ["fast"], "marker": "sys_platform == 'linux'", "name": "parent"},
        ]),
        _uv_graph_package("parent", **{"optional-dependencies": {
            "fast": [{"extra": ["nested"], "name": "child"}],
            "unused": [{"name": "optional"}],
        }}),
        _uv_graph_package("child", **{"optional-dependencies": {
            "nested": [
                {"name": "leaf"},
                {"marker": "sys_platform == 'linux'", "name": "linux_only"},
            ],
        }}),
        _uv_graph_package("leaf"),
        _uv_graph_package("optional"),
        _uv_graph_package("linux_only"),
    ])

    # uv_lock_extras_map enables all extras, even when the edge requesting an
    # extra is limited to one platform. Optional edges still honor markers.
    for name in ["parent", "child", "leaf", "optional"]:
        env.expect.that_bool(got[name].is_exposed).equals(True)
        env.expect.that_collection(got[name].srcs[0].target_platforms).contains_exactly(["linux_x86_64", "osx_aarch64"])
    env.expect.that_bool(got["linux_only"].is_exposed).equals(False)
    env.expect.that_collection(got["linux_only"].srcs[0].target_platforms).contains_exactly(["linux_x86_64"])

_tests.append(_test_uv_lock_all_extras)

def _test_uv_lock_root_dev_dependencies(env):
    for source in [{"virtual": "."}, {"editable": "workspace"}]:
        got = _parse_uv_graph([
            _uv_graph_package("root", source = source, **{"dev-dependencies": {
                "dev": [{"name": "pytest"}],
                "lint": [{"marker": "sys_platform == 'linux'", "name": "linter"}],
            }}),
            _uv_graph_package("pytest", dependencies = [{"name": "child"}]),
            _uv_graph_package("child"),
            _uv_graph_package("linter"),
            _uv_graph_package("unreachable"),
        ])
        for name in ["pytest", "child"]:
            env.expect.that_collection(got[name].srcs).has_size(1)
            env.expect.that_collection(got[name].srcs[0].target_platforms).contains_exactly(["linux_x86_64", "osx_aarch64"])
        env.expect.that_collection(got["linter"].srcs[0].target_platforms).contains_exactly(["linux_x86_64"])
        env.expect.that_bool(got["unreachable"].is_exposed).equals(False)

_tests.append(_test_uv_lock_root_dev_dependencies)

def _test_uv_lock_root_optional_dependencies(env):
    got = _parse_uv_graph([
        _uv_graph_package("root", source = {"virtual": "."}, **{"optional-dependencies": {
            "fast": [{"marker": "sys_platform == 'linux'", "name": "child"}],
        }}),
        _uv_graph_package("child"),
    ])
    env.expect.that_collection(got["child"].srcs[0].target_platforms).contains_exactly(["linux_x86_64"])

_tests.append(_test_uv_lock_root_optional_dependencies)

def _test_uv_lock_multiple_roots_cycles_and_diamonds(env):
    # Shared nodes must be marked visited when queued: duplicate entries can
    # otherwise exhaust a traversal bounded by the number of graph nodes.
    got = _parse_uv_graph([
        _uv_graph_package("root", source = {"virtual": "."}, dependencies = [
            {"marker": "sys_platform == 'linux'", "name": "left"},
            {"marker": "sys_platform == 'linux'", "name": "right"},
        ]),
        _uv_graph_package("workspace", source = {"editable": "workspace"}, dependencies = [
            {"marker": "sys_platform == 'darwin'", "name": "leaf"},
        ]),
        _uv_graph_package("left", dependencies = [{"name": "shared"}]),
        _uv_graph_package("right", dependencies = [{"name": "shared"}]),
        _uv_graph_package("shared", dependencies = [{"name": "left"}, {"name": "leaf"}]),
        _uv_graph_package("leaf", dependencies = [{"name": "tail"}]),
        _uv_graph_package("tail"),
    ])
    for name in ["left", "right", "shared"]:
        env.expect.that_collection(got[name].srcs[0].target_platforms).contains_exactly(["linux_x86_64"])
    for name in ["leaf", "tail"]:
        env.expect.that_collection(got[name].srcs[0].target_platforms).contains_exactly(["linux_x86_64", "osx_aarch64"])

_tests.append(_test_uv_lock_multiple_roots_cycles_and_diamonds)

def _test_uv_lock_duplicate_dependency_edges(env):
    got = _parse_uv_graph([
        _uv_graph_package("root", source = {"virtual": "."}, dependencies = [
            {"marker": "sys_platform == 'linux'", "name": "tail"},
            {"marker": "sys_platform == 'linux'", "name": "parent"},
        ]),
        _uv_graph_package("parent", dependencies = [{"name": "child"}] * 10),
        _uv_graph_package("child"),
        _uv_graph_package("tail", dependencies = [{"name": "leaf"}]),
        _uv_graph_package("leaf"),
    ])
    for name in ["parent", "child", "tail", "leaf"]:
        env.expect.that_collection(got[name].srcs[0].target_platforms).contains_exactly(["linux_x86_64"])

_tests.append(_test_uv_lock_duplicate_dependency_edges)

def _test_uv_lock_dependency_identity(env):
    got = _parse_uv_graph([
        _uv_graph_package("root", source = {"virtual": "."}, dependencies = [
            {"name": "fork", "source": {"registry": "https://pypi.org/simple"}, "version": "0.0.1"},
            {"name": "scoped", "source": {"registry": "https://pypi.org/simple"}},
        ]),
        _uv_graph_package("fork", **{"resolution-markers": ["sys_platform == 'linux'"]}),
        _uv_graph_package("fork", version = "0.0.2", dependencies = [{"name": "unreachable"}]),
        _uv_graph_package("scoped"),
        _uv_graph_package("scoped", source = {"registry": "https://other.example/simple"}, dependencies = [{"name": "unreachable"}]),
        _uv_graph_package("unreachable"),
    ])
    env.expect.that_collection(got["fork"].srcs).has_size(1)
    env.expect.that_collection(got["fork"].srcs[0].target_platforms).contains_exactly(["linux_x86_64"])
    env.expect.that_collection(got["scoped"].srcs).has_size(1)
    env.expect.that_bool(got["unreachable"].is_exposed).equals(False)

_tests.append(_test_uv_lock_dependency_identity)

def _test_uv_lock_partial_extra_markers(env):
    got = _parse_uv_graph([
        _uv_graph_package("root", source = {"virtual": "."}, dependencies = [
            {"marker": "sys_platform == 'linux' and extra == 'fast'", "name": "child"},
            {"marker": "sys_platform == 'linux' or extra == 'fast'", "name": "union"},
        ]),
        _uv_graph_package("child", **{"resolution-markers": ["extra == 'fast'"]}),
        _uv_graph_package("union", **{"resolution-markers": ["sys_platform == 'linux'", "extra == 'fast'"]}),
    ])
    env.expect.that_collection(got["child"].srcs[0].target_platforms).contains_exactly(["linux_x86_64"])
    env.expect.that_collection(got["union"].srcs[0].target_platforms).contains_exactly(["linux_x86_64", "osx_aarch64"])

_tests.append(_test_uv_lock_partial_extra_markers)

def _test_uv_lock_same_version_split_records(env):
    """One version split into per-platform records by `tool.uv.environments`."""

    def _whl(platform_tag):
        return {"url": "https://example.org/markupsafe-3.0.3-cp311-cp311-{}.whl".format(platform_tag)}

    got = _parse_uv_graph(
        [
            _uv_graph_package("root", source = {"virtual": "."}, dependencies = [{"name": "markupsafe"}]),
            _uv_graph_package(
                "markupsafe",
                version = "3.0.3",
                wheels = [_whl("win_amd64")],
                **{"resolution-markers": ["sys_platform == 'win32'"]}
            ),
            _uv_graph_package(
                "markupsafe",
                version = "3.0.3",
                wheels = [_whl("macosx_10_9_x86_64"), _whl("macosx_11_0_arm64")],
                **{"resolution-markers": ["sys_platform == 'darwin'"]}
            ),
            _uv_graph_package(
                "markupsafe",
                version = "3.0.3",
                wheels = [_whl("manylinux_2_17_aarch64"), _whl("manylinux_2_17_x86_64")],
                **{"resolution-markers": ["sys_platform != 'darwin' and sys_platform != 'win32'"]}
            ),
        ],
        platforms = _UV_GRAPH_PLATFORMS | {
            "windows_x86_64": _uv_platform("windows", "x86_64", ["win_amd64"]),
        },
    )
    markupsafe = got["markupsafe"]
    env.expect.that_bool(markupsafe.is_exposed).equals(True)
    env.expect.that_bool(markupsafe.is_multiple_versions).equals(False)
    env.expect.that_dict({
        p: src.filename
        for p, src in _src_by_platform(markupsafe).items()
    }).contains_exactly({
        "linux_x86_64": "markupsafe-3.0.3-cp311-cp311-manylinux_2_17_x86_64.whl",
        "osx_aarch64": "markupsafe-3.0.3-cp311-cp311-macosx_11_0_arm64.whl",
        "windows_x86_64": "markupsafe-3.0.3-cp311-cp311-win_amd64.whl",
    })
    for src in markupsafe.srcs:
        env.expect.that_str(src.requirement_line).equals("markupsafe==3.0.3")

_tests.append(_test_uv_lock_same_version_split_records)

def _test_uv_lock_conflicting_dependency_groups(env):
    """Conflicting dev groups pin different versions of the same package.

    The lock graph keeps both versions and the dependencies of either
    reachable on every platform. Choosing one group is left to
    `pip.configure`, so only reachability is checked here.
    """
    registry = {"registry": "https://pypi.org/simple"}
    got = _parse_uv_graph([
        _uv_graph_package("root", source = {"virtual": "."}, **{"dev-dependencies": {
            "ambig-a": [{"name": "packaging", "source": registry, "version": "24.0"}],
            "ambig-b": [{"name": "packaging", "source": registry, "version": "21.3"}],
        }}),
        _uv_graph_package("packaging", version = "21.3", dependencies = [{"name": "pyparsing"}]),
        _uv_graph_package("packaging", version = "24.0"),
        _uv_graph_package("pyparsing", version = "3.3.2"),
    ])
    packaging = got["packaging"]
    env.expect.that_bool(packaging.is_multiple_versions).equals(True)
    env.expect.that_collection([
        (src.requirement_line, src.target_platforms)
        for src in packaging.srcs
    ]).contains_exactly([
        ("packaging==21.3", ["linux_x86_64", "osx_aarch64"]),
        ("packaging==24.0", ["linux_x86_64", "osx_aarch64"]),
    ])
    env.expect.that_collection(got["pyparsing"].srcs[0].target_platforms).contains_exactly(["linux_x86_64", "osx_aarch64"])

_tests.append(_test_uv_lock_conflicting_dependency_groups)

def _test_uv_lock_hashless_wheel(env):
    """uv omits `hash` for some wheels, e.g. those from `find-links` registries."""
    got = _parse_uv_graph([
        _uv_graph_package("root", source = {"virtual": "."}, dependencies = [{"name": "colorama"}]),
        _uv_graph_package("colorama", version = "0.4.6", wheels = [
            {"url": "https://example.org/colorama-0.4.6-py2.py3-none-any.whl"},
        ]),
    ])
    colorama = got["colorama"]
    env.expect.that_bool(colorama.is_exposed).equals(True)
    env.expect.that_collection(colorama.srcs).has_size(1)
    env.expect.that_str(colorama.srcs[0].filename).equals("colorama-0.4.6-py2.py3-none-any.whl")
    env.expect.that_str(colorama.srcs[0].digest).equals("")

_tests.append(_test_uv_lock_hashless_wheel)

def _test_uv_lock_platform_specific_wheels_without_sdist(env):
    """A package with only Windows wheels and no sdist resolves on Windows only."""
    got = _parse_uv_graph(
        [
            _uv_graph_package("root", source = {"virtual": "."}, dependencies = [{"name": "pywin32"}]),
            _uv_graph_package("pywin32", version = "311", wheels = [
                {"url": "https://example.org/pywin32-311-cp311-cp311-{}.whl".format(p)}
                for p in ["win32", "win_amd64", "win_arm64"]
            ]),
        ],
        platforms = _UV_GRAPH_PLATFORMS | {
            "windows_x86_64": _uv_platform("windows", "x86_64", ["win_amd64"]),
        },
    )
    pywin32 = got["pywin32"]
    env.expect.that_bool(pywin32.is_exposed).equals(False)
    env.expect.that_dict({
        p: src.filename
        for p, src in _src_by_platform(pywin32).items()
    }).contains_exactly({
        "windows_x86_64": "pywin32-311-cp311-cp311-win_amd64.whl",
    })

_tests.append(_test_uv_lock_platform_specific_wheels_without_sdist)

def _test_uv_lock_local_and_epoch_versions(env):
    """PEP 440 local (`+`) and epoch (`!`) segments are kept verbatim."""
    got = _parse_uv_graph([
        _uv_graph_package("root", source = {"virtual": "."}, dependencies = [
            {"name": "jaxlib"},
            {"name": "metomi-isodatetime"},
        ]),
        _uv_graph_package("jaxlib", version = "0.4.25+cuda11.cudnn86", wheels = [
            {"url": "https://example.org/jaxlib-0.4.25+cuda11.cudnn86-cp311-cp311-manylinux2014_x86_64.whl"},
        ]),
        _uv_graph_package(
            "metomi-isodatetime",
            version = "1!3.1.0",
            sdist = {"url": "https://example.org/metomi-isodatetime-1!3.1.0.tar.gz"},
            wheels = [{"url": "https://example.org/metomi_isodatetime-1!3.1.0-py3-none-any.whl"}],
        ),
    ])
    env.expect.that_collection([
        (src.requirement_line, src.filename, src.target_platforms)
        for src in got["jaxlib"].srcs
    ]).contains_exactly([
        ("jaxlib==0.4.25+cuda11.cudnn86", "jaxlib-0.4.25+cuda11.cudnn86-cp311-cp311-manylinux2014_x86_64.whl", ["linux_x86_64"]),
    ])
    env.expect.that_collection([
        (src.requirement_line, src.filename, src.target_platforms)
        for src in got["metomi_isodatetime"].srcs
    ]).contains_exactly([
        ("metomi-isodatetime==1!3.1.0", "metomi_isodatetime-1!3.1.0-py3-none-any.whl", ["linux_x86_64", "osx_aarch64"]),
    ])

_tests.append(_test_uv_lock_local_and_epoch_versions)

def _test_uv_lock_root_extra_enabled_by_dev_group(env):
    """A lock edge from a dev group to its own project's extra keeps `extra == ...` deps.

    Selecting the group itself is left to `pip.configure`, so only the lock
    graph reachability is checked here.
    """
    got = _parse_uv_graph([
        _uv_graph_package(
            "extra-marker",
            source = {"virtual": "."},
            **{
                "dev-dependencies": {"ci": [{"extra": ["build"], "name": "extra-marker"}]},
                "optional-dependencies": {"build": [{"marker": "extra == 'build'", "name": "colorama"}]},
            }
        ),
        _uv_graph_package("colorama", version = "0.4.6"),
    ])
    env.expect.that_collection(got["colorama"].srcs[0].target_platforms).contains_exactly(["linux_x86_64", "osx_aarch64"])

_tests.append(_test_uv_lock_root_extra_enabled_by_dev_group)

def _test_uv_lock_bare_linux_platform_wheels(env):
    """Wheels with bare `linux_<arch>` platform tags are selected when compatible."""
    got = _parse_uv_graph(
        [
            _uv_graph_package("root", source = {"virtual": "."}, dependencies = [{"name": "grpcio"}]),
            _uv_graph_package(
                "grpcio",
                version = "1.80.0",
                sdist = {"url": "https://example.org/grpcio-1.80.0.tar.gz"},
                wheels = [
                    {"url": "https://example.org/grpcio-1.80.0-cp311-cp311-linux_armv7l.whl"},
                    {"url": "https://example.org/grpcio-1.80.0-cp311-cp311-manylinux2014_x86_64.manylinux_2_17_x86_64.whl"},
                ],
            ),
        ],
        platforms = {
            "linux_armv7": _uv_platform("linux", "armv7", ["linux_armv7l"]),
            "linux_x86_64": _UV_GRAPH_PLATFORMS["linux_x86_64"],
        },
    )
    env.expect.that_dict({
        p: src.filename
        for p, src in _src_by_platform(got["grpcio"]).items()
    }).contains_exactly({
        "linux_armv7": "grpcio-1.80.0-cp311-cp311-linux_armv7l.whl",
        "linux_x86_64": "grpcio-1.80.0-cp311-cp311-manylinux2014_x86_64.manylinux_2_17_x86_64.whl",
    })

_tests.append(_test_uv_lock_bare_linux_platform_wheels)

def _test_uv_lock_abi3_prefers_newest_cp_version(env):
    """The most specific compatible abi3 wheel wins on a newer interpreter."""
    got = _parse_uv_graph(
        [
            _uv_graph_package("root", source = {"virtual": "."}, dependencies = [{"name": "cryptography"}]),
            _uv_graph_package(
                "cryptography",
                version = "46.0.5",
                sdist = {"url": "https://example.org/cryptography-46.0.5.tar.gz"},
                wheels = [
                    {"url": "https://example.org/cryptography-46.0.5-cp38-abi3-manylinux_2_34_x86_64.whl"},
                    {"url": "https://example.org/cryptography-46.0.5-cp311-abi3-manylinux_2_34_x86_64.whl"},
                ],
            ),
        ],
        platforms = {
            "cp312_linux_x86_64": _uv_platform("linux", "x86_64", ["manylinux_*_x86_64"], python_version = "3.12.0"),
        },
    )
    env.expect.that_collection([
        src.filename
        for src in got["cryptography"].srcs
    ]).contains_exactly([
        "cryptography-46.0.5-cp311-abi3-manylinux_2_34_x86_64.whl",
    ])

_tests.append(_test_uv_lock_abi3_prefers_newest_cp_version)

def parse_requirements_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
