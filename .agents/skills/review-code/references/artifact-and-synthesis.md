# Review Artifact & Synthesis Guide

Reference for updating `code-review-results.md` and filtering sub-agent
findings during `/review-code`.

## Artifact Template (`code-review-results.md`)

Update `code-review-results.md` as sub-agent responses come in, applying the
Synthesis & Anti-Noise Gate (below), including a clickable link to the PR (or
branch name for local unpushed changes) and a brief 2-sentence overview of what
the PR does, and omitting all passing-check prose. Do not use bold for the
introduction or lead-in of a bulleted list or bullet item; use **bold** for any
questions the user needs to answer.

When domains are still running, list their names instead of writing only
`pending` or a bare count:

- Populate `## Pending Domains` with all launched domains still running when
  creating or updating `code-review-results.md` (list `Combined Auditor` during
  a small-change review).
- Remove each domain from `## Pending Domains` as its sub-agent finishes, and
  omit the section once all applicable domains finish.
- Name the pending domains on any `PENDING` verdict line and in progress
  updates to the user.

Structure `code-review-results.md` as follows:

````markdown
# Code Review: [<PR #N: Title>](<PR_URL>)

<Brief 2-sentence overview of what the PR does and why.>

Review tier: `<combined | full_fanout>` — <one-sentence triage reason; omit
when triage is skipped>

Verdict: `<PENDING | PASS | NEEDS_FIXES | NEEDS_HUMAN_SIGN_OFF>` (<N> open, <H>
needing human sign-off, <M> resolved; when `PENDING`, include
`pending: <domains>`)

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

## Pending Domains
<Comma-separated running domains, or `Combined Auditor` during a small-change
review; omit once all domains finish>

## Passing Domains
<Comma-separated list of audited domains with 0 issues, plus skipped domains
noted as `no matching files changed`>
````

## Formatting, Issue Tracking, & Exceptions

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

## Synthesis & Anti-Noise Gate (Guardrails)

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
