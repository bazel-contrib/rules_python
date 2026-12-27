#!/usr/bin/env python3
"""Downloads Bazelisk and the Bazel binary with retries and mirror fallback.

Why we download Bazelisk here instead of setting `bazelisk-version` on
`bazel-contrib/setup-bazel`:
- `setup-bazel` resolves `bazelisk-version` by querying
  `https://api.github.com/repos/bazelbuild/bazelisk/releases` without retries
  (which intermittently returns HTTP 200 with an empty `[]` body) and downloads
  the binary without retries or SHA-256 verification.
- Storing the downloaded Bazelisk binary in `<bazelisk-cache>/bin` allows
  `setup-bazel`'s `bazelisk-cache: true` to persist Bazelisk across workflow
  runs alongside the downloaded Bazel binary.

Why we also run `bazel --version` with retries:
- Bazelisk retries initial HTTP GET headers (`client.Do`), but does not retry
  mid-stream transfer errors during `io.Copy` (such as HTTP/2 `INTERNAL_ERROR`
  stream resets from `releases.bazel.build`). Running `bazel --version`
  triggers the Bazel download upfront (without starting the Bazel server JVM)
  and retries on transient failures.
"""

from __future__ import annotations

import asyncio
import os
import shutil
import stat
import sys
from pathlib import Path

import verified_download

DOWNLOAD_TIMEOUT_SECONDS = verified_download.DEFAULT_TIMEOUT_SECONDS
MAX_ATTEMPTS = verified_download.DEFAULT_MAX_ATTEMPTS
INITIAL_DELAY_SECONDS = verified_download.DEFAULT_INITIAL_DELAY_SECONDS

# Maps "<os>-<arch>" to (url, sha256, archive_member) tuples tried in order.
# Primary URLs use v1.31.0 (latest GitHub release); the npm mirror fallback uses
# 1.28.1 (latest version published to the npm registry).
# fmt: off
BAZELISK_URLS: dict[str, list[tuple[str, str, str]]] = {
    # keep-sorted start block=yes
    "darwin-amd64": [
        ("https://github.com/bazelbuild/bazelisk/releases/download/v1.31.0/bazelisk-darwin-amd64", "27d346ae674aed387a9b6b8f3b6ebd2aca43af9cf0f751b9544def0c95aeda67", ""),
        ("https://registry.npmjs.org/@bazel/bazelisk/-/bazelisk-1.28.1.tgz", "023225736cea5dc88f2b0807d5b1af4eb0f69a4ed45e3994b2c18c263bc80e48", "package/bazelisk-darwin_amd64"),
    ],
    "darwin-arm64": [
        ("https://github.com/bazelbuild/bazelisk/releases/download/v1.31.0/bazelisk-darwin-arm64", "c3e737c6728970d967a9b0a06d1314fe1b829224f13ffc2360b9b97dae8db0d8", ""),
        ("https://registry.npmjs.org/@bazel/bazelisk/-/bazelisk-1.28.1.tgz", "dea3f3f5de2dbc5e269e0132cdd369d5efe738f7b973d5d4eb2b4f7055a97b39", "package/bazelisk-darwin_arm64"),
    ],
    "linux-amd64": [
        ("https://github.com/bazelbuild/bazelisk/releases/download/v1.31.0/bazelisk-linux-amd64", "37c6c243a5a0d2cb6a16a74012c108c47ae9eb5c0455251881e66e7f393a4ce1", ""),
        ("https://registry.npmjs.org/@bazel/bazelisk/-/bazelisk-1.28.1.tgz", "22e7d3a188699982f661cf4687137ee52d1f24fec1ec893d91a6c4d791a75de8", "package/bazelisk-linux_amd64"),
    ],
    "linux-arm64": [
        ("https://github.com/bazelbuild/bazelisk/releases/download/v1.31.0/bazelisk-linux-arm64", "202bd85dfd6b427187ffa0cf4892dbae7796ddd37a66f69c75519260492c4aaf", ""),
        ("https://registry.npmjs.org/@bazel/bazelisk/-/bazelisk-1.28.1.tgz", "8ded44b58a0d9425a4178af26cf17693feac3b87bdcfef0a2a0898fcd1afc9f2", "package/bazelisk-linux_arm64"),
    ],
    "windows-amd64": [
        ("https://github.com/bazelbuild/bazelisk/releases/download/v1.31.0/bazelisk-windows-amd64.exe", "19ec714cfaae7bffbf9379c4f19cf7f7b22fce7f2573950f6815cb0da977e398", ""),
        ("https://registry.npmjs.org/@bazel/bazelisk/-/bazelisk-1.28.1.tgz", "b9d65a1f7c2d7af885a96a4fd5aa36b40fb41816d30944390569eef908bdc954", "package/bazelisk-windows_amd64.exe"),
    ],
    "windows-arm64": [
        ("https://github.com/bazelbuild/bazelisk/releases/download/v1.31.0/bazelisk-windows-arm64.exe", "4fb1de3f6e66c88a33d7eb119350d32c229f058f6e50580891670781359d0e93", ""),
        ("https://registry.npmjs.org/@bazel/bazelisk/-/bazelisk-1.28.1.tgz", "85ba3d92a8bdcbecc06657b8c0ae30f4307b552d601d9d6246f8a98aec36c346", "package/bazelisk-windows_arm64.exe"),
    ],
    # keep-sorted end
}
# fmt: on


def _bazelisk_cache_dir(os_name: str) -> Path:
    bazelisk_home = os.environ.get("BAZELISK_HOME")
    if bazelisk_home:
        return Path(bazelisk_home)
    home = Path.home()
    if os_name == "darwin":
        return home / "Library/Caches/bazelisk"
    if os_name == "windows":
        return home / "AppData/Local/bazelisk"
    xdg_cache = os.environ.get("XDG_CACHE_HOME")
    base = Path(xdg_cache) if xdg_cache else (home / ".cache")
    return base / "bazelisk"


def _clean_bazelisk_cache() -> None:
    """Removes partial Bazelisk cache dirs so setup-bazel does not cache them."""
    home = Path.home()
    xdg_cache = os.environ.get("XDG_CACHE_HOME")
    candidates = [
        (Path(xdg_cache) if xdg_cache else (home / ".cache")) / "bazelisk",
        home / "Library/Caches/bazelisk",
        home / "AppData/Local/bazelisk",
    ]
    bazelisk_home = os.environ.get("BAZELISK_HOME")
    if bazelisk_home:
        candidates.append(Path(bazelisk_home))
    for path in candidates:
        shutil.rmtree(path, ignore_errors=True)


def _add_to_path(bin_dir: Path) -> None:
    github_path = os.environ.get("GITHUB_PATH")
    if github_path:
        with Path(github_path).open("a", encoding="utf-8") as f:
            f.write(f"{bin_dir}\n")
    verified_download.prepend_to_path(bin_dir)


async def _setup_bazelisk(
    *,
    timeout: float = DOWNLOAD_TIMEOUT_SECONDS,
    max_attempts: int = MAX_ATTEMPTS,
    initial_delay: float = INITIAL_DELAY_SECONDS,
) -> None:
    os_name = verified_download.detect_os()
    arch_name = verified_download.detect_arch()
    ext = ".exe" if os_name == "windows" else ""
    key = f"{os_name}-{arch_name}"
    if key not in BAZELISK_URLS:
        raise RuntimeError(f"No Bazelisk URLs configured for {key}")
    sources = BAZELISK_URLS[key]
    cache_dir = _bazelisk_cache_dir(os_name)
    bin_dir = cache_dir / "bin"
    bazel_bin = bin_dir / f"bazel{ext}"
    bazelisk_bin = bin_dir / f"bazelisk{ext}"

    try:
        await verified_download.download_verified_file(
            bazel_bin,
            sources,
            executable=True,
            timeout=timeout,
            max_attempts=max_attempts,
            initial_delay=initial_delay,
        )
    except verified_download.DownloadError as exc:
        _clean_bazelisk_cache()
        raise verified_download.DownloadError(
            f"Failed to download Bazelisk after {max_attempts} attempts"
        ) from exc

    bazel_sha = verified_download.sha256_bytes(bazel_bin.read_bytes())
    if (
        not bazelisk_bin.is_file()
        or verified_download.sha256_bytes(bazelisk_bin.read_bytes()) != bazel_sha
    ):
        shutil.copy2(bazel_bin, bazelisk_bin)
        exec_bits = stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH
        bazelisk_bin.chmod(bazelisk_bin.stat().st_mode | exec_bits)
    _add_to_path(bin_dir)


async def _run_bazel_version(timeout: float = DOWNLOAD_TIMEOUT_SECONDS) -> bool:
    """Runs `bazel --version` with a bounded timeout (default 120s for Bazel fetch)."""
    bazel_exe = shutil.which("bazel", path=os.environ.get("PATH")) or "bazel"
    proc = await asyncio.create_subprocess_exec(
        bazel_exe,
        "--version",
        stdout=asyncio.subprocess.PIPE,
    )
    try:
        stdout, _ = await asyncio.wait_for(proc.communicate(), timeout=timeout)
    except asyncio.TimeoutError:
        proc.kill()
        await proc.communicate()
        return False
    if stdout:
        sys.stdout.write(stdout.decode("utf-8", errors="replace"))
        sys.stdout.flush()
    return proc.returncode == 0


async def _download_bazel(
    *,
    timeout: float = DOWNLOAD_TIMEOUT_SECONDS,
    max_attempts: int = MAX_ATTEMPTS,
    initial_delay: float = INITIAL_DELAY_SECONDS,
) -> None:
    delay = initial_delay
    for attempt in range(1, max_attempts + 1):
        if await _run_bazel_version(timeout=timeout):
            return

        if attempt < max_attempts:
            print(
                f"::warning::Failed to download Bazel "
                f"(attempt {attempt}/{max_attempts}); retrying in {delay:g}s...",
                flush=True,
            )
            await asyncio.sleep(delay)
            delay *= 2

    _clean_bazelisk_cache()
    raise verified_download.DownloadError(
        f"Failed to download Bazel after {max_attempts} attempts"
    )


async def ensure_bazel(
    *,
    reuse_existing_bazel: bool = False,
    timeout: float = DOWNLOAD_TIMEOUT_SECONDS,
    max_attempts: int = MAX_ATTEMPTS,
    initial_delay: float = INITIAL_DELAY_SECONDS,
) -> None:
    """Ensures Bazelisk and the configured Bazel binary are ready on PATH.

    Args:
        reuse_existing_bazel: When True and `bazel` is already on PATH, skip
            downloading Bazelisk and only pre-fetch the Bazel version with
            retries.
        timeout: Per-request / per-invocation timeout in seconds.
        max_attempts: Maximum retry attempts for downloads and `bazel --version`.
        initial_delay: Initial exponential backoff delay in seconds.
    """
    if not (reuse_existing_bazel and shutil.which("bazel")):
        await _setup_bazelisk(
            timeout=timeout,
            max_attempts=max_attempts,
            initial_delay=initial_delay,
        )
    await _download_bazel(
        timeout=timeout,
        max_attempts=max_attempts,
        initial_delay=initial_delay,
    )


async def main() -> None:
    try:
        await ensure_bazel(
            timeout=DOWNLOAD_TIMEOUT_SECONDS,
            max_attempts=MAX_ATTEMPTS,
            initial_delay=INITIAL_DELAY_SECONDS,
        )
    except verified_download.DownloadError as exc:
        print(f"::error::{exc}", flush=True)
        sys.exit(1)


if __name__ == "__main__":
    asyncio.run(main())
