#!/usr/bin/env bash
# Checks the files built by build.sh for the platform with the Rust target
# triple TRIPLE: that Linux files are statically linked, that Linux and Windows
# files are for the right CPU, and that macOS files don't require a newer macOS
# than users may have.
#
# Usage: dev/release_artifacts/verify.sh TRIPLE
set -euo pipefail

triple_arg="$1"

# The paths below are relative to the workspace root.
cd "$(dirname "$0")/../.."

if [[ "$triple_arg" == "linux" ]]; then
  manifest="bazel-bin/dev/release_artifacts/cross_compiled_artifacts.txt"
else
  manifest="bazel-bin/dev/release_artifacts/artifacts_for_release.txt"
fi

# The target lists the paths of its files in a manifest; see release_files.bzl.
while IFS= read -r bin; do
  if [[ "$triple_arg" == "linux" ]]; then
    name="${bin##*/}"
    if [[ "$name" =~ ^.+-(aarch64|armv7|i686|powerpc64le|riscv64gc|x86_64)-(.+)$ ]]; then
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
    *-apple-darwin)
      minos="$(otool -l "$bin" | awk '
        $2 == "LC_BUILD_VERSION" || $2 == "LC_VERSION_MIN_MACOSX" { found = 1 }
        found && minos == "" && ($1 == "minos" || $1 == "version") { minos = $2 }
        END { print minos }
      ')"
      # LINT.IfChange(macos_minimum_os)
      if [[ -z "$minos" || "${minos%%.*}" -gt 11 ]]; then
        echo "::error::$bin requires macOS ${minos:-<unknown>}; expected 11 or lower"
        exit 1
      fi
      # LINT.ThenChange(
      #   //dev/release_artifacts/release_files.bzl:macos_minimum_os,
      #   //dev/release_artifacts/verify_artifacts.py:macos_minimum_os,
      # )
      ;;
    *-windows-*)
      # The i686 files are cross-compiled, so check that they're for the right
      # CPU. PE files start with "MZ", and the PE header's offset is at 0x3c.
      # The machine type follows the header's 4-byte signature. Like PE, the
      # runners are little-endian, and od uses the host's byte order.
      if [[ "$(head -c2 "$bin")" != MZ ]]; then
        echo "::error::$bin isn't a PE file"
        exit 1
      fi
      pe="$(od -An -tu4 -j60 -N4 "$bin" | tr -d ' ')"
      machine="$(od -An -tx2 -j"$((pe + 4))" -N2 "$bin" | tr -d ' ')"
      # LINT.IfChange(verify_pe_machine_types)
      case "$triple" in
        aarch64-*) want="aa64" ;;
        i686-*) want="014c" ;;
        x86_64-*) want="8664" ;;
        *)
          echo "::error::$bin: no CPU check for $triple"
          exit 1
          ;;
      esac
      # LINT.ThenChange(
      #   //dev/release_artifacts/verify_artifacts.py:verify_pe_machine_types
      # )
      if [[ "$machine" != "$want" ]]; then
        echo "::error::$bin's PE machine type is 0x$machine, not 0x$want"
        exit 1
      fi
      ;;
    *)
      echo "::error::$bin: no checks for $triple"
      exit 1
      ;;
  esac
done < "$manifest"
