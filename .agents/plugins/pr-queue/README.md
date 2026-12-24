# PR Queue Plugin

Plugin UI (accessible from the left sidebar or the auxiliary side pane via
`sidecar://pr-queue/pr_queue/`) showing pending GitHub pull requests with
buttons to launch manual code reviews in isolated Git worktrees.

## Behavior

- Displays open GitHub PRs filtered by review status, author, draft state, age,
  or custom search query using the `gh` CLI, along with the server PID/uptime
  and active sort order (`status` priority, then most recently updated).
- Groups dependent PR chains into visual boxes ordered from parent to child
  (using GitHub PR stack metadata, base/head branch chains, and dependency
  references in PR descriptions), sorting each box by the most recently modified
  PR within it.
- Fetches on demand without automatic reviews or background polling. Transient
  queue fetch timeouts and network errors retry with jittered exponential
  backoff, surfacing live retry attempt status in the panel while refreshing.
- Clicking `Restart` in the header terminates the server cleanly so the IDE
  supervisor restarts it; click `Refresh` once it is back.
- Looking up a number shows live PR details (or detects asynchronously if a
  missing number is an issue), matching review chats, and launch actions.
- Clicking a PR review button creates or updates a dedicated Git worktree at the
  PR head commit and starts a new conversation running
  `.agents/skills/review-code/SKILL.md`. Optional unchecked-by-default
  checkboxes next to the button enable auto-fix mode (fixing and pushing found
  issues) and approve-and-merge mode (approving the PR and running
  `.agents/skills/merge-pr/SKILL.md` once no open issues remain), and an
  optional text box below the button appends custom review instructions to the
  launched prompt.

## Requirements

- Python 3.13 or higher on `PATH`.
- Authenticated `gh` CLI (`gh auth status`) with access to the target repo.
- A local Git clone of the target repo containing an `upstream` (or `origin`)
  remote so review worktrees can be created from `refs/pull/<N>/head`.
- Global registration in `~/.gemini/config/plugins/pr-queue` (for example via a
  symlink to this directory) so the agent IDE starts `pr-queue/pr_queue`.

## Files

- `plugin.json`: Plugin manifest.
- `rules/AGENTS.md`: Rule surfacing `[📋 PR Queue](sidecar://pr-queue/pr_queue/)`
  when `/pr-queue` is requested.
- `skills/pr-queue/SKILL.md`: `/pr-queue` skill instructions.
- `sidecars/pr_queue/BUILD.bazel`: Bazel library and test targets for the
  sidecar.
- `sidecars/pr_queue/sidecar.json`: Sidecar registration and UI view config.
- `sidecars/pr_queue/fetch_pr_queue.py`: `gh`-based PR queue fetcher and
  filter CLI.
- `sidecars/pr_queue/state_store.py`: Validated config and JSON state storage.
- `sidecars/pr_queue/git_worktree.py`: Git repo detection and PR worktree setup.
- `sidecars/pr_queue/ls_client.py`: Loopback Language Server RPC client.
- `sidecars/pr_queue/server.py`: HTTP backend serving the UI, cached PR queue,
  PR/issue and review chat lookup, and worktree/chat launcher.
- `sidecars/pr_queue/index.html`: Adaptive dark/light side panel frontend.
- `sidecars/pr_queue/fetch_pr_queue_test.py`: Unit tests for `fetch_pr_queue`.
- `sidecars/pr_queue/server_test.py`: Unit tests for `server`, `state_store`,
  `git_worktree`, and `ls_client`.
