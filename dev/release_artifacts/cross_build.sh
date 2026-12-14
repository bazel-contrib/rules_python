#!/usr/bin/env bash
# Cross-builds //dev/release_artifacts:cross_built_artifacts, checks its files,
# copies them into release-artifacts/ with a SHA256SUMS file, and uploads them
# as Buildkite artifacts of the current job. The release workflow downloads
# them from there; see download_from_buildkite.py.
#
# The release artifacts job of .buildkite/pipeline.py runs it. Outside
# Buildkite, it only builds, checks and copies the files.
#
# Usage: dev/release_artifacts/cross_build.sh [BAZEL_ARGS...]
set -euo pipefail

# The paths below are relative to the workspace root.
cd "$(dirname "$0")/../.."

manifest="bazel-bin/dev/release_artifacts/cross_built_artifacts.txt"

echo "--- :hammer: Build release artifacts"
bazel build \
  --config=ci \
  --config=release_cross \
  --verbose_failures \
  "$@" \
  //dev/release_artifacts:cross_built_artifacts

echo "--- :mag: Verify release artifacts"
dev/release_artifacts/verify.sh cross

echo "--- :package: Collect release artifacts"
# The manifest lists files from one bazel-out/<cfg> directory per platform;
# copy them into one directory so that the artifacts have flat paths.
rm -rf release-artifacts
mkdir -p release-artifacts
while IFS= read -r file; do
  cp "$file" release-artifacts/
done < "$manifest"
(
  cd release-artifacts
  sha256sum -- * > SHA256SUMS
  cat SHA256SUMS
)

if [[ -n "${BUILDKITE:-}" ]]; then
  echo "--- :buildkite: Upload release artifacts"
  buildkite-agent artifact upload "release-artifacts/*"
fi
