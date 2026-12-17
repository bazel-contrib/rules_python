---
name: review-code
description: High-level code review audit of local changes when preparing to
  send a PR for review
trigger: model_decision
---

When preparing to send a Pull Request for review, invoke **separate, concurrent
sub-agents** (`invoke_subagent`), where each sub-agent focuses exclusively on
its assigned checklist category.

**CRITICAL**: Do NOT use a single sub-agent to validate multiple or all
dimensions at once. Each sub-agent must be launched with its own distinct prompt
file from `.agents/skills/review-code/`:

### Audit Checklist & Sub-Agent Prompts

1. **Starlark / Bazel Sub-Agent** (`Role: "Starlark Code Auditor"`):
   - Prompt file:
     `.agents/skills/review-code/review-starlark-prompt.md`
   - Run when: `git diff` touches `*.bzl`, `BUILD`, `*.bazel`, `.bazelrc`, or
     Starlark/Bazel rules.
   - Focus: Audits Starlark / Bazel changes (`*.bzl`, `BUILD`, `*.bazel` files)
     in `git diff` against `.agents/rules/bzl.md` and Starlark rules in
     `AGENTS.md`.

2. **Python Code Sub-Agent** (`Role: "Python Code Auditor"`):
   - Prompt file:
     `.agents/skills/review-code/review-python-prompt.md`
   - Run when: `git diff` touches `*.py` files or inline Python in scripts or
     workflows.
   - Focus: Audits Python source, test, and inline script changes in `git diff`
     against `.agents/rules/python.md` and Python and pytest conventions in
     `AGENTS.md`.

3. **Documentation Sub-Agent** (`Role: "Documentation Auditor"`):
   - Prompt file:
     `.agents/skills/review-code/review-docs-prompt.md`
   - Run when: `git diff` touches `*.md` files, `docs/**`, or public `.bzl`
     APIs.
   - Focus: Audits documentation (`.md`) changes and docs build targets against
     `.agents/rules/docs.md` and `AGENTS.md`.

4. **Contribution Guidelines Sub-Agent** (`Role: "Contributing Auditor"`):
   - Prompt file:
     `.agents/skills/review-code/review-contributing-prompt.md`
   - Run when: Always (cross-cutting).
   - Focus: Audits changes, requirements updates, and version directives against
     `CONTRIBUTING.md`.

5. **Project Conventions Sub-Agent** (`Role: "Project Conventions Auditor"`):
   - Prompt file:
     `.agents/skills/review-code/review-agents-prompt.md`
   - Run when: Always (cross-cutting).
   - Focus: Audits overall workspace compliance against `AGENTS.md`.

6. **Pull Request Standards Sub-Agent** (`Role: "PR Standards Auditor"`):
   - Prompt file:
     `.agents/skills/review-code/review-pr-standards-prompt.md`
   - Run when: Always (cross-cutting).
   - Focus: Audits PR titles and descriptions (plus pre-PR commit messages,
     ignoring commit history once a PR exists) against Conventional Commits
     formatting, PR update rules in `CONTRIBUTING.md`, and open questions or
     "TODO / Things we could do" items in the PR description (ensuring the
     `"do not merge"` label is applied when open questions exist).

7. **GitHub Workflows Sub-Agent** (`Role: "GitHub Workflows Auditor"`):
   - Prompt file:
     `.agents/skills/review-code/review-workflows-prompt.md`
   - Run when: `git diff` touches `.github/**` or `tests/workflows/**`.
   - Focus: Audits workflow files (`.github/**`) and workflow tests against
     `.agents/rules/github_actions_workflows.md` (e.g. `chmod +x` executable
     permissions, shebangs, action and tool versions,
     `./.github/actions/setup-bazel` wrapper usage, fallback jobs, and shell,
     script, CLI flag, `$GITHUB_OUTPUT`, or workflow-command injection
     vulnerabilities).

8. **`rules_python` Usage Sub-Agent** (`Role: "rules_python Usage Auditor"`):
   - Prompt file:
     `.agents/skills/review-code/review-rules-python-prompt.md`
   - Run when: Always (cross-cutting).
   - Focus: Audits changes against `.agents/rules/rules_python.md` (e.g.,
     `pip.dep()` declarations in `MODULE.bazel` and minimum Bazel version
     bounds).

9. **News Entry Sub-Agent** (`Role: "News Entry Auditor"`):
   - Prompt file:
     `.agents/skills/review-code/review-news-prompt.md`
   - Run when: Always (cross-cutting).
   - Focus: Audits `news/` entries and user-visible changes in `git diff`
     against `.agents/rules/news.md` and
     `.agents/skills/create-news/SKILL.md`.

10. Code Style & Architecture Sub-Agent
    (`Role: "Code Style & Architecture Auditor"`):
    - Prompt file:
      `.agents/skills/review-code/review-code-style-prompt.md`
    - Run when: `git diff` touches any listed code or config file.
    - Focus: Audits cross-language code style across code and config files
      (`*.py`, `*.rs`, `*.sh`, `*.cc`, `*.h`, `*.go`, `*.bzl`, `BUILD`,
      `*.bazel`, `*.html`, `*.js`, `*.ts`, `*.css`, `*.yaml`, `*.yml`) against
      `.agents/rules/code-style.md` and `.agents/rules/web-ui.md`: file
      definition order, guard clauses, fail-closed `else`, single input form,
      no unrequested knobs/aliases, no speculative validation or defensive
      `None` checks, no nested comprehensions, naming precision,
      simplification, `keep-sorted` markers, `LINT.IfChange` /
      `LINT.ThenChange` directives, porting parity, and CLI safety annotations.

11. Shell Script Sub-Agent (`Role: "Shell Script Auditor"`):
    - Prompt file:
      `.agents/skills/review-code/review-shell-prompt.md`
    - Run when: `git diff` touches `*.sh`, git hooks, or inline shell scripts
      (such as in workflows).
    - Focus: Audits `*.sh`, git hooks, and inline shell scripts against
      `.agents/rules/shell.md` and `.agents/rules/code-style.md` (long flags
      and commented short flags, direct shebang invocation, GNU `getopt --name`,
      `(set -x; ...)`, `Modifies:` doc sections, no blind `|| true`, and no `$?`
      checks under `set -e`).

12. Justification & Exception Sub-Agent
    (`Role: "Justification & Exception Auditor"`):
    - Prompt file:
      `.agents/skills/review-code/review-justification-auditor-prompt.md`
    - Run when: Always (cross-cutting).
    - Focus: Evaluates all stated or missing justifications for rule exceptions
      (such as `sys.path`/`ImportError` probing, lint/type/buildifier
      suppressions, custom timeouts/retries, or review replies claiming a rule
      does not apply), rejecting missing, circular, or inaccurate excuses as
      `SHOULD-FIX` and flagging plausible technical constraints as
      `HUMAN-SIGN-OFF`.

13. Rust Sub-Agent (`Role: "Rust Code Auditor"`):
    - Prompt file:
      `.agents/skills/review-code/review-rust-prompt.md`
    - Run when: `git diff` touches `*.rs`, `crates/**`, `Cargo.*`, or
      `rust_crates` entries in `MODULE.bazel`.
    - Focus: Audits Rust code (`*.rs`, `crates/**`) and crate dependencies in
      `MODULE.bazel` / `Cargo.*` against `.agents/rules/rust.md` (standard
      ecosystem crates over custom subsystems such as regex or ZIP handling,
      crate legitimacy and latest `crates.io` versions, feature pruning and
      `zlib-rs` DEFLATE selection, idiomatic `str::lines()`/`create_dir_all`,
      `# Errors` rustdocs, library crate structure, and `rustfmt`).

14. Comment Readability Sub-Agent (`Role: "Comment Readability Editor"`):
    - Prompt file:
      `.agents/skills/review-code/review-comment-readability-prompt.md`
    - Focus: Polishes `Problem`, `Proposed Fix`, optional `Where`, and
      `Draft Reply` text for rendered readability:
      - Enforce the `Proposed Fix` budget: a high-level, direct first sentence
        under 20 words stating the suggested fix, plus up to 50 additional
        words for more information on the fix (`Where` is not subject to this
        limit).
      - Cut dense "wall of text" paragraphs down to 1–2 short, direct
        sentences.
      - Omit verbatim code snippets when a concise prose instruction suffices.
      - Remove excessive inline backticks across identifier lists (such as
        `UPPER_SNAKE_CASE` constants) and strip outer backtick wrappers.

### Action Instructions
- Immediately create a user-facing review artifact named
  `code-review-results.md` in the conversation artifact directory so progress
  is visible right away.
- Have sub-agents run `git diff $(git merge-base HEAD upstream/main)` to audit
  committed and uncommitted branch changes without newer `upstream/main`
  commits.
- Launch every applicable domain sub-agent concurrently using
  `invoke_subagent`, matching each checklist entry's `Run when` scope against
  `git diff $(git merge-base HEAD upstream/main)`. Skip entries whose scope
  does not match and list them as `no matching files changed` under
  `Passing Domains`.
- Pass candidate findings from the domain sub-agents through the
  `Comment Readability Sub-Agent` (`Role: "Comment Readability Editor"`, prompt
  `.agents/skills/review-code/review-comment-readability-prompt.md`) to
  eliminate jarring backtick-switching across identifier lists and polish prose
  readability as results stream into `code-review-results.md`.
- Update `code-review-results.md` as sub-agent responses come in, applying the
  Synthesis & Anti-Noise Gate (below), including a clickable link to the PR (or
  branch name for local unpushed changes) and a brief 2-sentence overview of
  what the PR does, and omitting all passing-check prose. Do not use bold for
  the introduction or lead-in of a bulleted list or bullet item; use **bold**
  for any questions the user needs to answer. Structure
  `code-review-results.md` as follows:

  ````markdown
  # Code Review: [<PR #N: Title>](<PR_URL>)

  <Brief 2-sentence overview of what the PR does and why.>

  Verdict: `<PASS | NEEDS_FIXES | NEEDS_HUMAN_SIGN_OFF>` (<N> open, <H>
  needing human sign-off, <M> resolved)

  ## Open Issues

  ### <ID>. [<SEVERITY>] <Short title> — [<file>:<line>](file:///...)
  * Action: <Post comment | Fix directly and push to PR |
    Wait for author (already requested) | Human sign-off required>
  * Problem: <1-2 sentences stating what is wrong and why.>
  * Proposed Fix: <First sentence under 20 words, high-level, direct, and to the
    point, stating the suggested fix. Up to 50 additional words for more
    information on the fix.>
  * Where: <Other locations where this applies, included only when more than
    just the primary location is affected; not subject to the 50-word limit.>
  * Author Response: <If the author replied to this comment thread, quote or
    summarize their response here, bolding any question to answer.>
  * Draft Reply: <proposed reply in user's voice, if applicable>

  ## Resolved Issues

  * ~~<ID>. [<SEVERITY>] <Short title> ([<file>:<line>](file:///...))~~ —
    Resolved: <How it was fixed or resolved (e.g., fixed in commit N,
    updated in working copy, or dismissed per reviewer).>

  ## Passing Domains
  <Comma-separated list of audited domains with 0 issues, plus skipped domains
  noted as `no matching files changed`>
  ````
- Omit verbatim code snippets from `Proposed Fix` when a concise prose
  instruction suffices:
  - Formatting and line wrapping: state what formatting rule to apply (e.g.,
    wrap lines and `doc` strings to 80 columns) instead of pasting re-wrapped
    code.
  - Per-field `struct(...)` comments: state to document each field with a
    comment instead of pasting a commented `struct(...)` block.
  - Compound boolean or inline ternary expressions: describe how to split them
    into explicit `if` statements instead of pasting a replacement block.
- When push access to the PR branch is available (`maintainerCanModify` is true
  or the branch is in `rules_python`), set `Action: Fix directly and push to PR`
  on mechanical, behavior-preserving findings rather than leaving nit review
  comments for the author:
  - Formatting and 80-column line wrapping (`*.bzl`, `doc` strings, `.md`).
  - Trailing backslashes (`\`) on opening triple-quotes (`"""`) in multi-line
    docstrings.
  - `{ref}` roles when linking to narrative docs from `.bzl` docstrings.
  - Per-field comments on returned `struct(...)` definitions.
  - Splitting compound boolean guards and inline `or`/ternary expressions into
    explicit `if` statements.
  - `Args:` and `Returns:` sections on Starlark helper function docstrings.
  - Defining module-level constants (including test constants) before
    functions.
  - Short-circuiting immediately after injectable `_fail(...)` calls (using
    bare `return`, `return False`, or `return None` to match the function's
    return convention) and guarding error returns in callers.
- Whenever an open issue in `code-review-results.md` is resolved (via local
  edit, a new commit, or reviewer decision), move it from `## Open Issues` to
  `## Resolved Issues` (never delete it) and record how it was resolved.
- If the PR author posts a question or reply requiring reviewer input on a
  comment thread, record their response (`* Author Response: ...`) and a
  proposed `* Draft Reply` under the corresponding issue in
  `code-review-results.md`, then prompt the user via `ask_question` (including a
  clickable `[code-review-results.md](file:///...#L<start>-L<end>)` link in the
  `question` prompt text).
- Never auto-resolve a rule exception solely because the author added a
  justification comment or reply. Whenever a justification is present or added,
  use the `Justification & Exception Auditor` to evaluate it, rejecting weak or
  inaccurate justifications as `SHOULD-FIX` and keeping plausible justifications
  open as `[HUMAN-SIGN-OFF]` (with `Action: Human sign-off required`) until the
  user explicitly signs off.
- When reviewing an existing GitHub PR whose description has incorrect line
  wrapping against `.agents/rules/pr.md` (body prose over 72 columns,
  excluding long URLs, Markdown links, fenced code blocks, and Markdown
  tables):
  - As an explicit exception to the `ask_question` gate for candidate comments
    on another user's PR, run
    `.agents/skills/review-code/scripts/wrap_pr_body.py` with
    `--repo=bazel-contrib/rules_python -- "<pr>"` directly during synthesis.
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
  - If `wrap_pr_body.py` exits `0` with `status=unchanged` (for example, when
    the PR was wrapped in the interim or no prose lines exceed 72 columns),
    omit the notice comment and drop the finding (or move it to
    `## Resolved Issues` if previously recorded).
  - If `wrap_pr_body.py` fails (e.g., `gh pr edit` lacks permissions), keep
    the finding under `## Open Issues` in `code-review-results.md` requesting
    72-column prose wrapping.
- Once all sub-agents finish, finalize `code-review-results.md` and provide a
  concise summary with the overall verdict and a clickable markdown link to
  `code-review-results.md` in the response.
- If reviewing a PR belonging to another user and at least one open issue
  remains in `## Open Issues` after the Anti-Noise Gate, prompt the user via
  `ask_question` (including a clickable `[code-review-results.md](file:///...)`
  link in the `question` prompt text). Include a targeted single-select
  question for each open `[HUMAN-SIGN-OFF]` item or PR title/description
  discrepancy, plus a multi-select (`is_multi_select: true`) action question
  with the following options:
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

### Synthesis & Anti-Noise Gate (Guardrails)

When aggregating sub-agent findings into `code-review-results.md` and before
posting comments, filter out noise:

1. Starlark is not Python: Do not leak Python complaints into Starlark (`.bzl`,
   `BUILD`, `*.bazel`). Starlark has no `is` operator (`== None` is correct),
   freezes default arguments (mutable defaults are safe), accepts `# @unused` or
   `# buildifier: disable=...` suppressions, and prefers explicit `len()`
   checks. Do not suggest Python stdlib functions.
2. Third-Party, Vendored, & Generated Code: Never nitpick style or structure in
   third-party imported, vendored, lockfile, or generated files (such as
   `*requirements*.txt`, `gazelle_python_manifest.yaml`, or patches). Only flag
   build breakages or license issues.
3. Formatter-Handled Output: Never ask to revert a formatter's output (such as
   `buildifier`, `ruff`, or `rustfmt` quote/comma/order changes, trailing
   newlines, or markdown hard-break backslashes).
4. `TODO` Syntax: Do not complain about `TODO(...)` formatting or demand a
   username or issue number. Drop `TODO` syntax nits entirely.
5. Rule Over-Application:
   - Only flag a redundant comment when it literally restates the code. Never
     remove a "why" rationale or Arrange/Act/Assert test headers.
   - Naming nits must be objective (redundant qualifier, misleading term, or
     cryptic abbreviation), not subjective taste.
   - Do not require docstrings on wrapper macros where the signature is
     forwarded via `**kwargs`, or enforce explicit types when duck-typing is the
     established pattern.
6. Verify Before Claiming: A finding that asserts a behavior must quote the
   exact line(s). If uncertain about external tool or API semantics, phrase it
   as a `QUESTION` ("Does X do Y here?") rather than a factual assertion.
7. No Persona Flourishes in Posted Comments: Review comments posted to GitHub
   must contain only technical review content and the trailing italicized
   agent-generated disclosure line. Never include conversational chat persona
   flourishes (song lyrics, jokes, sassy remarks) in posted review comments.
8. Follow-Up Etiquette: Do not block on explicit "postponed to a follow-up"
   notes or minor out-of-scope follow-ups.
9. No Speculative Defensive Checks: Do not invent hypothetical edge cases (such
   as "if list is empty, indexing raises"). Assume callers provide valid domain
   inputs unless there is concrete evidence otherwise.
10. Specific Test Requests: Do not demand tests vaguely ("please add tests");
    always specify the exact behavior, edge case, or branch that needs testing.
11. Consolidation (>= 15 Findings): If sub-agents produce 15 or more findings
    total, consolidate repeated nits into a single comment ("same here and N
    other places") or omit the lowest-priority formatting nits first without
    suppressing naming precision or simplification findings.
12. Deduplicate Against Existing Comments: Inspect existing PR review comments
    and suppress candidate comments that duplicate feedback already posted.
    Keep unresolved maintainer requests in `## Open Issues` with
    `Action: Wait for author (already requested)` so approve-and-merge stays
    blocked without posting duplicate comments.
13. Pre-PR Commit History Only: Drop any sub-agent findings flagging `#<issue>`
    references or non-Conventional-Commit titles in branch commit history when
    reviewing an existing PR; commit-message checks apply only pre-PR.
14. Preserve Documented Rule Findings: Keep every sub-agent finding backed by
    `.agents/rules/` or `AGENTS.md` in `## Open Issues`, regardless of `NIT`
    severity or legacy patterns in existing files.
