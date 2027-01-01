#!/usr/bin/env bash
# Checks the files built by build.sh for TRIPLE ("cross", "linux", or a Rust
# target triple in dev/platforms): that Linux musl files are statically linked,
# that Linux glibc files target glibc 2.17 or older, that Linux and Windows
# files are for the right CPU, and that macOS files target the right CPU and
# don't require a newer macOS than users may have.
#
# Usage: dev/release_artifacts/verify.sh TRIPLE
set -euo pipefail

triple_arg="$1"

# The paths below are relative to the workspace root.
cd "$(dirname "$0")/../.."

case "$triple_arg" in
  cross)
    manifest="bazel-bin/dev/release_artifacts/cross_built_artifacts.txt"
    ;;
  linux)
    manifest="bazel-bin/dev/release_artifacts/cross_compiled_artifacts.txt"
    ;;
  *)
    manifest="bazel-bin/dev/release_artifacts/artifacts_for_release.txt"
    ;;
esac

# LINT.IfChange(release_artifact_cpus)
cpu_pattern='aarch64|armv7|i686|powerpc64le|riscv64gc|s390x|x86_64'
# LINT.ThenChange(
#   //dev/release_artifacts/generate_artifacts_manifest.py:release_artifact_cpus,
#   //dev/release_artifacts/release_files.bzl:release_artifact_cpus,
#   //dev/release_artifacts/verify_elf.py:release_artifact_cpus,
# )

# The target lists the paths of its files in a manifest; see release_files.bzl.
while IFS= read -r bin; do
  if [[ "$triple_arg" == "cross" || "$triple_arg" == "linux" ]]; then
    name="${bin##*/}"
    name="${name%.exe}"
    if [[ "$name" =~ ^.+-($cpu_pattern)-(.+)$ ]]; then
      triple="${BASH_REMATCH[1]}-${BASH_REMATCH[2]}"
    else
      echo "::error::$bin: cannot parse triple from $name"
      exit 1
    fi
  else
    triple="$triple_arg"
  fi
  case "$triple" in
    *-linux-*)
      dev/release_artifacts/verify_elf.py -- "$triple" "$bin"
      ;;
    *-apple-darwin | *-windows-*)
      PYTHONPATH="dev/release_artifacts${PYTHONPATH:+:$PYTHONPATH}" \
        dev/release_artifacts/verify_artifacts.py -- "$triple" "$bin"
      ;;
    *)
      echo "::error::$bin: no checks for $triple"
      exit 1
      ;;
  esac
done < "$manifest"
