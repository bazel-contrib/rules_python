---
name: codebase-cleanup
description: >-
  Audit the repository for verified dead code, unused internal targets,
  redundant buildifier pragmas, deprecated callers, and stale Bazel version
  comments; track candidates in cleanup_candidates.md; and land selected
  cleanups as focused PRs. Use when asked to find cleanup opportunities, prune
  dead code, or run a codebase cleanup wave.
---

Use this skill when asked to find cleanup opportunities in the repository,
continue a cleanup wave, or implement and land tracked cleanup candidates.

## 1. Discover and Verify Candidates

1. Base discovery on the latest upstream code:
   ```bash
   git fetch upstream main
   ```
2. Run the read-only scanner script against the repository:
   ```bash
   ./.agents/skills/codebase-cleanup/scripts/scan_cleanup_candidates.py
   ```
   Pass `--categories <comma-separated>` to narrow a scan (for example,
   `stale-pragmas,deprecated-callers`).
3. Read [audit-checklist.md](references/audit-checklist.md) and verify every
   lead directly in source before proposing it:
   - Search the entire repository with `git grep` to confirm zero callers
     (including `crates/`, `docs/`, `command_line_option/`, `.bazelci/`,
     `gazelle/`, `sphinxdocs/`, and root `BUILD.bazel`/`WORKSPACE`/`.bzl`
     files).
   - Check git history and external dependency `BUILD` files before changing
     WORKSPACE/Bzlmod or sub-module targets.
   - Drop false positives and out-of-scope public API changes unless clearly
     labeled as needing maintainer triage.

## 2. Maintain `cleanup_candidates.md`

Create or update a user-facing `cleanup_candidates.md` artifact in the
conversation artifact directory so the user can review items and comment
`"do this"` or `"skip this"` inline.

Structure the tracker with **separate tables** for active and completed work so
open items stay quick to scan:

1. `## Open / In Progress`: summary table (`#`, `Cleanup`, `Status`,
   `Scope / Risk`) listing only active or queued candidates.
2. `## Remaining Candidates (Wave <N>)`: numbered sections (`### [ ] <N>.
   <Title>`) with concise bullets and clickable `file://` links to exact files
   and line ranges.
3. `## Completed / Skipped`: separate summary table (`#`, `Cleanup`, `Status`,
   `Result`) followed by `### Completed / Skipped Details` with merged PR links
   and commit SHAs.

Never re-propose items the user previously skipped.

## 3. Implement Selected Items

Keep each PR small, cohesive, and single-purpose.

1. Create a fresh branch from `upstream/main` and configure tracking per
   `@.agents/rules/workspace.md`:
   ```bash
   git fetch upstream main
   git checkout -b cleanup-<slug> upstream/main
   ./.agents/scripts/setup_client.py cleanup-<slug>
   ```
2. Apply verified edits for the selected item(s).
3. Check [create-news](../create-news/SKILL.md) and `@.agents/rules/news.md` to
   determine whether a `news/` fragment is required (yes for user-visible fixes
   to public targets; no for internal refactors or test-only cleanups).
4. Verify locally before reporting ready:
   - Run `pre-commit run --files <changed_files>` covering the configured hooks:
     - `buildifier` and `buildifier-lint`
     - `ruff-check` and `ruff-format`
     - `keep-sorted`
     - `gazelle`
   - Run `bazel test --config=fast-tests` on affected root targets
     (`//tests/...`, `//.agents/...`).
   - Run sub-module tests when touching sub-modules:
     - `sphinxdocs/`:
       `(cd sphinxdocs && bazel test --config=fast-tests //tests/...)`
     - `gazelle/`: `(cd gazelle && bazel test //...)`
   - Never pass `--config=fast-tests` to non-test `bazel build` targets (such
     as `//docs:docs` or `bzl_library` builds).
   - If `MODULE.bazel` or extension-loaded `.bzl` files change, refresh
     `tests/integration/bzlmod_lockfile/MODULE.bazel.lock` per
     `@.agents/rules/testing.md`.
5. Leave changes uncommitted until the user asks to create a PR. Mark the item
   `In progress (<branch>)` in `cleanup_candidates.md`.

## 4. Review, Create PR, and Merge

1. **Create PR**: Follow [create-pr](../create-pr/SKILL.md), which delegates to
   [review-code](../review-code/SKILL.md) first, resolves findings, commits
   with the Conventional Commits prefix required by `@.agents/rules/pr.md`
   (such as `refactor:`, `tests:`, `docs:`, `build:`, `ci:`, `workflow:`, or
   `fix:` for user-visible target fixes), opens the PR with an AI disclosure
   comment, and saves `pr_info.md`.
2. **Merge**: Follow [merge-pr](../merge-pr/SKILL.md) to launch a
   `Merge PR Shepherd` subagent (lighter model; `CI Failure Analyzer` on a
   stronger model). Only pass `--admin --squash` after all required CI checks
   pass and with explicit user consent.
3. **Pipelining**: Once a PR is committed, pushed, and handed off to
   `Merge PR Shepherd` (which does not modify the local worktree), you may
   create a fresh branch from `upstream/main` for the next selected cleanup
   item while CI runs.
4. **Update Tracker**: When a PR merges, move the item from
   `## Open / In Progress` to `## Completed / Skipped` with the PR link and
   merge commit SHA.

## In Claude Code

Claude Code has no conversation artifact directory. Instead:

1. Store `cleanup_candidates.md` (and any `review-code` or `create-pr` drafts)
   in a scratch path outside the repository (such as
   `/tmp/cleanup_candidates.md`) or in the harness plan directory.
2. Follow the `### In Claude Code` section in [merge-pr](../merge-pr/SKILL.md)
   when merging.
