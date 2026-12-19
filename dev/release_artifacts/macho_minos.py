#!/usr/bin/env python3
"""Prints the minimum macOS version of a thin 64-bit Mach-O file, e.g. "11.0".

verify.sh uses it where `otool` isn't available, e.g. on Linux, which
cross-builds the macOS release artifacts. It reads LC_BUILD_VERSION, or
LC_VERSION_MIN_MACOSX for older files, and exits with an error if the file
isn't a little-endian 64-bit Mach-O file or has neither load command.

Usage: macho_minos.py FILE
"""

import struct
import sys

_MH_MAGIC_64 = 0xFEEDFACF
_LC_VERSION_MIN_MACOSX = 0x24
_LC_BUILD_VERSION = 0x32
# mach_header_64: magic, cputype, cpusubtype, filetype, ncmds, sizeofcmds,
# flags, reserved.
_HEADER = struct.Struct("<IiiIIIII")
# load_command: cmd, cmdsize.
_LOAD_COMMAND = struct.Struct("<II")


def _format_version(version: int) -> str:
    # xxxx.yy.zz, nibble-encoded as 0xXXXXYYZZ.
    major = version >> 16
    minor = (version >> 8) & 0xFF
    patch = version & 0xFF
    if patch:
        return f"{major}.{minor}.{patch}"
    return f"{major}.{minor}"


def minos(data: bytes) -> str:
    """Returns the minimum macOS version of a 64-bit Mach-O file."""
    magic, _, _, _, ncmds, _, _, _ = _HEADER.unpack_from(data, 0)
    if magic != _MH_MAGIC_64:
        raise ValueError(f"not a 64-bit little-endian Mach-O file: {magic:#x}")
    offset = _HEADER.size
    for _ in range(ncmds):
        cmd, cmdsize = _LOAD_COMMAND.unpack_from(data, offset)
        if cmd == _LC_BUILD_VERSION:
            # build_version_command: cmd, cmdsize, platform, minos, ...
            (version,) = struct.unpack_from("<I", data, offset + 12)
            return _format_version(version)
        if cmd == _LC_VERSION_MIN_MACOSX:
            # version_min_command: cmd, cmdsize, version, sdk.
            (version,) = struct.unpack_from("<I", data, offset + 8)
            return _format_version(version)
        offset += cmdsize
    raise ValueError("no LC_BUILD_VERSION or LC_VERSION_MIN_MACOSX load command")


def main() -> int:
    if len(sys.argv) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    with open(sys.argv[1], "rb") as f:
        data = f.read()
    try:
        print(minos(data))
    except (ValueError, struct.error) as e:
        print(f"{sys.argv[1]}: {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
