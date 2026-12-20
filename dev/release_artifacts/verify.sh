#!/usr/bin/env bash
# Checks the files built by build.sh for the platform with the Rust target
# triple TRIPLE: that Linux files are statically linked, that Linux and Windows
# files are for the right CPU, and that macOS files don't require a newer macOS
# than users may have. TRIPLE "cross" checks the files of
# cross_built_artifacts instead; see cross_build.sh.
#
# Usage: dev/release_artifacts/verify.sh TRIPLE
set -euo pipefail

triple_arg="$1"

# The paths below are relative to the workspace root.
cd "$(dirname "$0")/../.."

if [[ "$triple_arg" == "cross" ]]; then
  manifest="bazel-bin/dev/release_artifacts/cross_built_artifacts.txt"
else
  manifest="bazel-bin/dev/release_artifacts/artifacts_for_release.txt"
fi

# The target lists the paths of its files in a manifest; see release_files.bzl.
while IFS= read -r bin; do
  if [[ "$triple_arg" == "cross" ]]; then
    name="${bin##*/}"
    # Drops the .exe extension of Windows files.
    if [[ "${name%.exe}" =~ ^.+-(aarch64|armv7|i686|powerpc64le|riscv64gc|s390x|x86_64)-(.+)$ ]]; then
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
      info="$(python3 dev/release_artifacts/binary_info.py "$bin")"
      read -r format cpu linking glibc <<< "$info"
      if [[ "$format" != elf ]]; then
        echo "::error::$bin isn't an ELF file: $format"
        exit 1
      fi
      if [[ "$triple" == *-linux-gnu ]]; then
        # Linked dynamically against an old glibc; see dev/platforms/cross.
        # Check that it doesn't need a newer glibc than
        # python-build-standalone's builds.
        if [[ "$glibc" == - || "$(printf '%s\n' "$glibc" 2.17 | sort -V | tail -n1)" != 2.17 ]]; then
          echo "::error::$bin requires glibc $glibc; expected 2.17 or lower"
          exit 1
        fi
      elif [[ "$linking" != static ]]; then
        echo "::error::$bin isn't statically linked: $linking"
        exit 1
      fi
      # Most Linux files are cross-compiled, so check that they're for the
      # right CPU.
      case "$triple" in
        aarch64-*) want="aarch64" ;;
        armv7-*) want="arm" ;;
        i686-*) want="i686" ;;
        powerpc64le-*) want="powerpc64le" ;;
        riscv64gc-*) want="riscv64" ;;
        s390x-*) want="s390x" ;;
        x86_64-*) want="x86_64" ;;
        *)
          echo "::error::$bin: no CPU check for $triple"
          exit 1
          ;;
      esac
      if [[ "$cpu" != "$want" ]]; then
        echo "::error::$bin is for $cpu, not $want"
        exit 1
      fi
      ;;
    *-apple-darwin)
      if command -v otool > /dev/null; then
        minos="$(otool -l "$bin" | awk '
          $2 == "LC_BUILD_VERSION" || $2 == "LC_VERSION_MIN_MACOSX" { found = 1 }
          found && minos == "" && ($1 == "minos" || $1 == "version") { minos = $2 }
          END { print minos }
        ')"
      else
        # E.g. on Linux, which cross-builds the macOS files.
        minos="$(python3 dev/release_artifacts/macho_minos.py "$bin")"
      fi
      # The files may be cross-compiled, so check that they're for the right
      # CPU.
      case "$triple" in
        aarch64-*) want="arm64" ;;
        x86_64-*) want="x86_64" ;;
        *)
          echo "::error::$bin: no CPU check for $triple"
          exit 1
          ;;
      esac
      info="$(python3 dev/release_artifacts/binary_info.py "$bin")"
      read -r format cpu linking _ <<< "$info"
      if [[ "$format $cpu $linking" != "macho $want executable" ]]; then
        echo "::error::$bin isn't a $want Mach-O executable: $format $cpu $linking"
        exit 1
      fi
      if [[ -z "$minos" || "${minos%%.*}" -gt 11 ]]; then
        echo "::error::$bin requires macOS ${minos:-<unknown>}; expected 11 or lower"
        exit 1
      fi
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
      case "$triple" in
        aarch64-*) want="aa64" ;;
        i686-*) want="014c" ;;
        x86_64-*) want="8664" ;;
        *)
          echo "::error::$bin: no CPU check for $triple"
          exit 1
          ;;
      esac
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
