"""Unit tests for dev/buildkite/release_build.py."""

from __future__ import annotations

import asyncio
import hashlib
import json
import os
import sys
from pathlib import Path

import pytest
import release_build
import test_helpers

_COMMIT_SHA = "a" * 40
_JOB_LINUX = "11111111-1111-1111-1111-111111111111"
_JOB_WIN = "22222222-2222-2222-2222-222222222222"
_JOB_RETRIED = "33333333-3333-3333-3333-333333333333"
_JOB_SOFT_FAILED = "44444444-4444-4444-4444-444444444444"
_JOB_VERIFY = "55555555-5555-5555-5555-555555555555"
_ART_LINUX = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"
_ART_WIN = "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"
_ART_RETRIED = "cccccccc-cccc-cccc-cccc-cccccccccccc"
_ART_SOFT = "dddddddd-dddd-dddd-dddd-dddddddddddd"
_ART_LOG = "eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee"
_FAKE_BK_SCRIPT = Path(__file__).resolve().parent / "fake_bk.py"


@pytest.fixture(name="fake_bk")
def fixture_fake_bk(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> _FakeBk:
    bk = _FakeBk(tmp_path / "fake_bk")
    monkeypatch.setenv("BUILDKITE_API_TOKEN", "mock-buildkite-token")
    return bk


def _bk_flag(fake_bk: _FakeBk) -> str:
    return f"--bk-bin={fake_bk.bin_path}"


def test_trigger_build_invokes_bk_and_writes_outputs(
    fake_bk: _FakeBk,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    capsys: pytest.CaptureFixture[str],
) -> None:
    gh_output = tmp_path / "gh_output.txt"
    monkeypatch.setenv("GITHUB_OUTPUT", str(gh_output))

    rc = release_build.main(
        ["trigger", _bk_flag(fake_bk), "--ref=2.6.0", f"--commit={_COMMIT_SHA}"]
    )
    assert rc == 0
    out = capsys.readouterr().out
    assert "Triggering Buildkite build on bazel-contrib/rules-python" in out
    assert "Running: bk build create" in out
    assert "Triggered Buildkite build #42:" in out

    calls = fake_bk.calls()
    assert len(calls) == 1
    assert calls[0]["org"] == "bazel-contrib"
    assert calls[0]["has_token"] is True
    assert calls[0]["no_input"] == "true"
    assert calls[0]["no_pager"] == "true"
    assert calls[0]["argv"] == [
        "build",
        "create",
        "--yes",
        "--no-input",
        "--no-pager",
        "--pipeline=bazel-contrib/rules-python",
        f"--commit={_COMMIT_SHA}",
        "--branch=2.6.0",
        "--ignore-branch-filters",
        "--message=Release artifacts for 2.6.0",
        "--env=RULES_PYTHON_RELEASE_REF=2.6.0",
    ]
    assert gh_output.read_text(encoding="utf-8").splitlines() == [
        "build_number=42",
        "build_url=https://buildkite.com/bazel-contrib/rules-python/builds/42",
    ]


def test_trigger_missing_token_and_warn_on_error(
    fake_bk: _FakeBk,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    capsys: pytest.CaptureFixture[str],
) -> None:
    gh_output = tmp_path / "gh_output.txt"
    monkeypatch.setenv("GITHUB_OUTPUT", str(gh_output))
    monkeypatch.delenv("BUILDKITE_API_TOKEN", raising=False)

    assert (
        release_build.main(
            ["trigger", _bk_flag(fake_bk), "--ref=2.6.0", f"--commit={_COMMIT_SHA}"]
        )
        == 1
    )
    assert "Missing BUILDKITE_API_TOKEN" in capsys.readouterr().err
    assert not gh_output.exists()

    assert (
        release_build.main(
            [
                "trigger",
                _bk_flag(fake_bk),
                "--warn-on-error",
                "--ref=2.6.0",
                f"--commit={_COMMIT_SHA}",
            ]
        )
        == 0
    )
    out = capsys.readouterr().out
    assert "::warning::" in out
    assert "Missing BUILDKITE_API_TOKEN" in out
    assert not gh_output.exists()


def test_trigger_formats_stdout_and_stderr_banners_on_failure(
    fake_bk: _FakeBk,
    capsys: pytest.CaptureFixture[str],
) -> None:
    fake_bk.state["create_rc"] = 1
    fake_bk.state["create_stdout"] = "partial stdout line\n"
    fake_bk.state["create_stderr"] = "api error detail\n"
    fake_bk.save()

    rc = release_build.main(
        ["trigger", _bk_flag(fake_bk), "--ref=2.6.0", f"--commit={_COMMIT_SHA}"]
    )
    assert rc == 1
    err = capsys.readouterr().err
    assert "==================== STDOUT BEGIN ====================" in err
    assert "partial stdout line" in err
    assert "==================== STDOUT END ====================" in err
    assert "==================== STDERR BEGIN ====================" in err
    assert "api error detail" in err
    assert "==================== STDERR END ====================" in err
    error_lines = [line for line in err.splitlines() if line.startswith("::error::")]
    assert len(error_lines) == 1
    assert "bk build create exited with status 1" in error_lines[0]


def test_input_validation_and_oserror_handling(
    fake_bk: _FakeBk,
    tmp_path: Path,
    capsys: pytest.CaptureFixture[str],
) -> None:
    # Invalid commit SHA.
    assert (
        release_build.main(
            ["trigger", _bk_flag(fake_bk), "--ref=2.6.0", "--commit=not-a-sha"]
        )
        == 1
    )
    assert "Invalid commit SHA" in capsys.readouterr().err

    # Invalid release ref.
    assert (
        release_build.main(
            [
                "trigger",
                _bk_flag(fake_bk),
                "--ref=release/./1.0",
                f"--commit={_COMMIT_SHA}",
            ]
        )
        == 1
    )
    assert "Invalid release embed label" in capsys.readouterr().err

    # Invalid build number, poll interval, and timeout.
    for bad_args, expected in (
        (["wait", _bk_flag(fake_bk), "--build-number=0"], "Invalid Buildkite build"),
        (["wait", _bk_flag(fake_bk), "--build-number=-3"], "Invalid Buildkite build"),
        (
            ["wait", _bk_flag(fake_bk), "--build-number=1", "--poll-interval=0"],
            "--poll-interval must be at least 1",
        ),
        (
            ["wait", _bk_flag(fake_bk), "--build-number=1", "--timeout=0"],
            "--timeout must be positive",
        ),
    ):
        assert release_build.main(bad_args) == 1
        assert expected in capsys.readouterr().err

    # Non-executable bk binary raises OSError, caught cleanly under --warn-on-error.
    non_exec = tmp_path / "not_executable_bk"
    non_exec.write_text("#!/bin/sh\n", encoding="utf-8")
    non_exec.chmod(0o644)
    assert (
        release_build.main(
            [
                "trigger",
                f"--bk-bin={non_exec}",
                "--warn-on-error",
                "--ref=2.6.0",
                f"--commit={_COMMIT_SHA}",
            ]
        )
        == 0
    )
    out = capsys.readouterr().out
    assert "::warning::" in out
    assert "Failed to execute bk build create" in out


def test_wait_watches_and_confirms_passed_state(
    fake_bk: _FakeBk,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    capsys: pytest.CaptureFixture[str],
) -> None:
    gh_output = tmp_path / "gh_output.txt"
    monkeypatch.setenv("GITHUB_OUTPUT", str(gh_output))
    fake_bk.state["view_json"] = {
        "number": 42,
        "state": "passed",
        "web_url": "https://buildkite.com/bazel-contrib/rules-python/builds/42",
        "jobs": [
            {
                "id": _JOB_LINUX,
                "type": "script",
                "name": "Build linux",
                "state": "passed",
                "retried": False,
            }
        ],
    }
    fake_bk.save()

    rc = release_build.main(
        [
            "wait",
            _bk_flag(fake_bk),
            "--build-number=42",
            "--poll-interval=5",
            "--timeout=600",
        ]
    )
    assert rc == 0
    wait_out = capsys.readouterr().out
    assert "Waiting for Buildkite build #42 on bazel-contrib/rules-python" in wait_out
    assert "Running: bk build watch 42" in wait_out
    assert "Buildkite job summary (1/1 passed):" in wait_out
    assert "[passed] Build linux" in wait_out
    calls = fake_bk.calls()
    assert [c["argv"] for c in calls] == [
        [
            "build",
            "watch",
            "42",
            "--no-input",
            "--no-pager",
            "--pipeline=bazel-contrib/rules-python",
            "--interval=5",
            "--timeout=600s",
        ],
        [
            "build",
            "view",
            "42",
            "--no-input",
            "--no-pager",
            "--pipeline=bazel-contrib/rules-python",
            "--output=json",
        ],
    ]
    assert gh_output.read_text(encoding="utf-8").splitlines() == [
        "passed=true",
        "completed=true",
        "build_url=https://buildkite.com/bazel-contrib/rules-python/builds/42",
    ]

    # `bk build watch` exits 0 when blocked; post-watch `bk build view` catches it
    # and marks completed=false so unapproved/blocked builds are never downloaded.
    gh_output.unlink()
    fake_bk.state["view_json"] = {
        "number": 42,
        "state": "blocked",
        "jobs": [{"id": _JOB_LINUX, "name": "Approve fork PR", "state": "blocked"}],
    }
    fake_bk.save()
    assert release_build.main(["wait", _bk_flag(fake_bk), "--build-number=42"]) == 1
    err = capsys.readouterr().err
    assert "blocked" in err
    assert "Approve fork PR (blocked)" in err
    assert (
        release_build.main(
            ["wait", _bk_flag(fake_bk), "--warn-on-error", "--build-number=42"]
        )
        == 0
    )
    assert "::warning::" in capsys.readouterr().out
    assert gh_output.read_text(encoding="utf-8").splitlines() == [
        "passed=false",
        "completed=false",
    ]

    # Exit 13 with state=failed under --warn-on-error marks completed=true and
    # omits retried / soft_failed jobs from the failed-jobs summary.
    gh_output.unlink()
    fake_bk.state["watch_rc"] = 13
    fake_bk.state["view_json"] = {
        "number": 42,
        "state": "failed",
        "jobs": [
            {"id": _JOB_WIN, "name": "Build windows", "state": "failed"},
            {
                "id": _JOB_RETRIED,
                "name": "Build macos (retried)",
                "state": "failed",
                "retried": True,
            },
            {
                "id": _JOB_SOFT_FAILED,
                "name": "Optional check",
                "state": "failed",
                "soft_failed": True,
            },
        ],
    }
    fake_bk.save()
    assert (
        release_build.main(
            ["wait", _bk_flag(fake_bk), "--warn-on-error", "--build-number=42"]
        )
        == 0
    )
    out = capsys.readouterr().out
    assert "::warning::" in out
    assert "Build windows (failed)" in out
    assert "Build macos (retried)" not in out
    assert "Optional check" not in out
    assert gh_output.read_text(encoding="utf-8").splitlines() == [
        "passed=false",
        "completed=true",
    ]

    # Exit 13 with state=failed when verify-artifacts ran and failed sets
    # completed=false so unverified artifacts are never downloaded.
    gh_output.unlink()
    fake_bk.state["watch_rc"] = 13
    fake_bk.state["view_json"] = {
        "number": 42,
        "state": "failed",
        "jobs": [
            {
                "id": _JOB_LINUX,
                "type": "script",
                "step_key": "build-linux",
                "name": "Build linux",
                "state": "passed",
                "retried": False,
                "soft_failed": False,
            },
            {
                "id": _JOB_VERIFY,
                "type": "script",
                "step_key": "verify-artifacts",
                "name": "Verify release artifacts",
                "state": "failed",
                "retried": False,
                "soft_failed": False,
            },
        ],
    }
    fake_bk.save()
    assert (
        release_build.main(
            ["wait", _bk_flag(fake_bk), "--warn-on-error", "--build-number=42"]
        )
        == 0
    )
    out = capsys.readouterr().out
    assert "::warning::" in out
    assert "Verify release artifacts (failed)" in out
    assert gh_output.read_text(encoding="utf-8").splitlines() == [
        "passed=false",
        "completed=false",
    ]

    # Exit 13 with state=canceled under --warn-on-error keeps completed=false.
    gh_output.unlink()
    fake_bk.state["view_json"] = {"number": 42, "state": "canceled", "jobs": []}
    fake_bk.save()
    assert (
        release_build.main(
            ["wait", _bk_flag(fake_bk), "--warn-on-error", "--build-number=42"]
        )
        == 0
    )
    assert "::warning::" in capsys.readouterr().out
    assert gh_output.read_text(encoding="utf-8").splitlines() == [
        "passed=false",
        "completed=false",
    ]

    # Non-13 watch failure (e.g. API/auth exit 1) fails without calling view.
    gh_output.unlink()
    fake_bk.state["watch_rc"] = 1
    fake_bk.save()
    assert release_build.main(["wait", _bk_flag(fake_bk), "--build-number=42"]) == 1
    assert "bk build watch exited with status 1" in capsys.readouterr().err
    assert (
        release_build.main(
            ["wait", _bk_flag(fake_bk), "--warn-on-error", "--build-number=42"]
        )
        == 0
    )
    assert gh_output.read_text(encoding="utf-8").splitlines() == [
        "passed=false",
        "completed=false",
    ]


def test_download_filters_jobs_and_verifies_digests(
    fake_bk: _FakeBk,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    capsys: pytest.CaptureFixture[str],
) -> None:
    gh_output = tmp_path / "gh_output.txt"
    monkeypatch.setenv("GITHUB_OUTPUT", str(gh_output))

    fake_bk.state["view_json"] = {
        "number": 42,
        "state": "passed",
        "jobs": [
            {
                "id": _JOB_LINUX,
                "type": "script",
                "state": "passed",
                "retried": False,
                "soft_failed": False,
            },
            {
                "id": _JOB_WIN,
                "type": "script",
                "state": "passed",
                "retried": False,
                "soft_failed": False,
            },
            {
                "id": _JOB_RETRIED,
                "type": "script",
                "state": "passed",
                "retried": True,
                "soft_failed": False,
            },
            {
                "id": _JOB_SOFT_FAILED,
                "type": "script",
                "state": "passed",
                "retried": False,
                "soft_failed": True,
            },
        ],
    }
    fake_bk.state["list_json"] = [
        fake_bk.add_artifact(
            artifact_id=_ART_LINUX,
            job_id=_JOB_LINUX,
            path="release-artifacts/shrubbery-x86_64-unknown-linux-musl",
            payload=b"linux-elf-bytes",
        ),
        fake_bk.add_artifact(
            artifact_id=_ART_RETRIED,
            job_id=_JOB_RETRIED,
            path="release-artifacts/shrubbery-x86_64-unknown-linux-musl",
            payload=b"stale-bytes",
        ),
        fake_bk.add_artifact(
            artifact_id=_ART_SOFT,
            job_id=_JOB_SOFT_FAILED,
            path="release-artifacts/ignored-bin",
            payload=b"soft-failed-bytes",
        ),
        fake_bk.add_artifact(
            artifact_id=_ART_LOG,
            job_id=_JOB_LINUX,
            path="logs/build.log",
            payload=b"log-bytes",
        ),
        fake_bk.add_artifact(
            artifact_id=_ART_WIN,
            job_id=_JOB_WIN,
            path="release-artifacts/shrubbery-x86_64-pc-windows-msvc.exe",
            payload=b"win-pe-bytes",
        ),
    ]
    fake_bk.save()

    # Pre-populate output_dir to confirm existing contents are replaced atomically.
    out_dir = tmp_path / "release-artifacts"
    out_dir.mkdir()
    (out_dir / "stale-file").write_bytes(b"old")

    rc = release_build.main(
        [
            "download",
            _bk_flag(fake_bk),
            "--build-number=42",
            f"--output-dir={out_dir}",
        ]
    )
    assert rc == 0
    dl_out = capsys.readouterr().out
    assert "Inspecting Buildkite build #42 on bazel-contrib/rules-python" in dl_out
    assert "2 passed script job(s) eligible" in dl_out
    assert "Found 2 artifact(s) to download from build #42" in dl_out
    assert "[1/2] Downloading shrubbery-x86_64-pc-windows-msvc.exe" in dl_out
    assert "[1/2] Verified shrubbery-x86_64-pc-windows-msvc.exe" in dl_out
    assert "[2/2] Downloading shrubbery-x86_64-unknown-linux-musl" in dl_out
    assert "[2/2] Verified shrubbery-x86_64-unknown-linux-musl" in dl_out
    assert (out_dir / "shrubbery-x86_64-unknown-linux-musl").read_bytes() == (
        b"linux-elf-bytes"
    )
    assert (out_dir / "shrubbery-x86_64-pc-windows-msvc.exe").read_bytes() == (
        b"win-pe-bytes"
    )
    assert sorted(p.name for p in out_dir.iterdir()) == [
        "shrubbery-x86_64-pc-windows-msvc.exe",
        "shrubbery-x86_64-unknown-linux-musl",
    ]
    assert gh_output.read_text(encoding="utf-8").splitlines() == [
        "downloaded=true",
        f"files={out_dir.as_posix()}/*",
    ]


def test_download_rejects_bad_state_metadata_digests_and_bk_failures(
    fake_bk: _FakeBk,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    capsys: pytest.CaptureFixture[str],
) -> None:
    def set_build(
        state: str = "passed", jobs: list[dict[str, object]] | None = None
    ) -> None:
        if jobs is None:
            jobs = [
                {
                    "id": _JOB_LINUX,
                    "type": "script",
                    "state": "passed",
                    "retried": False,
                    "soft_failed": False,
                }
            ]
        fake_bk.state["view_json"] = {
            "number": 42,
            "state": state,
            "jobs": jobs,
        }
        fake_bk.state["view_rc"] = 0
        fake_bk.state["list_rc"] = 0
        fake_bk.state["download_rc"] = 0
        fake_bk.save()

    out_dir = tmp_path / "out"

    # 1. Canceled/blocked builds are refused.
    set_build(state="canceled")
    assert (
        release_build.main(
            [
                "download",
                _bk_flag(fake_bk),
                "--build-number=42",
                f"--output-dir={out_dir}",
            ]
        )
        == 1
    )
    assert "canceled" in capsys.readouterr().err
    assert not out_dir.exists()

    # 2. Zero passed script jobs.
    set_build(jobs=[{"id": _JOB_LINUX, "type": "script", "state": "failed"}])
    assert (
        release_build.main(
            [
                "download",
                _bk_flag(fake_bk),
                "--build-number=42",
                f"--output-dir={out_dir}",
            ]
        )
        == 1
    )
    assert "has no passed script jobs" in capsys.readouterr().err

    # 3. Empty artifact list.
    set_build()
    fake_bk.state["list_json"] = []
    fake_bk.save()
    assert (
        release_build.main(
            [
                "download",
                _bk_flag(fake_bk),
                "--build-number=42",
                f"--output-dir={out_dir}",
            ]
        )
        == 1
    )
    assert "No finished artifacts matching" in capsys.readouterr().err

    # 4. Size mismatch.
    fake_bk.state["list_json"] = [
        fake_bk.add_artifact(
            artifact_id=_ART_LINUX,
            job_id=_JOB_LINUX,
            path="release-artifacts/shrubbery-x86_64-unknown-linux-musl",
            payload=b"actual-bytes",
            file_size=999,
        )
    ]
    fake_bk.save()
    assert (
        release_build.main(
            [
                "download",
                _bk_flag(fake_bk),
                "--build-number=42",
                f"--output-dir={out_dir}",
            ]
        )
        == 1
    )
    assert "size mismatch" in capsys.readouterr().err
    assert not out_dir.exists()

    # 5. SHA-1 mismatch.
    fake_bk.state["list_json"] = [
        fake_bk.add_artifact(
            artifact_id=_ART_LINUX,
            job_id=_JOB_LINUX,
            path="release-artifacts/shrubbery-x86_64-unknown-linux-musl",
            payload=b"tampered",
            sha1sum="0" * 40,
        )
    ]
    fake_bk.save()
    assert (
        release_build.main(
            [
                "download",
                _bk_flag(fake_bk),
                "--build-number=42",
                f"--output-dir={out_dir}",
            ]
        )
        == 1
    )
    assert "SHA-1 mismatch" in capsys.readouterr().err

    # 6. Missing and malformed cryptographic checksum metadata.
    for bad_sha, expected_err in (
        ("", "no cryptographic checksum"),
        ("not-hex", "invalid sha1sum metadata"),
    ):
        fake_bk.state["list_json"] = [
            fake_bk.add_artifact(
                artifact_id=_ART_LINUX,
                job_id=_JOB_LINUX,
                path="release-artifacts/shrubbery-x86_64-unknown-linux-musl",
                payload=b"data",
                sha1sum=bad_sha,
            )
        ]
        fake_bk.save()
        assert (
            release_build.main(
                [
                    "download",
                    _bk_flag(fake_bk),
                    "--build-number=42",
                    f"--output-dir={out_dir}",
                ]
            )
            == 1
        )
        assert expected_err in capsys.readouterr().err

    # 7. Malformed artifact UUID.
    fake_bk.state["list_json"] = [
        fake_bk.add_artifact(
            artifact_id="not-a-uuid",
            job_id=_JOB_LINUX,
            path="release-artifacts/shrubbery-x86_64-unknown-linux-musl",
            payload=b"data",
        )
    ]
    fake_bk.save()
    assert (
        release_build.main(
            [
                "download",
                _bk_flag(fake_bk),
                "--build-number=42",
                f"--output-dir={out_dir}",
            ]
        )
        == 1
    )
    assert "Invalid Buildkite artifact ID" in capsys.readouterr().err

    # 8. Path traversal.
    fake_bk.state["list_json"] = [
        fake_bk.add_artifact(
            artifact_id=_ART_LINUX,
            job_id=_JOB_LINUX,
            path="release-artifacts/../escaped",
            payload=b"evil",
        )
    ]
    fake_bk.save()
    assert (
        release_build.main(
            [
                "download",
                _bk_flag(fake_bk),
                "--build-number=42",
                f"--output-dir={out_dir}",
            ]
        )
        == 1
    )
    assert "unsafe artifact path" in capsys.readouterr().err

    # 9. Non-zero `bk` exits for view, list, and download.
    for key, expected_cmd in (
        ("view_rc", "bk build view exited with status 1"),
        ("list_rc", "bk artifacts list exited with status 1"),
        ("download_rc", "bk artifacts download exited with status 1"),
    ):
        set_build()
        fake_bk.state["list_json"] = [
            fake_bk.add_artifact(
                artifact_id=_ART_LINUX,
                job_id=_JOB_LINUX,
                path="release-artifacts/shrubbery-x86_64-unknown-linux-musl",
                payload=b"ok",
            )
        ]
        fake_bk.state[key] = 1
        fake_bk.save()
        assert (
            release_build.main(
                [
                    "download",
                    _bk_flag(fake_bk),
                    "--build-number=42",
                    f"--output-dir={out_dir}",
                ]
            )
            == 1
        )
        assert expected_cmd in capsys.readouterr().err

    # 10. Duplicate filename rejected; --warn-on-error warns and writes downloaded=false.
    set_build()
    gh_output = tmp_path / "warn_out.txt"
    monkeypatch.setenv("GITHUB_OUTPUT", str(gh_output))
    fake_bk.state["list_json"] = [
        fake_bk.add_artifact(
            artifact_id=_ART_LINUX,
            job_id=_JOB_LINUX,
            path="release-artifacts/shrubbery-x86_64-unknown-linux-musl",
            payload=b"one",
        ),
        fake_bk.add_artifact(
            artifact_id=_ART_WIN,
            job_id=_JOB_LINUX,
            path="release-artifacts/shrubbery-x86_64-unknown-linux-musl",
            payload=b"two",
        ),
    ]
    fake_bk.save()
    assert (
        release_build.main(
            [
                "download",
                _bk_flag(fake_bk),
                "--build-number=42",
                f"--output-dir={out_dir}",
            ]
        )
        == 1
    )
    assert "Duplicate artifact filename" in capsys.readouterr().err
    assert (
        release_build.main(
            [
                "download",
                _bk_flag(fake_bk),
                "--warn-on-error",
                "--build-number=42",
                f"--output-dir={out_dir}",
            ]
        )
        == 0
    )
    assert "::warning::" in capsys.readouterr().out
    assert not out_dir.exists()
    assert gh_output.read_text(encoding="utf-8").splitlines() == ["downloaded=false"]


def test_download_keeps_succeeded_artifacts_from_failed_build(
    fake_bk: _FakeBk,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    gh_output = tmp_path / "partial_out.txt"
    monkeypatch.setenv("GITHUB_OUTPUT", str(gh_output))

    fake_bk.state["view_json"] = {
        "number": 42,
        "state": "failed",
        "jobs": [
            {
                "id": _JOB_LINUX,
                "type": "script",
                "step_key": "build-linux",
                "state": "passed",
                "retried": False,
                "soft_failed": False,
            },
            {
                "id": _JOB_WIN,
                "type": "script",
                "step_key": "build-x86_64-pc-windows-msvc",
                "state": "failed",
                "retried": False,
                "soft_failed": False,
            },
            # Buildkite sets downstream verify-artifacts to waiting_failed when
            # a build-* dependency fails; passed build-* jobs remain eligible.
            {
                "id": _JOB_VERIFY,
                "type": "script",
                "step_key": "verify-artifacts",
                "state": "waiting_failed",
                "retried": False,
                "soft_failed": False,
            },
        ],
    }
    fake_bk.state["list_json"] = [
        fake_bk.add_artifact(
            artifact_id=_ART_LINUX,
            job_id=_JOB_LINUX,
            path="release-artifacts/shrubbery-x86_64-unknown-linux-musl",
            payload=b"linux-ok-bytes",
        ),
        # Artifact from a failed job must be ignored.
        fake_bk.add_artifact(
            artifact_id=_ART_WIN,
            job_id=_JOB_WIN,
            path="release-artifacts/shrubbery-aarch64-apple-darwin",
            payload=b"from-failed-job",
        ),
    ]
    fake_bk.save()

    out_dir = tmp_path / "release-artifacts"
    rc = release_build.main(
        [
            "download",
            _bk_flag(fake_bk),
            "--warn-on-error",
            "--build-number=42",
            f"--output-dir={out_dir}",
        ]
    )
    assert rc == 0
    assert sorted(p.name for p in out_dir.iterdir()) == [
        "shrubbery-x86_64-unknown-linux-musl"
    ]
    assert (out_dir / "shrubbery-x86_64-unknown-linux-musl").read_bytes() == (
        b"linux-ok-bytes"
    )
    assert gh_output.read_text(encoding="utf-8").splitlines() == [
        "downloaded=true",
        f"files={out_dir.as_posix()}/*",
    ]


def test_download_rejects_failed_verify_artifacts_and_allows_passed_retry(
    fake_bk: _FakeBk,
    tmp_path: Path,
    capsys: pytest.CaptureFixture[str],
) -> None:
    fake_bk.state["list_json"] = [
        fake_bk.add_artifact(
            artifact_id=_ART_LINUX,
            job_id=_JOB_LINUX,
            path="release-artifacts/shrubbery-x86_64-unknown-linux-musl",
            payload=b"linux-ok-bytes",
        )
    ]

    # When verify-artifacts actually ran and failed, download refuses all artifacts.
    fake_bk.state["view_json"] = {
        "number": 42,
        "state": "failed",
        "jobs": [
            {
                "id": _JOB_LINUX,
                "type": "script",
                "step_key": "build-linux",
                "state": "passed",
                "retried": False,
                "soft_failed": False,
            },
            {
                "id": _JOB_VERIFY,
                "type": "script",
                "step_key": "verify-artifacts",
                "state": "failed",
                "retried": False,
                "soft_failed": False,
            },
        ],
    }
    fake_bk.save()
    out_dir = tmp_path / "rejected"
    assert (
        release_build.main(
            [
                "download",
                _bk_flag(fake_bk),
                "--build-number=42",
                f"--output-dir={out_dir}",
            ]
        )
        == 1
    )
    assert "'verify-artifacts' failed" in capsys.readouterr().err
    assert not out_dir.exists()

    # When verify-artifacts failed once (retried=True) and passed on retry,
    # download succeeds.
    fake_bk.state["view_json"] = {
        "number": 42,
        "state": "passed",
        "jobs": [
            {
                "id": _JOB_LINUX,
                "type": "script",
                "step_key": "build-linux",
                "state": "passed",
                "retried": False,
                "soft_failed": False,
            },
            {
                "id": _JOB_RETRIED,
                "type": "script",
                "step_key": "verify-artifacts",
                "state": "failed",
                "retried": True,
                "soft_failed": False,
            },
            {
                "id": _JOB_VERIFY,
                "type": "script",
                "step_key": "verify-artifacts",
                "state": "passed",
                "retried": False,
                "soft_failed": False,
            },
        ],
    }
    fake_bk.save()
    ok_dir = tmp_path / "retried_ok"
    assert (
        release_build.main(
            [
                "download",
                _bk_flag(fake_bk),
                "--build-number=42",
                f"--output-dir={ok_dir}",
            ]
        )
        == 0
    )
    assert (ok_dir / "shrubbery-x86_64-unknown-linux-musl").read_bytes() == (
        b"linux-ok-bytes"
    )


def test_download_runs_artifacts_concurrently_and_aborts_on_partial_failure(
    fake_bk: _FakeBk,
    tmp_path: Path,
) -> None:
    barrier_dir = tmp_path / "barrier"
    fake_bk.state["download_barrier_dir"] = str(barrier_dir)
    fake_bk.state["download_barrier_count"] = 2
    fake_bk.state["view_json"] = {
        "number": 42,
        "state": "passed",
        "jobs": [
            {
                "id": _JOB_LINUX,
                "type": "script",
                "step_key": "build-linux",
                "state": "passed",
                "retried": False,
                "soft_failed": False,
            },
            {
                "id": _JOB_WIN,
                "type": "script",
                "step_key": "build-x86_64-pc-windows-msvc",
                "state": "passed",
                "retried": False,
                "soft_failed": False,
            },
        ],
    }
    fake_bk.state["list_json"] = [
        fake_bk.add_artifact(
            artifact_id=_ART_LINUX,
            job_id=_JOB_LINUX,
            path="release-artifacts/shrubbery-x86_64-unknown-linux-musl",
            payload=b"linux-concurrent-bytes",
        ),
        fake_bk.add_artifact(
            artifact_id=_ART_WIN,
            job_id=_JOB_WIN,
            path="release-artifacts/shrubbery-x86_64-pc-windows-msvc.exe",
            payload=b"win-concurrent-bytes",
        ),
    ]
    fake_bk.save()

    out_dir = tmp_path / "concurrent_out"
    files = asyncio.run(
        release_build.download_artifacts(
            bk_bin=fake_bk.bin_path,
            build_number=42,
            output_dir=out_dir,
            token="mock-buildkite-token",
        )
    )
    assert files == [
        out_dir.resolve() / "shrubbery-x86_64-pc-windows-msvc.exe",
        out_dir.resolve() / "shrubbery-x86_64-unknown-linux-musl",
    ]
    # Both artifacts reached the barrier simultaneously, proving concurrency.
    assert sorted(p.name for p in barrier_dir.iterdir()) == sorted(
        [_ART_LINUX, _ART_WIN]
    )
    # Each concurrent download ran in its own isolated working directory.
    dl_cwds = [
        call["cwd"]
        for call in fake_bk.calls()
        if isinstance(call["argv"], list)
        and call["argv"][:2] == ["artifacts", "download"]
    ]
    assert len(dl_cwds) == 2
    assert len(set(dl_cwds)) == 2

    # If one concurrent download fails digest verification, no output dir is written.
    fake_bk.state["download_barrier_count"] = 0
    fake_bk.state["list_json"] = [
        fake_bk.add_artifact(
            artifact_id=_ART_LINUX,
            job_id=_JOB_LINUX,
            path="release-artifacts/shrubbery-x86_64-unknown-linux-musl",
            payload=b"good-bytes",
        ),
        fake_bk.add_artifact(
            artifact_id=_ART_WIN,
            job_id=_JOB_WIN,
            path="release-artifacts/shrubbery-x86_64-pc-windows-msvc.exe",
            payload=b"bad-bytes",
            sha1sum="0" * 40,
        ),
    ]
    fake_bk.save()

    failed_dir = tmp_path / "concurrent_failed"
    with pytest.raises(release_build.ReleaseBuildError, match="SHA-1 mismatch"):
        asyncio.run(
            release_build.download_artifacts(
                bk_bin=fake_bk.bin_path,
                build_number=42,
                output_dir=failed_dir,
                token="mock-buildkite-token",
            )
        )
    assert not failed_dir.exists()


def test_bk_bin_resolves_relative_dot_slash_and_path_lookup(
    fake_bk: _FakeBk,
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    capsys: pytest.CaptureFixture[str],
) -> None:
    fake_bk.state["view_json"] = {
        "number": 42,
        "state": "passed",
        "jobs": [
            {
                "id": _JOB_LINUX,
                "type": "script",
                "step_key": "build-linux",
                "state": "passed",
                "retried": False,
                "soft_failed": False,
            }
        ],
    }
    fake_bk.state["list_json"] = [
        fake_bk.add_artifact(
            artifact_id=_ART_LINUX,
            job_id=_JOB_LINUX,
            path="release-artifacts/shrubbery-x86_64-unknown-linux-musl",
            payload=b"rel-path-bytes",
        )
    ]
    fake_bk.save()

    work = tmp_path / "caller_cwd"
    tools_dir = work / "tools"
    tools_dir.mkdir(parents=True)
    (tools_dir / "bk").symlink_to(fake_bk.bin_path)
    (work / "bk").symlink_to(fake_bk.bin_path)
    monkeypatch.chdir(work)

    # 1. Explicit relative path (`tools/bk`) survives cwd change in `download`.
    out_rel = work / "out_rel"
    assert (
        release_build.main(
            [
                "download",
                "--bk-bin=tools/bk",
                "--build-number=42",
                f"--output-dir={out_rel}",
            ]
        )
        == 0
    )
    assert (out_rel / "shrubbery-x86_64-unknown-linux-musl").read_bytes() == (
        b"rel-path-bytes"
    )

    # 2. Direct Python API call with relative `Path("tools/bk")` also resolves before cwd.
    out_api = work / "out_api"
    files = asyncio.run(
        release_build.download_artifacts(
            bk_bin=Path("tools/bk"),
            build_number=42,
            output_dir=out_api,
            token="mock-buildkite-token",
        )
    )
    assert files == [out_api.resolve() / "shrubbery-x86_64-unknown-linux-musl"]

    # 3. `./bk` preserves explicit local path intent instead of searching PATH.
    path_dir = tmp_path / "path_bin"
    path_dir.mkdir()
    (path_dir / "missing_local_bk").symlink_to(fake_bk.bin_path)
    monkeypatch.setenv("PATH", f"{path_dir}{os.pathsep}{os.environ.get('PATH', '')}")

    out_dot = work / "out_dot"
    assert (
        release_build.main(
            [
                "download",
                "--bk-bin=./bk",
                "--build-number=42",
                f"--output-dir={out_dot}",
            ]
        )
        == 0
    )
    assert (out_dot / "shrubbery-x86_64-unknown-linux-musl").read_bytes() == (
        b"rel-path-bytes"
    )

    # `./missing_local_bk` must NOT fall back to PATH even though it exists on PATH.
    assert (
        release_build.main(
            [
                "download",
                "--bk-bin=./missing_local_bk",
                "--build-number=42",
                f"--output-dir={work / 'out_missing'}",
            ]
        )
        == 1
    )
    assert "Buildkite CLI binary not found" in capsys.readouterr().err

    # 4. Bare executable name still resolves via PATH.
    out_path = work / "out_path"
    assert (
        release_build.main(
            [
                "download",
                "--bk-bin=missing_local_bk",
                "--build-number=42",
                f"--output-dir={out_path}",
            ]
        )
        == 0
    )
    assert (out_path / "shrubbery-x86_64-unknown-linux-musl").read_bytes() == (
        b"rel-path-bytes"
    )


class _FakeBk:
    """Fake executable `bk` binary backed by a JSON state file."""

    def __init__(self, root: Path) -> None:
        self.root = root
        self.state_file = root / "bk_state.json"
        self.log_file = root / "bk_calls.jsonl"
        self.payloads_dir = root / "payloads"
        self.payloads_dir.mkdir(parents=True, exist_ok=True)
        self.state: dict[str, object] = {
            "create_rc": 0,
            "create_stdout": (
                "Build created: "
                "https://buildkite.com/bazel-contrib/rules-python/builds/42\n"
            ),
            "create_stderr": "",
            "watch_rc": 0,
            "watch_stdout": "Watching build 42\n",
            "watch_stderr": "",
            "view_rc": 0,
            "view_json": {},
            "list_rc": 0,
            "list_json": [],
            "download_rc": 0,
            "artifact_paths": {},
        }
        self.save()
        self.bin_path = test_helpers.write_executable(
            root / "bk",
            (
                "#!/usr/bin/env bash\n"
                f'export FAKE_BK_STATE="{self.state_file}"\n'
                f'export FAKE_BK_LOG="{self.log_file}"\n'
                f'export FAKE_BK_PAYLOADS="{self.payloads_dir}"\n'
                f'exec "{sys.executable}" "{_FAKE_BK_SCRIPT}" "$@"\n'
            ),
        )

    def save(self) -> None:
        self.state_file.write_text(json.dumps(self.state), encoding="utf-8")

    def calls(self) -> list[dict[str, object]]:
        if not self.log_file.exists():
            return []
        return [
            json.loads(line)
            for line in self.log_file.read_text(encoding="utf-8").splitlines()
            if line.strip()
        ]

    def add_artifact(
        self,
        *,
        artifact_id: str,
        job_id: str,
        path: str,
        payload: bytes,
        state: str = "finished",
        sha1sum: str | None = None,
        file_size: int | None = None,
    ) -> dict[str, object]:
        (self.payloads_dir / artifact_id).write_bytes(payload)
        paths = self.state["artifact_paths"]
        assert isinstance(paths, dict)  # type assert
        paths[artifact_id] = path
        self.save()
        return {
            "id": artifact_id,
            "job_id": job_id,
            "state": state,
            "path": path,
            "file_size": len(payload) if file_size is None else file_size,
            "sha1sum": hashlib.sha1(payload).hexdigest()
            if sha1sum is None
            else sha1sum,
        }
