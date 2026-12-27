""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private/pypi:urllib.bzl", "urllib")  # buildifier: disable=bzl-visibility

_tests = []

def _test_absolute_url(env):
    # Already absolute
    for already_absolute in [
        "file:///foo",
        "file:///c:/foo",
        "https://foo.com",
        "http://foo.com",
    ]:
        env.expect.that_str(urllib.absolute_url("https://ignored", already_absolute)).equals(already_absolute)

    # Simple with empty path segments
    env.expect.that_str(urllib.absolute_url("https://example.com//", "file.whl")).equals("https://example.com/file.whl")
    env.expect.that_str(urllib.absolute_url("https://example.com//a/b//", "../../file.whl")).equals("https://example.com/file.whl")
    env.expect.that_str(urllib.absolute_url("https://example.com//a/b//", "/file.whl")).equals("https://example.com/file.whl")

    # Relative URLs
    env.expect.that_str(urllib.absolute_url("https://example.com/relative", "file.whl")).equals("https://example.com/relative/file.whl")
    env.expect.that_str(urllib.absolute_url("https://example.com/relative/", "file.whl")).equals("https://example.com/relative/file.whl")
    env.expect.that_str(urllib.absolute_url("https://example.com/relative/", "../relative/file.whl")).equals("https://example.com/relative/file.whl")

    # Relative URL for files
    env.expect.that_str(urllib.absolute_url("file://${PYPI_BAZEL_WORKSPACE_ROOT}", "vendor/distro/file.whl")).equals("file://${PYPI_BAZEL_WORKSPACE_ROOT}/vendor/distro/file.whl")
    env.expect.that_str(urllib.absolute_url(
        "file://${PYPI_BAZEL_WORKSPACE_ROOT}",
        "vendor/distro/file.whl",
        envsubst = ["PYPI_BAZEL_WORKSPACE_ROOT"],
        getenv = {"PYPI_BAZEL_WORKSPACE_ROOT": "/some/dir"}.get,
    )).equals("file:///some/dir/vendor/distro/file.whl")

    # The index URL template is resolved before the relative URLs
    for candidate, want in {
        "../../packages/file.whl": "https://example.com/packages/file.whl",
        "/packages/file.whl": "https://example.com/packages/file.whl",
        "file.whl": "https://example.com/simple/foo/file.whl",
    }.items():
        env.expect.that_str(urllib.absolute_url(
            "${INDEX_URL:-https://pypi.org/simple}/foo/",
            candidate,
            envsubst = ["INDEX_URL"],
            getenv = {"INDEX_URL": "https://example.com/simple"}.get,
        )).equals(want)

    # The URLs of a template extra index are joined with the template, which
    # resolves to a URL with dot segments.
    for extra in [
        "https://user:pass@example.com/simple",
        "https://user:pass@example.com/simple/",
    ]:
        env.expect.that_str(urllib.absolute_url(
            "https://pypi.org/simple/foo/",
            "${EXTRA}/foo/../../files/file.whl",
            envsubst = ["EXTRA"],
            getenv = {"EXTRA": extra}.get,
        )).equals("https://user:pass@example.com/files/file.whl")

    # A dot segment at the end is a directory
    for url, want in {
        "https://example.com/a/.": "https://example.com/a/",
        "https://example.com/a/..": "https://example.com/",
        "https://example.com/a/b/..?c=d": "https://example.com/a/?c=d",
    }.items():
        env.expect.that_str(urllib.absolute_url(
            "https://pypi.org/simple/foo/",
            url,
        )).equals(want)

    # The query and the fragment are kept as is
    for url in [
        "https://example.com/file.whl?token=a/../b",
        "https://example.com/file.whl#a/../b",
        "https://example.com/file.whl?next=https://a//b",
        "https://example.com/file.whl?next=a//",
        "https://example.com/file.whl#a//b?c//d",
    ]:
        env.expect.that_str(urllib.absolute_url(
            "https://pypi.org/simple/foo/",
            url,
        )).equals(url)

_tests.append(_test_absolute_url)

def _test_strip_empty_path_segments(env):
    env.expect.that_str(urllib.strip_empty_path_segments("no/scheme//is/unchanged")).equals("no/scheme//is/unchanged")
    env.expect.that_str(urllib.strip_empty_path_segments("scheme://with/no/empty/segments")).equals("scheme://with/no/empty/segments")
    env.expect.that_str(urllib.strip_empty_path_segments("scheme://with//empty/segments")).equals("scheme://with/empty/segments")
    env.expect.that_str(urllib.strip_empty_path_segments("scheme://with///multiple//empty/segments")).equals("scheme://with/multiple/empty/segments")
    env.expect.that_str(urllib.strip_empty_path_segments("scheme://with//trailing/slash/")).equals("scheme://with/trailing/slash/")
    env.expect.that_str(urllib.strip_empty_path_segments("scheme://with/trailing/slashes///")).equals("scheme://with/trailing/slashes/")
    env.expect.that_str(urllib.strip_empty_path_segments("file:///home/user//foo")).equals("file:///home/user/foo")

_tests.append(_test_strip_empty_path_segments)

def _test_redact_userinfo(env):
    for text, want in {
        "": "",
        "file:///home/user/pkg.whl": "file:///home/user/pkg.whl",
        "foo @ https://u:p@host/foo.whl --hash=sha256:x": "foo @ https://***@host/foo.whl --hash=sha256:x",
        "https://host/a@b.whl": "https://host/a@b.whl",
        "https://host/pkg.whl": "https://host/pkg.whl",
        "https://token@host:8080/pkg.whl": "https://***@host:8080/pkg.whl",
        "https://u:p@a/x https://v:q@b/y": "https://***@a/x https://***@b/y",
        "https://u:p@host": "https://***@host",
        "https://u:p@host?q=a@b": "https://***@host?q=a@b",
        "https://user:pass@host/pkg.whl": "https://***@host/pkg.whl",
        "no/scheme": "no/scheme",
    }.items():
        env.expect.that_str(urllib.redact_userinfo(text)).equals(want)

_tests.append(_test_redact_userinfo)

def urllib_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
