#!/usr/bin/env python3
"""Unit tests for analyze_ci_failure.py."""

import http.client
import io
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import analyze_ci_failure
import buildkite_web

_FLAKE_BANNER = "Infrastructure / Flake Issue"
_CODE_BANNER = "Code / Configuration Issue"
_JOB_ID = "01a298dc-9269-4154-8146-59bdece58f4d"
_OTHER_JOB_ID = "01a298dc-9269-4154-8146-000000000000"
_CONTRIB_BUILD = buildkite_web.Build("bazel-contrib", "rules-python", "23")


class AnalyzeCiFailureTest(unittest.TestCase):
    def _classify_log(self, log_text: str) -> tuple[list[str], str]:
        with tempfile.TemporaryDirectory() as tmp_dir:
            log_path = Path(tmp_dir) / "ci.log"
            log_path.write_text(log_text, encoding="utf-8")
            errors = analyze_ci_failure.parse_log(str(log_path))
            plan = analyze_ci_failure.create_plan(
                "Default: Debian, Bazel 7.x", str(log_path), errors
            )
        return errors, plan

    def test_missing_shell_command_file_captured(self) -> None:
        # The log of bazel-contrib/rules-python build 23.
        errors, _ = self._classify_log(
            "bk;t=1797860929701$ set -euo pipefail\n"
            "bk;t=1797860929701/bin/bash: line 2: .buildkite/pipeline.py: "
            "No such file or directory\n"
            "bk;t=1797860929710INFO   Reading pipeline config from STDIN\n"
            "bk;t=1797860929712user command error: exit status 127\n"
        )
        self.assertEqual(
            errors,
            [
                "/bin/bash: line 2: .buildkite/pipeline.py: No such file or directory",
                "user command error: exit status 127",
            ],
        )

    def test_other_missing_file_lines_not_captured(self) -> None:
        errors, _ = self._classify_log(
            "ls: cannot access 'foo': No such file or directory\n"
            "INFO: cache dir /tmp/x: No such file or directory, creating it\n"
        )
        self.assertEqual(errors, [])

    def test_bazel_http_5xx_download_classified_as_flake_with_mirror_advice(
        self,
    ) -> None:
        errors, plan = self._classify_log(
            "INFO: Running Bazel...\n"
            "WARNING: Download from https://github.com/bazelbuild/rules_rust/releases/download/0.73.0/rules_rust-0.73.0.tar.gz failed: class java.io.IOException GET returned 500 Internal Server Error\n"
            "ERROR: Error in download_and_extract: java.io.IOException: Error downloading [https://github.com/bazelbuild/rules_rust/releases/download/0.73.0/rules_rust-0.73.0.tar.gz] to /tmp/r.tar.gz: GET returned 500 Internal Server Error\n"
        )
        self.assertEqual(len(errors), 2)
        self.assertIn(_FLAKE_BANNER, plan)
        self.assertIn("mirror.bazel.build", plan)

    def test_bazel_http_504_download_gets_mirror_advice_over_gateway_branch(
        self,
    ) -> None:
        _, plan = self._classify_log(
            "ERROR: Error in download_and_extract: java.io.IOException: Error downloading [https://example.com/tool.tar.gz] to /tmp/t.tar.gz: GET returned 504 Gateway Time-out\n"
        )
        self.assertIn(_FLAKE_BANNER, plan)
        self.assertIn("mirror.bazel.build", plan)

    def test_bazel_download_timeout_and_reset_classified_as_flake(self) -> None:
        for reason in (
            "Read timed out",
            "Connection reset",
            "Unexpected end of file from server",
        ):
            with self.subTest(reason=reason):
                _, plan = self._classify_log(
                    f"ERROR: java.io.IOException: Error downloading [https://example.com/a.tar.gz] to /tmp/a.tar.gz: {reason}\n"
                )
                self.assertIn(_FLAKE_BANNER, plan)

    def test_permanent_404_and_checksum_errors_not_classified_as_flake(self) -> None:
        for log_line in (
            "ERROR: java.io.IOException: Error downloading [https://example.com/missing.tar.gz] to /tmp/m.tar.gz: GET returned 404 Not Found\n",
            "ERROR: java.io.IOException: Error downloading [https://example.com/bad.tar.gz] to /tmp/b.tar.gz: Checksum was deadbeef but wanted cafebabe\n",
        ):
            with self.subTest(log_line=log_line):
                _, plan = self._classify_log(log_line)
                self.assertIn(_CODE_BANNER, plan)
                self.assertNotIn(_FLAKE_BANNER, plan)

    def test_benign_download_progress_lines_not_captured_by_parse_log(self) -> None:
        errors, _ = self._classify_log(
            "INFO: Download from https://example.com/ok.tar.gz succeeded\n"
            "ERROR: Analysis of target '//foo:bar' failed: build failed\n"
        )
        self.assertEqual(
            errors, ["ERROR: Analysis of target '//foo:bar' failed: build failed"]
        )

    def test_buildkite_apc_timestamp_prefix_stripped_from_errors(self) -> None:
        errors, _ = self._classify_log(
            "\x1b_bk;t=1794137028816\x07ERROR: Build did NOT complete successfully\n"
            "_bk;t=1794137028817 FAILED: Build did NOT complete successfully\n"
        )
        self.assertEqual(
            errors,
            [
                "ERROR: Build did NOT complete successfully",
                "FAILED: Build did NOT complete successfully",
            ],
        )

    def test_runner_dns_and_git_mirror_checkout_classified_as_flake(self) -> None:
        for log_text in (
            "fatal: unable to access 'https://github.com/bazel-contrib/rules_python.git/': Could not resolve host: github.com\n",
            "Error: getting/updating git mirror: exit status 128\n",
            "HTTPSConnectionPool(host='docs.python.org', port=443): Temporary failure in name resolution\n",
        ):
            with self.subTest(log_text=log_text):
                _, plan = self._classify_log(log_text)
                self.assertIn(_FLAKE_BANNER, plan)

    def test_windows_modextwd_cleanup_permission_denied_classified_as_flake(
        self,
    ) -> None:
        errors, plan = self._classify_log(
            "WARNING: errors encountered while analyzing target '//tests/py_zipapp:system_python_bin'\n"
            "Failed to clean up module context directory: C:/b/nzh6davs/modextwd/rules_rust++crate/cargo-bazel.exe (Permission denied)\n"
        )
        self.assertEqual(
            errors,
            [
                "Failed to clean up module context directory: C:/b/nzh6davs/modextwd/rules_rust++crate/cargo-bazel.exe (Permission denied)"
            ],
        )
        self.assertIn(_FLAKE_BANNER, plan)

    def test_bazel_server_abrupt_termination_and_hs_err_log_classified_as_flake(
        self,
    ) -> None:
        crash_line = "Server terminated abruptly (error code: 14, error message: 'Socket closed', log file: '/private/var/tmp/_bazel_buildkite/abc/server/jvm.out')"
        hs_err_line = "2026-12-13 09:44:56 INFO   Uploading 123 bazel_server_logs/hs_err_pid4313.log (295 KiB)"
        exit_line = "bazel build failed with exit code 37"
        errors, plan = self._classify_log(f"{crash_line}\n{hs_err_line}\n{exit_line}\n")
        self.assertEqual(errors, [crash_line, hs_err_line, exit_line])
        self.assertIn(_FLAKE_BANNER, plan)
        self.assertIn("`jvm.out`", plan)
        self.assertIn("`hs_err_pid*.log`", plan)

    def test_bazel_server_crash_kept_past_error_cap(self) -> None:
        noise = "".join(f"ERROR: earlier issue {i}\n" for i in range(35))
        crash_line = "Server terminated abruptly (error code: 14)"
        errors, plan = self._classify_log(f"{noise}{crash_line}\n")
        self.assertIn(crash_line, errors)
        self.assertIn(_FLAKE_BANNER, plan)

    def test_bazel_server_crash_variants_and_non_matches(self) -> None:
        for log_text in (
            "Server terminated abruptly (error code: 14)\n",
            "hs_err_pid9999.log\n",
        ):
            with self.subTest(flake_log=log_text):
                _, plan = self._classify_log(log_text)
                self.assertIn(_FLAKE_BANNER, plan)

        for log_text in (
            "bazel build failed with exit code 37\n",
            "ERROR: mentioned hs_err_pid*.log pattern in prose\n",
        ):
            with self.subTest(non_flake_log=log_text):
                _, plan = self._classify_log(log_text)
                self.assertIn(_CODE_BANNER, plan)
                self.assertNotIn(_FLAKE_BANNER, plan)


class ResolveBuildkiteJobTest(unittest.TestCase):
    def test_resolves_job(self) -> None:
        contrib_url = "https://buildkite.com/bazel-contrib/rules-python/builds/23"
        cases = (
            (contrib_url, _JOB_ID, _CONTRIB_BUILD),
            (f"{contrib_url}#{_JOB_ID}", _JOB_ID, _CONTRIB_BUILD),
            (f"{contrib_url}#{_OTHER_JOB_ID}", _JOB_ID, _CONTRIB_BUILD),
            (
                f"{contrib_url}/steps/canvas?jid={_OTHER_JOB_ID}",
                _JOB_ID,
                _CONTRIB_BUILD,
            ),
            (f"{contrib_url}#{_JOB_ID}", "not-a-uuid", _CONTRIB_BUILD),
            ("ignored", f"{contrib_url}#{_JOB_ID}", _CONTRIB_BUILD),
            ("bazel-contrib/rules-python/23", _JOB_ID, _CONTRIB_BUILD),
            (
                "15707",
                _JOB_ID,
                buildkite_web.Build("bazel", "rules-python-python", "15707"),
            ),
        )
        for build_id, job_id, build in cases:
            with self.subTest(build_id=build_id, job_id=job_id):
                self.assertEqual(
                    analyze_ci_failure.resolve_buildkite_job(build_id, job_id),
                    (build, _JOB_ID),
                )

    def test_no_buildkite_job(self) -> None:
        for build_id, job_id in (
            ("https://github.com/o/r/actions/runs/1/job/2", "2"),
            ("https://buildkite.com/bazel-contrib/rules-python/builds/23", "2"),
            ("https://app.readthedocs.org/projects/x/builds/1/", "1"),
        ):
            with self.subTest(build_id=build_id, job_id=job_id):
                self.assertIsNone(
                    analyze_ci_failure.resolve_buildkite_job(build_id, job_id)
                )


@mock.patch.object(buildkite_web, "download_job_log", autospec=True)
class FetchBuildkiteLogTest(unittest.TestCase):
    def setUp(self) -> None:
        tmp_dir = tempfile.TemporaryDirectory()
        self.addCleanup(tmp_dir.cleanup)
        self.log_path = str(Path(tmp_dir.name) / "ci.log")

    def test_downloads_log_of_build_url(self, mock_download) -> None:
        ok = analyze_ci_failure.fetch_log(
            ":pipeline: Set up test jobs",
            "https://buildkite.com/bazel-contrib/rules-python/builds/23",
            _JOB_ID,
            self.log_path,
        )
        self.assertTrue(ok)
        mock_download.assert_called_once_with(_CONTRIB_BUILD, _JOB_ID, self.log_path)

    def test_records_download_failure(self, mock_download) -> None:
        mock_download.side_effect = ValueError("returned an HTML page")
        with mock.patch("sys.stderr", new_callable=io.StringIO):
            ok = analyze_ci_failure.fetch_log(
                "lint", "bazel-contrib/rules-python/23", _JOB_ID, self.log_path
            )
        self.assertFalse(ok)
        self.assertIn("returned an HTML page", Path(self.log_path).read_text())

    def test_records_broken_off_download(self, mock_download) -> None:
        mock_download.side_effect = http.client.IncompleteRead(b"partial")
        with mock.patch("sys.stderr", new_callable=io.StringIO):
            ok = analyze_ci_failure.fetch_log(
                "lint", "bazel-contrib/rules-python/23", _JOB_ID, self.log_path
            )
        self.assertFalse(ok)
        self.assertIn("IncompleteRead", Path(self.log_path).read_text())


if __name__ == "__main__":
    unittest.main()
