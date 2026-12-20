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

The bazel-contrib pipeline bootstrap runs this from the checkout root:

```sh
set -euo pipefail
.buildkite/pipeline.py | buildkite-agent pipeline upload
```

`.buildkite/pipeline.py` is a stub that runs `dev/buildkite/pipeline.py`. It
is temporary: once the bootstrap runs `dev/buildkite/pipeline.py`, remove it.

The setup agent needs Python 3.8 or newer. Jobs use the cluster's default
queue and need Linux agents with Bazelisk and the repository build tools.
Avoid hardcoding a queue named `default`: that queue does not exist in the
Default cluster.

The pipeline has one job:

- `release-artifacts`: `dev/release_artifacts/cross_build.sh` cross-builds the
  release binaries for all platforms except i686 Windows, builds the
  `bazel_runfiles` wheel, and uploads both with a `SHA256SUMS` file. The
  release workflow downloads them without a token; see
  `dev/release_artifacts/download_from_buildkite.py`, which finds the job by
  its key.

Buildkite reports the build to pull requests as the `buildkite/rules-python`
status. BazelCI keeps the tests. GitHub Actions keeps the i686 Windows release
binary, which hermetic-llvm can't target, the lint checks, and the release and
publishing workflows.
