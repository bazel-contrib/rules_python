"""A utility for generating the output directory for `py_wheel_dist`.

Usage:
    py_wheel_dist.py py_wheel_dist --wheel <whl> --name_file <file> --output <dir>

Input file format:
    `--name_file` points to a UTF-8 file containing the wheel filename.
"""

from __future__ import annotations

import argparse
import shutil
import sys
from collections.abc import Sequence
from pathlib import Path

_SUBCOMMAND = "py_wheel_dist"


def _consume_subcommand(argv: Sequence[str]) -> list[str]:
    """Validate and strip the leading subcommand argument.

    Args:
        argv: Raw CLI arguments excluding `argv[0]`.

    Returns:
        Remaining arguments after the leading subcommand. Exits with code 0
        for help flags or code 1 for a missing or unknown subcommand.
    """
    prog = sys.argv[0]
    usage = f"Usage: {prog} {_SUBCOMMAND} [args...]"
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


def parse_args(argv: Sequence[str]) -> argparse.Namespace:
    """Parse command line arguments."""
    parser = argparse.ArgumentParser(prog=f"{sys.argv[0]} {_SUBCOMMAND}")

    parser.add_argument(
        "--wheel", type=Path, required=True, help="The path to a wheel."
    )
    parser.add_argument(
        "--name_file",
        type=Path,
        required=True,
        help="A file containing the sanitized name of the wheel.",
    )
    parser.add_argument(
        "--output",
        type=Path,
        required=True,
        help="The output location to copy the wheel to.",
    )

    return parser.parse_args(argv)


def main(argv: Sequence[str] | None = None) -> None:
    """The main entrypoint."""
    raw_args = sys.argv[1:] if argv is None else argv
    args = parse_args(_consume_subcommand(raw_args))

    wheel_name = args.name_file.read_text(encoding="utf-8").strip()
    args.output.mkdir(exist_ok=True, parents=True)
    shutil.copyfile(args.wheel, args.output / wheel_name)


if __name__ == "__main__":
    main()
