r"""Bazel test verifying prebuilt release artifacts from @prebuilt_release_artifacts.

Run with:
    bazel test \
        --repo_env=RULES_PYTHON_RELEASE_ARTIFACTS_DIR=/abs/path/to/release-artifacts \
        //tests/release_artifacts:verify_artifacts
"""

from __future__ import annotations

from pathlib import Path

import bazel_runfiles
import verify_artifacts


def test_prebuilt_release_artifacts(tmp_path: Path) -> None:
    rf = bazel_runfiles.CreateOrRaise()
    platforms_build_file = (
        rf.root() / "rules_python/dev/platforms/BUILD.bazel"
    ).resolve()
    cross_platforms_build_file = (
        rf.root() / "rules_python/dev/platforms/cross/BUILD.bazel"
    ).resolve()
    expected_files = verify_artifacts.expected_artifact_filenames(
        verify_artifacts.expected_platforms(
            platforms_build_file,
            cross_platforms_build_file,
        )
    )
    artifacts_by_name: dict[str, Path] = {}
    for name in expected_files:
        candidate = rf.root() / "prebuilt_release_artifacts" / name
        if candidate.is_file():
            artifacts_by_name[name] = candidate.resolve()
    verify_artifacts.verify_prebuilt_artifacts(
        artifacts_by_name,
        platforms_build_file,
        cross_platforms_build_file,
        tmp_path,
    )
