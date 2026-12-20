# Buildkite

`pipeline.py` generates the jobs of the bazel-contrib `rules-python` Buildkite
pipeline as Buildkite-compatible JSON. The jobs live in this repository so
that changes to them can be reviewed and built with the ruleset changes.

The pipeline bootstrap runs `.buildkite/pipeline.py`, like in other
bazel-contrib repositories. That file is a stub that runs this generator: the
BazelCI pipeline of the bazel organization fails pull requests that change a
file in `.buildkite/`, so the jobs are changed here and the stub stays as it
is.

Run locally to inspect the jobs:

```sh
dev/buildkite/pipeline.py
```

The Buildkite pipeline bootstrap runs this from the checkout root:

```sh
set -euo pipefail
.buildkite/pipeline.py | buildkite-agent pipeline upload
```

The setup agent needs Python 3.8 or newer; the generator uses only the
standard library. Linux jobs use the cluster's default queue, the hosted
`linux-small` queue: avoid hardcoding a queue named `default`, which doesn't
exist in the Default cluster. Agents need Bazelisk and the repository build
tools; Windows agents run the commands with Bash. The buildifier job needs
Docker.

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

- Tasks on `macos_arm64` and `windows`: the Default cluster has no such queues
  yet. Set them in `AGENTS` once the queues exist.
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
