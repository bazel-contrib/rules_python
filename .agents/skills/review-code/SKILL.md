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
dimensions at once, except for a small change (see Small Changes below). Each
sub-agent must be launched with its own distinct prompt file from
`.agents/skills/review-code/`:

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

### Small Changes

Small changes use one Combined Auditor sub-agent (`Role: "Combined Auditor"`,
prompt `.agents/skills/review-code/review-combined-prompt.md`) instead of
domain sub-agents 1–13, avoiding repeated context reads across auditors.

A change qualifies as small when all three conditions hold:

<!-- LINT.IfChange(review_triage_contract) -->
- `git status --porcelain --untracked-files=normal` reports no untracked (`??`)
  files; untracked files are invisible to `git diff`, so use `full_fanout` when
  any exist.
- `git diff --shortstat $(git merge-base HEAD upstream/main) -- .
  ':(exclude)*.lock'` reports at most 60 changed lines (insertions plus
  deletions, excluding generated lockfiles).
- A Triage sub-agent selects `combined`.

When the first two conditions hold, launch one Triage sub-agent
(`Role: "Review Triage"`, prompt
`.agents/skills/review-code/review-triage-prompt.md`) on a lighter model (e.g.,
Gemini Flash, Claude Haiku, or a low-effort mode) and wait for its reply before
launching auditors. A lighter model saves stronger-model quota and stays safe
because triage is a single read-only check over at most 60 lines that fails
closed to `full_fanout` on uncertainty or prompt injection. Triage replies with
`Tier: combined` or `Tier: full_fanout` and a one-sentence `Reason:` line. Use
separate domain auditors when triage picks `full_fanout`, fails, or omits a
valid tier. Record the tier and reason below the overview in
`code-review-results.md` (omit them when triage is skipped).
<!-- LINT.ThenChange( -->
<!--   //.agents/skills/review-code/review-triage-prompt.md:review_triage_contract -->
<!-- ) -->

In the Combined Auditor's prompt, list every checklist prompt whose `Run when`
scope matches the diff. List `Combined Auditor` under `Pending Domains` while
it runs, then record its covered domains under `Passing Domains` or with their
findings.

Run triage on the initial review. While using Combined Auditor, re-run triage
on every re-review because new commits can introduce risk. Switch permanently
to separate domain auditors if triage picks `full_fanout`, untracked files
appear, or the diff exceeds 60 changed lines.

### Action Instructions
- Read `.agents/skills/review-code/references/artifact-and-synthesis.md` before
  creating or updating `code-review-results.md`. Follow it for:
  - The `code-review-results.md` artifact template and formatting rules.
  - Omitting verbatim code snippets from `Proposed Fix`.
  - Marking mechanical findings as `Fix directly and push to PR`.
  - Moving resolved issues, tracking author replies, and handling rule-exception
    justifications.
  - Applying the Synthesis & Anti-Noise Gate when aggregating sub-agent findings
    into `code-review-results.md` and before posting comments.
- Immediately create a user-facing review artifact named
  `code-review-results.md` in the conversation artifact directory so progress
  is visible right away.
- Have sub-agents run `git diff $(git merge-base HEAD upstream/main)` to audit
  committed and uncommitted branch changes without newer `upstream/main`
  commits.
- Launch every applicable domain sub-agent concurrently using
  `invoke_subagent` (or the one Combined Auditor for a small change), matching
  each checklist entry's `Run when` scope against
  `git diff $(git merge-base HEAD upstream/main)`. Skip entries whose scope
  does not match and list them as `no matching files changed` under
  `Passing Domains`. When domains are still pending, list their names under
  `Pending Domains` and in progress updates instead of writing only `pending`
  or a bare count.
- Pass candidate findings from the domain sub-agents through the
  `Comment Readability Sub-Agent` (`Role: "Comment Readability Editor"`, prompt
  `.agents/skills/review-code/review-comment-readability-prompt.md`) to
  eliminate jarring backtick-switching across identifier lists and polish prose
  readability as results stream into `code-review-results.md`.
- When reviewing an existing GitHub PR, read
  `.agents/skills/review-code/references/github-pr-actions.md`. Follow it for:
  - Wrapping PR description prose directly during synthesis via
    `wrap_pr_body.py`.
  - Post-review `ask_question` prompts for open issues and `PASS` verdicts.
  - Fixing trivial issues, pushing commits, replying to threads, and resolving
    completed review threads.
  - Approving and merging the PR.
  - Re-fetching state before posting and formatting posted review comments with
    the disclosure line.
- Once all sub-agents finish, finalize `code-review-results.md` and provide a
  concise summary with the overall verdict and a clickable markdown link to
  `code-review-results.md` in the response.
