"""Creates a zip archive from a pipe-delimited runfiles manifest.

Usage:
    zipper.py zipper <manifest> <output> [options]

Input file format:
    Line-oriented manifest using `regular|...`, `rf-empty|...`, `rf-file|...`,
    `rf-symlink|...`, `rf-root-symlink|...`, and `symlink|...` records.
"""

from __future__ import annotations

import argparse
import os
import posixpath
import shutil
import sys
import zipfile
from collections.abc import Sequence
from os.path import dirname

# Unix permission bit for symlink (S_IFLNK)
# S_IFLNK is usually 0o120000
S_IFLNK = 0o120000
_SUBCOMMAND = "zipper"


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


def unix_join(*parts):
    return "/".join(parts)


def _get_zip_runfiles_path(
    path, workspace_name, legacy_external_runfiles, runfiles_dir
):
    if legacy_external_runfiles and path.startswith("external/"):
        path = path[len("external/") :]
    elif path.startswith("../"):
        path = path[3:]
    else:
        path = unix_join(workspace_name, path)
    return unix_join(runfiles_dir, path)


def _parse_entry(
    line,
    line_idx,
    workspace_name,
    legacy_external_runfiles,
    runfiles_dir,
):
    line = line.strip()
    if not line:
        return None

    parts = line.split("|")
    type_ = parts[0]

    if type_ == "regular":
        _, is_symlink_str, zip_path, content_path = parts
    elif type_ == "rf-empty":
        _, runfile_path = parts
        zip_path = _get_zip_runfiles_path(
            runfile_path, workspace_name, legacy_external_runfiles, runfiles_dir
        )
        content_path = None  # Empty file
        is_symlink_str = "0"
    elif type_ == "rf-file":
        _, is_symlink_str, runfile_path, content_path = parts
        zip_path = _get_zip_runfiles_path(
            runfile_path, workspace_name, legacy_external_runfiles, runfiles_dir
        )
    elif type_ == "rf-symlink":
        _, is_symlink_str, runfile_path, content_path = parts
        zip_path = unix_join(runfiles_dir, workspace_name, runfile_path)
    elif type_ == "rf-root-symlink":
        _, is_symlink_str, runfile_path, content_path = parts
        zip_path = unix_join(runfiles_dir, runfile_path)
    elif type_ == "symlink":
        _, runfile_path, link_to_rf_path = parts
        zip_path = unix_join(runfiles_dir, runfile_path)
        link_to_rf_path = unix_join(runfiles_dir, link_to_rf_path)
        content_path = os.path.relpath(link_to_rf_path, start=dirname(zip_path))
        is_symlink_str = "2"
    else:
        raise ValueError(
            f"Error: Unknown entry type or invalid format at line {line_idx + 1}: {line}"
        )

    return type_, is_symlink_str, zip_path, content_path


def _link_packed_runfiles_symlinks(entries):
    """Turns runfiles symlinks to packed files into symlinks to the packed copy.

    A `runfiles.symlinks` or `runfiles.root_symlinks` entry whose content is
    also stored by a winning `rf-file` entry (e.g. a venv site-packages entry
    that points into a pip repo) becomes a relative symlink to that `rf-file`'s
    zip path, instead of a second copy of the content. It keeps the precedence
    of a regular entry, so a file at the same zip path still wins over it.

    Args:
        entries: Sorted `(type_, is_symlink_str, zip_path, content_path)`
            tuples, where `zip_path` is relative to the zip archive root and
            `content_path` is a filesystem path (or a symlink target relative
            to `dirname(zip_path)` for `"symlink"` entries).

    Returns:
        Updated entry tuples where matching runfiles symlink entries are
        replaced with `("packed-symlink", "2", zip_path, link)` tuples whose
        `link` target is relative to `posixpath.dirname(zip_path)` inside the
        zip archive.
    """
    seen_zip_paths = set()
    packed = {}
    for type_, _, zip_path, content_path in entries:
        normalized_zip_path = posixpath.normpath(normalize_zip_path(zip_path))
        if normalized_zip_path in seen_zip_paths:
            continue
        seen_zip_paths.add(normalized_zip_path)
        if type_ == "rf-file":
            packed.setdefault(content_path, normalized_zip_path)

    result = []
    for entry in entries:
        type_, _, zip_path, content_path = entry
        if type_ not in ("rf-symlink", "rf-root-symlink"):
            result.append(entry)
            continue
        target = packed.get(content_path)
        if target is None:
            result.append(entry)
            continue
        normalized_zip_path = posixpath.normpath(normalize_zip_path(zip_path))
        # A link at the target's own path would point to itself.
        if target == normalized_zip_path:
            result.append(entry)
            continue
        link = posixpath.relpath(target, start=posixpath.dirname(normalized_zip_path))
        result.append(("packed-symlink", "2", zip_path, link))
    return result


def read_manifest(
    manifest_path,
    workspace_name,
    legacy_external_runfiles,
    runfiles_dir,
    link_packed_runfiles_symlinks=False,
):
    with open(manifest_path, "r") as f:
        entries = []
        for line_idx, line in enumerate(f):
            try:
                entry = _parse_entry(
                    line,
                    line_idx,
                    workspace_name,
                    legacy_external_runfiles,
                    runfiles_dir,
                )
                if entry:
                    entries.append(entry)
            except ValueError as e:
                e.add_note(f"Error processing line {line_idx + 1}: {line.strip()}")
                raise

    # Sort symlink entries first so they have precedence.
    # Then sort by zip path
    entries.sort(key=lambda x: (x[2], 0 if x[0] == "symlink" else 1))

    if link_packed_runfiles_symlinks:
        entries = _link_packed_runfiles_symlinks(entries)

    return entries


def convert_symlink_target(path, platform_pathsep):
    """Converts the path a symlink points to the target-platform format.

    On Windows, relative symlinks must use backslashes.
    """
    if platform_pathsep == "/":
        # Convert Windows to Unix
        return path.replace("\\", platform_pathsep)
    else:
        # Convert Unix to Windows
        return path.replace("/", "\\")


# Zip files use forward slash for the entries, even on Windows
def normalize_zip_path(path):
    return path.replace("\\", "/")


def _source_symlink_target(content_path, is_symlink_str):
    if is_symlink_str == "1":
        return os.readlink(content_path)
    if is_symlink_str != "0" or not os.path.islink(content_path):
        return None

    target = os.readlink(content_path)
    if not os.path.isabs(target):
        return target

    # Bazel sandboxes expose regular inputs as absolute symlinks. Look through
    # that indirection to detect whether the original source is also a symlink.
    # Only a relative link can be kept: an absolute one points into this
    # machine's Bazel output base (e.g. the _solib links Bazel creates for shared
    # libraries) and would dangle wherever the zipapp runs, so store the file.
    if os.path.islink(target):
        source_target = os.readlink(target)
        if not os.path.isabs(source_target):
            return source_target
    return None


def _is_packed_link_target(zip_path, target, packed_zip_paths):
    """Tells whether a relative symlink at `zip_path` points to a packed entry."""
    link_dir = posixpath.dirname(posixpath.normpath(zip_path))
    resolved = posixpath.join(link_dir, normalize_zip_path(target))
    return posixpath.normpath(resolved) in packed_zip_paths


def _write_entry(zf, entry, compress_type, seen, platform_pathsep, packed_zip_paths):
    type_, is_symlink_str, zip_path, content_path = entry
    # Normalize slashes, otherwise the `seen` logic doesn't
    # work correctly.
    zip_path = normalize_zip_path(zip_path)
    if zip_path in seen:
        # This can occur because symlink entries have precedence
        # over non-symlink entries.
        return
    seen.add(zip_path)

    if type_ == "rf-empty":
        zi = zipfile.ZipInfo(zip_path)
        zi.date_time = (1980, 1, 1, 0, 0, 0)
        zi.create_system = 3  # Unix
        zi.compress_type = compress_type
        # Create empty file
        zi.external_attr = (0o644 & 0xFFFF) << 16
        zf.writestr(zi, "")
        return
    if type_ in ("symlink", "packed-symlink"):
        zi = zipfile.ZipInfo(zip_path)
        zi.date_time = (1980, 1, 1, 0, 0, 0)
        zi.create_system = 3  # Unix
        zi.compress_type = compress_type
        target = convert_symlink_target(content_path, platform_pathsep)
        # Set permissions to 777 for symlink (standard)
        zi.external_attr = (S_IFLNK | 0o777) << 16
        zf.writestr(zi, target)
        return

    if is_symlink_str == "-1":
        if not os.path.exists(content_path):
            is_symlink_str = "1"
        else:
            is_symlink_str = "0"

    symlink_target = _source_symlink_target(content_path, is_symlink_str)
    # A source symlink is kept only if its target is in the zip too, otherwise
    # it would dangle once extracted, so store the content it points to.
    if (
        symlink_target is not None
        and is_symlink_str != "1"
        and not _is_packed_link_target(zip_path, symlink_target, packed_zip_paths)
    ):
        symlink_target = None
    if symlink_target is not None:
        zi = zipfile.ZipInfo(zip_path)
        zi.date_time = (1980, 1, 1, 0, 0, 0)
        zi.create_system = 3  # Unix
        zi.compress_type = compress_type
        target = convert_symlink_target(symlink_target, platform_pathsep)
        # Set permissions to 777 for symlink (standard)
        zi.external_attr = (S_IFLNK | 0o777) << 16
        zf.writestr(zi, target)
    else:
        st = os.stat(content_path)
        zi = zipfile.ZipInfo(zip_path)
        zi.date_time = (1980, 1, 1, 0, 0, 0)
        zi.create_system = 3  # Unix
        zi.compress_type = compress_type
        # Preserve permissions, otherwise execute is dropped.
        zi.external_attr = (st.st_mode & 0xFFFF) << 16
        # Tell zipfile the size up front, so it uses ZIP64 for large files.
        zi.file_size = st.st_size
        with open(content_path, "rb") as src, zf.open(zi, "w") as dst:
            shutil.copyfileobj(src, dst)


def create_zip(
    *,
    manifest_path,
    output_zip,
    compress_level,
    workspace_name,
    legacy_external_runfiles,
    runfiles_dir,
    platform_pathsep,
    link_packed_runfiles_symlinks=False,
):
    compress_type = zipfile.ZIP_STORED if compress_level == 0 else zipfile.ZIP_DEFLATED
    zf_level = compress_level if compress_level != 0 else None

    entries = read_manifest(
        manifest_path,
        workspace_name,
        legacy_external_runfiles,
        runfiles_dir,
        link_packed_runfiles_symlinks,
    )

    packed_zip_paths = {
        posixpath.normpath(normalize_zip_path(entry[2])) for entry in entries
    }
    seen = set()
    with zipfile.ZipFile(
        output_zip, "w", compress_type, allowZip64=True, compresslevel=zf_level
    ) as zf:
        for entry in entries:
            _write_entry(
                zf, entry, compress_type, seen, platform_pathsep, packed_zip_paths
            )


def main(argv: Sequence[str] | None = None) -> None:
    raw_args = sys.argv[1:] if argv is None else argv
    sub_args = _consume_subcommand(raw_args)

    parser = argparse.ArgumentParser(
        prog=f"{sys.argv[0]} {_SUBCOMMAND}",
        description="Create a zip file from a manifest.",
    )
    parser.add_argument(
        "manifest",
        help="""
Path to the manifest file. Lines have one of the following formats:

1. `regular|is_symlink|zip_path|content_path`: This form stores the `zip_path`
   in the zip, whose content is taken from `content_path`

2. `rf-empty|runfile_path`: A  `runfiles.empty_filenames` value. The stored
   zip path is computed from `runfile_path`

3. `rf-file|is_symlink|runfile_path|content_path`: Store a file in
   the zip. The zip path is computed from `runfile_path`.

4. `rf-symlink|is_symlink|runfile_symlink_path|content_path`: Store a
   main-repo-relative path in the zip.

5. `rf-root-symlink|is_symlink|runfile_root_path|content_path`: Store a
   runfiles-root-relative path in the zip.

6. `symlink|runfile_root_path|link_to_path_rf_path`: Store a symlink that
   stores a relative path from `runfile_root_path` to `link_to_rf_path`

In all cases, `is_symlink` has the following values:
* `1` means it should be stored as a symlink whose value is read
  (using `readlink()`) from `content_path`.
* `0` means to store it as a regular file, read from `content_path`
* `-1` occurs with Bazel 7 (because it lacks `File.is_symlink`), which means
  to infer whether it's a symlink (files to be stored as symlinks can be
  determined by looking for symlinks that point to non-existent files).

For runfiles entries, they have `--runfiles-dir` prepended to their computed
zip path.

With `--link-packed-runfiles-symlinks=1`, an `rf-symlink` or
`rf-root-symlink` entry whose `content_path` is also stored by an `rf-file`
entry is stored as a relative symlink to that entry's zip path.

Compute `zip_path` from `runfile_path`: Computing the final zip path for
runfiles entries is a bit complicated, but boils down to computing what the
runfiles-root-relative path would be, with `--legacy-external-runfiles` taken
into account.
""",
    )
    parser.add_argument("output", help="Path to the output zip file.")
    parser.add_argument(
        "--compression",
        type=int,
        default=0,
        help="Compression level (0 for stored, others for deflated)",
    )
    parser.add_argument("--workspace-name", default="", help="Name of the workspace")
    parser.add_argument(
        "--legacy-external-runfiles",
        default="0",
        choices=["0", "1"],
        help="Whether to use legacy external runfiles behavior",
    )
    parser.add_argument(
        "--runfiles-dir", default="runfiles", help="Name of the runfiles directory"
    )
    parser.add_argument(
        "--target-platform-pathsep", help="The path separator for the target platform"
    )
    parser.add_argument(
        "--link-packed-runfiles-symlinks",
        default="0",
        choices=["0", "1"],
        help="Whether to store runfiles symlinks to packed files as symlinks",
    )
    args = parser.parse_args(sub_args)

    try:
        create_zip(
            manifest_path=args.manifest,
            output_zip=args.output,
            compress_level=args.compression,
            workspace_name=args.workspace_name,
            legacy_external_runfiles=args.legacy_external_runfiles == "1",
            runfiles_dir=args.runfiles_dir,
            platform_pathsep=args.target_platform_pathsep,
            link_packed_runfiles_symlinks=args.link_packed_runfiles_symlinks == "1",
        )
    except Exception as e:
        e.add_note(f"Error creating zip {args.output}")
        raise


if __name__ == "__main__":
    sys.exit(main())
