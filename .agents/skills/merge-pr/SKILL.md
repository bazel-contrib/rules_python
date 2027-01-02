---
name: merge-pr
description: Merge a pull request into main, monitoring the merge queue,
  retrying CI flakes, and re-enqueuing if necessary
---

When the user asks to merge a pull request (e.g., "merge PR <number>", "merge
this PR", or monitor its merge):

1. **Check Mergeability & Enqueue for Merge**:
   - First check `gh pr view <pr_number> --repo bazel-contrib/rules_python
     --json isDraft,mergeable,mergeStateStatus,title,body`. `gh pr merge
     --auto` exits `0` even when `mergeable` is `"CONFLICTING"`
     (`mergeStateStatus: "DIRTY"`), which prevents the PR from ever entering
     the merge queue. If conflicting, either merge `upstream/main` and push
     (if authorized) or report the conflict immediately.
   - Verify `title` and `body` still accurately reflect the final diff (no
     stale flags, targets, or architecture from earlier commits), since GitHub
     squash-merges using them. If stale, notify the user and ask for
     confirmation (unless already authorized) before updating metadata per
     `.agents/rules/pr.md` and enqueueing.
   - Run `gh pr merge <pr_number> --repo bazel-contrib/rules_python --auto
     --squash`.
   - **Draft PRs**: If the PR is a draft (`isDraft: true`), mark it ready for
     review first via `gh pr ready <pr_number> --repo
     bazel-contrib/rules_python` (otherwise `gh pr merge` fails with
     `Pull Request is still a draft`). Run `gh pr ready` before pushing final
     commits so external `pull_request` webhooks trigger; if external checks do
     not register on head, run `gh pr close <pr_number> && gh pr reopen
     <pr_number>`.
   - **Force / Admin Merge**: **CRITICAL**: Only pass `--admin` (e.g.,
     `gh pr merge <pr_number> --repo bazel-contrib/rules_python --admin
     --squash`) with explicit user consent ("force merge", "admin merge", or
     "merge immediately" once CI passes and only `REVIEW_REQUIRED` blocks).
     Never pass `--admin` while CI is pending or failing unless told to bypass
     CI.
   - **No `--delete-branch` (`-d`)**: Never pass `-d` or `--delete-branch` to
     `gh pr merge`; it fails when a merge queue is enabled on the repository.
2. **Invoke a Background Shepherd**: Launch a background subagent with the role
   `Merge PR Shepherd` to continuously watch the PR until it merges.
   - Use a lighter model (e.g., Gemini Flash, Claude Haiku, or a low-effort
     mode). The shepherd mostly relays CI events across many turns and does
     not need a frontier model.
   - Launch `CI Failure Analyzer` subagents on a stronger model (e.g.,
     Gemini Pro, Claude Sonnet/Opus, or a high-effort mode); subagents
     otherwise inherit the shepherd's lighter model, which is weaker at
     separating flakes from real failures.
   - If a `monitor_remote_ci.py <pr_number>` background task is currently
     running in the parent conversation, stop it via `manage_task` first so
     `Merge PR Shepherd` can acquire `.monitored_pr_<pr_number>.lock` and
     receive CI failure notifications directly.
3. **Leverage Existing CI Skills**:
   - Have the subagent use the **`monitor-ci-results`** skill to watch for CI
     check failures and generate analysis reports.
   - Have the subagent use the **`retry-ci-job`** skill
     (`retry_ci_jobs.py --pr <pr_number>`) to automatically retry any
     transient network flakes (e.g., HTTP 504 gateway timeouts, downloader
     errors, `setup-bazel` `Unable to find Bazelisk version` errors) and
     unblock manual approval steps.
   - **Blocked Builds (CI Config Approval)**: When the PR changes a file under
     `.bazelci/` or a `.yml` file outside `.github/`, Buildkite blocks the
     build until manually approved. Approve and unblock it immediately via
     `./.agents/skills/retry-ci-job/scripts/retry_ci_jobs.py
     --pr <pr_number> --unblock` (or
     `BUILDKITE_ORGANIZATION_SLUG=<org> bk job unblock <job_id> --no-input`)
     so CI does not sit blocked indefinitely.
   - **Soft-Failing Jobs**: Experimental Buildkite jobs (e.g. `*rolling*`
     Bazel) are non-blocking soft failures; do not treat them as merge blockers.
<!-- LINT.IfChange(ci_event_titles) -->
   - On startup and whenever the monitor reports `CI Merge Queue`, check for
     an active merge queue branch via `gh api repos/:owner/:repo/branches
     --jq` with
     `'.[].name | select(test("gh-readonly-queue/.*/pr-<pr_number>-"))'` and
     monitor commit statuses and Buildkite builds on that branch. The startup
     check prevents stalls when a PR is already queued before the first poll
     (`CI Merge Queue` fires only on transitions).
   - **Blocked Merge Queue Builds**: If the PR changes a file under
     `.bazelci/` or a `.yml` file outside `.github/`, the merge queue build
     is blocked again, even with the `presubmit-auto-run` label, and
     `monitor_remote_ci.py` doesn't watch it. Take `<org>/<pipeline>` from
     the build URL of each Buildkite check of the PR
     (`https://buildkite.com/<org>/<pipeline>/builds/<n>` in `gh pr checks
     <pr_number> --json name,link`). Find the queue build with
     `BUILDKITE_ORGANIZATION_SLUG=<org> bk build list --pipeline
     <org>/<pipeline> --branch <queue_branch> --json | jq '.[] | {number,
     state, blocked}'`, then unblock it with
     `./.agents/skills/retry-ci-job/scripts/retry_ci_jobs.py
     --buildkite-build <org>/<pipeline>/<build_number> --unblock`.
     `--pr <pr_number>` resolves to the PR's build, not the queue build. If
     `bk` has no token for `<org>`, find the queue build URL from the queue
     branch's commit statuses (`gh api
     repos/bazel-contrib/rules_python/commits/<queue_branch>/statuses`) and
     unblock it in the Buildkite web UI.
4. **Queue Shepherding**: The monitor reports passing runs (`CI Checks
   Passed`, once per commit) and merge-queue transitions (`CI Merge Queue`).
   Act on these events instead of polling with `schedule` timers. Check PR
   status once on startup (if the PR may already be green or queued) and on
   each event:
   `gh pr view <pr_number> --repo bazel-contrib/rules_python --json
   state,autoMergeRequest,mergeStateStatus,mergeable`. While `state` is
   `"OPEN"`, if `autoMergeRequest` is `null` and no
   `gh-readonly-queue/.*/pr-<pr_number>-` branch exists, re-enqueue with
   `gh pr merge <pr_number> --repo bazel-contrib/rules_python --auto --squash`
   once checks pass. If the PR leaves the merge queue without merging, launch
   a `CI Failure Analyzer` subagent on a stronger model to diagnose the queue
   build failure before re-enqueuing; the monitor does not watch merge queue
   builds.
5. **Completion Notification**: Once the monitor reports `CI PR Merged`, send a
   high-priority message back to the parent conversation.
<!-- One-way target of monitor_remote_ci.py:ci_event_titles so prose edits
     here do not require modifying Python event title constants. -->
<!-- LINT.ThenChange() -->

### In Claude Code

Claude Code has no `manage_task` or parent-messaging tool. Instead:

1. Stop any active `Monitor` watch for the PR before starting the shepherd so
   it can acquire `.monitored_pr_<pr_number>.lock`.
2. Launch `Merge PR Shepherd` with the `Agent` tool (in place of
   `invoke_subagent`).
3. Return the final merged status directly in the shepherd subagent's result
   instead of sending a separate parent-conversation message.
