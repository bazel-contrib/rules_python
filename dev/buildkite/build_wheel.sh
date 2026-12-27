#!/usr/bin/env bash
# Builds and checks the bazel_runfiles wheel with twine on Buildkite without
# publishing or uploading artifacts.
#
# Usage: dev/buildkite/build_wheel.sh
set -euo pipefail

cd "$(dirname "$0")/../.."
# shellcheck source=dev/buildkite/common.sh
source dev/buildkite/common.sh

tag="${BUILDKITE_TAG:-}"
validate_buildkite_tag "$tag"

PATH="$(set -x; PYTHONPATH=dev dev/buildkite/setup_python.py)"
export PATH
PATH="$(set -x; PYTHONPATH=dev dev/buildkite/setup_bazel.py)"
export PATH

# LINT.IfChange(release_build_wheel)
# Build the full bazel command in one non-empty array so Bash 3.2 (macOS) never
# trips over expanding an empty array under `set -u`.
bazel_cmd=(bazel build)
if [[ -n "$tag" ]]; then
  bazel_cmd+=(--stamp "--embed_label=$tag")
fi
bazel_cmd+=(
  //python/runfiles:wheel.dist
  //python/runfiles:wheel.publish
  //tools/publish:twine
)

(set -x; "${bazel_cmd[@]}")

shopt -s nullglob
wheels=(bazel-bin/python/runfiles/dist/*.whl)
if (( ${#wheels[@]} == 0 )); then
  echo "error: no wheel files found in bazel-bin/python/runfiles/dist/" >&2
  exit 1
fi

(set -x; bazel-bin/tools/publish/twine check "${wheels[@]}")
# LINT.ThenChange(
#   //.github/workflows/release_build_artifacts.yaml:release_build_wheel
# )
