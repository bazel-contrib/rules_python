#!/usr/bin/env bash
# Downloads built platform release artifacts on Buildkite and verifies that
# they pass Bazel's analysis phase in a downstream consumer without running
# execution-phase builds or tests (Linux-only; relies on GNU coreutils long
# options).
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
(set -x; buildkite-agent artifact download "release-artifacts/*" .)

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

(
  set -x
  PYTHONPATH=dev:dev/release_artifacts \
    dev/buildkite/verify_release_artifacts.py -- release-artifacts
)
