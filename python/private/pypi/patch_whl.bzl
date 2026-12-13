# Copyright 2023 The Bazel Authors. All rights reserved.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#    http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

"""A small utility to patch a file in the repository context natively.

This replaces the previous approach that depended on running Python to
repack patched wheels. Instead, after extracting and patching, we fix
the RECORD file natively in Starlark and repack using Bazel's zipper
(falling back to system zip when paths cannot be passed to zipper).
"""

load("//python/private:repo_utils.bzl", "repo_utils")
load(":parse_whl_name.bzl", "parse_whl_name")
load(":version_eq.bzl", "version_eq")

_DUMMY_SHA256 = "sha256=0"

_RECORD_EXCLUDES = {
    "INSTALLER": None,
    "RECORD": None,
    "RECORD.jws": None,
    "RECORD.p7s": None,
    "REQUESTED": None,
}

def patched_whl_name(original_whl_name):
    """Return the new filename to output the patched wheel.

    Args:
        original_whl_name: {type}`str` the whl name of the original file.

    Returns:
        {type}`str` an output name to write the patched wheel to.
    """
    parsed_whl = parse_whl_name(original_whl_name)
    version = parsed_whl.version
    suffix = "patched"
    if "+" in version:
        version = "{}.{}".format(version, suffix)
    else:
        version = "{}+{}".format(version, suffix)

    return "{distribution}-{version}-{python_tag}-{abi_tag}-{platform_tag}.whl".format(
        distribution = parsed_whl.distribution,
        version = version,
        python_tag = parsed_whl.python_tag,
        abi_tag = parsed_whl.abi_tag,
        platform_tag = parsed_whl.platform_tag,
    )

def get_whl_patches(whl_patches, filename):
    """Select the patches that apply to a wheel filename.

    Args:
        whl_patches: Patch labels mapped to JSON-encoded args with the strip
            level (`patch_strip`) and the wheel file names (`whls`) or the
            package versions (`versions`, `*` for all versions) that the patch
            applies to. The versions are compared with the PEP 440 `==`
            semantics, so `1.2` matches `1.2.0` and `1.2.0+local`. The
            `order` is the position of a patch among the package overrides.
        filename: The wheel filename to match.

    Returns:
        A dictionary of matching patch labels mapped to strip levels, in the
        order that they are applied in: the file overrides first and then
        the package overrides, where a patch is applied once.
    """
    patches = {}
    whl_version = None
    by_version = []
    for patch_file, json_args in whl_patches.items():
        patch_dst = json.decode(json_args)
        if filename in patch_dst.get("whls", []):
            patches[patch_file] = patch_dst["patch_strip"]

        versions = patch_dst.get("versions", [])
        if not versions or patch_file in patches:
            continue

        if whl_version == None:
            whl_version = parse_whl_name(filename).version
        if "*" in versions or [v for v in versions if version_eq(whl_version, v)]:
            by_version.append((patch_dst.get("order", 0), patch_file, patch_dst["patch_strip"]))

    # The file overrides go first, in the order of the dict, then the package
    # overrides in their own order.
    for _, patch_file, patch_strip in sorted(by_version):
        patches[patch_file] = patch_strip
    return patches

def patch_whl(rctx, *, whl_path, patches):
    """Patch a whl file and repack it natively.

    The wheel is extracted, patched, missing RECORD entries are added
    with dummy sha256 and size values, and finally the wheel is
    repacked using Bazel's zipper (falling back to system zip when paths
    cannot be passed to zipper).

    Args:
        rctx: repository_ctx
        whl_path: The whl file name to be patched.
        patches: a label-keyed-int dict that has the patch files as keys and
            the patch_strip as the value.

    Returns:
        value of the repackaging action.
    """
    whl_input = rctx.path(whl_path)

    # An empty version is a development build, which is treated as the latest.
    bazel_version = (99999, 99999)
    if native.bazel_version:
        major, minor = native.bazel_version.split(".")[:2]
        bazel_version = (int(major), int(minor))

    repo_utils.extract(
        rctx,
        archive = whl_input,
        # Extracting `.whl` files requires Bazel 8.3.0 and the extracted files
        # need their permissions fixed before Bazel 8.6.0.
        supports_whl_extraction = bazel_version >= (8, 3),
        extract_needs_chmod = bazel_version < (8, 6),
    )

    if not patches:
        fail("Trying to patch wheel without any patches")

    for patch_file, patch_strip in patches.items():
        rctx.patch(patch_file, strip = patch_strip)

    _fix_record(rctx)

    whl_patched = patched_whl_name(whl_input.basename)

    rctx.delete(whl_input)
    _repack_whl(rctx, output = whl_patched)

    return rctx.path(whl_patched)

def _fix_record(rctx):
    """Add missing file entries to RECORD with dummy sha256 and file size."""
    for entry in rctx.path(".").readdir():
        if not entry.basename.endswith(".dist-info"):
            continue

        record_path = entry.get_child("RECORD")
        if not record_path.exists:
            continue

        all_files = _collect_files(rctx)
        record_rel = repo_utils.repo_root_relative_path(rctx, record_path)

        new_content = fix_record_content(
            record_content = rctx.read(record_path),
            all_files = all_files,
            record_rel = record_rel,
        )
        if new_content != None:
            rctx.file(record_path, new_content)

def fix_record_content(record_content, all_files, record_rel):
    """Add missing file entries to RECORD content with dummy sha256 and size.

    Args:
        record_content: {type}`str` The existing RECORD file content.
        all_files: {type}`dict[str, bool]` All files in the directory, keys
            are repo-root-relative paths.
        record_rel: {type}`str` The repo-root-relative path to the RECORD file.

    Returns:
        {type}`str | None` The new RECORD content if entries were added,
        or None if no changes were needed.
    """
    has_trailing_newline = record_content.endswith("\n")
    lines = record_content.split("\n")

    is_all_quoted = True
    has_content = False
    existing = {}
    for line in lines:
        stripped = line.strip()
        if not stripped:
            continue
        has_content = True
        if not stripped.startswith('"'):
            is_all_quoted = False
        parts = stripped.split(",")
        if len(parts) >= 1:
            fname = parts[0].strip('"')
            existing[fname] = True

    if not has_content:
        is_all_quoted = False

    existing[record_rel] = True

    added = []
    for fpath in sorted(all_files.keys()):
        if fpath in existing:
            continue
        basename = fpath.split("/")[-1] if "/" in fpath else fpath
        if basename in _RECORD_EXCLUDES:
            continue
        if fpath.endswith(".whl"):
            continue
        added.append(fpath)

    if not added:
        return None

    new_lines = list(lines)
    if not has_trailing_newline:
        new_lines.append("")
    if is_all_quoted:
        for fpath in added:
            new_lines.append('"{file}",{sha256},0'.format(
                file = fpath,
                sha256 = _DUMMY_SHA256,
            ))
    else:
        for fpath in added:
            new_lines.append("{file},{sha256},0".format(
                file = fpath,
                sha256 = _DUMMY_SHA256,
            ))
    new_lines.append("")

    return "\n".join(new_lines)

def _collect_files(rctx):
    """Collect all file paths relative to the repo root (iterative)."""
    result = {}
    paths = [(rctx.path("."), "")]
    for _ in range(10000000):
        if not paths:
            break
        path, prefix = paths.pop()
        for entry in path.readdir():
            rel = prefix + "/" + entry.basename if prefix else entry.basename
            if entry.is_dir:
                paths.append((entry, rel))
            else:
                result[rel] = True
    return result

def _repack_whl(rctx, *, output):
    """Repack the current directory into a wheel file."""
    os_name = repo_utils.get_platforms_os_name(rctx)
    if os_name == "windows":
        _repack_whl_windows(rctx, output = output)
    else:
        _repack_whl_unix(rctx, output = output)

def zipper_params_content(files):
    """Returns the params file content that makes Bazel's zipper pack `files`.

    The zipper reads one `<name in the zip>=<path on disk>` entry per line and
    has no way to quote a name, so a path with `=` or a newline can't be passed.

    Args:
        files: {type}`list[str]` file paths relative to the repo root.

    Returns:
        {type}`str | None` the content, with the entries sorted so the
        result is stable, or `None` if a path can't be expressed.
    """
    for path in files:
        if "=" in path or "\n" in path:
            return None
    return "".join(["{0}={0}\n".format(path) for path in sorted(files)])

def _repack_whl_unix(rctx, *, output):
    # Bazel's zipper doesn't need a `zip` binary on the host, and it writes a
    # fixed timestamp so the repacked wheel is reproducible.
    zipper = rctx.path(Label("@bazel_tools//tools/zip:zipper/zipper"))
    params = zipper_params_content(_collect_files(rctx).keys())
    if params != None:
        _repack_whl_zipper(
            rctx,
            zipper = zipper,
            params = params,
            output = output,
        )
        return

    repo_utils.execute_checked(
        rctx,
        op = "PatchWhl",
        arguments = [
            "zip",
            "-0",
            "-X",
            str(output),
            "-r",
            ".",
        ],
    )

def _repack_whl_zipper(rctx, *, zipper, params, output):
    # The paths go through a params file because a wheel can have more files
    # than fit on one command line.
    params_path = "zipper_params.txt"
    rctx.file(params_path, params)
    repo_utils.execute_checked(
        rctx,
        op = "PatchWhl",
        arguments = [
            str(zipper),
            "c",  # Create uncompressed archive (omits C).
            str(output),
            "@" + params_path,
        ],
    )
    rctx.delete(params_path)

def _repack_whl_windows(rctx, *, output):
    powershell_exe = rctx.which("powershell.exe") or rctx.which("powershell")
    if not powershell_exe:
        fail("powershell not found on PATH")

    script_path = rctx.path(Label("//python/private/pypi:repack_whl.ps1"))

    repo_utils.execute_checked(
        rctx,
        op = "PatchWhl",
        arguments = [
            powershell_exe,
            "-NoProfile",
            "-File",
            str(script_path),
            "-Output",
            str(output),
        ],
    )
