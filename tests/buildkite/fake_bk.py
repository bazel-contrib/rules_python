#!/usr/bin/env python3
"""Standalone fake Buildkite `bk` CLI fixture for release_build_test.py."""

from __future__ import annotations

import json
import os
import shutil
import sys
import time
from pathlib import Path


def _write_call_log(log_path: Path) -> None:
    record = {
        "argv": sys.argv[1:],
        "cwd": os.getcwd(),
        "org": os.environ.get("BUILDKITE_ORGANIZATION_SLUG"),
        "has_token": bool(os.environ.get("BUILDKITE_API_TOKEN")),
        "no_input": os.environ.get("BUILDKITE_NO_INPUT"),
        "no_pager": os.environ.get("BUILDKITE_NO_PAGER"),
    }
    with log_path.open("a", encoding="utf-8") as fh:
        fh.write(json.dumps(record) + "\n")


def main() -> int:
    state_path = Path(os.environ["FAKE_BK_STATE"])
    log_path = Path(os.environ["FAKE_BK_LOG"])
    payloads_dir = Path(os.environ["FAKE_BK_PAYLOADS"])

    state = json.loads(state_path.read_text(encoding="utf-8"))
    _write_call_log(log_path)

    cmd = sys.argv[1:3]
    if cmd == ["build", "create"]:
        sys.stdout.write(str(state["create_stdout"]))
        sys.stderr.write(str(state["create_stderr"]))
        return int(state["create_rc"])

    if cmd == ["build", "watch"]:
        sys.stdout.write(str(state["watch_stdout"]))
        sys.stderr.write(str(state["watch_stderr"]))
        return int(state["watch_rc"])

    if cmd == ["build", "view"]:
        if int(state["view_rc"]) != 0:
            sys.stdout.write(str(state.get("view_stdout", "")))
            sys.stderr.write(str(state.get("view_stderr", "view failed\n")))
            return int(state["view_rc"])
        sys.stdout.write(json.dumps(state["view_json"]))
        return 0

    if cmd == ["artifacts", "list"]:
        if int(state["list_rc"]) != 0:
            sys.stdout.write(str(state.get("list_stdout", "")))
            sys.stderr.write(str(state.get("list_stderr", "list failed\n")))
            return int(state["list_rc"])
        sys.stdout.write(json.dumps(state["list_json"]))
        return 0

    if cmd == ["artifacts", "download"]:
        if int(state["download_rc"]) != 0:
            sys.stdout.write(str(state.get("download_stdout", "")))
            sys.stderr.write(str(state.get("download_stderr", "download failed\n")))
            return int(state["download_rc"])
        artifact_id = sys.argv[3]
        barrier_dir = state.get("download_barrier_dir")
        barrier_count = int(state.get("download_barrier_count", 0))
        if barrier_dir and barrier_count > 1:
            barrier = Path(str(barrier_dir))
            barrier.mkdir(parents=True, exist_ok=True)
            (barrier / artifact_id).write_text("ready\n", encoding="utf-8")
            deadline = time.monotonic() + 5.0
            while len(list(barrier.iterdir())) < barrier_count:
                if time.monotonic() >= deadline:
                    sys.stderr.write("timed out waiting for concurrent download peer\n")
                    return 1
                time.sleep(0.02)
        rel_path = str(state["artifact_paths"][artifact_id])
        dest = Path(rel_path)
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(payloads_dir / artifact_id, dest)
        sys.stdout.write(f"Downloaded: {rel_path}\n")
        return 0

    sys.stderr.write(f"unexpected bk command: {sys.argv[1:]}\n")
    return 2


if __name__ == "__main__":
    sys.exit(main())
