"""Unit tests for dev/release_artifacts/verify_artifacts.py."""

from __future__ import annotations

import os
import platform
import struct
from pathlib import Path
from unittest import mock

import bazel_runfiles
import pytest
import verify_artifacts

_LINUX_ELF_SPECS: dict[str, tuple[int, int, int]] = {
    # keep-sorted start
    "aarch64-unknown-linux-musl": (2, 1, 183),
    "armv7-unknown-linux-musleabihf": (1, 1, 40),
    "i686-unknown-linux-musl": (1, 1, 3),
    "powerpc64le-unknown-linux-musl": (2, 1, 21),
    "riscv64gc-unknown-linux-musl": (2, 1, 243),
    "s390x-unknown-linux-gnu": (2, 2, 22),
    "x86_64-unknown-linux-musl": (2, 1, 62),
    # keep-sorted end
}

_WINDOWS_PE_SPECS: dict[str, int] = {
    # keep-sorted start
    "aarch64-pc-windows-gnullvm": 0xAA64,
    "i686-pc-windows-msvc": 0x014C,
    "x86_64-pc-windows-gnullvm": 0x8664,
    # keep-sorted end
}

_MACOS_MACHO_SPECS: dict[str, int] = {
    # keep-sorted start
    "aarch64-apple-darwin": 0x0100000C,
    "x86_64-apple-darwin": 0x01000007,
    # keep-sorted end
}


def _make_elf(
    ei_class: int,
    ei_data: int,
    e_machine: int,
    *,
    glibc_version: str | None = None,
) -> bytes:
    """Builds a minimal static or dynamic-glibc ELF executable."""
    endian = "<" if ei_data == 1 else ">"
    e_ident = bytes([0x7F, ord("E"), ord("L"), ord("F"), ei_class, ei_data, 1]) + (
        b"\x00" * 9
    )
    if glibc_version is not None:
        ehsize, phentsize = 64, 56
        base_vaddr = 0x1000000
        strtab = b"\x00libc.so.6\x00" + glibc_version.encode("ascii") + b"\x00"
        file_name_off = 1
        ver_name_off = 1 + len(b"libc.so.6\x00")
        verneed = struct.pack(
            f"{endian}HHIII", 1, 1, file_name_off, 16, 0
        ) + struct.pack(f"{endian}IHHII", 0, 0, 2, ver_name_off, 0)
        phnum = 3  # PT_LOAD, PT_INTERP, PT_DYNAMIC
        strtab_off = ehsize + phnum * phentsize
        verneed_off = strtab_off + len(strtab)
        dyn_entries = (
            (1, file_name_off),  # DT_NEEDED
            (5, base_vaddr + strtab_off),  # DT_STRTAB
            (10, len(strtab)),  # DT_STRSZ
            (0x6FFFFFFE, base_vaddr + verneed_off),  # DT_VERNEED
            (0x6FFFFFFF, 1),  # DT_VERNEEDNUM
            (0, 0),  # DT_NULL
        )
        dyn_bytes = b"".join(struct.pack(f"{endian}QQ", t, v) for t, v in dyn_entries)
        dyn_off = verneed_off + len(verneed)
        total_size = dyn_off + len(dyn_bytes)
        header = e_ident + struct.pack(
            f"{endian}HHIQQQIHHHHHH",
            2,
            e_machine,
            1,
            0,
            ehsize,
            0,
            0,
            ehsize,
            phentsize,
            phnum,
            0,
            0,
            0,
        )
        phdrs = b"".join(
            [
                struct.pack(
                    f"{endian}IIQQQQQQ",
                    1,
                    0,
                    0,
                    base_vaddr,
                    base_vaddr,
                    total_size,
                    total_size,
                    0,
                ),
                struct.pack(f"{endian}IIQQQQQQ", 3, 0, 0, 0, 0, 0, 0, 0),
                struct.pack(
                    f"{endian}IIQQQQQQ",
                    2,
                    0,
                    dyn_off,
                    base_vaddr + dyn_off,
                    base_vaddr + dyn_off,
                    len(dyn_bytes),
                    len(dyn_bytes),
                    0,
                ),
            ]
        )
        return header + phdrs + strtab + verneed + dyn_bytes
    if ei_class == 1:
        ehsize, phentsize = 52, 32
        header = e_ident + struct.pack(
            f"{endian}HHIIIIIHHHHHH",
            2,
            e_machine,
            1,
            0,
            ehsize,
            0,
            0,
            ehsize,
            phentsize,
            1,
            0,
            0,
            0,
        )
        phdr = struct.pack(f"{endian}IIIIIIII", 1, 0, 0, 0, ehsize, ehsize, 0, 0)
    else:
        ehsize, phentsize = 64, 56
        header = e_ident + struct.pack(
            f"{endian}HHIQQQIHHHHHH",
            2,
            e_machine,
            1,
            0,
            ehsize,
            0,
            0,
            ehsize,
            phentsize,
            1,
            0,
            0,
            0,
        )
        phdr = struct.pack(f"{endian}IIQQQQQQ", 1, 0, 0, 0, 0, ehsize, ehsize, 0)
    return header + phdr


def _make_pe(machine: int, *, signature: bytes = b"PE\x00\x00") -> bytes:
    """Builds a minimal Windows PE header with the given COFF machine type."""
    pe_offset = 0x80
    dos_header = bytearray(pe_offset)
    dos_header[0:2] = b"MZ"
    struct.pack_into("<I", dos_header, 0x3C, pe_offset)
    return bytes(dos_header) + signature + struct.pack("<H", machine)


def _pack_macos_version(major: int, minor: int = 0, patch: int = 0) -> int:
    return (major << 16) | (minor << 8) | patch


def _make_macho_64(
    cputype: int,
    load_commands: list[bytes],
    *,
    filetype: int = 2,
    endian: str = "<",
) -> bytes:
    """Builds a minimal 64-bit Mach-O binary with the given load commands."""
    magic = b"\xcf\xfa\xed\xfe" if endian == "<" else b"\xfe\xed\xfa\xcf"
    cmds_blob = b"".join(load_commands)
    header = magic + struct.pack(
        f"{endian}7I",
        cputype,
        0,
        filetype,
        len(load_commands),
        len(cmds_blob),
        0,
        0,
    )
    return header + cmds_blob


def _lc_build_version(
    major: int,
    *,
    minor: int = 0,
    platform_id: int = 1,
    endian: str = "<",
) -> bytes:
    minos = _pack_macos_version(major, minor)
    return struct.pack(f"{endian}6I", 0x32, 24, platform_id, minos, minos, 0)


def _lc_version_min_macosx(
    major: int,
    *,
    minor: int = 0,
    endian: str = "<",
) -> bytes:
    version = _pack_macos_version(major, minor)
    return struct.pack(f"{endian}4I", 0x24, 16, version, version)


def _valid_binary_bytes(triple: str) -> bytes:
    if triple in _LINUX_ELF_SPECS:
        ei_class, ei_data, e_machine = _LINUX_ELF_SPECS[triple]
        glibc_version = "GLIBC_2.16" if triple.endswith("-linux-gnu") else None
        return _make_elf(ei_class, ei_data, e_machine, glibc_version=glibc_version)
    if triple in _WINDOWS_PE_SPECS:
        return _make_pe(_WINDOWS_PE_SPECS[triple])
    if triple in _MACOS_MACHO_SPECS:
        return _make_macho_64(
            _MACOS_MACHO_SPECS[triple], [_lc_build_version(11, minor=0)]
        )
    raise AssertionError(f"Unhandled triple in test helper: {triple}")


def _platform_build_files() -> tuple[Path, Path]:
    rf = bazel_runfiles.CreateOrRaise()
    return (
        (rf.root() / "rules_python/dev/platforms/BUILD.bazel").resolve(),
        (rf.root() / "rules_python/dev/platforms/cross/BUILD.bazel").resolve(),
    )


def _write_all_platform_artifacts(
    tmp_path: Path,
    platforms_build_file: Path,
    cross_platforms_build_file: Path,
) -> dict[str, Path]:
    platforms = verify_artifacts.expected_platforms(
        platforms_build_file,
        cross_platforms_build_file,
    )
    expected_files = verify_artifacts.expected_artifact_filenames(platforms)
    artifacts_dir = tmp_path / "artifacts"
    artifacts_dir.mkdir(parents=True, exist_ok=True)
    result: dict[str, Path] = {}
    for name, triple in expected_files.items():
        path = artifacts_dir / name
        path.write_bytes(_valid_binary_bytes(triple))
        result[name] = path
    return result


@pytest.mark.parametrize(
    ("triple", "machine"),
    [
        ("aarch64-pc-windows-gnullvm", 0xAA64),
        ("aarch64-pc-windows-msvc", 0xAA64),
        ("i686-pc-windows-msvc", 0x014C),
        ("x86_64-pc-windows-gnullvm", 0x8664),
        ("x86_64-pc-windows-msvc", 0x8664),
    ],
)
def test_pe_accepts_valid_architectures(
    tmp_path: Path,
    triple: str,
    machine: int,
) -> None:
    candidate = tmp_path / f"shrubbery-{triple}.exe"
    candidate.write_bytes(_make_pe(machine))
    verify_artifacts.verify_pe(triple, candidate)


@pytest.mark.parametrize(
    ("triple", "payload", "match"),
    [
        ("x86_64-pc-windows-msvc", b"short", "truncated PE header"),
        ("x86_64-pc-windows-msvc", b"NO" + (b"\x00" * 64), "missing MZ"),
        (
            "x86_64-pc-windows-msvc",
            _make_pe(0x8664, signature=b"BAD\x00"),
            "invalid PE signature",
        ),
        ("x86_64-pc-windows-msvc", _make_pe(0x014C), "0x014c, expected 0x8664"),
        ("mips-pc-windows-msvc", _make_pe(0x8664), "no PE CPU check"),
    ],
)
def test_pe_rejects_invalid_binaries(
    tmp_path: Path,
    triple: str,
    payload: bytes,
    match: str,
) -> None:
    candidate = tmp_path / "bad.exe"
    candidate.write_bytes(payload)
    with pytest.raises(verify_artifacts.ArtifactVerificationError, match=match):
        verify_artifacts.verify_pe(triple, candidate)


@pytest.mark.parametrize(
    ("triple", "cputype", "cmds"),
    [
        ("aarch64-apple-darwin", 0x0100000C, [_lc_build_version(11, minor=0)]),
        ("x86_64-apple-darwin", 0x01000007, [_lc_build_version(10, minor=15)]),
        ("x86_64-apple-darwin", 0x01000007, [_lc_version_min_macosx(10, minor=15)]),
        (
            "aarch64-apple-darwin",
            0x0100000C,
            [struct.pack("<2I", 0x19, 8), _lc_build_version(11, minor=0)],
        ),
    ],
)
def test_macho_accepts_valid_binaries(
    tmp_path: Path,
    triple: str,
    cputype: int,
    cmds: list[bytes],
) -> None:
    candidate = tmp_path / f"shrubbery-{triple}"
    candidate.write_bytes(_make_macho_64(cputype, cmds))
    verify_artifacts.verify_macho(triple, candidate)


@pytest.mark.parametrize(
    ("triple", "payload", "match"),
    [
        ("aarch64-apple-darwin", b"short", "truncated Mach-O header"),
        (
            "aarch64-apple-darwin",
            b"not-macho" + (b"\x00" * 32),
            "not a 64-bit little-endian Mach-O",
        ),
        (
            "aarch64-apple-darwin",
            _make_macho_64(
                0x0100000C, [_lc_build_version(11, minor=0, endian=">")], endian=">"
            ),
            "not a 64-bit little-endian Mach-O",
        ),
        (
            "aarch64-apple-darwin",
            _make_macho_64(0x01000007, [_lc_build_version(11)]),
            "0x01000007, expected 0x0100000c",
        ),
        (
            "aarch64-apple-darwin",
            _make_macho_64(0x0100000C, [_lc_build_version(11)], filetype=6),
            "not a Mach-O executable",
        ),
        (
            "aarch64-apple-darwin",
            _make_macho_64(0x0100000C, [_lc_build_version(12, minor=1)]),
            "requires macOS 12.1.0; expected 11 or lower",
        ),
        (
            "aarch64-apple-darwin",
            _make_macho_64(0x0100000C, [_lc_build_version(11, platform_id=2)]),
            "missing macOS minimum version",
        ),
        (
            "aarch64-apple-darwin",
            _make_macho_64(0x0100000C, []),
            "missing macOS minimum version",
        ),
        (
            "aarch64-apple-darwin",
            _make_macho_64(0x0100000C, [struct.pack("<2I", 0x32, 4)]),
            "invalid Mach-O load command size",
        ),
        ("ppc-apple-darwin", b"\x00" * 32, "no Mach-O CPU check"),
    ],
)
def test_macho_rejects_invalid_binaries(
    tmp_path: Path,
    triple: str,
    payload: bytes,
    match: str,
) -> None:
    candidate = tmp_path / "bad-macho"
    candidate.write_bytes(payload)
    with pytest.raises(verify_artifacts.ArtifactVerificationError, match=match):
        verify_artifacts.verify_macho(triple, candidate)


def test_host_binary_success_and_failure(tmp_path: Path) -> None:
    if os.name == "nt":
        good_name = "shrubbery-good.bat"
        bad_name = "shrubbery-bad.bat"
        good_script = "@echo off\necho Available subcommands:\n"
        bad_script = "@echo off\necho boom 1>&2\nexit /b 2\n"
    else:
        good_name = "shrubbery-good"
        bad_name = "shrubbery-bad"
        good_script = "#!/bin/sh\necho 'Available subcommands:'\n"
        bad_script = "#!/bin/sh\necho 'boom' >&2\nexit 2\n"

    # Use a non-matching source filename to verify logical binary_name is
    # preserved when staging the runnable copy.
    good = tmp_path / "blob_good"
    good.write_text(good_script, encoding="utf-8")
    bad = tmp_path / "blob_bad"
    bad.write_text(bad_script, encoding="utf-8")
    if os.name == "posix":
        good.chmod(0o644)
        bad.chmod(0o644)

    scratch_good = tmp_path / "scratch_good"
    verify_artifacts.verify_host_binary(good_name, good, scratch_good)
    assert (scratch_good / "host_bin" / good_name).exists()

    with pytest.raises(verify_artifacts.ArtifactVerificationError) as exc_info:
        verify_artifacts.verify_host_binary(bad_name, bad, tmp_path / "scratch_bad")
    err = str(exc_info.value)
    assert "exit 2" in err
    assert "==================== STDOUT BEGIN ====================" in err
    assert "==================== STDERR BEGIN ====================" in err
    assert "boom" in err


def test_host_triple_mapping_and_unsupported_platform() -> None:
    with mock.patch.object(platform, "system", return_value="Linux"):
        with mock.patch.object(platform, "machine", return_value="s390x"):
            assert verify_artifacts.host_triple() == "s390x-unknown-linux-gnu"

    with mock.patch.object(platform, "system", return_value="Windows"):
        with mock.patch.object(platform, "machine", return_value="AMD64"):
            assert verify_artifacts.host_triple() == "x86_64-pc-windows-gnullvm"

    with mock.patch.object(platform, "system", return_value="Linux"):
        with mock.patch.object(platform, "machine", return_value="mips64"):
            with pytest.raises(
                verify_artifacts.ArtifactVerificationError,
                match="Unsupported host platform for smoke execution: linux/mips64",
            ):
                verify_artifacts.host_triple()


def test_main_cli(tmp_path: Path, capsys: pytest.CaptureFixture[str]) -> None:
    macho = tmp_path / "shrubbery-aarch64-apple-darwin"
    macho.write_bytes(_valid_binary_bytes("aarch64-apple-darwin"))
    assert verify_artifacts.main(["--", "aarch64-apple-darwin", str(macho)]) == 0
    assert capsys.readouterr().out == ""

    pe = tmp_path / "shrubbery-x86_64-pc-windows-gnullvm.exe"
    pe.write_bytes(_valid_binary_bytes("x86_64-pc-windows-gnullvm"))
    assert verify_artifacts.main(["--", "x86_64-pc-windows-gnullvm", str(pe)]) == 0
    assert capsys.readouterr().out == ""

    bad = tmp_path / "bad"
    bad.write_bytes(b"corrupt")
    assert verify_artifacts.main(["--", "aarch64-apple-darwin", str(bad)]) == 1
    assert "::error::" in capsys.readouterr().out

    missing = tmp_path / "missing"
    assert verify_artifacts.main(["--", "aarch64-apple-darwin", str(missing)]) == 1
    assert "cannot read binary" in capsys.readouterr().out


def test_prebuilt_artifacts_end_to_end(tmp_path: Path) -> None:
    platforms_build_file, cross_platforms_build_file = _platform_build_files()
    artifacts = _write_all_platform_artifacts(
        tmp_path,
        platforms_build_file,
        cross_platforms_build_file,
    )
    assert "shrubbery-s390x-unknown-linux-gnu" in artifacts
    assert "shrubbery-x86_64-pc-windows-gnullvm.exe" in artifacts
    assert "shrubbery-aarch64-pc-windows-gnullvm.exe" in artifacts
    assert "shrubbery-i686-pc-windows-msvc.exe" in artifacts
    assert "shrubbery-x86_64-pc-windows-msvc.exe" not in artifacts

    with mock.patch.object(
        verify_artifacts,
        "verify_host_binary",
        autospec=True,
    ) as mock_host_exec:
        verify_artifacts.verify_prebuilt_artifacts(
            artifacts,
            platforms_build_file,
            cross_platforms_build_file,
            tmp_path / "scratch",
        )

    expected_host_name = verify_artifacts.artifact_filename(
        verify_artifacts.host_triple()
    )
    mock_host_exec.assert_called_once_with(
        expected_host_name,
        artifacts[expected_host_name],
        tmp_path / "scratch",
    )


def test_prebuilt_artifacts_symlinked_targets_preserve_names(tmp_path: Path) -> None:
    platforms_build_file, cross_platforms_build_file = _platform_build_files()
    platforms = verify_artifacts.expected_platforms(
        platforms_build_file,
        cross_platforms_build_file,
    )
    expected_files = verify_artifacts.expected_artifact_filenames(platforms)

    blobs_dir = tmp_path / "blobs"
    blobs_dir.mkdir()
    artifacts_by_name: dict[str, Path] = {}
    for idx, (name, triple) in enumerate(sorted(expected_files.items())):
        blob = blobs_dir / f"blob_{idx}"
        blob.write_bytes(_valid_binary_bytes(triple))
        artifacts_by_name[name] = blob

    with mock.patch.object(
        verify_artifacts,
        "verify_host_binary",
        autospec=True,
    ) as mock_host_exec:
        verify_artifacts.verify_prebuilt_artifacts(
            artifacts_by_name,
            platforms_build_file,
            cross_platforms_build_file,
            tmp_path / "scratch",
        )

    expected_host_name = verify_artifacts.artifact_filename(
        verify_artifacts.host_triple()
    )
    mock_host_exec.assert_called_once_with(
        expected_host_name,
        artifacts_by_name[expected_host_name],
        tmp_path / "scratch",
    )


def test_prebuilt_artifacts_error_cases(tmp_path: Path) -> None:
    platforms_build_file, cross_platforms_build_file = _platform_build_files()

    with pytest.raises(
        verify_artifacts.ArtifactVerificationError,
        match="--repo_env=RULES_PYTHON_RELEASE_ARTIFACTS_DIR=",
    ):
        verify_artifacts.verify_prebuilt_artifacts(
            {},
            platforms_build_file,
            cross_platforms_build_file,
            tmp_path / "empty",
        )

    artifacts = _write_all_platform_artifacts(
        tmp_path,
        platforms_build_file,
        cross_platforms_build_file,
    )
    missing_one = dict(artifacts)
    missing_one.pop("shrubbery-aarch64-apple-darwin")
    with pytest.raises(
        verify_artifacts.ArtifactVerificationError,
        match="missing: shrubbery-aarch64-apple-darwin",
    ):
        verify_artifacts.verify_prebuilt_artifacts(
            missing_one,
            platforms_build_file,
            cross_platforms_build_file,
            tmp_path / "missing",
        )

    extra_one = dict(artifacts)
    extra_file = tmp_path / "artifacts/shrubbery-extra"
    extra_file.write_bytes(b"extra")
    extra_one["shrubbery-extra"] = extra_file
    with pytest.raises(
        verify_artifacts.ArtifactVerificationError,
        match="unexpected: shrubbery-extra",
    ):
        verify_artifacts.verify_prebuilt_artifacts(
            extra_one,
            platforms_build_file,
            cross_platforms_build_file,
            tmp_path / "extra",
        )

    # Corrupt multiple binaries and confirm all failures are reported sorted.
    artifacts["shrubbery-aarch64-apple-darwin"].write_bytes(b"corrupt")
    artifacts["shrubbery-s390x-unknown-linux-gnu"].write_bytes(b"corrupt")
    artifacts["shrubbery-x86_64-pc-windows-gnullvm.exe"].write_bytes(b"corrupt")
    with pytest.raises(verify_artifacts.ArtifactVerificationError) as exc_info:
        verify_artifacts.verify_prebuilt_artifacts(
            artifacts,
            platforms_build_file,
            cross_platforms_build_file,
            tmp_path / "corrupt",
        )
    msg = str(exc_info.value)
    assert "shrubbery-aarch64-apple-darwin" in msg
    assert "shrubbery-s390x-unknown-linux-gnu" in msg
    assert "shrubbery-x86_64-pc-windows-gnullvm.exe" in msg
