#!/usr/bin/env bash
# Builds release artifacts for TRIPLE:
# - "cross": cross-builds //dev/release_artifacts:cross_built_artifacts from
#   Linux x86_64 with --config=release_cross (Linux musl, s390x glibc, macOS,
#   and 64-bit Windows gnullvm).
# - "linux": cross-compiles //dev/release_artifacts:cross_compiled_artifacts
#   (all Linux musl targets in dev/platforms).
# - Any platform name in dev/platforms: builds
#   //dev/release_artifacts:artifacts_for_release for that platform.
#
# The target applies the release settings for the platform's OS and libc; see
# release_files.bzl. Built files are staged in release-artifacts/ (relative to
# the workspace root); in GitHub Actions, that workspace-relative glob is also
# written to GITHUB_OUTPUT as the step's `files` output.
#
# When EMBED_LABEL is non-empty (release builds), --stamp and --embed_label are
# passed to Bazel; when empty (PR builds), stamping is omitted to preserve
# remote cache hits.
#
# By default, a failed `bazel build` logs a warning and exits 0 so releases
# aren't blocked yet. Pass --fail-on-error to propagate Bazel's exit status.
#
# Usage: dev/release_artifacts/build.sh [--fail-on-error] [--] EMBED_LABEL TRIPLE
set -euo pipefail

# Parse options manually instead of using GNU `getopt` because this script runs
# on macOS, whose system BSD `getopt` does not support GNU long options.
fail_on_error=false
while [[ $# -gt 0 ]]; do
  case "$1" in
    --fail-on-error)
      fail_on_error=true
      shift
      ;;
    --)
      shift
      break
      ;;
    -*)
      # Strip control characters and CR/LF so untrusted args cannot forge
      # workflow commands or inject terminal escapes.
      safe_opt="${1//[^[:print:]]/}"
      printf '::error::Unknown option: %s\n' "$safe_opt" >&2
      exit 1
      ;;
    *)
      break
      ;;
  esac
done

if (( $# != 2 )); then
  printf 'Usage: %s [--fail-on-error] [--] EMBED_LABEL TRIPLE\n' "$0" >&2
  exit 1
fi

embed_label="$1"
triple="$2"

# The paths below are relative to the workspace root.
cd "$(dirname "$0")/../.."

if [[ "$triple" == "cross" ]]; then
  build_args=(
    --config=release_cross
    //dev/release_artifacts:cross_built_artifacts
  )
  manifest="bazel-bin/dev/release_artifacts/cross_built_artifacts.txt"
elif [[ "$triple" == "linux" ]]; then
  build_args=(//dev/release_artifacts:cross_compiled_artifacts)
  manifest="bazel-bin/dev/release_artifacts/cross_compiled_artifacts.txt"
elif ! grep -qF "name = \"$triple\"," dev/platforms/BUILD.bazel; then
  # Fail for a triple without a platform: it's the caller's mistake, unlike a
  # failed build, which only warns.
  echo "::error::dev/platforms has no $triple platform"
  exit 1
else
  build_args=(
    --platforms="//dev/platforms:$triple"
    //dev/release_artifacts:artifacts_for_release
  )
  manifest="bazel-bin/dev/release_artifacts/artifacts_for_release.txt"
fi

# Keep Git Bash on Windows from rewriting `//foo` labels into paths.
export MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL="*"

bazel_cmd=(
  bazel
  build
  --verbose_failures
  --compilation_mode=opt
)
if [[ -n "$embed_label" ]]; then
  bazel_cmd+=(--stamp "--embed_label=$embed_label")
fi
bazel_cmd+=("${build_args[@]}")

bazel_exit=0
(set -x; "${bazel_cmd[@]}") || bazel_exit=$?
if (( bazel_exit != 0 )); then
  if [[ "$fail_on_error" == true ]]; then
    exit "$bazel_exit"
  fi
  # Releases don't use the files yet, so don't fail the release over them.
  echo "::warning::Building the release artifacts failed. Releases don't use them yet."
  exit 0
fi

# The target lists the paths of its files in a manifest; see release_files.bzl.
# Copy them into a single directory so artifact upload strips the directory
# prefix instead of preserving per-platform bazel-out/<cfg> subdirectories.
# Short flags (`-rf`: --recursive --force; `-p`: --parents) for macOS/BSD
# compatibility.
rm -rf release-artifacts
mkdir -p release-artifacts
while IFS= read -r file; do
  cp "$file" release-artifacts/
done < "$manifest"

if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  echo "files=release-artifacts/*" >> "$GITHUB_OUTPUT"
fi
