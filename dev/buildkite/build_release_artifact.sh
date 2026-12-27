#!/usr/bin/env bash
# Builds and verifies release artifacts for one platform triple on Buildkite,
# then uploads them as Buildkite job artifacts for the downstream `package`
# step (never publishing to GitHub Releases or PyPI).
#
# Usage: dev/buildkite/build_release_artifact.sh TRIPLE
set -euo pipefail

if (( $# != 1 )) || [[ -z "$1" ]]; then
  echo "Usage: $0 TRIPLE" >&2
  exit 1
fi
triple="$1"

cd "$(dirname "$0")/../.."
# shellcheck source=dev/buildkite/common.sh
source dev/buildkite/common.sh

tag="${BUILDKITE_TAG:-}"
validate_buildkite_tag "$tag"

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

# LINT.IfChange(release_build_steps)
(set -x; dev/release_artifacts/build.sh --fail-on-error -- "$tag" "$triple")
(set -x; dev/release_artifacts/verify.sh "$triple")
# LINT.ThenChange(
#   //.github/workflows/release_build_artifacts.yaml:release_build_steps
# )

shopt -s nullglob
staged=(release-artifacts/*)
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
