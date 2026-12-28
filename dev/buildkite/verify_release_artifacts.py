#!/usr/bin/env python3
r"""Verifies built release artifacts pass Bazel analysis in a downstream module.

Reads built release binaries named ``<artifact>-<triple>[.exe]`` from
``artifacts_dir``, stages a release-like copy of `rules_python`
(`TOOL_DEPS_DEV_ONLY = True` and `python/private/artifacts_manifest.bzl`
pointing at the locally downloaded artifacts via `file://` URLs), and runs
Bazel analysis (`bazel build --nobuild`, `bazel aquery`, and `bazel mod graph`)
inside a copy of `tests/integration/prebuilt_toolchain`. No execution-phase
build actions or tests are executed.

Usage:
    PYTHONPATH=dev:dev/release_artifacts \
        dev/buildkite/verify_release_artifacts.py -- release-artifacts
"""

from __future__ import annotations

import argparse
import json
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import traceback
from pathlib import Path

import generate_artifacts_manifest
import verified_download

_REPO_ROOT = Path(__file__).resolve().parent.parent.parent
# Override the release-mode `auto` default (`no` when TOOL_DEPS_DEV_ONLY=True)
# so consumer actions resolve the prebuilt shrubbery toolchain from the
# generated manifest.
_NEED_SHRUBBERY_FLAG = "--@rules_python//python/private/toolchains:need_shrubbery=yes"
# The staged consumer workspace does not import root user.bazelrc, so request
# the smaller stripped python-build-standalone runtime explicitly.
_PBS_STRIPPED_FLAG = (
    "--@rules_python//python/config_settings:py_pbs_distribution=install_only_stripped"
)
# LINT.IfChange(prebuilt_shrubbery_mnemonics)
_EXPECTED_MNEMONICS = frozenset(
    {
        # keep-sorted start
        "PyWheel",
        "PyZipAppCreateExecutableZip",
        "PyZipAppCreateMainPy",
        "PyZipAppCreateZip",
        # keep-sorted end
    }
)
# LINT.ThenChange(
#   //tests/integration/prebuilt_toolchain_test.py:prebuilt_shrubbery_mnemonics
# )
_HOST_ARCH_TO_LINUX_TRIPLE = {
    # keep-sorted start
    "amd64": "x86_64-unknown-linux-musl",
    "arm64": "aarch64-unknown-linux-musl",
    # keep-sorted end
}
# Subtrees excluded when staging a release-like copy of rules_python.
_STAGE_IGNORE = (
    # keep-sorted start
    ".git",
    "bazel-*",
    "docs",
    "examples",
    "gazelle",
    "release-artifacts",
    "sphinxdocs",
    "tests",
    "user.bazelrc",
    # keep-sorted end
)


def _parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "artifacts_dir",
        type=Path,
        help="Directory containing built <artifact>-<triple>[.exe] files.",
    )
    return parser.parse_args(argv)


def _expected_platforms(repo_root: Path) -> set[str]:
    """Parses all platform names declared in `dev/platforms/BUILD.bazel`.

    Args:
        repo_root: Root directory of the `rules_python` checkout.

    Returns:
        Set of Rust target triples declared as `platform()` targets.
    """
    build_file = (repo_root / "dev/platforms/BUILD.bazel").read_text(encoding="utf-8")
    platforms = re.findall(r'^platform\(\s*name = "([^"]+)",', build_file, re.MULTILINE)
    calls = re.findall(r"^platform\(", build_file, re.MULTILINE)
    if not platforms or len(platforms) != len(calls):
        raise VerificationError(
            "Failed to parse platform names from dev/platforms/BUILD.bazel"
        )
    return set(platforms)


def _validate_manifest_platforms(
    manifest: dict[str, dict[str, list[generate_artifacts_manifest.ArtifactEntry]]],
    expected_platforms: set[str],
) -> list[str]:
    """Ensures every platform in `dev/platforms` has a `shrubbery` entry.

    Args:
        manifest: Manifest dictionary returned by `generate_manifest()`.
        expected_platforms: Set of expected Rust target triples.

    Returns:
        Sorted list of `shrubbery` manifest entry names (e.g.
        `shrubbery_x86_64_unknown_linux_musl`).
    """
    entries = manifest.get("artifacts", {}).get("shrubbery", [])
    if not entries:
        raise VerificationError("Generated manifest contains no shrubbery entries")

    entry_names = [entry["name"] for entry in entries]
    expected_names = {
        generate_artifacts_manifest.entry_name(f"shrubbery-{triple}")
        for triple in expected_platforms
    }
    missing = sorted(expected_names - set(entry_names))
    if missing:
        raise VerificationError(
            f"Built release artifacts are missing platforms: {', '.join(missing)}"
        )
    return sorted(entry_names)


def _stage_workspaces(
    repo_root: Path,
    stage_dir: Path,
    manifest: dict[str, dict[str, list[generate_artifacts_manifest.ArtifactEntry]]],
    entry_names: list[str],
) -> tuple[Path, Path]:
    """Stages release-like `rules_python` and consumer workspaces in `stage_dir`.

    Args:
        repo_root: Root directory of the `rules_python` checkout.
        stage_dir: Temporary parent directory for staged workspaces.
        manifest: Generated manifest with local `file://` URLs.
        entry_names: Sorted list of `shrubbery` manifest entry names.

    Returns:
        Tuple `(staged_rules_python, staged_consumer)` of directory paths.
    """
    staged_rules_python = stage_dir / "rules_python"
    shutil.copytree(
        repo_root,
        staged_rules_python,
        ignore=shutil.ignore_patterns(*_STAGE_IGNORE),
    )

    module_bazel = staged_rules_python / "MODULE.bazel"
    module_content = module_bazel.read_text(encoding="utf-8")
    needle = "\nTOOL_DEPS_DEV_ONLY = False\n"
    if needle not in module_content:
        raise VerificationError("Expected `TOOL_DEPS_DEV_ONLY = False` in MODULE.bazel")
    module_bazel.write_text(
        module_content.replace(needle, "\nTOOL_DEPS_DEV_ONLY = True\n", 1),
        encoding="utf-8",
    )

    manifest_bzl = staged_rules_python / "python/private/artifacts_manifest.bzl"
    manifest_bzl.write_text(
        generate_artifacts_manifest.render_bzl(manifest),
        encoding="utf-8",
    )

    # Copy root downloader retry settings and mirror.bazel.build fallbacks next
    # to the staged consumer so its `.bazelrc` `import
    # %workspace%/../downloader_cfg.bazelrc` resolves with mirror protection.
    # GitHub rewrite rules in downloader_config.cfg leave `file://` URLs alone.
    shutil.copy2(
        repo_root / "downloader_config.cfg",
        stage_dir / "downloader_config.cfg",
    )
    downloader_cfg_content = (repo_root / "downloader_cfg.bazelrc").read_text(
        encoding="utf-8"
    )
    (stage_dir / "downloader_cfg.bazelrc").write_text(
        downloader_cfg_content.rstrip("\n")
        + "\ncommon --experimental_downloader_config=../downloader_config.cfg\n",
        encoding="utf-8",
    )

    staged_consumer = stage_dir / "prebuilt_toolchain"
    shutil.copytree(
        repo_root / "tests/integration/prebuilt_toolchain",
        staged_consumer,
    )
    shutil.copy2(
        repo_root / ".bazelversion",
        staged_consumer / ".bazelversion",
    )

    # Expose every manifest-generated toolchain repo via apparent repo names so
    # `--nobuild` analyzes all platform toolchains and verifies every file URI
    # and SHA-256 without hardcoding Bzlmod canonical repo separators.
    toolchain_repos = [f"rules_python_{name}_toolchain" for name in entry_names]
    use_repo_args = "\n".join(
        f'    "{repo}",' for repo in ("rules_python_tools", *toolchain_repos)
    )
    consumer_module = staged_consumer / "MODULE.bazel"
    consumer_module.write_text(
        consumer_module.read_text(encoding="utf-8")
        + "\n_verify_config = use_extension("
        '"@rules_python//python/extensions:config.bzl", "config")\n'
        f"use_repo(\n    _verify_config,\n{use_repo_args}\n)\n",
        encoding="utf-8",
    )
    return staged_rules_python, staged_consumer


def _run_bazel(
    args: list[str],
    *,
    cwd: Path,
    capture_output: bool = False,
) -> subprocess.CompletedProcess[str]:
    """Runs a Bazel subcommand and raises `VerificationError` on failure.

    Args:
        args: Arguments passed to `bazel`.
        cwd: Working directory for the Bazel invocation.
        capture_output: Whether to capture stdout/stderr instead of streaming.

    Returns:
        Completed process result with exit code 0.
    """
    cmd = ["bazel", *args]
    result = subprocess.run(
        cmd,
        cwd=cwd,
        capture_output=capture_output,
        text=True,
        check=False,
    )
    if result.returncode != 0:
        parts = [f"Bazel command failed (exit {result.returncode}): {shlex.join(cmd)}"]
        if capture_output:
            if result.stdout:
                parts.append(
                    "==================== STDOUT BEGIN ====================\n"
                    f"{result.stdout.rstrip()}\n"
                    "==================== STDOUT END ===================="
                )
            if result.stderr:
                parts.append(
                    "==================== STDERR BEGIN ====================\n"
                    f"{result.stderr.rstrip()}\n"
                    "==================== STDERR END ===================="
                )
        raise VerificationError("\n".join(parts))
    return result


def _expected_host_file_suffix() -> str:
    """Returns the expected prebuilt `shrubbery` downloaded path suffix for host."""
    os_name = verified_download.detect_os()
    if os_name != "linux":
        raise VerificationError(
            f"Unsupported host OS for analysis check: {os_name} (expected linux)"
        )
    arch = verified_download.detect_arch()
    triple = _HOST_ARCH_TO_LINUX_TRIPLE.get(arch)
    if triple is None:
        raise VerificationError(
            f"Unsupported Linux host arch for analysis check: {arch}"
        )
    name = generate_artifacts_manifest.entry_name(f"shrubbery-{triple}")
    return f"rules_python_{name}_file/file/downloaded"


def _verify_aquery_output(raw_json: str, expected_suffix: str) -> None:
    """Asserts all expected actions resolve to the prebuilt host `shrubbery`.

    Args:
        raw_json: JSON stdout from `bazel aquery --output=jsonproto`.
        expected_suffix: Expected path suffix of `arguments[0]` for each action.
    """
    try:
        payload = json.loads(raw_json)
    except json.JSONDecodeError as exc:
        exc.add_note("Failed to parse bazel aquery --output=jsonproto stdout.")
        raise

    seen: set[str] = set()
    for action in payload.get("actions", []):
        mnemonic = action.get("mnemonic", "")
        if mnemonic not in _EXPECTED_MNEMONICS:
            continue
        seen.add(mnemonic)
        args = action.get("arguments", [])
        executable = args[0] if args else ""
        if not executable.endswith(expected_suffix):
            raise VerificationError(
                f"Action {mnemonic} resolved unexpected executable {executable!r}; "
                f"expected suffix {expected_suffix!r}"
            )

    missing = sorted(_EXPECTED_MNEMONICS - seen)
    if missing:
        raise VerificationError(
            f"Expected actions missing from aquery output: {', '.join(missing)}"
        )


def verify_release_artifacts(artifacts_dir: Path) -> None:
    """Verifies built artifacts pass Bazel analysis in a downstream consumer.

    Args:
        artifacts_dir: Directory containing built `<artifact>-<triple>[.exe]` files.
    """
    manifest = generate_artifacts_manifest.generate_manifest(
        artifacts_dir,
        artifacts_dir.resolve().as_uri(),
    )
    entry_names = _validate_manifest_platforms(
        manifest, _expected_platforms(_REPO_ROOT)
    )
    expected_suffix = _expected_host_file_suffix()

    with tempfile.TemporaryDirectory(prefix="rules_python_verify_") as tmp:
        stage_dir = Path(tmp)
        staged_rules_python, staged_consumer = _stage_workspaces(
            _REPO_ROOT,
            stage_dir,
            manifest,
            entry_names,
        )
        startup_flags = [f"--output_base={stage_dir / 'output_base'}"]
        override_flag = f"--override_module=rules_python={staged_rules_python}"
        common_flags = [
            override_flag,
            _NEED_SHRUBBERY_FLAG,
            _PBS_STRIPPED_FLAG,
        ]
        toolchain_targets = [
            f"@rules_python_{name}_toolchain//:toolchain" for name in entry_names
        ]

        try:
            _run_bazel(
                [
                    *startup_flags,
                    "build",
                    "--nobuild",
                    *common_flags,
                    "//:wheel",
                    "//:zipapp_test",
                    "@rules_python_tools//toolchains:all",
                    *toolchain_targets,
                ],
                cwd=staged_consumer,
            )

            mnemonics_re = "|".join(sorted(_EXPECTED_MNEMONICS))
            aquery_res = _run_bazel(
                [
                    *startup_flags,
                    "aquery",
                    "--output=jsonproto",
                    *common_flags,
                    f"mnemonic('^({mnemonics_re})$', //:wheel + //:zipapp_test)",
                ],
                cwd=staged_consumer,
                capture_output=True,
            )
            _verify_aquery_output(aquery_res.stdout, expected_suffix)

            mod_graph_res = _run_bazel(
                [*startup_flags, "mod", "graph", override_flag],
                cwd=staged_consumer,
                capture_output=True,
            )
            if "rules_rust@" in mod_graph_res.stdout:
                raise VerificationError(
                    "Downstream consumer unexpectedly pulled rules_rust into its "
                    "Bzlmod dependency graph despite TOOL_DEPS_DEV_ONLY = True"
                )
        finally:
            subprocess.run(
                ["bazel", *startup_flags, "shutdown"],
                cwd=staged_consumer,
                capture_output=True,
                check=False,
            )

    print(
        f"Verified {len(entry_names)} prebuilt toolchains and "
        f"{len(_EXPECTED_MNEMONICS)} consumer actions in Bazel analysis."
    )


class VerificationError(Exception):
    """Raised when release artifact analysis verification fails."""


def main(argv: list[str]) -> int:
    args = _parse_args(argv)
    try:
        verify_release_artifacts(args.artifacts_dir)
    except (VerificationError, ValueError, RuntimeError, OSError) as exc:
        formatted = "".join(traceback.format_exception_only(exc)).rstrip()
        print(f"error: {formatted}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
