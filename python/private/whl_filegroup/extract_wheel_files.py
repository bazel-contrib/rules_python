"""Extract files from a wheel's RECORD.

Usage:
    extract_wheel_files.py extract_wheel_files <wheel> <out_dir> [regex_pattern]

Input file format:
    A `.whl` zip archive containing one `.dist-info/RECORD` CSV file.
"""

from __future__ import annotations

import csv
import re
import sys
import zipfile
from collections.abc import Iterable, Sequence
from pathlib import Path

WhlRecord = Iterable[str]
_SUBCOMMAND = "extract_wheel_files"


def _usage() -> str:
    return f"Usage: {sys.argv[0]} {_SUBCOMMAND} <wheel> <out_dir> [regex_pattern]"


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


def get_record(whl_path: Path) -> WhlRecord:
    try:
        zipf = zipfile.ZipFile(whl_path)
    except zipfile.BadZipFile as ex:
        raise RuntimeError(f"{whl_path} is not a valid zip file") from ex
    files = zipf.namelist()
    try:
        (record_file,) = [name for name in files if name.endswith(".dist-info/RECORD")]
    except ValueError:
        raise RuntimeError(f"{whl_path} doesn't contain exactly one .dist-info/RECORD")
    record_lines = zipf.read(record_file).decode().splitlines()
    return (row[0] for row in csv.reader(record_lines))


def get_files(whl_record: WhlRecord, regex_pattern: str) -> list[str]:
    """Get files in a wheel that match a regex pattern."""
    p = re.compile(regex_pattern)
    return [filepath for filepath in whl_record if re.match(p, filepath)]


def extract_files(whl_path: Path, files: Iterable[str], outdir: Path) -> None:
    """Extract files from whl_path to outdir."""
    zipf = zipfile.ZipFile(whl_path)
    for file in files:
        zipf.extract(file, outdir)


def main(argv: Sequence[str] | None = None) -> None:
    raw_args = sys.argv[1:] if argv is None else argv
    args = _consume_subcommand(raw_args)
    if "-h" in args or "--help" in args:
        print(_usage())
        sys.exit(0)
    if len(args) not in {2, 3}:
        print(_usage(), file=sys.stderr)
        sys.exit(1)

    whl_path = Path(args[0]).resolve()
    outdir = Path(args[1])
    regex_pattern = args[2] if len(args) == 3 else ""

    whl_record = get_record(whl_path)
    files = get_files(whl_record, regex_pattern)
    extract_files(whl_path, files, outdir)


if __name__ == "__main__":
    main()
