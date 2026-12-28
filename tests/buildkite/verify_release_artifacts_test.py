"""Linux-only unit tests for dev/buildkite/verify_release_artifacts.{py,sh}."""

from __future__ import annotations

import json
import os
import subprocess
from pathlib import Path

import pytest
import test_helpers
import verified_download
import verify_release_artifacts

pytest_plugins = ["test_helpers"]

_TEST_PLATFORMS = (
    "aarch64-apple-darwin",
    "x86_64-pc-windows-msvc",
    "x86_64-unknown-linux-musl",
)
_DEFAULT_MNEMONICS = (
    "PyWheel",
    "PyZipAppCreateExecutableZip",
    "PyZipAppCreateMainPy",
    "PyZipAppCreateZip",
)
_HOST_SHRUBBERY_PATH = (
    "external/rules_python++config+"
    "rules_python_shrubbery_x86_64_unknown_linux_musl_file/file/downloaded"
)


def _create_mini_repo(tmp_path: Path) -> Path:
    repo = tmp_path / "mini_repo"
    (repo / "dev/platforms").mkdir(parents=True)
    (repo / "python/private").mkdir(parents=True)
    (repo / "tests/integration/prebuilt_toolchain").mkdir(parents=True)

    (repo / ".bazelversion").write_text("9.1.1\n", encoding="utf-8")
    (repo / "downloader_cfg.bazelrc").write_text(
        "common --http_timeout_scaling=10.0\n",
        encoding="utf-8",
    )
    (repo / "downloader_config.cfg").write_text(
        "rewrite (github.com/.*) mirror.bazel.build/$1\n",
        encoding="utf-8",
    )
    (repo / "MODULE.bazel").write_text(
        'module(name = "rules_python")\n\nTOOL_DEPS_DEV_ONLY = False\n',
        encoding="utf-8",
    )
    (repo / "python/private/artifacts_manifest.bzl").write_text(
        'ARTIFACTS_MANIFEST_JSON = ""\n',
        encoding="utf-8",
    )
    platform_defs = "\n".join(
        f'platform(\n    name = "{triple}",\n)\n' for triple in _TEST_PLATFORMS
    )
    (repo / "dev/platforms/BUILD.bazel").write_text(platform_defs, encoding="utf-8")
    (repo / "tests/integration/prebuilt_toolchain/MODULE.bazel").write_text(
        'module(name = "prebuilt_toolchain")\n',
        encoding="utf-8",
    )
    (repo / "tests/integration/prebuilt_toolchain/.bazelrc").write_text(
        "import %workspace%/../downloader_cfg.bazelrc\n",
        encoding="utf-8",
    )
    return repo


def _create_artifacts(
    tmp_path: Path, triples: tuple[str, ...] = _TEST_PLATFORMS
) -> Path:
    artifacts_dir = tmp_path / "artifacts"
    artifacts_dir.mkdir(parents=True)
    for triple in triples:
        ext = ".exe" if "-windows-" in triple else ""
        path = artifacts_dir / f"shrubbery-{triple}{ext}"
        path.write_bytes(f"bin-{triple}\n".encode("utf-8"))
    return artifacts_dir


def _aquery_json(
    executable: str,
    mnemonics: tuple[str, ...] = _DEFAULT_MNEMONICS,
) -> str:
    return json.dumps(
        {
            "actions": [
                {"mnemonic": m, "arguments": [executable, "subcmd"]} for m in mnemonics
            ]
        }
    )


def _write_fake_bazel(
    path: Path,
    log_path: Path,
    *,
    aquery_stdout: str,
    mod_graph_stdout: str = "prebuilt_toolchain@_\n└───rules_python@0.0.0\n",
    build_exit: int = 0,
    aquery_exit: int = 0,
    inspect_staged_dir: Path | None = None,
) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    aquery_file = path.parent / "aquery.json"
    aquery_file.write_text(aquery_stdout, encoding="utf-8")
    mod_graph_file = path.parent / "mod_graph.txt"
    mod_graph_file.write_text(mod_graph_stdout, encoding="utf-8")

    inspect_snippet = ""
    if inspect_staged_dir is not None:
        inspect_snippet = f"""
if [[ "$subcmd" == "build" ]]; then
  cp MODULE.bazel "{inspect_staged_dir}/consumer_MODULE.bazel"
  cp .bazelversion "{inspect_staged_dir}/consumer_.bazelversion"
  cp ../downloader_cfg.bazelrc "{inspect_staged_dir}/downloader_cfg.bazelrc"
  cp ../downloader_config.cfg "{inspect_staged_dir}/downloader_config.cfg"
  cp ../rules_python/MODULE.bazel "{inspect_staged_dir}/rp_MODULE.bazel"
  cp ../rules_python/python/private/artifacts_manifest.bzl "{inspect_staged_dir}/artifacts_manifest.bzl"
fi
"""

    return test_helpers.write_executable(
        path,
        f"""#!/usr/bin/env bash
set -euo pipefail
printf '%s\\n' "$*" >> "{log_path}"
# Skip startup flags (e.g. --output_base=...) before the Bazel subcommand.
subcmd=""
for arg in "$@"; do
  if [[ "$arg" != --* ]]; then
    subcmd="$arg"
    break
  fi
done
{inspect_snippet}
case "$subcmd" in
  build)
    exit {build_exit}
    ;;
  aquery)
    cat "{aquery_file}"
    if (( {aquery_exit} != 0 )); then
      echo "aquery stderr detail" >&2
      exit {aquery_exit}
    fi
    ;;
  mod)
    cat "{mod_graph_file}"
    ;;
  shutdown)
    exit 0
    ;;
  *)
    echo "unexpected bazel subcommand: $*" >&2
    exit 2
    ;;
esac
""",
    )


def _patch_env(
    monkeypatch: pytest.MonkeyPatch,
    repo: Path,
    fake_bin: Path,
    *,
    os_name: str = "linux",
    arch: str = "amd64",
) -> None:
    monkeypatch.setattr(verify_release_artifacts, "_REPO_ROOT", repo)
    monkeypatch.setattr(verified_download, "detect_os", lambda: os_name)
    monkeypatch.setattr(verified_download, "detect_arch", lambda: arch)
    monkeypatch.setenv("PATH", f"{fake_bin}{os.pathsep}{os.environ.get('PATH', '')}")


def test_success_and_staging(tmp_path, monkeypatch, capsys):
    repo = _create_mini_repo(tmp_path)
    artifacts_dir = _create_artifacts(tmp_path)
    staged_snapshot = tmp_path / "snapshot"
    staged_snapshot.mkdir()
    fake_bin = tmp_path / "bin"
    bazel_log = tmp_path / "bazel.log"
    _write_fake_bazel(
        fake_bin / "bazel",
        bazel_log,
        aquery_stdout=_aquery_json(_HOST_SHRUBBERY_PATH),
        inspect_staged_dir=staged_snapshot,
    )
    _patch_env(monkeypatch, repo, fake_bin)

    rc = verify_release_artifacts.main(["--", str(artifacts_dir)])
    assert rc == 0
    assert (
        "Verified 3 prebuilt toolchains and 4 consumer actions"
        in capsys.readouterr().out
    )

    # Verify staged release-like rules_python and consumer files.
    assert "\nTOOL_DEPS_DEV_ONLY = True\n" in (
        staged_snapshot / "rp_MODULE.bazel"
    ).read_text(encoding="utf-8")
    manifest_bzl = (staged_snapshot / "artifacts_manifest.bzl").read_text(
        encoding="utf-8"
    )
    assert artifacts_dir.resolve().as_uri() in manifest_bzl
    assert "https://github.com/" not in manifest_bzl

    downloader_rc = (staged_snapshot / "downloader_cfg.bazelrc").read_text(
        encoding="utf-8"
    )
    assert "common --http_timeout_scaling=10.0" in downloader_rc
    assert (
        "common --experimental_downloader_config=../downloader_config.cfg"
        in downloader_rc
    )
    assert "mirror.bazel.build" in (
        staged_snapshot / "downloader_config.cfg"
    ).read_text(encoding="utf-8")

    consumer_mod = (staged_snapshot / "consumer_MODULE.bazel").read_text(
        encoding="utf-8"
    )
    assert '"rules_python_tools",' in consumer_mod
    assert '"rules_python_shrubbery_aarch64_apple_darwin_toolchain",' in consumer_mod
    assert '"rules_python_shrubbery_x86_64_pc_windows_msvc_toolchain",' in consumer_mod
    assert (
        '"rules_python_shrubbery_x86_64_unknown_linux_musl_toolchain",' in consumer_mod
    )
    assert (staged_snapshot / "consumer_.bazelversion").read_text(
        encoding="utf-8"
    ) == "9.1.1\n"

    # Verify Bazel invocations: --nobuild, aquery, mod graph, and shutdown.
    invocations = bazel_log.read_text(encoding="utf-8").splitlines()
    assert len(invocations) == 4
    assert "build --nobuild " in invocations[0]
    assert "@rules_python_tools//toolchains:all" in invocations[0]
    assert (
        "@rules_python_shrubbery_aarch64_apple_darwin_toolchain//:toolchain"
        in invocations[0]
    )
    assert "aquery --output=jsonproto " in invocations[1]
    assert "mod graph " in invocations[2]
    assert invocations[3].endswith(" shutdown")


def test_rejects_missing_platform_and_non_linux_host(tmp_path, monkeypatch, capsys):
    repo = _create_mini_repo(tmp_path)
    artifacts_dir = _create_artifacts(tmp_path, ("x86_64-unknown-linux-musl",))
    _patch_env(monkeypatch, repo, tmp_path / "empty_bin")

    rc = verify_release_artifacts.main(["--", str(artifacts_dir)])
    assert rc == 1
    err = capsys.readouterr().err
    assert "missing platforms" in err
    assert "shrubbery_aarch64_apple_darwin" in err
    assert "shrubbery_x86_64_pc_windows_msvc" in err

    # Non-Linux host fails fast before invoking Bazel.
    full_artifacts = _create_artifacts(tmp_path / "full")
    _patch_env(monkeypatch, repo, tmp_path / "empty_bin", os_name="darwin")
    rc = verify_release_artifacts.main(["--", str(full_artifacts)])
    assert rc == 1
    assert "Unsupported host OS" in capsys.readouterr().err


@pytest.mark.parametrize(
    ("aquery_stdout", "mod_graph_stdout", "build_exit", "aquery_exit", "expected_errs"),
    [
        (
            _aquery_json("bazel-out/k8-opt/bin/python/fallback.py"),
            "prebuilt_toolchain@_\n",
            0,
            0,
            ("unexpected executable",),
        ),
        (
            _aquery_json(_HOST_SHRUBBERY_PATH, mnemonics=("PyWheel",)),
            "prebuilt_toolchain@_\n",
            0,
            0,
            ("Expected actions missing from aquery output",),
        ),
        (
            "{not-valid-json",
            "prebuilt_toolchain@_\n",
            0,
            0,
            ("JSONDecodeError", "Failed to parse bazel aquery"),
        ),
        (
            "aquery partial stdout",
            "prebuilt_toolchain@_\n",
            0,
            2,
            (
                "Bazel command failed (exit 2)",
                "==================== STDOUT BEGIN ====================",
                "aquery partial stdout",
                "==================== STDERR BEGIN ====================",
                "aquery stderr detail",
            ),
        ),
        (
            _aquery_json(_HOST_SHRUBBERY_PATH),
            "prebuilt_toolchain@_\n└───rules_python@0.0.0\n    └───rules_rust@0.75.0\n",
            0,
            0,
            ("rules_rust",),
        ),
        (
            _aquery_json(_HOST_SHRUBBERY_PATH),
            "prebuilt_toolchain@_\n",
            1,
            0,
            ("Bazel command failed (exit 1)",),
        ),
    ],
)
def test_failure_modes(
    tmp_path,
    monkeypatch,
    capsys,
    aquery_stdout,
    mod_graph_stdout,
    build_exit,
    aquery_exit,
    expected_errs,
):
    repo = _create_mini_repo(tmp_path)
    artifacts_dir = _create_artifacts(tmp_path)
    fake_bin = tmp_path / "bin"
    bazel_log = tmp_path / "bazel.log"
    _write_fake_bazel(
        fake_bin / "bazel",
        bazel_log,
        aquery_stdout=aquery_stdout,
        mod_graph_stdout=mod_graph_stdout,
        build_exit=build_exit,
        aquery_exit=aquery_exit,
    )
    _patch_env(monkeypatch, repo, fake_bin)

    rc = verify_release_artifacts.main(["--", str(artifacts_dir)])
    assert rc == 1
    stderr = capsys.readouterr().err
    for snippet in expected_errs:
        assert snippet in stderr
    # Shutdown always runs in the finally block.
    assert bazel_log.read_text(encoding="utf-8").splitlines()[-1].endswith(" shutdown")


def test_shell_wrapper(fake_repo, tmp_path):
    repo, _ = fake_repo
    fake_bin = tmp_path / "bin"
    bk_log = tmp_path / "bk.log"
    verifier_log = tmp_path / "verifier.log"

    test_helpers.write_executable(
        fake_bin / "bazel",
        '#!/usr/bin/env bash\necho "bazel 9.1.1"\n',
    )
    test_helpers.write_executable(
        repo / "dev/buildkite/verify_release_artifacts.py",
        f'#!/usr/bin/env bash\nprintf "%s\\n" "$*" >> "{verifier_log}"\n',
    )
    test_helpers.write_executable(
        fake_bin / "buildkite-agent",
        f"""#!/usr/bin/env bash
set -euo pipefail
printf '%s\\n' "$*" >> "{bk_log}"
if [[ "$1 $2" == "artifact download" && "${{FAKE_EMPTY_DOWNLOAD:-0}}" != "1" ]]; then
  mkdir --parents release-artifacts
  printf 'linux-bin' > release-artifacts/shrubbery-x86_64-unknown-linux-musl
fi
""",
    )

    # Unexpected arguments fail before modifying the workspace.
    bad_args = subprocess.run(
        ["dev/buildkite/verify_release_artifacts.sh", "--unexpected"],
        cwd=repo,
        env=test_helpers.base_env(fake_bin, tmp_path),
        capture_output=True,
        text=True,
        check=False,
    )
    assert bad_args.returncode == 1
    assert "Usage:" in bad_args.stderr
    assert not bk_log.exists()

    subprocess.run(
        ["dev/buildkite/verify_release_artifacts.sh"],
        cwd=repo,
        env=test_helpers.base_env(fake_bin, tmp_path),
        check=True,
    )
    assert bk_log.read_text(encoding="utf-8").splitlines() == [
        "artifact download release-artifacts/* .",
    ]
    assert verifier_log.read_text(encoding="utf-8").splitlines() == [
        "-- release-artifacts",
    ]

    # Empty artifact download fails before invoking the Python verifier.
    verifier_log.unlink()
    empty_res = subprocess.run(
        ["dev/buildkite/verify_release_artifacts.sh"],
        cwd=repo,
        env=test_helpers.base_env(fake_bin, tmp_path, FAKE_EMPTY_DOWNLOAD="1"),
        capture_output=True,
        text=True,
        check=False,
    )
    assert empty_res.returncode == 1
    assert not verifier_log.exists()
