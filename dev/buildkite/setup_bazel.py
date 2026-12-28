#!/usr/bin/env python3
"""Configures Bazel for Buildkite release-check jobs and prints updated PATH.

Reuses `dev/download_bazel.py` for SHA-256-verified Bazelisk downloads (with
retries and npm mirror fallback) and retried `bazel --version` pre-fetching,
then prints an updated `PATH` string with Bazel's directory prepended to
stdout. Callers are responsible for assigning and exporting `PATH`.

Usage:
    PATH="$(PYTHONPATH=dev dev/buildkite/setup_bazel.py)"
    export PATH
"""

from __future__ import annotations

import argparse
import asyncio
import contextlib
import os
import shutil
import sys
from pathlib import Path

import download_bazel
import verified_download

_REPO_ROOT = Path(__file__).resolve().parent.parent.parent

# LINT.IfChange(buildkite_setup_timeout_budget)
# Conservative per-request/per-invocation timeout (<= 60s) and bounded retries
# (<= 3 attempts, 2s and 4s delays <= 5s). Worst-case total (6.1m Bazelisk
# across 2 sources + 3.1m `bazel --version` = 9.2m) leaves headroom inside
# pipeline.py's 30-minute job timeout even after setup_python.py (6.1m).
_DOWNLOAD_TIMEOUT_SECONDS = 60.0
_MAX_ATTEMPTS = 3
_INITIAL_DELAY_SECONDS = 2.0
# LINT.ThenChange(
#   //dev/buildkite/pipeline.py:buildkite_setup_timeout_budget,
#   //dev/buildkite/setup_python.py:buildkite_setup_timeout_budget,
# )

_BUILDKITE_BAZELRC_LINES = (
    "",
    "# Configured by dev/buildkite/setup_bazel.py.",
    # LINT.IfChange(setup_bazel_shared_flags)
    # .bazelrc enables --config=pyrefly by default; disable the pyrefly output
    # group so release-check jobs don't download the pyrefly toolchain or
    # type-check targets before building release artifacts.
    "build --output_groups=-pyrefly",
    # Use the smaller stripped python-build-standalone archive to speed up CI
    # toolchain fetches when debug symbols and stdlib tests aren't needed.
    "build --//python/config_settings:py_pbs_distribution=install_only_stripped",
    # LINT.ThenChange(
    #   //.github/actions/setup-bazel/action.yaml:setup_bazel_shared_flags
    # )
    # Buildkite workers are ephemeral single-build runners; drop Skyframe
    # incremental state to reduce memory pressure during release builds.
    "build --notrack_incremental_state",
    "build --nokeep_state_after_build",
)


def _parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    return parser.parse_args(argv)


def _bazel_shim_dir(os_name: str) -> Path:
    home = Path.home()
    if os_name == "darwin":
        return home / "Library/Caches/rules_python/bazel-shim"
    if os_name == "windows":
        return home / "AppData/Local/rules_python/bazel-shim"
    xdg_cache = os.environ.get("XDG_CACHE_HOME")
    base = Path(xdg_cache) if xdg_cache else (home / ".cache")
    return base / "rules_python/bazel-shim"


def _ensure_bazel_shim() -> None:
    """Creates a persistent `bazel` shim on PATH when only `bazelisk` exists."""
    if shutil.which("bazel"):
        return
    bazelisk = shutil.which("bazelisk")
    if not bazelisk:
        return

    os_name = verified_download.detect_os()
    shim_dir = _bazel_shim_dir(os_name)
    shim_dir.mkdir(parents=True, exist_ok=True)
    if os_name == "windows":
        dest = shim_dir / "bazel.exe"
        shutil.copy2(bazelisk, dest)
    else:
        dest = shim_dir / "bazel"
        if dest.exists() or dest.is_symlink():
            dest.unlink()
        dest.symlink_to(bazelisk)
    verified_download.prepend_to_path(shim_dir)


def _windows_output_user_root() -> str:
    """Returns a short Windows output_user_root path to stay under MAX_PATH."""
    drive = _REPO_ROOT.drive
    if len(drive) == 2 and drive[0].isalpha() and drive[1] == ":":
        return f"{drive}/b"
    return "C:/b"


def write_buildkite_bazelrc() -> None:
    """Appends Buildkite release-check flags to `user.bazelrc` when on Buildkite."""
    # Guard user.bazelrc writes on BUILDKITE so local runs don't mutate a user's
    # user.bazelrc.
    if not os.environ.get("BUILDKITE"):
        return
    user_bazelrc = _REPO_ROOT / "user.bazelrc"
    lines = list(_BUILDKITE_BAZELRC_LINES)
    if verified_download.detect_os() == "windows":
        # Default C:/users/<user>/_bazel_<user> pushes rules_rust sysroot .rlib
        # paths past Windows' 260-char MAX_PATH, failing MSVC link.exe with
        # LNK1181. Use a short per-drive output_user_root like GHA/BazelCI.
        lines.append(f"startup --output_user_root={_windows_output_user_root()}")
    content = "\n".join(lines) + "\n"
    with user_bazelrc.open("a", encoding="utf-8") as f:
        f.write(content)


async def ensure_bazel() -> str:
    """Ensures Bazel is ready, updates Buildkite bazelrc, and returns updated PATH."""
    _ensure_bazel_shim()
    await download_bazel.ensure_bazel(
        reuse_existing_bazel=True,
        timeout=_DOWNLOAD_TIMEOUT_SECONDS,
        max_attempts=_MAX_ATTEMPTS,
        initial_delay=_INITIAL_DELAY_SECONDS,
    )
    write_buildkite_bazelrc()
    return os.environ.get("PATH", "")


def main(argv: list[str]) -> int:
    _parse_args(argv)

    original_path = os.environ.get("PATH")
    try:
        # Redirect download warnings and `bazel --version` output to stderr so
        # stdout contains only the updated PATH string.
        with contextlib.redirect_stdout(sys.stderr):
            updated_path = asyncio.run(ensure_bazel())
    except (verified_download.DownloadError, RuntimeError, OSError) as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1
    finally:
        if original_path is None:
            os.environ.pop("PATH", None)
        else:
            os.environ["PATH"] = original_path

    print(updated_path)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
