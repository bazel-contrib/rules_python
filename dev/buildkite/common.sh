# shellcheck shell=bash
# Shared helpers sourced by Buildkite release-check scripts.

# Validates BUILDKITE_TAG fail-closed before passing it to git, CLI tools,
# URLs, filenames, or semicolon-delimited artifact upload specs.
validate_buildkite_tag() {
  local tag="$1"
  if [[ -z "$tag" ]]; then
    return 0
  fi
  # Reject newlines and carriage returns before regex matching so `$` cannot
  # match before a trailing newline on older regex engines.
  if [[ "$tag" == *$'\n'* || "$tag" == *$'\r'* ]]; then
    echo "error: BUILDKITE_TAG contains a newline or carriage return" >&2
    return 1
  fi
  # Allow only explicit ASCII release-tag characters starting with an ASCII
  # alphanumeric, and reject `..` substrings. Enumerating ASCII characters
  # avoids locale-dependent `[A-Za-z0-9]` ranges under UTF-8 `LC_COLLATE` while
  # blocking `.`/`..` segments, leading `-`, `:`, `;`, `/`, whitespace, glob
  # metacharacters, and control characters.
  local ascii_alnum='0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz'
  local tag_re="^[${ascii_alnum}][${ascii_alnum}._+-]*\$"
  if [[ ! "$tag" =~ $tag_re || "$tag" == *..* ]]; then
    # Strip non-printable characters before logging untrusted input.
    local safe_tag="${tag//[^[:print:]]/}"
    printf 'error: invalid BUILDKITE_TAG: %s\n' "$safe_tag" >&2
    return 1
  fi
}
