"""Tests for the Buildkite release-artifact pipeline generator and scripts."""

from __future__ import annotations

import asyncio
import hashlib
import json
import os
import re
import shutil
import subprocess
import tarfile
from pathlib import PureWindowsPath

import download_bazel
import pipeline
import pytest
import setup_bazel
import setup_python
import test_helpers
import verified_download

pytest_plugins = ["test_helpers"]


def test_executable_emits_json():
    expected_build_keys = [
        "build-cross",
        "build-i686-pc-windows-msvc",
    ]

    result = subprocess.run(
        [str(test_helpers.repo_root() / "dev/buildkite/pipeline.py")],
        capture_output=True,
        text=True,
        check=True,
    )
    steps = json.loads(result.stdout)["steps"]
    assert [step["key"] for step in steps] == [
        *expected_build_keys,
        "verify-artifacts",
    ]

    by_key = {step["key"]: step for step in steps}
    assert by_key["build-cross"]["agents"] == {"queue": "linux-medium"}
    assert by_key["build-cross"]["command"] == (
        "dev/buildkite/build_release_artifact.sh cross"
    )
    win_step = by_key["build-i686-pc-windows-msvc"]
    assert win_step["agents"] == {"queue": "windows-medium"}
    assert win_step["command"] == (
        r'"%ProgramFiles%\Git\bin\bash.exe"'
        " dev/buildkite/build_release_artifact.sh i686-pc-windows-msvc"
    )
    verify_step = by_key["verify-artifacts"]
    assert verify_step["agents"] == {"queue": "linux-small"}
    assert verify_step["timeout_in_minutes"] == 30
    assert verify_step["command"] == "dev/buildkite/verify_release_artifacts.sh"
    assert verify_step["depends_on"] == expected_build_keys

    for step in steps:
        assert "publish" not in step["command"]
        assert step["timeout_in_minutes"] > 0


def test_release_embed_label_from_env():
    """pipeline.py emits stamped commands when RULES_PYTHON_RELEASE_REF is set."""
    root = test_helpers.repo_root()
    env_clean = {k: v for k, v in os.environ.items() if k != pipeline.RELEASE_REF_ENV}

    env_res = subprocess.run(
        [str(root / "dev/buildkite/pipeline.py")],
        env={**env_clean, pipeline.RELEASE_REF_ENV: "2.6.0-rc0"},
        capture_output=True,
        text=True,
        check=True,
    )
    steps = json.loads(env_res.stdout)["steps"]
    by_key = {step["key"]: step for step in steps}
    assert by_key["build-cross"]["command"] == (
        "dev/buildkite/build_release_artifact.sh --embed-label=2.6.0-rc0 -- cross"
    )
    assert by_key["build-i686-pc-windows-msvc"]["command"] == (
        r'"%ProgramFiles%\Git\bin\bash.exe"'
        " dev/buildkite/build_release_artifact.sh --embed-label=2.6.0-rc0"
        " -- i686-pc-windows-msvc"
    )
    assert by_key["verify-artifacts"]["command"] == (
        "dev/buildkite/verify_release_artifacts.sh"
    )

    # Unsafe embed labels in RULES_PYTHON_RELEASE_REF fail closed.
    for bad_label in (
        "-bad",
        "2.6.0;echo",
        "a..b",
        "2.6.0\nforged",
        "%PATH%",
        ".",
        "release/./1.0",
        "release/.",
        "release//1.0",
        "release/",
    ):
        bad_res = subprocess.run(
            [str(root / "dev/buildkite/pipeline.py")],
            env={**env_clean, pipeline.RELEASE_REF_ENV: bad_label},
            capture_output=True,
            text=True,
            check=False,
        )
        assert bad_res.returncode == 1
        assert "Invalid release embed label" in bad_res.stderr

    with pytest.raises(ValueError, match="Invalid release embed label"):
        pipeline.validate_embed_label("")


def test_scripts_are_safe_for_presubmit():
    """Verifies Buildkite scripts never publish to PyPI, GitHub Releases, or BCR."""
    root = test_helpers.repo_root() / "dev/buildkite"
    script_names = (
        "build_release_artifact.sh",
        "pipeline.py",
        "release_build.py",
        "setup_bazel.py",
        "setup_python.py",
        "verify_release_artifacts.sh",
    )
    forbidden = (
        "twine upload",
        "bazel run",
        "gh release",
        "action-gh-release",
        "publish-to-bcr",
        "pypi.org",
        "PYPI_API_TOKEN",
    )
    for name in script_names:
        text = (root / name).read_text(encoding="utf-8")
        for token in forbidden:
            assert token not in text, f"{name} must not reference {token!r}"


def _parse_platform_names(build_file_text: str) -> set[str]:
    platforms = re.findall(
        r'^platform\(\s*name = "([^"]+)",', build_file_text, re.MULTILINE
    )
    calls = re.findall(r"^platform\(", build_file_text, re.MULTILINE)
    assert platforms, "No platforms found in BUILD.bazel"
    assert len(platforms) == len(calls), "Couldn't parse every platform's name"
    return set(platforms)


def _triple_cpu_os(triple: str) -> tuple[str, str]:
    cpu = triple.split("-", 1)[0]
    if triple.endswith("-apple-darwin"):
        return (cpu, "macos")
    if "-pc-windows-" in triple:
        return (cpu, "windows")
    if "-linux-" in triple:
        return (cpu, "linux")
    raise AssertionError(f"Unsupported platform triple: {triple}")


def test_matrix_matches_dev_platforms():
    """Buildkite pipeline + CROSS_BUILT_PLATFORMS cover all released platforms."""
    root = test_helpers.repo_root()
    declared_platforms = _parse_platform_names(
        (root / "dev/platforms/BUILD.bazel").read_text(encoding="utf-8")
    )

    release_files_bzl = (root / "dev/release_artifacts/release_files.bzl").read_text(
        encoding="utf-8"
    )
    match = re.search(
        r"^CROSS_BUILT_PLATFORMS\s*=\s*\[(.*?)\]",
        release_files_bzl,
        re.MULTILINE | re.DOTALL,
    )
    assert match, "CROSS_BUILT_PLATFORMS not found in release_files.bzl"
    cross_labels = re.findall(r'"(//dev/platforms:[^"]+)"', match.group(1))
    assert cross_labels, "No platform labels found in CROSS_BUILT_PLATFORMS"

    cross_triples: list[str] = []
    for label in cross_labels:
        name = label.removeprefix("//dev/platforms:")
        assert name in declared_platforms, f"Unknown platform: {label}"
        cross_triples.append(name)
    assert len(cross_triples) == len(set(cross_triples))

    expected_by_cpu_os: dict[tuple[str, str], str] = {}
    for triple in sorted(declared_platforms):
        key = _triple_cpu_os(triple)
        existing = expected_by_cpu_os.get(key)
        if existing is None:
            expected_by_cpu_os[key] = triple
            continue
        cpu, os_name = key
        assert os_name == "windows" and {existing, triple} == {
            f"{cpu}-pc-windows-gnullvm",
            f"{cpu}-pc-windows-msvc",
        }, f"Unexpected duplicate platform for {key}: {existing}, {triple}"
        expected_by_cpu_os[key] = f"{cpu}-pc-windows-gnullvm"
    expected_released = set(expected_by_cpu_os.values())

    for steps in (
        pipeline.pipeline()["steps"],
        pipeline.pipeline(embed_label="2.6.0")["steps"],
    ):
        bk_triples = [
            step["key"].removeprefix("build-")
            for step in steps
            if step["key"].startswith("build-")
        ]
        assert len(bk_triples) == len(set(bk_triples))
        built_triples: list[str] = []
        for triple in bk_triples:
            if triple == "cross":
                built_triples.extend(cross_triples)
            else:
                assert triple in declared_platforms
                built_triples.append(triple)
        assert len(built_triples) == len(set(built_triples))
        assert set(built_triples) == expected_released


def test_setup_bazel_delegates_to_download_bazel_when_missing(
    tmp_path, monkeypatch, capsys
):
    """setup_bazel.py uses dev/download_bazel.py when neither bazel nor bazelisk is on PATH."""
    calls: list[tuple[str, tuple[float, int, float]]] = []
    downloaded_bin = tmp_path / "downloaded_bazel_bin"

    async def fake_setup_bazelisk(*, timeout, max_attempts, initial_delay):
        calls.append(("setup_bazelisk", (timeout, max_attempts, initial_delay)))
        verified_download.prepend_to_path(downloaded_bin)

    async def fake_download_bazel(*, timeout, max_attempts, initial_delay):
        calls.append(("download_bazel", (timeout, max_attempts, initial_delay)))

    original_path = str(tmp_path / "empty_bin")
    monkeypatch.setenv("PATH", original_path)
    monkeypatch.delenv("BUILDKITE", raising=False)
    monkeypatch.setattr(setup_bazel, "_REPO_ROOT", tmp_path)
    monkeypatch.setattr(verified_download, "detect_os", lambda: "linux")
    monkeypatch.setattr(download_bazel, "_setup_bazelisk", fake_setup_bazelisk)
    monkeypatch.setattr(download_bazel, "_download_bazel", fake_download_bazel)

    exit_code = setup_bazel.main([])

    assert exit_code == 0
    assert (
        capsys.readouterr().out.strip()
        == f"{downloaded_bin}{os.pathsep}{original_path}"
    )
    assert os.environ["PATH"] == original_path
    assert calls == [
        ("setup_bazelisk", (60.0, 3, 2.0)),
        ("download_bazel", (60.0, 3, 2.0)),
    ]
    assert not (tmp_path / "user.bazelrc").exists()

    # Unexpected positional command arguments are rejected.
    with pytest.raises(SystemExit) as exc_info:
        setup_bazel.main(["--", "true"])
    assert exc_info.value.code != 0


def test_setup_bazel_writes_short_windows_output_user_root(tmp_path, monkeypatch):
    """Windows Buildkite jobs use a short output_user_root to avoid MAX_PATH."""
    monkeypatch.setenv("BUILDKITE", "true")
    monkeypatch.setattr(setup_bazel, "_REPO_ROOT", tmp_path)

    # Non-Windows does not add --output_user_root.
    monkeypatch.setattr(verified_download, "detect_os", lambda: "linux")
    setup_bazel.write_buildkite_bazelrc()
    linux_rc = (tmp_path / "user.bazelrc").read_text(encoding="utf-8")
    assert "--output_user_root=" not in linux_rc

    # Windows with a local drive uses <drive>/b; non-drive paths fall back to C:/b.
    monkeypatch.setattr(verified_download, "detect_os", lambda: "windows")
    monkeypatch.setattr(
        setup_bazel,
        "_REPO_ROOT",
        PureWindowsPath(r"D:\buildkite\builds\agent\bazel-contrib\rules-python"),
    )
    assert setup_bazel._windows_output_user_root() == "D:/b"

    monkeypatch.setattr(
        setup_bazel,
        "_REPO_ROOT",
        PureWindowsPath(r"\\server\share\rules-python"),
    )
    assert setup_bazel._windows_output_user_root() == "C:/b"

    # End-to-end write_buildkite_bazelrc on Windows writes startup --output_user_root.
    # POSIX tmp_path has no drive letter, exercising the C:/b fallback directly.
    (tmp_path / "user.bazelrc").unlink()
    monkeypatch.setattr(setup_bazel, "_REPO_ROOT", tmp_path)
    setup_bazel.write_buildkite_bazelrc()
    win_rc = (tmp_path / "user.bazelrc").read_text(encoding="utf-8")
    assert "startup --output_user_root=C:/b" in win_rc


def test_build_sh_strict_vs_warning_only_and_staging(fake_repo, tmp_path):
    repo, _ = fake_repo
    fake_bin = tmp_path / "bin"
    bazel_log = tmp_path / "bazel.log"
    _write = test_helpers.write_executable
    _write(
        fake_bin / "bazel",
        f"""#!/usr/bin/env bash
set -euo pipefail
printf '%s\\n' "$*" >> "{bazel_log}"
if [[ "${{FAKE_BAZEL_EXIT:-0}}" != "0" ]]; then
  exit "$FAKE_BAZEL_EXIT"
fi
# -p: --parents (short flag for macOS/BSD compatibility).
mkdir -p bazel-bin/dev/release_artifacts
printf 'binary-payload' > bazel-bin/dev/release_artifacts/shrubbery-x86_64-unknown-linux-musl
printf 'bazel-bin/dev/release_artifacts/shrubbery-x86_64-unknown-linux-musl\\n' \
  > bazel-bin/dev/release_artifacts/cross_compiled_artifacts.txt
printf 'cross-payload' > bazel-bin/dev/release_artifacts/shrubbery-s390x-unknown-linux-gnu
printf 'bazel-bin/dev/release_artifacts/shrubbery-s390x-unknown-linux-gnu\\n' \
  > bazel-bin/dev/release_artifacts/cross_built_artifacts.txt
""",
    )

    # Default (GHA) mode warns and exits 0 on build failure without staging.
    gh_output = tmp_path / "github_output.txt"
    warn_res = subprocess.run(
        ["dev/release_artifacts/build.sh", "--", "abc123", "linux"],
        cwd=repo,
        env=test_helpers.base_env(
            fake_bin,
            tmp_path,
            FAKE_BAZEL_EXIT="1",
            GITHUB_OUTPUT=str(gh_output),
        ),
        capture_output=True,
        text=True,
        check=False,
    )
    assert warn_res.returncode == 0
    assert "::warning::" in warn_res.stdout
    assert not (repo / "release-artifacts").exists()
    assert not gh_output.exists()

    # --fail-on-error (Buildkite) mode propagates Bazel's exit status.
    for code in (1, 3, 37):
        strict_res = subprocess.run(
            [
                "dev/release_artifacts/build.sh",
                "--fail-on-error",
                "--",
                "abc123",
                "linux",
            ],
            cwd=repo,
            env=test_helpers.base_env(fake_bin, tmp_path, FAKE_BAZEL_EXIT=str(code)),
            capture_output=True,
            text=True,
            check=False,
        )
        assert strict_res.returncode == code
        assert not (repo / "release-artifacts").exists()

    # Empty embed_label (PR builds) omits --stamp and --embed_label while
    # still staging files without GITHUB_OUTPUT.
    bazel_log.unlink()
    ok_res = subprocess.run(
        [
            "dev/release_artifacts/build.sh",
            "--fail-on-error",
            "--",
            "",
            "linux",
        ],
        cwd=repo,
        env=test_helpers.base_env(fake_bin, tmp_path),
        capture_output=True,
        text=True,
        check=True,
    )
    assert ok_res.returncode == 0
    pr_bazel_args = bazel_log.read_text(encoding="utf-8")
    assert "--stamp" not in pr_bazel_args
    assert "--embed_label" not in pr_bazel_args
    assert (
        repo / "release-artifacts/shrubbery-x86_64-unknown-linux-musl"
    ).read_text() == "binary-payload"

    # Non-empty embed_label with GITHUB_OUTPUT stamps and writes `files=...`.
    bazel_log.unlink()
    subprocess.run(
        ["dev/release_artifacts/build.sh", "--", "2.5.0", "linux"],
        cwd=repo,
        env=test_helpers.base_env(fake_bin, tmp_path, GITHUB_OUTPUT=str(gh_output)),
        check=True,
    )
    release_bazel_args = bazel_log.read_text(encoding="utf-8")
    assert "--stamp" in release_bazel_args
    assert "--embed_label=2.5.0" in release_bazel_args
    assert gh_output.read_text(encoding="utf-8") == "files=release-artifacts/*\n"

    # "cross" mode uses --config=release_cross and stages cross_built_artifacts.
    bazel_log.unlink()
    subprocess.run(
        ["dev/release_artifacts/build.sh", "--fail-on-error", "--", "", "cross"],
        cwd=repo,
        env=test_helpers.base_env(fake_bin, tmp_path),
        check=True,
    )
    cross_bazel_args = bazel_log.read_text(encoding="utf-8")
    assert "--config=release_cross" in cross_bazel_args
    assert "//dev/release_artifacts:cross_built_artifacts" in cross_bazel_args
    assert (
        repo / "release-artifacts/shrubbery-s390x-unknown-linux-gnu"
    ).read_text() == "cross-payload"


def test_build_sh_validates_arg_count_and_sanitizes_unknown_option(fake_repo, tmp_path):
    repo, _ = fake_repo
    fake_bin = tmp_path / "bin"

    # Missing positional args and trailing option after positionals both fail.
    for bad_args in (
        [],
        ["abc123"],
        ["abc123", "linux", "--fail-on-error"],
    ):
        res = subprocess.run(
            ["dev/release_artifacts/build.sh", *bad_args],
            cwd=repo,
            env=test_helpers.base_env(fake_bin, tmp_path),
            capture_output=True,
            text=True,
            check=False,
        )
        assert res.returncode == 1
        assert "Usage:" in res.stderr

    # Unknown option with injected newline strips CR/LF so no extra workflow
    # command line is forged.
    bad_opt = "--bogus\n::error::forged"
    opt_res = subprocess.run(
        ["dev/release_artifacts/build.sh", bad_opt, "abc123", "linux"],
        cwd=repo,
        env=test_helpers.base_env(fake_bin, tmp_path),
        capture_output=True,
        text=True,
        check=False,
    )
    assert opt_res.returncode == 1
    assert opt_res.stderr.splitlines() == [
        "::error::Unknown option: --bogus::error::forged"
    ]


def test_build_release_artifact_success_and_user_bazelrc(fake_repo, tmp_path):
    repo, _ = fake_repo
    fake_bin = tmp_path / "bin"
    bazel_log = tmp_path / "bazel.log"
    verify_log = tmp_path / "verify.log"
    bk_log = tmp_path / "bk.log"

    test_helpers.write_executable(
        fake_bin / "bazel",
        f"""#!/usr/bin/env bash
set -euo pipefail
printf '%s\\n' "$*" >> "{bazel_log}"
if [[ "$1" == "--version" ]]; then
  echo "bazel 9.1.1"
  exit 0
fi
# -p: --parents (short flag for macOS/BSD compatibility).
mkdir -p bazel-bin/dev/release_artifacts
printf 'bin1' > bazel-bin/dev/release_artifacts/shrubbery-aarch64-apple-darwin
printf 'bazel-bin/dev/release_artifacts/shrubbery-aarch64-apple-darwin\\n' \
  > bazel-bin/dev/release_artifacts/artifacts_for_release.txt
""",
    )
    test_helpers.write_executable(
        repo / "dev/release_artifacts/verify.sh",
        f"""#!/usr/bin/env bash
set -euo pipefail
printf '%s\\n' "$*" >> "{verify_log}"
""",
    )
    test_helpers.write_executable(
        fake_bin / "buildkite-agent",
        f"""#!/usr/bin/env bash
set -euo pipefail
printf '%s\\n' "$*" >> "{bk_log}"
""",
    )

    # Without BUILDKITE set, user.bazelrc is not created and PR-style builds
    # omit --stamp/--embed_label to preserve remote cache hits.
    subprocess.run(
        ["dev/buildkite/build_release_artifact.sh", "aarch64-apple-darwin"],
        cwd=repo,
        env=test_helpers.base_env(fake_bin, tmp_path),
        check=True,
    )
    assert not (repo / "user.bazelrc").exists()
    bazel_lines = bazel_log.read_text(encoding="utf-8").splitlines()
    assert bazel_lines[0] == "--version"
    assert "--stamp" not in bazel_lines[1]
    assert "--embed_label" not in bazel_lines[1]
    assert "--platforms=//dev/platforms:aarch64-apple-darwin" in bazel_lines[1]
    assert verify_log.read_text(encoding="utf-8").splitlines() == [
        "aarch64-apple-darwin"
    ]
    assert bk_log.read_text(encoding="utf-8").splitlines() == [
        "artifact upload release-artifacts/shrubbery-aarch64-apple-darwin"
    ]

    # With BUILDKITE=true, writes user.bazelrc while still omitting
    # --stamp/--embed_label (PR semantics).
    bazel_log.unlink()
    subprocess.run(
        ["dev/buildkite/build_release_artifact.sh", "aarch64-apple-darwin"],
        cwd=repo,
        env=test_helpers.base_env(
            fake_bin,
            tmp_path,
            BUILDKITE="true",
        ),
        check=True,
    )
    bazel_lines = bazel_log.read_text(encoding="utf-8").splitlines()
    assert "--stamp" not in bazel_lines[1]
    assert "--embed_label" not in bazel_lines[1]
    user_rc = (repo / "user.bazelrc").read_text(encoding="utf-8")
    assert "build --output_groups=-pyrefly" in user_rc
    assert (
        "build --//python/config_settings:py_pbs_distribution=install_only_stripped"
        in user_rc
    )
    assert "build --notrack_incremental_state" in user_rc
    assert "build --nokeep_state_after_build" in user_rc

    # With --embed-label, stamps the Bazel release build.
    bazel_log.unlink()
    subprocess.run(
        [
            "dev/buildkite/build_release_artifact.sh",
            "--embed-label=2.6.0",
            "--",
            "aarch64-apple-darwin",
        ],
        cwd=repo,
        env=test_helpers.base_env(fake_bin, tmp_path),
        check=True,
    )
    bazel_lines = bazel_log.read_text(encoding="utf-8").splitlines()
    assert "--stamp" in bazel_lines[1]
    assert "--embed_label=2.6.0" in bazel_lines[1]

    # Unknown option (and unsupported two-arg --embed-label form) sanitizes
    # control characters and exits non-zero.
    bad_opt_res = subprocess.run(
        [
            "dev/buildkite/build_release_artifact.sh",
            "--bogus\nforged",
            "aarch64-apple-darwin",
        ],
        cwd=repo,
        env=test_helpers.base_env(fake_bin, tmp_path),
        capture_output=True,
        text=True,
        check=False,
    )
    assert bad_opt_res.returncode == 1
    assert bad_opt_res.stderr.splitlines() == ["error: unknown option: --bogusforged"]

    two_arg_res = subprocess.run(
        [
            "dev/buildkite/build_release_artifact.sh",
            "--embed-label",
            "2.6.0",
            "aarch64-apple-darwin",
        ],
        cwd=repo,
        env=test_helpers.base_env(fake_bin, tmp_path),
        capture_output=True,
        text=True,
        check=False,
    )
    assert two_arg_res.returncode == 1
    assert two_arg_res.stderr.splitlines() == ["error: unknown option: --embed-label"]


@pytest.mark.parametrize("exit_code", [1, 3, 37])
def test_build_release_artifact_propagates_build_failure(
    fake_repo, tmp_path, exit_code
):
    repo, _ = fake_repo
    fake_bin = tmp_path / "bin"
    verify_log = tmp_path / "verify.log"
    bk_log = tmp_path / "bk.log"

    test_helpers.write_executable(
        fake_bin / "bazel",
        f"""#!/usr/bin/env bash
if [[ "$1" == "--version" ]]; then
  echo "bazel 9.1.1"
  exit 0
fi
exit {exit_code}
""",
    )
    test_helpers.write_executable(
        repo / "dev/release_artifacts/verify.sh",
        f'#!/usr/bin/env bash\necho "ran" >> "{verify_log}"\n',
    )
    test_helpers.write_executable(
        fake_bin / "buildkite-agent",
        f'#!/usr/bin/env bash\necho "$*" >> "{bk_log}"\n',
    )

    result = subprocess.run(
        ["dev/buildkite/build_release_artifact.sh", "linux"],
        cwd=repo,
        env=test_helpers.base_env(fake_bin, tmp_path),
        capture_output=True,
        text=True,
        check=False,
    )

    assert result.returncode == exit_code
    assert not verify_log.exists()
    assert not bk_log.exists()


def test_build_release_artifact_does_not_upload_on_verify_failure(fake_repo, tmp_path):
    repo, _ = fake_repo
    fake_bin = tmp_path / "bin"
    bk_log = tmp_path / "bk.log"

    test_helpers.write_executable(
        fake_bin / "bazel",
        """#!/usr/bin/env bash
set -euo pipefail
if [[ "$1" == "--version" ]]; then
  echo "bazel 9.1.1"
  exit 0
fi
# -p: --parents (short flag for macOS/BSD compatibility).
mkdir -p bazel-bin/dev/release_artifacts
printf 'bad-bin' > bazel-bin/dev/release_artifacts/shrubbery-x86_64-unknown-linux-musl
printf 'bazel-bin/dev/release_artifacts/shrubbery-x86_64-unknown-linux-musl\\n' \
  > bazel-bin/dev/release_artifacts/cross_compiled_artifacts.txt
""",
    )
    test_helpers.write_executable(
        repo / "dev/release_artifacts/verify.sh",
        "#!/usr/bin/env bash\nexit 1\n",
    )
    test_helpers.write_executable(
        fake_bin / "buildkite-agent",
        f'#!/usr/bin/env bash\necho "$*" >> "{bk_log}"\n',
    )

    result = subprocess.run(
        ["dev/buildkite/build_release_artifact.sh", "linux"],
        cwd=repo,
        env=test_helpers.base_env(fake_bin, tmp_path),
        capture_output=True,
        text=True,
        check=False,
    )

    assert result.returncode == 1
    assert not bk_log.exists()


def test_setup_bazel_retries_and_bazelisk_fallback(tmp_path, monkeypatch, capsys):
    fake_bin = tmp_path / "bin"
    counter_file = tmp_path / "attempts.txt"

    # Provide only `bazelisk` (not `bazel`) on a restricted PATH, failing twice
    # before succeeding on attempt 3.
    test_helpers.write_executable(
        fake_bin / "bazelisk",
        f"""#!/usr/bin/env bash
set -euo pipefail
count=0
if [[ -f "{counter_file}" ]]; then
  count="$(cat "{counter_file}")"
fi
count=$((count + 1))
printf '%s' "$count" > "{counter_file}"
if (( count < 3 )); then
  exit 1
fi
echo "bazel 9.1.1"
""",
    )
    # Symlink core POSIX tools needed while excluding any host `bazel` binary.
    for tool in ("bash", "cat"):
        tool_path = shutil.which(tool)
        assert tool_path is not None, f"Required tool missing: {tool}"  # type assert
        (fake_bin / tool).symlink_to(tool_path)

    xdg_cache = tmp_path / "xdg_cache"
    original_path = str(fake_bin)
    monkeypatch.setenv("HOME", str(tmp_path / "home"))
    monkeypatch.setenv("XDG_CACHE_HOME", str(xdg_cache))
    monkeypatch.setenv("PATH", original_path)
    monkeypatch.delenv("BUILDKITE", raising=False)
    monkeypatch.setattr(setup_bazel, "_REPO_ROOT", tmp_path)
    monkeypatch.setattr(setup_bazel, "_INITIAL_DELAY_SECONDS", 0.0)
    monkeypatch.setattr(setup_bazel, "_MAX_ATTEMPTS", 4)
    monkeypatch.setattr(verified_download, "detect_os", lambda: "linux")

    rc = setup_bazel.main([])
    captured = capsys.readouterr()
    expected_shim_dir = xdg_cache / "rules_python/bazel-shim"
    assert rc == 0
    assert counter_file.read_text(encoding="utf-8") == "3"
    assert captured.out.strip() == f"{expected_shim_dir}{os.pathsep}{original_path}"
    assert "bazel 9.1.1" in captured.err
    assert "bazel 9.1.1" not in captured.out
    assert os.environ["PATH"] == original_path
    # Persistent bazel shim remains usable after setup_bazel.py exits.
    assert (expected_shim_dir / "bazel").is_symlink()

    # Exhausting retries returns exit code 1 with an error on stderr.
    counter_file.write_text("0", encoding="utf-8")
    monkeypatch.setattr(setup_bazel, "_MAX_ATTEMPTS", 2)
    assert setup_bazel.main([]) == 1
    assert "Failed to download Bazel after 2 attempts" in capsys.readouterr().err
    assert counter_file.read_text(encoding="utf-8") == "2"


def test_setup_python_urls_cover_all_host_platforms_and_use_install_only_stripped():
    expected_keys = {
        "darwin-amd64",
        "darwin-arm64",
        "linux-amd64",
        "linux-arm64",
        "windows-amd64",
        "windows-arm64",
    }
    assert set(setup_python.PYTHON_URLS) == expected_keys
    for key, sources in setup_python.PYTHON_URLS.items():
        assert len(sources) == 2, f"Expected GitHub + Astral mirror for {key}"
        primary_url, primary_sha, primary_member = sources[0]
        mirror_url, mirror_sha, mirror_member = sources[1]
        assert primary_url.startswith(
            "https://github.com/astral-sh/python-build-standalone/releases/download/"
        )
        assert mirror_url.startswith(
            "https://releases.astral.sh/github/python-build-standalone/releases/download/"
        )
        assert primary_url.endswith("-install_only_stripped.tar.gz")
        assert mirror_url.endswith("-install_only_stripped.tar.gz")
        assert primary_sha == mirror_sha
        assert re.fullmatch(r"[0-9a-f]{64}", primary_sha)
        assert primary_member == ""
        assert mirror_member == ""


def test_setup_python_downloads_verifies_mirrors_caches_and_rejects_bad_sha(
    tmp_path, monkeypatch, capsys
):
    staging = tmp_path / "archive_src"
    test_helpers.write_executable(
        staging / "python/bin/python3",
        f'#!/usr/bin/env bash\necho "Python {setup_python.PYTHON_VERSION}"\n',
    )
    archive_path = tmp_path / "mirror/python-install_only_stripped.tar.gz"
    archive_path.parent.mkdir(parents=True, exist_ok=True)
    with tarfile.open(archive_path, "w:gz") as tar:
        tar.add(staging / "python", arcname="python")
    archive_sha = hashlib.sha256(archive_path.read_bytes()).hexdigest()

    # Put an older `python3` on PATH so setup_python installs the pinned one.
    old_bin = tmp_path / "old_bin"
    test_helpers.write_executable(
        old_bin / "python3", '#!/usr/bin/env bash\necho "Python 3.9.0"\n'
    )
    xdg_cache = tmp_path / "xdg_cache"
    missing_url = (tmp_path / "missing.tar.gz").as_uri()

    monkeypatch.setenv("PATH", f"{old_bin}{os.pathsep}{os.environ.get('PATH', '')}")
    original_path = os.environ["PATH"]
    monkeypatch.setenv("XDG_CACHE_HOME", str(xdg_cache))
    monkeypatch.setattr(verified_download, "detect_os", lambda: "linux")
    monkeypatch.setattr(verified_download, "detect_arch", lambda: "amd64")
    monkeypatch.setattr(setup_python, "_MAX_ATTEMPTS", 2)
    monkeypatch.setattr(setup_python, "_INITIAL_DELAY_SECONDS", 0.0)
    monkeypatch.setitem(
        setup_python.PYTHON_URLS,
        "linux-amd64",
        [
            (missing_url, archive_sha, ""),
            (archive_path.as_uri(), archive_sha, ""),
        ],
    )

    # First run falls back from missing primary to mirror, verifies SHA,
    # extracts, prints the updated PATH to stdout (routing warnings to stderr),
    # and leaves os.environ["PATH"] untouched for the caller.
    rc = setup_python.main([])
    assert rc == 0
    captured = capsys.readouterr()
    expected_bin_dir = xdg_cache / "rules_python/python" / archive_sha / "python/bin"
    expected_updated_path = f"{expected_bin_dir}{os.pathsep}{original_path}"
    assert captured.out.strip() == expected_updated_path
    assert f"::warning::Failed to fetch {missing_url}" in captured.err
    assert os.environ["PATH"] == original_path

    # Second run reuses the cached install (even after archive deletion) and
    # prints the same updated PATH string.
    archive_path.unlink()
    assert setup_python.main([]) == 0
    assert capsys.readouterr().out.strip() == expected_updated_path
    assert os.environ["PATH"] == original_path

    # When the matching Python bin directory is already first on PATH, it is
    # not duplicated.
    monkeypatch.setenv("PATH", expected_updated_path)
    assert setup_python.main([]) == 0
    assert capsys.readouterr().out.strip() == expected_updated_path
    monkeypatch.setenv("PATH", original_path)

    # Unexpected positional command arguments are rejected.
    with pytest.raises(SystemExit) as exc_info:
        setup_python.main(["--", "true"])
    assert exc_info.value.code != 0

    # Corrupted archive fails closed on SHA-256 mismatch without creating cache dir.
    bad_archive = tmp_path / "bad.tar.gz"
    bad_archive.write_bytes(b"corrupted-archive")
    bad_xdg = tmp_path / "bad_xdg"
    monkeypatch.setenv("XDG_CACHE_HOME", str(bad_xdg))
    monkeypatch.setitem(
        setup_python.PYTHON_URLS,
        "linux-amd64",
        [(bad_archive.as_uri(), archive_sha, "")],
    )
    assert setup_python.main([]) == 1
    assert not (bad_xdg / "rules_python/python" / archive_sha).exists()


def test_setup_python_windows_creates_python3_exe(tmp_path, monkeypatch):
    staging = tmp_path / "win_src"
    test_helpers.write_executable(
        staging / "python/python.exe",
        f'#!/usr/bin/env bash\necho "Python {setup_python.PYTHON_VERSION}"\n',
    )
    archive_path = tmp_path / "win_mirror/python-windows.tar.gz"
    archive_path.parent.mkdir(parents=True, exist_ok=True)
    with tarfile.open(archive_path, "w:gz") as tar:
        tar.add(staging / "python", arcname="python")
    archive_sha = hashlib.sha256(archive_path.read_bytes()).hexdigest()

    old_bin = tmp_path / "old_bin"
    test_helpers.write_executable(
        old_bin / "python3", '#!/usr/bin/env bash\necho "Python 3.9.0"\n'
    )
    fake_home = tmp_path / "win_home"

    monkeypatch.setenv("PATH", f"{old_bin}{os.pathsep}{os.environ.get('PATH', '')}")
    original_path = os.environ["PATH"]
    monkeypatch.setenv("HOME", str(fake_home))
    monkeypatch.setattr(verified_download, "detect_os", lambda: "windows")
    monkeypatch.setattr(verified_download, "detect_arch", lambda: "amd64")
    monkeypatch.setattr(setup_python, "_MAX_ATTEMPTS", 1)
    monkeypatch.setattr(setup_python, "_INITIAL_DELAY_SECONDS", 0.0)
    monkeypatch.setitem(
        setup_python.PYTHON_URLS,
        "windows-amd64",
        [(archive_path.as_uri(), archive_sha, "")],
    )

    python_bin = asyncio.run(setup_python.ensure_python())
    win_python_bin = (
        fake_home
        / "AppData/Local/rules_python/python"
        / archive_sha
        / "python/python3.exe"
    )
    assert python_bin == win_python_bin
    assert win_python_bin.is_file()
    assert os.environ["PATH"] == original_path
