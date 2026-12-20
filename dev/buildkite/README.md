# Buildkite

`.buildkite/pipeline.py` generates the jobs of the bazel-contrib
`rules-python` Buildkite pipeline as Buildkite-compatible JSON. The jobs live
in this repository so that changes to them can be reviewed and built with the
ruleset changes. This directory has its tests.

The generator is a real file in `.buildkite/`, the path that the pipeline
bootstrap runs, like in other bazel-contrib repositories. It isn't a symlink,
so that it has one path to edit and works in checkouts without symlinks.

Run locally to inspect the jobs:

```sh
.buildkite/pipeline.py
```

The Buildkite pipeline bootstrap runs this from the checkout root:

```sh
set -euo pipefail
.buildkite/pipeline.py | buildkite-agent pipeline upload
```

The setup agent needs Python 3.8 or newer; the generator uses only the
standard library. Linux jobs use the cluster's default queue: avoid hardcoding
a queue named `default`, which doesn't exist in the Default cluster. macOS and
Windows jobs use the `macos_arm64` and `windows` queues. Agents need Bazelisk
and the repository build tools; Windows agents run the commands with Bash. The
buildifier job needs Docker.

The pipeline has these jobs:

- `linux-bazel-{7,8,9}`: `bazel test --config=ci --config=fast-tests //...`
  with the Bazel version selected through `USE_BAZEL_VERSION`.
- `release-artifacts`: `dev/release_artifacts/cross_build.sh` cross-builds the
  release binaries for all platforms except i686 Windows, builds the
  `bazel_runfiles` wheel, and uploads both with a `SHA256SUMS` file. The
  release workflow downloads them without a token; see
  `dev/release_artifacts/download_from_buildkite.py`, which finds the job by
  its key.
- `buildifier`: the BazelCI buildifier image with the version and warnings of
  `.bazelci/presubmit.yml`.
- One job per task of `.bazelci/presubmit.yml`, and per matrix entry, grouped
  by the part of the task name before the colon. `TASKS` in the generator
  mirrors the file, which the bazel organization's BazelCI pipeline still
  runs; change both together. The tests check that the task ids match.

The task jobs run the commands that BazelCI would: `cd` to the
`working_directory`, the `shell_commands`, then `bazel build`, `bazel test`
and `bazel coverage` with the flags of the task and `--` before the targets.
Like BazelCI, tests add `--build_tests_only --flaky_test_attempts=3`. On
Windows, BazelCI runs `batch_commands` instead of `shell_commands`; the jobs
run each batch command with `cmd //c`. `soft_fail` exit statuses become
Buildkite `soft_fail` rules.

These tasks get no job:

- Tasks on `debian13`: bazel-contrib has no Debian agents.
- Tasks on `rbe_ubuntu2404`: they need the bazel organization's remote
  execution setup.
- `integration_compile_pip_requirements_test_from_external_repo_windows`: it
  has only `shell_commands`, which BazelCI ignores on Windows, so it runs
  nothing.

Buildkite reports the build to pull requests as the `buildkite/rules-python`
status. GitHub Actions keeps the i686 Windows release binary, which
hermetic-llvm can't target, the lint checks, and the release and publishing
workflows.
