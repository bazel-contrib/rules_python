#!/usr/bin/env python3
"""Generates artifacts_manifest.json and artifacts_manifest.bzl files.

Reads built release binaries named ``<artifact>-<triple>[.exe]`` from
``artifacts_dir`` and writes their SHA-256 digests, download URLs, and platform
constraints to both JSON and Starlark manifest files.

Usage:
    dev/release_artifacts/generate_artifacts_manifest.py \\
        --bzl-output=artifacts_manifest.bzl \\
        --json-output=artifacts_manifest.json \\
        -- 2.4.0 release-artifacts [bazel-contrib/rules_python]
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import sys
from pathlib import Path
from typing import TypedDict


class ArtifactEntry(TypedDict, total=False):
    exec_compatible_with: list[str]
    name: str
    sha256: str
    target_compatible_with: list[str]
    urls: list[str]


# Target-platform release binaries use `target_compatible_with` in toolchain()
# declarations; exec-platform tools (such as `shrubbery`) use
# `exec_compatible_with`.
# LINT.IfChange(release_artifacts_list)
_TARGET_PLATFORM_ARTIFACTS = frozenset({"stage1_native_bootstrap_template"})
# LINT.ThenChange(
#   //dev/release_artifacts/BUILD.bazel:release_artifacts_list,
#   //dev/release_artifacts/verify_artifacts.py:release_artifacts_list,
# )


_CPU_TO_CONSTRAINT = {
    "aarch64": "@platforms//cpu:aarch64",
    "armv7": "@platforms//cpu:armv7",
    "i686": "@platforms//cpu:x86_32",
    "powerpc64le": "@platforms//cpu:ppc64le",
    "riscv64gc": "@platforms//cpu:riscv64",
    "x86_64": "@platforms//cpu:x86_64",
}

_FILENAME_RE = re.compile(r"^(.+)-((?:" + "|".join(_CPU_TO_CONSTRAINT) + r")-.+)$")


def _cpu_constraint(triple: str) -> str:
    cpu = triple.split("-", 1)[0]
    if cpu in _CPU_TO_CONSTRAINT:
        return _CPU_TO_CONSTRAINT[cpu]
    raise ValueError(f"Unsupported CPU in triple: {triple}")


def _os_constraint(triple: str) -> str:
    if triple.endswith("-apple-darwin"):
        return "@platforms//os:macos"
    if "-pc-windows-" in triple:
        return "@platforms//os:windows"
    if "-linux-" in triple:
        return "@platforms//os:linux"
    raise ValueError(f"Unsupported OS in triple: {triple}")


def entry_name(base: str) -> str:
    """Converts a release artifact stem (e.g. `shrubbery-x86_64-...`) to a repo-safe name."""
    return base.replace("-", "_").replace(".", "_")


def generate_manifest(
    artifacts_dir: Path,
    base_url: str,
) -> dict[str, dict[str, list[ArtifactEntry]]]:
    url_prefix = base_url.rstrip("/")
    if not url_prefix:
        raise ValueError("base_url must be non-empty")
    artifacts: dict[str, list[ArtifactEntry]] = {}
    for file_path in sorted(artifacts_dir.iterdir()):
        filename = file_path.name
        base = filename.removesuffix(".exe")
        match = _FILENAME_RE.match(base)
        if not match:
            raise ValueError(
                f"Cannot parse artifact and triple from filename: {filename}"
            )
        artifact, triple = match.group(1), match.group(2)

        cpu = _cpu_constraint(triple)
        os_constraint = _os_constraint(triple)
        name = entry_name(base)
        sha256 = hashlib.sha256(file_path.read_bytes()).hexdigest()
        url = f"{url_prefix}/{filename}"

        constraint_key = (
            "target_compatible_with"
            if artifact in _TARGET_PLATFORM_ARTIFACTS
            else "exec_compatible_with"
        )
        entry: ArtifactEntry = {
            "name": name,
            "sha256": sha256,
            "urls": [url],
        }
        entry[constraint_key] = [cpu, os_constraint]
        artifacts.setdefault(artifact, []).append(entry)

    for entries in artifacts.values():
        entries.sort(key=lambda entry: entry["name"])

    return {"artifacts": dict(sorted(artifacts.items()))}


def render_json(manifest: dict[str, dict[str, list[ArtifactEntry]]]) -> str:
    return json.dumps(manifest, indent=2, sort_keys=True) + "\n"


def render_bzl(manifest: dict[str, dict[str, list[ArtifactEntry]]]) -> str:
    manifest_json = render_json(manifest)
    # Embedded in a Starlark string literal, so it must not end the literal
    # early or rely on escape sequences.
    if '"""' in manifest_json or "\\" in manifest_json:
        raise ValueError("Manifest JSON cannot be embedded in a .bzl string")
    return (
        '"""Manifest of prebuilt tool binaries for this release."""\n'
        "\n"
        f'ARTIFACTS_MANIFEST_JSON = """\n{manifest_json}"""\n'
    )


def _main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--bzl-output",
        type=Path,
        required=True,
        help="Path to write the Starlark (.bzl) manifest file.",
    )
    parser.add_argument(
        "--json-output",
        type=Path,
        required=True,
        help="Path to write the JSON (.json) manifest file.",
    )
    parser.add_argument("tag", help="Release tag name (e.g. 2.4.0).")
    parser.add_argument(
        "artifacts_dir",
        type=Path,
        help="Directory containing built <artifact>-<triple>[.exe] files.",
    )
    parser.add_argument(
        "repo",
        nargs="?",
        default=os.environ.get("GITHUB_REPOSITORY") or "bazel-contrib/rules_python",
        help="GitHub owner/repository name.",
    )
    args = parser.parse_args(argv)
    try:
        base_url = f"https://github.com/{args.repo}/releases/download/{args.tag}"
        manifest = generate_manifest(args.artifacts_dir, base_url)
        outputs = (
            (args.json_output, render_json(manifest)),
            (args.bzl_output, render_bzl(manifest)),
        )
    except ValueError as err:
        print(f"::error::{err}")
        return 1
    for out_path, content in outputs:
        out_path.parent.mkdir(parents=True, exist_ok=True)
        out_path.write_text(content, encoding="utf-8")
    return 0


if __name__ == "__main__":
    sys.exit(_main())
