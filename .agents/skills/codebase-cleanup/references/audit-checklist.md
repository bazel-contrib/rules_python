# Codebase Cleanup Audit Checklist

Verify every candidate directly in source before adding it to
`cleanup_candidates.md`.

## Audit Categories

### 1. Dead Starlark and Python Symbols

* Check private functions (`_foo`), private constants (`_BAR`), and helpers
  under `private/` packages with zero callers across the repository.
* Strip docstrings when counting references so docstring mentions do not hide
  dead code or create false hits.
* Run `git grep` across the whole repository before concluding a symbol is
  unused. Commonly overlooked callers live in:
  * `crates/` and `command_line_option/`
  * `docs/` and `sphinxdocs/`
  * `examples/` and `tests/`
  * `gazelle/`
  * `.bazelci/` and `.github/`
  * Root `BUILD.bazel`, `WORKSPACE`, and `.bzl` files
* Check `git log` for recently added helpers that may be part of an in-flight
  migration; flag those as needing confirmation instead of assuming they are
  dead.

### 2. Unused Internal `BUILD.bazel` Targets and Orphaned Files

* Inspect unreferenced `alias`, `filegroup`, `py_library`, `py_binary`, and
  `config_setting` targets under internal packages:
  * `python/private/`, `python/extensions/`, and `python/uv/private/`
  * `dev/` and `tools/`
  * `sphinxdocs/sphinxdocs/private/`
* Keep `bzl_library` targets that satisfy `AGENTS.md`'s one-per-`.bzl` rule
  even if no other target currently depends on them.
* Check target `visibility`: targets with `//:__subpackages__` are internal and
  safe to remove when unreferenced; targets with `//visibility:public` are part
  of the public API and require maintainer approval before removal.
* Check for orphaned files under `tests/` and internal packages that have zero
  references in `BUILD.bazel`, `load()`, `import`, or CI workflows:
  * Starlark and Python files (`.bzl`, `.py`)
  * Shell and C helpers (`.sh`, `.c`)
  * Stray metadata files (`.gitignore`)

### 3. Redundant `# buildifier: disable=bzl-visibility` Pragmas

* Buildifier permits loading `//<pkg>/private/...` and `//<pkg>/internal/...`
  from anywhere inside the parent package tree `//<pkg>/...`.
* Only loads referencing `/private/` or `/internal/` from outside that parent
  package tree (for example, `tests/`, `crates/`, or `tools/` loading
  `//python/private/...`) need `# buildifier: disable=bzl-visibility`.
* Verify every removal passes `pre-commit run buildifier-lint --files ...`.

### 4. Internal Callers of Deprecated Targets and External Deps

* Search `BUILD.bazel` files for targets carrying `deprecation = ...` and check
  whether in-repo targets still depend on them.
* Verify external dependencies directly in `$(bazel info output_base)/external`
  and in the pinned WORKSPACE archive (`python/private/py_repositories.bzl`)
  before replacing external `bzl_library` deps:
  * Check WORKSPACE vs. Bzlmod compatibility (for example, `rules_cc` 0.1.5 in
    WORKSPACE vs. 0.2.28+ in Bzlmod via `python/private/rules_cc_deps.bzl`).
  * Check whether `@bazel_skylib` helpers are actually deprecated in source:
    `lib/sets.bzl` and `//:lib` are deprecated upstream, whereas `lib/dicts.bzl`
    and `lib/collections.bzl` are not (though `.agents/rules/starlark.md`
    prefers `|` over `dicts.add`).
  * Check sub-module minimum dependency versions (for example,
    `gazelle/MODULE.bazel`'s minimum `rules_python` version) before replacing
    compatibility aliases in sub-modules.

### 5. Stale Pre-Minimum-Bazel Comments and Workarounds

* Check `.minimum_supported_version` in `.bazelci/presubmit.yml` and
  `docs/support.md` for the supported Bazel versions.
* Inspect comments and guards referencing older Bazel versions (for example,
  Bazel 5 or 6) or removed fallbacks (such as `rctx.os.environ.get` or
  `mctx.os.environ.get` vs. `rctx.getenv`/`mctx.getenv`).
* Verify directly in source whether the workaround is still needed on the
  minimum supported Bazel version before changing code or comments.

## Out of Scope Without Explicit Approval

Do not propose or make these changes without flagging them as breaking or
requiring maintainer triage:

* Modifying public flags in `python/config_settings/BUILD.bazel`.
* Removing public `//python:*` or `//python/cc:*` targets or deprecated v2 API
  symbols under `tests/deprecated/`.
* Large behavioral refactors disguised as cleanups.
