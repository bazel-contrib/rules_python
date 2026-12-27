"""Unit tests for sphinxdocs/tests/support/mocks/mocks.bzl."""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load(":mocks.bzl", "mocks")

_tests = []

def _test_module_and_tags(env):
    mod = mocks.module(
        "my_mod",
        is_root = True,
        download = [mocks.tag(name = "python", urls = ["https://example.com"])],
    )
    env.expect.that_str(mod.name).equals("my_mod")
    env.expect.that_bool(mod.is_root).equals(True)
    env.expect.that_str(mod.tags.download[0].name).equals("python")

_tests.append(_test_module_and_tags)

def _test_mctx(env):
    mod = mocks.module("root", is_root = True, download = [])
    mctx = mocks.mctx(mod)
    env.expect.that_int(len(mctx.modules)).equals(1)
    res = mctx.extension_metadata(reproducible = True)
    env.expect.that_bool(res.metadata["reproducible"]).equals(True)
    env.expect.that_collection(mctx.extension_metadata_calls).contains_exactly([
        {"reproducible": True},
    ])

    old_mctx = mocks.mctx(modules = [mod], with_extension_metadata = False)
    env.expect.that_bool(hasattr(old_mctx, "extension_metadata")).equals(False)

_tests.append(_test_mctx)

def _test_rctx(env):
    rctx = mocks.rctx(
        attr = {"name": "demo"},
        environ = {"FOO": "bar"},
        mock_files = {"existing.txt": "hello"},
        mock_downloads = {"https://example.com/objects.inv": "inv-bytes"},
    )
    env.expect.that_str(rctx.name).equals("demo")
    env.expect.that_str(rctx.os.environ["FOO"]).equals("bar")
    env.expect.that_str(rctx.getenv("FOO")).equals("bar")
    env.expect.that_str(rctx.getenv("MISSING", "fallback")).equals("fallback")
    env.expect.that_collection(rctx.getenv_calls).contains_exactly([
        "FOO",
        "MISSING",
    ]).in_order()
    env.expect.that_str(rctx.read("existing.txt")).equals("hello")

    rctx.file("BUILD.bazel", "# generated", executable = False)
    env.expect.that_str(rctx.read("BUILD.bazel")).equals("# generated")

    res = rctx.download(
        url = ["https://example.com/objects.inv"],
        output = "objects.inv",
    )
    env.expect.that_bool(res.success).equals(True)
    env.expect.that_str(rctx.read("objects.inv")).equals("inv-bytes")
    env.expect.that_collection(rctx.download_calls).contains_exactly([
        {
            "output": "objects.inv",
            "url": ["https://example.com/objects.inv"],
        },
    ])

    meta = rctx.repo_metadata(reproducible = True)
    env.expect.that_bool(meta.metadata["reproducible"]).equals(True)
    env.expect.that_collection(rctx.repo_metadata_calls).contains_exactly([
        {"reproducible": True},
    ])

    old_rctx = mocks.rctx(with_repo_metadata = False)
    env.expect.that_bool(hasattr(old_rctx, "repo_metadata")).equals(False)

_tests.append(_test_rctx)

def _test_repo(env):
    repo = mocks.repo()
    repo.rule(name = "my_repo", urls = ["https://example.com/objects.inv"])
    env.expect.that_collection(repo.calls).contains_exactly([
        {"name": "my_repo", "urls": ["https://example.com/objects.inv"]},
    ])

_tests.append(_test_repo)

def mocks_test_suite(name):
    test_suite(name = name, basic_tests = _tests)
