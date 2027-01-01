#!/usr/bin/env python3
"""Unit tests for retry_ci_jobs.py."""

import io
import json
import os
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
_NOT_AUTH = "Error: you are not authenticated. Run bk auth login to authenticate\n"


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
        self.assertEqual(
            mock_run.call_args.kwargs["env"]["BUILDKITE_ORGANIZATION_SLUG"],
            "bazel-contrib",
        )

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
        for call in mock_run.call_args_list:
            self.assertEqual(
                call.kwargs["env"]["BUILDKITE_ORGANIZATION_SLUG"], "bazel-contrib"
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
        for call in mock_run.call_args_list:
            self.assertEqual(
                call.kwargs["env"]["BUILDKITE_ORGANIZATION_SLUG"], "bazel-contrib"
            )

    def test_two_part_pipeline_omits_unknown_org_and_url(
        self, mock_run, unused_check
    ) -> None:
        target = retry_ci_jobs.BuildkiteBuildTarget(
            pipeline="rules-python", build_number="23"
        )
        mock_run.return_value = _failed(_NO_ORG)
        provider = retry_ci_jobs.BuildkiteProvider()
        with mock.patch.dict(os.environ, {}, clear=True):
            with mock.patch("sys.stderr", new_callable=io.StringIO) as stderr:
                ok = provider.handle_build(target, retry_ci_jobs.OperationMode.UNBLOCK)
        self.assertFalse(ok)
        self.assertNotIn(
            "BUILDKITE_ORGANIZATION_SLUG", mock_run.call_args.kwargs["env"]
        )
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
        (cmd,), kwargs = mock_run.call_args
        self.assertEqual(cmd[:3], ["bk", "build", "rebuild"])
        self.assertEqual(kwargs["env"]["BUILDKITE_ORGANIZATION_SLUG"], "bazel-contrib")

    def test_unauthenticated_org_reports_access_error_in_all_modes(
        self, mock_run, unused_check
    ) -> None:
        provider = retry_ci_jobs.BuildkiteProvider()
        for mode in (
            retry_ci_jobs.OperationMode.UNBLOCK,
            retry_ci_jobs.OperationMode.RETRY_FAILED,
            retry_ci_jobs.OperationMode.MATCH_JOBS,
            retry_ci_jobs.OperationMode.REBUILD,
        ):
            with self.subTest(mode=mode):
                mock_run.reset_mock()
                mock_run.return_value = _failed(_NOT_AUTH)
                with mock.patch("sys.stdout", new_callable=io.StringIO):
                    with mock.patch("sys.stderr", new_callable=io.StringIO) as stderr:
                        ok = provider.handle_build(_TARGET, mode, job_pattern="lint")
                self.assertFalse(ok)
                self.assertIn(
                    "the 'bk' token cannot access the Buildkite org 'bazel-contrib'",
                    stderr.getvalue(),
                )
                self.assertIn(
                    "https://buildkite.com/bazel-contrib/rules-python/builds/23",
                    stderr.getvalue(),
                )
                self.assertEqual(stderr.getvalue().count("❌"), 1, stderr.getvalue())
                # Verify RETRY_FAILED does not fall through to `bk build rebuild`.
                mock_run.assert_called_once()
                self.assertEqual(
                    mock_run.call_args.kwargs["env"]["BUILDKITE_ORGANIZATION_SLUG"],
                    "bazel-contrib",
                )

    def test_rejects_invalid_targets_before_running_bk(
        self, mock_run, unused_check
    ) -> None:
        bad_targets = (
            retry_ci_jobs.BuildkiteBuildTarget(
                pipeline="../evil/rules-python", build_number="23"
            ),
            retry_ci_jobs.BuildkiteBuildTarget(
                pipeline="/rules-python", build_number="23"
            ),
            retry_ci_jobs.BuildkiteBuildTarget(
                pipeline="bazel-contrib/-bad", build_number="23"
            ),
            retry_ci_jobs.BuildkiteBuildTarget(
                pipeline="bazel-contrib/a/b", build_number="23"
            ),
            retry_ci_jobs.BuildkiteBuildTarget(
                pipeline="bazel-contrib/rules-python", build_number="23\n"
            ),
        )
        provider = retry_ci_jobs.BuildkiteProvider()
        for bad_target in bad_targets:
            for mode in (
                retry_ci_jobs.OperationMode.UNBLOCK,
                retry_ci_jobs.OperationMode.REBUILD,
                retry_ci_jobs.OperationMode.RETRY_FAILED,
                retry_ci_jobs.OperationMode.MATCH_JOBS,
            ):
                with self.subTest(target=bad_target, mode=mode):
                    with self.assertRaises(ValueError):
                        provider.handle_build(bad_target, mode, job_pattern="lint")
        mock_run.assert_not_called()

    def test_retry_job_by_uuid_sets_org_env_and_rejects_invalid_org(
        self, mock_run, unused_check
    ) -> None:
        mock_run.return_value = subprocess.CompletedProcess(
            args=[], returncode=0, stdout="", stderr=""
        )
        provider = retry_ci_jobs.BuildkiteProvider()
        target = retry_ci_jobs.BuildkiteJobTarget(
            job_uuid=_JOB_ID,
            org="bazel-contrib",
            web_url="https://buildkite.com/bazel-contrib/rules-python/builds/23",
        )
        with mock.patch("sys.stdout", new_callable=io.StringIO):
            self.assertTrue(provider.retry_job_by_uuid(target))
        self.assertEqual(
            mock_run.call_args.kwargs["env"]["BUILDKITE_ORGANIZATION_SLUG"],
            "bazel-contrib",
        )

        mock_run.reset_mock()
        for bad_job_id in ("", "--help", "0190a1b2-c3d4", _JOB_ID + "\n"):
            with self.subTest(bad_job_id=bad_job_id):
                bad_target = retry_ci_jobs.BuildkiteJobTarget(
                    job_uuid=bad_job_id, org="bazel-contrib"
                )
                with mock.patch("sys.stdout", new_callable=io.StringIO):
                    with self.assertRaises(ValueError):
                        provider.retry_job_by_uuid(bad_target)
        for bad_org in ("", "../evil", "org\nbad"):
            with self.subTest(bad_org=bad_org):
                bad_target = retry_ci_jobs.BuildkiteJobTarget(
                    job_uuid=_JOB_ID, org=bad_org
                )
                with mock.patch("sys.stdout", new_callable=io.StringIO):
                    with self.assertRaises(ValueError):
                        provider.retry_job_by_uuid(bad_target)
        mock_run.assert_not_called()

    def test_retry_job_reports_inaccessible_org(self, mock_run, unused_check) -> None:
        mock_run.return_value = _failed(_NOT_AUTH)
        provider = retry_ci_jobs.BuildkiteProvider()
        target = retry_ci_jobs.BuildkiteJobTarget(job_uuid=_JOB_ID)
        with mock.patch.dict(os.environ, {}, clear=True):
            with mock.patch("sys.stdout", new_callable=io.StringIO):
                with self.assertRaises(retry_ci_jobs.BuildkiteAccessError) as ctx:
                    provider.retry_job_by_uuid(target)
        self.assertNotIn(
            "BUILDKITE_ORGANIZATION_SLUG", mock_run.call_args.kwargs["env"]
        )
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


class TargetParsingTest(unittest.TestCase):
    def test_parse_buildkite_url_rejects_invalid_urls(self) -> None:
        for url in (
            "https://evil.com/bazel-contrib/rules-python/builds/23",
            "http://buildkite.com/bazel-contrib/rules-python/builds/23",
            "https://buildkite.com/-org/rules-python/builds/23",
            "https://buildkite.com/bazel-contrib/-pipe/builds/23",
            "https://buildkite.com/bazel-contrib/rules-python/builds/23\n",
        ):
            with self.subTest(url=url):
                self.assertIsNone(retry_ci_jobs._parse_buildkite_url(url))

    def test_parse_buildkite_build_spec_validates_segments(self) -> None:
        self.assertEqual(
            retry_ci_jobs._parse_buildkite_build_spec("bazel-contrib/rules-python/23"),
            _TARGET,
        )
        self.assertEqual(
            retry_ci_jobs._parse_buildkite_build_spec("rules-python/23"),
            retry_ci_jobs.BuildkiteBuildTarget(
                pipeline="rules-python", build_number="23"
            ),
        )
        self.assertEqual(
            retry_ci_jobs._parse_buildkite_build_spec("23"),
            retry_ci_jobs.BuildkiteBuildTarget(
                pipeline="bazel/rules-python-python", build_number="23"
            ),
        )
        for bad_spec in (
            "",
            "/rules-python/23",
            "../evil/rules-python/23",
            "bazel-contrib/-pipe/23",
            "bazel-contrib/rules-python/abc",
            "bazel-contrib/rules-python/23\n",
            "-pipe/23",
            "23#bad",
        ):
            with self.subTest(bad_spec=bad_spec):
                with self.assertRaises(retry_ci_jobs.CiRetryError):
                    retry_ci_jobs._parse_buildkite_build_spec(bad_spec)

    def test_resolve_target_extracts_job_uuid_and_org_from_buildkite_url(self) -> None:
        job_url = (
            f"https://buildkite.com/bazel-contrib/rules-python/builds/23#{_JOB_ID}"
        )
        args = retry_ci_jobs._parse_args(["--url", job_url])
        self.assertEqual(
            retry_ci_jobs._resolve_target(
                args, retry_ci_jobs.OperationMode.RETRY_FAILED
            ),
            retry_ci_jobs.BuildkiteJobTarget(
                job_uuid=_JOB_ID,
                org="bazel-contrib",
                web_url="https://buildkite.com/bazel-contrib/rules-python/builds/23",
            ),
        )
        for mode in (
            retry_ci_jobs.OperationMode.REBUILD,
            retry_ci_jobs.OperationMode.UNBLOCK,
            retry_ci_jobs.OperationMode.MATCH_JOBS,
        ):
            with self.subTest(mode=mode):
                self.assertEqual(
                    retry_ci_jobs._resolve_target(args, mode),
                    _TARGET,
                )

    def test_resolve_target_validates_buildkite_job_id(self) -> None:
        valid_args = retry_ci_jobs._parse_args(["--buildkite-job-id", _JOB_ID])
        self.assertEqual(
            retry_ci_jobs._resolve_target(
                valid_args, retry_ci_jobs.OperationMode.RETRY_FAILED
            ),
            retry_ci_jobs.BuildkiteJobTarget(job_uuid=_JOB_ID),
        )
        for bad_job_id in ("0190a1b2-c3d4", "--help", _JOB_ID + "\n"):
            with self.subTest(bad_job_id=bad_job_id):
                bad_args = retry_ci_jobs._parse_args(
                    [f"--buildkite-job-id={bad_job_id}"]
                )
                with self.assertRaises(retry_ci_jobs.CiRetryError):
                    retry_ci_jobs._resolve_target(
                        bad_args, retry_ci_jobs.OperationMode.RETRY_FAILED
                    )

    def test_main_catches_value_error_and_returns_one(self) -> None:
        with mock.patch.object(
            retry_ci_jobs,
            "_resolve_target",
            side_effect=ValueError("Invalid Buildkite org slug 'bad'."),
        ):
            with mock.patch("sys.stderr", new_callable=io.StringIO) as stderr:
                rc = retry_ci_jobs.main(["--buildkite-build", "23"])
        self.assertEqual(rc, 1)
        self.assertIn("❌ Error: Invalid Buildkite org slug 'bad'.", stderr.getvalue())


if __name__ == "__main__":
    unittest.main()
