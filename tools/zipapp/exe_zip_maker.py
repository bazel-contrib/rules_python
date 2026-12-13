"""Builds a self-executable zipapp by prepending a hash-substituted preamble.

Usage:
    exe_zip_maker.py exe_zip_maker <preamble> <zip> <output>

Input file format:
    `<preamble>` is a launcher script containing `%ZIP_HASH%`, replaced with
    the SHA-256 hex digest of `<zip>`.
"""

from __future__ import annotations

import hashlib
import os
import shutil
import stat
import sys
from collections.abc import Sequence

BLOCK_SIZE = 256 * 1024
_SUBCOMMAND = "exe_zip_maker"


def _usage() -> str:
    return f"Usage: {sys.argv[0]} {_SUBCOMMAND} <preamble> <zip> <output>"


def _consume_subcommand(argv: Sequence[str]) -> list[str]:
    """Validate and strip the leading subcommand argument.

    Args:
        argv: Raw CLI arguments excluding `argv[0]`.

    Returns:
        Remaining arguments after the leading subcommand. Exits with code 0
        for help flags or code 1 for a missing or unknown subcommand.
    """
    usage = _usage()
    if not argv:
        print(usage, file=sys.stderr)
        sys.exit(1)
    subcommand = argv[0]
    if subcommand in ("-h", "--help", "help"):
        print(usage)
        sys.exit(0)
    if subcommand != _SUBCOMMAND:
        print(
            f"{_SUBCOMMAND}: error: unknown subcommand '{subcommand}'",
            file=sys.stderr,
        )
        print(usage, file=sys.stderr)
        sys.exit(1)
    return list(argv[1:])


def create_exe_zip(preamble_path, zip_path, output_path):
    sha256_hash = hashlib.sha256()
    with open(zip_path, "rb", buffering=BLOCK_SIZE) as f:
        for byte_block in iter(lambda: f.read(BLOCK_SIZE), b""):
            sha256_hash.update(byte_block)
    zip_hash = sha256_hash.hexdigest()

    with open(preamble_path, "rb") as f:
        preamble_content = f.read()

    preamble_content = preamble_content.replace(b"%ZIP_HASH%", zip_hash.encode("utf-8"))

    with open(output_path, "wb") as out_f:
        out_f.write(preamble_content)
        with open(zip_path, "rb") as zip_f:
            shutil.copyfileobj(zip_f, out_f, length=BLOCK_SIZE)

    st = os.stat(output_path)
    os.chmod(output_path, st.st_mode | stat.S_IEXEC)


def main(argv: Sequence[str] | None = None) -> None:
    raw_args = sys.argv[1:] if argv is None else argv
    args = _consume_subcommand(raw_args)
    if args in (["-h"], ["--help"]):
        print(_usage())
        sys.exit(0)
    if len(args) != 3:
        print(_usage(), file=sys.stderr)
        sys.exit(1)

    create_exe_zip(args[0], args[1], args[2])


if __name__ == "__main__":
    sys.exit(main())
