"""Tests for the wheel selection of the WORKSPACE coverage tool."""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private/coverage:coverage_python_versions.bzl", "COVERAGE_PYTHON_VERSIONS")  # buildifier: disable=bzl-visibility
load("//python/private/coverage:coverage_wheels.bzl", "COVERAGE_VERSIONS", "COVERAGE_WHEELS")  # buildifier: disable=bzl-visibility
load("//python/private/coverage:coverage_workspace.bzl", "coverage_tool", "select_wheels")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:default_platforms.bzl", "default_platforms")  # buildifier: disable=bzl-visibility

_tests = []

_URL = "https://files.pythonhosted.org/packages/"

def _wheel(filename, sha256):
    return {"filename": filename, "sha256": sha256, "url": _URL + filename}

def _select_locked_wheels():
    """Select the wheels from the checked-in table for the default platforms.

    Returns:
        {type}`dict[str, dict[str, str]]` the filename of the selected wheel
        for each `X.Y` Python version and platform name.
    """
    got = select_wheels(
        versions = COVERAGE_VERSIONS,
        wheels = COVERAGE_WHEELS,
        platforms = default_platforms(),
    )
    filenames = {}
    for python_version, by_platform in got.tools.items():
        filenames[python_version] = {
            platform: got.wheels[repo].filename
            for platform, repo in by_platform.items()
        }
    return filenames

def _version_key(version):
    return [int(part) for part in version.split(".")]

def _test_select_platform_specific_wheels(env):
    got = select_wheels(
        versions = {"3.13": "7.0"},
        wheels = {
            "7.0": [
                _wheel("coverage-7.0-cp313-cp313-macosx_11_0_arm64.whl", "deadb002"),
                _wheel("coverage-7.0-cp313-cp313-manylinux_2_17_x86_64.whl", "deadb001"),
                _wheel("coverage-7.0-py3-none-any.whl", "deadb003"),
            ],
        },
        platforms = {
            name: default_platforms()[name]
            for name in [
                "linux_riscv64",
                "linux_x86_64",
                "linux_x86_64_musl",
                "osx_aarch64",
            ]
        },
    )

    # Each platform selects its own wheel and the platforms without a
    # platform specific wheel use the `none-any` wheel.
    env.expect.that_dict(got.tools).contains_exactly({
        "3.13": {
            "linux_riscv64": "coverage_py3_none_any_deadb003",
            "linux_x86_64": "coverage_cp313_cp313_manylinux_2_17_x86_64_deadb001",
            "linux_x86_64_musl": "coverage_py3_none_any_deadb003",
            "osx_aarch64": "coverage_cp313_cp313_macosx_11_0_arm64_deadb002",
        },
    })

    # The platforms that are not known use the `none-any` wheel.
    env.expect.that_dict(got.default_tools).contains_exactly({
        "3.13": "coverage_py3_none_any_deadb003",
    })
    env.expect.that_collection(got.wheels.keys()).contains_exactly([
        "coverage_cp313_cp313_macosx_11_0_arm64_deadb002",
        "coverage_cp313_cp313_manylinux_2_17_x86_64_deadb001",
        "coverage_py3_none_any_deadb003",
    ])
    whl = got.wheels["coverage_cp313_cp313_manylinux_2_17_x86_64_deadb001"]
    env.expect.that_str(whl.filename).equals("coverage-7.0-cp313-cp313-manylinux_2_17_x86_64.whl")
    env.expect.that_str(whl.sha256).equals("deadb001")
    env.expect.that_str(whl.url).equals(_URL + "coverage-7.0-cp313-cp313-manylinux_2_17_x86_64.whl")

_tests.append(_test_select_platform_specific_wheels)

def _test_select_per_python_version(env):
    got = select_wheels(
        versions = {"3.13": "8.0", "3.9": "7.0"},
        wheels = {
            "7.0": [_wheel("coverage-7.0-py3-none-any.whl", "deadb001")],
            "8.0": [_wheel("coverage-8.0-py3-none-any.whl", "deadb002")],
        },
        platforms = {"linux_x86_64": default_platforms()["linux_x86_64"]},
    )

    # Newer coverage versions drop the support for older Python versions.
    env.expect.that_dict(got.tools).contains_exactly({
        "3.13": {"linux_x86_64": "coverage_py3_none_any_deadb002"},
        "3.9": {"linux_x86_64": "coverage_py3_none_any_deadb001"},
    })

_tests.append(_test_select_per_python_version)

def _test_select_skips_windows(env):
    got = select_wheels(
        versions = {"3.13": "7.0"},
        wheels = {
            "7.0": [
                _wheel("coverage-7.0-cp313-cp313-win_amd64.whl", "deadb001"),
                _wheel("coverage-7.0-py3-none-any.whl", "deadb002"),
            ],
        },
        platforms = {"windows_x86_64": default_platforms()["windows_x86_64"]},
    )

    env.expect.that_dict(got.tools).contains_exactly({})
    env.expect.that_dict(got.default_tools).contains_exactly({
        "3.13": "coverage_py3_none_any_deadb002",
    })
    env.expect.that_collection(got.wheels.keys()).contains_exactly([
        "coverage_py3_none_any_deadb002",
    ])

_tests.append(_test_select_skips_windows)

def _test_select_without_a_pure_wheel(env):
    got = select_wheels(
        versions = {"3.12": "7.0", "3.13": "7.0"},
        wheels = {
            "7.0": [
                _wheel("coverage-7.0-cp313-cp313-manylinux_2_17_x86_64.whl", "deadb001"),
            ],
        },
        platforms = {
            name: default_platforms()[name]
            for name in ["linux_x86_64", "osx_aarch64"]
        },
    )

    # There is no default tool and the Python versions without any usable
    # wheels have no tools at all, so that no coverage tool is set for them.
    env.expect.that_dict(got.tools).contains_exactly({
        "3.13": {
            "linux_x86_64": "coverage_cp313_cp313_manylinux_2_17_x86_64_deadb001",
        },
    })
    env.expect.that_dict(got.default_tools).contains_exactly({})

_tests.append(_test_select_without_a_pure_wheel)

def _test_locked_default_tools(env):
    got = select_wheels(
        versions = COVERAGE_VERSIONS,
        wheels = COVERAGE_WHEELS,
        platforms = default_platforms(),
    )

    # The toolchains of the platforms that are not in the default platforms
    # use the pure Python wheel.
    env.expect.that_collection(got.default_tools.keys()).contains_exactly(
        COVERAGE_PYTHON_VERSIONS,
    )
    for python_version, repo in got.default_tools.items():
        env.expect.where(
            python_version = python_version,
        ).that_str(got.wheels[repo].filename).equals(
            "coverage-{}-py3-none-any.whl".format(
                COVERAGE_VERSIONS[python_version],
            ),
        )

_tests.append(_test_locked_default_tools)

def _test_locked_wheels_are_usable(env):
    # Only the wheels that can be selected are in the table.
    for coverage_version, whls in COVERAGE_WHEELS.items():
        python_tags = {"py3": None}
        for python_version, version in COVERAGE_VERSIONS.items():
            if version == coverage_version:
                python_tags["cp" + python_version.replace(".", "")] = None

        for whl in whls:
            prefix = "-{}-".format(coverage_version)
            _, _, tail = whl["filename"].partition(prefix)
            python_tag, _, tail = tail.partition("-")
            _, _, platform_tag = tail.partition("-")
            expect = env.expect.where(filename = whl["filename"])
            expect.that_str(python_tag).is_in(python_tags.keys())
            expect.that_bool(platform_tag.startswith("win")).equals(False)

_tests.append(_test_locked_wheels_are_usable)

def _test_locked_versions(env):
    env.expect.that_collection(COVERAGE_VERSIONS.keys()).contains_exactly(
        COVERAGE_PYTHON_VERSIONS,
    )

    # The last coverage version that supports Python 3.9.
    env.expect.that_str(COVERAGE_VERSIONS["3.9"]).equals("7.10.7")

    # The newest Python version uses the newest coverage version.
    newest_python = sorted(COVERAGE_PYTHON_VERSIONS, key = _version_key)[-1]
    newest_coverage = sorted(COVERAGE_WHEELS, key = _version_key)[-1]
    env.expect.that_str(COVERAGE_VERSIONS[newest_python]).equals(
        newest_coverage,
    )

_tests.append(_test_locked_versions)

def _test_locked_wheels_for_all_platforms(env):
    got = _select_locked_wheels()

    want_platforms = [
        name
        for name in default_platforms()
        if not name.startswith("windows_")
    ]
    env.expect.that_collection(got.keys()).contains_exactly(
        COVERAGE_PYTHON_VERSIONS,
    )
    for python_version, by_platform in got.items():
        env.expect.where(
            python_version = python_version,
        ).that_collection(by_platform.keys()).contains_exactly(want_platforms)

        prefix = "coverage-{}-".format(COVERAGE_VERSIONS[python_version])
        for platform, filename in by_platform.items():
            env.expect.where(
                python_version = python_version,
                platform = platform,
            ).that_str(filename).contains(prefix)

_tests.append(_test_locked_wheels_for_all_platforms)

def _test_locked_platform_wheels(env):
    got = _select_locked_wheels()

    for python_version, platform, want in [
        ("3.9", "linux_x86_64", "-cp39-cp39-manylinux"),
        ("3.10", "linux_aarch64", "-cp310-cp310-manylinux"),
        ("3.12", "osx_x86_64", "-cp312-cp312-macosx_"),
        ("3.13", "osx_aarch64", "-cp313-cp313-macosx_"),
        ("3.13", "linux_x86_64_musl", "-cp313-cp313-musllinux_"),
        ("3.15", "linux_x86_64", "-cp315-cp315-manylinux"),
    ]:
        env.expect.where(
            python_version = python_version,
            platform = platform,
        ).that_str(got[python_version][platform]).contains(want)

_tests.append(_test_locked_platform_wheels)

def _test_locked_freethreaded_wheels(env):
    got = _select_locked_wheels()

    for python_version, platform, want in [
        ("3.14", "osx_aarch64_freethreaded", "-cp314-cp314t-macosx_"),
        ("3.14", "linux_x86_64_freethreaded", "-cp314-cp314t-manylinux"),
        ("3.14", "linux_x86_64_musl_freethreaded", "-cp314-cp314t-musllinux_"),
        ("3.15", "linux_aarch64_freethreaded", "-cp315-cp315t-manylinux"),
    ]:
        env.expect.where(
            python_version = python_version,
            platform = platform,
        ).that_str(got[python_version][platform]).contains(want)

_tests.append(_test_locked_freethreaded_wheels)

def _test_locked_fallback_wheels(env):
    got = _select_locked_wheels()

    for python_version, platform in [
        # There are no freethreaded wheels for this version
        ("3.12", "linux_x86_64_freethreaded"),
        # Platforms without platform specific wheels
        ("3.13", "linux_armv7"),
        ("3.13", "linux_s390x"),
    ]:
        env.expect.where(
            python_version = python_version,
            platform = platform,
        ).that_str(got[python_version][platform]).contains("-py3-none-any.whl")

_tests.append(_test_locked_fallback_wheels)

def _test_coverage_tool_for_unknown_python_version(env):
    # The versions without a locked `coverage` version get no coverage tool
    # instead of failing.
    env.expect.that_bool(coverage_tool("3.8.20") == None).equals(True)

_tests.append(_test_coverage_tool_for_unknown_python_version)

def coverage_workspace_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
