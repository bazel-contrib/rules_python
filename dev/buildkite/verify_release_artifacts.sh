#!/usr/bin/env bash
# Downloads built platform release artifacts on Buildkite and runs the
# Bazel verification test against them (Linux-only; relies on GNU coreutils
# long options).
#
# Usage: dev/buildkite/verify_release_artifacts.sh
set -euo pipefail

if (( $# != 0 )); then
  echo "Usage: $0" >&2
  exit 1
fi

cd "$(dirname "$0")/../.."

# `--force` avoids failing when `release-artifacts` does not exist yet on a
# clean Buildkite worker.
rm --recursive --force release-artifacts
mkdir --parents release-artifacts
# Buildkite preserves the `release-artifacts/` path prefix from upload, so
# downloading to `.` extracts files into `release-artifacts/`.
# LINT.IfChange(release_artifacts_dir)
(set -x; buildkite-agent artifact download "release-artifacts/*" .)
# LINT.ThenChange(
#   //dev/buildkite/build_release_artifact.sh:release_artifacts_dir,
#   //dev/buildkite/release_build.py:release_artifacts_dir,
# )

shopt -s nullglob
artifacts=(release-artifacts/*)
if (( ${#artifacts[@]} == 0 )); then
  echo "error: no release artifacts downloaded into release-artifacts/" >&2
  exit 1
fi

PATH="$(set -x; PYTHONPATH=dev dev/buildkite/setup_python.py)"
export PATH
PATH="$(set -x; PYTHONPATH=dev dev/buildkite/setup_bazel.py)"
export PATH

# LINT.IfChange(release_artifacts_env_var)
(
  set -x
  bazel test \
    --repo_env="RULES_PYTHON_RELEASE_ARTIFACTS_DIR=$PWD/release-artifacts" \
    //tests/release_artifacts:verify_artifacts
)
# LINT.ThenChange(
#   //MODULE.bazel:release_artifacts_env_var,
#   //dev/release_artifacts/verify_artifacts.py:release_artifacts_env_var,
# )
