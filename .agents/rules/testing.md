---
trigger: model_decision
description: >-
  Bazel test execution, local pre-commit linting, integration test flags, and
  lockfiles
---

# Testing & Validation Guardrails

## `--config=fast-tests` for Test Targets
* Always pass `--config=fast-tests` when running or building test targets to
  avoid running expensive, flaky integration tests.

## Running Integration Tests Directly
* Integration tests under `tests/integration/` are tagged
  `["integration-test", "enormous"]` and are filtered out by
  `--config=fast-tests`.
* To run a specific integration test target directly, omit
  `--config=fast-tests`: `bazel test //tests/integration:<target>`.

## CRITICAL: Never use `--config=fast-tests` on Non-Test Targets
* `--config=fast-tests` sets `--build_tests_only=true`, which silently ignores
  non-test targets (such as `//docs:docs` or package libraries), resulting in 0
  targets built!

## Lockfile Testing (`MODULE.bazel.lock`)
* When changing transitive module extension dependencies, `.bzl` files loaded
  by extensions, or requirements files (in `//tools/publish` or root pip
  parses), update the Bazel 9 integration lockfile by running
  `USE_BAZEL_VERSION=<ver> bazel mod deps --lockfile_mode=update` in
  `tests/integration/bzlmod_lockfile` (matching `bazel_versions` on
  `bzlmod_lockfile_test` in `tests/integration/BUILD.bazel`) and verify with
  `bazel test //tests/integration:bzlmod_lockfile_test_bazel_<ver>`.
* When `MODULE.bazel.lock` has Git merge conflicts (`<<<<<<<`), Bazel fails to
  parse it (`MalformedJsonException`); run
  `git checkout --theirs tests/integration/bzlmod_lockfile/MODULE.bazel.lock`
  first, then regenerate in `tests/integration/bzlmod_lockfile` with
  `USE_BAZEL_VERSION=<ver> bazel mod deps --lockfile_mode=update`.

## Documentation Flake Handling
* When building `//docs:docs` fails with exit code 2, treat it as a known
  Sphinx/Bazel flake and retry the build.

## Local Linting (`pre-commit`)
* Prefer `pre-commit run <hook> --files <paths...>` over bare host linter
  binaries (such as `buildifier`) so local checks match CI's pinned versions
  in `.pre-commit-config.yaml`. Host-installed linters can lag or outpace CI
  and produce false-positive or missed warnings. Common hooks:
  * `buildifier`
  * `buildifier-lint`
  * `ruff-check`
  * `ruff-format`
  * `keep-sorted`
  * `ifttt-lint`
* When running `buildifier` directly, always pass `--lint=warn` (or
  `--lint=fix`) together with `--warnings=all` (e.g.,
  `buildifier --lint=warn --warnings=all --mode=check -- <paths...>`) so local
  checks match `.pre-commit-config.yaml` and `.bazelci/presubmit.yml`. Linting
  defaults to `off` (so `--warnings=all` alone has no effect), and default
  warnings omit checks such as `unsorted-dict-items`.
* Run `ifttt-lint-diff` on committed ref ranges using `--hook-stage pre-push`
  with `--from-ref` and `--to-ref` (it is not in the default `pre-commit`
  stage, ignores `--files`, and silently skips without ref-range flags):
  ```bash
  pre-commit run --hook-stage pre-push \
    --from-ref "$(git merge-base HEAD upstream/main)" \
    --to-ref HEAD ifttt-lint-diff
  ```

## Local vs. Remote Execution Consistency
* Do not pass `--strategy=Rustc=local` (or per-mnemonic local overrides for
  compiled binaries) while leaving test runners or downstream build actions on
  remote execution; host `glibc` mismatches cause `GLIBC_2.xx not found` on RBE
  containers. Use `--spawn_strategy=local` when running locally.

## Test Organization
* **Domain Placement**: Place tests by the feature tested (e.g.,
  `tests/bootstrap_impls/`), not by the fixture helper used (e.g.,
  `py_extension`). Keep tests and `BUILD.bazel` targets for `.agents/` scripts
  co-located with the agent code (not under `tests/`), and run them via
  `bazel test --config=fast-tests //.agents/...` since `//tests/...` does not
  cover `.agents/`.
* **Platform Constraints**: Restrict OS-specific targets with
  `target_compatible_with` (e.g., `["@platforms//os:windows"]`) to skip on
  incompatible platforms.
* **Multi-version `pytest_test`**: Restrict targets using `python_versions` to
  Bzlmod with `target_compatible_with = SUPPORTS_BZLMOD`
  (`//tests/support:support.bzl`). WORKSPACE mode resolves pip dependencies for
  only the host Python version.
* **Non-Obvious Test Constructs**: Add an inline comment when a test target
  uses an intentionally unusual construct (e.g., a `select()` with only
  `//conditions:default` to verify macro `select()` handling).
