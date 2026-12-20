#!/usr/bin/env python3
"""Prints the format, CPU and linking of an ELF or 64-bit Mach-O file.

verify.sh uses it instead of `file` and `strings`, which the Buildkite agents
don't have. It prints one line with four fields:

    FORMAT CPU LINKING GLIBC

- FORMAT is "elf" or "macho".
- CPU is e.g. "aarch64", "arm", "i686", "powerpc64le", "riscv64", "s390x" or
  "x86_64" for ELF files, and "arm64" or "x86_64" for Mach-O files.
- LINKING is "static" for ELF files without a program interpreter (static and
  static-pie), "dynamic" for other ELF files, and "executable" or "other" for
  Mach-O files.
- GLIBC is the newest GLIBC_x.y symbol version that the file names, or "-".

Usage: binary_info.py FILE
"""

import re
import struct
import sys

# e_machine values of the ELF CPUs of the release artifacts.
_ELF_CPUS = {
    3: "i686",
    21: "powerpc64",
    22: "s390x",
    40: "arm",
    62: "x86_64",
    183: "aarch64",
    243: "riscv64",
}
_PT_INTERP = 3

# cputype values of the Mach-O CPUs of the release artifacts.
_MACHO_CPUS = {
    0x01000007: "x86_64",
    0x0100000C: "arm64",
}
_MH_MAGIC_64 = 0xFEEDFACF
_MH_EXECUTE = 2

_GLIBC = re.compile(rb"(?<=\x00)GLIBC_([0-9]+(?:\.[0-9]+)*)(?=\x00)")


def _glibc(data: bytes) -> str:
    """Returns the newest GLIBC_x.y version named in the file, or "-"."""
    newest = None
    for match in _GLIBC.finditer(data):
        version = tuple(int(part) for part in match.group(1).split(b"."))
        if newest is None or version > newest:
            newest = version
    if newest is None:
        return "-"
    return ".".join(str(part) for part in newest)


def _elf(data: bytes) -> tuple[str, str, str]:
    is_64 = data[4] == 2
    order = "<" if data[5] == 1 else ">"
    (machine,) = struct.unpack_from(order + "H", data, 18)
    cpu = _ELF_CPUS.get(machine, f"elf-machine-{machine}")
    if cpu == "powerpc64" and order == "<":
        cpu = "powerpc64le"
    if is_64:
        (phoff,) = struct.unpack_from(order + "Q", data, 32)
        phentsize, phnum = struct.unpack_from(order + "HH", data, 54)
    else:
        (phoff,) = struct.unpack_from(order + "I", data, 28)
        phentsize, phnum = struct.unpack_from(order + "HH", data, 42)
    linking = "static"
    for i in range(phnum):
        (p_type,) = struct.unpack_from(order + "I", data, phoff + i * phentsize)
        if p_type == _PT_INTERP:
            linking = "dynamic"
            break
    return cpu, linking, _glibc(data)


def _macho(data: bytes) -> tuple[str, str, str]:
    _, cputype, _, filetype = struct.unpack_from("<IiiI", data, 0)
    cpu = _MACHO_CPUS.get(cputype, f"macho-cputype-{cputype:#x}")
    linking = "executable" if filetype == _MH_EXECUTE else "other"
    return cpu, linking, "-"


def info(data: bytes) -> str:
    """Returns the FORMAT CPU LINKING GLIBC line of an ELF or Mach-O file."""
    if data[:4] == b"\x7fELF":
        return "elf {} {} {}".format(*_elf(data))
    if len(data) >= 4 and struct.unpack_from("<I", data, 0)[0] == _MH_MAGIC_64:
        return "macho {} {} {}".format(*_macho(data))
    raise ValueError("not an ELF or a little-endian 64-bit Mach-O file")


def main() -> int:
    if len(sys.argv) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    with open(sys.argv[1], "rb") as f:
        data = f.read()
    try:
        print(info(data))
    except (ValueError, struct.error, IndexError) as e:
        print(f"{sys.argv[1]}: {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
