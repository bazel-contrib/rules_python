"""Tests for the lock model."""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private:repo_utils.bzl", "repo_utils")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:lock_model.bzl", "lock_dist", "lock_entry", "lock_requirements")  # buildifier: disable=bzl-visibility
load("//tests/support/mocks:mocks.bzl", "mocks")

_tests = []

_PLATFORMS = {
    "linux_x86_64": struct(
        env = {
            "implementation_name": "cpython",
            "python_full_version": "3.13.0",
        },
        whl_abi_tags = ["none", "abi3", "cp313"],
        whl_platform_tags = ["any", "manylinux_*_x86_64"],
    ),
    "osx_aarch64": struct(
        env = {
            "implementation_name": "cpython",
            "python_full_version": "3.13.0",
        },
        whl_abi_tags = ["none", "abi3", "cp313"],
        whl_platform_tags = ["any", "macosx_*_arm64"],
    ),
}

def _requirements(entries):
    return lock_requirements(
        entries,
        all_platforms = sorted(_PLATFORMS),
        platforms = _PLATFORMS,
        logger = repo_utils.logger(mocks.mctx(), "unit-test"),
    )

def _srcs(requirements):
    """Return the requirement line, platforms and filename of each source."""
    srcs = []
    for r in requirements:
        for s in r.srcs:
            srcs.append((s.requirement_line, s.target_platforms, s.filename))
    return srcs

def _dist(filename, **kwargs):
    return lock_dist(
        filename = filename,
        url = "https://example.org/" + filename,
        digest = "sha256:" + filename,
        **kwargs
    )

def _test_direct_requirement(env):
    got = _requirements([
        lock_entry(
            name = "foo",
            version = "1.0",
            target_platforms = ["linux_x86_64", "osx_aarch64"],
            extras = ["bar"],
            direct_requirement = "git+https://example.org/foo@abc",
        ),
        lock_entry(
            name = "baz",
            version = "2.0",
            target_platforms = ["linux_x86_64"],
            # A URL without a file name is still pinned to the version
            sdist = lock_dist(
                filename = "",
                url = "https://example.org/baz/",
                digest = "",
            ),
        ),
    ])

    env.expect.that_collection([
        (r.name, r.is_exposed)
        for r in got
    ]).contains_exactly([("baz", False), ("foo", True)])
    env.expect.that_collection(_srcs(got)).contains_exactly([
        ("baz==2.0", ["linux_x86_64"], ""),
        (
            "foo[bar] @ git+https://example.org/foo@abc",
            ["linux_x86_64", "osx_aarch64"],
            "",
        ),
    ])
    env.expect.that_collection([
        r.srcs[0].url
        for r in got
    ]).contains_exactly(["https://example.org/baz/", ""])

_tests.append(_test_direct_requirement)

def _test_dist_requirement(env):
    """The direct reference is used for a wheel and for an sdist."""
    sdist_name = "foo-1.0.tar.gz"
    wheel_name = "foo-1.0-py3-none-any.whl"
    cases = [
        (
            sdist_name,
            lock_entry(
                name = "foo",
                version = "1.0",
                target_platforms = ["linux_x86_64", "osx_aarch64"],
                extras = ["bar"],
                sdist = _dist(
                    sdist_name,
                    requirement = "https://example.org/foo",
                ),
            ),
        ),
        (
            wheel_name,
            lock_entry(
                name = "foo",
                version = "1.0",
                target_platforms = ["linux_x86_64", "osx_aarch64"],
                extras = ["bar"],
                wheels = [
                    _dist(
                        wheel_name,
                        requirement = "https://example.org/foo",
                    ),
                ],
            ),
        ),
    ]
    for filename, entry in cases:
        got = _requirements([entry])
        env.expect.that_collection(_srcs(got)).contains_exactly([
            (
                "foo[bar] @ https://example.org/foo",
                ["linux_x86_64", "osx_aarch64"],
                filename,
            ),
        ])

_tests.append(_test_dist_requirement)

def _test_best_dist_per_platform(env):
    """The platforms with the same file share a source.

    A wheel is preferred to an sdist and an sdist to a direct reference.
    """
    whl = "foo-{}-cp313-cp313-{}.whl"
    linux = whl.format("1.0", "manylinux_2_17_x86_64")
    osx = whl.format("2.0", "macosx_11_0_arm64")
    platforms = ["linux_x86_64", "osx_aarch64"]
    got = _requirements([
        lock_entry(
            name = "foo",
            version = "1.0",
            target_platforms = platforms,
            wheels = [_dist(linux)],
            sdist = _dist("foo-1.0.tar.gz"),
            direct_requirement = "git+https://example.org/foo@abc",
        ),
        lock_entry(
            name = "Foo",
            version = "2.0",
            target_platforms = ["osx_aarch64"],
            wheels = [_dist(osx)],
        ),
        lock_entry(
            name = "bar",
            version = "1.0",
            target_platforms = platforms,
            wheels = [_dist("bar-1.0-py3-none-any.whl")],
        ),
    ])

    env.expect.that_collection([
        (r.name, r.is_multiple_versions)
        for r in got
    ]).contains_exactly([("bar", False), ("foo", True)])
    env.expect.that_collection(_srcs(got)).contains_exactly([
        ("bar==1.0", platforms, "bar-1.0-py3-none-any.whl"),
        ("foo==1.0", ["linux_x86_64"], linux),
        ("foo==1.0", ["osx_aarch64"], "foo-1.0.tar.gz"),
        ("Foo==2.0", ["osx_aarch64"], osx),
    ])

_tests.append(_test_best_dist_per_platform)

def _test_local_project_without_version(env):
    got = _requirements([
        lock_entry(name = "my-project", version = "", target_platforms = []),
    ])

    env.expect.that_collection([
        (r.name, r.is_exposed, r.is_multiple_versions, r.srcs)
        for r in got
    ]).contains_exactly([
        ("my_project", False, False, []),
    ])

_tests.append(_test_local_project_without_version)

def lock_model_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
