import os
import shutil
import zipfile

import pytest

from tools.zipapp import zipper


def symlink_target_path(p):
    return p.replace("/", os.sep)


def is_symlink(zip_info):
    # Check upper 4 bits of external_attr for S_IFLNK
    # S_IFLNK is 0o120000 = 0xA000
    attr = zip_info.external_attr >> 16
    return (attr & 0xF000) == 0xA000


def assert_zip_file_content(zf, path, content=None, is_symlink_file=False, target=None):
    info = zf.getinfo(path)
    if is_symlink_file:
        assert is_symlink(info), f"{path} should be a symlink but is not"
        assert zf.read(path).decode() == target
    else:
        assert not is_symlink(info), f"{path} should NOT be a symlink but is"
        assert zf.read(path).decode() == content


def create_zip(manifest_path, output_zip, **kwargs):
    defaults = {
        "manifest_path": manifest_path,
        "output_zip": output_zip,
        "compress_level": 0,
        "workspace_name": "my_ws",
        "legacy_external_runfiles": False,
        "runfiles_dir": "runfiles",
        "platform_pathsep": os.sep,
    }
    defaults.update(kwargs)
    zipper.create_zip(**defaults)


def extract_zip(zip_path, extract_dir):
    # Manually extract to preserve symlinks
    with zipfile.ZipFile(zip_path, "r") as zf:
        for info in zf.infolist():
            extract_path = extract_dir / info.filename
            extract_path.parent.mkdir(parents=True, exist_ok=True)
            if is_symlink(info):
                target = zf.read(info).decode()
                os.symlink(target, extract_path)
            else:
                with zf.open(info) as src, open(extract_path, "wb") as dst:
                    shutil.copyfileobj(src, dst)


def test_create_zip_with_files_and_symlinks(tmp_path):
    manifest_path = tmp_path / "manifest.txt"
    output_zip = tmp_path / "output.zip"

    file1_path = tmp_path / "file1.txt"
    file1_path.write_text("content1")

    link_target_path = "target.txt"
    symlink_path = tmp_path / "symlink_source"
    symlink_path.symlink_to(link_target_path)

    manifest_content = [
        f"regular|0|file1.txt|{file1_path}",
        f"rf-file|0|foo/bar.txt|{file1_path}",
        f"rf-symlink|1|link1|{symlink_path}",
        f"rf-root-symlink|0|root_file|{file1_path}",
        "rf-empty|empty_file",
    ]
    manifest_path.write_text("\n".join(manifest_content))

    create_zip(manifest_path, output_zip)

    assert output_zip.exists()

    with zipfile.ZipFile(output_zip, "r") as zf:
        assert set(zf.namelist()) == {
            "file1.txt",
            "runfiles/my_ws/foo/bar.txt",
            "runfiles/my_ws/link1",
            "runfiles/root_file",
            "runfiles/my_ws/empty_file",
        }

        assert_zip_file_content(zf, "file1.txt", content="content1")
        assert_zip_file_content(zf, "runfiles/my_ws/foo/bar.txt", content="content1")
        assert_zip_file_content(
            zf, "runfiles/my_ws/link1", is_symlink_file=True, target="target.txt"
        )
        assert_zip_file_content(zf, "runfiles/root_file", content="content1")
        assert_zip_file_content(zf, "runfiles/my_ws/empty_file", content="")


def test_create_zip_with_direct_symlink(tmp_path):
    manifest_path = tmp_path / "manifest.txt"
    output_zip = tmp_path / "output.zip"

    manifest_content = ["symlink|path/to/link|target/path"]
    manifest_path.write_text("\n".join(manifest_content))

    create_zip(manifest_path, output_zip)

    with zipfile.ZipFile(output_zip, "r") as zf:
        assert zf.namelist() == ["runfiles/path/to/link"]
        assert_zip_file_content(
            zf,
            "runfiles/path/to/link",
            is_symlink_file=True,
            target=symlink_target_path("../../target/path"),
        )


def test_create_zip_with_source_symlink_marked_as_regular(tmp_path):
    manifest_path = tmp_path / "manifest.txt"
    output_zip = tmp_path / "output.zip"

    target_path = tmp_path / "python3.14"
    target_path.write_text("python")
    symlink_path = tmp_path / "python"
    symlink_path.symlink_to(target_path.name)
    manifest_path.write_text(
        "\n".join(
            [
                f"rf-file|0|bin/python|{symlink_path}",
                f"rf-file|0|bin/python3.14|{target_path}",
            ]
        )
    )

    create_zip(manifest_path, output_zip)

    with zipfile.ZipFile(output_zip, "r") as zf:
        assert_zip_file_content(
            zf,
            "runfiles/my_ws/bin/python",
            is_symlink_file=True,
            target="python3.14",
        )
        assert_zip_file_content(zf, "runfiles/my_ws/bin/python3.14", content="python")


def test_create_zip_with_source_symlink_to_unpacked_file(tmp_path):
    # Only the link is in the manifest, so a symlink would dangle once
    # extracted: store the content it points to instead.
    manifest_path = tmp_path / "manifest.txt"
    output_zip = tmp_path / "output.zip"

    configs_dir = tmp_path / "configs"
    configs_dir.mkdir()
    (configs_dir / "prod.json").write_text("prod")
    symlink_path = tmp_path / "config.json"
    symlink_path.symlink_to(symlink_target_path("configs/prod.json"))
    manifest_path.write_text(f"rf-file|0|config.json|{symlink_path}")

    create_zip(manifest_path, output_zip)

    with zipfile.ZipFile(output_zip, "r") as zf:
        assert zf.namelist() == ["runfiles/my_ws/config.json"]
        assert_zip_file_content(zf, "runfiles/my_ws/config.json", content="prod")


def test_create_zip_with_sandboxed_source_symlink_to_unpacked_file(tmp_path):
    manifest_path = tmp_path / "manifest.txt"
    output_zip = tmp_path / "output.zip"

    source_dir = tmp_path / "source"
    (source_dir / "configs").mkdir(parents=True)
    (source_dir / "configs" / "prod.json").write_text("prod")
    source_symlink = source_dir / "config.json"
    source_symlink.symlink_to(symlink_target_path("configs/prod.json"))

    sandbox_dir = tmp_path / "sandbox"
    sandbox_dir.mkdir()
    sandbox_symlink = sandbox_dir / "config.json"
    sandbox_symlink.symlink_to(source_symlink)
    manifest_path.write_text(f"rf-file|0|config.json|{sandbox_symlink}")

    create_zip(manifest_path, output_zip)

    with zipfile.ZipFile(output_zip, "r") as zf:
        assert_zip_file_content(zf, "runfiles/my_ws/config.json", content="prod")


def test_create_zip_with_declared_symlink_to_unpacked_file(tmp_path):
    # A declared symlink (e.g. a venv entry) is kept even if its target is not
    # in the zip.
    manifest_path = tmp_path / "manifest.txt"
    output_zip = tmp_path / "output.zip"

    symlink_path = tmp_path / "python"
    symlink_path.symlink_to("../../outside/python3.14")
    manifest_path.write_text(f"rf-file|1|venv/bin/python|{symlink_path}")

    create_zip(manifest_path, output_zip)

    with zipfile.ZipFile(output_zip, "r") as zf:
        assert_zip_file_content(
            zf,
            "runfiles/my_ws/venv/bin/python",
            is_symlink_file=True,
            target=symlink_target_path("../../outside/python3.14"),
        )


def test_create_zip_with_file_above_zip64_limit(tmp_path, monkeypatch):
    # Lower the limit instead of writing a file above 2 GiB: the zipper must
    # tell `zipfile` the size up front, or it does not use ZIP64 for the entry
    # and fails when the entry is closed.
    monkeypatch.setattr(zipfile, "ZIP64_LIMIT", 1024)
    manifest_path = tmp_path / "manifest.txt"
    output_zip = tmp_path / "output.zip"

    big_file = tmp_path / "big.bin"
    big_file.write_text("x" * 2048)
    manifest_path.write_text(f"rf-file|0|big.bin|{big_file}")

    create_zip(manifest_path, output_zip)

    with zipfile.ZipFile(output_zip, "r") as zf:
        assert_zip_file_content(zf, "runfiles/my_ws/big.bin", content="x" * 2048)


def test_create_zip_with_sandboxed_source_symlink(tmp_path):
    manifest_path = tmp_path / "manifest.txt"
    output_zip = tmp_path / "output.zip"

    source_dir = tmp_path / "source"
    source_dir.mkdir()
    target_path = source_dir / "python3.14"
    target_path.write_text("python")
    source_symlink = source_dir / "python"
    source_symlink.symlink_to(target_path.name)

    sandbox_dir = tmp_path / "sandbox"
    sandbox_dir.mkdir()
    sandbox_symlink = sandbox_dir / "python"
    sandbox_symlink.symlink_to(source_symlink)
    sandbox_regular = sandbox_dir / "python3.14"
    sandbox_regular.symlink_to(target_path)
    manifest_path.write_text(
        "\n".join(
            [
                f"rf-file|0|bin/python|{sandbox_symlink}",
                f"rf-file|0|bin/python3.14|{sandbox_regular}",
            ]
        )
    )

    create_zip(manifest_path, output_zip)

    with zipfile.ZipFile(output_zip, "r") as zf:
        assert_zip_file_content(
            zf,
            "runfiles/my_ws/bin/python",
            is_symlink_file=True,
            target=target_path.name,
        )
        assert_zip_file_content(zf, "runfiles/my_ws/bin/python3.14", content="python")


def test_create_zip_with_sandboxed_absolute_source_symlink(tmp_path):
    # Bazel's _solib entries are absolute symlinks into the output base. Their
    # target only exists on the build machine, so the file must be stored.
    manifest_path = tmp_path / "manifest.txt"
    output_zip = tmp_path / "output.zip"

    library_dir = tmp_path / "external"
    library_dir.mkdir()
    library = library_dir / "libfoo.so"
    library.write_text("library")

    solib_dir = tmp_path / "solib"
    solib_dir.mkdir()
    solib_link = solib_dir / "libfoo.so"
    solib_link.symlink_to(library)

    sandbox_dir = tmp_path / "sandbox"
    sandbox_dir.mkdir()
    sandbox_link = sandbox_dir / "libfoo.so"
    sandbox_link.symlink_to(solib_link)
    manifest_path.write_text(f"rf-file|0|_solib/libfoo.so|{sandbox_link}")

    create_zip(manifest_path, output_zip)

    with zipfile.ZipFile(output_zip, "r") as zf:
        assert_zip_file_content(
            zf, "runfiles/my_ws/_solib/libfoo.so", content="library"
        )


def test_pathsep_normalization(tmp_path):
    manifest_path = tmp_path / "manifest.txt"
    output_zip = tmp_path / "output.zip"

    file1_path = tmp_path / "file1.txt"
    file1_path.write_text("content1")

    manifest_content = [
        f"regular|0|dir/file.txt|{file1_path}",
        "symlink|link/path|target/path",
    ]
    manifest_path.write_text("\n".join(manifest_content))

    create_zip(manifest_path, output_zip, platform_pathsep="\\")

    with zipfile.ZipFile(output_zip, "r") as zf:
        assert set(zf.namelist()) == {"dir/file.txt", "runfiles/link/path"}
        assert_zip_file_content(
            zf,
            "runfiles/link/path",
            is_symlink_file=True,
            target="..\\target\\path",
        )


def test_symlink_precedence(tmp_path):
    manifest_path = tmp_path / "manifest.txt"
    output_zip = tmp_path / "output.zip"

    file1_path = tmp_path / "file1.txt"
    file1_path.write_text("content1")

    manifest_content = [
        f"rf-file|0|path/to/file|{file1_path}",
        "symlink|my_ws/path/to/file|symlink/target",
    ]
    manifest_path.write_text("\n".join(manifest_content))

    create_zip(manifest_path, output_zip)

    with zipfile.ZipFile(output_zip, "r") as zf:
        assert zf.namelist() == ["runfiles/my_ws/path/to/file"]
        assert_zip_file_content(
            zf,
            "runfiles/my_ws/path/to/file",
            is_symlink_file=True,
            target=symlink_target_path("../../../symlink/target"),
        )


def test_timestamps_are_deterministic(tmp_path):
    manifest_path = tmp_path / "manifest.txt"
    output_zip = tmp_path / "output.zip"

    file1_path = tmp_path / "file1.txt"
    file1_path.write_text("content1")
    os.utime(file1_path, None)

    manifest_content = [f"regular|0|file1.txt|{file1_path}"]
    manifest_path.write_text("\n".join(manifest_content))

    create_zip(manifest_path, output_zip)

    with zipfile.ZipFile(output_zip, "r") as zf:
        info = zf.getinfo("file1.txt")
        expected_date_time = (1980, 1, 1, 0, 0, 0)
        assert info.date_time == expected_date_time


def test_runfiles_mapping_with_cross_repo_paths(tmp_path):
    manifest_path = tmp_path / "manifest.txt"
    output_zip = tmp_path / "output.zip"

    file1_path = tmp_path / "file1.txt"
    file1_path.write_text("content1")

    manifest_content = [
        f"rf-file|0|../other_repo/foo.txt|{file1_path}",
        "rf-empty|../other_repo/empty_file",
    ]
    manifest_path.write_text("\n".join(manifest_content))

    create_zip(manifest_path, output_zip, workspace_name="my_ws")

    with zipfile.ZipFile(output_zip, "r") as zf:
        assert set(zf.namelist()) == {
            "runfiles/other_repo/foo.txt",
            "runfiles/other_repo/empty_file",
        }
        assert_zip_file_content(zf, "runfiles/other_repo/foo.txt", content="content1")
        assert_zip_file_content(zf, "runfiles/other_repo/empty_file", content="")


def test_runfiles_mapping_with_legacy_external_paths(tmp_path):
    manifest_path = tmp_path / "manifest.txt"
    output_zip = tmp_path / "output.zip"

    file1_path = tmp_path / "file1.txt"
    file1_path.write_text("content1")

    manifest_content = [
        f"rf-file|0|external/other_repo/foo.txt|{file1_path}",
        "rf-empty|external/other_repo/empty_file",
    ]
    manifest_path.write_text("\n".join(manifest_content))

    create_zip(
        manifest_path, output_zip, workspace_name="my_ws", legacy_external_runfiles=True
    )

    with zipfile.ZipFile(output_zip, "r") as zf:
        assert set(zf.namelist()) == {
            "runfiles/other_repo/foo.txt",
            "runfiles/other_repo/empty_file",
        }
        assert_zip_file_content(zf, "runfiles/other_repo/foo.txt", content="content1")
        assert_zip_file_content(zf, "runfiles/other_repo/empty_file", content="")


def test_output_deterministic(tmp_path):
    manifest_path = tmp_path / "manifest.txt"
    output_zip = tmp_path / "output.zip"

    file1 = tmp_path / "file1"
    file1.write_text("1")
    file2 = tmp_path / "file2"
    file2.write_text("2")
    file3 = tmp_path / "file3"
    file3.write_text("3")

    manifest_content = [
        f"regular|0|z/regular|{file1}",
        f"rf-file|0|b_rf_file|{file2}",
        f"rf-root-symlink|0|a_root_link|{file3}",
        f"regular|0|a/regular|{file3}",
        "rf-empty|d_rf_empty",
        f"rf-symlink|0|c_rf_link|{file3}",
    ]

    manifest_path.write_text("\n".join(manifest_content))

    create_zip(manifest_path, output_zip, workspace_name="my_ws")

    with zipfile.ZipFile(output_zip, "r") as zf:
        assert zf.namelist() == [
            "a/regular",
            "runfiles/a_root_link",
            "runfiles/my_ws/b_rf_file",
            "runfiles/my_ws/c_rf_link",
            "runfiles/my_ws/d_rf_empty",
            "z/regular",
        ]


def test_symlink_extraction(tmp_path):
    manifest_path = tmp_path / "manifest.txt"
    output_zip = tmp_path / "output.zip"

    target_file = tmp_path / "target_file.txt"
    target_file.write_text("target content")

    manifest_content = [
        f"rf-file|0|target/path|{target_file}",
        "symlink|my_ws/path/to/link|my_ws/target/path",
        f"rf-file|0|same_dir_target|{target_file}",
        "symlink|my_ws/same_dir_link|my_ws/same_dir_target",
    ]
    manifest_path.write_text("\n".join(manifest_content))

    create_zip(manifest_path, output_zip, workspace_name="my_ws")

    extract_dir = tmp_path / "extract"
    extract_dir.mkdir()

    extract_zip(output_zip, extract_dir)

    link_path = extract_dir / "runfiles/my_ws/path/to/link"
    assert link_path.is_symlink(), f"{link_path} should be a symlink"
    assert os.readlink(link_path) == "../../target/path".replace("/", os.path.sep)
    assert link_path.read_text() == "target content"

    link2_path = extract_dir / "runfiles/my_ws/same_dir_link"
    assert link2_path.is_symlink(), f"{link2_path} should be a symlink"
    assert os.readlink(link2_path) == "same_dir_target"
    assert link2_path.read_text() == "target content"


def _write_packed_runfiles_symlinks_manifest(tmp_path):
    def write(name, content):
        path = tmp_path / name
        path.write_text(content)
        return path

    lib = write("lib.so", "lib")
    other = write("other.txt", "other")
    own = write("own.txt", "own")
    unpacked = write("unpacked.txt", "unpacked")

    manifest_path = tmp_path / "manifest.txt"
    manifest_path.write_text(
        "\n".join(
            [
                # A pip repo file and venv links to it.
                f"rf-file|0|../pip/lib.so|{lib}",
                f"rf-root-symlink|0|my_ws/venv/site-packages/lib.so|{lib}",
                f"rf-symlink|0|venv2/lib.so|{lib}",
                # A link at the path of a different packed file: the file wins.
                f"rf-file|0|other.txt|{other}",
                f"rf-root-symlink|0|my_ws/other.txt|{lib}",
                # A link at its own target's path is stored as the file.
                f"rf-file|0|own.txt|{own}",
                f"rf-root-symlink|0|my_ws/own.txt|{own}",
                # A link to a file that isn't packed is stored as a copy.
                f"rf-root-symlink|0|my_ws/unpacked.txt|{unpacked}",
            ]
        )
    )
    return manifest_path


def test_link_packed_runfiles_symlinks(tmp_path):
    manifest_path = _write_packed_runfiles_symlinks_manifest(tmp_path)
    output_zip = tmp_path / "output.zip"

    create_zip(manifest_path, output_zip, link_packed_runfiles_symlinks=True)

    with zipfile.ZipFile(output_zip, "r") as zf:
        assert len(zf.namelist()) == 6
        assert_zip_file_content(zf, "runfiles/pip/lib.so", content="lib")
        assert_zip_file_content(
            zf,
            "runfiles/my_ws/venv/site-packages/lib.so",
            is_symlink_file=True,
            target=symlink_target_path("../../../pip/lib.so"),
        )
        assert_zip_file_content(
            zf,
            "runfiles/my_ws/venv2/lib.so",
            is_symlink_file=True,
            target=symlink_target_path("../../pip/lib.so"),
        )
        assert_zip_file_content(zf, "runfiles/my_ws/other.txt", content="other")
        assert_zip_file_content(zf, "runfiles/my_ws/own.txt", content="own")
        assert_zip_file_content(zf, "runfiles/my_ws/unpacked.txt", content="unpacked")


def test_link_packed_runfiles_symlinks_disabled(tmp_path):
    manifest_path = _write_packed_runfiles_symlinks_manifest(tmp_path)
    output_zip = tmp_path / "output.zip"

    create_zip(manifest_path, output_zip)

    with zipfile.ZipFile(output_zip, "r") as zf:
        for info in zf.infolist():
            assert not is_symlink(info), f"{info.filename} should NOT be a symlink"


def test_link_packed_runfiles_symlinks_shadowed_and_sorted(tmp_path):
    manifest_path = tmp_path / "manifest.txt"
    output_zip = tmp_path / "output.zip"

    shared = tmp_path / "shared.txt"
    shared.write_text("shared")
    other = tmp_path / "other.txt"
    other.write_text("other")
    dup = tmp_path / "dup.so"
    dup.write_text("dup")

    manifest_path.write_text(
        "\n".join(
            [
                # Shadowed rf-file must not redirect runfiles symlinks to the shadowing symlink.
                f"rf-file|0|shadowed.txt|{shared}",
                "symlink|my_ws/shadowed.txt|my_ws/other.txt",
                f"rf-file|0|other.txt|{other}",
                f"rf-root-symlink|0|my_ws/venv/shared.txt|{shared}",
                # Duplicate content_path targets pick the sorted zip_path deterministically.
                f"rf-file|0|z_copy.so|{dup}",
                f"rf-file|0|a_copy.so|{dup}",
                f"rf-root-symlink|0|my_ws/venv/dup.so|{dup}",
            ]
        )
    )

    create_zip(manifest_path, output_zip, link_packed_runfiles_symlinks=True)

    with zipfile.ZipFile(output_zip, "r") as zf:
        assert_zip_file_content(
            zf,
            "runfiles/my_ws/shadowed.txt",
            is_symlink_file=True,
            target="other.txt",
        )
        assert_zip_file_content(zf, "runfiles/my_ws/venv/shared.txt", content="shared")
        assert_zip_file_content(
            zf,
            "runfiles/my_ws/venv/dup.so",
            is_symlink_file=True,
            target=symlink_target_path("../a_copy.so"),
        )


def test_subcommand_validation(tmp_path):
    with pytest.raises(SystemExit) as exc:
        zipper.main([])
    assert exc.value.code == 1

    with pytest.raises(SystemExit) as exc:
        zipper.main(["wrong_subcommand"])
    assert exc.value.code == 1

    for help_arg in ("-h", "--help", "help"):
        with pytest.raises(SystemExit) as exc:
            zipper.main([help_arg])
        assert exc.value.code == 0

    src = tmp_path / "hello.txt"
    src.write_text("hello")
    manifest = tmp_path / "manifest.txt"
    manifest.write_text(f"regular|0|hello.txt|{src}\n")
    out_zip = tmp_path / "out.zip"
    zipper.main(["zipper", str(manifest), str(out_zip)])
    with zipfile.ZipFile(out_zip, "r") as zf:
        assert zf.read("hello.txt") == b"hello"
