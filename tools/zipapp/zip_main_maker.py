"""Creates the __main__.py for a zipapp by populating a template.

Usage:
    zip_main_maker.py zip_main_maker --template <file> --output <file>
        --hash_files_manifest <file> [--substitution KEY=VAL ...]

Input file format:
    `--hash_files_manifest` contains pipe-delimited `rf-*` / `symlink` lines.
"""

from __future__ import annotations

import argparse
import hashlib
import os
import sys
from collections.abc import Sequence

BLOCK_SIZE = 256 * 1024
_SUBCOMMAND = "zip_main_maker"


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


def create_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog=f"{sys.argv[0]} {_SUBCOMMAND}",
        fromfile_prefix_chars="@",
    )
    parser.add_argument("--template", required=True)
    parser.add_argument("--output", required=True)
    parser.add_argument("--substitution", action="append", default=[])
    parser.add_argument(
        "--hash_files_manifest",
        required=True,
        help="A file containing lines in rf-XXX formats (rf-empty, rf-file, rf-symlink, etc.)",
    )
    return parser


def compute_inputs_hash(manifest_path: str) -> str:
    h = hashlib.sha256()
    with open(manifest_path, "r", encoding="utf-8") as f:
        manifest_lines = f.read().splitlines()

    # Sort lines for determinism. Hash the paths (to capture structure) and the
    # content.
    for line in sorted(manifest_lines):
        type_, _, rest = line.partition("|")
        h.update(rest.encode("utf-8"))
        parts = rest.split("|")

        if type_ == "rf-empty":
            continue
        if type_ == "symlink":
            # The symlink path and the target it points to
            # are captured by hashing the entire line above.
            continue

        is_symlink_str = parts[0]
        path = parts[-1]

        if is_symlink_str == "-1":
            is_symlink = not os.path.exists(path)
        else:
            is_symlink = is_symlink_str == "1"

        if is_symlink:
            h.update(os.readlink(path).encode("utf-8"))
        else:
            with open(path, "rb") as f:
                while True:
                    chunk = f.read(BLOCK_SIZE)
                    if not chunk:
                        break
                    h.update(chunk)

    return h.hexdigest()


def expand_template(template_path: str, output_path: str, substitutions: dict) -> None:
    with open(template_path, "r", encoding="utf-8") as f:
        content = f.read()

    for key, val in substitutions.items():
        content = content.replace(key, val)

    with open(output_path, "w", encoding="utf-8") as f:
        f.write(content)


def main(argv: Sequence[str] | None = None) -> None:
    raw_args = sys.argv[1:] if argv is None else argv
    sub_args = _consume_subcommand(raw_args)
    parser = create_parser()
    args = parser.parse_args(sub_args)

    app_hash = compute_inputs_hash(args.hash_files_manifest)

    substitutions = {"%APP_HASH%": app_hash}
    for s in args.substitution:
        key, val = s.split("=", 1)
        substitutions[key] = val

    expand_template(args.template, args.output, substitutions)


if __name__ == "__main__":
    main()
