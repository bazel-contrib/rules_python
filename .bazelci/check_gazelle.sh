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
(set -x; bazel run //dev/gazelle)
# LINT.ThenChange(//.pre-commit-config.yaml:gazelle)

# Only look at the BUILD files: the CI checkout has other untracked files,
# e.g. the bazelci.py that BazelCI downloads into it.
changed="$(git status --porcelain --untracked-files=no)"
new_build_files="$(git ls-files --others --exclude-standard -- '*BUILD' '*BUILD.bazel')"
if [[ -n "${changed}${new_build_files}" ]]; then
  echo "${changed}"
  echo "${new_build_files}"
  git diff
  echo "The BUILD files are out of date. Run 'bazel run //dev/gazelle'" \
    "(or 'pre-commit run gazelle --all-files') and commit the result."
  exit 1
fi
