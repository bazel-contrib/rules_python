#!/usr/bin/env bash
# Checks the files of //dev/release_artifacts:cross_built_artifacts, copies
# them into release-artifacts/ with a SHA256SUMS file, and uploads them as
# Buildkite artifacts of the current job. The release workflow downloads them
# from there; see download_from_buildkite.py.
#
# BazelCI's "release artifacts" task runs it after building the target with
# --config=release_cross; see .bazelci/presubmit.yml. Outside Buildkite, it
# only checks and copies the files.
#
# Usage: dev/release_artifacts/upload_cross_built.sh
set -euo pipefail

# The paths below are relative to the workspace root.
cd "$(dirname "$0")/../.."

manifest="bazel-bin/dev/release_artifacts/cross_built_artifacts.txt"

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
  # The release workflow downloads them through Buildkite's public build
  # data, which redirects to this publicly readable location.
  echo "Uploaded to ${BUILDKITE_ARTIFACT_UPLOAD_DESTINATION:-<unset>}"
fi
