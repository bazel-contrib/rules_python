"""Linux-only tests for dev/buildkite/package_release.sh."""

from __future__ import annotations

import hashlib
import json
import subprocess

import pytest
import test_helpers

pytest_plugins = ["test_helpers"]


def test_success_and_missing_artifacts(fake_repo, tmp_path):
    repo, head_sha = fake_repo
    fake_bin = tmp_path / "bin"
    archive_log = tmp_path / "archive.log"
    bk_log = tmp_path / "bk.log"

    test_helpers.write_executable(
        repo / ".github/workflows/create_archive_and_notes.sh",
        f"""#!/usr/bin/env bash
set -euo pipefail
printf 'tag=%s\\n' "${{1:-}}" >> "{archive_log}"
test -f artifacts_manifest.bzl
ref="${{1:-$(git rev-parse HEAD)}}"
printf 'archive' > "rules_python-${{ref}}.tar.gz"
printf 'notes' > release_notes.txt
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
  printf 'mac-bin' > release-artifacts/shrubbery-aarch64-apple-darwin
fi
""",
    )

    subprocess.run(
        ["dev/buildkite/package_release.sh"],
        cwd=repo,
        env=test_helpers.base_env(fake_bin, tmp_path),
        check=True,
    )

    sha_lines = (repo / "SHA256SUMS").read_text(encoding="utf-8").splitlines()
    expected_linux_sha = hashlib.sha256(b"linux-bin").hexdigest()
    expected_mac_sha = hashlib.sha256(b"mac-bin").hexdigest()
    assert any(
        expected_linux_sha in line and "shrubbery-x86_64-unknown-linux-musl" in line
        for line in sha_lines
    )
    assert any(
        expected_mac_sha in line and "shrubbery-aarch64-apple-darwin" in line
        for line in sha_lines
    )

    manifest = json.loads(
        (repo / "artifacts_manifest.json").read_text(encoding="utf-8")
    )
    names = [entry["name"] for entry in manifest["artifacts"]["shrubbery"]]
    assert names == [
        "shrubbery_aarch64_apple_darwin",
        "shrubbery_x86_64_unknown_linux_musl",
    ]
    assert (repo / "artifacts_manifest.bzl").is_file()
    assert archive_log.read_text(encoding="utf-8") == "tag=\n"
    assert bk_log.read_text(encoding="utf-8").splitlines() == [
        "artifact download release-artifacts/* .",
        f"artifact upload artifacts_manifest.json;rules_python-{head_sha}.tar.gz;release_notes.txt;SHA256SUMS",
    ]

    # Empty download fails without uploading.
    bk_log.unlink()
    empty_res = subprocess.run(
        ["dev/buildkite/package_release.sh"],
        cwd=repo,
        env=test_helpers.base_env(fake_bin, tmp_path, FAKE_EMPTY_DOWNLOAD="1"),
        capture_output=True,
        text=True,
        check=False,
    )
    assert empty_res.returncode == 1
    assert bk_log.read_text(encoding="utf-8").splitlines() == [
        "artifact download release-artifacts/* .",
    ]


@pytest.mark.parametrize(
    "bad_tag",
    [
        "-leading-dash",
        ".",
        "..",
        "1..2",
        "refs/tags/1.0.0",
        "1.0:2.0",
        "1.0;evil",
        "1.0 2.0",
        "1.0\n2.0",
        "1.0é",
    ],
)
def test_rejects_invalid_buildkite_tag(fake_repo, tmp_path, bad_tag):
    repo, _ = fake_repo
    fake_bin = tmp_path / "bin"
    bk_log = tmp_path / "bk.log"
    test_helpers.write_executable(
        fake_bin / "buildkite-agent",
        f'#!/usr/bin/env bash\nprintf "%s\\n" "$*" >> "{bk_log}"\n',
    )

    res = subprocess.run(
        ["dev/buildkite/package_release.sh"],
        cwd=repo,
        env=test_helpers.base_env(fake_bin, tmp_path, BUILDKITE_TAG=bad_tag),
        capture_output=True,
        text=True,
        check=False,
    )
    assert res.returncode == 1
    assert not bk_log.exists()
