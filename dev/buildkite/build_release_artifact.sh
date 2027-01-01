#!/usr/bin/env bash
# Builds and verifies release artifacts for one platform triple on Buildkite,
# then uploads them as Buildkite job artifacts for the downstream
# `verify-artifacts` step (never publishing to GitHub Releases or PyPI).
#
# Usage: dev/buildkite/build_release_artifact.sh [--embed-label=LABEL] [--] TRIPLE
set -euo pipefail

# Parse options manually instead of using GNU `getopt` because this script runs
# on macOS, whose system BSD `getopt` does not support GNU long options.
embed_label=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --embed-label=*)
      embed_label="${1#--embed-label=}"
      shift
      ;;
    --)
      shift
      break
      ;;
    -*)
      # Remove all non-printable characters (such as newlines and control
      # characters) so an untrusted argument cannot forge log lines.
      safe_opt="${1//[^[:print:]]/}"
      printf 'error: unknown option: %s\n' "$safe_opt" >&2
      exit 1
      ;;
    *)
      break
      ;;
  esac
done

if (( $# != 1 )) || [[ -z "$1" ]]; then
  echo "Usage: $0 [--embed-label=LABEL] [--] TRIPLE" >&2
  exit 1
fi
triple="$1"

cd "$(dirname "$0")/../.."

# `-s` (--kernel-name): short flag for macOS/BSD compatibility.
host_os="$(uname -s)"

case "$host_os" in
  MINGW* | MSYS* | CYGWIN*)
    # Keep Git Bash from rewriting Bazel `//` labels into Windows paths and
    # point Bazel at Git Bash when BAZEL_SH is unset.
    export MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL="*"
    if [[ -z "${BAZEL_SH:-}" ]]; then
      export BAZEL_SH="${ProgramFiles:-C:\\Program Files}\\Git\\bin\\bash.exe"
    fi
    # Windows hosted runners may provide `python.exe` without `python3.exe`
    # before setup_python.py runs, so probe for the host Python interpreter.
    if command -v python3 >/dev/null 2>&1 && python3 --version >/dev/null 2>&1; then
      python=python3
    elif command -v python >/dev/null 2>&1 && python --version >/dev/null 2>&1; then
      python=python
    else
      echo "error: local python3/python not found on PATH" >&2
      exit 1
    fi
    updated_path="$(set -x; PYTHONPATH=dev "$python" dev/buildkite/setup_python.py)"
    # Strip trailing CR from Windows Python stdout and convert the
    # semicolon-separated Windows PATH to Git Bash's colon-separated POSIX PATH.
    updated_path="${updated_path%$'\r'}"
    PATH="$(cygpath --unix --path -- "$updated_path")"
    export PATH

    updated_path="$(set -x; PYTHONPATH=dev dev/buildkite/setup_bazel.py)"
    updated_path="${updated_path%$'\r'}"
    PATH="$(cygpath --unix --path -- "$updated_path")"
    export PATH
    ;;
  *)
    PATH="$(set -x; PYTHONPATH=dev dev/buildkite/setup_python.py)"
    export PATH
    PATH="$(set -x; PYTHONPATH=dev dev/buildkite/setup_bazel.py)"
    export PATH
    ;;
esac

# Pass --embed-label when building for a release; PR-style builds pass an empty
# embed label to omit stamping and preserve remote cache hits.
(set -x; dev/release_artifacts/build.sh --fail-on-error -- "$embed_label" "$triple")
(set -x; dev/release_artifacts/verify.sh "$triple")

shopt -s nullglob
# LINT.IfChange(release_artifacts_dir)
staged=(release-artifacts/*)
# LINT.ThenChange(
#   //dev/buildkite/release_build.py:release_artifacts_dir,
#   //dev/buildkite/verify_release_artifacts.sh:release_artifacts_dir,
# )
if (( ${#staged[@]} == 0 )); then
  echo "error: no staged release artifacts found in release-artifacts/" >&2
  exit 1
fi

case "$host_os" in
  MINGW* | MSYS* | CYGWIN*)
    # buildkite-agent on Windows expects backslash-separated artifact paths.
    upload_paths=()
    for file in "${staged[@]}"; do
      # Replace all `/` characters with `\` for Windows buildkite-agent.
      upload_paths+=("${file//\//\\}")
    done
    ;;
  *)
    upload_paths=("${staged[@]}")
    ;;
esac

# Join paths with `;` because buildkite-agent artifact upload takes a
# semicolon-delimited upload spec.
upload_spec="$(IFS=';'; echo "${upload_paths[*]}")"
(set -x; buildkite-agent artifact upload "$upload_spec")
