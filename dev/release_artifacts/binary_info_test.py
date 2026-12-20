"""Check binary_info.py with minimal ELF and Mach-O headers."""

import struct

import binary_info
import pytest

_PT_LOAD = 1
_PT_INTERP = 3


def _elf(machine, *, is_64=True, little=True, p_types=(), tail=b""):
    """Returns an ELF header and program headers of the given types."""
    order = "<" if little else ">"
    ident = b"\x7fELF" + bytes([2 if is_64 else 1, 1 if little else 2, 1])
    ident = ident.ljust(16, b"\x00")
    # e_type to e_shstrndx: e_entry, e_phoff and e_shoff are 8 bytes in
    # 64-bit files, and the program headers follow the ELF header.
    if is_64:
        fmt, ehsize, phentsize = "HHIQQQIHHHHHH", 64, 56
    else:
        fmt, ehsize, phentsize = "HHIIIIIHHHHHH", 52, 32
    fields = (2, machine, 1, 0, ehsize, 0, 0, ehsize, phentsize, len(p_types))
    header = ident + struct.pack(order + fmt, *fields, 0, 0, 0)
    phdrs = b""
    for p_type in p_types:
        phdrs += struct.pack(order + "I", p_type).ljust(phentsize, b"\x00")
    return header + phdrs + tail


def _macho(cputype, filetype=2):
    return struct.pack("<IiiIIIII", 0xFEEDFACF, cputype, 0, filetype, 0, 0, 0, 0)


@pytest.mark.parametrize(
    ("data", "expected"),
    [
        (_elf(183, p_types=(_PT_LOAD,)), "elf aarch64 static -"),
        (_elf(40, is_64=False, p_types=(_PT_LOAD,)), "elf arm static -"),
        (_elf(3, is_64=False, p_types=(_PT_LOAD,)), "elf i686 static -"),
        (_elf(21, p_types=(_PT_LOAD,)), "elf powerpc64le static -"),
        (_elf(243, p_types=(_PT_LOAD,)), "elf riscv64 static -"),
        (_elf(62, p_types=(_PT_LOAD, _PT_INTERP)), "elf x86_64 dynamic -"),
        (_macho(0x0100000C), "macho arm64 executable -"),
        (_macho(0x01000007, filetype=6), "macho x86_64 other -"),
    ],
)
def test_info(data, expected):
    assert binary_info.info(data) == expected


def test_big_endian_s390x_with_glibc_versions():
    # The version names are NUL-separated in .dynstr, so adjacent names share
    # a NUL; the newest version wins by number, not by string order.
    tail = b"\x00GLIBC_2.2\x00GLIBC_2.17\x00GLIBC_2.3.4\x00libc.so.6\x00"
    data = _elf(22, little=False, p_types=(_PT_INTERP,), tail=tail)

    assert binary_info.info(data) == "elf s390x dynamic 2.17"


def test_rejects_other_files():
    with pytest.raises(ValueError):
        binary_info.info(b"MZ\x90\x00" + b"\x00" * 60)
