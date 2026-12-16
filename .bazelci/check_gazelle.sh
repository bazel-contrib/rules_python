#!/usr/bin/env bash
# Fails if the BUILD files are not what Gazelle generates.
#
# The pre-commit `gazelle` hook only runs locally, so BUILD files that were
# edited by hand can drift from what Gazelle generates. The next person who
# runs Gazelle then gets unrelated changes in their diff.
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$(dirname "${script_dir}")"

# LINT.IfChange(gazelle)
bazel run //dev/gazelle
# LINT.ThenChange(//.pre-commit-config.yaml:gazelle)

if [[ -n "$(git status --porcelain)" ]]; then
  git status --short
  git diff
  echo "The BUILD files are out of date. Run 'bazel run //dev/gazelle'" \
    "(or 'pre-commit run gazelle --all-files') and commit the result."
  exit 1
fi
