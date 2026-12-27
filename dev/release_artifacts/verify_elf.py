#!/usr/bin/env python3
"""Verifies that a Linux ELF release binary is statically linked for its CPU.

Parses ELF32/ELF64 headers directly with the Python standard library so
verification works on minimal Linux containers that do not install `file` or
`readelf`.

Usage: dev/release_artifacts/verify_elf.py -- TRIPLE PATH
"""

from __future__ import annotations

import argparse
import os
import struct
import sys
from pathlib import Path
from typing import BinaryIO, NamedTuple

_ELF_MAGIC = b"\x7fELF"
_ELFCLASS32 = 1
_ELFCLASS64 = 2
_ELFDATA2LSB = 1
_ELFDATA2MSB = 2

_ET_EXEC = 2
_ET_DYN = 3
_PN_XNUM = 0xFFFF

_PT_DYNAMIC = 2
_PT_INTERP = 3

_DT_NULL = 0
_DT_NEEDED = 1
_DT_FLAGS_1 = 0x6FFFFFFB
_DF_1_PIE = 0x08000000

# Maps the CPU prefix of a Linux Rust target triple to
# (EI_CLASS, EI_DATA, e_machine, human-readable CPU name).
_EXPECTED_ELF: dict[str, tuple[int, int, int, str]] = {
    # keep-sorted start
    "aarch64": (_ELFCLASS64, _ELFDATA2LSB, 183, "ARM aarch64"),
    "armv7": (_ELFCLASS32, _ELFDATA2LSB, 40, "ARM"),
    "i686": (_ELFCLASS32, _ELFDATA2LSB, 3, "Intel 80386"),
    "powerpc64le": (_ELFCLASS64, _ELFDATA2LSB, 21, "64-bit PowerPC"),
    "riscv64gc": (_ELFCLASS64, _ELFDATA2LSB, 243, "UCB RISC-V"),
    "x86_64": (_ELFCLASS64, _ELFDATA2LSB, 62, "x86-64"),
    # keep-sorted end
}


def _read_elf_header(stream: BinaryIO, path: Path) -> _ElfHeader:
    """Reads and validates the fixed ELF32/ELF64 file header.

    Args:
        stream: Open binary stream positioned at byte 0 of the ELF file.
        path: Binary path used in diagnostic error messages.

    Returns:
        Parsed ELF header fields needed for architecture and segment checks.
    """
    e_ident = stream.read(16)
    if len(e_ident) < 16 or e_ident[:4] != _ELF_MAGIC:
        raise ElfVerificationError(f"{path}: not an ELF file")

    ei_class = e_ident[4]
    ei_data = e_ident[5]
    if ei_class not in (_ELFCLASS32, _ELFCLASS64):
        raise ElfVerificationError(f"{path}: unsupported ELF class {ei_class}")
    if ei_data not in (_ELFDATA2LSB, _ELFDATA2MSB):
        raise ElfVerificationError(f"{path}: unsupported ELF endianness {ei_data}")

    endian = "<" if ei_data == _ELFDATA2LSB else ">"
    ehdr_fmt = (
        f"{endian}HHIIIIIHHH" if ei_class == _ELFCLASS32 else f"{endian}HHIQQQIHHH"
    )
    ehdr_size = struct.calcsize(ehdr_fmt)
    ehdr_bytes = stream.read(ehdr_size)
    if len(ehdr_bytes) < ehdr_size:
        raise ElfVerificationError(f"{path}: truncated ELF header")

    (
        e_type,
        e_machine,
        _e_version,
        _e_entry,
        e_phoff,
        _e_shoff,
        _e_flags,
        _e_ehsize,
        e_phentsize,
        e_phnum,
    ) = struct.unpack(ehdr_fmt, ehdr_bytes)

    return _ElfHeader(
        ei_class=ei_class,
        ei_data=ei_data,
        endian=endian,
        e_type=e_type,
        e_machine=e_machine,
        e_phoff=e_phoff,
        e_phentsize=e_phentsize,
        e_phnum=e_phnum,
    )


def _scan_program_headers(
    stream: BinaryIO,
    path: Path,
    hdr: _ElfHeader,
    file_size: int,
) -> list[tuple[int, int]]:
    """Scans program headers, rejecting `PT_INTERP` and returning `PT_DYNAMIC` ranges.

    Args:
        stream: Open binary stream for the ELF file.
        path: Binary path used in diagnostic error messages.
        hdr: Parsed ELF header.
        file_size: Total size of the ELF file in bytes.

    Returns:
        List of `(p_offset, p_filesz)` tuples for every `PT_DYNAMIC` segment.
    """
    if hdr.ei_class == _ELFCLASS32:
        min_phdr_size = 32
        phdr_prefix_fmt = f"{hdr.endian}IIIII"
    else:
        min_phdr_size = 56
        phdr_prefix_fmt = f"{hdr.endian}IIQQQQ"

    if hdr.e_phnum == 0 or hdr.e_phnum == _PN_XNUM or hdr.e_phentsize < min_phdr_size:
        raise ElfVerificationError(
            f"{path}: invalid ELF program header table "
            f"(e_phnum={hdr.e_phnum}, e_phentsize={hdr.e_phentsize})"
        )

    if hdr.e_phoff + hdr.e_phnum * hdr.e_phentsize > file_size:
        raise ElfVerificationError(f"{path}: truncated ELF program headers")

    dynamic_segments: list[tuple[int, int]] = []
    phdr_prefix_size = struct.calcsize(phdr_prefix_fmt)
    for idx in range(hdr.e_phnum):
        stream.seek(hdr.e_phoff + idx * hdr.e_phentsize, os.SEEK_SET)
        phdr_bytes = stream.read(phdr_prefix_size)
        if len(phdr_bytes) < phdr_prefix_size:
            raise ElfVerificationError(f"{path}: truncated ELF program header")
        if hdr.ei_class == _ELFCLASS32:
            p_type, p_offset, _vaddr, _paddr, p_filesz = struct.unpack(
                phdr_prefix_fmt, phdr_bytes
            )
        else:
            p_type, _flags, p_offset, _vaddr, _paddr, p_filesz = struct.unpack(
                phdr_prefix_fmt, phdr_bytes
            )
        if p_type == _PT_INTERP:
            raise ElfVerificationError(
                f"{path} isn't statically linked (has PT_INTERP)"
            )
        if p_type == _PT_DYNAMIC:
            dynamic_segments.append((p_offset, p_filesz))

    return dynamic_segments


def _scan_dynamic_segments(
    stream: BinaryIO,
    path: Path,
    hdr: _ElfHeader,
    dynamic_segments: list[tuple[int, int]],
    file_size: int,
) -> bool:
    """Scans `PT_DYNAMIC` segments, rejecting `DT_NEEDED` and detecting `DF_1_PIE`.

    Args:
        stream: Open binary stream for the ELF file.
        path: Binary path used in diagnostic error messages.
        hdr: Parsed ELF header.
        dynamic_segments: List of `(p_offset, p_filesz)` `PT_DYNAMIC` ranges.
        file_size: Total size of the ELF file in bytes.

    Returns:
        True if any dynamic entry sets `DF_1_PIE` in `DT_FLAGS_1`.
    """
    dyn_fmt = f"{hdr.endian}II" if hdr.ei_class == _ELFCLASS32 else f"{hdr.endian}QQ"
    dyn_size = struct.calcsize(dyn_fmt)
    has_df_1_pie = False

    for p_offset, p_filesz in dynamic_segments:
        if p_offset + p_filesz > file_size:
            raise ElfVerificationError(f"{path}: truncated PT_DYNAMIC segment")
        stream.seek(p_offset, os.SEEK_SET)
        remaining = p_filesz
        while remaining >= dyn_size:
            entry_bytes = stream.read(dyn_size)
            if len(entry_bytes) < dyn_size:
                raise ElfVerificationError(f"{path}: truncated PT_DYNAMIC entry")
            remaining -= dyn_size
            d_tag, d_val = struct.unpack(dyn_fmt, entry_bytes)
            if d_tag == _DT_NULL:
                break
            if d_tag == _DT_NEEDED:
                raise ElfVerificationError(
                    f"{path} isn't statically linked (has DT_NEEDED)"
                )
            if d_tag == _DT_FLAGS_1 and (d_val & _DF_1_PIE) != 0:
                has_df_1_pie = True

    return has_df_1_pie


def verify_elf(triple: str, path: Path) -> None:
    """Verifies that `path` is a statically linked ELF executable for `triple`.

    Args:
        triple: Target Rust triple (e.g. `x86_64-unknown-linux-musl`).
        path: Path to the ELF binary (symlinks are followed).
    """
    cpu_key = triple.split("-", 1)[0]
    expected = _EXPECTED_ELF.get(cpu_key)
    if expected is None:
        raise ElfVerificationError(f"{path}: no CPU check for {triple}")
    want_class, want_data, want_machine, cpu_name = expected

    file_size = path.stat().st_size
    with path.open("rb") as stream:
        hdr = _read_elf_header(stream, path)
        if (hdr.ei_class, hdr.ei_data, hdr.e_machine) != (
            want_class,
            want_data,
            want_machine,
        ):
            raise ElfVerificationError(
                f"{path} isn't for {cpu_name}: "
                f"class={hdr.ei_class}, data={hdr.ei_data}, "
                f"e_machine={hdr.e_machine} "
                f"(expected class={want_class}, data={want_data}, "
                f"e_machine={want_machine})"
            )

        if hdr.e_type not in (_ET_EXEC, _ET_DYN):
            raise ElfVerificationError(
                f"{path} isn't an ELF executable (e_type={hdr.e_type})"
            )

        dynamic_segments = _scan_program_headers(stream, path, hdr, file_size)
        has_df_1_pie = _scan_dynamic_segments(
            stream, path, hdr, dynamic_segments, file_size
        )

    if hdr.e_type == _ET_DYN and not has_df_1_pie:
        raise ElfVerificationError(
            f"{path} isn't a static or static-pie executable (ET_DYN without DF_1_PIE)"
        )


def _parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("triple", help="Linux Rust target triple to check against.")
    parser.add_argument("path", type=Path, help="Path to the ELF binary to verify.")
    return parser.parse_args(argv)


class _ElfHeader(NamedTuple):
    ei_class: int
    ei_data: int
    endian: str
    e_type: int
    e_machine: int
    e_phoff: int
    e_phentsize: int
    e_phnum: int


class ElfVerificationError(Exception):
    """Raised when a binary fails ELF architecture or static-linking checks."""


def main(argv: list[str]) -> int:
    args = _parse_args(argv)
    try:
        verify_elf(args.triple, args.path)
    except ElfVerificationError as exc:
        print(f"::error::{exc}")
        return 1
    except OSError as exc:
        print(f"::error::{args.path}: cannot read ELF binary: {exc}")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
