"""Verification helpers for pre-built cross-platform release artifacts."""

from __future__ import annotations

import json
import os
import platform
import re
import shutil
import struct
import subprocess
from collections.abc import Mapping
from pathlib import Path

import generate_artifacts_manifest
import verify_elf

# LINT.IfChange(release_artifacts_env_var)
_ARTIFACTS_DIR_ENV_VAR = "RULES_PYTHON_RELEASE_ARTIFACTS_DIR"
# LINT.ThenChange(
#   //MODULE.bazel:release_artifacts_env_var,
#   //dev/buildkite/verify_release_artifacts.sh:release_artifacts_env_var,
# )

_PE_MAGIC = b"MZ"
_PE_SIGNATURE = b"PE\x00\x00"
_PE_OFFSET_POS = 0x3C

# Maps Windows Rust triple CPU prefixes to COFF Machine values.
# LINT.IfChange(verify_pe_machine_types)
_EXPECTED_PE_MACHINE: dict[str, int] = {
    # keep-sorted start
    "aarch64": 0xAA64,
    "i686": 0x014C,
    "x86_64": 0x8664,
    # keep-sorted end
}
# LINT.ThenChange(//dev/release_artifacts/verify.sh:verify_pe_machine_types)

# Both macOS release targets (aarch64-apple-darwin, x86_64-apple-darwin) are
# 64-bit little-endian Mach-O executables.
_MACHO_MAGIC_64_LE = b"\xcf\xfa\xed\xfe"
_MACHO_HEADER_64_SIZE = 32
_MACHO_MH_EXECUTE = 2
_MACHO_LC_VERSION_MIN_MACOSX = 0x24
_MACHO_LC_BUILD_VERSION = 0x32
_MACHO_PLATFORM_MACOS = 1

# Match the macOS 11.0 deployment target in release_files.bzl so release
# binaries stay runnable on older macOS hosts (Big Sur and newer).
# LINT.IfChange(macos_minimum_os)
_MAX_MACOS_MAJOR_VERSION = 11
# LINT.ThenChange(
#   //dev/release_artifacts/release_files.bzl:macos_minimum_os,
#   //dev/release_artifacts/verify.sh:macos_minimum_os,
# )

# Maps macOS Rust triple CPU prefixes to Mach-O cputype values.
_EXPECTED_MACHO_CPUTYPE: dict[str, int] = {
    # keep-sorted start
    "aarch64": 0x0100000C,
    "x86_64": 0x01000007,
    # keep-sorted end
}

# Maps (platform.system().lower(), platform.machine().lower()) to the release
# triple whose binary can execute directly on the current host.
_HOST_TRIPLE: dict[tuple[str, str], str] = {
    # keep-sorted start
    ("darwin", "aarch64"): "aarch64-apple-darwin",
    ("darwin", "amd64"): "x86_64-apple-darwin",
    ("darwin", "arm64"): "aarch64-apple-darwin",
    ("darwin", "x86_64"): "x86_64-apple-darwin",
    ("linux", "aarch64"): "aarch64-unknown-linux-musl",
    ("linux", "amd64"): "x86_64-unknown-linux-musl",
    ("linux", "arm64"): "aarch64-unknown-linux-musl",
    ("linux", "x86_64"): "x86_64-unknown-linux-musl",
    ("windows", "aarch64"): "aarch64-pc-windows-msvc",
    ("windows", "amd64"): "x86_64-pc-windows-msvc",
    ("windows", "arm64"): "aarch64-pc-windows-msvc",
    ("windows", "x86_64"): "x86_64-pc-windows-msvc",
    # keep-sorted end
}

# Finite timeout for running `<shrubbery> --help` on the host binary.
_HOST_EXEC_TIMEOUT_SECONDS = 30
_MANIFEST_BASE_URL = (
    "https://github.com/bazel-contrib/rules_python/releases/download/0.0.0"
)
_SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
_DEMARC_STDOUT_BEGIN = "=" * 20 + " STDOUT BEGIN " + "=" * 20
_DEMARC_STDOUT_END = "=" * 20 + " STDOUT END " + "=" * 20
_DEMARC_STDERR_BEGIN = "=" * 20 + " STDERR BEGIN " + "=" * 20
_DEMARC_STDERR_END = "=" * 20 + " STDERR END " + "=" * 20


# Release artifact stems and the constraint key each emits in the manifest.
# LINT.IfChange(release_artifacts_list)
_RELEASE_ARTIFACTS: dict[str, str] = {
    # keep-sorted start
    "shrubbery": "exec_compatible_with",
    "stage1_native_bootstrap_template": "target_compatible_with",
    # keep-sorted end
}
# LINT.ThenChange(
#   //dev/release_artifacts/BUILD.bazel:release_artifacts_list,
#   //dev/release_artifacts/generate_artifacts_manifest.py:release_artifacts_list,
# )


def artifact_filename(triple: str, artifact: str = "shrubbery") -> str:
    """Returns the release artifact basename for `artifact` and `triple`.

    Args:
        triple: Rust target triple (e.g. `x86_64-unknown-linux-musl`).
        artifact: Release artifact stem (defaults to `shrubbery`).

    Returns:
        Basename of the form `<artifact>-<triple>[.exe]`.
    """
    suffix = ".exe" if "-windows-" in triple else ""
    return f"{artifact}-{triple}{suffix}"


def expected_platforms(platforms_build_file: Path) -> set[str]:
    """Parses all platform names declared in `dev/platforms/BUILD.bazel`.

    Args:
        platforms_build_file: Path to `dev/platforms/BUILD.bazel`.

    Returns:
        Set of Rust target triples declared as `platform()` targets.
    """
    content = platforms_build_file.read_text(encoding="utf-8")
    platforms = re.findall(r'^platform\(\s*name = "([^"]+)",', content, re.MULTILINE)
    calls = re.findall(r"^platform\(", content, re.MULTILINE)
    if not platforms or len(platforms) != len(calls):
        raise ArtifactVerificationError(
            f"Failed to parse platform names from {platforms_build_file}"
        )
    return set(platforms)


def expected_artifact_filenames(platforms: set[str]) -> dict[str, str]:
    """Returns a mapping from expected release artifact filename to Rust triple.

    Args:
        platforms: Set of expected Rust target triples.

    Returns:
        Dict mapping `<artifact>-<triple>[.exe]` to its `<triple>`.
    """
    expected: dict[str, str] = {}
    for artifact in sorted(_RELEASE_ARTIFACTS):
        for triple in sorted(platforms):
            expected[artifact_filename(triple, artifact)] = triple
    return expected


def verify_pe(triple: str, path: Path) -> None:
    """Verifies that `path` is a Windows PE binary matching `triple`'s CPU.

    Args:
        triple: Windows Rust target triple (e.g. `x86_64-pc-windows-msvc`).
        path: Path to the PE binary to check.
    """
    cpu = triple.split("-", 1)[0]
    want_machine = _EXPECTED_PE_MACHINE.get(cpu)
    if want_machine is None:
        raise ArtifactVerificationError(f"{path}: no PE CPU check for {triple}")

    file_size = path.stat().st_size
    if file_size < _PE_OFFSET_POS + 4:
        raise ArtifactVerificationError(f"{path}: truncated PE header")

    with path.open("rb") as stream:
        if stream.read(2) != _PE_MAGIC:
            raise ArtifactVerificationError(f"{path}: not a PE file (missing MZ)")
        stream.seek(_PE_OFFSET_POS, os.SEEK_SET)
        (pe_offset,) = struct.unpack("<I", stream.read(4))
        if pe_offset + 6 > file_size:
            raise ArtifactVerificationError(f"{path}: truncated PE header")
        stream.seek(pe_offset, os.SEEK_SET)
        sig_and_machine = stream.read(6)

    if sig_and_machine[:4] != _PE_SIGNATURE:
        raise ArtifactVerificationError(f"{path}: invalid PE signature")
    (machine,) = struct.unpack("<H", sig_and_machine[4:6])
    if machine != want_machine:
        raise ArtifactVerificationError(
            f"{path}: PE machine type is 0x{machine:04x}, expected 0x{want_machine:04x}"
        )


def verify_macho(triple: str, path: Path) -> None:
    """Verifies that `path` is a 64-bit little-endian macOS Mach-O executable.

    Args:
        triple: macOS Rust target triple (e.g. `aarch64-apple-darwin`).
        path: Path to the Mach-O binary to check.
    """
    cpu = triple.split("-", 1)[0]
    want_cputype = _EXPECTED_MACHO_CPUTYPE.get(cpu)
    if want_cputype is None:
        raise ArtifactVerificationError(f"{path}: no Mach-O CPU check for {triple}")

    file_size = path.stat().st_size
    if file_size < _MACHO_HEADER_64_SIZE:
        raise ArtifactVerificationError(f"{path}: truncated Mach-O header")

    with path.open("rb") as stream:
        raw_magic = stream.read(4)
        if raw_magic != _MACHO_MAGIC_64_LE:
            raise ArtifactVerificationError(
                f"{path}: not a 64-bit little-endian Mach-O file"
            )

        (
            cputype,
            _cpusubtype,
            filetype,
            ncmds,
            sizeofcmds,
            _flags,
            _reserved,
        ) = struct.unpack("<7I", stream.read(_MACHO_HEADER_64_SIZE - 4))

        if cputype != want_cputype:
            raise ArtifactVerificationError(
                f"{path}: Mach-O cputype is 0x{cputype:08x}, "
                f"expected 0x{want_cputype:08x}"
            )
        if filetype != _MACHO_MH_EXECUTE:
            raise ArtifactVerificationError(
                f"{path}: not a Mach-O executable (filetype={filetype})"
            )
        if _MACHO_HEADER_64_SIZE + sizeofcmds > file_size:
            raise ArtifactVerificationError(f"{path}: truncated Mach-O load commands")

        cmds_bytes = stream.read(sizeofcmds)

    minos_packed = _find_macos_minos(cmds_bytes, ncmds, path)
    if minos_packed is None:
        raise ArtifactVerificationError(
            f"{path}: missing macOS minimum version load command"
        )
    major = (minos_packed >> 16) & 0xFFFF
    minor = (minos_packed >> 8) & 0xFF
    patch = minos_packed & 0xFF
    if major > _MAX_MACOS_MAJOR_VERSION:
        raise ArtifactVerificationError(
            f"{path}: requires macOS {major}.{minor}.{patch}; "
            f"expected {_MAX_MACOS_MAJOR_VERSION} or lower"
        )


def _find_macos_minos(
    cmds_bytes: bytes,
    ncmds: int,
    path: Path,
) -> int | None:
    """Scans Mach-O load commands for the packed macOS minimum OS version.

    Args:
        cmds_bytes: Raw bytes of all load commands following `mach_header_64`.
        ncmds: Number of load commands declared in the header.
        path: Binary path used in diagnostic error messages.

    Returns:
        Packed `XXXX.YY.ZZ` version word if found, otherwise `None`.
    """
    offset = 0
    total = len(cmds_bytes)
    for _ in range(ncmds):
        if offset + 8 > total:
            raise ArtifactVerificationError(f"{path}: truncated Mach-O load command")
        cmd, cmdsize = struct.unpack_from("<2I", cmds_bytes, offset)
        if cmdsize < 8 or offset + cmdsize > total:
            raise ArtifactVerificationError(
                f"{path}: invalid Mach-O load command size {cmdsize}"
            )
        if cmd == _MACHO_LC_BUILD_VERSION:
            if cmdsize < 24:
                raise ArtifactVerificationError(
                    f"{path}: truncated LC_BUILD_VERSION command"
                )
            platform_id, minos = struct.unpack_from("<2I", cmds_bytes, offset + 8)
            if platform_id == _MACHO_PLATFORM_MACOS:
                return minos
        elif cmd == _MACHO_LC_VERSION_MIN_MACOSX:
            if cmdsize < 16:
                raise ArtifactVerificationError(
                    f"{path}: truncated LC_VERSION_MIN_MACOSX command"
                )
            (version,) = struct.unpack_from("<I", cmds_bytes, offset + 8)
            return version
        offset += cmdsize
    return None


def verify_binary(triple: str, path: Path) -> None:
    """Verifies a release binary's format and CPU metadata for `triple`.

    Args:
        triple: Rust target triple for the binary.
        path: Path to the release binary.
    """
    if "-linux-" in triple:
        verify_elf.verify_elf(triple, path)
    elif "-windows-" in triple:
        verify_pe(triple, path)
    elif triple.endswith("-apple-darwin"):
        verify_macho(triple, path)
    else:
        raise ArtifactVerificationError(f"{path}: no binary checks for {triple}")


def verify_manifest_generation(
    artifacts_by_name: Mapping[str, Path],
    expected_triples: set[str],
    scratch_dir: Path,
) -> dict[str, dict[str, list[generate_artifacts_manifest.ArtifactEntry]]]:
    """Verifies manifest JSON and `.bzl` generation for `artifacts_by_name`.

    Args:
        artifacts_by_name: Mapping from logical artifact basename to binary
            path.
        expected_triples: Set of Rust target triples expected in the manifest.
        scratch_dir: Temporary directory used to stage symlinks for manifest
            generation.

    Returns:
        The generated manifest dictionary.
    """
    staging_dir = scratch_dir / "manifest_inputs"
    staging_dir.mkdir(parents=True, exist_ok=True)
    for name, src in sorted(artifacts_by_name.items()):
        link = staging_dir / name
        if link.exists() or link.is_symlink():
            link.unlink()
        link.symlink_to(src.resolve())

    manifest = generate_artifacts_manifest.generate_manifest(
        staging_dir,
        _MANIFEST_BASE_URL,
    )
    rendered_bzl = generate_artifacts_manifest.render_bzl(manifest)
    _, marker, embedded = rendered_bzl.partition('ARTIFACTS_MANIFEST_JSON = """')
    if not marker or not embedded.endswith('"""\n'):
        raise ArtifactVerificationError("Rendered artifacts_manifest.bzl is malformed")
    parsed_bzl = json.loads(embedded.removesuffix('"""\n'))
    if parsed_bzl != manifest:
        raise ArtifactVerificationError(
            "Rendered artifacts_manifest.bzl JSON does not match generated manifest"
        )

    for artifact, constraint_key in _RELEASE_ARTIFACTS.items():
        entries = manifest.get("artifacts", {}).get(artifact, [])
        expected_names = {
            generate_artifacts_manifest.entry_name(f"{artifact}-{triple}")
            for triple in expected_triples
        }
        actual_names = {entry["name"] for entry in entries}
        if actual_names != expected_names:
            missing = sorted(expected_names - actual_names)
            extra = sorted(actual_names - expected_names)
            raise ArtifactVerificationError(
                f"Manifest {artifact} entries mismatch "
                f"(missing={missing}, extra={extra})"
            )

        for entry in entries:
            if not _SHA256_RE.fullmatch(entry["sha256"]):
                raise ArtifactVerificationError(
                    f"Invalid sha256 for {entry['name']}: {entry['sha256']!r}"
                )
            if not entry["urls"]:
                raise ArtifactVerificationError(f"Empty urls for {entry['name']}")
            constraints = entry.get(constraint_key, [])
            if len(constraints) != 2 or not all(
                c.startswith("@platforms//") for c in constraints
            ):
                raise ArtifactVerificationError(
                    f"Unexpected {constraint_key} for {entry['name']}: {constraints!r}"
                )

    return manifest


def host_triple() -> str:
    """Returns the release Rust triple runnable on the current host.

    Returns:
        Matching Rust target triple from `_HOST_TRIPLE`.
    """
    system_name = platform.system().lower()
    machine_name = platform.machine().lower()
    triple = _HOST_TRIPLE.get((system_name, machine_name))
    if triple is None:
        raise ArtifactVerificationError(
            f"Unsupported host platform for smoke execution: "
            f"{system_name}/{machine_name}"
        )
    return triple


def verify_host_binary(
    binary_name: str,
    binary_path: Path,
    scratch_dir: Path,
) -> None:
    """Copies the host `shrubbery` binary, ensures `+x`, and runs `--help`.

    Args:
        binary_name: Logical artifact basename (preserves `.exe` on Windows
            even when `binary_path` is a resolved symlink target).
        binary_path: Path to the host platform's prebuilt `shrubbery` binary.
        scratch_dir: Writable directory where a runnable copy can be staged.
    """
    runnable = scratch_dir / "host_bin" / binary_name
    runnable.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(binary_path, runnable)
    if os.name == "posix":
        runnable.chmod(0o755)

    res = subprocess.run(
        [str(runnable), "--help"],
        capture_output=True,
        text=True,
        timeout=_HOST_EXEC_TIMEOUT_SECONDS,
        check=False,
    )
    if res.returncode != 0 or "Available subcommands:" not in res.stdout:
        raise ArtifactVerificationError(
            f"{binary_path} failed `--help` smoke check (exit {res.returncode}):\n"
            f"{_DEMARC_STDOUT_BEGIN}\n{res.stdout}\n{_DEMARC_STDOUT_END}\n"
            f"{_DEMARC_STDERR_BEGIN}\n{res.stderr}\n{_DEMARC_STDERR_END}"
        )


def verify_prebuilt_artifacts(
    artifacts_by_name: Mapping[str, Path],
    platforms_build_file: Path,
    scratch_dir: Path,
) -> None:
    """Runs all verification checks over a set of prebuilt release binaries.

    Args:
        artifacts_by_name: Mapping from logical artifact basename to file path.
        platforms_build_file: Path to `dev/platforms/BUILD.bazel`.
        scratch_dir: Writable temporary directory for staging and execution.
    """
    if not artifacts_by_name:
        raise ArtifactVerificationError(
            "No prebuilt release artifacts found in @prebuilt_release_artifacts. "
            f"Re-run with --repo_env={_ARTIFACTS_DIR_ENV_VAR}=/abs/path/to/release-artifacts"
        )

    platforms = expected_platforms(platforms_build_file)
    expected_files = expected_artifact_filenames(platforms)
    actual_names = set(artifacts_by_name)
    expected_names = set(expected_files)
    missing = sorted(expected_names - actual_names)
    unexpected = sorted(actual_names - expected_names)
    if missing or unexpected:
        parts = []
        if missing:
            parts.append(f"missing: {', '.join(missing)}")
        if unexpected:
            parts.append(f"unexpected: {', '.join(unexpected)}")
        raise ArtifactVerificationError(
            "Release artifact set mismatch (" + "; ".join(parts) + ")"
        )

    failures: list[str] = []
    for name in sorted(expected_files):
        triple = expected_files[name]
        path = artifacts_by_name[name]
        try:
            verify_binary(triple, path)
        except (
            ArtifactVerificationError,
            verify_elf.ElfVerificationError,
            OSError,
        ) as exc:
            failures.append(f"{name}: {exc}")
    if failures:
        raise ArtifactVerificationError(
            "Binary verification failed:\n" + "\n".join(failures)
        )

    verify_manifest_generation(artifacts_by_name, platforms, scratch_dir)

    host_name = artifact_filename(host_triple())
    verify_host_binary(host_name, artifacts_by_name[host_name], scratch_dir)


class ArtifactVerificationError(Exception):
    """Raised when prebuilt release artifacts fail verification checks."""
