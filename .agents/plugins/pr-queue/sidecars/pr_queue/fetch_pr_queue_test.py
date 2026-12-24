#!/usr/bin/env python3
"""Unit tests for fetch_pr_queue.py."""

from __future__ import annotations

import asyncio
import datetime
import io
import json
import unittest
from collections.abc import Sequence
from unittest import mock

import fetch_pr_queue


def _make_raw_pr(
    number: int,
    *,
    title: str = "Sample PR",
    body: str = "",
    author: str = "contributor",
    updated_at: str = "2026-11-10T10:00:00Z",
    created_at: str = "2026-11-08T10:00:00Z",
    head_ref: str = "",
    base_ref: str = "main",
    is_cross_repo: bool = False,
    is_draft: bool = False,
    review_decision: str = "REVIEW_REQUIRED",
    review_requests: list[dict[str, object]] | None = None,
    latest_reviews: list[dict[str, object]] | None = None,
    status_rollup: list[dict[str, object]] | None = None,
) -> dict[str, object]:
    return {
        "number": number,
        "title": title,
        "body": body,
        "url": f"https://github.com/bazel-contrib/rules_python/pull/{number}",
        "author": {"login": author, "is_bot": False},
        "createdAt": created_at,
        "updatedAt": updated_at,
        "headRefName": head_ref or f"branch-{number}",
        "headRefOid": f"deadbeef{number:04d}",
        "baseRefName": base_ref,
        "isCrossRepository": is_cross_repo,
        "isDraft": is_draft,
        "reviewDecision": review_decision,
        "reviewRequests": review_requests or [],
        "reviews": [],
        "latestReviews": latest_reviews or [],
        "additions": 10,
        "deletions": 2,
        "changedFiles": 1,
        "labels": [{"name": "bug"}],
        "statusCheckRollup": status_rollup or [],
    }


class TimestampParsingTest(unittest.TestCase):
    """Tests ISO 8601 parsing and day age computation."""

    def test_parses_utc_z_suffix(self) -> None:
        parsed = fetch_pr_queue.parse_iso_timestamp("2026-11-10T12:30:00Z")
        self.assertEqual(
            parsed,
            datetime.datetime(2026, 11, 10, 12, 30, 0, tzinfo=datetime.UTC),
        )

    def test_computes_non_negative_age_days(self) -> None:
        now = datetime.datetime(2026, 11, 12, 12, 0, 0, tzinfo=datetime.UTC)
        self.assertEqual(
            fetch_pr_queue.compute_age_days("2026-11-10T11:00:00Z", now), 2
        )
        self.assertEqual(
            fetch_pr_queue.compute_age_days("2026-11-13T00:00:00Z", now), 0
        )


class FetchPrQueueTest(unittest.IsolatedAsyncioTestCase):
    """Tests filtering, normalization, check summarization, sorting, and CLI."""

    def setUp(self) -> None:
        self.now = datetime.datetime(2026, 11, 12, 12, 0, 0, tzinfo=datetime.UTC)

    async def test_filters_drafts_authored_approved_and_stale(self) -> None:
        raw_prs = [
            _make_raw_pr(1, is_draft=True),
            _make_raw_pr(2, author="rickeylev"),
            _make_raw_pr(
                3,
                latest_reviews=[
                    {"author": {"login": "rickeylev"}, "state": "APPROVED"}
                ],
                review_decision="APPROVED",
            ),
            _make_raw_pr(
                4,
                title="Stale PR",
                updated_at="2026-09-01T00:00:00Z",
                created_at="2026-08-15T00:00:00Z",
            ),
            _make_raw_pr(
                5,
                title="Active requested PR",
                review_requests=[{"__typename": "User", "login": "rickeylev"}],
                status_rollup=[
                    {
                        "__typename": "CheckRun",
                        "status": "COMPLETED",
                        "conclusion": "SUCCESS",
                    },
                    {
                        "__typename": "CheckRun",
                        "status": "IN_PROGRESS",
                        "conclusion": "",
                    },
                ],
            ),
        ]

        recorded_cmds: list[list[str]] = []

        async def fake_runner(args: Sequence[str], _timeout: int) -> str:
            recorded_cmds.append(list(args))
            if list(args[:2]) == ["api", "user"]:
                return "rickeylev\n"
            if list(args[:2]) == ["api", "graphql"]:
                return "{}"
            return json.dumps(raw_prs)

        result = await fetch_pr_queue.fetch_pr_queue_async(
            repo="bazel-contrib/rules_python",
            max_age_days=30,
            custom_query="label:bug",
            runner=fake_runner,
            now=self.now,
        )

        self.assertEqual(result.viewer, "rickeylev")
        self.assertEqual(result.skipped_drafts, 1)
        self.assertEqual(result.skipped_authored, 1)
        self.assertEqual(result.skipped_approved, 1)
        self.assertEqual([pr.number for pr in result.prs], [5])
        self.assertEqual([pr.number for pr in result.stale_prs], [4])
        self.assertTrue(result.prs[0].review_requested_from_me)
        self.assertEqual(result.prs[0].action_needed, "review_requested")
        self.assertEqual(result.prs[0].checks_state, "pending")
        self.assertEqual(result.prs[0].checks_passed, 1)
        self.assertEqual(result.prs[0].checks_pending, 1)
        self.assertIn("--repo=bazel-contrib/rules_python", recorded_cmds[0])
        self.assertIn("--search=label:bug", recorded_cmds[0])

    async def test_sorts_by_action_priority_then_updated_desc(self) -> None:
        raw_prs = [
            _make_raw_pr(
                10,
                title="Changes requested",
                updated_at="2026-11-12T11:00:00Z",
                review_decision="CHANGES_REQUESTED",
                latest_reviews=[
                    {"author": {"login": "other"}, "state": "CHANGES_REQUESTED"}
                ],
            ),
            _make_raw_pr(
                11,
                title="Needs review older",
                updated_at="2026-11-10T09:00:00Z",
            ),
            _make_raw_pr(
                12,
                title="Needs review newer",
                updated_at="2026-11-12T09:00:00Z",
            ),
            _make_raw_pr(
                13,
                title="Explicitly requested",
                updated_at="2026-11-09T09:00:00Z",
                review_requests=[{"requestedReviewer": {"login": "rickeylev"}}],
            ),
        ]

        async def fake_runner(args: Sequence[str], _timeout: int) -> str:
            if list(args[:2]) == ["api", "graphql"]:
                return "{}"
            return json.dumps(raw_prs)

        result = await fetch_pr_queue.fetch_pr_queue_async(
            user="rickeylev",
            runner=fake_runner,
            now=self.now,
        )
        self.assertEqual([pr.number for pr in result.prs], [13, 12, 11, 10])

    async def test_summarizes_status_context_and_check_failures(self) -> None:
        raw_prs = [
            _make_raw_pr(
                20,
                status_rollup=[
                    {"__typename": "StatusContext", "state": "FAILURE"},
                    {
                        "__typename": "CheckRun",
                        "status": "COMPLETED",
                        "conclusion": "SUCCESS",
                    },
                ],
            )
        ]

        async def fake_runner(args: Sequence[str], _timeout: int) -> str:
            if list(args[:2]) == ["api", "graphql"]:
                return "{}"
            return json.dumps(raw_prs)

        result = await fetch_pr_queue.fetch_pr_queue_async(
            user="alice",
            runner=fake_runner,
            now=self.now,
        )
        pr = result.prs[0]
        self.assertEqual(pr.checks_state, "failing")
        self.assertEqual(pr.checks_failed, 1)
        self.assertEqual(pr.checks_passed, 1)
        self.assertEqual(pr.checks_total, 2)

    async def test_review_requested_only_filter(self) -> None:
        raw_prs = [
            _make_raw_pr(30),
            _make_raw_pr(
                31,
                review_requests=[{"__typename": "User", "login": "alice"}],
            ),
        ]

        async def fake_runner(args: Sequence[str], _timeout: int) -> str:
            if list(args[:2]) == ["api", "graphql"]:
                return "{}"
            return json.dumps(raw_prs)

        result = await fetch_pr_queue.fetch_pr_queue_async(
            user="alice",
            review_requested_only=True,
            runner=fake_runner,
            now=self.now,
        )
        self.assertEqual([pr.number for pr in result.prs], [31])

    async def test_raises_fetch_error_on_empty_repo_and_invalid_json(self) -> None:
        async def bad_json_runner(args: Sequence[str], _timeout: int) -> str:
            if list(args[:2]) == ["api", "graphql"]:
                return "{}"
            return "{not json"

        for invalid_repo in (
            "   ",
            "../evil",
            "owner/..",
            "-bad/repo",
            "owner/a b",
            "owner\n/name",
        ):
            with self.assertRaises(fetch_pr_queue.FetchError):
                await fetch_pr_queue.fetch_pr_queue_async(
                    repo=invalid_repo,
                    user="alice",
                    runner=bad_json_runner,
                    now=self.now,
                )

        for bad_query in (
            "label:bug\nauthor:evil",
            "label:bug\x85evil",
            'label:"unclosed',
            "label:(bug",
            "label:bug)",
        ):
            with self.assertRaises(fetch_pr_queue.FetchError):
                await fetch_pr_queue.fetch_pr_queue_async(
                    user="alice",
                    custom_query=bad_query,
                    runner=bad_json_runner,
                    now=self.now,
                )

        self.assertEqual(
            fetch_pr_queue.validate_search_query(
                '-author:app/dependabot label:"bug" (foo OR bar)',
                error_cls=fetch_pr_queue.FetchError,
            ),
            '-author:app/dependabot label:"bug" (foo OR bar)',
        )

        with self.assertRaises(fetch_pr_queue.FetchError):
            await fetch_pr_queue.fetch_pr_queue_async(
                user="alice",
                runner=bad_json_runner,
                now=self.now,
            )

    def test_main_emits_json_and_handles_errors(self) -> None:
        raw_prs = [_make_raw_pr(99, title="CLI PR")]
        stdout = io.StringIO()

        async def ok_runner(
            args: Sequence[str], _timeout: int, **_kwargs: object
        ) -> str:
            if list(args[:2]) == ["api", "graphql"]:
                return "{}"
            return json.dumps(raw_prs)

        with mock.patch.object(
            fetch_pr_queue,
            "run_gh_command_async",
            side_effect=ok_runner,
        ), mock.patch("sys.stdout", stdout):
            # main() uses the real clock, so disable the stale cutoff to keep
            # the fixed fixture dates from aging out of the active list.
            rc = fetch_pr_queue.main(
                ["--user", "alice", "--json", "--max-age-days", "0"]
            )
        self.assertEqual(rc, 0)
        payload = json.loads(stdout.getvalue())
        self.assertEqual(payload["count"], 1)
        self.assertEqual(payload["prs"][0]["number"], 99)

        stderr = io.StringIO()
        with mock.patch.object(
            fetch_pr_queue,
            "run_gh_command_async",
            side_effect=fetch_pr_queue.FetchError("boom"),
        ), mock.patch("sys.stderr", stderr):
            rc_err = fetch_pr_queue.main(["--user", "alice"])
        self.assertEqual(rc_err, 1)
        self.assertIn("boom", stderr.getvalue())


class FetchPrQueueAsyncTest(unittest.IsolatedAsyncioTestCase):
    """Tests asyncio PR fetching wrapper."""

    async def test_fetches_and_resolves_user_and_membership(self) -> None:
        bot_pr = _make_raw_pr(406, title="Bot PR", author="dependabot[bot]")
        bot_pr["author"] = {"login": "dependabot[bot]", "is_bot": True}
        raw_prs = [
            _make_raw_pr(404, title="Member PR", author="aignas"),
            _make_raw_pr(405, title="External PR", author="newcomer"),
            bot_pr,
        ]
        gql_resp = {
            "data": {
                "repository": {
                    "pullRequests": {
                        "nodes": [
                            {"number": 404, "authorAssociation": "COLLABORATOR"},
                            {
                                "number": 405,
                                "authorAssociation": "FIRST_TIME_CONTRIBUTOR",
                            },
                            {"number": 406, "authorAssociation": "COLLABORATOR"},
                        ]
                    }
                }
            }
        }

        async def fake_runner(args: Sequence[str], _timeout: int) -> str:
            if list(args[:2]) == ["api", "user"]:
                return "rickeylev\n"
            if list(args[:2]) == ["api", "graphql"]:
                return json.dumps(gql_resp)
            return json.dumps(raw_prs)

        now = datetime.datetime(2026, 11, 12, 12, 0, 0, tzinfo=datetime.UTC)
        result = await fetch_pr_queue.fetch_pr_queue_async(runner=fake_runner, now=now)
        self.assertEqual(result.viewer, "rickeylev")
        by_num = {pr.number: pr for pr in result.prs}
        self.assertTrue(by_num[404].is_project_member)
        self.assertEqual(by_num[404].author_association, "COLLABORATOR")
        self.assertFalse(by_num[405].is_project_member)
        self.assertEqual(by_num[405].author_association, "FIRST_TIME_CONTRIBUTOR")
        self.assertFalse(by_num[406].is_project_member)
        md = fetch_pr_queue.format_markdown(result)
        self.assertIn("@aignas [member]", md)
        self.assertNotIn("@newcomer [member]", md)

    async def test_search_mode_and_graphql_failure_degrades_gracefully(self) -> None:
        raw_prs = [_make_raw_pr(500, title="Search PR", author="someone")]

        async def fake_runner(args: Sequence[str], _timeout: int) -> str:
            if list(args[:2]) == ["api", "graphql"]:
                raise fetch_pr_queue.FetchError("graphql flaky")
            return json.dumps(raw_prs)

        result = await fetch_pr_queue.fetch_pr_queue_async(
            user="rickeylev",
            custom_query="label:bug",
            runner=fake_runner,
            now=datetime.datetime(2026, 11, 12, 12, 0, 0, tzinfo=datetime.UTC),
        )
        self.assertEqual(len(result.prs), 1)
        self.assertFalse(result.prs[0].is_project_member)
        self.assertEqual(result.prs[0].author_association, "")

    async def test_graphql_cancellation_is_not_swallowed(self) -> None:
        async def cancelled_runner(args: Sequence[str], _timeout: int) -> str:
            if list(args[:2]) == ["api", "graphql"]:
                raise asyncio.CancelledError()
            return json.dumps([_make_raw_pr(501)])

        with self.assertRaises(asyncio.CancelledError):
            await fetch_pr_queue.fetch_pr_queue_async(
                user="rickeylev",
                runner=cancelled_runner,
                now=datetime.datetime(2026, 11, 12, 12, 0, 0, tzinfo=datetime.UTC),
            )

    async def test_retries_transient_502_and_fails_fast_on_auth_error(self) -> None:
        calls = 0

        async def flaky_once(_args: object, _timeout: int) -> str:
            nonlocal calls
            calls += 1
            if calls < 3:
                raise fetch_pr_queue.FetchError("HTTP 502: Bad Gateway")
            return "recovered\n"

        with mock.patch.object(
            fetch_pr_queue, "_run_gh_once_async", side_effect=flaky_once
        ), mock.patch.object(fetch_pr_queue.asyncio, "sleep", return_value=None):
            out = await fetch_pr_queue.run_gh_command_async(["api", "user"], 10)
        self.assertEqual(out, "recovered\n")
        self.assertEqual(calls, 3)

        auth_calls = 0

        async def auth_fail(_args: object, _timeout: int) -> str:
            nonlocal auth_calls
            auth_calls += 1
            raise fetch_pr_queue.FetchError("HTTP 401: Bad credentials")

        with mock.patch.object(
            fetch_pr_queue, "_run_gh_once_async", side_effect=auth_fail
        ), mock.patch.object(
            fetch_pr_queue.asyncio, "sleep", return_value=None
        ), self.assertRaises(fetch_pr_queue.FetchError) as auth_ctx:
            await fetch_pr_queue.run_gh_command_async(["api", "user"], 10)
        self.assertEqual(auth_calls, 1)
        self.assertNotIn("gave up after", str(auth_ctx.exception))

    def test_compute_retry_delay_uses_capped_exponential_equal_jitter(self) -> None:
        with mock.patch.object(
            fetch_pr_queue.random, "uniform", return_value=0.5
        ) as low_mock:
            low = [
                fetch_pr_queue.compute_retry_delay_seconds(
                    idx, base_delay_seconds=2.0, max_delay_seconds=16.0
                )
                for idx in range(5)
            ]
        self.assertEqual(low, [1.0, 2.0, 4.0, 8.0, 8.0])
        low_mock.assert_called_with(0.5, 1.0)

        with mock.patch.object(fetch_pr_queue.random, "uniform", return_value=1.0):
            high = [
                fetch_pr_queue.compute_retry_delay_seconds(
                    idx, base_delay_seconds=2.0, max_delay_seconds=16.0
                )
                for idx in range(5)
            ]
        self.assertEqual(high, [2.0, 4.0, 8.0, 16.0, 16.0])

        with self.assertRaises(ValueError):
            fetch_pr_queue.compute_retry_delay_seconds(-1)
        with self.assertRaises(ValueError):
            fetch_pr_queue.compute_retry_delay_seconds(0, base_delay_seconds=-0.1)
        with self.assertRaises(ValueError):
            fetch_pr_queue.compute_retry_delay_seconds(0, max_delay_seconds=-0.1)

        for marker in (
            "Post https://api.github.com/graphql: context deadline exceeded",
            "read tcp 10.0.0.1: i/o timeout",
            "Client.Timeout exceeded while awaiting headers",
        ):
            self.assertTrue(fetch_pr_queue.is_transient_error(marker))

    def test_format_exhausted_gh_error_preserves_demarcated_stderr_fence(self) -> None:
        raw = fetch_pr_queue.format_subprocess_error("gh pr list", 1, "", "HTTP 504")
        formatted = str(fetch_pr_queue._format_exhausted_gh_error(Exception(raw), 5))
        lines = formatted.splitlines()
        self.assertEqual(
            lines[0], "`gh pr list` failed (exit 1); gave up after 5 attempts."
        )
        self.assertEqual(
            lines[-1], "==================== STDERR END ===================="
        )

    async def test_queue_fetch_retries_timeout_with_exponential_backoff_and_events(
        self,
    ) -> None:
        list_calls = 0
        user_calls = 0
        sleeps: list[float] = []
        events: list[fetch_pr_queue.RetryEvent] = []
        raw_prs = [_make_raw_pr(777, title="Recovered PR")]

        async def fake_gh_once(args: Sequence[str], _timeout: int) -> str:
            nonlocal list_calls, user_calls
            if list(args[:2]) == ["api", "graphql"]:
                return "{}"
            if list(args[:2]) == ["api", "user"]:
                user_calls += 1
                if user_calls < fetch_pr_queue.GH_LIST_RETRY_MAX_ATTEMPTS:
                    raise fetch_pr_queue.FetchError("`gh api user` timed out after 15s")
                return "alice\n"
            list_calls += 1
            if list_calls < fetch_pr_queue.GH_LIST_RETRY_MAX_ATTEMPTS:
                raise fetch_pr_queue.FetchError(
                    "`gh pr list --repo=bazel-contrib/rules_python` timed out after 30s"
                )
            return json.dumps(raw_prs)

        async def fake_sleep(delay: float) -> None:
            sleeps.append(delay)

        with mock.patch.object(
            fetch_pr_queue, "_run_gh_once_async", side_effect=fake_gh_once
        ), mock.patch.object(
            fetch_pr_queue.random, "uniform", return_value=0.75
        ), mock.patch.object(fetch_pr_queue.asyncio, "sleep", side_effect=fake_sleep):
            result = await fetch_pr_queue.fetch_pr_queue_async(
                repo="bazel-contrib/rules_python",
                user="",
                on_retry_event=events.append,
                now=datetime.datetime(2026, 11, 12, 12, 0, 0, tzinfo=datetime.UTC),
            )

        self.assertEqual(result.viewer, "alice")
        self.assertEqual([pr.number for pr in result.prs], [777])
        self.assertEqual(list_calls, 5)
        self.assertEqual(user_calls, 5)
        self.assertEqual(sorted(sleeps), [1.5, 1.5, 3.0, 3.0, 6.0, 6.0, 12.0, 12.0])
        list_events = [
            (ev.phase, ev.attempt, ev.max_attempts)
            for ev in events
            if ev.label.startswith("gh pr list")
        ]
        self.assertEqual(
            list_events,
            [
                ("waiting", 1, 5),
                ("retrying", 2, 5),
                ("waiting", 2, 5),
                ("retrying", 3, 5),
                ("waiting", 3, 5),
                ("retrying", 4, 5),
                ("waiting", 4, 5),
                ("retrying", 5, 5),
                ("succeeded", 5, 5),
            ],
        )

    async def test_queue_fetch_exhausted_retries_gql_budget_and_terminal_events(
        self,
    ) -> None:
        list_calls = 0
        gql_calls = 0
        events: list[fetch_pr_queue.RetryEvent] = []

        async def always_timeout(args: Sequence[str], _timeout: int) -> str:
            nonlocal list_calls, gql_calls
            if list(args[:2]) == ["api", "graphql"]:
                gql_calls += 1
                raise fetch_pr_queue.FetchError("`gh api graphql` timed out after 30s")
            list_calls += 1
            raise fetch_pr_queue.FetchError(
                "`gh pr list --repo=bazel-contrib/rules_python` timed out after 30s"
            )

        with mock.patch.object(
            fetch_pr_queue, "_run_gh_once_async", side_effect=always_timeout
        ), mock.patch.object(
            fetch_pr_queue.asyncio, "sleep", return_value=None
        ), self.assertRaises(fetch_pr_queue.FetchError) as exc_ctx:
            await fetch_pr_queue.fetch_pr_queue_async(
                repo="bazel-contrib/rules_python",
                user="alice",
                on_retry_event=events.append,
                now=datetime.datetime(2026, 11, 12, 12, 0, 0, tzinfo=datetime.UTC),
            )

        self.assertEqual(list_calls, 5)
        self.assertEqual(gql_calls, 3)
        self.assertIn("timed out after 30s", str(exc_ctx.exception))
        self.assertIn("gave up after 5 attempts", str(exc_ctx.exception))
        self.assertIn(
            (
                "gh pr list --repo=bazel-contrib/rules_python --state=open --limit=100",
                "failed",
                5,
                5,
            ),
            [(ev.label, ev.phase, ev.attempt, ev.max_attempts) for ev in events],
        )
        self.assertIn(
            ("gh api graphql --raw-field", "failed", 3, 3),
            [(ev.label, ev.phase, ev.attempt, ev.max_attempts) for ev in events],
        )

        # A non-retryable error after a retry emits `failed` without exhaustion suffix.
        seq_calls = 0
        seq_events: list[fetch_pr_queue.RetryEvent] = []

        async def transient_then_auth(_args: Sequence[str], _timeout: int) -> str:
            nonlocal seq_calls
            seq_calls += 1
            if seq_calls == 1:
                raise fetch_pr_queue.FetchError("HTTP 502: Bad Gateway")
            raise fetch_pr_queue.FetchError("HTTP 401: Bad credentials")

        with mock.patch.object(
            fetch_pr_queue, "_run_gh_once_async", side_effect=transient_then_auth
        ), mock.patch.object(
            fetch_pr_queue.asyncio, "sleep", return_value=None
        ), self.assertRaises(fetch_pr_queue.FetchError) as auth_ctx:
            await fetch_pr_queue.run_gh_command_async(
                ["api", "user"], 10, on_event=seq_events.append
            )
        self.assertEqual(seq_calls, 2)
        self.assertNotIn("gave up after", str(auth_ctx.exception))
        self.assertEqual(
            [(ev.phase, ev.attempt, ev.max_attempts) for ev in seq_events],
            [("waiting", 1, 3), ("retrying", 2, 3), ("failed", 2, 3)],
        )

        with self.assertRaises(ValueError):
            await fetch_pr_queue.run_gh_command_async(
                ["api", "user"], 10, max_attempts=0
            )

    async def test_run_gh_command_escalates_timeouts_across_retries(self) -> None:
        cases = (
            (30, 3, [15, 30, 45]),
            (15, 3, [8, 15, 22]),
            (1, 3, [1, 1, 2]),
            (30, 5, [15, 22, 30, 38, 45]),
            (15, 5, [8, 11, 15, 19, 22]),
            (30, 1, [30]),
        )
        for base_timeout, max_attempts, expected in cases:
            seen_timeouts: list[int] = []

            async def always_times_out(_args: object, timeout: int) -> str:
                seen_timeouts.append(timeout)
                raise fetch_pr_queue.FetchError(
                    f"`gh pr list` timed out after {timeout}s"
                )

            with self.subTest(base_timeout=base_timeout, max_attempts=max_attempts):
                with mock.patch.object(
                    fetch_pr_queue, "_run_gh_once_async", side_effect=always_times_out
                ), mock.patch.object(
                    fetch_pr_queue.asyncio, "sleep", return_value=None
                ), self.assertRaises(fetch_pr_queue.FetchError):
                    await fetch_pr_queue.run_gh_command_async(
                        ["pr", "list"], base_timeout, max_attempts=max_attempts
                    )
                self.assertEqual(seen_timeouts, expected)

    def test_format_gh_command_label_includes_pr_list_bounds(self) -> None:
        self.assertEqual(
            fetch_pr_queue._format_gh_command_label(
                fetch_pr_queue._build_pr_list_args(
                    "bazel-contrib/rules_python", "", 100
                )
            ),
            "gh pr list --repo=bazel-contrib/rules_python --state=open --limit=100",
        )
        self.assertEqual(
            fetch_pr_queue._format_gh_command_label(
                fetch_pr_queue._build_pr_list_args("owner/repo", "label:docs", 25)
            ),
            "gh pr list --repo=owner/repo --state=open --limit=25 --search=...",
        )
        self.assertEqual(
            fetch_pr_queue._format_gh_command_label(["api", "user", "--jq", ".login"]),
            "gh api user --jq",
        )

    def test_subprocess_error_uses_demarcated_blocks(self) -> None:
        msg = fetch_pr_queue.format_subprocess_error("gh pr list", 2, "out", "err")
        self.assertIn("==================== STDOUT BEGIN ====================", msg)
        self.assertIn("==================== STDOUT END ====================", msg)
        self.assertIn("==================== STDERR BEGIN ====================", msg)
        self.assertIn("==================== STDERR END ====================", msg)

    def test_sanitize_log_text_strips_ansi_and_control_chars(self) -> None:
        self.assertEqual(
            fetch_pr_queue.sanitize_log_text("\x1b[31merr\x1b[0m\r\nnext\x85line\x7f"),
            "err next line",
        )

    def test_normalize_pr_preserves_lifecycle_state(self) -> None:
        raw_merged = _make_raw_pr(60)
        raw_merged["state"] = "merged"
        summary = fetch_pr_queue.normalize_pr(
            raw_merged,
            repo="bazel-contrib/rules_python",
            viewer="alice",
            max_age_days=30,
            now=datetime.datetime(2026, 11, 12, 12, 0, 0, tzinfo=datetime.UTC),
        )
        self.assertEqual(summary.state, "MERGED")
        self.assertEqual(summary.to_dict()["state"], "MERGED")

    def test_extract_body_dependencies_phrases_links_and_false_positives(self) -> None:
        repo = "bazel-contrib/rules_python"
        self.assertEqual(
            fetch_pr_queue.extract_body_dependencies(
                "DO NOT MERGE: awaiting #4571\n\nDetails here.",
                repo=repo,
                self_number=4572,
            ),
            (4571,),
        )
        self.assertEqual(
            fetch_pr_queue.extract_body_dependencies(
                "DO NOT MERGE: awaiting #4534\n\nStacked on #4534.",
                repo=repo,
                self_number=4535,
            ),
            (4534,),
        )
        self.assertEqual(
            fetch_pr_queue.extract_body_dependencies(
                "Depends on #101, #102, and PR #103. Review only commits from #999.",
                repo=repo,
                self_number=104,
            ),
            (101, 102, 103),
        )
        self.assertEqual(
            fetch_pr_queue.extract_body_dependencies(
                "Based on [#201](https://github.com/bazel-contrib/rules_python/pull/201) "
                "and https://github.com/bazel-contrib/rules_python/pull/202/files.",
                repo=repo,
                self_number=203,
            ),
            (201, 202),
        )
        self.assertEqual(
            fetch_pr_queue.extract_body_dependencies(
                "Blocked by bazelbuild/bazel#31549 and bazel-contrib/rules_python#400 "
                "and #500",
                repo=repo,
                self_number=500,
            ),
            (400,),
        )
        self.assertEqual(
            fetch_pr_queue.extract_body_dependencies(
                "<!-- Depends on #901 -->\n"
                "```markdown\nDepends on #902\n```\n"
                "`Depends on #903`\n"
                "Parent: #904",
                repo=repo,
                self_number=905,
            ),
            (904,),
        )
        self.assertEqual(
            fetch_pr_queue.extract_body_dependencies(
                "Stack from [ghstack]:\n* #103\n* __->__ #102\n* #101\n",
                repo=repo,
                self_number=102,
            ),
            (101,),
        )
        self.assertEqual(
            fetch_pr_queue.extract_body_dependencies(
                "Stack:\n1. #101\n2. #102 (this PR)\n3. #103\n",
                repo=repo,
                self_number=102,
            ),
            (101,),
        )
        for non_dep_body in (
            "Potential fix for #1913.\nResolves #1804.\nCloses #1700.",
            "Based on this:\nhttps://github.com/bazel-contrib/rules_python/blob/main/a.py",
            "With #4490 a dependency on an extra of another package.",
            "* attach child as data dependency to parent",
            "The Gazelle parser depends on github.com/smacker/go-tree-sitter.",
        ):
            self.assertEqual(
                fetch_pr_queue.extract_body_dependencies(
                    non_dep_body, repo=repo, self_number=600
                ),
                (),
            )

    async def test_sorts_github_native_stack_parent_before_children(self) -> None:
        raw_prs = [
            _make_raw_pr(4562, title="Part 4", updated_at="2026-11-12T11:30:00Z"),
            _make_raw_pr(4561, title="Part 3", updated_at="2026-11-12T11:20:00Z"),
            _make_raw_pr(
                4559,
                title="Part 2",
                updated_at="2026-11-12T11:10:00Z",
                latest_reviews=[
                    {"author": {"login": "rickeylev"}, "state": "APPROVED"}
                ],
            ),
            _make_raw_pr(4558, title="Part 1", updated_at="2026-11-12T10:00:00Z"),
            _make_raw_pr(4550, title="Unrelated", updated_at="2026-11-12T11:00:00Z"),
        ]
        gql_resp = {
            "data": {
                "repository": {
                    "pullRequests": {
                        "nodes": [
                            {
                                "number": 4558,
                                "authorAssociation": "COLLABORATOR",
                                "stack": {"number": 4570, "size": 4},
                                "stackEntry": {"position": 1},
                            },
                            {
                                "number": 4559,
                                "authorAssociation": "COLLABORATOR",
                                "stack": {"number": 4570, "size": 4},
                                "stackEntry": {"position": 2},
                            },
                            {
                                "number": 4561,
                                "authorAssociation": "COLLABORATOR",
                                "stack": {"number": 4570, "size": 4},
                                "stackEntry": {"position": 3},
                            },
                            {
                                "number": 4562,
                                "authorAssociation": "COLLABORATOR",
                                "stack": {"number": 4570, "size": 4},
                                "stackEntry": {"position": 4},
                            },
                        ]
                    }
                }
            }
        }

        async def fake_runner(args: Sequence[str], _timeout: int) -> str:
            if list(args[:2]) == ["api", "graphql"]:
                return json.dumps(gql_resp)
            return json.dumps(raw_prs)

        now = datetime.datetime(2026, 11, 12, 12, 0, 0, tzinfo=datetime.UTC)
        all_included = await fetch_pr_queue.fetch_pr_queue_async(
            user="rickeylev",
            exclude_approved_by_me=False,
            runner=fake_runner,
            now=now,
        )
        self.assertEqual(
            [pr.number for pr in all_included.prs],
            [4558, 4559, 4561, 4562, 4550],
        )
        self.assertEqual(
            [pr.chain_id for pr in all_included.prs],
            [4558, 4558, 4558, 4558, 0],
        )
        self.assertEqual(all_included.prs[0].stack_position, 1)
        self.assertEqual(all_included.prs[1].depends_on, (4558,))
        md = fetch_pr_queue.format_markdown(all_included)
        self.assertIn("Sorted by: status (", md)
        self.assertIn(
            "----\n"
            "- **#4558** [needs_review] Part 1 (@contributor [member], "
            "0d since update, checks=none) — "
            "https://github.com/bazel-contrib/rules_python/pull/4558\n"
            "- **#4559** [approved] Part 2 (@contributor [member], "
            "0d since update, checks=none) — "
            "https://github.com/bazel-contrib/rules_python/pull/4559\n"
            "- **#4561** [needs_review] Part 3 (@contributor [member], "
            "0d since update, checks=none) — "
            "https://github.com/bazel-contrib/rules_python/pull/4561\n"
            "- **#4562** [needs_review] Part 4 (@contributor [member], "
            "0d since update, checks=none) — "
            "https://github.com/bazel-contrib/rules_python/pull/4562\n"
            "----\n"
            "- **#4550**",
            md,
        )
        self.assertNotIn("[depends on", md)
        self.assertNotIn("[stack ", md)

        # Even when #4559 (position 2) is skipped as approved, #4558..#4562 stay boxed.
        filtered = await fetch_pr_queue.fetch_pr_queue_async(
            user="rickeylev",
            exclude_approved_by_me=True,
            runner=fake_runner,
            now=now,
        )
        self.assertEqual([pr.number for pr in filtered.prs], [4558, 4561, 4562, 4550])
        self.assertEqual([pr.chain_id for pr in filtered.prs], [4558, 4558, 4558, 0])

    async def test_sorts_description_branch_priority_inheritance_and_cycles(
        self,
    ) -> None:
        now = datetime.datetime(2026, 11, 12, 12, 0, 0, tzinfo=datetime.UTC)

        # 1. Cross-bucket priority inheritance + transitive link across skipped PR:
        # #100 (waiting_on_author) <- #101 (approved, skipped) <- #102 (review_requested)
        raw_prs = [
            _make_raw_pr(
                200,
                title="Unrelated needs review",
                updated_at="2026-11-12T11:50:00Z",
            ),
            _make_raw_pr(
                100,
                title="Parent waiting",
                updated_at="2026-11-10T09:00:00Z",
                review_decision="CHANGES_REQUESTED",
                latest_reviews=[
                    {"author": {"login": "other"}, "state": "CHANGES_REQUESTED"}
                ],
            ),
            _make_raw_pr(
                101,
                title="Middle approved",
                body="DO NOT MERGE: awaiting #100",
                updated_at="2026-11-11T09:00:00Z",
                latest_reviews=[
                    {"author": {"login": "rickeylev"}, "state": "APPROVED"}
                ],
            ),
            _make_raw_pr(
                102,
                title="Child requested",
                body="DO NOT MERGE: awaiting #101",
                updated_at="2026-11-12T09:00:00Z",
                review_requests=[{"login": "rickeylev"}],
            ),
        ]

        async def fake_runner(args: Sequence[str], _timeout: int) -> str:
            if list(args[:2]) == ["api", "graphql"]:
                return "{}"
            return json.dumps(raw_prs)

        res = await fetch_pr_queue.fetch_pr_queue_async(
            user="rickeylev",
            exclude_approved_by_me=True,
            runner=fake_runner,
            now=now,
        )
        self.assertEqual([pr.number for pr in res.prs], [100, 102, 200])
        self.assertEqual([pr.chain_id for pr in res.prs], [100, 100, 0])

        # 2. Same-repo branch chain groups parent+draft child in one box; fork branch ignored:
        branch_prs = [
            _make_raw_pr(
                301,
                title="Draft child on feat-300",
                head_ref="feat-301",
                base_ref="feat-300",
                is_draft=True,
                updated_at="2026-11-12T11:55:00Z",
            ),
            _make_raw_pr(
                302,
                title="Unrelated needs review",
                updated_at="2026-11-12T10:00:00Z",
            ),
            _make_raw_pr(
                300,
                title="Requested parent feat-300",
                head_ref="feat-300",
                base_ref="main",
                is_cross_repo=False,
                updated_at="2026-11-11T10:00:00Z",
                review_requests=[{"login": "rickeylev"}],
            ),
            _make_raw_pr(
                303,
                title="Fork PR with colliding branch name",
                head_ref="shared-branch",
                base_ref="main",
                is_cross_repo=True,
                updated_at="2026-11-09T10:00:00Z",
            ),
            _make_raw_pr(
                304,
                title="Same-repo PR targeting shared-branch",
                head_ref="child-of-shared",
                base_ref="shared-branch",
                is_cross_repo=False,
                updated_at="2026-11-12T11:00:00Z",
            ),
        ]

        async def branch_runner(args: Sequence[str], _timeout: int) -> str:
            if list(args[:2]) == ["api", "graphql"]:
                return "{}"
            return json.dumps(branch_prs)

        branch_res = await fetch_pr_queue.fetch_pr_queue_async(
            user="rickeylev",
            exclude_drafts=False,
            runner=branch_runner,
            now=now,
        )
        # #300 + #301 stay contiguous in one chain box; fork #303 is not #304's parent.
        self.assertEqual(
            [pr.number for pr in branch_res.prs], [300, 301, 304, 302, 303]
        )
        self.assertEqual([pr.chain_id for pr in branch_res.prs], [300, 300, 0, 0, 0])

        # 3. Chain box sorts by the most recently modified PR within the box:
        p1 = fetch_pr_queue.normalize_pr(
            _make_raw_pr(1, updated_at="2026-11-11T12:00:00Z"),
            repo="bazel-contrib/rules_python",
            viewer="rickeylev",
            max_age_days=30,
            now=now,
        )
        p2 = fetch_pr_queue.normalize_pr(
            _make_raw_pr(2, body="Depends on #1", updated_at="2026-11-10T12:00:00Z"),
            repo="bazel-contrib/rules_python",
            viewer="rickeylev",
            max_age_days=30,
            now=now,
        )
        p3 = fetch_pr_queue.normalize_pr(
            _make_raw_pr(3, body="Depends on #2", updated_at="2026-11-12T10:00:00Z"),
            repo="bazel-contrib/rules_python",
            viewer="rickeylev",
            max_age_days=30,
            now=now,
        )
        p4 = fetch_pr_queue.normalize_pr(
            _make_raw_pr(4, updated_at="2026-11-12T06:00:00Z"),
            repo="bazel-contrib/rules_python",
            viewer="rickeylev",
            max_age_days=30,
            now=now,
        )
        p5 = fetch_pr_queue.normalize_pr(
            _make_raw_pr(5, updated_at="2026-11-12T11:30:00Z"),
            repo="bazel-contrib/rules_python",
            viewer="rickeylev",
            max_age_days=30,
            now=now,
        )
        box_sorted = fetch_pr_queue.sort_prs([p4, p3, p1, p5, p2])
        self.assertEqual([pr.number for pr in box_sorted], [5, 1, 2, 3, 4])
        self.assertEqual([pr.chain_id for pr in box_sorted], [0, 1, 1, 1, 0])

        # 4. Malformed mutual cycle terminates deterministically without dropping PRs:
        c1 = fetch_pr_queue.normalize_pr(
            _make_raw_pr(40, body="Depends on #41", updated_at="2026-11-10T10:00:00Z"),
            repo="bazel-contrib/rules_python",
            viewer="rickeylev",
            max_age_days=30,
            now=now,
        )
        c2 = fetch_pr_queue.normalize_pr(
            _make_raw_pr(41, body="Depends on #40", updated_at="2026-11-12T10:00:00Z"),
            repo="bazel-contrib/rules_python",
            viewer="rickeylev",
            max_age_days=30,
            now=now,
        )
        cycle_sorted = fetch_pr_queue.sort_prs([c1, c2])
        self.assertEqual([pr.number for pr in cycle_sorted], [41, 40])
        self.assertEqual([pr.chain_id for pr in cycle_sorted], [41, 41])

    async def test_pr_list_omits_heavy_fields_and_reads_graphql_check_counts(
        self,
    ) -> None:
        list_fields = set(fetch_pr_queue._PR_LIST_JSON_FIELDS.split(","))
        self.assertNotIn("reviews", list_fields)
        self.assertNotIn("statusCheckRollup", list_fields)
        self.assertIn("statusCheckRollup", fetch_pr_queue.PR_JSON_FIELDS.split(","))

        raw_item = _make_raw_pr(700, title="Lightweight list PR")
        raw_item.pop("statusCheckRollup", None)
        raw_item.pop("reviews", None)
        gql_resp = {
            "data": {
                "repository": {
                    "pullRequests": {
                        "nodes": [
                            {
                                "number": 700,
                                "authorAssociation": "MEMBER",
                                "stack": None,
                                "stackEntry": None,
                                "commits": {
                                    "nodes": [
                                        {
                                            "commit": {
                                                "statusCheckRollup": {
                                                    "contexts": {
                                                        "totalCount": 21,
                                                        "checkRunCountsByState": [
                                                            {
                                                                "state": "SUCCESS",
                                                                "count": 17,
                                                            },
                                                            {
                                                                "state": "SKIPPED",
                                                                "count": 1,
                                                            },
                                                            {
                                                                "state": "IN_PROGRESS",
                                                                "count": 2,
                                                            },
                                                        ],
                                                        "statusContextCountsByState": [
                                                            {
                                                                "state": "SUCCESS",
                                                                "count": 1,
                                                            }
                                                        ],
                                                    }
                                                }
                                            }
                                        }
                                    ]
                                },
                            }
                        ]
                    }
                }
            }
        }
        seen_list_json = ""

        async def fake_runner(args: Sequence[str], _timeout: int) -> str:
            nonlocal seen_list_json
            if list(args[:2]) == ["api", "graphql"]:
                return json.dumps(gql_resp)
            arg_list = list(args)
            json_idx = arg_list.index("--json")
            seen_list_json = arg_list[json_idx + 1]
            return json.dumps([raw_item])

        res = await fetch_pr_queue.fetch_pr_queue_async(
            user="rickeylev",
            runner=fake_runner,
            now=datetime.datetime(2026, 11, 12, 12, 0, 0, tzinfo=datetime.UTC),
        )
        self.assertEqual(seen_list_json, fetch_pr_queue._PR_LIST_JSON_FIELDS)
        self.assertEqual(len(res.prs), 1)
        self.assertEqual(res.prs[0].checks_state, "pending")
        self.assertEqual(res.prs[0].checks_passed, 19)
        self.assertEqual(res.prs[0].checks_failed, 0)
        self.assertEqual(res.prs[0].checks_pending, 2)
        self.assertEqual(res.prs[0].checks_total, 21)


if __name__ == "__main__":
    unittest.main()
