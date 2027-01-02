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

    s390x_bin = artifacts_dir / "shrubbery-s390x-unknown-linux-gnu"
    s390x_bin.write_bytes(b"s390x-binary-contents")
    s390x_sha = hashlib.sha256(b"s390x-binary-contents").hexdigest()

    win_bin = artifacts_dir / "shrubbery-x86_64-pc-windows-gnullvm.exe"
    win_bin.write_bytes(b"windows-binary-contents")
    win_sha = hashlib.sha256(b"windows-binary-contents").hexdigest()

    mac_bin = artifacts_dir / "shrubbery-aarch64-apple-darwin"
    mac_bin.write_bytes(b"mac-binary-contents")
    mac_sha = hashlib.sha256(b"mac-binary-contents").hexdigest()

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
                        "@platforms//cpu:s390x",
                        "@platforms//os:linux",
                    ],
                    "name": "shrubbery_s390x_unknown_linux_gnu",
                    "sha256": s390x_sha,
                    "urls": [f"{base_url}/shrubbery-s390x-unknown-linux-gnu"],
                },
                {
                    "exec_compatible_with": [
                        "@platforms//cpu:x86_64",
                        "@platforms//os:windows",
                    ],
                    "name": "shrubbery_x86_64_pc_windows_gnullvm",
                    "sha256": win_sha,
                    "urls": [f"{base_url}/shrubbery-x86_64-pc-windows-gnullvm.exe"],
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
            ]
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


def _make_dynamic_glibc_elf(
    *,
    e_machine: int = 22,
    ei_data: int = 2,
    e_type: int = 2,
    ver_names: tuple[str, ...] = ("GLIBC_2.2", "GLIBC_2.16"),
    include_verneed: bool = True,
) -> bytes:
    """Builds a minimal 64-bit dynamic ELF binary with DT_VERNEED entries."""
    endian = "<" if ei_data == 1 else ">"
    ehsize, phentsize = 64, 56
    base_vaddr = 0x1000000
    e_ident = bytes([0x7F, ord("E"), ord("L"), ord("F"), 2, ei_data, 1]) + (b"\x00" * 9)

    strtab = bytearray(b"\x00libc.so.6\x00")
    file_name_off = 1
    ver_offsets: list[int] = []
    for name in ver_names:
        ver_offsets.append(len(strtab))
        strtab.extend(name.encode("ascii") + b"\x00")

    verneed_bytes = b""
    if include_verneed and ver_offsets:
        verneed_bytes = struct.pack(
            f"{endian}HHIII", 1, len(ver_offsets), file_name_off, 16, 0
        )
        for idx, off in enumerate(ver_offsets):
            vna_next = 16 if idx + 1 < len(ver_offsets) else 0
            verneed_bytes += struct.pack(f"{endian}IHHII", 0, 0, idx + 2, off, vna_next)

    phnum = 3  # PT_LOAD, PT_INTERP, PT_DYNAMIC
    strtab_off = ehsize + phnum * phentsize
    verneed_off = strtab_off + len(strtab)
    dyn_entries: list[tuple[int, int]] = [
        (1, file_name_off),  # DT_NEEDED
        (5, base_vaddr + strtab_off),  # DT_STRTAB
        (10, len(strtab)),  # DT_STRSZ
    ]
    if include_verneed and ver_offsets:
        dyn_entries.extend(
            [
                (0x6FFFFFFE, base_vaddr + verneed_off),  # DT_VERNEED
                (0x6FFFFFFF, 1),  # DT_VERNEEDNUM
            ]
        )
    dyn_entries.append((0, 0))
    dyn_bytes = b"".join(
        struct.pack(f"{endian}QQ", tag, val) for tag, val in dyn_entries
    )
    dyn_off = verneed_off + len(verneed_bytes)
    total_size = dyn_off + len(dyn_bytes)

    header = e_ident + struct.pack(
        f"{endian}HHIQQQIHHHHHH",
        e_type,
        e_machine,
        1,
        0,
        ehsize,
        0,
        0,
        ehsize,
        phentsize,
        phnum,
        0,
        0,
        0,
    )
    phdrs = b"".join(
        [
            struct.pack(
                f"{endian}IIQQQQQQ",
                1,
                0,
                0,
                base_vaddr,
                base_vaddr,
                total_size,
                total_size,
                0,
            ),
            struct.pack(f"{endian}IIQQQQQQ", 3, 0, 0, 0, 0, 0, 0, 0),
            struct.pack(
                f"{endian}IIQQQQQQ",
                2,
                0,
                dyn_off,
                base_vaddr + dyn_off,
                base_vaddr + dyn_off,
                len(dyn_bytes),
                len(dyn_bytes),
                0,
            ),
        ]
    )
    return header + phdrs + bytes(strtab) + verneed_bytes + dyn_bytes


def test_verify_elf_accepts_s390x_glibc_within_limit(tmp_path: Path):
    for name, payload in (
        (
            "s390x_exec",
            _make_dynamic_glibc_elf(
                ver_names=("GLIBC_2.2", "GLIBC_2.16", "GLIBC_2.17")
            ),
        ),
        (
            "s390x_pie",
            _make_dynamic_glibc_elf(e_type=3, ver_names=("GLIBC_2.17.0",)),
        ),
    ):
        candidate = tmp_path / name
        candidate.write_bytes(payload)
        verify_elf.verify_elf("s390x-unknown-linux-gnu", candidate)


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
            "s390x_little_endian",
            "s390x-unknown-linux-gnu",
            _make_dynamic_glibc_elf(ei_data=1),
            "IBM S/390",
        ),
        (
            "s390x_glibc_too_new",
            "s390x-unknown-linux-gnu",
            _make_dynamic_glibc_elf(ver_names=("GLIBC_2.2", "GLIBC_2.18")),
            "requires GLIBC_2.18; expected GLIBC_2.17 or older",
        ),
        (
            "s390x_glibc_patch_too_new",
            "s390x-unknown-linux-gnu",
            _make_dynamic_glibc_elf(ver_names=("GLIBC_2.17.1",)),
            "requires GLIBC_2.17.1; expected GLIBC_2.17 or older",
        ),
        (
            "s390x_glibc_private",
            "s390x-unknown-linux-gnu",
            _make_dynamic_glibc_elf(ver_names=("GLIBC_PRIVATE",)),
            "unsupported glibc symbol version",
        ),
        (
            "s390x_missing_verneed",
            "s390x-unknown-linux-gnu",
            _make_dynamic_glibc_elf(include_verneed=False),
            "missing DT_VERNEED or DT_STRTAB",
        ),
        (
            "s390x_no_glibc_versions",
            "s390x-unknown-linux-gnu",
            _make_dynamic_glibc_elf(ver_names=("OTHER_1.0",)),
            "no GLIBC_\\* version entries",
        ),
        (
            "s390x_shared_lib.so",
            "s390x-unknown-linux-gnu",
            _make_elf(ei_class=2, ei_data=2, e_machine=22, e_type=3),
            "ET_DYN without PT_INTERP or DF_1_PIE",
        ),
        (
            "plain.txt",
            "x86_64-unknown-linux-musl",
            b"not an elf\n",
            "not an ELF file",
        ),
        (
            "unsupported_cpu",
            "mips64-unknown-linux-musl",
            _make_elf(ei_class=2, e_machine=8),
            "no CPU check for mips64-unknown-linux-musl",
        ),
        (
            "unsupported_abi",
            "x86_64-unknown-linux-uclibc",
            _make_elf(ei_class=2, e_machine=62),
            "unsupported Linux ABI for x86_64-unknown-linux-uclibc",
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


def test_verify_sh_cross_works_without_file_command(tmp_path: Path):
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
        [str(scripts_dir / "verify.sh"), "cross"],
        cwd=repo,
        env=env,
        check=True,
    )


def test_verify_sh_cross_verifies_elf_macho_and_pe_without_native_tools(
    tmp_path: Path,
):
    rf_root = bazel_runfiles.CreateOrRaise().root()
    repo = tmp_path / "repo"
    scripts_dir = repo / "dev/release_artifacts"
    scripts_dir.mkdir(parents=True)
    for name in (
        "generate_artifacts_manifest.py",
        "verify.sh",
        "verify_artifacts.py",
        "verify_elf.py",
    ):
        shutil.copy2(
            rf_root / "rules_python/dev/release_artifacts" / name, scripts_dir / name
        )

    out_dir = repo / "bazel-bin/dev/release_artifacts"
    out_dir.mkdir(parents=True)

    # 1. Linux static musl ELF.
    (out_dir / "shrubbery-x86_64-unknown-linux-musl").write_bytes(
        _make_elf(ei_class=2, e_machine=62, e_type=2)
    )
    # 2. Linux big-endian s390x dynamic glibc 2.16 ELF.
    (out_dir / "shrubbery-s390x-unknown-linux-gnu").write_bytes(
        _make_dynamic_glibc_elf(ver_names=("GLIBC_2.2", "GLIBC_2.16"))
    )
    # 3. macOS aarch64 Mach-O with LC_BUILD_VERSION minos 11.0.
    lc_build_version = struct.pack("<6I", 0x32, 24, 1, 11 << 16, 11 << 16, 0)
    macho_bytes = (
        b"\xcf\xfa\xed\xfe"
        + struct.pack("<7I", 0x0100000C, 0, 2, 1, len(lc_build_version), 0, 0)
        + lc_build_version
    )
    (out_dir / "shrubbery-aarch64-apple-darwin").write_bytes(macho_bytes)
    # 4. Windows x86_64 gnullvm PE.
    dos_header = bytearray(0x80)
    dos_header[0:2] = b"MZ"
    struct.pack_into("<I", dos_header, 0x3C, 0x80)
    pe_bytes = bytes(dos_header) + b"PE\x00\x00" + struct.pack("<H", 0x8664)
    (out_dir / "shrubbery-x86_64-pc-windows-gnullvm.exe").write_bytes(pe_bytes)

    manifest_lines = [
        "bazel-bin/dev/release_artifacts/shrubbery-x86_64-unknown-linux-musl",
        "bazel-bin/dev/release_artifacts/shrubbery-s390x-unknown-linux-gnu",
        "bazel-bin/dev/release_artifacts/shrubbery-aarch64-apple-darwin",
        "bazel-bin/dev/release_artifacts/shrubbery-x86_64-pc-windows-gnullvm.exe",
    ]
    (out_dir / "cross_compiled_artifacts.txt").write_text(
        "\n".join(manifest_lines) + "\n",
        encoding="utf-8",
    )

    # Explicitly exclude `file`, `otool`, and `od` from PATH.
    minimal_bin = tmp_path / "minimal_cross_bin"
    minimal_bin.mkdir()
    for tool in ("bash", "dirname", "env"):
        tool_path = shutil.which(tool)
        assert tool_path is not None, f"Required tool missing: {tool}"  # type assert
        (minimal_bin / tool).symlink_to(tool_path)
    (minimal_bin / "python3").symlink_to(sys.executable)

    env = dict(os.environ)
    env["PATH"] = str(minimal_bin)
    subprocess.run(
        [str(scripts_dir / "verify.sh"), "cross"],
        cwd=repo,
        env=env,
        check=True,
    )
