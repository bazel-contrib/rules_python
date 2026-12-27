#!/usr/bin/env python3
"""Unit tests for retry_ci_jobs.py."""

import io
import json
import subprocess
import unittest
from unittest import mock

import retry_ci_jobs

_TARGET = retry_ci_jobs.BuildkiteBuildTarget(
    pipeline="bazel-contrib/rules-python", build_number="23"
)
_JOB_ID = "01a298dc-9269-4154-8146-59bdece58f4d"
_API_ERROR = "Error: GET https://api.buildkite.com/v2/organizations/bazel-contrib/pipelines/rules-python/builds/23: "
_NO_ORG = _API_ERROR + "404 No organization found\n"


def _failed(stderr: str) -> subprocess.CompletedProcess[str]:
    return subprocess.CompletedProcess(args=[], returncode=1, stdout="", stderr=stderr)


def _jobs_view(jobs: list[dict[str, object]]) -> subprocess.CompletedProcess[str]:
    return subprocess.CompletedProcess(
        args=[], returncode=0, stdout=json.dumps({"jobs": jobs}), stderr=""
    )


@mock.patch.object(retry_ci_jobs, "_check_cli", autospec=True)
@mock.patch.object(subprocess, "run", autospec=True)
class BuildkiteAccessTest(unittest.TestCase):
    def test_unblock_reports_inaccessible_org(self, mock_run, unused_check) -> None:
        mock_run.return_value = subprocess.CompletedProcess(
            args=[], returncode=1, stdout="", stderr=_NO_ORG
        )
        provider = retry_ci_jobs.BuildkiteProvider()
        with mock.patch("sys.stderr", new_callable=io.StringIO) as stderr:
            ok = provider.handle_build(_TARGET, retry_ci_jobs.OperationMode.UNBLOCK)
        self.assertFalse(ok)
        self.assertIn(
            "the 'bk' token cannot access the Buildkite org 'bazel-contrib'",
            stderr.getvalue(),
        )
        self.assertIn(
            "https://buildkite.com/bazel-contrib/rules-python/builds/23",
            stderr.getvalue(),
        )
        mock_run.assert_called_once()

    def test_unauthorized_token_reports_access(self, mock_run, unused_check) -> None:
        for status in ("401 Unauthorized", "403 Forbidden", "403"):
            with self.subTest(status=status):
                mock_run.return_value = _failed(_API_ERROR + status + "\n")
                provider = retry_ci_jobs.BuildkiteProvider()
                with mock.patch("sys.stderr", new_callable=io.StringIO) as stderr:
                    ok = provider.handle_build(
                        _TARGET, retry_ci_jobs.OperationMode.UNBLOCK
                    )
                self.assertFalse(ok)
                self.assertIn("cannot access the Buildkite org", stderr.getvalue())

    def test_other_bk_errors_raise(self, mock_run, unused_check) -> None:
        # A missing build in an org that the token can access is no access
        # error.
        for stderr in ("Error: timeout\n", _API_ERROR + "404 Not Found\n"):
            with self.subTest(stderr=stderr):
                mock_run.return_value = _failed(stderr)
                provider = retry_ci_jobs.BuildkiteProvider()
                with self.assertRaises(subprocess.CalledProcessError):
                    provider.handle_build(_TARGET, retry_ci_jobs.OperationMode.UNBLOCK)

    def test_match_jobs_reports_access_error_once(self, mock_run, unused_check) -> None:
        mock_run.return_value = _failed(_NO_ORG)
        provider = retry_ci_jobs.BuildkiteProvider()
        with mock.patch("sys.stderr", new_callable=io.StringIO) as stderr:
            ok = provider.handle_build(
                _TARGET, retry_ci_jobs.OperationMode.MATCH_JOBS, "lint"
            )
        self.assertFalse(ok)
        self.assertEqual(stderr.getvalue().count("❌"), 1, stderr.getvalue())

    def test_unblock_job_403_reports_access_error(self, mock_run, unused_check) -> None:
        mock_run.side_effect = [
            _jobs_view(
                [
                    {
                        "id": _JOB_ID,
                        "name": "approve",
                        "state": "blocked",
                        "type": "manual",
                    }
                ]
            ),
            _failed(_API_ERROR + "403 Forbidden\n"),
        ]
        provider = retry_ci_jobs.BuildkiteProvider()
        with mock.patch("sys.stdout", new_callable=io.StringIO):
            with mock.patch("sys.stderr", new_callable=io.StringIO) as stderr:
                ok = provider.handle_build(_TARGET, retry_ci_jobs.OperationMode.UNBLOCK)
        self.assertFalse(ok)
        self.assertIn(
            "the 'bk' token cannot access the Buildkite org 'bazel-contrib'",
            stderr.getvalue(),
        )

    def test_match_jobs_retry_403_reports_access_error(
        self, mock_run, unused_check
    ) -> None:
        mock_run.side_effect = [
            _jobs_view([{"id": _JOB_ID, "name": "lint", "state": "failed"}]),
            _failed(_API_ERROR + "403 Forbidden\n"),
        ]
        provider = retry_ci_jobs.BuildkiteProvider()
        with mock.patch("sys.stdout", new_callable=io.StringIO):
            with mock.patch("sys.stderr", new_callable=io.StringIO) as stderr:
                matched, ok = provider.retry_jobs_by_name(_TARGET, "lint")
        self.assertTrue(matched)
        self.assertFalse(ok)
        self.assertIn(
            "the 'bk' token cannot access the Buildkite org 'bazel-contrib'",
            stderr.getvalue(),
        )

    def test_retry_failed_job_403_reports_access_error(
        self, mock_run, unused_check
    ) -> None:
        mock_run.side_effect = [
            _jobs_view([{"id": _JOB_ID, "name": "lint", "state": "failed"}]),
            _failed(_API_ERROR + "403 Forbidden\n"),
        ]
        provider = retry_ci_jobs.BuildkiteProvider()
        with mock.patch("sys.stdout", new_callable=io.StringIO):
            with mock.patch("sys.stderr", new_callable=io.StringIO) as stderr:
                ok = provider.handle_build(
                    _TARGET, retry_ci_jobs.OperationMode.RETRY_FAILED
                )
        self.assertFalse(ok)
        self.assertIn(
            "the 'bk' token cannot access the Buildkite org 'bazel-contrib'",
            stderr.getvalue(),
        )

    def test_two_part_pipeline_omits_unknown_org_and_url(
        self, mock_run, unused_check
    ) -> None:
        target = retry_ci_jobs.BuildkiteBuildTarget(
            pipeline="rules-python", build_number="23"
        )
        mock_run.return_value = _failed(_NO_ORG)
        provider = retry_ci_jobs.BuildkiteProvider()
        with mock.patch("sys.stderr", new_callable=io.StringIO) as stderr:
            ok = provider.handle_build(target, retry_ci_jobs.OperationMode.UNBLOCK)
        self.assertFalse(ok)
        self.assertIn("cannot access the Buildkite org (", stderr.getvalue())
        self.assertNotIn(
            "https://buildkite.com/rules-python/builds/23", stderr.getvalue()
        )

    def test_rebuild_reports_inaccessible_org(self, mock_run, unused_check) -> None:
        mock_run.return_value = _failed(_NO_ORG)
        provider = retry_ci_jobs.BuildkiteProvider()
        with mock.patch("sys.stdout", new_callable=io.StringIO):
            with mock.patch("sys.stderr", new_callable=io.StringIO) as stderr:
                ok = provider.handle_build(_TARGET, retry_ci_jobs.OperationMode.REBUILD)
        self.assertFalse(ok)
        self.assertIn(
            "the 'bk' token cannot access the Buildkite org 'bazel-contrib'",
            stderr.getvalue(),
        )
        (cmd,), _ = mock_run.call_args
        self.assertEqual(cmd[:3], ["bk", "build", "rebuild"])

    def test_retry_job_reports_inaccessible_org(self, mock_run, unused_check) -> None:
        mock_run.return_value = _failed(_NO_ORG)
        provider = retry_ci_jobs.BuildkiteProvider()
        target = retry_ci_jobs.BuildkiteJobTarget(job_uuid=_JOB_ID)
        with mock.patch("sys.stdout", new_callable=io.StringIO):
            with self.assertRaises(retry_ci_jobs.BuildkiteAccessError) as ctx:
                provider.retry_job_by_uuid(target)
        self.assertIn("cannot access the Buildkite org", str(ctx.exception))

    def test_retry_job_passes_other_errors_through(
        self, mock_run, unused_check
    ) -> None:
        mock_run.return_value = _failed("Error: job not retryable\n")
        provider = retry_ci_jobs.BuildkiteProvider()
        target = retry_ci_jobs.BuildkiteJobTarget(job_uuid=_JOB_ID)
        with mock.patch("sys.stdout", new_callable=io.StringIO):
            with mock.patch("sys.stderr", new_callable=io.StringIO) as stderr:
                self.assertFalse(provider.retry_job_by_uuid(target))
        self.assertEqual(stderr.getvalue(), "Error: job not retryable\n")

    def test_retry_job_timeout_returns_false(self, mock_run, unused_check) -> None:
        mock_run.side_effect = subprocess.TimeoutExpired(["bk", "job", "retry"], 60)
        provider = retry_ci_jobs.BuildkiteProvider()
        target = retry_ci_jobs.BuildkiteJobTarget(job_uuid=_JOB_ID)
        with mock.patch("sys.stdout", new_callable=io.StringIO):
            with mock.patch("sys.stderr", new_callable=io.StringIO) as stderr:
                self.assertFalse(provider.retry_job_by_uuid(target))
        self.assertIn("timed out after 60s", stderr.getvalue())

    def test_unblock_view_timeout_returns_false(self, mock_run, unused_check) -> None:
        mock_run.side_effect = subprocess.TimeoutExpired(["bk", "build", "view"], 60)
        provider = retry_ci_jobs.BuildkiteProvider()
        with mock.patch("sys.stderr", new_callable=io.StringIO) as stderr:
            ok = provider.handle_build(_TARGET, retry_ci_jobs.OperationMode.UNBLOCK)
        self.assertFalse(ok)
        self.assertIn("timed out after 60s", stderr.getvalue())


if __name__ == "__main__":
    unittest.main()
