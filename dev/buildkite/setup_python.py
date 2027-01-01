#!/usr/bin/env python3
"""Installs a pinned python-build-standalone runtime for Buildkite CI scripts.

Uses the host's local Python to download, SHA-256-verify, and extract a
specific `install_only_stripped` archive from
https://github.com/astral-sh/python-build-standalone/ (with Astral mirror
fallback via `dev/verified_download.py`), then prints an updated `PATH` string
with the installed Python's bin directory prepended to stdout. Callers are
responsible for assigning and exporting `PATH`.

This runtime is intentionally independent of the Bazel Python toolchain
configuration in `MODULE.bazel` / `python/versions.bzl`.

Usage:
    PATH="$(PYTHONPATH=dev dev/buildkite/setup_python.py)"
    export PATH
"""

from __future__ import annotations

import argparse
import asyncio
import contextlib
import io
import os
import shutil
import subprocess
import sys
import tarfile
import tempfile
from collections.abc import Sequence
from pathlib import Path

import verified_download

PYTHON_VERSION = "3.14.11"
_PBS_RELEASE = "20261215"

# LINT.IfChange(buildkite_setup_timeout_budget)
# Conservative per-request timeout (<= 60s) and bounded retries (<= 3 attempts,
# 2s and 4s delays <= 5s). Worst-case total across 2 sources is 6.1 minutes,
# leaving headroom inside pipeline.py's 30-minute job timeout alongside
# setup_bazel.py (9.2m). The archive is `install_only_stripped` (~15-25 MiB),
# the smallest standalone CPython build.
_DOWNLOAD_TIMEOUT_SECONDS = 60.0
_MAX_ATTEMPTS = 3
_INITIAL_DELAY_SECONDS = 2.0
# LINT.ThenChange(
#   //dev/buildkite/pipeline.py:buildkite_setup_timeout_budget,
#   //dev/buildkite/setup_bazel.py:buildkite_setup_timeout_budget,
# )

# Maps "<os>-<arch>" to ordered (url, sha256, archive_member) tuples tried in
# order. Archives come from astral-sh/python-build-standalone
# (install_only_stripped).
PYTHON_URLS: dict[str, list[tuple[str, str, str]]] = {
    # keep-sorted start block=yes
    "darwin-amd64": [
        (
            f"https://github.com/astral-sh/python-build-standalone/releases/download/{_PBS_RELEASE}/cpython-{PYTHON_VERSION}+{_PBS_RELEASE}-x86_64-apple-darwin-install_only_stripped.tar.gz",
            "9e108fdb39f20ebcd1e618c3ece8d34e9b98731429e5f81729c867e94604b191",
            "",
        ),
        (
            f"https://releases.astral.sh/github/python-build-standalone/releases/download/{_PBS_RELEASE}/cpython-{PYTHON_VERSION}+{_PBS_RELEASE}-x86_64-apple-darwin-install_only_stripped.tar.gz",
            "9e108fdb39f20ebcd1e618c3ece8d34e9b98731429e5f81729c867e94604b191",
            "",
        ),
    ],
    "darwin-arm64": [
        (
            f"https://github.com/astral-sh/python-build-standalone/releases/download/{_PBS_RELEASE}/cpython-{PYTHON_VERSION}+{_PBS_RELEASE}-aarch64-apple-darwin-install_only_stripped.tar.gz",
            "31560ea435133f1f81691492e56a84471e618ce242a835eb87e24c79c57c993c",
            "",
        ),
        (
            f"https://releases.astral.sh/github/python-build-standalone/releases/download/{_PBS_RELEASE}/cpython-{PYTHON_VERSION}+{_PBS_RELEASE}-aarch64-apple-darwin-install_only_stripped.tar.gz",
            "31560ea435133f1f81691492e56a84471e618ce242a835eb87e24c79c57c993c",
            "",
        ),
    ],
    "linux-amd64": [
        (
            f"https://github.com/astral-sh/python-build-standalone/releases/download/{_PBS_RELEASE}/cpython-{PYTHON_VERSION}+{_PBS_RELEASE}-x86_64-unknown-linux-gnu-install_only_stripped.tar.gz",
            "af8720bd1e0d71d84f3da6cbf0d8ac93fc1bc381e868f173c880a3f134bd0b19",
            "",
        ),
        (
            f"https://releases.astral.sh/github/python-build-standalone/releases/download/{_PBS_RELEASE}/cpython-{PYTHON_VERSION}+{_PBS_RELEASE}-x86_64-unknown-linux-gnu-install_only_stripped.tar.gz",
            "af8720bd1e0d71d84f3da6cbf0d8ac93fc1bc381e868f173c880a3f134bd0b19",
            "",
        ),
    ],
    "linux-arm64": [
        (
            f"https://github.com/astral-sh/python-build-standalone/releases/download/{_PBS_RELEASE}/cpython-{PYTHON_VERSION}+{_PBS_RELEASE}-aarch64-unknown-linux-gnu-install_only_stripped.tar.gz",
            "0d5e1d3b73331d78d11d2d8653f20fb6efb1ac2fac62845cd7fdd87dc2da2758",
            "",
        ),
        (
            f"https://releases.astral.sh/github/python-build-standalone/releases/download/{_PBS_RELEASE}/cpython-{PYTHON_VERSION}+{_PBS_RELEASE}-aarch64-unknown-linux-gnu-install_only_stripped.tar.gz",
            "0d5e1d3b73331d78d11d2d8653f20fb6efb1ac2fac62845cd7fdd87dc2da2758",
            "",
        ),
    ],
    "windows-amd64": [
        (
            f"https://github.com/astral-sh/python-build-standalone/releases/download/{_PBS_RELEASE}/cpython-{PYTHON_VERSION}+{_PBS_RELEASE}-x86_64-pc-windows-msvc-install_only_stripped.tar.gz",
            "2f672c11688b2da2978d8cdad544ae6b8260e015a913f0890b57855da0d7a69d",
            "",
        ),
        (
            f"https://releases.astral.sh/github/python-build-standalone/releases/download/{_PBS_RELEASE}/cpython-{PYTHON_VERSION}+{_PBS_RELEASE}-x86_64-pc-windows-msvc-install_only_stripped.tar.gz",
            "2f672c11688b2da2978d8cdad544ae6b8260e015a913f0890b57855da0d7a69d",
            "",
        ),
    ],
    "windows-arm64": [
        (
            f"https://github.com/astral-sh/python-build-standalone/releases/download/{_PBS_RELEASE}/cpython-{PYTHON_VERSION}+{_PBS_RELEASE}-aarch64-pc-windows-msvc-install_only_stripped.tar.gz",
            "4293429d2be4d04c44dfa43310d4e58a96a4c15e57209285837b92fdf5bc04a6",
            "",
        ),
        (
            f"https://releases.astral.sh/github/python-build-standalone/releases/download/{_PBS_RELEASE}/cpython-{PYTHON_VERSION}+{_PBS_RELEASE}-aarch64-pc-windows-msvc-install_only_stripped.tar.gz",
            "4293429d2be4d04c44dfa43310d4e58a96a4c15e57209285837b92fdf5bc04a6",
            "",
        ),
    ],
    # keep-sorted end
}


def _parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    return parser.parse_args(argv)


def _prepend_path(bin_dir: Path, current_path: str) -> str:
    """Returns `current_path` with `bin_dir` prepended unless already first."""
    bin_str = str(bin_dir)
    if not current_path:
        return bin_str
    if current_path.split(os.pathsep, 1)[0] == bin_str:
        return current_path
    return f"{bin_str}{os.pathsep}{current_path}"


def _python_cache_dir(os_name: str) -> Path:
    home = Path.home()
    if os_name == "darwin":
        return home / "Library/Caches/rules_python/python"
    if os_name == "windows":
        return home / "AppData/Local/rules_python/python"
    xdg_cache = os.environ.get("XDG_CACHE_HOME")
    base = Path(xdg_cache) if xdg_cache else (home / ".cache")
    return base / "rules_python/python"


def _matching_python3() -> Path | None:
    existing = shutil.which("python3")
    if not existing:
        return None
    try:
        result = subprocess.run(
            [existing, "--version"],
            capture_output=True,
            text=True,
            check=False,
        )
    except OSError:
        return None
    if result.returncode == 0 and result.stdout.strip() == f"Python {PYTHON_VERSION}":
        return Path(existing)
    return None


def _safe_extract_tar(data: bytes, dest: Path) -> None:
    """Extracts gzip tar archive `data` into `dest`, rejecting path escapes."""
    with tarfile.open(fileobj=io.BytesIO(data), mode="r:gz") as tar:
        if hasattr(tarfile, "data_filter"):
            tar.extractall(dest, filter="data")
            return

        dest_resolved = dest.resolve()
        for member in tar.getmembers():
            target = (dest_resolved / member.name).resolve()
            if not target.is_relative_to(dest_resolved):
                raise ValueError(f"Tar member escapes destination: {member.name}")
            if member.issym() or member.islnk():
                link_base = target.parent if member.issym() else dest_resolved
                link_target = (link_base / member.linkname).resolve()
                if not link_target.is_relative_to(dest_resolved):
                    raise ValueError(
                        f"Tar link escapes destination: {member.name} -> {member.linkname}"
                    )
        tar.extractall(dest)


async def _install_python(
    *,
    os_name: str,
    sources: Sequence[tuple[str, str, str]],
    install_dir: Path,
    python_bin: Path,
) -> None:
    """Downloads, verifies, extracts, and atomically installs a Python archive.

    Args:
        os_name: Normalized host OS name (`linux`, `darwin`, or `windows`).
        sources: Ordered `(url, sha256, archive_member)` candidate sources.
        install_dir: Target directory for this archive's extracted tree.
        python_bin: Expected `python3` executable path inside `install_dir`.
    """
    cache_root = install_dir.parent
    cache_root.mkdir(parents=True, exist_ok=True)
    tmp_dir = Path(tempfile.mkdtemp(prefix=".tmp-", dir=cache_root))
    try:
        archive_bytes = await verified_download.download_verified_bytes(
            sources,
            timeout=_DOWNLOAD_TIMEOUT_SECONDS,
            max_attempts=_MAX_ATTEMPTS,
            initial_delay=_INITIAL_DELAY_SECONDS,
        )
        await asyncio.to_thread(_safe_extract_tar, archive_bytes, tmp_dir)

        if os_name == "windows":
            win_python = tmp_dir / "python/python.exe"
            if not win_python.is_file():
                raise RuntimeError("Extracted archive missing python/python.exe")
            win_python3 = tmp_dir / "python/python3.exe"
            if not win_python3.is_file():
                shutil.copy2(win_python, win_python3)
        elif not (tmp_dir / "python/bin/python3").is_file():
            raise RuntimeError("Extracted archive missing python/bin/python3")

        try:
            tmp_dir.rename(install_dir)
        except OSError:
            # Another process may have populated install_dir concurrently.
            if not python_bin.is_file():
                raise
            shutil.rmtree(tmp_dir, ignore_errors=True)
    except Exception:
        shutil.rmtree(tmp_dir, ignore_errors=True)
        raise


async def ensure_python() -> Path:
    """Installs the pinned python-build-standalone runtime if not already present.

    Returns:
        Path to the `python3` executable (`python3.exe` on Windows).
    """
    existing = _matching_python3()
    if existing is not None:
        return existing

    os_name = verified_download.detect_os()
    arch_name = verified_download.detect_arch()
    key = f"{os_name}-{arch_name}"
    if key not in PYTHON_URLS:
        raise RuntimeError(f"No python-build-standalone URLs configured for {key}")

    sources = PYTHON_URLS[key]
    expected_sha = sources[0][1].lower()
    cache_root = _python_cache_dir(os_name)
    install_dir = cache_root / expected_sha

    if os_name == "windows":
        python_bin = install_dir / "python/python3.exe"
    else:
        python_bin = install_dir / "python/bin/python3"

    if not python_bin.is_file():
        await _install_python(
            os_name=os_name,
            sources=sources,
            install_dir=install_dir,
            python_bin=python_bin,
        )

    return python_bin


def main(argv: list[str]) -> int:
    _parse_args(argv)

    try:
        # Redirect download warning logs to stderr so stdout contains only the
        # updated PATH string.
        with contextlib.redirect_stdout(sys.stderr):
            python_bin = asyncio.run(ensure_python())
    except (verified_download.DownloadError, RuntimeError, ValueError, OSError) as exc:
        print(
            f"error: failed to set up Python {PYTHON_VERSION}: {exc}",
            file=sys.stderr,
        )
        return 1

    print(_prepend_path(python_bin.parent, os.environ.get("PATH", "")))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
