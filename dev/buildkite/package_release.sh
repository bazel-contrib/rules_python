#!/usr/bin/env bash
# Downloads built platform artifacts and packages SHA256SUMS, manifests, the
# release source archive, and release notes on Buildkite (Linux-only).
#
# Usage: dev/buildkite/package_release.sh
set -euo pipefail

cd "$(dirname "$0")/../.."
# shellcheck source=dev/buildkite/common.sh
source dev/buildkite/common.sh

tag="${BUILDKITE_TAG:-}"
validate_buildkite_tag "$tag"
ref="${tag:-$(git rev-parse HEAD)}"

rm --recursive --force release-artifacts
mkdir --parents release-artifacts
(set -x; buildkite-agent artifact download "release-artifacts/*" .)

shopt -s nullglob
artifacts=(release-artifacts/*)
if (( ${#artifacts[@]} == 0 )); then
  echo "error: no release artifacts downloaded into release-artifacts/" >&2
  exit 1
fi

# LINT.IfChange(release_package_steps)
(set -x; cd release-artifacts && sha256sum -- * > ../SHA256SUMS)

PATH="$(set -x; PYTHONPATH=dev dev/buildkite/setup_python.py)"
export PATH

(
  set -x
  dev/release_artifacts/generate_artifacts_manifest.py \
    --bzl-output=artifacts_manifest.bzl \
    --json-output=artifacts_manifest.json \
    -- "$ref" release-artifacts
)

(set -x; .github/workflows/create_archive_and_notes.sh "$tag")

archive="rules_python-${ref}.tar.gz"
outputs=(
  "artifacts_manifest.json"
  "$archive"
  "release_notes.txt"
  "SHA256SUMS"
)
# LINT.ThenChange(
#   //.github/workflows/release_build_artifacts.yaml:release_package_steps
# )
for file in "${outputs[@]}"; do
  if [[ ! -f "$file" ]]; then
    echo "error: expected packaged release file does not exist: $file" >&2
    exit 1
  fi
done

# Join outputs with `;` because buildkite-agent artifact upload expects a
# semicolon-delimited upload spec.
upload_spec="$(IFS=';'; echo "${outputs[*]}")"
(set -x; buildkite-agent artifact upload "$upload_spec")
