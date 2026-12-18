# GitHub PR Review Actions

Reference for GitHub PR interactions during `/review-code`, including:

- Automatic PR description wrapping during synthesis
- Post-review user prompts
- Direct fixes, pushes, and thread resolution
- Approving, merging, and posting comments

## Wrapping PR Descriptions (During Synthesis)

When reviewing an existing GitHub PR whose description has incorrect line
wrapping against `.agents/rules/pr.md` (body prose over 72 columns, excluding
long URLs, Markdown links, fenced code blocks, and Markdown tables):

- As an explicit exception to the `ask_question` gate for candidate comments on
  another user's PR, run `.agents/skills/review-code/scripts/wrap_pr_body.py`
  with `--repo=bazel-contrib/rules_python -- "<pr>"` directly during synthesis.
  Do not pull raw PR descriptions into LLM context to re-wrap manually or
  propose a long formatting comment; the script re-fetches via `gh pr view`,
  strips control characters, wraps prose deterministically, verifies
  non-whitespace token equivalence, and applies `gh pr edit`.
- Only after `wrap_pr_body.py` exits `0` with `status=updated`:
  - If modifying another contributor's PR, write a brief notice saying PR
    description prose was wrapped to 72 columns (ending with
    `*This is an agent-generated comment unreviewed by the user.*`) to
    `<artifact_dir>/scratch/pr-wrap-notice.md` and post via
    `gh pr comment --repo=bazel-contrib/rules_python` with
    `--body-file="<artifact_dir>/scratch/pr-wrap-notice.md" -- "<pr>"`.
  - On the user's own PR, omit the notice comment.
  - Record the fix under `## Resolved Issues` in `code-review-results.md`.
- If `wrap_pr_body.py` exits `0` with `status=unchanged` (for example, when the
  PR was wrapped in the interim or no prose lines exceed 72 columns), omit the
  notice comment and drop the finding (or move it to `## Resolved Issues` if
  previously recorded).
- If `wrap_pr_body.py` fails (e.g., `gh pr edit` lacks permissions), keep the
  finding under `## Open Issues` in `code-review-results.md` requesting
  72-column prose wrapping.

## Post-Review Prompts & Actions

- If reviewing a PR belonging to another user and at least one open issue
  remains in `## Open Issues` after the Anti-Noise Gate (see
  `.agents/skills/review-code/references/artifact-and-synthesis.md`), prompt the
  user via `ask_question` (including a clickable
  `[code-review-results.md](file:///...)` link in the `question` prompt text).
  Include a targeted single-select question for each open `[HUMAN-SIGN-OFF]`
  item or PR title/description discrepancy, plus a multi-select
  (`is_multi_select: true`) action question with the following options:
  1. Post non-draft comments
  2. Post draft comments
  3. Also fix trivial issues and push to PR
  4. Review feedback further
  5. Also approve PR
  6. Also merge PR
  7. Also fix all issues
  8. Also push fixes to PR
  9. Also resolve completed review threads
  - Omit options 1–2 when no `Post comment` issues remain.
  - Omit option 3 when no `Fix directly and push to PR` issues remain.
  - Omit option 7 when no local fixes remain to implement.
  - Omit option 8 when no local fixes remain to push.
  - Omit option 9 when no unresolved completed review threads exist on the PR.
- When `Also fix trivial issues and push to PR` is selected:
  - Implement all `Fix directly and push to PR` issues locally.
  - Verify with `pre-commit` hooks (see `.agents/rules/testing.md`) and
    relevant `bazel test --config=fast-tests` targets.
  - Commit the fixes without amending existing PR commits.
  - Validate `<remote>` and `<branch>` fail-closed (rejecting `..`, leading
    `-`, `:`, control characters, and shell metacharacters) and push via
    `git push -- <remote> "HEAD:refs/heads/<branch>"`.
  - Post a single PR comment summarizing the trivial issues fixed instead of
    posting individual inline review comments for them.
- When fixing and pushing open issues that already had non-draft review comments
  posted, reply to each fixed review thread with the commit SHA (and disclosure
  line) without resolving the thread unless explicitly instructed.
- When resolving completed review threads is selected:
  - Re-fetch unresolved threads on the target PR after `ask_question` returns
    and skip any thread with new replies or unverified fixes.
  - Validate each thread ID fail-closed against the target PR (rejecting
    whitespace, quotes, control characters, and leading `-` or `@`) and pass
    IDs via `gh api graphql --raw-field` (`-f`) variables rather than string
    interpolation or `--field` (`-F`).
  - Call `resolveReviewThread` for each verified thread, batching at most 4
    mutations per request to avoid GitHub `502 Bad Gateway` timeouts (see
    `.agents/rules/pr.md`).
- If reviewing or re-reviewing a PR belonging to another user and the verdict is
  `PASS` (0 open issues and 0 net-new candidate comments) while the PR is not
  yet approved by the user, prompt the user via `ask_question` (including a
  clickable `[code-review-results.md](file:///...)` link in the `question`
  prompt text) to choose whether to:
  1. Approve PR
  2. Approve and merge PR
  3. Do nothing
  4. Re-review
  - When unresolved completed review threads remain on the PR, also offer an
    opt-in choice to resolve them (handled by the `resolveReviewThread` rules
    above).
- When `Also merge PR` or `Approve and merge PR` is selected:
  - Finish any selected local fixes, pushes, confirmed PR title or description
    updates, and `resolveReviewThread` calls first.
  - Re-fetch `headRefOid`, `comments`, `reviews`, and `reviewDecision` via
    `gh pr view`; stop if unexpected commits or new unresolved findings appear.
  - Approve the PR if not already approved by the user.
  - Follow `.agents/skills/merge-pr/SKILL.md` without passing `--admin` or
    `--delete-branch` and without auto-unblocking Buildkite builds blocked for
    `.bazelci/` or non-`.github/` `.yml` changes.

## Posting Review Comments

- Immediately before posting comments (after `ask_question` returns), re-fetch
  the latest PR description, commits, and review comments (`gh pr view`), move
  any issues addressed in the interim to `## Resolved Issues` in
  `code-review-results.md`, and drop their candidate comments.
- When posting review comments to a PR, phrase them mechanically in the user's
  voice from `Problem`, `Proposed Fix`, and (when multiple locations are
  affected) `Where` without storing the verbatim comment in
  `code-review-results.md`:

  ```markdown
  <brief/concise description of issue>

  Suggested fix: <fix, under 10 lines / 50 words>

  Where: <other locations where this is applicable, if more than just the
  commented location>
  ```

  Include `Where:` only when more than just the commented location is affected
  (omit `Where:` for single-location issues). Append an italicized disclosure
  line at the end of every posted comment or reply:
  `*This is an agent-generated comment reviewed and approved by the user.*` if
  the user reviewed and approved posting the comment, or
  `*This is an agent-generated comment unreviewed by the user.*` if posted
  without user review.
