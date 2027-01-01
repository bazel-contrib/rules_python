#!/usr/bin/env python3
"""Unit tests for get_buildkite_results.py."""

import http.client
import io
import json
import shutil
import subprocess
import unittest
from unittest import mock

import buildkite_web
import get_buildkite_results

_CONTRIB_URL = "https://buildkite.com/bazel-contrib/rules-python/builds/23"
_BAZEL_URL = "https://buildkite.com/bazel/rules-python-python/builds/15707"
_LINT_JOB_ID = "01a298dc-9269-4154-8146-59bdece58f4d"
_TEST_JOB_ID = "01a298dc-9269-4154-8146-59bdece58f4e"
_WAIT_JOB_ID = "01a298dc-9269-4154-8146-59bdece58f4f"
_JOBS = [
    {"id": _LINT_JOB_ID, "name": "lint", "state": "passed", "type": "script"},
    {"id": _TEST_JOB_ID, "name": "test linux", "state": "failed", "type": "script"},
    {"id": _WAIT_JOB_ID, "name": "", "state": "passed", "type": "waiter"},
]


def _checks(*links: str) -> subprocess.CompletedProcess[str]:
    checks = []
    for link in links:
        checks.append({"name": "buildkite", "link": link})
    return subprocess.CompletedProcess(
        args=[], returncode=0, stdout=json.dumps(checks), stderr=""
    )


@mock.patch.object(get_buildkite_results, "check_cli", autospec=True)
@mock.patch.object(subprocess, "run", autospec=True)
class GetBuildUrlFromPrTest(unittest.TestCase):
    def test_reads_default_pipeline_check(self, mock_run, unused_check) -> None:
        mock_run.return_value = _checks(
            f"{_CONTRIB_URL}#{_LINT_JOB_ID}",
            f"{_BAZEL_URL}#{_LINT_JOB_ID}",
        )
        self.assertEqual(get_buildkite_results.get_build_url_from_pr(4242), _BAZEL_URL)

    def test_exits_without_default_pipeline_check(self, mock_run, unused_check) -> None:
        mock_run.return_value = _checks(_CONTRIB_URL, "https://github.com/x/y")
        with mock.patch("sys.stderr", new_callable=io.StringIO) as stderr:
            with self.assertRaises(SystemExit) as ctx:
                get_buildkite_results.get_build_url_from_pr(4242)
        self.assertEqual(ctx.exception.code, 1)
        self.assertIn(
            "No 'bazel/rules-python-python' Buildkite check", stderr.getvalue()
        )
        self.assertIn(_CONTRIB_URL, stderr.getvalue())


@mock.patch.object(shutil, "which", autospec=True, return_value="/bin/bk")
@mock.patch.object(buildkite_web, "download_job_log", autospec=True)
@mock.patch.object(
    buildkite_web, "fetch_public_jobs", autospec=True, return_value=_JOBS
)
@mock.patch.object(buildkite_web, "fetch_jobs", autospec=True, return_value=_JOBS)
@mock.patch.object(subprocess, "run", autospec=True)
class MainTest(unittest.TestCase):
    def _main(self, *argv: str) -> tuple[str, str]:
        with mock.patch("sys.stdout", new_callable=io.StringIO) as stdout:
            with mock.patch("sys.stderr", new_callable=io.StringIO) as stderr:
                get_buildkite_results.main([_CONTRIB_URL, *argv])
        return stdout.getvalue(), stderr.getvalue()

    def test_views_build_with_bk(
        self, mock_run, mock_fetch, mock_fetch_public, unused_download, unused_which
    ) -> None:
        mock_run.return_value = subprocess.CompletedProcess(args=[], returncode=0)
        self._main()
        mock_run.assert_called_once()
        (cmd,), kwargs = mock_run.call_args
        self.assertEqual(
            cmd,
            [
                "bk",
                "build",
                "view",
                "--pipeline=bazel-contrib/rules-python",
                "--",
                "23",
            ],
        )
        self.assertEqual(kwargs["timeout"], 30)
        self.assertEqual(kwargs["env"]["BUILDKITE_ORGANIZATION_SLUG"], "bazel-contrib")
        mock_fetch.assert_not_called()
        mock_fetch_public.assert_not_called()

    def test_falls_back_directly_to_public_jobs_when_bk_view_fails(
        self, mock_run, mock_fetch, mock_fetch_public, unused_download, unused_which
    ) -> None:
        mock_run.return_value = subprocess.CompletedProcess(args=[], returncode=1)
        stdout, _ = self._main()
        self.assertIn(f"{_TEST_JOB_ID}\ttest linux", stdout)
        mock_fetch.assert_not_called()
        mock_fetch_public.assert_called_once_with(
            buildkite_web.Build("bazel-contrib", "rules-python", "23")
        )

    def test_filters_jobs(
        self, mock_run, mock_fetch, mock_fetch_public, mock_download, unused_which
    ) -> None:
        stdout, _ = self._main("--jobs=test*")
        self.assertIn(f"{_TEST_JOB_ID}\ttest linux", stdout)
        self.assertNotIn(_LINT_JOB_ID, stdout)
        mock_fetch.assert_called_once_with(
            buildkite_web.Build("bazel-contrib", "rules-python", "23")
        )
        mock_fetch_public.assert_not_called()
        mock_run.assert_not_called()
        mock_download.assert_not_called()

    def test_downloads_remaining_logs_after_a_failure(
        self, mock_run, mock_fetch, mock_fetch_public, mock_download, unused_which
    ) -> None:
        mock_download.side_effect = [http.client.IncompleteRead(b"x"), None]
        with self.assertRaises(SystemExit) as ctx:
            self._main("--download")
        self.assertEqual(ctx.exception.code, 1)
        logs = []
        for call in mock_download.call_args_list:
            logs.append(call.args[2])
        self.assertEqual(
            logs, [f"lint_{_LINT_JOB_ID}.log", f"test_linux_{_TEST_JOB_ID}.log"]
        )

    def test_rejects_invalid_job_id_on_download(
        self, mock_run, mock_fetch, mock_fetch_public, mock_download, unused_which
    ) -> None:
        mock_fetch.return_value = [
            {
                "id": "../../etc/passwd",
                "name": "evil",
                "state": "failed",
                "type": "script",
            }
        ]
        with mock.patch("sys.stderr", new_callable=io.StringIO) as stderr:
            with self.assertRaises(SystemExit) as ctx:
                get_buildkite_results.main([_CONTRIB_URL, "--download"])
        self.assertEqual(ctx.exception.code, 1)
        mock_download.assert_not_called()
        self.assertIn("invalid Buildkite job ID", stderr.getvalue())

    def test_exits_when_jobs_cannot_be_fetched(
        self, mock_run, mock_fetch, mock_fetch_public, unused_download, unused_which
    ) -> None:
        mock_fetch.side_effect = ValueError("returned no list of job records")
        with mock.patch("sys.stderr", new_callable=io.StringIO) as stderr:
            with self.assertRaises(SystemExit) as ctx:
                get_buildkite_results.main([_CONTRIB_URL, "--download"])
        self.assertEqual(ctx.exception.code, 1)
        self.assertIn("Could not fetch the jobs", stderr.getvalue())


if __name__ == "__main__":
    unittest.main()
