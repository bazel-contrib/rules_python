""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private/pypi:patch_and_extract_whl.bzl", "to_purl")  # buildifier: disable=bzl-visibility

_tests = []

def _test_purl_repository_url(env):
    template = "${PIP_INDEX_URL:-https://pypi.org/simple}/foo/"
    for index_url, environ, want in [
        ("", {}, None),
        ("https://example.org/simple/foo/", {}, "https://example.org/simple/foo/"),
        (template, {}, "https://pypi.org/simple/foo/"),
        (
            template,
            {"PIP_INDEX_URL": "https://user:secret@mirror.example/simple"},
            "https://***@mirror.example/simple/foo/",
        ),
    ]:
        got = to_purl(
            index_url = index_url,
            envsubst = ["PIP_INDEX_URL"],
            getenv = environ.get,
            metadata = struct(name = "Foo_Bar", version = "1.0"),
            filename = "foo_bar-1.0-py3-none-any.whl",
        )
        env.expect.where(index_url = index_url, environ = environ).that_dict(
            got,
        ).contains_exactly({
            "distribution": "foo-bar",
            "file_name": "foo_bar-1.0-py3-none-any.whl",
            "version": "1.0",
        } | ({"repository_url": want} if want else {}))

_tests.append(_test_purl_repository_url)

def patch_and_extract_whl_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
