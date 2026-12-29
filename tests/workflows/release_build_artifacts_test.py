"""Tests for the release_build_artifacts.yaml workflow."""

from __future__ import annotations

import hashlib
import re
import shlex
import subprocess
import tarfile
from pathlib import Path

import bazel_runfiles
import yaml


def _load_workflow(filename: str = "release_build_artifacts.yaml") -> dict:
    root = bazel_runfiles.CreateOrRaise().root() / "rules_python"
    workflow_path = root / ".github/workflows" / filename
    return yaml.safe_load(workflow_path.read_text(encoding="utf-8"))


def test_matrix_matches_dev_platforms():
    """Each platform in dev/platforms has one matrix job, and vice versa.

    Otherwise, a platform isn't built or is built twice, or a job fails because
    its platform is missing.
    """
    root = bazel_runfiles.CreateOrRaise().root() / "rules_python"
    workflow = _load_workflow()
    triples = [
        entry["triple"]
        for entry in workflow["jobs"]["build"]["strategy"]["matrix"]["include"]
    ]
    build_file = (root / "dev/platforms/BUILD.bazel").read_text(encoding="utf-8")
    platforms = re.findall(r'^platform\(\s*name = "([^"]+)",', build_file, re.MULTILINE)

    assert platforms, "No platforms found in dev/platforms/BUILD.bazel"
    # Fail instead of missing a platform whose call doesn't start with its name,
    # e.g. because of a comment.
    calls = re.findall(r"^platform\(", build_file, re.MULTILINE)
    assert len(platforms) == len(calls), "Couldn't parse every platform's name"
    expected = {
        "linux" if "-linux-" in platform else platform for platform in platforms
    }
    # Sets, so that failures list the triples that differ.
    assert set(triples) == expected, "Matrix (left) vs. dev/platforms (right)"
    duplicates = sorted({triple for triple in triples if triples.count(triple) > 1})
    assert not duplicates, f"Triples with more than one job: {duplicates}"


def test_workflow_is_release_only_and_read_only():
    """Verifies release_build_artifacts.yaml is release-only, read-only,
    never publishes, and is not invoked by ci.yaml.
    """
    workflow = _load_workflow()

    # PyYAML parses unquoted `on:` as boolean True in YAML 1.1.
    triggers = workflow.get("on") or workflow.get(True, {})
    assert set(triggers.keys()) == {"workflow_call"}
    assert triggers["workflow_call"]["inputs"]["ref"].get("required") is True

    root = bazel_runfiles.CreateOrRaise().root() / "rules_python"
    workflows_dir = root / ".github/workflows"
    callers = []
    for wf_path in sorted(
        [*workflows_dir.glob("*.yaml"), *workflows_dir.glob("*.yml")]
    ):
        wf = yaml.safe_load(wf_path.read_text(encoding="utf-8"))
        if not isinstance(wf, dict):
            continue
        for job_name, job in wf.get("jobs", {}).items():
            if not isinstance(job, dict):
                continue
            if "release_build_artifacts" in job.get("uses", ""):
                callers.append((wf_path.name, job_name))
    assert callers == [("release_publish.yaml", "build_artifacts")]

    publish_workflow = _load_workflow("release_publish.yaml")
    publish_job = publish_workflow["jobs"]["build_artifacts"]
    assert publish_job["uses"] == "./.github/workflows/release_build_artifacts.yaml"
    assert publish_job.get("secrets") == "inherit"
    assert "ref" in publish_job.get("with", {})

    assert workflow.get("permissions") == {"contents": "read"}
    assert workflow["jobs"]["package"]["env"]["INPUT_REF"] == "${{ inputs.ref }}"

    wheel_steps = workflow["jobs"]["build_wheel"]["steps"]
    build_wheel_steps = [
        s for s in wheel_steps if s.get("name") == "Build runfiles wheel"
    ]
    assert len(build_wheel_steps) == 1
    assert build_wheel_steps[0]["env"]["INPUT_REF"] == "${{ inputs.ref }}"
    wheel_cmd_tokens = shlex.split(build_wheel_steps[0]["run"])
    assert "--stamp" in wheel_cmd_tokens
    assert "--embed_label=$INPUT_REF" in wheel_cmd_tokens

    for job_name, job in workflow["jobs"].items():
        if "permissions" in job:
            assert job["permissions"] == {"contents": "read"}, (
                f"Job '{job_name}' must not request write permissions"
            )
        uses = job.get("uses", "")
        assert "publish" not in uses, f"Job '{job_name}' calls publish workflow: {uses}"
        for step in job.get("steps", []):
            step_uses = step.get("uses", "")
            assert not step_uses.startswith("softprops/action-gh-release"), (
                f"Job '{job_name}' creates/updates a GitHub release"
            )
            step_run = step.get("run", "")
            assert "wheel.publish" not in step_run or "bazel build" in step_run, (
                f"Job '{job_name}' runs wheel.publish instead of building it"
            )


def test_build_jobs_use_buildbuddy_rbe():
    """Verifies that release build jobs pass the read-write BuildBuddy key."""
    workflow = _load_workflow()

    for job_name in ("build", "build_wheel"):
        job = workflow["jobs"][job_name]
        steps = job["steps"]
        setup_steps = [s for s in steps if s.get("name") == "Setup Bazel"]
        assert len(setup_steps) == 1, f"Missing Setup Bazel in {job_name}"
        assert setup_steps[0]["uses"] == "./.github/actions/setup-bazel"
        api_key = setup_steps[0]["with"]["buildbuddy_api_key"]
        assert api_key == "${{ secrets.BUILDBUDDY_READ_WRITE_KEY }}"


def test_artifacts_manifest_json_built_and_published():
    """Verifies artifacts_manifest.json is generated, uploaded, and published."""
    build_workflow = _load_workflow()
    package_steps = build_workflow["jobs"]["package"]["steps"]

    generate_steps = [
        s for s in package_steps if s.get("name") == "Generate artifacts manifest"
    ]
    assert len(generate_steps) == 1
    generate_cmd = generate_steps[0]["run"]
    assert "--bzl-output=artifacts_manifest.bzl" in generate_cmd
    assert "--json-output=artifacts_manifest.json" in generate_cmd

    upload_steps = [
        s for s in package_steps if s.get("name") == "Upload artifacts manifest"
    ]
    assert len(upload_steps) == 1
    assert upload_steps[0]["with"]["name"] == "release-manifest"
    assert "artifacts_manifest.json" in upload_steps[0]["with"]["path"]

    publish_workflow = _load_workflow("release_publish.yaml")
    release_steps = publish_workflow["jobs"]["release"]["steps"]
    download_manifest_steps = [
        s
        for s in release_steps
        if s.get("uses", "").startswith("actions/download-artifact")
        and s.get("with", {}).get("name") == "release-manifest"
    ]
    assert len(download_manifest_steps) == 1

    gh_release_steps = [
        s
        for s in release_steps
        if s.get("uses", "").startswith("softprops/action-gh-release")
    ]
    assert len(gh_release_steps) == 1
    release_files = [
        line.strip()
        for line in gh_release_steps[0]["with"]["files"].splitlines()
        if line.strip()
    ]
    assert "artifacts_manifest.json" in release_files


def test_create_archive_and_notes_fetches_and_expands_tag(tmp_path: Path):
    """Verifies create_archive_and_notes.sh fetches missing tags and expands export-subst."""
    script = (
        bazel_runfiles.CreateOrRaise().root()
        / "rules_python/.github/workflows/create_archive_and_notes.sh"
    )
    origin = tmp_path / "origin"
    origin.mkdir()

    def git(cwd: Path, *args: str) -> None:
        subprocess.run(
            ["git", *args],
            cwd=cwd,
            check=True,
            capture_output=True,
            text=True,
        )

    git(origin, "init")
    git(origin, "config", "user.email", "test@example.com")
    git(origin, "config", "user.name", "Test User")

    (origin / ".gitattributes").write_text(
        "python/features.bzl export-subst\n", encoding="utf-8"
    )
    (origin / "MODULE.bazel").write_text(
        "TOOL_DEPS_DEV_ONLY = False\n", encoding="utf-8"
    )
    (origin / "python/private").mkdir(parents=True)
    (origin / "python/private/artifacts_manifest.bzl").write_text(
        'ARTIFACTS_MANIFEST_JSON = ""\n', encoding="utf-8"
    )
    (origin / "python/features.bzl").write_text(
        '_VERSION_PRIVATE = "$Format:%(describe:tags=true)$"\n'
        '_COMMIT_PRIVATE = "$Format:%H$"\n',
        encoding="utf-8",
    )
    git(
        origin,
        "add",
        ".gitattributes",
        "MODULE.bazel",
        "python/private/artifacts_manifest.bzl",
        "python/features.bzl",
    )
    git(origin, "commit", "-m", "Release commit")
    git(origin, "tag", "2.5.0")
    release_sha = subprocess.check_output(
        ["git", "rev-parse", "HEAD"], cwd=origin, text=True
    ).strip()

    (origin / "README.md").write_text("later commit on main\n", encoding="utf-8")
    git(origin, "add", "README.md")
    git(origin, "commit", "-m", "Later commit")

    # Clone without tags at the later commit (matches actions/checkout default)
    clone = tmp_path / "clone"
    git(tmp_path, "clone", "--no-tags", str(origin), str(clone))
    (clone / "artifacts_manifest.bzl").write_text(
        'ARTIFACTS_MANIFEST_JSON = "{}"\n', encoding="utf-8"
    )

    # Git < 2.35 (e.g. Debian 11 / Ubuntu 22.04 on Buildkite) does not support
    # %(describe:tags=true) and leaves the literal placeholder unexpanded.
    supports_describe_tags = (
        subprocess.check_output(
            ["git", "log", "-1", "--format=%(describe:tags=true)"],
            cwd=origin,
            text=True,
        ).strip()
        != "%(describe:tags=true)"
    )

    # Invoking without a tag argument fails fast instead of falling back to HEAD
    for missing_tag_args in ([], [""]):
        result = subprocess.run(
            [str(script), *missing_tag_args],
            cwd=clone,
            capture_output=True,
            text=True,
            check=False,
        )
        assert result.returncode != 0
        assert "::error::" in result.stdout

    # Release run fetches and checks out the tag from origin
    subprocess.run([str(script), "2.5.0"], cwd=clone, check=True)
    archive = clone / "rules_python-2.5.0.tar.gz"
    notes = clone / "release_notes.txt"
    assert archive.is_file()
    assert notes.is_file()

    expected_sha = hashlib.sha256(archive.read_bytes()).hexdigest()
    notes_text = notes.read_text(encoding="utf-8")
    assert expected_sha in notes_text
    assert 'version = "2.5.0"' in notes_text

    with tarfile.open(archive, "r:gz") as tar:
        names = tar.getnames()
        assert "rules_python-2.5.0/README.md" not in names
        features_member = tar.extractfile("rules_python-2.5.0/python/features.bzl")
        assert features_member is not None  # type assert
        features_content = features_member.read().decode("utf-8")
        assert f'_COMMIT_PRIVATE = "{release_sha}"' in features_content
        if supports_describe_tags:
            assert '_VERSION_PRIVATE = "2.5.0"' in features_content
