"""Shared pytest fixtures and helpers for Buildkite script tests."""

from __future__ import annotations

import os
import shutil
import subprocess
import sys
from pathlib import Path

import bazel_runfiles
import pytest
import setup_python


def repo_root() -> Path:
    """Returns the workspace root inside Bazel runfiles."""
    return bazel_runfiles.CreateOrRaise().root() / "rules_python"


def write_executable(path: Path, content: str) -> Path:
    """Writes `content` to `path`, creating parent dirs and setting mode 0755."""
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(content, encoding="utf-8")
    path.chmod(0o755)
    return path


def make_fake_repo(tmp_path: Path) -> tuple[Path, str]:
    """Creates a minimal git repo containing copies of Buildkite and release scripts."""
    root = repo_root()
    repo = tmp_path / "repo"
    repo.mkdir()

    files_to_copy = [
        "dev/buildkite/build_release_artifact.sh",
        "dev/buildkite/pipeline.py",
        "dev/buildkite/release_build.py",
        "dev/buildkite/setup_bazel.py",
        "dev/buildkite/setup_python.py",
        "dev/buildkite/verify_release_artifacts.sh",
        "dev/download_bazel.py",
        "dev/platforms/BUILD.bazel",
        "dev/platforms/cross/BUILD.bazel",
        "dev/release_artifacts/build.sh",
        "dev/release_artifacts/generate_artifacts_manifest.py",
        "dev/release_artifacts/release_files.bzl",
        "dev/release_artifacts/verify.sh",
        "dev/release_artifacts/verify_artifacts.py",
        "dev/release_artifacts/verify_elf.py",
        "dev/verified_download.py",
    ]
    for rel in files_to_copy:
        dest = repo / rel
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(root / rel, dest)

    def git(*args: str) -> str:
        return subprocess.check_output(["git", *args], cwd=repo, text=True).strip()

    git("init")
    git("config", "user.email", "test@example.com")
    git("config", "user.name", "Test User")
    git("add", ".")
    git("commit", "--message", "initial")
    head_sha = git("rev-parse", "HEAD")
    return repo, head_sha


@pytest.fixture(name="fake_repo")
def fixture_fake_repo(tmp_path: Path) -> tuple[Path, str]:
    return make_fake_repo(tmp_path)


def base_env(fake_bin: Path, tmp_path: Path, **extra: str) -> dict[str, str]:
    """Builds a clean subprocess env with an offline `python3` shim on PATH."""
    fake_bin.mkdir(parents=True, exist_ok=True)
    python3_shim = fake_bin / "python3"
    if not python3_shim.exists():
        # Report setup_python.PYTHON_VERSION so wrapper scripts reuse the test
        # interpreter offline regardless of the active Bazel Python toolchain.
        write_executable(
            python3_shim,
            f"""#!/usr/bin/env bash
if [[ "$#" -eq 1 && "$1" == "--version" ]]; then
  echo "Python {setup_python.PYTHON_VERSION}"
  exit 0
fi
exec "{sys.executable}" "$@"
""",
        )
    env = {
        k: v
        for k, v in os.environ.items()
        if not k.startswith("BUILDKITE") and k != "GITHUB_OUTPUT"
    }
    env["PATH"] = str(fake_bin) + os.pathsep + env.get("PATH", "")
    env["TMPDIR"] = str(tmp_path)
    env.update(extra)
    return env
