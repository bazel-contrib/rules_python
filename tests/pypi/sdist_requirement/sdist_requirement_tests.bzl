"""Tests for pointing the requirements to the downloaded sdists."""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private/pypi:sdist_requirement.bzl", "local_sdist_requirement")  # buildifier: disable=bzl-visibility

_tests = []

def _test_direct_reference(env):
    for requirement, path, want in [
        (
            "foo @ https://example.org/a/0123abcd.tar.gz --hash=sha256:deadbeef",
            "/external/foo/foo-0.0.1.tar.gz",
            "foo @ file:///external/foo/foo-0.0.1.tar.gz --hash=sha256:deadbeef",
        ),
        # The subdirectory and all of the hashes are kept.
        (
            "foo @ https://example.org/a/main.zip#subdirectory=python/foo --hash=sha256:deadbeef --hash=sha512:deadb00f",
            "/external/foo/foo-0.0.1.zip",
            "foo @ file:///external/foo/foo-0.0.1.zip#subdirectory=python/foo --hash=sha256:deadbeef --hash=sha512:deadb00f",
        ),
        # An apostrophe in the URL does not hide the options.
        (
            "foo @ https://example.org/it's/foo-0.0.1.tar.gz --hash=sha256:deadbeef",
            "/external/foo/foo-0.0.1.tar.gz",
            "foo @ file:///external/foo/foo-0.0.1.tar.gz --hash=sha256:deadbeef",
        ),
        # An apostrophe in the URL and a marker with quotes.
        (
            "foo @ https://example.org/it's/foo-0.0.1.tar.gz ; python_version >= '3.10' --hash=sha256:deadbeef",
            "/external/foo/foo-0.0.1.tar.gz",
            "foo @ file:///external/foo/foo-0.0.1.tar.gz ; python_version >= '3.10' --hash=sha256:deadbeef",
        ),
        # A `;` and an apostrophe in the URL do not hide the options.
        (
            "foo @ https://example.org/a;it's/foo-0.0.1.tar.gz --hash=sha256:deadbeef",
            "/external/foo/foo-0.0.1.tar.gz",
            "foo @ file:///external/foo/foo-0.0.1.tar.gz --hash=sha256:deadbeef",
        ),
        (
            "foo @ https://example.org/a;it's/foo-0.0.1.tar.gz ; python_version >= '3.10' --hash=sha256:deadbeef",
            "/external/foo/foo-0.0.1.tar.gz",
            "foo @ file:///external/foo/foo-0.0.1.tar.gz ; python_version >= '3.10' --hash=sha256:deadbeef",
        ),
        # The extras are kept and the `@` of the URL is not the separator.
        (
            "Foo.Bar[extra1,extra2] @ https://user@example.org/a/main.tar.gz",
            "/external/foo/foo_bar-0.0.1.tar.gz",
            "Foo.Bar[extra1,extra2] @ file:///external/foo/foo_bar-0.0.1.tar.gz",
        ),
        (
            "foo@https://example.org/foo.tar.gz",
            "/foo.tar.gz",
            "foo @ file:///foo.tar.gz",
        ),
        # The paths on Windows and with spaces.
        (
            "foo @ https://example.org/foo.tar.gz --hash=sha256:deadbeef",
            "C:\\output base\\external\\foo\\foo-0.0.1.tar.gz",
            "foo @ file:///C:/output%20base/external/foo/foo-0.0.1.tar.gz --hash=sha256:deadbeef",
        ),
        # The characters of the path that have a meaning in a URL do not end
        # the path and are not mixed with the fragment.
        (
            "foo @ https://example.org/foo.tar.gz#subdirectory=python/foo --hash=sha256:deadbeef",
            "/tmp/a#b/c?d/e%20f/g;h/foo-0.0.1.tar.gz",
            "foo @ file:///tmp/a%23b/c%3Fd/e%2520f/g%3Bh/foo-0.0.1.tar.gz#subdirectory=python/foo --hash=sha256:deadbeef",
        ),
        # The marker of the direct reference is kept.
        (
            "foo @ https://example.org/foo.tar.gz ; python_version < '3.12' --hash=sha256:deadbeef",
            "/external/foo/foo-0.0.1.tar.gz",
            "foo @ file:///external/foo/foo-0.0.1.tar.gz ; python_version < '3.12' --hash=sha256:deadbeef",
        ),
        # Markers without preceding whitespace before `;` are preserved.
        (
            "foo @ https://example.org/foo.tar.gz; python_version < '3.12' --hash=sha256:deadbeef",
            "/external/foo/foo-0.0.1.tar.gz",
            "foo @ file:///external/foo/foo-0.0.1.tar.gz ; python_version < '3.12' --hash=sha256:deadbeef",
        ),
        (
            "foo @ https://example.org/foo.tar.gz#subdirectory=python/foo;os_name=='posix' --hash=sha256:deadbeef",
            "/external/foo/foo-0.0.1.tar.gz",
            "foo @ file:///external/foo/foo-0.0.1.tar.gz#subdirectory=python/foo ; os_name=='posix' --hash=sha256:deadbeef",
        ),
        # Quoted `@` and ` -` in a marker do not confuse option splitting.
        (
            "foo @ https://example.org/foo.tar.gz ; platform_release == 'user@host -v' --hash=sha256:deadbeef",
            "/external/foo/foo-0.0.1.tar.gz",
            "foo @ file:///external/foo/foo-0.0.1.tar.gz ; platform_release == 'user@host -v' --hash=sha256:deadbeef",
        ),
        # Every byte outside of the unreserved characters is escaped.
        (
            "foo @ https://example.org/foo.tar.gz",
            "/tmp/café/a&b/it's/foo-0.0.1.tar.gz",
            "foo @ file:///tmp/caf%C3%A9/a%26b/it%27s/foo-0.0.1.tar.gz",
        ),
        # A `\\` is a literal character in a POSIX path.
        (
            "foo @ https://example.org/foo.tar.gz",
            "/tmp/a\\b/foo-0.0.1.tar.gz",
            "foo @ file:///tmp/a%5Cb/foo-0.0.1.tar.gz",
        ),
        # A UNC path on Windows.
        (
            "foo @ https://example.org/foo.tar.gz",
            "\\\\server\\share\\foo-0.0.1.tar.gz",
            "foo @ file:////server/share/foo-0.0.1.tar.gz",
        ),
    ]:
        env.expect.where(requirement = requirement).that_str(
            local_sdist_requirement(requirement, path),
        ).equals(want)

_tests.append(_test_direct_reference)

def _test_not_a_direct_reference(env):
    # `pip` finds the downloaded file of these with `--find-links`.
    for requirement in [
        "foo==0.0.1",
        "foo[extra]==0.0.1 --hash=sha256:deadbeef",
        "foo==0.0.1 --index-url=https://user@example.org/simple",
    ]:
        env.expect.that_str(
            local_sdist_requirement(
                requirement,
                "/external/foo/foo-0.0.1.tar.gz",
            ),
        ).equals(requirement)

_tests.append(_test_not_a_direct_reference)

def sdist_requirement_test_suite(name):
    test_suite(
        name = name,
        basic_tests = _tests,
    )
