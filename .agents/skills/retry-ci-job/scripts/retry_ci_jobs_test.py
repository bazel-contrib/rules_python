#!/usr/bin/env python3
"""Unit tests for retry_ci_jobs.py."""

import io
import subprocess
import unittest
from unittest import mock

import retry_ci_jobs

_TARGET = retry_ci_jobs.BuildkiteBuildTarget(
    pipeline="bazel-contrib/rules-python", build_number="23"
)
_NO_ORG = (
    "Error: GET https://api.buildkite.com/v2/organizations/bazel-contrib/"
    "pipelines/rules-python/builds/23: 404 No organization found\n"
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

    def test_other_bk_errors_raise(self, mock_run, unused_check) -> None:
        mock_run.return_value = subprocess.CompletedProcess(
            args=[], returncode=1, stdout="", stderr="Error: timeout\n"
        )
        provider = retry_ci_jobs.BuildkiteProvider()
        with self.assertRaises(subprocess.CalledProcessError):
            provider.handle_build(_TARGET, retry_ci_jobs.OperationMode.UNBLOCK)


if __name__ == "__main__":
    unittest.main()
