"""Tests for the release_build_artifacts.yaml workflow."""

from __future__ import annotations

import hashlib
import shlex
import subprocess
import tarfile
from pathlib import Path
from unittest import mock

import bazel_runfiles
import pytest
import validate_release_tag
import yaml


def _load_workflow(filename: str = "release_build_artifacts.yaml") -> dict:
    root = bazel_runfiles.CreateOrRaise().root() / "rules_python"
    workflow_path = root / ".github/workflows" / filename
    return yaml.safe_load(workflow_path.read_text(encoding="utf-8"))


def test_build_job_delegates_to_buildkite():
    """Verifies the release build job triggers, waits for, and downloads from Buildkite."""
    workflow = _load_workflow()

    build_job = workflow["jobs"]["build"]
    assert "strategy" not in build_job, (
        "Binary builds should run on Buildkite, not GHA matrix"
    )
    assert build_job["runs-on"] == "ubuntu-latest"
    assert "if" not in build_job
    assert "PYTHONPATH" not in build_job.get("env", {})

    steps_by_id = {step["id"]: step for step in build_job["steps"] if "id" in step}
    bk_step = steps_by_id["bk"]
    assert bk_step["uses"] == "./.github/actions/download-tool"
    assert bk_step["with"]["name"] == "bk"
    assert bk_step["with"]["archive-member"].endswith("/bk")
    assert len(bk_step["with"]["sha256"]) == 64

    assert "if" not in steps_by_id["trigger"]
    for step_id, subcmd in (
        ("trigger", "trigger"),
        ("wait", "wait"),
        ("download", "download"),
    ):
        step = steps_by_id[step_id]
        run_cmd = step["run"]
        assert f"dev/buildkite/release_build.py {subcmd}" in run_cmd
        assert '--bk-bin="$BK_BIN"' in run_cmd
        assert "--warn-on-error" in run_cmd
        assert "BUILDKITE_API_TOKEN" not in run_cmd
        assert step["env"]["BK_BIN"] == "${{ steps.bk.outputs.path }}"
        assert (
            step["env"]["BUILDKITE_API_TOKEN"] == "${{ secrets.BUILDKITE_API_TOKEN }}"
        )

    assert steps_by_id["download"]["if"] == "steps.wait.outputs.completed == 'true'"
    assert "--output-dir=release-artifacts" in steps_by_id["download"]["run"]

    package_job = workflow["jobs"]["package"]
    assert "if" not in package_job


def test_workflow_is_release_only_and_read_only():
    """Verifies release_build_artifacts.yaml is release-only, read-only,
    never publishes, and is not invoked by ci.yaml.
    """
    workflow = _load_workflow()

    # PyYAML parses unquoted `on:` as boolean True in YAML 1.1.
    triggers = workflow.get("on") or workflow.get(True, {})
    assert set(triggers.keys()) == {"workflow_call", "workflow_dispatch"}
    for trigger_name in ("workflow_call", "workflow_dispatch"):
        assert triggers[trigger_name]["inputs"]["ref"].get("required") is True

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
    validated_ref = "${{ needs.validate_ref.outputs.ref }}"
    validate_job = workflow["jobs"]["validate_ref"]
    assert validate_job["permissions"] == {"contents": "read"}
    assert len(validate_job["steps"]) == 2
    validate_checkout, validate_step = validate_job["steps"]
    assert validate_checkout["uses"].startswith("actions/checkout")
    assert validate_checkout["with"]["persist-credentials"] is False
    # SECURITY: validate_ref must check out the trusted workflow revision, not inputs.ref.
    assert "ref" not in validate_checkout["with"]
    assert "uses" not in validate_step
    assert validate_step["env"]["INPUT_REF"] == "${{ inputs.ref }}"
    assert validate_step["env"]["REPO"] == "${{ github.repository }}"
    assert validate_step["run"] == ".github/workflows/validate_release_tag.py"
    assert "secrets." not in str(validate_job)
    assert "actions/cache" not in str(validate_job)

    assert workflow["jobs"]["build"]["needs"] == "validate_ref"
    assert workflow["jobs"]["build_wheel"]["needs"] == "validate_ref"
    assert set(workflow["jobs"]["package"]["needs"]) == {"validate_ref", "build"}
    assert workflow["jobs"]["package"]["env"]["INPUT_REF"] == validated_ref

    for job_name in ("build", "build_wheel", "package"):
        checkout_steps = [
            s
            for s in workflow["jobs"][job_name]["steps"]
            if s.get("uses", "").startswith("actions/checkout")
        ]
        assert len(checkout_steps) == 1
        assert checkout_steps[0]["with"]["ref"] == f"refs/tags/{validated_ref}"

    wheel_steps = workflow["jobs"]["build_wheel"]["steps"]
    build_wheel_steps = [
        s for s in wheel_steps if s.get("name") == "Build runfiles wheel"
    ]
    assert len(build_wheel_steps) == 1
    assert build_wheel_steps[0]["env"]["INPUT_REF"] == validated_ref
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
    """Verifies that GHA Bazel release jobs pass the read-write BuildBuddy key."""
    workflow = _load_workflow()

    job = workflow["jobs"]["build_wheel"]
    steps = job["steps"]
    setup_steps = [s for s in steps if s.get("name") == "Setup Bazel"]
    assert len(setup_steps) == 1, "Missing Setup Bazel in build_wheel"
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

    # Release/CI run without artifacts_manifest.bzl keeps the committed empty manifest.
    git(clone, "checkout", "--", "MODULE.bazel")
    (clone / "artifacts_manifest.bzl").unlink()
    archive.unlink()
    subprocess.run([str(script), "2.5.0"], cwd=clone, check=True)
    assert archive.is_file()
    with tarfile.open(archive, "r:gz") as tar:
        names = tar.getnames()
        assert (
            names.count("rules_python-2.5.0/python/private/artifacts_manifest.bzl") == 1
        )
        manifest_member = tar.extractfile(
            "rules_python-2.5.0/python/private/artifacts_manifest.bzl"
        )
        assert manifest_member is not None  # type assert
        assert (
            manifest_member.read().decode("utf-8") == 'ARTIFACTS_MANIFEST_JSON = ""\n'
        )


def test_validate_release_tag_accepts_existing_tags_and_rejects_untrusted_refs(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    capsys: pytest.CaptureFixture[str],
) -> None:
    gh_output = tmp_path / "gh_output.txt"
    monkeypatch.setenv("GITHUB_OUTPUT", str(gh_output))
    monkeypatch.setenv("REPO", "bazel-contrib/rules_python")

    # Existing release and RC tags pass and write ref=<tag> to GITHUB_OUTPUT.
    for tag in ("2.6.0-rc0", "2.5.2"):
        gh_output.unlink(missing_ok=True)
        monkeypatch.setenv("INPUT_REF", tag)
        with mock.patch.object(
            validate_release_tag.subprocess,
            "run",
            return_value=subprocess.CompletedProcess(
                args=["gh"],
                returncode=0,
                stdout=f"refs/tags/{tag}\n",
                stderr="",
            ),
        ) as mock_run:
            assert validate_release_tag.main() == 0
        mock_run.assert_called_once()
        cmd = mock_run.call_args.args[0]
        assert cmd == [
            "gh",
            "api",
            f"repos/bazel-contrib/rules_python/git/ref/tags/{tag}",
            "--jq",
            '.ref // ""',
        ]
        assert gh_output.read_text(encoding="utf-8").splitlines() == [f"ref={tag}"]

    # Pull-request refs, traversal, leading '-', and control chars fail before gh runs.
    gh_output.unlink(missing_ok=True)
    for bad_ref in (
        "",
        "refs/pull/123/head",
        "../evil",
        "2.6.0..2.7.0",
        "-bad",
        "2.6.0\n::error::forged",
    ):
        monkeypatch.setenv("INPUT_REF", bad_ref)
        with mock.patch.object(validate_release_tag.subprocess, "run") as mock_run:
            assert validate_release_tag.main() == 1
        mock_run.assert_not_called()
        out_lines = capsys.readouterr().out.splitlines()
        assert len(out_lines) == 1
        assert out_lines[0].startswith("::error::")
        assert not gh_output.exists()

    # Invalid repository slugs fail closed before gh runs.
    monkeypatch.setenv("INPUT_REF", "2.6.0")
    for bad_repo in ("", "no-slash", "../evil", "owner/repo..x"):
        monkeypatch.setenv("REPO", bad_repo)
        with mock.patch.object(validate_release_tag.subprocess, "run") as mock_run:
            assert validate_release_tag.main() == 1
        mock_run.assert_not_called()
        assert "::error::" in capsys.readouterr().out

    # Non-existent tag (404) or unexpected ref output fails closed.
    monkeypatch.setenv("REPO", "bazel-contrib/rules_python")
    monkeypatch.setenv("INPUT_REF", "9.9.9")
    with mock.patch.object(
        validate_release_tag.subprocess,
        "run",
        return_value=subprocess.CompletedProcess(
            args=["gh"], returncode=1, stdout="", stderr="gh: Not Found (HTTP 404)\n"
        ),
    ):
        assert validate_release_tag.main() == 1
    captured = capsys.readouterr()
    assert "::error::" in captured.out
    assert "STDERR BEGIN" in captured.err
    assert not gh_output.exists()

    with mock.patch.object(
        validate_release_tag.subprocess,
        "run",
        return_value=subprocess.CompletedProcess(
            args=["gh"], returncode=0, stdout="refs/heads/9.9.9\n", stderr=""
        ),
    ):
        assert validate_release_tag.main() == 1
    assert "ref mismatch" in capsys.readouterr().out
    assert not gh_output.exists()
