#!/usr/bin/env python3
"""Verifies Linux ELF release binaries for CPU architecture and linking.

- `*-linux-musl*` binaries must be statically linked executables.
- `*-linux-gnu` binaries (e.g. `s390x-unknown-linux-gnu`) may link glibc
  dynamically, provided every `GLIBC_*` symbol version requirement in
  `DT_VERNEED` is `2.17` or older.

Parses ELF32/ELF64 headers directly with the Python standard library so
verification works on minimal Linux containers that do not install `file` or
`readelf`.

Usage: dev/release_artifacts/verify_elf.py -- TRIPLE PATH
"""

from __future__ import annotations

import argparse
import os
import re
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

_PT_LOAD = 1
_PT_DYNAMIC = 2
_PT_INTERP = 3

_DT_NULL = 0
_DT_NEEDED = 1
_DT_STRTAB = 5
_DT_STRSZ = 10
_DT_FLAGS_1 = 0x6FFFFFFB
_DT_VERNEED = 0x6FFFFFFE
_DT_VERNEEDNUM = 0x6FFFFFFF
_DF_1_PIE = 0x08000000

_VER_NEED_CURRENT = 1
_VERNEED_SIZE = 16
_VERNAUX_SIZE = 16

# LINT.IfChange(linux_max_glibc_version)
_MAX_GLIBC_VERSION = (2, 17)
# LINT.ThenChange(
#   //dev/platforms/cross/BUILD.bazel:linux_max_glibc_version,
#   //dev/platforms/cross/BUILD.bazel:linux_max_glibc_version_setting,
# )

_GLIBC_VERSION_RE = re.compile(r"^GLIBC_([0-9]+(?:\.[0-9]+)*)$")

# Maps the CPU prefix of a Linux Rust target triple to
# (EI_CLASS, EI_DATA, e_machine, human-readable CPU name).
# LINT.IfChange(release_artifact_cpus)
_EXPECTED_ELF: dict[str, tuple[int, int, int, str]] = {
    # keep-sorted start
    "aarch64": (_ELFCLASS64, _ELFDATA2LSB, 183, "ARM aarch64"),
    "armv7": (_ELFCLASS32, _ELFDATA2LSB, 40, "ARM"),
    "i686": (_ELFCLASS32, _ELFDATA2LSB, 3, "Intel 80386"),
    "powerpc64le": (_ELFCLASS64, _ELFDATA2LSB, 21, "64-bit PowerPC"),
    "riscv64gc": (_ELFCLASS64, _ELFDATA2LSB, 243, "UCB RISC-V"),
    "s390x": (_ELFCLASS64, _ELFDATA2MSB, 22, "IBM S/390"),
    "x86_64": (_ELFCLASS64, _ELFDATA2LSB, 62, "x86-64"),
    # keep-sorted end
}
# LINT.ThenChange(
#   //dev/release_artifacts/generate_artifacts_manifest.py:release_artifact_cpus,
#   //dev/release_artifacts/release_files.bzl:release_artifact_cpus,
#   //dev/release_artifacts/verify.sh:release_artifact_cpus,
# )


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
) -> _ProgramHeaders:
    """Scans program headers, collecting `PT_LOAD`, `PT_DYNAMIC`, and `PT_INTERP`.

    Args:
        stream: Open binary stream for the ELF file.
        path: Binary path used in diagnostic error messages.
        hdr: Parsed ELF header.
        file_size: Total size of the ELF file in bytes.

    Returns:
        Collected program header segments and interpreter flag.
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

    has_interp = False
    load_segments: list[tuple[int, int, int]] = []
    dynamic_segments: list[tuple[int, int]] = []
    phdr_prefix_size = struct.calcsize(phdr_prefix_fmt)
    for idx in range(hdr.e_phnum):
        stream.seek(hdr.e_phoff + idx * hdr.e_phentsize, os.SEEK_SET)
        phdr_bytes = stream.read(phdr_prefix_size)
        if len(phdr_bytes) < phdr_prefix_size:
            raise ElfVerificationError(f"{path}: truncated ELF program header")
        if hdr.ei_class == _ELFCLASS32:
            p_type, p_offset, p_vaddr, _paddr, p_filesz = struct.unpack(
                phdr_prefix_fmt, phdr_bytes
            )
        else:
            p_type, _flags, p_offset, p_vaddr, _paddr, p_filesz = struct.unpack(
                phdr_prefix_fmt, phdr_bytes
            )
        if p_type == _PT_INTERP:
            has_interp = True
        elif p_type == _PT_LOAD:
            load_segments.append((p_vaddr, p_offset, p_filesz))
        elif p_type == _PT_DYNAMIC:
            dynamic_segments.append((p_offset, p_filesz))

    return _ProgramHeaders(
        has_interp=has_interp,
        load_segments=load_segments,
        dynamic_segments=dynamic_segments,
    )


def _scan_dynamic_segments(
    stream: BinaryIO,
    path: Path,
    hdr: _ElfHeader,
    dynamic_segments: list[tuple[int, int]],
    file_size: int,
) -> _DynamicInfo:
    """Scans `PT_DYNAMIC` segments for linking flags and version-need tables.

    Args:
        stream: Open binary stream for the ELF file.
        path: Binary path used in diagnostic error messages.
        hdr: Parsed ELF header.
        dynamic_segments: List of `(p_offset, p_filesz)` `PT_DYNAMIC` ranges.
        file_size: Total size of the ELF file in bytes.

    Returns:
        Parsed dynamic section flags and string/verneed table addresses.
    """
    dyn_fmt = f"{hdr.endian}II" if hdr.ei_class == _ELFCLASS32 else f"{hdr.endian}QQ"
    dyn_size = struct.calcsize(dyn_fmt)
    has_needed = False
    has_df_1_pie = False
    strtab_vaddr: int | None = None
    strsz: int | None = None
    verneed_vaddr: int | None = None
    verneed_num = 0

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
                has_needed = True
            elif d_tag == _DT_FLAGS_1 and (d_val & _DF_1_PIE) != 0:
                has_df_1_pie = True
            elif d_tag == _DT_STRTAB:
                strtab_vaddr = d_val
            elif d_tag == _DT_STRSZ:
                strsz = d_val
            elif d_tag == _DT_VERNEED:
                verneed_vaddr = d_val
            elif d_tag == _DT_VERNEEDNUM:
                verneed_num = d_val

    return _DynamicInfo(
        has_needed=has_needed,
        has_df_1_pie=has_df_1_pie,
        strtab_vaddr=strtab_vaddr,
        strsz=strsz,
        verneed_vaddr=verneed_vaddr,
        verneed_num=verneed_num,
    )


def _vaddr_to_offset(
    load_segments: list[tuple[int, int, int]],
    vaddr: int,
    size: int,
    path: Path,
    label: str,
) -> int:
    """Translates a virtual address range into a file offset via `PT_LOAD`."""
    for p_vaddr, p_offset, p_filesz in load_segments:
        if p_vaddr <= vaddr and vaddr + size <= p_vaddr + p_filesz:
            return p_offset + (vaddr - p_vaddr)
    raise ElfVerificationError(
        f"{path}: {label} vaddr 0x{vaddr:x} (size {size}) not covered by PT_LOAD"
    )


def _read_c_string(strtab: bytes, offset: int, path: Path) -> str:
    """Reads a NUL-terminated UTF-8 string from `.dynstr` at `offset`."""
    if offset < 0 or offset >= len(strtab):
        raise ElfVerificationError(
            f"{path}: DT_VERNEED string offset {offset} out of range"
        )
    end = strtab.find(b"\x00", offset)
    if end == -1:
        raise ElfVerificationError(f"{path}: unterminated string in DT_STRTAB")
    return strtab[offset:end].decode("ascii", errors="replace")


def _version_exceeds(version: tuple[int, ...], limit: tuple[int, ...]) -> bool:
    """Returns True if numeric `version` is strictly newer than `limit`."""
    length = max(len(version), len(limit))
    padded_ver = version + (0,) * (length - len(version))
    padded_lim = limit + (0,) * (length - len(limit))
    return padded_ver > padded_lim


def _verify_glibc_versions(
    stream: BinaryIO,
    path: Path,
    hdr: _ElfHeader,
    phdrs: _ProgramHeaders,
    dyn: _DynamicInfo,
    file_size: int,
) -> None:
    """Verifies that all `DT_VERNEED` `GLIBC_*` requirements are `<= 2.17`."""
    if (
        dyn.strtab_vaddr is None
        or dyn.strsz is None
        or dyn.verneed_vaddr is None
        or dyn.verneed_num == 0
    ):
        raise ElfVerificationError(
            f"{path}: dynamically linked glibc binary is missing "
            "DT_VERNEED or DT_STRTAB"
        )

    strtab_offset = _vaddr_to_offset(
        phdrs.load_segments, dyn.strtab_vaddr, dyn.strsz, path, "DT_STRTAB"
    )
    if strtab_offset + dyn.strsz > file_size:
        raise ElfVerificationError(f"{path}: truncated DT_STRTAB")
    stream.seek(strtab_offset, os.SEEK_SET)
    strtab = stream.read(dyn.strsz)
    if len(strtab) < dyn.strsz:
        raise ElfVerificationError(f"{path}: truncated DT_STRTAB")

    vn_offset = _vaddr_to_offset(
        phdrs.load_segments, dyn.verneed_vaddr, _VERNEED_SIZE, path, "DT_VERNEED"
    )
    verneed_fmt = f"{hdr.endian}HHIII"
    vernaux_fmt = f"{hdr.endian}IHHII"
    max_limit_str = ".".join(str(part) for part in _MAX_GLIBC_VERSION)

    found_glibc = False
    for entry_idx in range(dyn.verneed_num):
        if vn_offset + _VERNEED_SIZE > file_size:
            raise ElfVerificationError(f"{path}: truncated DT_VERNEED entry")
        stream.seek(vn_offset, os.SEEK_SET)
        vn_version, vn_cnt, _vn_file, vn_aux, vn_next = struct.unpack(
            verneed_fmt, stream.read(_VERNEED_SIZE)
        )
        if vn_version != _VER_NEED_CURRENT:
            raise ElfVerificationError(
                f"{path}: unsupported Elf_Verneed version {vn_version}"
            )

        aux_offset = vn_offset + vn_aux
        for aux_idx in range(vn_cnt):
            if aux_offset + _VERNAUX_SIZE > file_size:
                raise ElfVerificationError(f"{path}: truncated DT_VERNEED aux entry")
            stream.seek(aux_offset, os.SEEK_SET)
            _vna_hash, _vna_flags, _vna_other, vna_name, vna_next = struct.unpack(
                vernaux_fmt, stream.read(_VERNAUX_SIZE)
            )
            ver_name = _read_c_string(strtab, vna_name, path)
            if ver_name.startswith("GLIBC_"):
                match = _GLIBC_VERSION_RE.fullmatch(ver_name)
                if not match:
                    raise ElfVerificationError(
                        f"{path}: unsupported glibc symbol version {ver_name!r}"
                    )
                found_glibc = True
                version = tuple(int(part) for part in match.group(1).split("."))
                if _version_exceeds(version, _MAX_GLIBC_VERSION):
                    raise ElfVerificationError(
                        f"{path}: requires {ver_name}; "
                        f"expected GLIBC_{max_limit_str} or older"
                    )
            if aux_idx + 1 < vn_cnt:
                if vna_next == 0:
                    raise ElfVerificationError(
                        f"{path}: truncated Elf_Vernaux chain in DT_VERNEED"
                    )
                aux_offset += vna_next

        if entry_idx + 1 < dyn.verneed_num:
            if vn_next == 0:
                raise ElfVerificationError(
                    f"{path}: truncated Elf_Verneed chain in DT_VERNEED"
                )
            vn_offset += vn_next

    if not found_glibc:
        raise ElfVerificationError(
            f"{path}: dynamically linked glibc binary has no GLIBC_* version "
            "entries in DT_VERNEED"
        )


def verify_elf(triple: str, path: Path) -> None:
    """Verifies that `path` is a valid ELF release executable for `triple`.

    Args:
        triple: Target Rust triple (e.g. `x86_64-unknown-linux-musl` or
            `s390x-unknown-linux-gnu`).
        path: Path to the ELF binary (symlinks are followed).
    """
    cpu_key = triple.split("-", 1)[0]
    expected = _EXPECTED_ELF.get(cpu_key)
    if expected is None:
        raise ElfVerificationError(f"{path}: no CPU check for {triple}")
    want_class, want_data, want_machine, cpu_name = expected

    if "-linux-musl" in triple:
        require_static = True
    elif triple.endswith("-linux-gnu"):
        require_static = False
    else:
        raise ElfVerificationError(f"{path}: unsupported Linux ABI for {triple}")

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

        phdrs = _scan_program_headers(stream, path, hdr, file_size)
        dyn = _scan_dynamic_segments(
            stream, path, hdr, phdrs.dynamic_segments, file_size
        )

        if require_static:
            if phdrs.has_interp:
                raise ElfVerificationError(
                    f"{path} isn't statically linked (has PT_INTERP)"
                )
            if dyn.has_needed:
                raise ElfVerificationError(
                    f"{path} isn't statically linked (has DT_NEEDED)"
                )
            if hdr.e_type == _ET_DYN and not dyn.has_df_1_pie:
                raise ElfVerificationError(
                    f"{path} isn't a static or static-pie executable "
                    "(ET_DYN without DF_1_PIE)"
                )
        else:
            if hdr.e_type == _ET_DYN and not (phdrs.has_interp or dyn.has_df_1_pie):
                raise ElfVerificationError(
                    f"{path} isn't an ELF executable "
                    "(ET_DYN without PT_INTERP or DF_1_PIE)"
                )
            if phdrs.has_interp or dyn.has_needed:
                _verify_glibc_versions(stream, path, hdr, phdrs, dyn, file_size)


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


class _ProgramHeaders(NamedTuple):
    has_interp: bool
    load_segments: list[tuple[int, int, int]]
    dynamic_segments: list[tuple[int, int]]


class _DynamicInfo(NamedTuple):
    has_needed: bool
    has_df_1_pie: bool
    strtab_vaddr: int | None
    strsz: int | None
    verneed_vaddr: int | None
    verneed_num: int


class ElfVerificationError(Exception):
    """Raised when a binary fails ELF architecture or linking checks."""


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
