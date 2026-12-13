"""Unit tests for `runner.make_writable`."""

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
