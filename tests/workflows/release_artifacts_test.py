"""Tests for release artifact manifest generation and archive bundling."""

from __future__ import annotations

import hashlib
import json
import os
import shutil
import struct
import subprocess
import sys
import tarfile
from pathlib import Path

import bazel_runfiles
import generate_artifacts_manifest
import pytest
import verify_elf


def test_generate_artifacts_manifest(tmp_path: Path):
    generate_script = (
        bazel_runfiles.CreateOrRaise().root()
        / "rules_python/dev/release_artifacts/generate_artifacts_manifest.py"
    )

    artifacts_dir = tmp_path / "release-artifacts"
    artifacts_dir.mkdir(parents=True)
    manifest_json_file = tmp_path / "artifacts_manifest.json"
    manifest_bzl_file = tmp_path / "artifacts_manifest.bzl"

    linux_bin = artifacts_dir / "shrubbery-x86_64-unknown-linux-musl"
    linux_bin.write_bytes(b"linux-binary-contents")
    linux_sha = hashlib.sha256(b"linux-binary-contents").hexdigest()

    win_bin = artifacts_dir / "shrubbery-x86_64-pc-windows-msvc.exe"
    win_bin.write_bytes(b"windows-binary-contents")
    win_sha = hashlib.sha256(b"windows-binary-contents").hexdigest()

    mac_bin = artifacts_dir / "shrubbery-aarch64-apple-darwin"
    mac_bin.write_bytes(b"mac-binary-contents")
    mac_sha = hashlib.sha256(b"mac-binary-contents").hexdigest()

    tpl_linux_bin = (
        artifacts_dir / "stage1_native_bootstrap_template-x86_64-unknown-linux-musl"
    )
    tpl_linux_bin.write_bytes(b"tpl-linux-contents")
    tpl_linux_sha = hashlib.sha256(b"tpl-linux-contents").hexdigest()

    tpl_win_bin = (
        artifacts_dir / "stage1_native_bootstrap_template-x86_64-pc-windows-msvc.exe"
    )
    tpl_win_bin.write_bytes(b"tpl-win-contents")
    tpl_win_sha = hashlib.sha256(b"tpl-win-contents").hexdigest()

    subprocess.run(
        [
            str(generate_script),
            f"--bzl-output={manifest_bzl_file}",
            f"--json-output={manifest_json_file}",
            "--",
            "2.4.0",
            str(artifacts_dir),
            "bazel-contrib/rules_python",
        ],
        check=True,
    )

    json_manifest = json.loads(manifest_json_file.read_text(encoding="utf-8"))
    manifest_bzl = manifest_bzl_file.read_text(encoding="utf-8")
    _, marker, manifest_json = manifest_bzl.partition('ARTIFACTS_MANIFEST_JSON = """')
    assert marker
    bzl_manifest = json.loads(manifest_json.removesuffix('"""\n'))
    base_url = "https://github.com/bazel-contrib/rules_python/releases/download/2.4.0"
    expected_manifest = {
        "artifacts": {
            "shrubbery": [
                {
                    "exec_compatible_with": [
                        "@platforms//cpu:aarch64",
                        "@platforms//os:macos",
                    ],
                    "name": "shrubbery_aarch64_apple_darwin",
                    "sha256": mac_sha,
                    "urls": [f"{base_url}/shrubbery-aarch64-apple-darwin"],
                },
                {
                    "exec_compatible_with": [
                        "@platforms//cpu:x86_64",
                        "@platforms//os:windows",
                    ],
                    "name": "shrubbery_x86_64_pc_windows_msvc",
                    "sha256": win_sha,
                    "urls": [f"{base_url}/shrubbery-x86_64-pc-windows-msvc.exe"],
                },
                {
                    "exec_compatible_with": [
                        "@platforms//cpu:x86_64",
                        "@platforms//os:linux",
                    ],
                    "name": "shrubbery_x86_64_unknown_linux_musl",
                    "sha256": linux_sha,
                    "urls": [f"{base_url}/shrubbery-x86_64-unknown-linux-musl"],
                },
            ],
            "stage1_native_bootstrap_template": [
                {
                    "name": "stage1_native_bootstrap_template_x86_64_pc_windows_msvc",
                    "sha256": tpl_win_sha,
                    "target_compatible_with": [
                        "@platforms//cpu:x86_64",
                        "@platforms//os:windows",
                    ],
                    "urls": [
                        f"{base_url}/stage1_native_bootstrap_template-x86_64-pc-windows-msvc.exe"
                    ],
                },
                {
                    "name": "stage1_native_bootstrap_template_x86_64_unknown_linux_musl",
                    "sha256": tpl_linux_sha,
                    "target_compatible_with": [
                        "@platforms//cpu:x86_64",
                        "@platforms//os:linux",
                    ],
                    "urls": [
                        f"{base_url}/stage1_native_bootstrap_template-x86_64-unknown-linux-musl"
                    ],
                },
            ],
        }
    }
    assert json_manifest == expected_manifest
    assert bzl_manifest == expected_manifest

    # Direct library call supports custom base URLs (e.g. file://) and rejects
    # empty or slash-only prefixes.
    local_manifest = generate_artifacts_manifest.generate_manifest(
        artifacts_dir,
        f"{artifacts_dir.resolve().as_uri()}/",
    )
    assert local_manifest["artifacts"]["shrubbery"][0]["urls"] == [
        f"{artifacts_dir.resolve().as_uri()}/shrubbery-aarch64-apple-darwin"
    ]
    for empty_base in ("", "/"):
        with pytest.raises(ValueError, match="base_url"):
            generate_artifacts_manifest.generate_manifest(artifacts_dir, empty_base)


def test_create_archive_and_notes_with_manifest(tmp_path: Path):
    rf_root = bazel_runfiles.CreateOrRaise().root()
    archive_script = (
        rf_root / "rules_python/.github/workflows/create_archive_and_notes.sh"
    )
    module_bazel = rf_root / "rules_python/MODULE.bazel"

    repo_dir = tmp_path / "repo"
    repo_dir.mkdir()
    shutil.copy2(module_bazel, repo_dir / "MODULE.bazel")
    (repo_dir / "python/private").mkdir(parents=True)
    (repo_dir / "python/private/artifacts_manifest.bzl").write_text(
        'ARTIFACTS_MANIFEST_JSON = ""\n', encoding="utf-8"
    )
    (repo_dir / "README.md").write_text("# rules_python\n", encoding="utf-8")

    subprocess.run(["git", "init"], cwd=repo_dir, check=True)
    subprocess.run(
        ["git", "config", "user.email", "test@example.com"],
        cwd=repo_dir,
        check=True,
    )
    subprocess.run(
        ["git", "config", "user.name", "Test User"],
        cwd=repo_dir,
        check=True,
    )
    subprocess.run(
        [
            "git",
            "add",
            "MODULE.bazel",
            "python/private/artifacts_manifest.bzl",
            "README.md",
        ],
        cwd=repo_dir,
        check=True,
    )
    subprocess.run(["git", "commit", "-m", "initial"], cwd=repo_dir, check=True)
    subprocess.run(["git", "tag", "2.4.0"], cwd=repo_dir, check=True)
    subprocess.run(
        ["git", "remote", "add", "origin", str(repo_dir)],
        cwd=repo_dir,
        check=True,
    )

    manifest_content = 'ARTIFACTS_MANIFEST_JSON = """{"artifacts": {}}"""\n'
    (repo_dir / "artifacts_manifest.bzl").write_text(manifest_content, encoding="utf-8")

    # Run without `shasum` on PATH to confirm minimal Linux containers using
    # only GNU coreutils `sha256sum` succeed.
    minimal_bin = tmp_path / "minimal_bin"
    minimal_bin.mkdir()
    for tool in ("bash", "cat", "git", "grep", "gzip", "sed", "sha256sum"):
        tool_path = shutil.which(tool)
        assert tool_path is not None, f"Required tool missing: {tool}"  # type assert
        (minimal_bin / tool).symlink_to(tool_path)
    env = dict(os.environ)
    env["PATH"] = str(minimal_bin)

    subprocess.run(
        [str(archive_script), "2.4.0"],
        cwd=repo_dir,
        env=env,
        check=True,
    )

    archive_path = repo_dir / "rules_python-2.4.0.tar.gz"
    assert archive_path.exists()
    expected_sha = hashlib.sha256(archive_path.read_bytes()).hexdigest()
    release_notes = (repo_dir / "release_notes.txt").read_text(encoding="utf-8")
    assert f'sha256 = "{expected_sha}"' in release_notes

    with tarfile.open(archive_path, "r:gz") as tar:
        names = tar.getnames()
        assert names.count("rules_python-2.4.0/MODULE.bazel") == 1
        assert (
            names.count("rules_python-2.4.0/python/private/artifacts_manifest.bzl") == 1
        )

        manifest_member = tar.extractfile(
            "rules_python-2.4.0/python/private/artifacts_manifest.bzl"
        )
        assert manifest_member is not None
        archived_manifest = manifest_member.read().decode("utf-8")
        assert archived_manifest == manifest_content

        module_member = tar.extractfile("rules_python-2.4.0/MODULE.bazel")
        assert module_member is not None
        archived_module = module_member.read().decode("utf-8")
        assert "\nTOOL_DEPS_DEV_ONLY = True\n" in archived_module
        assert "\nTOOL_DEPS_DEV_ONLY = False\n" not in archived_module


def _make_elf(
    *,
    ei_class: int,
    e_machine: int,
    ei_data: int = 1,
    e_type: int = 2,
    pt_interp: bool = False,
    dyn_entries: tuple[tuple[int, int], ...] = (),
) -> bytes:
    """Builds a minimal synthetic ELF32/ELF64 binary for verifier tests."""
    endian = "<" if ei_data == 1 else ">"
    e_ident = bytes([0x7F, ord("E"), ord("L"), ord("F"), ei_class, ei_data, 1]) + (
        b"\x00" * 9
    )
    if ei_class == 1:
        ehsize, phentsize, dyn_fmt = 52, 32, f"{endian}II"
    else:
        ehsize, phentsize, dyn_fmt = 64, 56, f"{endian}QQ"

    phdr_specs: list[tuple[int, int, int]] = [(1, 0, ehsize)]  # PT_LOAD
    if pt_interp:
        phdr_specs.append((3, 0, 0))  # PT_INTERP

    dyn_bytes = b""
    if dyn_entries:
        dyn_bytes = b"".join(
            struct.pack(dyn_fmt, tag, val) for tag, val in (*dyn_entries, (0, 0))
        )
        # Dynamic table starts immediately after the program header table.
        dyn_offset = ehsize + (len(phdr_specs) + 1) * phentsize
        phdr_specs.append((2, dyn_offset, len(dyn_bytes)))  # PT_DYNAMIC

    if ei_class == 1:
        ehdr_fmt = f"{endian}HHIIIIIHHHHHH"
        phdrs = b"".join(
            struct.pack(f"{endian}IIIIIIII", p_type, p_off, 0, 0, p_sz, p_sz, 0, 0)
            for p_type, p_off, p_sz in phdr_specs
        )
    else:
        ehdr_fmt = f"{endian}HHIQQQIHHHHHH"
        phdrs = b"".join(
            struct.pack(f"{endian}IIQQQQQQ", p_type, 0, p_off, 0, 0, p_sz, p_sz, 0)
            for p_type, p_off, p_sz in phdr_specs
        )

    header = e_ident + struct.pack(
        ehdr_fmt,
        e_type,
        e_machine,
        1,
        0,
        ehsize,
        0,
        0,
        ehsize,
        phentsize,
        len(phdr_specs),
        0,
        0,
        0,
    )

    return header + phdrs + dyn_bytes


@pytest.mark.parametrize(
    ("triple", "ei_class", "e_machine"),
    [
        ("aarch64-unknown-linux-musl", 2, 183),
        ("armv7-unknown-linux-musleabihf", 1, 40),
        ("i686-unknown-linux-musl", 1, 3),
        ("powerpc64le-unknown-linux-musl", 2, 21),
        ("riscv64gc-unknown-linux-musl", 2, 243),
        ("x86_64-unknown-linux-musl", 2, 62),
    ],
)
def test_verify_elf_accepts_static_and_static_pie(
    tmp_path: Path, triple: str, ei_class: int, e_machine: int
):
    static_bin = tmp_path / f"static-{triple}"
    static_bin.write_bytes(_make_elf(ei_class=ei_class, e_machine=e_machine, e_type=2))
    verify_elf.verify_elf(triple, static_bin)

    # Follows symlinks like `file -L`.
    symlink_bin = tmp_path / f"link-{triple}"
    symlink_bin.symlink_to(static_bin)
    verify_elf.verify_elf(triple, symlink_bin)

    static_pie_bin = tmp_path / f"pie-{triple}"
    static_pie_bin.write_bytes(
        _make_elf(
            ei_class=ei_class,
            e_machine=e_machine,
            e_type=3,
            dyn_entries=((0x6FFFFFFB, 0x08000000),),
        )
    )
    verify_elf.verify_elf(triple, static_pie_bin)


@pytest.mark.parametrize(
    ("name", "triple", "payload", "match"),
    [
        (
            "interp",
            "x86_64-unknown-linux-musl",
            _make_elf(ei_class=2, e_machine=62, pt_interp=True),
            "PT_INTERP",
        ),
        (
            "needed",
            "x86_64-unknown-linux-musl",
            _make_elf(
                ei_class=2,
                e_machine=62,
                e_type=3,
                dyn_entries=((1, 42), (0x6FFFFFFB, 0x08000000)),
            ),
            "DT_NEEDED",
        ),
        (
            "shared_lib.so",
            "x86_64-unknown-linux-musl",
            _make_elf(ei_class=2, e_machine=62, e_type=3, dyn_entries=((12, 0),)),
            "DF_1_PIE",
        ),
        (
            "wrong_arch",
            "x86_64-unknown-linux-musl",
            _make_elf(ei_class=2, e_machine=183),
            "x86-64",
        ),
        (
            "ppc64be",
            "powerpc64le-unknown-linux-musl",
            _make_elf(ei_class=2, ei_data=2, e_machine=21),
            "PowerPC",
        ),
        (
            "plain.txt",
            "x86_64-unknown-linux-musl",
            b"not an elf\n",
            "not an ELF file",
        ),
        (
            "unsupported_triple",
            "s390x-unknown-linux-musl",
            _make_elf(ei_class=2, e_machine=22),
            "no CPU check for s390x-unknown-linux-musl",
        ),
    ],
)
def test_verify_elf_rejects_invalid_binaries(
    tmp_path: Path, name: str, triple: str, payload: bytes, match: str
):
    candidate = tmp_path / name
    candidate.write_bytes(payload)
    with pytest.raises(verify_elf.ElfVerificationError, match=match):
        verify_elf.verify_elf(triple, candidate)


def test_verify_elf_main_cli(tmp_path: Path, capsys):
    valid_bin = tmp_path / "valid"
    valid_bin.write_bytes(_make_elf(ei_class=2, e_machine=62, e_type=2))
    assert verify_elf.main(["--", "x86_64-unknown-linux-musl", str(valid_bin)]) == 0
    assert capsys.readouterr().out == ""

    bad_bin = tmp_path / "bad"
    bad_bin.write_bytes(b"not an elf")
    assert verify_elf.main(["--", "x86_64-unknown-linux-musl", str(bad_bin)]) == 1
    assert "::error::" in capsys.readouterr().out

    missing = tmp_path / "missing"
    assert verify_elf.main(["--", "x86_64-unknown-linux-musl", str(missing)]) == 1
    assert "cannot read ELF binary" in capsys.readouterr().out

    with pytest.raises(SystemExit) as exc_info:
        verify_elf.main(["only-one-arg"])
    assert exc_info.value.code != 0


def test_verify_sh_linux_works_without_file_command(tmp_path: Path):
    rf_root = bazel_runfiles.CreateOrRaise().root()
    repo = tmp_path / "repo"
    scripts_dir = repo / "dev/release_artifacts"
    scripts_dir.mkdir(parents=True)
    for name in ("verify.sh", "verify_elf.py"):
        shutil.copy2(
            rf_root / "rules_python/dev/release_artifacts" / name, scripts_dir / name
        )

    out_dir = repo / "bazel-bin/dev/release_artifacts"
    out_dir.mkdir(parents=True)
    elf_bin = out_dir / "shrubbery-x86_64-unknown-linux-musl"
    elf_bin.write_bytes(_make_elf(ei_class=2, e_machine=62, e_type=2))
    (out_dir / "cross_compiled_artifacts.txt").write_text(
        "bazel-bin/dev/release_artifacts/shrubbery-x86_64-unknown-linux-musl\n",
        encoding="utf-8",
    )

    # Provide only bash, dirname, env, and python3 — explicitly no `file`.
    minimal_bin = tmp_path / "no_file_bin"
    minimal_bin.mkdir()
    for tool in ("bash", "dirname", "env"):
        tool_path = shutil.which(tool)
        assert tool_path is not None, f"Required tool missing: {tool}"  # type assert
        (minimal_bin / tool).symlink_to(tool_path)
    (minimal_bin / "python3").symlink_to(sys.executable)

    env = dict(os.environ)
    env["PATH"] = str(minimal_bin)
    subprocess.run(
        [str(scripts_dir / "verify.sh"), "linux"],
        cwd=repo,
        env=env,
        check=True,
    )
