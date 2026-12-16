"""Unit tests for repo_utils.bzl."""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private:repo_utils.bzl", "repo_utils")  # buildifier: disable=bzl-visibility
load("//tests/support/mocks:mocks.bzl", "mocks")

_tests = []

def _make_rctx(*, os_name, mock_extracts = None, mock_files = None):
    return mocks.rctx(
        attr = {
            "name": "unit",
            "_rule_name": "test_rule",
        },
        mock_files = mock_files,
        mock_extracts = mock_extracts,
        os_name = os_name,
    )

def _test_get_platforms_os_name(env):
    mock_mrctx = mocks.rctx(os_name = "Mac OS X")
    got = repo_utils.get_platforms_os_name(mock_mrctx)
    env.expect.that_str(got).equals("osx")

_tests.append(_test_get_platforms_os_name)

def _test_relative_to(env):
    mock_mrctx_linux = mocks.rctx(os_name = "linux")
    mock_mrctx_win = mocks.rctx(os_name = "windows")

    # Case-sensitive matching (Linux)
    got = repo_utils.relative_to(mock_mrctx_linux, "foo/bar/baz", "foo/bar")
    env.expect.that_str(got).equals("baz")

    # Case-insensitive matching (Windows)
    got = repo_utils.relative_to(mock_mrctx_win, "C:/Foo/Bar/Baz", "c:/foo/bar")
    env.expect.that_str(got).equals("Baz")

    # Failure case
    failures = []

    def _mock_fail(msg):
        failures.append(msg)

    repo_utils.relative_to(mock_mrctx_linux, "foo/bar/baz", "qux", fail = _mock_fail)
    env.expect.that_collection(failures).contains_exactly(["foo/bar/baz is not relative to qux"])

_tests.append(_test_relative_to)

def _test_is_relative_to(env):
    mock_mrctx_linux = mocks.rctx(os_name = "linux")
    mock_mrctx_win = mocks.rctx(os_name = "windows")

    # Case-sensitive matching (Linux)
    env.expect.that_bool(repo_utils.is_relative_to(mock_mrctx_linux, "foo/bar/baz", "foo/bar")).equals(True)
    env.expect.that_bool(repo_utils.is_relative_to(mock_mrctx_linux, "foo/bar/baz", "qux")).equals(False)

    # Case-insensitive matching (Windows)
    env.expect.that_bool(repo_utils.is_relative_to(mock_mrctx_win, "C:/Foo/Bar/Baz", "c:/foo/bar")).equals(True)
    env.expect.that_bool(repo_utils.is_relative_to(mock_mrctx_win, "C:/Foo/Bar/Baz", "D:/Foo")).equals(False)

_tests.append(_test_is_relative_to)

def _test_extract_calls_chmod_when_enabled(env):
    mock_rctx = _make_rctx(
        os_name = "linux",
        mock_extracts = {"test.whl": {"f1": "c1"}},
    )

    repo_utils.extract(
        mock_rctx,
        archive = mock_rctx.path("test.whl"),
        output = "out",
        supports_whl_extraction = True,
        extract_needs_chmod = True,
    )

    env.expect.that_bool(len(mock_rctx.execute_calls) > 0).equals(True)
    env.expect.that_str(mock_rctx.execute_calls[0][0]).equals("chmod")

_tests.append(_test_extract_calls_chmod_when_enabled)

def _test_extract_skips_chmod_when_disabled(env):
    mock_rctx = _make_rctx(
        os_name = "linux",
        mock_extracts = {"test.whl": {"f1": "c1"}},
    )

    repo_utils.extract(
        mock_rctx,
        archive = mock_rctx.path("test.whl"),
        output = "out",
        supports_whl_extraction = True,
        extract_needs_chmod = False,
    )

    env.expect.that_collection(mock_rctx.execute_calls).contains_exactly([])

_tests.append(_test_extract_skips_chmod_when_disabled)

def _test_maybe_fix_permissions_calls_chmod_on_linux(env):
    mock_rctx = _make_rctx(os_name = "linux")

    repo_utils.maybe_fix_permissions(
        mock_rctx,
        whl_path = mock_rctx.path("test.whl"),
    )

    env.expect.that_bool(len(mock_rctx.execute_calls) > 0).equals(True)
    env.expect.that_str(mock_rctx.execute_calls[0][0]).equals("chmod")

_tests.append(_test_maybe_fix_permissions_calls_chmod_on_linux)

def _test_maybe_fix_permissions_skips_on_windows(env):
    mock_rctx = _make_rctx(os_name = "windows")

    repo_utils.maybe_fix_permissions(
        mock_rctx,
        whl_path = mock_rctx.path("test.whl"),
    )

    env.expect.that_collection(mock_rctx.execute_calls).contains_exactly([])

_tests.append(_test_maybe_fix_permissions_skips_on_windows)

def _long_dirs(count):
    # Each path is 6000 characters, so that three fit in a command line.
    return ["/cache/{}{}".format(i, "x" * 5990) for i in range(count)]

def _test_mkdirs_batches_directories_outside_the_repo(env):
    mock_rctx = mocks.rctx(
        os_name = "linux",
        mock_which = {"mkdir": "/bin/mkdir"},
    )
    dirs = _long_dirs(7)

    repo_utils.mkdirs(mock_rctx, dirs)

    calls = mock_rctx.execute_calls
    env.expect.that_int(len(calls)).equals(3)
    env.expect.that_str(calls[0][0].basename).equals("mkdir")
    env.expect.that_str(calls[0][1]).equals("-p")
    env.expect.that_str(calls[0][2]).equals("--")
    env.expect.that_collection(calls[0][3:]).contains_exactly(
        dirs[:3],
    ).in_order()
    env.expect.that_collection(calls[1][3:]).contains_exactly(
        dirs[3:6],
    ).in_order()
    env.expect.that_collection(calls[2][3:]).contains_exactly(
        dirs[6:],
    ).in_order()

_tests.append(_test_mkdirs_batches_directories_outside_the_repo)

def _test_mkdirs_uses_one_call_for_short_paths(env):
    mock_rctx = mocks.rctx(
        os_name = "linux",
        mock_which = {"mkdir": "/bin/mkdir"},
    )
    dirs = ["/cache/d{}".format(i) for i in range(120)]

    repo_utils.mkdirs(mock_rctx, dirs)

    calls = mock_rctx.execute_calls
    env.expect.that_int(len(calls)).equals(1)
    env.expect.that_collection(calls[0][3:]).contains_exactly(dirs).in_order()

_tests.append(_test_mkdirs_uses_one_call_for_short_paths)

def _test_mkdirs_skips_existing_directories(env):
    mock_rctx = mocks.rctx(
        os_name = "linux",
        mock_which = {"mkdir": "/bin/mkdir"},
        mock_files = {"/cache/a": ""},
    )

    repo_utils.mkdirs(mock_rctx, ["/cache/a", "/cache/b"])

    calls = mock_rctx.execute_calls
    env.expect.that_int(len(calls)).equals(1)
    env.expect.that_collection(calls[0][1:]).contains_exactly([
        "-p",
        "--",
        "/cache/b",
    ]).in_order()

_tests.append(_test_mkdirs_skips_existing_directories)

def _test_mkdirs_continues_after_a_failed_batch(env):
    # The first batch fails, e.g. because a parent is not a directory.
    mock_rctx = mocks.rctx(
        os_name = "linux",
        mock_which = {"mkdir": "/bin/mkdir"},
        # Only the first batch has several dirs.
        mock_execute_return_code_fn = lambda args: 1 if len(args) > 4 else 0,
    )
    dirs = _long_dirs(4)

    repo_utils.mkdirs(mock_rctx, dirs)

    calls = mock_rctx.execute_calls
    env.expect.that_int(len(calls)).equals(2)
    env.expect.that_collection(calls[1][3:]).contains_exactly(
        dirs[3:],
    ).in_order()

_tests.append(_test_mkdirs_continues_after_a_failed_batch)

def repo_utils_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
