"""Unit tests for `runner`."""

from __future__ import annotations

import os
import pathlib

import pytest

from tests.integration import runner


@pytest.fixture(name="source")
def fixture_source(tmp_path: pathlib.Path) -> pathlib.Path:
    """Returns a source file that a workspace symlink points to."""
    source = tmp_path / "src" / "pyproject.toml"
    source.parent.mkdir()
    source.write_text("original")
    return source


@pytest.fixture(name="workspace")
def fixture_workspace(tmp_path: pathlib.Path) -> pathlib.Path:
    """Returns the workspace directory, like a runfiles tree."""
    workspace = tmp_path / "workspace"
    workspace.mkdir()
    return workspace


def _symlink_or_skip(target: pathlib.Path, link: pathlib.Path) -> None:
    try:
        os.symlink(target, link)
    except OSError as e:
        pytest.skip(f"symlinks unsupported: {e}")


def test_symlink_is_copied_and_restored(
    source: pathlib.Path, workspace: pathlib.Path
) -> None:
    path = workspace / "pyproject.toml"
    _symlink_or_skip(source, path)

    restore = runner.make_writable(path)
    assert not path.is_symlink()
    assert path.read_text() == "original"

    path.write_text("changed")
    assert source.read_text() == "original"

    restore()
    assert path.is_symlink()
    # Windows returns the target with a `\\?\` prefix, so compare the files.
    assert os.path.samefile(os.readlink(path), source)
    assert path.read_text() == "original"


def test_removed_symlink_is_restored(
    source: pathlib.Path, workspace: pathlib.Path
) -> None:
    path = workspace / "pyproject.toml"
    _symlink_or_skip(source, path)

    restore = runner.make_writable(path)
    path.unlink()
    restore()

    assert path.is_symlink()
    assert source.read_text() == "original"


def test_regular_file_content_is_restored(workspace: pathlib.Path) -> None:
    path = workspace / "requirements.txt"
    path.write_text("original")

    restore = runner.make_writable(path)
    path.write_text("changed")
    restore()

    assert path.read_text() == "original"


def test_new_file_is_removed(workspace: pathlib.Path) -> None:
    path = workspace / "uv.lock"

    restore = runner.make_writable(path)
    path.write_text("generated")
    restore()

    assert not path.exists()


@pytest.mark.parametrize(
    ("test_tmpdir", "environ", "expected"),
    [
        pytest.param(
            pathlib.PurePosixPath(
                "/home/u/.cache/bazel/_bazel_u/0123abcd/execroot/_main/_tmp/f00d"
            ),
            {"HOME": "/home/u"},
            pathlib.PurePosixPath("/home/u/.cache/bazel/_bazel_u/rpi_cache"),
            id="linux",
        ),
        pytest.param(
            pathlib.PureWindowsPath(r"C:\b\0123abcd\execroot\_main\_tmp\f00d"),
            {"USERPROFILE": r"C:\Users\u"},
            pathlib.PureWindowsPath(r"C:\b\rpi_cache"),
            id="windows",
        ),
        pytest.param(
            pathlib.PurePosixPath("/tmp/test_tmpdir"),
            {"HOME": "/home/u"},
            pathlib.PurePosixPath("/home/u/.cache/rules_python_integration"),
            id="no_execroot_home",
        ),
        pytest.param(
            pathlib.PureWindowsPath(r"D:\test_tmpdir"),
            {"HOME": "", "USERPROFILE": r"C:\Users\u"},
            pathlib.PureWindowsPath(r"C:\Users\u\.cache\rules_python_integration"),
            id="no_execroot_userprofile",
        ),
        pytest.param(
            pathlib.PureWindowsPath(r"D:\test_tmpdir"),
            {"HOME": "D:/test_tmpdir", "USERPROFILE": r"C:\Users\u"},
            pathlib.PureWindowsPath(r"C:\Users\u\.cache\rules_python_integration"),
            id="no_execroot_home_equals_tmpdir_uses_userprofile",
        ),
        pytest.param(
            pathlib.PurePosixPath("/tmp/test_tmpdir"),
            {"HOME": "/tmp/test_tmpdir"},
            None,
            id="no_execroot_home_equals_tmpdir_no_userprofile",
        ),
        pytest.param(
            pathlib.PurePosixPath("/tmp/test_tmpdir"),
            {"HOME": ""},
            None,
            id="no_execroot_no_home",
        ),
    ],
)
def test_shared_cache_root(
    test_tmpdir: pathlib.PurePath,
    environ: dict[str, str],
    expected: pathlib.PurePath | None,
) -> None:
    assert runner.shared_cache_root(test_tmpdir, environ) == expected


def _execroot_test_tmpdir(tmp_path: pathlib.Path) -> pathlib.Path:
    return tmp_path / "user_root" / "0123abcd" / "execroot" / "_main" / "_tmp" / "f"


@pytest.mark.parametrize("version", ["8.9.0", "9.3.3", "10.0.0rc4", "self"])
def test_shared_cache_bazelrc(version: str, tmp_path: pathlib.Path) -> None:
    cache = (tmp_path / "user_root" / "rpi_cache").as_posix()
    environ = {
        "TEST_TMPDIR": str(_execroot_test_tmpdir(tmp_path)),
        "RULES_PYTHON_INTEGRATION_TEST_BAZEL_VERSION": version,
    }

    bazelrc = runner.shared_cache_bazelrc(environ, tmp_path)

    assert bazelrc is not None  # type assert
    assert bazelrc == tmp_path / "shared_cache.bazelrc"
    assert bazelrc.read_text() == (
        f'common --repository_cache="{cache}/repos"\n'
        f'common --repo_contents_cache="{cache}/contents"\n'
        "common --repo_contents_cache_gc_idle_delay=1m\n"
        "common --repo_contents_cache_gc_max_age=7d\n"
    )


def test_shared_cache_bazelrc_escapes_value(tmp_path: pathlib.Path) -> None:
    environ = {
        "HOME": '/home/a "b"\\c',
        "TEST_TMPDIR": "/tmp/test_tmpdir",
        "RULES_PYTHON_INTEGRATION_TEST_BAZEL_VERSION": "8.9.0",
    }

    bazelrc = runner.shared_cache_bazelrc(environ, tmp_path)

    assert bazelrc is not None  # type assert
    if os.name == "nt":
        # Windows paths have no backslashes after `as_posix()`.
        escaped = '/home/a \\"b\\"/c/.cache/rules_python_integration'
    else:
        escaped = '/home/a \\"b\\"\\\\c/.cache/rules_python_integration'
    assert bazelrc.read_text() == (
        f'common --repository_cache="{escaped}/repos"\n'
        f'common --repo_contents_cache="{escaped}/contents"\n'
        "common --repo_contents_cache_gc_idle_delay=1m\n"
        "common --repo_contents_cache_gc_max_age=7d\n"
    )


@pytest.mark.parametrize(
    "environ",
    [
        pytest.param(
            {
                "TEST_TMPDIR": "/tmp/test_tmpdir",
                "RULES_PYTHON_INTEGRATION_TEST_BAZEL_VERSION": "9.3.3",
            },
            id="no_cache_root",
        ),
        pytest.param(
            {
                "HOME": "/home/user",
                "RULES_PYTHON_INTEGRATION_TEST_BAZEL_VERSION": "9.3.3",
                "RULES_PYTHON_INTEGRATION_TEST_SHARED_CACHE": "0",
            },
            id="opt_out",
        ),
        pytest.param(
            {
                "HOME": "/home/user",
                "RULES_PYTHON_INTEGRATION_TEST_BAZEL_VERSION": "7.7.3",
            },
            id="bazel_7",
        ),
        pytest.param({"HOME": "/home/user"}, id="no_bazel_version"),
    ],
)
def test_shared_cache_bazelrc_disabled(
    environ: dict[str, str], tmp_path: pathlib.Path
) -> None:
    assert runner.shared_cache_bazelrc(environ, tmp_path) is None
    assert list(tmp_path.iterdir()) == []


@pytest.mark.parametrize(
    ("environ", "platform", "expected"),
    [
        pytest.param(
            {"BAZELISK_HOME": "/bazelisk", "HOME": "/home/u"},
            "linux",
            "/bazelisk",
            id="bazelisk_home",
        ),
        pytest.param(
            {"XDG_CACHE_HOME": "/xdg", "HOME": "/home/u"},
            "linux",
            "/xdg/bazelisk",
            id="xdg_cache_home",
        ),
        pytest.param(
            {"HOME": "/home/u"}, "linux", "/home/u/.cache/bazelisk", id="linux"
        ),
        pytest.param(
            {"HOME": "/Users/u"},
            "darwin",
            "/Users/u/Library/Caches/bazelisk",
            id="darwin",
        ),
        pytest.param(
            {"LOCALAPPDATA": r"C:\Users\u\AppData\Local", "HOME": "/home/u"},
            "win32",
            r"C:\Users\u\AppData\Local\bazelisk",
            id="windows",
        ),
        pytest.param({}, "linux", "", id="unknown"),
        pytest.param({"HOME": "/home/u"}, "win32", "", id="windows_unknown"),
    ],
)
def test_bazelisk_home(environ: dict[str, str], platform: str, expected: str) -> None:
    assert runner.bazelisk_home(environ, platform) == expected


def test_skipped_targets(tmp_path: pathlib.Path) -> None:
    lines = [
        '{"id":{"targetConfigured":{"label":"//:skipped"}},"configured":{}}',
        '{"id":{"targetCompleted":{"label":"//:skipped"}},'
        '"aborted":{"reason":"SKIPPED","description":"skipped"}}',
        '{"id":{"targetCompleted":{"label":"//:built"}},"completed":{"success":true}}',
        '{"id":{"targetCompleted":{"label":"//:failed"}},'
        '"aborted":{"reason":"ANALYSIS_FAILURE"}}',
    ]
    build_events = tmp_path / "build_events.json"
    build_events.write_text("".join(line + "\n" for line in lines))

    assert runner.skipped_targets(build_events) == ["//:skipped"]
