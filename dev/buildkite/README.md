# Buildkite

`pipeline.py` generates the jobs of the bazel-contrib `rules-python` Buildkite
pipeline as Buildkite-compatible JSON. The jobs live in this repository so
that changes to them can be reviewed and built with the ruleset changes.

The generator lives in `dev/buildkite/` instead of `.buildkite/`, unlike in
other bazel-contrib repositories: BazelCI fails pull requests that change a
path with a `.buildkite` component.

Run locally to inspect the jobs:

```sh
dev/buildkite/pipeline.py
```

The Buildkite pipeline bootstrap runs this from the checkout root:

```sh
set -euo pipefail
dev/buildkite/pipeline.py | buildkite-agent pipeline upload
```

The setup agent needs Python 3.8 or newer. Jobs use the cluster's default
queue and need Linux agents with Bazelisk and the repository build tools.
Avoid hardcoding a queue named `default`: that queue does not exist in the
Default cluster.

The pipeline has these jobs:

- `linux-bazel-{7,8,9}`: `bazel test --config=ci --config=fast-tests //...`
  with the Bazel version selected through `USE_BAZEL_VERSION`.
- `release-artifacts`: `dev/release_artifacts/cross_build.sh` cross-builds the
  release binaries for all platforms except i686 Windows, builds the
  `bazel_runfiles` wheel, and uploads both with a `SHA256SUMS` file. The
  release workflow downloads them without a token; see
  `dev/release_artifacts/download_from_buildkite.py`, which finds the job by
  its key.

Buildkite reports the build to pull requests as the `buildkite/rules-python`
status. BazelCI keeps the platform, nested-workspace, coverage, and
integration-test matrix. GitHub Actions keeps the i686 Windows release
binary, which hermetic-llvm can't target, the lint checks, and the release and
publishing workflows.
