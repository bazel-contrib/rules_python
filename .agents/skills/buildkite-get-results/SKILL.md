---
name: buildkite-get-results
description: Gets buildkite build results
---

Pass the PR number, Build URL, or Build ID to the
`scripts/get_buildkite_results.py` script.

For a PR number, the script reads the build of the
`bazel/rules-python-python` Buildkite check; pass the build URL to read the
build of another Buildkite check.

The `--jobs` flag can do glob-style filtering of jobs.

The `--download` flag writes the logs of the jobs matching `--jobs` to
`<job_name>_<job_id>.log` in the current directory. The script exits 1 if any
log fails to download, after trying the others.

The script sets `BUILDKITE_ORGANIZATION_SLUG=<org>` per `bk` call so multi-org
`~/.config/bk.yaml` setups select the right token automatically. When `bk` has
no token for that org (failing with `you are not authenticated` or `404 No
organization found`), the script reads the public build and its logs without
auth, failing closed if the public endpoint reports multiple job pages
(`has_next_page`).

For quick checks with the `bk` CLI, run
`BUILDKITE_ORGANIZATION_SLUG=<org> bk job log <job_id> --no-timestamps` (it
does not take `--build`). The output keeps a stray `ESC _` prefix, cursor and
color codes, and carriage returns; strip them before grepping:
`sed 's/\x1b\[[0-9;]*[A-Za-z]//g; s/\x1b_//g; s/\r//g'`.
