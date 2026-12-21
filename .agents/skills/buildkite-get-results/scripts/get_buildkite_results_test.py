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
_JOBS = [
    {"id": "job-lint", "name": "lint", "state": "passed", "type": "script"},
    {"id": "job-test", "name": "test linux", "state": "failed", "type": "script"},
    {"id": "job-wait", "name": "", "state": "passed", "type": "waiter"},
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
            f"{_CONTRIB_URL}#01a298dc-9269-4154-8146-59bdece58f4d",
            f"{_BAZEL_URL}#01a298dc-9269-4154-8146-59bdece58f4d",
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
@mock.patch.object(buildkite_web, "fetch_jobs", autospec=True, return_value=_JOBS)
@mock.patch.object(subprocess, "run", autospec=True)
class MainTest(unittest.TestCase):
    def _main(self, *argv: str) -> tuple[str, str]:
        with mock.patch("sys.stdout", new_callable=io.StringIO) as stdout:
            with mock.patch("sys.stderr", new_callable=io.StringIO) as stderr:
                get_buildkite_results.main([_CONTRIB_URL, *argv])
        return stdout.getvalue(), stderr.getvalue()

    def test_views_build_with_bk(
        self, mock_run, mock_fetch, unused_download, unused_which
    ) -> None:
        mock_run.return_value = subprocess.CompletedProcess(args=[], returncode=0)
        self._main()
        mock_run.assert_called_once_with(
            ["bk", "build", "view", "23", "-p", "bazel-contrib/rules-python"]
        )
        mock_fetch.assert_not_called()

    def test_filters_jobs(
        self, mock_run, mock_fetch, mock_download, unused_which
    ) -> None:
        stdout, _ = self._main("--jobs=test*")
        self.assertIn("job-test\ttest linux", stdout)
        self.assertNotIn("job-lint", stdout)
        mock_fetch.assert_called_once_with(
            buildkite_web.Build("bazel-contrib", "rules-python", "23")
        )
        mock_run.assert_not_called()
        mock_download.assert_not_called()

    def test_downloads_remaining_logs_after_a_failure(
        self, mock_run, mock_fetch, mock_download, unused_which
    ) -> None:
        mock_download.side_effect = [http.client.IncompleteRead(b"x"), None]
        with self.assertRaises(SystemExit) as ctx:
            self._main("--download")
        self.assertEqual(ctx.exception.code, 1)
        logs = []
        for call in mock_download.call_args_list:
            logs.append(call.args[2])
        self.assertEqual(logs, ["lint_job-lint.log", "test_linux_job-test.log"])

    def test_exits_when_jobs_cannot_be_fetched(
        self, mock_run, mock_fetch, unused_download, unused_which
    ) -> None:
        mock_fetch.side_effect = ValueError("returned no list of job records")
        with mock.patch("sys.stderr", new_callable=io.StringIO) as stderr:
            with self.assertRaises(SystemExit) as ctx:
                get_buildkite_results.main([_CONTRIB_URL, "--download"])
        self.assertEqual(ctx.exception.code, 1)
        self.assertIn("Could not fetch the jobs", stderr.getvalue())


if __name__ == "__main__":
    unittest.main()
