---
name: monitor-ci-results
description: Monitor remote CI results for a PR and autonomously launch
  subagents to analyze CI failures
---

When the user requests to monitor remote CI results or watch a pull request,
or when monitoring CI after PR updates:

> **Note**: `monitor_remote_ci.py` is a single long-running continuous task.
> It continuously watches all current and future CI runs for the PR. Do NOT
> launch duplicate monitoring jobs for the same PR.

1. **Check Existing Process**: Check if a monitor script is already running for
   **this specific PR** using
   `pgrep -af "[m]onitor_remote_ci.py <pr_number>"`. Do NOT use a generic grep
   without `<pr_number>`, as other active agent conversations may be monitoring
   different PRs concurrently. If one is already running for this PR, do not
   start another instance. Run `pgrep` as a standalone command—do NOT chain it
   with `|| ... monitor_remote_ci.py <pr_number>` in a single shell invocation,
   as `pgrep -af` will match the parent `bash -c` command string and exit `0`.
2. **Launch Monitoring Script**: If no monitor process is active for
   `<pr_number>`, launch the script via `run_command` with `IsDaemon: true` and
   `WaitMsBeforeAsync: 500` (do NOT append a trailing `&`, which causes the
   shell to exit immediately and kills the background process):
```bash
./.agents/skills/monitor-ci-results/scripts/monitor_remote_ci.py \
  <pr_number> "<your_conversation_id>"
```

### ✨ Autonomous Subagent Orchestration
1. **Background Polling**: `monitor_remote_ci.py` polls GitHub PR checks,
   Buildkite builds, and PR merge state across commits and re-runs. It
   notifies you on:
   - Failures (`CI Job Failed`, `CI Check Failed`) and blocked steps (`CI Job
     Blocked`, `CI Check Blocked`).
   - Passing runs (`CI Checks Passed`), once per head commit after two
     consecutive passing polls (persisted in the state file).
   - Merge-queue transitions (`CI Merge Queue`), when the PR enters or leaves
     the queue after the first poll.
   - Merges (`CI PR Merged`, then exits) and `CI Monitor` lifecycle events.

   Wait for these events instead of polling with `schedule` timers; each timer
   wake-up wastes model requests. Because `CI Merge Queue` reports transitions
   only and `CI Checks Passed` fires once per commit, check PR state once on
   startup if the PR may already be green or queued.
2. **Blocked Jobs (`.bazelci/presubmit.yml` Approval)**: When a Buildkite build
   is blocked on a manual approval step (e.g., when `.bazelci/presubmit.yml` is
   modified), `monitor_remote_ci.py` automatically approves and unblocks it via
   `bk job unblock <job_id> --no-input` (setting
   `BUILDKITE_ORGANIZATION_SLUG=<org>` from the build URL) so CI does not sit
   blocked. If automatic unblocking fails, it notifies the conversation via
   `agentapi send-message`; unblock Buildkite jobs using the `retry-ci-job`
   skill (`retry_ci_jobs.py --pr <pr_number> --unblock`).
3. **Failure Reporting**: When any GitHub check or Buildkite job completes
   with errors, `monitor_remote_ci.py` dispatches a high-priority notification
   message reporting the failed check back to your conversation.
   - Soft failures (e.g. `*rolling*` Bazel) don't block merging, but the
     monitor counts them as passed. Before reporting that everything
     passed, list them with `BUILDKITE_ORGANIZATION_SLUG=<org> bk build view
     <build_number> --pipeline <org>/<pipeline> --json | jq '.jobs[] |
     select(.soft_failed) | {id, name}'`, taking `<org>/<pipeline>` from the
     build URL
     (`https://buildkite.com/<org>/<pipeline>/builds/<build_number>`), and
     compare their failing tests with the latest `main` build's. If `bk` has
     no token for `<org>`, inspect soft-failed jobs in the Buildkite web UI.
   - If `blocks-do-not-merge` fails while the PR intentionally carries the
     `"do not merge"` label, treat it as an expected merge gate rather than a
     code failure.
4. **Subagent Analysis**: Upon receiving a failure notification message from
   the monitoring script, immediately launch a separate subagent using the
   `invoke_subagent` tool with the role "CI Failure Analyzer" to run the
   `analyze-ci-failure` skill on the reported failure (instructing the
   subagent to pass its own subagent conversation ID to
   `analyze_ci_failure.py` so only its completion message wakes the parent).
   When many Buildkite jobs fail together, inspect 1–3 representative jobs
   instead of spawning an analyzer per job.
5. **Autonomous Flake Retry**: If the CI Failure Analyzer subagent confirms
   that the failure is a transient infrastructure or network flake (e.g. disk
   I/O error, 504 gateway, sandbox initialization failure, or `setup-bazel`
   failing with `Unable to find Bazelisk version`), **immediately and
   autonomously** launch a separate subagent using `invoke_subagent` with the
   role "CI Job Retrier" and the prompt template in
   `.agents/skills/monitor-ci-results/retry-job-prompt.md`, passing
   `--buildkite-build <org>/<pipeline>/<n> --rebuild` (from the build URL)
   for mass Buildkite failures, `--url "<job_url>"` (e.g.,
   `https://buildkite.com/<org>/<pipeline>/builds/<n>#<uuid>`) for isolated
   Buildkite failures, `--github-job-id <id>` for isolated GitHub Actions
   failures, or `--pr <pr_number>` as `{retry_target}`. Do not execute the
   script directly; use the subagent and skill orchestration instead. During
   sustained `504` outages, verify HTTP `GET` liveness with `schedule` timer
   backoff before retrying. Continue monitoring without pausing to ask the
   user.

### In Claude Code

Claude Code has no `agentapi`. Omit the conversation ID so the script prints
each notification as one stdout line starting with `=== CI `.

1. Run the script with the Monitor tool, keeping only notification lines:
   ```bash
   ./.agents/skills/monitor-ci-results/scripts/monitor_remote_ci.py \
     <pr_number> | grep --line-buffered '^=== CI '
   ```
2. Set `timeout_ms` to the maximum and re-arm the monitor when it expires.
   The state file in `scratch/` suppresses duplicate failure, blocked-step,
   and passing-run notifications.
3. Dispatch each notification by its `=== <title> ===` prefix (using the
   `Agent` tool in place of `invoke_subagent`):
<!-- LINT.IfChange(ci_event_titles) -->
   - `CI Job Failed` / `CI Check Failed`: launch an `Agent` subagent to run
     `analyze-ci-failure`, and launch an `Agent` subagent for Step 5 flake
     retries when the analyzer confirms a flake.
   - `CI Job Blocked`: unblock via `retry-ci-job` (or the Buildkite web UI
     when `bk` has no token for or cannot access the org).
   - `CI Check Blocked`: ask the user for confirmation via the harness
     question tool.
   - `CI Monitor`: handle status directly (stop if another monitor holds the
     lock, re-arm if iterations completed, or recover on fatal error).
   - `CI Checks Passed`: all head-commit checks passed (once per commit).
     Review soft failures (Failure Reporting above) before reporting success.
   - `CI Merge Queue`: PR entered or left the merge queue after poll 1. Follow
     the `merge-pr` skill.
   - `CI PR Merged`: PR merged and the monitor exited.
<!-- One-way target of monitor_remote_ci.py:ci_event_titles so prose edits
     here do not require modifying Python event title constants. -->
<!-- LINT.ThenChange() -->
