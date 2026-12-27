---
trigger: glob
description: Documentation formatting, Sphinx MyST style rules, and documentation build correctness
globs: "docs/**,RELEASING.md,sphinxdocs/docs/**,gazelle/docs/**,*.bzl,\
  CHANGELOG.md,news/*.md"
---

# Documentation Rules

* Act as an expert in tech writing, Sphinx, MyST, and markdown.
* Wrap lines at 80 columns.
* Use hyphens (`-`) instead of underscores (`_`) in Markdown doc file names
  under `docs/`, `sphinxdocs/docs/`, and `gazelle/docs/` (not `.bzl`, `news/`,
  or top-level files like `RELEASING.md` / `CHANGELOG.md`).
* Document user-visible behavior, not internal workarounds or implementation
  details.
* **API Docstrings vs. Narrative Docs**: Keep `.bzl` docstrings brief (purpose
  and arguments). Put setup guides and multi-scenario examples in `docs/`, and
  link to them with `{ref}` or `{obj}` instead of repeating rules.
* **Bidirectional Alias Cross-References**: When documenting public `alias`
  targets alongside a canonical target, cross-link in both directions:
  reference the canonical target from each alias entry and list the aliases on
  the canonical `{bzl:target}` entry (use `{obj}` for documented in-repo
  targets and inline code for generated external-repo labels).
* **Short `{flag}` Cross-References**: Use short `` {flag}`--<name>` ``
  cross-references for `//python/config_settings` flags (e.g.,
  `` {flag}`--coverage` `` instead of
  `--@rules_python//python/config_settings:coverage`) on pages with
  `:::{default-domain} bzl`; `sphinx_bzl` auto-resolves short flag names to
  their `{bzl:flag}` target. On pages without `:::{default-domain} bzl`, add
  that directive or use `` {bzl:flag}`--<name>` `` (since `docs/conf.py` sets
  `primary_domain = None`).
* **How-to Guides (`docs/howto/`)**:
  * Prefer adding sections to an existing topical guide (e.g.
    `docs/howto/build-a-wheel.md`) over creating a separate granular file.
  * Write from the user's task perspective (e.g. "How do I generate the right
    wheel filename for the active Python version?") rather than internal rule
    or provider jargon, and omit low-level implementation parentheticals.
* In Sphinx MyST markup, outer directives must have more colons than inner directives.
* When adding `{versionadded}` or `{versionchanged}` sections, add them at the end of the documentation text.
* For unreleased features or attributes, use `VERSION_NEXT_FEATURE` in
  `{versionadded}` / `{versionchanged}` directives. For bug fixes or patch-level
  behavioral adjustments, use `VERSION_NEXT_PATCH` in `{versionchanged}`
  directives.
* **Documentation Build Correctness**: Ensure new `.bzl` files or user-facing APIs are properly registered in documentation build targets (e.g. `//docs:docs` or relevant Starlark API reference generation configs).
* **`RELEASING.md` Scope**: Keep `RELEASING.md` focused strictly on how to
  perform a release; do not document presubmit CI behavior in it.
* **Starlark Docstring Types & Roles**:
  * Use `` {type}`str` `` (not `` {type}`string` ``) in Starlark
    `Args:`/`Returns:` docstrings.
  * Add manual `::::{bzl:typedef}` directives only for unexported providers or
    ad-hoc structs referenced in public docstrings that `sphinx_stardoc` does
    not document automatically (exported `provider()` symbols and structs with
    a `TYPEDEF` field are documented automatically and fail on duplicate IDs).
  * Use MyST `` {pep}`<num>` `` with bare PEP numbers rather than `PEP <num>`,
    RST `` :pep:`<num>` ``, or custom role overrides.
  * Use explicit Python domain roles (`{py:class}`, `{py:func}`, `{py:meth}`,
    `{py:data}`) for Python stdlib or `runfiles` symbols on `bzl`-domain pages
    (such as `CHANGELOG.md`).
* **Consecutive Headings**: Keep Markdown and `.bzl` module docstring heading
  levels consecutive (do not skip levels such as `##` to `####`).
* **Redirects vs. Rendered Pages (`docs/conf.py`)**: When adding, relocating,
  or fixing `strip_prefix` for pages in `sphinx_docs` or `sphinx_docs_library`,
  check `redirects` in `docs/conf.py` so `sphinx_reredirects` does not silently
  overwrite a newly rendered HTML page.
* **Plain Technical Prose**: Avoid AI or marketing clichés (such as
  `"with zero X"`, `"seamless"`, or `"effortlessly"`); state concrete behavior
  directly (e.g., `"reads local files instead of performing network access"`).
* **No Backwards-Compatibility Workarounds for `//docs`**: `//docs` only builds
  on recent Bazel versions (Bazel 8+ with Bzlmod on Linux/macOS via
  `_TARGET_COMPATIBLE_WITH`, and pinned Bazel 9 in `.bazelversion`), not
  Bazel 7, WORKSPACE, or Windows. Do not add backwards-compatibility
  workarounds for older Bazel versions to `docs/conf.py` or `//docs` targets;
  gate `//docs` targets with `_TARGET_COMPATIBLE_WITH` and `tags = ["docs"]`
  instead. (Published `@sphinxdocs` rules still support Bazel 8+ per
  `.bcr/sphinxdocs/presubmit.yml`.)
