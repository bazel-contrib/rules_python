"""Linux-only tests for dev/buildkite/verify_release_artifacts.sh."""

from __future__ import annotations

import subprocess

import test_helpers

pytest_plugins = ["test_helpers"]


def test_shell_wrapper(fake_repo, tmp_path):
    repo, _ = fake_repo
    fake_bin = tmp_path / "bin"
    bk_log = tmp_path / "bk.log"
    bazel_log = tmp_path / "bazel.log"

    test_helpers.write_executable(
        fake_bin / "bazel",
        f"""#!/usr/bin/env bash
set -euo pipefail
printf '%s\\n' "$*" >> "{bazel_log}"
if [[ "${{1:-}}" == "--version" ]]; then
  echo "bazel 9.1.1"
fi
""",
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
    assert bazel_log.read_text(encoding="utf-8").splitlines() == [
        "--version",
        (
            "test "
            f"--repo_env=RULES_PYTHON_RELEASE_ARTIFACTS_DIR={repo}/release-artifacts "
            "//tests/release_artifacts:verify_artifacts"
        ),
    ]

    # Empty artifact download fails before invoking Bazel.
    bazel_log.unlink()
    empty_res = subprocess.run(
        ["dev/buildkite/verify_release_artifacts.sh"],
        cwd=repo,
        env=test_helpers.base_env(fake_bin, tmp_path, FAKE_EMPTY_DOWNLOAD="1"),
        capture_output=True,
        text=True,
        check=False,
    )
    assert empty_res.returncode == 1
    assert not bazel_log.exists()
