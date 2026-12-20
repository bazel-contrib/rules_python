#!/usr/bin/env python3
"""Compare the uv.lock hub benchmarks of git refs, see README.md.

Each ref is exported with `git archive` into `OUT/<commit>` and its metrics
are built there with `bazel build //tests/pypi/graph_harness/bench:metrics`,
or the targets of the given fixtures. The metrics are a cached action
output, so with a remote or disk cache (see `--flag`), a commit that was
measured before is not measured again. It prints the report of `report.py`.

Usage:

    bench.py [--fixture=NAME]... [--flag=FLAG]... [--out=DIR] BASE [HEAD]

It runs outside of Bazel, because it runs an outer Bazel in each export, and
imports `collect.py` and `report.py` from its directory. The exports and
their output bases are kept, see README.md.
"""

import argparse
import json
import os
import shutil
import subprocess
import sys

import collect
import report

_PACKAGE = "tests/pypi/graph_harness/bench"


def _git(repo, *args):
    return subprocess.run(
        ["git"] + list(args),
        cwd=repo,
        check=True,
        capture_output=True,
        text=True,
    ).stdout.strip()


def _export(repo, commit, out):
    """Export a commit into `out/<commit>` once and return the directory."""
    workspace = os.path.join(out, commit)
    if os.path.isdir(workspace):
        return workspace
    partial = workspace + ".partial"
    shutil.rmtree(partial, ignore_errors=True)
    os.makedirs(partial)
    archive = subprocess.Popen(
        ["git", "archive", "--format=tar", commit],
        cwd=repo,
        stdout=subprocess.PIPE,
    )
    subprocess.run(["tar", "-x", "-C", partial], stdin=archive.stdout, check=True)
    archive.stdout.close()
    if archive.wait():
        sys.exit("git archive {} failed".format(commit))
    os.rename(partial, workspace)
    return workspace


def _metrics(workspace, fixtures, flags):
    """Build the metrics in a workspace and return the merged result."""
    names = []
    targets = []
    for fixture in fixtures:
        names.append("metrics_" + fixture)
        targets.append("//{}:metrics_{}".format(_PACKAGE, fixture))
    if not fixtures:
        names.append("metrics")
        targets.append("//{}:metrics".format(_PACKAGE))
    bazel = ["bazel"]
    try:
        subprocess.run(
            bazel + ["build"] + flags + targets,
            cwd=workspace,
            check=True,
        )
        bin_dir = subprocess.run(
            bazel + ["info"] + flags + ["bazel-bin"],
            cwd=workspace,
            check=True,
            capture_output=True,
            text=True,
        ).stdout.strip()
    finally:
        # Each export has its own server, stop it to free the memory.
        subprocess.run(bazel + ["shutdown"], cwd=workspace)

    results = []
    for name in names:
        with open(os.path.join(bin_dir, _PACKAGE, name + ".json")) as f:
            results.append(json.load(f))
    return collect.merge(results)


def _commit(repo, ref):
    """Return the commit of a ref, which must not look like an option."""
    if ref.startswith("-"):
        sys.exit("Expected a git ref, got: " + ref)
    return _git(repo, "rev-parse", "--verify", "--end-of-options", ref + "^{commit}")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("base", help="the base ref")
    parser.add_argument("head", nargs="?", help="the head ref to compare")
    parser.add_argument(
        "--fixture",
        action="append",
        default=[],
        help="measure only this fixture, e.g. `dev`, repeatable",
    )
    parser.add_argument(
        "--flag",
        action="append",
        default=[],
        help="a flag of `bazel build`, e.g. `--disk_cache=DIR`, repeatable",
    )
    parser.add_argument(
        "--out",
        default=os.path.join(os.path.expanduser("~"), ".cache", "rules_python_bench"),
        help="the directory of the exports and of the results",
    )
    args = parser.parse_args(argv)

    repo = _git(
        os.path.dirname(os.path.abspath(__file__)), "rev-parse", "--show-toplevel"
    )
    results = []
    for ref in [args.base, args.head]:
        if not ref:
            continue
        commit = _commit(repo, ref)
        workspace = _export(repo, commit, args.out)
        result = _metrics(workspace, args.fixture, args.flag)
        with open(os.path.join(args.out, commit + ".json"), "w") as f:
            json.dump(result, f, indent=2, sort_keys=True)
        results.append(result)
    sys.stdout.write(report.render(results))


if __name__ == "__main__":
    main()
